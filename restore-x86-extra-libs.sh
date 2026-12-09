#!/bin/bash
# Restore the x86 jniLibs that build-xmp-android-x86.sh does not deploy.
#
# The build script deploys libmpv + the ffmpeg set + libsmb2 + libssh. The openssl
# pair and libnfs are built by their own scripts and placed once, so they normally
# just persist. `deploy-x86-libs.sh` starts with `rm -f "$DEST"/*.so` and then
# restores only its own 15 entries, which drops libssl/libcrypto/libnfs and breaks
# the CMake link (libmpv_jni needs libssl.so). This puts those three back from the
# already-built artifacts, stripped with the same NDK tool every other deploy uses.
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
set -e

NDK_STRIP="$HOME/android-ndk/android-ndk-r27c/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip"
B="$ENGINE_DIR"
D="${XMP_APP_JNILIBS:-$ENGINE_DIR/../XMP-dvrhub/app/src/main/jniLibs}/x86"

"$NDK_STRIP" -o "$D/libssl.so"    "$B/build-openssl-x86/lib/libssl.so"
echo "restored libssl.so"
"$NDK_STRIP" -o "$D/libcrypto.so" "$B/build-openssl-x86/lib/libcrypto.so"
echo "restored libcrypto.so"
"$NDK_STRIP" -o "$D/libnfs.so"    "$B/build-libnfs-x86/lib/libnfs.so"
echo "restored libnfs.so"

echo ""
echo "x86 jniLibs now holds $(ls "$D"/*.so | wc -l) libraries:"
ls -1 "$D"
