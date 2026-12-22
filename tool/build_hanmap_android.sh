#!/usr/bin/env bash
# 一键重建 hanmap Rust crate 的 Android arm64-v8a 动态库。
# 工具链全部放在 D 盘，绝不写 C 盘。
# 用法：  bash D:/NovelApp/tool/build_hanmap_android.sh
set -euo pipefail

export RUSTUP_HOME="D:\\KazumiDev\\rustup"
export CARGO_HOME="D:\\KazumiDev\\cargo"
export CARGO_TARGET_DIR="D:\\KazumiDev\\cargo-target"
export PATH="/d/KazumiDev/cargo/bin:$PATH"

NDK_BIN="/d/android-sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/windows-x86_64/bin"
CRATE_DIR="/d/NovelApp/tool/hanmap_rs"
SO_SRC="/d/KazumiDev/cargo-target/aarch64-linux-android/release/libhanmap.so"
JNI_DIR="/d/NovelApp/android/app/src/main/jniLibs/arm64-v8a"
SO_DST="$JNI_DIR/libhanmap.so"

# 1. 确保 target 已安装（幂等）
rustup target add aarch64-linux-android

# 2. 编译
cd "$CRATE_DIR"
cargo build --release --target aarch64-linux-android

# 3. 复制到 Flutter 工程
mkdir -p "$JNI_DIR"
cp "$SO_SRC" "$SO_DST"

# 3.5 strip 符号表。
#
# 不 strip 时 ~2.89MB，strip 后 ~2.33MB（省 560KB）—— 增量几乎全是
# `regex` 的 Unicode 属性表（`\p{Han}` / `\s` / 大小写折叠），这些是
# 书源 cleanTxt 的常用写法，关掉 unicode 特性会让它们全部编译失败、
# 整条 native 降级，所以只能靠 strip 压，不能靠裁特性。
#
# `--strip-unneeded` 只删局部符号，`han_*` 这些 GLOBAL FUNC 全部保留
# （下面第 4 步会数一遍确认）。
"$NDK_BIN/llvm-strip.exe" --strip-unneeded "$SO_DST"

# 4. 验证
echo "=== llvm-readelf -h ==="
"$NDK_BIN/llvm-readelf.exe" -h "$SO_DST" | grep -E "Machine|Class|Type:"
echo "=== exported han_* symbols ==="
"$NDK_BIN/llvm-readelf.exe" --dyn-syms "$SO_DST" | grep -E "han_"

echo "OK -> $SO_DST ($(stat -c '%s' "$SO_DST") bytes)"
