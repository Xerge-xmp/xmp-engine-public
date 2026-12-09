#!/bin/bash
# Incremental (--quick) libmpv builds for arm64-v8a, armeabi-v7a and x86_64, one after another.
# Each script strips and deploys its libmpv.so into the app's jniLibs/<abi>. One log per ABI.
cd "$(dirname "$0")" || exit 3
export PATH="$HOME/.local/bin:$PATH"
for pair in build-xmp-android.sh:arm64 build-xmp-android-armv7.sh:armv7 build-xmp-android-x86_64.sh:x86_64; do
    script="${pair%%:*}"
    abi="${pair##*:}"
    bash "$script" --quick > "eng-$abi-run.log" 2>&1
    echo "$abi EXIT=$?"
done
