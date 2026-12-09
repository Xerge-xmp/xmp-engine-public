#!/usr/bin/env python3
"""TOOLS/licence-check.py — the desktop engine's licence check (MD/DESKTOP_ENGINE_LICENCE_SPEC.md S1).

  licence-check.py <build dir> xmpe|libmpv      the check, after meson setup: exit 1 naming the wrong part
  licence-check.py --options xmpe|libmpv        desktop-engine.options' section, one option a line (the scripts read it)

xmpe   = GPL v3:  FFmpeg CONFIG_GPL 1, CONFIG_VERSION3 1, CONFIG_LIBZVBI 0
libmpv = LGPL v3: FFmpeg CONFIG_GPL 0, CONFIG_VERSION3 1, CONFIG_LIBZVBI 0, mpv HAVE_GPL 0
"""
import os
import re
import sys

ENGINE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WANT = {
    'xmpe': ({'CONFIG_GPL': 1, 'CONFIG_VERSION3': 1, 'CONFIG_LIBZVBI': 0}, {'HAVE_GPL': 1}, 'GPL v3 (xmpe)'),
    'libmpv': ({'CONFIG_GPL': 0, 'CONFIG_VERSION3': 1, 'CONFIG_LIBZVBI': 0}, {'HAVE_GPL': 0}, 'LGPL v3 (libmpv)'),
}


def options(section):
    out, cur = [], None
    with open(os.path.join(ENGINE, 'desktop-engine.options'), encoding='utf-8') as f:
        for line in f:
            line = line.split('#', 1)[0].strip()
            if not line:
                continue
            m = re.fullmatch(r'\[(\w+)\]', line)
            if m:
                cur = m.group(1)
            elif cur == section:
                out.append(line)
    if not out:
        sys.exit('licence-check: no [%s] section in desktop-engine.options' % section)
    return out


def defines(path):
    vals = {}
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            m = re.match(r'#define\s+(\w+)\s+(\d+)\s*$', line)
            if m:
                vals[m.group(1)] = int(m.group(2))
    return vals


def main(argv):
    if len(argv) == 3 and argv[1] == '--options' and argv[2] in WANT:
        print('\n'.join(options(argv[2])))
        return 0
    if len(argv) != 3 or argv[2] not in WANT:
        print(__doc__)
        return 2
    build, kind = argv[1], argv[2]
    ff_want, mpv_want, label = WANT[kind]
    ff_h = os.path.join(build, 'subprojects', 'ffmpeg', 'config.h')
    mpv_h = os.path.join(build, 'config.h')
    bad = []
    for path, want in ((ff_h, ff_want), (mpv_h, mpv_want)):
        if not os.path.exists(path):
            bad.append('%s missing' % path)
            continue
        have = defines(path)
        for k, v in want.items():
            if have.get(k) != v:
                bad.append('%s %s (want %s) in %s' % (k, have.get(k), v, os.path.relpath(path, build)))
    if bad:
        print('LICENCE: FAIL %s — %s' % (kind, '; '.join(bad)))
        return 1
    print('LICENCE: %s' % label)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
