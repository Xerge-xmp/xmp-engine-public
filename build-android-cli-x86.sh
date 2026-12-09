#!/bin/bash
# Trial (VOD / Thumbz, 2026-10-14): build the mpv EXECUTABLE (cplayer) for Android x86 in the existing build dir.
# Builds the `mpv` target only; deploys NOTHING (the trial copies it into its own jniLibs).
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
set -e
cd "$ENGINE_DIR"
meson configure build-android-x86 -Dcplayer=true
ninja -C build-android-x86 xmpe
ls -la build-android-x86/xmpe; file build-android-x86/xmpe; readelf -d build-android-x86/xmpe | grep -E "NEEDED|RUNPATH"
