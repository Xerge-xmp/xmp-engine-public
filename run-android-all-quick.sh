#!/bin/bash
# Incremental libmpv builds for every Android ABI, sequentially (x86 emulator first). One log per ABI.
cd "$(dirname "$0")" || exit 3
export PATH="$HOME/.local/bin:$PATH"
for pair in build-xmp-android-x86.sh:x86 build-xmp-android.sh:arm64 build-xmp-android-armv7.sh:armv7 build-xmp-android-x86_64.sh:x86_64; do
    script="${pair%%:*}"
    abi="${pair##*:}"
    bash "$script" --quick > "eng-$abi-run.log" 2>&1
    echo "$abi EXIT=$? $(grep -c 'Deployed libmpv.so' eng-$abi-run.log) deployed"
done
