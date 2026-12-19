#!/usr/bin/env bash
# ffmpeg/build.sh — Media3 FFmpeg AUDIO decoder for TVium Android.
#
# Public copy of the build script used for the TVium Android app (tools/ffmpeg/build.sh in the
# app's private repository). The recipe is unchanged (same cache key as the shipped build);
# the versions the app's gradle/libs.versions.toml supplies are written in below, and the
# cache defaults to $HOME/ffmpeg-build.
#
# Builds, outside the repo and off the boot disk:
#   * FFmpeg (LGPL-2.1+ only: no --enable-gpl, no --enable-nonfree) as SHARED
#     objects libavutil.so / libswresample.so / libavcodec.so with the audio
#     decoders ac3, eac3, dca, truehd, mlp, mp3 — nothing else (no video, no
#     demuxers, no network);
#   * Media3's JNI bridge libffmpegJNI.so (ffmpeg_jni.cc, Apache-2.0), linked
#     dynamically against them (jni/CMakeLists.txt);
#   * for ABIs arm64-v8a, armeabi-v7a, x86_64; NDK and minSdk from
#     the values below; every .so linked with max-page-size=16384;
#   * with FFmpeg's upstream commits 2f2d6f21eb19 and 6fa44faf5d61 (patches/, 07.12.2026):
#     libavutil/aarch64/crc.S and libavcodec/aarch64/ac3dsp_* carry a GPL-2+ header in
#     8.1.3 and were relicensed to LGPL-2.1+ by their authors (comments only);
#   * licence gate: ../libvlc/gplscan.py --objects checks the source and headers of every
#     object (GPLSCAN-<abi>.txt).
# and copies Media3's decoder_ffmpeg Java sources (minus the video renderer)
# next to them. :core:ffmpeg compiles those sources and packages the .so files.
#
# Usage:
#   build.sh android        build (or reuse) the Android libraries + Java sources
#   build.sh host           build (or reuse) a macOS ffmpeg CLI from the same source
#                           (encoders for the test clips; never shipped)
#   build.sh clips <dir>    write the androidTest clips (needs `host`)
#   build.sh print-dir      print the output dir (java/, jniLibs/, BUILD-INFO.txt)
#   build.sh info           print the source offer: URLs, checksums, configure line
#
# Idempotent: a finished build is marked by .complete-<what> in the version-key
# directory and reused; a changed recipe (versions, decoders, ABIs, flags,
# CMakeLists) gives a new key. Cache root: $WEBIPTV_FFMPEG_CACHE or
# $HOME/ffmpeg-build.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"

# ---- pinned inputs --------------------------------------------------------
FFMPEG_VERSION="8.1.3"   # same FFmpeg as iOS (AetherEngine / FFmpegBuild 3.11.1: n8.1.3)
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"
FFMPEG_SHA256="7138d28c96d9d3e3af4ee3d8cad72741f8ffb40da90c1112235dea3ecd3178a3"

MEDIA3_VERSION="1.11.1"   # the app's gradle/libs.versions.toml `media3`
MEDIA3_PINNED="1.11.1"
MEDIA3_RAW="https://raw.githubusercontent.com/androidx/media/${MEDIA3_VERSION}"
# path-in-androidx/media  sha256   (re-pin when gradle/libs.versions.toml moves media3)
MEDIA3_FILES="
LICENSE cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30
libraries/decoder_ffmpeg/src/main/jni/ffmpeg_jni.cc 68e6919f91cf810a86ee44ca8d045e60df2e45b31a75ed2985b8100043e4ad4b
libraries/decoder_ffmpeg/proguard-rules.txt 49b9ae90e4409e8cf12ee555ef308c92cb56516bb767e13b34cd051e3c9cd982
libraries/decoder_ffmpeg/src/main/java/androidx/media3/decoder/ffmpeg/FfmpegAudioRenderer.java 230bcaef26ddd233f7f2ac0cdd7a5896d98e7d8dd8d4c9b2ea1942c483b05c48
libraries/decoder_ffmpeg/src/main/java/androidx/media3/decoder/ffmpeg/FfmpegAudioDecoder.java 64b5ff45fd9f60b6775d542bda141698e5d32cacdd04ddd96141e86f2c0a51f8
libraries/decoder_ffmpeg/src/main/java/androidx/media3/decoder/ffmpeg/FfmpegLibrary.java a0843232be53210aefe97d8bc0a0268ac781cc7ce72e2d47bf42cd07f8048880
libraries/decoder_ffmpeg/src/main/java/androidx/media3/decoder/ffmpeg/FfmpegDecoderException.java 9e73968d0802b2d7f8add911ec4dc5a6e621777e997eca74332e173c5463ad7a
libraries/decoder_ffmpeg/src/main/java/androidx/media3/decoder/ffmpeg/package-info.java 1d75d02151fcec7a1c0036ee4a216e885ae91e1f85e8c9ddfbd72b4def6709be
"

NDK_VERSION="28.2.13676358"   # `ndk`
MIN_API="24"   # `minSdk`
CMAKE_VERSION="3.31.6"
ABIS=(arm64-v8a armeabi-v7a x86_64)
# Media3 FfmpegLibrary.getCodecName: AC-3 → ac3, E-AC-3(+JOC) → eac3, DTS/DTS-HD/
# DTS Express → dca, TrueHD → truehd, MPEG-1/2 audio L1/L2/L3 → mp3 (the mp3
# decoder decodes every layer). mlp: Media3's supported-formats table lists it with
# truehd (shared code path). No aac/flac/opus/vorbis: MediaCodec covers them everywhere.
DECODERS=(ac3 eac3 dca truehd mlp mp3)
RECIPE_REV=3   # bump when anything below changes in a way the hash cannot see
# Upstream FFmpeg commits applied to the release tarball (git format-patch files, unchanged).
FFMPEG_PATCHES=(
  "0001-avutil-aarch64-crc-relicense-to-LGPL-2.1.patch 2f2d6f21eb194ff127344c3b0d038f5069182cfa"
  "0002-aarch64-Relicense-AC-3-NEON-code.patch 6fa44faf5d61db3d4bedbf951adcd70cb7f5d0a4"
)
GPLSCAN="$HERE/../libvlc/gplscan.py"

COMMON_CONFIGURE=(
  --target-os=android --enable-cross-compile
  --enable-shared --disable-static --enable-pic
  --disable-doc --disable-programs --disable-everything
  --disable-avdevice --disable-avformat --disable-swscale --disable-avfilter
  --disable-network --disable-autodetect --disable-symver
  --disable-v4l2-m2m --disable-vulkan --disable-debug
  --enable-avcodec --enable-avutil --enable-swresample
)
for d in "${DECODERS[@]}"; do COMMON_CONFIGURE+=("--enable-decoder=$d"); done
PAGE_LDFLAGS="-Wl,-z,max-page-size=16384"

abi_configure() { # $1 = abi → prints the ABI-specific configure options (path-neutral, one per line)
  case "$1" in
    arm64-v8a)   printf '%s\n' --arch=aarch64 --cpu=armv8-a "--extra-ldflags=$PAGE_LDFLAGS" ;;
    armeabi-v7a) printf '%s\n' --arch=arm --cpu=armv7-a "--extra-cflags=-march=armv7-a -mfloat-abi=softfp" \
                               "--extra-ldflags=$PAGE_LDFLAGS -Wl,--fix-cortex-a8" ;;
    x86_64)      printf '%s\n' --arch=x86_64 --cpu=x86-64 --disable-asm "--extra-ldflags=$PAGE_LDFLAGS" ;;
  esac
}
abi_triple() {
  case "$1" in
    arm64-v8a) echo aarch64-linux-android ;; armeabi-v7a) echo armv7a-linux-androideabi ;;
    x86_64) echo x86_64-linux-android ;;
  esac
}

# ---- locations ------------------------------------------------------------
CACHE_ROOT="${WEBIPTV_FFMPEG_CACHE:-$HOME/ffmpeg-build}"
ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
NDK="$ANDROID_HOME/ndk/$NDK_VERSION"
case "$(uname -s)" in Darwin) HOST_TAG=darwin-x86_64 ;; Linux) HOST_TAG=linux-x86_64 ;; *) HOST_TAG=unknown ;; esac
TC="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin"
CMAKE_BIN="$ANDROID_HOME/cmake/$CMAKE_VERSION/bin"

recipe_hash() {
  {
    echo "rev=$RECIPE_REV ffmpeg=$FFMPEG_VERSION $FFMPEG_SHA256 media3=$MEDIA3_VERSION ndk=$NDK_VERSION api=$MIN_API"
    echo "abis=${ABIS[*]}"; printf '%s\n' "${COMMON_CONFIGURE[@]}"
    for a in "${ABIS[@]}"; do abi_configure "$a"; done
    echo "$MEDIA3_FILES"; cat "$HERE/jni/CMakeLists.txt"
    printf '%s\n' "${FFMPEG_PATCHES[@]}"; cat "$HERE"/patches/*.patch
  } | shasum -a 256 | cut -c1-10
}
KEY="media3-${MEDIA3_VERSION}_ffmpeg-${FFMPEG_VERSION}_ndk-${NDK_VERSION}_api${MIN_API}_$(recipe_hash)"
DIR="$CACHE_ROOT/$KEY"
OUT="$DIR/out"

log() { echo "[ffmpeg] $*" >&2; }
die() { echo "[ffmpeg] ERROR: $*" >&2; exit 1; }

guard_location() {
  case "$CACHE_ROOT/" in "$REPO_ROOT"/*) die "cache must not live inside the repo: $CACHE_ROOT" ;; esac
  mkdir -p "$CACHE_ROOT"
}

# One build at a time per key (two Gradle daemons / agents may ask together).
LOCK="$DIR.lock"
lock() {
  local waited=0
  until mkdir "$LOCK" 2>/dev/null; do
    if (( waited % 60 == 0 )); then log "waiting for lock $LOCK"; fi
    sleep 2; waited=$((waited + 2))
    (( waited < 7200 )) || die "lock held for 2 h: $LOCK (remove it if no build runs)"
  done
  trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT
}

# curl with resume; every download is checked against a pinned SHA-256 afterwards.
fetch() { # url dest
  local rc=0 try
  for try in 1 2 3 4 5; do
    rc=0; curl -fsSL --retry 3 --connect-timeout 30 --max-time 1800 -C - -o "$2.part" "$1" || rc=$?
    (( rc == 0 )) && break
    log "download attempt $try failed ($rc), resuming: $1"
  done
  (( rc == 0 )) || die "download failed ($rc): $1"
  mv "$2.part" "$2"
}
verify() { # file sha256
  local got; got="$(shasum -a 256 "$1" | cut -d' ' -f1)"
  [[ "$got" == "$2" ]] || { rm -f "$1"; die "checksum mismatch for $1: got $got, want $2"; }
}

fetch_sources() {
  [[ "$MEDIA3_VERSION" == "$MEDIA3_PINNED" ]] || \
    die "libs.versions.toml has media3 $MEDIA3_VERSION but build.sh pins $MEDIA3_PINNED — re-pin MEDIA3_FILES checksums"
  [[ "$FFMPEG_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "FFMPEG_SHA256 not pinned"
  mkdir -p "$DIR/src/media3"
  local tarball="$DIR/src/ffmpeg-$FFMPEG_VERSION.tar.xz"
  if [[ ! -f "$tarball" ]]; then  # another key (older recipe) may hold the same tarball
    local other; other="$(ls "$CACHE_ROOT"/*/src/"ffmpeg-$FFMPEG_VERSION.tar.xz" 2>/dev/null | head -1 || true)"
    if [[ -n "$other" ]]; then cp "$other" "$tarball"; else log "downloading $FFMPEG_URL"; fetch "$FFMPEG_URL" "$tarball"; fi
  fi
  verify "$tarball" "$FFMPEG_SHA256"
  local path sha
  while read -r path sha; do
    [[ -n "$path" ]] || continue
    local dest="$DIR/src/media3/$path"
    mkdir -p "$(dirname "$dest")"
    [[ -f "$dest" ]] || fetch "$MEDIA3_RAW/$path" "$dest"
    verify "$dest" "$sha"
  done <<< "$MEDIA3_FILES"
  if [[ ! -f "$DIR/ffmpeg-src/.patched" ]]; then
    rm -rf "$DIR/ffmpeg-src"; mkdir -p "$DIR/ffmpeg-src"
    tar -xJf "$tarball" -C "$DIR/ffmpeg-src" --strip-components=1
    local p
    for p in "${FFMPEG_PATCHES[@]}"; do
      log "applying upstream FFmpeg ${p#* } (${p%% *})"
      patch -d "$DIR/ffmpeg-src" -p1 --forward --batch --quiet < "$HERE/patches/${p%% *}" \
        || die "patch ${p%% *} does not apply to FFmpeg $FFMPEG_VERSION"
    done
    local f
    for f in libavutil/aarch64/crc.S libavcodec/aarch64/ac3dsp_neon.S libavcodec/aarch64/ac3dsp_init_aarch64.c; do
      grep -q "GNU Lesser General Public" "$DIR/ffmpeg-src/$f" || die "$f still without the LGPL header"
    done
    find "$DIR/ffmpeg-src" -name '*.orig' -delete
    touch "$DIR/ffmpeg-src/.patched"
  fi
}

# WEBIPTV_FFMPEG_JOBS caps make/ninja (e.g. 4 while the Mac is loaded; run the script under `nice -n 19`).
jobs() { echo "${WEBIPTV_FFMPEG_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)}"; }

build_ffmpeg_abi() { # abi
  local abi="$1" triple; triple="$(abi_triple "$abi")"
  local bdir="$DIR/build/$abi" prefix="$DIR/install/$abi"
  [[ -f "$prefix/.done" ]] && { log "$abi: FFmpeg reused"; return; }
  rm -rf "$bdir" "$prefix"; mkdir -p "$bdir"
  local abi_opts=(); while IFS= read -r l; do abi_opts+=("$l"); done < <(abi_configure "$abi")
  log "$abi: configure FFmpeg $FFMPEG_VERSION"
  ( cd "$bdir" && "$DIR/ffmpeg-src/configure" \
      --prefix="$prefix" \
      --cc="$TC/${triple}${MIN_API}-clang" --cxx="$TC/${triple}${MIN_API}-clang++" \
      --nm="$TC/llvm-nm" --ar="$TC/llvm-ar" --ranlib="$TC/llvm-ranlib" --strip="$TC/llvm-strip" \
      "${COMMON_CONFIGURE[@]}" "${abi_opts[@]}" > configure.out 2>&1 ) \
    || { tail -40 "$bdir/configure.out" >&2; tail -40 "$bdir/ffbuild/config.log" >&2 || true; die "$abi: configure failed"; }
  grep -q 'License: LGPL version 2.1 or later' "$bdir/configure.out" || die "$abi: configure did not report LGPL 2.1+"
  log "$abi: make"
  ( cd "$bdir" && make -j"$(jobs)" > make.out 2>&1 && make install-libs install-headers > install.out 2>&1 ) \
    || { tail -40 "$bdir/make.out" >&2; die "$abi: make failed"; }
  # Licence gate: every object of the three shared objects, its source and its headers (compiler .d files).
  mkdir -p "$DIR/scan"
  LLVM_NM="$TC/llvm-nm" python3 -I "$GPLSCAN" --objects "$bdir" "$DIR/ffmpeg-src" "$DIR/scan/GPLSCAN-$abi.txt" >&2 \
    || die "$abi: licence gate failed (see $DIR/scan/GPLSCAN-$abi.txt)"
  touch "$prefix/.done"
}

build_jni_abi() { # abi
  local abi="$1"; local jdir="$DIR/jni-build/$abi" prefix="$DIR/install/$abi"
  rm -rf "$jdir"; mkdir -p "$jdir"
  log "$abi: JNI bridge"
  "$CMAKE_BIN/cmake" -S "$HERE/jni" -B "$jdir" -G Ninja \
      -DCMAKE_MAKE_PROGRAM="$CMAKE_BIN/ninja" \
      -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
      -DANDROID_ABI="$abi" -DANDROID_PLATFORM="android-$MIN_API" -DANDROID_STL=c++_static \
      -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON -DCMAKE_BUILD_TYPE=Release \
      -DFFMPEG_INSTALL="$prefix" \
      -DMEDIA3_JNI_SOURCE="$DIR/src/media3/libraries/decoder_ffmpeg/src/main/jni/ffmpeg_jni.cc" \
      > "$jdir/cmake.out" 2>&1 || { tail -30 "$jdir/cmake.out" >&2; die "$abi: cmake configure failed"; }
  "$CMAKE_BIN/cmake" --build "$jdir" -j "$(jobs)" > "$jdir/build.out" 2>&1 || { tail -30 "$jdir/build.out" >&2; die "$abi: JNI build failed"; }
  local dest="$DIR/stage/jniLibs/$abi"; mkdir -p "$dest"
  cp "$jdir/libffmpegJNI.so" "$dest/"
  for l in avutil swresample avcodec; do cp "$prefix/lib/lib$l.so" "$dest/"; done
  for so in "$dest"/*.so; do
    "$TC/llvm-strip" --strip-unneeded "$so"
    "$TC/llvm-readelf" -lW "$so" | awk '$1=="LOAD" && $NF!="0x4000"{bad=1} END{exit bad}' \
      || die "$so: LOAD segment not 16 KB aligned"
  done
  # DT_NEEDED must name the plain sonames we package (no .so.NN suffix).
  "$TC/llvm-readelf" -dW "$dest/libffmpegJNI.so" | grep -E 'NEEDED' >&2
  "$TC/llvm-readelf" -dW "$dest/libffmpegJNI.so" | grep -qE 'NEEDED.*\[libavcodec\.so\]' || die "$abi: unexpected DT_NEEDED"
}

public_configure_line() { # abi → the configure line as published in the source offer
  local abi="$1" triple; triple="$(abi_triple "$abi")"
  local line="./configure --cc=<ndk>/toolchains/llvm/prebuilt/<host>/bin/${triple}${MIN_API}-clang"
  line+=" --cxx=<ndk>/…/${triple}${MIN_API}-clang++ --nm=llvm-nm --ar=llvm-ar --ranlib=llvm-ranlib --strip=llvm-strip"
  local o; for o in "${COMMON_CONFIGURE[@]}"; do line+=" $o"; done
  while IFS= read -r o; do [[ "$o" == *" "* ]] && line+=" '$o'" || line+=" $o"; done < <(abi_configure "$abi")
  echo "$line"
}

write_info() {
  local f="$1"
  {
    echo "WebIPTV Android — FFmpeg audio decoder build (tools/ffmpeg/build.sh)"
    echo "key: $KEY"
    echo "FFmpeg $FFMPEG_VERSION (LGPL-2.1-or-later), shared objects libavcodec.so libavutil.so libswresample.so"
    echo "  source: $FFMPEG_URL"
    echo "  sha256: $FFMPEG_SHA256"
    echo "  patches (upstream FFmpeg commits, applied unchanged; licence headers only):"
    local p; for p in "${FFMPEG_PATCHES[@]}"; do
      echo "    ${p%% *} commit ${p#* } sha256 $(shasum -a 256 "$HERE/patches/${p%% *}" | cut -c1-64)"
    done
    echo "Media3 decoder_ffmpeg $MEDIA3_VERSION (Apache-2.0): https://github.com/androidx/media/tree/$MEDIA3_VERSION/libraries/decoder_ffmpeg"
    echo "NDK $NDK_VERSION, minSdk $MIN_API, ABIs ${ABIS[*]}, max-page-size 16384"
    echo "decoders: ${DECODERS[*]}"
    for a in "${ABIS[@]}"; do echo "configure[$a]: $(public_configure_line "$a")"; done
  } > "$f"
}

cmd_android() {
  guard_location
  if [[ -f "$DIR/.complete-android" ]]; then log "reusing $OUT"; return; fi
  mkdir -p "$DIR"; lock
  [[ -f "$DIR/.complete-android" ]] && { log "reusing $OUT"; return; }
  [[ -x "$TC/aarch64-linux-android${MIN_API}-clang" ]] || die "NDK $NDK_VERSION missing at $NDK (just android-setup)"
  [[ -x "$CMAKE_BIN/cmake" ]] || die "CMake $CMAKE_VERSION missing at $CMAKE_BIN (sdkmanager 'cmake;$CMAKE_VERSION')"
  fetch_sources
  rm -rf "$DIR/stage"; mkdir -p "$DIR/stage/java/androidx/media3/decoder/ffmpeg"
  for a in "${ABIS[@]}"; do build_ffmpeg_abi "$a"; build_jni_abi "$a"; done
  # Java: audio only — ExperimentalFfmpegVideoRenderer stays out (video is MediaCodec),
  # so DefaultRenderersFactory's reflective lookup of it finds nothing.
  cp "$DIR/src/media3/libraries/decoder_ffmpeg/src/main/java/androidx/media3/decoder/ffmpeg/"*.java \
     "$DIR/stage/java/androidx/media3/decoder/ffmpeg/"
  # The one modification: FfmpegLibrary's @MonotonicNonNull (Checker Framework, compile-only
  # annotation without runtime effect) is dropped, so the module needs no checker-qual
  # dependency. Recorded in the licence entry ("modifications").
  local lib="$DIR/stage/java/androidx/media3/decoder/ffmpeg/FfmpegLibrary.java"
  sed -i.orig -e '/^import org\.checkerframework\.checker\.nullness\.qual\.MonotonicNonNull;$/d' \
              -e 's/@MonotonicNonNull //g' "$lib" && rm -f "$lib.orig"
  ! grep -rq 'checkerframework' "$DIR/stage/java" || die "Checker Framework still referenced in the Java sources"
  cp "$DIR/src/media3/libraries/decoder_ffmpeg/proguard-rules.txt" "$DIR/stage/proguard-rules.txt"
  cp "$DIR/src/media3/LICENSE" "$DIR/stage/LICENSE-media3.txt"
  cp "$DIR/ffmpeg-src/COPYING.LGPLv2.1" "$DIR/stage/COPYING.LGPLv2.1"
  for a in "${ABIS[@]}"; do cp "$DIR/scan/GPLSCAN-$a.txt" "$DIR/stage/"; done
  write_info "$DIR/stage/BUILD-INFO.txt"
  rm -rf "$OUT"; mv "$DIR/stage" "$OUT"
  touch "$DIR/.complete-android"
  rm -rf "$DIR/build" "$DIR/jni-build" "$DIR/install"   # intermediates; out/ + src/ stay
  log "done: $OUT"
}

cmd_host() {
  guard_location
  local h="$DIR/host"
  if [[ -f "$DIR/.complete-host" ]]; then log "reusing $h/bin/ffmpeg"; return; fi
  mkdir -p "$DIR"; lock
  [[ -f "$DIR/.complete-host" ]] && return
  fetch_sources
  rm -rf "$h"; mkdir -p "$h/build"
  log "host: configure (LGPL, static, test-clip tool only — never shipped)"
  ( cd "$h/build" && "$DIR/ffmpeg-src/configure" --prefix="$h" \
      --disable-doc --disable-autodetect --disable-network --disable-ffplay \
      --enable-static --disable-shared > configure.out 2>&1 \
    && make -j"$(jobs)" > make.out 2>&1 && make install > install.out 2>&1 ) \
    || { tail -40 "$h/build/make.out" "$h/build/configure.out" >&2 2>/dev/null; die "host build failed"; }
  touch "$DIR/.complete-host"
  rm -rf "$h/build"
  log "host ffmpeg: $h/bin/ffmpeg"
}

# The androidTest clips: 1 s 440 Hz sine, stereo 48 kHz unless the encoder wants otherwise.
# TS for the broadcast codecs (what IPTV carries), Matroska for TrueHD and DTS (TS has no TrueHD in Media3).
# TS in DVB signalling (`-mpegts_flags system_b`: AC-3/E-AC-3 as stream_type 0x06 + descriptor),
# as European IPTV sends it. DTS goes into Matroska: FFmpeg's TS muxer always writes DTS as HDMV
# stream_type 0x82, which Media3's TsExtractor ignores unless FLAG_ENABLE_HDMV_DTS_AUDIO_STREAMS
# is set (a Paket-1.2 extractor decision, see core/player FfmpegRenderers KDoc).
cmd_clips() {
  local dest="${1:?usage: build.sh clips <dir>}"
  cmd_host
  local ff="$DIR/host/bin/ffmpeg"; mkdir -p "$dest"
  local src=(-hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=1" -ac 2)
  local meta=(-map_metadata -1 -fflags +bitexact -flags:a +bitexact)
  "$ff" "${src[@]}" -c:a ac3  -b:a 96k  "${meta[@]}" -f mpegts -mpegts_flags system_b "$dest/ac3.ts"
  "$ff" "${src[@]}" -c:a eac3 -b:a 96k  "${meta[@]}" -f mpegts -mpegts_flags system_b "$dest/eac3.ts"
  "$ff" "${src[@]}" -c:a dca  -strict -2 -b:a 320k "${meta[@]}" -f matroska "$dest/dts.mkv"
  "$ff" "${src[@]}" -c:a mp2  -b:a 128k "${meta[@]}" -f mpegts -mpegts_flags system_b "$dest/mp2.ts"
  "$ff" "${src[@]}" -c:a truehd -strict -2 "${meta[@]}" -f matroska "$dest/truehd.mkv"
  ls -l "$dest" >&2
}

case "${1:-}" in
  android)   cmd_android ;;
  host)      cmd_host ;;
  clips)     cmd_clips "${2:-}" ;;
  print-dir) echo "$OUT" ;;
  info)      write_info /dev/stdout ;;
  *) sed -n '2,37p' "$0"; exit 2 ;;
esac
