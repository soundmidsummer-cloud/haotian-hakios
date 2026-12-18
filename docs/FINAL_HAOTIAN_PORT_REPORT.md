# FINAL_HAOTIAN_PORT_REPORT — 2026-12-16 轮次交付与真机状态

> 本报告是本轮（2026-12-16）在 `haotian/phase1-shell-bringup` 上的实际交付记录。**本轮没有完成任何新的真机测试**（设备在会话开头可见后从 adb 断开；本机 Windows 无 Xcode/iPhoneOS SDK/QEMU，无法本地重编 XNU）。凡未达真机验收标准的一律未标记为"已完成验收"。
>
> **续记（2026-12-16 晚，A-10）**：本轮提交已推送到远端分支（`09088a9`→`ab523bc`→`e078c89`→`7ccd995`）。`check` run `49750434149` 与 `kernel` run **`49750434097`** 均 **success**：真实 macOS CI 完成 72+7 补丁应用、`--static` 门禁、XNU arm64e 构建、loader、OpenDuet/OpenLaunchd/QEMU 冒烟、`build-manifest.json` 生成、`--built` 门禁并上传 artifact `haotian-kernel-7ccd995…`（含 manifest）。已下载该 artifact 并在本地复跑 `--built` 得到 PASS；关键 SHA256 记入 `EVIDENCE_LEDGER.md` A-10。过程中修掉两处门禁误判（`S3910` 仅注释出现→改 `synaptics: `；`OpenDuet.bin` 是扁平 `ARMd` 镜像非 PE）。**仍未做**：真机启动/触碰测试、gpu2-metal heap OOM 修复、触觉链路实证、蓝牙默认参数恢复。

## 1. 本轮实际完成

| 交付 | 位置 | 验证 |
|---|---|---|
| 精确检出目标分支并建立基线（HEAD `2990efb`、无 submodule、lock sha、sync 漂移、CI run 记录） | 本文档 §0、`docs/HAOTIAN_FULL_PORT_AUDIT.md` §0 | 命令实测 |
| 五份核心清单（A 已实现 / B 已编译未验 / C 真机验证 / D 失败回归未实现 / E 编译打包链） | `docs/HAOTIAN_FULL_PORT_AUDIT.md` §6 | 代码+证据逐条标注 |
| 最新上机视频全量分析（完整下载 627,570,636 B、199.8 s、抽帧+音轨 FFT、8 张截图入库） | `docs/DIAGNOSTIC_VIDEO_ANALYSIS.md` + `docs/assets/video-2026-12-16/` | A-01 |
| 震动全链路定位（10 层逐层证据、三种测试区分、下一步判定树） | `docs/HAPTICS_BRINGUP.md` | A-02 |
| 震动诊断补丁（HAL 插件打开 `/dev/hakios-haptic` 时打印成功/errno；tap `BUZZ_DUR`/mailbox 失败日志） | `patches/kernel-0073-haptics-audio-plugin-actuator-open-log.patch`、`patches/kernel-0074-haptics-cs40l26-tap-write-diagnostics.patch` | 0073 已随 CI artifact `7ccd995` 编译（A-10）；0074/0075 已随 `35feedb` 编译（A-11，内核含 `cs40l26: tap write failed`） |
| 补丁重号修复（`kernel-0071` 重号 → 后者改为 `0072`） | `patches/kernel-0072-boardgpu-answer-the-ntnl-tunnel-probe-quietly.patch` | `apply-patches.sh --check` 全绿 |
| 音频 fd 重试（用户态 HAL） | `patches/kernel-0075-audio-actuator-and-sink-retry.patch` | 已随 CI run `49760150013`（`35feedb`）与 74 补丁一起编译通过（A-11） |
| `build-manifest.json` 生成器 + 包装脚本 | `scripts/build_manifest.py`, `scripts/build-manifest.sh` | 本机生成成功；`--check`/`--numbering` 可用 |
| 构建完整性门禁（静态 + 构建后） | `scripts/verify-build-gates.sh` | `--static` PASS；`--built` 已对真实 artifact 复跑 PASS（A-10） |
| CI 修正：kernel 触发路径补齐、静态/后置门禁接入、manifest 生成+上传 | `.github/workflows/kernel-macos.yml`, `.github/workflows/check.yml` | 语法人工核对；`--static` 检查 workflow 必需字样通过 |
| 构建完整性/回归/子系统文档 | `docs/BUILD_INTEGRITY.md`, `docs/REGRESSION_MATRIX.md`, `docs/ALS_BRINGUP.md`, `docs/BATTERY_CHARGING_BRINGUP.md`, `docs/AUDIO_BRINGUP.md`, `docs/WIFI_BRINGUP.md`, `docs/MODEM_BRINGUP.md` | — |
| 基础文档同步更新（基线数字 72+7、新证据编号 A-01..A-09、新决策 D-15..D-17） | `README.md`, `PORT_STATUS.md`, `DRIVER_AUDIT.md`, `HARDWARE_MATRIX.md`, `EVIDENCE_LEDGER.md`, `RESEARCH_LOG.md`, `DECISIONS.md`, `BUILDING.md` | 见各文件修订段 |

## 2. 12 项目标功能实际完成情况（诚实状态）

| 功能 | 状态 | 本轮结论 |
|---|---|---|
| 震动 | **未完成验收**（内核就绪，用户态无 I/O 证据） | 视频证明 `cs40l26` 服务 + `AHSFirmwareReadyNotifier` 已启动且 `/dev/hakios-haptic` 存在；无 `opened by userland` / `the actuator plays:` / `tap` 日志；音轨无 130 Hz 蜂鸣。已加诊断日志待下轮判定断点在 VirtualAudio 路由 / haptic server / 属性缺失 / 无触觉事件 |
| 自动亮度 | **未启用/未验证** | 上游已有完整链路：`backlight.c` auto/lux + `ssc.c` QMI ambient_light + `inject.c` HID ALS + `libhakios-brightness`；haotian 缺 ADSP/SSC 板级启用与证据，见 `docs/ALS_BRINGUP.md` |
| 电池状态 | **未实现/未接线** | 上游通用 `BoardBattery`/`battery.c` 未对 haotian 启用，视频无相关参数/日志 |
| 充电 | **未实现** | 同上；写入充电寄存器前必须确认真实器件与安全条件 |
| 双扬声器外放 | **未实现/未验收** | 仅双 CS35L43 识别（H-133）；HAL 插件已加载并被查询属性（`srnd` 等缺失），无音频 I/O 日志；ADSP/LPAIF 出声未做 |
| Wi-Fi | **未实现** | 仅上游 WCN6750 通用代码；haotian WCN7861 需走 PCIe RC/MHI/固件；未起步 |
| 蓝牙 | **历史验收（H-138..H-141），最新默认镜像存在回归风险** | 验收记录在台账；但 `pack-darwin26-boot.sh` 默认 boot-args 不含 `bt=2 bt_peri=1`，视频启动也未启用 → H-141 成果不会自动出现，需恢复默认/专项回归 |
| 基带/SIM/蜂窝 | **未实现** | 无 haotian 证据、无启用日志；只读取证尚未开始 |
| 构建防漏编/可追溯 | **工具与门禁已就位并经真实 CI 验证（A-10，run `49750434097` success）** | 见 §1；同时发现并修复 G-01..G-03/G-07 等缺陷；真实产物 `build-manifest.json` 已产出并入库证据（SHA256 见 A-10） |
| 既有桌面不回归 | **存在已知回归阻塞** | 视频（`6ee9ace` 构建）显示：gpu2-metal 客户端 131,072 B 堆拒绝第二块 122×122 纹理（见 `docs/GPU_HEAP_BRINGUP.md`）、SpringBoard 被反复采样（无响应）、mobileactivationd signal 5、`fb_console_keep=1` 使 `show()` 不呈现用户态帧（屏上全程只有内核文本控制台；非 console 覆盖 UI）。A-12 未在真机复测；列为 Phase A 立即项 |
| 文档/证据维护 | **已更新** | 新增 A-00..A-09；H-* 编号保留给下一次真机测试（下一个可用 H-147） |

## 3. 关键证据（本轮新增编号，均为审计/视频/代码，不是新真机测试）

- **A-00** 全仓基线审计（`docs/HAOTIAN_FULL_PORT_AUDIT.md`）：分支 `haotian/phase1-shell-bringup` HEAD `2990efb`；72+7 补丁顺序应用通过；`upstream.lock` kernel common 已移至 `e0a081ab`；最新成功 kernel CI run `49694649749`（`6ee9ace`）；HEAD 未触发 kernel 构建；`boot.img` 哈希无记录。
- **A-01** 视频 `IMG_3299.MOV` 诊断（`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md`）：对应 `6ee9ace` 构建、`metal=1 cs35l43=5 fb_console_keep=1`；内核 haptics 服务与 notifier 已启动；无任何系统触觉/音频 I/O 日志；gpu2-metal heap OOM、SpringBoard 卡顿、mobileactivationd 崩溃；全程无 panic。
- **A-02** 触觉全链路审计与 `kernel-0073` 诊断补丁（`docs/HAPTICS_BRINGUP.md`）。
- **A-03** 构建完整性改造（`docs/BUILD_INTEGRITY.md`）：G-01..G-09；`build-manifest.json` schema 1；`--static` PASS。
- **A-04..A-08** 音频 / ALS / 电池充电 / Wi-Fi / 基带审计（各 `*_BRINGUP.md`）。
- **A-09** 回归矩阵现状（`docs/REGRESSION_MATRIX.md`）。

## 4. 下一步（按优先级，全部可在下一轮执行）

**Phase A（P0）**
1. ~~推送/触发 `kernel` 工作流构建 HEAD（含 `kernel-0070..0073`），检查 `--static`/`--built` 通过，保存 `out-artifacts/build-manifest.json`。~~ — **已完成（A-10：`kernel` run `49750434097`，commit `7ccd995`，success；`--static`/`--built` 通过并保存 `build-manifest.json`，摘要与 SHA256 记入 `EVIDENCE_LEDGER.md` A-10）**。
2. gpu2-metal 堆拒绝：按 `docs/GPU_HEAP_BRINGUP.md` 用 0003 诊断上机确认兜底是否成功及与 SpringBoard 采样的关系；复测 SpringBoard 可响应、桌面可见（用默认 `fb_console_keep=0` 重打包，即不加 `--extra-args fb_console_keep=1`；见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3）。
3. 用 `kernel-0073` 日志判定触觉断点并修复（VirtualAudio `AID8023` 文件、HAL 属性、haptic server 启动）。
4. 恢复蓝牙默认加载参数（`bt=2 bt_peri=1`）或提供专项回归镜像并重验 H-141。

**Phase B–D**：ALS 只读定位 → 电池/充电只读取证 → 双 CS35L43 出声 → Wi-Fi PCIe/MHI → 基带只读取证。详见各 `*_BRINGUP.md` 的分步判据。

## 5. 已知限制 / 未完成事项
- 本轮本机未能重编内核或运行 macOS host 单测（无工具链）；`kernel-0073` 与 CI 改动已由 CI run `49750434097` 真实编译验证（A-10）；`HakiosAudio` 产物已含 0073 字符串。
- 未能执行真机启动/刷写（设备在会话中从 adb 消失；且按红线只允许 RAM `fastboot boot`）；所有真机状态来自用户录像与仓库历史证据。
- 匿名 GitHub API 无法下载 Actions 日志/产物（403）；后续用仓库凭据通过认证 API 读取运行状态/日志与下载 artifact，完成 A-10 的真实产物核对（未在输出中暴露凭据）。
- `boot.img` 来源/SHA256 仍未自动化入库，需在下轮上机时按 `docs/BUILD_INTEGRITY.md` §6 补记。

## 6. Round-2：多智能体并行审计与修复（2026-12-16，A-11）

- **执行方式**：Harness 原生子 Agent——Round-1 并行 7 个只读审计（kernel / haptics / audio-power / sensor / wireless / modem / verifier）；Round-2 在 6 个独立 git worktree（`round2/{kernel,haptics,audio,sensor,wireless,modem}`）并行修复，Coordinator 合并，`verifier-r2` 独立复核（结论 PASS WITH FIXES，仅文档级，已在 `35feedb` 修正）。
- **代码/脚本修复**：`kernel-0074`（CS40L26 tap `BUZZ_DUR`/mailbox 失败诊断日志）；`kernel-0075`（Actuator/Speaker 设备 fd 失败后在 `start_io` 重试，I/O 线程不打开设备）；`verify-build-gates.sh` 加固（workflow SHA 对账、0073 字面量、darwin26 SHA256SUMS/映射、loader acoustic-id、ARMd 4 KiB 对齐、失败路径 annotation）；`pack-darwin26-boot.sh` 在 `--fw-dir` 含 5 个 BT 固件时自动追加 `bt=2 bt_peri=1`（`--bt/--no-bt` 可覆盖）；`fetch-ci-and-pack.sh` 将 `fw-bt` 合并进 `/fw`。
- **文档更正**：`ALS_BRINGUP.md` 重写（上游已有 ALS→自动亮度链路；haotian 缺 ADSP/SSC 启用与证据）；`MODEM_BRINGUP.md` 重写（`mpss.c` 为 SM7325 专用且被门禁挡住；RMTFS 写回红线；k90 SM8750 方法）；`WIFI_BRINGUP.md`/`AUDIO_BRINGUP.md`/`BATTERY_CHARGING_BRINGUP.md`/`REGRESSION_MATRIX.md`/`HAPTICS_BRINGUP.md` 修正；诊断视频 01 帧替换为真实 7.0 s 帧；补丁计数统一为 74+7。
- **真实 CI 验证**：`kernel` run `49760150013`（commit `35feedb`，74 补丁）**success**；`check` run `49760150048` success；artifact `16981771782`（`kernel=14a18722…`、`HakiosAudio=8642700d…`、manifest `1f054ea5…`）本地 `--built` PASS。第一次尝试失败于外部 SDK 下载（非代码），重跑曾因 macOS runner 容量被取消，最终一次通过。
- **仍未做**：任何真机测试；gpu2-metal 堆 OOM/SpringBoard 卡顿修复；`haptic_check` 工具；`boot.img` SHA256 落盘；基带只读门禁建议。

## 7. A-12 轮次：桌面稳定性、触觉事件与震动闭环（2026-12-16，A-12）

> 执行方式：5 个 Harness 原生 subagent 并行（Round-1 只读审计：GPU / 帧缓冲 / 触觉 / 构建打包 / 独立复核；Round-2 独立 worktree 修复：`wt/a12-{gpu,fb,haptics,build}`；Round-3 独立复核），协调者合并与回归。**本轮无真机测试**（无 adb 设备、本机无 macOS；未新增 `H-*`，下一条为 H-147）。

### 7.1 实际完成（有代码 + 本地/CI 证据）

| 项 | 交付物 | 证据 |
|---|---|---|
| GPU 堆拒绝根因 + 诊断 | `docs/GPU_HEAP_BRINGUP.md`；`patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch`（仅诊断）；`scripts/build-gpu2-metal.sh` 套用；`gpu2-metal-macos.yml` 增 `patches/gpu2/*.patch` 触发 | 根因：客户端 131,072 B 堆（2×65,536）放不下第二块 69,632 B 纹理；查询与分配同为 69,632@4096；dada 前端拒绝后有独立纹理兜底；非硬编码 128 KiB、非 BoardGPU 限制；**未建 0004**。0003 已由 `gpu2-metal` CI run `49941828204`（macOS arm64，artifact `17066535929`）编译进 `HakiosMetal`（sha256 `5c9c2c14…`，产物含全部 0003 格式串）；**未上机** |
| 帧缓冲控制台 / SpringBoard | `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`；`pack-darwin26-boot.sh --fb-console-keep 0|1`（默认 0） | `fb_console_keep` 默认 0、视频的 `=1` 来自 `--extra-args`；`keep=1` 时 `show()` 跳过绘制/翻转、不呈现用户态帧；`keep=0` 在首帧/首次 show 释放控制台且不覆盖 SpringBoard；视频 swap #1200@120 s/#4000@180 s/#4900@195 s；A/B 协议见文档 §3 |
| 触觉独立测试工具 | `tools/haptic_check.c`（`tap`/`hold [MS]`/`seq [N]`，≤5 脉冲/≤3 s，无 ioctl/新寄存器）；`kernel-macos.yml` 构建 `$OUT/haptic_check` + `$D26/haptic_check`（签名）+ `root.img:/sbin/haptic_check` + SHA256SUMS/上传；`pack-darwin26-boot.sh` 装进 Darwin 树 `bin/haptic_check`；`fetch-ci-and-pack.sh` 回填 `/sbin/haptic_check` | CI run `49772375219`（及 `49776335958`）编译通过；artifact 中顶层 `haptic_check` `7cd2384c…`（33,144 B，未签名；`root.img:/sbin/haptic_check`）、`darwin26-arm64e/haptic_check` `f36c325a…`（52,080 B，ad-hoc 签名）；verifier 本机交叉编译 arm64e 汇编 0 warning、无外部符号 |
| 触觉驱动错误可见性 | `patches/kernel-0076-haptics-driver-error-visibility.patch`（buzz 失败日志、`cs40_haptic_open/write` 死驱动 ENXIO、0<peak≤64 日志、HAL 写失败日志）；`docs/HAPTICS_BRINGUP.md` §7（6 层判读表） | 75 补丁顺序应用（tree `0f871cdd…`）；CI 编译通过，内核含 `cs40l26: vibration write failed` / `actuator waveform below threshold`，HakiosAudio 含 `actuator write failed` |
| `boot.img` SHA256 自动记录 | `scripts/pack_record.py`（`<img>.sha256` + `<img>.build.json` schema 1）；`pack-darwin26-boot.sh` / `fetch-ci-and-pack.sh` / `boot-now.sh` 挂钩；`verify-build-gates.sh --pack DIR`；`check.yml` selftest（22 项）；`docs/BUILD_INTEGRITY.md`、`BUILDING.md` | 本地 `pack_record.py selftest` 22/22；对真实 run `49772375219` manifest 夹具 `--pack` PASS、破坏镜像 → FAIL；`boot-now.sh` 未记录/不匹配拒绝；真实 macOS 打包流程未跑 |
| 门禁/CI | `verify-build-gates.sh` 增 0074/0076/haptic_check 断言；`check.yml` 增 selftest；`kernel-macos.yml` 构建 haptic_check | `check` run `49772376670` success；`kernel` run **`49772375219`**（HEAD `0953915`，75+7 补丁）success；artifact `16987053813`（8,460,515 B，manifest sha256 `30bde134…`、kernel `71aa5e6f…`、loader `fa280676…`、OpenDuet `f7c1d1f4…`、launchd `7a98ad7d…`、root `a77c94d6…`、HakiosAudio `ce2973f4…`、顶层 haptic_check `7cd2384c…` / d26 haptic_check `f36c325a…`）；本地 `--built` PASS；随后 HEAD `6c47f39` 的 kernel run `49776335958` 亦 success（artifact `16987868158`，manifest `c1e7b5bf…`，kernel `1cae9a4f…`） |
| 文档更正 | 修正"BoardGPU 128 KiB 上限/确定性 bug"与"文本控制台覆盖/盖住 UI/SpringBoard 未渲染"两类误判（DIAG/DRIVER_AUDIT/HAOTIAN/FINAL/ALS/RESEARCH/REGRESSION/EVIDENCE_LEDGER/PORT_STATUS/HARDWARE_MATRIX）；补丁计数统一 75+7=82 | verifier Round-3 结论 **PASS WITH FIXES（仅文档）**，修正已落地 |

### 7.2 未完成（无真机证据，不得标为已验收）

- **桌面稳定性/交互**：无真机；默认 `fb_console_keep=0` 重打包后的 A/B（是否出现 SpringBoard 画面、是否可交互）未测；SpringBoard 被反复采样与 gpu2 堆拒绝的因果未证。
- **GPU**：`0003` 已由 `gpu2-metal` run `49941828204` 在 macOS arm64 编译并核对产物（A-12.1）；仍需用含 0003 的 bundle 上机看 `optimized=`/`heap created`/`heap fallback ok|failed`、确认 SpringBoard 是否拿到兜底纹理。
- **触觉**：`haptic_check` 真机运行（级别 B）与系统触觉（级别 C：键盘/开关/长按、冷启动）均未做；**震动功能未完成验收**。
- **boot.img 指纹**：两条打包流在真实 macOS 上落盘 `boot.img.sha256`/`boot.img.build.json` 未实跑；下次上机须记录 SHA256 + 源码 commit + CI run id。
- **既有功能回归**：本轮无真机测试；桌面/显示/触控/蓝牙的回归确认只能在下次上机完成（蓝牙默认 `bt=2 bt_peri=1` 的自动追加逻辑仍在，本轮未改未测）。
- 自动亮度、外放音频、电池/充电、Wi-Fi、基带：自 A-11 起无变化（见各专项 bringup 文档）。

## 8. A-12.1 轮次：真机验证准备与遗留收敛（2026-12-17，A-12.1）

- 3 个独立子 Agent（`a121-gpu` / `a121-haptics` / `a121-device`）+ 合并前独立复核 `a121-verifier`（**PASS WITH FIXES，仅文档**）；合并 `e6af4cc`/`a0183a7`/`50c4588`，修正 `faff106`。证据 **A-12.1.1–A-12.1.7**；**无真机、无 H-147**。
- **GPU 0003 已真实编译**：`gpu2-metal` run `49941828204`（HEAD `6c47f39`）success；artifact `17066535929`；`HakiosMetal` `5c9c2c14…`（19,437,968 B）含 0003 全部格式串；**未上机**。前期两次 run 取消为 runner 容量（非代码）。
- **HAPTICS_BRINGUP.md**：清除 A-11 遗留口径，统一控制台事实；新增"写 PASS ≠ 物理振动 PASS"规则、H-147 完整判读表（§7.6：Step 0 / L1–L6 / haptic_check 输出与退出码 / P1→P2→P3）、§7.7 状态；区分顶层 `haptic_check` `7cd2384c…`（33,144 B，未签名）与 d26 `f36c325a…`（52,080 B，签名）。
- **A12_1_DEVICE_TEST_RUNBOOK.md**（新，384 行）：基于 run `49776335958` artifact `16987868158`（manifest `c1e7b5bf…`、kernel `1cae9a4f…`）与 `--pack` 夹具验证；含镜像/源码/artifact 绑定验收、仅 RAM `fastboot boot` 安全流程、10 步真机清单、触觉级别 B/C 记录模板（H-147/H-148 留空）、清理回滚。真实 macOS 打包的 `boot.img*` 仍不存在。
- **CI（HEAD `faff106`）**：`check` `49946021676` success；`kernel` `49946021651` success；artifact `17067990808`（8,460,524 B，digest `sha256:4ad2e3e8…`，manifest `e972796b…`，head `faff106` clean，82 补丁，kernel `1adb5b41…`）；本地 `--built work/tmp/art6/x` **PASS**。
- **仍未做**：任何真机测试（无 adb 设备）、H-147、级别 B/C 验收、真实 macOS 打包记录、0003 上机日志、默认 keep=0 桌面 A/B、蓝牙回归。下一次上机按 `docs/A12_1_DEVICE_TEST_RUNBOOK.md` 执行并记录。


## 9. a12.8 轮次（2026-12-18，证据 A-13）—— 冷启动着色器缓存、开机温控宽限、后台编译 QoS、5 分钟 diag

- 背景：用户复核视频 100–115 s 判定系统卡住（非熄屏）：多服务 `memorystatus ... stuck process`、SpringBoard 等 XPC、`scmi-gov` dom1 busy 95%、93–95 °C `held back 2~3 of 13`、GPU 正常；推断为冷缓存全量编译 + 过热压频（未真机验证）。
- 改动（提交 `f3d4447`，80 kernel + 7 opencore = 87 补丁；另 `patches/annibale/0001,0002`、`patches/gpu2/0003,0004`）：
  - `kernel-0081`：`th_boot_grace`（默认 180 s，trip/clear 850/780→1000/970，critical 1020 不变）+ `diag=1` 5 分钟采样（temp/step/gpu/swap/grace/scmi busy，结束 `swaps X -> Y`）+ `init.c` 补 `annibale-nircache`/`annibale-pipeharvest`；导出 `hakios_thermal_status`/`hakios_scmi_perf_status`/`hakios_fb_swaps_shown`。
  - `patches/annibale/0001,0002`：prewarm 线程与 Mesa ir3 compile-queue 线程 `QOS_CLASS_BACKGROUND`（draw steal 保留），`build-annibale-metal.sh` 套用并 grep 验证。
  - `pack-darwin26-boot.sh --shader-cache-dir`（stage `etc/hakios-varcache` + var.skel `d`/`f` 行，默认 `work/haotian-shader-cache`，上限 32 MiB）与 `--diag`（`diag=1 diag_sec=300 diag_period_ms=5000 tl_console=1`，默认 `fb_console_keep=1`）；`collect-annibale-cache.sh`；`pack_record.py` `shader_cache` 记录（selftest 30/30）；新门禁见 `docs/BUILD_INTEGRITY.md` §10。
  - shellcheck：`build-annibale-metal.sh` `-Dgallium-drivers=softpipe,freedreno` 加引号（SC2054，修复 `check` run `50068430802` 的失败）。
- CI（`f3d4447`）：`check` `50218839009` success；`kernel` `50218838966` success（artifact `17191658702`，8,466,388 B，manifest `f6c02ea4…`，head clean，kernel `3af7b5da…`，init `3035c60f…`），本地 `--built work/tmp/art7` **PASS**；`annibale-metal` `50218839072` success（artifact `17192457215`，`AnnibaleMetal` `75b833f3…` 含 `annibale-pipeharvest`）；`pack-darwin26-macos` `50218838989` 因默认 kernel_run_id 指旧产物被新门禁拒绝（默认已更新为 `50218838966`，重跑见 EVIDENCE_LEDGER 注记）。本地夹具打包 + `pack_record verify` + `--pack` **PASS**。
- 仍未做：**无真实缓存文件样本**、**无真机测试**、无 H-147；K90 harvest 跨设备复用、温控宽限/后台 QoS/diag 的实际效果、a12.8 镜像的桌面/触控/蓝牙回归均待下一次 RAM 启动真机验证（步骤见 `docs/A12_8_SHADER_CACHE_BOOT_DIAG.md` §5）。

## 10. A-14 轮次：OpenDuet USB2 设备栈（2026-12-18，`opencore-0008`）

- 触发：用户「把 USB 修复了」，解除 A-13.8 缓存取回的 OpenDuet 无 USB 阻塞（H-48/H-62/H-64、D-02 → D-26）。
- 实现：`Platform/OpenDuet/DuetUsbHw.c`（SPMI v7 → PMIH010x eUSB2 中继器 → M31 eUSB2 PHY → DWC3 HS 核心/事件环）+ `DuetUsbGadget.c`（EP0 控制 + bulk 0x01/0x81 + `HAKIOS_USB_DEVICE_GUID` 协议）+ `OpenDuet.c`（DTB 解析、UEFI 协议注册表、启动 loader 前发布协议）；`patches/opencore-0008-opendu-usb-device-stack.patch`（80 kernel + 8 opencore = 88 补丁）。
- 验证：本机 clang（CI flags + `-Werror`）编译 OpenDuet 通过并本地链接扁平镜像；`tools/duet_usb_selftest.c` + `scripts/test-duet-usb.sh` 主机自测（本机 wasm32+node 实跑）PASS，覆盖枚举/控制/批量/STALL/HALT/reset/disconnect；`--static` §4b PASS；`apply-patches --check` 88 补丁 PASS；CI 见 `EVIDENCE_LEDGER.md` A-14。
- 仍无真机：未运行 `fastboot boot` / resident loader / `export-haotian-cache.sh`；无 H-147。下一次仅 RAM 上机按 `docs/USB_DEVICE_STACK.md` §6，失败读 loader 屏幕 `usb: start failed 800000000000010<stage>`（阶段表 §4）。
  - **A-15 / H-147 补记（2026-12-18）**：其后真机以 adb 连接并完成**只读取证**（DTB/iomem/sysfs），确认全部 USB 硬件常量并修复 `qcom,param-override-seq` 容量（见 `docs/USB_DEVICE_STACK.md` §2.1、`EVIDENCE_LEDGER.md` H-147 / A-15）；这**不是** RAM 启动或 USB 枚举验收，真机日志改从 **H-148** 起记。
