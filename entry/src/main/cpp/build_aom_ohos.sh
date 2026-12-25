#!/usr/bin/env bash
# 交叉编译 libaom（BSD）供 FFmpeg 的 AV1 解码使用。
# 用法：ABI=arm64-v8a ./build_aom_ohos.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVECO_HOME="${DEVECO_HOME:-C:/Program Files/Huawei/DevEco Studio}"
NDK="${OHOS_NDK:-$DEVECO_HOME/sdk/default/openharmony/native}"
NDK_SHORT="/c/PROGRA~1/Huawei/DEVECO~1/sdk/default/OPENHA~1/native"
if [[ ! -d "$NDK_SHORT" ]]; then NDK_SHORT="$NDK"; fi
AOM_SRC="${AOM_SRC:-$SCRIPT_DIR/third_party/aom}"
ABI="${ABI:-arm64-v8a}"

if [[ ! -f "$AOM_SRC/CMakeLists.txt" ]]; then
  echo "未找到 libaom 源码: $AOM_SRC（先执行 fetch_sources.sh）" >&2
  exit 1
fi

case "$ABI" in
  arm64-v8a)
    TARGET="aarch64-linux-ohos"
    CMAKE_PROCESSOR="aarch64"
    ;;
  x86_64)
    TARGET="x86_64-linux-ohos"
    CMAKE_PROCESSOR="x86_64"
    ;;
  *)
    echo "不支持的 ABI: $ABI" >&2
    exit 1
    ;;
esac

CC="$NDK_SHORT/llvm/bin/clang.exe"
CXX="$NDK_SHORT/llvm/bin/clang++.exe"
AR="$NDK_SHORT/llvm/bin/llvm-ar.exe"
RANLIB="$NDK_SHORT/llvm/bin/llvm-ranlib.exe"
STRIP="$NDK_SHORT/llvm/bin/llvm-strip.exe"
SYSROOT="$NDK_SHORT/sysroot"
BASE_FLAGS="-fPIC -target $TARGET -D__MUSL__"
LINK_FLAGS="-target $TARGET"
CMAKE="${CMAKE_BIN:-$NDK_SHORT/build-tools/cmake/bin/cmake.exe}"
NINJA="${NINJA_BIN:-$NDK_SHORT/build-tools/cmake/bin/ninja.exe}"
BUILD_DIR="$SCRIPT_DIR/build/aom/$ABI"
PREFIX="$SCRIPT_DIR/prebuilt/$ABI/aom"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$PREFIX" "$SCRIPT_DIR/libs/$ABI"

"$CMAKE" -S "$AOM_SRC" -B "$BUILD_DIR" -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$NINJA" \
  -DCMAKE_SYSTEM_NAME=Linux \
  -DCMAKE_SYSTEM_PROCESSOR="$CMAKE_PROCESSOR" \
  -DCMAKE_C_COMPILER="$CC" \
  -DCMAKE_CXX_COMPILER="$CXX" \
  -DCMAKE_AR="$AR" \
  -DCMAKE_RANLIB="$RANLIB" \
  -DCMAKE_STRIP="$STRIP" \
  -DCMAKE_SYSROOT="$SYSROOT" \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DCMAKE_C_FLAGS="$BASE_FLAGS" \
  -DCMAKE_CXX_FLAGS="$BASE_FLAGS" \
  -DCMAKE_EXE_LINKER_FLAGS="$LINK_FLAGS" \
  -DCMAKE_SHARED_LINKER_FLAGS="$LINK_FLAGS" \
  -DAOM_TARGET_CPU=generic \
  -DCONFIG_AV1_ENCODER=1 \
  -DCONFIG_AV1_DECODER=1 \
  -DCONFIG_PIC=1 \
  -DENABLE_DOCS=0 \
  -DENABLE_EXAMPLES=0 \
  -DENABLE_TOOLS=0 \
  -DENABLE_TESTS=0 \
  -DBUILD_SHARED_LIBS=0

"$CMAKE" --build "$BUILD_DIR" --parallel
"$CMAKE" --install "$BUILD_DIR"

cp -f "$PREFIX/lib/"*.a "$SCRIPT_DIR/libs/$ABI/"
echo "libaom ($ABI) 已输出到 $SCRIPT_DIR/libs/$ABI"
