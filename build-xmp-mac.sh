#!/bin/bash
# XMP Engine macOS Build Script
# Port of build-xmp-linux.sh for macOS (Apple Silicon / Intel).
#
# Prerequisites (Homebrew):
#   brew install meson ninja pkg-config nasm
#   (Xcode Command Line Tools provide clang + the macOS SDK frameworks:
#    Cocoa, VideoToolbox, CoreAudio, OpenGL, IOKit, QuartzCore.)
#
# Strategy (mirrors Linux): statically bundle the codec/rendering libs
# (ffmpeg, libass, libplacebo, dav1d, luajit, ...) via meson subproject wraps
# for a self-contained binary. The display/audio stack is the Apple frameworks
# (Cocoa window + gl-cocoa OpenGL context, VideoToolbox hwdec, CoreAudio out),
# which ship with the OS — no dynamic third-party deps.
#
# Usage:
#   ./build-xmp-mac.sh          # Full build
#   ./build-xmp-mac.sh --quick  # Rebuild only (skip subproject setup)
#   ./build-xmp-mac.sh --clean  # Clean + full rebuild

set -e

QUICK=false
CLEAN=false
for arg in "$@"; do
    case $arg in
        --quick) QUICK=true ;;
        --clean) CLEAN=true ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

BUILD_DIR="build-mac"

echo ""
echo "=== XMP Engine macOS Build ==="
echo "Base: mpv v0.40.0-453-g701201b13 (xmp fork)"
echo "Arch: $(uname -m)"
echo ""

# ----- 1. Verify tools -----
echo "[1/5] Checking build tools..."
TOOLS=(meson ninja pkg-config nasm python3 clang)
for tool in "${TOOLS[@]}"; do
    if command -v "$tool" &>/dev/null; then
        echo "  OK: $tool -> $(command -v "$tool")"
    else
        echo "  MISSING: $tool"
        exit 1
    fi
done

# ----- 2. Clean if requested -----
if [ "$CLEAN" = true ] && [ -d "$BUILD_DIR" ]; then
    echo ""
    echo "[2/5] Cleaning $BUILD_DIR directory..."
    rm -rf "$BUILD_DIR"
fi

# ----- 3. Set up subprojects (skip if --quick) -----
if [ "$QUICK" = false ]; then
    echo ""
    echo "[2/5] Setting up subprojects..."
    mkdir -p subprojects
    # NOTE: written without bash associative arrays — macOS ships bash 3.2.

    if [ ! -f subprojects/ffmpeg.wrap ]; then
        echo "  Creating wrap: subprojects/ffmpeg.wrap"
        cat > subprojects/ffmpeg.wrap <<'EOF'
[wrap-git]
url = https://gitlab.freedesktop.org/gstreamer/meson-ports/ffmpeg.git
revision = meson-8.0
depth = 1
clone-recursive = true

[provide]
dependency_names = libavcodec, libavdevice, libavfilter, libavformat, libavutil, libswresample, libswscale
program_names = ffmpeg
EOF
    fi

    if [ ! -f subprojects/libass.wrap ]; then
        echo "  Creating wrap: subprojects/libass.wrap"
        cat > subprojects/libass.wrap <<'EOF'
[wrap-git]
url = https://github.com/libass/libass
revision = master
depth = 1
clone-recursive = true
EOF
    fi

    if [ ! -f subprojects/libplacebo.wrap ]; then
        echo "  Creating wrap: subprojects/libplacebo.wrap"
        cat > subprojects/libplacebo.wrap <<'EOF'
[wrap-git]
url = https://code.videolan.org/videolan/libplacebo.git
revision = master
depth = 1
clone-recursive = true
EOF
    fi

    if [ ! -f subprojects/dav1d.wrap ]; then
        echo "  Creating wrap: subprojects/dav1d.wrap"
        cat > subprojects/dav1d.wrap <<'EOF'
[wrap-git]
url = https://code.videolan.org/videolan/dav1d
revision = master
depth = 1
clone-recursive = true

[provide]
dav1d = dav1d_dep
EOF
    fi

    # Download+extract all subproject sources BEFORE configure. Several top-level
    # wraps are [wrap-redirect]s pointing INTO an extracted host subproject
    # (e.g. libpng.wrap -> freetype-2.14.1/subprojects/libpng.wrap). Modern meson
    # eagerly validates those redirect targets, which don't exist until the host
    # is unpacked — a chicken-and-egg. Move the redirects aside, download the
    # hosts (which creates the nested wraps), then restore the redirects.
    echo "  Downloading subproject sources..."
    REDIRECTS="libpng zlib icu checkasm"
    mkdir -p .redirect-stash
    for w in $REDIRECTS; do
        [ -f "subprojects/$w.wrap" ] && mv "subprojects/$w.wrap" ".redirect-stash/$w.wrap"
    done
    meson subprojects download || true   # nvidia/intel codec headers may fail; not needed on macOS
    for w in $REDIRECTS; do
        [ -f ".redirect-stash/$w.wrap" ] && mv ".redirect-stash/$w.wrap" "subprojects/$w.wrap"
    done
    rmdir .redirect-stash 2>/dev/null || true

    # Patch FFmpeg meson.build for macOS/meson compat:
    FFMPEG_MESON="subprojects/ffmpeg/meson.build"
    if [ -f "$FFMPEG_MESON" ]; then
        # (1) strip deprecated 'name:' keyword args (meson >=1.10 removed them)
        if grep -q "name:" "$FFMPEG_MESON"; then
            python3 patch_ffmpeg_meson.py "$FFMPEG_MESON"
        fi
        # (2) fix the aarch64-only asm-detection bugs: cc.compiles() is passed a
        # File via `f.format(...)` / `f + check[1]`, both invalid. x86 never runs
        # this path, so it only surfaces on Apple Silicon. Correct call is cc.compiles(f).
        perl -0pi -e 's/cc\.compiles\(\s*f\.format\([^)]*\)\s*\)/cc.compiles(\n      f\n    )/g' "$FFMPEG_MESON"
        perl -0pi -e 's/cc\.compiles\(\s*f \+ check\[1\]\s*\)/cc.compiles(\n      f\n    )/g' "$FFMPEG_MESON"
    fi
fi

# ----- 4. Configure with meson -----
echo ""
echo "[3/5] Configuring with meson..."

# Static (via force-fallback): same portable codec/render set as Linux.
FORCE_FALLBACK="ffmpeg,libass,libplacebo,dav1d,luajit,freetype2,fribidi,harfbuzz,zlib,libpng,libunibreak,libjpeg-turbo,lcms2,google-brotli"

# The platform lines both builds share; the licence lines come from desktop-engine.options (MD/DESKTOP_ENGINE_LICENCE_SPEC.md
# S1 / S2 — the same two builds as every desktop target: xmpe + ffmpeg + ffprobe GPL v3, libmpv LGPL v3).
STATIC_SUBPROJECTS=()
for sp in ${FORCE_FALLBACK//,/ }; do STATIC_SUBPROJECTS+=("-D${sp}:default_library=static"); done
PLATFORM=(
    --wrap-mode=default
    --force-fallback-for=$FORCE_FALLBACK
    "${STATIC_SUBPROJECTS[@]}"
    -Dc_std=gnu11
    -Dtests=false
    -Dffmpeg:tests=disabled
    -Dffmpeg:sdl2=disabled
    -Dffmpeg:vulkan=disabled
    -Dffmpeg:libdav1d=enabled
    -Dffmpeg:libvpl=disabled
    -Dffmpeg:libmfx=disabled
    -Dffmpeg:bzlib=disabled
    -Dfreetype2:bzip2=disabled
    -Dlibplacebo:demos=false
    -Dlibplacebo:lcms=enabled
    -Dlibplacebo:tests=false
    -Dlibplacebo:vulkan=disabled
    -Dlibplacebo:d3d11=disabled
    -Dxxhash:inline-all=true
    -Dxxhash:cli=false
    -Dd3d11=disabled
    -Dvulkan=disabled
    -Djavascript=disabled
    -Dlua=luajit
    -Duchardet=disabled
    -Dlibarchive=disabled
    -Drubberband=disabled
    -Dshaderc=disabled
    -Dcocoa=enabled
    -Dgl=enabled
    -Dgl-cocoa=enabled
    -Dvideotoolbox-gl=enabled
    -Dcoreaudio=enabled
    -Daudiounit=disabled
    -Dswift-build=disabled
    -Dmacos-cocoa-cb=enabled
    -Dmacos-media-player=disabled
    -Dmacos-touchbar=disabled
)
LIBMPV_DIR="$BUILD_DIR-libmpv"
[ "$CLEAN" = true ] && rm -rf "$LIBMPV_DIR"
XMPE_OPTS=(); while IFS= read -r l; do XMPE_OPTS+=("$l"); done < <(python3 TOOLS/licence-check.py --options xmpe)
LIBMPV_OPTS=(); while IFS= read -r l; do LIBMPV_OPTS+=("$l"); done < <(python3 TOOLS/licence-check.py --options libmpv)
[ -f "$BUILD_DIR/build.ninja" ] || meson setup "$BUILD_DIR" "${PLATFORM[@]}" -Ddefault_library=static "${XMPE_OPTS[@]}"
python3 TOOLS/licence-check.py "$BUILD_DIR" xmpe
[ -f "$LIBMPV_DIR/build.ninja" ] || meson setup "$LIBMPV_DIR" "${PLATFORM[@]}" -Ddefault_library=shared "${LIBMPV_OPTS[@]}"
python3 TOOLS/licence-check.py "$LIBMPV_DIR" libmpv

# ----- 5. Build -----
echo ""
echo "[4/5] Building xmpe + ffmpeg/ffprobe, then libmpv..."
ninja -C "$BUILD_DIR" xmpe subprojects/ffmpeg/ffmpeg subprojects/ffmpeg/ffprobe
LIBMPV_OUT=$(meson introspect "$LIBMPV_DIR" --targets | python3 -c "
import json, os, sys
for t in json.load(sys.stdin):
    if t['name'] == 'mpv' and t['type'] == 'shared library':
        print(os.path.relpath(t['filename'][0], '$LIBMPV_DIR')); break")
[ -n "$LIBMPV_OUT" ] || { echo "no libmpv target"; exit 1; }
ninja -C "$LIBMPV_DIR" "$LIBMPV_OUT"
cp "$LIBMPV_DIR/$LIBMPV_OUT" "$LIBMPV_DIR/libmpv.dylib"
install_name_tool -id @rpath/libmpv.dylib "$LIBMPV_DIR/libmpv.dylib"
nm -gU "$LIBMPV_DIR/libmpv.dylib" | grep -q "_mpv_render_context_create$" || { echo "ERROR: libmpv.dylib does not export mpv_render_context_create"; exit 1; }

# ----- 6. Post-build -----
echo ""
echo "[5/5] Build complete!"
if [ -f "$BUILD_DIR/xmpe" ]; then
    SIZE=$(du -h "$BUILD_DIR/xmpe" | cut -f1)
    echo "  xmpe: $SIZE  ($(file -b "$BUILD_DIR/xmpe" | cut -d, -f1-2))"
    echo ""

    # ----- Deploy to xmplayer-desktop/bin/mac -----
    # Same model as build-xmp-mingw.sh (strip → copy into the app's bin/, warn if the dir is
    # missing): these were printed as copy/paste instructions, so every piece of bin/mac depended
    # on a human pasting them in the right order. bin/mac/* is gitignored, so this script IS the
    # persistence for mpv/libmpv/ffmpeg/ffprobe, and stage-moltenvk-mac.sh for the Vulkan driver.
    DEPLOY_DIR="$(cd "$(dirname "$0")" && pwd)/../xmplayer-desktop/bin/mac"
    if [ -d "$(dirname "$DEPLOY_DIR")" ]; then
        mkdir -p "$DEPLOY_DIR"
        strip -x "$BUILD_DIR/xmpe" -o "$DEPLOY_DIR/mpv"                                   # main player (deployed as 'mpv')
        echo "  Deployed: $DEPLOY_DIR/mpv ($(du -h "$DEPLOY_DIR/mpv" | cut -f1))"
        strip -x "$BUILD_DIR/xmpe" -o "$DEPLOY_DIR/xmpe"
        cp "$LIBMPV_DIR/libmpv.dylib" "$DEPLOY_DIR/libmpv.dylib"                          # immersive preview, LGPL v3
        codesign --force --sign - "$DEPLOY_DIR/libmpv.dylib" 2>/dev/null
        git -C "$(cd "$(dirname "$0")" && pwd)" rev-parse HEAD > "$DEPLOY_DIR/engine-commit.txt"
        echo "  Deployed: $DEPLOY_DIR/{xmpe,libmpv.dylib,engine-commit.txt}"
        strip -x "$BUILD_DIR/subprojects/ffmpeg/ffmpeg"  -o "$DEPLOY_DIR/ffmpeg"           # DVR + downloader
        strip -x "$BUILD_DIR/subprojects/ffmpeg/ffprobe" -o "$DEPLOY_DIR/ffprobe"          # stream analysis
        codesign --force --sign - "$DEPLOY_DIR/ffmpeg" "$DEPLOY_DIR/ffprobe" 2>/dev/null   # strip invalidates the adhoc sig
        echo "  Deployed: $DEPLOY_DIR/{ffmpeg,ffprobe}"

        # Vulkan→Metal driver (gpu-next/macvk). WITHOUT it: audio plays, NO video.
        bash "$(cd "$(dirname "$0")" && pwd)/stage-moltenvk-mac.sh"

        echo ""
        echo "  Next: cd ../xmplayer-desktop && node scripts/bundle-mac-dylibs.js"
        echo "        (relocates mpv/libmpv deps; ffmpeg/ffprobe are already self-contained)"
        echo "        yt-dlp + python runtime: node scripts/setup-mac-ytdlp.js (once per machine)"
    else
        echo "  WARNING: Deploy dir not found: $(dirname "$DEPLOY_DIR")"
        echo "  Copy manually:"
        echo "    strip -x $BUILD_DIR/xmpe -o <bin_mac>/mpv"
        echo "    cp $LIBMPV_DIR/libmpv.dylib <bin_mac>/libmpv.dylib"
        echo "    strip -x $BUILD_DIR/subprojects/ffmpeg/ffmpeg  -o <bin_mac>/ffmpeg"
        echo "    strip -x $BUILD_DIR/subprojects/ffmpeg/ffprobe -o <bin_mac>/ffprobe"
        echo "    codesign --force --sign - <bin_mac>/{ffmpeg,ffprobe}"
        echo "    bash stage-moltenvk-mac.sh"
    fi
    echo ""
    echo "Test with: ./$BUILD_DIR/xmpe --no-config --msg-level=all=v <url>"
fi
echo ""
