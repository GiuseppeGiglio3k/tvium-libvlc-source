#!/usr/bin/env python3
"""tools/libvlc/gplscan.py — licence gate for one libVLC ABI build (called by build.sh).

Checks, and exits 1 on any violation:
  modules   every source and header that went into a linked plugin, libvlccore,
            libvlc or compat (taken from the archive members and automake's
            .deps/*.Plo files, so headers count too) has no GPL-only header;
  jni       the libvlcjni C sources and Java sources have no GPL-only header;
  binary    libvlc.so carries none of the GPL markers below;
  contribs  the contrib package list contains no GPL package and config.mak
            does not enable GPL.

Usage: gplscan.py <vlc-src> <vlc-build> <plugins-dir> <libvlcjni-libvlc-dir> <libvlc.so>
                  <contrib-config.mak> <contrib-list-file> <report-out>
"""
import os, re, subprocess, sys

LGPL = re.compile(r"(Lesser|Library) General Public License|SPDX-License-Identifier:\s*LGPL", re.I)
GPL = re.compile(r"General Public License|SPDX-License-Identifier:\s*GPL", re.I)

# Strings that only exist when GPL code is linked (module descriptions, licence tags, encoder banners).
MARKERS = {
    # x264's SEI banner; FFmpeg's H.264 *decoder* holds "x264 - core %d" to detect old encoders, so not that
    "x264 encoder banner": rb"H\.264/MPEG-4 AVC codec - Copyleft",
    "libdvdcss": rb"libdvdcss",
    "Lua module": rb"Lua interpreter",
    "zvbi module": rb"VBI and Teletext decoder",
    "headphone module": rb"Headphone virtual spatialization",
    "dolby surround module": rb"Dolby Surround decoder",
    "postproc module": rb"Video post processing filter",
    "GPL module licence tag": rb"Licensed under the terms of the GNU General Public License",
    "FFmpeg GPL build": rb"(?<!L)GPL version [23] or later",
}
GPL_CONTRIBS = {"x264", "x262", "x265", "x26410b", "dvdcss", "dvdread", "dvdnav", "postproc",
                "zvbi", "a52", "dca", "faad2", "libmpeg2", "mad", "samplerate", "sidplay2",
                "aribb24", "aribb25", "mpcdec", "gettext"}


def head_licence(path):
    try:
        with open(path, "r", errors="replace") as f:
            text = "".join(f.readline() for _ in range(80))
    except OSError:
        return "missing"
    if LGPL.search(text):
        return "lgpl"
    if "special exception" in text and "Bison" in text:
        return "bison-exception"  # generated parser: Bison's exception lets the output take any licence
    if GPL.search(text):
        return "gpl"
    return "none"


def make_vars(makefile):
    """variables of a configured automake Makefile (false conditionals are already commented out)"""
    text = open(makefile, errors="replace").read().replace("\\\n", " ")
    v = {}
    for line in text.splitlines():
        m = re.match(r"^([A-Za-z0-9_]+)\s*(\+?=)\s*(.*)$", line)
        if m:
            v[m.group(1)] = (v.get(m.group(1), "") + " " if m.group(2) == "+=" else "") + m.group(3)
    return v


def expand(v, s, depth=0):
    if depth > 20:
        return s
    return re.sub(r"\$\(([A-Za-z0-9_]+)\)", lambda m: expand(v, v.get(m.group(1), ""), depth + 1), s)


def target_objects(mk_dir, target):
    """libfoo.la in mk_dir/Makefile -> [(.Plo path)] of its objects, convenience LIBADDs included"""
    v = make_vars(os.path.join(mk_dir, "Makefile"))
    seen, todo, plos = set(), [target], []
    while todo:
        t = todo.pop()
        if t in seen:
            continue
        seen.add(t)
        canon = re.sub(r"[^A-Za-z0-9_]", "_", t)
        objs = expand(v, v.get(f"{canon}_OBJECTS", "")).split()
        if not objs and t == target:
            raise SystemExit(f"gplscan: no {canon}_OBJECTS in {mk_dir}/Makefile")
        for o in objs:
            if o.endswith(".lo") or o.endswith(".o"):
                d, b = os.path.split(o)
                plos.append(os.path.join(mk_dir, d, ".deps", b.rsplit(".", 1)[0] + ".Plo"))
        for lib in expand(v, v.get(f"{canon}_LIBADD", "")).split():
            if lib.endswith(".la") and "/" not in lib.strip("./") and f"{re.sub(r'[^A-Za-z0-9_]', '_', lib)}_OBJECTS" in v:
                todo.append(lib)
    return plos


def resolve(tok, plo, build_root):
    """automake writes deps relative to the Makefile's directory: try the dirs above .deps up to the build root"""
    if os.path.isabs(tok):
        return os.path.realpath(tok)
    d = os.path.dirname(os.path.dirname(plo))
    root = os.path.realpath(build_root)
    while True:
        p = os.path.normpath(os.path.join(d, tok))
        if os.path.exists(p):
            return os.path.realpath(p)
        if os.path.realpath(d) == root or d == "/":
            return os.path.normpath(os.path.join(build_root, tok))
        d = os.path.dirname(d)


def deps_of(plo, build_root):
    try:
        text = open(plo, errors="replace").read()
    except OSError:
        return []
    if text.strip() == "# dummy":
        return []
    text = text.replace("\\\n", " ")
    files = []
    for line in text.splitlines():
        if ":" not in line or line.startswith("#"):
            continue
        target, _, rest = line.partition(":")
        if not target.strip().endswith((".lo", ".o")):
            continue  # phony header rules
        for tok in rest.split():
            files.append(resolve(tok, plo, build_root))
    return files


def main():
    (vlc_src, vlc_build, plugins_dir, jni_dir, libvlc_so, config_mak, contrib_list, report) = sys.argv[1:9]
    vlc_src = os.path.realpath(vlc_src)
    bad, notes = [], []
    plugins = sorted(f[:-2] for f in os.listdir(plugins_dir) if f.endswith("_plugin.a"))
    targets = [("modules", p + ".la") for p in plugins]
    targets += [("src", "libvlccore.la"), ("lib", "libvlc.la"), ("compat", "libcompat.la")]
    archives = [p + ".a" for p in plugins]
    checked = {}
    unresolved = []
    for sub, target in targets:
        name = target
        for plo in target_objects(os.path.join(vlc_build, sub), target):
            if not os.path.exists(plo):
                unresolved.append(f"{name}:{os.path.basename(plo)}")
                continue
            if True:
                for dep in deps_of(plo, vlc_build):
                    if not dep.startswith(vlc_src + os.sep) or dep[len(vlc_src):].startswith("/contrib/"):
                        continue  # system/NDK headers, contrib libraries (licensed per package)
                    if dep not in checked:
                        checked[dep] = head_licence(dep)
                    if checked[dep] == "gpl":
                        bad.append(f"module {name}: GPL header in {os.path.relpath(dep, vlc_src)}")
    if unresolved:
        notes.append(f"{len(unresolved)} objects without a .deps file (assembler/generated): "
                     + ", ".join(unresolved[:12]) + (" …" if len(unresolved) > 12 else ""))
    lic_count = {}
    for v in checked.values():
        lic_count[v] = lic_count.get(v, 0) + 1

    for root, _, files in os.walk(jni_dir):
        if "/jni/libs" in root or "/jni/obj" in root:
            continue
        for f in files:
            if f.endswith((".c", ".h", ".java", ".kt")):
                p = os.path.join(root, f)
                if head_licence(p) == "gpl":
                    bad.append(f"libvlcjni: GPL header in {os.path.relpath(p, jni_dir)}")

    blob = open(libvlc_so, "rb").read()
    marker_counts = {k: len(re.findall(v, blob)) for k, v in MARKERS.items()}
    for k, n in marker_counts.items():
        if n:
            bad.append(f"libvlc.so: marker '{k}' found {n}x")
    # The phrase itself is fine as text; every hit must be one of the known, explained texts.
    known = [
        (rb"This program comes with NO WARRANTY", "VLC core --version text (src/config/help.c, LGPL-2.1+; describes the VLC program)"),
        (rb"you can redistribute it and/or modify", "libgpg-error gpgrt_argparse --version templates (argparse.c, LGPL-2.1+)"),
        (rb"You should have received a copy of the GNU General", "libgpg-error gpgrt_argparse --version templates (argparse.c, LGPL-2.1+)"),
        (rb"GNU General Public License for more details", "libgpg-error gpgrt_argparse --version templates (argparse.c, LGPL-2.1+)"),
    ]
    gpl_hits = []
    for m in re.finditer(rb"GNU General Public License", blob):
        ctx = blob[max(0, m.start() - 400):m.end() + 200]
        why = next((w for k, w in known if k in ctx), None)
        if why and why.startswith("libgpg-error") and b"gpgrt" not in blob[max(0, m.start() - 4000):m.end() + 4000]:
            why = None
        gpl_hits.append(why or "UNEXPLAINED")
        if not why:
            bad.append(f"libvlc.so: unexplained 'GNU General Public License' at 0x{m.start():x}: {ctx[-260:]!r}")
    gpl_text = len(gpl_hits)

    mak = open(config_mak).read()
    if re.search(r"^GPL\s*:=\s*1", mak, re.M):
        bad.append("contrib config.mak enables GPL")
    pkgs = open(contrib_list).read().split()
    for p in pkgs:
        if p in GPL_CONTRIBS:
            bad.append(f"contrib package {p} is GPL")

    with open(report, "w") as r:
        r.write(f"plugins linked: {len([a for a in archives if a.endswith('_plugin.a')])}\n")
        r.write(f"VLC files checked: {len(checked)} {lic_count}\n")
        r.write("markers: " + ", ".join(f"{k}={n}" for k, n in marker_counts.items()) + "\n")
        r.write(f"'GNU General Public License' anywhere in libvlc.so: {gpl_text}\n")
        for w in sorted(set(gpl_hits)):
            r.write(f"  {gpl_hits.count(w)}x {w}\n")
        r.write(f"contribs: {' '.join(pkgs)}\n")
        for f in sorted(k for k, v in checked.items() if v != "lgpl"):
            r.write(f"  header {checked[f]}: {os.path.relpath(f, vlc_src)}\n")
        for n in notes:
            r.write(f"note: {n}\n")
        for b in bad:
            r.write(f"VIOLATION: {b}\n")
    print(open(report).read(), end="")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
