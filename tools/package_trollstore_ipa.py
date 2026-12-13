#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
《鉄と裸III》Godot 4.3 iOS (TrollStore) .pck 导出、.ipa 组装、ldid 权限重签与全项体检脚本。
兼容 macOS GitHub Actions CI 与 Windows 本地 3 秒增量热打包。
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

FORBIDDEN_SUFFIXES = (".import",)
FORBIDDEN_NAMES = {".ds_store", "thumbs.db", ".gdignore"}
FORBIDDEN_DIRS = {"__macosx", ".godot"}

REQUIRED_ENTITLEMENTS = (
    "get-task-allow",
    "com.apple.developer.kernel.increased-memory-limit",
    "com.apple.developer.kernel.extended-virtual-addressing",
)
FORBIDDEN_ENTITLEMENTS = (
    "platform-application",
    "com.apple.private.security.no-container",
    "com.apple.private.security.container-required",
)


def _is_forbidden_path(rel_parts: tuple[str, ...]) -> bool:
    for p in rel_parts[:-1]:
        if p.lower() in FORBIDDEN_DIRS:
            return True
    name_low = rel_parts[-1].lower()
    if name_low in FORBIDDEN_NAMES:
        return True
    return name_low.endswith(FORBIDDEN_SUFFIXES)


def _find_app_dir(root: Path) -> Path:
    if root.is_dir() and root.name.endswith(".app"):
        return root
    for cand in sorted(root.rglob("*.app")):
        if cand.is_dir() and (cand / "Info.plist").is_file():
            return cand
    raise FileNotFoundError(f"未在 {root} 中找到包含 Info.plist 的 .app 目录")


def _read_info_plist(app_dir: Path) -> dict:
    with (app_dir / "Info.plist").open("rb") as f:
        return plistlib.load(f)


def _check_macho_arm64(bin_bytes: bytes) -> tuple[bool, str]:
    if len(bin_bytes) < 12:
        return False, "二进制过小"
    magic = struct.unpack_from("<I", bin_bytes, 0)[0]
    if magic == 0xFEEDFACF:  # MH_MAGIC_64 (little-endian)
        cputype = struct.unpack_from("<I", bin_bytes, 4)[0]
        if cputype == 0x0100000C:  # CPU_TYPE_ARM64
            return True, "Mach-O 64-bit arm64"
        return False, f"非 arm64 CPU 类型: 0x{cputype:08x}"
    if magic in (0xBEBAFECA, 0xCAFEBABE):  # FAT binary
        nfat = struct.unpack_from(">I", bin_bytes, 4)[0]
        for i in range(min(nfat, 16)):
            cputype = struct.unpack_from(">I", bin_bytes, 8 + i * 20)[0]
            if cputype == 0x0100000C:
                return True, f"Mach-O Fat (含 arm64, slices={nfat})"
        return False, f"Fat 二进制中未含 arm64 (slices={nfat})"
    return False, f"未知 Mach-O 魔数: 0x{magic:08x}"


def _run_ldid(ldid_bin: str, entitlements: Path, target_bin: Path) -> None:
    cmd = [ldid_bin, f"-S{entitlements}", str(target_bin)]
    print(f"[INFO] 运行 ldid: {' '.join(cmd)}")
    proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if proc.returncode != 0:
        raise RuntimeError(f"ldid 执行失败 (rc={proc.returncode}): {proc.stdout}\n{proc.stderr}")


def _write_ipa_from_app(app_dir: Path, exec_name: str, out_ipa: Path) -> int:
    out_ipa.parent.mkdir(parents=True, exist_ok=True)
    app_name = app_dir.name
    file_count = 0
    with zipfile.ZipFile(out_ipa, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for cur, dirs, files in os.walk(app_dir):
            dirs[:] = sorted(d for d in dirs if d.lower() not in FORBIDDEN_DIRS)
            cur_p = Path(cur)
            for fn in sorted(files):
                fp = cur_p / fn
                rel = fp.relative_to(app_dir)
                if _is_forbidden_path(rel.parts):
                    continue
                arcname = f"Payload/{app_name}/{rel.as_posix()}"
                zi = zipfile.ZipInfo(arcname)
                zi.compress_type = zipfile.ZIP_DEFLATED
                # 严格设置 UNIX 权限位（坑 3：主二进制必须 0o100755，防止 Windows 打包后手机秒退）
                is_exec = (rel.as_posix() == exec_name) or (
                    rel.suffix == "" and "Frameworks" in rel.parts
                )
                mode = 0o100755 if is_exec else 0o100644
                zi.external_attr = mode << 16
                zf.writestr(zi, fp.read_bytes())
                file_count += 1
    return file_count


def _write_shell_zip(app_dir: Path, exec_name: str, out_zip: Path) -> None:
    out_zip.parent.mkdir(parents=True, exist_ok=True)
    app_name = app_dir.name
    with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for cur, dirs, files in os.walk(app_dir):
            dirs[:] = sorted(d for d in dirs if d.lower() not in FORBIDDEN_DIRS)
            cur_p = Path(cur)
            for fn in sorted(files):
                fp = cur_p / fn
                rel = fp.relative_to(app_dir)
                if _is_forbidden_path(rel.parts):
                    continue
                # Shell 模板剥离 .pck，保留完整二进制与资源供本地 3 秒热打包
                if rel.suffix.lower() == ".pck":
                    continue
                arcname = f"{app_name}/{rel.as_posix()}"
                zi = zipfile.ZipInfo(arcname)
                zi.compress_type = zipfile.ZIP_DEFLATED
                is_exec = (rel.as_posix() == exec_name)
                zi.external_attr = (0o100755 if is_exec else 0o100644) << 16
                zf.writestr(zi, fp.read_bytes())


def cmd_export_pck(args: argparse.Namespace) -> int:
    godot = Path(args.godot).resolve()
    project_dir = Path(args.project).resolve()
    out_pck = Path(args.output).resolve()
    out_pck.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        str(godot),
        "--headless",
        "--path",
        str(project_dir),
        "--export-pack",
        args.preset,
        str(out_pck),
    ]
    print(f"[INFO] 导出 PCK: {' '.join(cmd)}")
    proc = subprocess.run(cmd)
    if proc.returncode != 0 or not out_pck.is_file():
        print(f"[FAIL] 导出 PCK 失败 (rc={proc.returncode})")
        return 1
    print(f"[PASS] PCK 导出成功: {out_pck} ({out_pck.stat().st_size:,} B)")
    return 0


def cmd_package(args: argparse.Namespace) -> int:
    pck_path = Path(args.pck).resolve()
    if not pck_path.is_file():
        raise FileNotFoundError(f"缺少 PCK 文件: {pck_path}")

    out_ipa = Path(args.output).resolve()
    entitlements = Path(args.entitlements).resolve() if args.entitlements else None

    with tempfile.TemporaryDirectory(prefix="iron_ipa_") as tmp:
        tmp_dir = Path(tmp)
        mother_app: Path | None = None

        if args.app_dir:
            src_app = _find_app_dir(Path(args.app_dir).resolve())
            mother_app = src_app
            work_app = tmp_dir / src_app.name
            shutil.copytree(src_app, work_app, symlinks=False)
        elif args.app_shell:
            shell_zip = Path(args.app_shell).resolve()
            with zipfile.ZipFile(shell_zip, "r") as zf:
                zf.extractall(tmp_dir)
            work_app = _find_app_dir(tmp_dir)
        else:
            raise ValueError("必须指定 --app-dir 或 --app-shell")

        info = _read_info_plist(work_app)
        exec_name = str(info.get("CFBundleExecutable", "")).strip()
        if not exec_name:
            raise ValueError("Info.plist 缺少 CFBundleExecutable")

        # 清理旧 .pck 并写入与 CFBundleExecutable 同名的新 .pck（防坑 3）
        for old_pck in work_app.glob("*.pck"):
            old_pck.unlink()
        target_pck = work_app / f"{exec_name}.pck"
        shutil.copy2(pck_path, target_pck)

        # 同步反写母包 .app 目录的 .pck（防坑 24）
        if mother_app is not None and mother_app.is_dir():
            for old_pck in mother_app.glob("*.pck"):
                old_pck.unlink()
            shutil.copy2(pck_path, mother_app / f"{exec_name}.pck")
            print(f"[INFO] 已同步反写母包 PCK: {mother_app / f'{exec_name}.pck'}")

        # ldid 注入 TrollStore 权限
        exec_bin = work_app / exec_name
        if not exec_bin.is_file():
            raise FileNotFoundError(f"缺少主二进制: {exec_bin}")
        if entitlements is not None:
            if not entitlements.is_file():
                raise FileNotFoundError(f"缺少权限文件: {entitlements}")
            ldid_bin = args.ldid or shutil.which("ldid")
            if not ldid_bin:
                win_ldid = Path(r"U:\anti\yz\tools\ldid.exe")
                if win_ldid.is_file():
                    ldid_bin = str(win_ldid)
            if not ldid_bin:
                raise RuntimeError("未找到 ldid 可执行文件，无法注入 TrollStore 权限")
            _run_ldid(ldid_bin, entitlements, exec_bin)

        # 清理 .app 内残留的 _CodeSignature（若有冲突）后打包 .ipa
        count = _write_ipa_from_app(work_app, exec_name, out_ipa)
        print(f"[PASS] IPA 打包完成: {out_ipa} ({out_ipa.stat().st_size:,} B, {count} files)")

        if args.out_shell:
            shell_out = Path(args.out_shell).resolve()
            _write_shell_zip(work_app, exec_name, shell_out)
            print(f"[PASS] Shell 模板已输出: {shell_out} ({shell_out.stat().st_size:,} B)")

    if args.report:
        verify_ns = argparse.Namespace(ipa=str(out_ipa), report=args.report)
        return cmd_verify_ipa(verify_ns)
    return 0


def cmd_verify_ipa(args: argparse.Namespace) -> int:
    ipa_path = Path(args.ipa).resolve()
    if not ipa_path.is_file():
        print(f"[FAIL] IPA 不存在: {ipa_path}")
        return 1

    errors: list[str] = []
    report: dict = {
        "ipa": str(ipa_path),
        "size_bytes": ipa_path.stat().st_size,
        "checks": {},
    }

    with zipfile.ZipFile(ipa_path, "r") as zf:
        infos = zf.infolist()
        names = [zi.filename for zi in infos]

        # 1. 检查无 .import / .DS_Store 污染
        polluted = [n for n in names if _is_forbidden_path(tuple(n.split("/")))]
        report["checks"]["no_forbidden_files"] = len(polluted) == 0
        if polluted:
            errors.append(f"[坑16] IPA 含垃圾文件: {polluted[:10]}")

        # 2. 找到 Payload/<App>.app/Info.plist
        plist_names = [
            n for n in names if n.startswith("Payload/") and n.endswith(".app/Info.plist") and n.count("/") == 2
        ]
        if len(plist_names) != 1:
            errors.append(f"未找到唯一 Payload/<App>.app/Info.plist: {plist_names}")
            print("\n".join(errors))
            return 1

        plist_name = plist_names[0]
        app_prefix = plist_name[: -len("Info.plist")]
        info = plistlib.loads(zf.read(plist_name))
        exec_name = str(info.get("CFBundleExecutable", ""))
        bundle_id = str(info.get("CFBundleIdentifier", ""))
        min_ios = str(info.get("MinimumOSVersion", ""))
        file_sharing = bool(info.get("UIFileSharingEnabled", False))
        open_in_place = bool(info.get("LSSupportsOpeningDocumentsInPlace", False))

        report["bundle_id"] = bundle_id
        report["executable"] = exec_name
        report["min_ios_version"] = min_ios
        report["ui_file_sharing"] = file_sharing
        report["open_in_place"] = open_in_place

        if not file_sharing or not open_in_place:
            errors.append("[坑28] Info.plist 未同时开启 UIFileSharingEnabled 与 LSSupportsOpeningDocumentsInPlace")

        # 3. 检查主二进制存在、权限 0755、Mach-O arm64、三权限存在且无危险权限
        exec_entry_name = app_prefix + exec_name
        exec_zi = next((zi for zi in infos if zi.filename == exec_entry_name), None)
        if exec_zi is None:
            errors.append(f"缺少主二进制: {exec_entry_name}")
        else:
            unix_mode = (exec_zi.external_attr >> 16) & 0o777
            report["exec_mode_octal"] = oct(unix_mode)
            if (unix_mode & 0o111) == 0:
                errors.append(f"[坑3] 主二进制缺少可执行权限位 (+x): {oct(unix_mode)}")

            bin_bytes = zf.read(exec_entry_name)
            report["exec_size_bytes"] = len(bin_bytes)
            ok_arch, arch_msg = _check_macho_arm64(bin_bytes)
            report["macho_arch"] = arch_msg
            if not ok_arch:
                errors.append(f"主二进制架构错误: {arch_msg}")

            # 校验内嵌 Entitlements XML 字符串
            ent_missing = [k for k in REQUIRED_ENTITLEMENTS if k.encode("ascii") not in bin_bytes]
            ent_bad = [k for k in FORBIDDEN_ENTITLEMENTS if k.encode("ascii") in bin_bytes]
            report["entitlements_missing"] = ent_missing
            report["entitlements_forbidden"] = ent_bad
            if ent_missing:
                errors.append(f"[坑2] 主二进制缺少必要 TrollStore 权限: {ent_missing}")
            if ent_bad:
                errors.append(f"[坑2] 主二进制含被禁危险权限: {ent_bad}")

            # 校验 Rust GDExtension 与 Obj-C 视频桥接符号是否未被剥离
            has_gdext = b"gdext_rust_init" in bin_bytes
            has_av = b"iron_av_create" in bin_bytes
            report["has_gdext_rust_init"] = has_gdext
            report["has_iron_av_create"] = has_av
            if not has_gdext:
                errors.append("[坑27] 主二进制缺少 gdext_rust_init 符号（疑似被 -dead_strip 剥离）")
            if not has_av:
                errors.append("主二进制缺少 iron_av_create 符号（iOS AVPlayer 视频桥接未链接）")

        # 4. 检查同名 .pck 存在
        pck_entry_name = app_prefix + f"{exec_name}.pck"
        pck_zi = next((zi for zi in infos if zi.filename == pck_entry_name), None)
        if pck_zi is None:
            errors.append(f"[坑3] 缺少与主二进制同名的 PCK: {pck_entry_name}")
        else:
            report["pck_size_bytes"] = pck_zi.file_size

    report["passed"] = len(errors) == 0
    report["errors"] = errors

    if args.report:
        rp = Path(args.report).resolve()
        rp.parent.mkdir(parents=True, exist_ok=True)
        rp.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"[INFO] 体检报告已写入: {rp}")

    if errors:
        for e in errors:
            print(f"[FAIL] {e}")
        return 1
    print(
        f"[PASS] IPA 全部体检通过: {ipa_path.name} ({report['size_bytes']:,} B, "
        f"{report.get('macho_arch')}, mode={report.get('exec_mode_octal')}, "
        f"pck={report.get('pck_size_bytes', 0):,} B, gdext=OK, av_video=OK)"
    )
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="《鉄と裸III》iOS TrollStore 打包与校验工具")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_exp = sub.add_parser("export-pck")
    p_exp.add_argument("--godot", required=True)
    p_exp.add_argument("--project", default="project")
    p_exp.add_argument("--preset", default="iOS")
    p_exp.add_argument("--output", required=True)
    p_exp.set_defaults(func=cmd_export_pck)

    p_pkg = sub.add_parser("package")
    p_pkg.add_argument("--app-dir", help="编译产出的 .app 路径或上级目录")
    p_pkg.add_argument("--app-shell", help="App_Shell.zip 模板路径（Windows 3 秒热打包用）")
    p_pkg.add_argument("--pck", required=True)
    p_pkg.add_argument("--output", required=True)
    p_pkg.add_argument("--out-shell", help="同时输出剥离 PCK 的 Shell.zip 模板")
    p_pkg.add_argument("--entitlements", help="Entitlements_TrollStore.plist 路径")
    p_pkg.add_argument("--ldid", help="ldid 可执行文件路径")
    p_pkg.add_argument("--report", help="同步输出 ipa_report.json 路径")
    p_pkg.set_defaults(func=cmd_package)

    p_ver = sub.add_parser("verify-ipa")
    p_ver.add_argument("--ipa", required=True)
    p_ver.add_argument("--report", help="输出 ipa_report.json 路径")
    p_ver.set_defaults(func=cmd_verify_ipa)

    args = ap.parse_args()
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
