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

最后更新：2026-12-05 ｜ 基线：`hakios-xnu-kernel@d07af09` + 8 补丁、`xnu-opencore@4a434f8` + 6 补丁

---

## 0. 当前全局结论

1. **Phase 1 真机闭环已通过（H-93）**：
   - 真机完整跑通 `OpenDuet` → `loader.efi`（`PLATFORM HAOTIAN`、`1440×3200@0xFC800000`、8 核枚举）→ XNU 12377 (`console_scale=2` 16×32 大字可读) → PID 1 `OpenLaunchd` (`OC: OpenCore HakiOS 0.7.5`) → `startup.sh` → `#` 交互式 Shell；`kernel-0005`（`recount` 小核越界修复）与 `kernel-0006`（无串口 Panic 双重影修复）均获真机实证。
2. **Phase 2 五大核心子系统已在真机全部验证通过（H-94..H-110），并已完成代码安全加固与主机单测全绿修复（H-113）**：
   - **8 核 SMP（`cpus=8`，H-94）**：6×Oryon-M + 2×Oryon-L (`Aff2=1`) 全部拉起，真机实证 `hw.ncpu: 8`、`8 processors running`。
   - **SPMI v7 与 PMIC 按键（`buttons-pmic`，H-95..H-97）**：SM8750 v7 仲裁器（`0x70020000`, 896 通道；`ARB_MAX_CHANNELS_V7=1024`, `ARB_V7_CORE_SIZE=0x3000`）定位 ch501 (PMK8550 PON) / ch618 (PM8550 GPIO6)，三键按下/松开均有记录，1256 次读 0 失败。
   - **CPU 调频（`cpufreq-scmi`，H-100..H-101）**：`cpucp-v2` 双字门铃（`scmi_perf_doorbell=2`）实测 SCMI 4.0、2 调频域（sustained `3.53 GHz @ L17` / `4.09 GHz @ L15`），抬档后启动时间由 ~35 s 缩短至 **7.334 s**（4.7× 提速）。
   - **温控（`thermal`，H-102..H-105）**：四路 TSENS 35–40 °C 稳态读数成立，`sustained` 做顶回退使 `thermal=2` 正常接管（降档 step 动作待凉机复验）。
   - **MIPI DCS 硬件背光（`backlight`，H-106..H-110, H-113）**：DSI 控制器 2.9 (`0x20090000`, `ctrl 0x1f5`) 写 `0x51`（2 字节 MSB-first, 15..16383）后屏幕实际变亮；离线审计并根治了原 `ml_io_map(dispcc, 0x4000)` 越界映射（扩至 `0x10000`）与 `POLL_CFG_GDSCR` (`+4` bit 16) 安全门禁（`patches/kernel-0007`），全部 `workbench` 单测恢复 100% 通过。
3. **本机实时 FDT 1:1 复核零差异 & Phase 3 触控驱动已编译并过主机单测（H-112, H-113）**：
   - 从在线真机提取 `949,122 B` `/sys/firmware/fdt`，`boards.py compare` **33 项一致、0 差异**；证实 `touch_avdd_vreg` (`gpio114`) 属主芯片 TLMM (`phandle 0x27`)，并用 `tools/qupclocks.py` 对 Linux 主线 `gcc-sm8750.c` 将 `board.dts` `touch { }` 的 QUPv3 时钟修正为 SM8750 权威值 `<0x23140 0x23144 0x18004>` 与 `votes = <18..22>`。
   - 新增 `drivers/board/synaptics.c`（`patches/kernel-0008`：支持 `touchscreen=-1` 只读探测、`synaptics_steps=1..4`、GENI FIFO + `0xff` Mode-0 GPIO SPI 双模、零闪存写入 `GET_TOUCH_REPORT_CONFIG` 保留）及 6 场景 `workbench/touch_synaptics_test.c`，已通过 ASan/UBSan 主机单测与 XNU 12377 内核实编；**真机尚未实测，`board.dts` `features` 暂不列入 `touch-synaptics`**。

---

## 1. 基础设施与知识体系

| 项 | 状态 | 证据 / 文件 |
|---|---|---|
| 真机硬件档案与 FDT 取证 | 已完成验收 | [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md)、[`docs/HARDWARE_PROFILE.md`](docs/HARDWARE_PROFILE.md)（H-01..H-17, H-88） |
| 驱动审计矩阵与安全前置条件 | 已实现 | [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md) |
| 证据总台账与研究/决策记录 | 已实现 | [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md)、[`RESEARCH_LOG.md`](RESEARCH_LOG.md)、[`DECISIONS.md`](DECISIONS.md) |
| 设备包 `board.dts` + `soc.dtsi`（含 `tlmm=0x0f100000` 与 SM8750 `qup1_se0` 时钟修正） | 已完成验收 | `boards.py check` 通过；实时真机 FDT `compare` **33 项一致、0 差异**（H-86, H-112） |
| 顺序补丁栈（8 内核 + 6 引导） | **已编译（主机全套单测 + XNU 实编通过，H-113）** | `scripts/apply-patches.sh --check` 顺序校验全绿；`kernel-0007` 补齐 Phase 2，`kernel-0008` 补齐 Phase 3 `synaptics.c` |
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
| 按键 (`buttons-pmic`) & RTC (`spmi`) | **按键已通过设备测试（H-95..H-97）**；RTC 仍 `rtc=0` | v7 仲裁器 896 通道（`ARB_MAX_CHANNELS_V7`）；PON ch501 / GPIO6 ch618，三键 pressed+released 均有记录，1256 次读 0 失败 |
| 温控 (`thermal`) & DDR 带宽探查 (`ddr-rpmh`) | **thermal 已通过设备测试（H-102/H-104）**；`ddr-rpmh` 未验 | `thermal=1` 四路 TSENS 39–40 °C 稳态；`thermal=2` 已接管 SCMI 域（降档 step 待凉机复验）；`ddr=1` 未跑 |
| CPU 调频 (`cpufreq-scmi`) | **已通过设备测试（H-100/H-101）** | `scmi_perf_doorbell=2` 双字门铃；协议 4.0、2 域；`scmi_perf=2` 抬档后启动 35 s → 7.3 s |
| 触摸屏 (**Synaptics S3910P**, `synaptics,tcm-spi`) | **已编译（待真机测试，H-112/H-113）** | `qup1_se0` (`0xa80000`, `clocks=0x23140/0x23144/0x18004`, `votes=<18..22>`, `gpio32..35`) + `rst=161` + `irq=162` + `ldob12` + `avdd=TLMM gpio114`；`drivers/board/synaptics.c` 已通过 6 场景主机单测与 XNU 编译，下一步先跑只读 `touchscreen=-1` 与 `synaptics_steps=1..3` |
| UFS 4.0 存储 | 已实现（基址） | `0x1d84000`；Phase 4 只读校验，严禁写闪存 |
| USB (DWC3 + PMIC eUSB2 repeater) | 存在阻塞 | 裸机 `OpenDuet` 缺 SPMI+eUSB2 栈（D-02）；中后期评估本地 `Mu-Silicium` 原厂 DXE 调试底座 |
| GPU (**Adreno 830**, Gen8) | 未实现（旧血缘已证可行） | `soc.dtsi` 8 个寄存器块与 `zap=0x9b09a000` 已齐；Phase 5 参考 Linux 7.4 `a8xx` + `k90`/`dada` 分阶段移植 |
| 扬声器 (`CS35L43`×2) / 马达 (`PMIH010x`) / 无线 (`WCN7850`) | 未实现（连线已摸清） | 硬件矩阵与参考源已齐备（Phase 6） |
| ARM64e 原生 PAC & iOS 26 桌面用户态 | 存在阻塞（Phase 7） | 需移植 `dada` `HAS_STD_PAC` 并配合自备 IPSW（不阻塞 Phase 1–6 内核与驱动真机研发） |

---

## 4. 下一步操作清单（立即可执行）

1. **同步推送至 GitHub 分支并触发 `check.yml` + `kernel-macos.yml` 流水线**：
   - 将 `patches/kernel-0007..0008`、`patches/opencore-0006`、修正后的 `board.dts` 与六大知识库文档推送到 `haotian/phase1-shell-bringup`，验证 macOS CI 产出与 QEMU PID 1 门禁全绿。
2. **Phase 2 遗留安全复验（只读/低风险）**：
   - 复验 `kernel-0007` 修复 `dispcc` `0x10000` 映射 + `CFG_GDSCR (+4)` 后 `backlight=1` / `backlight=2` 真机表现；
   - 去掉 `rtc=0` 验证 PMK8550 RTC (`sysctl hw.rtc_seconds`)，并跑纯只读 `ddr=1` 核实 `cmd-db` 中 `MC4`/`SH5` BCM 资源名；
   - 凉机后复验 `thermal=2 th_trip=300 th_clear=280` 降档 step 动作（H-105）。
3. **Phase 3 真机触控分步 Bring-up（`Synaptics S3910P`）**：
   - 在临时测试构建中将 `"touch-synaptics"` 加入 `features`，先跑只读 **`touchscreen=-1`** 检查 `cmd-db ldob12`、GCC QUPv3 时钟与 `gpio32..35/114/161/162` 初始态；
   - 再按 `touchscreen=1 synaptics_steps=1` → `2` → `3`（读 `IDENTIFY` 确认 `"S3910P"` 应用固件与 GENI vs GPIO bit-bang 通道）→ `4`（`GET_TOUCH_REPORT_CONFIG`）→ `5`（`synaptics_trace=1` 真机手指坐标实测）逐步验收。
4. **Phase 4 → Phase 5 路线**：UFS 4.0 只读校验（严禁 `ufs_write`）→ Adreno 830 Gen8 分阶段移植（参考 `k90-port` `adreno8/` + Linux 7.4 `a8xx`，强制 `zap=0x9b09a000`）。
