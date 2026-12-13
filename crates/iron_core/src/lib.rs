//! 《鉄と裸III -東方動乱 女神失墜-》纯 Rust 核心引擎（零 Godot 依赖）。

pub mod compositor;
pub mod script;
pub mod tables;
pub mod vm;
pub mod vpak;

use thiserror::Error;

/// 引擎统一错误类型。
#[derive(Debug, Error)]
pub enum IronError {
    #[error("I/O 错误: {0}")]
    Io(#[from] std::io::Error),

    #[error("容器格式错误: {0}")]
    InvalidVpak(String),

    #[error("资产未找到: {0}")]
    NotFound(String),

    #[error("脚本解析错误 ({script}#{pc}): {msg}")]
    ScriptParse {
        script: String,
        pc: usize,
        msg: String,
    },

    #[error("图像解码错误 ({key}): {msg}")]
    ImageDecode { key: String, msg: String },

    #[error("序列化错误: {0}")]
    Serde(#[from] serde_json::Error),
}

pub type IronResult<T> = Result<T, IronError>;
