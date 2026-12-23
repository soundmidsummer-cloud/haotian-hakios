# Xiaomi 15 Pro (`haotian`) vs OnePlus Ace 5 Pro (`pkr110`) Porting Audit & Roadmap

Reference repository: `Fcaing/hakios-pkr110-ios26` (HEAD `523fd89`, SM8750, iOS 26.6.2)  
Target repository: `soundmidsummer-cloud/haotian-hakios` branch `haotian/dada-network` (Xiaomi 15 Pro `haotian`, SM8750)

---

## 1. Strict Hardware Separation Table (`haotian` vs `pkr110`)

Every driver binding below is verified against Xiaomi 15 Pro's live `android.dts` (`uefi/logs/install_run/dump/dtb/android.dts`) and live Android `dumpsys`. **No OnePlus (`pkr110`) proprietary protocol, GPIO, I2C bus, or PMIC regulator is ported to `haotian`.**

| Subsystem | OnePlus Ace 5 Pro (`pkr110` — DO NOT COPY) | Xiaomi 15 Pro (`haotian` — VERIFIED) | Porting Action |
|---|---|---|---|
| **Display Panel** | `1264×2780` (logical `1290×2796`), corner-radius 55 | `1440×3200` native GOP/DPU | Keep `haotian` DPU/panel untouched; port only iOS-generic `com.apple.libEDR.plist` (`MinEDRScalingFactorLimit=1.0`). |
| **Wi-Fi 7 (`WCN7861`)** | `vdd-wlan-ant-share` = **`ldob8` (2800 mV)** | `vdd-wlan-ant-share` = **`ldok6` (1800–1860 mV)** (`android.dts` L9527/L42090); `l1-2-th-scale=2, val=0x96` (`0x40960000`, L27181) | Keep `haotian` `w_rails()` (`ldok6`) & GPIOs (`WLAN_EN=16`, `PERST#=102`) untouched. Port Peach v2 firmware fixes on top of `kernel-0097`: `etb_lp` QDSS default, `MODE_11AC_VHT160`, and `0x40960000` L1.2 threshold (`kernel-0100`). |
| **CPU/GPU Thermal & Idle** | SM8750 generic PSCI C4 (`0x4`, `560/686 us`), CL5 (`0x1000054`, `9144 us`), Prime `3514 MHz` cap, `adreno8_ifpc=1`, `640 MiB` GPU keep pool | Identical SM8750 PSCI idle states (`android.dts` L275–306: `0x230`/`0x2ae` C4 `0x4`, `0x23b8` CL5 `0x1000054`), Adreno 830 | **Ported (`kernel-0101` + `pack-darwin26-boot.sh`)**: `psci_idle=1 psci_cl5=1`, `scmi_prime_mhz=3514`, `GPU_KEPT_BYTES=640 MiB`, `adreno8_ifpc=1`, `com.apple.libEDR.plist`. |
| **ALS Auto-Brightness & IMU** | `gls6151 @ 0x31` on **GPIO16/17** (`SE12`), `stk6a2x @ 0x47` on **GPIO8/9** (`SE10`) — **FORBIDDEN on `haotian` (`GPIO16 = WLAN_EN`!)** | Live `dumpsys sensorservice`: **ams `TCS3720ALSPRX`** (ALS+Prox), **STMicro `lsm6dsv`** (Accel+Gyro), **AKM `ak0991x`** (Mag) behind **SM8750 ADSP SSC** (`IPCRTR` QMI `400/0x190`, `android.dts` L13755–13804; FastRPC `sensorspd` SMMU stream `0x1005`) | **Ported (`kernel-0103`)**: Wired SM8750 ADSP GLINK `IPCRTR` + QRTR -> `board/ssc.c` -> `hakios_als_report()` in `backlight.c`, plus `fastrpcglink-apps-dsp` with SM8750 stream `0x1005`. **Zero OnePlus I2C GPIOs.** |
| **Battery / Fuel Gauge** | Dual-cell **`BQ28Z610`** + OPLUS charger | Single-cell **`ti,bq27z561_master @ 0x55`** on `QUP1 SE5` (`i2c@a94000`, `SDA=GPIO52`, `SCL=GPIO53`, `charge-full-design=0x14b4`, `android.dts` L3113/L25395) + `PMIC_RTR_ADSP_APPS` (`android.dts` L13763) | **Ported (`kernel-0103` + `kernel-0104`)**: ADSP `PMIC_RTR_ADSP_APPS` `battmgr` + read-only Xiaomi `battery_sm8750.c` (`TI BQ27Z561 @ 0x55`, `GPIO52/53`) feeding `hakios_battery_report()` -> `BoardBattery.cpp`. |
| **Cellular Data (`IPA v5.5`)** | `AnnibaleBaseband` + `pdp_ip0` + `CommCenter` | `modem_sm8750.c` + `ipa.c` (`kernel-0098/0099`) + `cell.c` (`en1`) + `libhakios-cellular.dylib` (`dbc515b`) | **Enhanced (`kernel-0102`)**: On top of `dbc515b`'s 64-bit doorbells, `TRE_BEI` fix, EP/HOLB/QMAP-FC & SIM UI hooks, expanded IPA `modem_tx` (256) / `modem_rx` (128), `AGGR_TIME_TICKS=2`, batched RX doorbells, and 8-batch `net_thread` burst polling (`50/500/2000 us`). |
| **Messages (`MobileSMS`)** | `sandbox_blastdoor.h` + `pandora_sink` (`com.annibale.xpc-sink.plist`) | `sandbox_blastdoor.h` already present in `kern_minimac.c`, missing `pandora_sink` (causing `CKCoreChatController` `StatusKit` XPC reconnect hang -> blank white screen) | **Ported (`tools/pandora_sink.c` + `tools/mkxpc.c` + `pack-darwin26-boot.sh` + CI)**: Adaptive XPC sink for `com.apple.StatusKit.*`, `com.apple.aonsensed.*`, `com.apple.passd.*`. |
| **Audio Codec / Mic** | `WCD9395` (OnePlus reset GPIO & SoundWire map) | `qcom,wcd939x-i2c @ 0xe`, `reset-gpios = GPIO152 (0x98)`, `qcom,swr-mstr` (`android.dts` L7819/L25270/L33448) | **Not yet ported** (see Phase 2 roadmap below). Speakers (`CS35L43`) and haptics (`CS40L26A`) untouched. |
| **Bluetooth (`WCN7861`)** | `QUP2 SE14` UART | `QUP2 SE6` (`uart@898000`, H-141 verified) | Keep `haotian` `SE6` UART untouched; `BTServer` + A2DP SCO/AirPods pending Phase 2. |
| **Camera (`IMX906` etc.)** | OnePlus `IMX906`/`IMX355`/`IMX882` + OPLUS CCI/OIS | Xiaomi 15 Pro Leica optics (`OVX9000` / `JN5` / `IMX858`) | **Excluded** — completely different sensors/actuators/PMICs. |

---

## 2. Summary of Landed Changes in This Series (Layered Cleanly on Top of `dbc515b` / `kernel-0096..0099`)

1. **`patches/kernel-0100-wifi-sm8750-qdss-etblp-l12.patch` + `tools/ath12k-qdss.py` + `tools/mk-ath12k-haotian.sh`**
   - Defaults WCN7861 QDSS config to `amss20.bin`-safe `etb_lp` (`wifi_qdss=0`, eliminating `cause=101` RDDM on BW switches).
   - Adds `MODE_11AC_VHT160` support in `wmi.c`.
   - Aligns PCIe0 RC/EP L1.2 threshold (both initial link-up and post-hot-reset) to `haotian android.dts` (`0x40960000`).
2. **`patches/kernel-0101-sm8750-psci-idle-prime-cap-gpu-cool.patch` + `scripts/pack-darwin26-boot.sh`**
   - Ports SM8750 PSCI C4 (`0x00000004`) & cluster1 CL5 (`0x01000054`, OSI mode) idle (`psci_idle=1 psci_cl5=1`).
   - Caps SM8750 Prime cluster (`dom1`) at `3514 MHz` (`scmi_prime_mhz=3514`) to prevent 4.09+ GHz thermal spikes.
   - Raises `BoardGPU` keep pool `384 MiB -> 640 MiB`, enables `adreno8_ifpc=1` by default on Metal boots, and installs `com.apple.libEDR.plist` (`MinEDRScalingFactorLimit=1.0`).
3. **`patches/kernel-0102-ipa-ring-and-net-poll-speed.patch`**
   - Complements `dbc515b`'s `kernel-0098/0099` IPA v5.5 fixes by expanding `modem_tx` (256) / `modem_rx` (128) rings, lowering `AGGR_TIME_TICKS` to `2` (`200 us`), batching RX doorbells per poll, and adding 8-batch `net_thread` burst draining (`50/500/2000 us`).
4. **`tools/pandora_sink.c` + `tools/mkxpc.c` + `.github/workflows/kernel-macos.yml` + `scripts/pack-darwin26-boot.sh`**
   - Adds `/hakios/bin/pandora_sink` + `com.hakios.xpc-sink.plist` to break `StatusKit` / `aonsensed` / `passd` XPC reconnect storms that caused `MobileSMS` to hang blank white.
5. **`patches/kernel-0103-adsp-ssc-als-auto-brightness.patch`**
   - Wires SM8750 ADSP GLINK `"IPCRTR"` + QRTR -> `board/ssc.c` -> `hakios_als_report()` in `backlight.c` (auto-brightness via Xiaomi `TCS3720ALSPRX` + `lsm6dsv` IMU), `"fastrpcglink-apps-dsp"` (SM8750 stream `0x1005`), and `"PMIC_RTR_ADSP_APPS"` `battmgr`.
6. **`patches/kernel-0104-battery-sm8750-bq27z561.patch`**
   - Adds strictly read-only Xiaomi 15 Pro `TI BQ27Z561 @ 0x55` (`QUP1 SE5 GPIO52/53`) fuel gauge poller (`battery_sm8750=1`) feeding `BoardBattery.cpp`.

---

## 3. Phase 2 Roadmap (Remaining Unported Subsystems)

1. **Native Voice Calls & Real SMS (`CommCenter` + `AnnibaleBaseband` + `WCD9395` Mic)**
   - Currently `tools/mkxpc.c` denies `CommCenter` and `modem_sm8750.c` implements WDS/NAS/UIM data only.
   - Real native phone calls and SMS require:
     1. Porting the 22-service QMUX bridge (`AnnibaleBaseband` IOKit driver: QMI `Voice 0x09`, `WMS 0x05`, `UIM 0x0b`, `DMS 0x02`, `NAS 0x03`, `WDS 0x01`) on top of `modem_sm8750.c`'s MPSS QRTR + IPA `pdp_ip0`.
     2. Enabling `CommCenter` + `avconferenced` in `mkxpc.c` with `bb_compat` dylib shims.
     3. Porting **`WCD9395` microphone/earpiece path** using Xiaomi 15 Pro's verified `wcd939x_i2c@e` (`reset-gpios = GPIO152`) and `qcom,swr-mstr` (NOT OnePlus `pkr110` GPIOs).
2. **Bluetooth A2DP / AirPods (`BTServer` on `QUP2 SE6`)**
   - Un-deny `BTServer` + `bluetoothd` in `mkxpc.c` after wiring `bt_uart.c` (`QUP2 SE6 uart@898000`) to `IOBluetoothHostControllerUARTTransport` / `HakiosAudio` SCO/A2DP sink.
3. **GNSS (`QMI_LOC` + `redwood_gnssd`)**
   - Subscribe MPSS QMI `LOC` (`0x10`) over `modem_sm8750.c` QRTR and feed `locationd` via `liblocationd-silo.dylib`.
4. **Hardware Video Codec (`Iris VPU` + `vt_v2`) & USB Dual-CDC (`usbcdc`)**
   - Port SM8750 Iris VPU (`video_cc` + `vpu33`) and `DWC3` USB gadget (`usbcdc`) after verifying `haotian` USB-C PHY/TCPC bindings.
