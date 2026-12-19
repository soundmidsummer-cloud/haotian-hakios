from pathlib import Path

p = Path('E:/uefi/DEVICE_VERIFICATION.md')
s = p.read_text(encoding='utf-8')
s = s.replace('4. 自动重启进入 UEFI（诊断版）后采集：', '3. 自动重启进入 UEFI（诊断版）后采集：', 1)
p.write_text(s, encoding='utf-8')

mem = Path('E:/uefi/.workbuddy/memory/2026-12-19.md')
note = ("\n- ROUND 6 (19:22): implemented install-for-split-GKI + diag mode per user: "
        "(1) OcRecoveryLib.place_of returns Place('boot', boot_a) when recovery head kernel_size==0; OpenCore runs target='boot' "
        "(backup boot_a -> compose(OpenPick, stock, OpenDuet) -> write/verify/restore -> clear misc); test_recovery updated (75 tests OK). "
        "(2) Sm8750Usb.h compile-time SM8750_USB_DIAG (default 0): before bringup forces GDSC off (SW_COLLAPSE + clear RETAIN_FF, poll POWER_DOWN) "
        "and repeater EN_CTL1=0 via SPMI, logs DIAG forcing/forced off; harness passes normal and -DSM8750_USB_DIAG=1. "
        "(3) Built kits from LF copies /tmp/kitrepo_boot and /tmp/kitrepo_diag: "
        "build/Darwin-OpenCore-TWRP-sm8750-install-boot.zip 26,771,347 B sha256 e26f61c7daafc970861718728ee00f6da7113142a8572d9b6dbdf5431ed07a12 (OpenDuet e034f7da..., 0 DIAG strings); "
        "build/Darwin-OpenCore-TWRP-sm8750-install-diag.zip 26,771,642 B sha256 358c782df386891f6997bcb965badb1dc2bb1d9d0e8befe8524e4b5721606bd1 (OpenDuet 5734db71..., 3 DIAG strings); "
        "share OpenPick a940f294... with bootmonitor.bootmode. Build log logs/kit_build_install_boot_diag.txt; tests logs/build_tests_install.txt. "
        "Offline sim tools/sim_install_boot.py: for_place boot on current dual boot + kit prebuilt diag OpenDuet -> 100,663,296 B, Android kernel byte-identical, DIAG strings present. "
        "NOT DEVICE-TESTED. NOTE to enter TWRP now must restore stock boot_a first (fastboot flash boot_a logs/install_run/boot_a_twrp_backup.img; recovery_a is still TWRP) because dual boot boot_a routes recovery to UEFI. "
        "Docs: DEVICE_VERIFICATION section 12 (precondition + 12.1-12.4), README, PORT_STATUS, BUILD_RECORD 2.6, EVIDENCE_LEDGER E-24/E-25, DESIGN 13, repo TWRP.md/README/update-binary.\n")
with mem.open('a', encoding='utf-8') as f:
    f.write(note)
print('done')
