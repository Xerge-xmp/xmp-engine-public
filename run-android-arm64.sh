#!/bin/bash
set -o pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")" || exit 3
LOG="$(dirname "$0")/eng-arm64-run.log"
rm -rf build-android-arm64   # fresh meson setup; deps (openssl/libssh/libsmb2) stay cached
bash build-xmp-android.sh > "$LOG" 2>&1
RC=$?
echo "SCRIPT_EXIT=$RC" | tee -a "$LOG"
exit "$RC"
