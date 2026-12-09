/* Reference dump of libzvbi's teletext character tables, for XMP-dvrhub's TeletextCharsetsTest.
 * Lines:  G0 <font> <code> <unicode>   G2 <font> <code> <unicode>   AC <accent> <code> <unicode> */
#include <stdio.h>
#include "lang.h"
int main(void) {
    for (int f = 0; f < 88; f++) {
        struct vbi_font_descr *d = vbi_font_descriptors + f;
        if (!d->G0) continue;
        for (int c = 0x20; c <= 0x7F; c++) {
            printf("G0 %d %d %u\n", f, c, vbi_teletext_unicode(d->G0, d->subset, c));
            printf("G2 %d %d %u\n", f, c, vbi_teletext_unicode(d->G2, NO_SUBSET, c));
        }
    }
    for (int a = 0; a < 16; a++)
        for (int c = 0x20; c <= 0x7F; c++)
            printf("AC %d %d %u\n", a, c, vbi_teletext_composed_unicode(a, c));
    return 0;
}
