#!/bin/bash
# TOOLS/teletext-compare.sh <capture.ts> [<more.ts> …] — the engine's own teletext decoder (xmp_teletext) against
# libzvbi_teletextdec (the reference) on real captures (MD/ANDROID_ENGINE_LICENCE_SPEC.md S2). For every teletext stream
# of each capture and every subtitle page it declares (TTX_ALL=1 adds the '*' page: every page of the stream), both
# decoders write ASS, once with txt_format ass and once with txt_format text (xmp_teletext told the stream's language,
# libzvbi given the same region). The ASS header must be the same byte for byte, and every event the same in every
# field (layer, style, name, margins, effect, text) with its start and end within 0.04 s. Needs
# TOOLS/teletext-host-build.sh's host ffmpeg (both decoders). Run inside WSL.
# Prints one line per page and format, and TELETEXT SAME: PASS / FAIL.
set -u -f   # -f: the "*" page is a word, never a file pattern
BIN=~/ttx-host/bin
fail=0; pages=0
lang_region() {   # ISO 639-2 -> the designation code libzvbi takes as its default region (the decoder's own table);
                  # nothing for a language not listed: libzvbi keeps its own default (16), as xmp_teletext does
  case "$1" in
    pol) echo 8;; tur) echo 22;; srp|scc|hrv|scr|slv|bos) echo 29;; ron|rum|mol) echo 31;; est) echo 34;; lav|lit) echo 35;;
    rus|bul|bel|mkd|mac|kaz) echo 36;; ukr) echo 37;; ell|gre) echo 55;; ara) echo 71;; heb) echo 85;; deu|ger) echo 1;;
    swe|fin|hun|nor|nob|dan|isl|ice) echo 2;; ita) echo 3;; fra|fre) echo 4;; spa|por|cat|glg) echo 5;; ces|cze|slk|slo) echo 6;;
    *) ;;
  esac
}
for ts in "$@"; do
  while IFS='|' read -r idx lang extr; do
    [ -z "$idx" ] && continue
    # the declared subtitle pages with each one's language: the demuxer's extradata (2 bytes per entry: type << 3 |
    # magazine, page), entry n carrying the n-th language — as xmp_teletext reads them; '*' takes the first language
    for pl in $(python3 - "$extr" "$lang" <<'PY'
import sys
h = bytes.fromhex(sys.argv[1]) if sys.argv[1] else b''
langs = sys.argv[2].split(',')
out = []
for e, i in enumerate(range(0, len(h) - 1, 2)):
    t, m, p = h[i] >> 3, h[i] & 7, h[i + 1]
    if t in (2, 5): out.append('%x%02x=%s' % (m or 8, p, langs[e] if e < len(langs) else langs[0]))
print(' '.join(out))
PY
) ${TTX_ALL:+"*=${lang%%,*}"}; do
      pg=${pl%%=*}; reg=$(lang_region "${pl#*=}")
      for fmt in ass text; do
        a=$(mktemp --suffix=.ass); b=$(mktemp --suffix=.ass)
        "$BIN/ffmpeg" -nostdin -v error -txt_page "$pg" -txt_format "$fmt" ${reg:+-txt_default_region "$reg"} -c:s libzvbi_teletextdec \
          -i "$ts" -map 0:"$idx" -c:s ass -f ass -y "$a" 2>/dev/null
        # '*' (every page): both decoders get the one region libzvbi can take, so the run compares page assembly and
        # formatting; each declared page's own run compares the txt_lang rule
        ours=(-txt_lang "$lang"); [ "$pg" = '*' ] && ours=(-txt_default_region "${reg:-16}")
        "$BIN/ffmpeg" -nostdin -v error -txt_page "$pg" -txt_format "$fmt" "${ours[@]}" -c:s xmp_teletext \
          -i "$ts" -map 0:"$idx" -c:s ass -f ass -y "$b" 2>/dev/null
        res=$(python3 - "$a" "$b" <<'PY'
import sys
def read(p):
    t = open(p, encoding='utf-8', errors='replace').read().replace('\r', '')
    head, ev = [], []
    for l in t.split('\n'):
        if l.startswith('Dialogue:'):
            f = l[len('Dialogue:'):].strip().split(',', 9)
            def sec(x):
                h, m, s = x.split(':')
                return int(h) * 3600 + int(m) * 60 + float(s)
            ev.append((sec(f[1]), sec(f[2]), [f[0]] + f[3:]))
        elif l.strip():
            head.append(l)
    return head, ev
(ha, A), (hb, B) = read(sys.argv[1]), read(sys.argv[2])
hd = [(x, y) for x, y in zip(ha, hb) if x != y] + ([('<%d header lines>' % len(ha), '<%d header lines>' % len(hb))]
                                                   if len(ha) != len(hb) else [])
bad = [(x, y) for x, y in zip(A, B) if x[2] != y[2] or abs(x[0] - y[0]) > 0.04 or abs(x[1] - y[1]) > 0.04]
print('%d %d %d %d' % (len(A), len(B), len(bad), len(hd)))
for x, y in hd[:2]: print('  header libzvbi %s\n         xmp     %s' % (x[:110], y[:110]))
for x, y in bad[:3]:
    print('  libzvbi %.2f-%.2f %s\n  xmp     %.2f-%.2f %s' % (x[0], x[1], ','.join(x[2])[:110], y[0], y[1], ','.join(y[2])[:110]))
PY
)
        read -r na nb nbad nhd <<<"$(echo "$res" | head -1)"
        pages=$((pages + 1))
        name="$(basename "$ts") stream $idx page $pg ($lang) $fmt"
        if [ "$na" = 0 ] && [ "$nb" = 0 ] && [ "$nhd" = 0 ]; then
          pages=$((pages - 1)); echo "EMPTY $name: no event from either decoder (not counted)"
        elif [ "$na" -gt 0 ] && [ "$na" = "$nb" ] && [ "$nbad" = 0 ] && [ "$nhd" = 0 ]; then
          echo "SAME  $name: $na events"
        else
          fail=1; echo "DIFF  $name: libzvbi $na events, xmp $nb events, $nbad differ, $nhd header lines differ"
          echo "$res" | tail -n +2
        fi
        rm -f "$a" "$b"
      done
    done
  done < <(python3 - "$ts" <<'PY'
import json, subprocess, sys, os
r = subprocess.run([os.path.expanduser('~/ttx-host/bin/ffprobe'), '-v', 'error', '-select_streams', 's', '-show_streams',
                    '-show_data', '-of', 'json', sys.argv[1]], capture_output=True, text=True)
for s in json.loads(r.stdout or '{}').get('streams', []):
    if s.get('codec_name') != 'dvb_teletext': continue
    ex = ''.join(l.split(':', 1)[1][:40].replace(' ', '') for l in (s.get('extradata') or '').splitlines() if ':' in l)
    print('%s|%s|%s' % (s['index'], (s.get('tags') or {}).get('language', 'und'), ex))
PY
)
done
[ "$pages" -gt 0 ] && [ "$fail" = 0 ] && echo "TELETEXT SAME: PASS ($pages pages)" || echo "TELETEXT SAME: FAIL ($pages pages)"
