# boot/ — unified boot-chain modules

This directory holds the engineering glue for the boot chain that the repository
already boots on the Xiaomi 15 Pro (`haotian`, SM8750, Adreno 830):

```
ABL (fastboot boot / boot_a dual boot)
  → OpenDuet UEFI      (xnu-opencore stack for the stable path; xnu-uefi module at uefi/)
  → XNULoader          (arch/arm64/boot of the pinned hakios-xnu-kernel; module below)
  → XNU 12377 arm64e   (mach.development.bcm2837, built from the pinned kernel + patches/*.patch)
  → Darwin             (launchd / OpenLaunchd + root.img, darwin26-arm64e userland)
```

Nothing in this directory re-implements firmware or loader code. The sources stay
where their upstreams keep them; this repository tracks the pins, the build adapters,
the board package (`board.dts`, `soc.dtsi`, adapted to `haotian`/SM8750 — never K90's
`annibale` values) and the interface tests.

| Module | Source of truth | Build adapter | Output |
| --- | --- | --- | --- |
| XNULoader | `upstream/kernel/arch/arm64/boot/` (pin `[kernel]`; alias `[xnuloader]` in `upstream.lock`) | [`xnuloader/build.sh`](xnuloader/build.sh) | `loader.efi`, `loader.sha256`, `loader.build.json` |
| UEFI loader (provided, ADB mode) | `uefi/repo/arch/arm64/boot/` (`xnu-uefi@v0.8.0` pin `[uefi]`) + [`uefi-loader/haotian-multicore.patch`](uefi-loader/haotian-multicore.patch) | [`uefi-loader/build.sh`](uefi-loader/build.sh) | `loader.efi` (ADB/resident, 258,048 B `8504f428…`), `loader.sha256`, `loader.build.json` |
| UEFI (provided) | `uefi/repo/boot/opencore/` = `oosexgang/xnu-uefi@v0.8.0` + `uefi/patches/` | [`../uefi/build.sh`](../uefi/build.sh) | `OpenDuet.fd`, `uefi.sha256`, `uefi.build.json` |
| UEFI (stable path) | `upstream/bootloader/` = `oosexgang/xnu-opencore@4a434f86` + `patches/opencore-*.patch` | existing `OcDuetLib.build` step in `kernel-macos.yml` | `OpenDuet.bin` (unchanged; packed by `fetch-ci-and-pack.sh` / `pack-darwin26-boot.sh`) |
| XNU | `upstream/kernel/` + `patches/kernel-*.patch` | existing `kernel/build.sh` step | `mach.development.bcm2837` |

## Boundaries that are deliberately fixed

- **Stable device path is unchanged.** `patches/kernel-*.patch`, `patches/opencore-*.patch`,
  `fetch-ci-and-pack.sh`, `pack-darwin26-boot.sh` and `boot-now.sh` keep working on the same
  artifacts and the same `upstream/bootloader` (`xnu-opencore`) build of `OpenDuet.bin`.
- **The provided UEFI is preserved, not rewritten.** Its source snapshot lives in `uefi/repo`,
  its exact upstream pin and local patch series are recorded in `upstream.lock [uefi]` and
  `uefi/patches/`, and its compiled outputs (kits + `OpenDuet*.fd` + evidence logs) stay in
  `uefi/build/` and `uefi/logs/`.
- **XNULoader is not copied into this repository.** `boot/xnuloader/build.sh` builds the
  loader in `upstream/kernel/arch/arm64/boot/` at the locked SHA, with the haotian payload
  base `0xB9000000` / max `0x04000000` (not K90's `0xF0000000` / `0x03700000`, not QEMU's
  defaults).
- **Interface contract and tests:** [`docs/BOOT_CHAIN_INTERFACE.md`](../docs/BOOT_CHAIN_INTERFACE.md),
  `scripts/test-boot-interface.py`, `scripts/qemu_boot_test.py`, `scripts/pack_boot_payload.py`.
