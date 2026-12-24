# HAOTIAN_FULL_PORT_AUDIT — Xiaomi 15 Pro / HakiOS 全量移植基线审计（2026-12-16）

> 证据编号：**A-00（基线审计）**。本报告的所有"状态"严格区分**代码存在 / 已编译 / 真机验证 / 验收**四层；没有新真机测试的结论一律不升级状态。
> 基线检出于本机工作区 `repo/`，来源 `https://github.com/soundmidsummer-cloud/haotian-hakios`，目标分支 `haotian/phase1-shell-bringup`。

## 0. 检出基线（可复核）

| 项 | 值 |
|---|---|
| 分支 | `haotian/phase1-shell-bringup`（未切 `main`） |
| HEAD | `2990efb868a2c19926e70d3f03de3bc084760210`（`Add files via upload`，2026-12-16 09:39 CST，仅改 `scripts/pack-darwin26-boot.sh` 2 行） |
| 工作区 | 检出时干净；`.gitmodules` 不存在，**无 submodule**（`git submodule status` 空） |
| 最近 50 提交 | 2026-12-10..2026-12-16，主线为"Add files via upload"直推；见 §8 |
| `upstream.lock` | `sha256: 2f34c0c372c20624e1eec9a2e316311690fcbe9c27236c88223466b8792aed1b`；锁定 kernel `f6255b62…`、bootloader `4a434f8…`、参考 `f1ae906…` / `aca2995…` |
| 当前差分（`scripts/sync-upstream.sh --check`） | **kernel `MOVED`**：`common` 已到 `e0a081ab`（3 个提交：BoardGPU spare buffers/hang blame/4 GiB 上限、ArcturusEngineCA CAMetalLayer drawable 解卡、mescal）；k90 参考 `MOVED`；bootloader/dada 未动 |
| 补丁栈 | **75** 个 `kernel-*.patch` + 7 个 `opencore-*.patch` = 82（A-00 基线 72+7；Round-2 新增 `kernel-0074`/`0075`；A-12 新增 `kernel-0076`）；`scripts/apply-patches.sh --check` 全部顺序干净应用（对锁定 SHA）。`kernel-0005` 已并入上游（`ALLOWED_GAPS`） |
| 系列缺陷（本次修复） | `patches/kernel-0071-*` 出现**两个同号**文件（`0071-apfs-synth…` 与 `0071-boardgpu…`）；已将后者改名为 `kernel-0072-boardgpu-answer-the-ntnl-tunnel-probe-quietly.patch`，顺序不变，`--check` 仍全绿 |
| 文档漂移 | `README.md`/`PORT_STATUS.md` 仍写"55 内核补丁"，实际 72；`PORT_STATUS.md` 最后更新 2026-12-13，未收录 H-146 之后的 Phase 8 变更（如 `kernel-0057..0073`、`gpu2/`、`metal=2`） |
| 最新成功编译 | GitHub Actions `kernel` run **`49694649749`**（`macos-15`，`2026-12-16T01:39:29Z–01:47:30Z`），commit **`6ee9ace`**，全部 14 步 success，产物 artifact `haotian-kernel-6ee9ace…` |
| 最新上机 boot.img | **仓库与 CI 均未固化其 SHA256**；`scripts/fetch-ci-and-pack.sh` / `pack-darwin26-boot.sh` 在笔记本侧本地打包，产物不入库。可追溯到源码 `6ee9ace` + pack 脚本本地改动（无记录）；本机 workspace 无 `boot.img` |
| 最新上机诊断视频 | `IMG_3299.MOV`（`627,570,636 B`，`sha256: 4376fd59…`），录制时刻 `2026-12-16 01:48:13Z` 起，对应 `6ee9ace` 构建，boot-args 含 `metal=1 cs35l43=5 fb_console_keep=1`（详见 `docs/DIAGNOSTIC_VIDEO_ANALYSIS.md`，证据 A-01） |
| CI 日志下载 | 匿名访问日志 API 返回 `403 Must have admin rights to Repository`；artifact 下载需登录，本会话未取得二进制产物，符号门禁待下一次 CI 运行验证 |
| 本机真机 | 开始时 `adb devices` 可见一台 `haotian / 2410DPN6CC / SM8750 / Android 17`（`c6968f99`），随后断开（`adb devices` 空，`fastboot devices` 空）；**本会话未做任何真机刷写/测试** |

## 1. 项目总体架构

```
┌──────────────────────────── 手机硬件 (Xiaomi 15 Pro / haotian / SM8750 / Adreno 830) ───────────────────────────┐
│  UFS 4.0 512GB (sda35 = iOS 26.6.2 23G90 系统/数据) · DSI 1440x3200 OLED · Synaptics S3910P 触控 · 2x CS35L43 功放   │
│  CS40L26A 线性马达 · WCN7861 (BT 6.0 / Wi-Fi 7 PCIe 0x110e) · PMK8550/PM8550/PMIH010x PMIC · TSENS x4 · 2x Oryon-L  │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
        ▲ fastboot boot boot.img（纯 RAM，零闪存写入）
┌───────┴─────────────────────────────── boot.img (XNUP v4 payload, 0xB9000000..0xBD000000 64 MiB 窗口) ──────────┐
│ OpenDuet.bin (opencore 补丁 0001..0007; OcRamDiskLib 修正 0100755, OcProfileLib 修正机型)                       │
│   └─ loader.efi (arch/arm64/boot, 锁定 kernel@f6255b62; PAYLOAD_BASE=0xB9000000, Aff2=1 8 核枚举, arm64e PAC 交接) │
│        └─ XNU 12377 (arm64e, HAS_STD_PAC; 75 个 kernel 补丁)                                                    │
│             ├─ drivers/board/*.c  (同步轮询/线程化的板级驱动: spmi, buttons, rtc, scmi_perf, thermal, backlight,   │
│             │                     synaptics, ufs, ufshc, dpu_sm8750, adreno_gen8, cs35l43(+CS40L26), bt_uart)     │
│             ├─ drivers/iokit/*.cpp (IOKit 服务: HakiosGPU/AnnibaleGPU, BoardHaptics, BoardBattery,               │
│             │                     BoardBluetooth, BoardWLAN, BoardMedia, MiniIOMobileFramebuffer, HakiosAudio…)   │
│             ├─ init/init.c + lib/libmini (极简 init: 建 /dev、挂 APFS 合成卷、exec /sbin/launchd)               │
│             └─ userland/userland/src + components/* (注入 dylib: libhakios*.dylib; HAL 插件 HakiosAudio.driver)   │
│        └─ root.img / darwin26-root.apfs (APFS; /sbin/launchd=launchd.ios, /hakios/lib/*.dylib, /System 等)       │
│   └─ 数据卷 var_apfs / var.skel (86 个标准目录 + 必需 plist; /private/var 挂到 sda35 可写卷)                       │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
        ▲ launchd → mkxpc(PID1 rc) → launchd.ios → SpringBoard / backboardd / mediaserverd / bluetoothd …
```

- 设备包：`board.dts` + `soc.dtsi`（`boards.py check` 通过；H-86/H-112 对实时 FDT 33 项一致 0 差异）。
- 内核源码**不在本仓**：由 `upstream.lock` 锁定 `oosexgang/hakios-xnu-kernel@f6255b62`，本仓只放补丁/脚本/工具/证据。
- 参考仓：`superboyyy/hakios-arm64e-dada`（同 SM8750 的 Xiaomi 15，寄存器常量与 GPU 顺序参考）、`iola1999/hackios-xnu-kernel@k90-port`（后期子系统提交范式）。**禁止直接复制他机 GPIO/PMIC/DT 值**（DRIVER_AUDIT 准则）。

## 2. 启动链及其依赖（逐段状态）

| 段 | 产物/代码 | 状态 | 证据 |
|---|---|---|---|
| RAM 启动 | `fastboot boot boot.img`；`scripts/boot-now.sh`（倒计时） | 已通过设备测试 | H-93 起；`DECISIONS.md` D-01（零闪存写入红线） |
| ABL → OpenDuet | `opencore-0001..0007`；四色条纹、`PLATFORM HAOTIAN`、`GOP 1440x3200@0xFC800000`、`PAYLOAD_BASE=0xB9000000` | 已通过设备测试 | H-35, H-47, H-79, H-81 |
| loader.efi | `Aff2=1` 8 核 MPIDR、`XNU_ARCH=arm64e` PAC 密钥交接、`identity`/`product` 节点、`acoustic-id=8023`、`haptics` 节点 | 已通过设备测试（`kernel-0070` acoustic-id 属新增，仅代码审阅+视频 boot-args 间接可见；`product/audio` 行未在视频抓到） | H-81, H-142；`run.c:206-207,242-248,641-646`；A-01 |
| XNU 早期 | VM/调度/PAC/GICv3/`cpus=8` | 已通过设备测试 | H-93, H-94, H-142 |
| XNU → PID1 | `OpenLaunchd` / `mkxpc` → `launchd.ios`（`init.c`, `tools/mkxpc.c`） | 已通过设备测试（QEMU + 真机日志） | H-90, H-93；A-01（`process 1, started as /sbin/launchd`） |
| Darwin 26 用户态 | `darwin26-arm64e/` 注入库与 `HakiosAudio.driver`；`sda35` 系统卷 | 部分：QEMU 冒烟通过；真机 SpringBoard/backboardd 存活、swap 持续到达 `show()`（180 s `swap 4001 (#4000)`、195 s `swap 4901 (#4900)`），但 `fb_console_keep=1` 使 `show()` 跳过绘制/翻转、屏上只有内核控制台；SpringBoard 被采样（判定不响应） | A-01；`PORT_STATUS.md` §3；`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` |

## 3. 设备硬件结构（摘要，详见 `HARDWARE_MATRIX.md`）

- SoC：SM8750（`sun`），2×Oryon-L (`0x10000/0x10100`, Aff2=1) + 6×Oryon-M (`0x0..0x500`)；GICv3 `0x16000000`；Arch Timer `0x16800000`。
- 内存：DRAM 16 GiB `0x80000000` 起；`splash_region 0xFC800000`（GOP FB）；`trust_ui_vm_region 0xF3800000` 禁用；payload 窗 `0xB9000000..0xBD000000`；UFS DMA 活动窗 `0xBD000000`。
- 显示：DSI0 `0x0AE94000`（v2.9，ctrl `0x1f5`）、DPU `0x0AE00000`、背光 DCS `0x51` 15..0x3fff；面板 `qcom,mdss_dsi_o2_42_02_0a_dsc_cmd`（AV154BK03TBJ9）。
- 触控：Synaptics S3910P `@ qup1_se0 0xA80000`，SPI gpio32..35（EGPIO_APPS BIT12），rst 161 / irq 162 / avdd 114 / iovdd ldob12。
- 存储：UFS 4.0 `ufshc@1D84000`，三星 `KLUFG4NHHB-F0G1` 490 GiB，LUN0 GPT 64 分区；只读 `/dev/ufs_darwin`。
- GPU：Adreno 830 Gen8 `0x44050001`，`gpu 0x3D00000 / gmu 0x3D37000 / gpucc 0x3D90000 / smmu 0x3DA0000`，GMU HFI 2.7.1，PAS 13 `gen80000_zap.mbn`，CB0/CB2/CB3。
- 音频/触觉：`i2c@980000`（gpio64/65）`@0x40/@0x42` 双 CS35L43-A1（`DEVID 0x35a42`）、`@0x43` CS40L26A-A1（`DEVID 0x40a260`，rst=PM8550 GPIO1 SPMI `0x188` ch608，irq=gpio197，f0 130 Hz）。
- 无线：WCN7861 / Peach v2 / FastConnect 7900：BT `QUP2 SE6 uart@898000` 8 Mbps、sleep_clk PMK8550 GPIO3 `0x0ba`、AOSS QMP `0x0c300000`、8 路 RPMh HPM；Wi-Fi `pcie@1c00000`（`0000:01:00.0`, ID `0x110e`, `wlan_en=gpio16`）。
- 电源/温控：PMK8550/PM8550/PMIH010x；SPMI v7 `0x70020000` 896 通道；SCMI `cpucp-v2` 4.0 双域；TSENS ×4。

## 4. 驱动当前位置与依赖

| 驱动/服务 | 代码位置（打补丁后 `upstream/kernel/…`） | 启用 boot-arg | 依赖 | 当前状态 |
|---|---|---|---|---|
| SPMI v7 arbiter/读写 | `drivers/board/spmi.h`（内联于各驱动） | `buttons=1`/`cs35l43=5` | 无 | 已验证（H-95..H-97 读；H-134 写） |
| 按键 | `drivers/board/buttons.c` | `buttons=1` | SPMI | 验证（H-97） |
| RTC | `drivers/board/rtc.c` | 默认（`rtc=0` 关） | SPMI | 验证（H-118） |
| SCMI 调频 | `drivers/board/scmi_perf.c` | `scmi_perf=2 scmi_perf_doorbell=2` | cpucp mailbox | 验证（H-101/H-104） |
| 温控 TSENS | `drivers/board/thermal.c` | `thermal=2` | scmi_perf | 验证（H-117） |
| MIPI DCS 背光 | `drivers/board/backlight.c` | `backlight=2` | dispcc/gcc/DSI | 验证（H-114） |
| 触控 | `drivers/board/synaptics.c` | `touchscreen=1` | qup1_se0、TLMM | 验证（H-115..H-117） |
| UFS / 块设备 | `drivers/board/ufs.c`, `ufshc.c` | `ufs_probe=4 root_apfs=ufs_darwin` | UFSHC/PHY/apps-smmu | 只读唤醒+GPT 验证（H-129..H-132）；块设备 0042/0044 真机待复验 |
| 显示/帧缓冲 | `drivers/iokit/MiniIOMobileFramebuffer.cpp`, `dpu_sm8750.c` | 默认 + `metal=1|2`, `dpu_flip=1` | DPU/DSI | 基础显示验收（H-93）；Phase 8 flip/scale 真机待复验 |
| GPU | `drivers/board/adreno_gen8.c`, `adreno.c`, `drivers/iokit/BoardGPU.cpp` | `adreno8=14 adreno8_preempt=1` | GPUCC/SMMU/GMU/zap 固件 | 内核 12 步 + `HakiosGPU` + 渲染/DCVS/HWSCHED 验收（H-119..H-128, H-143..H-146）；`metal=2/AnnibaleGPU` 待真机验收 |
| 触觉马达 `cs35l43` 文件内含 CS40L26A | `drivers/board/cs35l43.c` | `cs35l43=5`（pack 脚本默认开启，`--no-haptics` 可关） | SPMI 写通道、PM8550 GPIO1、I2C@0x43 | 硬件 130 Hz/200 ms 验收（H-134..H-137）；**Darwin 全链路未验收**（A-01：无用户态打开/写入日志） |
| AHSFirmwareReadyNotifier | `drivers/iokit/BoardHaptics.cpp` | 随 `iokitcpp` 编译，由 cs35l43=5 触发 | IOKit | 视频证明已注册（A-01）；iOS 侧是否匹配/启动 haptic server 未证 |
| 音频 HAL 插件 | `components/audio/audio_plugin.c` + `.plist` → `/hakios/lib/HakiosAudio.driver` | CI 构建、pack 安装、init bind 到 `/System/Library/Audio/Plug-Ins/HAL` | 系统卷 `/hal`、`AID8023` | 已加载但无 I/O 实证；属性 `srnd` 等缺失（A-01） |
| 双 CS35L43 功放出声 | `cs35l43.c` stage1 只读探测；ADSP/LPAIF 未接 | — | ADSP/audio 路由、`cs35l43-dsp1-spk-prot.wmfw` | 仅双功放识别验收（H-133）；**外放未实现/未验收** |
| 自动亮度 ALS | **无 haotian 专用实现**；`backlight.c` 支持亮度写；上游 `ssc.c`（传感器 hub）为通用代码未对本机配置 | — | 需先定位 ALS 器件（本机 FDT/Android sensor 列表） | 未实现（手动背光 ≠ 自动亮度） |
| 电池/充电 | `drivers/board/battery.c`（UEFI 缓存模型，feature `battery-uefi`）+ `adsp.c`(battmgr) + `drivers/iokit/BoardBattery.cpp` 为上游通用实现，**haotian 未启用/未验证**；haotian 无 `adsp=1`/`battmgr`/`battery` boot-arg 记录 | 未启用 | 需本机 charger/fuel gauge 证据（PMIC/ADSP GLINK） | 未实现/未验证 |
| 蓝牙 | `drivers/board/bt_uart.c`, `bt_host.c`, `drivers/iokit/BoardBluetooth.cpp` | `bt=2 bt_peri=1`（pack 默认未带） | QUP2/PM8550VE_F/AOSS QMP/固件 | 验收（H-138..H-141）**但最新录屏 boot-args 未传 `bt=`，未回归** |
| Wi-Fi | `drivers/board/wifi.c`（上游通用 WCN6750 路径），**无 haotian WCN7861 PCIe/MHI 实现**；`drivers/iokit/BoardWLAN.cpp` 通用 | 无 | PCIe RC/MHI/ath12k/固件 | 未实现 |
| 蜂窝/基带 | `drivers/board/mpss.c`（7203 行，上游通用）+ `qmi.c`/`qrtr_frame.h` 等，haotian 未适配/未启用 | `modem=`（无本机记录） | MPSS/QRTR/QMI、SIM | 未实现（无本机证据） |

依赖拓扑（箭头=必须先有）：
`SPMI(v7) → buttons/rtc/cs40l26复位/cs35l43复位`；`SCMI → thermal/GPU DCVS 温控`；`TLMM → i2c_gpio/synaptics/bt gpio`；`UFS 块设备 → root_apfs/数据卷 → launchd → 所有用户态`；`GPU (HakiosGPU/AnnibaleGPU) → MiniIOMobileFramebuffer/IOKit 合成 → SpringBoard/backboardd`；`cs35l43=5 → /dev/hakios-haptic + AHSFirmwareReadyNotifier → (audiomxd haptic server) → audio_plugin Actuator → 波形 → 马达`；`AID8023 调音文件 + HakiosAudio HAL → VirtualAudio 路由 Speaker/Actuator`。

## 5. 用户态 ↔ 内核态交互

| 通道 | 内核侧 | 用户态侧 | 状态 |
|---|---|---|---|
| `/dev/hakios-haptic` | `cs35l43.c` `cs40_haptic_open/close/write`（0666 字符设备） | `components/audio/audio_plugin.c` `haptic_open()` / `actuator_write()` | 节点存在；**无打开/写入日志**（A-01） |
| `AHSFirmwareReadyNotifier` IOKit 类 | `BoardHaptics.cpp` `HakiosHapticsReady()`（attach 到 platform 并 `registerService`） | 系统 `_AudioToolboxServerInit` 以 `IOServiceMatching("AHSFirmwareReadyNotifier")` 等待 | 已注册（A-01）；是否被匹配待证 |
| `/dev/hakios-audio`、`/dev/hakios-mic` | `cs35l43.c`/`adsp.c`/`mic` 路径 | `audio_plugin.c` `sink`/`codec_read` | 节点存在；无 I/O 日志 |
| `/dev/btwake` + Skywalk `com.apple.uart.sk.bluetooth` | `bt_host.c` + `BoardBluetooth.cpp` | `bluetoothd` | H-141 验收；最新录屏未启用 `bt=` |
| IOKit `HakiosGPU`/`AnnibaleGPU`/`HakiosMetal`/`AnnibaleMetal` | `BoardGPU.cpp` + `MiniIOMobileFramebuffer.cpp` | backboardd/SpringBoard/gpu2-metal(Turnip) | 视频显示两条 Metal 栈同时活动，gpu2-metal 堆 OOM |
| `IOService` `IOPMPowerSource` (HakiosBattery) | `BoardBattery.cpp`（通用） | powerd → 状态栏/设置 | haotian 未接线 |
| 注入 dylib (`inject.conf`) | — | `libhakios26/libhakios/libhakios-*.dylib` 注入 backboardd/SpringBoard/PosterBoard/Preferences/@apps 等 | pack 脚本生成 `inject.conf`；`libhakios-mad` 已停止注入（d5c95ff 注释） |
| `init`/`mkxpc` | `init/init.c`, `lib/libmini`, `tools/mkxpc.c` | launchd 读取 `/System/Library/xpc/launchd.plist` | 已验证（H-90/A-01） |

## 6. 五份核心清单

### A. 已实现功能清单（代码存在且进入构建链）
| 功能 | 代码/补丁 | 备注 |
|---|---|---|
| 平台/启动链（OpenDuet/loader/XNU/init/PID1） | opencore-0001..0007；kernel-0003/0006/0037/0039/0043/0046..0055/0057/0058/0060..0065 | 含 arm64e PAC、Aff2=1 8 核、console 双打印修复、APFS 合成、inject |
| 按键/RTC/SCMI/thermal/backlight | kernel-0007, 0039/0040?, 0067, 0068, 0069 | 见 DRIVER_AUDIT |
| 触控 | kernel-0008 + tlmm.h | 已验证 |
| UFS 只读块设备 | kernel-0017..0027, 0042, 0044, 0059 | 块设备与 HS-G3 待真机复验 |
| GPU/HakiosGPU/AnnibaleGPU/Metal | kernel-0009..0016, 0038, 0040, 0041, 0045, 0064 | `metal=2` 待真机 |
| CS40L26A 内核 haptics 服务 | kernel-0029, 0030, 0068, 0069；`BoardHaptics.cpp` | 内核服务已在视频中激活 |
| 双 CS35L43 只读识别 | kernel-0028, 0068, 0069 | 未出声 |
| WCN7861 蓝牙全栈 | kernel-0031..0036 | 验收过，但非 pack 默认参数 |
| HakiosAudio HAL 插件 | `components/audio/audio_plugin.c`（CI 构建） | 已加载，I/O 未证 |
| 双 Metal 栈 gpu2-metal | `patches/gpu2/0001, 0002` + `scripts/build-gpu2-metal.sh` + `.github/workflows/gpu2-metal-macos.yml` | 视频中 OOM |
| 构建完整性工具 | `scripts/build_manifest.py`, `scripts/build-manifest.sh`, `scripts/verify-build-gates.sh`, CI 接入（本次提交） | 静态门禁本机通过 |
| 诊断文档 | `docs/HAOTIAN_FULL_PORT_AUDIT.md`, `docs/DIAGNOSTIC_VIDEO_ANALYSIS.md`, `docs/HAPTICS_BRINGUP.md`, `docs/BUILD_INTEGRITY.md`, `docs/REGRESSION_MATRIX.md` 等（本次） | — |

### B. 已编译 / 已实现但未真机验证
- `kernel-0042/0044`：`/dev/ufs_darwin` 块设备 + `0xBD000000` DMA（主机单测 52 项 / 当前视频 `ufs_probe=4 root_apfs=ufs_darwin…` 日志在跑，但视频中未看到块设备 I/O 或 SpringBoard 成功挂载结果）。
- `kernel-0045`：`metal=2`/`AnnibaleGPU` 兼容层（视频用 `metal=1`）。
- `kernel-0057..0065`：Phase 8 注入/EDR/console/Apfs 合成/ibook 修补等（视频仅见其日志副作用）。
- `kernel-0066..0069`：DPU flip/scale、SCMI fast channel、GPU 1100 MHz、`cs40l26` haptics 在线服务（视频证实 cs40l26 在线，其余只在开启的 boot-args 下部分输出）。
- `kernel-0070`（`acoustic-id=8023`）、`0071`（APFS synth identity HAL/audio log）、`0072`（BoardGPU NTNL 静音）：仅在 HEAD 仓库代码，**`0071-apfs`/`0072` 未被任何 CI 编译**（`6ee9ace` 之后的 `2990efb` 未触发 kernel；需重跑 kernel）。
- `gpu2/0001..0002`：AnnibaleMetal/Turnip 修改；A-12 增 `0003`（仅诊断：拒绝字段/建堆/兜底计数）。视频报的 heap 拒绝根因是客户端 131,072 B 堆放不下第二块 69,632 B 纹理（查询与分配同为 69,632@4096），dada 前端已有独立纹理兜底，见 `docs/GPU_HEAP_BRINGUP.md`。
- WCN7861 蓝牙全栈：验收记录在 H-141，但最新 `pack-darwin26-boot.sh` 默认 boot-args 无 `bt=2 bt_peri=1`，且视频录制参数未传 → **最新镜像未保留蓝牙自动启用**（回归风险，见 REGRESSION_MATRIX）。

### C. 已通过真机验证（有日志/实拍，按证据编号）
H-93（PID1 shell）、H-94（8 核）、H-97（按键）、H-100/101（SCMI）、H-102..105/117（thermal）、H-110/114（背光）、H-112（FDT 33 项）、H-115..117（触控 559 帧 0 错）、H-118（RTC）、H-119..128（GPU 12 步）、H-129..132（UFS 只读 490 GiB+GPT）、H-133（双 CS35L43 识别）、H-134..137（CS40L26 130 Hz/200 ms 振动）、H-138..141（WCN7861 8 Mbps BT 6.0 + BoardBluetooth）、H-142（arm64e PAC）、H-143（gpu_check 5 项）、H-144（OLED 渲染）、H-145（GMU DCVS）、H-146（HWSCHED RB0/RB1）。

### D. 当前失败 / 回归 / 未实现
| 项 | 状态 | 证据 |
|---|---|---|
| 震动（iOS 桌面触觉事件 → 马达） | **存在阻塞/未验收**：内核服务+通知器已启动；无用户态打开/写入/播放日志；无法确认 audiomxd 是否启动 haptic server、AID8023 是否在场、虚拟音频是否路由 Actuator | A-01（视频 7 s / 46 s） |
| gpu2-metal 堆拒绝（122×122 纹理 69,632 B 申请于客户端 131,072 B 堆） | **已定位/机制更正；是否影响桌面待真机**（非硬编码 128 KiB、非内核 BoardGPU 限制；查询==分配 69,632@4096；拒绝后 dada 前端兜底为独立纹理；0003 增诊断） | A-01（90 s）；`docs/GPU_HEAP_BRINGUP.md` |
| SpringBoard 无响应/被采样；PosterBoard identity 失败 | 存在阻塞 | A-01（45–199 s） |
| mobileactivationd signal 5 崩溃 | 旧打包问题（`d5c95ff` 已停注 `libhakios-mad`）；视频所用包仍出现 | A-01（45–55 s）；`d5c95ff` 提交注释 |
| 双扬声器外放 | 未实现/未验收 | 无 I/O 日志；A-01 仅 `srnd` 等属性缺失 |
| 自动亮度（ALS） | 未启用/未验证（上游链路已有，缺 ADSP/SSC 板级启用与证据） | 上游 `backlight.c` auto/lux + `ssc.c` QMI `ambient_light` + `inject.c` HID ALS + `libhakios-brightness`；haotian 无板级启用/证据（`docs/ALS_BRINGUP.md`） |
| 电池状态显示 | 未接线（上游通用 `BoardBattery`/`battery.c`，haotian 无 boot-arg/证据） | A-01 无相关日志 |
| 充电功能 | 未实现（未确认真实 charger IC/PMIC 控制路径） | 同上 |
| Wi-Fi | 未实现（仅上游 WCN6750 通用 `wifi.c`，无 WCN7861 PCIe/MHI） | `DRIVER_AUDIT.md` 第 43 行 |
| 蓝牙回归 | 最新 pack 默认未传 `bt=2 bt_peri=1`，视频未验证 | pack 脚本默认 CMDLINE；A-01 |
| 基带/SIM/蜂窝 | 未实现/未适配 | `mpss.c` 为通用代码；无 haotian 证据 |
| 构建可追溯性 | boot.img 哈希未记录；HEAD 未编译；文档补丁数量漂移；`kernel-0071` 重号（本次修复） | 本报告 §0 |

### E. 编译链 / 补丁链 / 依赖链 / 打包链
| 链 | 现状 | 缺口 |
|---|---|---|
| 补丁链 | `apply-patches.sh` 顺序应用 75+7；`--check` 全绿；CI 内执行 | 历史上重号/漏编无自动拦截；本次加静态门禁（编号连续、构建清单、CI 触发、boot-arg） |
| 编译链 | `macos-15` + Xcode iPhoneOS SDK + brew llvm/lld/autotools/python/qemu；`kernel/build.sh`；`arch/arm64/boot/build.sh`；QEMU `cortex-a710` 2 核 arm64e 冒烟 | HEAD 改动若只动 `scripts/*` 不会触发 kernel 构建（本次已在 paths 补齐）；构建后原先只验证 `arm64e`/`__pac_keys`，未验证关键驱动符号是否真进内核 → 本次加 `--built` 符号/产物门禁 |
| 打包链 | `pack-darwin26-boot.sh`（XNUP、var.skel、manifest LF 0100755、64 MiB 红线、H-84/H-85 校验、`--metal 0/1/2`、`--no-haptics`、`--no-bb-inject`、`--console-log`）；`fetch-ci-and-pack.sh`（拉 artifact + 校验 SHA256SUMS） | boot.img 哈希未回写任何台账；`pack` 默认 `bt=` 未启用蓝牙；ALS/电池/Wi-Fi 未纳入 |
| 上机链 | `fastboot boot`（RAM），`boot-now.sh` 倒计时 | 需人工记录镜像 SHA256/commit；本次因设备断开未能执行 |

## 7. 已修复问题及对应提交（历史，来自仓库与台账）
| 问题 | 修复 | 证据 |
|---|---|---|
| Windows `lld-link /Brepro` 参数改写、NTFS `0755` 丢失致 PID1 errno 13 | `scripts/build-loader.sh`；`opencore-0005` LF manifest | H-21, H-90 |
| opencore 读小米占位 `ro.product.vendor.device=mivendor` | `opencore-0001` | H-23 |
| 默认 payload `0xF0000000` 落入 `trust_ui_vm_region` | 迁 `0xB9000000`（`Devices.json`/`config.plist`/loader flags） | H-24 |
| `Aff2=1` Prime 核漏枚举 / E-P 反标 | `kernel-0003` | H-80 |
| `cpus=1` 小核引导 `recount_track_cpu_kind` 越界 + Panic 双字重影 | 上游 `0bec4f51`（原 0005 并入）；`kernel-0006` | H-91 |
| `tlmm.h` EGPIO 位错（BIT11→BIT12）致 `gpio32..35` 无响应；SPI 大帧/HBP-LBP 问题 | `kernel-0008` + `tlmm.h` 修复 | H-115..H-117 |
| `dispcc` `ml_io_map` 越界 `0x4000` 与 CFG_GDSCR 断电保护 | `kernel-0007` | H-113/H-114 |
| UFS ABL `UFS-PowerDown` 后无法访问；DMA>4 GiB 失败 | `kernel-0017..0027`；Phase 8 `0042/0044` 迁 `0xBD000000` | H-129..H-132 |
| GMU/PAS/ZAP/非安全 PM4 问题 | `kernel-0009..0016` | H-119..H-128 |
| SPMI v7 写通道 | `kernel-0029` | H-134 |
| CS40L26A 破音/啪声（BST_IPK 限流） | `kernel-0030`（`BUZZ_LEVEL=0x48` + `PAUSE+ALLOW_HIBERNATION`） | H-136/H-137 |
| BT GENI packing / 8 Mbps 时钟 / 切换 | `kernel-0031..0036` | H-139..H-141 |
| arm64e 次核 PAC 交接、`commpage` ISAR2 上报 | `kernel-0037`, `0039` | H-142/H-145 |
| `BoardGPU` IOKit 服务、OLED 渲染、DCVS、HWSCHED 抢占 | `kernel-0038`, `0040`, `0041` | H-143..H-146 |
| APFS 截断、悬垂指针、`mkxpc` 边界、`adreno_gen8`/`ufs`/`bt_uart`/`synaptics`/`cs35l43` 缺陷 | `kernel-0056` | H-128 之后审计记录 |
| `libhakios-mad` 注入致 mobileactivationd SIGTRAP | `d5c95ff`（停止注入） | 提交注释；A-01 视频仍见该崩溃 → 说明录制包非该提交后的打包 |
| 补丁 `0071` 重号 / CI 触发缺 `scripts/*`/`tools/*` / 无构建清单与符号门禁 | **本次提交**（`0072` 重命名、`scripts/build_manifest.py`、`scripts/verify-build-gates.sh`、workflows） | 本报告 §0、BUILD_INTEGRITY |

## 8. 历史失败问题（保留记录）
- 数据卷写满 → `tzinit` SIGTRAP → `proc_handle_critical_exit` panic（H-83；`docs/FINDINGS-2026-11-28.md`）。
- 缺 `gen80000_zap.mbn` → `AnnibaleGPU` 不注册（H-84）；缺 `libannibaleair.dylib` → SpringBoard 首绘退出（H-85）。
- 无串口 Panic 双打印（H-91）；旧血缘只读 APFS（`docs/PORT_PLAN.md` B5）。
- 上游 `common` 不保证兼容本仓补丁：`upstream.lock` 的 `pins` 定时任务最近一次失败（run `49669118112`，2026-12-15T23:00Z）因 `kernel` 与 `k90` 上游移动 — 属设计内的"需人工复核"信号，不是构建坏。

## 9. 编译/打包/上机链缺口（本次已修 / 待办）
1. **已修**：`kernel-macos.yml` paths 现在覆盖 `scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`scripts/build-manifest.sh`、`scripts/build_manifest.py`、`scripts/verify-build-gates.sh`、`tools/*.c|h|**`、`patches/gpu2/*.patch`。
2. **已加**：`verify-build-gates.sh --static`（check.yml 与 kernel 均跑）与 `--built`（构建后：产物 magic、关键驱动字符串、manifest/SHA256 一致性）；CI 产出并上传 `out-artifacts/build-manifest.json`（含 commit/补丁 SHA256/工具链/产物 SHA256）。
3. **待办**：把最新 `boot.img` 的 SHA256 与对应 commit 写入 `EVIDENCE_LEDGER.md`（`boot-now.sh`/打包脚本应把 `build-manifest.json` 摘要打印并落盘）；HEAD 触发 kernel 构建以编入 `kernel-0071/0072`。

## 10. 下一阶段任务顺序（依赖优先）
- **Phase A（立即）**：① 重跑 `kernel` 工作流编 HEAD（含 0070/0071/0072）并过 `--built` 门禁；② gpu2-metal 堆拒绝：已更正根因并加 0003 诊断，待真机确认兜底结果与是否影响桌面；③ 桌面界面可见且 SpringBoard 不卡（用默认 `fb_console_keep=0` 重打包；无运行时切换；见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`）；④ 震动链路定位（见 `docs/HAPTICS_BRINGUP.md`：确认 `AID8023`、`audiomxd`/`AVHapticServer` 是否打开 `/dev/hakios-haptic`，补用户态触发日志与按键振动测试）。
- **Phase B（并行）**：自动亮度（先只读定位 ALS：ADB/FDT/dumpsys sensorservice/sysfs）；电池状态（只读确认电量计/charger 器件与接口）；充电（确认 charger IC/PMIC 寄存器与安全边界后再写）；双 CS35L43 出声（ADSP/ADMF/AudioReach 或 LPAIF 路径 + `cs35l43-dsp1-spk-prot.wmfw`）。
- **Phase C**：Wi-Fi PCIe RC/MHI/ath12k/固件（按 `wifi_step` 分阶段）；蓝牙把 `bt=2 bt_peri=1` 恢复到默认/回归并重验冷启动；重连稳定性。
- **Phase D**：基带只读起步（MPSS/QRTR/QMI 证据、SIM 状态），严禁 NV/IMEI/校准写入。
- **Phase E**：长稳、冷启、休眠唤醒、温控、全量回归与 CI 自动回归。

## 11. 本会话边界（如实记录）
- 本机为 Windows + Git-Bash，**无 clang/Xcode/iPhoneOS SDK/QEMU**，无法在本机重编 XNU 或运行 macOS host 单测；`--built` 门禁仅用合成产物树做过逻辑自测，真实产物门禁需下一次 macOS CI。
- 连接的真机在开始可见（Android 17，`haotian/2410DPN6CC/SM8750`），随后从 adb 消失；**未执行 `fastboot boot`、未刷写任何分区、未改设备数据**。所有"真机现状"判断均来自仓库记录与视频，不冒充新测试。
- GitHub Actions 日志/产物匿名 API 返回 403，未能下载 `6ee9ace` 产物做离线反汇编核对；视频取证基于完整 199.8 s 视频抽帧与频谱分析。
