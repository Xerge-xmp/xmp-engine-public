#!/bin/bash
# XMP Engine Android Build Script (arm64-v8a)
# Run from WSL: bash build-xmp-android.sh (from the engine folder)
#
# Prerequisites:
#   - Android NDK r27c at ~/android-ndk/android-ndk-r27c
#   - meson, ninja, pkg-config, nasm, python3
#
# Usage:
#   ./build-xmp-android.sh          # Full build
#   ./build-xmp-android.sh --quick  # Rebuild only (skip subproject setup)
#   ./build-xmp-android.sh --clean  # Clean + full rebuild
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

# NDK configuration
NDK_ROOT="$HOME/android-ndk/android-ndk-r27c"
NDK_TOOLCHAIN="$NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64"
API_LEVEL=21
ARCH="aarch64"
TARGET="${ARCH}-linux-android${API_LEVEL}"
SYSROOT="$NDK_TOOLCHAIN/sysroot"
BUILD_DIR="build-android-arm64"
CROSS_FILE="$SCRIPT_DIR/android-aarch64-cross.txt"

echo ""
echo "=== XMP Engine Android Build (arm64-v8a) ==="
echo "Base: mpv v0.40.0-453-g701201b13 (xmp fork)"
echo "NDK: r27c  API: $API_LEVEL  Arch: $ARCH"
echo ""

# ----- 1. Verify tools -----
echo "[1/6] Checking build tools..."
TOOLS=(meson ninja pkg-config python3)
for tool in "${TOOLS[@]}"; do
    if command -v "$tool" &>/dev/null; then
        echo "  OK: $tool -> $(command -v "$tool")"
    else
        echo "  MISSING: $tool"
        exit 1
    fi
done

if [ ! -d "$NDK_ROOT" ]; then
    echo "  MISSING: NDK at $NDK_ROOT"
    exit 1
fi
echo "  OK: NDK -> $NDK_ROOT"

# Verify cross-compiler
if ! "$NDK_TOOLCHAIN/bin/${TARGET}-clang" --version &>/dev/null; then
    echo "  MISSING: ${TARGET}-clang cross-compiler"
    exit 1
fi
echo "  OK: ${TARGET}-clang"

# ----- 1b. Build OpenSSL for Android if not already built -----
OPENSSL_PREFIX="$SCRIPT_DIR/build-openssl-arm64"
if [ ! -f "$OPENSSL_PREFIX/lib/pkgconfig/openssl.pc" ]; then
    echo ""
    echo "[1b/6] Building OpenSSL for Android arm64..."
    OPENSSL_VERSION="3.3.0"
    OPENSSL_DIR="openssl-${OPENSSL_VERSION}"
    OPENSSL_TAR="openssl-${OPENSSL_VERSION}.tar.gz"
    if [ ! -d "$OPENSSL_DIR" ]; then
        if [ ! -f "$OPENSSL_TAR" ]; then
            echo "  Downloading OpenSSL ${OPENSSL_VERSION}..."
            wget -q "https://www.openssl.org/source/${OPENSSL_TAR}"
        fi
        tar xzf "$OPENSSL_TAR"
    fi
    cd "$OPENSSL_DIR"
    make clean 2>/dev/null || true
    export ANDROID_NDK_ROOT="$NDK_ROOT"
    export PATH="${NDK_TOOLCHAIN}/bin:${PATH}"
    ./Configure android-arm64 \
        -D__ANDROID_API__=${API_LEVEL} \
        --prefix="$OPENSSL_PREFIX" \
        shared no-tests no-asm -fPIC
    make -j$(nproc)
    make install_sw
    cd "$SCRIPT_DIR"
    echo "  OpenSSL built: $OPENSSL_PREFIX"
else
    echo "  OpenSSL already built at $OPENSSL_PREFIX"
fi

# ----- 1c. Build libssh for Android (SFTP/FTP protocol dep for ffmpeg) -----
# Same from-source pattern as OpenSSL above. libssh is CMake, cross-compiles cleanly with the NDK
# toolchain file; it needs OpenSSL (built above) and zlib (in the NDK sysroot). ffmpeg's meson port
# maps -Dffmpeg:libssh=enabled -> pkg-config 'libssh' (sftp.h/sftp_init), so we install to a prefix
# and add its lib/pkgconfig to the cross-file pkg_config_libdir below.
LIBSSH_PREFIX="$SCRIPT_DIR/build-libssh-arm64"
if [ ! -f "$LIBSSH_PREFIX/lib/pkgconfig/libssh.pc" ]; then
    echo ""
    echo "[1c/6] Building libssh for Android arm64..."
    LIBSSH_VERSION="0.10.6"
    LIBSSH_DIR="libssh-${LIBSSH_VERSION}"
    LIBSSH_TAR="libssh-${LIBSSH_VERSION}.tar.xz"
    if [ ! -d "$LIBSSH_DIR" ]; then
        if [ ! -f "$LIBSSH_TAR" ]; then
            echo "  Downloading libssh ${LIBSSH_VERSION}..."
            wget -q "https://www.libssh.org/files/0.10/${LIBSSH_TAR}"
        fi
        tar xf "$LIBSSH_TAR"
    fi
    rm -rf "$LIBSSH_DIR/build-android"
    cmake -S "$LIBSSH_DIR" -B "$LIBSSH_DIR/build-android" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$NDK_ROOT/build/cmake/android.toolchain.cmake" \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DANDROID_ABI=arm64-v8a \
        -DANDROID_PLATFORM=android-${API_LEVEL} \
        -DCMAKE_INSTALL_PREFIX="$LIBSSH_PREFIX" \
        -DBUILD_SHARED_LIBS=ON \
        -DWITH_GSSAPI=OFF -DWITH_SERVER=OFF -DWITH_EXAMPLES=OFF \
        -DWITH_NACL=OFF -DUNIT_TESTING=OFF -DWITH_ZLIB=ON \
        -DCMAKE_C_FLAGS="-DS_IWRITE=S_IWUSR -DS_IREAD=S_IRUSR" \
        -DOPENSSL_ROOT_DIR="$OPENSSL_PREFIX" \
        -DOPENSSL_INCLUDE_DIR="$OPENSSL_PREFIX/include" \
        -DOPENSSL_CRYPTO_LIBRARY="$OPENSSL_PREFIX/lib/libcrypto.so" \
        -DOPENSSL_SSL_LIBRARY="$OPENSSL_PREFIX/lib/libssl.so"
    ninja -C "$LIBSSH_DIR/build-android"
    ninja -C "$LIBSSH_DIR/build-android" install
    echo "  libssh built: $LIBSSH_PREFIX"
else
    echo "  libssh already built at $LIBSSH_PREFIX"
fi

# ----- 1d. Build libsmb2 for Android (SMB2/3 stream source for the app's smb:// handler) -----
# NOT an ffmpeg dep — libsmb2 backs the app's mpv stream_cb "smb://" handler (xmp_smb_stream_cb.cpp),
# the way libmpv itself is produced here and staged into the app's jniLibs. Plain CMake, LGPL, zero
# deps; Kerberos/GSSAPI disabled (NTLMv2/SMB2/3 auth needs neither). Its .so + headers deploy to the
# app at the post-build stage below (LIBSMB2_PREFIX).
LIBSMB2_PREFIX="$SCRIPT_DIR/build-libsmb2-arm64"
if [ ! -f "$LIBSMB2_PREFIX/lib/libsmb2.so" ]; then
    echo ""
    echo "[1d/6] Building libsmb2 for Android arm64..."
    LIBSMB2_DIR="libsmb2-src"
    if [ ! -d "$LIBSMB2_DIR" ]; then
        git clone --depth 1 https://github.com/sahlberg/libsmb2.git "$LIBSMB2_DIR"
    fi
    rm -rf "$LIBSMB2_DIR/build-android-arm64"
    cmake -S "$LIBSMB2_DIR" -B "$LIBSMB2_DIR/build-android-arm64" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$NDK_ROOT/build/cmake/android.toolchain.cmake" \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DANDROID_ABI=arm64-v8a \
        -DANDROID_PLATFORM=android-${API_LEVEL} \
        -DCMAKE_INSTALL_PREFIX="$LIBSMB2_PREFIX" \
        -DBUILD_SHARED_LIBS=ON \
        -DENABLE_LIBKRB5=OFF -DENABLE_GSSAPI=OFF -DENABLE_EXAMPLES=OFF
    ninja -C "$LIBSMB2_DIR/build-android-arm64"
    ninja -C "$LIBSMB2_DIR/build-android-arm64" install
    echo "  libsmb2 built: $LIBSMB2_PREFIX"
else
    echo "  libsmb2 already built at $LIBSMB2_PREFIX"
fi

# ----- 1e. Teletext: FFmpeg's OWN decoder (xmp_teletext, libavcodec/xmp_teletextdec.c) - no libzvbi. libzvbi holds
# GPL-2-only code, and the Android engine is LGPL v3 (MD/ANDROID_ENGINE_LICENCE_SPEC.md D3): it is never linked here.

# ----- 2. Generate meson cross file -----
echo ""
echo "[2/6] Generating meson cross-compilation file..."
cat > "$CROSS_FILE" << CROSSEOF
[binaries]
c = '${NDK_TOOLCHAIN}/bin/${TARGET}-clang'
cpp = '${NDK_TOOLCHAIN}/bin/${TARGET}-clang++'
ar = '${NDK_TOOLCHAIN}/bin/llvm-ar'
strip = '${NDK_TOOLCHAIN}/bin/llvm-strip'
ranlib = '${NDK_TOOLCHAIN}/bin/llvm-ranlib'
ld = '${NDK_TOOLCHAIN}/bin/ld.lld'
nm = '${NDK_TOOLCHAIN}/bin/llvm-nm'
objcopy = '${NDK_TOOLCHAIN}/bin/llvm-objcopy'
objdump = '${NDK_TOOLCHAIN}/bin/llvm-objdump'
readelf = '${NDK_TOOLCHAIN}/bin/llvm-readelf'
pkg-config = '/usr/bin/pkg-config'
nasm = '/usr/bin/nasm'

[built-in options]
c_std = 'gnu11'
c_args = ['--sysroot=${SYSROOT}', '-fPIC', '-DANDROID', '-I${OPENSSL_PREFIX}/include', '-I${LIBSSH_PREFIX}/include']
c_link_args = ['--sysroot=${SYSROOT}', '-fPIC', '-lm', '-llog', '-landroid', '-L${OPENSSL_PREFIX}/lib', '-L${LIBSSH_PREFIX}/lib']
cpp_std = 'c++17'
cpp_args = ['--sysroot=${SYSROOT}', '-fPIC', '-DANDROID', '-I${OPENSSL_PREFIX}/include', '-I${LIBSSH_PREFIX}/include']
cpp_link_args = ['--sysroot=${SYSROOT}', '-fPIC', '-lm', '-llog', '-landroid', '-L${OPENSSL_PREFIX}/lib', '-L${LIBSSH_PREFIX}/lib']

[properties]
sys_root = '${SYSROOT}'
pkg_config_libdir = ['${SYSROOT}/usr/lib/${ARCH}-linux-android', '${OPENSSL_PREFIX}/lib/pkgconfig', '${LIBSSH_PREFIX}/lib/pkgconfig']

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
CROSSEOF

echo "  Written: $CROSS_FILE"

# ----- 3. Clean if requested -----
if [ "$CLEAN" = true ] && [ -d "$BUILD_DIR" ]; then
    echo ""
    echo "[3/6] Cleaning $BUILD_DIR directory..."
    rm -rf "$BUILD_DIR"
fi

# ----- 4. Set up subprojects (skip if --quick) -----
if [ "$QUICK" = false ]; then
    echo ""
    echo "[3/6] Setting up subprojects..."

    mkdir -p subprojects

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
fi

# ----- 5. Configure with meson -----
echo ""
echo "[4/6] Configuring with meson..."

# Android build strategy:
# - Build as shared library (libmpv.so) for JNI loading
# - No cplayer (no standalone executable on Android)
# - Static link all media libs (ffmpeg, libass, libplacebo, dav1d, etc.)
# - Use Android EGL + OpenGL ES for rendering
# - Use OpenSL ES for audio output
# - Disable all desktop display backends (X11, Wayland, DRM)
# - Disable desktop audio backends (PulseAudio, ALSA, PipeWire)

FORCE_FALLBACK="ffmpeg,libass,libplacebo,dav1d,luajit,freetype2,fribidi,harfbuzz,zlib,libpng"

if [ ! -f "$BUILD_DIR/build.ninja" ]; then
    meson setup "$BUILD_DIR" \
        --cross-file="$CROSS_FILE" \
        --wrap-mode=default \
        --force-fallback-for=$FORCE_FALLBACK \
        -Ddefault_library=both \
        -Dlibmpv=true \
        -Dcplayer=false \
        -Dtests=false \
        -Dgpl=false \
        \
        -Dffmpeg:gpl=disabled \
        -Dffmpeg:version3=enabled \
        -Dffmpeg:tests=disabled \
        -Dffmpeg:programs=disabled \
        -Dffmpeg:sdl2=disabled \
        -Dffmpeg:vulkan=disabled \
        -Dffmpeg:libdav1d=enabled \
        -Dffmpeg:libvpl=disabled \
        -Dffmpeg:libmfx=disabled \
        -Dffmpeg:mediacodec=enabled \
        -Dffmpeg:mediandk=enabled \
        -Dffmpeg:jni=enabled \
        -Dffmpeg:openssl=enabled \
        -Dffmpeg:libssh=enabled \
        -Dffmpeg:libssh_protocol=enabled \
        -Dffmpeg:ftp_protocol=enabled \
        -Dffmpeg:libzvbi=disabled \
        -Dffmpeg:xmp_teletext_decoder=enabled \
        \
        -Dlibass:fontconfig=disabled \
        -Dlibass:require-system-font-provider=false \
        -Dlibass:directwrite=disabled \
        -Dlibass:coretext=disabled \
        \
        -Dlibplacebo:demos=false \
        -Dlibplacebo:lcms=disabled \
        -Dlibplacebo:tests=false \
        -Dlibplacebo:vulkan=disabled \
        -Dlibplacebo:d3d11=disabled \
        -Dlibplacebo:opengl=enabled \
        \
        -Dxxhash:inline-all=true \
        -Dxxhash:cli=false \
        \
        -Dd3d11=disabled \
        -Dvulkan=disabled \
        -Djavascript=disabled \
        -Dwin32-smtc=disabled \
        -Dlua=luajit \
        -Duchardet=disabled \
        \
        -Dx11=disabled \
        -Dwayland=disabled \
        -Ddrm=disabled \
        -Degl=disabled \
        -Degl-x11=disabled \
        -Degl-wayland=disabled \
        -Degl-drm=disabled \
        -Degl-android=enabled \
        -Dgbm=disabled \
        -Dpulse=disabled \
        -Dalsa=disabled \
        -Dpipewire=disabled \
        -Dopensles=enabled \
        -Dandroid-media-ndk=enabled \
        -Dlibarchive=disabled \
        -Drubberband=disabled \
        -Dgl=enabled \
        -Dshaderc=disabled \
        -Dplain-gl=enabled
else
    echo "  Build already configured, running meson configure to apply any changes..."
    # the cross file is regenerated above: --reconfigure makes meson read it again (new deps / include paths)
    meson setup --reconfigure "$BUILD_DIR" --cross-file="$CROSS_FILE" >/dev/null
    meson configure "$BUILD_DIR" \
        -Ddefault_library=both \
        -Dlibmpv=true \
        -Dcplayer=false \
        -Dtests=false \
        -Dgpl=false \
        -Dffmpeg:gpl=disabled \
        -Dffmpeg:version3=enabled \
        -Dffmpeg:tests=disabled \
        -Dffmpeg:programs=disabled \
        -Dffmpeg:sdl2=disabled \
        -Dffmpeg:vulkan=disabled \
        -Dffmpeg:libdav1d=enabled \
        -Dffmpeg:libvpl=disabled \
        -Dffmpeg:libmfx=disabled \
        -Dffmpeg:mediacodec=enabled \
        -Dffmpeg:mediandk=enabled \
        -Dffmpeg:jni=enabled \
        -Dffmpeg:openssl=enabled \
        -Dffmpeg:libssh=enabled \
        -Dffmpeg:libssh_protocol=enabled \
        -Dffmpeg:ftp_protocol=enabled \
        -Dffmpeg:libzvbi=disabled \
        -Dffmpeg:xmp_teletext_decoder=enabled \
        -Dlibass:fontconfig=disabled \
        -Dlibass:require-system-font-provider=false \
        -Dlibass:directwrite=disabled \
        -Dlibass:coretext=disabled \
        -Dlibplacebo:demos=false \
        -Dlibplacebo:lcms=disabled \
        -Dlibplacebo:tests=false \
        -Dlibplacebo:vulkan=disabled \
        -Dlibplacebo:d3d11=disabled \
        -Dlibplacebo:opengl=enabled \
        -Dd3d11=disabled \
        -Dvulkan=disabled \
        -Djavascript=disabled \
        -Dwin32-smtc=disabled \
        -Dlua=luajit \
        -Duchardet=disabled \
        -Dx11=disabled \
        -Dwayland=disabled \
        -Ddrm=disabled \
        -Degl=disabled \
        -Degl-x11=disabled \
        -Degl-wayland=disabled \
        -Degl-drm=disabled \
        -Degl-android=enabled \
        -Dgbm=disabled \
        -Dpulse=disabled \
        -Dalsa=disabled \
        -Dpipewire=disabled \
        -Dopensles=enabled \
        -Dandroid-media-ndk=enabled \
        -Dlibarchive=disabled \
        -Drubberband=disabled \
        -Dgl=enabled \
        -Dshaderc=disabled \
        -Dplain-gl=enabled
fi

# ----- 5b. THE LICENCE (MD/ANDROID_ENGINE_LICENCE_SPEC.md S1 / S6): the Android engine is LGPL v3. A GPL part (mpv's gpl,
# FFmpeg's gpl, libzvbi) stops the build here - the app that loads this engine is closed, which only LGPL allows.
FFCONF="$BUILD_DIR/subprojects/ffmpeg/config.h"; MPVCONF="$BUILD_DIR/config.h"
lic_gpl=$(grep -c "define CONFIG_GPL 1" "$FFCONF" 2>/dev/null || true); lic_v3=$(grep -c "define CONFIG_VERSION3 1" "$FFCONF" 2>/dev/null || true)
lic_zvbi=$(grep -c "define CONFIG_LIBZVBI 1" "$FFCONF" 2>/dev/null || true); lic_mpv=$(grep -c "define HAVE_GPL 1" "$MPVCONF" 2>/dev/null || true)
if [ ! -f "$FFCONF" ] || [ ! -f "$MPVCONF" ] || [ "$lic_gpl" != 0 ] || [ "$lic_v3" != 1 ] || [ "$lic_zvbi" != 0 ] || [ "$lic_mpv" != 0 ]; then
    echo "LICENCE: GPL part found (ffmpeg gpl=$lic_gpl version3=$lic_v3 libzvbi=$lic_zvbi, mpv gpl=$lic_mpv) - the Android engine must be LGPL v3"
    exit 3
fi
echo "LICENCE: LGPL v3 (gpl 0, version3 1, zvbi 0, mpv gpl 0)"

# ----- 6. Build -----
echo ""
echo "[5/6] Building..."
# OOM-resilient build: start at NINJA_JOBS, retry with fewer on failure
NINJA_JOBS=${NINJA_JOBS:-2}
BUILD_OK=false
set +e  # Allow ninja to fail so we can retry
for jobs in $NINJA_JOBS 1; do
    echo "  Trying ninja -j$jobs ..."
    if ninja -C "$BUILD_DIR" -j"$jobs"; then
        BUILD_OK=true
        break
    else
        echo "  Build failed with -j$jobs (likely OOM). Dropping parallelism..."
        # Drop filesystem caches to reclaim memory before retry
        sync
        echo 3 | sudo tee /proc/sys/vm/drop_caches &>/dev/null || true
        sleep 2
    fi
done
if [ "$BUILD_OK" = false ]; then
    echo "  BUILD FAILED even with -j1. Check memory/swap:"
    echo "    free -h"
    echo "    Increase swap in ~/.wslconfig: [wsl2] swap=8GB"
    exit 1
fi
set -e  # Re-enable strict error handling

# ----- 7. Post-build -----
echo ""
echo "[6/6] Build complete!"

LIBMPV="$BUILD_DIR/libmpv.so"
if [ -f "$LIBMPV" ]; then
    SIZE=$(du -h "$LIBMPV" | cut -f1)
    echo "  libmpv.so: $SIZE"

    # Strip for deployment
    STRIPPED="$BUILD_DIR/libmpv-stripped.so"
    "$NDK_TOOLCHAIN/bin/llvm-strip" -o "$STRIPPED" "$LIBMPV"
    STRIPPED_SIZE=$(du -h "$STRIPPED" | cut -f1)
    echo "  libmpv-stripped.so: $STRIPPED_SIZE"

    # Real deploy of the stripped libmpv (was a printed manual step).
    mkdir -p "${XMP_APP_JNILIBS:-$ENGINE_DIR/../XMP-dvrhub/app/src/main/jniLibs}/arm64-v8a"
    cp -f "$STRIPPED" "${XMP_APP_JNILIBS:-$ENGINE_DIR/../XMP-dvrhub/app/src/main/jniLibs}/arm64-v8a/libmpv.so"
    echo "  Deployed libmpv.so to app (arm64-v8a)"
fi

# Deploy libsmb2 (.so + headers) to the app — its mpv "smb://" stream handler + the native SMB browse
# link it like OpenSSL.
APP_JNILIBS="${XMP_APP_JNILIBS:-$ENGINE_DIR/../XMP-dvrhub/app/src/main/jniLibs}/arm64-v8a"
APP_INCLUDE="${XMP_APP_MAIN:-$ENGINE_DIR/../XMP-dvrhub/app/src/main}/cpp/include"
if [ -f "$LIBSMB2_PREFIX/lib/libsmb2.so" ]; then
    mkdir -p "$APP_JNILIBS" "$APP_INCLUDE/smb2"
    "$NDK_TOOLCHAIN/bin/llvm-strip" -o "$APP_JNILIBS/libsmb2.so" "$LIBSMB2_PREFIX/lib/libsmb2.so"
    cp -f "$LIBSMB2_PREFIX/include/smb2/"*.h "$APP_INCLUDE/smb2/"
    echo "  Deployed libsmb2.so + headers to app (arm64-v8a)"
fi

# Deploy every shared library this build made (libmpv, FFmpeg, libass, FreeType, FriBidi, HarfBuzz, libpng, LuaJIT,
# OpenSSL, libssh, libsmb2) - one build, never mixed with another (deploy-android-engine.sh).
bash "$ENGINE_DIR/deploy-android-engine.sh" arm64

echo ""
echo "Done!"
