#!/usr/bin/env bash
# XMP Engine Build Script — MSYS2 / MinGW-w64
# This is the RECOMMENDED way to build xmpe.exe on Windows.
# All mpv subproject wrappers (vulkan, shaderc, spirv-cross) use GCC syntax
# and work natively with MinGW. No build.ninja patching required.
#
# Prerequisites:
#   MSYS2 installed to C:\msys64
#   Run in a MinGW64 shell (or via: build-xmp-mingw.ps1)
#   Packages: mingw-w64-x86_64-{gcc,meson,ninja,cmake,nasm,python} git
#
# Usage (from MinGW64 shell):
#   cd <this repository>
#   bash build-xmp-mingw.sh          # Full build
#   bash build-xmp-mingw.sh --quick  # Rebuild only (skip subproject setup)
#   bash build-xmp-mingw.sh --clean  # Clean + full build

set -euo pipefail

QUICK=0
CLEAN=0
BUILD_DIR="build-mingw"

for arg in "$@"; do
    case "$arg" in
        --quick|-q) QUICK=1 ;;
        --clean|-c) CLEAN=1 ;;
        *) echo "Unknown arg: $arg"; exit 1 ;;
    esac
done

echo ""
echo "=== XMP Engine Build (MinGW-w64) ==="
echo "Base: mpv v0.40.0-453-g701201b13"
echo ""

# ----- 1. Verify tools -----
echo "[1/5] Verifying tools..."
for tool in gcc g++ meson ninja cmake nasm python git; do
    if command -v "$tool" &>/dev/null; then
        echo "  OK: $tool -> $(command -v $tool)"
    else
        echo "  MISSING: $tool"
        exit 1
    fi
done

# ----- 2. Clean if requested -----
if [ "$CLEAN" -eq 1 ] && [ -d "$BUILD_DIR" ]; then
    echo ""
    echo "[2/5] Cleaning build directory..."
    rm -rf "$BUILD_DIR"
fi

# ----- 3. Set up subprojects (skip if --quick) -----
if [ "$QUICK" -eq 0 ]; then
    echo ""
    echo "[2/5] Setting up subprojects..."

    mkdir -p subprojects

    # Shaderc wrapper (from CI script)
    if [ ! -d "subprojects/shaderc_cmake" ]; then
        echo "  Cloning shaderc..."
        git clone https://github.com/google/shaderc --depth 1 subprojects/shaderc_cmake
        # Fix glslang install export
        glslang_cmake="subprojects/shaderc_cmake/third_party/CMakeLists.txt"
        if [ -f "$glslang_cmake" ]; then
            sed -i 's/set(GLSLANG_ENABLE_INSTALL $<NOT:${SKIP_GLSLANG_INSTALL}>)/set(GLSLANG_ENABLE_INSTALL OFF)/' "$glslang_cmake"
            echo "  Patched glslang: GLSLANG_ENABLE_INSTALL=OFF"
        fi
    fi

    mkdir -p subprojects/shaderc
    cat > subprojects/shaderc/meson.build << 'SHADERC_EOF'
project('shaderc', 'cpp', version: '2024.1')
python = find_program('python3')
run_command(python, '../shaderc_cmake/utils/git-sync-deps', check: true)
cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'CMAKE_MSVC_RUNTIME_LIBRARY': 'MultiThreaded',
    'CMAKE_POLICY_DEFAULT_CMP0091': 'NEW',
    'SHADERC_SKIP_INSTALL': 'ON',
    'SHADERC_SKIP_TESTS': 'ON',
    'SHADERC_SKIP_EXAMPLES': 'ON',
    'SHADERC_SKIP_COPYRIGHT_CHECK': 'ON',
    'SKIP_GLSLANG_INSTALL': 'ON',
    'SPIRV_SKIP_EXECUTABLES': 'ON',
    'SPIRV_SKIP_TESTS': 'ON',
})
shaderc_proj = cmake.subproject('shaderc_cmake', options: opts)
shaderc_dep = declare_dependency(dependencies: [
    shaderc_proj.dependency('shaderc'),
    shaderc_proj.dependency('shaderc_util'),
    shaderc_proj.dependency('SPIRV-Tools-static'),
    shaderc_proj.dependency('SPIRV-Tools-opt'),
    shaderc_proj.dependency('glslang'),
])
meson.override_dependency('shaderc', shaderc_dep)
SHADERC_EOF

    # SPIRV-Cross wrapper
    mkdir -p subprojects/spirv-cross-c-shared
    cat > subprojects/spirv-cross-c-shared/meson.build << 'SPIRV_EOF'
project('spirv-cross', 'cpp', version: '0.59.0')
cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'CMAKE_MSVC_RUNTIME_LIBRARY': 'MultiThreaded',
    'CMAKE_POLICY_DEFAULT_CMP0091': 'NEW',
    'SPIRV_CROSS_EXCEPTIONS_TO_ASSERTIONS': 'ON',
    'SPIRV_CROSS_CLI': 'OFF',
    'SPIRV_CROSS_ENABLE_TESTS': 'OFF',
    'SPIRV_CROSS_ENABLE_MSL': 'OFF',
    'SPIRV_CROSS_ENABLE_CPP': 'OFF',
    'SPIRV_CROSS_ENABLE_REFLECT': 'OFF',
    'SPIRV_CROSS_ENABLE_UTIL': 'OFF',
})
spirv_cross_proj = cmake.subproject('spirv-cross', options: opts)
spirv_cross_c_dep = declare_dependency(dependencies: [
    spirv_cross_proj.dependency('spirv-cross-c'),
    spirv_cross_proj.dependency('spirv-cross-core'),
    spirv_cross_proj.dependency('spirv-cross-glsl'),
    spirv_cross_proj.dependency('spirv-cross-hlsl'),
])
meson.override_dependency('spirv-cross-c-shared', spirv_cross_c_dep)
SPIRV_EOF

    # Vulkan-Loader wrapper (GCC syntax — works natively with MinGW)
    mkdir -p subprojects/vulkan
    cat > subprojects/vulkan/meson.build << 'VULKAN_EOF'
project('vulkan', 'cpp', version: '1.3.285')
cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'UPDATE_DEPS': 'ON',
    # GNU-assembler trampolines are x86 only; Windows on ARM (build-xmp-win-arm64.sh) uses the loader's C path
    'USE_GAS': host_machine.cpu_family() == 'x86_64' ? 'ON' : 'OFF',
})
opts.append_link_args(['-lcfgmgr32'], target: 'vulkan')
vulkan_proj = cmake.subproject('vulkan-loader', options: opts)
vulkan_dep = vulkan_proj.dependency('vulkan')
meson.override_dependency('vulkan', vulkan_dep)
VULKAN_EOF

    # Wrap files
    declare -A wraps
    wraps[ffmpeg]="url = https://gitlab.freedesktop.org/gstreamer/meson-ports/ffmpeg.git
revision = meson-8.0
[provide]
dependency_names = libavcodec, libavdevice, libavfilter, libavformat, libavutil, libswresample, libswscale
program_names = ffmpeg"

    wraps[libass]="url = https://github.com/libass/libass
revision = master"

    wraps[libplacebo]="url = https://code.videolan.org/videolan/libplacebo.git
revision = master"

    wraps[dav1d]="url = https://code.videolan.org/videolan/dav1d
revision = master
[provide]
dav1d = dav1d_dep"

    wraps[spirv-cross]="url = https://github.com/KhronosGroup/SPIRV-Cross
revision = main
method = cmake"

    wraps[vulkan-loader]="url = https://github.com/KhronosGroup/Vulkan-Loader
revision = main
method = cmake"

    for name in "${!wraps[@]}"; do
        wrapfile="subprojects/${name}.wrap"
        if [ ! -f "$wrapfile" ]; then
            echo "  Creating wrap: $wrapfile"
            cat > "$wrapfile" << WRAP_EOF
[wrap-git]
${wraps[$name]}
depth = 1
clone-recursive = true
WRAP_EOF
        fi
    done
fi

# ----- 4. Configure with meson -----
echo ""
echo "[3/5] Configuring with meson..."

# The licence lines of each setup come from desktop-engine.options (S1, D7); these are the platform lines.
STATIC_SUBPROJECTS=()
for sp in ffmpeg libass libplacebo dav1d luajit freetype2 fribidi harfbuzz zlib libpng libunibreak libjpeg-turbo lcms2 google-brotli bzip2; do
    STATIC_SUBPROJECTS+=("-D${sp}:default_library=static")
done
MESON_ARGS=(
    --wrap-mode=forcefallback
    "${STATIC_SUBPROJECTS[@]}"
    -Dc_link_args='-static'
    -Dcpp_link_args='-static'
    -Dtests=false
    # FFmpeg
    -Dffmpeg:tests=disabled
    -Dffmpeg:sdl2=disabled
    -Dffmpeg:vulkan=enabled
    -Dffmpeg:libdav1d=enabled
    -Dffmpeg:libvpl=disabled
    # No VA-API on Windows. subprojects/libva.wrap exists for the LINUX build and its meson builds a
    # SHARED library only; with forcefallback, ffmpeg's dependency('libva') picks it up and xmpe.exe
    # comes out importing libva.dll, which no Windows machine has (measured 2026-10-20: exit 127,
    # nothing printed). Windows hardware decode is d3d11va; the April builds had no libva either.
    -Dffmpeg:vaapi=disabled
    -Dvaapi=disabled
    -Dvaapi-win32=disabled
    # lcms2
    -Dlcms2:fastfloat=true
    -Dlcms2:jpeg=disabled
    -Dlcms2:tiff=disabled
    # libplacebo
    -Dlibplacebo:demos=false
    -Dlibplacebo:lcms=enabled
    -Dlibplacebo:shaderc=enabled
    -Dlibplacebo:tests=false
    -Dlibplacebo:vulkan=enabled
    -Dlibplacebo:d3d11=enabled
    # xxhash
    -Dxxhash:inline-all=true
    -Dxxhash:cli=false
    # GPU / Video Output
    -Dd3d11=enabled
    -Ddirect3d=auto
    -Dvulkan=enabled
    -Dgl=enabled
    -Dgl-win32=auto
    -Dgl-dxinterop=auto
    -Degl-angle=auto
    -Degl-angle-lib=auto
    -Degl-angle-win32=auto
    # Audio
    -Dwasapi=enabled
    -Dopenal=auto
    # HW Acceleration
    -Dcuda-hwaccel=auto
    -Dcuda-interop=auto
    -Dd3d-hwaccel=auto
    -Dd3d9-hwaccel=auto
    # Scripting
    -Dlua=luajit
    -Djavascript=disabled
    # Windows
    -Dwin32-smtc=enabled
    # Disabled
    -Ddrm=disabled
    -Dlibarchive=disabled
    -Drubberband=disabled
    -Dwayland=disabled
    -Dx11=disabled
)

LIBMPV_DIR="$BUILD_DIR-libmpv"
mapfile -t XMPE_OPTS < <(python TOOLS/licence-check.py --options xmpe | tr -d '\r')
mapfile -t LIBMPV_OPTS < <(python TOOLS/licence-check.py --options libmpv | tr -d '\r')
[ "$CLEAN" -eq 1 ] && rm -rf "$LIBMPV_DIR"
# xmpe + ffmpeg + ffprobe (GPL v3): everything static
[ -f "$BUILD_DIR/build.ninja" ] || meson setup "$BUILD_DIR" "${MESON_ARGS[@]}" -Ddefault_library=static "${XMPE_OPTS[@]}"
python TOOLS/licence-check.py "$BUILD_DIR" xmpe
# libmpv (LGPL v3): mpv shared (mpv-1.dll, loaded into the app by xmp_mpvrender), its media stack static inside it
[ -f "$LIBMPV_DIR/build.ninja" ] || meson setup "$LIBMPV_DIR" "${MESON_ARGS[@]}" -Ddefault_library=shared "${LIBMPV_OPTS[@]}"
python TOOLS/licence-check.py "$LIBMPV_DIR" libmpv

# Shaderc version file
for d in "$BUILD_DIR" "$LIBMPV_DIR"; do
    SHADER_VER="$d/subprojects/shaderc_cmake/build-version.inc"
    [ -f "$SHADER_VER" ] || { mkdir -p "$(dirname "$SHADER_VER")"; echo '"v2026.1"' > "$SHADER_VER"; }
done

# ----- 5. Build -----
echo ""
echo "[4/5] Building..."
target_file() {   # $1 = build dir, $2 = target name, $3 = type -> its file, relative to the build dir
    meson introspect "$1" --targets | python -c "
import json, os, sys
for t in json.load(sys.stdin):
    if t['name'] == '$2' and t['type'] == '$3':
        print(os.path.relpath(t['filename'][0], '$1')); break"
}
XMPE_OUT=$(target_file "$BUILD_DIR" xmpe executable)
FFMPEG_OUT=$(target_file "$BUILD_DIR" ffmpeg executable)
FFPROBE_OUT=$(target_file "$BUILD_DIR" ffprobe executable)
LIBMPV_OUT=$(target_file "$LIBMPV_DIR" mpv 'shared library')
for v in XMPE_OUT FFMPEG_OUT FFPROBE_OUT LIBMPV_OUT; do [ -n "${!v}" ] || { echo "no target for $v"; exit 1; }; done
ninja ${NINJA_JOBS:+-j$NINJA_JOBS} -C "$BUILD_DIR" "$XMPE_OUT" "$FFMPEG_OUT" "$FFPROBE_OUT"
ninja ${NINJA_JOBS:+-j$NINJA_JOBS} -C "$LIBMPV_DIR" "$LIBMPV_OUT"

# ----- 6. Post-build: strip + deploy the desktop set (S2): xmpe, mpv-1.dll, ffmpeg, ffprobe, engine-commit.txt -----
echo ""
echo "[5/5] Post-build..."
REPO="$(cd "$(dirname "$0")" && pwd)"
DEPLOY_DIR="$REPO/../xmplayer_windows/bin/win"
mkdir -p "$DEPLOY_DIR"
deploy() {   # $1 = file, $2 = deployed name
    strip "$1" -o "$DEPLOY_DIR/$2"
    echo "  $2  $(du -h "$DEPLOY_DIR/$2" | cut -f1)"
}
deploy "$BUILD_DIR/$XMPE_OUT" xmpe.exe
deploy "$BUILD_DIR/$FFMPEG_OUT" ffmpeg.exe
deploy "$BUILD_DIR/$FFPROBE_OUT" ffprobe.exe
deploy "$LIBMPV_DIR/$LIBMPV_OUT" mpv-1.dll
cp "$DEPLOY_DIR/mpv-1.dll" "$REPO/../xmplayer_windows/mpv-1.dll"   # the dev run loads the repo-root copy (main.js)
git -C "$REPO" rev-parse HEAD > "$DEPLOY_DIR/engine-commit.txt"
echo "  engine-commit.txt  $(cat "$DEPLOY_DIR/engine-commit.txt")"
echo ""
echo "Build complete!"
