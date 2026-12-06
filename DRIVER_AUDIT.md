# DRIVER_AUDIT — Xiaomi 15 Pro (`haotian` / SM8750) 驱动兼容性与风险审计

> **审计准则**：相同 SoC（SM8750）≠ 相同板级硬件；编译通过 / 静态分析可行 / 他机可用 ≠ 本机完成。未经前置供电与时钟核验严禁主动读写高危寄存器。

## 1. 平台与核心基础设施层

| 驱动 / 模块 | 上游路径 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **GICv3 中断控制器** | `osfmk/arm64/gic_v3_irq.c` | `interrupt-controller@16000000` (`dist=0x16000000`, `redist=0x16080000`, `stride=0x40000`, `size=0x200000`) | 地址取自真机 FDT (H-06)；8 核 × 256 KB = 2 MB | 低风险；loader 按 `io-base=0x100000` 转换偏移 (H-19) | **已在真机早期内核启动中运行 (H-82)** |
| **ARM Generic Timer** | XNU `osfmk/arm64` | `timer@16800000` (`19.2 MHz`, `0x124F800`) | 真机 FDT 实证 (H-07) | 系统计数器 `CNTVCT_EL0` 已在真机 OpenDuet 延时实测有效 (H-54/H-55) | **已通过设备测试** |
| **PSCI SMP 多核引导** | `osfmk/arm64/psci_smp.c` + `boot/src/run.c` | 6×Oryon-M (`0x000..0x500`) + 2×Oryon-L (`0x10000`, `0x10100`)，`smc` | 上游单移位仅覆盖 `0..5` 核；`patches/kernel-0003` 通过 `PSCI_AFFINITY_INFO` 回退探测 `Aff2=1` 并修正 `E/P` 核心标记 | 低风险（`cpus=1` 与 `cpus=8` 均已闭环） | **已通过设备测试 (H-94：8 核全部上线)** |
| **ARM64e / 标准 PAC** | 待引入 (`dada` `HAS_STD_PAC`) | Qualcomm Oryon 原生 ARMv9 PAC | 当前 `common` 构建为 `XNU_ARCH=arm64`（无内核 PAC 签名，运行静态 `OpenLaunchd` 无需 PAC）；进入 iOS 26 `arm64e` 共享缓存阶段需移植 `dada` 的 `HAS_STD_PAC` 或 `pacstrip` | 高复杂度（异常进出切换 IA/IB/DA/DB/GA 密钥，见 `dada/base/docs/ARM64E.md`） | **未实现（Phase 7）** |
| **SoC GPIO (TLMM)** | `drivers/board/tlmm.h` | `pinctrl@f000000` (`qcom,sun-tlmm`), GPIO 0 = **`0x0f100000`** (`size 0x102000`) | **两项重大纠偏**：① 旧版 `soc.dtsi` 误填 `0x07760000`（音频岛 `lpi_pinctrl`，H-86）；② SM8750 `gpio32..35` 带 `EGPIO_PRESENT`（`BIT(11)=0x800`），须置 `EGPIO_APPS`（`BIT(12)=0x1000`，对应 DT `qcom,apps`）才由 APSS TLMM 接管（H-115/H-116）。注意 `qcom,gpios-reserved = <36..39, 74, 48..51>` 属 TZ/hyp 保护引脚，**严禁触碰**！ | **高危红线**：绝不可访问 `gpios-reserved` 列表中的引脚，否则直接触发 XPU/TZ 保护异常 | **已在真机验证读回 (`gpio32..35/114/161/162`, H-115)** |

---

## 2. 电源、时钟、温控与总线层

| 驱动 / 模块 | 上游路径 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **SPMI PMIC Arbiter** | `drivers/board/spmi.h` | Bus 0 (`qcom,spmi@c42d000`): `core=0xc400000`, `cnfg=0xc42d000`, `obsrvr=0xc440000`, `chnls=0xc500000`, `ee=0`, `bus=0` | 真机实测版本 **`0x70020000`，896 通道**（超出 v5 的 512 上限）；`patches/kernel-0007` 扩至 `ARB_MAX_CHANNELS_V7=1024` 与 `ARB_V7_CORE_SIZE=0x3000` 并更新主机单测 | 读通道（observer）已验证稳定；写通道（`chnls`）启用前仍须单独核验 owner | **读通道已通过设备测试 (H-95..H-97)** |
| **PMIC 按键 (`buttons-pmic`)** | `drivers/board/buttons.c` | 电源键：PMK8550 `pon@1300` (`0x013`, ch501)；音量上：PM8550 `GPIO6` (`0x18d`, ch618) | 真机实测 PON gen3 (`0x01/0x01`)、GPIO6 (`0x10/0x13`)，owner 均为 system 0；三键 pressed+released 成对记录，1256 次总线读 0 失败 | 纯只读轮询（60 Hz），安全稳定 | **已通过设备测试 (H-97)** |
| **PMIC RTC** | `drivers/board/rtc.c` | PMK8550 `rtc@6100` (`0x061`, `qcom,pmk8350-rtc`) | 去掉 `rtc=0` 后真机实测 `slave 0, 0x6100, channel 51, type 0x7` 正常读取 `hw.rtc_seconds`（H-118） | 低风险（纯只读 observer） | **已完成真机验收 (H-118)** |
| **温度传感器 (`thermal`)** | `drivers/board/thermal.c` | 4×TSENS v2: `0xc228000`, `0xc229000`, `0xc22a000`, `0xc22b000` | 真机 4 路 TSENS 35–40 °C 稳态（trip 62.8 / 95.0 °C）；因 `set limits 0`，依赖 `scmi_perf.c` 的 `sustained` 做顶回退交接 | 低风险；凉机降档 step 动作待复验 (H-105) | **已通过设备测试 (H-102/H-104，step 待凉机复验)** |
| **CPU 调频 (`cpufreq-scmi`)** | `drivers/board/scmi_perf.c` | `qcom,scmi` (`shmem=0x17b4e000`), `qcom,cpucp@17830000` (`tx=0x17830000`, `rx=0x16430000`, ch0 `+0x100`) | `patches/kernel-0007` 补齐 `scmi_perf_doorbell=2` 双字门铃与 `sustained` 顶回退；真机实证 SCMI 4.0、2 域（`3532800 kHz @ L17` / `4089600 kHz @ L15`），启动由 35 s 降至 **7.334 s** | 低风险；热机时固件 LMh 可能返回 `status -2` 拒升档（驱动已安全回退） | **已通过设备测试 (H-100/H-101/H-104)** |
| **RPMh / DDR 带宽投票** | `drivers/board/ddr.c`, `rpmh.h`, `cmd_db.h` | `cmd-db=0x81c60000` (`0x20000`), `apps_rsc drv-2=0x16520000`, `tcs-offset=0xd00` | **关键差异 (H-88)**：`haotian` DT 中 `qcom,dcvs-fp` 的 BCM 名为 **`MC4` / `SH5`**（而非 SM7325 的 `MC0` / `SH0`）！`ddr=1` 只读打印 `cmd-db` 资源名，不会误写 | 严禁直接开 `ddr=2`；先用 `ddr=1` 只读核实 `cmd-db` 中的真实 BCM 资源名 | **地址已入 `soc.dtsi`，待只读探测** |

---

## 3. 显示、触控、存储、GPU 与外设层

| 驱动 / 模块 | 上游路径 / 来源 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **帧缓冲显示 (`MiniIOMobileFramebuffer`)** | `iokit/Kernel/MiniIOMobileFramebuffer.cpp` | `1440×3200` 32bpp @ `0xFC800000` (`qcom,mdss_dsi_o2_42_02_0a_dsc_cmd`, `AV154BK03TBJ9`) | ABL 已点亮面板；H-93 真机实拍确认 `console_scale=2` 16×32 大字体在 XNU 与 `OpenLaunchd` Shell 清晰可读 | 无寄存器写风险（纯内存帧缓冲写入） | **已通过设备测试 (H-93)** |
| **MIPI DCS 硬件背光 (`backlight`)** | `drivers/board/backlight.c` | `dsi0=0xae94000` (v2.9), `dispcc=0xaf00000` (`gdscr=0x9000`, `cfg_gdscr=0x9004`, `ahb=0x80b0`), `gcc=0x100000` (`disp_ahb=0x27004`)，亮度 `15..0x3fff` | 真机实测 `backlight=2` 写 `0x51` 屏幕变亮 (H-110)；**H-113 离线审计抓出上游 `ml_io_map(dispcc, 0x4000)` 越界映射与 `POLL_CFG_GDSCR` (`+4` bit 16)**，已在 `kernel-0007` 扩至 `0x10000` 并恢复断电保护，**H-114 真机零警告一次通过验证、屏幕正常变亮** | 低风险（已通过真机与全套主机断电单测） | **已完成真机复验 (H-110, H-114)** |
| **触控 (`Synaptics S3910P`)** | `drivers/board/synaptics.c` (`patches/kernel-0008`，含 `tlmm.h` `EGPIO_APPS` 修复) | `/soc/qcom,qupv3_1_geni_se@ac0000/spi@a80000/synaptics_tcm@0`（**`S3910VA0A0-15.20`**, `build 4432581`）：SPI `gpio32..35` (`EGPIO_APPS BIT 12` + Mode-0 GPIO SPI)，`clocks=<0x23140 0x23144 0x18004>`，`vote=0x52008 <18..22>`，`rst=161`，`irq=162`，`iovdd=ldob12` (`0x40b00`, 1.8V)，`avdd=TLMM gpio114`，`1439×3199` | 真机实证 `GENI FIFO` 被禁用（`0x201029e4`）自动回退 Mode-0 GPIO SPI；攻克 `TLMM BIT(12)`、1708 B `0xc0` 大帧（`SYNA_MAX_PAYLOAD=4096`）与 HBP→LBP（`DC 0x11=2`），保留固件原生 128 B `GET_REPORT_CFG`（零闪存/配置写入） | 低风险（已真机实证干净 `quiesce` 断电与全部引脚恢复） | **已完成真机验收 (H-115..H-117：3 指坐标 559 帧 0 错，54.9 °C)** |
| **UFS 4.0 存储** | `drivers/board/ufs.c`, `ufshc.c`（`patches/kernel-0017..0027`） | `ufshc@1d84000` (`VER=0x400, HW=0x60010000`) + `phy@1d80000` (`sm8750-qmp-ufs-phy`) + **三星 `KLUFG4NHHB-F0G1` rev `1700`（512GB / 490 GiB）** | `OpenDuet` 无驻留 `UFSDxe`；H-131 实证 ABL 退出前发 `WLUN 0xD0 SSU PC=3 (UFS-PowerDown)`；H-132 经 RPMh 8 轨 + Pin 215 `UFS_RESET` (`0x0f1e2004/0x0f1e3000`) + `HCE` + `DME_LINKSTARTUP` (`7.89 ms`) + `fDeviceInit` 在 `< 4 GiB` DMA (`0xBC000000`) 跑通 LUN 0 只读 `TUR / INQUIRY / CAPACITY / GPT`（64 分区） | 硬白名单纯只读（零闪存介质写入）；严禁开启 `ufs_write`（见 `DECISIONS.md` D-12） | **只读唤醒与 GPT 分区识别已完成真机验收 (H-129..H-132)** |
| **USB (DWC3 + eUSB2)** | 无内核驱动 | `dwc3@a600000` + `hsphy@88e3000` + `ssphy@88e8000` + PMIH010x `eusb2-repeater@fd00` | H-51/H-55 证实 DWC3 寄存器存活，H-64 证实 USB2 受阻于 PMIC SPMI `eusb2-repeater` | 裸机 `OpenDuet` 重写整套 PHY/中继器已叫停 (`DECISIONS.md` D-02) | **存在架构阻塞（已规避）** |
| **GPU (`Adreno 830` / Gen8)** | `drivers/board/adreno_gen8.c` (`patches/kernel-0009..0016`，参考 Linux `a8xx` + `k90` `adreno8/`) | `chipid 0x44050001`, **`speed_bin=232` (`0xe8`)**: `gpu=0x3d00000`, `gmu=0x3d37000`, `gpucc=0x3d90000`, `smmu=0x3da0000` (`cb=21, smrg=24`, CB0 SID 0/1, CB2 SID 5), `cx-misc=0x3d9e000`, `rscc=0x3d50000`, `zap_region=0x9b09a000` (`0x2000`), `gen80000_gmu.bin`/`sqe.fw`/`aqe.fw`/`zap.mbn` (`e8890669…`) | H-119..H-128 真机 12 步内核闭环全通：CX GDSC `132 µs` → CB2 → GMU CM3 `fw_init=0x100` → HFI v2.7.1 + START/DCVS → `OOB_GPU` `359 µs` 唤醒 GX → CB0 (`scm_ap=0`) + `CP_INIT` (`133 µs`) + `CP_MEM_WRITE 0x600dc0de` (`8 µs`) → **PAS 13 `gen80000_zap.mbn` (`0x9b09a000`, `17.1 ms`) + `CP_SET_PROTECTED_MODE(0)` (`8 µs`) + 非安全态 `CP_MEM_WRITE 0xcafebabe` (`8 µs, BR=24/24, cb0_fsr=0x400`, `38.0 °C`)**。严禁对 `ml_io_map_wcomb` 调用 `ml_io_unmap` 或非对齐 `memcpy` | 内核 bring-up 已闭环；后续接入 HWSCHED / BO / IOKit Metal 服务（Phase 7 用户态） | **Steps 1–12 内核闭环已完成真机验收 (H-119..H-128)** |
| **扬声器功放 (`CS35L43` ×2)** | `drivers/board/cs35l43.c` (`patches/kernel-0028`，参考 `dada` `hakios_dada_amp.c` + `i2c_gpio.h`) | `i2c@980000` (`gpio64/65`): Bottom `@0x40` (`rst=gpio107`, `irq=gpio84`), Top `@0x42` (`rst=gpio108`, `irq=gpio66`)；同总线 `@0x43` 为 `cs40l26a` 马达 | H-133 真机实证 `gpio107/108` 带 `EGPIO_PRESENT (0x801)`，经 `tlmm.h` `EGPIO_APPS` 拉高 5 ms 后 100 kHz GPIO I2C 读出双功放 **`DEVID=0x35a42 REVID=0xa1 FABID=0x69`** 并干净恢复引脚 | 低风险（只读 I2C 探测已过；后续接 ADSP/LPAIF + `cs35l43-dsp1-spk-prot.wmfw` 出声） | **Stage 1 双功放只读 DEVID 识别已通过设备测试 (H-133)** |
| **线性马达 (`PMIH010x HV-Haptics`)** | **需新增**（参考 `dodge` / `k90` SPMI haptics） | `pmih010x@7/qcom,hv-haptics@f000` (`lra-period=6667us`, `vmax=2050mV`) | 走 SPMI Bus 0 Slave 7，不同于上游 I2C `aw86927` | 依赖 SPMI v7 写通道验证完成 | **未实现** |
| **无线 (`WCN7850` / `peach`)** | **需新增**（参考 `dodge` / `k90` MHI + BT UART） | Wi-Fi PCIe MHI + BT H4 UART | 不同于上游 SM7325 AHB `wcn6750` | 后期模块（Phase 6） | **未实现** |
