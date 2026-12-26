# HakiOS for Xiaomi 15 Pro

[简体中文](README.md) · [Handoff](docs/HANDOFF.md) · [Documentation index](docs/README.md) · [Builds](https://github.com/soundmidsummer-cloud/haotian-hakios/actions)

This research port targets the **Xiaomi 15 Pro** (haotian, 2410DPN6CC), Snapdragon 8 Elite (SM8750) and Adreno 830. It pairs XNU 12377 arm64e with Darwin 26 / iOS 26.6.2 (23G90). The repository contains board descriptions, patches, user-space adaptations and host tools. [upstream.lock](upstream.lock) pins the source revisions.

> [!WARNING]
> A device test requires an unlocked bootloader, a recovery plan and a matching Darwin volume in GPT partition `darwin2` on UFS LUN 0. XNU exposes it as `/dev/ufs_darwin2`. See the [partition guide (Chinese)](docs/PARTITIONS.md) before making changes. Stop after host checks if the volume is absent. The project does not distribute the Apple system image, identity or vendor firmware. Never copy another phone’s partition numbers or slot selection.

## Choose a starting point

- **Host checks**. Follow the [source checks](docs/DEPLOY.md#source) on Linux or WSL2. Verify the patch series and the generated board description before touching hardware.
- **Build from main**. Run [kernel](.github/workflows/kernel-macos.yml) on main with arm64e. Download both the kernel and [AnnibaleMetal](.github/workflows/annibale-metal-macos.yml) artifacts from that run. Follow the [artifact and image checks](docs/DEPLOY.md#build). The OpenLaunchd test image cannot replace the Darwin system volume.
- **Existing P8 kit**. Run `8-Verify.cmd` before selecting a [test profile](docs/DEPLOY.md#windows). A complete P8 kit pairs a resident loader with separate XNUP payloads. Keep these files together.
- **Porting**. Check the [hardware matrix](HARDWARE_MATRIX.md) and [porting guide](docs/PORTING.md) before reusing code. Confirm each board-specific assumption on the target.

## Xiaomi 15 Pro hardware results

The repository now uses **`main` as its sole active branch** (legacy and feature branches including `haotian/dada-network` have been merged and retired). The **latest device-verified baseline is `423ff4b`** (`kernel-0142`, H-172); `main` carries 141 `kernel-*.patch` + 8 `opencore-*.patch` = 149 patches. The `port/iphone17promax` branch (target Apple identity iPhone 17 Pro Max, real hardware still Xiaomi 15 Pro) keeps its layered product profile in [`product/iphone17promax.json`](product/iphone17promax.json) and its audit in [HAOTIAN_BASELINE_AUDIT.md](HAOTIAN_BASELINE_AUDIT.md), [REFERENCE_AUDIT_AND_DECISIONS.md](REFERENCE_AUDIT_AND_DECISIONS.md) and [IPHONE17PROMAX_MIGRATION_STATUS.md](IPHONE17PROMAX_MIGRATION_STATUS.md); its patch series is 146 kernel + 8 opencore = 154 (Phase 2 product profile, Phase 3 memory window switch off by default, Phase 4 GPU cache key / `gpu_reclaim` / `gpu_ib256` off by default). See the [device results](README.md#tested) and [test records](PORT_STATUS.md) for full details.

| Status | Observed on haotian (H-172 baseline `423ff4b` with H-174 results from `5dc3ccb`) |
|---|---|
| ✅ Device tested | SpringBoard desktop (Metal 2, 0 panics), language/region switch recovery, Synaptics touch (`1439x3199 @ 125 Hz`), physical buttons, short-press screenshot (saved to Photos), long-press combo native Slide-to-Power-Off GUI, dual `CS35L43` speakers + `Reflection.m4r` ringtone (intact after calls), `CS40L26` native haptics, auto-brightness & slider, auto-rotation + BMP5 barometer (`998.192 hPa`), `ST21NFC@0x08` standby (zero touch regression), 2.4/5 GHz Wi-Fi, 5G NR & DSDS Slot 2 browsing/`10010` dialing, real QMI DMS baseband rev (`MPSS.DE.7.0.c5-00042-PAKALA...`), Messages (`MobileSMS`) live SMS, Voice Memos recording and playback (harsh audio reported), **lower idle CPU use and temperature** (`1.70 s/10s` total CPU, `launchd[1]` `7–8 ms/10s`, `audiomxd` `0–25 ms/10s`, `timer reads trapped` `2.0–2.6k/s` `parked now`, idle SoC `38.0 °C`), **Control Center aligned & smooth** (`libhakios-chrono.dylib`, 0 `ScreenTimeWidgetExtension` `0x3e9` SIGKILLs), **fullscreen `InCallService` incoming call UI confirmed on BOTH SIM1 & SIM2** |
| 🟡 Partially working | **Status bar and battery** — H-174 restored the 5G badge after Wi-Fi disconnect. The battery icon returned, but the owner saw a false low-charge warning. The status data changed from 89% to 0% and back to 89%. The H-175 driver requires confirmation across polling cycles and awaits device testing. **Control Center** shows only the secondary line, a grey cellular button and no battery percentage despite both SIMs being enabled. **GNSS/Maps**: `locationd` still hits `SIGSEGV` loop (`pc 2ae009e04 far 0`). **Two-way voice audio**: guarded off by default (`g_voice_audio_enable=0`); real Android ACDB files archived locally for follow-up |

See the [handoff](docs/HANDOFF.md) for `d3f6ada` (kernel-0145), the battery and connectivity changes, and the remaining Maps and call audio tests.

The [reference projects](README.md#references) report results for Xiaomi 15, REDMI K90, OnePlus Ace 5 Pro and RedMagic 10 Pro. Their results apply only to those devices.

Test SIM detection, network registration and mobile data in separate runs. Confirm that a new HTTPS request succeeds with Wi-Fi disabled before testing handover. Mobile data, calls and SMS may incur charges.

Temporary boot leaves the default data volume in RAM. Device firmware and the modem may still change persistent state. Stop on abnormal heat or repeated firmware resets. Closing the capture window does not stop the device. See [troubleshooting](docs/TROUBLESHOOTING.md) and redact device identifiers, network details and keys before sharing evidence.

See [NOTICE.md](NOTICE.md) for attribution and license details.
