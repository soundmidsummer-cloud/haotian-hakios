# DRIVER_AUDIT — Xiaomi 15 Pro (`haotian` / SM8750) 驱动兼容性与风险审计

> **审计准则**：相同 SoC（SM8750）≠ 相同板级硬件；编译通过 / 静态分析可行 / 他机可用 ≠ 本机完成。未经前置供电与时钟核验严禁主动读写高危寄存器。

## 1. 平台与核心基础设施层

| 驱动 / 模块 | 上游路径 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **GICv3 中断控制器** | `osfmk/arm64/gic_v3_irq.c` | `interrupt-controller@16000000` (`dist=0x16000000`, `redist=0x16080000`, `stride=0x40000`, `size=0x200000`) | 地址取自真机 FDT (H-06)；8 核 × 256 KB = 2 MB | 低风险；loader 按 `io-base=0x100000` 转换偏移 (H-19) | **已在真机早期内核启动中运行 (H-82)** |
| **ARM Generic Timer** | XNU `osfmk/arm64` | `timer@16800000` (`19.2 MHz`, `0x124F800`) | 真机 FDT 实证 (H-07) | 系统计数器 `CNTVCT_EL0` 已在真机 OpenDuet 延时实测有效 (H-54/H-55) | **已通过设备测试** |
| **PSCI SMP 多核引导** | `osfmk/arm64/psci_smp.c` + `boot/src/run.c` | 6×Oryon-M (`0x000..0x500`) + 2×Oryon-L (`0x10000`, `0x10100`)，`smc` | 上游单移位仅覆盖 `0..5` 核；`patches/kernel-0003` 通过 `PSCI_AFFINITY_INFO` 回退探测 `Aff2=1` 并修正 `E/P` 核心标记 | 低风险（`cpus=1` 与 `cpus=8` 均已闭环） | **已通过设备测试 (H-94：8 核全部上线)** |
| **ARM64e / 标准 PAC** | `HAS_STD_PAC` (`pac_std_asm.h`, `boot/src/{pac,othercore,run}.c`, `patches/kernel-0037, 0039`) + `tools/pac_check.c` | Qualcomm Oryon 原生 ARMv9 PAC (QARMA3 + FEAT_FPAC) | 默认已切为 `XNU_ARCH=arm64e`；`patches/kernel-0037` 修复核 0 直接引导次核 PAC 交接（`other_cpu_start.probe_keys_pa` / `psci_by_hvc` / `secondary_cpu_entry` 刷 cache + `PSCI_VERSION` 锁存）与 `env.sh`/`xnu-clang` 编译参数；`patches/kernel-0039` 补齐 `commpage.c` 对 `ID_AA64ISAR1.APA / ID_AA64ISAR2.APA3` 检测，真机 `sysctl` 实测 `FEAT_PAuth/FEAT_PAuth2/FEAT_FPAC = 1` | 低风险（8 核 SMP + 用户态 4 项实测全通，零 FPAC 故障） | **已完成真机验收 (H-142, H-145：8 核 `arm64e` + `FEAT_PAuth/PAuth2/FPAC=1` + `/sbin/pac_check` 4 项全过)** |
| **SoC GPIO (TLMM)** | `drivers/board/tlmm.h` | `pinctrl@f000000` (`qcom,sun-tlmm`), GPIO 0 = **`0x0f100000`** (`size 0x102000`) | **两项重大纠偏**：① 旧版 `soc.dtsi` 误填 `0x07760000`（音频岛 `lpi_pinctrl`，H-86）；② SM8750 `gpio32..35` 带 `EGPIO_PRESENT`（`BIT(11)=0x800`），须置 `EGPIO_APPS`（`BIT(12)=0x1000`，对应 DT `qcom,apps`）才由 APSS TLMM 接管（H-115/H-116）。注意 `qcom,gpios-reserved = <36..39, 74, 48..51>` 属 TZ/hyp 保护引脚，**严禁触碰**！ | **高危红线**：绝不可访问 `gpios-reserved` 列表中的引脚，否则直接触发 XPU/TZ 保护异常 | **已在真机验证读回 (`gpio32..35/114/161/162`, H-115)** |

---

## 2. 电源、时钟、温控与总线层

| 驱动 / 模块 | 上游路径 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **SPMI PMIC Arbiter** | `drivers/board/spmi.h` | Bus 0 (`qcom,spmi@c42d000`): `core=0xc400000`, `cnfg=0xc42d000`, `obsrvr=0xc440000`, `chnls=0xc500000`, `ee=0`, `bus=0` | 真机实测版本 **`0x70020000`，896 通道**；H-95..H-97 实证读通道，**H-134 首次实证 SPMI v7 写通道（`PM8550 GPIO1 0x188 ch=608 owner=0`, `ARB_V7_WRITE_CHANNEL=0x1000`）拉高与恢复全通** | 读写通道均已真机验证（写前必须校验 `owner == 0`） | **读写通道均已通过设备测试 (H-95..H-97, H-134)** |
| **PMIC 按键 (`buttons-pmic`)** | `drivers/board/buttons.c` | 电源键：PMK8550 `pon@1300` (`0x013`, ch501)；音量上：PM8550 `GPIO6` (`0x18d`, ch618) | 真机实测 PON gen3 (`0x01/0x01`)、GPIO6 (`0x10/0x13`)，owner 均为 system 0；三键 pressed+released 成对记录，1256 次总线读 0 失败 | 纯只读轮询（60 Hz），安全稳定 | **已通过设备测试 (H-97)** |
| **PMIC RTC** | `drivers/board/rtc.c` | PMK8550 `rtc@6100` (`0x061`, `qcom,pmk8350-rtc`) | 去掉 `rtc=0` 后真机实测 `slave 0, 0x6100, channel 51, type 0x7` 正常读取 `hw.rtc_seconds`（H-118） | 低风险（纯只读 observer） | **已完成真机验收 (H-118)** |
| **温度传感器 (`thermal`)** | `drivers/board/thermal.c` | 4×TSENS v2: `0xc228000`, `0xc229000`, `0xc22a000`, `0xc22b000` | 真机 4 路 TSENS 35–40 °C 稳态（trip 62.8 / 95.0 °C）；因 `set limits 0`，依赖 `scmi_perf.c` 的 `sustained` 做顶回退交接 | 低风险；凉机降档 step 动作待复验 (H-105) | **已通过设备测试 (H-102/H-104，step 待凉机复验)** |
| **CPU 调频 (`cpufreq-scmi`)** | `drivers/board/scmi_perf.c` | `qcom,scmi` (`shmem=0x17b4e000`), `qcom,cpucp@17830000` (`tx=0x17830000`, `rx=0x16430000`, ch0 `+0x100`) | `patches/kernel-0007` 补齐 `scmi_perf_doorbell=2` 双字门铃与 `sustained` 顶回退；真机实证 SCMI 4.0、2 域（`3532800 kHz @ L17` / `4089600 kHz @ L15`），启动由 35 s 降至 **7.334 s** | 低风险；热机时固件 LMh 可能返回 `status -2` 拒升档（驱动已安全回退） | **已通过设备测试 (H-100/H-101/H-104)** |
| **RPMh / DDR 带宽投票** | `drivers/board/ddr.c`, `rpmh.h`, `cmd_db.h` | `cmd-db=0x81c60000` (`0x20000`), `apps_rsc drv-2=0x16520000`, `tcs-offset=0xd00` | **关键差异 (H-88)**：`haotian` DT 中 `qcom,dcvs-fp` 的 BCM 名为 **`MC4` / `SH5`**（而非 SM7325 的 `MC0` / `SH0`）！`ddr=1` 只读打印 `cmd-db` 资源名，不会误写 | 严禁直接开 `ddr=2`；先用 `ddr=1` 只读核实 `cmd-db` 中的真实 BCM 资源名 | **地址已入 `soc.dtsi`，待只读探测** |

---

## 3. 显示、触控、存储、GPU 与外设层

| 驱动 / 模块 | 上游路径 / 来源 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **帧缓冲显示 (`MiniIOMobileFramebuffer`)** | `drivers/iokit/MiniIOMobileFramebuffer.cpp` (`patches/kernel-0045`) | `1440×3200` 32bpp @ `0xFC800000` (`qcom,mdss_dsi_o2_42_02_0a_dsc_cmd`, `AV154BK03TBJ9`) | ABL 已点亮面板；H-93 真机实拍确认 `console_scale=2` 16×32 大字体；`kernel-0045` 保留 `metal=1` (`HakiosMetal`) 并新增 `metal=2` 发布 `AnnibaleMetal` / `AnnibaleMetalDevice` | 无寄存器写风险（纯内存帧缓冲写入）；`setProperties` 白名单仅接受当前模式插件名或空串 | **基础显示已完成验收 (H-93, H-144)；`metal=2` 已实现待真机验证** |
| **MIPI DCS 硬件背光 (`backlight`)** | `drivers/board/backlight.c` | `dsi0=0xae94000` (v2.9), `dispcc=0xaf00000` (`gdscr=0x9000`, `cfg_gdscr=0x9004`, `ahb=0x80b0`), `gcc=0x100000` (`disp_ahb=0x27004`)，亮度 `15..0x3fff` | 真机实测 `backlight=2` 写 `0x51` 屏幕变亮 (H-110)；**H-113 离线审计抓出上游 `ml_io_map(dispcc, 0x4000)` 越界映射与 `POLL_CFG_GDSCR` (`+4` bit 16)**，已在 `kernel-0007` 扩至 `0x10000` 并恢复断电保护，**H-114 真机零警告一次通过验证、屏幕正常变亮** | 低风险（已通过真机与全套主机断电单测） | **已完成真机复验 (H-110, H-114)** |
| **触控 (`Synaptics S3910P`)** | `drivers/board/synaptics.c` (`patches/kernel-0008`，含 `tlmm.h` `EGPIO_APPS` 修复) | `/soc/qcom,qupv3_1_geni_se@ac0000/spi@a80000/synaptics_tcm@0`（**`S3910VA0A0-15.20`**, `build 4432581`）：SPI `gpio32..35` (`EGPIO_APPS BIT 12` + Mode-0 GPIO SPI)，`clocks=<0x23140 0x23144 0x18004>`，`vote=0x52008 <18..22>`，`rst=161`，`irq=162`，`iovdd=ldob12` (`0x40b00`, 1.8V)，`avdd=TLMM gpio114`，`1439×3199` | 真机实证 `GENI FIFO` 被禁用（`0x201029e4`）自动回退 Mode-0 GPIO SPI；攻克 `TLMM BIT(12)`、1708 B `0xc0` 大帧（`SYNA_MAX_PAYLOAD=4096`）与 HBP→LBP（`DC 0x11=2`），保留固件原生 128 B `GET_REPORT_CFG`（零闪存/配置写入） | 低风险（已真机实证干净 `quiesce` 断电与全部引脚恢复） | **已完成真机验收 (H-115..H-117：3 指坐标 559 帧 0 错，54.9 °C)** |
| **UFS 4.0 存储** | `drivers/board/ufs.c`, `ufshc.c`（`patches/kernel-0017..0027, 0042, 0044`） | `ufshc@1d84000` (`VER=0x400, HW=0x60010000`) + `phy@1d80000` (`sm8750-qmp-ufs-phy`) + **三星 `KLUFG4NHHB-F0G1` rev `1700`（512GB / 490 GiB）** | `OpenDuet` 无驻留 `UFSDxe`；H-131 实证 ABL 退出前发 `WLUN 0xD0 SSU PC=3 (UFS-PowerDown)`；H-132 唤醒读通 LUN 0 64 分区 GPT；`kernel-0042/0044` 注册 `/dev/ufs_darwin` 只读块设备（`ufs_probe=4`），将活体 DMA 迁至 **`0xBD000000`**（严格避让 `0xB9000000..0xBD000000` 64 MiB 载荷窗）、4 KiB 整块直读免 bounce `memcpy`、`ufs_serve` 补 `buf_map()` 回退并以 `!FAKEKERNEL_H` 隔离裸机探测使 `ufs_driver_test` 52 项全绿 | 硬白名单纯只读（零闪存介质写入）；严禁开启 `ufs_write`（见 `DECISIONS.md` D-12/D-13） | **只读唤醒与 GPT 已完成验收 (H-129..H-132)；Phase 8A 块设备与 `0xBD000000` DMA 已实现（主机 52 项单测全绿，待真机验证）** |
| **USB (DWC3 + eUSB2)** | 无内核驱动；OpenDuet `opencore-0008`：`Platform/OpenDuet/DuetUsbHw.c` + `DuetUsbGadget.c` | `dwc3@a600000` + `hsphy@88e3000` + `ssphy@88e8000` + PMIH010x `eusb2-repeater@fd00`（slave 7，外设 `0xfd00`）；`tcsrcc` USB2 clkref `0x0f206008` bit0、`gcc` `QUSB2PHY_PRIM_BCR` `0x00112000` bit0 | H-51/H-55 证实 DWC3 寄存器存活；H-64 证实 USB2 受阻于 PMIC SPMI `eusb2-repeater`。A-14 按主线 `phy-qcom-eusb2-repeater`/`phy-qcom-m31-eusb2`/`dwc3` + K90 裸机 SPMI 在 OpenDuet 内实现 USB2 HS 设备栈与 `HAKIOS_USB_DEVICE_GUID` 协议（DTB 解析 dwc3/hsphy/repeater 与调参；`docs/USB_DEVICE_STACK.md`） | 仅写 USB 链路寄存器 + 2 个 USB2 clk/reset 位；不触碰其它 PMIC/GPIO/闪存/分区；HS-only（无 QMP SS PHY） | **已实现/已编译/主机自测通过 + H-147 真机只读取证（DTB/iomem/sysfs 全部硬件常量一致，A-15 修复 override 容量）；USB 枚举待 H-148 起验收** |
| **GPU (`Adreno 830` / Gen8)** | `drivers/board/adreno_gen8.c` + `adreno.c` + `drivers/iokit/BoardGPU.cpp` (`patches/kernel-0009..0016, 0038, 0040..0041, 0045`) + `tools/gpu_check.c` + `tools/gpu_render.c` | `chipid 0x44050001`, **`speed_bin=232` (`0xe8`)**, `12 MiB GMEM` (`base=0x04000000`), `160..832 MHz` GMU DCVS, `HBB=16`: `gpu=0x3d00000`, `gmu=0x3d37000`, `gpucc=0x3d90000`, `smmu=0x3da0000` (`cb=21, smrg=24`, CB0 SID 0/1 动态页表池, CB2 SID 5, **CB3 SID 2 安全抢占 `0xf0000000+0x20e0000`**), `cx-misc=0x3d9e000`, `rscc=0x3d50000`, `zap_region=0x9b09a000` (`0x2000`), `gen80000_gmu.bin`/`sqe.fw`/`aqe.fw`/`zap.mbn` (`e8890669…`) | H-119..H-128 内核 Steps 1–12；H-143 常驻 `HakiosGPU`；H-144 `/sbin/gpu_render` `1440×3200` OLED 渲染（`11/11 PASS`）；H-145 活体 GMU 动态 DCVS（`160->342 MHz`, `4077->1911 us/f`, `2.13×`）；H-146 验收 `adreno8=14` HWSCHED + 安全 CB3 + 双环 `RB0`/`RB1` 硬件抢占（`5.25×` 胜出）；**`kernel-0045` 补齐 `GPU_ID=830`/`GMEM_BASE=0x04000000`、`AnnibaleGPU` (`IOGPU`) 别名、24B `annibale_gem_new` (`handle+iova`) 与 `type==1` RunningBoard 客户端（`HakiosGPU` 零回归）** | 低风险（严禁对 `ml_io_map_wcomb` 调用 `ml_io_unmap` 或非对齐 `memcpy`） | **Steps 1–14 + `HakiosGPU` + OLED 渲染 + GMU DCVS + HWSCHED 双环抢占已完成验收 (H-119..H-128, H-143..H-146)；`AnnibaleGPU` 兼容层已实现待真机验证** |
| **扬声器功放 (`CS35L43` ×2)** | `drivers/board/cs35l43.c` (`patches/kernel-0028`，参考 `dada` `hakios_dada_amp.c` + `i2c_gpio.h`) | `i2c@980000` (`gpio64/65`): Bottom `@0x40` (`rst=gpio107`, `irq=gpio84`), Top `@0x42` (`rst=gpio108`, `irq=gpio66`)；同总线 `@0x43` 为 `cs40l26a` 马达 | H-133 真机实证 `gpio107/108` 带 `EGPIO_PRESENT (0x801)`，经 `tlmm.h` `EGPIO_APPS` 拉高 5 ms 后 100 kHz GPIO I2C 读出双功放 **`DEVID=0x35a42 REVID=0xa1 FABID=0x69`** 并干净恢复引脚 | 低风险（只读 I2C 探测已过；后续接 ADSP/LPAIF + `cs35l43-dsp1-spk-prot.wmfw` 出声） | **Stage 1 双功放只读 DEVID 识别已通过设备测试 (H-133)** |
| **线性马达 (`Cirrus CS40L26A-A1`)** | `drivers/board/cs35l43.c` (`patches/kernel-0029..0030`) | `i2c@980000` (`gpio64/65`) `@0x43`，`rst = PM8550 GPIO1 (SPMI 0x188 ch=608 owner=0)`，`irq = gpio197`，`f0-default = 0x208000 (130 Hz)`（注：`PMIH010x hv-haptics@f000` DT 为 `disabled` 且 `0x7f0/0x7f2` `owner=3`） | H-134..H-137 真机实证：经 SPMI v7 写通道拉高 `PM8550 GPIO1` 读出 `DEVID=0x40a260 REVID=0xa1`；通过 Halo DSP 邮箱 `0x00013020` 与 A1 ROM 控表（`0x02807008..7010`）实测 **130 Hz / 200 ms 纯净无破音共振振动**（`BUZZ_LEVEL=0x48` 消除 `BST_IPK` 限流位 Bit 23，`eint1=0xc0020000`），并经 `PAUSE + ALLOW_HIBERNATION` 实现无啪声软关断 | 低风险（已通过实机物理振动 + 零故障中断寄存器验收） | **已完成真机验收 (H-134..H-137：130 Hz / 200 ms 无破音共振振动 + 软关断)** |
| **蓝牙 (`FastConnect 7900 / WCN7861 / Peach v2`, `Bluetooth 6.0`)** | `drivers/board/bt_uart.c` + `bt_host.c` (`patches/kernel-0031..0036`) | `QUP2 SE6` (`uart@898000`, `wrapper=0x8c0000`, `gpio24..27` mux 1, **8 Mbps** = `128 MHz GPLL0_MAIN*16/75`, `div=1`, `SE_UART_MANUAL_RFR=0x2ac`), `enable_ppid=0x58a` (`VIN-1`), `sleep_clk=0x0ba` (`32.768 kHz`), `wcn_sw=gpio18/19` func 1, `AOSS QMP 0x0c300000 + IPCC 0x00406000` (`wlan_pdc s5f`), 8 路 RPMh HPM + `rfclka1` | H-138..H-141 全栈真机验收闭环：① GENI 打包修复 + `sleep_clk(0x0ba)` + `gpio18/19` + AOSS QMP + HPM；② `SE(0x2ac)=0x80000002` 切 **8 Mbps ACK (`st=0x1`)** → `brhperifw20.tlv` (`61 ms`) + `brhperinv20.bin` (`15 ms`) + `PERI RESET` → `tmel_peach_20.elf` (`146 ms`) → `ACTIVATE BT` → `brhbtfw20.tlv` (`659 ms`) + `brhbtnv20.bin` (`370 ms`) → `HCI_Reset`；③ 实证 **`patch 0x6d50→0x80ab`, `hci=14/lmp=14 (BT 6.0) mfr=0x1d`, `BD_ADDR 02:87:50:15:00:01`**；④ 经 IBS 感知传输层移交 Darwin **`BoardBluetooth`**（`"bluetooth"`、`/dev/btwake`、Skywalk `com.apple.uart.sk.bluetooth`） | 低风险（`bt=2 bt_peri=1` 全链真机验收，`quiesce` 干净释放全部时钟、供电与引脚；进入 iOS 桌面直接对接 `bluetoothd`） | **已完成真机验收 (H-138..H-141：8 Mbps Bluetooth 6.0 全固件引导 + Darwin `BoardBluetooth` 正式注册)** |
| **Wi-Fi (`FastConnect 7900 / Peach v2`, `0x110e`)** | **需新增**（PCIe RC + MHI） | `pcie@1c00000` (`0000:01:00.0`, PCI ID `0x110e`, `wlan_en=gpio16`) | 不同于上游 SM7325 AHB `wcn6750` 与 `WCN7850 (0x1107)` | 后期模块（Phase 6） | **未实现** |

---

## 4. 2026-12-16 审计补充（证据 A-00..A-09；未新增真机测试）

| 驱动/专项 | 结论 | 依据 |
|---|---|---|
| **Darwin 触觉全链路（CS40L26A + AHSFirmwareReadyNotifier + HakiosAudio Actuator）** | 内核服务侧在最新视频构建中已启动并注册通知器；**用户态无任何打开 `/dev/hakios-haptic`/写 Actuator 波形日志** → 系统级触觉未验收；新增 `kernel-0073` 诊断日志定位 `start_io` | `docs/HAPTICS_BRINGUP.md`、视频 A-01 |
| **gpu2-metal heap 分配** | 已定位：客户端自选 131,072 B 堆（2×65,536）装不下第二块 69,632 B 纹理（查询与分配同为 69,632@4096）；dada 前端拒绝后有独立纹理兜底；A-12 新增 0003 纯诊断（拒绝字段/建堆/兜底计数）；是否影响桌面待真机 | 视频 A-01（90 s 截图）；`docs/GPU_HEAP_BRINGUP.md` |
| **自动亮度（ALS）** | 未实现：无 haotian 器件定位/驱动/IOKit 服务；仅手动 DCS 背光已验收（H-110/H-114） | `docs/ALS_BRINGUP.md` |
| **电池状态 / 充电** | 未接线：`battery.c`(battery-uefi)、`adsp.c` battmgr、`BoardBattery.cpp` 为上游通用实现，haotian 无启用参数/证据；充电控制写入前必须确认真实 charger 器件与保护条件 | `docs/BATTERY_CHARGING_BRINGUP.md` |
| **Wi-Fi（WCN7861 PCIe 0x110e）** | 未实现：`wifi.c` 是 WCN6750/WPSS 路径，不可套用；需按 PCIe RC→PHY→MHI→固件→ath12k/Skywalk 分阶段 | `docs/WIFI_BRINGUP.md` |
| **基带/蜂窝** | 未实现/未适配：`mpss.c`/`qmi.c` 为通用栈，haotian 无节点与启用记录；只读取证先行，严禁 NV/IMEI/校准写入 | `docs/MODEM_BRINGUP.md` |
| **蓝牙回归风险** | H-141 验收有效，但 `pack-darwin26-boot.sh` 默认 boot-args 不含 `bt=2 bt_peri=1`，最新录屏未启用 → 默认镜像不会自动加载蓝牙固件 | `docs/REGRESSION_MATRIX.md`、pack 脚本 |
| **构建完整性** | 75+7 补丁顺序应用通过；`kernel-0071` 重号已改 `0072`；新增 `kernel-0073/0074/0075/0076`（诊断/重试/错误可见性）与 manifest、`--static/--built/--pack` 门禁、`pack_record.py`、`haptic_check` | `docs/BUILD_INTEGRITY.md` |
| **触觉独立测试工具** | `tools/haptic_check.c`（`tap`/`hold`/`seq`，仅用 `/dev/hakios-haptic` 现有写接口，≤5 脉冲/≤3 s）；CI 构建并进 `root.img:/sbin` 与 Darwin 树 `bin/` | `docs/HAPTICS_BRINGUP.md` §7；A-12.4 |
| **boot.img 指纹** | `scripts/pack_record.py`：打包后落盘 `<img>.sha256` + `<img>.build.json`；`pack-darwin26-boot.sh`/`fetch-ci-and-pack.sh`/`boot-now.sh` 接线；`verify-build-gates.sh --pack` 门禁 | `docs/BUILD_INTEGRITY.md`；A-12.6 |
| **帧缓冲控制台** | `fb_console_keep` 默认 0；`--fb-console-keep 0|1` 打包选项；`keep=1` 时 `show()` 不呈现用户态帧（视频现象来源），`keep=0` 首帧释放控制台 | `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`；A-12.3 |

---

## 5. 六层产品 Profile 与身份相关说明（2026-12-26，`port/iphone17promax`）

- 身份与硬件分层：`product/iphone17promax.json`、`scripts/product_profile.py`、`tools/hakios_product_profile.h`；完整表见 `HARDWARE_MATRIX.md` §5 与 `IPHONE17PROMAX_MIGRATION_STATUS.md` §1。
- `tools/mkxpc.c` 的音频 tunings 目录名与 `EventTimingProfiles` 文件名、`tools/inject_calls.m` 的 UI 屏幕回退尺寸已改由生成头文件的 `HAKIOS_PRODUCT_*` 宏提供（值与当前基线等价）；`AID8023`/`V57`/`D93` 等不再散落在代码里。
- loader 侧 `model-number`/`region-info`/`regulatory-model-number` 的默认值仍在 `arch/arm64/boot/src/run.c`，但已可由 payload 的 cmdline 覆盖（`patches/kernel-0142-product-identity-bootargs.patch`）。
- 待办（真机，`PENDING_DEVICE_TEST`）：`hw.memsize` 与 12/16 GB 规格确认、1320×2868→1440×3200 的 DPU 缩放与触摸映射（D-01..D-05）。

---

## 5. 六层产品 Profile 与身份相关说明（2026-12-26，`port/iphone17promax`）

- 身份与硬件分层：`product/iphone17promax.json`、`scripts/product_profile.py`、`tools/hakios_product_profile.h`；完整表见 `HARDWARE_MATRIX.md` §5 与 `IPHONE17PROMAX_MIGRATION_STATUS.md` §1。
- `tools/mkxpc.c` 的音频 tunings 目录名与 `EventTimingProfiles` 文件名、`tools/inject_calls.m` 的 UI 屏幕回退尺寸已改由生成头文件的 `HAKIOS_PRODUCT_*` 宏提供（值与当前基线等价）；`AID8023`/`V57`/`D93` 等不再散落在代码里。
- loader 侧 `model-number`/`region-info`/`regulatory-model-number` 的默认值仍在 `arch/arm64/boot/src/run.c`，但已可由 payload 的 cmdline 覆盖（`patches/kernel-0142-product-identity-bootargs.patch`）。
- 待办（真机，`PENDING_DEVICE_TEST`）：`hw.memsize` 与 12/16 GB 规格确认、1320×2868→1440×3200 的 DPU 缩放与触摸映射（D-01..D-05）。
