#!/bin/bash
# XMP Engine Linux Build Script
# Run from WSL: bash build-xmp-linux.sh (from the engine folder)
#
# Prerequisites (Ubuntu/Debian):
#   sudo apt-get install -y meson ninja-build pkg-config nasm gcc g++ \
#     libx11-dev libxrandr-dev libxinerama-dev libxpresent-dev \
#     libwayland-dev wayland-protocols libxkbcommon-dev libdrm-dev \
#     libegl-dev libgl-dev libgbm-dev libvulkan-dev \
#     libva-dev libva-drm2 libva-x11-2 libva-wayland2 \
#     libpulse-dev libasound2-dev libjpeg-dev \
#     libfreetype-dev libfontconfig1-dev libharfbuzz-dev libfribidi-dev \
#     libass-dev libuchardet-dev liblcms2-dev libarchive-dev zlib1g-dev \
#     libluajit-5.1-dev
#
# Usage:
#   Two builds from desktop-engine.options (MD/DESKTOP_ENGINE_LICENCE_SPEC.md S1 / S2, the same on every desktop target):
#   build-linux = xmpe + FFmpeg's ffmpeg / ffprobe (GPL v3, separate programs); build-linux-libmpv = libmpv.so
#   (LGPL v3, dlopen'd INTO the app by xmp_mpvrender). TOOLS/licence-check.py after each setup.
#   ./build-xmp-linux.sh          # Full build
#   ./build-xmp-linux.sh --quick  # Rebuild only (skip subproject setup)
#   ./build-xmp-linux.sh --clean  # Clean + full rebuild
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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

echo ""
echo "=== XMP Engine Linux Build ==="
echo "Base: mpv v0.40.0-453-g701201b13 (xmp fork)"
echo ""

# ----- 1. Verify tools -----
echo "[1/5] Checking build tools..."
TOOLS=(meson ninja pkg-config gcc nasm python3)
for tool in "${TOOLS[@]}"; do
    if command -v "$tool" &>/dev/null; then
        echo "  OK: $tool -> $(command -v "$tool")"
    else
        echo "  MISSING: $tool"
        exit 1
    fi
done

# ----- 2. Clean if requested -----
if [ "$CLEAN" = true ]; then
    echo ""
    echo "[2/5] Cleaning build-linux-libmpv directory..."
    rm -rf build-linux build-linux-libmpv
fi

# ----- 3. Set up subprojects (skip if --quick) -----
if [ "$QUICK" = false ]; then
    echo ""
    echo "[2/5] Setting up subprojects..."

    mkdir -p subprojects

    # Wrap files (same as Windows — meson handles platform differences)
    declare -A WRAPS
    WRAPS=(
        ["ffmpeg"]="url = https://gitlab.freedesktop.org/gstreamer/meson-ports/ffmpeg.git
revision = meson-8.0
depth = 1
clone-recursive = true

[provide]
dependency_names = libavcodec, libavdevice, libavfilter, libavformat, libavutil, libswresample, libswscale
program_names = ffmpeg"

        ["libass"]="url = https://github.com/libass/libass
revision = master
depth = 1
clone-recursive = true"

        ["libplacebo"]="url = https://code.videolan.org/videolan/libplacebo.git
revision = master
depth = 1
clone-recursive = true"

        ["dav1d"]="url = https://code.videolan.org/videolan/dav1d
revision = master
depth = 1
clone-recursive = true

[provide]
dav1d = dav1d_dep"
    )

    for name in "${!WRAPS[@]}"; do
        WRAP_FILE="subprojects/${name}.wrap"
        if [ ! -f "$WRAP_FILE" ]; then
            echo "  Creating wrap: $WRAP_FILE"
            echo "[wrap-git]" > "$WRAP_FILE"
            echo "${WRAPS[$name]}" >> "$WRAP_FILE"
        fi
    done

    # Patch FFmpeg meson.build: strip deprecated 'name:' keyword args (meson >=1.10 removed them)
    FFMPEG_MESON="subprojects/ffmpeg/meson.build"
    if [ -f "$FFMPEG_MESON" ] && grep -q "name:" "$FFMPEG_MESON"; then
        python3 patch_ffmpeg_meson.py "$FFMPEG_MESON"
    fi
fi

# ----- 3b. TLS for FFmpeg: static OpenSSL (https:// streams) -----
# Same as build-xmp-linux.sh: without it libmpv's FFmpeg has no https protocol (build-openssl-linux.sh).
bash "$SCRIPT_DIR/build-openssl-linux.sh"
export PKG_CONFIG_PATH="$SCRIPT_DIR/build-openssl-linux/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"

# ----- 4. Configure with meson -----
echo ""
echo "[3/5] Configuring with meson..."

# Strategy: statically link codec/rendering libs for portability,
# keep system libs for display servers / audio servers (universally present).
#
# Static (via force-fallback): ffmpeg, libass, libplacebo, dav1d, luajit,
#   freetype2, fribidi, harfbuzz, zlib, libpng, libunibreak, libjpeg-turbo
# System (dynamic): X11, Wayland, PulseAudio, ALSA, Vulkan, EGL, GL,
#   fontconfig, xkbcommon, libc/libstdc++
# Disabled (niche/problematic): uchardet, libvpl, libmfx, shaderc, libarchive
#
# NOTE: libjpeg MUST be static — Ubuntu soname (.so.8) differs from
#       Debian (.so.62), causing load failures on Debian-based distros.
# lcms2 and google-brotli: not always installed on minimal distros
#   (liblcms2-2, libbrotli1), so we statically link for portability.

FORCE_FALLBACK="ffmpeg,libass,libplacebo,dav1d,luajit,freetype2,fribidi,harfbuzz,zlib,libpng,libunibreak,libjpeg-turbo,lcms2,google-brotli,libva"
# mpv's `drm` feature (and egl-drm / gbm / vaapi-drm with it) is DISABLED below. XMPlayer is a desktop
# app — xmpe always runs inside an X11 or Wayland session, where VA-API goes through vaapi-x11 /
# vaapi-wayland. Enabled, the drm VO context joins mpv's output auto-probe: on a host whose GPU output
# fails (VM, missing driver — and WSL) the probe walks into vo/gpu/drm and the instance intermittently
# never plays (tools/linux-package-harness.js, 2026-09-26: Debian 0/30 zaps, Ubuntu 1/9 multiview). The
# engine shipped until now (Jun 2026) had no drm feature either. It also removes the libdisplay-info
# dependency, which as a shared host library stopped xmpe from starting on Fedora and Arch.

# libva (subprojects/libva.wrap, current release) is SHARED by construction — its meson hardcodes
# shared_library() — and is shipped next to libmpv/xmpe in bin/linux by
# xmplayer_windows/scripts/stage-linux-mpv-deps.sh. Why ship it at all: minimal Arch/Debian desktops
# have no libva, and xmpe cannot even start without it (measured 2026-09-25). Why a CURRENT release
# and not the build host's: a libva loader only finds __vaDriverInit_<ver> at or below its own
# version — Ubuntu 24.04's libva 2.20 cannot load Fedora 43's drivers (1_22), so hardware decode
# would silently die on newer distros. The compiled-in driver path covers every distro layout; the app still
# overrides it via LIBVA_DRIVERS_PATH where it knows better (app/mpv_player.js).
LIBVA_DRIVERDIR="/usr/lib/x86_64-linux-gnu/dri:/usr/lib64/dri:/usr/lib/dri:/usr/lib64/dri-nonfree:/usr/lib/x86_64-linux-gnu/dri-nonfree"

# libmpv.so must carry its media stack INSIDE it (static subprojects, symbols not exported).
# XMPlayer dlopens libmpv.so into the Electron MAIN process (xmp_mpvrender, the immersive guide
# preview). Electron's executable already has Chromium's own FFmpeg (libffmpeg.so, libavcodec 60)
# in the global symbol scope, and ELF resolves a library's undefined symbols globally first — so a
# libmpv.so that links libavcodec.so.62 as a SHARED dependency gets Chromium's avcodec_version(),
# mpv's version check fails ("libavcodec: build version 62 incompatible with runtime version 60")
# and calls exit(1), taking the whole app down (measured 2026-09-25, tools/linux-package-harness.js).
# Static subprojects + libmpv's -Wl,-Bsymbolic bind every FFmpeg call to libmpv's own copy, and
# --exclude-libs keeps those archive symbols out of the dynamic symbol table.
# NOT excluded: freetype, libpng, zlib, brotli — system DSOs on the link line (libfontconfig.so,
# the system libfreetype.so) reference them, and ld refuses a hidden definition that a DSO needs
# ("hidden symbol `FT_Init_FreeType' ... is referenced by DSO"). None of those collide with Chromium.
# libmpv itself stays shared (default_library=both on the main project). libjpeg-turbo needs the
# packagefiles/libjpeg-turbo-xmp-simd-pic.patch (wrap diff_files) to be linkable into a .so.
STATIC_SUBPROJECTS=()
for sp in ${FORCE_FALLBACK//,/ }; do [ "$sp" = libva ] || STATIC_SUBPROJECTS+=("-D${sp}:default_library=static"); done
STATIC_SUBPROJECTS+=("-Dlibva:driverdir=$LIBVA_DRIVERDIR")
# libssl.a / libcrypto.a (FFmpeg's TLS, build-openssl-linux.sh): Chromium's BoringSSL is in the same
# process and exports the same SSL_*/EVP_* names — they must stay private to libmpv like FFmpeg itself.
PRIVATE_ARCHIVES="libavcodec.a:libavformat.a:libavutil.a:libswresample.a:libswscale.a:libavfilter.a:libavdevice.a:libdav1d.a:libplacebo.a:libass.a:libluajit-5.1.a:liblcms2.a:libjpeg.a:libfribidi.a:libharfbuzz.a:libunibreak.a:libssl.a:libcrypto.a"
# DT_RUNPATH on libmpv.so is REQUIRED. The Electron executable carries an old-style DT_RPATH
# [$ORIGIN]; ld.so applies it to the dependencies of any library WITHOUT its own DT_RUNPATH, so a
# RUNPATH-less libmpv resolves libvulkan.so.1 to Chromium's bundled loader next to the app — which
# does not export vkCreateXlibSurfaceKHR — and dlopen fails ("undefined symbol", measured
# 2026-09-25). Any DT_RUNPATH switches that off; $ORIGIN (bin/linux) holds nothing that shadows a
# system library, so every dependency then comes from the system as intended.
LINK_ARGS="-Wl,--exclude-libs,$PRIVATE_ARCHIVES -Wl,--enable-new-dtags -Wl,-rpath,\$ORIGIN"
PRIVATE_LINK=("-Dc_link_args=$LINK_ARGS" "-Dcpp_link_args=$LINK_ARGS")

# The platform lines both builds share; the licence lines come from desktop-engine.options.
PLATFORM=(
    --wrap-mode=default
    --force-fallback-for=$FORCE_FALLBACK
    "${STATIC_SUBPROJECTS[@]}"
    -Dc_std=gnu11
    -Dtests=false
    -Dffmpeg:tests=disabled
    -Dffmpeg:sdl2=disabled
    -Dffmpeg:vulkan=auto
    -Dffmpeg:vaapi=enabled
    -Dffmpeg:libdav1d=enabled
    -Dffmpeg:libvpl=disabled
    -Dffmpeg:libmfx=disabled
    -Dffmpeg:bzlib=disabled
    -Dffmpeg:openssl=enabled
    -Dfreetype2:bzip2=disabled
    -Dlibplacebo:demos=false
    -Dlibplacebo:lcms=enabled
    -Dlibplacebo:tests=false
    -Dlibplacebo:vulkan=enabled
    -Dlibplacebo:d3d11=disabled
    -Dxxhash:inline-all=true
    -Dxxhash:cli=false
    -Dd3d11=disabled
    -Dvulkan=auto
    -Djavascript=disabled
    -Dwin32-smtc=disabled
    -Dlua=luajit
    -Duchardet=disabled
    -Dwayland=auto
    -Ddrm=disabled
    -Degl=auto
    -Degl-x11=auto
    -Degl-wayland=auto
    -Degl-drm=disabled
    -Dgbm=disabled
    -Dvaapi=enabled
    -Dvaapi-x11=auto
    -Dvaapi-wayland=auto
    -Dvaapi-drm=auto
    -Dpulse=auto
    -Dalsa=auto
    -Dpipewire=auto
    -Dlibarchive=disabled
    -Drubberband=disabled
    -Dgl=enabled
    -Dshaderc=disabled
)
mapfile -t XMPE_OPTS < <(python3 TOOLS/licence-check.py --options xmpe)
mapfile -t LIBMPV_OPTS < <(python3 TOOLS/licence-check.py --options libmpv)
# xmpe (GPL): mpv's X11 output is GPL-only and xmpe opens its own window on X11 or Wayland.
# $ORIGIN: the programs find the libva / libXpresent / libvulkan staged beside them (scripts/stage-linux-mpv-deps.sh).
XMPE_LINK="-Wl,--enable-new-dtags -Wl,-rpath,\$ORIGIN"
[ -f build-linux/build.ninja ] || meson setup build-linux "${PLATFORM[@]}" "-Dc_link_args=$XMPE_LINK" "-Dcpp_link_args=$XMPE_LINK" -Ddefault_library=static -Dx11=enabled "${XMPE_OPTS[@]}"
python3 TOOLS/licence-check.py build-linux xmpe
# libmpv (LGPL): renders in software for xmp_mpvrender, no window of its own — no X11 (GPL-only in mpv).
[ -f build-linux-libmpv/build.ninja ] || meson setup build-linux-libmpv "${PLATFORM[@]}" "${PRIVATE_LINK[@]}" -Ddefault_library=shared -Dx11=disabled "${LIBMPV_OPTS[@]}"
python3 TOOLS/licence-check.py build-linux-libmpv libmpv

# ----- 5. Build -----
echo ""
echo "[4/5] Building..."
target_file() {   # $1 = build dir, $2 = target name, $3 = type -> its file, relative to the build dir
    meson introspect "$1" --targets | python3 -c "
import json, os, sys
for t in json.load(sys.stdin):
    if t['name'] == '$2' and t['type'] == '$3':
        print(os.path.relpath(t['filename'][0], '$1')); break"
}
XMPE_OUT=$(target_file build-linux xmpe executable)
FFMPEG_OUT=$(target_file build-linux ffmpeg executable)
FFPROBE_OUT=$(target_file build-linux ffprobe executable)
LIBMPV_OUT=$(target_file build-linux-libmpv mpv 'shared library')
for v in XMPE_OUT FFMPEG_OUT FFPROBE_OUT LIBMPV_OUT; do [ -n "${!v}" ] || { echo "no target for $v"; exit 1; }; done
ninja ${NINJA_JOBS:+-j$NINJA_JOBS} -C build-linux "$XMPE_OUT" "$FFMPEG_OUT" "$FFPROBE_OUT"
ninja ${NINJA_JOBS:+-j$NINJA_JOBS} -C build-linux-libmpv "$LIBMPV_OUT"

# ----- 6. Gate + deploy -----
echo ""
echo "[5/5] Gate + deploy"
# Gate: libmpv.so must be self-contained — no shared subproject libs, no exported FFmpeg.
LIBMPV="build-linux-libmpv/$LIBMPV_OUT"
SHARED_SUBS=$(readelf -d "$LIBMPV" | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p' | grep -E '^lib(av|sw|postproc|ass|placebo|dav1d|luajit|freetype|fribidi|harfbuzz|png|unibreak|jpeg|turbojpeg|lcms2|brotli|z\.so)' || true)
EXPORTED_AV=$(nm -D --defined-only "$LIBMPV" | awk '{print $3}' | grep -E '^(av|avcodec|avformat|avutil|swr|sws)_' | head -5 || true)
RUNPATH=$(readelf -d "$LIBMPV" | sed -n 's/.*(RUNPATH).*\[\(.*\)\]/\1/p')
# meson prepends the build dir of the shared libva subproject; $ORIGIN must be among the entries.
HAS_ORIGIN=$(echo "$RUNPATH" | tr ':' '\n' | grep -cx '\$ORIGIN' || true)
if [ -n "$SHARED_SUBS" ] || [ -n "$EXPORTED_AV" ] || [ "$HAS_ORIGIN" = 0 ]; then
    echo "  ✗ $LIBMPV is NOT self-contained:"
    [ -n "$SHARED_SUBS" ] && echo "    links shared: $SHARED_SUBS"
    [ -n "$EXPORTED_AV" ] && echo "    exports FFmpeg symbols: $EXPORTED_AV"
    [ "$HAS_ORIGIN" = 0 ] && echo "    DT_RUNPATH is '${RUNPATH}' (must include \$ORIGIN — else Electron's DT_RPATH hijacks libvulkan)"
    exit 3
fi
echo "  ✓ $LIBMPV: media stack linked in privately"
# The desktop set (S2): xmpe (also as 'mpv', the name the app launches), libmpv.so, ffmpeg, ffprobe, engine-commit.txt
DEPLOY_DIR="$ENGINE_DIR/../xmplayer_windows/bin/linux"
mkdir -p "$DEPLOY_DIR"
strip "build-linux/$XMPE_OUT" -o "$DEPLOY_DIR/xmpe"
cp "$DEPLOY_DIR/xmpe" "$DEPLOY_DIR/mpv"
strip "build-linux/$FFMPEG_OUT" -o "$DEPLOY_DIR/ffmpeg"
strip "build-linux/$FFPROBE_OUT" -o "$DEPLOY_DIR/ffprobe"
strip "$LIBMPV" -o "$DEPLOY_DIR/libmpv.so"
git -C "$ENGINE_DIR" rev-parse HEAD > "$DEPLOY_DIR/engine-commit.txt"
for f in xmpe mpv ffmpeg ffprobe libmpv.so engine-commit.txt; do echo "  $f  $(du -h "$DEPLOY_DIR/$f" | cut -f1)"; done
bash "$ENGINE_DIR/../xmplayer_windows/scripts/stage-linux-mpv-deps.sh" "$ENGINE_DIR/build-linux"   # xmpe's libva set (x11 + wayland + drm) covers libmpv's
echo "Linux engine: done"
