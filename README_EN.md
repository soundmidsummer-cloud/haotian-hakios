# HakiOS for Xiaomi 15 Pro

[简体中文](README.md) · [Documentation index](docs/README.md) · [Builds](https://github.com/soundmidsummer-cloud/haotian-hakios/actions)

This research port targets the **Xiaomi 15 Pro** (haotian, 2410DPN6CC), Snapdragon 8 Elite (SM8750) and Adreno 830. It pairs XNU 12377 arm64e with Darwin 26 / iOS 26.6.2 (23G90). The repository contains board descriptions, patches, user-space adaptations and host tools. [upstream.lock](upstream.lock) pins the source revisions.

> [!WARNING]
> A device test requires an unlocked bootloader, a recovery plan and a matching Darwin volume in GPT partition `darwin2` on UFS LUN 0. XNU exposes it as `/dev/ufs_darwin2`. See the [partition guide (Chinese)](docs/PARTITIONS.md) before making changes. Stop after host checks if the volume is absent. The project does not distribute the Apple system image, identity or vendor firmware. Never copy another phone’s partition numbers or slot selection.

## Choose a starting point

- **Host checks**. Follow the [source checks](docs/DEPLOY.md#source) on Linux or WSL2. Verify the patch series and the generated board description before touching hardware.
- **Build from main**. Run [kernel](.github/workflows/kernel-macos.yml) on main with arm64e. Download both the kernel and [AnnibaleMetal](.github/workflows/annibale-metal-macos.yml) artifacts from that run. Follow the [artifact and image checks](docs/DEPLOY.md#build). The OpenLaunchd test image cannot replace the Darwin system volume.
- **Existing P8 kit**. Run `8-Verify.cmd` before selecting a [test profile](docs/DEPLOY.md#windows). A complete P8 kit pairs a resident loader with separate XNUP payloads. Keep these files together.
- **Porting**. Check the [hardware matrix](HARDWARE_MATRIX.md) and [porting guide](docs/PORTING.md) before reusing code. Confirm each board-specific assumption on the target.

## Xiaomi 15 Pro hardware results

The repository now uses **`main` as its sole active branch** (legacy and feature branches including `haotian/dada-network` have been merged and retired). See the [device results](README.md#tested) and [test records](PORT_STATUS.md) for full details.

| Status | Observed on haotian (`main` `1f83aaf`, CI `51714903562`, H-168) |
|---|---|
| ✅ Device tested | SpringBoard desktop scrolling (Metal 2, 0 panics), touch, physical buttons, dual `CS35L43` speakers (ringtone routing still pending), `CS40L26` native haptics, ADSP GLINK runtime stability (`32,620+` SSC reports, 0 freezes), auto-brightness and Control Center manual brightness slider, `BQ27Z561` battery & thermal (`52.3–54.9°C`), 2.4 GHz & 5 GHz Wi-Fi (H-167), dual-SIM 5G NR registration & fast pure 5G data (~`80.2 MB`, 0 IPA/GSI errors, 0 MPSS crashes; status bar `5G` badge can hide while data stays active) |
| 🟡 Partially working | **Phone calls (VoNR/VoLTE)** connect outbound and inbound signaling (`mode=8`, `state=3`) without dropping signal or crashing the modem; call UI collapses to Dynamic Island / `InCallService` is killed, ringtone is silent, and ADSP modem-voice audio path is not yet bridged |
| ⚠️ Known issues | **Messages (`MobileSMS`)** opens white because `imagent` receives SMS via `/dev/hakios-sms` and then deadlocks on a synchronous `ApplePushService` XPC call toward absent `apsd`; **VoiceMemos** stops immediately after `AVAssetWriter` without `Codec StartIO`, and kernel `mic8750` 6-ch self-capture remains full-scale saturated (`32768`) |

The [reference projects](README.md#references) report results for Xiaomi 15, REDMI K90, OnePlus Ace 5 Pro and RedMagic 10 Pro. Their results apply only to those devices.

Test SIM detection, network registration and mobile data in separate runs. Confirm that a new HTTPS request succeeds with Wi-Fi disabled before testing handover. Mobile data, calls and SMS may incur charges.

Temporary boot leaves the default data volume in RAM. Device firmware and the modem may still change persistent state. Stop on abnormal heat or repeated firmware resets. Closing the capture window does not stop the device. See [troubleshooting](docs/TROUBLESHOOTING.md) and redact device identifiers, network details and keys before sharing evidence.

See [NOTICE.md](NOTICE.md) for attribution and license details.
