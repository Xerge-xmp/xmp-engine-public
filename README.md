# xmp-engine — the media engine of the XMPlayer apps (Android, Windows, Linux, Mac), its source

This is the source of the player engine (mpv, FFmpeg and the libraries they use) that the XMPlayer apps ship, exactly
as built for the release this tag names (`engine-eeccb8a0ca`: commit eeccb8a0ca of the engine's own repository). It is
[mpv](https://mpv.io) with our changes, built by the `build-xmp-android*.sh` scripts (Android) and
`build-xmp-mingw.sh`, `build-xmp-win-arm64.sh`, `build-xmp-linux.sh`, `build-xmp-mac.sh` (desktop) at the top of
this tree.

## Licences

- The **Android** build is **LGPL version 3**: mpv built with `-Dgpl=false`, FFmpeg with `gpl=disabled` and
  `version3=enabled`; the build stops if any GPL part gets in. You may replace these libraries in the app with your own
  build of this source (see below).
- Each library keeps its own licence: mpv (`LICENSE.LGPL`, `Copyright`), FFmpeg and the subprojects in
  `subprojects/` (their `COPYING` / `LICENSE` files), libssh and libsmb2 (LGPL 2.1), OpenSSL 3.3.0 (Apache 2.0,
  `third-party-releases/`).
- The **desktop** builds are defined once in `desktop-engine.options` and are the same on every desktop system:
  - **xmpe** (the player program the app starts) and FFmpeg's **ffmpeg** / **ffprobe** programs are **GPL version 3**
    (`[xmpe]`: `-Dgpl=true`, FFmpeg `gpl` and `version3`);
  - **libmpv** (`mpv-1.dll` / `libmpv.so` / `libmpv.dylib`, the library the app loads for its guide preview) is
    **LGPL version 3** (`[libmpv]`: `-Dgpl=false`, FFmpeg `gpl=disabled`, `version3=enabled`). You may replace it in the
    app with your own build of this source.
  `TOOLS/licence-check.py` stops a build whose licence parts differ from these.

## Building the Android engine

On Linux with the Android NDK r27c in `~/android-ndk/android-ndk-r27c`, meson and ninja:
`bash build-xmp-android.sh` (arm64-v8a), `build-xmp-android-armv7.sh`, `build-xmp-android-x86.sh`,
`build-xmp-android-x86_64.sh`. Each prints `LICENCE: LGPL v3 (...)` and leaves `libmpv.so` and the FFmpeg libraries
in `build-android-<abi>/`. FFmpeg's own changes are in `subprojects/packagefiles/` (see its README), already applied
in `subprojects/ffmpeg`.
