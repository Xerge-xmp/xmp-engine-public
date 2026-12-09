#!/bin/bash
# deploy-android-engine.sh <abi: arm64 | armv7 | x86 | x86_64> — every shared library one Android engine build makes,
# stripped, into the app's jniLibs/<android abi>: libmpv, FFmpeg's seven, libass, FreeType, FriBidi, HarfBuzz (and its
# subset library), libpng, LuaJIT, OpenSSL, libssh, libsmb2. All from this build, so the app never mixes libraries of
# two builds (MD/ANDROID_ENGINE_LICENCE_SPEC.md S1: the LGPL engine replaces every one). Test libraries the
# subprojects build (dav1d's checkasm) are not shipped. Each build-xmp-android*.sh runs it at its end; it also runs alone.
set -euo pipefail
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ABI="${1:?abi: arm64 | armv7 | x86 | x86_64}"
case "$ABI" in
    arm64)  ANDROID_ABI=arm64-v8a ;;
    armv7)  ANDROID_ABI=armeabi-v7a ;;
    x86)    ANDROID_ABI=x86 ;;
    x86_64) ANDROID_ABI=x86_64 ;;
    *) echo "unknown abi $ABI"; exit 2 ;;
esac
STRIP="$HOME/android-ndk/android-ndk-r27c/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip"
B="$ENGINE_DIR/build-android-$ABI"
DEST="${XMP_APP_JNILIBS:-$ENGINE_DIR/../XMP-dvrhub/app/src/main/jniLibs}/$ANDROID_ABI"
one() {   # one() <source path or glob>: the single match, or the run stops naming what is missing
    local m=( $1 )
    [ ${#m[@]} = 1 ] && [ -f "${m[0]}" ] || { echo "DEPLOY: FAIL ($ABI: no single $1)"; exit 1; }
    echo "${m[0]}"
}
LIBS=(
    "$B/libmpv.so"
    "$B/subprojects/ffmpeg/libavcodec.so" "$B/subprojects/ffmpeg/libavdevice.so" "$B/subprojects/ffmpeg/libavfilter.so"
    "$B/subprojects/ffmpeg/libavformat.so" "$B/subprojects/ffmpeg/libavutil.so" "$B/subprojects/ffmpeg/libswresample.so"
    "$B/subprojects/ffmpeg/libswscale.so"
    "$B/subprojects/libass/libass/libass.so"
    "$B/subprojects/freetype-*/libfreetype.so"
    "$B/subprojects/fribidi-*/lib/libfribidi.so"
    "$B/subprojects/harfbuzz-*/src/libharfbuzz.so" "$B/subprojects/harfbuzz-*/src/libharfbuzz-subset.so"
    "$B/subprojects/libpng-*/libpng16.so"
    "$B/subprojects/LuaJIT-*/src/libluajit-5.1.so"
    "$ENGINE_DIR/build-openssl-$ABI/lib/libssl.so" "$ENGINE_DIR/build-openssl-$ABI/lib/libcrypto.so"
    "$ENGINE_DIR/build-libssh-$ABI/lib/libssh.so"
    "$ENGINE_DIR/build-libsmb2-$ABI/lib/libsmb2.so"
)
mkdir -p "$DEST"
n=0
for pattern in "${LIBS[@]}"; do
    so=$(one "$pattern")
    "$STRIP" -o "$DEST/$(basename "$so")" "$so"
    n=$((n + 1))
done
rm -f "$DEST/libcheckasm.so"
# the engine commit these libraries come from: the app stamps it (BuildConfig.ENGINE_COMMIT) and links its exact public
# source, github.com/Xerge-xmp/xmp-engine-public tag engine-<commit, 10> (TOOLS/publish-source.sh)
git -c safe.directory='*' -C "$ENGINE_DIR" rev-parse HEAD > "$(dirname "$DEST")/engine-commit.txt"
echo "DEPLOY: $ABI $n libraries from $(basename "$B") into jniLibs/$ANDROID_ABI"
