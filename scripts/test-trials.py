"""Run production O2, LOC, gpsd and init code with register and I/O doubles."""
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
    subprocess.run([command, "-O2", "-Wall", "-Werror", "-std=c++17" if cpp else "-std=gnu11",
                    "-I", K / "include", path, "-o", folder / name], check=True)
    return folder / name


def display(folder):
    source = (K / "drivers/board/dpu_sm8750.c").read_text()
    code = r"""
#include <assert.h>
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#define dpu_say(...) ((void)0)
static struct { bool wide,scale_capable; unsigned panel_w,panel_h,row_bytes; } g_dpu={false,true,1440,3200,5760};
static int opts=1, count, writes, fail, restored, latched=1;
static bool PE_parse_boot_argn(const char *key, uint32_t *out, unsigned size) {
    assert(size==4);
    *out = strstr(key,"_hz") ? 120 : 1;
    return opts;
}
static bool dpu_flush_taken(unsigned us, bool sleep) { assert(us==40000 && sleep); return latched; }
static bool dpu_o2_timing(uint8_t divisor) {
    writes++; if(divisor) restored++;
    return divisor || !fail;
}
static uint32_t frames[4];
""" + section(source, "static bool\ndpu_o2_rate", "static bool\ndpu_o2_window") + r"""
static bool dpu_o2_window(unsigned hz) { assert(count<4); return dpu_o2_rate(frames[count++],100000000,hz); }
""" + section(source, "static bool\ndpu_o2_trial", "#endif") + r"""
int main(void) {
    assert(!dpu_o2_rate(12,0,120) && !dpu_o2_rate(12,130000000,120));
    assert(!dpu_o2_rate(UINT32_MAX,100000000,120));
    opts=0; assert(dpu_o2_trial() && !writes);
    opts=1; g_dpu.wide=true; assert(dpu_o2_trial() && !writes);
    g_dpu.wide=false; assert(dpu_o2_trial() && !writes);
    count=0; frames[0]=6; frames[1]=frames[2]=12;
    assert(dpu_o2_trial() && writes==1 && !restored);
    count=0; frames[2]=frames[3]=6;
    assert(dpu_o2_trial() && writes==3 && restored==1);
    count=0; fail=1; frames[1]=6;
    assert(dpu_o2_trial() && restored==2);
    count=0; latched=0;
    assert(!dpu_o2_trial() && restored==2);
}
"""
    subprocess.run([compile_test(folder, "panel", code)], check=True)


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
    report = runpy.run_path(str(ROOT / "scripts/review-boot.py"))["review"]
    text = """hklocd: pid=10 text=100100 bytes=100 image=100000
hakios: crash locationd[10] signal 6 pc 10aa lr aa91 sp 0 esr 0 slide 555
hakios:   x0 123
hakios:   frame 0: 10012a
hakios: crash wifid[20] signal 6 pc bb lr aa
hakios:   frame 0: 100133
loc: probe end reports=11 fixes=2
hkgnss: pvtm-submit-gps 3 private
fps: 1.000: 100 frames, 119.1 a second while moving (98 in 823 ms), longest 24 ms, 2 over 12 ms, 1 over 17
"""
    selected = " ".join(select(text))
    assert "image_offset=0x12a" in selected and "133" not in selected and "private" not in selected
    r = report(text.encode())
    assert r["locationd_aborts"] == 1 and r["gnss_probe_counts"] == [[11,2]]
    assert r["gpsd_submitted_gps_counts"] == [3] and r["over_34_ms"] is None
    assert r["late_by_threshold_ms"]["17"]["per_1000"] == 10.2


with tempfile.TemporaryDirectory() as tmp:
    display(Path(tmp))
    gnss(Path(tmp))
    logs()
    seed(Path(tmp))
print("PASS O2 counter/rollback, QMI session and PRNs, fresh gpsd ABI, crash attribution, 120 Hz histogram, 5139-file synthetic RAM cache")
