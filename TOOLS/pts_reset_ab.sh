#!/usr/bin/env bash
# pts_reset_ab.sh — HEADLESS A/B for the live-TV PTS-reset wedge.
#
# THE FAULT, measured on the emulator 2026-09-20 (pid 7165):
#   21:15:27  [cplayer] Audio device underrun detected.     (storm, ~2s)
#   21:15:29  [ad] Invalid audio PTS: 1329.322667 -> 1669.503667
#   21:15:29  [cplayer] Reset playback due to audio timestamp reset.
#   21:15:29  [cplayer] audio ready
#   ...then the picture never moves again. A thread dump taken while frozen has
#   Thread-35 parked in MediaCodec::dequeueInputBuffer inside libmpv — the video
#   decoder came back from reset_playback_state() unable to get an input buffer —
#   while the stream source sent another 640 MB into a consumer that had stopped
#   reading. Nothing in the app noticed: the player's serial lane was IDLE, so the
#   stall detector (MpvCore.checkForStall) never ran.
#
# THE SITE: player/audio.c:892-898 — on a decoder-reported PTS reset, mpv calls
# reset_playback_state() unconditionally. A live stream splicing an ad break emits
# exactly that discontinuity, so a normal splice takes the same path as a genuine
# stream restart.
#
# `debugRideLivePtsDiscontinuity` was supposed to gate this. It never worked: the
# app pushes XMP_LIVE_NO_PTS_RESET, but NOTHING in this tree reads it (verified
# 2026-09-15, restated by GlobalSettings.kt:642 — "INERT, NOT IMPLEMENTED IN THE
# ENGINE"). So the reset has always fired, with or without the toggle.
#
# WHAT THIS HARNESS DOES — headless, no device, no app:
#   A) stock libmpv                → reset fires
#   B) XMP_LIVE_NO_PTS_RESET=1     → reset is skipped (once the engine reads it)
# and reports, per arm: resets, underruns, PTS jumps, frames decoded, whether the
# decode thread was still advancing at the end, and wall time.
#
# THE ORACLE IS "DID THE PICTURE KEEP MOVING", not "did the log look clean":
# frames must still be rising in the last sample window. A run that decodes 900
# frames and then flatlines is the exact failure being hunted, and a pass/fail on
# totals alone would call it a success.
#
# USAGE
#   TOOLS/pts_reset_ab.sh <stream-url> [seconds]      # default 180
#   MPV=/path/to/mpv TOOLS/pts_reset_ab.sh <url>      # pick a binary
#
# Uses the mpv CLI from this tree (build/mpv) with --vo=null --ao=null: the same
# player core, decoding for real, with no window and no sound card. The wedge is
# in the decoder/PTS path, so it reproduces without a display.

set -uo pipefail

URL="${1:-}"
SECS="${2:-180}"
MPV="${MPV:-}"

if [[ -z "$URL" ]]; then
    echo "usage: $0 <stream-url> [seconds]" >&2
    echo "  e.g. $0 'http://host/live/user/pass/12345.ts' 240" >&2
    exit 2
fi

# Locate a player binary: explicit $MPV, this tree's build, then PATH.
if [[ -z "$MPV" ]]; then
    for c in "$(dirname "$0")/../build/mpv" "$(dirname "$0")/../mpv" "$(command -v mpv || true)"; do
        [[ -n "$c" && -x "$c" ]] && { MPV="$c"; break; }
    done
fi
if [[ -z "$MPV" || ! -x "$MPV" ]]; then
    echo "pts_reset_ab: no mpv binary found." >&2
    echo "  build one:  meson setup build && ninja -C build mpv" >&2
    echo "  or:         MPV=/path/to/mpv $0 ..." >&2
    exit 3
fi

OUT="${TMPDIR:-/tmp}/pts_ab_$$"
mkdir -p "$OUT"
echo "pts_reset_ab: mpv=$MPV"
echo "pts_reset_ab: url=${URL:0:72}..."
echo "pts_reset_ab: ${SECS}s per arm, logs in $OUT"
echo

# One arm. $1 = label, $2 = value for XMP_LIVE_NO_PTS_RESET.
run_arm() {
    local label="$1" noreset="$2"
    local log="$OUT/$label.log"
    local t0 t1

    echo "── arm $label (XMP_LIVE_NO_PTS_RESET=$noreset) ─────────────────────────"
    t0=$(date +%s)

    # --untimed is deliberately NOT set: we want real-time playback, because the
    # wedge follows an ad-splice discontinuity that only appears in a live read.
    # --msg-level surfaces the three lines the oracle counts without full -v spam.
    XMP_LIVE_NO_PTS_RESET="$noreset" XMP_LOG_PTS_JUMPS=1 \
    timeout --signal=INT "$((SECS + 15))" \
    "$MPV" "$URL" \
        --vo=null --ao=null \
        --no-config --no-input-default-bindings --input-terminal=no --terminal=yes \
        --cache=yes --demuxer-max-bytes=64MiB \
        --msg-level=all=status,cplayer=v,ad=v,vd=v,ao=v \
        --length="$SECS" \
        > "$log" 2>&1
    t1=$(date +%s)

    # ── Counts ────────────────────────────────────────────────────────────────
    local resets underruns ptsjumps
    resets=$(grep -c "Reset playback due to audio timestamp reset" "$log" || true)
    underruns=$(grep -c "Audio device underrun detected" "$log" || true)
    ptsjumps=$(grep -c "Invalid audio PTS" "$log" || true)

    # ── THE ORACLE: was the decoder still advancing at the END? ───────────────
    # mpv's status line carries the decoded-frame count ("Dropped: … " / "V: … ").
    # Take the last two distinct frame readings; equal = flatlined = WEDGED.
    local frames_last frames_prev moving
    mapfile -t _fr < <(grep -oE "V: *[0-9:.]+" "$log" | tail -40 || true)
    frames_last="${_fr[-1]:-}"
    frames_prev="${_fr[0]:-}"
    if [[ -n "$frames_last" && -n "$frames_prev" && "$frames_last" != "$frames_prev" ]]; then
        moving="YES"
    elif [[ -z "$frames_last" ]]; then
        moving="NO-DATA"
    else
        moving="NO (flatlined at $frames_last)"
    fi

    printf "   resets=%-3s underruns=%-4s ptsjumps=%-3s wall=%ss\n" \
        "$resets" "$underruns" "$ptsjumps" "$((t1 - t0))"
    printf "   still advancing at end: %s\n" "$moving"

    # A wedge shows as "the run ended early with the clock still to go", too.
    if (( t1 - t0 < SECS - 10 )); then
        printf "   \033[33mNOTE: arm exited %ss early — stream ended or the player gave up\033[0m\n" \
            "$((SECS - (t1 - t0)))"
    fi
    echo

    # Machine-readable line for a caller that wants to diff arms.
    echo "$label resets=$resets underruns=$underruns ptsjumps=$ptsjumps moving=$moving wall=$((t1 - t0))" \
        >> "$OUT/summary.txt"
}

run_arm "A-stock"   "0"
run_arm "B-noreset" "1"

echo "══ SUMMARY ═════════════════════════════════════════════════════════════"
cat "$OUT/summary.txt"
echo
echo "logs: $OUT"
echo
echo "READ IT LIKE THIS:"
echo "  • B resets=0 while A resets>0   → the gate is live and doing its job."
echo "  • B resets=A resets             → NOTHING READ THE ENV VAR. That is the"
echo "    current state of this tree (see the header): the gate has to be added at"
echo "    player/audio.c:892 before this harness can tell you anything else."
echo "  • 'still advancing' NO on A and YES on B → the reset is what wedges the"
echo "    decoder, and riding the discontinuity is the fix."
echo "  • Both NO → the wedge is NOT caused by the reset; look at the decoder"
echo "    reinit path instead. Do not ship the gate on that evidence."
