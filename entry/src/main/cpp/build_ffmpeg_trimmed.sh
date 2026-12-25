#!/usr/bin/env bash
# 交叉编译 FFmpeg（LGPL，静态库）供媒体预览兼容层使用。
# 前置：build_openh264_ohos.sh、build_aom_ohos.sh 已生成对应 ABI 的静态库。
# 用法：ABI=arm64-v8a ./build_ffmpeg_trimmed.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVECO_HOME="${DEVECO_HOME:-C:/Program Files/Huawei/DevEco Studio}"
NDK="${OHOS_NDK:-$DEVECO_HOME/sdk/default/openharmony/native}"
FFMPEG_SRC="${FFMPEG_SRC:-$SCRIPT_DIR/third_party/ffmpeg}"
ABI="${ABI:-arm64-v8a}"

if [[ ! -f "$FFMPEG_SRC/configure" ]]; then
  echo "未找到 FFmpeg 源码: $FFMPEG_SRC（先执行 fetch_sources.sh）" >&2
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
    echo "不支持的 ABI: $ABI" >&2
    exit 1
    ;;
esac

CC="$NDK/llvm/bin/${TARGET_TRIPLE}-clang"
CXX="$NDK/llvm/bin/${TARGET_TRIPLE}-clang++"
AR="$NDK/llvm/bin/llvm-ar"
RANLIB="$NDK/llvm/bin/llvm-ranlib"
STRIP="$NDK/llvm/bin/llvm-strip"
SYSROOT="$NDK/sysroot"
OPENH264_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/openh264"
AOM_PREFIX="$SCRIPT_DIR/prebuilt/$ABI/aom"
PREFIX="$SCRIPT_DIR/prebuilt/$ABI/ffmpeg"
BUILD_DIR="$SCRIPT_DIR/build/ffmpeg/$ABI"

if [[ ! -f "$OPENH264_PREFIX/lib/libopenh264.a" ]]; then
  echo "缺少 libopenh264.a（ABI=$ABI），先执行 build_openh264_ohos.sh" >&2
  exit 1
fi
if [[ ! -f "$AOM_PREFIX/lib/libaom.a" ]]; then
  echo "缺少 libaom.a（ABI=$ABI），先执行 build_aom_ohos.sh" >&2
  exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$PREFIX" "$SCRIPT_DIR/include" "$SCRIPT_DIR/libs/$ABI"

export PKG_CONFIG_PATH="$AOM_PREFIX/lib/pkgconfig:$OPENH264_PREFIX/lib/pkgconfig:${PKG_CONFIG_PATH:-}"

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
  --disable-asm
  --disable-everything
  --enable-protocol=file,http,tcp
  --enable-demuxer=mov,matroska,avi,asf,flv,mpegts,mpegps,mp3,wav,flac,ogg,aac,rm
  --enable-decoder=h264,hevc,mpeg4,mpeg2video,msmpeg4v2,msmpeg4v3,vp8,vp9,wmv3,vc1,prores,dnxhd,mjpeg,h263,rv40,theora,cinepak,svq3,huffyuv,ffv1,utvideo,av1,libaom_av1,mp3,mp2,aac,ac3,eac3,dts,truehd,mlp,flac,vorbis,opus,alac,ape,wmav1,wmav2,wmapro,wmalossless,cook,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_u8,pcm_alaw,pcm_mulaw
  --enable-parser=h264,hevc,mpeg4video,mpegvideo,vp8,vp9,aac,ac3,flac,vorbis,opus,mpegaudio,mjpeg,h263,rv40,theora
  --enable-encoder=aac,libopenh264
  --enable-muxer=mp4,mov,ipod
  --enable-bsf=aac_adtstoasc,h264_mp4toannexb,extract_extradata,dump_extra
  --enable-libopenh264
  --enable-libaom
  --extra-cflags="-fPIC -I$OPENH264_PREFIX/include -I$AOM_PREFIX/include"
  --extra-cxxflags="-fPIC"
  --extra-ldflags="-L$OPENH264_PREFIX/lib -L$AOM_PREFIX/lib -L$NDK/llvm/lib/$TARGET_TRIPLE"
  --extra-libs="-lc++_shared"
)

cd "$BUILD_DIR"
"$FFMPEG_SRC/configure" "${CONFIGURE_FLAGS[@]}"
make -j"$(nproc 2>/dev/null || echo 4)"
make install

cp -rf "$PREFIX/include/"* "$SCRIPT_DIR/include/"
cp -f "$PREFIX/lib/"*.a "$SCRIPT_DIR/libs/$ABI/"

echo "FFmpeg ($ABI) 已输出："
echo "  头文件: $SCRIPT_DIR/include"
echo "  静态库: $SCRIPT_DIR/libs/$ABI"
