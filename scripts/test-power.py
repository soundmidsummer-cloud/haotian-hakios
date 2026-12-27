#!/usr/bin/env python3
"""Compile actual post-series code against deterministic hardware doubles."""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DRIVERS = ROOT / "upstream/kernel/drivers"
BOARD = DRIVERS / "board"
FIX = ROOT / "scripts/power"


def function(source, signature):
    start = source.index(signature + "\n{")
    return source[start:source.index("\n}", start) + 2]


def run(name, substitutions):
    code = (FIX / name).read_text()
    for key, value in substitutions.items():
        marker = f"/* {key} */"
        assert code.count(marker) == 1
        code = code.replace(marker, value)
    with tempfile.TemporaryDirectory() as temp:
        src = Path(temp) / name
        src.write_text(code)
        binary = src.with_suffix("")
        compiler = os.getenv("CXX", "c++") if name.endswith("cpp") else os.getenv("CC", "cc")
        std = "-std=c++17" if name.endswith("cpp") else "-std=c11"
        flags = ["-O2"]
        if os.getenv("POWER_SANITIZE") == "1":
            flags = ["-O1", "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
                     "-fno-omit-frame-pointer", "-no-pie"]
        subprocess.run([compiler, std, "-Wall", "-Werror", *flags,
                        "-iquote", BOARD, src, "-o", binary], check=True)
        subprocess.run([binary], check=True)


gpu = (BOARD / "adreno_gen8.c").read_text()
scmi = (BOARD / "scmi_perf.c").read_text()
bg = (DRIVERS / "iokit/BoardGPU.cpp").read_text()
bus = gpu.index("static const uint32_t adreno8_opp_bus")
run("policy.c", {
    "OPP": gpu[gpu.index("#define ADRENO8_OPP_BASE_COUNT"):gpu.index("};", bus) + 2],
    "ARGS": function(gpu, "static void\nadreno8_dcvs_parse_args(void)"),
    "TICK": function(gpu, "static void\nadreno8_gpu_dcvs_tick(void)"),
    "SCMI": function(scmi, "static int\nscmi_set_level(unsigned domain, uint32_t level, uint32_t floor_lvl)"),
})
run("reclaim.cpp", {
    "RECLAIM": function(bg, "uint64_t\nHakiosGPUUserClient::reclaimAddress(uint64_t size)"),
    "DROP": function(bg, "void\nHakiosGPUUserClient::dropKept(struct gpu_kept * k)"),
})
run("queue.c", {
    "LIMIT": next(line for line in gpu.splitlines() if line.startswith("#define ADRENO8_HWCTX_MAX_IBS")),
    "SUBMIT": function(gpu, "uint32_t\nadreno8_gpu_submit_prio(uint32_t prio, const uint64_t *addresses, const uint32_t *words, uint32_t count, uint32_t *published)"),
})

dpu = (BOARD / "dpu_sm8750.c").read_text()
touch = (BOARD / "synaptics.c").read_text()
run("display.c", {
    "INIT": function(dpu, "int\nhakios_dpu_sm8750_init(uint64_t fb_phys, uint8_t *fb_virt, uint32_t panel_w, uint32_t panel_h, uint32_t row_bytes)"),
    "CONTACT": touch[touch.index("struct syna_raw_obj {"):touch.index("static bool\ntcm_decode_report")],
})
fb = (DRIVERS / "iokit/MiniIOMobileFramebuffer.cpp").read_text()
run("rows.cpp", {
    "RATE": function(fb, "static unsigned\nscanFastPeriods(unsigned good, uint32_t delta, uint64_t ns)"),
    "COPY": function(fb, "static void\ncopyRawRows(const RowJob * job, int32_t r0, int32_t r1)"),
    "DROP": function(fb, "void\nIOMobileFramebuffer::dropQueuedSwap(void)"),
})
print("PASS padded and compact 1320x2868 row copies and swap drop accounting")

chrono = (ROOT / "tools/inject_chrono26.c").read_text()
run("widgets.c", {
    "MATCH": chrono[chrono.index("#define RW_CHRONO_BLOCKED_HOME_LOCKSCREEN_BID"):
                    chrono.index("static inline __attribute__((unused)) bool rw_chrono_should_block_widget_bundle_id")],
})
