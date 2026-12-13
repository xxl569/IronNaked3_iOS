//! VPAK v1 只读容器按需 pread 读取器（严禁大包常驻 mmap，保护 iOS Jetsam 内存水位）。

use crate::{IronError, IronResult};
use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

pub const VPAK_MAGIC: &[u8; 4] = b"VPK1";
pub const VPAK_VERSION: u16 = 1;

pub const KIND_IMAGE: u16 = 1;
pub const KIND_AUDIO: u16 = 2;
pub const KIND_SCRIPT: u16 = 3;

pub const FLAG_EMPTY: u16 = 1 << 0;
pub const FLAG_WEBP: u16 = 1 << 1;
pub const FLAG_OGG: u16 = 1 << 2;
pub const FLAG_HAS_ALPHA: u16 = 1 << 3;

/// VPAK 单条索引元数据（对应磁盘 40 字节定长记录）。
#[derive(Debug, Clone)]
pub struct VpakEntry {
    pub key: String,
    pub flags: u16,
    pub data_off: u64,
    pub data_len: u32,
    pub canvas_w: u16,
    pub canvas_h: u16,
    pub dst_x: u16,
    pub dst_y: u16,
    pub w: u16,
    pub h: u16,
    pub extra: u64,
}

impl VpakEntry {
    #[inline]
    pub fn is_empty(&self) -> bool {
        (self.flags & FLAG_EMPTY) != 0
    }

    #[inline]
    pub fn has_alpha(&self) -> bool {
        (self.flags & FLAG_HAS_ALPHA) != 0
    }
}

/// 跨平台无状态偏移读取（Windows `seek_read` / Unix `read_at`），线程安全且不移动文件游标。
fn pread_exact(file: &File, mut offset: u64, mut buf: &mut [u8]) -> std::io::Result<()> {
    #[cfg(windows)]
    use std::os::windows::fs::FileExt;
    #[cfg(unix)]
    use std::os::unix::fs::FileExt;

    while !buf.is_empty() {
        #[cfg(windows)]
        let n = file.seek_read(buf, offset)?;
        #[cfg(unix)]
        let n = file.read_at(buf, offset)?;
        if n == 0 {
            return Err(std::io::Error::new(
                std::io::ErrorKind::UnexpectedEof,
                "pread 提前遇到文件尾",
            ));
        }
        offset += n as u64;
        buf = &mut buf[n..];
    }
    Ok(())
}

/// VPAK v1 只读挂载器。
pub struct VpakReader {
    path: PathBuf,
    file: File,
    kind: u16,
    entries: Vec<VpakEntry>,
    index_by_key: HashMap<String, usize>,
    /// 仅图像包使用：裸名（去掉 `a/` `b/` `c/` 前缀）-> 索引，按 C > B > A 覆盖。
    bare_lookup: HashMap<String, usize>,
}

impl VpakReader {
    /// 打开并解析 VPAK v1 索引区（仅把紧凑索引驻留内存，不加载数据载荷）。
    pub fn open<P: AsRef<Path>>(path: P) -> IronResult<Self> {
        let path_buf = path.as_ref().to_path_buf();
        let mut file = File::open(&path_buf)?;

        let mut hdr = [0u8; 24];
        file.read_exact(&mut hdr)?;
        if &hdr[0..4] != VPAK_MAGIC {
            return Err(IronError::InvalidVpak(format!(
                "无效魔数: {:?}",
                &hdr[0..4]
            )));
        }
        let version = u16::from_le_bytes([hdr[4], hdr[5]]);
        if version != VPAK_VERSION {
            return Err(IronError::InvalidVpak(format!("不支持版本: {version}")));
        }
        let kind = u16::from_le_bytes([hdr[6], hdr[7]]);
        let entry_count = u32::from_le_bytes([hdr[8], hdr[9], hdr[10], hdr[11]]) as usize;
        let index_offset = u64::from_le_bytes([
            hdr[12], hdr[13], hdr[14], hdr[15], hdr[16], hdr[17], hdr[18], hdr[19],
        ]);

        file.seek(SeekFrom::Start(index_offset))?;
        let mut pool_len_b = [0u8; 4];
        file.read_exact(&mut pool_len_b)?;
        let pool_len = u32::from_le_bytes(pool_len_b) as usize;
        let mut pool = vec![0u8; pool_len];
        file.read_exact(&mut pool)?;

        let mut raw_idx = vec![0u8; entry_count * 40];
        file.read_exact(&mut raw_idx)?;

        let mut entries = Vec::with_capacity(entry_count);
        let mut index_by_key = HashMap::with_capacity(entry_count);
        let mut bare_lookup: HashMap<String, (u64, usize)> = HashMap::new();

        for i in 0..entry_count {
            let b = &raw_idx[i * 40..(i + 1) * 40];
            let name_off = u32::from_le_bytes([b[0], b[1], b[2], b[3]]) as usize;
            let name_len = u16::from_le_bytes([b[4], b[5]]) as usize;
            if name_off + name_len > pool.len() {
                return Err(IronError::InvalidVpak(format!("索引 {i} 键名越界")));
            }
            let key = String::from_utf8(pool[name_off..name_off + name_len].to_vec())
                .map_err(|e| IronError::InvalidVpak(format!("键名非 UTF-8: {e}")))?;

            let flags = u16::from_le_bytes([b[6], b[7]]);
            let data_off = u64::from_le_bytes([
                b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15],
            ]);
            let data_len = u32::from_le_bytes([b[16], b[17], b[18], b[19]]);
            let canvas_w = u16::from_le_bytes([b[20], b[21]]);
            let canvas_h = u16::from_le_bytes([b[22], b[23]]);
            let dst_x = u16::from_le_bytes([b[24], b[25]]);
            let dst_y = u16::from_le_bytes([b[26], b[27]]);
            let w = u16::from_le_bytes([b[28], b[29]]);
            let h = u16::from_le_bytes([b[30], b[31]]);
            let extra = u64::from_le_bytes([
                b[32], b[33], b[34], b[35], b[36], b[37], b[38], b[39],
            ]);

            if kind == KIND_IMAGE {
                if let Some((_, bare)) = key.split_once('/') {
                    // 子包优先级: extra 0=A, 1=B, 2=C，默认按 C > B > A 或保留后插入者
                    let prio = extra;
                    match bare_lookup.get(bare) {
                        Some(&(old_p, _)) if old_p > prio => {}
                        _ => {
                            bare_lookup.insert(bare.to_string(), (prio, i));
                        }
                    }
                }
            }

            index_by_key.insert(key.clone(), i);
            entries.push(VpakEntry {
                key,
                flags,
                data_off,
                data_len,
                canvas_w,
                canvas_h,
                dst_x,
                dst_y,
                w,
                h,
                extra,
            });
        }

        let bare_map = bare_lookup.into_iter().map(|(k, (_, idx))| (k, idx)).collect();
        Ok(Self {
            path: path_buf,
            file,
            kind,
            entries,
            index_by_key,
            bare_lookup: bare_map,
        })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn kind(&self) -> u16 {
        self.kind
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn entries(&self) -> &[VpakEntry] {
        &self.entries
    }

    /// 精确按键名查找（不区分大小写，自动转小写）。
    pub fn get_entry(&self, key: &str) -> Option<&VpakEntry> {
        let lower = key.to_ascii_lowercase();
        if let Some(&idx) = self.index_by_key.get(&lower) {
            return Some(&self.entries[idx]);
        }
        // 非 ASCII 键做完整 Unicode 小写兼容
        let uni_lower = key.to_lowercase();
        self.index_by_key.get(&uni_lower).map(|&idx| &self.entries[idx])
    }

    /// 图像查找：支持带前缀（`a/xxx`）或不带前缀的裸名查找（自动兼容 `.grd` 后缀剥离）。
    pub fn resolve_image_entry(&self, name: &str) -> Option<&VpakEntry> {
        let cleaned = name.trim().trim_end_matches(".grd").trim_end_matches(".GRD");
        if let Some(e) = self.get_entry(cleaned) {
            return Some(e);
        }
        let lower = cleaned.to_lowercase();
        self.bare_lookup.get(&lower).map(|&idx| &self.entries[idx])
    }

    /// 按需 pread 读取条目原始载荷字节。
    pub fn read_entry_bytes(&self, entry: &VpakEntry) -> IronResult<Vec<u8>> {
        if entry.is_empty() || entry.data_len == 0 {
            return Ok(Vec::new());
        }
        let mut buf = vec![0u8; entry.data_len as usize];
        pread_exact(&self.file, entry.data_off, &mut buf)?;
        Ok(buf)
    }

    /// 按键名直接读取原始字节。
    pub fn read_bytes(&self, key: &str) -> IronResult<Vec<u8>> {
        let entry = self
            .get_entry(key)
            .ok_or_else(|| IronError::NotFound(format!("{}: {}", self.path.display(), key)))?;
        self.read_entry_bytes(entry)
    }
}
