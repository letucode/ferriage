#!/usr/bin/env bash
# Build LGPL-compatible external codec libraries for OHOS.
# Usage: ./build_external_deps_ohos.sh [arm64-v8a|x86_64|both]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVECO_HOME="${DEVECO_HOME:-C:/Program Files/Huawei/DevEco Studio}"
NDK="${OHOS_NDK:-$DEVECO_HOME/sdk/default/openharmony/native}"
NDK_SHORT="/c/PROGRA~1/Huawei/DEVECO~1/sdk/default/OPENHA~1/native"
if [[ ! -d "$NDK_SHORT" ]]; then
  NDK_SHORT="$NDK"
fi
THIRD="$SCRIPT_DIR/third_party"
DL="$THIRD/downloads"
mkdir -p "$DL"

ABI_ARG="${1:-both}"
if [[ "$ABI_ARG" == "both" ]]; then
  ABIS=(arm64-v8a x86_64)
else
  ABIS=("$ABI_ARG")
fi

fetch() {
  local url="$1" name="$2"
  if [[ ! -f "$DL/$name" ]]; then
    echo "==> download $name"
    curl -L --fail --retry 3 --connect-timeout 30 -o "$DL/$name" "$url"
  fi
}

prepare_sources() {
  fetch "https://github.com/webmproject/libvpx/archive/refs/tags/v1.14.1.tar.gz" "libvpx-1.14.1.tar.gz"
  fetch "https://downloads.sourceforge.net/project/lame/lame/3.100/lame-3.100.tar.gz" "lame-3.100.tar.gz"
  fetch "https://downloads.xiph.org/releases/ogg/libogg-1.3.5.tar.gz" "libogg-1.3.5.tar.gz"
  fetch "https://downloads.xiph.org/releases/vorbis/libvorbis-1.3.7.tar.gz" "libvorbis-1.3.7.tar.gz"
  fetch "https://github.com/ultravideo/kvazaar/archive/refs/tags/v2.3.1.tar.gz" "kvazaar-2.3.1.tar.gz"

  local pairs=(
    "libvpx-1.14.1.tar.gz:vpx"
    "lame-3.100.tar.gz:lame"
    "libogg-1.3.5.tar.gz:ogg"
    "libvorbis-1.3.7.tar.gz:vorbis"
    "kvazaar-2.3.1.tar.gz:kvazaar"
  )
  for pair in "${pairs[@]}"; do
    local archive="${pair%%:*}" dir="${pair##*:}"
    if [[ ! -d "$THIRD/$dir" ]]; then
      echo "==> extract $archive"
      mkdir -p "$THIRD/$dir"
      tar -xzf "$DL/$archive" -C "$THIRD/$dir" --strip-components=1
    fi
  done
}

setup_abi() {
  ABI="$1"
  case "$ABI" in
    arm64-v8a)
      TARGET_TRIPLE="aarch64-unknown-linux-ohos"
      VPX_TARGET="arm64-linux-gcc"
      HOST="aarch64-linux"
      TOOLCHAIN="$SCRIPT_DIR/toolchains/ohos-arm64.cmake"
      ;;
    x86_64)
      TARGET_TRIPLE="x86_64-unknown-linux-ohos"
      VPX_TARGET="x86_64-linux-gcc"
      HOST="x86_64-linux"
      TOOLCHAIN="$SCRIPT_DIR/toolchains/ohos-x86_64.cmake"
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
  SYSROOT="$NDK/sysroot"
  CFLAGS="-fPIC -O2"
  CXXFLAGS="$CFLAGS"
  LDFLAGS="-fuse-ld=lld"
  PKG_ROOT="$SCRIPT_DIR/prebuilt/$ABI"
  mkdir -p "$PKG_ROOT"
}

build_vpx() {
  local prefix="$PKG_ROOT/vpx"
  if [[ -f "$prefix/lib/libvpx.a" ]]; then
    echo "==> vpx $ABI already built"
    return
  fi
  local src="$THIRD/vpx"
  local build="$SCRIPT_DIR/build/vpx/$ABI"
  mkdir -p "$(dirname "$build")"
  rm -rf "$build"
  cp -r "$src" "$build"
  find "$build" \( -name Makefile.in -o -name aclocal.m4 -o -name configure -o -name config.h.in \) -exec touch {} +
  cd "$build"
  CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" LDFLAGS="$LDFLAGS" \
  ./configure \
    --target="$VPX_TARGET" \
    --prefix="$prefix" \
    --disable-shared --enable-static \
    --disable-examples --disable-tools --disable-docs --disable-unit-tests \
    --enable-vp8 --enable-vp9 --enable-vp9-highbitdepth --enable-pic \
    --extra-cflags="$CFLAGS" --extra-cxxflags="$CXXFLAGS"
  make -j"$(nproc 2>/dev/null || echo 4)"
  make install
  cd "$SCRIPT_DIR"
}

build_lame() {
  local prefix="$PKG_ROOT/lame"
  if [[ -f "$prefix/lib/libmp3lame.a" ]]; then
    echo "==> lame $ABI already built"
    return
  fi
  local src="$THIRD/lame"
  local build="$SCRIPT_DIR/build/lame/$ABI"
  mkdir -p "$(dirname "$build")"
  rm -rf "$build"
  cp -r "$src" "$build"
  find "$build" \( -name Makefile.in -o -name aclocal.m4 -o -name configure -o -name config.h.in \) -exec touch {} +
  cd "$build"
  CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" \
  ./configure \
    --prefix="$prefix" --host="$HOST" \
    --disable-shared --enable-static --disable-frontend --with-pic \
    CFLAGS="$CFLAGS" CXXFLAGS="$CXXFLAGS" LDFLAGS="$LDFLAGS"
  make -j"$(nproc 2>/dev/null || echo 4)"
  make install
  cd "$SCRIPT_DIR"
}

build_ogg() {
  local prefix="$PKG_ROOT/ogg"
  if [[ -f "$prefix/lib/libogg.a" ]]; then
    echo "==> ogg $ABI already built"
    return
  fi
  local src="$THIRD/ogg"
  local build="$SCRIPT_DIR/build/ogg/$ABI"
  mkdir -p "$(dirname "$build")"
  rm -rf "$build"
  cp -r "$src" "$build"
  find "$build" \( -name Makefile.in -o -name aclocal.m4 -o -name configure -o -name config.h.in \) -exec touch {} +
  cd "$build"
  CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" \
  ./configure \
    --prefix="$prefix" --host="$HOST" \
    --disable-shared --enable-static --with-pic \
    CFLAGS="$CFLAGS" CXXFLAGS="$CXXFLAGS" LDFLAGS="$LDFLAGS"
  make -j"$(nproc 2>/dev/null || echo 4)"
  make install
  cd "$SCRIPT_DIR"
}

build_vorbis() {
  local prefix="$PKG_ROOT/vorbis"
  local ogg_prefix="$PKG_ROOT/ogg"
  if [[ -f "$prefix/lib/libvorbis.a" ]]; then
    echo "==> vorbis $ABI already built"
    return
  fi
  local src="$THIRD/vorbis"
  local build="$SCRIPT_DIR/build/vorbis/$ABI"
  mkdir -p "$(dirname "$build")"
  rm -rf "$build"
  cp -r "$src" "$build"
  find "$build" \( -name Makefile.in -o -name aclocal.m4 -o -name configure -o -name config.h.in \) -exec touch {} +
  cd "$build"
  PKG_CONFIG_PATH="$ogg_prefix/lib/pkgconfig" \
  CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" \
  ./configure \
    --prefix="$prefix" --host="$HOST" --with-ogg="$ogg_prefix" \
    --disable-shared --enable-static --with-pic \
    CFLAGS="$CFLAGS -I$ogg_prefix/include" CXXFLAGS="$CXXFLAGS -I$ogg_prefix/include" \
    LDFLAGS="$LDFLAGS -L$ogg_prefix/lib"
  make -j"$(nproc 2>/dev/null || echo 4)"
  make install
  if [[ -f "$prefix/lib/pkgconfig/vorbis.pc" ]]; then
    sed -i 's|^Libs: -L${libdir} -lvorbis|Libs: -L${libdir} -lvorbis -logg|' \
      "$prefix/lib/pkgconfig/vorbis.pc"
  fi
  if [[ -f "$prefix/lib/pkgconfig/vorbisenc.pc" ]]; then
    sed -i 's|^Libs: -L${libdir} -lvorbisenc|Libs: -L${libdir} -lvorbisenc -lvorbis -logg|' \
      "$prefix/lib/pkgconfig/vorbisenc.pc"
  fi
  cd "$SCRIPT_DIR"
}

build_kvazaar() {
  local prefix="$PKG_ROOT/kvazaar"
  if [[ -f "$prefix/lib/libkvazaar.a" ]]; then
    echo "==> kvazaar $ABI already built"
    return
  fi
  local build="$SCRIPT_DIR/build/kvazaar/$ABI"
  mkdir -p "$(dirname "$build")"
  rm -rf "$build"
  cmake -S "$THIRD/kvazaar" -B "$build" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
    -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DBUILD_SHARED_LIBS=OFF \
    -DKVZ_BUILD_APP=OFF \
    -DKVZ_BUILD_TESTS=OFF
  cmake --build "$build" --target install -j "$(nproc 2>/dev/null || echo 4)"
}

stage_universal() {
  local src_root="$SCRIPT_DIR/prebuilt/universal"
  local dst="$PKG_ROOT/pkgconfig"
  mkdir -p "$dst"
  local pairs=(
    "openssl/openssl-$([ "$ABI" = "arm64-v8a" ] && echo arm64 || echo x86_64):openssl"
    "opus/opus-$([ "$ABI" = "arm64-v8a" ] && echo arm64 || echo x86_64):opus"
    "dav1d/dav1d-$([ "$ABI" = "arm64-v8a" ] && echo arm64 || echo x86_64):dav1d"
  )
  for pair in "${pairs[@]}"; do
    local rel="${pair%%:*}" name="${pair##*:}"
    local prefix="$src_root/$rel"
    local pc
    for pc in "$prefix/lib/pkgconfig"/*.pc; do
      [[ -f "$pc" ]] || continue
      local out="$dst/$(basename "$pc")"
      sed -e "s|/Users/runner/work/MRFFToolChainBuildShell/MRFFToolChainBuildShell/build/product/ohos/universal/$rel|$prefix|g" \
        -e "s|^prefix=.*|prefix=$prefix|" \
        -e "s|^exec_prefix=.*|exec_prefix=$prefix|" \
        -e "s|^libdir=.*|libdir=$prefix/lib|" \
        -e "s|^includedir=.*|includedir=$prefix/include|" "$pc" > "$out"
    done
  done
  for dir in "$PKG_ROOT"/*/lib/pkgconfig; do
    [[ -d "$dir" ]] || continue
    cp -f "$dir"/*.pc "$dst/" 2>/dev/null || true
  done
}

prepare_sources
for ABI in "${ABIS[@]}"; do
  setup_abi "$ABI"
  echo "==> building external deps for $ABI"
  build_vpx
  build_lame
  build_ogg
  build_vorbis
  build_kvazaar
  stage_universal
  echo "==> external deps ready for $ABI: $PKG_ROOT"
done

