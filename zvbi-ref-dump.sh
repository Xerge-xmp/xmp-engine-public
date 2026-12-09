#!/usr/bin/env bash
# builds zvbi-ref-dump.c against zvbi's own lang.c (host gcc) and writes the reference table
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$(dirname "$0")" || exit 3
S=zvbi-0.2.44/src
gcc -w -DHAVE_CONFIG_H -I$S -Izvbi-0.2.44/build-x86 -I. zvbi-ref-dump.c $S/lang.c -o /tmp/zvbi-ref-dump 2> zvbi-ref-dump.err || { echo BUILD FAILED; head -5 zvbi-ref-dump.err; exit 1; }
/tmp/zvbi-ref-dump > $ENGINE_DIR/../XMP-dvrhub/app/src/test/resources/teletext/zvbi-charsets.txt
wc -l $ENGINE_DIR/../XMP-dvrhub/app/src/test/resources/teletext/zvbi-charsets.txt
