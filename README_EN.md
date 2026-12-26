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

The repository now uses **`main` as its sole active branch** (legacy and feature branches including `haotian/dada-network` have been merged and retired). `origin/main` is `6d8ef39` (`kernel-0140` sensors / `kernel-0141` NFC); the **latest device-verified baseline is `dfa4c21`** (`kernel-0135`, H-171), and commits after it (`kernel-0136..0141`, userland audiomxd / sensors / GNSS / NFC) have no device-verified record yet. Patch count: 141 `kernel-*.patch` + 8 `opencore-*.patch` = 149. The `port/iphone17promax` branch (target Apple identity iPhone 17 Pro Max, real hardware still Xiaomi 15 Pro) keeps its layered product profile in [`product/iphone17promax.json`](product/iphone17promax.json) and its audit in [HAOTIAN_BASELINE_AUDIT.md](HAOTIAN_BASELINE_AUDIT.md), [REFERENCE_AUDIT_AND_DECISIONS.md](REFERENCE_AUDIT_AND_DECISIONS.md) and [IPHONE17PROMAX_MIGRATION_STATUS.md](IPHONE17PROMAX_MIGRATION_STATUS.md). See the [device results](README.md#tested) and [test records](PORT_STATUS.md) for full details.

| Status | Observed on haotian (`main` `dfa4c21` / `kernel-0135`, H-171 = latest device-verified baseline; later commits up to `6d8ef39` pending device test) |
|---|---|
| ✅ Device tested | SpringBoard desktop scrolling (Metal 2, 0 panics), language-change respring recovery & region-switch without freeze, touch, physical buttons, **short-press screenshot (saved to Photos)**, **long-press combo native Slide-to-Power-Off GUI** (native Face ID iPhone behavior confirmed by owner), dual `CS35L43` speakers + native `Reflection.m4r` ringtone (**intact after calls** on `dfa4c21`), `CS40L26` native haptics, ADSP GLINK runtime stability, auto-brightness & manual slider, `BQ27Z561` battery, 2.4 GHz & 5 GHz Wi-Fi (join & browsing), real QMI DMS baseband rev (`MPSS.DE.7.0.c5-00042-PAKALA...`), About Front SIM `Off` when disabled, **real DSDS Slot 2 5G web browsing & `10010` dialing** with Primary disabled, Messages (`MobileSMS`) live SMS, VoiceMemos recording & playback (**intact after calls** on `dfa4c21`) |
| 🟡 Partially working | **Dual-SIM UI/status polish**: `2bc1b89` (`kernel-0136`, 143 patches) adds QMI NAS `0x4D` NR5G TLV `0x4A` parsing, post-UIM `nas_rebind_pending` rebind, disabled Primary row cell-class/visibility fix, and Back SIM radio row — awaiting `kernel` CI & device retest. **Idle heat**: continuous ~70% busy on Prime cores (`timer reads trapped: 51k–95k/s`, `cap=0` pinned). **Phone two-way voice audio**: guarded off by default (`g_voice_audio_enable=0`) to keep speakers & VoiceMemos safe until full ACDB multi-SG + IMCL + MDSP voice architecture is built |

The [reference projects](README.md#references) report results for Xiaomi 15, REDMI K90, OnePlus Ace 5 Pro and RedMagic 10 Pro. Their results apply only to those devices.

Test SIM detection, network registration and mobile data in separate runs. Confirm that a new HTTPS request succeeds with Wi-Fi disabled before testing handover. Mobile data, calls and SMS may incur charges.

Temporary boot leaves the default data volume in RAM. Device firmware and the modem may still change persistent state. Stop on abnormal heat or repeated firmware resets. Closing the capture window does not stop the device. See [troubleshooting](docs/TROUBLESHOOTING.md) and redact device identifiers, network details and keys before sharing evidence.

See [NOTICE.md](NOTICE.md) for attribution and license details.
