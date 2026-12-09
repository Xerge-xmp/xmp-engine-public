#!/usr/bin/env python3
"""Remove deprecated 'name:' keyword args from FFmpeg meson.build for meson >=1.10 compat."""
import re
import sys

path = sys.argv[1] if len(sys.argv) > 1 else 'subprojects/ffmpeg/meson.build'

with open(path, 'r') as f:
    content = f.read()

original = content

# Remove: , name: 'some string literal'
content = re.sub(r",\s*name:\s*'[^']*'", '', content)

# Remove: , name: name  (variable reference)
content = re.sub(r',\s*name:\s*name\b', '', content)

changes = len(original) - len(content)
with open(path, 'w') as f:
    f.write(content)

print(f"Patched {path}: removed {changes} chars of name: keyword args")
