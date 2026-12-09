#!/bin/bash
# TOOLS/teletext-tables-check.sh — xmp_teletext's tables against libzvbi's, over every input (MD/ANDROID_ENGINE_LICENCE_SPEC.md
# S2): Hamming 8/4, 16-bit, 24/18 and parity (256 / 65536 / 16777216 inputs), the character sets (every set, national
# subset and code), the accented letters (every accent and letter) and the 88 character set designations. The decoder's
# code is taken from its own source (the blocks between its section markers) and built beside libzvbi 0.2.44
# (TOOLS/teletext-host-build.sh's ~/ttx-host/zvbi). Run inside WSL. Prints TABLES SAME: PASS / FAIL.
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
set -eu
SRC=$ENGINE_DIR/subprojects/ffmpeg/libavcodec/xmp_teletextdec.c
ZP=~/ttx-host/zvbi
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
sed -n '/^\/\* lang\.h \*\//,/^typedef struct FontDescr/p' "$SRC" > "$W/lang.inc"
sed -n '/^\/\* ── the character sets/,/^\/\* ── Hamming/p' "$SRC" | sed '$d' >> "$W/lang.inc"
sed -n '/^\/\* ── Hamming/,/^\/\* ── libzvbi.s data/p' "$SRC" | sed '$d' > "$W/ham.inc"
cat > "$W/check.c" <<'C'
#include <stdio.h>
#include <stdint.h>
#include <libzvbi.h>
#define av_cold
static int av_popcount(uint32_t x) { return __builtin_popcount(x); }
#include "lang.inc"
#include "ham.inc"
/* libzvbi's lang.h, internal */
struct zvbi_font_descr { int G0, G2, subset; char *label; };
extern struct zvbi_font_descr vbi_font_descriptors[88];
extern unsigned int vbi_teletext_unicode(int s, int n, unsigned int c);
extern unsigned int vbi_teletext_composed_unicode(unsigned int a, unsigned int c);
static long bad;
#define DIFF(...) do { if (bad++ < 8) printf(__VA_ARGS__); } while (0)
int main(void)
{
    long n_ham = 0, n_cs = 0;
    init_static_tables();
    for (int c = 0; c < 256; c++) {
        uint8_t b[2] = { (uint8_t)c, 0 };
        if (unham8(c) != vbi_unham8(c)) DIFF("unham8 %02x: xmp %d libzvbi %d\n", c, unham8(c), vbi_unham8(c));
        if (unpar8(c) != vbi_unpar8(c)) DIFF("unpar8 %02x: xmp %d libzvbi %d\n", c, unpar8(c), vbi_unpar8(c));
        if (par8(c) != vbi_par8(c)) DIFF("par8 %02x: xmp %02x libzvbi %02x\n", c, par8(c), vbi_par8(c));
        if (c < 16 && ham8(c) != vbi_ham8(c)) DIFF("ham8 %x: xmp %02x libzvbi %02x\n", c, ham8(c), vbi_ham8(c));
        for (int d = 0; d < 256; d++) {
            b[1] = d;
            if (unham16p(b) != vbi_unham16p(b)) DIFF("unham16p %02x %02x\n", c, d);
            n_ham++;
        }
    }
    for (uint32_t w = 0; w < (1u << 24); w++) {
        uint8_t b[3] = { w & 0xFF, (w >> 8) & 0xFF, w >> 16 };
        int x = unham24p(b), z = vbi_unham24p(b);
        if ((x < 0) != (z < 0) || (x >= 0 && x != z)) DIFF("unham24p %06x: xmp %d libzvbi %d\n", w, x, z);
        n_ham++;
    }
    for (int s = LATIN_G0; s <= SMOOTH_MOSAIC_G3; s++)
        for (int n = 0; n < 14; n++)
            for (unsigned c = 0x20; c <= 0x7F; c++) {
                if (s == BLOCK_MOSAIC_G1 && c >= 0x40 && c < 0x60)
                    continue;             /* libzvbi asserts these never come */
                if (s != LATIN_G0 && n)
                    continue;             /* the subset applies to Latin G0 only */
                if (teletext_unicode(s, n, c) != vbi_teletext_unicode(s, n, c))
                    DIFF("unicode set %d subset %d %02x: xmp %04x libzvbi %04x\n", s, n, c,
                         teletext_unicode(s, n, c), vbi_teletext_unicode(s, n, c));
                n_cs++;
            }
    for (unsigned a = 0; a < 16; a++)
        for (unsigned c = 0x20; c <= 0x7F; c++) {
            if (composed_unicode(a, c) != vbi_teletext_composed_unicode(a, c))
                DIFF("composed %x %02x: xmp %04x libzvbi %04x\n", a, c, composed_unicode(a, c), vbi_teletext_composed_unicode(a, c));
            n_cs++;
        }
    for (int i = 0; i < 88; i++) {
        if (font_descriptors[i].G0 != vbi_font_descriptors[i].G0 || font_descriptors[i].G2 != vbi_font_descriptors[i].G2 ||
            font_descriptors[i].subset != vbi_font_descriptors[i].subset)
            DIFF("designation %d differs\n", i);
        n_cs++;
    }
    printf("%s (%ld differ; %ld Hamming / parity inputs, %ld character set entries)\n",
           bad ? "TABLES SAME: FAIL" : "TABLES SAME: PASS", bad, n_ham, n_cs);
    return bad != 0;
}
C
gcc -O2 -std=gnu11 -Wno-unused-function -I"$ZP/include" -I"$W" -o "$W/check" "$W/check.c" "$ZP/lib/libzvbi.a" -lpthread -lm
"$W/check"
