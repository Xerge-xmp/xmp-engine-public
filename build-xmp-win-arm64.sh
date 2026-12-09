#!/usr/bin/env bash
# XMP Engine — WINDOWS ARM64 (owner 2026-11-23: "begin, document your process, this will be a regular occurring build";
# process: f:/XMPlayertest/MD/WINDOWS_ARM64_BUILD.md). CROSS-compiled on the x64 dev PC:
#   - MSYS2 MinGW64 runs the build (meson, ninja, cmake, python) and is the BUILD-machine compiler (gcc) for the
#     generators that run during the build (LuaJIT's minilua/buildvm, ...);
#   - llvm-mingw (clang, aarch64-w64-mingw32, unpacked in toolchains/ beside this repository) is the HOST compiler.
# The same feature set as build-xmp-mingw.sh (x64), plus, from this ONE build:
#   - TWO builds from desktop-engine.options (MD/DESKTOP_ENGINE_LICENCE_SPEC.md, the same on every desktop target):
#     build-win-arm64 = xmpe.exe + FFmpeg's ffmpeg.exe / ffprobe.exe (GPL v3, separate programs);
#     build-win-arm64-libmpv = mpv-1.dll (LGPL v3 — xmp_mpvrender LoadLibrary's it INTO the app for the immersive guide
#     preview), its media libraries STATIC inside it; TOOLS/licence-check.py after each setup.
# Output -> ../xmplayer_windows/bin/win-arm64/{xmpe.exe, mpv-1.dll, ffmpeg.exe, ffprobe.exe}, each checked: ARM64 PE
# (machine 0xaa64) importing only Windows system DLLs (no libc++ / libunwind / winpthread DLL left to ship).
#
# Usage (MSYS2 MinGW64 shell, or build-xmp-win-arm64.ps1):  bash build-xmp-win-arm64.sh [--clean]
set -euo pipefail
cd "$(dirname "$0")"

CLEAN=0
for arg in "$@"; do case "$arg" in --clean|-c) CLEAN=1 ;; *) echo "Unknown arg: $arg"; exit 1 ;; esac; done

LLVM_MINGW_WIN=${LLVM_MINGW_WIN:-$(cd .. && (pwd -W 2>/dev/null || pwd))/toolchains/llvm-mingw-20261117-ucrt-x86_64}
LLVM_MINGW=$(cygpath -u "$LLVM_MINGW_WIN")
BUILD_DIR=build-win-arm64
CROSS_FILE=cross-win-arm64.ini
DEPLOY_DIR="$(pwd)/../xmplayer_windows/bin/win-arm64"
T=aarch64-w64-mingw32

echo ""
echo "=== XMP Engine Build — Windows ARM64 (llvm-mingw cross) ==="
[ -x "$LLVM_MINGW/bin/$T-clang.exe" ] || { echo "llvm-mingw not found at $LLVM_MINGW_WIN"; exit 1; }
export PATH="$LLVM_MINGW/bin:$PATH"
for tool in meson ninja cmake python gcc; do command -v "$tool" >/dev/null || { echo "MISSING: $tool (MSYS2 mingw64)"; exit 1; }; done
"$T-clang" --version | head -1
[ -d subprojects/ffmpeg ] || { echo "subprojects not set up — run build-xmp-mingw.sh once first (it writes the wraps)"; exit 1; }

# ----- C++/WinRT headers for win32-smtc (the media-key / now-playing integration, enabled as on x64) -----
# llvm-mingw ships none; MSYS2's mingw-w64-x86_64-cppwinrt has them generated in /mingw64/include/winrt. They are plain
# C++ (no architecture in them), so that ONE folder — nothing else of MinGW's x64 include tree — goes on the ARM64
# include path (meson stopped at "C++ header 'winrt/base.h' not found" without it).
CPPWINRT_INC="$(pwd)/cppwinrt-include"
if [ ! -f "$CPPWINRT_INC/winrt/base.h" ]; then
    [ -f /mingw64/include/winrt/base.h ] || { echo "MISSING: /mingw64/include/winrt (pacman -S mingw-w64-x86_64-cppwinrt)"; exit 1; }
    rm -rf "$CPPWINRT_INC"; mkdir -p "$CPPWINRT_INC"; cp -r /mingw64/include/winrt "$CPPWINRT_INC/"
fi
CPPWINRT_INC_WIN=$(cygpath -m "$CPPWINRT_INC")

# ----- the cross file (Windows paths: MSYS2's meson is a native Windows python) -----
cat > "$CROSS_FILE" <<EOF
[binaries]
c = '$LLVM_MINGW_WIN/bin/$T-clang.exe'
cpp = '$LLVM_MINGW_WIN/bin/$T-clang++.exe'
ar = '$LLVM_MINGW_WIN/bin/llvm-ar.exe'
ranlib = '$LLVM_MINGW_WIN/bin/llvm-ranlib.exe'
strip = '$LLVM_MINGW_WIN/bin/llvm-strip.exe'
windres = '$LLVM_MINGW_WIN/bin/$T-windres.exe'
dlltool = '$LLVM_MINGW_WIN/bin/llvm-dlltool.exe'
cmake = 'cmake'

[host_machine]
system = 'windows'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[properties]
needs_exe_wrapper = true

[built-in options]
cpp_args = ['-isystem', '$CPPWINRT_INC_WIN']

[cmake]
CMAKE_SYSTEM_NAME = 'Windows'
CMAKE_SYSTEM_PROCESSOR = 'ARM64'
# Libraries / headers / packages ONLY from the ARM64 sysroot: CMake's lookup otherwise reached MSYS2's x64
# /mingw64/lib/libbz2.dll.a for freetype ("machine type x64 conflicts with arm64" at the libmpv link). bzip2 itself is a
# subproject (subprojects/bzip2.wrap, built static like everything else); this keeps any other x64 library out too.
CMAKE_FIND_ROOT_PATH = '$LLVM_MINGW_WIN/$T'
CMAKE_FIND_ROOT_PATH_MODE_PROGRAM = 'NEVER'
CMAKE_FIND_ROOT_PATH_MODE_LIBRARY = 'ONLY'
CMAKE_FIND_ROOT_PATH_MODE_INCLUDE = 'ONLY'
CMAKE_FIND_ROOT_PATH_MODE_PACKAGE = 'ONLY'
EOF

# ----- the native file: the BUILD-machine compilers by full path -----
# Without it meson 1.10.1 finds `cc` but runs its probe with no executable ("Running command: -cpp -x c -E -dM -")
# and reports "Compiler for language c for the build machine not found" — fribidi's gen.tab generators then fail.
NATIVE_FILE=native-win-x64.ini
MINGW_WIN=$(cygpath -m /mingw64)
cat > "$NATIVE_FILE" <<EOF
[binaries]
c = '$MINGW_WIN/bin/gcc.exe'
cpp = '$MINGW_WIN/bin/g++.exe'
ar = '$MINGW_WIN/bin/ar.exe'
strip = '$MINGW_WIN/bin/strip.exe'
pkg-config = '$MINGW_WIN/bin/pkg-config.exe'
cmake = '$MINGW_WIN/bin/cmake.exe'
EOF

if [ "$CLEAN" -eq 1 ] && [ -d "$BUILD_DIR" ]; then echo "Cleaning $BUILD_DIR"; rm -rf "$BUILD_DIR"; fi

# ----- configure -----
# Every subproject static (so mpv-1.dll and xmpe.exe carry their media stack inside); mpv itself both (static for
# xmpe.exe, shared for mpv-1.dll). CUDA is off: no NVIDIA decode on Windows on ARM.
STATIC_SUBPROJECTS=()
for sp in ffmpeg libass libplacebo dav1d luajit freetype2 fribidi harfbuzz zlib libpng libunibreak libjpeg-turbo lcms2 google-brotli bzip2; do
    STATIC_SUBPROJECTS+=("-D${sp}:default_library=static")
done
MESON_ARGS=(
    --cross-file "$CROSS_FILE"
    --native-file "$NATIVE_FILE"
    --wrap-mode=forcefallback
    "${STATIC_SUBPROJECTS[@]}"
    -Dc_link_args=-static
    -Dcpp_link_args=-static
    -Dtests=false
    -Dffmpeg:tests=disabled
    -Dffmpeg:sdl2=disabled
    -Dffmpeg:vulkan=enabled
    -Dffmpeg:libdav1d=enabled
    -Dffmpeg:libvpl=disabled
    -Dffmpeg:vaapi=disabled
    -Dvaapi=disabled
    -Dvaapi-win32=disabled
    -Dlcms2:fastfloat=true
    -Dlcms2:jpeg=disabled
    -Dlcms2:tiff=disabled
    -Dlibplacebo:demos=false
    -Dlibplacebo:lcms=enabled
    -Dlibplacebo:shaderc=enabled
    -Dlibplacebo:tests=false
    -Dlibplacebo:vulkan=enabled
    -Dlibplacebo:d3d11=enabled
    -Dxxhash:inline-all=true
    -Dxxhash:cli=false
    -Dd3d11=enabled
    -Ddirect3d=auto
    -Dvulkan=enabled
    -Dgl=enabled
    -Dgl-win32=auto
    -Dgl-dxinterop=auto
    -Degl-angle=auto
    -Degl-angle-lib=auto
    -Degl-angle-win32=auto
    -Dwasapi=enabled
    -Dopenal=auto
    -Dcuda-hwaccel=disabled
    -Dcuda-interop=disabled
    -Dd3d-hwaccel=auto
    -Dd3d9-hwaccel=auto
    -Dlua=luajit
    -Djavascript=disabled
    -Dwin32-smtc=enabled
    -Ddrm=disabled
    -Dlibarchive=disabled
    -Drubberband=disabled
    -Dwayland=disabled
    -Dx11=disabled
)
# The two desktop builds (desktop-engine.options, S1 / D7): xmpe + ffmpeg + ffprobe (GPL v3) and libmpv (LGPL v3).
LIBMPV_DIR="$BUILD_DIR-libmpv"
[ "$CLEAN" -eq 1 ] && rm -rf "$LIBMPV_DIR"
mapfile -t XMPE_OPTS < <(python TOOLS/licence-check.py --options xmpe | tr -d '\r')
mapfile -t LIBMPV_OPTS < <(python TOOLS/licence-check.py --options libmpv | tr -d '\r')
[ -f "$BUILD_DIR/build.ninja" ] || meson setup "$BUILD_DIR" "${MESON_ARGS[@]}" -Ddefault_library=static "${XMPE_OPTS[@]}"
python TOOLS/licence-check.py "$BUILD_DIR" xmpe
[ -f "$LIBMPV_DIR/build.ninja" ] || meson setup "$LIBMPV_DIR" "${MESON_ARGS[@]}" -Ddefault_library=shared "${LIBMPV_OPTS[@]}"
python TOOLS/licence-check.py "$LIBMPV_DIR" libmpv
for d in "$BUILD_DIR" "$LIBMPV_DIR"; do
    SHADER_VER="$d/subprojects/shaderc_cmake/build-version.inc"
    [ -f "$SHADER_VER" ] || { mkdir -p "$(dirname "$SHADER_VER")"; echo '"v2026.1"' > "$SHADER_VER"; }
done

# ----- build: xmpe.exe, the shared libmpv, ffmpeg.exe, ffprobe.exe -----
target_file() {   # $1 = build dir, $2 = target name, $3 = type -> its file, relative to the build dir
    meson introspect "$1" --targets | python -c "
import json, os, sys
for t in json.load(sys.stdin):
    if t['name'] == '$2' and t['type'] == '$3':
        print(os.path.relpath(t['filename'][0], '$1')); break"
}
LIBMPV_OUT=$(target_file "$LIBMPV_DIR" mpv 'shared library')
XMPE_OUT=$(target_file "$BUILD_DIR" xmpe executable)
FFMPEG_OUT=$(target_file "$BUILD_DIR" ffmpeg executable)
FFPROBE_OUT=$(target_file "$BUILD_DIR" ffprobe executable)
for v in LIBMPV_OUT XMPE_OUT FFMPEG_OUT FFPROBE_OUT; do [ -n "${!v}" ] || { echo "no target for $v"; exit 1; }; done
echo "targets: $XMPE_OUT  $FFMPEG_OUT  $FFPROBE_OUT  |  $LIBMPV_OUT"
ninja ${NINJA_JOBS:+-j$NINJA_JOBS} -C "$BUILD_DIR" "$XMPE_OUT" "$FFMPEG_OUT" "$FFPROBE_OUT"
ninja ${NINJA_JOBS:+-j$NINJA_JOBS} -C "$LIBMPV_DIR" "$LIBMPV_OUT"

# ----- gate + deploy -----
mkdir -p "$DEPLOY_DIR"
SYSTEM_DLLS='^(kernel32|user32|gdi32|advapi32|shell32|shcore|ole32|oleaut32|comdlg32|ws2_32|winmm|bcrypt|crypt32|secur32|ncrypt|shlwapi|version|setupapi|cfgmgr32|dwmapi|uxtheme|imm32|avrt|avicap32|d2d1|dwrite|mfplat|mfuuid|propsys|d3d11|d3d9|dxgi|d3dcompiler_47|opengl32|dbghelp|iphlpapi|userenv|ntdll|powrprof|psapi|comctl32|winhttp|wininet|ksuser|mf|mfreadwrite|strmiids|vulkan-1|api-ms-win-[a-z0-9-]+|ucrtbase|msvcrt)\.dll$'
deploy() {   # $1 = build output (relative to the build dir, or a path from $LIBMPV_DIR), $2 = deployed name
    local src="$BUILD_DIR/$1" dst="$DEPLOY_DIR/$2"
    [ -f "$src" ] || src="$1"
    llvm-strip "$src" -o "$dst"
    local machine; machine=$(python -c "import struct,sys; b=open(sys.argv[1],'rb').read(); o=struct.unpack_from('<I',b,0x3c)[0]; print(hex(struct.unpack_from('<H',b,o+4)[0]))" "$dst")
    [ "$machine" = "0xaa64" ] || { echo "GATE: $2 is machine $machine, not ARM64"; exit 1; }
    local bad; bad=$(llvm-objdump -p "$dst" | sed -n 's/^ *DLL Name: //p' | tr 'A-Z' 'a-z' | grep -Ev "$SYSTEM_DLLS" || true)
    [ -z "$bad" ] || { echo "GATE: $2 imports non-system DLLs: $bad"; exit 1; }
    echo "  $2  $(du -h "$dst" | cut -f1)  ARM64, system DLLs only"
}
echo ""
echo "Deploying to $DEPLOY_DIR"
deploy "$XMPE_OUT" xmpe.exe
deploy "$LIBMPV_DIR/$LIBMPV_OUT" mpv-1.dll
deploy "$FFMPEG_OUT" ffmpeg.exe
deploy "$FFPROBE_OUT" ffprobe.exe
# The Vulkan loader: xmpe.exe and mpv-1.dll import vulkan-1.dll (as the x64 xmpe.exe does, which relies on the one GPU
# drivers put in System32). On Windows on ARM that runtime is not on every device (older Snapdragons) and without it
# xmpe.exe would not start at all, so the ARM64 package carries the loader this build made, beside xmpe.exe (the exe's
# directory is searched first). With a Vulkan driver it finds the driver as the system loader would; without one, mpv's
# vulkan context fails and it takes d3d11.
VK_LOADER=$(ls "$BUILD_DIR"/subprojects/vulkan-loader/*.dll 2>/dev/null | head -1)
[ -n "$VK_LOADER" ] || { echo "GATE: the Vulkan loader DLL was not built"; exit 1; }
deploy "${VK_LOADER#$BUILD_DIR/}" vulkan-1.dll
git rev-parse HEAD > "$DEPLOY_DIR/engine-commit.txt"
echo "  engine-commit.txt  $(cat "$DEPLOY_DIR/engine-commit.txt")"
echo "Windows ARM64 engine: done"
