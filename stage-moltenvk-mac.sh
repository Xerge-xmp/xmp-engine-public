#!/bin/bash
# stage-moltenvk-mac.sh (xmp-engine) — deploy MoltenVK (the Vulkan→Metal driver) into the
# desktop app's bin/mac, as part of the mac engine's Vulkan stack.
#
# The mac player renders full-tune video via mpv `--vo=gpu-next --gpu-api=vulkan
# --gpu-context=macvk`. That path needs THREE pieces in bin/mac: the mpv/libmpv engine
# (this repo builds it), the Vulkan loader `libvulkan.1.dylib`, and the MoltenVK ICD+dylib
# (this script). Without MoltenVK the loader finds no Metal device → mpv plays AUDIO with
# NO PICTURE (the "audio but no video" bug). Homebrew users happened to have MoltenVK on
# disk; end users don't — so it must ship with the engine.
#
# MoltenVK is a Khronos project (not an mpv subproject), so it's fetched from a pinned
# official release, mirroring how other external deps are vendored. Idempotent.
#
# The desktop repo also carries scripts/fetch-moltenvk-mac.sh (identical pin) as a
# packaging-time safety-net; both are no-ops once MoltenVK is present.
set -euo pipefail

VER="1.4.1"                       # pinned official MoltenVK release
API_VERSION="1.4.0"
URL="https://github.com/KhronosGroup/MoltenVK/releases/download/v${VER}/MoltenVK-macos.tar"

ENG_ROOT="$(cd "$(dirname "$0")" && pwd)"
BINMAC="${1:-$ENG_ROOT/../xmplayer-desktop/bin/mac}"   # desktop bin/mac (override via $1)
DYLIB="$BINMAC/libMoltenVK.dylib"
ICD="$BINMAC/MoltenVK_icd.json"
TARMEMBER="MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"

[ -d "$BINMAC" ] || { echo "[moltenvk] target bin/mac not found: $BINMAC" >&2; exit 1; }

if [ -f "$DYLIB" ]; then
  cur="$(strings "$DYLIB" 2>/dev/null | grep -m1 -E '^1\.[0-9]+\.[0-9]+' || true)"
  if [ "$cur" = "$VER" ] && [ -f "$ICD" ]; then
    echo "[moltenvk] v$VER already staged in $BINMAC → skip"
    exit 0
  fi
fi

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
echo "[moltenvk] fetching pinned MoltenVK v$VER …"
curl -fsSL "$URL" -o "$WORK/mvk.tar"
tar xf "$WORK/mvk.tar" -C "$WORK" "$TARMEMBER"
cp "$WORK/$TARMEMBER" "$DYLIB"
install_name_tool -id "@loader_path/libMoltenVK.dylib" "$DYLIB"
cat > "$ICD" <<JSON
{
    "file_format_version" : "1.0.0",
    "ICD": {
        "library_path": "./libMoltenVK.dylib",
        "api_version" : "${API_VERSION}",
        "is_portability_driver" : true
    }
}
JSON
leaks="$(otool -L "$DYLIB" | tail -n +2 | grep -c homebrew || true)"
[ "$leaks" = "0" ] || { echo "[moltenvk] ERROR: $leaks Homebrew dep(s) — not self-contained" >&2; exit 1; }
echo "[moltenvk] staged v$VER ($(lipo -archs "$DYLIB")) → $BINMAC/{libMoltenVK.dylib,MoltenVK_icd.json}"
