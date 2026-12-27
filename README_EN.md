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

See [the integration and RAM-only checklist](docs/OFFLINE.md) for `main` / `port/haotian-offline` (`170 kernel + 8 OpenCore = 178 patches`). Optional unverified variants (`bb=1` Route B, `gpu_reclaim=1`, `gpu_ib256=1`, iPhone 17 Pro Max IDNT) remain `PENDING_DEVICE_TEST`.

| Status | Observed on haotian (latest verified baseline: `16dde6e` / `kernel-0170..0171`, synced on `main` & `port/haotian-offline`) |
|---|---|
| ✅ Device tested | SpringBoard desktop (Metal 2, 0 panics), language/region switch recovery, Synaptics touch (`1439x3199 @ 125 Hz`), physical buttons, short-press screenshot (saved to Photos), long-press combo native Slide-to-Power-Off GUI, dual `CS35L43` speakers + `Reflection.m4r` ringtone (intact after calls), `CS40L26` native haptics, auto-brightness & slider, auto-rotation + BMP5 barometer (`998.192 hPa`), `ST21NFC@0x08` standby (zero touch regression), 2.4/5 GHz Wi-Fi (status bar icon & `5G` badge toggling verified), **dual-SIM independent QMI NAS pinning & Phone/SMS SIM picker** (`dsds: NAS report slot 1, control slot 1`, `MobilePhone sets voice_slot 1 -> 2`, `wms: confirmed SMS slot 2`, SIM 1/2 toggle handover clean, single-SIM Control Center display verified when SIM 1 or SIM 2 is disabled, About Front/Back SIM info normal, real QMI DMS baseband rev), **two-way VoLTE/VoNR voice call audio + in-call mute** (loud & clear RX+TX with **zero echo** reported by far end: `rx_done=2914 rx_bad=0 rx_peak=26657 tx_done=2583 tx_peak=32170 vol=100 tx_db=12 echo matched=252`, earpiece `12 dB` + `/ 2` mono mix, `voice_vol_to_q15` `50%=0 dB / 100%=+12 dB` with `10%` button step & 64-bit `voice_soft_limit_i16`; **mute via `kern.hakios.voice_mute` + `CXSetMutedCallAction` verified**: far end hears silence when muted and clear bidirectional audio on unmute), **Voice Memos recording/playback & post-hangup recovery**, fullscreen `InCallService` incoming call UI on both SIM1 & SIM2, Messages (`MobileSMS`) live SMS, **Control Center 2-row dual-SIM header & working Cellular Data toggle** (2 rows of signal bars + 2 carriers + row-1 `5G` without `4/4` overlap; Airplane Mode no longer tinted green; **`cellular-button` green, clickable, toggles cleanly without bounce-back**), **widget suppression & lower idle CPU use/temperature** (`GCWidgets`/`StocksWidget` exits eliminated, `pandora-sink` 34 services, `locationd` `SIGSEGV` loop eliminated via NULL `strlen` guard, idle SoC `41.1–43.8 °C`, `batt8750: SOC accepted`, 0 kernel faults) |
| 🟡 Partially working | **Control Center dismiss ghosting regression (`16dde6e`)**: resolved in `5eaf88e`, reappeared in `16dde6e` due to adding a 160 ms `scheduleRefresh()` on visible CC `layoutSubviews` passes plus `bar` host fallback. **Settings top-level `Cellular`** still displays `Off / 关闭` (`16dde6e` probes show `SwiftUI.ListCollectionViewCell` `acc="" els=[]`, `_CTServerConnectionGetCellularDataSettings` present, and unanswered `CoreTelephonyClient` `getInternetDataStatus*` / `getDataStatusBasic*` methods). **GNSS / Maps / Weather**: `com.apple.gpsd.plist` is admitted (`core=1`) and `locationd` `SIGSEGV` is gone, but `locationd` aborts with `signal 6` (`SIGABRT`) before launching `gpsd`, leaving Maps/Weather without a fix and adding foreground heat/jank; residual `STExtractionService` `ns=28 code=0x105` also fires occasionally |

See the [handoff](docs/HANDOFF.md) for `16dde6e` (`kernel-0170..0171`), archived log summaries, and the root causes of the 3 remaining items.

The [reference projects](README.md#references) report results for Xiaomi 15, REDMI K90, OnePlus Ace 5 Pro and RedMagic 10 Pro. Their results apply only to those devices.

Test SIM detection, network registration and mobile data in separate runs. Confirm that a new HTTPS request succeeds with Wi-Fi disabled before testing handover. Mobile data, calls and SMS may incur charges.

Temporary boot leaves the default data volume in RAM. Device firmware and the modem may still change persistent state. Stop on abnormal heat or repeated firmware resets. Closing the capture window does not stop the device. See [troubleshooting](docs/TROUBLESHOOTING.md) and redact device identifiers, network details and keys before sharing evidence.

See [NOTICE.md](NOTICE.md) for attribution and license details.
