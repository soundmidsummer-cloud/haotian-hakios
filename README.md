# haotian-hakios — HakiOS 移植：Xiaomi 15 Pro

小米 15 Pro（`haotian` / `2410DPN6CC`）的 HakiOS 设备移植仓。本仓是**设备包 + 证据 + 工具**，
内核、loader 与驱动不在这里——它们在 [hakios-xnu-kernel](https://github.com/oosexgang/hakios-xnu-kernel)，
按 `upstream.lock` 锁定到具体提交。

仓库：<https://github.com/soundmidsummer-cloud/haotian-hakios>

SoC：Qualcomm SM8750（Snapdragon 8 Elite）｜GPU：Adreno 830｜16 GB / 512 GB｜Bootloader 已解锁｜KSU root

CI：`check`（设备包校验，每次推送）｜`kernel`（macOS 上编内核 + loader，手动或改动板级文件时触发）

---

## 现在到哪一步了

**Phase 1（PID 1 `OpenLaunchd` `#` Shell，H-93）、Phase 2（8 核 SMP、SPMI v7 按键、PMK8550 硬件 RTC、`cpucp-v2` SCMI 调频、TSENS 6 级温控降档、MIPI DCS 硬件背光，H-94..H-118）、Phase 3（Synaptics S3910P 多指触控，559 帧 0 错，H-115..H-117）、Phase 4（SM8750 UFS 4.0 `SAMSUNG KLUFG4NHHB-F0G1` 512GB 唤醒与 LUN 0 64 分区只读 GPT 识别，零闪存写入，H-129..H-132）与 Phase 5 Adreno 830 (Gen8) GPU 内核全 12 步闭环（CX GDSC → SMMU CB2/CB0 → GMU CM3 → HFI v2.7.1 → `OOB_GPU` GX 唤醒 → SQE/AQE `CP_INIT` → TrustZone PAS 13 本机 `gen80000_zap.mbn` 认证 → 退出安全态与非安全态 PM4 写入，H-119..H-128）已全部在 Xiaomi 15 Pro 真机完成验收！**

**最新（2026-12-20，A-21..A-26 / H-153..H-157）**：启动链已整合为 `OpenDuet UEFI → XNULoader/ADB loader → XNU 12377 arm64e → Darwin`。提供的 OpenDuet（`uefi/repo` = xnu-uefi v0.8.0 + `uefi/patches/0001`+`0002`）**带载荷启动时不再初始化 UFS**，把 ABL 留下的 UFS-PowerDown 交接态交给内核 `ufs_sm8750`；Phase 8 载荷（`darwin26-root.apfs` + `kernel` + `usb-driver` + `identity` IDNT）经 `boot-p8-adb.img` + `adb push` + `adb shell start` 在真机 RAM 启动：sda35 APFS「Root」只读挂载 → real iOS `launchd` → `backboardd`/`PosterBoard`/`SpringBoard` 运行（`metal=0` 软件渲染，`fps` 30–60，触控上报正常），UEFI 层 ADB `UEFI000001` 全程在线（内核 7 核）。**真机仅 RAM，未写任何分区**；详见 [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md) H-157 / A-26 与 [`docs/BOOT_CHAIN_INTERFACE.md`](docs/BOOT_CHAIN_INTERFACE.md) §7–§9。

| 已做到 | 怎么证明 |
|---|---|
| 真机硬件矩阵与实时 FDT 1:1 复核 | [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md)、[`docs/HARDWARE_PROFILE.md`](docs/HARDWARE_PROFILE.md)（H-01..H-17, H-88, H-112） |
| 驱动兼容性审计与硬件安全前置条件 | [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md)（逐项对比 SM8750 板级差异、TZ 禁区 GPIO 与 `dispcc` 映射边界） |
| 设备包 `board.dts` + `soc.dtsi`（含 `tlmm=0x0f100000` 与 SM8750 `qup1_se0` 时钟修正） | `tools/boards.py check` → `2 boards, 2 SoCs: ok`；与真机实时 `/sys/firmware/fdt` 逐值对照 **33 项一致，0 差异**（H-86, H-112） |
| 顺序补丁栈（80 内核 + 8 引导）自动校验与主机单测 | [`scripts/apply-patches.sh`](scripts/apply-patches.sh) `--check` 全绿（基线 `hakios-xnu-kernel@f6255b62`，`kernel-0001..0004, 0006..0081`，`0005` 已并入上游）；`workbench` 全部相关单测通过含 `ufs_driver_test` 52 项 + `init_test` 1910 项 + `mkxpc HOST_TEST`（H-113, H-128, H-132, H-134, H-137, H-139..H-146）；**2026-12-16 审计见 [`docs/HAOTIAN_FULL_PORT_AUDIT.md`](docs/HAOTIAN_FULL_PORT_AUDIT.md)** |
| 构建完整性门禁与 manifest（2026-12-16 新增） | [`scripts/verify-build-gates.sh`](scripts/verify-build-gates.sh)（`--static` 每次 push；`--built` 构建后校验产物/符号/SHA256）、[`scripts/build_manifest.py`](scripts/build_manifest.py) + `build-manifest.json`（CI 产出 `out-artifacts/build-manifest.json`）、[`docs/BUILD_INTEGRITY.md`](docs/BUILD_INTEGRITY.md) |
| 诊断/专项文档（2026-12-16） | [`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md`](docs/DIAGNOSTIC_VIDEO_ANALYSIS.md)（最新上机视频）、[`docs/HAPTICS_BRINGUP.md`](docs/HAPTICS_BRINGUP.md)、[`docs/AUDIO_BRINGUP.md`](docs/AUDIO_BRINGUP.md)、[`docs/ALS_BRINGUP.md`](docs/ALS_BRINGUP.md)、[`docs/BATTERY_CHARGING_BRINGUP.md`](docs/BATTERY_CHARGING_BRINGUP.md)、[`docs/WIFI_BRINGUP.md`](docs/WIFI_BRINGUP.md)、[`docs/MODEM_BRINGUP.md`](docs/MODEM_BRINGUP.md)、[`docs/REGRESSION_MATRIX.md`](docs/REGRESSION_MATRIX.md)、[`docs/FINAL_HAOTIAN_PORT_REPORT.md`](docs/FINAL_HAOTIAN_PORT_REPORT.md) |
| `macos-15` CI 一键产出全套启动组件 + QEMU `cortex-a710` 双核 `arm64e` 门禁 | [`.github/workflows/kernel-macos.yml`](.github/workflows/kernel-macos.yml)（默认 `XNU_ARCH=arm64e`，产出 `kernel` + `loader.efi` + `OpenDuet.bin` + `launchd` + `pac_check`/`gpu_check`/`gpu_render` + `0755 root.img` + 完整 `darwin26-arm64e/` 用户态） |
| **Phase 1 真机闭环**：`OpenDuet` → `loader.efi` → XNU (`console_scale=2`) → PID 1 `OpenLaunchd` `#` Shell | 真机实拍 `OC: OpenCore HakiOS 0.7.5`、`hw.board.name: haotian`、`hw.ncpu: 1`、PID 1 `launchd`（H-93） |
| **Phase 2 真机验收**：8 核 SMP + 按键 + PMK8550 RTC + SCMI 调频（启动 35 s → 5.44 s）+ TSENS 6 级降档 + DCS 背光 | 真机实拍 `hw.ncpu: 8`（H-94）、SPMI v7 896ch 三键 1256 读 0 错（H-97）、PMK8550 RTC（H-118）、SCMI 4.0 L17/L15（H-101）、TSENS 6 级降档 `89.9→65.7 °C`（H-117）、DSI v2.9 背光变亮（H-110, H-114） |
| **Phase 3 触控真机验收**：`Synaptics S3910VA0A0-15.20` (`synaptics,tcm-spi`) | `patches/kernel-0008` 真机实拍 `build 4432581`、`1439×3199`、3 指并发 559 帧 `0x11` 报告 0 错、`54.9 °C`；`"touch-synaptics"` 已写入 `board.dts` `features`（H-115..H-117） |
| **Phase 4 存储真机验收**：SM8750 UFS 4.0 三星 `KLUFG4NHHB-F0G1` (`512GB / 490 GiB`) 只读枚举与 GPT 分区识别 | `patches/kernel-0017..0027` 真机实拍从 ABL `UFS-PowerDown` 唤醒（RPMh 8 轨 + Pin 215 `UFS_RESET` + `DME_LINKSTARTUP` `7.89 ms` + `fDeviceInit`）后读通 `INQUIRY`、`CAPACITY 128635904×4096B` 与 LUN 0 64 项 `"EFI PART"` GPT 分区表，零闪存介质写入（H-129..H-132） |
| **Phase 5 Adreno 830 GPU 全 12 步内核真机验收**：GMU + HFI + GX + CB0 + CP + **PAS 13 `zap` + 非安全态 PM4 写入** | `patches/kernel-0009..0016` 真机实拍 `PAS 13 gen80000_zap.mbn` (`0x9b09a000`, `17.1 ms`) + `CP_SET_PROTECTED_MODE(0)` (`8 µs`) + `post-ZAP CP_MEM_WRITE 0xcafebabe` (`8 µs, BR=24/24, cb0_fsr=0x400, 38.0–39.2 °C`) 并发全栈进 `#`（H-119..H-128） |
| **Phase 6 功放 / 马达 / 蓝牙 6.0 真机验收**：双 `CS35L43-A1` + `CS40L26A-A1` **130 Hz 共振振动验收** + **`FastConnect 7900 / WCN7861` 8 Mbps 蓝牙 6.0 + Darwin `BoardBluetooth` 完整注册** | `patches/kernel-0028..0036`：双功放 `DEVID=0x35a42`（H-133）；SPMI v7 写通道 + `CS40L26A` 130 Hz/200 ms 无破音共振振动验收（H-134..H-137）；WCN7861 全套上电 + **8 Mbps** + PERI/TME-L/BT 固件加载（`patch 0x6d50→0x80ab`, **`hci=14/lmp=14 BT 6.0 mfr=0x1d`**, `BD_ADDR 02:87:50:15:00:01`）并正式注册 Darwin **`BoardBluetooth`**（`"bluetooth"`, `/dev/btwake`, Skywalk `com.apple.uart.sk.bluetooth`, H-138..H-141） |
| **Phase 7A ARM64e 原生硬件 PAC 真机一次验收**：8 核 Oryon `HAS_STD_PAC` + `ISAR2.APA3` + `/sbin/pac_check` | `patches/kernel-0037, 0039` + [`tools/pac_check.c`](tools/pac_check.c)：真机实拍 `arm64e` XNU 拉起全 8 核 Oryon（`8 processors running`），两轮 `/sbin/pac_check` 全部通过含 `bent_return` 触发 **`SIGBUS (sig=10)`** 硬件击杀，并发全栈稳态 **`32.3 °C`** 进 `#`（H-142, H-145） |
| **Phase 7B Adreno 830 `BoardGPU` (`HakiosGPU`) IOKit 服务真机一次验收**：用户态 `arm64e` `/sbin/gpu_check` 5 项全通 | `patches/kernel-0038` + [`tools/gpu_check.c`](tools/gpu_check.c)：`adreno8=13` 注册常驻 IOKit `HakiosGPU`（`chip=0x44050001`, `12 MiB GMEM`, `832 MHz`, `va=0x20000000+0xe0000000`），用户态 `/sbin/gpu_check` 一次通过 5 项测试（**`subs=17 total=117us`**, 平均 ~6.9 µs/次）并发全栈稳态 **`33.0 °C`**（H-143） |
| **Phase 7C Step 1 & 2A/2B Adreno 830 原生 `1440×3200` OLED 硬件渲染 + 活体 GMU 动态 DCVS + GMU HWSCHED / CB3 / 双环 `RB0`/`RB1` 硬件抢占真机验收** | `patches/kernel-0040..0041` + [`tools/gpu_render.c`](tools/gpu_render.c)：原生 `1440×3200` `18 MiB` 硬件渲染直出 OLED（`DRAM VERIFY: PASS 11/11`）；活体 GMU HFI 动态 DCVS **`160->342 MHz`** 带来 **`4080->1912 US`（`523 FPS`, `2.13×`）**；`adreno8=14` HWSCHED + `SCM_MP_ASSIGN` 安全 CB3（`23 pt`, `0xf0000000+0x20e0000`）+ 双环 `RB0`/`RB1` 真机实拍 **`HWSCHED PREEMPT: PASS`**、**`RB0 6645US < RB1 34915US OK`（`5.25×` 硬件抢占胜出）**（H-144..H-146） |
| **Phase 8A/8B/8C + 上游 `f6255b62` 同步与全仓审计修复（H-157 真机运行 iOS 26 桌面用户态，metal=0 软件渲染；GPU 加速桌面待测）** | `patches/kernel-0042..0056` + [`tools/mkxpc.c`](tools/mkxpc.c) + [`scripts/pack-darwin26-boot.sh`](scripts/pack-darwin26-boot.sh)：同步 `hakios-xnu-kernel@f6255b62`（保留 `buf_map_range`/`ArcturusDevice`/`inj26.sh`），修复 `var.skel` 顺序截断、`init.c` 悬垂指针、`mkxpc.c` 日志/边界、`adreno_gen8`/`ufs`/`bt_uart`/`synaptics`/`cs35l43` 驱动与打包脚本缺陷 |
| **启动链工程整合与真机桌面用户态（A-21..A-26 / H-153..H-157）** | 4 个 `macos-15` job（uefi/xnuloader/xnu/boot-payload）+ [`docs/BOOT_CHAIN_INTERFACE.md`](docs/BOOT_CHAIN_INTERFACE.md)；真机 RAM：提供 `OpenDuet.fd`（CI `a7066062…` / 本地 `b99abba0…`）+ ADB loader（`8504f428…`）+ Phase 8 载荷 → `ufs_sm8750` `/dev/ufs_darwin*`、`init 40 checks 0 failed`、sda35 APFS 挂载、`backboardd`/`PosterBoard`/`SpringBoard`（`metal=0`、`fps 137.9`、触控 `input: DOWN/UP`）、ADB `UEFI000001` 全程在线 |

完整进度与分阶段计划：[`PORT_STATUS.md`](PORT_STATUS.md)

**最新（2026-12-22，H-166 / A-32）**：短信与电话 UI 进入用户态移植：`kernel-0096` 为 `modem_sm8750.c` 增加 QMI WMS（service 5）与 `/dev/hakios-sms`；`libhakios-sms.dylib`（imagent/BlastDoor/MobileSMS）与 `libhakios-calls.dylib`（callservicesd/InCallService 的 CallKit provider）已进入 CI 编译与打包注入，修复“信息/电话打开空白”（短信收发与 Phone.app 打开待真机验证；VoLTE/IMS 语音未实现）。详见 [`docs/DADA_NETWORK.md`](docs/DADA_NETWORK.md)、[`docs/MODEM_BRINGUP.md`](docs/MODEM_BRINGUP.md) §8、[`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md) H-166。

## 实证发现

**1. 样例 CI 的仓库名是死的。** 内核仓 `samples/device-repo/.github/workflows/check.yml` 里写
`oosexgang/xnu-kernel-qcom`，`git ls-remote` 返回空——该仓库不存在。照抄会让 CI 在 checkout 就失败。
本仓 CI 用 `hakios-xnu-kernel`（V-02）。

**2. 7 系列的 I/O 窗口不能照抄，且 `devicetree.py` 会把音频岛 `lpi_pinctrl` 误当主 TLMM。**
SM8750 的 GCC 在 `0x100000`，I/O 窗口必须重算为 `0x00100000 + 0x7FF00000`（H-19）。同时上游生成器匹配了
`qcom,lpi-pinctrl@07760000` 并因主 `tlmm@0f100000` 尺寸 `0x202000 < 0x1000000` 将其漏掉；本仓已在 `soc.dtsi`
与 `patches/kernel-0002` 修正为 `0x0f100000`（H-86）。显示时钟偏移亦已由本机 DTB 符号表锁定（`0x27004` / `0x9000` / `0x80b0`，H-65）。

**3. Windows 上编译与打包有两处静默陷阱（MSYS 参数改写 + NTFS 丢失 `0755` 导致 PID 1 `errno 13`）。**
Git Bash 会把 `lld-link` 的 `/Brepro` 当路径改写（已由 `scripts/build-loader.sh` 解决，H-21）；更隐蔽的是 Windows NTFS 上
`Path.chmod(0o755)` 无效，导致 `mkapfs.py` 把 `/sbin/launchd` 打成 `0100666`，XNU 执行 PID 1 报 `errno 13` Panic（此前误归因于缺 IPSW）。
本仓通过 LF `manifest` 显式写入 `0100755` 彻底根除（`patches/opencore-0005`，H-90）。

**4. opencore 把小米的占位值当成了机型代号。** 它优先读 `ro.product.vendor.device`，而小米在那里写的是
`mivendor`，真实代号在 `ro.product.device`（`haotian`）。已通过 `patches/opencore-0001` 回退占位值（H-23）。

**5. `0xF0000000` 默认 payload 地址落在本机 `trust_ui_vm_region` 保留区内。** 按 `/proc/iomem` 实测空闲窗口迁至
`0xB9000000`（134 MiB 连续空闲 RAM），并在 loader 编译期与 `Devices.json` / `config.plist` 同步固定（H-24）。

**6. Oryon 6+2 双集群 `Aff2=1` 超大核枚举与核心类型分类。** SM8750 的两颗 Prime 核位于 `0x10000` / `0x10100`
（`Aff2=1`），且 `small-core = <0>`；`patches/kernel-0003` 补齐 `Aff2=1` 探测并修正 `'E'/'P'` 分类避免反标（H-80）。

**7. `macos-15` CI 构建环境与工具链缺口。** `macos-14` runner 在本仓不可用（H-27），`setup-macos.sh` 漏检 `autoconf`/`automake`
与独立 `lld` 包中的 `ld64.lld`（H-28），均已在 `.github/workflows/kernel-macos.yml` 固化。

**8. 数据卷写满、GPU 固件、AIR 库：三件都在桌面阶段的边界上。** 数据卷只剩 MB 级时 `tzinit` 以
SIGTRAP 退出触发关键进程 panic（H-83）；GPU 服务要先有 `gen80000_zap.mbn`（H-84），Metal 要先有 `libannibaleair.dylib`（H-85）。
详见 [`docs/FINDINGS-2026-11-28.md`](docs/FINDINGS-2026-11-28.md)。

**9. 小核做引导核时 `cpus=1` 会触发 `recount_track_cpu_kind` 越界写，且无串口机型 Panic 字符成对重影。**
SM8750 核 0 为 Oryon-L 小核（`RCT_CPU_EFFICIENCY = 1`），`recount_startup()` 原用 `popcount` 只分配 1 个槽位（24B）却按下标 `1` 写入，踩坏相邻空闲块导致 IOKit 首线程触发 `_zalloc_uaf_panic`；同时 `PE_kputc` 回退到视频控制台导致 Panic 每个字符画两遍。前者已并入上游 `0bec4f51`，后者由 `patches/kernel-0006` 根治（H-91）。

## 知识体系与目录

| 路径 | 内容 |
|---|---|
| [`PORT_STATUS.md`](PORT_STATUS.md) | 六态全局进度表、当前任务与分阶段验收判据 |
| [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md) | 全部驱动的来源、SM8750 板级差异、风险等级与验证状态 |
| [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md) | Xiaomi 15 Pro 芯片、寄存器、IRQ、时钟、电源域、内存映射与固件矩阵 |
| [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md) & [`docs/EVIDENCE.md`](docs/EVIDENCE.md) | 技术结论索引与 H-01..H-157 原始实证台账 |
| [`RESEARCH_LOG.md`](RESEARCH_LOG.md) | 社区 SM8750 / Linux 主线 / Freedreno / XNU 调研日志 |
| [`DECISIONS.md`](DECISIONS.md) | 架构决策（D-01..D-26）与已证伪/中止方案记录 |
| [`board.dts`](board.dts) / [`soc.dtsi`](soc.dtsi) | 板级与 SM8750 SoC 硬件描述（通过 `boards.py check` 与实时 FDT `compare`） |
| [`patches/`](patches/) | 针对锁定上游的最小顺序补丁栈（`kernel-0001..0004, 0006..0081`、`opencore-0001..0008`；`0071` 重号已改为 `0072`；`0073` 触觉/音频打开日志、`0074` CS40L26 tap 诊断、`0075` Actuator/Speaker 设备重试、`0076` 触觉驱动错误可见性/阈值日志、`0077..0080` GPU/触控/SCMI governor/AnnibaleMetal init、`0081` 开机温控宽限 + 5 分钟 diag 采样 + Annibale 缓存目录；`opencore-0008` OpenDuet USB2 设备栈（SPMI/PMIH010x eUSB2 中继器/M31 PHY/DWC3 HS/设备协议，见 [`docs/USB_DEVICE_STACK.md`](docs/USB_DEVICE_STACK.md)））；out-of-series：`patches/gpu2/`（gpu2/0003,0004）与 `patches/annibale/`（prewarm/ir3 编译线程后台 QoS，见 `patches/annibale/README.md`） |
| [`tools/pac_check.c`](tools/pac_check.c) / [`tools/gpu_check.c`](tools/gpu_check.c) / [`tools/gpu_render.c`](tools/gpu_render.c) / [`tools/mkxpc.c`](tools/mkxpc.c) | 独立 `CPU_SUBTYPE_ARM64E` 硬件 PAC、Adreno 830 `HakiosGPU` 与原生 `1440×3200` OLED 硬件渲染 / GMU DCVS / HWSCHED RB0+RB1 抢占实测程序，及 Darwin 26 PID 1 `mkxpc` 辅助器 |
| [`tools/cache_dump.c`](tools/cache_dump.c) / [`scripts/cache_archive.py`](scripts/cache_archive.py) | A-13.8 无 K90 缓存自举：libmini 静态 arm64 把 `/private/var/db/annibale-*` 以 `HTCACHE1` 流写 `/dev/hakios-out`；归档严格校验/解包/selftest（[`docs/A13_HAOTIAN_CACHE_EXPORT.md`](docs/A13_HAOTIAN_CACHE_EXPORT.md)） |
| [`scripts/fetch-ci-and-pack.sh`](scripts/fetch-ci-and-pack.sh) | 笔记本一键拉取 macOS CI 产物、严格校验 `SHA256SUMS` 并打包 `OpenLaunchd` `boot.img` |
| [`scripts/pack-darwin26-boot.sh`](scripts/pack-darwin26-boot.sh) | Phase 8 Darwin 26 (`23G90`) `sda35` 打包脚本（H-84/H-85 硬校验、LF `0100755` manifest、64 MiB 载荷红线与 `--metal 0/1/2`） |
| [`scripts/boot-now.sh`](scripts/boot-now.sh) | 纯 RAM `fastboot boot` 倒计时上机脚本（零闪存写入） |
| [`scripts/export-haotian-cache.sh`](scripts/export-haotian-cache.sh) | A-13.8 无 K90 缓存导出：打包导出启动（`--cache-export`/`--emit-run-files`）→ resident loader（`boot/stage/oem run/oem sound/get_staged`）→ unpack → `collect-annibale-cache.sh`；取回依赖 resident loader 的 USB fastboot（A-14 `opencore-0008` 已为 OpenDuet 实现 USB2 设备栈，待真机验证） |
| [`scripts/test-duet-usb.sh`](scripts/test-duet-usb.sh) / [`tools/duet_usb_selftest.c`](tools/duet_usb_selftest.c) | A-14 OpenDuet USB 设备栈无硬件自测：模拟 DWC3 控制器驱动真实 `DuetUsbGadget.c`（枚举/控制传输/bulk/STALL/reset），`check.yml` 执行 |
| [`scripts/capture-device.sh`](scripts/capture-device.sh) | 从手机只读重采全部硬件与设备树证据 |

## 快速上机（CI 构建 + 笔记本 `fastboot boot`）

```sh
# 1. 拉取 macOS CI 最新编译并通过 QEMU 门禁的内核/loader/OpenDuet/root.img，自动校验并生成 boot.img
bash scripts/fetch-ci-and-pack.sh

# 或打包 Phase 8 Darwin 26 (sda35) RAM 引导镜像（支持 --metal 0|1|2，内置 H-84/H-85 与 64 MiB 红线校验）
bash scripts/pack-darwin26-boot.sh --metal 2 --fw-dir work/fw --air-dylib work/libannibaleair.dylib

# 2. 倒计时从 RAM 启动（零闪存写入；若重启后卡 fastboot 执行 fastboot --set-active=a && fastboot continue）
bash scripts/boot-now.sh
```

离线校验设备包与补丁栈：

```sh
bash scripts/sync-upstream.sh
bash scripts/apply-patches.sh --check
```

详细构建说明：[`BUILDING.md`](BUILDING.md)。

## 边界

- 不提交厂商的固件与设备树（`work/`、`*.dtb` 已忽略）。
- 不提交 Apple 的任何文件（IPSW、系统镜像、由其生成的身份）。
- 只做只读采集；启动一律用 `fastboot boot` 从 RAM 运行，不写手机存储。

## 许可

设备包与工具按 MIT。`board.dts` / `soc.dtsi` 的格式与工具来自 HakiOS（APSL 2.0），来源见 `NOTICE.md`。
HakiOS 是独立研究项目，与 Apple、Qualcomm、Xiaomi 均无关联。
