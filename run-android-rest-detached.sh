#!/usr/bin/env bash
# Starts run-android-rest.sh (arm64, armv7, x86_64 engine builds) DETACHED, so it outlives the shell that started it.
# Progress: rest-run.out (one line per ABI, then whether FFmpeg's teletext decoder is in each, then ALLDONE).
cd "$(dirname "$0")" || exit 3
setsid nohup bash -c '
  bash run-android-rest.sh > rest-run.out 2>&1
  for b in build-android-arm64 build-android-armv7 build-android-x86_64; do
    printf "%s " "$b" >> rest-run.out
    grep -h "define CONFIG_LIBZVBI_TELETEXT_DECODER" "$b/subprojects/ffmpeg/config_components.h" >> rest-run.out
  done
  echo ALLDONE >> rest-run.out
' > /dev/null 2>&1 < /dev/null &
echo "started pid $!"
