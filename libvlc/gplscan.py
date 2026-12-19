#!/usr/bin/env python3
"""tools/libvlc/gplscan.py — licence gate for one libVLC ABI build (called by build.sh).

Checks, and exits 1 on any violation:
  modules   every source and header that went into a linked plugin, libvlccore,
            libvlc or compat (taken from the archive members and automake's
            .deps/*.Plo files, so headers count too) has no GPL-only header;
  jni       the libvlcjni C sources and Java sources have no GPL-only header;
  binary    libvlc.so carries none of the GPL markers below;
  contribs  the contrib package list contains no GPL package and config.mak
            does not enable GPL;
  contrib sources (with the two optional arguments) every object member of every
            contrib archive in <contrib-lib> is matched (by its bytes) to the object
            file in the contrib build tree, and its source and headers (from the
            compiler's .d / automake .deps / ninja deps; else the source by name)
            must not carry a GPL-only header. Added 19.12.2026, after FFmpeg's
            aarch64 crc.S / ac3dsp_* (GPL header until upstream relicensed them)
            had passed the VLC-only scan.

Usage: gplscan.py <vlc-src> <vlc-build> <plugins-dir> <libvlcjni-libvlc-dir> <libvlc.so>
                  <contrib-config.mak> <contrib-list-file> <report-out>
                  [<contrib-build-dir> <contrib-lib-dir>]
       gplscan.py --objects <build-dir> <source-dir> <report-out>
                  every object under <build-dir> (a build whose objects all go into
                  the shipped shared objects, e.g. tools/ffmpeg): sources + headers
                  inside <build-dir> or <source-dir>.
Env: LLVM_NM (symbols of the relicensed files in the report), NINJA (ninja deps).
"""
import hashlib, os, re, subprocess, sys

LGPL = re.compile(r"(Lesser|Library) General Public License|SPDX-License-Identifier:\s*LGPL", re.I)
GPL = re.compile(r"General Public License|SPDX-License-Identifier:\s*GPL", re.I)
PERMISSIVE = re.compile(r"Redistribution and use in source and binary forms|Permission is hereby granted, free of charge")
ALTERNATIVE = re.compile(r"\bALTERNATIVELY\b|\bAlternatively\b|at your (?:choice|option), (?:either|under)|dual[- ]licen[cs]ed", re.I)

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
    if GPL.search(text) and PERMISSIVE.search(text) and ALTERNATIVE.search(text):
        return "permissive-or-gpl"  # e.g. libgcrypt's jitterentropy: BSD, "ALTERNATIVELY" the GPL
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


# ---- contrib libraries (added 19.12.2026: FFmpeg's aarch64 GPL headers slipped past the VLC-only scan) ----

SRC_EXT = (".c", ".cc", ".cpp", ".cxx", ".S", ".s", ".asm", ".nasm", ".m")
# Files compiled into libvlc.so whose upstream relicensed them from GPL-2+ to LGPL-2.1+; the
# report lists their header and their symbols, so a reader sees the patched (LGPL) copy was built.
RELICENSED = {
    "libavutil/aarch64/crc.S": "FFmpeg 2f2d6f21eb19 (07.12.2026)",
    "libavcodec/aarch64/ac3dsp_neon.S": "FFmpeg 6fa44faf5d61 (07.12.2026)",
    "libavcodec/aarch64/ac3dsp_init_aarch64.c": "FFmpeg 6fa44faf5d61 (07.12.2026)",
}


def ar_members(path):
    """(name, bytes-or-None, thin-path-or-None) of every object member of a GNU/BSD (thin) archive"""
    data = open(path, "rb").read()
    thin = data.startswith(b"!<thin>\n")
    if not (thin or data.startswith(b"!<arch>\n")):
        raise SystemExit(f"gplscan: {path} is not an ar archive")
    pos, longnames, out = 8, b"", []
    while pos + 60 <= len(data):
        hdr = data[pos:pos + 60]
        name, size = hdr[:16].decode("latin-1").rstrip(), int(hdr[48:58].decode().strip() or 0)
        body = pos + 60
        special = name in ("/", "//", "/SYM64/", "__.SYMDEF", "__.SYMDEF SORTED")
        stored = size if (special or not thin) else 0
        if name == "//":
            longnames = data[body:body + size]
        elif not special:
            if name.startswith("#1/"):  # BSD: the name precedes the data
                n = int(name[3:]); fname = data[body:body + n].rstrip(b"\0").decode("latin-1")
                out.append((fname, data[body + n:body + size], None))
            else:
                if name.startswith("/") and name[1:].isdigit():
                    off = int(name[1:]); end = longnames.find(b"\n", off)
                    name = longnames[off:end].decode("latin-1")
                name = name.rstrip("/")
                if thin:
                    out.append((os.path.basename(name), None, os.path.normpath(os.path.join(os.path.dirname(path), name))))
                else:
                    out.append((name, data[body:body + size], None))
        pos = body + stored + (stored & 1)
    return out


def parse_depfile(text):
    """make-format dependency file -> {target: [deps]} (target lines only; phony header rules skipped)"""
    text = text.replace("\\\n", " ")
    rules = {}
    for line in text.splitlines():
        if line.startswith("#") or ":" not in line:
            continue
        # Windows drive letters do not occur here; split on the first ': ' or trailing ':'
        m = re.match(r"^(.*?[^\\]):(?:\s|$)(.*)$", line)
        if not m:
            continue
        tgt, rest = m.group(1).strip(), m.group(2)
        toks = [t.replace("\\ ", " ") for t in re.findall(r"(?:\\ |\S)+", rest)]
        if not toks and not tgt.endswith((".o", ".obj", ".lo")):
            continue
        rules.setdefault(tgt, []).extend(toks)
    return rules


def ninja_deps(build_dir, ninja):
    """`ninja -t deps` of one ninja build dir -> {output (relative): [deps (relative or absolute)]}"""
    if not ninja:
        return {}
    try:
        out = subprocess.run([ninja, "-C", build_dir, "-t", "deps"], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return {}
    deps, cur = {}, None
    for line in out.splitlines():
        if line and not line.startswith(" "):
            cur = line.split(":", 1)[0]
            deps[cur] = []
        elif line.strip() and cur is not None:
            deps[cur].append(line.strip())
    return deps


class ContribIndex:
    def __init__(self, contrib_build, ninja):
        self.root = os.path.realpath(contrib_build)
        self.ninja = ninja
        self.by_hash, self.by_name, self.files_by_name = {}, {}, {}
        self.ninja_cache = {}
        for d, dirs, files in os.walk(self.root):
            for f in files:
                p = os.path.join(d, f)
                self.files_by_name.setdefault(f, []).append(p)
                if f.endswith((".o", ".obj")) and not os.path.islink(p):
                    try:
                        h = hashlib.sha1(open(p, "rb").read()).hexdigest()
                    except OSError:
                        continue
                    self.by_hash.setdefault(h, []).append(p)
                    self.by_name.setdefault(f, []).append(p)

    def package_of(self, p):
        rel = os.path.relpath(p, self.root)
        return rel.split(os.sep, 1)[0]

    def deps_for(self, obj):
        """(deps, how) of one object file; deps are absolute paths"""
        pkg_root = os.path.join(self.root, self.package_of(obj))
        stem = obj[:-4] if obj.endswith(".obj") else obj[:-2]
        d = os.path.dirname(obj)
        cands = [stem + ".d", obj + ".d"]
        base_dir = os.path.dirname(d) if os.path.basename(d) == ".libs" else d
        b = os.path.basename(stem)
        cands += [os.path.join(base_dir, ".deps", b + ext) for ext in (".Plo", ".Po", ".d")]
        for c in cands:
            if os.path.isfile(c):
                rules = parse_depfile(open(c, errors="replace").read())
                toks = [t for tgt, ts in rules.items() if tgt.endswith((".o", ".obj", ".lo")) for t in ts]
                if toks:
                    return [self._resolve(t, os.path.dirname(c), pkg_root) for t in toks], "depfile"
        a = d
        while a.startswith(pkg_root):
            if os.path.isfile(os.path.join(a, ".ninja_deps")):
                if a not in self.ninja_cache:
                    self.ninja_cache[a] = ninja_deps(a, self.ninja)
                toks = self.ninja_cache[a].get(os.path.relpath(obj, a))
                if toks:
                    return [self._resolve(t, a, pkg_root) for t in toks], "ninja"
                break
            if a == pkg_root:
                break
            a = os.path.dirname(a)
        srcs = self._source_by_name(obj, pkg_root)
        return self._with_includes(srcs, pkg_root), "by-name"

    INCLUDE = re.compile(r'^\s*(?:#\s*include|%\s*include|\.include)\s*[<"]([^>"]+)[>"]', re.M)

    def _with_includes(self, srcs, pkg_root):
        """sources + every header they #include that exists in the package or the contrib prefix (no
        depfile: no compiler record of the headers, so follow the includes textually; conservative —
        a header behind a false #if is scanned too)"""
        prefix_inc = os.path.join(os.path.dirname(self.root), self.root.rsplit("contrib-android-", 1)[-1], "include")
        seen, todo = [], list(srcs)
        while todo:
            f = todo.pop()
            if f in seen:
                continue
            seen.append(f)
            try:
                text = open(f, errors="replace").read()
            except OSError:
                continue
            for inc in self.INCLUDE.findall(text):
                p = os.path.normpath(os.path.join(os.path.dirname(f), inc))
                if os.path.isfile(p):
                    todo.append(os.path.realpath(p)); continue
                p = os.path.normpath(os.path.join(prefix_inc, inc))
                if os.path.isfile(p):
                    todo.append(os.path.realpath(p)); continue
                tail = os.sep + inc.replace("/", os.sep)
                hits = [h for h in self.files_by_name.get(os.path.basename(inc), [])
                        if h.startswith(pkg_root + os.sep) and h.endswith(tail)]
                if len(hits) > 1:  # -I dirs unknown: take the copy nearest to the including file
                    near = lambda h: len(os.path.commonpath([h, f]))
                    best = max(near(h) for h in hits)
                    hits = [h for h in hits if near(h) == best]
                todo.extend(os.path.realpath(h) for h in hits)
        return seen

    def _resolve(self, tok, start, pkg_root):
        if os.path.isabs(tok):
            return os.path.realpath(tok)
        a = start
        while True:
            p = os.path.normpath(os.path.join(a, tok))
            if os.path.exists(p):
                return os.path.realpath(p)
            if len(a) <= len(self.root):  # up to the scan root (FFmpeg writes deps relative to it)
                return os.path.normpath(os.path.join(start, tok))
            a = os.path.dirname(a)

    def _source_by_name(self, obj, pkg_root):
        b = os.path.basename(obj)
        b = b[:-4] if b.endswith(".obj") else b[:-2]
        names = [b] if b.endswith(SRC_EXT) else []
        b2 = re.sub(r"^.*?_la-", "", b)  # libtool per-target prefix libfoo_la-bar.o
        names += [n + e for n in dict.fromkeys([b, b2]) for e in SRC_EXT]
        # same relative place in the source tree as in the build tree, then anywhere in the package
        d = os.path.dirname(obj)
        if os.path.basename(d) == ".libs":
            d = os.path.dirname(d)
        rel = os.path.relpath(d, pkg_root).split(os.sep)
        for i in range(len(rel) + 1):
            sub = os.path.join(pkg_root, *rel[i:]) if i < len(rel) else pkg_root
            hits = [os.path.join(sub, n) for n in names if os.path.isfile(os.path.join(sub, n))]
            if hits:
                return [os.path.realpath(h) for h in hits]
        hits = [p for n in names for p in self.files_by_name.get(n, []) if p.startswith(pkg_root + os.sep)]
        return [os.path.realpath(h) for h in hits]


# GPL-headed headers that the textual #include walk (objects without a depfile) reaches although the
# compiled object does not use them. Each is accepted only when every object that pulled it in is a
# by-name trace AND none of those objects defines or references any of the header's symbols.
EXPLAINED_HEADERS = {
    "iconv/srclib/xalloc.h": ("libiconv lib/relocatable.c includes it only #ifndef NO_XMALLOC; lib/Makefile "
                              "compiles the library with -DNO_XMALLOC", ("xmalloc", "xcalloc", "xrealloc",
                                                                         "xstrdup", "xalloc_die", "xzalloc")),
    "iconv/gnulib-local/lib/xalloc.h": ("source of srclib/xalloc.h (gnulib-local), same #ifndef NO_XMALLOC",
                                        ("xmalloc", "xcalloc", "xrealloc", "xstrdup", "xalloc_die", "xzalloc")),
}


def explained_header(rel, users, idx, llvm_nm):
    tail = rel.split(os.sep, 1)[-1]
    if tail not in EXPLAINED_HEADERS or not llvm_nm:
        return None
    why, symbols = EXPLAINED_HEADERS[tail]
    for _, objs, how in users:
        if how != "by-name":
            return None  # the compiler itself recorded the header: no excuse
        for o in objs:
            r = subprocess.run([llvm_nm, o], capture_output=True, text=True)
            names = {l.split()[-1] for l in r.stdout.splitlines() if l.strip()}
            if r.returncode != 0 or names & set(symbols):
                return None
    return why + f"; symbol check: none of {', '.join(symbols)} in " + \
        ", ".join(sorted({os.path.basename(o) for _, objs, _ in users for o in objs}))


def scan_contribs(contrib_build, contrib_lib, llvm_nm, ninja, bad, checked, out):
    """every member of every contrib archive libvlc.so may link -> its object -> its sources + headers"""
    idx = ContribIndex(contrib_build, ninja)
    contrib_root = os.path.dirname(idx.root)  # vlc/contrib: package trees + installed prefix headers
    archives = sorted(f for f in os.listdir(contrib_lib) if f.endswith(".a"))
    stats = {"archives": len(archives), "members": 0, "depfile": 0, "ninja": 0, "by-name": 0, "unmatched": 0}
    unmatched, relic, gpl_files = [], {}, {}
    per_pkg = {}
    for a in archives:
        for name, blob, thin_path in ar_members(os.path.join(contrib_lib, a)):
            if not name.endswith((".o", ".obj")):
                continue
            stats["members"] += 1
            if thin_path:
                objs = [os.path.realpath(thin_path)] if os.path.isfile(thin_path) else []
            else:
                objs = idx.by_hash.get(hashlib.sha1(blob).hexdigest(), [])
            if not objs:
                stats["unmatched"] += 1
                unmatched.append(f"{a}:{name}")
                continue
            # byte-identical objects in several places (e.g. an empty unit): trace every one of them
            deps, hows = [], []
            for o in sorted(objs):
                d1, h1 = idx.deps_for(o)
                hows.append(h1)
                deps += [x for x in d1 if x not in deps]
            how = "by-name" if "by-name" in hows else hows[0]
            obj = sorted(objs)[0]
            per_pkg.setdefault(idx.package_of(obj), set()).add(a)
            if not deps:
                stats["unmatched"] += 1
                unmatched.append(f"{a}:{name} (no source)")
                continue
            stats[how] += 1
            primary = os.path.relpath(deps[0], idx.root).split(os.sep, 1)[-1]
            for k, why in RELICENSED.items():
                if primary.endswith(k):
                    relic.setdefault(k, (deps[0], why, set(), obj))[2].add(a)
            for dep in deps:
                if not dep.startswith(contrib_root + os.sep):
                    continue  # NDK sysroot / toolchain headers
                if dep not in checked:
                    checked[dep] = head_licence(dep)
                if checked[dep] == "gpl":
                    gpl_files.setdefault(os.path.relpath(dep, contrib_root), set()).add((f"{a}:{name} ({how})", tuple(sorted(objs)), how))
    for f, users in sorted(gpl_files.items()):
        why = explained_header(f, users, idx, llvm_nm)
        if why:
            out.append(f"explained: {f}: {why}")
            continue
        names = sorted(u[0] for u in users)
        bad.append(f"contrib: GPL header in {f} (linked via {', '.join(names[:4])}{' …' if len(names) > 4 else ''})")
    out.append(f"contrib archives scanned: {stats['archives']}, object members {stats['members']}: "
               f"{stats['depfile']} via depfile, {stats['ninja']} via ninja deps, "
               f"{stats['by-name']} source by name (+ its #includes followed textually), {stats['unmatched']} unmatched")
    if unmatched:  # a member we cannot trace to its source is unverified code
        bad.append(f"contrib: {len(unmatched)} archive members without a traceable source: "
                   + ", ".join(unmatched[:20]) + (" …" if len(unmatched) > 20 else ""))
    out.append("contrib packages behind the archives: " + ", ".join(
        f"{p}[{','.join(sorted(s))}]" for p, s in sorted(per_pkg.items())))
    for k in sorted(RELICENSED):
        if k not in relic:
            out.append(f"relicensed upstream, not linked here: {k}")
            continue
        dep, why, archs, obj = relic[k]
        syms = []
        if llvm_nm:
            try:
                nm = subprocess.run([llvm_nm, "--defined-only", "-g", obj], capture_output=True, text=True, check=True).stdout
                syms = sorted(l.split()[-1] for l in nm.splitlines() if l.strip())
            except (OSError, subprocess.CalledProcessError):
                syms = ["(llvm-nm failed)"]
        out.append(f"relicensed upstream ({why}): {k} linked via {','.join(sorted(archs))}, header now "
                   f"{checked.get(dep, head_licence(dep))}, symbols: {' '.join(syms) or '-'}")
    return stats


def objects_main(build_dir, source_dir, report):
    """--objects: every object of one build dir (all of them are linked) -> sources + headers"""
    build_dir, source_dir = os.path.realpath(build_dir), os.path.realpath(source_dir)
    bad, checked, out = [], {}, []
    idx = ContribIndex(build_dir, os.environ.get("NINJA"))
    objs = sorted(p for ps in idx.by_name.values() for p in ps)
    hows, relic, gpl_files, lic_files = {}, {}, {}, set()
    for obj in objs:
        deps, how = idx.deps_for(obj)
        hows[how] = hows.get(how, 0) + 1
        if not deps:
            bad.append(f"object without a traceable source: {os.path.relpath(obj, build_dir)}")
            continue
        for k, why in RELICENSED.items():
            if deps[0].endswith(k):
                relic[k] = (deps[0], why, obj)
        for dep in deps:
            if not dep.startswith((build_dir + os.sep, source_dir + os.sep)):
                continue  # toolchain/sysroot headers
            if dep not in checked:
                checked[dep] = head_licence(dep)
            lic_files.add(dep)
            if checked[dep] == "gpl":
                gpl_files.setdefault(dep, set()).add(os.path.relpath(obj, build_dir))
    for f, users in sorted(gpl_files.items()):
        bad.append(f"GPL header in {os.path.relpath(f, source_dir) if f.startswith(source_dir + os.sep) else f} (objects {', '.join(sorted(users)[:4])})")
    counts = {}
    for v in checked.values():
        counts[v] = counts.get(v, 0) + 1
    out.append(f"objects: {len(objs)} {hows}")
    out.append(f"files checked: {len(checked)} {counts}")
    nm = os.environ.get("LLVM_NM")
    for k in sorted(RELICENSED):
        if k not in relic:
            out.append(f"relicensed upstream, not built here: {k}")
            continue
        dep, why, obj = relic[k]
        syms = []
        if nm:
            r = subprocess.run([nm, "--defined-only", "-g", obj], capture_output=True, text=True)
            syms = sorted(l.split()[-1] for l in r.stdout.splitlines() if l.strip())
        out.append(f"relicensed upstream ({why}): {k} built, header now {checked.get(dep) or head_licence(dep)}, "
                   f"symbols: {' '.join(syms) or '-'}")
    with open(report, "w") as r:
        for l in out:
            r.write(l + "\n")
        for b in bad:
            r.write(f"VIOLATION: {b}\n")
    print(open(report).read(), end="")
    return 1 if bad else 0


def main():
    if sys.argv[1:2] == ["--objects"]:
        return objects_main(sys.argv[2], sys.argv[3], sys.argv[4])
    (vlc_src, vlc_build, plugins_dir, jni_dir, libvlc_so, config_mak, contrib_list, report) = sys.argv[1:9]
    contrib_args = sys.argv[9:11]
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

    contrib_out, contrib_checked = [], {}
    if len(contrib_args) == 2:
        scan_contribs(contrib_args[0], contrib_args[1], os.environ.get("LLVM_NM"), os.environ.get("NINJA"),
                      bad, contrib_checked, contrib_out)
        cc = {}
        for v in contrib_checked.values():
            cc[v] = cc.get(v, 0) + 1
        contrib_out.insert(0, f"contrib files checked: {len(contrib_checked)} {cc}")
    else:
        contrib_out.append("contrib sources: not scanned (no contrib build dir given)")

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
        for l in contrib_out:
            r.write(l + "\n")
        for f in sorted(k for k, v in contrib_checked.items() if v in ("permissive-or-gpl", "bison-exception")):
            r.write(f"  contrib header {contrib_checked[f]}: {os.path.relpath(f, os.path.dirname(vlc_src))}\n")
        for n in notes:
            r.write(f"note: {n}\n")
        for b in bad:
            r.write(f"VIOLATION: {b}\n")
    print(open(report).read(), end="")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
