#!/usr/bin/env pwsh
# XMP Engine Build Script
# Based on mpv's ci/build-win32.ps1, adapted for local development
#
# Prerequisites:
#   - VS 2022 Build Tools (with C++ desktop workload)
#   - Python 3.x with meson + ninja (pip install meson ninja)
#   - Git
#
# Usage:
#   .\build-xmp.ps1          # Full build
#   .\build-xmp.ps1 -Quick   # Rebuild only (skip subproject setup)

param(
    [switch]$Quick,
    [switch]$Clean
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest

Write-Host "`n=== XMP Engine Build ===" -ForegroundColor Cyan
Write-Host "Base: mpv v0.40.0-453-g701201b13" -ForegroundColor Gray
Write-Host ""

# ----- 1. Set up Visual Studio environment -----
$vsBase = "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools"
$vcvars = "$vsBase\VC\Auxiliary\Build\vcvars64.bat"
$cmakePath = "$vsBase\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin"

if (-not (Test-Path $vcvars)) {
    Write-Host "ERROR: VS 2022 Build Tools not found at $vsBase" -ForegroundColor Red
    Write-Host "Install from: https://visualstudio.microsoft.com/downloads/#build-tools-for-visual-studio-2022" -ForegroundColor Yellow
    exit 1
}

# Import MSVC environment variables into PowerShell
Write-Host "[1/5] Setting up Visual Studio environment..." -ForegroundColor Yellow
$envBefore = @{}
Get-ChildItem env: | ForEach-Object { $envBefore[$_.Name] = $_.Value }

cmd /c "`"$vcvars`" >nul 2>&1 && set" | ForEach-Object {
    if ($_ -match "^(.+?)=(.*)$") {
        $name = $matches[1]
        $value = $matches[2]
        if ($envBefore[$name] -ne $value) {
            Set-Item -Path "env:\$name" -Value $value
        }
    }
}

# Add cmake, meson/ninja, NASM, LLVM to PATH (front); Git unix tools at END to avoid GNU link.exe shadowing MSVC
$env:PATH = "C:\Program Files\LLVM\bin;$cmakePath;C:\Users\devri\AppData\Roaming\Python\Python314\Scripts;C:\Users\devri\AppData\Local\bin\NASM;$env:PATH;C:\Program Files\Git\usr\bin"

# CRITICAL: Use clang-cl, not MSVC cl.exe — libplacebo uses GCC __attribute__ extensions
$env:CC = "clang-cl"
$env:CXX = "clang-cl"

# Verify tools
$tools = @("clang-cl", "cl", "cmake", "meson", "ninja", "git", "python", "nasm")
foreach ($tool in $tools) {
    $found = Get-Command $tool -ErrorAction SilentlyContinue
    if ($found) {
        Write-Host "  OK: $tool -> $($found.Source)" -ForegroundColor Green
    } else {
        Write-Host "  MISSING: $tool" -ForegroundColor Red
        exit 1
    }
}

# ----- 2. Clean if requested -----
if ($Clean -and (Test-Path "build")) {
    Write-Host "`n[2/5] Cleaning build directory..." -ForegroundColor Yellow
    Remove-Item -Recurse -Force "build"
}

# ----- 3. Set up subprojects (skip if -Quick) -----
if (-not $Quick) {
    Write-Host "`n[2/5] Setting up subprojects..." -ForegroundColor Yellow

    $subprojects = "subprojects"
    if (-not (Test-Path $subprojects)) {
        New-Item -Path $subprojects -ItemType Directory | Out-Null
    }

    # Shaderc wrapper (from CI script)
    if (-not (Test-Path "$subprojects/shaderc_cmake")) {
        Write-Host "  Cloning shaderc..." -ForegroundColor Gray
        git clone https://github.com/google/shaderc --depth 1 $subprojects/shaderc_cmake
        # Fix glslang install export — the generator expression $<NOT:...> resolves incorrectly
        # in CMake when used with set(), causing install(EXPORT) to reference missing targets.
        # Just disable glslang install entirely (we only need the compiled library, not install targets).
        $glslangCmake = "$subprojects/shaderc_cmake/third_party/CMakeLists.txt"
        if (Test-Path $glslangCmake) {
            $cmakeContent = [System.IO.File]::ReadAllText($glslangCmake)
            $cmakeContent = $cmakeContent -replace 'set\(GLSLANG_ENABLE_INSTALL \$<NOT:\$\{SKIP_GLSLANG_INSTALL\}>\)', 'set(GLSLANG_ENABLE_INSTALL OFF)'
            [System.IO.File]::WriteAllText($glslangCmake, $cmakeContent)
            Write-Host "  Patched glslang: GLSLANG_ENABLE_INSTALL=OFF" -ForegroundColor Gray
        }
    }

    if (-not (Test-Path "$subprojects/shaderc")) {
        New-Item -Path "$subprojects/shaderc" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/shaderc/meson.build" -Value @"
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
    'SPIRV_SKIP_TESTS': 'ON'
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
"@

    # SPIRV-Cross wrapper
    if (-not (Test-Path "$subprojects/spirv-cross-c-shared")) {
        New-Item -Path "$subprojects/spirv-cross-c-shared" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/spirv-cross-c-shared/meson.build" -Value @"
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
"@

    # Vulkan-Loader wrapper
    if (-not (Test-Path "$subprojects/vulkan")) {
        New-Item -Path "$subprojects/vulkan" -ItemType Directory | Out-Null
    }
    Set-Content -Path "$subprojects/vulkan/meson.build" -Value @"
project('vulkan', 'cpp', version: '1.3.285')
cmake = import('cmake')
opts = cmake.subproject_options()
opts.add_cmake_defines({
    'UPDATE_DEPS': 'ON',
    'USE_GAS': 'ON',
})
opts.append_link_args(['cfgmgr32.lib', '/DEF:../subprojects/vulkan-loader/loader/vulkan-1.def'], target: 'vulkan')
vulkan_proj = cmake.subproject('vulkan-loader', options: opts)
vulkan_dep = vulkan_proj.dependency('vulkan')
meson.override_dependency('vulkan', vulkan_dep)
"@

    # Wrap files for meson subprojects
    $projects = @(
        @{
            Path = "$subprojects/ffmpeg.wrap"
            URL = "https://gitlab.freedesktop.org/gstreamer/meson-ports/ffmpeg.git"
            Revision = "meson-8.0"
            Provides = @(
                "dependency_names = libavcodec, libavdevice, libavfilter, libavformat, libavutil, libswresample, libswscale"
                "program_names = ffmpeg"
            )
        },
        @{
            Path = "$subprojects/libass.wrap"
            URL = "https://github.com/libass/libass"
            Revision = "master"
        },
        @{
            Path = "$subprojects/libplacebo.wrap"
            URL = "https://code.videolan.org/videolan/libplacebo.git"
            Revision = "master"
        },
        @{
            Path = "$subprojects/dav1d.wrap"
            URL = "https://code.videolan.org/videolan/dav1d"
            Revision = "master"
            Provides = @(
                "dav1d = dav1d_dep"
            )
        },
        @{
            Path = "$subprojects/spirv-cross.wrap"
            URL = "https://github.com/KhronosGroup/SPIRV-Cross"
            Revision = "main"
            Method = "cmake"
        },
        @{
            Path = "$subprojects/vulkan-loader.wrap"
            URL = "https://github.com/KhronosGroup/Vulkan-Loader"
            Revision = "main"
            Method = "cmake"
        }
    )

    foreach ($project in $projects) {
        if (-not (Test-Path $project.Path)) {
            Write-Host "  Creating wrap: $($project.Path)" -ForegroundColor Gray
            $content = @"
[wrap-git]
url = $($project.URL)
revision = $($project.Revision)
depth = 1
clone-recursive = true
"@
            if ($project.ContainsKey('Method')) {
                $content += "`nmethod = $($project.Method)"
            }
            if ($project.ContainsKey('Provides')) {
                $provide = "[provide]`n$($project.Provides -join "`n")"
                $content += "`n$provide"
            }
            Set-Content -Path $project.Path -Value $content
        }
    }
}

# ----- 4. Configure with meson -----
Write-Host "`n[3/5] Configuring with meson..." -ForegroundColor Yellow

$mesonArgs = @(
    'setup', 'build',
    '--wrap-mode=forcefallback',
    '-Ddefault_library=static',
    '-Dtests=false',
    # ── FFmpeg subproject ── (licence lines: desktop-engine.options [xmpe], added below)
    '-Dffmpeg:tests=disabled',
    '-Dffmpeg:sdl2=disabled',
    '-Dffmpeg:vulkan=enabled',
    '-Dffmpeg:libdav1d=enabled',
    # ── lcms2 subproject ──
    '-Dlcms2:fastfloat=true',
    '-Dlcms2:jpeg=disabled',
    '-Dlcms2:tiff=disabled',
    # ── libplacebo subproject ──
    '-Dlibplacebo:demos=false',
    '-Dlibplacebo:lcms=enabled',
    '-Dlibplacebo:shaderc=enabled',
    '-Dlibplacebo:tests=false',
    '-Dlibplacebo:vulkan=enabled',
    '-Dlibplacebo:d3d11=enabled',
    # ── xxhash subproject ──
    '-Dxxhash:inline-all=true',
    '-Dxxhash:cli=false',
    # ── GPU / Video Output ──
    '-Dd3d11=enabled',          # Primary GPU backend (D3D11)
    '-Ddirect3d=auto',          # D3D9 fallback VO (requires GPL — auto-disables under non-GPL)
    '-Dvulkan=enabled',         # Vulkan GPU context + hwdec
    '-Dgl=enabled',             # OpenGL context support
    '-Dgl-win32=auto',          # OpenGL Win32 (WGL) backend
    '-Dgl-dxinterop=auto',      # OpenGL/DirectX interop backend
    '-Degl-angle=auto',         # ANGLE EGL headers
    '-Degl-angle-lib=auto',     # ANGLE EGL library (uses system if available)
    '-Degl-angle-win32=auto',   # ANGLE Win32 backend
    # ── Audio Output ──
    '-Dwasapi=enabled',         # Primary audio (Windows WASAPI)
    '-Dopenal=auto',            # OpenAL fallback audio
    # ── HW Acceleration ──
    '-Dcuda-hwaccel=auto',      # NVIDIA CUDA
    '-Dcuda-interop=auto',      # CUDA GPU interop
    '-Dd3d-hwaccel=auto',       # D3D11VA
    '-Dd3d9-hwaccel=auto',      # DXVA2
    # ── Scripting ──
    '-Dlua=luajit',
    '-Djavascript=disabled',
    # ── Windows features ──
    '-Dwin32-smtc=enabled',
    # ── Disabled (not needed for IPTV) ──
    '-Ddrm=disabled',
    '-Dlibarchive=disabled',
    '-Drubberband=disabled',
    '-Dwayland=disabled',
    '-Dx11=disabled'
)
# The licence lines of the desktop engine, defined once (desktop-engine.options, MD/DESKTOP_ENGINE_LICENCE_SPEC.md S1).
# This MSVC path builds xmpe (GPL v3) only; the shipped in-process mpv-1.dll (LGPL v3) is build-xmp-mingw.sh's.
$mesonArgs += @(python TOOLS/licence-check.py --options xmpe)

if (-not (Test-Path "build\build.ninja")) {
    & meson @mesonArgs
} else {
    Write-Host "  Build already configured, running meson configure to apply any changes..." -ForegroundColor Gray
    # Use meson configure to update options on existing build without full reconfigure
    $configArgs = $mesonArgs | Where-Object { $_ -ne 'setup' -and $_ -ne 'build' -and $_ -ne '--wrap-mode=forcefallback' }
    & meson configure build @configArgs
}

python TOOLS/licence-check.py build xmpe
if ($LASTEXITCODE -ne 0) { throw "licence check failed" }

# ----- 4b. Post-process build.ninja (clang-cl/MSVC compatibility) -----
Write-Host "  Patching build.ninja for clang-cl compatibility..." -ForegroundColor Gray
$ninjaPath = "build\build.ninja"
$content = [System.IO.File]::ReadAllText($ninjaPath)
$content = $content -replace ' "-Wimplicit-fallthrough"', ''         # GCC-only warning flag
$content = $content -replace ' "/Ob1"', ''                           # Optimization mismatch
$content = $content -replace ' "-MT"', ''                            # Shaderc CRT mismatch
$content = $content -replace 'LINKER:', ''                           # lld-link doesn't understand LINKER: prefix
$content = $content -replace '/source-charset:utf-8', '/utf-8'      # Combined flag for clang-cl
$content = $content -replace ' "--codepage=65001"', ''               # GNU windres syntax
$content = $content -replace ' "/guard:cf"', ''                      # Partial CFG = crash at runtime
$content = $content -replace ' "/guard:ehcont"', ''                  # Partial CFG = crash at runtime
# Neutralize meson auto-regen (it would undo all patches above)
$content = $content -replace '(?m)^(\s+command\s*=\s*).+--internal.\s*regenerate.+$', '$1cmd /c echo regen-neutralized'
[System.IO.File]::WriteAllText($ninjaPath, $content)

# Shaderc version file (cmake module doesn't generate it)
$shaderVerPath = "build\subprojects\shaderc_cmake\build-version.inc"
if (-not (Test-Path $shaderVerPath)) {
    New-Item -Path (Split-Path $shaderVerPath) -ItemType Directory -Force | Out-Null
    Set-Content $shaderVerPath '"v2026.1"'
}
Write-Host "  Patches applied." -ForegroundColor Gray

# ----- 5. Build -----
Write-Host "`n[4/5] Building..." -ForegroundColor Yellow
ninja -C build xmpe.exe

# ----- 6. Post-build -----
Write-Host "`n[5/5] Build complete!" -ForegroundColor Green

if (Test-Path "build/xmpe.exe") {
    $size = (Get-Item "build/xmpe.exe").Length / 1MB
    Write-Host "  xmpe.exe: $([math]::Round($size, 1)) MB" -ForegroundColor Cyan
}
if (Test-Path "build/libmpv.a") {
    $size = (Get-Item "build/libmpv.a").Length / 1MB
    Write-Host "  libmpv.a: $([math]::Round($size, 1)) MB" -ForegroundColor Cyan
}

# Copy vulkan DLL if present
if (Test-Path "build/subprojects/vulkan-loader/vulkan.dll") {
    Copy-Item "build/subprojects/vulkan-loader/vulkan.dll" "build/vulkan-1.dll" -Force
    Write-Host "  vulkan-1.dll copied" -ForegroundColor Cyan
}

Write-Host "`nTest with: .\build\xmpe.exe --no-config --msg-level=all=v <url>" -ForegroundColor Gray
Write-Host ""
