# HARDWARE_MATRIX — Xiaomi 15 Pro (`haotian` / `2410DPN6CC`) 硬件适配矩阵

> **数据来源分级**：
> - **[真机实证]**：直接从 `$SERIAL` 真机 ADB / `/sys/firmware/fdt` / `/proc/iomem` / 屏幕实拍读取（见 [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md) H-01..H-85）。
> - **[同版 DTBO 实证]**：从 `haotian` 原厂预编译包 `Sun_v2_SoC.dtb` + `dtbo.img`（`model = "Qualcomm Technologies, Inc. Haotian based on SM8750"`, `board-id = 0x40008`）反编译提取（H-88），待你回传本机 `haotian.fdt` 时做自动 1:1 复核。

## 1. 芯片与核心拓扑

| 硬件单元 | 物理地址 / 标识 | 关键参数 / 中断 / 约束 | 证据等级 |
|---|---|---|---|
| **SoC / 平台** | `SM8750` (`sun`), `msm-id = 0x100026a, 0x20000`, `board-id = 0x40008` | Snapdragon 8 Elite (Pakala/Sun v2) | [真机实证] H-01, H-02 |
| **CPU 集群 0 (Oryon-M)** | MPIDR `0x000, 0x100, 0x200, 0x300, 0x400, 0x500` | 6 核，`capacity-dmips-mhz = 1792`，`small-cores = 0x3f` (`'E'`)；支持原生 ARMv9 PAC (QARMA3 + FEAT_FPAC, `ID_AA64ISAR2_EL1.APA3/GPA3`) | [真机实证] H-09, H-81, H-142 |
| **CPU 集群 1 (Oryon-L)** | MPIDR `0x10000, 0x10100` (`Aff2 = 1`) | 2 核超大核，`capacity-dmips-mhz = 1894` (`'P'`)；支持原生 ARMv9 PAC (QARMA3 + FEAT_FPAC)，经 `secondary_cpu_entry` + `PSCI_VERSION` SMC 锁存同步 5 组 PAC 密钥 | [真机实证] H-09, H-81, H-142 |
| **PSCI** | `arm,psci-1.0`, `method = "smc"` | `AFFINITY_INFO` 在 `0x600/0x700` 返回负数，`0x10000/0x10100` 有效 | [真机实证] H-08, H-81 |
| **GICv3** | `dist = 0x16000000` (`0x10000`), `redist = 0x16080000` (`0x200000`) | `redistributor-stride = 0x40000` (256 KiB × 8) | [真机实证] H-06 |
| **PDC 中断控制器** | `0x0b220000` (`0x10000`), `0x164400f0` (`0x64`) | `qcom,sun-pdc` | [真机实证] H-68 |
| **Arch Timer** | `0x16800000` (`0x1000`) | `19,200,000 Hz` (`0x124F800`) | [真机实证] H-07 |
| **SoC I/O 窗口** | `io-base = 0x00100000`, `io-size = 0x7FF00000` | 覆盖 `0x00100000..0x80000000` 全部 331 个外设节点 | [真机实证+派生] H-19, H-79 |

## 2. 内存映射与关键保留区 (`DRAM Base = 0x80000000`, 16 GiB)

| 区域名称 | 物理起始地址 | 大小 | 用途与安全边界 | 证据等级 |
|---|---|---|---|---|
| `xbl_dtlog_region` | `0x81A00000` | `0x00040000` | XBL 设备树日志 (`no-map`) | [同版 DTBO 实证] H-88 |
| `aop_image_region` | `0x81C00000` | `0x00060000` | AOP 固件区 (`no-map`) | [同版 DTBO 实证] H-88 |
| `aop_cmd_db_region` | `0x81C60000` | `0x00020000` | RPMh Command DB (`qcom,cmd-db`, 只读查询) | [同版 DTBO 实证] H-88 |
| `smem_region` | `0x81D00000` | `0x00200000` | Qualcomm SMEM (`hwlocks = <&tcsr_mutex 3>`) | [同版 DTBO 实证] H-88 |
| `gpu_microcode_region` | `0x9B09A000` | `0x00002000` | Adreno 830 `zap-shader` 安全装载区（PAS 13） | [真机实证] H-16, H-88 |
| **OpenCore `PayloadBase`** | **`0xB9000000`** | **`0x04000000` (64 MiB)** | 位于 `/proc/iomem` `0xB8200000..0xC07FFFFF` (134 MiB 空闲 RAM) | [真机实证] H-24, H-81 |
| `trust_ui_vm_region` | `0xF3800000` | `0x05000000` | **禁止使用默认 `0xF0000000` (64 MiB 窗口会越界踩入此保留区)** | [真机实证] H-24 |
| **`splash_region` (GOP FB)** | **`0xFC800000`** | **`0x02B00000` (43 MiB)** | **真机 GOP 帧缓冲**：`1440×3200×4` = 18.43 MiB | [真机实证] H-13, H-77, H-81 |
| 高地址空闲大块 RAM | `0x8C0000000` | `0x33E000000` (~13 GiB) | loader 实测分配 XNU 物理窗口 `0x8C0000000..0x8DF000000` | [真机实证] H-81 |

## 3. 时钟、电源、引脚与外设寄存器矩阵

| 子系统 | 控制器 / 芯片 | 寄存器基址 / 偏移 / 连接参数 | 关联固件 (`SHA-256` / 路径) | 证据等级 |
|---|---|---|---|---|
| **GCC** | `qcom,sm8750-gcc` | `0x00100000`；`GCC_DISP_AHB_CLK` CBCR = `+0x27004` | — | [真机+Linux 主线] H-19, H-65 |
| **DISPCC** | `qcom,sm8750-dispcc` | `0x0AF00000`；`mdss_gdsc` = `+0x9000` (`POLL_CFG_GDSCR \| HW_CTRL`，`CFG_GDSCR = +0x9004` bit 16)；`mdss_ahb_cbcr` = `+0x80b0` | — | [真机+Linux 主线] H-18, H-65, H-113 |
| **MDSS / DSI0** | DPU + DSI CMD 面板 | `mdp = 0x0AE00000`, `intf1 = 0x0AE36000`, `dsi0 = 0x0AE94000`（真机实测 **DSI v2.9 `0x20090000`, `ctrl 0x1f5`**）；面板 `qcom,mdss_dsi_o2_42_02_0a_dsc_cmd` (`1440×3200@120Hz`, DCS `0x51` 2 字节 MSB-first `15..0x3fff`, init `614`) | — | [真机实证] H-11, H-12, H-17, H-110 |
| **主芯片 TLMM** | `qcom,sun-tlmm` | 节点 `0x0F000000` (`0x202000`, `phandle = 0x27`)，**GPIO 0 = `0x0F100000`**（每引脚 `0x1000`）；保留禁碰 GPIO：`36..39, 48..51, 74` | — | [真机实证+Linux 主线] H-86, H-112 |
| **LPASS LPI TLMM** | `qcom,lpi-pinctrl` | `0x07760000`（需 `lpass_core_hw_vote`，仅音频子系统使用） | — | [真机实证] H-86, H-112 |
| **SPMI PMIC Arbiter** | v7 双总线（仅 Bus 0 启用） | 真机实测 **`0x70020000`, 896 通道**；`core = 0x0C400000`, `cnfg(bus0) = 0x0C42D000`, `obsrvr = 0x0C440000`, `chnls = 0x0C500000`, `intr = 0x0C4C0000` | — | [真机实证] H-15, H-95..H-97 |
| **PMIC 按键 & RTC** | `PMK8550@0`, `PM8550` | `pon = 0x013` (ch501, `0x01/0x01`), `vol_up = 0x18d` (ch618, `0x10/0x13`), `rtc = 0x061` (`pmk8550@0:6100`) | — | [真机实证] H-15, H-95..H-97 |
| **CPUCP SCMI** | `qcom,cpucp-v2` + `arm,scmi` | `shmem(tx) = 0x17B4E000` (`0x200`), `mbox_tx = 0x17830000` (`+0x100` 双字门铃)；真机实测 **SCMI 4.0, 2 域**（`3532800 kHz @ L17` / `4089600 kHz @ L15`, `set limits 0`） | `cpucp.img` (XBL 加载) | [真机实证] H-88, H-100..H-104 |
| **RPMh** | `apps_rsc` (`drv-2`) | `rsc = 0x16520000`, `tcs-offset = 0xD00`, `tcs-distance = 0x2A0`；DDR/LLCC BCM: `MC4` / `SH5` | — | [真机实证] H-88, H-112 |
| **TSENS 温控** | `qcom,tsens-v2` ×4 | `0x0C228000`, `0x0C229000`, `0x0C22A000`, `0x0C22B000`（真机实测 35–40 °C 稳态） | — | [真机实证] H-15, H-102 |
| **触控 (`Synaptics S3910P`)** | `synaptics,tcm-spi` | Wrapper 1 `0x00AC0000`, **SPI SE0 `0x00A80000`** (`15 MHz`, mode 0)；GCC 时钟 `m_ahb=0x23140`, `s_ahb=0x23144`, `s0=0x18004`, `vote=0x52008 <18..22>`；MISO/MOSI/CLK/CS = `gpio32..35` (mux 1), `reset = gpio161`, `irq = gpio162` (low), `iovdd = ldob12` (1.8V RPMh), **`avdd = SoC TLMM gpio114`** (`phandle 0x27`, active-high) | `synaptics_spi_haotian.img` | [真机实证+Linux 主线] H-88, H-112 |
| **UFS 4.0** | `ufshc@1d84000` + **三星 `KLUFG4NHHB-F0G1` rev `1700`** | `ufs_mem = 0x01D84000` (`VER=0x400, HW=0x60010000`), `phy = 0x01D80000` (`sm8750-qmp-ufs-phy`), `UFS_RESET = Pin 215` (`0x0F1E2004/0x0F1E3000`), `tcsr_clkref = 0x0F205008`, `mem_phy_gdsc = 0x0019E000`, RPMh `ldob17(2.5V)/ldod1/smpi7/ldoi2`；LUN 0 `128,635,904 × 4096 B`（**490 GiB** / 512 GB，64 项 GPT 分区） | — | [真机实证] H-15, H-129..H-132 |
| **USB 2.0 / 3.x** | `dwc3@a600000` | `dwc3 = 0x0A600000` (`0xD93C`), `hsphy = 0x088E3000`, `ssphy = 0x088E8000`, PMIH010x `eusb2-repeater@fd00`（slave 7）；`tcsr_clkref = 0x0F206008` bit0，`QUSB2PHY_PRIM_BCR = 0x00112000` bit0 | — | [真机实证] H-51, H-64；OpenDuet USB2 设备栈 = `opencore-0008`（已实现/已编译/主机自测，未上机；`docs/USB_DEVICE_STACK.md`） |
| **Apps SMMU** | `apps-smmu@15000000` | `0x15000000` (`scr0=0x240406, smrg=127, cb=83`)；UFS SID `0x60` -> `smr[0]` CB0 (`M=0` 直通)；`audio-stream = <0x1001 0x80>`, `camera-stream = <0x1c00 0x0>` | — | [真机实证] H-15, H-88, H-129..H-130 |
| **GPU (`Adreno 830`)** | `gen80000` (`0x44050001`, **`speed_bin=232`**, `12 MiB GMEM`, `160..832 MHz` DCVS, `HBB=16`) | `gpu = 0x03D00000` (`0x40000`), `gmu = 0x03D37000` (`0x68000`), `rscc = 0x03D50000`, `gpucc = 0x03D90000`, `cx-misc = 0x03D9E000`, `smmu = 0x03DA0000` (`cb=21, smrg=24`, CB0 动态 VA `0x20000000+0xc0000000` / CB2 SID 5 / **CB3 SID 2 安全抢占 `0xF0000000+0x20E0000`**), `qfprom = 0x221C8000`, `zap_region = 0x9B09A000`; IOKit **`HakiosGPU`** + `1440×3200` OLED 渲染 + 活体 GMU DCVS (`4.08 → 1.91 ms/帧`, `523 FPS`) + **HWSCHED 双环 `RB0`/`RB1` 硬件抢占 (`RB0 6645 µs < RB1 34915 µs`, `5.25×`)** 全通 | 本机 `/odm/firmware/gen80000_zap.mbn` (`12,088 B`, sha256 `e8890669…`, PAS 13 已验 H-128/H-146), `gen80000_gmu.bin`, `gen80000_sqe.fw`, `gen80000_aqe.fw` | [真机实证] H-16, H-84, H-119..H-128, H-143..H-146 |
| **音频功放 & 编解码器** | 双 `Cirrus CS35L43-A1` (`DEVID=0x35a42, REVID=0xa1, FABID=0x69`) + `CS40L26A` | `i2c@980000` (`gpio64` SDA / `gpio65` SCL): Bottom `@0x40` (`rst=gpio107 EGPIO`, `irq=gpio84`), Top `@0x42` (`rst=gpio108 EGPIO`, `irq=gpio66`), Haptic `cs40l26a@0x43` (`irq=gpio197`, PMIC rst)；`codec-reset = gpio101` | `/odm/firmware/{B,T}-cs35l43-*.bin`, `cs35l43-dsp1-spk-prot.wmfw`, `cs40l26*.{wmfw,bin}` | [真机实证] H-88, H-133 |
| **高压线性马达** | **`Cirrus CS40L26A-A1`** (`DEVID=0x40a260, REVID=0xa1, FABID=0x69`) | `i2c@980000` `@0x43`，`rst = PM8550 GPIO1` (`SPMI 0x188 ch=608 owner=0`), `irq = gpio197`, `f0 = 130 Hz (0x208000)`, A1 ROM Buzz (`0x02807008..7010`, `0x01800080`), 无限流安全幅值 `0x48`（`BST_IPK=0`）（注：`PMIH010x` 在本机 DT 为 `disabled`） | `cs40l26.wmfw`, `cs40l26.bin`, `cs40l26-calib.bin`（ROM Buzz 无需加载外部固件即可纯净震动） | [真机实证] H-134..H-137 |
| **无线 & 蓝牙 (`FastConnect 7900 / WCN7861 / Peach v2`)** | **`WCN7861 / Peach v2 / Bluetooth 6.0`** (`soc_id=0x40210200, product=0x21, rom=0x200, patch 0x6d50→0x80ab, hci=14/lmp=14, mfr=0x1d`, PCI ID `0x110e`) | BT UART: `QUP2 SE6` (`uart@898000`, `wrapper=0x8c0000`, `QUP HW 0x40000000`, `gpio24..27` mux 1, **8 Mbps = `128 MHz GPLL0_MAIN*16/75`, `div=1`**, `SE_UART_MANUAL_RFR=0x2ac`), `BT_EN = PM8550VE_F GPIO3 (0x58a VIN-1)`, **`sleep_clk = PMK8550 GPIO3 (0x0ba ch=601, 32.768 kHz)`**, `wcn_sw = gpio18/19 func 1`, **AOSS QMP `0x0c300000` + IPCC `0x00406000` (`wlan_pdc s5f`)**, 8 路 RPMh HPM + `rfclka1`; 已移交 Darwin `BoardBluetooth` (`/dev/btwake`, `com.apple.uart.sk.bluetooth`); Wi-Fi: `pcie@1c00000` (`0000:01:00.0`) | `brhperifw20.tlv`, `brhperinv20.bin`, `tmel_peach_20.elf`, `brhbtfw20.tlv`, `brhbtnv20.bin`（已全通验真 H-141） | [真机实证] H-138..H-141 |

---

## 4. 2026-12-16 审计补充：尚未取证 / 未确认项（A-00..A-09）

| 硬件项 | 当前已知 | 缺口（必须先只读取证） |
|---|---|---|
| 环境光传感器（ALS） | 未定位；仓库无任何 ALS 节点/驱动/日志 | Android `dumpsys sensorservice`、`/sys/class/sensors`、FDT 传感器节点、原理/总线/中断/供电；不得猜测型号 |
| 充电器 / Fuel Gauge / USB 检测 | 仅有上游通用 battery/charger 框架；haotian 未启用（无 `adsp=`/`battery`/`battmgr=` 启动参数记录） | Android `/sys/class/power_supply/*`、`dumpsys battery`、PMIC/外部 charger 器件与寄存器、JEITA/温保与 owner |
| Wi-Fi 子链路 | `pcie@1c00000` (`0000:01:00.0`, `0x110e`, `wlan_en=gpio16`)；WCN7861 与蓝牙同芯片（蓝牙侧 AOSS QMP/HPM/sleep_clk 已实证 H-140/H-141） | PCIe RC/PHY 基址、时钟/复位、MHI、WLAN 固件与校准文件清单（只读）、ath12k/Skywalk 对接 |
| 基带（MPSS） | 无任何真机证据 | FDT `mpss`/SMEM/SMP2P/GLINK/QRTR 节点、固件清单、分区只读确认；禁止 NV/IMEI/校准写入 |
| 视频观测到的用户态缺陷 | gpu2-metal 客户端 131,072 B 堆拒绝 122×122 纹理（`docs/GPU_HEAP_BRINGUP.md`）、SpringBoard 被反复采样（判定不响应；交互性未测）、mobileactivationd `signal 5`、`srnd` 等 HAL 属性缺失 | 见 `docs/DIAGNOSTIC_VIDEO_ANALYSIS.md` §5 修复线索 |

---

## 5. 六层产品 Profile（`port/iphone17promax`，2026-12-26）

与 `product/iphone17promax.json` + `scripts/product_profile.py`（门禁 §4d）保持同步。**L1 可换，L2–L6 是本机真实硬件，永不被 Apple 值覆盖**。

| 层 | 含义 | 当前 active（`iphone16pro`） | 目标（`iphone17promax`） | 校验来源 |
|---|---|---|---|---|
| L1 Apple 产品身份 | Darwin 被告知它是哪台 iPhone | iPhone 16 Pro / `iPhone17,1` / `t8140` / `d93ap` / 逻辑屏 `1206×2622@3` | iPhone 17 Pro Max / `iPhone18,2` / `V54AP` / `t8150` / CPID `0x8150` / BDID `0x0E` / 逻辑屏 `1320×2868@3` | `product/iphone17promax.json`；与脚本内已批身份及本地 IDNT blob 比对 |
| L2 物理板 | 真实板级 | `haotian` / `2410DPN6CC` / Xiaomi 15 Pro / `sm8750` | 同左 | 根 `board.dts`、`docs/HARDWARE_PROFILE.md` |
| L3 SoC | SM8750 (`sun`) | 同左 | 同左 | `soc.dtsi` |
| L4 GPU | Adreno 830 `gen80000`（`0x44050001`，`speed_bin=232`，12 MiB GMEM） | 同左 | 同左 | 本文件 §1–§3、`HARDWARE_PROFILE.md` |
| L5 真实面板 | 1440×3200，DCS 背光 `15..0x3fff` / restore `614` | 同左 | 同左 | `board.dts`（`touch.coordinates`、`backlight.*`） |
| L6 OS | Darwin 26 / iOS 26.6.2 (`23G90`) / XNU 12377.121.6 arm64e / `ufs_darwin2` | 同左 | 同左（不升 iOS 27） | `scripts/pack-darwin26-boot.sh` 默认值、`upstream.lock [kernel]` |

补充：

- **DRAM 规格**：文档证据（`docs/HARDWARE_PROFILE.md` §4：`MemTotal 14.76 GiB`、`ddr_size 0x10`）指向 16 GB 档，但 Darwin 侧 `sysctl hw.memsize` 尚未读取；窗口参数化按 12 GB / 16 GB 两档处理，**`PENDING_DEVICE_TEST`**（见 `IPHONE17PROMAX_MIGRATION_STATUS.md` §3、§7 D-01）。
- 现有身份由机主本地的 `identity` IDNT blob 决定（日志 `identity: from the payload (t8140, 1206x2622)` → `hardware target d93ap`），Apple 数据不入库；切换到 `iphone17promax` 需本地产出 `t8150 / 1320x2868` 的 IDNT。

---

## 5. 六层产品 Profile（`port/iphone17promax`，2026-12-26）

与 `product/iphone17promax.json` + `scripts/product_profile.py`（门禁 §4d）保持同步。**L1 可换，L2–L6 是本机真实硬件，永不被 Apple 值覆盖**。

| 层 | 含义 | 当前 active（`iphone16pro`） | 目标（`iphone17promax`） | 校验来源 |
|---|---|---|---|---|
| L1 Apple 产品身份 | Darwin 被告知它是哪台 iPhone | iPhone 16 Pro / `iPhone17,1` / `t8140` / `d93ap` / 逻辑屏 `1206×2622@3` | iPhone 17 Pro Max / `iPhone18,2` / `V54AP` / `t8150` / CPID `0x8150` / BDID `0x0E` / 逻辑屏 `1320×2868@3` | `product/iphone17promax.json`；与脚本内已批身份及本地 IDNT blob 比对 |
| L2 物理板 | 真实板级 | `haotian` / `2410DPN6CC` / Xiaomi 15 Pro / `sm8750` | 同左 | 根 `board.dts`、`docs/HARDWARE_PROFILE.md` |
| L3 SoC | SM8750 (`sun`) | 同左 | 同左 | `soc.dtsi` |
| L4 GPU | Adreno 830 `gen80000`（`0x44050001`，`speed_bin=232`，12 MiB GMEM） | 同左 | 同左 | 本文件 §1–§3、`HARDWARE_PROFILE.md` |
| L5 真实面板 | 1440×3200，DCS 背光 `15..0x3fff` / restore `614` | 同左 | 同左 | `board.dts`（`touch.coordinates`、`backlight.*`） |
| L6 OS | Darwin 26 / iOS 26.6.2 (`23G90`) / XNU 12377.121.6 arm64e / `ufs_darwin2` | 同左 | 同左（不升 iOS 27） | `scripts/pack-darwin26-boot.sh` 默认值、`upstream.lock [kernel]` |

补充：

- **DRAM 规格**：文档证据（`docs/HARDWARE_PROFILE.md` §4：`MemTotal 14.76 GiB`、`ddr_size 0x10`）指向 16 GB 档，但 Darwin 侧 `sysctl hw.memsize` 尚未读取；窗口参数化按 12 GB / 16 GB 两档处理，**`PENDING_DEVICE_TEST`**（见 `IPHONE17PROMAX_MIGRATION_STATUS.md` §3、§7 D-01）。
- 现有身份由机主本地的 `identity` IDNT blob 决定（日志 `identity: from the payload (t8140, 1206x2622)` → `hardware target d93ap`），Apple 数据不入库；切换到 `iphone17promax` 需本地产出 `t8150 / 1320x2868` 的 IDNT。
