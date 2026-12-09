#!/bin/bash
# Deploy the Thumbz renderer (the engine's mpv executable, target `xmpe`, built by build-android-cli-x86.sh /
# build-android-cli-rest.sh) into the TV app as jniLibs/<abi>/libxmpe.so — stripped, like libmpv.so. The app runs it
# from its native library dir (the one place an Android app may run a binary). Usage: deploy-android-xmpe.sh [abi...]
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
set -e
NDK_TOOLCHAIN="$HOME/android-ndk/android-ndk-r27c/toolchains/llvm/prebuilt/linux-x86_64"
ENGINE=$ENGINE_DIR
APP=${XMP_APP_JNILIBS:-$ENGINE_DIR/../XMP-dvrhub/app/src/main/jniLibs}
declare -A DIRS=([x86]=build-android-x86 [x86_64]=build-android-x86_64 [arm64-v8a]=build-android-arm64 [armeabi-v7a]=build-android-armv7)
ABIS=("$@"); [ ${#ABIS[@]} -eq 0 ] && ABIS=(x86 x86_64 arm64-v8a armeabi-v7a)
for abi in "${ABIS[@]}"; do
  src="$ENGINE/${DIRS[$abi]}/xmpe"
  [ -f "$src" ] || { echo "MISSING $src"; exit 1; }
  mkdir -p "$APP/$abi"
  "$NDK_TOOLCHAIN/bin/llvm-strip" -o "$APP/$abi/libxmpe.so" "$src"
  echo "Deployed libxmpe.so to app ($abi): $(stat -c %s "$APP/$abi/libxmpe.so") bytes"
done
