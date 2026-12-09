#!/bin/bash
set -o pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")" || exit 3
LOG="$(dirname "$0")/eng-x86-run.log"
bash build-xmp-android-x86.sh > "$LOG" 2>&1
RC=$?
echo "SCRIPT_EXIT=$RC" | tee -a "$LOG"
exit "$RC"
