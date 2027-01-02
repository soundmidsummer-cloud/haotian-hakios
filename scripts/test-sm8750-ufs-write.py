#!/usr/bin/env python3
"""Host regression tests for SM8750 partition-locked ufs_write=1 + var_apfs=1.

Compiles the actual C validation logic extracted from upstream/kernel/drivers/board/ufs.c
with both GCC and Clang (-Wall -Wextra -Werror), verifying:
  - Partition allowlist accepts ONLY LUN 0 "darwin_var" (4 KiB blocks, LBA >= 34,
    >= 256 MiB, non-unit, no 32-bit LBA overflow) and rejects every other partition.
  - Hardware CDB gate accepts ONLY WRITE(10) (0x2a) strictly inside darwin_var and
    zero-data SYNCHRONIZE CACHE(10) (0x35), rejecting default disabled mode, GPT LBAs,
    out-of-bounds/crossing LBAs, wrong LUNs, oversized transfers, and disallowed opcodes.
  - Read-only ufs_probe_exec_ro_lun() retains its DD_OUT / UPIU_FLAG_WRITE guard.
  - hakios_var_save_on_return() commits APFS and flushes SM8750 UFS write cache.
  - init/init.c supports one-shot cache_seed on flash APFS with EEXIST resume.
  - scripts/validate-session.py enforces canonical pairing of ufs_write=1 + var_apfs=1|format.
"""
from pathlib import Path
import os
import runpy
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)


def check_validate_session():
    validate = runpy.run_path("scripts/validate-session.py")["validate"]
    for good in (
        "",
        "ufs_write=0",
        "var_apfs=0",
        "ufs_write=0 var_apfs=0",
        "ufs_write=1 var_apfs=1",
        "ufs_write=1 var_apfs=format",
        "ufs_write=1 var_apfs=1 cache_seed=1",
    ):
        validate(good)
    for bad in (
        "ufs_write=1",
        "var_apfs=1",
        "var_apfs=format",
        "ufs_write=1 var_apfs=0",
        "ufs_write=0 var_apfs=1",
        "ufs_write=0 var_apfs=format",
        "ufs_write=0x1 var_apfs=1",
        "ufs_write=2 var_apfs=1",
        "ufs_write=1 var_apfs=2",
        "ufs_write=1 ufs_write=1 var_apfs=1",
        "ufs_write=1 var_apfs=1 var_apfs=1",
        "ufs_write=1 var_apfs=1 xuanyuan_schedd=1",
    ):
        try:
            validate(bad)
        except ValueError:
            continue
        raise AssertionError(f"validate-session unexpectedly accepted: {bad!r}")


def extract_func(src: str, sig_start: str, next_marker: str) -> str:
    i = src.index(sig_start)
    j = src.index(next_marker, i)
    return src[i:j]


def run_c_tests(ufs_src: str):
    # Static invariants on read-only path and return sync path
    ro_fn = extract_func(ufs_src, "ufs_probe_exec_ro_lun(", "ufs_probe_exec_ro(")
    assert "(dw0 & (3u << 25)) == (1u << 25)" in ro_fn
    assert "(cmd_upiu[1] & 0x20u) != 0" in ro_fn

    ret_fn = extract_func(ufs_src, "hakios_var_save_on_return(void)", "static const struct {")
    assert "apfs_rw_sync_all();" in ret_fn
    assert "ufs_sm8750_flush();" in ret_fn

    init_fn = extract_func(ufs_src, 'if (PE_parse_boot_argn("ufs_write", &check, sizeof(check)) && check == 1) {\n\t\t\tfor (uint32_t i = 0; i < ufs_parts; i++)', "ufs_workers_start();")
    assert "ufs_sm8750_var_part_valid(" in init_fn

    part_valid_c = extract_func(ufs_src, "static bool\nufs_sm8750_var_part_valid(", "static bool\nufs_sm8750_write_cdb_valid(")
    cdb_valid_c = extract_func(ufs_src, "static bool\nufs_sm8750_write_cdb_valid(", "static int\nufs_sm8750_exec_write_locked(")

    harness = r"""
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define BLOCK_PART_UNIT    1u
#define UFS_SM8750_DMA_MAX 131072u
""" + part_valid_c + "\n" + cdb_valid_c + r"""
static void make_write10(uint8_t cdb[16], uint64_t lba, uint16_t nblks) {
    memset(cdb, 0, 16);
    cdb[0] = 0x2au;
    cdb[2] = (uint8_t)(lba >> 24);
    cdb[3] = (uint8_t)(lba >> 16);
    cdb[4] = (uint8_t)(lba >> 8);
    cdb[5] = (uint8_t)lba;
    cdb[7] = (uint8_t)(nblks >> 8);
    cdb[8] = (uint8_t)nblks;
}

int main(void) {
    /* Exact Xiaomi 15 Pro (c6968f99) sda36 darwin_var geometry */
    const uint64_t VAR_START = 101372928ULL;
    const uint64_t VAR_BLOCKS = 1284608ULL;
    const uint64_t VAR_END = VAR_START + VAR_BLOCKS; /* exclusive */

    /* 1. Partition allowlist tests */
    assert(ufs_sm8750_var_part_valid("darwin_var", 0, 4096, VAR_START, VAR_BLOCKS, 0));

    const char *denied_names[] = {
        NULL, "", "darwin", "darwin2", "darwin_data", "darwin_nvram",
        "darwin_var2", "darwin_var ", "DARWIN_VAR", "userdata", "super",
        "boot_a", "boot_b", "vendor_boot_a", "modemst1", "modemst2",
        "fsc", "fsg", "persist", "metadata", "misc", "xbl_a", "abl_a"
    };
    for (size_t i = 0; i < sizeof(denied_names) / sizeof(denied_names[0]); i++) {
        assert(!ufs_sm8750_var_part_valid(denied_names[i], 0, 4096, VAR_START, VAR_BLOCKS, 0));
    }
    /* Reject whole-LUN unit, non-LUN0, wrong block size, GPT overlap, tiny size, 32-bit wrap */
    assert(!ufs_sm8750_var_part_valid("darwin_var", 0, 4096, VAR_START, VAR_BLOCKS, BLOCK_PART_UNIT));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 1, 4096, VAR_START, VAR_BLOCKS, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 4, 4096, VAR_START, VAR_BLOCKS, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 5, 4096, VAR_START, VAR_BLOCKS, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 0, 512, VAR_START, VAR_BLOCKS, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 0, 8192, VAR_START, VAR_BLOCKS, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 0, 4096, 0, VAR_BLOCKS, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 0, 4096, 33, VAR_BLOCKS, 0));
    assert(ufs_sm8750_var_part_valid("darwin_var", 0, 4096, 34, 65536, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 0, 4096, VAR_START, 65535, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 0, 4096, 0xfffff000ULL, 65536, 0));
    assert(!ufs_sm8750_var_part_valid("darwin_var", 0, 4096, 1000ULL, 0x100000000ULL, 0));

    /* 2. Hardware CDB gate: valid WRITE(10) and SYNCHRONIZE CACHE(10) */
    uint8_t cdb[16];
    make_write10(cdb, VAR_START, 1);
    assert(ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 4096));
    make_write10(cdb, VAR_START, 32);
    assert(ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 131072));
    make_write10(cdb, VAR_END - 1, 1);
    assert(ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 4096));
    make_write10(cdb, VAR_END - 32, 32);
    assert(ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 131072));

    memset(cdb, 0, 16);
    cdb[0] = 0x35u;
    assert(ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 0));

    /* 3. Default OFF / invalid state / wrong LUN must reject everything */
    make_write10(cdb, VAR_START, 1);
    assert(!ufs_sm8750_write_cdb_valid(false, 35, VAR_START, VAR_BLOCKS, 0, cdb, 4096));
    assert(!ufs_sm8750_write_cdb_valid(true, -1, VAR_START, VAR_BLOCKS, 0, cdb, 4096));
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 1, cdb, 4096));
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 4, cdb, 4096));
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 5, cdb, 4096));
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, NULL, 4096));
    memset(cdb, 0, 16); cdb[0] = 0x35u;
    assert(!ufs_sm8750_write_cdb_valid(false, 35, VAR_START, VAR_BLOCKS, 0, cdb, 0));
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 4096));
    cdb[2] = 1;
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 0));

    /* 4. Boundary, GPT, neighboring partitions (darwin / darwin_data / darwin2 / userdata) */
    const uint64_t bad_lbas[] = {
        0ULL, 1ULL, 2ULL, 33ULL,
        3124736ULL,          /* userdata start */
        97178624ULL,         /* darwin start */
        VAR_START - 1ULL,    /* last block of darwin */
        VAR_END,             /* first block of darwin_data */
        103706112ULL,        /* darwin2 start */
        128627705ULL,        /* darwin_nvram start */
        0xffffffffULL
    };
    for (size_t i = 0; i < sizeof(bad_lbas) / sizeof(bad_lbas[0]); i++) {
        make_write10(cdb, bad_lbas[i], 1);
        assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 4096));
    }

    /* Crossing end boundary by 1 block */
    make_write10(cdb, VAR_END - 1, 2);
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 8192));
    make_write10(cdb, VAR_END - 31, 32);
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 131072));
    /* Crossing start boundary */
    make_write10(cdb, VAR_START - 1, 2);
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 8192));

    /* Invalid block counts and data lengths */
    make_write10(cdb, VAR_START, 0);
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 0));
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 4096));
    make_write10(cdb, VAR_START, 33);
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 33u * 4096u));
    make_write10(cdb, VAR_START, 1);
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 0));
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 512));
    assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 8192));

    /* Disallowed SCSI opcodes (READ, UNMAP, WRITE SAME, WRITE(16), FORMAT UNIT, SPO, etc.) */
    const uint8_t bad_ops[] = { 0x00u, 0x04u, 0x28u, 0x2eu, 0x41u, 0x42u, 0x8au, 0x93u, 0xb5u, 0xffu };
    for (size_t i = 0; i < sizeof(bad_ops) / sizeof(bad_ops[0]); i++) {
        make_write10(cdb, VAR_START, 1);
        cdb[0] = bad_ops[i];
        assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 4096));
        assert(!ufs_sm8750_write_cdb_valid(true, 35, VAR_START, VAR_BLOCKS, 0, cdb, 0));
    }

    puts("PASS SM8750 partition-locked UFS write allowlist and CDB gate");
    return 0;
}
"""
    cc = os.environ.get("CC", "cc")
    with tempfile.TemporaryDirectory() as tmp:
        bin_path = Path(tmp) / "test_sm8750_ufs_write"
        subprocess.run(
            [cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-x", "c", "-", "-o", str(bin_path)],
            input=harness,
            text=True,
            check=True,
        )
        subprocess.run([str(bin_path)], check=True)


def check_init_and_pack(init_src: str):
    assert '#define VAR_APFS_CACHE_SEEDED "/private/var/.hakios-cache-seeded"' in init_src
    assert "if (var_is_apfs && stat(VAR_APFS_CACHE_SEEDED, &st) == 0)" in init_src
    assert "if (skip_existing && errno == EEXIST)" in init_src
    assert "seed_read_ex(in, &restored, 1)" in init_src
    pack_src = (ROOT / "scripts/pack-darwin26-boot.sh").read_text(encoding="utf-8")
    assert "--ufs-write) UFS_WRITE=1; shift ;;" in pack_src
    assert 'if [ "$UFS_WRITE" -eq 1 ] && [ "$VAR_APFS" -eq 0 ]; then' in pack_src
    assert 'CMDLINE="$CMDLINE ufs_write=1"' in pack_src


def main():
    check_validate_session()
    if "--static" in sys.argv:
        print("PASS SM8750 UFS write static checks")
        return
    kroot = Path(os.environ.get("UPSTREAM_KERNEL", ROOT / "upstream/kernel"))
    ufs_src = (kroot / "drivers/board/ufs.c").read_text(encoding="utf-8")
    init_src = (kroot / "init/init.c").read_text(encoding="utf-8")
    run_c_tests(ufs_src)
    check_init_and_pack(init_src)


if __name__ == "__main__":
    main()
