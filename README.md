# TVium for Android: source of the LGPL libraries (libVLC, FFmpeg)

The TVium app for Android (`com.webiptv.app`) ships two open-source native libraries
under the GNU Lesser General Public License:

| Library in the APK | Licence | Release with the complete corresponding source |
|---|---|---|
| `lib/<abi>/libvlc.so`, `lib/<abi>/libvlcjni.so` and the Java classes `org.videolan.libvlc.*` (libVLC for Android, second playback engine) | **LGPL-3.0-or-later** as a whole (see [Licences](#licences)) | [`libvlc-3.7.8-lgpl1`](../../releases/tag/libvlc-3.7.8-lgpl1) |
| `lib/<abi>/libavcodec.so`, `libavutil.so`, `libswresample.so` (FFmpeg 8.1.3, audio decoders for Media3) | **LGPL-2.1-or-later** | [`ffmpeg-8.1.3-tvium1`](../../releases/tag/ffmpeg-8.1.3-tvium1) |

This repository holds the build recipes, our patches, the licence texts and the third-party
notices; the releases hold the source archives (VLC and libvlcjni at the exact commits with
all patches applied and as upstream, every third-party source tarball that was compiled, and
the build tools' tarballs). Nothing else of the app is here: the app itself is not open source,
and nothing in this repository is needed to use it.

Questions, or a copy of the source on a physical medium: **support@tvium.app**
(see [Written offer](#written-offer)).

This is a technical compliance record, not legal advice.

---

## 1. libVLC 3.7.8-lgpl1

### What it is

The same libVLC that VideoLAN publishes as `org.videolan.android:libvlc-all:3.7.8`
(vlc-android tag `libvlc-3.7.8`), rebuilt from source **without any GPL-only part**:

- **Sources** (both from `code.videolan.org`, pinned by commit):
  - libvlcjni `0c32e70aff29b01a67f5c734f9f7fd72070bbe7b` (branch `libvlcjni-3.x`, the commit
    libvlc-all 3.7.8 pins)
  - VLC `84177b2273abc5c4300234e6e18b55a4d2dd5a03` (branch `3.0.x`, LibVLC 3.0.25; the
    `VLC_TESTED_HASH` of that libvlcjni) plus libvlcjni's 20 VLC patches
    (`libvlc/patches/*.patch` in libvlcjni, copied to [`libvlc/patches-upstream/`](libvlc/patches-upstream))
- **Licence mode** `--license l` of libvlcjni's `buildsystem/compile-libvlc.sh`
  (VLC contrib bootstrap `--disable-gpl`: "Lesser GPL version 3, with advertisement clauses").
- **Our patches** ([`libvlc/patches/`](libvlc/patches), LGPL like the files they change):

  | Patch | What it does |
  |---|---|
  | `libvlcjni/0001-libvlc-drop-gpl-renderer-discoverer.patch` | removes `RendererDiscoverer.java` (GPL-2+) and its JNI glue (casting; the app never uses it) |
  | `libvlcjni/0002-buildsystem-lgpl-only-recipe.patch` | the recipe: no Lua, zvbi, x264/x26410b, postproc, libdvdcss/dvdread/dvdnav, gettext; GPL modules off the static module list; 32-bit ARM with the same NDK at API 24 |
  | `vlc/0001-deinterlace-yadif-lgpl.patch` | VLC's `yadif.h`/`yadif_template.h` (an old GPL copy of FFmpeg's yadif) replaced by the C line filter of FFmpeg 8.1.3 `libavfilter/vf_yadif.c` (LGPL-2.1+); output bit-identical |
  | `vlc/0002-contrib-android-nasm-on-apple-silicon.patch` | build plumbing: nasm instead of the NDK's x86_64-only yasm on Apple-silicon hosts (x86 targets only) |
  | `host/0001-contrib-vpx-nasm-on-apple-silicon.patch` | build plumbing for libvpx on x86 targets on Apple-silicon hosts; changes no shipped code |

- **ABIs** `arm64-v8a`, `x86_64`, `armeabi-v7a`; **NDK** `28.2.13676358`; API 21 (64-bit) /
  24 (armeabi-v7a); release build; `c++_shared`; every `.so` linked with
  `-z max-page-size=16384` (except the NDK's own 32-bit `libc++_shared.so`).
- **Build host:** macOS 27.2.1 on Apple silicon, natively (no Docker; VideoLAN's own CI builds
  the same recipe in its `vlc-debian-android` Docker image, which should work too but was not
  used for this build), git 2.53, Python 3.14, Xcode command line tools. The build tools VLC
  needs (autoconf, automake, libtool, m4, bison, cmake, meson, ninja, nasm, pkg-config, protoc,
  help2man) are built by VLC's `extras/tools` from the tarballs in the release
  (`vlc-extras-tools-build-tools.tar`). They are build tools only; nothing of them is in the app.

Build key (the cache directory name, a hash over the recipe and the patches):
`libvlc-3.7.8-lgpl1_jni-0c32e70a_vlc-84177b22_ndk-28.2.13676358_9f00487f95`.
[`libvlc/build-record/BUILD-INFO.txt`](libvlc/build-record/BUILD-INFO.txt) is the build's own
record: patches with SHA-256, the VLC `configure` line per ABI, the contribs built per ABI, and
every contrib tarball with SHA-256 and origin URL.

### The files the app ships

These are the libraries in the APK built from this key (unchanged by APK signing; identical in
every app version built from this key, checked against the dev release build of 19.12.2026):

| ABI | `libvlc.so` (SHA-256) | `libvlcjni.so` (SHA-256) |
|---|---|---|
| arm64-v8a | `bb4f852cce52ccfaff89571e63d6f4c5859b03a97a9c7783599ae5e03c6ede48` | `cac191ce9581dd5e4cca02eb0a1b41f572153e0f222e36ed345a908b0a3d1421` |
| x86_64 | `080d49ab694a09b3af686a66214ca4448aba72f5088768d5018fd90fc2273599` | `b9a190569adeed6ecfb4ed177ac45554276b90d6cf35f4f5d3c4f3e4ec0b7102` |
| armeabi-v7a | `042175bed00eec34a6fdf5b67babebce0ae5af4cf63a44b94ab51c8b8ae4ab22` | `4b58cfc971a89aff96bdf7d61f551016a5cdce9ea84de5710f7707bbf88b9204` |

`libc++_shared.so` next to them is the NDK's, unmodified (LLVM, Apache-2.0 WITH LLVM-exception).
The Java classes `org.videolan.libvlc.*` (libvlcjni's `libvlc/src`, LGPL-2.1+) are compiled into
the app's `classes*.dex`; the app's R8 configuration keeps all of them with their names and
members (`-keep class org.videolan.libvlc.** { *; }`), so they stay identifiable and replaceable.

### Release assets (`libvlc-3.7.8-lgpl1`)

| Asset | Content |
|---|---|
| `vlc-84177b22-tvium-lgpl1.tar.xz` | VLC at `84177b22` with libvlcjni's 20 patches and our 3 VLC patches applied (`git archive` of commit `04a936cf549a2d9b078790ddaf76e1a1a23850a0`) — the tree that was compiled |
| `vlc-84177b22-upstream.tar.xz` | VLC at `84177b22`, unpatched |
| `libvlcjni-0c32e70a-tvium-lgpl1.tar.xz` | libvlcjni at `0c32e70a` with our 2 patches applied (`git archive` of commit `b49cd6e8571df1561c993778386d802b06c2c9a3`) — includes the Java sources compiled into the app and the patched `compile-libvlc.sh` |
| `libvlcjni-0c32e70a-upstream.tar.xz` | libvlcjni at `0c32e70a`, unpatched |
| 58 contrib tarballs (`dav1d-1.5.4.tar.xz` … `zlib-1.3.2.tar.xz`) + `fluidlite-….githash` | every third-party source VLC's contrib system compiled for this build, byte-identical to the upstream releases (57 of them match the SHA-512 in VLC's `contrib/src/*/SHA512SUMS`; FluidLite is a git snapshot VLC's contrib system makes itself). VLC applies its own contrib patches from `contrib/src/<name>/` in the VLC tree above |
| `ndk-28.2.13676358-cpufeatures.tar.xz` | `cpu-features.c`/`.h` (with their `NOTICE`, `README.md`) from the Android NDK 28.2.13676358 (`sources/android/cpufeatures`), which VLC's libvpx recipe copies into the libvpx tree (`contrib/src/vpx/rules.mak`); byte-identical to the copy that was compiled |
| `vlc-extras-tools-build-tools.tar` | the build tools' tarballs (see above) |
| `SHA256SUMS` | SHA-256 of every asset (also in [`libvlc/release-SHA256SUMS.txt`](libvlc/release-SHA256SUMS.txt)) |

The commit ids of the patched trees are reproducible: `build.sh` applies the patches with
`git am --committer-date-is-author-date` and a fixed committer, so anyone who runs it gets the
same two commits.

### How to rebuild

Requirements: macOS (Apple silicon or Intel) or Linux x86_64, Android NDK `28.2.13676358`
(`sdkmanager "ndk;28.2.13676358"`), git, python3, curl, GNU make 4 (the NDK's is used),
about 15 GB of disk and 1–3 hours.

```sh
git clone https://github.com/GiuseppeGiglio3k/tvium-libvlc-source
cd tvium-libvlc-source
export ANDROID_HOME=/path/to/android-sdk         # with ndk/28.2.13676358
export WEBIPTV_LIBVLC_CACHE=$HOME/libvlc-build   # outside this checkout
./libvlc/build.sh print-dir   # must end in …_9f00487f95/out (same recipe, same key)
./libvlc/build.sh android     # fetch, patch, build all ABIs, run the licence gate
./libvlc/build.sh info        # the source record (as libvlc/build-record/BUILD-INFO.txt)
```

`build.sh` fetches libvlcjni and VLC from `code.videolan.org` by commit hash and the contrib
tarballs from their upstream sites. To build from the release assets instead (offline): put
all contrib tarballs into `$WEBIPTV_LIBVLC_CACHE/<key>/src/tarballs/` before running it, or by
hand: unpack `libvlcjni-0c32e70a-tvium-lgpl1.tar.xz`, unpack `vlc-84177b22-tvium-lgpl1.tar.xz`
as its subdirectory `vlc`, and run

```sh
cd libvlcjni-0c32e70a-tvium-lgpl1
ANDROID_NDK=… ANDROID_SDK=… VLC_TARBALLS=/dir/with/the/contrib/tarballs \
  sh buildsystem/compile-libvlc.sh -a arm64-v8a --release --license l
```

The result lands in `libvlc/jni/libs/<abi>/`. `libvlc/gplscan.py` is the licence gate the build
runs after every ABI (its reports: [`libvlc/build-record/GPLSCAN-<abi>.txt`](libvlc/build-record)).

**Bit-for-bit:** the build is deterministic in its inputs, but a rebuild elsewhere is not
expected to be byte-identical, for two known reasons:

1. `libvlc.so` embeds VLC's `configure` command line (VLC's build information), and that
   line contains the absolute build directory. Ours was a directory on
   the build Mac; a rebuild in another directory differs in those strings.
2. arm64-v8a and x86_64 were compiled in the same source tree earlier in the day, under two
   earlier revisions of `0002-buildsystem-lgpl-only-recipe.patch` (cache keys `…_c12e658a11` and
   `…_3885a88d0f`; their names appear in the embedded configure line). The differences to the
   published patch are only these, neither of which reaches a 64-bit build:

   ```diff
   -    # TVium: minSdk 24, so 32-bit uses the same NDK (27-29) and API 21 as 64-bit.
   +    # TVium: minSdk 24, so 32-bit uses the same NDK (27-29) as 64-bit, with
   +    # API 24: below it, 32-bit bionic hides fseeko/ftello under
   +    # _FILE_OFFSET_BITS=64 and contribs such as FLAC no longer build.
   ...
   -    ANDROID_API=21                (in the 32-bit branch only)
   +    ANDROID_API=24
   ...
   +    i420_rgb_mmx                  (module blacklist; the module exists on 32/64-bit x86 only,
                                       and was already in the revision x86_64 was built with)
   ```

   The VLC tree, the contribs and every other line of the recipe were the same.

We have not verified a byte-identical rebuild on a second machine; the source above is
nevertheless exactly what was compiled.

### Replacing libVLC in the app

`libvlc.so` is a separate shared library: `libvlcjni.so` links it dynamically (ELF `NEEDED
libvlc.so`, `SONAME libvlc.so`), and libvlcjni's `LibVLC.java` loads `c++_shared`, `vlc` and
`vlcjni` with `System.loadLibrary` at run time. To run the app with a modified libVLC:

1. Change the source (this repository's patches or your own) and build `libvlc.so` (and, if
   you change the JNI layer, `libvlcjni.so`) for your device's ABI as above. It must keep the
   libVLC 3.x C API that libvlcjni uses (and libvlcjni must keep the JNI contract with
   `org.videolan.libvlc.*`, whose names the app keeps).
2. Get the installed APKs: `adb shell pm path com.webiptv.app`, then `adb pull` each of them
   (Google Play installs a base APK plus a split such as `split_config.arm64_v8a.apk` that
   holds `lib/<abi>/`).
3. Replace `lib/<abi>/libvlc.so` (and `libvlcjni.so`) in that APK, e.g. with `zip`. The app
   stores native libraries uncompressed and 16 KB-aligned: add them with `zip -0`, then align
   with `zipalign -P 16 -f 4 in.apk out.apk` (build-tools 35+).
4. Sign every APK of the set with one key of your own: `apksigner sign --ks my.jks out.apk`.
5. Uninstall the original (`adb uninstall com.webiptv.app`; Android refuses an update signed
   with a different key, and the app's local data goes with it), then
   `adb install-multiple base.apk split_config.<abi>.apk …`.
6. To change the Java part of libvlcjni (`org.videolan.libvlc.*` in `classes*.dex`), replace
   those classes in the dex files with a dex tool (e.g. smali/baksmali), then repeat steps 3–5.

A re-signed copy can install and run on your own device and the second playback engine uses
your libVLC. Services that check the app's original signature can stop working in it: that is
how Android and those services identify an app, not a restriction on modifying the library.
The Android build of TVium is not a "User Product" in the sense of GPLv3 § 6 (it is not sold
with a device), so no further "Installation Information" applies; the steps above are given
anyway.

## 2. FFmpeg 8.1.3 (audio decoders)

`libavcodec.so`, `libavutil.so`, `libswresample.so`: **unmodified** FFmpeg 8.1.3
(`ffmpeg-8.1.3.tar.xz`, SHA-256 `7138d28c96d9d3e3af4ee3d8cad72741f8ffb40da90c1112235dea3ecd3178a3`,
as on ffmpeg.org), configured LGPL-only (no `--enable-gpl`, no `--enable-nonfree`) with only the
decoders ac3, eac3, dca, truehd, mlp, mp3, built as shared libraries for arm64-v8a,
armeabi-v7a and x86_64 with NDK 28.2.13676358, API 24. Media3's JNI bridge
`libffmpegJNI.so` (Apache-2.0, `ffmpeg_jni.cc` of androidx/media 1.11.1) links them dynamically.

- Notices: [`ffmpeg/THIRD-PARTY-NOTICES.txt`](ffmpeg/THIRD-PARTY-NOTICES.txt) (FFmpeg's `LICENSE.md`, the IJG
  credit, and the MIT/BSD/IJG headers of the compiled files; the same text the app shows).
- Recipe: [`ffmpeg/build.sh`](ffmpeg/build.sh), [`ffmpeg/jni/CMakeLists.txt`](ffmpeg/jni/CMakeLists.txt)
  (same recipe as the app's, versions written in; `build.sh print-dir` ends in
  `media3-1.11.1_ffmpeg-8.1.3_ndk-28.2.13676358_api24_1ca1860724/out`), and the build's record
  with the exact `configure` line per ABI: [`ffmpeg/build-record/BUILD-INFO.txt`](ffmpeg/build-record/BUILD-INFO.txt).
- Release [`ffmpeg-8.1.3-tvium1`](../../releases/tag/ffmpeg-8.1.3-tvium1): `ffmpeg-8.1.3.tar.xz`,
  `media3-decoder_ffmpeg-1.11.1-tvium1.tar.xz` (Media3's decoder_ffmpeg files as downloaded,
  and as built: `FfmpegLibrary.java` without one Checker Framework annotation), `SHA256SUMS`.

| ABI | `libavcodec.so` | `libavutil.so` | `libswresample.so` |
|---|---|---|---|
| arm64-v8a | `b0ead42fd12b3fb8d1a66b80220d24682e2c6fa2bdc8eb33fb6ca10fdeac44ba` | `c7c57e7697f2c9c46dcb619fa414119f3938f361101c89c9e40de5adc01f3ce4` | `2570c56edae457480d9626fbca33dd4ed03b94160043a52483c65931f81cf4bd` |
| x86_64 | `fe092feb2824db74119e1bc92bd5a28dc516c181f2847b787594a90deeee3d8f` | `7c93d1cbe9e2f6d540c1b5dd5498542e564eea88d8a958a00571c6ce0ccdbc99` | `4cf99f3b37e1518c360b49c8e63ef19c56719b054afa0d3d2feddbe90e3f90b3` |
| armeabi-v7a | `b5166f88bdcd124db7423d5b6783ccd320f1d513480c61e09d2cfd62f85c2eb9` | `32576e45c42ea975042561a2fdd48974c9e977ac75c7d4a8523829af2f86a1b9` | `9bfea91738fd4da1528b94ff56fd6b15b1636ea2c57551d233add60c86e645ee` |

Replacing them works as for libVLC above (they are loaded by `libffmpegJNI.so` through
`NEEDED` entries; keep the sonames and the FFmpeg 8.1 ABI).

## Licences

- **libvlc.so as a whole: LGPL-3.0-or-later.** VLC (core and the modules built) and libvlcjni
  are LGPL-2.1-or-later; GnuTLS, FFmpeg and most contribs are LGPL-2.1+ or permissive; Nettle
  and GMP (needed by GnuTLS for HTTPS) are "LGPLv3+ or GPLv2+" and are used under LGPLv3+, which
  makes the combination LGPL-3.0-or-later. FreeType is used under the FreeType License (FTL)
  ("Portions of this software are copyright © 2026 The FreeType Project (www.freetype.org).
  All rights reserved.").
- **FFmpeg: LGPL-2.1-or-later.**
- Texts: [`LICENSES/LGPL-3.0.txt`](LICENSES/LGPL-3.0.txt), [`LICENSES/GPL-3.0.txt`](LICENSES/GPL-3.0.txt)
  (the LGPL 3.0 is a set of additional permissions on top of it), [`LICENSES/LGPL-2.1.txt`](LICENSES/LGPL-2.1.txt),
  [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt) (Media3, libc++).
- Every library linked into `libvlc.so`, its version, licence and its own licence and notice
  files: [`libvlc/THIRD-PARTY-NOTICES.txt`](libvlc/THIRD-PARTY-NOTICES.txt) (the same text the
  app shows under Settings › About › Open-source licenses), including the header notices of files
  that a library bundles under their own terms (found by mapping every compiled object of the
  build to its source file).
- Our patches, scripts and this README: LGPL-2.1-or-later (patches to VLC/libvlcjni follow the
  licence of the file they change).

## Written offer

The release assets above are the complete corresponding source, offered from the same place
and at the same time as the app version that carries these libraries. In addition, for at
least three years after the last distribution of an app version that contains them, TVium
will give anyone a complete machine-readable copy of that corresponding source on request to
**support@tvium.app**, for no more than the cost of physically performing the transfer.
