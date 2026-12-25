#!/usr/bin/env bash
# 交叉编译 libopenh264（BSD，Meson 构建）供 FFmpeg 的 H.264 编码使用。
# 用法：ABI=arm64-v8a ./build_openh264_ohos.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPENH264_SRC="${OPENH264_SRC:-$SCRIPT_DIR/third_party/openh264}"
ABI="${ABI:-arm64-v8a}"
CROSS_FILE="$SCRIPT_DIR/toolchains/$ABI.ini"
BUILD_DIR="$SCRIPT_DIR/build/openh264/$ABI"
PREFIX="$SCRIPT_DIR/prebuilt/$ABI/openh264"

if [[ ! -d "$OPENH264_SRC" ]]; then
  echo "未找到 openh264 源码: $OPENH264_SRC（先执行 fetch_sources.sh）" >&2
  exit 1
fi
if [[ ! -f "$CROSS_FILE" ]]; then
  echo "未找到交叉编译配置: $CROSS_FILE" >&2
  exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$PREFIX" "$SCRIPT_DIR/libs/$ABI"

meson setup "$BUILD_DIR" "$OPENH264_SRC" \
  --cross-file "$CROSS_FILE" \
  --default-library=static \
  --buildtype=release \
  -Dtests=disabled \
  --prefix "$PREFIX"

meson compile -C "$BUILD_DIR"
meson install -C "$BUILD_DIR"

cp -f "$PREFIX/lib/"*.a "$SCRIPT_DIR/libs/$ABI/"
echo "libopenh264 ($ABI) 已输出到 $SCRIPT_DIR/libs/$ABI"
