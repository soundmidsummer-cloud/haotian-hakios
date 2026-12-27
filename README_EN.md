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

See [the integration and RAM-only checklist](docs/OFFLINE.md) for `main` / `port/haotian-offline` (`165 kernel + 8 OpenCore = 173 patches`). Optional unverified variants (`bb=1` Route B, `gpu_reclaim=1`, `gpu_ib256=1`, iPhone 17 Pro Max IDNT) remain `PENDING_DEVICE_TEST`.

| Status | Observed on haotian (latest verified baseline: `063ffc2` / `kernel-0166`, synced on `main` & `port/haotian-offline`) |
|---|---|
| ✅ Device tested | SpringBoard desktop (Metal 2, 0 panics), language/region switch recovery, Synaptics touch (`1439x3199 @ 125 Hz`), physical buttons, short-press screenshot (saved to Photos), long-press combo native Slide-to-Power-Off GUI, dual `CS35L43` speakers + `Reflection.m4r` ringtone (intact after calls), `CS40L26` native haptics, auto-brightness & slider, auto-rotation + BMP5 barometer (`998.192 hPa`), `ST21NFC@0x08` standby (zero touch regression), 2.4/5 GHz Wi-Fi (status bar icon & `5G` badge toggling verified), **dual-SIM independent QMI NAS2** (both `NAS:` and `NAS[sub1]:` registered `中国联通 (460-1)` NR `-96..-80 dBm` 4 bars, status bar **4+4 signal bars + `5G`**, About Front/Back SIM info normal, real QMI DMS baseband rev), **two-way VoLTE/VoNR voice call audio** (`d602905` `kernel-0165` 4/4 calls across SIM1 & SIM2, EVS 16 kHz & 8 kHz, earpiece + speaker, no 20 s drop; `063ffc2` `kernel-0166` default-on `g_voice_audio_enable=1`, ~60 s call `rx_done=3588 rx_bad=0 rx_peak=23513 tx_done=3046 tx_peak=3253`), **in-call hardware Volume +/- press & hold** (`kern.hakios.voice_volume`, smooth slew + `±26000` soft limiter, zero clicks/clipping), **Voice Memos recording/playback & post-hangup recovery**, fullscreen `InCallService` incoming call UI on both SIM1 & SIM2, Messages (`MobileSMS`) live SMS, **lower idle CPU use and temperature** (`scmi_scene=1 th_ladder=1 adreno8_early=1 net_idle=1 wifi_quiet=1`: idle battery `37.5 °C` / `-499..-692 mA`, idle SoC `46.5–46.9 °C` zero throttling, `timer reads trapped 747–791 /s`, 0 kernel faults) |
| 🟡 Partially working | **Settings top-level `Cellular`** still displays `Off >` (while opening it shows `Primary >` and both SIMs `On >`). **Control Center** now displays `4 bars 中国联通` and `80%` battery percentage cleanly, but the expanded Connectivity `Cellular Data` button remains greyed out and only 1 carrier line is shown. **Phone & Messages** cannot yet select SIM 1 vs SIM 2 when dialing/texting. **Load temperature** still rises under active use (residual `STExtractionService` 12×, `locationd` 8× `SIGSEGV`, `GCWidgets` 5×, `StocksWidget` 3×). **GNSS/Maps**: `locationd` still hits `SIGSEGV` loop |

See the [handoff](docs/HANDOFF.md) for `063ffc2` (`kernel-0166`), the archived log summary, and the 4 remaining open items.

The [reference projects](README.md#references) report results for Xiaomi 15, REDMI K90, OnePlus Ace 5 Pro and RedMagic 10 Pro. Their results apply only to those devices.

Test SIM detection, network registration and mobile data in separate runs. Confirm that a new HTTPS request succeeds with Wi-Fi disabled before testing handover. Mobile data, calls and SMS may incur charges.

Temporary boot leaves the default data volume in RAM. Device firmware and the modem may still change persistent state. Stop on abnormal heat or repeated firmware resets. Closing the capture window does not stop the device. See [troubleshooting](docs/TROUBLESHOOTING.md) and redact device identifiers, network details and keys before sharing evidence.

See [NOTICE.md](NOTICE.md) for attribution and license details.
