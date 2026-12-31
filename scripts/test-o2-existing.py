#!/usr/bin/env python3
"""Exercise the real hakios_tl buffer, framebuffer print branches and host reader."""
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

from o2_existing import aggregate, manifest, parse, read

ROOT = Path(__file__).resolve().parents[1]
K = ROOT / "upstream/kernel/drivers"


def compile_report(tmp):
    source = (K / "iokit/MiniIOMobileFramebuffer.cpp").read_text()
    start = source.index("if (gCadence == 1 && fLatch) {", source.index("fStatDrawing +="))
    branch = source[start:source.index('IOLog("MiniIOMobileFramebuffer: %u swaps came before', start)]
    io = (K / "board/input.c").read_text()
    write = io[io.index("void\nhakios_tl("):io.index("static bool\nlatency_lines(")]
    assert '#define IOLog(...) hakios_tl(__VA_ARGS__)' in source
    program = r'''
#include <cstdio>
#include <cstdint>
#include <cstdarg>
#include <string>
#include <cassert>
static unsigned tl_console;
static std::string line_out;
static void loader_log_line(const char *p) { line_out += p; }
static bool PE_parse_boot_argn(const char *, unsigned *, unsigned) { return false; }
static unsigned long long micros(unsigned long long a) { return a; }
#define IOLog(...) hakios_tl(__VA_ARGS__)
#define NSEC_PER_SEC 1000000000ull
#define NSEC_PER_MSEC 1000000ull
#define NSEC_PER_USEC 1000ull
''' + write + r'''
void render(unsigned gCadence, bool fLatch, bool huge) {
    unsigned long long fStatSince = 4567, nanos = 5004000000ull;
    unsigned fStatFrames = 553, fStatOnBeat = 0, fStatHeld = 19, fStatLost = 0, fStatSwapsLate = 37;
    unsigned long long drawing = 415000ull*553, waiting = 331000ull*553, beat = 0;
    if (huge) {
        fStatFrames = fStatHeld = fStatLost = fStatSwapsLate = ~0u;
        fStatSince = ~0ull/1000; drawing = waiting = beat = ~0ull; fStatOnBeat = 1;
    }
    line_out.clear();
''' + branch + r'''
    if (gCadence && fLatch) {
        assert(line_out.size() < 192 && line_out.back() == '\n');
    } else {
        assert(line_out.size() == 191 && line_out.back() != '\n');
    }
    std::printf("%s|", line_out.c_str());
}
int main() {
    render(0,true,false); render(1,false,false); render(1,true,false); render(1,true,true);
}
'''
    src, exe = tmp / "stats.cpp", tmp / "stats"
    src.write_text(program)
    subprocess.run([os.getenv("CXX", "c++"), "-std=c++17", "-Wall", "-Wextra", "-Werror",
                    str(src), "-o", str(exe)], check=True)
    legacy, no_latch, compact, huge, end = subprocess.check_output([exe]).split(b"|")
    assert legacy == no_latch and end == b""
    return legacy, compact, huge


def exercise(tmp):
    old, new, huge = compile_report(tmp)
    anchor = b"o2 cadence sec=578 hz=120 taken=116 estimated=0 dropped=0 queue=0 waits=0 stale=0 max_us=24876\n"
    glue = b"MiniIOMobileFramebuffer: 0 swaps came before the GPU work of their surface, 0 of them shown without it\n"
    raw = anchor + old + glue
    def rows(data):
        return [r for _, r in parse(data, Counter())]
    assert rows(old) == [] and rows(new[:-2]) == [] and rows(anchor + old[:110]) == []
    assert rows(new)[0]["entry_late"] == 37 and rows(huge)[0]["entry_late"] == 0xffffffff
    r = rows(raw)[0]
    assert (r["driver_us_avg"], r["before_ready_us_avg"], r["queue_held"]) == (415, 331, 19)
    assert r["lost"] is None and r["entry_late"] is None
    assert rows(anchor + old.split(b"19 swaps")[0] + b"1" + glue)[0]["queue_held"] is None
    assert aggregate([r, rows(new)[0]])["entry_late"] is None
    full = old.split(b"19 swaps")[0] + b"19 swaps waited for the frame before, 0 gave up; 37 swaps came a refresh late themselves\n"
    assert rows(anchor + full) == rows(new)
    assert not rows(new.replace(b"5004", b"3000")) and not rows(new.replace(b" 110 ", b" 120 "))
    folder = tmp / "private-20261231-000000-sync"
    logs = folder / "raw"
    logs.mkdir(parents=True)
    data = [raw, b"user@example.test\n" + raw, raw.replace(b"578", b"579"),
            raw.replace(b"578", b"579").replace(b"415 us", b"416 us"), b"untrusted"]
    with zipfile.ZipFile(folder.with_suffix(".share.zip"), "w") as z:
        z.writestr("session.json", '{"mode":"sync"}')
        for i, blob in enumerate(data):
            name = f"{i:04d}-steady"
            (logs / (name + ".log")).write_bytes(blob)
            sha = hashlib.sha256(blob if i < 4 else b"wrong").hexdigest()
            z.writestr(name + ".json", json.dumps({"log_sha256":sha}))
    mode, directory, hashes = manifest(folder.with_suffix(".share.zip"))
    out = read(directory, hashes)
    assert mode == "sync" and out["snapshot_counts"]["hash_mismatch"] == 1
    assert out["windows"] == out["conflicts_excluded"] == 1 and out["ge90"]["frames"] == 553
    assert out["ge90"]["entry_late"] is None and out["ge90"]["entry_late_windows"] == 0
    assert "user@example" not in json.dumps(out)
    print("PASS actual legacy/compact bytes", len(old), len(new), "clipped tail, joins, aliases, SHA, no raw text")


with tempfile.TemporaryDirectory() as folder:
    exercise(Path(folder))
