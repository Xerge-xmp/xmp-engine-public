# Patches for meson subprojects

`/subprojects/*` is gitignored — meson fetches those trees — with two exceptions the
`.gitignore` names explicitly: the `*.wrap` recipes and **this directory**. Anything we change
inside a fetched subproject lives here as a patch, or it does not survive a fresh checkout.

## ffmpeg-xmp-mediacodec-livelock.patch

**Applies to:** `subprojects/ffmpeg/libavcodec/mediacodecdec.c`
(`ffmpeg.wrap` → `meson-ports/ffmpeg`, revision `meson-8.0`, `depth = 1`)

**What it does — this is the live-TV freeze fix.**

`mediacodec_receive_frame` retries forever when both MediaCodec ports return EAGAIN. That is not
a transient: MediaCodec withholds input buffers until output buffers are released, so once the
output side stops draining, input starves permanently and the thread spins at
`INPUT_DEQUEUE_TIMEOUT_US` (8 ms) with zero progress — **running, not blocked**, which is why a
thread dump reads as healthy and no error is ever emitted. Measured on the emulator: a live PTS
discontinuity triggered `reset_playback_state()`, the decode chain came back with the output side
stalled, and the picture froze permanently while 640 MB kept arriving for a consumer that had
stopped reading.

The patch bounds that spin (625 polls ≈ 5 s of no progress) and returns **`AVERROR_INVALIDDATA`**.

The return code is the whole point, and the first version got it wrong. `AVERROR_EXTERNAL` is
fatal on the first strike: `vd_lavc.c` routes it to `handle_err()`, which increments
`hwdec_fail_count` to 1, but `receive_frame()` only runs its own recovery once that count reaches
`hwdec-software-fallback` (default **3**). One strike is below the threshold, so mpv's
`force_fallback` → re-queue → `return 0` path was skipped and the error propagated as fatal →
`PT_QUIT` → the app tore the session down. `AVERROR_INVALIDDATA` reaches the same handler as a
**countable** hardware-decode failure, so three consecutive trips reach the threshold and mpv
falls back to software decoding on its own — a stall, then the picture returns.
`hwdec_fail_count` resets on every decoded frame, so a healthy stream can never accumulate strikes.

Also included: a one-shot fault injector behind `debug.xmp.livelock` (seconds). It drives the
genuine spin path rather than simulating the symptom, and **clears the property at arm time** —
an earlier version latched on the value and re-armed the starve on every new decoder, which faked
two regressions in the code it exists to verify.

### Applying it

```sh
cd subprojects/ffmpeg
git apply ../packagefiles/ffmpeg-xmp-mediacodec-livelock.patch
```

`ffmpeg.wrap` does not list `diff_files`, so **meson does not apply this automatically** and a
fresh checkout builds WITHOUT the fix — silently, with the freeze back. Either apply it by hand
after the subproject is fetched, or add it to the wrap:

```ini
[wrap-git]
...
diff_files = ffmpeg-xmp-mediacodec-livelock.patch
```

That change is not made here because it alters how every build fetches ffmpeg, which is the
owner's call, not a passing edit.

## libjpeg-turbo-xmp-simd-pic.patch

**Applies to:** `subprojects/libjpeg-turbo-3.1.3/simd/meson.build`
(`libjpeg-turbo.wrap` → wrapdb `3.1.3-1`; applied on fetch via `diff_files`)

**What it does.** The wrapdb meson port builds the SIMD helper library with
`pic: get_option('default_library') != 'static'` — it assumes a static libjpeg only ever ends up
in an executable, so a static build compiles `x86_64_jsimd.c` without PIC. The patch makes it follow
meson's own `b_staticpic` (default **true**), like every other static subproject.

**Why it exists.** `build-xmp-linux-libmpv.sh` links the whole media stack (FFmpeg, libass,
libplacebo, dav1d, LuaJIT, lcms2, libjpeg-turbo, …) statically INTO `libmpv.so`, because XMPlayer
loads libmpv inside the Electron main process where Chromium's own FFmpeg is already in the global
symbol scope — a libmpv linking `libavcodec.so.62` as a shared library gets bound to Chromium's
libavcodec 60, fails mpv's version check and `exit(1)`s the app. Without PIC the final link of
`libmpv.so` fails with:

```
libjpeg.a(x86_64_jsimd.c.o): relocation R_X86_64_TPOFF32 against `simd_support'
can not be used when making a shared object; recompile with -fPIC
```

**Scope.** A shared build was already PIC, so nothing changes there; a static build now compiles
the SIMD helper as PIC, which links into an executable exactly as before and can also be linked
into a shared object.

## ffmpeg-xmp-hls-redundant-streams.patch

**Applies to:** `subprojects/ffmpeg/libavformat/hls.c` (applied on fetch via `diff_files`).

**What it does — redundant streams (RFC 8216 §4.3.4.2.1).**

A master playlist may list the same stream more than once — equal BANDWIDTH, RESOLUTION, CODECS and
FRAME-RATE, a different URI — as copies from different packagers kept for failover. hr-fernsehen lists
a main and a `-b` copy of every quality, each with its own audio and subtitle groups, and the two copies
run on unrelated clocks (measured: the `-b` copy's timestamps ~42 s lower at the same wall-clock
second). Upstream turns every listing into its own variant and program, opens them all, and merges
their packets by lowest timestamp: the lower-clock copy gets read, the other starves (its video is never
probed — "Could not find codec parameters … unspecified size"), and mpv ends up pairing picture from one
copy with sound from the other. Result in the app: "Errors when loading file" or a stall.

The patch folds later listings into the first as **standby copies of one stream**: one variant per
stream, the renditions of standby-only groups are never opened, and everything that is read shares one
clock. When the copy being read stops delivering — its playlist cannot be fetched, three segments in a
row cannot be opened (`redundant_fail_streak`), or a live playlist runs dry — every stream moves to the
next copy together (main playlist + its audio/subtitle renditions), restarted at that copy's live edge.
The playlists keep their identity (index, streams, programs): a new copy's demuxer streams are bound to
the existing streams by codec, so mpv keeps its tracks across the switch. This is the mechanic hls.js
calls "redundant levels"; `redundant_streams=0` restores upstream behaviour.

Across a switch the **delivered timeline stays continuous**: the copies' clocks are unrelated (hr's `-b`
copy reads ~50 s lower), so the first video/audio packet of the new copy is shifted to land one frame
after the position the old copy was delivered up to, and seeks map back. Without this mpv treats the
jump as a timestamp reset ("Invalid audio PTS … Reset playback", `time-pos` negative for ~30 s). The
switched playlists start at the same point in TIME: `#EXT-X-PROGRAM-DATE-TIME` is now parsed per segment
and the audio/subtitle lists start at the segment whose wall-clock matches the video's start segment
(hr's backup audio list is numbered one segment behind its video list, so equal sequence numbers are
2 s apart — measured as a 2 s audio gap before this); lists without wall-clocks fall back to the header
path's one-behind snap.

Diagnostics: `XMP_HLS_TRACE=1` in the environment traces every playlist read from the start; a copy
switch traces its first 300 events by itself. The lines are FFmpeg-verbose, which mpv shows at
`--msg-level=ffmpeg=debug` (mpv maps FFmpeg's verbose one level down; `-v` shows FFmpeg info only).

**Measured 2026-10-20** (bin/win/xmpe.exe, the app's own mpv arguments, scratchpad `naba-proof.cjs`):
hr-fernsehen plays with picture and sound in step (4 qualities, 3 audio tracks, every video probed);
`redundant_streams=0` reproduces the failure (8 listings, 4 unprobed, "Errors when loading file"); the
apextv test source unchanged; a dead main copy at start → plays on copy 1; the main copy dying 15 s
into playback → every stream switches, playback runs to the end with A-V 0.000 and no player reset,
both with copy 1 over plain HTTP (local proxy) and straight from Akamai over TLS.

### Applying it

Listed in `ffmpeg.wrap` under `diff_files`, so meson applies it on fetch. By hand:

```sh
cd subprojects/ffmpeg
git apply ../packagefiles/ffmpeg-xmp-hls-redundant-streams.patch
```

### Subtitle renditions (same patch): never starve picture and sound, cues on the media clock

**The freeze (Das Erste, 2026-10-20):** upstream `read_subtitle_packet` walks WebVTT segments inside one
`hls_read_packet` call — an empty segment (ARD's are 58-byte header-only files) returns EOF and the loop
`goto restart`s into the next one, opening a fresh TLS connection each time, delivering no picture or sound
meanwhile. With the CDN's per-connection latency near the segment duration the subtitle cursor can never
reach the live edge and playback freezes with no timeout firing (every fetch completes). Measured on the
April player and the new one alike (3/5 and 2/5 runs frozen), stock mpv too; reproduced on a local rig with
2 s per empty subtitle segment (4 media vs 29 subtitle fetches in 70 s), and with cues at 2 s as well,
because of the second defect below.

**The silent subtitles:** `X-TIMESTAMP-MAP` is ignored (FFmpeg ticket #8825, open since 2020), so cue times
are delivered as LOCAL times (hr: 774 h) against a video clock at 6 h: cues never match the picture
(`sub-text` empty on 0 of 64 polls over 32 s with cues on air), and in the demuxer's merge they rank
"earliest" on every call, which is how non-empty subtitle segments starve media too.

**What the patch does.** The subtitle path owns none of the demuxer's time:
- one subtitle segment per `hls_read_packet` call — an empty segment is "nothing now", never walked on;
- the subtitle connection is kept alive like the media ones (one round trip per segment, no handshake);
- a fetch gets a budget of a quarter of the target duration (≥ 250 ms); attempts are paced to one per half
  a target duration, one per target duration after a failure; a failed segment fails every further read at
  once (the WebVTT parser reads repeatedly) and is skipped, never fatal;
- a subtitle cursor that fell behind jumps to the media's segment (by wall-clock, else by number);
- `X-TIMESTAMP-MAP` is parsed from each segment's first bytes and cues are shifted onto the MPEG-TS clock,
  in the 33-bit lap nearest the media being delivered;
- `init_subtitle_context` honours AVIO buffer ownership (`ffio_ensure_seekback` replaces and frees the
  buffer handed in; upstream re-allocated per segment, which hid that).
- the subtitle read callback fetches only while `init_subtitle_context` has armed it for the segment
  being opened. `avio_feof()` refills a context at EOF to recheck, and `hls_read_packet` calls it after
  every read error; on a finished segment's stale context that refill fetched the NEXT segment and
  consumed its body, so the real open found an empty context (EOF at position 0 → `webvtt_read_header`'s
  `while (!avio_feof())` never ran) and most cues were lost. Stale refills now answer EOF.
- the subtitle cursor sits on the media's segment (lined up by wall-clock, else by number), so a cue is
  delivered with the picture it belongs to; attempts are paced at a quarter segment duration.

**Measured (new player, `tools/hls-subtitle-rig.cjs`, `tools/hls-subtitle-probe.cjs`):** subtitle rig
over live hr-fernsehen with subtitles selected — empty segments at 2 s per fetch: plays 45 s to the end,
54 media / 13 subtitle fetches (was frozen at 0.3 s, 4 media / 29 subtitle); cue segments at 2 s: plays to
the end (was frozen); cue segments at 0.3 s and instant: play to the end. Cues on screen (rig with one cue
per segment, stamped with the segment's own video PTS): mpv `sub-text` non-empty on 36 of 64 polls over
32 s, 16 segments fetched → 16 cues parsed, each delivered 2–4 s behind the demux cursor and ahead of the
playhead. hr-fernsehen with captions on air: 18 of 64 polls (was 0), subtitle clock 6.72 h against video
6.73 h. Das Erste, app arguments, alone: 5 of 5 runs play 40 s to the end. The seven-part
`tools/hls-redundant-proof.cjs` passes 24/24 on this build. Startup to first frame is ~20 s on both
broadcasters on the April player and the new one alike (not from this patch).

## ffmpeg-xmp-mediacodec-a53cc.patch

**Applies to:** `subprojects/ffmpeg/libavcodec/mediacodecdec.c`, after `ffmpeg-xmp-mediacodec-livelock.patch`.

**What it does — closed captions through the hardware decoder** (XMP-dvrhub `MD/SUBTITLES_TV_SPEC.md` A3).
North American channels carry CEA-608/708 inside the video (ATSC A/53 "GA94" user data in the H.264 / HEVC SEI or MPEG-2
picture user data). The software decoders export it as `AV_FRAME_DATA_A53_CC` and mpv makes its closed-caption track
from that; MediaCodec never outputs SEI, so with `hwdec=mediacodec` the captions were gone. Measured on the Android TV
emulator 2026-11-13, C-SPAN: software decode → caption events, `hwdec=mediacodec` → none.

The patch reads the A/53 bytes from each packet on the way in (decode order), holds them by timestamp, and attaches
them to the frame MediaCodec returns with that timestamp (display order) — the same side data the software decoder
produces, so nothing downstream changes. Captions whose frame never comes (dropped, discontinuity) are discarded
two seconds later; flush and close clear them. After it: C-SPAN with `Hwdec=mediacodec` → `eia_608` track, live text.

## ffmpeg-xmp-teletext-declared-pages.patch

**Applies to:** `subprojects/ffmpeg/libavcodec/libzvbi-teletextdec.c`.

**What it does — teletext subtitle pages the stream declares are subtitle pages.** mpv asks the teletext decoder for
`txt_page=subtitle`, and FFmpeg decides what a subtitle page is from three header flags (subtitle set, newsflash clear,
suppress-header set). Restreamed UK channels send page 888 without the suppress-header bit, so nothing was ever a
subtitle page and mpv showed nothing (measured on the TV emulator 2026-11-13, CHALLENGE: decoder running, no events).
The TS demuxer already keeps the stream's teletext descriptor as extradata (type << 3 | magazine, page per entry); a page
declared there as type 2 (subtitle) or 5 (hearing impaired) now counts as a subtitle page whatever its header says.
After it: CHALLENGE on mpv → subtitle events (36.8–39.6 s, 43.0–46.6 s, …).

Needs `-Dffmpeg:libzvbi=enabled` with libzvbi + libiconv built static for the ABI (`build-zvbi-android.sh`, called by
every `build-xmp-android*.sh`).

## ffmpeg-xmp-teletext-decoder.patch

**Adds:** `libavcodec/xmp_teletextdec.c` — `xmp_teletext`, a teletext subtitle decoder for `AV_CODEC_ID_DVB_TELETEXT`
that needs no external library — and its registration (`allcodecs.c`, `libavcodec/meson.build`, `meson_options.txt`).

**Why:** the Android engine is LGPL v3 (XMPlayertest MD/ANDROID_ENGINE_LICENCE_SPEC.md D3): the app that loads it is closed,
which LGPL allows and GPL does not. libzvbi holds GPL-2-only code (src/packet-830.*, src/pdc.*), so it cannot be in the
engine. This decoder is a port of the app's own ExoPlayer teletext decoder (XMP-dvrhub playback/teletext/Teletext.kt +
TeletextCharsets.kt): page assembly per magazine, Hamming 8/4 and 24/18, the national option sub-sets, X/28 and M/29
designations, the G0 / G2 sets of ETS 300 706 Tables 36-46, X/26 enhancements. It takes libzvbi_teletext's options
(`txt_page`, `txt_format` text | ass, `txt_default_region`, `txt_chop_top`, `txt_chop_spaces`, `txt_duration`), emits
the same ASS events (libzvbi_teletext's alignment / vertical-position / colour layout, page completed = event, at the
time of the packet that completed it), honours the stream's declared subtitle pages (extradata), and adds `txt_lang`
(the stream's languages, one per declared page) for the region when the broadcaster sends no designation — mpv passes it
(sub/sd.h `lang`, sub/lavc_conv.c, sub/sd_lavc.c). Bitmap output is not offered (init refuses `txt_format=bitmap`), so
mpv's bitmap path declines it and its text path takes it. `tools/teletext-compare.sh` checks it against libzvbi on
captures (`tools/teletext-host-build.sh` = a host build with both decoders, a test tool, never shipped).

## ffmpeg-xmp-openssl-licence-check.patch

**Applies to:** `meson.build`'s OpenSSL test. The meson port's test was inverted: it refused OpenSSL 3 exactly when
`version3` was ON and let a GPL v2 build link it — the build the Android engine made until this patch. OpenSSL 3 is
Apache-2.0, which goes with (L)GPL version 3 only: the test now refuses it unless `version3` (or `nonfree`) is on.
