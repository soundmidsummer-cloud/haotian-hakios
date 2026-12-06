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

最后更新：2026-12-06 ｜ 基线：`hakios-xnu-kernel@d07af09` + 14 补丁、`xnu-opencore@4a434f8` + 6 补丁

---

## 0. 当前全局结论

1. **Phase 1 真机闭环已通过（H-93）**：
   - 真机完整跑通 `OpenDuet` → `loader.efi`（`PLATFORM HAOTIAN`、`1440×3200@0xFC800000`、8 核枚举）→ XNU 12377 (`console_scale=2` 16×32 大字可读) → PID 1 `OpenLaunchd` (`OC: OpenCore HakiOS 0.7.5`) → `startup.sh` → `#` 交互式 Shell；`kernel-0005`（`recount` 小核越界修复）与 `kernel-0006`（无串口 Panic 双重影修复）均获真机实证。
2. **Phase 2 五大核心子系统已在真机全部验证通过（H-94..H-110），并已完成代码安全加固与主机单测全绿修复（H-113）**：
   - **8 核 SMP（`cpus=8`，H-94）**：6×Oryon-M + 2×Oryon-L (`Aff2=1`) 全部拉起，真机实证 `hw.ncpu: 8`、`8 processors running`。
   - **SPMI v7 与 PMIC 按键（`buttons-pmic`，H-95..H-97）**：SM8750 v7 仲裁器（`0x70020000`, 896 通道；`ARB_MAX_CHANNELS_V7=1024`, `ARB_V7_CORE_SIZE=0x3000`）定位 ch501 (PMK8550 PON) / ch618 (PM8550 GPIO6)，三键按下/松开均有记录，1256 次读 0 失败。
   - **CPU 调频（`cpufreq-scmi`，H-100..H-101）**：`cpucp-v2` 双字门铃（`scmi_perf_doorbell=2`）实测 SCMI 4.0、2 调频域（sustained `3.53 GHz @ L17` / `4.09 GHz @ L15`），抬档后启动时间由 ~35 s 缩短至 **7.334 s**（4.7× 提速）。
   - **温控（`thermal`，H-102..H-105, H-117）**：四路 TSENS 35–40 °C 稳态读数成立，`sustained` 做顶回退使 `thermal=2` 正常接管，且已在 **H-117** 真机实证连续 6 级降档（`held back 1..6 of 15, rows 0 14 → 0 9`，温度由 `89.9 °C` 降至 `65.7 °C`）。
   - **MIPI DCS 硬件背光（`backlight`，H-106..H-110, H-113, H-114）**：DSI 控制器 2.9 (`0x20090000`, `ctrl 0x1f5`) 写 `0x51`（2 字节 MSB-first, 15..16383）后屏幕实际变亮；离线审计根治了原 `ml_io_map(dispcc, 0x4000)` 越界映射（扩至 `0x10000`）与 `POLL_CFG_GDSCR` (`+4` bit 16) 安全门禁（`patches/kernel-0007`），全部 `workbench` 单测恢复 100% 通过，且已在真机 **H-114** 零警告一次通过验证、屏幕正常变亮。
3. **Phase 3 触控（`Synaptics S3910VA0A0-15.20`）已在真机完成验收（H-112, H-115..H-117）**：
   - 从在线真机提取 `949,122 B` `/sys/firmware/fdt`，`boards.py compare` **33 项一致、0 差异**；修正 `board.dts` SM8750 `qup1_se0` 时钟 `<0x23140 0x23144 0x18004>` 与 `votes = <18..22>`。
   - 攻克 SM8750 三项平台差异：`tlmm.h` `EGPIO_PRESENT (BIT 11) -> EGPIO_APPS (BIT 12)` 接管 `gpio32..35`、`SYNA_MAX_PAYLOAD = 4096` 吸收 1708 B 主动 `0xc0` 帧、HBP (`0x10`) → LBP (`DC 0x11=2`) 切换并保留固件原生 128 B `GET_REPORT_CFG`（零闪存/配置写入）。真机实测 `part "S3910VA0A0-15.20", build 4432581, max 1439x3199, 10 objects`，3 指并发坐标上报（559 帧 `0x11`、1456 位置、0 帧错、`54.9 °C`），`"touch-synaptics"` 已正式写入 `board.dts` `features`。

---

## 1. 基础设施与知识体系

| 项 | 状态 | 证据 / 文件 |
|---|---|---|
| 真机硬件档案与 FDT 取证 | 已完成验收 | [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md)、[`docs/HARDWARE_PROFILE.md`](docs/HARDWARE_PROFILE.md)（H-01..H-17, H-88） |
| 驱动审计矩阵与安全前置条件 | 已实现 | [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md) |
| 证据总台账与研究/决策记录 | 已实现 | [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md)、[`RESEARCH_LOG.md`](RESEARCH_LOG.md)、[`DECISIONS.md`](DECISIONS.md) |
| 设备包 `board.dts` + `soc.dtsi`（含 `tlmm=0x0f100000` 与 SM8750 `qup1_se0` 时钟修正） | 已完成验收 | `boards.py check` 通过；实时真机 FDT `compare` **33 项一致、0 差异**（H-86, H-112） |
| 顺序补丁栈（14 内核 + 6 引导） | **已编译（主机全套单测 + XNU 实编通过，H-113/H-126）** | `scripts/apply-patches.sh --check` 顺序校验全绿；`kernel-0007` 补齐 Phase 2，`kernel-0008` 补齐 Phase 3 `synaptics.c`，`kernel-0009..0014` 补齐 Phase 5 Adreno 830 Steps 1–10（GMU CM3 + HFI v2.7.1 + Perf/BW + START/DCVS + `OOB_GPU` 唤醒 GX 3D 核心） |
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
| **XNU → PID 1 `OpenLaunchd` Shell（真机）** | **已通过设备测试（H-93）** | `v2`（`kernel-0005` recount 修复 + `kernel-0006` 双打印修复 + `0755` root.img）真机跑出 `OC: OpenCore HakiOS 0.7.5`、`hw.board.name: haotian`、PID 1 `launchd`、`#` |

---

## 3. 内核子系统与硬件功能状态

| 子系统 | 状态 | 当前情况与下一步准入条件 |
|---|---|---|
| CPU 单核 (`cpus=1`) + 内存 + GICv3 + Timer | **已通过设备测试（H-93）** | 真机 `#` Shell 下 `hw.ncpu: 1`、`memory 7935 MB`；单核闭环完成 |
| SMP 8 核 (`cpus=8`, Oryon 6+2) | **已通过设备测试（H-94）** | 真机 `processors 8`、`hw.ncpu: 8`、`8 processors running`；`kernel-0003` 的 `Aff2=1` 探测成立 |
| 显示（GOP 帧缓冲 + `console_scale=2`） | **已通过设备测试** | 1440×3200@32bpp；XNU 16×32 大字体已在真机屏幕验证清晰可读（H-91） |
| DCS 硬件背光 (`backlight`) | **已通过设备测试（H-110）** | `backlight=2` 写 `0x51` 后屏幕实际变亮：DSI 控制器 2.9 / `ctrl 0x1f5` / `status 0`；面板 15..16383、2 字节 MSB first |
| 按键 (`buttons-pmic`) & RTC (`spmi`) | **按键与 RTC 均已完成验收（H-95..H-97, H-118）** | v7 仲裁器 896 通道；PON ch501 / GPIO6 ch618（1256 读 0 失败）；PMK8550 RTC (`0x6100`, ch51, type `0x7`) 已去掉 `rtc=0` 真机实证读通 |
| 温控 (`thermal`) & DDR 带宽探查 (`ddr-rpmh`) | **thermal 已完成验收（H-102/H-104/H-117）**；`ddr-rpmh` 未验 | `thermal=1` 四路 TSENS 稳态；`thermal=2` 实证连续 6 级降档（`89.9→65.7 °C`）；`ddr=1` 未跑 |
| CPU 调频 (`cpufreq-scmi`) | **已通过设备测试（H-100/H-101）** | `scmi_perf_doorbell=2` 双字门铃；协议 4.0、2 域；`scmi_perf=2` 抬档后启动 35 s → 7.3 s |
| 触摸屏 (**Synaptics S3910P**, `synaptics,tcm-spi`) | **已完成验收（H-115..H-117）** | `qup1_se0` (`0xa80000`, `gpio32..35` + `TLMM BIT 12 EGPIO_APPS`) Mode-0 GPIO SPI 实测 `S3910VA0A0-15.20` (`build 4432581`), HBP→LBP (`1439x3199`, 10 指), 3 指并发坐标 559 帧 0 错、`54.9 °C`；`"touch-synaptics"` 已写入 `board.dts` |
| UFS 4.0 存储 | 已实现（基址） | `0x1d84000`；Phase 4 只读校验，严禁写闪存 |
| USB (DWC3 + PMIC eUSB2 repeater) | 存在阻塞 | 裸机 `OpenDuet` 缺 SPMI+eUSB2 栈（D-02）；中后期评估本地 `Mu-Silicium` 原厂 DXE 调试底座 |
| GPU (**Adreno 830**, Gen8) | **Steps 1–10（CX GDSC + KGSL-SMMU CB2 + GMU CM3 + HFI v2.7.1 + `OOB_GPU` 唤醒 GX 3D 核心 + RBBM/CP MMIO）已通过设备测试（H-119..H-126）** | `patches/kernel-0009..0014` 实测 `OOB_GPU` **359 µs 唤醒 GX 3D 核心**（`pwr_clk=0x0, rpmh_pwr=0, fsr=0x400`）、`RBBM_STATUS=0x1`、`CP_APERTURE_CNTL_HOST` `0→0x1000→0` PASSED、`39.9 °C` 并发 Phase 1–3 全栈进 `#`；下一步 Step 11 GPU CB0（SID 0）+ CP SQE/AQE + 直通环 scratch 写入 → Step 12 PAS 13 `zap=0x9b09a000` |
| 扬声器 (`CS35L43`×2) / 马达 (`PMIH010x`) / 无线 (`WCN7850`) | 未实现（连线已摸清） | 硬件矩阵与参考源已齐备（Phase 6） |
| ARM64e 原生 PAC & iOS 26 桌面用户态 | 存在阻塞（Phase 7） | 需移植 `dada` `HAS_STD_PAC` 并配合自备 IPSW（不阻塞 Phase 1–6 内核与驱动真机研发） |

---

## 4. 下一步操作清单（立即可执行）

1. **Phase 5 Step 11 — GPU CB0（SID 0）+ CP SQE/AQE 微码 + 3D 核直通环 Scratch 写入（`adreno8=11`）**：
   - 在已通过的 `adreno8=10`（`OOB_GPU` 359 µs 唤醒 GX 3D 核心 + RBBM/CP 读写校验，H-126）基础上，配置 KGSL-SMMU CB0（GPU SID 0，沿用 CB2 实证 `SHCFG=3<<8`），加载 `gen80000_sqe.fw` / `gen80000_aqe.fw`，初始化非上下文与保护寄存器并提交首个 `CP_ME_INIT` + `CP_MEM_WRITE` 直通环，验证 3D 核心向 scratch IOVA 写入并回读魔数（无需 `zap.mbn` / PAS 13）。
2. **Phase 5 Step 12 — TrustZone PAS 13 `gen80000_zap.mbn` 认证（`adreno8=12`）**：
   - 严格按 D-09 依赖顺序：在 Step 11 GX/CP 真机通过后，使用小米 15 Pro 本机签名 `gen80000_zap.mbn`（`sha256: e8890669…`）强制加载至本机 `0x9b09a000` 并调用 TrustZone PAS 13 认证。
3. **Phase 6 — 扬声器（双 `CS35L43`）、线性马达（`PMIH010x`）与无线（`WCN7850`）**：
   - 参考 `dada` `hakios_dada_amp.c` 与 `dodge` `hv-haptics` / `WCN7850` 分步只读探测与移植。
4. **Phase 7 — ARM64e 原生 PAC 与用户态桌面**：
   - 移植 `dada` `HAS_STD_PAC` 并接入用户态组件。
