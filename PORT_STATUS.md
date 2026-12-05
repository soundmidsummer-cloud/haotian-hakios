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

最后更新：2026-12-04 ｜ 基线：`hakios-xnu-kernel@d07af09` + 6 补丁、`xnu-opencore@4a434f8` + 5 补丁

---

## 0. 当前全局结论

1. **真机已跑通 `OpenDuet` → `loader.efi` → XNU `console_scale=2` 早期与 IOKit 初始化，并精准定位修复 `GenericARMPE` 阶段 Panic（H-79..H-82, H-91）**：
   - 2026-12-04 首版镜像（`5a07057`）真机实拍确认 `console_scale=2` 16×32 大字体清晰可读，XNU 跑至 `GenericARMPE::start` 创建首个匹配线程时触发 `[recount_track_cpu_kind]: element modified after free`（尚未到达 PID 1）。
   - 逐指令反汇编确认根因：`haotian` 核 0 为 Oryon-L 小核（`RCT_CPU_EFFICIENCY = 1`），`cpus=1` 时 `recount_startup()` 用 `popcount` 只分配 1 个 track（24B），而线程切换写下标 `[1]`（`+24B`）踩坏相邻空闲块。已从上游 `origin/gpu-redwood` 回移 `e10c46ac`（`patches/kernel-0005`），并同时修复无串口机型 `PE_kputc` 造成的 Panic 字符双倍重影（`patches/kernel-0006`）。
2. **QEMU 端到端已跑通 PID 1 `OpenLaunchd` 交互式 Shell（H-90）**：
   - 修复 `OcRamDiskLib.py` 缺失 LF `0755` manifest 导致的 `exec /sbin/launchd failed, errno 13`（`patches/opencore-0005`），QEMU 完整跑进 `OC: OpenCore HakiOS 0.7.5` → `startup.sh` → `#` Shell；待 `v2` 镜像越过 `recount` 后在真机闭环验证 PID 1。
3. **排除了两处重大硬件隐患并补齐可复现补丁栈（H-86..H-89）**：
   - 修复 [`soc.dtsi`](soc.dtsi) 中被生成器误指到音频岛 `lpi_pinctrl` (`0x07760000`) 的高危错误，恢复为 SM8750 主芯片 TLMM `0x0f100000`（`patches/kernel-0002`）；
   - 归档并固化全 ASCII 屏幕控制台（`opencore-0004`）、`Aff2=1` 双集群 MPIDR 与 `E/P` 核心分类（`kernel-0003`）、`console_scale=2`（`kernel-0004`）；
   - 首启默认加 `rtc=0` 隔离未验证的 SPMI v7 仲裁器（H-87）。
4. **外设状态**：`board.dts` 的 `features = <>` 保持为空，待 `v2` 镜像在真机确认进入 `OpenLaunchd` `#` Shell 后，按 Phase 2→6 逐项开启并真机验证。

---

## 1. 基础设施与知识体系

| 项 | 状态 | 证据 / 文件 |
|---|---|---|
| 真机硬件档案与 FDT 取证 | 已完成验收 | [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md)、[`docs/HARDWARE_PROFILE.md`](docs/HARDWARE_PROFILE.md)（H-01..H-17, H-88） |
| 驱动审计矩阵与安全前置条件 | 已实现 | [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md) |
| 证据总台账与研究/决策记录 | 已实现 | [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md)、[`RESEARCH_LOG.md`](RESEARCH_LOG.md)、[`DECISIONS.md`](DECISIONS.md) |
| 设备包 `board.dts` + `soc.dtsi`（含 `tlmm=0x0f100000` 修正） | 已完成验收 | `boards.py check` 通过；`compare` 29 项一致、0 错误（H-86） |
| 顺序补丁栈（6 内核 + 5 引导） | 已实现（待 CI 编译 `v2`） | `scripts/apply-patches.sh --check` 真顺序临时索引校验与逆序回退全绿 |
| GitHub Actions `check.yml` + `kernel-macos.yml`（含 CI 内置 QEMU PID 1 门禁） | 已编译 | 自动打齐全部补丁，产出 `kernel` + `loader.efi` + `OpenDuet.bin` + `launchd` + `root.img` |
| 笔记本拉包脚本 & 云端直出 `boot.img` | 已完成验收 | [`scripts/fetch-ci-and-pack.sh`](scripts/fetch-ci-and-pack.sh) + Google Drive 直接交付可引导 `.img`（H-91） |

---

## 2. 启动链

| 项 | 状态 | 说明 |
|---|---|---|
| 手机侧只读 dump | 已完成验收 | 固件 1138 文件、stock DTB、AVB footer、分区表（H-23） |
| ABL 引导 `OpenDuet` | **已通过设备测试** | Header v2/v4 均被接受；真机四色条纹全亮（H-35, H-47, H-70） |
| `loader.efi` 真机识别板级与 8 核枚举 | **已通过设备测试** | 真机屏幕实拍 `PLATFORM HAOTIAN`、`DISPLAY 1440 X 3200 AT FC800000`、`0..500 10000 10100`（H-79, H-81） |
| XNU 内核真机早期初始化 + `console_scale=2` | **已通过设备测试** | 真机 16×32 字体跑过 VM、Edge 调度器、安全策略至 `GenericARMPE::start`（H-82, H-91） |
| XNU → PID 1 `OpenLaunchd` Shell（QEMU） | **已完成验收** | 修复 `0755` manifest 后，QEMU 完整跑通 `startup.sh` 至 `#` 提示符（H-90） |
| **XNU → PID 1 `OpenLaunchd` Shell（真机）** | **待 `v2` 镜像上机复验（当前第一任务）** | `v2` 含 `kernel-0005`（`recount_track_cpu_kind` 修复）+ `kernel-0006` + `0755` `root.img` |

---

## 3. 内核子系统与硬件功能状态

| 子系统 | 状态 | 当前情况与下一步准入条件 |
|---|---|---|
| CPU 单核 (`cpus=1`) + 内存 + GICv3 + Timer | 已通过设备测试（早期） | H-91 修复小核 `cpus=1` `recount` 越界，待 `v2` 进 `OpenLaunchd` Shell 闭环验收 |
| SMP 8 核 (`cpus=8`, Oryon 6+2) | 已实现（loader 枚举已测） | `patches/kernel-0003` 已修 `Aff2=1` 与 `E/P` 标记；Phase 1 单核进 Shell 后立即测 `cpus=8` |
| 显示（GOP 帧缓冲 + `console_scale=2`） | **已通过设备测试** | 1440×3200@32bpp；XNU 16×32 大字体已在真机屏幕验证清晰可读（H-91） |
| DCS 硬件背光 (`backlight`) | 已实现（数据） | 时钟偏移 `0x27004` / `0x9000` / `0x80b0` 已定（H-65）；Phase 2 先跑只读 `backlight=1` |
| 按键 (`buttons-pmic`) & RTC (`spmi`) | 已实现（数据） | Bus 0 地址已定；Phase 2 先用只读 `buttons=1` 验证 SPMI v7 |
| 温控 (`thermal`) & DDR 带宽探查 (`ddr-rpmh`) | 已实现（数据） | `tsens` 与 `rpmh` 已入 `soc.dtsi`；Phase 2 跑只读 `thermal=1`、`ddr=1`（注意 BCM 为 `MC4`/`SH5`） |
| CPU 调频 (`cpufreq-scmi`) | 未实现（协议已摸清） | `shmem=0x17b4e000`, `tx=0x17830000`；需为 `scmi_perf.c` 补 `cpucp-v2` 双字门铃（H-89） |
| 触摸屏 (**Synaptics S3910P**, `synaptics,tcm-spi`) | 未实现（连线已摸清） | `qup1_se0` (`0xa80000`, `gpio32..35`) + `rst=161` + `irq=162` + `ldob12` + `avdd=gpio114`（H-88）；Phase 3 移植并先跑只读 ID |
| UFS 4.0 存储 | 已实现（基址） | `0x1d84000`；Phase 4 只读校验，严禁写闪存 |
| USB (DWC3 + PMIC eUSB2 repeater) | 存在阻塞 | 裸机 `OpenDuet` 缺 SPMI+eUSB2 栈（D-02）；中后期评估本地 `Mu-Silicium` 原厂 DXE 调试底座 |
| GPU (**Adreno 830**, Gen8) | 未实现（旧血缘已证可行） | `soc.dtsi` 8 个寄存器块与 `zap=0x9b09a000` 已齐；Phase 5 参考 Linux 7.4 `a8xx` + `k90`/`dada` 分阶段移植 |
| 扬声器 (`CS35L43`×2) / 马达 (`PMIH010x`) / 无线 (`WCN7850`) | 未实现（连线已摸清） | 硬件矩阵与参考源已齐备（Phase 6） |
| ARM64e 原生 PAC & iOS 26 桌面用户态 | 存在阻塞（Phase 7） | 需移植 `dada` `HAS_STD_PAC` 并配合自备 IPSW（不阻塞 Phase 1–6 内核与驱动真机研发） |

---

## 4. 下一步操作清单（立即可执行）

1. **笔记本拉取 CI 产物并上机验证 Phase 1 Shell 首航**：
   ```sh
   git fetch origin && git checkout haotian/phase1-shell-bringup && git pull
   bash scripts/fetch-ci-and-pack.sh
   bash scripts/boot-now.sh
   ```
   **真机验收判据**：屏幕以 2 倍大字显示 `OC: OpenCore HakiOS 0.7.5`，`startup.sh` 自动打印 `hw.board.name: haotian`、`hw.board.soc: sm8750`、`uptime`、`ls /`、`ps`，并停留在 `#` 提示符。
2. **回传本机实时 FDT（只读）**：在笔记本执行 `bash scripts/capture-device.sh` 后，将本机 `work/device/haotian.dts`（或与 `HARDWARE_MATRIX.md` 的差异）及启动实拍结果回传。
3. **Phase 1 验收通过后立即进入 Phase 2**：测试 `cpus=8` 全核上线 → `buttons=1`（验证 SPMI v7）→ `thermal=1` → `backlight=1`，随后推进 Phase 3 **Synaptics S3910P 触控驱动**移植。
