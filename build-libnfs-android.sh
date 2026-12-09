#!/bin/bash
# build-libnfs-android.sh — libnfs (NFSv3/v4 client) for the fork's four Android ABIs, deployed to the
# app exactly as libsmb2 is (same author, same imported-.so pattern — ANDROID_NETWORK_STORAGE_SPEC §4.3).
#
# Source: libnfs-src (git, tag libnfs-7.0.2, commit b6a27bed572ee94a5e4d9db0d96e524455d86a42, cloned
# 2026-09-13 from https://github.com/sahlberg/libnfs). Mirrors the libsmb2 block of build-xmp-android.sh:
# NDK cmake toolchain, API 21, shared lib, no examples/utils/tests; then llvm-strip into jniLibs and the
# nfsc/ headers into cpp/include. Runs from Git Bash with the Windows NDK (like the curl build did).
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/libnfs-src"
NDK="${NDK:-$HOME/AppData/Local/Android/Sdk/ndk/27.0.12077973}"
API="${API:-21}"
APP="${XMP_APP_MAIN:-$ENGINE_DIR/../XMP-dvrhub/app/src/main}"
STRIP="$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-strip"

[ -d "$SRC" ] || { echo "no libnfs-src at $SRC" >&2; exit 2; }
[ -f "$NDK/build/cmake/android.toolchain.cmake" ] || { echo "no NDK at $NDK" >&2; exit 2; }

for ABI in arm64-v8a armeabi-v7a x86 x86_64; do
  case $ABI in arm64-v8a) TAG=arm64;; armeabi-v7a) TAG=armv7;; *) TAG=$ABI;; esac
  PREFIX="$HERE/build-libnfs-$TAG"
  B="$SRC/build-android-$TAG"
  echo "=================== libnfs $ABI ==================="
  rm -rf "$B" "$PREFIX"
  cmake -S "$SRC" -B "$B" -G Ninja \
      -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
      -DANDROID_ABI="$ABI" \
      -DANDROID_PLATFORM="android-$API" \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="$PREFIX" \
      -DBUILD_SHARED_LIBS=ON \
      -DENABLE_TESTS=OFF -DENABLE_DOCUMENTATION=OFF -DENABLE_UTILS=OFF -DENABLE_EXAMPLES=OFF \
      -DENABLE_MULTITHREADING=OFF \
      > "$HERE/build-libnfs-$TAG.configure.log" 2>&1 || { echo "  CONFIGURE FAILED:"; tail -n 20 "$HERE/build-libnfs-$TAG.configure.log"; exit 1; }
  ninja -C "$B" > "$HERE/build-libnfs-$TAG.build.log" 2>&1 || { echo "  BUILD FAILED:"; tail -n 25 "$HERE/build-libnfs-$TAG.build.log"; exit 1; }
  ninja -C "$B" install >> "$HERE/build-libnfs-$TAG.build.log" 2>&1
  SO=$(find "$PREFIX/lib" -name "libnfs.so*" -type f | head -1)
  [ -n "$SO" ] || { echo "  no libnfs.so produced"; exit 1; }
  mkdir -p "$APP/jniLibs/$ABI"
  "$STRIP" -o "$APP/jniLibs/$ABI/libnfs.so" "$SO"
  echo "  -> $APP/jniLibs/$ABI/libnfs.so ($(stat -c%s "$APP/jniLibs/$ABI/libnfs.so") bytes)"
done

mkdir -p "$APP/cpp/include/nfsc"
cp -f "$HERE/build-libnfs-arm64/include/nfsc/"*.h "$APP/cpp/include/nfsc/"
echo "  -> $APP/cpp/include/nfsc ($(ls "$APP/cpp/include/nfsc" | wc -l) headers)"
echo "DONE"
