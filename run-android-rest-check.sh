#!/usr/bin/env bash
# arm64 + armv7 + x86_64 engine builds (run-android-rest.sh), each after a cache-cleared reconfigure so new deps
# (libzvbi) are seen, then whether FFmpeg's teletext decoder is in each build and in each deployed libavcodec.
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$(dirname "$0")" || exit 3
export PATH="$HOME/.local/bin:$PATH"
for b in build-android-arm64 build-android-armv7 build-android-x86_64; do
  [ -f "$b/build.ninja" ] && meson setup --reconfigure --clearcache "$b" > "reconf-$b.log" 2>&1; echo "$b reconf=$?"
done
bash run-android-rest.sh
for pair in build-android-arm64:arm64-v8a build-android-armv7:armeabi-v7a build-android-x86_64:x86_64; do
  b="${pair%%:*}"; abi="${pair##*:}"
  echo "$abi config: $(grep -h 'define CONFIG_LIBZVBI_TELETEXT_DECODER' "$b/subprojects/ffmpeg/config_components.h")  deployed: $(grep -c libzvbi_teletext "${XMP_APP_JNILIBS:-$ENGINE_DIR/../XMP-dvrhub/app/src/main/jniLibs}/$abi/libavcodec.so")  a53cc: $(grep -c 'XMP_CC\|xmp_cc' "$b/subprojects/ffmpeg/libavcodec/libavcodec.so.p/mediacodecdec.c.o" 2>/dev/null)"
done
echo ALLDONE
