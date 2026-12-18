#!/usr/bin/env python3
"""HTCACHE1 cache-dump archive: verify / unpack / selftest.

tools/cache_dump.c streams the AnnibaleMetal caches into /dev/hakios-out.  The
device starts its buffer with the 8-byte board magic RWOUT001 (drivers/board/
audio.c out_init); after it the stream is:

    "HTCACHE1"                                   8 bytes
    { u16 path_len; u32 data_len; path; data }  little-endian, repeated
    u16 0; u32 0                                terminator

Paths are relative to /private/var/db/ and must be regular files under one of
the four Annibale cache directories.  This tool parses that stream strictly
(no traversal, no absolute paths, no duplicates, exact terminator) and writes
the files back to a directory that scripts/collect-annibale-cache.sh --from
can normalize into work/haotian-shader-cache.

    scripts/cache_archive.py verify --in FILE
    scripts/cache_archive.py unpack --in FILE --out DIR
    scripts/cache_archive.py selftest
"""
from __future__ import annotations

import argparse
import pathlib
import struct
import sys
import tempfile

DEVICE_MAGIC = b"RWOUT001"
ARCHIVE_MAGIC = b"HTCACHE1"
TOP_DIRS = ("annibale-pipeharvest", "annibale-aircache", "annibale-ir3cache", "annibale-nircache")
MAX_ENTRIES = 200000
MAX_PATH = 512
MAX_NAME = 255
MAX_TOTAL = 512 << 20
MAX_FILE = 256 << 20


class ArchiveError(ValueError):
    """Malformed or out-of-policy HTCACHE1 stream."""


def build_archive(entries, device_header=True):
    """(Re)build an archive from [(relative_path, bytes)]; used by selftest and fixtures."""
    out = bytearray(DEVICE_MAGIC if device_header else b"")
    out += ARCHIVE_MAGIC
    for rel, data in entries:
        p = rel.encode("utf-8")
        out += struct.pack("<HI", len(p), len(data))
        out += p
        out += data
    out += struct.pack("<HI", 0, 0)
    return bytes(out)


def validate_path(rel):
    if not rel or rel.startswith("/") or rel.endswith("/") or "\\" in rel or "\x00" in rel:
        raise ArchiveError("invalid cache path: %r" % rel)
    parts = rel.split("/")
    if len(parts) < 2 or any(p in ("", ".", "..") or len(p.encode("utf-8")) > MAX_NAME for p in parts):
        raise ArchiveError("invalid cache path component: %r" % rel)
    if parts[0] not in TOP_DIRS:
        raise ArchiveError("cache path outside the four Annibale dirs: %r" % rel)


def parse(data):
    """Parse bytes -> list of (relative_path, data bytes)."""
    if data.startswith(DEVICE_MAGIC):
        data = data[len(DEVICE_MAGIC):]
    if len(data) < len(ARCHIVE_MAGIC) or data[:len(ARCHIVE_MAGIC)] != ARCHIVE_MAGIC:
        raise ArchiveError("missing HTCACHE1 magic (got %r)" % data[:8])
    at = len(ARCHIVE_MAGIC)
    entries = []
    seen = set()
    total = 0
    while True:
        if at + 6 > len(data):
            raise ArchiveError("truncated entry header at offset %d (no terminator)" % at)
        plen, dlen = struct.unpack_from("<HI", data, at)
        at += 6
        if plen == 0 and dlen == 0:
            break
        if plen == 0 or plen > MAX_PATH or dlen > MAX_FILE:
            raise ArchiveError("bad entry sizes path=%d data=%d at offset %d" % (plen, dlen, at))
        if at + plen > len(data):
            raise ArchiveError("truncated path at offset %d" % at)
        raw = data[at:at + plen]
        at += plen
        try:
            rel = raw.decode("utf-8")
        except UnicodeDecodeError:
            raise ArchiveError("cache path is not UTF-8")
        validate_path(rel)
        if at + dlen > len(data):
            raise ArchiveError("truncated data for %s (%d of %d bytes)" % (rel, len(data) - at, dlen))
        payload = data[at:at + dlen]
        at += dlen
        if rel in seen:
            raise ArchiveError("duplicate cache path: %s" % rel)
        seen.add(rel)
        entries.append((rel, payload))
        total += dlen
        if len(entries) > MAX_ENTRIES:
            raise ArchiveError("more than %d entries" % MAX_ENTRIES)
        if total > MAX_TOTAL:
            raise ArchiveError("more than %d bytes of cache data" % MAX_TOTAL)
    if at != len(data):
        raise ArchiveError("trailing bytes after terminator: %d" % (len(data) - at))
    if not entries:
        raise ArchiveError("archive has no cache files")
    return entries


def summarize(entries):
    total = sum(len(d) for _, d in entries)
    counts = {n: 0 for n in TOP_DIRS}
    for rel, _ in entries:
        counts[rel.split("/", 1)[0]] += 1
    shown = ", ".join("%s=%d" % (n, counts[n]) for n in TOP_DIRS if counts[n])
    return len(entries), total, shown or "-"


def unpack(data, out_dir, force=False):
    entries = parse(data)
    out = pathlib.Path(out_dir)
    if out.exists() and (not out.is_dir() or any(out.iterdir())):
        if not force:
            raise ArchiveError("output directory exists and is not empty: %s (pass --force to replace files)" % out)
    out.mkdir(parents=True, exist_ok=True)
    root = out.resolve()
    for rel, payload in entries:
        dest = (out / rel).resolve()
        try:
            dest.relative_to(root)
        except ValueError:
            raise ArchiveError("cache path escapes output dir: %s" % rel)
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(payload)
    return entries


def cmd_verify(args):
    data = pathlib.Path(args.input).read_bytes()
    entries = parse(data)
    n, total, shown = summarize(entries)
    print("cache_archive: OK %d files, %d bytes (%s)" % (n, total, shown))
    return 0


def cmd_unpack(args):
    data = pathlib.Path(args.input).read_bytes()
    entries = unpack(data, args.out, force=args.force)
    n, total, shown = summarize(entries)
    print("cache_archive: unpacked %d files, %d bytes into %s (%s)" % (n, total, args.out, shown))
    return 0


def cmd_selftest():
    passed = 0
    failed = 0

    def check(label, cond):
        nonlocal passed, failed
        if cond:
            passed += 1
            print("  PASS %s" % label)
        else:
            failed += 1
            print("  FAIL %s" % label)

    def rejects(label, data, expect=None):
        try:
            parse(data)
        except ArchiveError as exc:
            check(label, expect is None or expect in str(exc))
        else:
            check(label + " (no error raised)", False)

    sample = [
        ("annibale-pipeharvest/SpringBoard.harvest", b"ANNHARV1" + b"\x00" * 16),
        ("annibale-aircache/0123.air", b"AIRDATA"),
        ("annibale-ir3cache/uuid-1234/mesa_shader_cache/ab/cdef", b"IR3" * 10),
        ("annibale-nircache/deadbeef", b"NIR"),
    ]
    blob = build_archive(sample)
    check("build_archive starts with RWOUT001 + HTCACHE1", blob[:16] == DEVICE_MAGIC + ARCHIVE_MAGIC)
    entries = parse(blob)
    check("parse returns all entries in order", entries == sample)
    check("parse accepts a stream without the device header", parse(build_archive(sample, device_header=False)) == sample)

    with tempfile.TemporaryDirectory(prefix="cache_archive_selftest_") as td:
        out = pathlib.Path(td) / "raw"
        unpack(blob, out)
        ok = all((out / rel).read_bytes() == data for rel, data in sample)
        check("unpack writes every file with exact bytes", ok)
        try:
            unpack(blob, out)
        except ArchiveError:
            check("unpack refuses a non-empty output directory", True)
        else:
            check("unpack refuses a non-empty output directory (no error)", False)
        unpack(blob, out, force=True)
        check("unpack --force overwrites in place", (out / sample[0][0]).read_bytes() == sample[0][1])

    good = build_archive(sample)
    rejects("rejects bad magic", b"RWOUT001XXXXXXX" + good[16:], "magic")
    rejects("rejects missing terminator", good[:-6], "truncated")
    rejects("truncates inside a path", good[:20], "truncated")
    rejects("truncates inside file data", good[:-7], "truncated")
    rejects("rejects trailing bytes", good + b"\x00", "trailing")
    rejects("rejects empty archive", build_archive([]), "no cache files")

    def with_entry(rel, data=b"x"):
        return build_archive([(rel, data)])

    rejects("rejects parent traversal", with_entry("annibale-aircache/../evil.air"), "component")
    rejects("rejects nested traversal", with_entry("annibale-ir3cache/a/../../x"), "component")
    rejects("rejects absolute path", with_entry("/private/var/db/annibale-aircache/x.air"), "invalid cache path")
    rejects("rejects wrong top directory", with_entry("other-dir/x.air"), "outside")
    rejects("rejects a top-level file", with_entry("annibale-aircache"), "component")
    rejects("rejects backslash", with_entry("annibale-aircache\\x.air"), "invalid cache path")
    rejects("rejects duplicate paths", build_archive([("annibale-aircache/a.air", b"1"),
                                                      ("annibale-aircache/a.air", b"2")]), "duplicate")
    rejects("rejects an over-long path component",
            archive_bytes_with_path(b"annibale-aircache/" + b"a" * (MAX_NAME + 1) + b".air"), "component")
    rejects("rejects invalid UTF-8 path",
            ARCHIVE_MAGIC + struct.pack("<HI", 4, 1) + b"\xff\xfe\xfd\xfc" + b"x" + struct.pack("<HI", 0, 0),
            "UTF-8")
    rejects("rejects oversized data_len", ARCHIVE_MAGIC + struct.pack("<HI", 22, MAX_FILE + 1) +
            b"annibale-aircache/x.air" + struct.pack("<HI", 0, 0), "bad entry sizes")

    sys.stdout.write("cache_archive.py selftest: %d passed, %d failed\n" % (passed, failed))
    return 1 if failed else 0


def archive_bytes_with_path(raw_path):
    return ARCHIVE_MAGIC + struct.pack("<HI", len(raw_path), 1) + raw_path + b"x" + struct.pack("<HI", 0, 0)


def main(argv=None):
    ap = argparse.ArgumentParser(description="HTCACHE1 cache-dump archive tool")
    sub = ap.add_subparsers(dest="cmd", required=True)
    pv = sub.add_parser("verify", help="parse and validate an archive")
    pv.add_argument("--in", dest="input", required=True)
    pv.set_defaults(func=cmd_verify)
    pu = sub.add_parser("unpack", help="unpack an archive into a directory")
    pu.add_argument("--in", dest="input", required=True)
    pu.add_argument("--out", required=True)
    pu.add_argument("--force", action="store_true", help="allow a non-empty output directory")
    pu.set_defaults(func=cmd_unpack)
    ps = sub.add_parser("selftest", help="host unit test (no device)")
    ps.set_defaults(func=lambda _a: cmd_selftest())
    args = ap.parse_args(argv)
    try:
        return args.func(args)
    except (ArchiveError, OSError) as exc:
        print("cache_archive.py: %s" % exc, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
