#!/bin/bash
# tools/teletext-pages.sh <capture.ts> <stream index> — which pages each teletext decoder completes, and how often
# (libzvbi_teletextdec vs xmp_teletext, txt_page '*', debug log "decoded page"): the first thing to read when
# teletext-compare.sh shows different cue counts. Host build of tools/teletext-host-build.sh; run inside WSL.
B=~/ttx-host/bin/ffmpeg
for d in libzvbi_teletextdec xmp_teletext; do
  echo "== $d"
  "$B" -v debug -txt_page '*' -txt_format text -c:s "$d" -i "$1" -map 0:"$2" -f srt -y /dev/null 2>&1 \
    | grep -o 'decoded page [0-9a-f]*' | awk '{print $3}' | sort | uniq -c | sort -rn | head -"${3:-15}"
done
