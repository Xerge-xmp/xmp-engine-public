#!/usr/bin/env bash
# run-zvbi-android.sh <abi...> - builds libiconv + zvbi (build-zvbi-android.sh) for each ABI, one log each, and prints
# the end of each log without compiler warnings. ABIs: x86 x86_64 armeabi-v7a arm64-v8a
cd "$(dirname "$0")"
NDK="$HOME/android-ndk/android-ndk-r27c"
for abi in "$@"; do
  case "$abi" in
    x86) t=i686-linux-android ;;
    x86_64) t=x86_64-linux-android ;;
    armeabi-v7a) t=armv7a-linux-androideabi ;;
    arm64-v8a) t=aarch64-linux-android ;;
    *) echo "unknown abi $abi"; continue ;;
  esac
  bash build-zvbi-android.sh "$abi" "$t" 21 "$NDK" > "zvbi-$abi.log" 2>&1
  echo "== $abi EXIT=$?"
  grep -v -e "warning" -e "note:" -e "In file included" -e "^ *[0-9]* |" -e "^ *|" -e "~" "zvbi-$abi.log" | tail -12
done
