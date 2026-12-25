#!/usr/bin/env bash
# 获取媒体兼容层依赖源码（仅在缺失时克隆）。
# 可通过 FFMPEG_REPO / OPENH264_REPO / AOM_REPO 覆盖默认官方仓库。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
THIRD="$SCRIPT_DIR/third_party"
FFMPEG_REPO="${FFMPEG_REPO:-https://github.com/FFmpeg/FFmpeg.git}"
FFMPEG_TAG="${FFMPEG_TAG:-n7.1.5}"
OPENH264_REPO="${OPENH264_REPO:-https://github.com/cisco/openh264.git}"
OPENH264_TAG="${OPENH264_TAG:-v2.6.0}"
AOM_REPO="${AOM_REPO:-https://aomedia.googlesource.com/aom}"
AOM_TAG="${AOM_TAG:-v3.9.1}"

mkdir -p "$THIRD"

if [[ ! -f "$THIRD/ffmpeg/configure" ]]; then
  echo "==> 克隆 FFmpeg $FFMPEG_TAG"
  git clone --depth 1 --branch "$FFMPEG_TAG" "$FFMPEG_REPO" "$THIRD/ffmpeg"
else
  echo "==> FFmpeg 已存在，跳过"
fi

if [[ ! -f "$THIRD/openh264/CMakeLists.txt" ]]; then
  echo "==> 克隆 openh264 $OPENH264_TAG"
  git clone --depth 1 --branch "$OPENH264_TAG" "$OPENH264_REPO" "$THIRD/openh264"
else
  echo "==> openh264 已存在，跳过"
fi

if [[ ! -f "$THIRD/aom/CMakeLists.txt" ]]; then
  echo "==> 克隆 libaom $AOM_TAG"
  git clone --depth 1 --branch "$AOM_TAG" "$AOM_REPO" "$THIRD/aom"
else
  echo "==> libaom 已存在，跳过"
fi

echo "源码已就绪: $THIRD"
