# haotian-hakios — HakiOS 移植：Xiaomi 15 Pro

小米 15 Pro（`haotian` / `2410DPN6CC`）的 HakiOS 设备移植仓。本仓是**设备包 + 证据 + 工具**，
内核、loader 与驱动不在这里——它们在 [hakios-xnu-kernel](https://github.com/oosexgang/hakios-xnu-kernel)，
按 `upstream.lock` 锁定到具体提交。

仓库：<https://github.com/soundmidsummer-cloud/haotian-hakios>

SoC：Qualcomm SM8750（Snapdragon 8 Elite）｜GPU：Adreno 830｜16 GB / 512 GB｜Bootloader 已解锁｜KSU root

CI：`check`（设备包校验，每次推送）｜`kernel`（macOS 上编内核 + loader，手动或改动板级文件时触发）

---

## 现在到哪一步了

**真机启动链已进入 XNU 内核内部（H-79..H-82），QEMU 已端到端跑通 `OpenLaunchd` 交互式 `#` Shell（H-90）。**
真机 `fastboot boot` 已实拍完成：`OpenDuet`（四色条纹全过）→ `loader.efi`（识别 `PLATFORM HAOTIAN`、`DISPLAY 1440 X 3200 AT FC800000`、枚举 8 核 `0..500, 10000, 10100`）→ XNU 内核完成 VM / MAC / `IOPlatformExpert` 初始化；此前卡住 PID 1 的 `errno 13 (EACCES)` 根因已定位并修复，当前正待笔记本拉取新镜像上机闭环 Phase 1 Shell 验收。

| 已做到 | 怎么证明 |
|---|---|
| 真机硬件矩阵与 FDT 取证（含触控 / SCMI / SPMI / RPMh / 音频 / GPU zap） | [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md)、[`docs/HARDWARE_PROFILE.md`](docs/HARDWARE_PROFILE.md)（H-01..H-17, H-88） |
| 驱动兼容性审计与硬件安全前置条件 | [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md)（逐项对比 SM8750 同芯片板级差异与 TZ 禁区 GPIO） |
| 设备包 `board.dts` + `soc.dtsi`（含 `tlmm=0x0f100000` 修正），通过内核校验 | `tools/boards.py check` → `2 boards, 2 SoCs: ok`；与真机合并设备树逐值对照 **29 项一致，0 错误**（H-86） |
| 顺序补丁栈（6 内核 + 5 引导）自动校验与回退 | [`scripts/apply-patches.sh`](scripts/apply-patches.sh) `--check` / `--revert` 全绿 |
| `macos-15` CI 一键产出全套启动组件 + QEMU PID 1 自动门禁 | [`.github/workflows/kernel-macos.yml`](.github/workflows/kernel-macos.yml)（产出 `kernel` + `loader.efi` + `OpenDuet.bin` + `launchd` + `0755 root.img`） |
| **真机启动进入 XNU 内核 + `console_scale=2` 16×32 大字体可读** | 真机屏幕实拍 `PLATFORM HAOTIAN`、`1440 X 3200 AT FC800000`、8 核 MPIDR 及 XNU IOKit 日志，并定位修复小核 `cpus=1` `recount` 越界 Panic（H-79..H-82, H-91） |
| **QEMU 跑通无 IPSW 的 `OpenLaunchd` `#` Shell** | 修复 Windows NTFS 丢失 `/sbin/launchd` `0755` 权限位（H-90）后，端到端进 `OC: OpenCore HakiOS 0.7.5` → `startup.sh` → `#` |

完整进度与分阶段计划：[`PORT_STATUS.md`](PORT_STATUS.md)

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
SM8750 核 0 为 Oryon-L 小核（`RCT_CPU_EFFICIENCY = 1`），`recount_startup()` 原用 `popcount` 只分配 1 个槽位（24B）却按下标 `1` 写入，踩坏相邻空闲块导致 IOKit 首线程触发 `_zalloc_uaf_panic`；同时 `PE_kputc` 回退到视频控制台导致 Panic 每个字符画两遍。已分别由 `patches/kernel-0005`（回移上游 `e10c46ac`）与 `patches/kernel-0006` 根治（H-91）。

## 知识体系与目录

| 路径 | 内容 |
|---|---|
| [`PORT_STATUS.md`](PORT_STATUS.md) | 六态全局进度表、当前任务与分阶段验收判据 |
| [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md) | 全部驱动的来源、SM8750 板级差异、风险等级与验证状态 |
| [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md) | Xiaomi 15 Pro 芯片、寄存器、IRQ、时钟、电源域、内存映射与固件矩阵 |
| [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md) & [`docs/EVIDENCE.md`](docs/EVIDENCE.md) | 技术结论索引与 H-01..H-91 原始实证台账 |
| [`RESEARCH_LOG.md`](RESEARCH_LOG.md) | 社区 SM8750 / Linux 主线 / Freedreno / XNU 调研日志 |
| [`DECISIONS.md`](DECISIONS.md) | 架构决策与已证伪/中止方案记录（避免重复踩坑） |
| [`board.dts`](board.dts) / [`soc.dtsi`](soc.dtsi) | 板级与 SM8750 SoC 硬件描述（通过 `boards.py check`） |
| [`patches/`](patches/) | 针对锁定上游的最小顺序补丁栈（`kernel-0001..0006`、`opencore-0001..0005`） |
| [`scripts/fetch-ci-and-pack.sh`](scripts/fetch-ci-and-pack.sh) | 笔记本一键拉取 macOS CI 产物、校验哈希并打包 `boot.img` |
| [`scripts/boot-now.sh`](scripts/boot-now.sh) | 纯 RAM `fastboot boot` 倒计时上机脚本（零闪存写入） |
| [`scripts/capture-device.sh`](scripts/capture-device.sh) | 从手机只读重采全部硬件与设备树证据 |

## 快速上机（CI 构建 + 笔记本 `fastboot boot`）

```sh
# 1. 拉取 macOS CI 最新编译并通过 QEMU 门禁的内核/loader/OpenDuet/root.img，自动校验并生成 boot.img
bash scripts/fetch-ci-and-pack.sh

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
