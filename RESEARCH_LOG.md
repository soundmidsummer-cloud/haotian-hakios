# RESEARCH_LOG — 开源社区追踪与技术方案研究记录

## 2026-12-03 · 首轮全仓离线审计与外部开源调查

### 1. 核心主线仓库动态

- **`oosexgang/hakios-xnu-kernel` (`common`)**：
  - 本仓当前锁定 `d07af09f92`（2026-12-02）；上游 `common` 至 `e72c3edd61`（2026-12-03）新增 13 个提交：系统睡眠 (`syssleep=1`)、`MiniIOReport` (`IOReportHub`)、Metal 完成等待队列交互优先级、GNSS XTRA 星历与 SM4350 设备包，**均不破坏当前板级 schema，可在 Phase 1 真机 Shell 验证通过后择机同步升级**。
  - 上游 `origin/opencore` 分支包含提交 `d09910e2`（`console: console_scale=2, the video console's font at 16 x 32`），专门解决高分屏下 XNU 8×16 字体过小不可读问题，已干净回移为 `patches/kernel-0004`（并在 2026-12-04 真机视频实证生效，见 H-91）。
  - **2026-12-04 上游跨分支追踪命中真机 Panic 同款修复**：全分支检索发现上游 `origin/gpu-redwood` 分支提交 `e10c46ac6734`（`recount: as many CPU-kind tracks as the highest kind's number and one`，尚未合入 `common`）恰好修复了小核为 CPU 0 的高通机型在 `cpus=1` 下触发的 `[recount_track_cpu_kind]: element modified after free` Panic，与我们在 `haotian` 首航视频反汇编定位出的指令级根因 100% 吻合，已原样回移为 `patches/kernel-0005`（H-91）。同分支还包含 `30de763e`（`loader: a payload entry "resident"`，支持无 USB 的 `OpenDuet` 同时携带 `md0` 系统根盘与 `md1` 载荷盘），后续 RAM 直启完整用户态时可直接复用。
  - **发现 Apple XNU 无串口机型 Panic 双字重影缺陷**：当 `serial_init() == 0` 且 `debug=0x8` (`DB_KPRT`) 时，`PE_init_kprintf()` 将 `PE_kputc` 指向 `console_write_unbuffered`，导致 `osfmk/kern/printf.c` 的 `consdebug_putc[_unbuffered]()` 将每个 Panic 字符在屏幕连画两遍（`ppaanniicc`），已在 `patches/kernel-0006` 修复（具备向上游提 PR 的价值）。
  - **发现上游工具缺陷**：`tools/devicetree.py:352` 提取 `pins { tlmm }` 时未排除 `qcom,lpi-pinctrl` 且假设厂商 `tlmm` 块 `>= 16 MiB`（SM8750 `qcom,sun-tlmm` 为 `0x202000`），导致把 LPASS 音频岛内的 `0x07760000` 误写进 `soc.dtsi`。已在 `patches/kernel-0002` 修复（具备向上游提 PR 的价值）。
- **`oosexgang/xnu-opencore` (`main@4a434f86b9`)**：
  - **发现跨平台构建缺陷与 SM8750 固件正则遗漏**：`Library/OcRamDiskLib.py:99` 调用 `mkapfs.py` 时未传权限 `manifest`，导致在 Windows NTFS 上打包出的 `root.img` 内 `/sbin/launchd` 模式为 `0100666`（无 `+x`），直接导致 XNU PID 1 报 `errno 13 (EACCES)` panic（H-41/H-90）；同时 `OpenCoreBuild.py:33` 漏掉 SM8750 的 `gen80000_*`、`cs35l43`、`synaptics` 固件。两者已在 `patches/opencore-0005` 一并修复（强制 LF 换行）并在 QEMU 实测通过。

### 2. 三个 SM8750 参考项目横向对比结论

| 仓库 | 机型 | 核心可复用技术资产 | 不可直接照搬之处 |
|---|---|---|---|
| `superboyyy/hakios-arm64e-dada` | 小米 15 (`dada`) | 1) `base/docs/ARM64E.md` + `xnu-12377.121.6-dada.patch`：`HAS_STD_PAC` 原生 `arm64e` 完整方案；<br/>2) `hakios_dada_cpu.c`：SM8750 `qcom,cpucp-v2` SCMI 双字门铃协议与 `MEMLAT`；<br/>3) `hakios_dada_amp.c`：双 `CS35L43` (`@40/@42` on `i2c@980000`, `gpio107/108`) 与 `haotian` 完全同构；<br/>4) `hakios_dada_touch.c`：Synaptics TouchComm SPI 状态机 | 面板为 `1200×2670`（`haotian` 为 `1440×3200`）；触控在 `gpio40..43` + `ldob16`（`haotian` 在 `qup1_se0` `gpio32..35` + `gpio114`）；`DISPCC_MDSS_CORE_GDSCR=0x1004` 系误植 |
| `iola1999/hackios-xnu-kernel` (`k90-port`) | REDMI K90 (`annibale`) | 模块化最完整的 `adreno8/`（HWSCHED、SMMU、BO、PAS 13 zap、挂起转储）、`ath12k` Wi-Fi LinuxKPI、以及配套的 `iola1999/hackios-mu-silicium` (`annibalePkg` / `PakalaPkg`) | 旧内核树布局，无 `board.dts` 数据层；面板无 GOP 需 `-DDIRECT_PHONE_PLAT` |
| `wuxianlin/hakios_devices_dodge` | 一加 13 (`dodge`) | 1) `drivers/input/hakios.synaptics.c`：同款 **Synaptics S3910** TouchCom 驱动；<br/>2) SPMI v7 按键与 **PMIH010x `hv-haptics`** 驱动；<br/>3) WCN7850 `peach` / `peach_v2` 自动识别与 MHI 引导；<br/>4) Android `/data` 固定文件持久化数据卷 | 基于 `legacy-hackios` 补丁栈，GPIO 与供电为 OnePlus 板级配置 |

### 3. 外部主动发掘的关键资源

1. **`xiaomi-haotian-devs/android_device_xiaomi_haotian-kernel` & `lolipuru/device_xiaomi_haotian`**：
   - 包含 `haotian` 原厂 `03_dtbdump_..._Sun_v2_SoC.dtb`、`dtbo.img`（`board-id = 0x40008`）、`vendor_dlkm/modules.load` 与 `proprietary-files.txt`。
   - 直接确认了 `haotian` 的 `synaptics_tcm2.ko`（**Synaptics S3910P**）、`cs35l43_dlkm.ko`、`qcom-hv-haptics.ko`、`phy-qcom-ufs-qmp-v4-sun.ko` 等板级真相。
2. **社区同机型尝试 `1527183723/xnu-touch-build` & `1527183723/haotian-kernel`**：
   - 发现曾有开发者在 `haotian` 上尝试用 `goodix.c` 驱动 `qup1_se0` (`gpio32-35` + `gpio114`) 连跑 8 版失败——根因是 `haotian` 实际搭载 `Synaptics S3910P` (`synaptics,tcm-spi`) 而非 Goodix GT9916。该反面案例为我们节省了整轮盲试成本。
3. **Linux 主线 7.4-rc (`torvalds/linux`) & Mesa 26.x**：
   - 2026 年 8–9 月已正式合入 `drivers/gpu/drm/msm/adreno/a8xx_gpu.c` 与 `a8xx_catalog.c`（原生支持 Adreno 830）以及 `arch/arm64/boot/dts/qcom/sm8750.dtsi`；Mesa 26.0+ Freedreno/Turnip 原生支持 Gen8 Adreno 830。注意 Linux 主线 `sm8750.dtsi` 将 GMU 拆在 `0x3d6c000`，而高通厂商固件/DT 在 `0x3d37000`（本移植对接厂商固件，严格采用厂商树地址 `0x3d37000`，见 H-67/H-68）。
4. **`code002-2/Linux-6.6.y-StrelitziaApus-Xiaomi-SM8750`**：
   - 基于 ACK 6.6.144 的小米 SM8750 内核开源仓（弥补 `MiCode/Xiaomi_Kernel_OpenSource` Issue #39171 尚未单独开放 `haotian` 分支的缺口），可用于核查 `synaptics_tcm2`、`qts` trusted-touch 与 `qcom-cpucp-mbox` 细节。

---

## 2026-12-05 · 上游与参考仓增量追踪、Linux 主线 SM8750 寄存器核验

1. **上游核心主线动态**：
   - `oosexgang/hakios-xnu-kernel@opencore` 推进至 `2f499c1102`（新增 `tools/opencore.sh` 与 `touch-ft5x06` 范式，含 `ft5x06_steps` 分步门控与 `workbench` 模型测试）；`common` 停在 `e72c3edd61`（较 `upstream.lock` 的 `d07af09f92` 超前 13 提交，均不破坏设备包 schema，待 Phase 3 触控真机验收后再统一评估升级）。
   - `oosexgang/xnu-opencore@main` 仍为 `4a434f86b9`（与 `upstream.lock` 一致）。
2. **参考仓库增量追踪**：
   - `iola1999/hackios-xnu-kernel@k90-port` 由 `aca2995634` 推进 28 提交至 **`d6ad68b5cc`**：新增小米 MCA USB-A SDP 充电限流修复（`d86250f90b`：500 mA → 2500/3000 mA，后续电源管理可直接参考）、Adreno 830 40 MiB 碎片化 BO 分配测试（`247f0d9bee`）、`rtc: keep platform time when PMIC reads fail`（`2269e5235d`）以及 `ath12k` Wi-Fi 扫描取消序列化（`b9573eaede`）。
   - `wuxianlin/hakios_devices_dodge` (`a13be6fe2f`)：完整审计其 `drivers/input/hakios.synaptics.c`（真机已验 SM8750 Synaptics S3910 TouchComm v1 SPI 驱动），确认两项关键协议事实：① SPI 读操作 MOSI 必须发送 `0xff` 空闲字节（而非 `0x00`）；② 通过 `GET_TOUCH_REPORT_CONFIG (0x25)` 读取并保留芯片自带报告格式字节码，无需向芯片写入配置或固件即可稳定解码多指坐标；同时记录其 `/data` 固定文件持久化 `/private/var`（`982ef4da10`）与 WCN7850 双 Revision 自动识别（`76e7826394`）供后期复用。
3. **Linux 主线 SM8750 驱动直接裁决两处寄存器真相（H-112, H-113）**：
   - `drivers/clk/qcom/gcc-sm8750.c` + `arch/arm64/boot/dts/qcom/sm8750.dtsi` + `tools/qupclocks.py` 锁定 `qupv3_1` engine 0 (`spi@a80000`) 的真实偏移为 `clocks = <0x23140 0x23144 0x18004>`、`vote-register = <0x52008>`、`votes = <18 19 20 21 22>`（否定了 H-111 暂借的 SM7325 偏移）。
   - `drivers/pinctrl/qcom/pinctrl-sm8750.c` 锁定 `gpio32..35` 的 `qup1_se0` 复用功能号为 `1`。
   - `drivers/clk/qcom/dispcc-sm8750.c` + `drivers/clk/qcom/gdsc.c` 证实 `mdss_gdsc` (`0x9000`) 带 `POLL_CFG_GDSCR | HW_CTRL` 标志，上电状态位于 `CFG_GDSCR (+0x4 = 0x9004)` 的 `BIT(16)`；结合上游 `backlight.c:322` `ml_io_map(dispcc, 0x4000)` 越界映射，彻底解释了 H-107 `dispcc+0x9000` 读 0 的根因。


---

## 2026-12-06 · Phase 5 Adreno 830 (Gen8) SM8750 协议审计与真机突破（H-119..H-128）

1. **依赖顺序铁律（D-09）**：
   - 完整审计 `k90-port/xnu/files/bsd/dev/adreno8/` 全部 11 个模块，确认 TrustZone `PAS_AUTH_AND_RESET (0x42000205, PAS 13)` 必须在 GX 3D 核心上电且 CP 就绪之后执行（Step 18）；在 GX 断电态提前触发 PAS 13 会导致 TZ/NoC 立即整机复位。
2. **SM8750 `gen80000_gmu.bin` 布局与 SMMUv2 位域实证（D-10）**：
   - 解析小米 15 Pro 本机 `gen80000_gmu.bin`（`88,896 B`，15 条 16 B 记录）证实：GMU ITCM（`0x0..0x3fff`）与 DTCM（`0x10004000..0x10007fff`）各仅 16 KiB；`0x4000`（`0x15824 B`）与 `0x100000/0x200000/0x300000` 均属 SMMU 映射 DRAM（`ADRENO8_FW_MEMORY`）。
   - 真机二分实证 ARM SMMUv2 `S2CRn.SHCFG` 位于 `bits [9:8]`（`3u << 8`），SM8750 QHEE/Gunyah EL2 Hypervisor 严格校验 `S2CR` 位域。
3. **GMU → HFI → GX 3D 核 → CB0/CP → TrustZone PAS 13 Zap 全 12 步内核闭环全通（H-122..H-128）**：
   - 在 `oosexgang/hakios-xnu-kernel@common` 主线架构下，以 `patches/kernel-0009..0016` 零告警实现 `drivers/board/adreno_gen8.c`，真机依次实证 `speed_bin=232`、CX GDSC `132 µs` 上电、KGSL-SMMU CB2 39-bit 3 级页表（0 fault）、GMU CM3 启动（`fw_init=0x100`, `24.5 ms`）、HFI v2.7.1（`0x20070001`）Perf/BW + START/DCVS ACK、`OOB_GPU` `359 µs` 唤醒 GX 3D 核、CB0 (`sctlr=0x27, actlr=0x303, scm_ap=0`) + `CP_INIT` (`133 µs`) + `CP_MEM_WRITE 0x600dc0de` (`8 µs`)。
   - **H-128 闭环验收**：修复 ARM64 XNU 对 `ml_io_map_wcomb` 执行非对齐 `memcpy`/`memset` 导致的 Unaligned Kernel Data Abort 后，小米 15 Pro 本机签名 `gen80000_zap.mbn`（`e8890669…`）在 `0x9b09a000` 以 **17.1 ms** 通过 TrustZone PAS 13 认证，随后 **8 µs** 完成 `CP_SET_PROTECTED_MODE(0)` 退出安全态，再以 **8 µs** 完成非安全态 `CP_MEM_WRITE 0xcafebabe` 写入校验（`BR=24/24, cb0_fsr=0x400`），稳态 `38.0 °C` 并发 Phase 1–3 全栈进 `#`。


---

## 2026-12-06 · Phase 4 SM8750 UFS 4.0（`SAMSUNG KLUFG4NHHB-F0G1`）ABL `UFS-PowerDown` 根因破案与只读全链路验收（H-129..H-132）

1. **寄存器与 SMMU 实证（H-129, H-130）**：
   - 对照 Linux 主线 `gcc-sm8750.c`、`tcsrcc-sm8750.c`、`pinctrl-sm8750.c`、`ufs-qcom.c` 与本机 `haotian_merged.dts`，真机实测 `ufshc@0x1d84000` 为 UFSHCI 4.0（`VER=0x400`, `REG_UFS_HW_VERSION=0x60010000`, `CAP=0xd5c7031f` 含 Legacy SDB `LSDBS=0`、32 槽、`64as=1`、`mcqs=1`），`apps-smmu@0x15000000` 将 UFS SID `0x60` 命中于 `smr[0] -> CB0`（`sctlr=0xa9f00e0, M=0` 物理直通）。
2. **抓获高通 `UFSDxe` 退出态陷阱（H-131）**：
   - 同代 SM8750 UEFI 配置表启用 `{"UEFIExitUfsSSURequired", 1}`；真机只读转储 ABL 遗留 `abl_upiu = 62d00001 00000000 00000000 00000000 0000001b 00000030` 证实 ABL 在 `ExitBootServices` 时向 `WLUN 0xD0` 发送了 `START STOP UNIT (PC=3 = UFS-PowerDown)`，导致器件内部断电、无法通过 `DME_HIBERNATE_EXIT` 或 `SSU_ACTIVE` 软件唤醒。
   - 同时核实 SM8750 的 `UFS_RESET`（Pin 215）采用专用寄存器宏 `UFS_RESET(ufs_reset, 0xe2004, 0xe3000)`（位于 `0x0f1e2004 / 0x0f1e3000`），而非普通 `PINGROUP` 的 `0x1000 * id`。
3. **一次真机打通唤醒 + `DME_LINKSTARTUP` + LUN 0 SCSI/GPT 只读枚举（H-132）**：
   - `patches/kernel-0027`（`ufs_probe=3`）执行 RPMh 8 路电源轨投票 + `UFS_RESET` 50 µs 脉冲 + `HCE 0→1`（恢复 `SYS1CLK_1US=0x193` 与 `REG_UFS_DEBUG_SPARE_CFG=0x41`）+ `DME_LINKSTARTUP`（**7.89 ms** 建链，`DP=1, UTRLRDY=1`）+ `NOP_OUT`（**360 µs**）+ `fDeviceInit`（2 次轮询清零），随后在 `< 4 GiB` DMA（`0xBC000000`）上一次读出三星 **`SAMSUNG KLUFG4NHHB-F0G1` rev `1700`**、容量 **`128,635,904` 块 × `4096 B`（490 GiB）** 以及 LUN 0 LBA 1 `"EFI PART"` GPT 头（64 分区）与真实分区表采样（`switch`、`ssd`、`dbg`、`bk01`、`secinfo`、`bk03`、`bk04`、`keystore`），全程零闪存介质写入，稳态 `39.2 °C` 并发全栈进入 `#` Shell。

---

## 2026-12-06 · Phase 6 双 `CS35L43-A1` 功放 + SPMI v7 写通道 + `CS40L26A-A1` 线性马达 130 Hz 纯净振动验收（H-133..H-137）

1. **三芯片同总线实证（H-133, H-134）**：
   - `haotian` 将下功放 `CS35L43-A1 @0x40`（`rst=gpio107 EGPIO`）、上功放 `CS35L43-A1 @0x42`（`rst=gpio108 EGPIO`）与 X 轴线性马达 `CS40L26A-A1 @0x43`（`rst=PM8550 GPIO1 SPMI 0x188 ch=608 owner=0`）全部挂在 `i2c@980000`（`gpio64/65`）；`PMIH010x hv-haptics@f000` 在本机 DT 为 `disabled` 且 `0x7f0/0x7f2` 归属 EE 3。
   - `patches/kernel-0028..0029` 首次在 SM8750 真机验证 SPMI v7 写通道（`ARB_V7_WRITE_CHANNEL=0x1000`），成功唤醒全部三颗 Cirrus Logic 芯片。
2. **`CS40L26A-A1` ROM Buzz 精确调优与硬件中断位归零（H-135..H-137）**：
   - 对照 Zephyr Cirrus Logic 官方 `cs40l26.c` / `cs40l26-firmware.c` 的 A1 ROM 控表（`HALO_STATE=0x02800fa8`、`F0_OTP=0x02802128`、`BUZZ_FREQ=0x02807008`、`BUZZ_LEVEL=0x0280700c`、`BUZZ_DURATION=0x02807010`、`BUZ_BANK_CMD=0x01800080`）与 `haotian.dts`（`cirrus,f0-default=0x208000` = `130 Hz`）：
     * H-135 首次验证 ROM Tap #1/#6 物理振动，并定位尾声“啪”源于未先发 `ALLOW_HIBERNATION (0x02000004)` 即硬拉低 `RESET_N`；
     * H-136 改用 130 Hz / 200 ms ROM Buzz + `PAUSE/ALLOW_HIBERNATION` 软关断，消除尾声啪声与 `AMP_ERR`，但 `eint1=0xc0820000` 的 Bit 23 (`BST_IPK_FLAG`) 指出 `BUZZ_LEVEL=0xa0` 触发升压峰值电流限流致轻微破音；
     * H-137 将 `BUZZ_LEVEL` 降至 `0x48`（~28%），实测 **`eint1=0xc0020000`**（`BST_IPK=0`、`AMP_ERR=0`），实现纯净、无破音、无啪声的 130 Hz / 200 ms 线性马达共振振动，归档为 `patches/kernel-0030-haptics-cs40l26a-rom-buzz.patch`。

---

## 2026-12-06 · Phase 6 `FastConnect 7900 / Peach v2 (ganges)` 蓝牙 H4 UART 只读探测 + 上游 GENI 打包 Bug 修复（H-138..H-139）

1. **硬件接线与芯片真实身份（H-138, H-139）**：
   - 对照本机 `haotian.dts`（`bt_peach`、`qcom,cnss-peach`）、Linux 主线 `sm8750-mtp.dts` / `gcc-sm8750.c` / `pinctrl-sm8750.c` / `clk-rpmh.c` 及 Android 实时取证（`persist.vendor.qcom.bluetooth.soc = ganges`、`/proc/1944/fd -> /dev/ttyHS0`、PCIe ID `0x110e`、固件 `brhbtfw20.{tlv,mbn}`），证实小米 15 Pro 搭载的是 **Qualcomm FastConnect 7900 (`Peach v2 / ganges`)**，蓝牙 H4 UART 走 **`QUP2 SE6` (`0x00898000`, `gpio24..27` mux 1)**，`BT_EN = PM8550VE_F GPIO3 (SPMI 0x58a owner=0)`，`SW_CTRL = gpio18`，`WLAN_EN = gpio16`。
2. **捕获并修复上游 `bt_uart.c` GENI UART 8×4 打包 Bug（`patches/kernel-0031`）**：
   - 首测 `bt=1` 发现 `loopback: 5 of 5 bytes back` 缺失 `, the same`；逐位核对 Linux `qcom-geni-se.c` `geni_se_config_packing(8, 4, false)`，证实上游 `bt_uart.c` 将 `SE_GENI_{TX,RX}_PACKING_CFG0/1` 误写为 `0x0007b8ee / 0x000fbeee`（`start=7,15,23,31` 配 `dir=0` 导致每字节偏移 7 bit）。改为正确值 **`0x0004380e / 0x000c3e0e`** 后，4 组自环全部通过 `5 of 5 bytes back, the same`。
   - 8 路 RPMh 供电（含 `sm8750-mtp.dts` 的 `smpd1` 976 mV）+ `rfclka1` + `BT_EN` 拉高后，`Peach v2` 在 2.2 ms 内拉高 `sw-ctrl`；Android `dmesg` 表明 `Peach v2` 仍需 `WLAN_EN gpio16` + 55 ms `BT_EN` 时序与 AOP `wlan_pdc` (`s5f`) 初始化，下一步继续攻克 H4 回包。
3. **破案 H-139 标准 H4 静默根因：WCN7861 (`Peach v2 / Brahma`) 冷启动运行 PERI 协议（`patches/kernel-0032`）**：
   - 交叉比对同芯片 SM8750 实机开源实现（`ArmadaOS-Freedom` `0227-Bluetooth-qca-add-WCN7861-peripheral-setup.patch`、`blu-sharky/debian-piano` `dtbo-piano-wlanbt.dts`、`Thxsry/unixnu-elden` `Wcn7861Peripheral.c`）确认：WCN7861 (`Peach v2 / Brahma v2 / ganges`) 冷复位后由 **Peripheral Controller (PERI)** 接管 UART，**不响应标准 H4 `0x01` `HCI_Reset` 或 `EDL_PATCH_GETVER`**。
   - 必须先在 115200 8N1 发送 **`0xFD` (`HCI_IBS_WAKE_IND`) → 收 `0xFC` (`HCI_IBS_WAKE_ACK`)**，再走 **PERI 帧（TX `0x31` / RX `0x34`）** 执行 `GET_VERSION`（`31 00 f0 ff 02 05 00`，预期回报 `product=0x21 / rom=0x200 / soc_id=0x40210200`）→ `ARBITRATE`（`31 00 f0 ff 03 08 00 00`）→ 下发 `brhperifw20.tlv` / `brhperinv20.bin` / `tmel_peach_20.elf` → `ACTIVATE BT`（`31 00 f1 ff 03 00 01 01`）激活蓝牙子系统后，标准 HCI 与 `brhbtfw20.tlv` 才会应答；另确认 `PM8550VE_F GPIO3 (0x58a)` 引导默认在 `VIN-2 (reg 0x41=2)`，需切 `VIN-1 (0x41=1)` 匹配原厂 `power-source=<1>`。
4. **真机全链路突破（`patches/kernel-0033..0034`, H-140）**：
   - `kernel-0033` 实证 SM8750 AOSS QMP（`0x0c300000` + IPCC `0x00406000`）可在 EL1 下 1.0 ms 内打开（`magic=0x4d41494c ver=1`）并送通 4/4 条 `wlan_pdc (s5f)`，配合 8 路 RPMh `mode=7 (HPM)`；
   - `kernel-0034` 定位并修复最关键缺口：开启 **`PMK8550 GPIO3 (SPMI 0x0ba, ch=601, owner=0)` 32.768 kHz `alt_sleep_clk`**（`00/00/04/00/80 → 01/00/05/02/80`）并将 `TLMM gpio18/19 (wcn_sw_ctrl/wcn_sw)` 切至 `func 1`（`0x1 → 0x5`）。真机 **首次尝试即在 1.9 ms 收到 `PERI wake 0xFC`**，随后一次通过 **`WCN7861 PERI GET_VERSION PASSED! (product=0x21 patch=0x6d50 rom=0x200 soc_id=0x40210200)`** 与 **`ARBITRATE status=0 (needs_fw)`**，标志着 WCN7861 蓝牙硬件上电与冷启动协议全部攻克。
5. **Phase 6 蓝牙 6.0 完整验收（`patches/kernel-0035..0036`, H-141）**：
   - 修正 `SE_UART_MANUAL_RFR` 为 `SE(0x2ac) = 0x80000002 / 0`（首次写错至 `SE(0x254)` `SE_BYTE_GRAN`）并配合 SM8750 `gcc_qupv3_wrap2_s6_clk_src` **128 MHz (`GPLL0_MAIN 600 MHz * 16/75`, `div=1`)**，真机一次跑通 **8 Mbps 切速 (`st=0x1`)** → `brhperifw20.tlv` (`61 ms`) + `brhperinv20.bin` (`15 ms`) + `PERI RESET` → `tmel_peach_20.elf` (`146 ms`) → `ACTIVATE BT` → `brhbtfw20.tlv` (`227,932 B, 659 ms`) + `brhbtnv20.bin` (`13,439 B, 370 ms`, 动态补丁 Tag 2/17/27) → `HCI_Reset` → 实证 **`patch 0x6d50 → 0x80ab`, `hci=14/lmp=14 (Bluetooth 6.0) mfr=0x1d`, `BD_ADDR 02:87:50:15:00:01`**，并经 IBS 感知传输层移交 Darwin **`BoardBluetooth`**（`service "bluetooth"`, `/dev/btwake`, Skywalk `com.apple.uart.sk.bluetooth`）。




---

## 2026-12-07 · Phase 7A ARM64e 原生硬件 PAC (`HAS_STD_PAC`) 全 8 核 Oryon 真机一次验收（H-142）

1. **上游基线核查与 3 处关键修复（`patches/kernel-0037`）**：
   - 核查锁定基线 `hakios-xnu-kernel@d07af09` 发现其已内建完整 `HAS_STD_PAC` 后端（`pac_std_asm.h`、`locore.s` EL0↔EL1 密钥切换、`__DATA,__pac_keys`、`boot/src/pac.c` `CHAINED_PTR_ARM64E_KERNEL` 签名器与 Oryon FPAC `TCR_EL1` `T1SZ=26/TBI1=0/TBID1=0` 匹配、`boot/src/othercore.c` `secondary_cpu_entry`）；但核 0 直接引导（`OpenDuet` 无 `bootcpu=N`）存在致命漏项：`other_cpu_start.probe_keys_pa` 与 `psci_by_hvc` 仅在 `run_on_other_cpu()` 中赋值与刷 cache，导致直接引导时次核读到 `0` 而跳过 PAC 密钥写入。
   - `patches/kernel-0037` 在 `run.c` 中无条件填充并刷至 PoC RAM 上述字段与 `secondary_cpu_entry (+0x200)`，核 0 补一次 `PSCI_VERSION` SMC 锁存；同时修正 `kernel/env.sh`（`XNU_ARCH=arm64e` 不传 `-march=armv8.2-a`）与 `kernel/host/xnu-clang`（`-target arm64e-apple-darwin`）。
2. **CI `cortex-a710` 双核门禁 + 真机 8 核一次验收（H-142）**：
   - 新增独立静态 `CPU_SUBTYPE_ARM64E` 实测程序 [`tools/pac_check.c`](tools/pac_check.c)（Xcode `clang -arch arm64e -static`），在 CI QEMU `cortex-a710` 双核（run `47774170853`）与小米 15 Pro 真机 8 核 Oryon（`haotian-phase7-arm64e-pac.img`, `IMG_2997..3001.JPG`）上均**一次全过** 4 项验证（`pacia/autia+blraa`、`pacib/pacda/pacdb+pacga`、`4020 rounds key stability` 独立随机进程密钥、`bent_return` 触发 **`SIGBUS (sig=10)`** 硬件击杀），同时并发跑通 Phase 2–6 全部外设（含 WCN7861 8 Mbps 蓝牙 6.0 `BoardBluetooth`，稳态 `32.3 °C`）。
   - **架构观察**：真机 `hw.optional.arm.FEAT_PAuth` 与 `FEAT_FPAC` 读回 `0`（QEMU `cortex-a710` 读回 `1`），系 SM8750 Oryon 采用 ARMv8.8 QARMA3 将 PAC 特征位上报在 `ID_AA64ISAR2_EL1.APA3/GPA3` 而非 `ID_AA64ISAR1_EL1.APA/GPA`；硬件 PAC 与 FPAC 实测全程生效，后续进 iOS 用户态时如需可补 `commpage.c` 对 `ISAR2` 的检测。

---

## 2026-12-07 · Phase 7B Adreno 830 `BoardGPU` (`HakiosGPU`) IOKit 服务与用户态 `arm64e` 提交真机一次验收（H-143）

1. **动态 39-bit CB0 SMMU 页表池 + `BoardGPU` 17 钩子路由（`patches/kernel-0038`）**：
   - 将 `adreno_gen8.c` 的 `adreno8_pt_pool` 参数化（GMU CB2 保持 16 页栈数组避免爆 16 KiB 内核栈；GPU CB0 扩容为 1024 页静态 BSS 页表池并引入脏页增量刷 cache + 39-bit 单页映射/解映射与 `TLBIASID/TLBSYNC`）。
   - 在 `adreno8=13` 通过 Step 12 非安全态 `CP_MEM_WRITE 0xcafebabe` 后晋升活体 8192 dw 直连环与 CB0 为常驻 IOKit `HakiosGPU` 服务，完整实现 `adreno8_gpu_*`（动态 VA `0x20000000+0xe0000000`、Gen8 BR/BV 双线程 `CP_THREAD_CONTROL` + `CP_SET_MARKER(0x101/0x100)` + `CP_INDIRECT_BUFFER` + `CP_EVENT_WRITE7(0x31|1<<27)` + `CP_WAIT_TIMESTAMP` + `CP_ALWAYS_ON_COUNTER` 计时），通过 `#if !defined(FAKEKERNEL_H)` 挂入 `adreno.c` 的 `hakios_gpu_*` 入口并在 `BoardGPU.cpp` `kMsmGemCpuPrep` 补齐 `kHakiosHost` 缓存失效。
2. **独立 `arm64e` Mach MIG 用户态测试 + 真机一次全通（H-143）**：
   - 新增静态 `CPU_SUBTYPE_ARM64E` 实测程序 [`tools/gpu_check.c`](tools/gpu_check.c)（`/sbin/gpu_check`），在小米 15 Pro 真机（`haotian-phase7b-boardgpu.img`, CI `47780912548`, `IMG_3002..3006.JPG`）上**一次全过** 5 项端到端测试：`GET_PARAM` (`chip=0x44050001, gmem=12MiB, freq=832MHz, hbb=16, trap=0x1fffffffff000`) → CB0 动态映射 (`ib@0x20000000`, `out@0x20001000`) → 4× `CP_MEM_WRITE` IB 提交/栅栏等待/DRAM 读回 (`[0xdeadbeef 0x15083000 0x44050001 0xc0ffee01]`) → 16 轮连续提交压测（`subs=17 total=117us`, 平均 ~6.9 µs/次）→ `GEM_CLOSE` TLB 解映射，并发 `pac_check` 与全栈驱动稳态 `33.0 °C` 进 `#`。

---

## 2026-12-07 · Phase 7C Step 1 Adreno 830 原生 1440×3200 硬件渲染直出 OLED 屏幕真机一次验收（H-144）

1. **Adreno 830 (`A8XX`) 2D 硬件光栅管线精确定位（对照 Mesa `turnip/gen8` XML）**：
   - 核查 Mesa `whitebelyash/mesa-unified` (`turnip/gen8`) `a6xx.xml`/`adreno_pm4.xml`/`fd6_gmem_cache.h`/`tu_clear_blit.cc`，锁定 A8XX 相对 A6/A7XX 的全部关键寄存器差异：`GRAS_A2D_*` 由 `0x8400..0x8406` 迁至 `0x8500..0x8506`、`SP_A2D_OUTPUT_INFO = 0xa9bf`、`TPL1_A2D_BLT_CNTL = 0xb2d2` (`A6XX_TEX_2D`)、`RB_CCU_CACHE_CNTL = 0x88e5` = `0x087009F0`（12 MiB GMEM / 6 CCU sysmem carveout），以及 `CP_EVENT_WRITE7` 缓存清刷事件（`CCU_CLEAN_COLOR=0x21`, `CACHE_CLEAN=0x31`）。
2. **原生 1440×3200 全屏 `18 MiB` 硬件渲染 + 90 帧实时动画真机一次验收（H-144）**：
   - 新增无 libc 静态 `arm64e` 程序 [`tools/gpu_render.c`](tools/gpu_render.c)（`/sbin/gpu_render`, `33,688 B`, CI `47806333055`），CPU 先毒化全部 `18,432,000 B` 画布为 `0x11223344`，通过 `kHakiosHost` 映射到 CB0 后由 Adreno 830 硬件渲染 Frame 0 并核验 11/11 BGRA 像素无误，再调用 `kHakiosShow (0x7f)` 接管 1440×3200 OLED 面板播放 90 帧实时动画并定格遥测屏。
   - 小米 15 Pro 真机实拍（`haotian-phase7c-gpu-render.img`, `pasted.png`）**一次全绿**：**`DRAM VERIFY: PASS 11/11`**、**`CHIP 0X44050001 GMEM 12MB`**、**`FRAMES: 91 TOTAL: 370287 US`**、**`AVG GPU: 4069 US/FRAME`（~245.7 FPS 全屏 1440×3200 硬件渲染速率）**、**`RB A2D + CB0 SMMU + KSHOW OK`**，色彩/步长/字形/边框零畸变。

---

## 2026-12-07 · Phase 7C Step 2A Adreno 830 活体 GMU 动态 DCVS 调频与 Oryon `ISAR2` PAC 上报真机一次验收（H-145）

1. **Oryon ARMv8.8 QARMA3 PAC 特征检测（`patches/kernel-0039`）**：
   - 在 `0002-platform-arm64.patch` 的 `osfmk/arm/commpage/commpage.c` 中补充 `ID_AA64ISAR1_EL1.APA[7:4]` 与 `ID_AA64ISAR2_EL1.APA3[15:12]` 检测，使非 Apple ARMv8.3+/ARMv8.8 芯片正确导出 `FEAT_PAuth/FEAT_PAuth2/FEAT_FPAC/FEAT_FPACCOMBINE=1`。
2. **Adreno 830 活体 GMU HFI msg `30` 动态 DCVS 调频器（`patches/kernel-0040`）**：
   - 保留 Step 9 活体 HFI 队列并在 `adreno8_gpu_submit()` / `adreno8_gpu_worked()` 中以 `100 ms` 周期采样 `CP_ALWAYS_ON_COUNTER` 忙时负载，排空直连环后发 HFI msg `30` 在 SM8750 10 档 OPP（`160..832 MHz`, `bus 2..10`）间按需升降频并联动 `hakios_thermal_step()` 温控封顶；同时路由 `hakios_adreno_core_mhz()` 与 `kern.hakios.gpu_mhz` / `gpu_dcvs_changes`。
   - 小米 15 Pro 真机实拍（`haotian-phase7c-dcvs.img`, CI `47812686305`, `IMG_3008..3009.JPG`）**一次全绿**：**`DCVS: 160->342 MHZ (1 VOTES)`**、**`GPU: 4077 -> 1911 US/F`（`523.3 FPS`）**、**`SPEEDUP: 2.1X`**（实测加速比 `2.133×` vs 频率比 `342/160 = 2.1375×` 吻合度 **99.8%**），动画中实时刷新 `LIVE GPU CLOCK: 342 MHZ`。

---

## 2026-12-07 · Phase 7C Step 2B Adreno 830 GMU HWSCHED + `SCM_MP_ASSIGN` 安全 CB3 + 双硬件环 `RB0`/`RB1` 硬件抢占真机验收（H-146）

1. **GMU HWSCHED 架构与 CB3 `SEC_MAX_PT_PAGES` 关键定位（`patches/kernel-0041`）**：
   - 新增受控路径 `adreno8=14 adreno8_preempt=1`（`adreno8=13` 零回归）：在释放 GMU CM3 复位前写入 HWSCHED 17-header HFI 表、VRB（`0x60100000`）与 Trace（`0x60101000`）、`GMU_GENERAL_11` 与 `GMU_AHB_FENCE_RANGE_0=0x8a0`；实现 `HFI MEM_ALLOC (msg 20)` 回调分配器与 `SCM_MP_ASSIGN` 安全内存移交（`CB3 / SID 2`）、HWCG + `powerup_list`、`RAW131` CP 初始化 + `PAS 13 ZAP`、`REGISTER_CONTEXT (msg 128)` 双硬件上下文（`RB0 id=1 prio=0` / `RB1 id=2 prio=1`）及 `BoardGPU.cpp` 多优先级 submitqueue / 跨环栅栏路由。
   - 首测 `3ae21ef` 跑通前 10 个 `MEM_ALLOC` 后在第 11 个 `kind=5`（`flags=0x1007`, `sz=0x20e0000` = `32.875 MiB` 安全 CB3 抢占上下文记录）静默失败；定位为 `SEC_MAX_PT_PAGES=16u` 而映射 `0x20e0000` 实际需 **23 页** CB3 页表。将 `SEC_MAX_PT_PAGES` 与 `GMU_MAX_PT_PAGES` 提至 `128u` 并补齐所有错误路径日志（commit `1f39e93`, CI `47826734200`）后真机一次全通。
2. **小米 15 Pro 真机全栈验收（H-146）**：
   - 内核实拍：`SCM_MP_ASSIGN + CB3 READY! iova=0xf0000000 size=0x20e0000 (23 pt, 163 data regs, s2cr2=0x303 fsr=0)`、`HWSCHED START ACKed! (13 MEM_ALLOCs, cb3_on=1)`、`RAW131 CP_INIT ACKed & IDLE!`、`PAS 13 gen80000_zap.mbn` (`16978 us`)、`RAW131 post-ZAP scratch=0x600dc0de -> PASSED!`、`RB0/RB1` 双环冒烟全部 PASSED。
   - 用户态 `arm64e` `/sbin/gpu_render`（`haotian-phase7c-hwsched-v2.img`）OLED 实拍全绿：**`HWSCHED PREEMPT: PASS`**、**`RB0 6645US < RB1 34915US OK`**（`prio=0` RB0 在重负载 `prio=1` RB1 在途期间借 CB3 安全抢占在 `6.65 ms` 率先完成，快 **`5.25×`** 且双环 DRAM 像素与 marker 全部核验通过）、**`DCVS: 160->342 MHZ (1 VOTES)`**、**`GPU: 4080->1912 US (2.1X)`**（`523.0 FPS`）、**`HWSCHED RB0+RB1 + CB3 + DCVS OK`**。




---

## 2026-12-16 审计/视频轮次记录（证据 A-00..A-09）

- 目标分支 `haotian/phase1-shell-bringup` HEAD `2990efb` 检出；补丁栈实际为 72 kernel + 7 opencore（文档旧值 55 已过时）；`kernel-0071` 重号发现并改 `0072`。
- `upstream.lock --check`：`kernel@common` 已由 `f6255b62` 前进到 `e0a081ab`（3 提交：BoardGPU spare buffers/hang blame/4 GiB 限制、ArcturusEngineCA CAMetalLayer drawable 解卡、mescal Weather 签名），`k90-port` 前进；本仓**不自动跟随**（D-18），需人工评审后更新 lock 并重跑全套门禁。
- CI：run `49694649749`（`6ee9ace`，macos-15，14 步 success）是视频对应的最后一次 kernel 构建；HEAD `2990efb` 未触发 kernel（paths 缺 pack 脚本，已修）。
- 视频 `IMG_3299.MOV`：`metal=1`、`cs35l43=5`、`fb_console_keep=1`；`cs40l26` 服务与 `AHSFirmwareReadyNotifier` 已启动；gpu2-metal heap 131072 B（已用 69632）拒绝 69632 B 的 122×122 纹理（客户端自选堆；查询==分配 69,632@4096；拒绝后有独立纹理兜底；A-12 `docs/GPU_HEAP_BRINGUP.md`）；同录屏 SpringBoard 被反复采样（swap 仍持续到 195 s `swap 4901 (#4900)`，但 `fb_console_keep=1` 未呈现用户态帧；因果未证）；无 haptic 用户态 I/O 日志；音轨无 130 Hz 谱。
- 结论：触觉断点在用户态/音频路由侧，非内核驱动；gpu2-metal 堆不足为桌面可用性首要缺陷。
- 新增 `kernel-0073`（HAL Actuator `start_io` 打开 `/dev/hakios-haptic` 结果日志）仅诊断；未编译（历史快照；后由 CI run `49750434097` 编译，见 A-10；0076 与 haptic_check 由 `49772375219` 编译，见 A-12）。
- `build_manifest.py` 的 `ALLOWED_GAPS` 记录 `('kernel', 5)`（0005 已并入上游 0bec4f51/f6255b62，编号永不复用）。

---

## 2026-12-17 收尾复核：上游 `e0a081ab` diff 人工审阅与 schedule 失败归因（证据 A-12.1.8）

1. **状态复核**：HEAD `89f4c2e`（`haotian/phase1-shell-bringup`，worktree clean），75 kernel + 7 opencore + 3 gpu2 补丁；`--static` PASS、`--built work/tmp/art6/x` PASS；最新 `check` run `49947511419` success；`adb devices`/`fastboot devices` 为空，**无 H-147**。
2. **漂移实测**：`git ls-remote` 得 `common=e0a081abc507…`（pin `f6255b62`）、`k90-port=c8102945b3dd…`（pin `aca2995634`）、`xnu-opencore main=4a434f86b9…`（same）、`hakios-arm64e-dada main=f1ae906fcc4…`（same）；本分支 `sync-upstream.sh --check` 报 `kernel MOVED`、`sm8750-k90 MOVED`（exit 1）。`ref` 与 `role` 是不同字段：日志末尾 `(main)`/`(reference)` 为 role，比较本身用的是 `refs/heads/common` 与 `refs/heads/k90-port`，无误判。
3. **上游 3 提交逐项审阅**（`609 insertions / 53 deletions`，3 文件）：`ca471628` mescal Weather 同步签名（提交说明自述 "Not run on the phone yet"）；`2d101f8c` `ArcturusEngineCA.m` 的 `CAMetalLayer` drawable 解卡（`-nextDrawable` ≥400 ms 切 `textureUsage` 强制 flush，防 `0x8badf00d`/黑帧）+ 客户端 gating 重构（`HM_POSTERS`、`metal_not=`/`arcturus_not=`、`metal_apps=0`、`hm_owner_app`）；`e0a081ab` `BoardGPU.cpp` 的 `GPU_BUFFER_MAX (4ull << 30)`（原 256 MiB）、`hang blame`（重复 hang 的 pid 归责/终止）、`gpu_spare` 预分配 spare buffers（1..32 MiB 后台线程）。
4. **与 A-12 结论的关系**：`e0a081ab` 改的是内核 `HakiosGPU::gemNew` GEM buffer 上限与 hang 归责，A-12 的 `OutOfMemory(Heap)` 是 nativemetal/Metal heap（客户端 `MTLHeapDescriptor.size=131072`、`69,632 B @4096` 查询==分配、`0003` 诊断）。层次不同，吸收该提交不修 A-12 根因，`docs/GPU_HEAP_BRINGUP.md` 结论不变。
5. **兼容性实测（不吸收的量化依据）**：`git archive e0a081ab` 导出 1412 文件，按顺序 `git apply --check` 当前 75 个内核补丁 → **62 通过 / 13 拒绝**；首个 `kernel-0041-adreno-gen8-hwsched-preempt.patch`（H-146 真机验收项），其余为 `0045`/`0056`/`0059`/`0064`/`0065`/`0066`/`0067`/`0068`/`0069`/`0071`/`0074`/`0076`。`BoardGPU.cpp` 被上游改动 402 行，与本仓 8 个补丁改同一文件。结论：维持 `KERNEL_SHA=f6255b62` / `BOOTLOADER_SHA=4a434f86`，不开变基轮次（D-18 补充）。
6. **schedule `49818071333` 归因**：定时事件检出默认分支 `main` `4a961ba`（env `KERNEL_SHA=d07af09f92`，与本分支不同 pin 集）；`pins` job 报两项 MOVED，另一个 job 的 `apply-patches.sh --check` 在 `d07af09` 上于 `kernel-0067` 失败（4 个文件 `patch does not apply`）。**均非目标分支回归**（D-19）；判定健康度以本分支 push/dispatch runs 和本地三类门禁为准。


---

## 2026-12-18 a12.8（证据 A-13）：冷启动卡死链、缓存进镜像、开机温控宽限、后台编译 QoS、5 分钟 diag

- 用户复核视频 100–115 s：按电源键/点屏无反应 = 系统卡住（非熄屏）；`memorystatus_perform_idle_demotion() timed out stuck process` 涉及 appstored/networkserviceproxy/eligibilityd/frauddefensed/localizationswitcherd/aonsensed；SpringBoard 阻塞在 `xpc_connection_send_message_with_reply_sync`；`scmi-gov` dom1 busy=95%，93–95 °C、`held back 2~3 of 13`；GPU 正常（backboardd 0 错误、持续换帧、SpringBoard 继续建管线）。推断：冷缓存下每开机会全部重编译着色器（`/private/var` 每次为 RAM 空盘，K90 的 `/private/var/db/annibale-*` 缓存不跨开机）→ CPU 满载 + 过热压频 → 后台服务卡死。未真机验证。
- 代码事实：K90 `annibalemetal_prewarm.inc`（`annibale-pipeharvest/<prog>.harvest` 输入记录 + 首 device 后台线程重建，magic `ANNHARV1`）、`annibalemetal_stitch.inc`（`annibale-aircache/*.air`）、Mesa `0015-ir3-disk-cache-darwin-uuid.patch`（`annibale-ir3cache/<LC_UUID>/mesa_shader_cache`）与 `annibale-nircache`；K90 `var.skel.extra` 声明四目录 0777；K90 ir3 缓存实测第二次开机 backboardd 95.3%、iconservicesagent 100% 命中。haotian `init.c` 每次 RAM `/private/var` + `var.skel` 的 `f` 行从镜像复制；`var_apfs`/`var_store` 需写 flash，被只读 `ufs_probe=4` 阻断。K90 pin `c8102945` 的 `annibalemetal.m` 已 include prewarm/pipecache；`build-annibale-metal.sh` 已 `-Dshader-cache=enabled`。
- 实现：`kernel-0081`（`th_boot_grace=180` 默认，`th_boot_policy`：850/780/1020→1000/970/1020；`diag=1` 300 s/5 s 采样线程；`hakios_thermal_status`、`hakios_scmi_perf_status` + `scmi_gov_busy[]`、`hakios_fb_swaps_shown` + `gSwapsShownTotal`；`init.c` 补 `annibale-nircache`/`annibale-pipeharvest`）；`patches/annibale/0001`（prewarm `QOS_CLASS_BACKGROUND`）、`0002`（Mesa ir3 compile queue `QOS_CLASS_BACKGROUND`）；`build-annibale-metal.sh` 套用+grep；`pack-darwin26-boot.sh --shader-cache-dir`（stage `etc/hakios-varcache` + var.skel `d`/`f` 行，32 MiB 上限）、`--diag`（`diag=1 diag_sec=300 diag_period_ms=5000 tl_console=1`，默认 keep=1）；`scripts/collect-annibale-cache.sh`；`pack_record.py` `shader_cache` 段（selftest 30/30）；`verify-build-gates.sh` 新断言；shellcheck SC2054 修复（`"-Dgallium-drivers=softpipe,freedreno"`）。
- 验证：`apply-patches --check` 87 补丁 PASS；`--static` PASS；本地夹具打包（3 文件 126 B、var.skel 7099 B/119 行、boot-args 含 diag 串）`pack_record verify` + `--pack` PASS；CI：`check` `50218839009` success，`kernel` `50218838966` success（artifact `17191658702`，manifest `f6c02ea4…`，80 kernel + 7 opencore，`--built art7` PASS），`annibale-metal` `50218839072` success（artifact `17192457215`，`AnnibaleMetal` `75b833f3…` 含 `annibale-pipeharvest`）；`pack-darwin26-macos` `50218838989` 因默认 kernel_run_id 指向旧产物在新门禁失败（已更新默认至 `50218838966`）。**无真实缓存样本、无真机、无 H-147。**

- 2026-12-18 K90 缓存导出准备：K90 HakiOS 无 adbd，只能走 K90 `k90auto` 的 `rsh.py`/`fetch.py`（fastboot `oem sh` + annsh），或 `--adb`（仅当设备 shell 可读 `/private/var/db/annibale-*`）。K90 repo/release/GitHub code search/web 均无公开缓存样本。新增 `scripts/export-k90-cache.sh`，用 mock K90 仓库与 mock adb 端到端演练导出 5 文件 → collect → 打进 haotian 镜像（`var.skel 7462 B/121 行`）；当前无任何连接设备（adb/fastboot 空），真实导出与 haotian 上机验证被设备阻塞，未新增 H-*。


---

## 2026-12-18 A-13.8（无 K90）：haotian 自举缓存 outbox 导出链路

- K90 仓库核对：`hackios-xnu-kernel@c8102945`（`k90-port` 头）与 `hackios-xnu-userland@3b33f37` 之后仅 2 个 media 提交；K90 repo/Release 无缓存样本；K90 缓存跨开机靠 `/private/var` 挂在持久 `darwin_var` APFS（`init_mount.inc` `/dev/disk1s2` + `annibale_ufs.c` 原生写），并经自带 USB 的 UEFI/loader `oem recording`/`get_staged` 取回。
- haotian 现状：`/private/var` 每次为 RAM fs；UFS 只读（D-13/D-20）；OpenDuet 无 USB（H-48/H-62/H-64、D-02）；但内核已有 `/dev/hakios-out`（`out_mb=N` → `loader_sound`）与 loader `oem sound`/`get_staged`/resident-run 协议（`arch/arm64/boot/src/{commands.c,run.c,othercore_start.c}`）。
- 移植实现：`tools/cache_dump.c`（libmini 静态 arm64；等待 SECS → 遍历四目录 → `HTCACHE1` 流 → `/dev/hakios-out`；`main(argc, argv, envp)` 匹配 libmini）；`scripts/cache_archive.py`（verify/unpack/selftest 22/22）；`scripts/pack-darwin26-boot.sh`（`--cache-export/--outbox-mb/--emit-run-files/--run-secs`；`/etc/rc` 首行 `/hakios/bin/cache_dump SECS &`；`out_mb=`；`resident.img` loader+usb=1；`run.payload` + `loader_return_after=N`）；`scripts/export-haotian-cache.sh`（`boot resident.img`→`getvar board`→`stage run.payload`→`oem run`→`getvar result`→`oem sound`→`get_staged`→`oem log`→`reboot`→unpack→collect）；CI 编 `cache_dump`、selftest、static/`--built` 断言、pack workflow 默认 run。
- 验证：CI `kernel` 首跑 `50229892695` 失败于 `cache_dump.c:247` `conflicting types for 'main'`，修正 `18e0af5` 后 `50230612340` success（artifact `17197253809`，`cache_dump` `5dc7537d…` 53,824 B，manifest `2a397ec2…`，kernel `65f1e9d0…`，`--built art8` PASS）；`check` `50231712027` success；`pack-darwin26-macos` `50231711937` success（`boot.img` 20,037,632 B `57fc8a83…`）；本地 mock/真实 artifact 端到端 5 文件/253 B → 回填 `--pack` PASS。
- 未做：真机（无设备，无 H-147）；`cache_dump` 真机运行；OpenDuet 下取回不可用（需路径 A 带 USB DXE 的 UEFI，或路径 B 经授权的持久 var/自有分区写）；缓存仅对 `--metal 2`（AnnibaleMetal）有效，`--metal 1`（HakiosMetal/gpu2）不适用。

---

## 2026-12-18 A-14：OpenDuet USB2 设备栈（`opencore-0008`，按 K90/主线移植，未上机）

- 来源核对：MPHY/USB 链路由主线 `drivers/phy/qualcomm/phy-qcom-eusb2-repeater.c`、`phy-qcom-m31-eusb2.c`、`drivers/clk/qcom/{gcc,tcsrcc}-sm8750.c`、`drivers/usb/dwc3/{core,gadget,ep0}.c`（U-Boot 同名实现），haotian 主线化 DTS（`sm8750-xiaomi-haotian.dts`：`maximum-speed="high-speed"`、`preem=3/amplitude=0xa/squelch=-2000`、`pmih0108_eusb2_repeater`），厂商 `repeater-qti-pmic-eusb2.c`/`phy-msm-m31-eusb2.c` 与 K90 裸机 SPMI（`loader_06a_screen_ui.inc` 的 `spmi_obsrv_read`、`loader_spmi_reboot_private.h` 写窗口 `0c500000+1000*n`、`annibale_haptic.c` v7 通道查找）核对；SPMI 基址/EE 与 H-88 真机记录一致。
- 实现：`DuetUsbHw.c`（SPMI v7 读写、PMIH010x `0xfd00` 中继器 init/tuning、M31 PHY setup/override/reset + tcsrcc/gcc 两个位、DWC3 软复位/设备模式/高速 DCFG/4 KiB 事件环）、`DuetUsbGadget.c`（EP0 状态机、物理 EP2/3 bulk 0x01/0x81、`HAKIOS_USB_DEVICE_GUID` 协议、DMA 缓冲 <4 GiB + `dc cvac/ivac`）、`OpenDuet.c`（DTB 解析 + 协议注册表 + `usb_duet_register()`）；`patches/opencore-0008`（1702 行 diff，三文件）。
- 关键纠正（相对归档实验）：`DEVTEN` 位定义按 U-Boot/Linux（disconnect bit0/reset bit1/connectdone bit2/link bit3 = 0x0F，归档为偏移一位的 0x0E）；`DCFG` 强制 HS（清速度位与 `LPMCap`）；SPMI 总线 `#address-cells=2` 需取 reg 首格作 slave。
- 验证：本机 clang `-Werror` 编译 OpenDuet + ld.lld/objcopy 链接（`ARMd`/`ODCF`）；`tools/duet_usb_selftest.c` 模拟 DWC3 驱动真实 `DuetUsbGadget.c`，`scripts/test-duet-usb.sh`（wasm32+node）PASS；`--static` §4b PASS；`apply-patches --check` 88 补丁 PASS。
- 未做：无真机（adb/fastboot 空），未运行 resident loader/导出；无 H-147；stage 1..7 与上机步骤见 `docs/USB_DEVICE_STACK.md`。


## 2026-12-18 A-15 / H-147：真机只读取证核对 USB 设备树

- 真机 `c6968f99`（`haotian`/`2410DPN6CC`，Android 17，`6.6.118-android15-8-gf72a02f47f4b-abogki551678766-4k`，root `u:r:ksu:s0`）adb 在线；`fastboot devices` 为空。只读 `/sys/firmware/devicetree/base`、`/proc/iomem`、`/sys/bus/spmi/devices`、`getprop`，快照 `work/tmp/h147/device-evidence.txt`。
- 核对结论：`opencore-0008` 的 SPMI 基址/`ppid=0x7fd`/slave 7/`0xfd00`/`dwc3`/`hsphy`/TCSR/GCC 位与 `(value, register)` 顺序全部与真机一致；`qcom,param-override-seq` 真机 96 B/24 u32/12 对，`overrides[16]` 截断 → A-15 修复 + 硬件层主机自测（负例验证）。详见 `EVIDENCE_LEDGER.md` H-147 / A-15、`docs/USB_DEVICE_STACK.md` §2.1、`DECISIONS.md` D-27。
- CI（HEAD `d34a06d`）：`check` `50244533314` success（step 11 新硬件层自测、shellcheck、`-Werror`）；`kernel` `50244533124` success（artifact `17203576552`，manifest `4b325d73…`，`OpenDuet.bin` `77f424d0…`），本地 `--built` PASS。
- 边界：未写寄存器/未 flash/未重启/未启动 HakiOS；USB 枚举与缓存取回仍未验收，真机从 H-148 起记。

---

## 2026-12-26 · Phase 1/2：10 个参考仓源码级审计与六层产品 Profile

- **参考仓审计（浅克隆，固定提交）**：Chiron `1c69fbd`（UniXNU + iOS 27.2 + NativeAdreno）、K90 `18cfc99`（含 `bcc3590`/`4b1cd7d` 子模块）、xnu-k90-port `bcc3590`、PKR110 `523fd89`（归档，Turnip/m2v）、ios-hyper `5d14990`（与 haotian 上游同源，`boards.py` 机制已具备）、fuxi `915ac94`（16 KiB CPU + 4 KiB GPU 混合页表，不适用 4 KiB 的 haotian）、AdrenoMetal `a28c12e`（弃用）、NativeMetal `13fdbea`（主线仅 A740/A750）、LLM-Docs `90f1a31`、UniXNU `ccd2dc1`。逐仓结论与 25 项 `Adopt/Adapt/Prototype/Reject/Keep` 见 `REFERENCE_AUDIT_AND_DECISIONS.md`。
- **基线要点**：上游 loader `conventions.h` `MAX_MEM_SIZE = 0x1F0000000`（7.75 GiB）+ 4K 引导页表 20 页（8 GiB）→ `memory 7935 MB`；K90 的 KVA 预算修复已由 `kernel-0109` 移植；`MiniIOSurface` 78 MB OOM 是 `KMA_DATA_SHARED` VA 碎片而非物理 RAM。K90 已前进到 `bcc3590/4b1cd7d`，haotian 钉 `c8102945/3b33f375`（约一个月差距），决策为按项 backport、不整体升级。
- **本分支落地**：`port/iphone17promax`（自 `6d8ef39`）新增 `product/iphone17promax.json` + `scripts/product_profile.py` + `tools/hakios_product_profile.h`（六层 Profile，`check` 进入 `verify-build-gates.sh --static` §4d 与 `check.yml`）；`tools/mkxpc.c`、`tools/inject_calls.m` 改用 Profile 宏；`patches/kernel-0143-product-identity-bootargs.patch` 令 loader 的三个产品字符串可由 cmdline 覆盖（默认不变）；`port/**` 加入各 workflow 触发。
- **未做**：Phase 3–6（内存/GPU/显示/温控/交付）；真机验证全部 `PENDING_DEVICE_TEST`。

---

## 2026-12-26 · Phase 3：内存治理（窗口开关默认关，40 页引导页表，12gb/16gb 参数化）

- **为什么不是 12 GiB zone VA / 不是 5/8**：读了 XNU 12377 源码（`osfmk/arm64/start.s`、`arm_vm_init.c`、`osfmk/vm/vm_kern.c kmem_add_extra_claims`、`vm_compressor.c`、`mach/arm/vm_param.h` 与 `osfmk/kern/zalloc.c`）：4 KiB `!ARM_LARGE_MEMORY` 内核 VA ≈47.94 GiB，窗口增大 7.25 GiB 会等量挤占 kmem 区，但 15 GiB 档在 zone VA 16 GiB + compressor 4 GiB + io 1 GiB 下仍有 ≈3.25 GiB shared（估算），故按用户口径保持 16 GiB、5/8 只留作有真机压力时的备选。
- **机制来源**：窗口条目 `memsize` 的机制取自 K90 loader（`loader_01_base_log_dt.inc` 的 `MAX_MEM_SIZE_LIMIT`、`loader_04_fault_payload_nvram.inc` 的解析、`loader_05_layout_run_kernel.inc` 的 `min(free, max_mem)`），数值按 haotian 重算（默认 7.75 GiB 不动、硬上限 18 GiB 对应 40 页，而不是 K90 的 6 GiB / 14 GiB / 32 页）；引导页表 20→40 页与 Chiron Wave 80 的 `4k-bootstrap-16g` 机制相同、仅取值不同（Chiron 为 18 GiB 映射选 40 页，K90 为 14 GiB 选 32 页）。
- **改动**：`kernel-0144`（上游 0002 补丁 `* 20` → `* 40`，由上游工作树 `git diff` 生成）、`kernel-0145`（loader `conventions.h`/`payload.c`/`window.c`）、`product/iphone17promax.json` `device.memory`、`scripts/product_profile.py`（`mem-window` 与 `check` 交叉校验）、`pack-darwin26-boot.sh` / `pack_boot_payload.py` 的 `--mem-window`、新增 `scripts/test-memory-window.py`、扩展 `test-boot-interface.py` 与 `verify-build-gates.sh` §4d、`check.yml` 新步骤、`product/README.md`。
- **验证**：沙盒 `.audit/sandbox/p5` `apply-patches --check` PASS、`verify-build-gates --static` PASS；`test-memory-window` 36/36、`test-boot-interface` 187/188（1 环境项）、`product_profile selftest` 25/25、`pack_boot_payload --selftest` PASS、`pack_record` 30/30、`cache_archive` 22/22、`build_manifest --numbering` 151。
- **CI 前提**：合并 `origin/main@8d357e4`（`f412eb5`）后 `cellular-dylib` 恢复 success；`kernel` 工作流在本阶段推送后复核（`xnuloader` 验证 loader 编译，`xnu` 验证 XNU 补丁与 C 工具编译）。
- **未做**：`MiniIOSurface` OOM 归零计数（D-02）、真机 `hw.memsize`（D-01）与扩窗真机启动（D-03）；全部 `PENDING_DEVICE_TEST`。

---

## 2026-12-26 · Phase 4：GPU / Metal（缓存键、回收重试、256-IB、BO 池评估）

- **同步基线**：合并 `origin/main@02ae7da`（`423ff4b` H-172 为最近真机验收基线，含 `kernel-0142-dsds-dual-voice-clients`），本分支三个补丁顺延为 `kernel-0143..0145`；序列 154（146 kernel + 8 opencore）。
- **缓存核查（钉版 `c8102945`/`3b33f375`）**：Mesa 0015 已含跨 UID `0777`/`0666` + `fchmod`、libannibaleair UUID 命名空间、renderer（芯片）与命中日志；上游 `fs/ramfs/ramfs.c` 已含 `rn_mapped_write` + `ramfs_sync_mapping()`（`UBC_PUSHDIRTY | UBC_SYNC`）；缺的是 AIR 键的芯片/驱动 ABI/feature bits → `patches/annibale/0003` 升为 `annibale-air-v3-chip-abi-features`（`-annibaleChipId` 读 MSM PARAM 0x03、bundle LC_UUID、`RW_AIR_CACHE_DRIVER_FEATURES`），`build-annibale-metal.sh` step 2a 对 Mesa 0015 与 0003 标记做失败即停校验。
- **回收重试**：`patches/kernel-0146` 在 `BoardGPU.cpp` 增加 `reclaimAddress()`（boot-arg `gpu_reclaim` 默认 1）：释放所有客户端 kept + reap 已完成的 given-back → 重试 → 等一个 pending fence 至多 50 ms（`gpuWait` 放锁）→ 最终扫描一次（不再等待）→ 限频 `NO_RANGE` 诊断（`hakios_gpu_space` 状态）。`newBuffer()` 先取地址后选 handle，等待后重验 `fClosed`。
- **256-IB**：`patches/kernel-0147`（boot-arg `gpu_ib256` 默认 0）：`=1` 时上限 256、`addresses[]`/`words[]` 改 `IONew`/`IODelete`；复用后端已存在的 `ADRENO8_HWCTX_MAX_IBS`=64 分块（256 IB → 4 块，ring 需 1088/8192 words）。
- **BO 池评估**：保持每客户端 kept 池 256 MiB / 512 槽 / 60 s / `gpu_keep=1` 与内存压力 trim；不启用 PKR110 spare 池（8×3、192 MiB）与 640 MiB 数值（待 D-01/D-08 真机数据，D-44）。
- **验证**：本机沙盒 `apply-patches --check` PASS（154）、应用后 `verify-build-gates --static` PASS；`scripts/test-gpu-phase4.py` 36/36、`test-memory-window.py` 36/36、`test-boot-interface.py` 187/188（1 环境项）、`product_profile` 39 ok / selftest 25/25、`pack_boot_payload --selftest` PASS、`build_manifest --numbering` 154；0003 补丁 `git apply --check` 可干净应用到固定版 K90 源码。CI 结果见 `phase4/PHASE4_REPORT.md`。
- **未做 / PENDING_DEVICE_TEST**：`gpu_ib256=1` 对比、回收/NO_RANGE 实机日志、AIR v3 冷/热缓存命中、BO 池真机内存数据（D-08/D-09）。
