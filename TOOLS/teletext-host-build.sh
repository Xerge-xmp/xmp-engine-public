#!/bin/bash
# tools/teletext-host-build.sh — a HOST ffmpeg / ffprobe holding BOTH teletext decoders: the engine's own
# xmp_teletext (libavcodec/xmp_teletextdec.c) and libzvbi_teletextdec as the REFERENCE it is compared with
# (tools/teletext-compare.sh, MD/ANDROID_ENGINE_LICENCE_SPEC.md S2). A local test tool: this build links libzvbi
# (GPL) and is never shipped; the Android engine is built without libzvbi.
# Run in the FOREGROUND inside WSL: bash TOOLS/teletext-host-build.sh (from the engine folder)
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
set -e
ENG=$ENGINE_DIR
ZP=~/ttx-host/zvbi
OUT=~/ttx-host/bin
mkdir -p ~/ttx-host "$OUT"
if [ ! -f "$ZP/lib/libzvbi.a" ]; then
  rm -rf ~/ttx-host/zvbi-src && cp -r "$ENG/zvbi-0.2.44" ~/ttx-host/zvbi-src
  cd ~/ttx-host/zvbi-src
  [ -x ./configure ] || autoreconf -fi > ../zvbi-autoreconf.log 2>&1
  ./configure --prefix="$ZP" --disable-shared --enable-static --with-pic --without-doxygen --without-x --disable-dvb \
    --disable-bktr --disable-nls --disable-proxy > ../zvbi-configure.log 2>&1
  make -j6 -C src > ../zvbi-make.log 2>&1 && make -C src install >> ../zvbi-make.log 2>&1
  mkdir -p "$ZP/lib/pkgconfig"; cp zvbi-0.2.pc "$ZP/lib/pkgconfig/" 2>/dev/null || true
fi
# the .pc libzvbi installs names -lpthread -lm (and -lpng when found); static link: keep them
export PKG_CONFIG_PATH="$ZP/lib/pkgconfig"
pkg-config --exists zvbi-0.2 || { echo "zvbi-0.2.pc missing"; exit 2; }
rsync -a --delete --exclude .git --exclude '__pycache__' "$ENG/subprojects/ffmpeg/" ~/ttx-host/src/
cd ~/ttx-host/src
[ -d ../build ] || meson setup ../build -Dprograms=enabled -Dffmpeg=enabled -Dffprobe=enabled -Dffplay=disabled \
  -Dtests=disabled -Dgpl=enabled -Dlibzvbi=enabled -Dxmp_teletext_decoder=enabled --buildtype=release \
  > ../meson.log 2>&1 || { tail -30 ../meson.log; exit 1; }
ninja -C ../build -j 6 > ../ninja.log 2>&1 || { grep -m8 -B2 -A12 "FAILED\|error:" ../ninja.log; exit 1; }
cp "$(find ../build -maxdepth 3 -type f -name ffmpeg -perm -u+x | head -1)" "$OUT/ffmpeg"
cp "$(find ../build -maxdepth 3 -type f -name ffprobe -perm -u+x | head -1)" "$OUT/ffprobe"
"$OUT/ffmpeg" -hide_banner -decoders 2>/dev/null | grep -i teletext
echo "TTX_HOST_OK $OUT"
