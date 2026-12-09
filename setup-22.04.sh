#!/bin/bash
set -e
echo "=== Setting up Ubuntu 22.04 build environment ==="
echo "Step 1: Updating package lists..."
DEBIAN_FRONTEND=noninteractive apt-get update -y
echo ""
echo "Step 2: Installing build tools and dev libraries..."
DEBIAN_FRONTEND=noninteractive apt-get install -y \
    gcc g++ pkg-config nasm ninja-build python3 python3-pip cmake \
    libx11-dev libxrandr-dev libxinerama-dev libxpresent-dev \
    libwayland-dev wayland-protocols libxkbcommon-dev libdrm-dev \
    libegl-dev libgl-dev libgbm-dev libvulkan-dev \
    libpulse-dev libasound2-dev libfontconfig1-dev \
    libxss-dev libxext-dev
echo ""
echo "Step 3: Installing meson via pip (need >= 1.3.0, apt has old version)..."
pip3 install meson
echo ""
echo "Step 4: Verifying tools..."
echo "  gcc: $(gcc --version | head -1)"
echo "  meson: $(meson --version)"
echo "  ninja: $(ninja --version)"
echo "  nasm: $(nasm --version)"
echo "  pkg-config: $(pkg-config --version)"
echo ""
echo "=== SETUP COMPLETE ==="
