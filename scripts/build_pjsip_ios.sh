#!/usr/bin/env bash
set -euo pipefail

# Builds OpenCORE AMR-NB/WB + VisualOn AMR-WB encoder + PJSIP 2.18 (arm64, Apple Network.framework TLS)
# and merges all static libraries into vendor/pjsip-ios/lib/libpjsip_all.a.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$ROOT_DIR/build/deps}"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/vendor/pjsip-ios}"
AMR_PREFIX="$WORK_DIR/amr-install"
PJ_PREFIX="$WORK_DIR/pj-install"

OPENCORE_AMR_VER="0.1.6"
VO_AMRWBENC_VER="0.1.3"
PJSIP_VER="2.18"
MIN_IOS="16.0"

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

if [[ -f "$OUT_DIR/lib/libpjsip_all.a" && -f "$OUT_DIR/include/pjsua-lib/pjsua.h" ]]; then
  echo "==> PJSIP bundle already present at $OUT_DIR; skipping build."
  exit 0
fi

mkdir -p "$WORK_DIR" "$AMR_PREFIX" "$PJ_PREFIX" "$OUT_DIR/include" "$OUT_DIR/lib"

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CC="$(xcrun --sdk iphoneos --find clang)"
CXX="$(xcrun --sdk iphoneos --find clang++)"
AR="$(xcrun --sdk iphoneos --find ar)"
RANLIB="$(xcrun --sdk iphoneos --find ranlib)"
LIBTOOL="$(xcrun --sdk iphoneos --find libtool)"

COMMON_FLAGS="-arch arm64 -isysroot $IOS_SDK -miphoneos-version-min=$MIN_IOS -O2"

echo "==> Using iOS SDK: $IOS_SDK"
echo "==> Parallel jobs: $JOBS"

# 1. Build opencore-amr (AMR-NB enc/dec + AMR-WB dec)
if [[ ! -f "$AMR_PREFIX/lib/libopencore-amrnb.a" || ! -f "$AMR_PREFIX/lib/libopencore-amrwb.a" ]]; then
  echo "==> Downloading opencore-amr-${OPENCORE_AMR_VER}..."
  curl -fsSL "https://downloads.sourceforge.net/project/opencore-amr/opencore-amr/opencore-amr-${OPENCORE_AMR_VER}.tar.gz" -o "$WORK_DIR/opencore-amr.tar.gz"
  rm -rf "$WORK_DIR/opencore-amr-${OPENCORE_AMR_VER}"
  tar -xzf "$WORK_DIR/opencore-amr.tar.gz" -C "$WORK_DIR"
  pushd "$WORK_DIR/opencore-amr-${OPENCORE_AMR_VER}" >/dev/null
  CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" \
    CFLAGS="$COMMON_FLAGS" CXXFLAGS="$COMMON_FLAGS" LDFLAGS="$COMMON_FLAGS" \
    ./configure \
      --host=arm-apple-darwin \
      --prefix="$AMR_PREFIX" \
      --enable-static \
      --disable-shared \
      --enable-amrnb-decoder \
      --enable-amrnb-encoder \
      --enable-amrwb-decoder
  make -j"$JOBS"
  make install
  popd >/dev/null
fi

# 2. Build vo-amrwbenc (AMR-WB enc)
if [[ ! -f "$AMR_PREFIX/lib/libvo-amrwbenc.a" ]]; then
  echo "==> Downloading vo-amrwbenc-${VO_AMRWBENC_VER}..."
  curl -fsSL "https://downloads.sourceforge.net/project/opencore-amr/vo-amrwbenc/vo-amrwbenc-${VO_AMRWBENC_VER}.tar.gz" -o "$WORK_DIR/vo-amrwbenc.tar.gz"
  rm -rf "$WORK_DIR/vo-amrwbenc-${VO_AMRWBENC_VER}"
  tar -xzf "$WORK_DIR/vo-amrwbenc.tar.gz" -C "$WORK_DIR"
  pushd "$WORK_DIR/vo-amrwbenc-${VO_AMRWBENC_VER}" >/dev/null
  CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" \
    CFLAGS="$COMMON_FLAGS" CXXFLAGS="$COMMON_FLAGS" LDFLAGS="$COMMON_FLAGS" \
    ./configure \
      --host=arm-apple-darwin \
      --prefix="$AMR_PREFIX" \
      --enable-static \
      --disable-shared \
      --disable-assembly
  make -j"$JOBS"
  make install
  popd >/dev/null
fi

echo "==> AMR libs installed:"
ls -lh "$AMR_PREFIX/lib/"*.a

# 3. Download & build PJSIP 2.18 with CMake + Apple SSL + OpenCORE AMR-NB/WB
if [[ ! -d "$WORK_DIR/pjproject-${PJSIP_VER}" ]]; then
  echo "==> Downloading pjproject-${PJSIP_VER}..."
  curl -fsSL "https://github.com/pjsip/pjproject/archive/refs/tags/${PJSIP_VER}.tar.gz" -o "$WORK_DIR/pjproject.tar.gz"
  tar -xzf "$WORK_DIR/pjproject.tar.gz" -C "$WORK_DIR"
fi

PJ_SRC="$WORK_DIR/pjproject-${PJSIP_VER}"
PJ_BUILD="$WORK_DIR/pj-build"
rm -rf "$PJ_BUILD"
mkdir -p "$PJ_BUILD"

cat > "$PJ_SRC/pjlib/include/pj/config_site.h" <<'EOF'
#define PJ_CONFIG_IPHONE 1
#define PJMEDIA_HAS_VIDEO 0
#define PJMEDIA_HAS_OPENCORE_AMRNB_CODEC 1
#define PJMEDIA_HAS_OPENCORE_AMRWB_CODEC 1
#define PJ_HAS_SSL_SOCK 1
#define PJ_IPHONE_OS_HAS_MULTITASKING_SUPPORT 1
#define PJSIP_MAX_PKT_LEN 8192
#include <pj/config_site_sample.h>
EOF

echo "==> Configuring PJSIP ${PJSIP_VER} (iOS arm64, Apple SSL, OpenCORE AMR-NB/WB)..."
cmake -S "$PJ_SRC" -B "$PJ_BUILD" -G "Unix Makefiles" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="$IOS_SDK" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_IOS" \
  -DCMAKE_INSTALL_PREFIX="$PJ_PREFIX" \
  -DCMAKE_PREFIX_PATH="$AMR_PREFIX" \
  -DCMAKE_FIND_ROOT_PATH="$AMR_PREFIX" \
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_TESTING=OFF \
  -DPJLIB_WITH_SSL=apple \
  -DPJMEDIA_WITH_VIDEO=OFF \
  -DPJMEDIA_WITH_OPENCORE_AMRNB_CODEC=ON \
  -DPJMEDIA_WITH_OPENCORE_AMRWB_CODEC=ON \
  -DPJMEDIA_WITH_OPUS_CODEC=OFF \
  -DPJMEDIA_WITH_SILK_CODEC=OFF \
  -DPJMEDIA_WITH_BCG729_CODEC=OFF \
  -DOpenCoreAMRNB_INCLUDE_DIR="$AMR_PREFIX/include" \
  -DOpenCoreAMRNB_LIBRARY="$AMR_PREFIX/lib/libopencore-amrnb.a" \
  -DOpenCoreAMRWB_INCLUDE_DIR="$AMR_PREFIX/include" \
  -DOpenCoreAMRWB_LIBRARY="$AMR_PREFIX/lib/libopencore-amrwb.a" \
  -DVisualOnAMRWBEnc_INCLUDE_DIR="$AMR_PREFIX/include" \
  -DVisualOnAMRWBEnc_LIBRARY="$AMR_PREFIX/lib/libvo-amrwbenc.a"

echo "==> Checking AMR flags in generated CMakeCache.txt..."
grep -E "PJMEDIA_WITH_OPENCORE_AMR|OpenCoreAMR|VisualOnAMR|PJLIB_WITH_SSL" "$PJ_BUILD/CMakeCache.txt" || true

echo "==> Building PJSIP..."
cmake --build "$PJ_BUILD" -j"$JOBS"
cmake --install "$PJ_BUILD"

# Verify AMR was compiled into libpjmedia-codec.a (redirect nm to file to avoid SIGPIPE under pipefail)
nm "$PJ_PREFIX/lib/libpjmedia-codec.a" > "$WORK_DIR/codec_syms.txt" 2>/dev/null || true
if ! grep -q "pjmedia_codec_opencore_amr" "$WORK_DIR/codec_syms.txt"; then
  echo "ERROR: AMR symbols not found in libpjmedia-codec.a!"
  grep -i "amr" "$WORK_DIR/codec_syms.txt" | head -30 || true
  ls -la "$PJ_PREFIX/lib/"
  exit 1
fi
echo "==> Verified OpenCORE AMR symbols in libpjmedia-codec.a:"
grep "pjmedia_codec_opencore_amr" "$WORK_DIR/codec_syms.txt" | head -10

echo "==> Copying headers to $OUT_DIR/include..."
rm -rf "$OUT_DIR/include"/*
cp -R "$PJ_PREFIX/include/"* "$OUT_DIR/include/"
cp -R "$AMR_PREFIX/include/"* "$OUT_DIR/include/"

echo "==> Checking nested third-party libs:"
find "$PJ_PREFIX/lib" "$AMR_PREFIX/lib" -name "*.a" | sort

echo "==> Merging all static libraries into libpjsip_all.a..."
STATIC_LIBS=()
while IFS= read -r -d '' lib; do
  STATIC_LIBS+=("$lib")
done < <(find "$PJ_PREFIX/lib" "$AMR_PREFIX/lib" -name "*.a" -print0 | sort -z)

echo "Merging ${#STATIC_LIBS[@]} static archives:"
printf '  - %s\n' "${STATIC_LIBS[@]}"

"$LIBTOOL" -static -o "$OUT_DIR/lib/libpjsip_all.a" "${STATIC_LIBS[@]}"
ls -lh "$OUT_DIR/lib/libpjsip_all.a"

echo "==> PJSIP iOS bundle ready at $OUT_DIR"
