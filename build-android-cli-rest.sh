#!/bin/bash
# Trial (VOD / Thumbz, 2026-10-14): the mpv EXECUTABLE (xmpe, cplayer) for arm64 / armv7 / x86_64 in the existing
# Android build dirs. Builds the `xmpe` target only; deploys NOTHING (the trial copies it into its own jniLibs).
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
set -e
cd "$ENGINE_DIR"
for d in build-android-arm64 build-android-armv7 build-android-x86_64; do
  echo "== $d"
  meson configure "$d" -Dcplayer=true > /dev/null
  ninja -C "$d" xmpe 2>&1 | tail -2
  ls -la "$d/xmpe"
done
