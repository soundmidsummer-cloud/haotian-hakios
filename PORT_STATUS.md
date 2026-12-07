# PORT_STATUS — Xiaomi 15 Pro (`haotian`) / SM8750 / Adreno 830

**本文件只记录当前版本经得起复查的真实状态。** 状态词汇严格取以下六种，含义固定：

| 状态 | 含义 |
|---|---|
| 未实现 | 没有代码 |
| 已实现 | 有代码/配置，逻辑完整，但未经编译 |
| 已编译 | 本版本产物真实存在，路径与哈希可查 |
| 已通过设备测试 | 在 `$SERIAL` 真机上运行并留有日志/实拍证据 |
| 已完成验收 | 设备测试通过且功能符合验收标准，有日志+截图 |
| 存在阻塞 | 缺少本机无法获得的前置条件，已写明是什么 |

最后更新：2026-12-07 ｜ 基线：`hakios-xnu-kernel@d07af09` + 41 补丁、`xnu-opencore@4a434f8` + 7 补丁

---

## 0. 当前全局结论

1. **Phase 1 真机闭环已通过（H-93）**：
   - 真机完整跑通 `OpenDuet` → `loader.efi`（`PLATFORM HAOTIAN`、`1440×3200@0xFC800000`、8 核枚举）→ XNU 12377 (`console_scale=2` 16×32 大字可读) → PID 1 `OpenLaunchd` (`OC: OpenCore HakiOS 0.7.5`) → `startup.sh` → `#` 交互式 Shell；`kernel-0005`（`recount` 小核越界修复）与 `kernel-0006`（无串口 Panic 双重影修复）均获真机实证。
2. **Phase 2 五大核心子系统与硬件 RTC 已在真机全部验证通过（H-94..H-110, H-117, H-118），并已完成代码安全加固与主机单测全绿修复（H-113, H-114）**：
   - **8 核 SMP（`cpus=8`，H-94）**：6×Oryon-M + 2×Oryon-L (`Aff2=1`) 全部拉起，真机实证 `hw.ncpu: 8`、`8 processors running`。
   - **SPMI v7、PMIC 按键与 RTC（`buttons-pmic` / `rtc`，H-95..H-97, H-118）**：SM8750 v7 仲裁器（`0x70020000`, 896 通道）定位 ch501 (PMK8550 PON) / ch618 (PM8550 GPIO6)，三键按下/松开均有记录，1256 次读 0 失败；PMK8550 RTC (`0x6100`, ch51) 正常读通。
   - **CPU 调频（`cpufreq-scmi`，H-100..H-101）**：`cpucp-v2` 双字门铃（`scmi_perf_doorbell=2`）实测 SCMI 4.0、2 调频域（sustained `3.53 GHz @ L17` / `4.09 GHz @ L15`），抬档后启动时间由 ~35 s 缩短至 **5.44–7.33 s**。
   - **温控（`thermal`，H-102..H-105, H-117）**：四路 TSENS 35–40 °C 稳态读数成立，且已在 **H-117** 真机实证连续 6 级降档（`89.9 °C → 65.7 °C`）。
   - **MIPI DCS 硬件背光（`backlight`，H-106..H-110, H-113, H-114）**：DSI 控制器 2.9 (`0x20090000`, `ctrl 0x1f5`) 写 `0x51`（2 字节 MSB-first, 15..16383）后屏幕实际变亮，`dispcc` 扩至 `0x10000` 并恢复 `CFG_GDSCR (+4)` 保护后真机零警告通过。
3. **Phase 3 触控（`Synaptics S3910VA0A0-15.20`）已在真机完成验收（H-112, H-115..H-117）**：
   - 实时 `/sys/firmware/fdt` `boards.py compare` **33 项一致、0 差异**；攻克 `tlmm.h` `EGPIO_APPS (BIT 12)`、`SYNA_MAX_PAYLOAD = 4096` 与 HBP→LBP 切换，真机实测 3 指并发 559 帧 `0x11` 报告 0 帧错、`"touch-synaptics"` 已写入 `board.dts`。
4. **Phase 4 UFS 4.0 存储只读唤醒与 GPT 分区识别已在真机完成验收（H-129..H-132，零闪存写入）**：
   - 查明 ABL `UFSDxe` 退出前对 `WLUN 0xD0` 下发 `START STOP UNIT (PC=3 = UFS-PowerDown)`（`abl_upiu=62d00001 ... 1b 30`）；经 RPMh 8 路电源轨 + SM8750 Pin 215 `UFS_RESET` (`0x0f1e2004/0x0f1e3000`) 脉冲 + `HCE` + `DME_LINKSTARTUP` (`7.89 ms`) + `NOP_OUT` (`360 µs`) + `fDeviceInit` (`polls=2`)，在 `< 4 GiB` DMA (`0xBC000000`, `apps-smmu CB0 M=0`) 上一次读通三星 **`SAMSUNG KLUFG4NHHB-F0G1` rev `1700`**、容量 **`128,635,904 × 4096 B`（490 GiB）** 及 LUN 0 `"EFI PART"` 64 项真实 GPT 分区表（`switch/ssd/dbg/bk01/secinfo/bk03/bk04/keystore...`）。
5. **Phase 5 Adreno 830 (Gen8) GPU 全 12 步内核闭环已在真机完成验收（H-119..H-128）**：
   - 真机跑通 CX GDSC → KGSL-SMMU CB2/CB0 → GMU CM3 → HFI v2.7.1 + START/DCVS → `OOB_GPU` GX 3D 核唤醒 → SQE/AQE `CP_INIT` → TrustZone PAS 13 本机 `gen80000_zap.mbn` 认证 (`0x9b09a000`, `17.1 ms`) → `CP_SET_PROTECTED_MODE(0)` (`8 µs`) → 非安全态 `CP_MEM_WRITE 0xcafebabe` (`8 µs PASSED`)，与 Phase 1–4 同启稳态 **`39.2 °C`** 进 `#` Shell。
6. **Phase 6 线性马达（`CS40L26A-A1`）与蓝牙 6.0（`FastConnect 7900 / WCN7861` → Darwin `BoardBluetooth`）均已在真机完成验收（H-133..H-141）**：
   - 双 `CS35L43-A1` 功放 `@0x40/@0x42` 识别通过（H-133）；`CS40L26A-A1` 线性马达经 SPMI v7 写通道实证 130 Hz / 200 ms 无破音共振振动与软关断（H-134..H-137）；
   - **`FastConnect 7900 / WCN7861` 蓝牙 6.0 全栈闭环验收（H-138..H-141）**：实证 `PMK8550 GPIO3 (0x0ba)` 32.768 kHz `sleep_clk` + `gpio18/19 func 1` + AOSS QMP `4/4 wlan_pdc (s5f)` + 8 路 HPM → `SE_UART_MANUAL_RFR (0x2ac)` 切 **8 Mbps** → 装载 `brhperifw20.tlv` / `brhperinv20.bin` / `tmel_peach_20.elf` → `ACTIVATE BT` → 装载 `brhbtfw20.tlv` / `brhbtnv20.bin` → `HCI_Reset` → **`patch 0x6d50→0x80ab`, `hci=14/lmp=14 (BT 6.0) mfr=0x1d`, `BD_ADDR 02:87:50:15:00:01`** → **正式注册 Darwin `BoardBluetooth`（IOKit `"bluetooth"` + `/dev/btwake` + Skywalk `com.apple.uart.sk.bluetooth`）**！
7. **Phase 7A ARM64e 原生硬件 PAC (`HAS_STD_PAC`) 已在真机 8 核 Oryon 一次验收通过（H-142）**：
   - `patches/kernel-0037` 修复核 0 直接引导 `secondary_cpu_entry` 次核 PAC 密钥交接与 `XNU_ARCH=arm64e` 构建参数；真机实拍 `Mach-O 64-bit arm64e` 内核拉起全部 8 核 Oryon（`8 processors running`），独立 `CPU_SUBTYPE_ARM64E` 程序 `/sbin/pac_check` 两轮均通过 `pacia/autia+blraa`、`pacib/pacda/pacdb+pacga`、`4020 rounds key stability`（每进程独立随机 IA/IB 密钥）及 `bent_return` 篡改签名返回地址触发 **`SIGBUS (sig=10)`** 硬件击杀，与 Phase 2–6 全驱动（含 WCN7861 8 Mbps `BoardBluetooth`）并发稳态 **`32.3 °C`** 进 `#`！
8. **Phase 7B Adreno 830 `BoardGPU` (`HakiosGPU`) IOKit 服务与用户态 `arm64e` 提交已在真机一次验收通过（H-143）**：
   - `patches/kernel-0038` + `tools/gpu_check.c`：`adreno8=13` 将 Step 12 非安全态直连环（8192 dw）与 KGSL-SMMU CB0（1024 页动态 39-bit 页表池 + 脏页刷 cache + `TLBIASID/TLBSYNC`）晋升为常驻 IOKit `HakiosGPU` 服务并路由全部 17 个 `hakios_gpu_*` 钩子；独立 `arm64e` `/sbin/gpu_check` 真机一次全过 5 项测试（`GET_PARAM`、CB0 动态映射、4× `CP_MEM_WRITE` IB 提交/栅栏等待/DRAM 读回、16 轮连续提交压测 `subs=17 total=117us` 平均 ~6.9 µs/次、`GEM_CLOSE` TLB 解映射），与 `pac_check` + 8 核全栈并发稳态 **`33.0 °C`** 进 `#`！
9. **Phase 7C Step 1 Adreno 830 原生 1440×3200 硬件渲染直出小米 15 Pro OLED 屏幕已在真机一次验收通过（H-144）**：
   - `tools/gpu_render.c`（`/sbin/gpu_render`, `43629a1`, CI `47806333055`）：100% 由 Adreno 830 `RB_A2D` / `GRAS_A2D (0x8500)` / `RB_CCU_CACHE_CNTL (0x88e5=0x087009F0)` + `CP_BLIT` 硬件渲染原生 `1440×3200` `18 MiB` BGRA8888 画面，CPU 预毒化 `0x11223344` 后 **`DRAM VERIFY: PASS 11/11`**，经 `kHakiosShow` 实时播放 90 帧动画并定格硬件遥测画面：**`FRAMES: 91  TOTAL: 370287 US`**、**`AVG GPU: 4069 US/FRAME`**（约 **245.7 FPS** 原生 2K+ 硬件渲染速率）、**`RB A2D + CB0 SMMU + KSHOW OK`**！
10. **Phase 7C Step 2A Adreno 830 活体 GMU 动态 DCVS 调频（`160..832 MHz`）与 Oryon `ISAR2` PAC 上报已在真机一次验收通过（H-145）**：
   - `patches/kernel-0039..0040`（`c8eaee1`, CI `47812686305`）：`commpage.c` 补齐 `ID_AA64ISAR1.APA/ISAR2.APA3`（真机实测 `FEAT_PAuth/PAuth2/FPAC = 1`）；Adreno 830 活体 GMU HFI msg `30` 动态 DCVS 调频器真机实拍 **`DCVS: 160->342 MHZ (1 VOTES)`**、**`LIVE GPU CLOCK: 342 MHZ`**、**`GPU: 4077 -> 1911 US/F`（`523.3 FPS`）**、**`SPEEDUP: 2.1X`**（实测 `2.133×` vs 频率比 `2.1375×` 达 **99.8% 线性缩放**）！
11. **Phase 7C Step 2B Adreno 830 GMU HWSCHED + `SCM_MP_ASSIGN` 安全 CB3 + 双硬件环 `RB0`/`RB1` 抢占已在真机完成验收（H-146）**：
   - `patches/kernel-0041`（`1f39e93`, CI `47826734200`）+ `tools/gpu_render.c`：`adreno8=14 adreno8_preempt=1` 在 GMU CM3 释放复位前建立 HWSCHED 17-header HFI 表 + VRB/Trace；经 `HFI MEM_ALLOC (msg 20)` + `SCM_MP_ASSIGN` 将 `32.875 MiB` 安全抢占记录移交至 `CB3 / SID 2`（`0xf0000000`, `23 pt`, `163 data regs`, `s2cr2=0x303 fsr=0`）；完成 `13 MEM_ALLOCs` + `HWSCHED START ACKed` + `powerup_list` (`ifpc=81 pre=26 dyn=60`) + `RAW131 CP_INIT` + `PAS 13 ZAP (16.98 ms)` + `RAW131 post-ZAP 0x600dc0de` + 双硬件上下文注册（`RB0 id=1 prio=0` / `RB1 id=2 prio=1`）及双环冒烟；用户态 `arm64e` `/sbin/gpu_render` 真机实拍 **`HWSCHED PREEMPT: PASS`**、**`RB0 6645US < RB1 34915US OK`（`5.25×` 硬件抢占胜出，RB1 在途期间 RB0 完成抢占且双环 DRAM 像素/marker 全验）**、**`DCVS: 160->342 MHZ (1 VOTES)`**、**`GPU: 4080->1912 US (2.1X)`**、**`HWSCHED RB0+RB1 + CB3 + DCVS OK`**！

---

## 1. 基础设施与知识体系

| 项 | 状态 | 证据 / 文件 |
|---|---|---|
| 真机硬件档案与 FDT 取证 | 已完成验收 | [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md)、[`docs/HARDWARE_PROFILE.md`](docs/HARDWARE_PROFILE.md)（H-01..H-17, H-88） |
| 驱动审计矩阵与安全前置条件 | 已实现 | [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md) |
| 证据总台账与研究/决策记录 | 已实现 | [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md)、[`RESEARCH_LOG.md`](RESEARCH_LOG.md)、[`DECISIONS.md`](DECISIONS.md) |
| 设备包 `board.dts` + `soc.dtsi`（含 `tlmm=0x0f100000` 与 SM8750 `qup1_se0` 时钟修正） | 已完成验收 | `boards.py check` 通过；实时真机 FDT `compare` **33 项一致、0 差异**（H-86, H-112） |
| 顺序补丁栈（41 内核 + 7 引导） | **已编译（主机全套单测 + XNU `arm64e` 实编通过，H-113..H-146）** | `scripts/apply-patches.sh --check` 顺序校验全绿；涵盖 Phase 1–7C Step 2B 已验证补丁（`kernel-0001..0041`、`opencore-0001..0007`） |
| GitHub Actions `check.yml` + `kernel-macos.yml`（默认 `arm64e` + QEMU `cortex-a710` 双核 PAC 门禁） | 已编译 | 自动打齐全部补丁，产出 `arm64e` `kernel` + `loader.efi` + `OpenDuet.bin` + `launchd` + `pac_check` + `gpu_check` + `gpu_render` + `root.img` |
| 笔记本拉包脚本 & 云端直出 `boot.img` | 已完成验收 | [`scripts/fetch-ci-and-pack.sh`](scripts/fetch-ci-and-pack.sh) + Google Drive 直接交付可引导 `.img`（H-91） |

---

## 2. 启动链

| 项 | 状态 | 说明 |
|---|---|---|
| 手机侧只读 dump | 已完成验收 | 固件 1138 文件、stock DTB、AVB footer、分区表（H-23） |
| ABL 引导 `OpenDuet` | **已通过设备测试** | Header v2/v4 均被接受；真机四色条纹全亮（H-35, H-47, H-70） |
| `loader.efi` 真机识别板级、8 核枚举与 `arm64e` PAC 签名 | **已完成验收** | 真机屏幕实拍 `PLATFORM HAOTIAN`、`1440×3200@FC800000`、`0..500 10000 10100`、`__DATA,__pac_keys` + `secondary_cpu_entry` 8 核同步（H-79, H-81, H-142） |
| XNU 内核真机早期初始化 + `console_scale=2` | **已通过设备测试** | 真机 16×32 字体跑过 VM、Edge 调度器、安全策略至 `GenericARMPE::start`（H-82, H-91） |
| XNU → PID 1 `OpenLaunchd` Shell（QEMU `cortex-a710` 双核 `arm64e`） | **已完成验收** | `47826734200` 完整跑通 2 核 `arm64e` + 两轮 `/sbin/pac_check` 至 `#` 提示符（H-90, H-142..H-146） |
| **XNU → PID 1 `OpenLaunchd` Shell（真机）** | **已完成验收（H-93, H-142..H-146）** | 真机在 `arm64e` 8 核内核下跑出 PID 1 `launchd`、`/sbin/pac_check` 4 项全过、`/sbin/gpu_check` 5 项全过、`/sbin/gpu_render` 1440×3200 OLED 硬件渲染 + GMU 动态 DCVS + HWSCHED RB0/RB1 硬件抢占验收 |

---

## 3. 内核子系统与硬件功能状态

| 子系统 | 状态 | 当前情况与下一步准入条件 |
|---|---|---|
| CPU 单核 (`cpus=1`) + 内存 + GICv3 + Timer | **已通过设备测试（H-93）** | 真机 `#` Shell 下 `hw.ncpu: 1`、`memory 7935 MB`；单核闭环完成 |
| SMP 8 核 (`cpus=8`, Oryon 6+2) | **已完成验收（H-94, H-142）** | 真机 `processors 8`、`hw.ncpu: 8`、`8 processors running`；`kernel-0003` (`Aff2=1`) + `kernel-0037` (`arm64e` 次核 PAC 同步) 均成立 |
| **ARM64e 原生硬件 PAC (`HAS_STD_PAC` + `ISAR2.APA3`)** | **已完成验收（H-142, H-145）** | `patches/kernel-0037, 0039` + `tools/pac_check.c`：真机 8 核 `arm64e` 内核 + `commpage` 补齐 `ISAR1.APA/ISAR2.APA3` + 独立 `CPU_SUBTYPE_ARM64E` `/sbin/pac_check` 两轮全过（`bent_return` 触发 `SIGBUS (sig=10)` 硬件击杀） |
| 显示（GOP 帧缓冲 + `console_scale=2` + GPU `kHakiosShow` 图形呈现） | **已完成验收（H-91, H-144, H-145）** | `1440×3200@32bpp`（BGRA8888）；文本控制台与 `MiniIOMobileFramebufferShow` 全屏 GPU 硬件实时动画呈现均在真机一次验收 |
| DCS 硬件背光 (`backlight`) | **已通过设备测试（H-110, H-114）** | `backlight=2` 写 `0x51` 后屏幕实际变亮：DSI 控制器 2.9 / `ctrl 0x1f5` / `status 0`；面板 15..16383、2 字节 MSB first |
| 按键 (`buttons-pmic`) & RTC (`spmi`) | **按键与 RTC 均已完成验收（H-95..H-97, H-118）** | v7 仲裁器 896 通道；PON ch501 / GPIO6 ch618（1256 读 0 失败）；PMK8550 RTC (`0x6100`, ch51, type `0x7`) 真机实证读通 |
| 温控 (`thermal`) & DDR 带宽探查 (`ddr-rpmh`) | **thermal 已完成验收（H-102/H-104/H-117）**；`ddr-rpmh` 未验 | `thermal=1` 四路 TSENS 稳态；`thermal=2` 实证连续 6 级降档（`89.9→65.7 °C`）并已接入 GPU DCVS 温控限频 |
| CPU 调频 (`cpufreq-scmi`) | **已通过设备测试（H-100/H-101）** | `scmi_perf_doorbell=2` 双字门铃；协议 4.0、2 域；`scmi_perf=2` 抬档后启动 35 s → 5.44–7.3 s |
| 触摸屏 (**Synaptics S3910P**, `synaptics,tcm-spi`) | **已完成验收（H-115..H-117）** | `qup1_se0` (`0xa80000`, `gpio32..35` + `TLMM BIT 12 EGPIO_APPS`) Mode-0 GPIO SPI 实测 `S3910VA0A0-15.20` (`build 4432581`), HBP→LBP (`1439x3199`, 10 指), 3 指并发坐标 559 帧 0 错、`54.9 °C`；`"touch-synaptics"` 已写入 `board.dts` |
| **UFS 4.0 存储（只读唤醒与 GPT 分区识别）** | **已完成验收（H-129..H-132）** | `ufshc@0x1d84000` (`VER=0x400, HW=0x60010000`, `apps-smmu` SID `0x60` CB0 `M=0`)：经 RPMh 8 轨 + Pin 215 `UFS_RESET` + `DME_LINKSTARTUP` (`7.89 ms`) + `fDeviceInit` 从 ABL `UFS-PowerDown` 唤醒，`< 4 GiB` DMA (`0xBC000000`) 只读实测 **`SAMSUNG KLUFG4NHHB-F0G1` rev `1700`（`128,635,904 × 4096 B` = 490 GiB）** 与 LUN 0 64 项 `"EFI PART"` GPT 分区表，零闪存介质写入 |
| USB (DWC3 + PMIC eUSB2 repeater) | 存在阻塞 | 裸机 `OpenDuet` 缺 SPMI+eUSB2 栈（D-02）；中后期评估本地 `Mu-Silicium` 原厂 DXE 调试底座 |
| **GPU (`Adreno 830` / Gen8 + `HakiosGPU` + OLED 渲染 + GMU DCVS + HWSCHED RB0/RB1 抢占)** | **Steps 1–14 + OLED 渲染 + GMU 动态 DCVS + HWSCHED 双环抢占均已完成验收（H-119..H-128, H-143..H-146）** | `patches/kernel-0009..0016, 0038, 0040..0041` + `tools/gpu_check.c` + `tools/gpu_render.c` 真机验收：`HakiosGPU` 全通、原生 `1440×3200` OLED 硬件渲染（`11/11 PASS`）、GMU 动态 DCVS（`160->342 MHz`, `4080->1912 us`, `2.1×`, `523 FPS`）、**`adreno8=14` HWSCHED + `SCM_MP_ASSIGN` 安全 CB3 + 双环 `RB0`/`RB1` 硬件抢占实拍 `HWSCHED PREEMPT: PASS` (`RB0 6645US < RB1 34915US OK`, `5.25×`)** |
| 扬声器 (`CS35L43`×2) / 马达 (`CS40L26A`) / **蓝牙 6.0 (`FastConnect 7900 / WCN7861`)** | **蓝牙 6.0 (`BoardBluetooth`) 与线性马达 (`CS40L26A-A1`) 均已完成真机验收（H-134..H-141）；双功放探测已通过（H-133）** | `patches/kernel-0028..0036`：双 `CS35L43-A1` `@0x40/@0x42`；`CS40L26A-A1` 130 Hz/200 ms 无破音振动验收；**WCN7861 蓝牙 6.0 8 Mbps 全套固件加载（PERI + TME-L + `ACTIVATE BT` + `brhbtfw20.tlv` / `brhbtnv20.bin`，`patch 0x6d50→0x80ab`, `hci=14/lmp=14 mfr=0x1d`, `BD_ADDR 02:87:50:15:00:01`）并正式注册 Darwin `BoardBluetooth`（`"bluetooth"`、`/dev/btwake`、Skywalk `com.apple.uart.sk.bluetooth`）** |
| Wi-Fi (`FastConnect 7900 / WCN7861` PCIe `0x110e`) | 未实现（Phase 6） | `pcie@1c00000` (`0000:01:00.0`, `wlan_en=gpio16`)，后续推进 PCIe RC + MHI + `ath12k` |
| iOS 26 `arm64e` 桌面用户态 | 准备就绪（Phase 8） | 8 核 `arm64e` PAC（H-142, H-145）+ Adreno 830 `HakiosGPU` / OLED 渲染 / GMU DCVS / HWSCHED CB3 双环抢占（H-143..H-146）+ 触控/背光/按键/RTC/蓝牙均已全部验收闭环，可直接配合自备 iOS 26 IPSW + Mesa Turnip/`metal2vulkan` 冲刺 SpringBoard |

---

## 4. 下一步操作清单（立即可执行）

1. **Phase 8（最终冲刺）：iOS 26 `arm64e` SpringBoard 桌面**：
   - 接入自备 iOS 26 IPSW `rootfs` + Mesa Turnip (`turnip/gen8`) + `metal2vulkan`，基于已验收的 8 核 `arm64e` PAC + Adreno 830 HWSCHED (`RB0+RB1`, CB3, GMU DCVS) + 1440×3200 OLED + S3910P 触控 + WCN7861 蓝牙 6.0，在小米 15 Pro 真机点亮 iOS 26 桌面。
2. **可选外设补完（按需并行）**：
   - Wi-Fi (`FastConnect 7900 / WCN7861` PCIe `0x110e`) PCIe RC + MHI + `ath12k`；双 `CS35L43-A1` ADSP/LPAIF 出声。

