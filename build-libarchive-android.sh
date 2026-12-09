#!/bin/bash
# build-libarchive-android.sh — libarchive (zip / 7z / rar / rar5 / tar / gz / bz2 / xz) for the fork's
# four Android ABIs, deployed to the app exactly as libnfs / libsmb2 are (imported .so + headers in
# cpp/include). Owner 2026-09-27: archive extract/browse belongs in the NATIVE file engine.
#
# Sources (git, cloned 2026-09-27):
#   libarchive-src  tag v3.8.9      27cbc7827172698143e440801fc0ba39ccb4f1f5  github.com/libarchive/libarchive
#   xz-src          tag v5.8.4      d3e650e63c110e830fd5391e7f8b45df0b91d3da  github.com/tukaani-project/xz
#   bzip2-src       tag bzip2-1.0.8 6a8690fc8d26c815e798c588f796eabe9d684cf0  gitlab.com/bzip2/bzip2
#
# liblzma (7z LZMA/LZMA2, .xz) and libbz2 (.bz2, 7z BZip2) are built STATIC and linked INTO
# libarchive.so, so the app gains exactly one .so. zlib is the NDK's. RAR/RAR5 readers are built into
# libarchive (no dependency). Tools/tests/crypto/iconv/xml are off: the engine only lists and extracts.
# Runs from Git Bash with the Windows NDK, like build-libnfs-android.sh.
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
LA="$HERE/libarchive-src"; XZ="$HERE/xz-src"; BZ="$HERE/bzip2-src"
NDK="${NDK:-$HOME/AppData/Local/Android/Sdk/ndk/27.0.12077973}"
API="${API:-21}"
APP="${XMP_APP_MAIN:-$ENGINE_DIR/../XMP-dvrhub/app/src/main}"
TC="$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin"
STRIP="$TC/llvm-strip"
TOOLCHAIN="$NDK/build/cmake/android.toolchain.cmake"

for d in "$LA" "$XZ" "$BZ"; do [ -d "$d" ] || { echo "missing source $d" >&2; exit 2; }; done
[ -f "$TOOLCHAIN" ] || { echo "no NDK at $NDK" >&2; exit 2; }

for ABI in arm64-v8a armeabi-v7a x86 x86_64; do
  case $ABI in
    arm64-v8a)   TAG=arm64;  TRIPLE=aarch64-linux-android;;
    armeabi-v7a) TAG=armv7;  TRIPLE=armv7a-linux-androideabi;;
    x86)         TAG=x86;    TRIPLE=i686-linux-android;;
    x86_64)      TAG=x86_64; TRIPLE=x86_64-linux-android;;
  esac
  OUT="$HERE/build-libarchive-$TAG"
  LOG="$HERE/build-libarchive-$TAG.log"
  echo "=================== libarchive $ABI ==================="
  rm -rf "$OUT"; mkdir -p "$OUT/deps/lib" "$OUT/deps/include"
  : > "$LOG"

  # ── bzip2 (static, PIC) — no CMake upstream: compile the library sources directly ──
  CC="$TC/clang.exe --target=${TRIPLE}${API}"
  mkdir -p "$OUT/bz"
  for f in blocksort huffman crctable randtable compress decompress bzlib; do
    $CC -O2 -fPIC -D_FILE_OFFSET_BITS=64 -c "$BZ/$f.c" -o "$OUT/bz/$f.o" >> "$LOG" 2>&1 \
      || { echo "  BZIP2 FAILED ($f)"; tail -n 20 "$LOG"; exit 1; }
  done
  "$TC/llvm-ar" rcs "$OUT/deps/lib/libbz2.a" "$OUT"/bz/*.o
  cp -f "$BZ/bzlib.h" "$OUT/deps/include/"

  # ── liblzma (static, PIC) from xz ──
  cmake -S "$XZ" -B "$OUT/xz" -G Ninja \
      -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" -DANDROID_ABI="$ABI" -DANDROID_PLATFORM="android-$API" \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$OUT/deps" \
      -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
      -DXZ_TOOL_XZ=OFF -DXZ_TOOL_XZDEC=OFF -DXZ_TOOL_LZMADEC=OFF -DXZ_TOOL_LZMAINFO=OFF \
      -DXZ_TOOL_SCRIPTS=OFF -DXZ_TOOL_SYMLINKS=OFF -DXZ_TOOL_SYMLINKS_LZMA=OFF \
      -DXZ_DOC=OFF -DXZ_NLS=OFF -DBUILD_TESTING=OFF \
      >> "$LOG" 2>&1 || { echo "  XZ CONFIGURE FAILED"; tail -n 25 "$LOG"; exit 1; }
  ninja -C "$OUT/xz" install >> "$LOG" 2>&1 || { echo "  XZ BUILD FAILED"; tail -n 25 "$LOG"; exit 1; }

  # ── libarchive (shared), deps linked in statically ──
  cmake -S "$LA" -B "$OUT/la" -G Ninja \
      -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" -DANDROID_ABI="$ABI" -DANDROID_PLATFORM="android-$API" \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$OUT/install" \
      -DENABLE_TAR=OFF -DENABLE_CPIO=OFF -DENABLE_CAT=OFF -DENABLE_UNZIP=OFF -DENABLE_TEST=OFF \
      -DENABLE_ZLIB=ON -DENABLE_BZip2=ON -DENABLE_LZMA=ON \
      -DBZIP2_INCLUDE_DIR="$OUT/deps/include" -DBZIP2_LIBRARIES="$OUT/deps/lib/libbz2.a" \
      -DBZIP2_LIBRARY_RELEASE="$OUT/deps/lib/libbz2.a" \
      -DLIBLZMA_INCLUDE_DIR="$OUT/deps/include" -DLIBLZMA_LIBRARY="$OUT/deps/lib/liblzma.a" \
      -DENABLE_ZSTD=OFF -DENABLE_LZ4=OFF -DENABLE_LZO=OFF -DENABLE_LIBB2=OFF \
      -DENABLE_OPENSSL=OFF -DENABLE_MBEDTLS=OFF -DENABLE_NETTLE=OFF -DENABLE_CNG=OFF \
      -DENABLE_LIBXML2=OFF -DENABLE_EXPAT=OFF -DENABLE_PCREPOSIX=OFF -DENABLE_PCRE2POSIX=OFF \
      -DENABLE_LIBGCC=OFF -DENABLE_ICONV=OFF -DENABLE_ACL=OFF -DENABLE_XATTR=OFF -DENABLE_WERROR=OFF \
      >> "$LOG" 2>&1 || { echo "  LIBARCHIVE CONFIGURE FAILED"; tail -n 30 "$LOG"; exit 1; }
  ninja -C "$OUT/la" archive >> "$LOG" 2>&1 || { echo "  LIBARCHIVE BUILD FAILED"; tail -n 30 "$LOG"; exit 1; }
  SO=$(find "$OUT/la" -name "libarchive.so" -type f | head -1)
  [ -n "$SO" ] || { echo "  no libarchive.so produced"; exit 1; }
  grep -E "HAVE_LZMA_H|HAVE_BZLIB_H|HAVE_ZLIB_H" "$OUT/la/config.h" | sed 's/^/  /'
  mkdir -p "$APP/jniLibs/$ABI"
  "$STRIP" -o "$APP/jniLibs/$ABI/libarchive.so" "$SO"
  echo "  -> $APP/jniLibs/$ABI/libarchive.so ($(stat -c%s "$APP/jniLibs/$ABI/libarchive.so") bytes)"
done

mkdir -p "$APP/cpp/include/libarchive"
cp -f "$LA/libarchive/archive.h" "$LA/libarchive/archive_entry.h" "$APP/cpp/include/libarchive/"
echo "  -> $APP/cpp/include/libarchive (archive.h, archive_entry.h)"
echo "DONE"
