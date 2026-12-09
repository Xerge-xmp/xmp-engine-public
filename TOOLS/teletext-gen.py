#!/usr/bin/env python3
"""TOOLS/teletext-gen.py <out dir> — transport streams with teletext pages that use what no capture we have carries
(MD/ANDROID_ENGINE_LICENCE_SPEC.md S2): Level 2.5 / 3.5 enhancement data, X/28 and M/29 designations and colour maps,
objects through the MOT and (G)POP pages, DRCS, the FLOF and TOP navigation rows, libzvbi's page cache rules, serial
mode, damaged packets and a channel switch. TOOLS/teletext-compare.sh runs both decoders on them; libzvbi is the
reference, so the files need no expected output. Packets follow ETS 300 706, the PES / data units EN 300 472.
"""
import os
import sys
import zlib

# ── coding ────────────────────────────────────────────────────────────────────────────────────────────────────────

def ham8(v):
    d1, d2, d3, d4 = v & 1, (v >> 1) & 1, (v >> 2) & 1, (v >> 3) & 1
    p1, p2, p3 = 1 ^ d1 ^ d3 ^ d4, 1 ^ d1 ^ d2 ^ d4, 1 ^ d1 ^ d2 ^ d3
    p4 = 1 ^ p1 ^ d1 ^ p2 ^ d2 ^ p3 ^ d3 ^ d4
    return p1 | d1 << 1 | p2 << 2 | d2 << 3 | p3 << 4 | d3 << 5 | p4 << 6 | d4 << 7


def par(c):
    c &= 0x7F
    return c | (0 if bin(c).count('1') & 1 else 0x80)


def ham24(d):
    """18 data bits -> 3 bytes (D1 at B3 ... ), odd parity tests"""
    w = 0
    pos = [3, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15, 17, 18, 19, 20, 21, 22, 23]
    for i, b in enumerate(pos):
        if d >> i & 1:
            w |= 1 << (b - 1)
    for t in range(5):
        mask = sum(1 << (b - 1) for b in range(1, 24) if b & (1 << t))
        if not bin(w & mask).count('1') & 1:
            w |= 1 << ((1 << t) - 1)
    if not bin(w).count('1') & 1:
        w |= 1 << 23
    return bytes([w & 0xFF, (w >> 8) & 0xFF, w >> 16])


def triplet(address, mode, data):
    return ham24((address & 0x3F) | (mode & 0x1F) << 6 | (data & 0x7F) << 11)


def text(s, n=40):
    """characters as G0 codes (str or bytes, control codes allowed), padded with spaces, odd parity"""
    b = s.encode('latin-1') if isinstance(s, str) else bytes(s)
    b = (b + b' ' * n)[:n]
    return bytes(par(c) for c in b)


class Bits:
    """the bit stream of X/28 and M/29 (18 bits per triplet, least significant first)"""
    def __init__(self):
        self.v, self.n = 0, 0

    def put(self, value, count):
        self.v |= (value & ((1 << count) - 1)) << self.n
        self.n += count
        return self

    def skip_triplet(self):
        self.n = (self.n + 17) // 18 * 18 + 18 if self.n % 18 else self.n + 18
        return self

    def triplets(self):
        return b''.join(ham24((self.v >> (18 * i)) & 0x3FFFF) for i in range(13))


def rev5(x):
    return int('{:05b}'.format(x & 31)[::-1], 2)

# ── packets ───────────────────────────────────────────────────────────────────────────────────────────────────────

def address(mag, row):
    return bytes([ham8((mag & 7) | (row & 1) << 3), ham8(row >> 1)])


def header(mag, page, subcode=0, erase=True, c5=0, c6=0, c7=0, c8=0, c9=0, c10=0, serial=0, national=0, title='',
           bad_page=False):
    """packet X/0: page (2 hex digits), subcode S1-S4, C4 erase ... C14; national = the 3 option bits C12 C13 C14"""
    units, tens = page & 15, page >> 4
    s1, s2, s3, s4 = subcode & 15, (subcode >> 4) & 7, (subcode >> 8) & 15, (subcode >> 12) & 3
    c12, c13, c14 = (national >> 2) & 1, (national >> 1) & 1, national & 1
    b = address(mag, 0) + bytes([
        (ham8(units) ^ 0x03) if bad_page else ham8(units), ham8(tens),
        ham8(s1), ham8(s2 | (8 if erase else 0)), ham8(s3), ham8(s4 | c5 << 2 | c6 << 3),
        ham8(c7 | c8 << 1 | c9 << 2 | c10 << 3), ham8(serial | c12 << 1 | c13 << 2 | c14 << 3)])
    return b + text(title, 32)


def row(mag, n, s):
    return address(mag, n) + text(s)


def raw_row(mag, n, data40):
    return address(mag, n) + bytes(data40)


def x26(mag, designation, trips):
    trips = list(trips) + [triplet(63, 0x1F, 0)] * (13 - len(trips))   # filled with termination markers
    return address(mag, 26) + bytes([ham8(designation)]) + b''.join(trips[:13])


def page_link(mag, pgno, subno=0x3F7F):
    """6 bytes of a X/27/0 link: page relative to the magazine"""
    m = ((pgno >> 8) & 7) ^ (mag & 7)
    b1 = pgno & 0xFF
    b2 = (subno & 0x7F) | ((m & 1) << 7)
    b3 = ((subno >> 8) & 0x3F) | ((m >> 1) << 6)
    return bytes([ham8(b1 & 15), ham8(b1 >> 4), ham8(b2 & 15), ham8(b2 >> 4), ham8(b3 & 15), ham8(b3 >> 4)])


def x27_0(mag, links, show_row24=True):
    body = b''.join(page_link(mag, l) for l in (links + [0x8FF] * 6)[:6])
    control = 8 if show_row24 else 0
    return address(mag, 27) + bytes([ham8(0)]) + body + bytes([ham8(control), 0x00, 0x00])


def x27_4(mag, links):
    """compositional links: (function 0..3, pgno, subno) * 6 — libzvbi takes them by position: 0 GPOP, 1 POP (and
    normal DRCS), 2 GDRCS. libzvbi reads the page tens from bits 15-18 of the 18-bit triplet: tens 0-7 only."""
    body = b''
    for fn, pgno, subno in (links + [(0, 0x8FF, 0)] * 6)[:6]:
        m = ((pgno >> 8) & 7) ^ (mag & 7)
        t1 = (fn & 3) | ((pgno & 0x0F) << 7) | (m << 12) | (((pgno >> 4) & 7) << 15)
        t2 = (subno & 0x7FFF) << 3
        body += ham24(t1 & 0x3FFFF) + ham24(t2 & 0x3FFFF)
    return address(mag, 27) + bytes([ham8(4)]) + body + bytes([ham8(0), 0x00, 0x00])


def x28_0(mag, packet, designation, function=0, charset0=0, charset1=0, colors=None, screen=0, row_color=0,
          black_bg=0, remap=0, panels=(0, 0, 0, 0)):
    bs = Bits().put(function, 4).put(0, 3)
    if designation in (0, 4):
        bs.put(charset0, 7).put(charset1, 7).put(panels[0], 1).put(panels[1], 1).put(panels[2], 1).put(panels[3], 4)
        for c in (colors or [0x000] * 16):
            bs.put(c, 12)
        bs.put(screen, 5).put(row_color, 5).put(black_bg, 1).put(remap, 3)
    return address(mag, packet) + bytes([ham8(designation)]) + bs.triplets()


def x28_1(mag, packet, clut):
    bs = Bits().put(0, 18)
    for v in clut:
        bs.put(rev5(v), 5)
    return address(mag, packet) + bytes([ham8(1)]) + bs.triplets()


def x28_3(mag, function, modes):
    bs = Bits().put(function, 4).put(0, 3).put(0, 11)
    for m in modes:
        bs.put(m, 4)
    return address(mag, 28) + bytes([ham8(3)]) + bs.triplets()


def p830(initial_pgno, initial_subno=0x3F7F, designation=0):
    return address(0, 30) + bytes([ham8(designation)]) + page_link(0, initial_pgno, initial_subno) + text('', 33)

# ── PES / TS ──────────────────────────────────────────────────────────────────────────────────────────────────────

REV = bytes(int('{:08b}'.format(i)[::-1], 2) for i in range(256))


def crc32_mpeg(data):
    crc = 0xFFFFFFFF
    for b in data:
        crc ^= b << 24
        for _ in range(8):
            crc = (crc << 1) ^ 0x04C11DB7 if crc & 0x80000000 else crc << 1
            crc &= 0xFFFFFFFF
    return crc


class Mux:
    PMT_PID, TTX_PID, PCR_PID = 0x100, 0x101, 0x102

    def __init__(self, pages):
        """pages: [(language, type, magazine, page)] for the teletext descriptor"""
        self.out = bytearray()
        self.cc = {}
        self.pts = 90000
        self.pending = []
        self.psi(0, self.pat())
        self.psi(self.PMT_PID, self.pmt(pages))

    def ts(self, pid, payload, start):
        cc = self.cc.get(pid, 0)
        self.cc[pid] = (cc + 1) & 15
        assert len(payload) == 184
        self.out += bytes([0x47, (0x40 if start else 0) | pid >> 8, pid & 0xFF, 0x10 | cc]) + payload

    def pcr(self, base):
        """an adaptation-field-only packet on the PCR PID"""
        b = bytes([(base >> 25) & 0xFF, (base >> 17) & 0xFF, (base >> 9) & 0xFF, (base >> 1) & 0xFF,
                   ((base & 1) << 7) | 0x7E, 0x00])
        cc = self.cc.get(self.PCR_PID, 0)
        af = bytes([183, 0x10]) + b + bytes([0xFF]) * (183 - 7)
        self.out += bytes([0x47, self.PCR_PID >> 8, self.PCR_PID & 0xFF, 0x20 | cc]) + af

    def psi(self, pid, section):
        payload = bytes([0]) + section
        self.ts(pid, payload + b'\xff' * (184 - len(payload)), True)

    def pat(self):
        body = bytes([0x00, 0x01, 0xC1, 0x00, 0x00, 0x00, 0x01, 0xE0 | self.PMT_PID >> 8, self.PMT_PID & 0xFF])
        sec = bytes([0x00, 0xB0, len(body) + 4]) + body
        return sec + crc32_mpeg(sec).to_bytes(4, 'big')

    def pmt(self, pages):
        desc = b''.join(lang.encode() + bytes([t << 3 | (mag & 7), page]) for lang, t, mag, page in pages)
        es = bytes([0x06, 0xE0 | self.TTX_PID >> 8, self.TTX_PID & 0xFF, 0xF0, len(desc) + 2, 0x56, len(desc)]) + desc
        body = bytes([0x00, 0x01, 0xC1, 0x00, 0x00, 0xE0 | self.PCR_PID >> 8, self.PCR_PID & 0xFF, 0xF0, 0x00]) + es
        sec = bytes([0x02, 0xB0, len(body) + 4]) + body
        return sec + crc32_mpeg(sec).to_bytes(4, 'big')

    def packet(self, p):
        assert len(p) == 42, len(p)
        self.pending.append(p)
        if len(self.pending) == 3:
            self.flush()

    def flush(self):
        if not self.pending:
            return
        units = b''
        for p in (self.pending + [None] * 3)[:3]:
            if p is None:
                units += bytes([0xFF, 0x2C]) + b'\xff' * 44
            else:
                units += bytes([0x03, 0x2C, 0xE0 | 21, 0xE4]) + bytes(REV[b] for b in p)
        pts = self.pts
        self.pcr(pts - 1800)              # the demuxer keeps a teletext PTS only near the program clock
        ptsb = bytes([0x21 | ((pts >> 29) & 0x0E), (pts >> 22) & 0xFF, 0x01 | ((pts >> 14) & 0xFE),
                      (pts >> 7) & 0xFF, 0x01 | ((pts << 1) & 0xFE)])
        pes = bytes([0, 0, 1, 0xBD]) + (184 - 6).to_bytes(2, 'big') + bytes([0x84, 0x80, 0x24]) + ptsb + b'\xff' * 31
        pes += bytes([0x10]) + units
        self.ts(self.TTX_PID, pes, True)
        self.pending = []
        self.pts += 3600                  # 40 ms per PES

    def packets(self, ps):
        for p in ps:
            self.packet(p)

    def gap(self, n=1):
        """n PES of stuffing only: time passes"""
        self.flush()
        for _ in range(n):
            self.pending = [None]
            self.flush()

    def save(self, path):
        self.flush()
        open(path, 'wb').write(self.out)

# ── the files ─────────────────────────────────────────────────────────────────────────────────────────────────────

SUB = dict(c6=1, c7=1)                    # a subtitle page: subtitle flag, header suppressed


def net(pgno, network='XMP TEST', clock='12:00:00'):
    """a header text as a network sends it: name, page number, the clock in the last 8 characters"""
    return ('%s %03X' % (network, pgno)).ljust(24)[:24] + clock
START, END = b'\x0b\x0b', b'\x0a\x0a'     # start box, end box


def enhancement_colours(path):
    """X/26 on a subtitle page and on a normal page: colours (CLUT 0-3), full row / screen colour, set active position,
    display attributes, flash, G0 / G2 / accented / G1 / G3 characters, modified designation, origin modifier, a letter
    with no Unicode form; colour 13 / 14 (column_41's write)"""
    m = Mux([('eng', 2, 0, 0x88), ('eng', 2, 7, 0x77)])
    for rep in range(2):
        m.packets([
            header(0, 0x88, **SUB, title='888'),
            row(0, 20, b'\x07' + START + b'Colours by X/26 here' + END),
            row(0, 22, b'\x03' + START + b'and a second row.' + END),
            x26(0, 0, [
                triplet(40 + 20, 0x04, 3),          # set active position row 20 col 3
                triplet(5, 0x00, 13),               # foreground colour 13 (CLUT 1)
                triplet(9, 0x03, 14),               # background colour 14
                triplet(12, 0x00, 18),              # foreground 18 (CLUT 2)
                triplet(15, 0x0F, 0x41),            # G2 character
                triplet(16, 0x12, 0x65),            # e acute
                triplet(17, 0x1F, 0x58),            # X with caron: no Unicode form
                triplet(18, 0x07, 1),               # flash
                triplet(40 + 22, 0x01, 0x19),       # full row colour row 22 (s=0, colour 25)
                triplet(4, 0x0C, 0x31),             # display attributes: double height, invert, underline
                triplet(8, 0x09, 0x41),             # G0 character
                triplet(10, 0x08, 36),              # modified designation: Cyrillic 2
                triplet(11, 0x09, 0x52),            # G0 character in that set
            ]),
            x26(0, 1, [
                triplet(12, 0x01, 0x35),            # G1 mosaic contiguous
                triplet(13, 0x01, 0x41),            # G1 code 0x41: a G0 letter
                triplet(14, 0x02, 0x47),            # G3 smooth mosaic
                triplet(15, 0x0B, 0x48),            # G3 (level 2.5 mode)
                triplet(16, 0x03, 8),               # background transparent black
                triplet(40 + 23, 0x10, 2),          # origin modifier (no object: no effect)
                triplet(40 + 23, 0x04, 20),
                triplet(21, 0x0C, 0x46),            # double width + boxed / semi-transparent + conceal
                triplet(25, 0x10, 0x20),            # no accent: G0
                triplet(26, 0x10, 0x2A),            # no accent, 0x2A: @
                triplet(63, 0x1F, 0),
            ]),
            header(7, 0x77, **SUB, title='777'),
            row(7, 21, b'\x06' + START + b'Seven seven seven' + END),
            x26(7, 0, [
                triplet(40 + 21, 0x01, 0x60 | 4),   # full row colour, s=3: this and following rows
                triplet(40 + 21, 0x04, 5),
                triplet(5, 0x00, 8),                # foreground transparent black: row colour
                triplet(7, 0x0C, 0x02),             # boxed / semi-transparent on a subtitle page
                triplet(40 + 23, 0x0B, 0x12),       # PDC: finishing time: libzvbi arms its check
                triplet(40 + 23, 0x04, 1),          # the next row triplet: enhancement fails, Level 1 shown
                triplet(63, 0x1F, 0),
            ]),
            header(1, 0x00, title=net(0x100)),
            row(1, 1, b'\x01Page one hundred, normal page'),
            row(1, 2, b'\x12\x1a\x7f\x7f\x7f\x19\x7f\x7f mosaics'),
            row(1, 3, b'\x0d\x02Double height' + b' ' * 20 + b'\x16\x7f\x7f\x7f'),
            row(1, 5, b'\x03\x1d\x00Black on yellow \x1c back'),
            row(1, 6, b'\x0f\x05Double size'),
            row(1, 8, b'\x18Concealed\x04 then blue \x08flash\x09steady'),
            row(1, 10, b'\x14\x1e\x7f\x7f\x03text held\x1f\x14\x7f'),
            x26(1, 0, [
                triplet(40, 0x00, 0x04),            # full screen colour (row address 40 -> row 24)
                triplet(40 + 4, 0x04, 0),
                triplet(0, 0x00, 21), triplet(10, 0x03, 22), triplet(20, 0x00, 13), triplet(30, 0x03, 14),
                triplet(40 + 7, 0x07, 0x00),        # address row 7: reserved (address != 0x3F)
                triplet(0x3F, 0x07, 0x03),          # address display row 0 (s=0)
                triplet(2, 0x0F, 0x23),
                triplet(63, 0x1F, 0),
            ]),
            header(1, 0x01, title=net(0x101, clock='12:00:01')),
        ])
        m.gap(2)
    m.save(path)


def x28_m29(path):
    """X/28/0 format 1 (character sets, colour redefinition 16-31, default screen / row colour, colour table remapping),
    X/28/4 (colours 0-15), X/28/1 (DRCS CLUT); M/29/0, M/29/4 for magazine 2; ESC to the second set"""
    cols16 = [0x00F, 0x0F0, 0xF00, 0x0FF, 0xF0F, 0xFF0, 0x888, 0x123, 0x456, 0x789, 0xABC, 0xDEF, 0x135, 0x246, 0x357, 0x468]
    m = Mux([('gre', 2, 0, 0x01), ('rus', 2, 2, 0x01), ('pol', 2, 3, 0x33)])
    for rep in range(2):
        m.packets([
            # magazine 2 defaults: Russian + Ukrainian, colours 16-31 redefined, remap 3 (fg CLUT 1, bg CLUT 1)
            x28_0(2, 29, 0, charset0=36, charset1=37, colors=cols16, screen=2, row_color=5, remap=3),
            x28_0(2, 29, 4, colors=list(reversed(cols16))),
            header(0, 0x01, **SUB, title='801', national=5),
            x28_0(0, 28, 0, charset0=55, charset1=32, colors=cols16, screen=1, row_color=6, remap=5),
            x28_0(0, 28, 4, colors=list(reversed(cols16))),
            x28_1(0, 28, list(range(8)) + list(range(32))),
            row(0, 21, b'\x01' + START + b'Hello \x1bworld\x1b back' + END),
            row(0, 22, b'\x07' + START + b'\x05abc[\\]^_`{|}~' + END),
            x26(0, 0, [triplet(40 + 21, 0x04, 0), triplet(2, 0x00, 20), triplet(4, 0x03, 30), triplet(63, 0x1F, 0)]),
            header(2, 0x01, **SUB, title='201'),
            row(2, 21, b'\x02' + START + b'Magazine two \x1bsecond' + END),
            row(2, 22, b'\x06' + START + b'\x1dcolours\x1c' + END),
            header(3, 0x33, **SUB, title='333'),
            row(3, 21, b'\x07' + START + b'Dzie[ dobry, ]{d`!' + END),
            header(2, 0x02, title='P202', national=3),
            row(2, 1, b'\x01red\x02green\x1d\x04on green\x1c'),
            header(0, 0x02, title='P802'),
        ])
        m.gap(2)
    m.save(path)


class PopPage:
    """a (G)POP page: object pointers (packets 1-4, odd designation) and triplets (packets 3-25, even designation)"""
    def __init__(self, mag, page, subcode=0):
        self.mag, self.page, self.subcode = mag, page, subcode
        self.pointers, self.trips = {}, {}

    def define(self, address, typ, at, body):
        """an object of type typ (1 active, 2 adaptive, 3 passive) found by its 9-bit address: the pointer libzvbi
        reads (resolve_obj_address) points at triplet `at`, which holds the definition (mode 0x14 + type, its address
        bits) and is followed by the body triplets"""
        packet, i, half = (address >> 7) & 3, ((address >> 5) & 3) * 3 + typ, (address >> 4) & 1
        k = packet * 24 + i * 2 + half
        assert k % 26 >= 2 and k < 104, ('no pointer can be sent for', hex(address), typ)
        self.pointers[k] = at
        self.trips[at] = (40 | ((address >> 7) & 3), 0x14 + typ, address & 0x7F)
        for n, t in enumerate(body, 1):
            self.trips[at + n] = t

    def packets(self):
        ps = [header(self.mag, self.page, subcode=self.subcode, title='POP')]
        by_packet = {}
        for k, v in self.pointers.items():
            p, rem = k // 26 + 1, k % 26
            by_packet.setdefault(p, {}).setdefault(rem // 2, [0x1FF, 0x1FF])[rem % 2] = v
        rows = {}
        for idx, tr in self.trips.items():
            rows.setdefault(idx // 13 + 3, {})[idx % 13] = tr
        for p in range(1, 26):
            if p in by_packet:
                trips = [ham24(0x3FFFF)] * 13
                for t, (lo, hi) in by_packet[p].items():
                    trips[t] = ham24(lo | hi << 9)
                ps.append(address(self.mag, p) + bytes([ham8(1)]) + b''.join(trips))
            if p in rows:
                assert p not in by_packet, ('packet', p, 'holds pointers')
                trips = [triplet(63, 0x1F, 0x7F)] * 13
                for t, tr in rows[p].items():
                    trips[t] = triplet(*tr)
                ps.append(address(self.mag, p) + bytes([ham8(0)]) + b''.join(trips))
        return ps


def mot(mag, page_links, pops, drcs_links=()):
    """MOT mFE: page_links {page (BCD): (pop index, drcs index)}; pops [(level 0 / 1, index, pgno, type0, addr0,
    type1, addr1)] (packets 19-20 level 2.5, 22-23 level 3.5); drcs_links [(level, index, pgno)] (packets 21, 24)"""
    rows = {}
    for page, (pi, di) in page_links.items():
        tens, units = page >> 4, page & 15
        packet, i = tens // 2 + 1, (tens % 2) * 10 + units
        rows.setdefault(packet, [(ham8(0), ham8(0))] * 20)
        rows[packet] = list(rows[packet])
        rows[packet][i] = (ham8(pi), ham8(di))
    out = [header(mag, 0xFE, title='MOT')]
    for packet, pairs in sorted(rows.items()):
        out.append(address(mag, packet) + b''.join(bytes(p) for p in pairs))
    for level, packet0 in ((0, 19), (1, 22)):
        for half in range(2):
            body = b''
            for slot in range(4):
                idx = half * 4 + slot
                e = next((x for x in pops if x[0] == level and x[1] == idx), None)
                if e is None:
                    body += bytes([ham8(15)] * 10)
                    continue
                _, _, pgno, t0, a0, t1, a1 = e
                n = [(pgno >> 8) & 7, (pgno >> 4) & 15, pgno & 15, 0, 1, (t0 & 3) | (t1 & 3) << 2,
                     a0 & 15, (a0 >> 4) & 15, a1 & 15, (a1 >> 4) & 15]
                body += bytes(ham8(x) for x in n)
            out.append(address(mag, packet0 + half) + body)
    for level, packet in ((0, 21), (1, 24)):
        body = b''
        for idx in range(8):
            e = next((x for x in drcs_links if x[0] == level and x[1] == idx), None)
            pgno = e[2] if e else 0x8FF
            body += bytes([ham8((pgno >> 8) & 7), ham8((pgno >> 4) & 15), ham8(pgno & 15), ham8(0)])
        out.append(address(mag, packet) + body + bytes([ham8(0)] * 8))
    return out


def invoke(source, address, mode):
    """an object invocation triplet: source 1 local / 2 POP / 3 GPOP, the object's 9-bit address, mode 0x11-0x13"""
    return (32 | (source << 3) | ((address >> 7) & 3), mode, address & 0x7F)   # 40 local, 48 POP, 56 GPOP


def objects(path):
    """local objects, POP objects (MOT link and X/27/4), GPOP (X/27/4), default objects from the MOT (Level 2.5 and
    3.5 entries); active, adaptive, passive; a priority violation; a definition ending the page's own data; a
    pointer libzvbi reads past its pointer array (index 96)"""
    m = Mux([('eng', 2, 0, 0x88), ('eng', 2, 0, 0x90)])
    pop = PopPage(0, 0xF1, subcode=1)
    pop.define(0x011, 1, 26, [(40 + 2, 0x04, 1), (1, 0x00, 1), (2, 0x09, 0x4F), (3, 0x09, 0x42), (4, 0x09, 0x4A),
                               (40 + 3, 0x01, 2), (63, 0x1F, 0)])
    pop.define(0x051, 2, 40, [(0, 0x00, 6), (1, 0x09, 0x41), (2, 0x01, 0x3F), (63, 0x1F, 0)])
    pop.define(0x0B1, 3, 52, [(0, 0x09, 0x50), (1, 0x00, 2), (63, 0x1F, 0)])
    pop.define(0x0D1, 1, 60, [(40 + 1, 0x04, 0), (2, 0x09, 0x44), (63, 0x1F, 0)])
    pop.define(0x1E1, 3, 70, [(0, 0x09, 0x55), (63, 0x1F, 0)])          # packet 3, slot 3, passive: pointer 96 / 97
    pop27 = PopPage(0, 0x7C, subcode=1)
    pop27.pointers, pop27.trips = dict(pop.pointers), dict(pop.trips)
    gpop = PopPage(0, 0x7D, subcode=1)
    gpop.define(0x021, 1, 26, [(5, 0x00, 3), (6, 0x09, 0x47), (63, 0x1F, 0)])
    gpop.define(0x061, 2, 34, [(0, 0x09, 0x48), (63, 0x1F, 0)])
    mip = [header(0, 0xFD, title='MIP'),
           address(0, 8) + bytes([ham8(0x2), ham8(0x0)] * 10 + [ham8(0x2), ham8(0x0), ham8(0x6), ham8(0xE)] +
                                 [ham8(0x2), ham8(0x0)] * 8)]           # 8F0 normal, 8F1 POP (0xE6)
    for rep in range(2):
        m.packets(mip)
        m.packets(mot(0, {0x88: (1, 0), 0x90: (2, 0), 0x91: (1, 0), 0x92: (1, 0)},
                      [(0, 1, 0x8F1, 1, 0x011, 3, 0x0B1), (1, 2, 0x8F1, 2, 0x051, 1, 0x0D1), (0, 2, 0x8F3, 1, 0x11, 0, 0)]))
        m.packets(pop.packets())
        m.packets(pop27.packets())
        m.packets(gpop.packets())
        m.packets([
            header(0, 0x88, **SUB, title='888'),
            x27_4(0, [(0, 0x87D, 0), (1, 0x87C, 0), (2, 0x87B, 0), (3, 0x87A, 0)]),
            row(0, 21, b'\x07' + START + b'Objects on this row' + END),
            row(0, 22, b'\x07' + START + b'and on this one too' + END),
            x26(0, 0, [
                triplet(40 + 21, 0x04, 2),
                triplet(40 | 1 << 3, 0x11, (1 << 4) | 2),   # local active object: designation 1, triplet 2
                triplet(40 + 22, 0x04, 4),
                triplet(*invoke(2, 0x011, 0x11)),           # POP active (X/27/4 link 1: 87C)
                triplet(*invoke(2, 0x051, 0x12)),           # POP adaptive
                triplet(*invoke(2, 0x1E1, 0x13)),           # POP passive, pointer 96
                triplet(*invoke(3, 0x021, 0x11)),           # GPOP active (X/27/4 link 0)
                triplet(*invoke(3, 0x061, 0x12)),           # GPOP adaptive
                triplet(0, 0x00, 1),
                triplet(63, 0x1F, 0),
            ]),
            x26(0, 1, [
                triplet(63, 0x1F, 0), triplet(63, 0x1F, 0),
                triplet(40 + 1, 0x04, 0), triplet(3, 0x09, 0x5A), triplet(4, 0x00, 5),   # the local object's body
                triplet(40 | 1 << 3, 0x15, 0x12),           # a definition: ends it
            ]),
            header(0, 0x90, **SUB, title='890'),
            row(0, 21, b'\x02' + START + b'Default objects (MOT) only' + END),
            header(0, 0x91, title='P891 normal'),
            row(0, 1, b'\x03Normal page with a passive object'),
            x26(0, 0, [triplet(40 + 1, 0x04, 0), triplet(*invoke(2, 0x0B1, 0x13)),
                       triplet(*invoke(2, 0x011, 0x11)),          # active inside nothing: fine at top level
                       triplet(63, 0x1F, 0)]),
            header(0, 0x92, title='P892'),
            row(0, 1, b'\x03passive invoking active: priority'),
            x26(0, 0, [triplet(40 + 1, 0x04, 0), triplet(*invoke(2, 0x0B1, 0x13)), triplet(63, 0x1F, 0)]),
            header(0, 0x93, title='P893'),
        ])
        m.gap(2)
    m.save(path)


def drcs(path):
    """a DRCS page (X/28/3 modes, one PTU damaged), invoked through X/27/4 and through the MOT"""
    m = Mux([('eng', 2, 0, 0x88), ('eng', 2, 0, 0x89)])
    for rep in range(2):
        ps = [header(0, 0x7A, subcode=0, title='DRCS'), x28_3(0, 5, [0] * 10 + [1] * 2 + [3] + [15] * 35)]
        for r in range(1, 25):
            data = [par(0x40 | (r + i) % 64) for i in range(40)]
            if r == 7:
                data[3] = 0x41          # even parity: a damaged pattern transfer unit
            ps.append(raw_row(0, r, data))
        ps += [header(0, 0x7B, subcode=0, title='GDRCS'), x28_3(0, 4, [0] * 48)]
        for r in range(1, 25):
            ps.append(raw_row(0, r, [par(0x40 | i) for i in range(40)]))
        m.packets(ps)
        m.packets(mot(0, {0x89: (0, 1)}, [], drcs_links=[(0, 1, 0x87A), (1, 0, 0x87B)]))
        m.packets([
            header(0, 0x88, **SUB, title='888'),
            x27_4(0, [(0, 0x87D, 0), (1, 0x87A, 0), (2, 0x87B, 0), (3, 0x87A, 0)]),
            row(0, 21, b'\x07' + START + b'DRCS: here' + END),
            x26(0, 0, [triplet(40 + 21, 0x04, 0), triplet(40 + 21, 0x18, 0x40),
                       triplet(9, 0x0D, 0x41), triplet(10, 0x0D, 0x05), triplet(63, 0x1F, 0)]),
            header(0, 0x89, **SUB, title='889'),
            row(0, 21, b'\x07' + START + b'DRCS via MOT, bad PTU' + END),
            x26(0, 0, [triplet(40 + 21, 0x04, 0), triplet(5, 0x0D, 0x40 | 12), triplet(63, 0x1F, 0)]),
            header(0, 0x90, title='890'),
        ])
        m.gap(2)
    m.save(path)


def navigation(path):
    """FLOF links with row 24 not sent (bar drawn) and sent; TOP: BTT (packets 1-20 and links in 21, 22, 23 — 23
    landing on magazine 1's defaults in libzvbi), AIT titles"""
    m = Mux([('eng', 1, 1, 0x00)])
    for rep in range(2):
        m.packets([p830(0x150)])
        btt = [header(1, 0xF0, title='BTT')]
        codes = {0x00: 4, 0x01: 8, 0x10: 6, 0x20: 4, 0x21: 8, 0x50: 2, 0x51: 8, 0x88: 1}
        for packet in range(1, 21):
            body = []
            index = [0x000, 0x040, 0x080, 0x120, 0x160, 0x200, 0x240, 0x280, 0x320, 0x360,
                     0x400, 0x440, 0x480, 0x520, 0x560, 0x600, 0x640, 0x680, 0x720, 0x760][packet - 1]
            for i in range(4):
                for j in range(10):
                    body.append(ham8(codes.get(index, 0) if index < 0x100 else 0))
                    index += 1
                index += 0x66 if (index & 0xFF) == 0x9A else 0x06
            btt.append(address(1, packet) + bytes(body))

        def toplink(pgno, subno, fn):
            n = [pgno >> 8, (pgno >> 4) & 15, pgno & 15, (subno >> 12) & 15, (subno >> 8) & 15, (subno >> 4) & 15,
                 subno & 15, fn]
            return bytes(ham8(x) for x in n)
        links21 = toplink(0x1F1, 0, 2) + toplink(0x1F2, 0, 1) + toplink(0x1F3, 0, 3) + bytes([ham8(15)] * 16)
        links22 = bytes([ham8(15)] * 40)
        links23 = toplink(0x1F4, 0x0002, 2) + toplink(0x1F5, 0x0003, 1) + toplink(0x100, 0x0000, 1) + \
                  toplink(0x101, 0, 0) + toplink(0x102, 0, 0)
        btt += [address(1, 21) + links21, address(1, 22) + links22, address(1, 23) + links23]
        m.packets(btt)
        ait = [header(1, 0xF1, title='AIT')]

        def title(pgno, s):
            return toplink(pgno, 0, 0) + text(s, 12)
        ait.append(address(1, 1) + title(0x100, 'Index') + title(0x110, 'News'))
        ait.append(address(1, 2) + title(0x120, 'Sport') + title(0x150, 'Weather'))
        m.packets(ait)
        m.packets([
            header(1, 0x00, title=net(0x100)),
            row(1, 1, b'\x01Index page'), row(1, 2, b'\x02\x1d\x07white on green\x1c'),
            header(1, 0x15, title=net(0x115)),
            row(1, 1, b'\x06A page in the News block'),
            header(2, 0x00, title='P200 FLOF'),
            row(2, 1, b'\x03FLOF page, row 24 not sent'),
            x27_0(2, [0x201, 0x250, 0x300, 0x888, 0x8FF, 0x100], show_row24=True),
            header(2, 0x01, title='P201 FLOF'),
            row(2, 1, b'\x03FLOF page, row 24 sent'),
            row(2, 24, b'\x01Red\x02Green\x03Yellow\x06Cyan'),
            x27_0(2, [0x202, 0x250, 0x300, 0x888, 0x8FF, 0x100], show_row24=True),
            header(2, 0x02, title='P202'),
            header(1, 0x01, title=net(0x101)),
        ])
        m.gap(2)
    m.save(path)


def cache_rules(path):
    """subpages, a rolling subcode >= 0x100, subcodes libzvbi stores as 0 (no output), a hex page number, a repeated
    header without erase, serial mode across magazines, filler headers, damaged rows and page numbers, MIP page types,
    and a header text change in the magazine of the network's header (a channel switch)"""
    m = Mux([('eng', 2, 0, 0x88), ('deu', 2, 6, 0x66)])
    m.packets([header(1, 0xFD, title='MIP'),
               address(1, 1) + bytes([ham8(0x7), ham8(0x0)] + [ham8(0x2), ham8(0x0)] * 9 + [ham8(0x9), ham8(0x7)] * 10)])
    for rep in range(2):
        m.packets([
            header(0, 0x88, subcode=0x0001, **SUB, title='888'),
            row(0, 21, b'\x07' + START + b'Subpage one' + END),
            header(0, 0x88, subcode=0x0002, **SUB, title='888'),
            row(0, 21, b'\x07' + START + b'Subpage two' + END),
            header(0, 0x88, subcode=0x000A, **SUB, title='888'),      # BCD-invalid: stored as 0, no output
            row(0, 21, b'\x07' + START + b'Subcode 0A' + END),
            header(0, 0x88, subcode=0x1230, **SUB, title='888'),      # rolling
            row(0, 21, b'\x07' + START + b'Rolling 1230' + END),
            header(0, 0x88, subcode=0x1230, erase=False, **SUB, title='888'),
            row(0, 22, b'\x07' + START + b'added to the same page' + END),
            header(0, 0x8A, title='P8A hex'),
            row(0, 1, b'Hex page number'),
            header(0, 0xFF, title='filler'),
            header(6, 0x66, serial=1, **SUB, title='666'),
            row(6, 21, b'\x07' + START + b'Serial mode six' + END),
            header(5, 0x55, serial=1, title='P555'),
            row(5, 1, b'Serial five'),
            header(6, 0x67, serial=1, title='P667'),
            raw_row(6, 1, [0x41] * 40),                               # all parity errors: row dropped
            row(6, 2, b'good row'),
            header(6, 0x66, serial=1, bad_page=True, **SUB),          # page number damaged: everything dropped
            row(6, 21, b'\x07lost'),
            header(1, 0x00, title=net(0x100)),
            row(1, 1, b'Network header A'),
            header(1, 0x01, title=net(0x101, clock='12:00:01')),
            row(1, 1, b'Network header A again'),
            header(1, 0x02, title=net(0x102, 'OTHER NET', '12:00:02')),         # differs in magazine 1: a channel switch
            row(1, 1, b'After the switch'),
            header(1, 0x03, title=net(0x103, 'OTHER NET', '12:00:03')),
            header(1, 0x10, subcode=0x1230, title=net(0x110, 'OTHER NET', '12:30:00')),   # clock page (MIP 0x79)
            row(1, 1, b'Clock page 1230'),
            header(1, 0x11, subcode=0x2400, title=net(0x111, 'OTHER NET', '24:00:00')),   # clock past 23:00: stored as 0
            row(1, 1, b'Clock page 2400'),
            header(1, 0x12, subcode=0x0045, title=net(0x112, 'OTHER NET', '00:45:00')),
            row(1, 1, b'Clock page 0045'),
            header(1, 0x05, subcode=0x0089, title=net(0x105, 'OTHER NET', '12:00:05')),   # subcode past 79: stored as 0
            row(1, 1, b'Subcode 89'),
            header(1, 0x06, title=net(0x106, 'OTHER NET', '12:00:06')),
            header(0, 0x89, title='P889'),
        ])
        m.gap(2)
    m.save(path)


if __name__ == '__main__':
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for f in (enhancement_colours, x28_m29, objects, drcs, navigation, cache_rules):
        name = 'gen-' + f.__name__.replace('_', '-') + '.ts'
        f(os.path.join(out, name))
        print(name, os.path.getsize(os.path.join(out, name)))
