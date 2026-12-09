#!/bin/bash
set -o pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")" || exit 3
LOG="$(dirname "$0")/eng-armv7-run.log"
# Force a fresh meson setup: remove ONLY the libmpv build dir (the deps — openssl/libssh/libsmb2 —
# live in their own dirs and stay cached). This avoids the stale-`meson configure` trap where a
# changed option set (e.g. xxhash:inline-all) is rejected because build.ninja already exists.
rm -rf build-android-armv7
bash build-xmp-android-armv7.sh > "$LOG" 2>&1
RC=$?
echo "SCRIPT_EXIT=$RC" | tee -a "$LOG"
exit "$RC"
