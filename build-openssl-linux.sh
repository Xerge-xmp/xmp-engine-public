#!/bin/bash
# build-openssl-linux.sh — static, PIC OpenSSL for the LINUX engine's FFmpeg TLS (https:// streams).
#
# WHY: the Linux FFmpeg was configured without any TLS backend since the build system went in
# (2026-07-15), so the shipped mpv/xmpe/libmpv could not open a single https:// URL — "No protocol
# handler found to open URL https://…" / "https or dtls protocol not found, recompile FFmpeg with
# openssl" (measured 2026-09-30 on the packaged 1.0.4416 mpv). Every provider that streams over
# HTTPS played nothing on Linux: mpv fell straight back to its idle "Drop files or URLs" screen
# (bug_1a52fdbbcd44457d, CachyOS). Windows was fine (schannel); Android builds OpenSSL the same way
# as this script (build-xmp-android*.sh).
#
# Output: build-openssl-linux/{lib/libssl.a,lib/libcrypto.a,include,lib/pkgconfig} (gitignored,
# rebuilt per machine). STATIC: nothing new on the user's desktop (xmplayer_windows
# scripts/linux-package-gate.sh refuses a package that needs libssl/libcrypto from the host).
# openssldir=/etc/ssl — the CA store every harness distro has (only used if verification is on).
#
# Idempotent: returns immediately when the prefix already holds the pkg-config file.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OPENSSL_VERSION="3.3.0"          # same version the Android engine builds
PREFIX="$SCRIPT_DIR/build-openssl-linux"
if [ -f "$PREFIX/lib/pkgconfig/openssl.pc" ] && [ -f "$PREFIX/lib/libssl.a" ]; then
    echo "  OpenSSL (linux, static) already built at $PREFIX"
    exit 0
fi
echo "  Building OpenSSL ${OPENSSL_VERSION} (linux x86_64, static, PIC) -> $PREFIX"
TAR="$SCRIPT_DIR/openssl-${OPENSSL_VERSION}.tar.gz"
if [ ! -f "$TAR" ]; then
    curl -4 -fsSL --retry 3 "https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz" -o "$TAR"
fi
WORK="$(mktemp -d)"
# Built OUTSIDE the repo: openssl-3.3.0/ in the repo is the Android in-tree build; never touch it.
tar xzf "$TAR" -C "$WORK"
cd "$WORK/openssl-${OPENSSL_VERSION}"
./Configure linux-x86_64 no-shared no-tests -fPIC \
    --prefix="$PREFIX" --libdir=lib --openssldir=/etc/ssl >/dev/null
make -j"$(nproc)" >/dev/null
make install_sw >/dev/null
cd "$SCRIPT_DIR"
rm -rf "$WORK"
[ -f "$PREFIX/lib/libssl.a" ] && [ -f "$PREFIX/lib/pkgconfig/openssl.pc" ] || { echo "  OpenSSL build FAILED"; exit 1; }
echo "  OpenSSL built: $PREFIX"
