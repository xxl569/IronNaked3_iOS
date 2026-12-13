//! iOS 目标交叉编译时自动内联编译 Objective-C `AVPlayerItemVideoOutput` 硬解桥接。

fn main() {
    println!("cargo:rerun-if-changed=ios/iron_av_video.m");
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if target_os == "ios" {
        cc::Build::new()
            .file("ios/iron_av_video.m")
            .flag("-fobjc-arc")
            .flag("-O2")
            .compile("iron_av_video");

        println!("cargo:rustc-link-lib=framework=AVFoundation");
        println!("cargo:rustc-link-lib=framework=CoreVideo");
        println!("cargo:rustc-link-lib=framework=CoreMedia");
        println!("cargo:rustc-link-lib=framework=Foundation");
        println!("cargo:rustc-link-lib=framework=QuartzCore");
    }
}
