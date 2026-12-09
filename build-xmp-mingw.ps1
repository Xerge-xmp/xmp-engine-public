#!/usr/bin/env pwsh
# XMP Engine Build — MSYS2/MinGW-w64 Launcher
# This is a convenience wrapper that runs build-xmp-mingw.sh inside the
# MSYS2 MinGW64 environment. Run from PowerShell or VS Code terminal.
#
# Usage:
#   .\build-xmp-mingw.ps1          # Full build
#   .\build-xmp-mingw.ps1 -Quick   # Rebuild only
#   .\build-xmp-mingw.ps1 -Clean   # Clean + full build

param(
    [switch]$Quick,
    [switch]$Clean
)

$ErrorActionPreference = "Stop"

$msys2 = "C:\msys64"
if (-not (Test-Path "$msys2\usr\bin\bash.exe")) {
    Write-Host "ERROR: MSYS2 not found at $msys2" -ForegroundColor Red
    Write-Host "Install: https://www.msys2.org/" -ForegroundColor Yellow
    Write-Host "Then: pacman -S --needed mingw-w64-x86_64-{gcc,meson,ninja,cmake,nasm,python} git" -ForegroundColor Yellow
    exit 1
}

Write-Host "=== XMP Engine Build (MinGW-w64 via MSYS2) ===" -ForegroundColor Cyan

# Convert Windows path to MSYS2 path
$srcDir = (Get-Location).Path -replace '\\', '/' -replace '^([A-Z]):', '/$1'
$srcDir = $srcDir.Substring(0,1) + $srcDir.Substring(1,1).ToLower() + $srcDir.Substring(2)

$args = @()
if ($Quick) { $args += "--quick" }
if ($Clean) { $args += "--clean" }
$argStr = $args -join " "

Write-Host "Source: $srcDir" -ForegroundColor Gray
Write-Host "Shell: MinGW64" -ForegroundColor Gray
Write-Host ""

# Run the build script in MinGW64 environment
# MSYSTEM=MINGW64 ensures /mingw64/bin is in PATH (gives us gcc, meson, etc.)
$env:MSYSTEM = "MINGW64"
$env:CHERE_INVOKING = "1"  # Don't cd to home directory
& "$msys2\usr\bin\bash.exe" -l -c "cd '$srcDir' && bash build-xmp-mingw.sh $argStr"

$exitCode = $LASTEXITCODE
if ($exitCode -eq 0) {
    Write-Host "`nBuild succeeded!" -ForegroundColor Green
} else {
    Write-Host "`nBuild failed with exit code $exitCode" -ForegroundColor Red
}
exit $exitCode
