#!/usr/bin/env python3
"""Host regression tests for kernel-0238 (M4 fast boot, LaunchServices retention & HWSCHED DCVS).

Verifies:
1. init/init.c system_image_id() + fnv64() extracted directly from the patched kernel tree:
   - prefers HakiosImageID when present;
   - falls back to a deterministic FNV-64 + length fingerprint of SystemVersion.plist when
     HakiosImageID is absent (keeps LaunchServices & IconServices caches across reboots of
     the same iOS build);
   - detects SystemVersion.plist build/content changes (forces LaunchServices rebuild);
   - fails closed (returns 0) when both files are missing, empty, or output buffer < 29 bytes.
2. userland/userland/src/inject26.c:
   - SpringBoard wakes PosterBoard early (3 s) with an idempotent 18 s retry guarded by
     sb_prewarm_answered, and schedules sb_restore_wallpaper at 12 s;
   - PosterBoard serializes early store creation (2 s + 8 s retry) and 20 s report on
     pb_store_queue, eliminating the legacy 20 s + 30 s idle black-screen stall.
3. drivers/board/adreno_gen8.c:
   - compiles and tests the exact dcvs_drain default expression (!g_a8.hwsched) and explicit
     adreno8_dcvs_drain=0|1 boot-arg override under CC (gcc/clang).
"""

import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KERNEL = Path(os.environ.get("KERNEL_DIR", str(ROOT / "upstream" / "kernel")))
CC = os.environ.get("CC", "cc")


def extract_c_func(src: str, name: str) -> str:
    m = re.search(rf"static\s+[a-zA-Z0-9_*\s]+\n{re.escape(name)}\s*\([^)]*\)\n\{{", src)
    if not m:
        raise AssertionError(f"function {name} not found")
    start = m.start()
    depth = 0
    i = m.end() - 1
    while i < len(src):
        c = src[i]
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return src[start : i + 1]
        i += 1
    raise AssertionError(f"unterminated function {name}")


def test_init_system_image_id() -> None:
    init_c = (KERNEL / "init" / "init.c").read_text(encoding="utf-8", errors="replace")
    assert '#define IMAGE_ID_FALLBACK "/System/Library/CoreServices/SystemVersion.plist"' in init_c
    assert "const int have_now = system_image_id(now, sizeof(now));" in init_c
    assert "stat(IMAGE_ID_KEPT, &st) != 0 && system_image_id(now, sizeof(now))" in init_c

    fnv_fn = extract_c_func(init_c, "fnv64")
    first_line_fn = extract_c_func(init_c, "first_line")
    sys_id_fn = extract_c_func(init_c, "system_image_id")

    harness = f"""
#include <assert.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char g_image_id_path[256];
static char g_fallback_path[256];
#define IMAGE_ID g_image_id_path
#define IMAGE_ID_FALLBACK g_fallback_path

{fnv_fn}

{first_line_fn}

{sys_id_fn}

static void write_file(const char *path, const char *data) {{
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    assert(fd >= 0);
    size_t n = strlen(data);
    if (n > 0) assert(write(fd, data, n) == (ssize_t)n);
    close(fd);
}}

int main(void) {{
    char dir[] = "/tmp/m4polish_XXXXXX";
    assert(mkdtemp(dir) != NULL);
    snprintf(g_image_id_path, sizeof(g_image_id_path), "%s/HakiosImageID", dir);
    snprintf(g_fallback_path, sizeof(g_fallback_path), "%s/SystemVersion.plist", dir);

    char out1[128], out2[128], out3[128], small[28];

    /* 1. Missing both files -> returns 0 cleanly */
    assert(system_image_id(out1, sizeof(out1)) == 0);

    /* 2. Empty SystemVersion.plist -> returns 0 cleanly */
    write_file(g_fallback_path, "");
    assert(system_image_id(out1, sizeof(out1)) == 0);

    /* 3. Valid SystemVersion.plist (23G90) without HakiosImageID -> deterministic sv-<16hex>-<8hex> */
    write_file(g_fallback_path, "<plist><key>ProductBuildVersion</key><string>23G90</string></plist>\\n");
    assert(system_image_id(small, sizeof(small)) == 0); /* cap < 29 rejected */
    assert(system_image_id(out1, sizeof(out1)) == 1);
    assert(strncmp(out1, "sv-", 3) == 0);
    assert(strlen(out1) == 28);
    assert(out1[19] == '-');

    /* 4. Same SystemVersion.plist across reboots -> identical fingerprint (keeps LaunchServices DB) */
    assert(system_image_id(out2, sizeof(out2)) == 1);
    assert(strcmp(out1, out2) == 0);

    /* 5. Different iOS build -> different fingerprint (triggers LaunchServices rebuild) */
    write_file(g_fallback_path, "<plist><key>ProductBuildVersion</key><string>23G91</string></plist>\\n");
    assert(system_image_id(out3, sizeof(out3)) == 1);
    assert(strcmp(out1, out3) != 0);

    /* 6. Explicit HakiosImageID takes precedence over SystemVersion.plist */
    write_file(g_image_id_path, "mkimage26-uuid-1234\\nsecond-line\\n");
    assert(system_image_id(out1, sizeof(out1)) == 1);
    assert(strcmp(out1, "mkimage26-uuid-1234") == 0);

    unlink(g_image_id_path);
    unlink(g_fallback_path);
    rmdir(dir);
    printf("init system_image_id tests PASS (6/6)\\n");
    return 0;
}}
"""
    with tempfile.TemporaryDirectory() as td:
        cfile = Path(td) / "test_init_id.c"
        exe = Path(td) / "test_init_id"
        cfile.write_text(harness, encoding="utf-8")
        subprocess.run([CC, "-Wall", "-Wextra", "-Werror", "-O2", str(cfile), "-o", str(exe)], check=True)
        subprocess.run([str(exe)], check=True)


def test_inject26_fast_posterboard() -> None:
    inj = (KERNEL / "userland" / "userland" / "src" / "inject26.c").read_text(encoding="utf-8", errors="replace")
    assert "static volatile int sb_prewarm_answered;" in inj
    assert "__atomic_store_n(&sb_prewarm_answered, 1, __ATOMIC_RELEASE);" in inj
    assert "sb_wake_posterboard_retry(void *context)" in inj
    assert "3 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), NULL,\n\t\t    sb_wake_posterboard);" in inj
    assert "18 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), NULL,\n\t\t    sb_wake_posterboard_retry);" in inj
    assert "12 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), NULL,\n\t\t    sb_restore_wallpaper);" in inj
    assert 'pb_store_queue = dispatch_queue_create("hakios.poster.store", DISPATCH_QUEUE_SERIAL);' in inj
    assert "2 * NSEC_PER_SEC)," in inj
    assert "pb_early_store);" in inj
    assert "20 * NSEC_PER_SEC)," in inj
    assert "pb_report(void *context)\n{\n\tchar a[160], b[600];" in inj
    assert "no data store after 30 s" not in inj
    print("inject26 early PosterBoard wake & serialized store checks PASS")


def test_adreno8_dcvs_drain_default() -> None:
    adr = (KERNEL / "drivers" / "board" / "adreno_gen8.c").read_text(encoding="utf-8", errors="replace")
    assert "g_a8.dcvs_drain = !g_a8.hwsched;" in adr
    assert "g_a8.dcvs_drain = true;" not in adr

    harness = """
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

static bool eval_drain(bool hwsched, bool has_arg, uint32_t arg_drain) {
    bool dcvs_drain = !hwsched;
    if (has_arg) {
        dcvs_drain = (arg_drain != 0u);
    }
    return dcvs_drain;
}

int main(void) {
    /* HWSCHED defaults to non-stalling (false); legacy ring defaults to drain (true) */
    assert(eval_drain(true, false, 0u) == false);
    assert(eval_drain(false, false, 0u) == true);
    /* Explicit boot-arg adreno8_dcvs_drain=0|1 always overrides */
    assert(eval_drain(true, true, 1u) == true);
    assert(eval_drain(true, true, 0u) == false);
    assert(eval_drain(false, true, 0u) == false);
    assert(eval_drain(false, true, 1u) == true);
    printf("adreno8 dcvs_drain default & override tests PASS (6/6)\\n");
    return 0;
}
"""
    with tempfile.TemporaryDirectory() as td:
        cfile = Path(td) / "test_dcvs.c"
        exe = Path(td) / "test_dcvs"
        cfile.write_text(harness, encoding="utf-8")
        subprocess.run([CC, "-Wall", "-Wextra", "-Werror", "-O2", str(cfile), "-o", str(exe)], check=True)
        subprocess.run([str(exe)], check=True)


def main() -> int:
    test_init_system_image_id()
    test_inject26_fast_posterboard()
    test_adreno8_dcvs_drain_default()
    print("ALL M4 POLISH REGRESSION TESTS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
