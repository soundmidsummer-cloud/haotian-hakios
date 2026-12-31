"""Run production O2, LOC, gpsd and init code with register and I/O doubles."""
import hashlib
import os
from pathlib import Path
import runpy
import struct
import subprocess
import tempfile

from cache_archive import TOP_DIRS, build_archive
from cache_seed import make_seed

ROOT = Path(__file__).resolve().parents[1]
K = ROOT / "upstream/kernel"


def section(source, start, end):
    i = source.index(start)
    return source[i:source.index(end, i)]


def compile_test(folder, name, source, cpp=False):
    path = folder / (name + (".cpp" if cpp else ".c"))
    path.write_text(source)
    command = os.getenv("CXX", "c++") if cpp else os.getenv("CC", "cc")
    flags = ["-O2"]
    if os.getenv("POWER_SANITIZE") == "1" and name in ("present", "o2_packets", "surface_write"):
        flags = ["-O1", "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
                 "-fno-omit-frame-pointer", "-no-pie"]
    subprocess.run([command, *flags, "-Wall", "-Werror", "-std=c++17" if cpp else "-std=gnu11",
                    "-I", K / "include", path, "-o", folder / name], check=True)
    return folder / name


def display(folder):
    board = K / "drivers/board"
    source = (board / "dpu_sm8750.c").read_text()
    bl = (board / "backlight.c").read_text()
    code = (ROOT / "scripts/power/o2.c").read_text()
    code = code.replace("/* DSI_REGS */", section(bl, "#define DSI_HW_VERSION", "#define CBCR_ENABLE"))
    code = code.replace("/* DSI_TX */", section(bl, "static bool\nbl_send_locked", "/* Only the worker"))
    code = code.replace("/* TE_REGS */", section(source, "#define INTF_TEAR_MODE", "static void\ndpu_look"))
    code = code.replace("/* IDENTITY */", section(source, "static bool\ndpu_o2_identity", "/* DPU TEAR runs"))
    code = code.replace("/* THERMAL_FRESH */", section((board / "thermal.c").read_text(),
                       "static uint64_t o2_sample_at;", "static int poke;"))
    code = code.replace("/* QUIESCE_READ */", section(bl, "uint32_t\nhakios_backlight_dsi_quiesced_status",
                       "uint32_t hakios_backlight_dsi_status"))
    code = code.replace("/* TX_IDLE */", section(source, "static uint32_t\ndpu_o2_status", "bool\nhakios_dpu_o2_manual"))
    code = code.replace("/* KICK */", section(source, "static bool\ndpu_flush_done(void)", "/* Never infer").rsplit("#ifndef", 1)[0])
    code = code.replace("/* O2 */", section(source, "static uint64_t\ndpu_te_edge", "#endif"))
    for name in ("backlight_core.h", "thermal_core.h"):
        (folder / name).write_bytes((board / name).read_bytes())
    data = subprocess.check_output([compile_test(folder, "o2_packets", code)])
    # O2 normal 120 and 60 Hz timing-switch-command, both stock overlay and live FDT.
    assert len(data) == 90
    assert hashlib.sha256(data[:45]).hexdigest() == "8374c9aa62defd06e9ecd768a693038e053e84df9677b573daa4b73965c57007"
    assert hashlib.sha256(data[45:]).hexdigest() == "34124f293f3bdbf8616f607eac6be5a5bf246fe2f4ce724617066d73914b6f0c"


def surface_write(folder):
    gpu = (K / "drivers/iokit/BoardGPU.cpp").read_text()
    header = (K / "drivers/iokit/MiniIOSurface.h").read_text()
    code = (ROOT / "scripts/power/surface-write.cpp").read_text()
    code = code.replace("/* MARK */", section(header, "static inline uint32_t\nMiniIOSurfaceDrawMark",
                                              "void MiniIOSurfaceWaitForWrite"))
    code = code.replace("/* WRITE */", section(gpu, "static unsigned gSurfaceWaiters;", "bool\nMiniIOSurfaceDrawn"))
    subprocess.run([compile_test(folder, "surface_write", code, cpp=True)], check=True)


def present(folder):
    fb = (K / "drivers/iokit/MiniIOMobileFramebuffer.cpp").read_text()
    code = (ROOT / "scripts/power/present.cpp").read_text()
    code = code.replace("/* WAIT */", section(fb, "IOReturn\nIOMobileFramebuffer::waitSwap",
                                             "void\nIOMobileFramebuffer::checkPanel"))
    code = code.replace("/* FINISH */", section(fb, "void\nIOMobileFramebuffer::finishPresent",
                                               "void\nIOMobileFramebuffer::presenterMain"))
    code = code.replace("/* SEND */", section(fb, "IOReturn\nIOMobileFramebuffer::subscribe",
                                             "IOReturn\nIOMobileFramebufferUserClient::clientClose"))
    subprocess.run([compile_test(folder, "present", code, cpp=True)], check=True)


def gnss(folder):
    loc = (K / "drivers/board/loc.c").read_text()
    mpss = (K / "drivers/board/mpss.c").read_text()
    code = r"""
#include <board/loc.h>
#include <assert.h>
#include <string.h>
#include <stdio.h>
""" + section(loc, "#define QMI_LOC", "static void\nloc_receive") + section(
        loc, "static size_t\nput_tlv", "int\nhakios_loc_client_open") + section(
        mpss, "static bool\ngnss_probe_active", "/*\n * The receiver goes") + r"""
int main(void) {
    assert(gnss_probe_active(120000000,1) && !gnss_probe_active(120000001,1) && !gnss_probe_active(1,2));
    assert(gnss_sample_fresh(3000001,1) && !gnss_sample_fresh(3000002,1) && !gnss_sample_fresh(1,0));
    struct hakios_loc_state st={0};
    uint8_t f[128]={4,0,0,0x24,0};
    unsigned n=7;
    n+=put_tlv(f+n,1,0,4);
    n+=put_tlv(f+n,2,1,1);
    n+=put_tlv(f+n,0x10,1,8);
    n+=put_tlv(f+n,0x11,1,8);
    n+=put_tlv(f+n,0x12,0x3f800000,4);
    unsigned tech=n+3;
    n+=put_tlv(f+n,0x23,1,4);
    unsigned list=n;
    n+=put_tlv(f+n,0x2c,0x00410020000103ULL,7);
    f[5]=n-7;
    assert(hakios_loc_apply(&st,f,n)==1 && st.fix.valid && st.session_ok && st.gps_used==0x80000001u);
    assert(hakios_loc_apply(&st,f,n-1)==-1 && st.reports==1);
    f[list+3]=4;
    assert(hakios_loc_apply(&st,f,n)==1 && !st.session_ok && !st.gps_used);
    f[list+3]=3; f[17]=2;
    assert(hakios_loc_apply(&st,f,n)==1 && !st.session_ok);
    f[17]=1; f[7]=9;
    assert(hakios_loc_apply(&st,f,n)==1 && !st.session_ok);
    f[7]=1; f[tech]=4;
    assert(hakios_loc_apply(&st,f,n)==1 && !st.fix.valid && !st.gps_used);
    f[tech]=1; f[5]=list-7;
    assert(hakios_loc_apply(&st,f,list)==1 && st.fix.valid && !st.gps_used && st.session_ok);
}
"""
    subprocess.run([compile_test(folder, "loc", code)], check=True)
    device = (K / "components/location/gnss_device.cpp").read_text()
    code = r"""
#include <board/loc.h>
#include <cassert>
#include <cstring>
#include <cmath>
#define LOG(...) ((void)std::snprintf(nullptr,0,__VA_ARGS__))
#include <cstdio>
static hakios_gnss_sample record{};
static int sysctlbyname(const char *, void *out,size_t *len,void *,int) {
    memcpy(out,&record,*len);
    return 0;
}
""" + section(device, "struct Position {", "static void liveNote") + section(
        device, "static bool freshSample", "/* Tells the kernel") + r"""
int main() {
    auto &k=record.fix;
    k.version=3; k.valid=1; k.hacc=0x3f800000; k.lat=0x3ff0000000000000ULL;
    k.utc_ms=1800000000000LL; k.has=HAKIOS_GNSS_HAS_UTC;
    record.reports=1; record.gps_used=1;
    Position p{}; uint32_t last=0, mask=0;
    assert(readKernel(&p,true,last,mask) && p.valid && last==1 && mask==1);
    assert(!readKernel(&p,true,last,mask));
    record.reports++; record.age_us=3000001;
    assert(!readKernel(&p,true,last,mask));
    record.age_us=0; k.utc_ms=-1;
    assert(!readKernel(&p,true,last,mask));
    k.utc_ms=1800000000000LL; k.lat=0x7ff8000000000000ULL;
    assert(readKernel(&p,true,last,mask) && !p.valid);
    k.version=2; k.lat=0x3ff0000000000000ULL;
    assert(readKernel(&p,false,last,mask) && p.valid);
    assert(!readKernel(&p,true,last,mask));
}
"""
    subprocess.run([compile_test(folder, "receiver", code, True)], check=True)


def seed(folder):
    init = (K / "init/init.c").read_text()
    reader = section(init, "static int\nseed_exact", "static void\nmount_writable")
    code = r"""
#include <stdint.h>
#include <stdio.h>
#include <fcntl.h>
#include <errno.h>
#include <unistd.h>
#include <sys/stat.h>
#include <string.h>
""" + reader.replace('"/private/var/db/"', '"./"') + r"""
int main(void) {
    unsigned files=0;
    int fd=open("../data",O_RDONLY);
    if(fd<0 || !seed_read(fd,&files)) return 1;
    printf("%u\n",files); return 0;
}
"""
    exe = compile_test(folder, "seed", code)
    src = folder / "input"
    total = 56457228
    entries = 5139
    i = 0
    for name, count in zip(TOP_DIRS, (9, 2126, 807, 2197)):
        for _ in range(count):
            target = src / name / "gpu" / str(i % 32) / (str(i) + (".harvest" if "harvest" in name else ""))
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(b"ANNHARV" + bytes(total//entries + (i < total % entries) - 7))
            i += 1
    data = folder / "data"
    for mode in ("full", "leaf"):
        counts = make_seed(src, data, mode)
        dest = folder / mode
        dest.mkdir()
        expected = entries if mode == "full" else entries - 9
        assert int(subprocess.check_output([exe], cwd=dest)) == sum(counts.values()) == expected
        assert (dest / TOP_DIRS[0]).is_dir() == (mode == "full")
        for name in counts:
            for file in (src / name).rglob("*"):
                if file.is_file():
                    output = dest / file.relative_to(src)
                    assert output.read_bytes() == file.read_bytes() and output.stat().st_mode & 0o777 == 0o666
        data.unlink()
    key = TOP_DIRS[1] + "/sample"
    valid = build_archive([(key,b"abc")],False)
    for trial, raw in enumerate((valid[:-1], valid+b"x", valid[:-8], b"HTCACHE1"+struct.pack("<HI",4,2**32-1),
                                 build_archive([(key,b""),(key,b"")],False),
                                 *[build_archive([(p,b"x")],False) for p in
                                   ("../bad", "elsewhere/f", TOP_DIRS[1]+"/../x", key+"\0x", key+"//x")])):
        dest = folder / f"neg{trial}"
        dest.mkdir()
        data.write_bytes(raw)
        assert subprocess.run([exe],cwd=dest).returncode == 1
    assert not (folder / "bad").exists()


def logs():
    select = runpy.run_path(str(ROOT / "scripts/collect-location.py"))["select"]
    review = runpy.run_path(str(ROOT / "scripts/review-boot.py"))
    report, history = review["review"], review["thermal_history"]
    common = "th_period_ms=500\n" + "".join(
        f"tl: h at {t} hottest 520 sensor 6\n" for t in (1, 500001, 1000001))
    early = common + "tl: h at 1500001 hottest 957 sensor 10\n"
    late = common + "tl: h at 2500001 hottest 442 sensor 18\n"
    assert report(late.encode())["tsens_timeline"]["gaps_us"] == [[1000001, 2500001]]
    merged = history([late, early])
    assert merged["critical_seen"] and merged["tsens_peak_C"] == 95.7
    timeline = merged["tsens_timeline"]
    assert timeline["samples"] == 5 and timeline["overlap_samples"] == [3]
    assert timeline["critical_samples"] == [[1500001, 957, 10]]
    assert timeline["gaps_us"] == [[1500001, 2500001]]
    assert report(b"thermal: 95.0 C: held back 15 of 15")["critical_seen"]
    assert report(b"tl: h at 12 hottest 950 sensor")["critical_seen"]
    assert report(b"")["tsens_timeline"]["gaps_us"] is None
    for bad in (late.replace("520", "510"), late.replace("ms=500", "ms=200"),
                "tl: h at 4 hottest 512 sensor 1", ""):
        try:
            history([early, bad])
        except ValueError:
            continue
        raise AssertionError("unrelated or conflicting boot logs accepted")
    text = """hklocd: pid=10 text=100100 bytes=100 image=100000
hakios: crash locationd[10] signal 6 pc 10aa lr aa91 sp 0 esr 0 slide 555
hakios:   x0 123
hakios:   frame 0: 10012a
hakios: crash wifid[20] signal 6 pc bb lr aa
hakios:   frame 0: 100133
loc: probe end reports=11 fixes=2
hkgnss: pvtm-submit-gps 3 private
o2 phase hz=120 ticks=159360 ns=8300000
o2 scan confirmed 120 Hz
o2 track frames=60 us=500000 ok=1
tl: s 1 at 10
tl: fi 1 ready 15 submit 25 taken 60 slot 1 edge 60 te 1
tl: swap 1 requested 943002 released 0 status taken
tl: s 2 at 67
tl: fi 2 ready 70 submit 89 taken 105 slot 2 edge 105 te 0
tl: swap 2 requested 940000 released 1 status taken
tl: s 3 at 80
tl: swap 3 requested 0 released 0 status dropped
latch taken=255 dropped=2 estimated=3
frameinfo mask=7 sent=256 unsent=1
o2 thermal stop hottest=950
o2 trial restore60=0
o2 fallback published 60 Hz blocked=1
fps: 1.000: 100 frames, 119.1 a second while moving (98 in 823 ms), longest 24 ms, 2 over 12 ms, 1 over 17
"""
    selected = " ".join(select(text))
    assert "image_offset=0x12a" in selected and "133" not in selected and "private" not in selected
    r = report(text.encode())
    assert r["locationd_aborts"] == 1 and r["gnss_probe_counts"] == [[11,2]]
    assert r["gpsd_submitted_gps_counts"] == [3] and r["over_34_ms"] is None
    assert r["late_by_threshold_ms"]["17"]["per_1000"] == 10.2
    assert r["o2_confirmed"] and r["o2_tracking_windows"] == 1
    assert r["o2_fallback"] and r["o2_blocked"] and r["o2_restore60"] == [0]
    assert r["latch_counts"] == [[255, 2, 3]] and r["frameinfo_counts"] == [[7, 256, 1]]
    assert r["o2_phase_ns"] == [[120,8300000]] and r["o2_thermal_stop"] and r["critical_seen"]
    t = r["present_trace"]
    assert t["received"] == 3 and t["terminal"] == {"taken": 2, "dropped": 1}
    assert not t["missing_terminal"] and not t["release_mismatch"]
    assert t["ready_to_submit_us"] == {"samples": 2, "p50": 10, "p95": 19, "p99": 19}
    assert t["submit_to_observation_us"]["p50"] == 16 and t["submit_to_te_us"]["p99"] == 35
    corrupt = text.replace("released 1", "released 4").replace("submit 89", "submit 9")
    corrupt += "tl: s 7 at 500\ntl: swap 3 requested 0 released 0 status dropped\n"
    t = report(corrupt.encode())["present_trace"]
    assert t["duplicate_terminal"] == t["release_mismatch"] == t["invalid_timing"] == t["missing_terminal"] == 1
    assert report(b"fps: 120")["present_trace"] is None
    assert report(text.encode())["o2_cadence"] is None
    synced = text.replace("edge 105 te 0", "edge 105 te 1")
    assert report(synced.encode())["present_trace"]["adjacent_te_us"]["p99"] == 45
    assert report(text.encode())["present_trace"]["adjacent_te_us"] is None
    reverse = synced.replace("70 submit 89 taken 105 slot 2 edge 105", "40 submit 49 taken 50 slot 2 edge 50")
    assert report(reverse.encode())["present_trace"]["invalid_timing"] == 1
    header = ("o2 scan confirmed 120 Hz\nlatch pacing enabled at 120 Hz\n"
              "fb_match published 120 Hz (requested 120)\nframeinfo mask=7 sent=2561 unsent=0\n")
    rows = [f"o2 cadence sec={n} hz=120 taken=119 estimated=0 dropped=0 queue=0 waits=5 stale=0 max_us=8400\n"
            for n in range(60)]
    complete = header + "".join(rows)
    cadence = review["cadence"]
    assert cadence(complete)["latch_window_candidate"] and cadence(complete)["distinct_content"] == "PENDING_DEVICE_TEST"
    assert cadence(complete.replace(rows[30], ""))["longest_clean_120_seconds"] == 30
    assert cadence(complete.replace(rows[30], ""))["missing_seconds"] == 1
    for bad in ("taken=117", "taken=127", "estimated=1", "queue=1", "stale=1", "dropped=1", "max_us=12501",
                "max_us=0", "hz=60", "hz=oops", "sec=11"):
        key = bad.split("=")[0]
        field = next(v for v in rows[30].split() if v.startswith(key+"="))
        assert not cadence(complete.replace(rows[30], rows[30].replace(field, bad)))["latch_window_candidate"]
    for data in (complete + rows[0], complete + "o2 cadence sec=60", "".join(rows), complete + header,
                 complete.replace("unsent=0", "unsent=1"), complete + "o2 thermal stop hottest=0",
                 complete + "GPU fault -", complete + "o2 track frames=60 us=500000 ok=0"):
        assert not cadence(data)["latch_window_candidate"]
    for event in ("o2 TX fault", "o2 manual interval rejected", "o2 pause failed", "o2 manual window timeout"):
        bad = report((complete + event).encode())
        assert bad["o2_blocked"] and not bad["o2_cadence"]["latch_window_candidate"]


with tempfile.TemporaryDirectory() as tmp:
    display(Path(tmp))
    present(Path(tmp))
    surface_write(Path(tmp))
    gnss(Path(tmp))
    logs()
    seed(Path(tmp))
print("PASS O2 timing/thermal rollback, GPU write wakeup, 60 s driver cadence, TE phase/hold, latch/SwapWait/FrameInfo, QMI session and PRNs, fresh gpsd ABI, crash attribution, 120 Hz histogram, 5139-file synthetic RAM cache")
