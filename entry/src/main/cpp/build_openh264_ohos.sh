#!/usr/bin/env bash
# 交叉编译 libopenh264（BSD，Meson 构建）供 FFmpeg 的 H.264 编码使用。
# 用法：ABI=arm64-v8a ./build_openh264_ohos.sh
# 前置：已执行 fetch_sources.sh；已安装 meson 并加入 PATH；可通过 OHOS_NDK 指定 NDK 路径。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVECO_HOME="${DEVECO_HOME:-C:/Program Files/Huawei/DevEco Studio}"
NDK="${OHOS_NDK:-$DEVECO_HOME/sdk/default/openharmony/native}"
OPENH264_SRC="${OPENH264_SRC:-$SCRIPT_DIR/third_party/openh264}"
ABI="${ABI:-arm64-v8a}"
BUILD_DIR="$SCRIPT_DIR/build/openh264/$ABI"
PREFIX="$SCRIPT_DIR/prebuilt/$ABI/openh264"

case "$ABI" in
  arm64-v8a)
    TARGET_TRIPLE="aarch64-unknown-linux-ohos"
    MESON_CPU_FAMILY="aarch64"
    MESON_CPU="aarch64"
    ;;
  x86_64)
    TARGET_TRIPLE="x86_64-unknown-linux-ohos"
    MESON_CPU_FAMILY="x86_64"
    MESON_CPU="x86_64"
    ;;
  *)
    echo "不支持的 ABI: $ABI" >&2
    exit 1
    ;;
esac

if [[ ! -d "$OPENH264_SRC" ]]; then
  echo "未找到 openh264 源码: $OPENH264_SRC（先执行 fetch_sources.sh）" >&2
  exit 1
fi
if ! command -v meson >/dev/null 2>&1; then
  echo "未找到 meson，请先安装 Meson 并加入 PATH（例如 pip install meson / 系统包管理器）" >&2
  exit 1
fi

CROSS_DIR="$SCRIPT_DIR/build/cross"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$PREFIX" "$SCRIPT_DIR/libs/$ABI" "$CROSS_DIR"

CROSS_FILE="$CROSS_DIR/openh264-$ABI.ini"
cat > "$CROSS_FILE" <<EOF
[binaries]
c = '$NDK/llvm/bin/clang.exe'
cpp = '$NDK/llvm/bin/clang++.exe'
ar = '$NDK/llvm/bin/llvm-ar.exe'
strip = '$NDK/llvm/bin/llvm-strip.exe'
ranlib = '$NDK/llvm/bin/llvm-ranlib.exe'

[host_machine]
system = 'linux'
cpu_family = '$MESON_CPU_FAMILY'
cpu = '$MESON_CPU'
endian = 'little'

[built-in options]
c_args = ['--target=$TARGET_TRIPLE', '--sysroot=$NDK/sysroot', '-D__MUSL__', '-fPIC', '-O2']
cpp_args = ['--target=$TARGET_TRIPLE', '--sysroot=$NDK/sysroot', '-D__MUSL__', '-fPIC', '-O2']
c_link_args = ['--target=$TARGET_TRIPLE', '--sysroot=$NDK/sysroot', '-fuse-ld=lld', '-L$NDK/llvm/lib/$TARGET_TRIPLE']
cpp_link_args = ['--target=$TARGET_TRIPLE', '--sysroot=$NDK/sysroot', '-fuse-ld=lld', '-L$NDK/llvm/lib/$TARGET_TRIPLE']
EOF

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
