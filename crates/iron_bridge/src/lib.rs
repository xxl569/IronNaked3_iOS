//! 《鉄と裸III》Godot 4.3 GDExtension 入口与类注册。

mod engine_node;
#[cfg(target_os = "ios")]
mod ios_video;

use godot::prelude::*;

struct IronExtension;

#[gdextension]
unsafe impl ExtensionLibrary for IronExtension {}
