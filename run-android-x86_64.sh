#!/bin/bash
# Wrapper to run the x86_64 android engine build with a real exit code + persistent log.
# Avoids nested-shell quoting problems: everything lives in this file, invoked as a plain script.
set -o pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")" || exit 3
LOG="$(dirname "$0")/eng-x86_64-run.log"
bash build-xmp-android-x86_64.sh > "$LOG" 2>&1
RC=$?
echo "SCRIPT_EXIT=$RC" | tee -a "$LOG"
exit "$RC"
