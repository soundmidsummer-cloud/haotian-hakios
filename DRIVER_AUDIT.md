# DRIVER_AUDIT — Xiaomi 15 Pro (`haotian` / SM8750) 驱动兼容性与风险审计

> **审计准则**：相同 SoC（SM8750）≠ 相同板级硬件；编译通过 / 静态分析可行 / 他机可用 ≠ 本机完成。未经前置供电与时钟核验严禁主动读写高危寄存器。

## 1. 平台与核心基础设施层

| 驱动 / 模块 | 上游路径 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **GICv3 中断控制器** | `osfmk/arm64/gic_v3_irq.c` | `interrupt-controller@16000000` (`dist=0x16000000`, `redist=0x16080000`, `stride=0x40000`, `size=0x200000`) | 地址取自真机 FDT (H-06)；8 核 × 256 KB = 2 MB | 低风险；loader 按 `io-base=0x100000` 转换偏移 (H-19) | **已在真机早期内核启动中运行 (H-82)** |
| **ARM Generic Timer** | XNU `osfmk/arm64` | `timer@16800000` (`19.2 MHz`, `0x124F800`) | 真机 FDT 实证 (H-07) | 系统计数器 `CNTVCT_EL0` 已在真机 OpenDuet 延时实测有效 (H-54/H-55) | **已通过设备测试** |
| **PSCI SMP 多核引导** | `osfmk/arm64/psci_smp.c` + `boot/src/run.c` | 6×Oryon-M (`0x000..0x500`) + 2×Oryon-L (`0x10000`, `0x10100`)，`smc` | 上游单移位仅覆盖 `0..5` 核；`patches/kernel-0003` 通过 `PSCI_AFFINITY_INFO` 回退探测 `Aff2=1` 并修正 `E/P` 核心标记 | **中风险**：须先通过 `cpus=1` 进 Shell，再测 `cpus=8` 验证双集群唤醒无死锁 | **枚举已验证 (H-81)，8 核上线待测** |
| **ARM64e / 标准 PAC** | 待引入 (`dada` `HAS_STD_PAC`) | Qualcomm Oryon 原生 ARMv9 PAC | 当前 `common` 构建为 `XNU_ARCH=arm64`（无内核 PAC 签名，运行静态 `OpenLaunchd` 无需 PAC）；进入 iOS 26 `arm64e` 共享缓存阶段需移植 `dada` 的 `HAS_STD_PAC` 或 `pacstrip` | 高复杂度（异常进出切换 IA/IB/DA/DB/GA 密钥，见 `dada/base/docs/ARM64E.md`） | **未实现（Phase 7）** |
| **SoC GPIO (TLMM)** | `drivers/board/tlmm.h` | `pinctrl@f000000` (`qcom,sun-tlmm`), GPIO 0 = **`0x0f100000`** (`size 0x102000`) | **重大纠偏 (H-86)**：旧版 `soc.dtsi` 误填 `0x07760000`（实为音频岛 `lpi_pinctrl`）。注意 `qcom,gpios-reserved = <36 37 38 39 74 48 49 50 51>` 属 TrustZone/hyp 保护引脚，**严禁触碰**！ | **高危红线**：绝不可访问 `gpios-reserved` 列表中的引脚，否则直接触发 XPU/TZ 保护异常 | **静态已修正，待真机读回** |

---

## 2. 电源、时钟、温控与总线层

| 驱动 / 模块 | 上游路径 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **SPMI PMIC Arbiter** | `drivers/board/spmi.h` | Bus 0 (`qcom,spmi@c42d000`): `core=0xc400000`, `cnfg=0xc42d000`, `obsrvr=0xc440000`, `chnls=0xc500000`, `ee=0`, `bus=0` | `haotian` 全部主 PMIC (`pmk8550@0`, `pm8550`, `pmih010x@7`) 均在 Bus 0，Bus 1 (`0xc432000`) `disabled` (H-88)。上游 `spmi.h` v7/v8 代码从未在真机验证过 | **中高风险**：Phase 1 首启传 `rtc=0` 隔离；Phase 2 先用只读 `buttons=1` 实测 `ARB_VERSION` 寄存器与通道表，未确认前禁止任何 PMIC 写操作 | **未验证** |
| **PMIC 按键 (`buttons-pmic`)** | `drivers/board/buttons.c` | 电源键：PMK8550 `pon@1300` (`0x013`)；音量上：PM8550 `GPIO6` (`0x18d`) | 真机 FDT 与 `boards.py compare` 一致 | 纯只读驱动（仅通过 observer 通道读状态），是验证 SPMI v7 布局的最佳探针 | **数据就绪，待 Phase 2 真机测试** |
| **PMIC RTC** | `drivers/board/rtc.c` | PMK8550 `rtc@6100` (`0x061`, `qcom,pmk8350-rtc`) | `rtc.c` 默认无需 `features` 即在 `bsd_init` 自动运行 (H-87) | 首启加 `rtc=0` 旁路；待 `buttons=1` 验证 SPMI observer 正常后去掉 `rtc=0` 验证 `sysctl hw.rtc_seconds` | **数据就绪，默认已临时旁路** |
| **温度传感器 (`thermal`)** | `drivers/board/thermal.c` | 4×TSENS v2: `0xc228000`, `0xc229000`, `0xc22a000`, `0xc22b000` | 真机 FDT 实证 (H-15)；TSENS v2 偏移 `+0xa0` 跨代通用 | `thermal=1` 仅读取不限频，安全无副作用 | **数据就绪，待补 `board.dts` `thermal` 段测试** |
| **CPU 调频 (`cpufreq-scmi`)** | `drivers/board/scmi_perf.c` | `qcom,scmi` (`shmem=0x17b4e000`), `qcom,cpucp@17830000` (`tx=0x17830000`, `rx=0x16430000`, ch0 `+0x100`) | **关键差异 (H-89)**：SM8750 为 **`qcom,cpucp-v2`**，`dada` (`hakios_dada_cpu.c`) 实证门铃需连续写 `mbox+0x104` 与 `mbox+0x100` (`t \| 1`)，而上游 `scmi_perf.c`（面向 SM8845）仅单写 `mbox+doorbell = 1`！ | **中风险**：启用前须核对 Linux `drivers/mailbox/qcom-cpucp-mbox.c` 中 `cpucp-v2` 门铃协议并做主机单测，先跑只读 `scmi_perf=1` | **未适配（已定位协议差异）** |
| **RPMh / DDR 带宽投票** | `drivers/board/ddr.c`, `rpmh.h`, `cmd_db.h` | `cmd-db=0x81c60000` (`0x20000`), `apps_rsc drv-2=0x16520000`, `tcs-offset=0xd00` | **关键差异 (H-88)**：`haotian` DT 中 `qcom,dcvs-fp` 的 BCM 名为 **`MC4` / `SH5`**（而非 SM7325 的 `MC0` / `SH0`）！`ddr=1` 只读打印 `cmd-db` 资源名，不会误写 | 严禁直接开 `ddr=2`；先用 `ddr=1` 只读核实 `cmd-db` 中的真实 BCM 资源名 | **地址已入 `soc.dtsi`，待只读探测** |

---

## 3. 显示、触控、存储、GPU 与外设层

| 驱动 / 模块 | 上游路径 / 来源 | 目标硬件 (`haotian`) | 适配依据与板级/芯片差异 | 访问前置条件与风险 | 真机验证状态 |
|---|---|---|---|---|---|
| **帧缓冲显示 (`MiniIOMobileFramebuffer`)** | `iokit/Kernel/MiniIOMobileFramebuffer.cpp` | `1440×3200` 32bpp @ `0xFC800000` (`qcom,mdss_dsi_o2_42_02_0a_dsc_cmd`, `AV154BK03TBJ9`) | ABL 已点亮面板；H-77/H-79/H-81 真机实拍确认 `0xFC800000`；`patches/kernel-0004` 加入 `console_scale=2` (16×32 字体) | 无寄存器写风险（纯内存帧缓冲写入） | **loader 侧已真机验证，XNU Shell 待拍屏确认** |
| **MIPI DCS 硬件背光 (`backlight`)** | `drivers/board/backlight.c` | `dsi0=0xae94000`, `dispcc=0xaf00000` (`gdscr=0x9000`, `ahb=0x80b0`), `gcc=0x100000` (`disp_ahb=0x27004`)，亮度 `15..0x3fff` | Linux 主线 `dispcc-sm8750.c` / `gcc-sm8750.c` 与本机 `gdsc@af09000` 双重印证 (H-65) | 当前保持 `type="soft"`；进入 Shell 后先测 `backlight=1`（检查 GDSC/AHB 时钟开启状态再读 DSI 版本），确认无挂起后再开 `backlight=2` | **时钟偏移已定，待真机读回** |
| **触控 (`Synaptics S3910P`)** | **需新增** `drivers/board/synaptics_tcm.c`（参考 `dada` `hakios_dada_touch.c` + `dodge` `hakios.synaptics.c`） | `/soc/qcom,qupv3_1_geni_se@ac0000/spi@a80000/synaptics_tcm@0`（**S3910P**, `synaptics,tcm-spi`, 15 MHz）：SPI `gpio32..35` (`qup1_se0`)，`rst=gpio161`，`irq=gpio162`，`iovdd=ldob12` (1.8V)，`avdd=gpio114` (fixed-gpio)，`1440×3200` | **严禁照搬 `dada`**！`dada` 用 `gpio40..43` + `ldob16`；`haotian` 用 **`qup1_se0` (`0xa80000`, `gpio32..35`) + `gpio114` 使能 AVDD** (H-88)！注意节点带 `qts,trusted-touch-vm-gpio-list`，需核实 Android 重启进 ABL 后 `qup1_se0` XPU 归属是否回到 AP | **中高风险**：必须先检查 GCC `qup1_se0` 时钟与 GPIO 所有权，实现 `touchscreen=-1` 只读 Identify 包 (0xA5 头)，严禁盲写 | **未实现（硬件连线已全量摸清）** |
| **UFS 4.0 存储** | `drivers/board/ufs.c`, `ufshc.c` | `ufshc@1d84000` + `phy-qcom-ufs-qmp-v4-sun` | `OpenDuet` 无 UEFI BlockIO (H-63)；内核 `ufshc.c` 仅针对 UFS 2.x/3.x 测试过 | **高风险**：严禁开启 `ufs_write`（`xnu-opencore` 校验亦强制拦截）；后续仅在只读模式下审计 UFS 4.0 寄存器兼容性 | **仅基址已核实** |
| **USB (DWC3 + eUSB2)** | 无内核驱动 | `dwc3@a600000` + `hsphy@88e3000` + `ssphy@88e8000` + PMIH010x `eusb2-repeater@fd00` | H-51/H-55 证实 DWC3 寄存器存活，H-64 证实 USB2 受阻于 PMIC SPMI `eusb2-repeater` | 裸机 `OpenDuet` 重写整套 PHY/中继器已叫停 (`DECISIONS.md` D-02) | **存在架构阻塞（已规避）** |
| **GPU (`Adreno 830` / Gen8)** | **需新增** `drivers/board/adreno_gen8.c`（参考 Linux 7.4 `a8xx_gpu.c` + `k90`/`dodge` `adreno8` + `dada` `hakios_dada_gpu.c`） | `chipid 0x44050001`: `gpu=0x3d00000`, `gmu=0x3d37000`, `gpucc=0x3d90000`, `smmu=0x3da0000`, `cx-misc=0x3d9e000`, `rscc=0x3d50000`, `zap_region=0x9b09a000` (`0x2000`), `gen80000_zap.mbn` | 上游 `adreno.c` 仅支持 A660，且硬编码 `ZAP_MEMORY=0x8b71a000`（在 `haotian` 会踩坏内存！`haotian` 必须用 `0x9b09a000`）。你在旧血缘已验证 PAS 13 zap 鉴权与 `AnnibaleGPU` 在本机可行 (H-84) | **最高风险**：必须严格按阶段门控 (`adreno_steps=1..N`) 从时钟/GDSC -> GMU SMMU -> HFI -> PAS 13 zap 逐步推进，每步设超时与干净回退 | **未实现（旧血缘已证本机硬件可行）** |
| **扬声器功放 (`CS35L43` ×2)** | **需新增**（参考 `dada` `hakios_dada_amp.c` + `adsp`） | `i2c@980000` (`gpio64/65`): Bottom `@40` (`rst=gpio107`, `irq=gpio84`), Top `@42` (`rst=gpio108`, `irq=gpio66`) | 与小米 15 `dada` 连线高度一致 (H-88)，不同于上游 `aw88261` | 先做只读 I2C DEVID (`0x00`) 探测 (`amp=-1`) | **未实现** |
| **线性马达 (`PMIH010x HV-Haptics`)** | **需新增**（参考 `dodge` / `k90` SPMI haptics） | `pmih010x@7/qcom,hv-haptics@f000` (`lra-period=6667us`, `vmax=2050mV`) | 走 SPMI Bus 0 Slave 7，不同于上游 I2C `aw86927` | 依赖 SPMI v7 写通道验证完成 | **未实现** |
| **无线 (`WCN7850` / `peach`)** | **需新增**（参考 `dodge` / `k90` MHI + BT UART） | Wi-Fi PCIe MHI + BT H4 UART | 不同于上游 SM7325 AHB `wcn6750` | 后期模块（Phase 6） | **未实现** |
