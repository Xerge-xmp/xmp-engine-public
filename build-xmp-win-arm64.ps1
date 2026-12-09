#!/usr/bin/env pwsh
# XMP Engine — Windows ARM64: runs build-xmp-win-arm64.sh in MSYS2 MinGW64 (the build-xmp-mingw.ps1 launcher, for ARM64).
#   .\build-xmp-win-arm64.ps1          # build (reuses build-win-arm64 when configured)
#   .\build-xmp-win-arm64.ps1 -Clean   # clean + full build
param([switch]$Clean)
$ErrorActionPreference = "Stop"
$msys2 = "C:\msys64"
if (-not (Test-Path "$msys2\usr\bin\bash.exe")) { Write-Host "ERROR: MSYS2 not found at $msys2" -ForegroundColor Red; exit 1 }
$srcDir = $PSScriptRoot -replace '\\', '/' -replace '^([A-Za-z]):', '/$1'
$srcDir = $srcDir.Substring(0,1) + $srcDir.Substring(1,1).ToLower() + $srcDir.Substring(2)
$argStr = if ($Clean) { "--clean" } else { "" }
$env:MSYSTEM = "MINGW64"
$env:CHERE_INVOKING = "1"
& "$msys2\usr\bin\bash.exe" -l -c "cd '$srcDir' && bash build-xmp-win-arm64.sh $argStr"
exit $LASTEXITCODE
