#!/usr/bin/env bash
# Build full LGPL FFmpeg for OHOS with all key external libraries.
# Prereq: ./build_external_deps_ohos.sh first.
# Usage: ABI=arm64-v8a ./build_ffmpeg_ohos.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVECO_HOME="${DEVECO_HOME:-C:/Program Files/Huawei/DevEco Studio}"
NDK="${OHOS_NDK:-$DEVECO_HOME/sdk/default/openharmony/native}"
NDK_SHORT="/c/PROGRA~1/Huawei/DEVECO~1/sdk/default/OPENHA~1/native"
if [[ ! -d "$NDK_SHORT" ]]; then
  NDK_SHORT="$NDK"
fi
FFMPEG_SRC="${FFMPEG_SRC:-$SCRIPT_DIR/third_party/ffmpeg}"
ABI="${ABI:-arm64-v8a}"

if [[ ! -f "$FFMPEG_SRC/configure" ]]; then
  echo "FFmpeg source not found: $FFMPEG_SRC (run fetch_sources.sh)" >&2
  exit 1
fi

case "$ABI" in
  arm64-v8a)
    TARGET_TRIPLE="aarch64-unknown-linux-ohos"
    FF_ARCH="aarch64"
    FF_CPU="armv8-a"
    ;;
  x86_64)
    TARGET_TRIPLE="x86_64-unknown-linux-ohos"
    FF_ARCH="x86_64"
    FF_CPU="x86-64"
    ;;
  *)
    echo "unsupported ABI: $ABI" >&2
    exit 1
    ;;
esac

CC="$NDK_SHORT/llvm/bin/${TARGET_TRIPLE}-clang"
CXX="$NDK_SHORT/llvm/bin/${TARGET_TRIPLE}-clang++"
AR="$NDK_SHORT/llvm/bin/llvm-ar"
RANLIB="$NDK_SHORT/llvm/bin/llvm-ranlib"
STRIP="$NDK_SHORT/llvm/bin/llvm-strip"
SYSROOT="$NDK_SHORT/sysroot"
OPENH264_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/openh264"
AOM_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/aom"
VPX_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/vpx"
LAME_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/lame"
OGG_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/ogg"
VORBIS_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/vorbis"
KVAZAAR_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/kvazaar"
PKG_CONFIG_DIR="$SCRIPT_DIR/prebuilt/$ABI/pkgconfig"
PREFIX="$SCRIPT_DIR/prebuilt/$ABI/ffmpeg"
BUILD_DIR="$SCRIPT_DIR/build/ffmpeg/$ABI"

for lib in "$OPENH264_PREFIX/lib/libopenh264.a" "$AOM_PREFIX/lib/libaom.a" \
  "$VPX_PREFIX/lib/libvpx.a" "$LAME_PREFIX/lib/libmp3lame.a" \
  "$OGG_PREFIX/lib/libogg.a" "$VORBIS_PREFIX/lib/libvorbis.a" \
  "$KVAZAAR_PREFIX/lib/libkvazaar.a"; do
  if [[ ! -f "$lib" ]]; then
    echo "missing $lib (run build_external_deps_ohos.sh $ABI)" >&2
    exit 1
  fi
done

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$PREFIX" "$SCRIPT_DIR/include" "$SCRIPT_DIR/libs/$ABI"

export PKG_CONFIG_PATH="$PKG_CONFIG_DIR:$OPENH264_PREFIX/lib/pkgconfig:$AOM_PREFIX/lib/pkgconfig:$VPX_PREFIX/lib/pkgconfig:$LAME_PREFIX/lib/pkgconfig:$OGG_PREFIX/lib/pkgconfig:$VORBIS_PREFIX/lib/pkgconfig:$KVAZAAR_PREFIX/lib/pkgconfig:${PKG_CONFIG_PATH:-}"

CONFIGURE_FLAGS=(
  --prefix="$PREFIX"
  --target-os=linux
  --arch="$FF_ARCH"
  --cpu="$FF_CPU"
  --cc="$CC"
  --cxx="$CXX"
  --ar="$AR"
  --ranlib="$RANLIB"
  --strip="$STRIP"
  --sysroot="$SYSROOT"
  --enable-cross-compile
  --disable-shared
  --enable-static
  --enable-pic
  --disable-programs
  --disable-doc
  --disable-debug
  --disable-gpl
  --disable-nonfree
  --disable-symver
  --disable-autodetect
  --disable-indevs
  --disable-outdevs
  --disable-hwaccels
  --disable-vaapi
  --disable-vdpau
  --disable-cuda-llvm
  --disable-nvdec
  --disable-nvenc
  --enable-openssl
  --enable-zlib
  --enable-libopenh264
  --enable-libkvazaar
  --enable-libvpx
  --enable-libmp3lame
  --enable-libopus
  --enable-libvorbis
  --enable-libaom
  --enable-libdav1d
  --extra-cflags="-fPIC -I$OPENH264_PREFIX/include -I$AOM_PREFIX/include -I$VPX_PREFIX/include -I$LAME_PREFIX/include -I$OGG_PREFIX/include -I$VORBIS_PREFIX/include -I$KVAZAAR_PREFIX/include"
  --extra-cxxflags="-fPIC"
  --extra-ldflags="-L$OPENH264_PREFIX/lib -L$AOM_PREFIX/lib -L$VPX_PREFIX/lib -L$LAME_PREFIX/lib -L$OGG_PREFIX/lib -L$VORBIS_PREFIX/lib -L$KVAZAAR_PREFIX/lib -L$NDK_SHORT/llvm/lib/$TARGET_TRIPLE"
  --extra-libs="-lc++_shared -lpthread -lm -ldl"
)

if [[ "${DISABLE_ASM:-0}" == "1" ]]; then
  CONFIGURE_FLAGS+=(--disable-asm)
fi

cd "$BUILD_DIR"
"$FFMPEG_SRC/configure" "${CONFIGURE_FLAGS[@]}"
make -j"$(nproc 2>/dev/null || echo 4)"
make install

cp -rf "$PREFIX/include/"* "$SCRIPT_DIR/include/"
cp -f "$PREFIX/lib/"*.a "$SCRIPT_DIR/libs/$ABI/"

echo "FFmpeg ($ABI) full build ready:"
echo "  headers: $SCRIPT_DIR/include"
echo "  static libs: $SCRIPT_DIR/libs/$ABI"
