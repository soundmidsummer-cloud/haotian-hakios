#!/usr/bin/env python3
"""Host regression tests for SM8750 dual-boot menu, FDT panel extraction, and
Qualcomm LUN 4 (sde) GPT A/B slot switching (kernel-0235).

Compiles the actual C functions extracted from:
  - upstream/kernel/drivers/board/ufs.c (LUN 4 GPT write gate, CRC32, Qualcomm
    A/B slot switch, boot_b tries_remaining refresh)
  - upstream/kernel/arch/arm64/boot/src/dualboot_menu.c (bootargs panel extractor)
with both GCC and Clang (-Wall -Wextra -Werror).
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
        "dualboot_menu=0",
        "dualboot_menu=1",
        "dualboot_keep_tries=1",
        "dualboot_switch_slot=a",
        "dualboot_switch_slot=b",
        "dualboot_switch_slot=other",
        "ufs_write=1 var_apfs=1 dualboot_menu=1",
    ):
        validate(good)
    for bad in (
        "dualboot_menu=2",
        "dualboot_menu=1 dualboot_menu=0",
        "dualboot_keep_tries=2",
        "dualboot_switch_slot=c",
        "dualboot_switch_slot=a dualboot_switch_slot=b",
    ):
        try:
            validate(bad)
        except ValueError:
            continue
        raise AssertionError(f"validate-session unexpectedly accepted: {bad!r}")


def extract(src: str, start: str, stop: str) -> str:
    i = src.index(start)
    j = src.index(stop, i)
    return src[i:j]


def run_c_tests(ufs_src: str, menu_src: str):
    gpt_c = extract(
        ufs_src,
        "#define UFS_SM8750_LUN4_GPT_ENT_BLKS",
        "static int\nufs_sm8750_query_attr_locked(",
    )
    panel_c = extract(
        menu_src,
        "static int\ndualboot_extract_panel_from_bootargs(",
        "static int\ndualboot_detect_panel_from_fdt(",
    )
    fb_c = extract(
        menu_src,
        "static const uint8_t db_font5x7[95][7]",
        "/* ---- SM8750 PMIC SPMI v7 read-only button reader",
    )

    harness = r"""
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

""" + gpt_c + "\n" + panel_c + "\n" + fb_c + r"""

static void set_entry(uint8_t *ent_buf, uint32_t idx, const char *name,
                      const uint8_t guid[16], uint64_t attrs) {
    uint8_t *e = ent_buf + (size_t)idx * 128u;
    memset(e, 0, 128u);
    memcpy(e, guid, 16u);
    ufs_sm8750_wr_le64(e + 32u, 100ULL + idx * 10ULL);
    ufs_sm8750_wr_le64(e + 40u, 109ULL + idx * 10ULL);
    ufs_sm8750_wr_le64(e + 48u, attrs);
    for (size_t i = 0; name[i] && i < 36u; i++) {
        e[56u + i * 2u] = (uint8_t)name[i];
        e[57u + i * 2u] = 0;
    }
}

static void init_gpt_hdr(uint8_t hdr[4096], uint64_t my_lba, uint64_t alt_lba,
                         uint64_t ent_lba, uint32_t num_entries,
                         const uint8_t ent[UFS_SM8750_LUN4_GPT_ENT_BYTES]) {
    memset(hdr, 0, 4096u);
    memcpy(hdr, "EFI PART", 8u);
    ufs_sm8750_wr_le32(hdr + 8u, 0x00010000u);
    ufs_sm8750_wr_le32(hdr + 12u, 92u);
    ufs_sm8750_wr_le64(hdr + 24u, my_lba);
    ufs_sm8750_wr_le64(hdr + 32u, alt_lba);
    ufs_sm8750_wr_le64(hdr + 40u, 6ULL);
    ufs_sm8750_wr_le64(hdr + 48u, 504824ULL);
    ufs_sm8750_wr_le64(hdr + 72u, ent_lba);
    ufs_sm8750_wr_le32(hdr + 80u, num_entries);
    ufs_sm8750_wr_le32(hdr + 84u, 128u);
    ufs_sm8750_qcom_gpt_rehash(hdr, ent, num_entries);
}

static void make_cdb(uint8_t cdb[16], uint8_t op, uint64_t lba, uint16_t nblks) {
    memset(cdb, 0, 16u);
    cdb[0] = op;
    cdb[2] = (uint8_t)(lba >> 24);
    cdb[3] = (uint8_t)(lba >> 16);
    cdb[4] = (uint8_t)(lba >> 8);
    cdb[5] = (uint8_t)lba;
    cdb[7] = (uint8_t)(nblks >> 8);
    cdb[8] = (uint8_t)nblks;
}

int main(void) {
    const uint64_t BAK_LBA = 504831ULL;
    const uint64_t BAK_ENT_LBA = 504825ULL; /* real Qualcomm SM8750 LUN4 layout (bak_lba - 6) */

    /* 1. Hardware LUN 4 GPT write gate tests */
    uint8_t cdb[16];
    make_cdb(cdb, 0x2au, 1ULL, 1u);
    assert(ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, 2ULL, 3u);
    assert(ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 3u * 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, BAK_ENT_LBA, 3u);
    assert(ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 3u * 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, BAK_LBA, 1u);
    assert(ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    memset(cdb, 0, 16u); cdb[0] = 0x35u;
    assert(ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 0u, BAK_LBA, BAK_ENT_LBA));

    /* Must reject: non-LUN4, LBA 0 (MBR), firmware/boot partition LBAs, crossing GPT end, wrong ops */
    make_cdb(cdb, 0x2au, 1ULL, 1u);
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(0u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(5u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, 0ULL, 1u);
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, 5ULL, 1u);
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, 140326ULL, 1u); /* boot_a start */
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, 385628ULL, 1u); /* boot_b start */
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, 2ULL, 4u); /* crosses past LBA 4 into LBA 5 */
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4u * 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x2au, BAK_ENT_LBA - 1ULL, 1u); /* last usable partition LBA */
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));
    make_cdb(cdb, 0x42u, 1ULL, 1u); /* UNMAP */
    assert(!ufs_sm8750_lun4_gpt_write_cdb_valid(4u, cdb, 4096u, BAK_LBA, BAK_ENT_LBA));

    /* 2. Synthetic Qualcomm SM8750 LUN 4 GPT A/B switch + tries refresh tests */
    static uint8_t pri_hdr[4096], bak_hdr[4096];
    static uint8_t pri_ent[UFS_SM8750_LUN4_GPT_ENT_BYTES], bak_ent[UFS_SM8750_LUN4_GPT_ENT_BYTES];
    memset(pri_ent, 0, sizeof(pri_ent));

    const uint8_t g_boot[16]  = {0x86,0x7f,0x11,0x20,0x85,0xe9,0x57,0x43,0xb9,0xee,0x37,0x4b,0xc1,0xd8,0x48,0x7d};
    const uint8_t g_inact[16] = {0xd4,0x6c,0x03,0x77,0xd5,0x03,0xbb,0x42,0x8e,0xd1,0x37,0xe5,0xa8,0x8b,0xaa,0x34};
    const uint8_t g_uefi[16]  = {0xcd,0xfd,0x0f,0x40,0xe0,0x22,0xe7,0x47,0x9a,0x23,0xf1,0x6e,0xd9,0x38,0x23,0x88};
    const uint8_t g_uefib[16] = {0x5b,0x4b,0x23,0x9f,0xfb,0x0e,0x13,0x43,0x8e,0x4c,0x0a,0xf1,0xf6,0x05,0x53,0x6b};
    const uint8_t g_idm_a[16] = {0xaa,0xbb,0xcc,0xdd,1,2,3,4,5,6,7,8,9,10,11,12};
    const uint8_t g_idm_b[16] = {0x11,0x22,0x33,0x44,1,2,3,4,5,6,7,8,9,10,11,12};

    set_entry(pri_ent, 0, "uefi_a",      g_uefi,  0x10ff000000000000ULL);
    set_entry(pri_ent, 1, "uefi_b",      g_uefib, 0x103b000000000000ULL);
    set_entry(pri_ent, 2, "boot_a",      g_boot,  0x0077000000000000ULL);
    set_entry(pri_ent, 3, "boot_b",      g_inact, 0x003a000000000000ULL);
    /* Non-A/B pair (priority == 0 on both -> must stay untouched!) */
    set_entry(pri_ent, 4, "idmanager_a", g_idm_a, 0x1004000000000000ULL);
    set_entry(pri_ent, 5, "idmanager_b", g_idm_b, 0x1000000000000000ULL);
    memcpy(bak_ent, pri_ent, sizeof(pri_ent));
    init_gpt_hdr(pri_hdr, 1ULL, BAK_LBA, 2ULL, 96u, pri_ent);
    init_gpt_hdr(bak_hdr, BAK_LBA, 1ULL, BAK_ENT_LBA, 96u, bak_ent);

    uint8_t tries = 0, succ = 0;
    assert(ufs_sm8750_qcom_gpt_active_slot(pri_ent, 96u, &tries, &succ) == 'a');
    assert(tries == 6u && succ == 1u);

    /* Switch _a -> _b */
    assert(ufs_sm8750_qcom_gpt_switch(pri_hdr, pri_ent, bak_hdr, bak_ent, 'b') == 0);
    assert(ufs_sm8750_qcom_gpt_active_slot(pri_ent, 96u, &tries, &succ) == 'b');
    assert(tries == 7u && succ == 0u);
    assert(memcmp(pri_ent + 0*128u, g_uefib, 16u) == 0);
    assert(memcmp(pri_ent + 1*128u, g_uefi,  16u) == 0);
    assert(memcmp(pri_ent + 2*128u, g_inact, 16u) == 0);
    assert(memcmp(pri_ent + 3*128u, g_boot,  16u) == 0);
    assert((ufs_sm8750_rd_le64(pri_ent + 0*128u + 48u) >> 48) == 0x10fbu);
    assert((ufs_sm8750_rd_le64(pri_ent + 1*128u + 48u) >> 48) == 0x103fu);
    assert((ufs_sm8750_rd_le64(pri_ent + 2*128u + 48u) >> 48) == 0x0073u);
    assert((ufs_sm8750_rd_le64(pri_ent + 3*128u + 48u) >> 48) == 0x003fu);
    /* idmanager_a/b untouched! */
    assert(memcmp(pri_ent + 4*128u, g_idm_a, 16u) == 0);
    assert((ufs_sm8750_rd_le64(pri_ent + 4*128u + 48u) >> 48) == 0x1004u);

    /* Simulate ABL decrementing boot_b tries from 7 -> 3 and test refresh_tries */
    assert(ufs_sm8750_qcom_gpt_refresh_tries(pri_hdr, pri_ent, bak_hdr, bak_ent, 'b') == 0); /* tries=7 -> no-op */
    ufs_sm8750_wr_le64(pri_ent + 3*128u + 48u, 0x001f000000000000ULL); /* tries=3 */
    memcpy(bak_ent, pri_ent, sizeof(pri_ent));
    ufs_sm8750_qcom_gpt_rehash(pri_hdr, pri_ent, 96u);
    ufs_sm8750_qcom_gpt_rehash(bak_hdr, bak_ent, 96u);
    assert(ufs_sm8750_qcom_gpt_refresh_tries(pri_hdr, pri_ent, bak_hdr, bak_ent, 'b') == 1);
    assert(ufs_sm8750_qcom_gpt_active_slot(pri_ent, 96u, &tries, &succ) == 'b' && tries == 7u);

    /* Switch back _b -> _a */
    assert(ufs_sm8750_qcom_gpt_switch(pri_hdr, pri_ent, bak_hdr, bak_ent, 'a') == 0);
    assert(ufs_sm8750_qcom_gpt_active_slot(pri_ent, 96u, &tries, &succ) == 'a');
    assert(memcmp(pri_ent + 2*128u, g_boot,  16u) == 0);
    assert(memcmp(pri_ent + 3*128u, g_inact, 16u) == 0);

    /* Corrupt CRC32 must be strictly refused */
    pri_hdr[20] ^= 0xffu;
    assert(ufs_sm8750_qcom_gpt_switch(pri_hdr, pri_ent, bak_hdr, bak_ent, 'b') < 0);

    /* 3. ABL FDT bootargs panel extraction */
    char panel[64];
    const char *ba = "console=ttyMSM0 msm_drm.dsi_display0=qcom,mdss_dsi_o2_42_02_0a_dsc_cmd:config0 androidboot.slot_suffix=_b";
    assert(dualboot_extract_panel_from_bootargs(ba, (uint32_t)strlen(ba), panel, sizeof(panel)) == 1);
    assert(strcmp(panel, "o2_42_02_0a_dsc_cmd") == 0);
    const char *ba2 = "console=ttyMSM0 no_panel_here=1";
    assert(dualboot_extract_panel_from_bootargs(ba2, (uint32_t)strlen(ba2), panel, sizeof(panel)) == 0);

    /* 4. Native GOP framebuffer menu rendering (1440x3200 BGRx) */
    const uint32_t W = 1440u, H = 3200u, STRIDE = W * 4u;
    uint8_t *fb0 = (uint8_t *)calloc(H, STRIDE);
    uint8_t *fb1 = (uint8_t *)calloc(H, STRIDE);
    assert(fb0 != NULL && fb1 != NULL);
    struct db_fb mfb0 = { fb0, W, H, STRIDE };
    struct db_fb mfb1 = { fb1, W, H, STRIDE };
    db_fb_render_menu(&mfb0, 0, 5, 0, NULL);
    db_fb_render_menu(&mfb1, 1, 5, 1, NULL);
    assert(memcmp(fb0, fb1, (size_t)H * STRIDE) != 0);
    db_fb_render_menu(&mfb1, 2, 0, 1, "Switching to Android & Rebooting...");
    uint32_t accent_hits = 0;
    for (size_t i = 0; i < (size_t)W * H; i++) {
        if (((uint32_t *)fb0)[i] == 0x0038BDF8U) accent_hits++;
    }
    assert(accent_hits > 10000u);
    free(fb0);
    free(fb1);

    puts("PASS SM8750 dual-boot LUN4 GPT gate, Qualcomm A/B switch, tries refresh, panel extractor, and GOP menu");
    return 0;
}
"""
    cc = os.environ.get("CC", "cc")
    with tempfile.TemporaryDirectory() as tmp:
        bin_path = Path(tmp) / "test_sm8750_dualboot"
        subprocess.run(
            [cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-x", "c", "-", "-o", str(bin_path)],
            input=harness,
            text=True,
            check=True,
        )
        subprocess.run([str(bin_path)], check=True)


def main():
    check_validate_session()
    sh = ROOT / "scripts/haotian-switch-slot.sh"
    assert sh.is_file(), "missing scripts/haotian-switch-slot.sh"
    subprocess.run(["sh", "-n", str(sh)], check=True)
    if "--static" in sys.argv:
        print("PASS SM8750 dual-boot static checks")
        return
    kroot = Path(os.environ.get("UPSTREAM_KERNEL", ROOT / "upstream/kernel"))
    ufs_src = (kroot / "drivers/board/ufs.c").read_text(encoding="utf-8")
    menu_src = (kroot / "arch/arm64/boot/src/dualboot_menu.c").read_text(encoding="utf-8")
    run_c_tests(ufs_src, menu_src)


if __name__ == "__main__":
    main()
