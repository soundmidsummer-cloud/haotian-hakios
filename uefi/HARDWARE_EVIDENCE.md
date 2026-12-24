# HARDWARE_EVIDENCE — SM8750 / Xiaomi 15 Pro 硬件证据

本文件记录"哪些数字来自哪里"以及证据等级。可信级别定义见 `EVIDENCE_LEDGER.md`（L1 本机执行、L2 手机自身/手机树副本、L3 上游公开源码、L4 推断）。

---

## 1. 用户提供的真机基线（L2）

### 1.1 `recovery.log`（v0.8.0 TWRP 套件在手机上运行输出，节选）

```
== 1. Reading the phone
  523 properties (6 private ones left out)
  146 partitions
  device tree from /sys/firmware/fdt (1 private values left out)
  reading boot_a (96 MiB) with root, read only
  reading vendor_boot_a (96 MiB) with root, read only
  ...
  Xiaomi Xiaomi 15 Pro (mivendor), Snapdragon 8 Elite
...
== 3. Making the UEFI (OpenDuet and the loader, no kernel)
  this kit has no kernel in it
  USB: no driver: /soc/ssusb@a600000/dwc3@a600000: its USB 2 PHY is none known here (qcom,usb-m31-eusb2-phy, qcom,usb-ssphy-qmp-dp-combo).
    The UEFI starts, but does not answer adb
  the loader for 0xd0000000: the phone's RAM is not free at 0xf0000000

  96 MiB: /sdcard/Download/Darwin-OpenCore/mivendor/UEFI-mivendor.img
  Start it from a computer: fastboot boot UEFI-mivendor.img
  Nothing was written to a partition.
```

### 1.2 `REPORT.md`（同次套件输出，节选）

- 设备：Xiaomi 15 Pro（`mivendor` 包名），SM8750（Snapdragon 8 Elite，`qcom,sun-mtp`），Android 17。
- 已确认：UEFI 启动链 / framebuffer / ARMv8.2 / GICv3 / 手机自身设备树均 ok。
- 注意项：0xF0000000 负载区被 `trust_ui_vm_region` 保留，loader 需另选 `PAYLOAD_BASE`（与 USB 无直接关系）；bootloader 解锁状态需自行确认。

**这些是修改前状态，仅证明"缺驱动、不响应 adb"，不证明硬件损坏，也不证明新代码可用。**

---

## 2. Xiaomi 15 Pro 设备树（haotian）— 来源与提取

### 2.1 来源

| 文件 | 来源 URL | 大小 | SHA-256 |
| --- | --- | --- | --- |
| `haotian.dtb`（原生 DTB） | `https://raw.githubusercontent.com/to-mid/haotian-ios26-port/main/haotian.dtb`（仓库 README 称"从手机取出的原生设备树，一切板级参数的源头"） | 949,118 B | `6857392ecfa98581e9e59404db8f697378eb86d064ad7ef8abedd8ed59ea3168` |
| `sun-usb.dtsi` | `ThingOfNull/android_kernel_xiaomi_sm8750-devicetrees` → `qcom/sun-usb.dtsi` | 13,010 B | `2afb591fc0119483af410c182c6b79908f052c6218e148a2fe8301352159900f` |
| `haotian-sm8750.dtsi` | 同上 → `qcom/haotian-sm8750.dtsi` | 20,859 B | `783e6cd3624fff66b022b092f2193c367373bd4cb65667d88ffc98c9bb51c4aa` |
| `sun-qrd.dtsi`、`sun.dtsi`、`haotian-sm8750-overlay.dts` | 同上 → `qcom/…` | — | 仅作交叉阅读 |

本机保存位置：`E:/uefi/reference/haotian/`、`E:/uefi/reference/haotian/dts/`。

**局限**：`haotian.dtb` 是第三方公开仓库中的手机 DTB 副本，不是用户这次 `dump/` 里的文件。用户真机 dump（`dump/dtb/android.dtb`）才具有最终效力；本次所有地址都由构建期从用户 dump 重新读取并校验（见设计 §3），若不同会在构建期报错而非静默误用。模型字符串一致：`Qualcomm Technologies, Inc. Haotian based on SM8750`；root compatible：`qcom,sun-mtp, qcom,sun, qcom,sunp-mtp, qcom,sunp, qcom,mtp`。

### 2.2 从 `haotian.dtb` 用 `OcDeviceTreeLib.parse_dtb` + `regs_by_path` 提取的关键节点（L2）

| 节点 | 属性 | 提取值 |
| --- | --- | --- |
| `/soc/clock-controller@100000` | compatible / phandle / reg | `qcom,sun-gcc`, `syscon` / 53 / **(0x00100000, 0x1f4200)** |
| `/soc/clock-controller@f204008` | compatible / phandle / reg | `qcom,sun-tcsrcc`, `syscon` / 93 / **(0x0f204008, 0x3004)** |
| `/soc/apps-smmu@15000000` | compatible / phandle / reg | `qcom,qsmmu-v500` / 124 / (0x15000000, 0x100000) |
| `/soc/ssusb@a600000` | compatible / reg / reg-names | `qcom,dwc-usb3-msm` / **(0x0a600000, 0x100000), (0x01fc6000, 0x4)** / `core_base`, `tcsr_dyn_en_dis` |
| 同上 | clocks / resets / USB3_GDSC-supply | (53,156)(53,11)(53,3)(53,158)(53,161) / (53,24) / 101 |
| 同上 | qcom,core-clk-rate(-hs/-disconnected) | 200000000 / 66666667 / 133333333；`qcom,use-eusb2-phy`；`usb-role-switch`；`qcom,wcd_usbss`→1302 (`wcd939x_i2c@e`) |
| `/soc/ssusb@a600000/dwc3@a600000` | compatible / reg | `snps,dwc3` / (0x0a600000, 0xd93c) |
| 同上 | iommus / usb-phy / dr_mode | **(124, 0x40, 0)** / (838, 839) / `otg`；`usb-role-switch`；不含 `qcom,select-utmi-as-pipe-clk` |
| `/soc/hsphy@88e3000` | compatible / phandle | `qcom,usb-m31-eusb2-phy`（注意：下游命名，非主线 `qcom,sm8750-m31-eusb2-phy`） / 838 |
| 同上 | reg / reg-names | **(0x088e3000, 0x29c), (0x088e2000, 0x4), (0x0c278000, 0x4)** / `eusb2_phy_base`, `eud_enable_reg`, `eud_detect_reg` |
| 同上 | clocks | **(54, 27) = RPMH_CXO_PAD_CLK, (93, 2) = TCSRCC TCSR_USB2_CLKREF_EN** |
| 同上 | resets | **(53, 19) = GCC 的 PHY 复位**（下游 GCC reset ID 19；主线 `GCC_QUSB2PHY_PRIM_BCR` 寄存器偏移 0x12000） |
| 同上 | 供电 | `vdd`→841 (`pm_v8d_l2`), `vdda12`→64 (`pm_v8g_l3`), `vdd_refgen`→842 (`pm_vxf_l1`), `dummy-supply`/`usb-repeater`→**1679** |
| `/soc/ssphy@88e8000` | compatible / phandle / reg | `qcom,usb-ssphy-qmp-dp-combo` / 839 / (0x088e8000, 0x3000)（本次不使用） |
| `/soc/qcom,spmi@c42d000` | compatible / phandle | `qcom,spmi-pmic-arb` / 135 |
| `…/qcom,pmih010x@7` | compatible / reg | `qcom,spmi-pmic` / USID 7（`reg = <7 0>`） |
| `…/qcom,pmih010x@7/eusb2-repeater@fd00` | compatible / phandle / reg | `qcom,pmic-eusb2-repeater` / 1679 / 0xfd00 |
| 同上 | `qcom,param-override-seq`（device，value-offset 对） | `(0x00,0x50) (0x0E,0x51) (0x01,0x52) (0x07,0x53) (0x03,0x54) (0x03,0x55) (0x00,0x56) (0x06,0x57) (0x02,0x58) (0x03,0x59) (0x01,0x5A) (0x02,0x5B)` |
| 同上 | `qcom,host-param-override-seq`（host） | `(0x00,0x50) (0x0E,0x51) (0x05,0x52) (0x07,0x53) (0x02,0x54) (0x03,0x55) (0x03,0x56) (0x05,0x57) (0x02,0x58) (0x03,0x59) (0x03,0x5A) (0x02,0x5B)` |

> 板级差异结论：Xiaomi 15 Pro 的 USB2 通路是 **M31 eUSB2 PHY（带 EUD 寄存器与三个 PMIC 供电）→ eUSB2 repeater 位于 PMIH010x（SPMI USID 7, 0xfd00）→ 连接器**；QMP 仅用于 USB3/DP。`wcd939x` 是 USB SS/音频开关（I2C），不是 PHY 本体。

### 2.3 CLO DTS 佐证（L2）

- `sun-usb.dtsi`：`usb0: ssusb@a600000`（`qcom,dwc-usb3-msm`，reg 0xa600000+0x100000 与 0x1fc6000+4，`USB3_GDSC-supply = <&gcc_usb30_prim_gdsc>`，clocks 名 `core_clk/iface_clk/bus_aggr_clk/utmi_clk/sleep_clk`，reset `GCC_USB30_PRIM_BCR`，`qcom,use-eusb2-phy`，`dwc3_0` 子节点 `iommus = <&apps_smmu 0x40 0>`、`usb-phy = <&eusb2_phy0>, <&usb_qmp_dp_phy>`）；`eusb2_phy0: hsphy@88e3000`（`qcom,usb-m31-eusb2-phy`，三段 reg，`clocks = <&rpmhcc RPMH_CXO_PAD_CLK>, <&tcsrcc TCSR_USB2_CLKREF_EN>`，`resets = <&gcc GCC_QUSB2PHY_PRIM_BCR>`，`vdd = <&pm_v8d_l2>`，`vdda12 = <&pm_v8g_l3>`，`vdd_refgen = <&pm_v6f_l1>`）；`usb_qmp_dp_phy: ssphy@88e8000`（`qcom,usb-ssphy-qmp-dp-combo`，0x3000）。
- `sun-qrd.dtsi`：`&eusb2_phy0 { dummy-supply = <&pmih010x_eusb2_repeater>; usb-repeater = <&pmih010x_eusb2_repeater>; }`；`haotian-sm8750.dtsi`：`&usb0 { qcom,wcd_usbss = <&wcd_usbss>; wcd_equ = <0xB0>; wcd_equ_host = <0xB0>; };` 并给 `&pmih010x_eusb2_repeater` 写入上述 device/host override 序列。
- 这些与 §2.2 的 `haotian.dtb` 一致（`usb-repeater` phandle、clock/reset/supply 关系均吻合）。

---

## 3. Linux 主线事实（L3）

| 文件 | 版本/来源 | 用于 | SHA-256（本机） |
| --- | --- | --- | --- |
| `arch/arm64/boot/dts/qcom/sm8750.dtsi` | torvalds/linux master @ 2026-12-19 抓取 | SM8750 参考拓扑：`usb_hsphy`（3070 行：`qcom,sm8750-m31-eusb2-phy`，reg 0x88e3000+0x29c，clock `TCSR_USB2_CLKREF_EN`，reset `GCC_QUSB2PHY_PRIM_BCR`）；`usb_dp_qmpphy`；`usb@a600000`（3141 行：`qcom,sm8750-dwc3`，时钟/电源/互连/iommus 0x40，assigned 19.2 MHz 与 200 MHz） | `11e130f0…` |
| `drivers/clk/qcom/gcc-sm8750.c` | 同上 | GCC USB30 分支/RCG/复位/GDSC 偏移与位（`gcc_usb30_prim_gdsc` 2935 行 `gdscr=0x39004`、`en_rest=2/en_few=2/clk_dis=0xf`、`POLL_CFG_GDSCR|RETAIN_FF_ENABLE`；reset map 3126/3146 `QUSB2PHY_PRIM 0x12000`、3151 `USB30_PRIM 0x39000`） | `4507e849…` |
| `drivers/clk/qcom/tcsrcc-sm8750.c` | 同上 | `tcsr_usb2_clkref_en`（53 行）：enable_reg 0x2000，mask bit0，`BRANCH_HALT_DELAY` | `b06775f5…` |
| `drivers/phy/qualcomm/phy-qcom-m31-eusb2.c` | 同上 | M31 寄存器偏移/位/三张表（82/90/97 行）与 `m31eusb2_phy_init`（181 行）：regulators→repeater→clk→reset assert/udelay(5)/deassert→setup→FSEL=6→override→reset 表，逐写读回 | `eef08a9d…` |
| `drivers/clk/qcom/gdsc.c` / `gdsc.h` | 同上 | GDSC 位语义：SW_COLLAPSE bit0、CFG_GDSCR +4、POWER_UP bit16、POWER_DOWN bit15、RETAIN_FF bit11、等待字段 `[23:12]` | — |
| `drivers/clk/qcom/clk-rcg2.c` / `clk-rcg.h` | 同上 | RCG2 布局（CMD+0/CFG+4/M+8/N+0xc/D+0x10）、UPDATE 自清、`clk_rcg2_shared_ops` 的 `CMD_ROOT_EN` 强制使能流程、`F()` 的 pre_div 编码（2h-1）、`F(200 MHz, GPLL0_MAIN, 3)`/`F(19.2 MHz, BI_TCXO, 1)` | — |
| `drivers/usb/dwc3/dwc3-qcom.c` | 同上 | QSCRATCH +0xf8800 与 0x08/0x10/0x30 位；所有 `qcom,snps-dwc3` 统一映射；device 角色 `vbus_override_enable(true)`；`select_utmi_clk` | — |
| `drivers/phy/qualcomm/phy-qcom-eusb2-repeater.c` | 同上 | PMIC eUSB2 repeater（SPMI 8 位寄存器）：`EUSB2_EN_CTL1 0x46 bit7`、`EUSB2_RPTR_STATUS 0x08 bit7 RPTR_OK`、tune 0x50–0x5b；device 模式清 `0xe8/0xed` 的 bit6 | `bac786ff…` |
| `drivers/clk/qcom/clk-rpmh.c` | 同上 | SM8750 `RPMH_CXO_CLK` 为 `bi_tcxo_div2` = 19.2 MHz，证实 GCC `BI_TCXO` = 19.2 MHz、GPLL0 main = 600 MHz（200 MHz 需 /3） | — |

时钟推导：`master = 600 MHz / 3 = 200 MHz`（CFG src=1(MAIN), div code 5）；`mock UTMI = 19.2 MHz / 1`（CFG src=0(BI_TCXO), div code 1）；`0x39060` 后分频为只读固定分频，未写。

---

## 4. 与其它 SM8750 参考设计的板级差异（禁止照搬）

- Linux `sm8750-mtp.dts` / `sm8750-qrd.dts` 的供电与 QRD 的 repeater 调优（`vreg_l15b_1p8`/`vreg_l5b_3p1`）是参考板参数；**haotian 的 PMIC 供电映射与 repeater override 序列不同**，本实现不采用任何参考板参数。
- U-Boot 补丁作者报告 "Hardware-tested on Qualcomm SM8750 (OnePlus Pad 3) with USB Fastboot / CDC-ACM"——这是**另一台 SM8750 设备**，只说明其驱动在其板级可用，不能作为 Xiaomi 15 Pro 的验证证据，也不采用其板级配置。
- 本实现只使用两类输入：① HAOTIAN 设备树给出的基址/大小/流号/repeater 存在性；② SM8750 SoC 级寄存器事实（§3）。

---

## 5. U-Boot 补丁系列核查

- 检索关键词 `20261217-qcom-sm8750-support-v2` 未找到公开页面；在 `lists.u-boot-project.org` 找到的公开系列为：
  **`[PATCH 0/6] Add Qualcomm SM8750 (Snapdragon 8 Elite) SoC support`**，作者 Lorenzo Golluscio，2026-12-06，提交前缀 `20261206-qcom-sm8750-support-v1-…`，base-commit `e82ab63cb18f9abefde245ac9757e112749dcabf`。
  补丁列表：1/6 GCC+TCSR+RPMh 时钟（`clock-sm8750.c`）；2/6 TLMM pinctrl；3/6 **M31 eUSB2 HS-PHY**；4/6 QMP UFS PHY v7；5/6 RPMh interconnect；6/6 qcom_defconfig。
- 3/6 补丁（本机 `reference/uboot/m31-uboot.patch.txt`，SHA-256 `98923eef…`）文件头 `SPDX-License-Identifier: GPL-2.0-only`，内容与 Linux 驱动表一致（setup 5 项、override 4 项、reset 8 项，reset assert 后 `udelay(5)`，逐写读回）。**仅用于交叉核对顺序/数值，未复制代码。**
- 1/6 补丁（`clk-sm8750-uboot.patch.txt`）确认：GDSC 映射 0x39004、TCSR 0x2000、复位 0x12000/0x39000、GATE 偏移与本文一致；其 `clk_rcg_set_rate` 对 `CLK_QCOM_SM8750` 的 mock UTMI 处理较简（直接返回 TCXO/2），本实现改为按主线 RCG 字段显式写 0x001 并读回，更严格。

---

## 6. 真机运行证据（2026-12-19，L1）

`logs/device_uefi_log.txt`（`adb shell log`，50 行）摘录：

```
OpenDuet: USB: an SM8750 DWC3 controller at 0x000000000a600000
OpenDuet: SM8750 USB: TCSRCC USB2 reference clock gate on at 0x000000000f206008
OpenDuet: SM8750 USB: USB30 primary GDSC was already on, CFG_GDSCR 0x0000000004070000
OpenDuet: SM8750 USB: USB30 core reset asserted 200 us and released, GCC BCR 0x0000000000139000
OpenDuet: SM8750 USB: USB30 master clock source CFG (200 MHz) 0x0000000000000105
OpenDuet: SM8750 USB: mock UTMI clock source CFG (19.2 MHz) 0x0000000000000001
OpenDuet: SM8750 USB: clock gate on, gate 0x000000000013908c … 139090 … 139018 … 139028 … 13902c
OpenDuet: SM8750 USB: M31 eUSB2 PHY reset pulsed 5 us, GCC BCR 0x0000000000112000
OpenDuet: SM8750 USB: M31 eUSB2 PHY initialized, COMMON0 0x000000006b6b6b6b
OpenDuet: SM8750 USB: DWC3 wrapper on UTMI PIPE clock, session forced valid 0x000000000a6f8800
OpenDuet: SM8750 USB: PHY, clocks and wrapper up: device mode may start 0x00000000088e3000
OpenDuet: USB: the controller's id 0x0000000033313130
OpenDuet: USB: its stream passes the IOMMU, as it was left 0x0000000000000003
OpenDuet: USB: on the bus. DSTS 0x0000000000820001
OpenDuet: USB: a computer has chosen it, bytes a packet 0x0000000000000200
adb: a computer, version 1000001
```

独立佐证：`adb devices -l` → `UEFI000001 device`；`adb get-state` → `device`；`adb shell info` → MIDR `514f0014`、屏幕 1440×3200；Windows `Get-PnpDevice` → `USB\VID_18D1&PID_D001\UEFI000001` Status OK。

这些结果证实：E-03/E-04 中公开 haotian DTB 的 USB 块地址与真机一致；E-05 中 Linux 推导的 TCSRCC/GCC/RCG/M31/QSCRATCH 顺序在 SM8750 真机 `fastboot boot` 路径有效；`COMMON0` 读回为字节复制格式（`0x6b6b6b6b & 0x77 = 0x63`）。

### 6.1 真机寄存器只读 `peek`（2026-12-19 08:52–09:07，旧镜像运行中）

`adb shell peek ADDRESS COUNT`（loader 只读命令，经 `duet_probe`）原始记录见 `logs/device_peek_spmi.txt`：

| 地址 | 读回 | 结论 |
| --- | --- | --- |
| `0xc400000` / `0xc400004` | `0x70020000` / `0x80060380` | SPMI PMIC arbiter **v7**；FEATURES 低位 `0x380`=896 个 APID，与 Linux v7 一致 |
| `0xc402000+4*651`、`+4*579` | `0x0107fd00`、`0x0007fd00` | APID map 中 PPID `0x7fd` 出现于 APID 579（无 IRQ owner）与 651（IRQ owner） |
| `cnfg+4*579` / `cnfg+4*651` | `0x3` / `0x0` | owner：APID 579 属 EE3（非本 EE），APID 651 属 **EE0** → APSS 可用的 APID=651 |
| `0xc445160`（observer，0x20×651） | CMD `0x04000d30`、STATUS `0x1` | 观察者通道地址可读且空闲 DONE；这是本模块读 repeater 将使用的通道 |
| `0xc78b000`（RW，0x1000×651） | CMD `0x04000d30`、STATUS `0x1` | 读写通道地址可读且空闲；这是本模块写/读回 repeater 将使用的通道 |
| `0x88e3054` / `0x88e3064` | `0x6b6b6b6b` / `0x07070707` | PHY 读回按字节复制：COMMON0 `&0x77=0x63`（PHY_ENABLE、SIDDQ_SEL、FSEL=38.4 MHz）；HS_PHY_CTRL2 bits3:2=`01`（SUSPEND_N=1、SEL=0） |
| `0x139004` / `0x139008` | `0xfa22f800` / `0x04070000` | GDSCR：SW_COLLAPSE=0、RETAIN_FF=1、等待字段 `0x22f000`；CFG_GDSCR bit16 POWER_UP=1 |
| `0x139030` / `+4` | CMD `0` / CFG `0x105` | master RCG 运行在 GPLL0_MAIN/3 = 200 MHz |
| `0x112000` | bit0=0 | QUSB2PHY_PRIM_BCR 已释放 |
| `0xf206008` | `0x1` | TCSRCC TCSR_USB2_CLKREF_EN 已使能 |
| `0xa6f8808` | `0x0000000d` | QSCRATCH GENERAL_CFG：UTMI_CLK_SEL(bit0)=1、PHYSTATUS_SW(bit3)=1、CLK_DIS(bit8)=0 |
| `0xa6f8830` / `0xa6f8810` | `0x01000000` / `0x10100000` | LANE0_PWR_PRESENT(bit24)、OTG_VBUS_VALID(bit20)、SW_SESSVLD_SEL(bit28) 均置位 |

（注：文档早前误写过 `0xaf8800`，正确为 `0xa6f8800` = DWC3 0xa600000 + 0xf8800；真实日志与寄存器读回均为 `0xa6f8800`。）

这些只读事实直接支撑了第二版 SPMI 实现的地址选择（core/chnls/obsrvr/cnfg、APID 651、PPID 0x7fd、sid 7）；**这些 SPMI 事务已在第二版镜像真机运行中执行成功，见 §6.2**。

### 6.2 第二版（SPMI repeater）真机运行日志（2026-12-19 09:17，`fastboot boot`）

`adb -s UEFI000001 shell log > device_uefi_log_spmi.txt`（53 行，归档 `logs/device_uefi_log_spmi_round2.txt`）中 USB 相关行：

- 配方与块地址：`eUSB2 repeater on SPMI is in the recipe; its status is read and it is enabled only if not already up 0x1`；`GCC 0x100000`、`TCSRCC 0xf204008`、`M31 eUSB2 PHY 0x88e3000`、`DWC3 0xa600000`（与 §6.1、E-03 一致）。
- SPMI arbiter 与 APID 发现：`SM8750 USB: SPMI repeater PPID, APID 0x000007fd0000028b`（PPID `0x7fd`、APID `0x28b`=651，与 §6.1 APID 651/owner EE0 吻合）；`SPMI arbiter core VERSION, FEATURES 0x8006038070020000`（VERSION `0x70020000`、FEATURES `0x80060380`，与 §6.1 `peek` 逐位一致）。
- Repeater 状态：`SM8750 USB: eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS 0x0000000000008080` → `EN_CTL1=0x80`（bit7 RPTR_EN）、`STATUS=0x80`（bit7 RPTR_OK）。模块该分支**不写任何 SPMI 寄存器**；日志无 `is not up, initializing it`、无 `failed`/`rolling back`。
- 与第一版一致的上电/枚举/ADB 终态：master RCG `0x105`、UTMI `0x001`、5 路门控 `0x13908c/139090/139018/139028/13902c`、`M31 … COMMON0 0x6b6b6b6b`、`DWC3 wrapper … 0xa6f8800`、`DSTS 0x820001`、`bytes a packet 0x200`、`adb: a computer, version 1000001`；`adb shell info` → MIDR `514f0014` / 1440×3200；Windows PnP → `USB\VID_18D1&PID_D001\UEFI000001`。

结论：SPMI PMIC arbiter v7 的 MMIO 布局、APID/owner 选择、observer+读写通道事务与 repeater 的 `STATUS(0x08)`/`EN_CTL1(0x46)` 语义已在真机只读路径上得到证实；repeater 未启用时的写/初始化路径本次未被触发。

### 6.3 真机 GKI 分体启动布局与 bootmode 标记（2026-12-19 17:45–17:58）

- 分区镜像头部（PC/手机备份）：`boot_a` 100,663,296 B（96 MiB），header v4，`kernel_size=36,866,560`、`ramdisk_size=0`；`recovery_a` 104,857,600 B（100 MiB），header v4，原厂 `kernel_size=0`、ramdisk 30,178,398 B；TWRP 同样 `kernel_size=0`、ramdisk 58,026,999 B。AOSP 规范：Android 12+ 带 A/B 专用 recovery 分区时 `BOARD_EXCLUDE_KERNEL_FROM_RECOVERY_IMAGE=true`，recovery 仅提供 ramdisk，kernel 取自 `boot`。
- 真机 TWRP（recovery 启动）与 Android（正常启动）的 `/proc/device-tree/chosen/bootargs`：
  - Android 正常启动：`... bootmonitor.bootmode=normal bootmonitor.blackbox=1001`；`/proc/bootconfig` 含大量 `androidboot.*`，**无** `androidboot.force_normal_boot=1`。
  - TWRP recovery 启动：`... bootmonitor.bootmode=recovery bootmonitor.blackbox=1001`；内核同为 `Linux 6.6.118-android15-8…`（与 `boot_a` 的 Android kernel 一致）。
- 这解释了 `-install` 写 recovery 失败的根因（E-17），也为 `boot_a` 内 OpenPick 双启动提供了区分标记（`bootmonitor.bootmode=normal|recovery`，见 E-18、`DEVICE_VERIFICATION.md` §11.5）。

### 6.4 recovery 启动路径：RPMh 事实与冷启动实测（2026-12-19 18:0x–18:53）

- **首次 recovery 启动失败证据**：`boot_a` 双启动候选（`fa645ed8…`）刷入后，`adb reboot recovery` 进入 OpenDuet，屏幕显示 `SM8750: the port was not started, error code 0x15`（21 = `SM8750_ERR_REPEATER`；0x15 还说明此前 SPMI arbiter/通道/读写与 repeater 写序列都已走完，只有 `STATUS.RPTR_OK` 未在 10 ms 内出现）。
- **haotian DTB 的 supply 链**：`pmih010x_eusb2_repeater` 的 `vdd18`/`vdd3` 与 M31 PHY 的 `vdd`/`vdda12`/`refgen` 全部指向 `/soc/rsc@16500000/drv@2/rpmh-regulator-*` 下的 PMIC LDO：`ldob15`（1.8 V）、`ldob5`（3.104 V）、`ldod2`（0.88 V）、`ldog3`（1.2 V）、`ldof1`（0.88 V）。
- **只读 `peek` 实测**（`logs/cmddb_peek.bin` 及寄存器读取）：
  - cmd-db 在 `0x81c60000`（`/reserved-memory/aop_cmd_db_region@81c60000`，0x20000 字节）：version 1、magic `0x0c0330db`；资源条目（entry = 8 字节 ID + 8 字节优先级/保留 + addr/len/offset）给出 `ldob5 0x41300`、`ldob15 0x40c00`、`ldod2 0x43000`、`ldof1 0x43200`、`ldog3 0x44000`。
  - RSC `drv@2` 基址 `0x16520000`，`qcom,tcs-offset 0xd00`，RSC version major 3（v3 TCS 布局：CONTROL `+0x24`、CMD_ENABLE `+0x2c`、slot msgid/addr/data 步长 `0x18`），TCS0 初始空闲。
  - Linux 依据：`drivers/soc/qcom/cmd-db.c`（资源 ID→地址）、`drivers/soc/qcom/rpmh-rsc.c`（TCS 写命令与 IRQ_STATUS）、`drivers/regulator/qcom-rpmh-regulator.c`（PMIC5 LDO：电压 mV 偏移 0、使能偏移 4、模式偏移 8；HPM 模式 7）。
- **RPMh 实现后的真机日志**（`logs/device_uefi_log_cold1.txt` 温启动、`logs/device_uefi_log_cold2.txt` 关机+音量上+电源冷启动，均 61 行、USB 行一致）：
  - `SM8750 USB: powering the USB LDOs over RPMh, drv 0x0000000016520000`
  - 5 条 `RPMh LDO on, resource address 0x0000000000040c00 / 0x41300 / 0x43000 / 0x44000 / 0x43200`
  - 随后 `SPMI repeater PPID, APID 0x000007fd0000028b`、`arbiter core VERSION, FEATURES 0x8006038070020000`、`already enabled and OK … 0x8080`、`M31 … COMMON0 0x6b6b6b6b`、`PHY, clocks and wrapper up`、`USB: on the bus. DSTS 0x820001`、`adb: a computer, version 1000001`。
- **未触发的分支**：三次真机 recovery 日志（cold1 温启动、cold2 关机冷启动、cold3 无 USB 线冷启动后插线，`logs/device_uefi_log_cold3_nocable.txt` 64 行）均为 `USB30 primary GDSC was already on, CFG_GDSCR 0x04070000` 与 repeater `already enabled and OK … 0x8080`。即 ABL 在该机 `boot_a` recovery 启动流程中无论线缆是否连接、是否彻底关机，都会把 GDSC 与 repeater 打开；**GDSC 从关到开与 repeater 写/初始化分支在该启动架构下无法真机触发**（仍仅主机模拟证据）。RPMh LDO 投票已在真机执行成功，但无法从结果区分其为“必要”还是 ABL 已开后的幂等写入。
- cold3 额外证据：未插线进入 UEFI 时日志出现 `USB: 10 s and no computer. DSTS 0x00000000008e0001`（已强制 session valid，等待主机），之后插线主机即枚举 `18d1:d001` 并 ADB 可用，说明启动后主机侧接入可行。

## 7. 仍需真机补证的项目（L4 → DEVICE_VERIFIED 所需）

`fastboot boot` 路径的 M31 上电、QSCRATCH、eUSB2 链路（ABL 留下的 repeater）、枚举与 ADB 已由 §6 证实；`boot_a` 双启动下 recovery 冷/温启动路径（含 RPMh LDO 投票）已由 §6.4 证实。仍待补证：

1. ~~**第二版 SPMI 事务**~~：已由 §6.2 证实——SPMI 读通路（PPID→APID、arbiter v7、repeater `already enabled and OK`，零写）**已真机执行**；仍待补证的是 repeater 未启用时的**写/初始化分支**（写 `EN_CTL1=0x80`、12 组调优、清 `0xe8/0xed`、轮询 RPTR_OK、读回），目前仅主机模拟（真机仅在缺 RPMh 时走到写后 RPTR_OK 超时 → 0x15）。
2. ~~**冷启动 / recovery 分区启动**~~：已由 §6.4 证实 `boot_a` 双启动下温/冷 recovery 均进入 UEFI 并枚举/ADB；但 GDSC 从关到开、ABL 完全未初始化 USB 的“彻底无 USB 状态”场景仍未覆盖（测试时 USB 线连接，ABL 仍开了 GDSC/repeater 与电源）。
3. **热插拔 / Type-C 角色切换**：未实现 PD/CC；仅线缆预插 + ABL device 角色验证。
4. **GDSC 从关到上电路径、SMMU 改写路径、失败回退、`sm8750_usb_shutdown`**：真机尚未触发（GDSC 已开、流已 pass、无失败）；主机模拟已覆盖（含 RPMh 失败回退）。
5. **RPMh LDO 的必要性**：需在 ABL 未开这些 LDO 的条件下验证（例如断电更彻底/无 USB 线冷启动后插线），目前仅证明命令可执行且 DTB/地址一致。
6. **大流量/长时间稳定性**：本次仅 `adb shell info` / `log` 小流量。
7. **USB3 SuperSpeed**：未启动 QMP USB3 PHY，不在验收范围。
