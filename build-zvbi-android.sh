#!/usr/bin/env bash
# build-zvbi-android.sh <abi> <target-triple> <api-level> <ndk-root>
#
# NOT PART OF THE ENGINE BUILD (MD/ANDROID_ENGINE_LICENCE_SPEC.md S1). The Android engine is LGPL v3 and decodes
# teletext with FFmpeg's own xmp_teletext; libzvbi is never linked into it. This script stays for the reference dumps
# only (zvbi-ref-dump.sh: libzvbi's tables for XMP-dvrhub's tests) and builds libzvbi + GNU libiconv as STATIC,
# position-independent libraries into build-zvbi-<abi>/ (iconv: bionic has it only from API 28, the engine targets 21).
#
# Licences: GNU libiconv 1.17 (ftp.gnu.org) is LGPL. zvbi 0.2.44 (github.com/zapping-vbi/zvbi) is NOT all LGPL: the
# project is GPL-2+, src/* LGPL-2+, and src/packet-830.* and src/pdc.* are GPL-2 only and called from src/packet.c —
# anything linking this libzvbi.a is GPL (zvbi-0.2.44/COPYING.md). Sources kept unpacked next to this script.
set -euo pipefail

ABI="$1"; TARGET="$2"; API="$3"; NDK_ROOT="$4"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PREFIX="$SCRIPT_DIR/build-zvbi-$ABI"
TC="$NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64"
SYSROOT="$TC/sysroot"

write_pc() {
    # meson sets PKG_CONFIG_SYSROOT_DIR from the cross file's sys_root, and pkg-config prefixes it to every -I / -L
    # (it rewrites -isystem too): the include path is written RELATIVE TO THE SYSROOT, so sysroot + it = the prefix;
    # the archives get the same treatment (meson prefixes their paths as well).
    local rel; rel="$(realpath -m --relative-to="$SYSROOT" "$PREFIX")"
    mkdir -p "$PREFIX/lib/pkgconfig"
    cat > "$PREFIX/lib/pkgconfig/zvbi-0.2.pc" <<PCEOF
prefix=$PREFIX
Name: ZVBI
Description: VBI decoding library (static, Android $ABI)
Version: 0.2.44
Libs: /$rel/lib/libzvbi.a /$rel/lib/libiconv.a -lm
Cflags: -I/$rel/include
PCEOF
}

if [ -f "$PREFIX/lib/libzvbi.a" ] && [ -f "$PREFIX/lib/libiconv.a" ]; then
    write_pc
    echo "  zvbi + iconv already built at $PREFIX"
    exit 0
fi

export CC="$TC/bin/${TARGET}${API}-clang"
export CXX="$TC/bin/${TARGET}${API}-clang++"
export AR="$TC/bin/llvm-ar" RANLIB="$TC/bin/llvm-ranlib" STRIP="$TC/bin/llvm-strip" NM="$TC/bin/llvm-nm"
export CFLAGS="--sysroot=$SYSROOT -fPIC -O2 -DANDROID"
export LDFLAGS="--sysroot=$SYSROOT -fPIC"
# armv7: the NDK's clang triple is armv7a-linux-androideabi, autoconf's host is arm-linux-androideabi
HOST="$TARGET"; [ "$TARGET" = "armv7a-linux-androideabi" ] && HOST="arm-linux-androideabi"

cd "$SCRIPT_DIR"

# ----- GNU libiconv (static) -----
ICONV_VER=1.17
if [ ! -d "libiconv-$ICONV_VER" ]; then
    [ -f "libiconv-$ICONV_VER.tar.gz" ] || wget -q "https://ftp.gnu.org/pub/gnu/libiconv/libiconv-$ICONV_VER.tar.gz"
    tar xf "libiconv-$ICONV_VER.tar.gz"
fi
if [ ! -f "$PREFIX/lib/libiconv.a" ]; then
    rm -rf "libiconv-$ICONV_VER/build-$ABI"; mkdir -p "libiconv-$ICONV_VER/build-$ABI"
    ( cd "libiconv-$ICONV_VER/build-$ABI" && ../configure --host="$HOST" --prefix="$PREFIX" \
        --enable-static --disable-shared --with-pic --disable-nls --enable-extra-encodings=no >/dev/null \
      && make -j"$(nproc)" >/dev/null && make install >/dev/null )
fi
echo "  libiconv $ICONV_VER -> $PREFIX"

# ----- zvbi (static) -----
ZVBI_VER=0.2.44
if [ ! -d "zvbi-$ZVBI_VER" ]; then
    [ -f "zvbi-$ZVBI_VER.tar.gz" ] || wget -q -O "zvbi-$ZVBI_VER.tar.gz" "https://github.com/zapping-vbi/zvbi/archive/refs/tags/v$ZVBI_VER.tar.gz"
    tar xf "zvbi-$ZVBI_VER.tar.gz"
fi
if [ ! -f "zvbi-$ZVBI_VER/configure" ]; then
    ( cd "zvbi-$ZVBI_VER" && autoreconf -fi ) > "zvbi-autoreconf.log" 2>&1 || true
    [ -f "zvbi-$ZVBI_VER/configure" ] || { echo "  zvbi: autoreconf made no configure (autoconf/automake/libtool/autopoint installed?) - see zvbi-autoreconf.log"; exit 1; }
fi
# zvbi's misc.h #undef's __i386__ / __i686__ (a leftover from gcc's #cpu assertions): bionic's sys/user.h then sees no
# architecture on x86 and stops with "Unsupported architecture". The compiler's own definitions are kept.
sed -i -e 's|^#undef __i386__$|/* XMP: __i386__ kept - bionic needs it */|' -e 's|^#undef __i686__$|/* XMP: __i686__ kept */|' "zvbi-$ZVBI_VER/src/misc.h"
# bionic has pthreads in libc and no libpthread: zvbi's configure links -lpthread (and its fallback test calls
# pthread_create undeclared, an error under this clang). An empty archive satisfies it; the symbols come from libc.
"$AR" rcs "$PREFIX/lib/libpthread.a"
rm -rf "zvbi-$ZVBI_VER/build-$ABI"; mkdir -p "zvbi-$ZVBI_VER/build-$ABI"
( cd "zvbi-$ZVBI_VER/build-$ABI" && \
  CPPFLAGS="-I$PREFIX/include" LDFLAGS="$LDFLAGS -L$PREFIX/lib" LIBS="-liconv" \
  ../configure --host="$HOST" --prefix="$PREFIX" --enable-static --disable-shared --with-pic \
    --disable-nls --disable-dvb --disable-bktr --disable-proxy --disable-v4l --without-x --without-doxygen \
    --with-libiconv-prefix="$PREFIX" \
    ac_cv_func_pthread_cancel=no ac_cv_header_langinfo_h=no \
    ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes >/dev/null \
  && make -C src -j"$(nproc)" libzvbi.la >/dev/null \
  && make -C src install-libLTLIBRARIES install-includeHEADERS >/dev/null 2>&1 || make -C src install >/dev/null )
write_pc
echo "  zvbi $ZVBI_VER -> $PREFIX"
ls -la "$PREFIX/lib/"*.a
