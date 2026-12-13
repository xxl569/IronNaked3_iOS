#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
《鉄と裸III -東方動乱 女神失墜-》离线多线程资产转码与 VPAK v1 打包管线。
严格只读原盘目录，输出标准化 BYOA 外置资产目录供 Rust Core + Godot 4.3 + iOS 使用。
"""

import argparse
import concurrent.futures
import hashlib
import json
import os
import struct
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
from PIL import Image

DEFAULT_RAW_DIR = Path(r"U:\anti\yz\raw_games\鉄と裸III -東方動乱 女神失墜-")
DEFAULT_OUT_DIR = Path(r"U:\anti\yz\temp\iron_naked3_assets")

VPAK_MAGIC = b"VPK1"
VPAK_VERSION = 1
KIND_IMAGE = 1
KIND_AUDIO = 2
KIND_SCRIPT = 3

FLAG_EMPTY = 1 << 0
FLAG_WEBP = 1 << 1
FLAG_OGG = 1 << 2
FLAG_HAS_ALPHA = 1 << 3


def parse_pac(pac_path: Path) -> List[Tuple[str, int, int]]:
    """解析 Tsurumiku 7B 头 .pac 封包，返回 [(name, abs_offset, size), ...]。"""
    with open(pac_path, "rb") as f:
        header = f.read(7)
        if len(header) != 7:
            raise ValueError(f"无效 PAC 文件头: {pac_path}")
        count, name_len, data_offset = struct.unpack("<HBI", header)
        expected_off = 7 + count * (name_len + 12)
        if data_offset != expected_off:
            raise ValueError(f"PAC data_offset 异常: {pac_path} ({data_offset} != {expected_off})")
        raw_index = f.read(count * (name_len + 12))
    entries: List[Tuple[str, int, int]] = []
    stride = name_len + 12
    for i in range(count):
        base = i * stride
        raw_name = raw_index[base : base + name_len].split(b"\x00", 1)[0]
        name = raw_name.decode("cp932")
        rel_off, size = struct.unpack_from("<QI", raw_index, base + name_len)
        entries.append((name, data_offset + rel_off, size))
    return entries


def rle_decompress(data: bytes, start: int, comp_len: int, expected_len: int) -> bytes:
    """解压单个 GRD 颜色平面 RLE 流。"""
    end = start + comp_len
    out = bytearray(expected_len)
    pos = start
    out_pos = 0
    mv = memoryview(data)
    while pos < end:
        b = data[pos]
        pos += 1
        if b >= 0x80:
            run = b & 0x7F
            val = data[pos]
            pos += 1
            if run:
                out[out_pos : out_pos + run] = bytes([val]) * run
                out_pos += run
        else:
            if b:
                out[out_pos : out_pos + b] = mv[pos : pos + b]
                pos += b
                out_pos += b
    if out_pos != expected_len:
        raise ValueError(f"GRD RLE 解压长度不匹配: got={out_pos}, expected={expected_len}")
    return bytes(out)


def decode_and_encode_grd_worker(task: Tuple[str, bytes, int]) -> Tuple[str, bytes]:
    """工作进程：将唯一 GRD 二进制载荷解 RLE、垂直翻正（Bottom-Up -> Top-Down）并编码为 WebP。"""
    sha_hex, grd_bytes, webp_quality = task
    ver, flag, cw, ch, bpp, x0, x1, y0, y1, la, lr, lg, lb = struct.unpack_from("<BBHHHHHHHIIII", grd_bytes, 0)
    w = x1 - x0
    h = y1 - y0
    expected = w * h
    pos = 32
    if bpp == 32:
        plane_a = rle_decompress(grd_bytes, pos, la, expected)
        pos += la
    else:
        plane_a = None
    plane_r = rle_decompress(grd_bytes, pos, lr, expected)
    pos += lr
    plane_g = rle_decompress(grd_bytes, pos, lg, expected)
    pos += lg
    plane_b = rle_decompress(grd_bytes, pos, lb, expected)

    if bpp == 32:
        arr = np.empty((h, w, 4), dtype=np.uint8)
        arr[:, :, 0] = np.frombuffer(plane_r, dtype=np.uint8).reshape((h, w))
        arr[:, :, 1] = np.frombuffer(plane_g, dtype=np.uint8).reshape((h, w))
        arr[:, :, 2] = np.frombuffer(plane_b, dtype=np.uint8).reshape((h, w))
        arr[:, :, 3] = np.frombuffer(plane_a, dtype=np.uint8).reshape((h, w))
        # EXE 反汇编实锤为 Bottom-Up，离线翻正为标准 Top-Down
        arr = np.ascontiguousarray(arr[::-1, :, :])
        img = Image.fromarray(arr, mode="RGBA")
    else:
        arr = np.empty((h, w, 3), dtype=np.uint8)
        arr[:, :, 0] = np.frombuffer(plane_r, dtype=np.uint8).reshape((h, w))
        arr[:, :, 1] = np.frombuffer(plane_g, dtype=np.uint8).reshape((h, w))
        arr[:, :, 2] = np.frombuffer(plane_b, dtype=np.uint8).reshape((h, w))
        arr = np.ascontiguousarray(arr[::-1, :, :])
        img = Image.fromarray(arr, mode="RGB")

    import io
    buf = io.BytesIO()
    img.save(buf, format="WEBP", quality=webp_quality, method=4)
    return sha_hex, buf.getvalue()


def write_vpak(out_path: Path, kind: int, records: List[dict], payload_blobs: Dict[str, bytes]) -> dict:
    """
    写出 VPAK v1 统一容器（按小写 UTF-8 键名严格排序，支持通过 payload_key 共享偏移去重）。
    records 每项字段: key, payload_key (None 表示零字节), flags, meta (6 个 u16), extra (u64)
    """
    sorted_records = sorted(records, key=lambda r: r["key"].encode("utf-8"))
    out_path.parent.mkdir(parents=True, exist_ok=True)

    blob_offsets: Dict[str, Tuple[int, int]] = {}
    with open(out_path, "wb") as f:
        # 占位 24B 文件头
        f.write(b"\x00" * 24)
        cur_off = 24

        # 写入去重载荷区（8 字节对齐）
        for pkey, blob in payload_blobs.items():
            pad = (-cur_off) & 7
            if pad:
                f.write(b"\x00" * pad)
                cur_off += pad
            blob_offsets[pkey] = (cur_off, len(blob))
            f.write(blob)
            cur_off += len(blob)

        # 对齐索引区起点
        pad = (-cur_off) & 7
        if pad:
            f.write(b"\x00" * pad)
            cur_off += pad
        index_offset = cur_off

        # 构建名称字节池 + 40B 定长索引记录
        name_pool = bytearray()
        index_buf = bytearray()
        for rec in sorted_records:
            name_bytes = rec["key"].encode("utf-8")
            name_off = len(name_pool)
            name_len = len(name_bytes)
            if name_len > 0xFFFF:
                raise ValueError(f"键名超长: {rec['key']}")
            name_pool.extend(name_bytes)

            pkey = rec["payload_key"]
            if pkey is None:
                data_off, data_len = 0, 0
            else:
                data_off, data_len = blob_offsets[pkey]

            m0, m1, m2, m3, m4, m5 = rec["meta"]
            index_buf.extend(
                struct.pack(
                    "<IHHQIHHHHHHQ",
                    name_off,
                    name_len,
                    rec["flags"],
                    data_off,
                    data_len,
                    m0,
                    m1,
                    m2,
                    m3,
                    m4,
                    m5,
                    rec["extra"],
                )
            )

        f.write(struct.pack("<I", len(name_pool)))
        f.write(name_pool)
        f.write(index_buf)

        # 回填 24B 文件头
        f.seek(0)
        f.write(struct.pack("<4sHHIQI", VPAK_MAGIC, VPAK_VERSION, kind, len(sorted_records), index_offset, 0))

    return {
        "file": out_path.name,
        "entries": len(sorted_records),
        "unique_blobs": len(payload_blobs),
        "size_bytes": out_path.stat().st_size,
    }


def build_images(raw_dir: Path, out_dir: Path, sample_limit: int, webp_quality: int, workers: int) -> dict:
    """并行解包 Agrd/Bgrd/Cgrd.pac，去重、翻正、转 WebP 并打包 img.vpak。"""
    t0 = time.time()
    packs = [("a", 0, raw_dir / "Agrd.pac"), ("b", 1, raw_dir / "Bgrd.pac"), ("c", 2, raw_dir / "Cgrd.pac")]

    records: List[dict] = []
    unique_tasks: Dict[str, Tuple[str, bytes, int]] = {}
    empty_count = 0
    total_raw_bytes = 0

    for prefix, sub_id, pac_path in packs:
        entries = parse_pac(pac_path)
        if sample_limit > 0:
            # 抽样模式覆盖头尾与空图，确保三种头类型均测到
            entries = entries[:sample_limit] + entries[-min(5, len(entries)):]
            seen_names = set()
            dedup_entries = []
            for e in entries:
                if e[0] not in seen_names:
                    seen_names.add(e[0])
                    dedup_entries.append(e)
            entries = dedup_entries

        with open(pac_path, "rb") as f:
            for name, abs_off, size in entries:
                f.seek(abs_off)
                grd = f.read(size)
                total_raw_bytes += size
                ver, flag, cw, ch, bpp, x0, x1, y0, y1, la, lr, lg, lb = struct.unpack_from("<BBHHHHHHHIIII", grd, 0)
                key = f"{prefix}/{name.lower()}"
                if flag == 0xF0:
                    empty_count += 1
                    records.append(
                        {
                            "key": key,
                            "payload_key": None,
                            "flags": FLAG_EMPTY,
                            "meta": (cw, ch, 0, 0, 0, 0),
                            "extra": sub_id,
                        }
                    )
                    continue

                w = x1 - x0
                h = y1 - y0
                dst_x = x0
                dst_y = ch - y1
                if w <= 0 or h <= 0 or dst_y < 0:
                    raise ValueError(f"异常 GRD 矩形 {key}: cw={cw},ch={ch},x0={x0},x1={x1},y0={y0},y1={y1}")

                # 像素唯一键：bpp + w + h + RLE 原始载荷
                h_obj = hashlib.sha1()
                h_obj.update(struct.pack("<HHH", bpp, w, h))
                h_obj.update(grd[32:])
                sha_hex = h_obj.hexdigest()

                if sha_hex not in unique_tasks:
                    unique_tasks[sha_hex] = (sha_hex, grd, webp_quality)

                flags = FLAG_WEBP | (FLAG_HAS_ALPHA if bpp == 32 else 0)
                records.append(
                    {
                        "key": key,
                        "payload_key": sha_hex,
                        "flags": flags,
                        "meta": (cw, ch, dst_x, dst_y, w, h),
                        "extra": sub_id,
                    }
                )

    print(
        f"[IMG] 扫描完成: entries={len(records)}, empty={empty_count}, unique_non_empty={len(unique_tasks)}, "
        f"raw={total_raw_bytes / 1048576:.1f} MB，开始 {workers} 进程并行转 WebP(q={webp_quality})..."
    )

    payload_blobs: Dict[str, bytes] = {}
    task_list = list(unique_tasks.values())
    done = 0
    with concurrent.futures.ProcessPoolExecutor(max_workers=workers) as ex:
        for sha_hex, webp_bytes in ex.map(decode_and_encode_grd_worker, task_list, chunksize=32):
            payload_blobs[sha_hex] = webp_bytes
            done += 1
            if done % 2500 == 0 or done == len(task_list):
                print(f"[IMG] WebP 进度: {done}/{len(task_list)} ({time.time() - t0:.1f}s)")

    stat = write_vpak(out_dir / "img.vpak", KIND_IMAGE, records, payload_blobs)
    stat["empty_count"] = empty_count
    stat["raw_bytes"] = total_raw_bytes
    stat["elapsed_sec"] = round(time.time() - t0, 2)
    print(f"[IMG] 完成 img.vpak: {stat['size_bytes'] / 1048576:.2f} MB (耗时 {stat['elapsed_sec']}s)")
    return stat


def encode_pcm_to_ogg(pcm_bytes: bytes, sample_rate: int = 44100, channels: int = 2, quality: str = "5") -> bytes:
    """调用 ffmpeg 将原始 s16le PCM 编码为内存 Ogg Vorbis。"""
    cmd = [
        "ffmpeg",
        "-v",
        "error",
        "-f",
        "s16le",
        "-ar",
        str(sample_rate),
        "-ac",
        str(channels),
        "-i",
        "pipe:0",
        "-c:a",
        "libvorbis",
        "-q:a",
        quality,
        "-f",
        "ogg",
        "pipe:1",
    ]
    res = subprocess.run(cmd, input=pcm_bytes, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    return res.stdout


def encode_wav_file_to_ogg(wav_path: Path, quality: str = "5") -> bytes:
    """调用 ffmpeg 将外部 WAV 文件编码为内存 Ogg Vorbis。"""
    cmd = [
        "ffmpeg",
        "-v",
        "error",
        "-i",
        str(wav_path),
        "-c:a",
        "libvorbis",
        "-q:a",
        quality,
        "-f",
        "ogg",
        "pipe:1",
    ]
    res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    return res.stdout


def build_audio(raw_dir: Path, out_dir: Path, sample_limit: int, workers: int) -> Tuple[dict, Dict[str, dict]]:
    """打包 BGM (8首转Ogg) + 特典广播剧 (转Ogg) + se/sse/vic (裸Ogg零损耗去重) 到 audio.vpak。"""
    t0 = time.time()
    records: List[dict] = []
    payload_blobs: Dict[str, bytes] = {}
    bgm_loops: Dict[str, dict] = {}

    # 1. mus.pac 8 首 BGM (9B 头 + 44.1kHz 16-bit Stereo PCM)
    mus_pac = raw_dir / "mus.pac"
    mus_entries = parse_pac(mus_pac)
    if sample_limit > 0:
        mus_entries = mus_entries[:2]

    bgm_jobs = []
    with open(mus_pac, "rb") as f:
        for name, abs_off, size in mus_entries:
            f.seek(abs_off)
            raw = f.read(size)
            magic, loop_start_byte, pcm_size = struct.unpack_from("<BII", raw, 0)
            if magic != 0x44 or pcm_size != size - 9:
                raise ValueError(f"异常 BGM 头 {name}: magic={magic:#x}, pcm_size={pcm_size}, actual={size - 9}")
            loop_start_sample = loop_start_byte // 4
            bgm_jobs.append((name, loop_start_sample, raw[9:]))

    def _conv_bgm(job):
        name, loop_sample, pcm = job
        ogg = encode_pcm_to_ogg(pcm, 44100, 2, "5")
        return name, loop_sample, ogg, len(pcm) // 4

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(workers, 4)) as ex:
        for name, loop_sample, ogg, total_samples in ex.map(_conv_bgm, bgm_jobs):
            key = f"bgm/{name.lower()}"
            sha = hashlib.sha1(ogg).hexdigest()
            payload_blobs[sha] = ogg
            records.append(
                {
                    "key": key,
                    "payload_key": sha,
                    "flags": FLAG_OGG,
                    "meta": (44100, 2, 0, 0, 0, 0),
                    "extra": loop_sample,
                }
            )
            bgm_loops[name.lower()] = {
                "key": key,
                "sample_rate": 44100,
                "loop_start_sample": loop_sample,
                "total_samples": total_samples,
            }

    # 2. 特典广播剧 WAV -> bgm/09_bonus
    bonus_dir = raw_dir / "特典"
    bonus_wavs = list(bonus_dir.glob("*.wav")) if bonus_dir.exists() else []
    if bonus_wavs and sample_limit == 0:
        b_wav = bonus_wavs[0]
        print(f"[AUDIO] 转码特典广播剧: {b_wav.name} ...")
        ogg = encode_wav_file_to_ogg(b_wav, "5")
        sha = hashlib.sha1(ogg).hexdigest()
        payload_blobs[sha] = ogg
        records.append(
            {
                "key": "bgm/09_bonus",
                "payload_key": sha,
                "flags": FLAG_OGG,
                "meta": (48000, 2, 0, 0, 0, 0),
                "extra": 0,
            }
        )
        bgm_loops["09_bonus"] = {
            "key": "bgm/09_bonus",
            "title": b_wav.stem,
            "sample_rate": 48000,
            "loop_start_sample": 0,
            "is_bonus": True,
        }

    # 3. se / sse / vic 裸 Ogg 原样打包（带去重）
    for prefix, pac_name in [("se", "se.pac"), ("sse", "sse.pac"), ("vic", "vic.pac")]:
        pac_path = raw_dir / pac_name
        entries = parse_pac(pac_path)
        if sample_limit > 0:
            entries = entries[: min(sample_limit, len(entries))]
        with open(pac_path, "rb") as f:
            for name, abs_off, size in entries:
                f.seek(abs_off)
                data = f.read(size)
                if data[:4] != b"OggS":
                    raise ValueError(f"{pac_name} 含非 Ogg 条目: {name}")
                sha = hashlib.sha1(data).hexdigest()
                if sha not in payload_blobs:
                    payload_blobs[sha] = data
                records.append(
                    {
                        "key": f"{prefix}/{name.lower()}",
                        "payload_key": sha,
                        "flags": FLAG_OGG,
                        "meta": (0, 0, 0, 0, 0, 0),
                        "extra": 0,
                    }
                )

    stat = write_vpak(out_dir / "audio.vpak", KIND_AUDIO, records, payload_blobs)
    stat["elapsed_sec"] = round(time.time() - t0, 2)
    print(f"[AUDIO] 完成 audio.vpak: {stat['size_bytes'] / 1048576:.2f} MB (entries={stat['entries']}, 耗时 {stat['elapsed_sec']}s)")
    return stat, bgm_loops


def build_scripts(raw_dir: Path, out_dir: Path) -> dict:
    """打包日文 srp.pac (jp/) 与中文 AsahinaMafuyu_trans/srp_2.pac (cn/) 至 scripts.vpak。"""
    t0 = time.time()
    records: List[dict] = []
    payload_blobs: Dict[str, bytes] = {}

    sources = [
        ("jp", raw_dir / "srp.pac"),
        ("cn", raw_dir / "AsahinaMafuyu_trans" / "srp_2.pac"),
    ]
    for lang, pac_path in sources:
        entries = parse_pac(pac_path)
        with open(pac_path, "rb") as f:
            for name, abs_off, size in entries:
                f.seek(abs_off)
                data = f.read(size)
                sha = hashlib.sha1(data).hexdigest()
                if sha not in payload_blobs:
                    payload_blobs[sha] = data
                records.append(
                    {
                        "key": f"{lang}/{name.lower()}",
                        "payload_key": sha,
                        "flags": 0,
                        "meta": (0, 0, 0, 0, 0, 0),
                        "extra": 0 if lang == "jp" else 1,
                    }
                )

    stat = write_vpak(out_dir / "scripts.vpak", KIND_SCRIPT, records, payload_blobs)
    stat["elapsed_sec"] = round(time.time() - t0, 2)
    print(f"[SCRIPT] 完成 scripts.vpak: {stat['size_bytes'] / 1048576:.2f} MB (entries={stat['entries']}, 去重后 {stat['unique_blobs']} 块)")
    return stat


def transcode_one_movie(job: Tuple[str, Path, Path, Path]) -> dict:
    """单段视频转码为 H.264 High@L3.1 MP4 + 静态首帧 WebP + 独立 Ogg 音轨。"""
    vid_id, src_mpg, mp4_dir, stub_dir = job
    mp4_path = mp4_dir / f"{vid_id}.mp4"
    webp_path = stub_dir / f"{vid_id}.webp"
    ogg_path = stub_dir / f"{vid_id}.ogg"

    # 1. H.264 High@L3.1 + AAC MP4
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-v",
            "error",
            "-i",
            str(src_mpg),
            "-c:v",
            "libx264",
            "-profile:v",
            "high",
            "-level",
            "3.1",
            "-pix_fmt",
            "yuv420p",
            "-crf",
            "21",
            "-preset",
            "fast",
            "-movflags",
            "+faststart",
            "-c:a",
            "aac",
            "-b:a",
            "128k",
            "-ar",
            "48000",
            str(mp4_path),
        ],
        check=True,
    )

    # 2. Windows 联调桩首帧图 WebP
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-v",
            "error",
            "-i",
            str(src_mpg),
            "-frames:v",
            "1",
            "-c:v",
            "libwebp",
            "-quality",
            "85",
            str(webp_path),
        ],
        check=True,
    )

    # 3. Windows 联调桩独立 Ogg 音轨
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-v",
            "error",
            "-i",
            str(src_mpg),
            "-vn",
            "-c:a",
            "libvorbis",
            "-q:a",
            "4",
            str(ogg_path),
        ],
        check=True,
    )

    # ffprobe 校验时长
    probe = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
            str(mp4_path),
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=True,
    )
    dur = float(probe.stdout.strip())
    return {
        "id": vid_id,
        "orig_name": src_mpg.name,
        "orig_stem": src_mpg.stem,
        "mp4": f"movies/{vid_id}.mp4",
        "stub_webp": f"movies_stub/{vid_id}.webp",
        "stub_ogg": f"movies_stub/{vid_id}.ogg",
        "duration_sec": round(dur, 3),
        "mp4_bytes": mp4_path.stat().st_size,
    }


def build_movies(raw_dir: Path, out_dir: Path, sample_limit: int, workers: int) -> Tuple[dict, List[dict]]:
    """并行转码 movie/*.mpg 为 ASCII ID 的 H.264 MP4 与 Windows 首帧桩。"""
    t0 = time.time()
    mp4_dir = out_dir / "movies"
    stub_dir = out_dir / "movies_stub"
    mp4_dir.mkdir(parents=True, exist_ok=True)
    stub_dir.mkdir(parents=True, exist_ok=True)

    mpg_files = sorted((raw_dir / "movie").glob("*.mpg"), key=lambda p: p.name)
    if sample_limit > 0:
        mpg_files = mpg_files[: min(2, len(mpg_files))]

    jobs = [(f"v{idx:03d}", p, mp4_dir, stub_dir) for idx, p in enumerate(mpg_files, start=1)]
    print(f"[VIDEO] 开始并行转码 {len(jobs)} 段视频 (workers={min(workers, 4)})...")

    results: List[dict] = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=min(workers, 4)) as ex:
        for idx, item in enumerate(ex.map(transcode_one_movie, jobs), start=1):
            results.append(item)
            if idx % 10 == 0 or idx == len(jobs):
                print(f"[VIDEO] 进度: {idx}/{len(jobs)} ({time.time() - t0:.1f}s)")

    total_mp4_bytes = sum(r["mp4_bytes"] for r in results)
    stat = {
        "count": len(results),
        "total_mp4_bytes": total_mp4_bytes,
        "elapsed_sec": round(time.time() - t0, 2),
    }
    print(f"[VIDEO] 完成 {len(results)} 段视频: {total_mp4_bytes / 1048576:.2f} MB (耗时 {stat['elapsed_sec']}s)")
    return stat, results


def verify_vpak(vpak_path: Path, expected_kind: int) -> dict:
    """独立只读核验 VPAK v1 容器结构完整性、排序正确性与随机载荷解码。"""
    with open(vpak_path, "rb") as f:
        hdr = f.read(24)
        magic, ver, kind, count, idx_off, reserved = struct.unpack("<4sHHIQI", hdr)
        assert magic == VPAK_MAGIC, f"Bad magic: {magic}"
        assert ver == VPAK_VERSION, f"Bad version: {ver}"
        assert kind == expected_kind, f"Bad kind: {kind} != {expected_kind}"
        assert reserved == 0
        f.seek(idx_off)
        (pool_len,) = struct.unpack("<I", f.read(4))
        pool = f.read(pool_len)
        idx_raw = f.read(count * 40)
        assert len(idx_raw) == count * 40

        prev_key = b""
        checked_samples = 0
        file_size = vpak_path.stat().st_size
        for i in range(count):
            name_off, name_len, flags, data_off, data_len, m0, m1, m2, m3, m4, m5, extra = struct.unpack_from(
                "<IHHQIHHHHHHQ", idx_raw, i * 40
            )
            key_b = pool[name_off : name_off + name_len]
            assert key_b > prev_key, f"键名未严格升序或重复: {key_b} <= {prev_key}"
            prev_key = key_b
            if flags & FLAG_EMPTY:
                assert data_off == 0 and data_len == 0
            else:
                assert 24 <= data_off and data_off + data_len <= idx_off
                # 抽检头部特征
                if i < 5 or i == count - 1 or i % max(1, count // 10) == 0:
                    f.seek(data_off)
                    head = f.read(min(12, data_len))
                    if kind == KIND_IMAGE:
                        assert head[:4] == b"RIFF" and head[8:12] == b"WEBP", f"非 WebP 载荷: {key_b}"
                    elif kind == KIND_AUDIO:
                        assert head[:4] == b"OggS", f"非 Ogg 载荷: {key_b}"
                    checked_samples += 1
        assert f.tell() == file_size or idx_off + 4 + pool_len + count * 40 == file_size
    return {"file": vpak_path.name, "entries": count, "checked_samples": checked_samples, "ok": True}


def main():
    parser = argparse.ArgumentParser(description="铁与裸III 离线多线程转码与 VPAK v1 打包管线")
    parser.add_argument("--raw-dir", type=Path, default=DEFAULT_RAW_DIR)
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)
    parser.add_argument("--sample", type=int, default=0, help=">0 时每个包仅抽样 N 条用于秒级冒烟测试")
    parser.add_argument("--webp-quality", type=int, default=90)
    parser.add_argument("--workers", type=int, default=max(2, (os.cpu_count() or 4)))
    parser.add_argument("--skip-movies", action="store_true")
    args = parser.parse_args()

    t_all = time.time()
    args.out_dir.mkdir(parents=True, exist_ok=True)
    print(f"=== 开始构建外置资产 (sample={args.sample}, workers={args.workers}) ===")
    print(f"只读原盘: {args.raw_dir}")
    print(f"输出目录: {args.out_dir}")

    img_stat = build_images(args.raw_dir, args.out_dir, args.sample, args.webp_quality, args.workers)
    audio_stat, bgm_loops = build_audio(args.raw_dir, args.out_dir, args.sample, args.workers)
    script_stat = build_scripts(args.raw_dir, args.out_dir)

    if args.skip_movies:
        movie_stat, movie_list = {"skipped": True}, []
    else:
        movie_stat, movie_list = build_movies(args.raw_dir, args.out_dir, args.sample, args.workers)

    # 写出 manifest.json
    movie_map = {}
    for m in movie_list:
        movie_map[m["orig_name"]] = m
        movie_map[m["orig_stem"]] = m
        movie_map[f"movie/{m['orig_name']}"] = m

    manifest = {
        "schema_version": 1,
        "vpak_version": VPAK_VERSION,
        "sample_mode": args.sample > 0,
        "canvas": {"width": 1280, "height": 720},
        "packs": {
            "images": img_stat,
            "audio": audio_stat,
            "scripts": script_stat,
            "movies": movie_stat,
        },
        "bgm_loops": bgm_loops,
        "movies": movie_list,
        "movie_lookup": {k: v["id"] for k, v in movie_map.items()},
    }
    manifest_path = args.out_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")

    # 独立校验三个 VPAK 文件
    v_img = verify_vpak(args.out_dir / "img.vpak", KIND_IMAGE)
    v_aud = verify_vpak(args.out_dir / "audio.vpak", KIND_AUDIO)
    v_scr = verify_vpak(args.out_dir / "scripts.vpak", KIND_SCRIPT)

    total_bytes = (
        img_stat["size_bytes"]
        + audio_stat["size_bytes"]
        + script_stat["size_bytes"]
        + movie_stat.get("total_mp4_bytes", 0)
    )
    print("=== 校验全绿 ===")
    print(f"VPAK 校验: {v_img}, {v_aud}, {v_scr}")
    print(f"手机端核心资产总计 (img+audio+scripts+movies): {total_bytes / 1048576:.2f} MB | 总耗时: {time.time() - t_all:.1f}s")


if __name__ == "__main__":
    main()
