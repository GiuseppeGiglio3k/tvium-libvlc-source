#!/usr/bin/env bash
# libvlc/build.sh — libVLC for TVium Android without GPL code.
#
# Public copy of the build script used for the TVium Android app (tools/libvlc/build.sh in the
# app's private repository). The recipe (pinned hashes, licence mode, ABIs, NDK, patches,
# RECIPE_REV) is unchanged, so the cache key below is the same as for the shipped build;
# only locations were made generic (no repository layout, cache under $HOME by default).
#
# Builds, outside the repo and off the boot disk, the same libVLC that
# org.videolan.android:libvlc-all:3.7.8 ships, minus every GPL part:
#   * libvlcjni @ LIBVLCJNI_HASH (the branch libvlc-all 3.7.8 pins) and VLC 3.0.x
#     @ VLC_HASH plus libvlcjni's 20 VLC patches (what its get-vlc.sh applies);
#   * contribs in licence mode `l` (bootstrap --disable-gpl: "Lesser GPL version 3,
#     with advertisement clauses") — GnuTLS/Nettle/GMP stay (HTTPS), under LGPLv3+;
#   * our patches (patches/, LGPL): FFmpeg's LGPL yadif instead of VLC's GPL copy
#     (yadif2x stays bit-identical), FFmpeg's upstream relicensing of its aarch64
#     crc.S / ac3dsp_* (GPL-2+ → LGPL-2.1+) in the contrib, RendererDiscoverer (GPL) removed from
#     libvlcjni, and the LGPL-only recipe for compile-libvlc.sh (no Lua, zvbi, x264,
#     postproc, DVD; GPL modules off the static module list; ARMv7 on the same NDK);
#   * for ABIs arm64-v8a, x86_64, armeabi-v7a (the app's abiFilters); NDK from
#     NDK_VERSION below; every .so linked with max-page-size=16384.
# Output (`print-dir`): jniLibs/<abi>/{libvlc,libvlcjni,libc++_shared}.so, the
# org.videolan.libvlc Java sources + res + manifest + proguard rules, licence
# texts, BUILD-INFO.txt, GPLSCAN-<abi>.txt and source-offer/.
#
# Usage:
#   build.sh android        build (or reuse) all ABIs (hours the first time)
#   build.sh fetch          fetch + patch the sources only (network, no compiling)
#   build.sh abi <abi>      build (or reuse) one ABI only (no out/ assembly)
#   build.sh verify         re-run the licence gate (gplscan.py) on a finished build
#   build.sh print-dir      print the output dir
#   build.sh info           print the source offer: repos, hashes, patches,
#                           contrib tarballs (URL + SHA-256), configure lines
#
# Idempotent: finished ABIs are marked .done-<abi>, the whole build .complete-android;
# a changed recipe (hashes, NDK, ABIs, patches, RECIPE_REV) gives a new key.
# Cache root: $WEBIPTV_LIBVLC_CACHE or $HOME/libvlc-build (about 15 GB for all ABIs).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"

# ---- pinned inputs --------------------------------------------------------
LIBVLC_AAR_VERSION="3.7.8"     # the libvlc-all release this reproduces (vlc-android tag libvlc-3.7.8, 2ddfc41b)
OUR_VERSION="${LIBVLC_AAR_VERSION}-lgpl2"   # lgpl2: FFmpeg aarch64 files under the LGPL (patches/vlc/0003)
LIBVLCJNI_URL="https://code.videolan.org/videolan/libvlcjni.git"
LIBVLCJNI_BRANCH="libvlcjni-3.x"
LIBVLCJNI_HASH="0c32e70aff29b01a67f5c734f9f7fd72070bbe7b"
VLC_URL="https://code.videolan.org/videolan/vlc.git"
VLC_BRANCH="3.0.x"
VLC_HASH="84177b2273abc5c4300234e6e18b55a4d2dd5a03"   # = VLC_TESTED_HASH in libvlcjni's get-vlc.sh
LICENSE_MODE="l"               # compile-libvlc.sh --license: l = LGPLv3 + ad clauses (a = LGPLv2.1, no TLS)
EXPECT_CONTRIB_LICENSE="Lesser GPL version 3, with advertisement clauses"

NDK_VERSION="28.2.13676358"   # the app's NDK (gradle/libs.versions.toml `ndk`)
ABIS=(arm64-v8a x86_64 armeabi-v7a)
RECIPE_REV=1   # bump when anything below changes in a way the hash cannot see

# ---- locations ------------------------------------------------------------
CACHE_ROOT="${WEBIPTV_LIBVLC_CACHE:-$HOME/libvlc-build}"
ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
NDK="$ANDROID_HOME/ndk/$NDK_VERSION"
case "$(uname -s)" in Darwin) HOST_TAG=darwin-x86_64 ;; Linux) HOST_TAG=linux-x86_64 ;; *) HOST_TAG=unknown ;; esac
TC="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin"

recipe_hash() {
  {
    echo "rev=$RECIPE_REV jni=$LIBVLCJNI_HASH vlc=$VLC_HASH ndk=$NDK_VERSION license=$LICENSE_MODE abis=${ABIS[*]}"
    cat "$HERE"/patches/vlc/*.patch "$HERE"/patches/libvlcjni/*.patch
  } | shasum -a 256 | cut -c1-10
}
KEY="libvlc-${OUR_VERSION}_jni-${LIBVLCJNI_HASH:0:8}_vlc-${VLC_HASH:0:8}_ndk-${NDK_VERSION}_$(recipe_hash)"
DIR="$CACHE_ROOT/$KEY"
OUT="$DIR/out"
JNI_SRC="$DIR/src/libvlcjni"
VLC_SRC="$JNI_SRC/vlc"
TARBALLS="$DIR/src/tarballs"

log() { echo "[libvlc] $*" >&2; }
die() { echo "[libvlc] ERROR: $*" >&2; exit 1; }

guard_location() {
  case "$CACHE_ROOT/" in "$REPO_ROOT"/*) die "cache must not live inside the repo: $CACHE_ROOT" ;; esac
  mkdir -p "$CACHE_ROOT"
}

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

jobs() { echo "${WEBIPTV_LIBVLC_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)}"; }

GIT_ID=(-c user.name="TVium Android build" -c user.email="dev@tvium.app" -c advice.detachedHead=false)
# Fixed committer data: the patched trees get the same commit ids on every machine.
export GIT_COMMITTER_NAME="TVium Android build" GIT_COMMITTER_EMAIL="dev@tvium.app"

# DNS fallback: some local resolvers (e.g. a VPN's) fail on code.videolan.org. When the
# system cannot resolve a host, pin it to what a public resolver says — for git through
# http.curloptResolve, for curl through --resolve (bin/curl below). Hosts stay verified by TLS.
public_ip() { dig +short @1.1.1.1 "$1" A 2>/dev/null | grep -E '^[0-9.]+$' | tail -1; }
host_resolves() { [[ -n "$(dscacheutil -q host -a name "$1" 2>/dev/null || getent hosts "$1" 2>/dev/null)" ]]; }
setup_dns_fallback() {
  local h ip n=0
  for h in code.videolan.org; do
    host_resolves "$h" && continue
    ip="$(public_ip "$h")"; [[ -n "$ip" ]] || continue
    log "DNS fallback: $h -> $ip"
    export "GIT_CONFIG_KEY_$n=http.curloptResolve" "GIT_CONFIG_VALUE_$n=$h:443:$ip"; n=$((n + 1))
  done
  (( n == 0 )) || export GIT_CONFIG_COUNT=$n
}

git_at() { # url branch hash dir — fetch exactly one commit (falls back to a blobless branch clone)
  local url="$1" branch="$2" hash="$3" d="$4"
  rm -rf "$d"; git init -q "$d"
  if ! git -C "$d" fetch -q --depth 1 "$url" "$hash" 2>/dev/null; then
    log "fetch by hash refused, cloning branch $branch of $url"
    git -C "$d" fetch -q --filter=blob:none "$url" "refs/heads/$branch:refs/remotes/origin/$branch"
  fi
  git "${GIT_ID[@]}" -C "$d" checkout -q "$hash"
  [[ "$(git -C "$d" rev-parse HEAD)" == "$hash" ]] || die "$url: HEAD is not $hash"
}

git_am() { # dir patches…
  local d="$1"; shift
  git "${GIT_ID[@]}" -C "$d" am -q --message-id --committer-date-is-author-date "$@" \
    || { git -C "$d" am --abort 2>/dev/null || true; die "patches do not apply in $d: $*"; }
}

fetch_sources() {
  mkdir -p "$DIR/src" "$TARBALLS"
  setup_dns_fallback
  if [[ ! -f "$DIR/src/.sources-ready" ]]; then
    log "libvlcjni @ $LIBVLCJNI_HASH"
    git_at "$LIBVLCJNI_URL" "$LIBVLCJNI_BRANCH" "$LIBVLCJNI_HASH" "$JNI_SRC"
    # get-vlc.sh must still pin the VLC commit we build
    grep -q "^VLC_TESTED_HASH=$VLC_HASH\$" "$JNI_SRC/buildsystem/get-vlc.sh" || die "get-vlc.sh no longer pins $VLC_HASH"
    git_am "$JNI_SRC" "$HERE"/patches/libvlcjni/*.patch
    log "VLC @ $VLC_HASH + libvlcjni patches + ours"
    git_at "$VLC_URL" "$VLC_BRANCH" "$VLC_HASH" "$VLC_SRC"
    git_am "$VLC_SRC" "$JNI_SRC"/libvlc/patches/*.patch
    git_am "$VLC_SRC" "$HERE"/patches/vlc/*.patch
    git_am "$VLC_SRC" "$HERE"/patches/host/*.patch   # build-host fixes, not in the key (shipped code unchanged)
    touch "$DIR/src/.sources-ready"
  fi
  # Contrib tarballs of an older key are reused (VLC's contrib checks each one against its SHA512SUMS).
  if [[ -z "$(ls -A "$TARBALLS")" ]]; then
    local other; other="$(ls -d "$CACHE_ROOT"/*/src/tarballs 2>/dev/null | grep -v "^$DIR/" | head -1 || true)"
    if [[ -n "$other" ]] && [[ -n "$(ls -A "$other")" ]]; then
      log "reusing contrib tarballs from $other"
      cp -p "$other"/* "$TARBALLS"/
      cat "$(dirname "$(dirname "$other")")/fetch-urls.tsv" >> "$DIR/fetch-urls.tsv" 2>/dev/null || true
    fi
  fi
  # Every contrib/tool download goes through this curl; the log feeds the source offer.
  mkdir -p "$DIR/bin"
  cat > "$DIR/bin/curl" <<EOF
#!/bin/sh
out=""; prev=""; url=""
for a in "\$@"; do
  if [ "\$prev" = "--output" ] || [ "\$prev" = "-o" ]; then out="\$a"; fi
  case "\$a" in http://*|https://*|ftp://*) url="\$a" ;; esac
  prev="\$a"
done
extra=""
if [ -n "\$url" ]; then
  printf '%s\t%s\n' "\$(basename "\$out")" "\$url" >> "$DIR/fetch-urls.tsv"
  host=\$(printf '%s' "\$url" | sed -E 's#^[a-z]+://([^/:]+).*#\1#')
  if [ -z "\$(dscacheutil -q host -a name "\$host" 2>/dev/null)" ]; then
    ip=\$(dig +short @1.1.1.1 "\$host" A 2>/dev/null | grep -E '^[0-9.]+\$' | tail -1)
    [ -n "\$ip" ] && extra="--resolve \$host:443:\$ip --resolve \$host:80:\$ip"
  fi
fi
exec /usr/bin/curl \$extra "\$@"
EOF
  chmod +x "$DIR/bin/curl"
  # extras/tools probes `ant --version`; Homebrew's ant hangs without a JDK. No Android contrib needs ant.
  printf '#!/bin/sh\nexit 127\n' > "$DIR/bin/ant"; chmod +x "$DIR/bin/ant"
  # libvpx's configure calls a plain `readelf` (missing on macOS): use the NDK's.
  command -v readelf >/dev/null 2>&1 || ln -sf "$TC/llvm-readelf" "$DIR/bin/readelf"
}

abi_tuple() {
  case "$1" in
    arm64-v8a) echo aarch64-linux-android ;; armeabi-v7a) echo arm-linux-androideabi ;;
    x86_64) echo x86_64-linux-android ;; *) die "unknown ABI $1" ;;
  esac
}

check_so() { # so — 16 KB LOAD alignment
  "$TC/llvm-readelf" -lW "$1" | awk '$1=="LOAD" && $NF!="0x4000"{bad=1} END{exit bad}' \
    || die "$1: LOAD segment not 16 KB aligned"
}

contrib_packages() { # tuple → the packages actually built (stamp files)
  local cdir="$VLC_SRC/contrib/contrib-android-$1"
  ( cd "$cdir" && ls -A | sed -nE 's/^\.([A-Za-z0-9_+-]+)$/\1/p' | grep -vE '^(sum-|dep-)|^(git|gitignore)$' | sort | tr '\n' ' ' )
}

scan_abi() { # abi → runs gplscan.py, writes $DIR/stage-abi/<abi>/GPLSCAN.txt
  local abi="$1" t; t="$(abi_tuple "$abi")"
  local bdir="$VLC_SRC/build-android-$t" cdir="$VLC_SRC/contrib/contrib-android-$t"
  local libs="$DIR/stage-abi/$abi"
  contrib_packages "$t" > "$libs/contribs.txt"
  # The contrib archives too (sources + headers of every linked object): FFmpeg's aarch64 crc.S/ac3dsp_*
  # carried a GPL header until upstream relicensed them (patches/vlc/0003) and the VLC-only scan missed them.
  local ninja="$VLC_SRC/extras/tools/build/bin/ninja"; [[ -x "$ninja" ]] || ninja="$(command -v ninja || true)"
  LLVM_AR="$TC/llvm-ar" LLVM_NM="$TC/llvm-nm" NINJA="$ninja" \
  python3 -I "$HERE/gplscan.py" "$VLC_SRC" "$bdir" "$bdir/install/lib/vlc/plugins" \
      "$JNI_SRC/libvlc" "$libs/libvlc.so" "$cdir/config.mak" "$libs/contribs.txt" "$libs/GPLSCAN.txt" \
      "$cdir" "$VLC_SRC/contrib/$t/lib" >&2 \
    || die "$abi: licence gate failed (see $libs/GPLSCAN.txt)"
}

build_abi() { # abi
  local abi="$1" t; t="$(abi_tuple "$abi")"
  [[ -f "$DIR/.done-$abi" ]] && { log "$abi: reused"; return; }
  mkdir -p "$DIR/logs"; local logf="$DIR/logs/$abi.log"
  local src="$JNI_SRC/libvlc/jni/libs/$abi" dest="$DIR/stage-abi/$abi"
  if [[ ! -f "$DIR/.compiled-$abi" ]]; then
  log "$abi: compile-libvlc.sh --license $LICENSE_MODE (log: $logf)"
  local host_make="$NDK/prebuilt/$HOST_TAG/bin"   # GNU make 4.x from the NDK, not macOS's 3.81
  ( cd "$JNI_SRC" && \
    mkdir -p "$DIR/tmp" && \
    env ANDROID_NDK="$NDK" ANDROID_SDK="$ANDROID_HOME" VLC_TARBALLS="$TARBALLS" TMPDIR="$DIR/tmp" \
        MAKEFLAGS="-j$(jobs)" PATH="$DIR/bin:$host_make:$PATH" \
        sh buildsystem/compile-libvlc.sh -a "$abi" --release --license "$LICENSE_MODE" ) > "$logf" 2>&1 \
    || { tail -60 "$logf" >&2; die "$abi: compile-libvlc.sh failed"; }
  grep -q "^Packages licensing\.\.\. *$EXPECT_CONTRIB_LICENSE\$" "$logf" \
    || grep -q "$EXPECT_CONTRIB_LICENSE" "$logf" || die "$abi: contrib bootstrap did not report '$EXPECT_CONTRIB_LICENSE'"
  rm -rf "$dest"; mkdir -p "$dest"
  for so in libvlc.so libvlcjni.so libc++_shared.so; do
    [[ -f "$src/$so" ]] || die "$abi: $so missing in $src"
    cp "$src/$so" "$dest/"
    # The NDK's own 32-bit libc++_shared.so is 4 KB aligned (as in libvlc-all); the 16 KB rule is for 64-bit.
    [[ "$so" == libc++_shared.so && "$abi" == armeabi-v7a ]] || check_so "$dest/$so"
  done
  touch "$DIR/.compiled-$abi"
  fi
  scan_abi "$abi"
  # The configure line, path-neutral, for the source offer.
  sed -nE 's/^  \$ (.*configure .*)$/\1/p' "$VLC_SRC/build-android-$t/config.log" | head -1 \
    | sed -E -e "s#$CACHE_ROOT/[^/ ]+#<cache>#g" -e "s#$NDK#<ndk>#g" > "$dest/configure-line.txt"
  touch "$DIR/.done-$abi"
}

write_info() { # file
  local f="$1"
  {
    echo "TVium Android — libVLC without GPL code (tools/libvlc/build.sh)"
    echo "key: $KEY"
    echo "version: $OUR_VERSION (reproduces org.videolan.android:libvlc-all:$LIBVLC_AAR_VERSION minus its GPL parts)"
    echo "licence: libvlc.so as a whole LGPL-3.0-or-later (VLC/libvlcjni LGPL-2.1-or-later; GnuTLS LGPL-2.1+;"
    echo "         Nettle and GMP under LGPL-3.0+ — the contrib mode '$LICENSE_MODE': $EXPECT_CONTRIB_LICENSE)"
    echo "libvlcjni: $LIBVLCJNI_URL @ $LIBVLCJNI_HASH (branch $LIBVLCJNI_BRANCH)"
    echo "VLC:       $VLC_URL @ $VLC_HASH (branch $VLC_BRANCH)"
    echo "NDK $NDK_VERSION, API 21 (64-bit) / 24 (armeabi-v7a), ABIs ${ABIS[*]}, max-page-size 16384, release, c++_shared"
    echo "build: (cd libvlcjni && sh buildsystem/compile-libvlc.sh -a <abi> --release --license $LICENSE_MODE)"
    echo "patches applied to VLC (libvlcjni/libvlc/patches, upstream):"
    if [[ -d "$JNI_SRC/libvlc/patches" ]]; then
      for p in "$JNI_SRC"/libvlc/patches/*.patch; do echo "  $(basename "$p") sha256 $(shasum -a 256 "$p" | cut -c1-64)"; done
    else
      echo "  (the 20 *.patch files in libvlc/patches of libvlcjni @ ${LIBVLCJNI_HASH:0:8})"
    fi
    echo "patches by TVium (tools/libvlc/patches, LGPL):"
    for p in "$HERE"/patches/vlc/*.patch "$HERE"/patches/libvlcjni/*.patch "$HERE"/patches/host/*.patch; do
      echo "  ${p#"$HERE"/patches/} sha256 $(shasum -a 256 "$p" | cut -c1-64)"
    done
    local a
    for a in "${ABIS[@]}"; do
      [[ -f "$DIR/stage-abi/$a/configure-line.txt" ]] && echo "configure[$a]: $(cat "$DIR/stage-abi/$a/configure-line.txt")"
      [[ -f "$DIR/stage-abi/$a/contribs.txt" ]] && echo "contribs[$a]: $(cat "$DIR/stage-abi/$a/contribs.txt")"
    done
    if [[ -d "$TARBALLS" ]] && ls "$TARBALLS"/* >/dev/null 2>&1; then
      echo "contrib source tarballs (file, sha256, origin):"
      local tb url
      for tb in "$TARBALLS"/*; do
        [[ -f "$tb" ]] || continue
        url="$(awk -F'\t' -v n="$(basename "$tb")" '$1==n{u=$2} END{print u}' "$DIR/fetch-urls.tsv" 2>/dev/null || true)"
        echo "  $(basename "$tb") $(shasum -a 256 "$tb" | cut -c1-64) ${url:-git checkout or VideoLAN contrib mirror (contrib/src/*/rules.mak)}"
      done
    fi
  } > "$f"
}

assemble_out() {
  local stage="$DIR/stage"; rm -rf "$stage"; mkdir -p "$stage/jniLibs" "$stage/source-offer"
  local a
  for a in "${ABIS[@]}"; do
    mkdir -p "$stage/jniLibs/$a"
    cp "$DIR/stage-abi/$a"/*.so "$stage/jniLibs/$a/"
    cp "$DIR/stage-abi/$a/GPLSCAN.txt" "$stage/GPLSCAN-$a.txt"
  done
  # Java API (org.videolan.libvlc.*), resources and manifest — as libvlcjni's libvlc module has them.
  mkdir -p "$stage/java"
  cp -R "$JNI_SRC/libvlc/src/org" "$stage/java/"
  cp -R "$JNI_SRC/libvlc/res" "$stage/res"
  cp "$JNI_SRC/libvlc/AndroidManifest.xml" "$JNI_SRC/libvlc/proguard-rules.txt" "$stage/"
  [[ ! -e "$stage/java/org/videolan/libvlc/RendererDiscoverer.java" ]] || die "RendererDiscoverer.java still shipped"
  ! grep -rlE "General Public License" "$stage/java" | xargs grep -L "Lesser General Public License" 2>/dev/null | grep -q . \
    || die "a Java source with a GPL-only header is in out/java"
  cp "$JNI_SRC/libvlc/COPYING.LIB" "$stage/COPYING.LIB-libvlcjni"
  cp "$VLC_SRC/COPYING.LIB" "$stage/COPYING.LIB-vlc"
  # Source offer: our patches, the upstream VLC patches, the patched build script, URL list.
  mkdir -p "$stage/source-offer/patches-upstream" "$stage/source-offer/patches-tvium"
  cp "$JNI_SRC"/libvlc/patches/*.patch "$stage/source-offer/patches-upstream/"
  local sub; for sub in vlc libvlcjni host; do
    mkdir -p "$stage/source-offer/patches-tvium/$sub"; cp "$HERE"/patches/$sub/*.patch "$stage/source-offer/patches-tvium/$sub/"
  done
  cp "$JNI_SRC/buildsystem/compile-libvlc.sh" "$stage/source-offer/"
  write_info "$stage/BUILD-INFO.txt"
  cp "$stage/BUILD-INFO.txt" "$stage/source-offer/"
  rm -rf "$OUT"; mv "$stage" "$OUT"
}

preflight() {
  guard_location
  [[ -x "$TC/aarch64-linux-android21-clang" ]] || die "NDK $NDK_VERSION missing at $NDK"
  local t; for t in git python3 /usr/bin/curl; do command -v "$t" >/dev/null || die "$t missing"; done
}

cmd_fetch() {
  preflight
  mkdir -p "$DIR"; lock
  fetch_sources
  log "sources ready: $DIR/src"
}

cmd_abi() {
  preflight
  mkdir -p "$DIR"; lock
  fetch_sources
  build_abi "$1"
}

cmd_android() {
  preflight
  if [[ -f "$DIR/.complete-android" ]]; then log "reusing $OUT"; return; fi
  mkdir -p "$DIR"; lock
  [[ -f "$DIR/.complete-android" ]] && { log "reusing $OUT"; return; }
  fetch_sources
  local a; for a in "${ABIS[@]}"; do build_abi "$a"; done
  assemble_out
  touch "$DIR/.complete-android"
  log "done: $OUT"
}

cmd_verify() {
  preflight
  local a; for a in "${ABIS[@]}"; do
    [[ -f "$DIR/.done-$a" ]] || { log "$a: not built"; continue; }
    scan_abi "$a"
  done
}

case "${1:-}" in
  android)   cmd_android ;;
  fetch)     cmd_fetch ;;
  abi)       cmd_abi "${2:?usage: build.sh abi <abi>}" ;;
  verify)    cmd_verify ;;
  print-dir) echo "$OUT" ;;
  info)      write_info /dev/stdout ;;
  *) sed -n '2,37p' "$0"; exit 2 ;;
esac
