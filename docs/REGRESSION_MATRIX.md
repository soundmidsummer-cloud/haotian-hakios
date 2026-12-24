# REGRESSION_MATRIX — 既有成果保护矩阵

> 每次合入新功能后逐项打勾；任一项从 `PASS` 变 `FAIL/UNKNOWN` 必须先恢复再继续叠加功能。
> 编号沿用证据台账；本次(2026-12-16)状态来自视频 A-01 与代码审计 A-00，不代表新一轮真机测试。

| 保护项 | 关键实现/补丁 | 历史验收证据 | 默认真机启动参数是否包含 | 2026-12-16 当前判读 | 本轮复核动作 |
|---|---|---|---|---|---|
| OpenDuet（四色/`PLATFORM HAOTIAN`/`0xFC800000`） | opencore-0001..0007 | H-35, H-47, H-79 | 是（OpenDuet.bin 每次打包） | 未在本轮重验（设备断开） | Phase A 首启看 `PLATFORM HAOTIAN` |
| loader.efi（`0xB9000000`、8 核 MPIDR、arm64e PAC） | kernel-0003, 0037 | H-81, H-142 | 是 | 未重验；`--built` 门禁将校验 `loader.efi` 存在/MZ 与 `acoustic_id=8023` | 新 CI 产物过 `--built` |
| XNU 12377（`arm64e`） | kernel-0037, 0039 | H-142, H-145 | `XNU_ARCH=arm64e` | 视频运行中的是 arm64e 构建（`6ee9ace`） | 每次 kernel 构建校验 Mach-O arm64e + `__pac_keys` |
| OpenLaunchd / PID 1 | init/*, `mkxpc.c` | H-90, H-93 | `mkxpc` 存在即启用 | 视频看到 `process 1, started as /sbin/launchd` | 不破坏 rc/inject 顺序 |
| iOS 26 桌面（SpringBoard/backboardd） | inject dylibs + gpu2-metal | H-83..H-85（旧血缘）；Phase 8 日志 | 是（`darwin26-arm64e`） | **部分回归**：进程存活、swap 持续被内核接收（180 s `#4000`、195 s `#4900`），但录制用了 `fb_console_keep=1`、用户态帧未被呈现；gpu2-metal 堆拒绝（客户端 131,072 B 堆；见 `docs/GPU_HEAP_BRINGUP.md`）、SpringBoard 被采样、mobileactivationd signal 5（旧包注入） | 用含 0003 诊断的 gpu2 bundle 与默认 `fb_console_keep=0` 上机复测；确认 `libhakios-mad` 不再注入 |
| ARM64e PAC | kernel-0037, 0039, `pac_check` | H-142 | 是 | 代码未动 | 复跑 `/sbin/pac_check` 两轮 |
| 8 核 SMP | kernel-0003, 0037 | H-94, H-142 | `cpus=8` | boot-args 含 `cpus=8` | 看 `8 processors running` |
| GPU / `HakiosGPU` / OLED 渲染 / DCVS / HWSCHED | kernel-0009..0016, 0038, 0040, 0041, 0045 | H-119..H-128, H-143..H-146 | `adreno8=14 adreno8_preempt=1 metal=1` | 视频中 `HakiosGPU` 有提交统计（6–292 次/5 s，按阶段）且无 fault | 复跑 `gpu_check`/`gpu_render`（若打包进镜像） |
| 显示 1440×3200 | MiniIOMobileFramebuffer + dpu | H-93, H-144 | `dpu_flip=1 dpu_scale=1` | 视频经 `--extra-args` 加了 `fb_console_keep=1`，`show()` 跳过绘制/翻转、画面只有内核文本控制台，无法看画面 | 用默认（`fb_console_keep=0`）重打包后目视，协议见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3 |
| 背光 | kernel-0007/0067/0068, `backlight=2` | H-110, H-114 | 是 | 视频 7 s 有 `backlight: dcs ... 15..16383` | 修改亮度确认屏幕变化 |
| 触控 | kernel-0008, `touchscreen=1` | H-115..H-117 | 是 | 视频参数含 `touchscreen=1`；无人触控 | 手动滑动/多指 |
| 按键 | `buttons=1` | H-97 | 是 | boot-args 含 `buttons=1` | 按键日志 pressed/released |
| RTC | `rtc` 默认 | H-118 | 是 | 画面未见但未见 `rtc=0` | `sysctl hw.rtc_seconds` 递增 |
| UFS 只读 | kernel-0017..0027, 0042, 0044, 0059 | H-129..H-132 | `ufs_probe=4 root_apfs=ufs_darwin` | 视频 6 s UFS 读通/`ufs_darwin READY` | 根卷成功挂载 `/dev/ufs_darwin2` |
| 系统应用（设置/电话） | Phase 8 注入修复 | 用户口述已解决；未在 H-台账 | — | 视频无法确认 | 桌面可交互后复测 |
| 蓝牙 6.0（H-138..H-141） | kernel-0031..0036, `bt=2 bt_peri=1`；`pack-darwin26-boot.sh` 自动追加 / `--bt` / `--no-bt`；`fetch-ci-and-pack.sh` 把 `fw-bt` 并入 `/fw` | H-141（显式 `bt=2 bt_peri=1`） | **条件包含**：`--fw-dir` 顶层同时含 `brhperifw20.tlv`/`brhperinv20.bin`/`tmel_peach_20.elf`/`brhbtfw20.tlv`/`brhbtnv20.bin` 且 `--extra-args` 无 `bt=` 时自动追加；`--bt` 强制、`--no-bt` 关闭；OpenCore 路径由 `fw-bt` 合并进 `/fw` | 脚本已修，**H-141 本次未重跑**，仍无新真机数据（2026-12-16 唯一验收证据仍是 H-141 旧记录） | 用含 5 个固件的新镜像重验 `post-FW HCI_Reset` / live BD_ADDR / `BoardBluetooth`；核对 `bt_uart.c` 写死的 `02:87:50:15:00:01` 与 loader identity address 是否一致 |
| CS35L43 识别 | kernel-0028, `cs35l43=5` 或 2/3 | H-133 | 是（`cs35l43=5` 内含） | 内核服务激活（视频） | 修音频后复验 DEVID |
| CS40L26 硬件振动 | kernel-0029/0030；`cs35l43=4` 测试 | H-134..H-137 | 驱动程序已加载但测试模式不跑 | **系统级未验收**（A-01 无用户态 I/O） | 按 `HAPTICS_BRINGUP.md` §4 |
| 热控/SCMI | kernel-0067 等 | H-100..H-105, H-117 | `scmi_perf=2 thermal=2` | 视频见 SCMI fast channel、thermal 读数（峰值 93.8 °C 回落） | 观察稳态温度 |
| 系统稳定性 | — | — | — | 视频 200 s 无 panic/看门狗复位 | 长稳测试 |

## 回归门禁（每次上机必须记录）
1. CI：`apply-patches --check` + `verify-build-gates.sh --static` +（macOS 构建后）`--built`；
2. 启动：`PLATFORM HAOTIAN` → `8 processors running` → `root_apfs` 挂载 → PID1 → SpringBoard 可交互；
3. 既有硬件回归：触控/背光/按键/RTC/UFS/GPU/温控 各 1 项冒烟日志；
4. 新功能专项：对应 `docs/*_BRINGUP.md` 的必查日志与物理现象；
5. 记录 `boot.img` SHA256 + `build-manifest.json` 摘要 + 视频/截图编号。

---

## A-12 增量（2026-12-16；均未真机复测，本轮无 H-* 新增）

| 项 | A-12 变更/证据 | 当前判读 | 上机复核动作 |
|---|---|---|---|
| GPU gpu2-metal 堆 | `patches/gpu2/0003` 纯诊断（`docs/GPU_HEAP_BRINGUP.md`）；根因更正为客户端 131,072 B 堆 vs 69,632 B/纹理（查询==分配 69,632@4096），拒绝后有独立纹理兜底；**0003 已由 gpu2 run `49941828204` 编译进 `HakiosMetal` `5c9c2c14…`（artifact `17066535929`）** | **已定位且诊断已编译；是否影响桌面未证（未上机）** | 用含 0003 的 gpu2 bundle（`--gpu2-dir`）打包；查 `optimized=`、`heap created`、`heap fallback ok/failed`；确认 SpringBoard 是否拿到纹理 |
| SpringBoard / 桌面 | 视频的 `fb_console_keep=1` 使 `show()` 不呈现用户态帧；swap 持续（#1200@120 s、#4000@180 s、#4900@195 s）；默认 `keep=0`（`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`） | **部分证据；桌面可交互未证**（本轮无设备） | 默认（keep=0）重打包（可 `--metal 1`），录屏判读 ①②③④；若仍不可用先查 DPU 呈现 vs 用户态卡死 |
| 显示 1440×3200 / 控制台 | `--fb-console-keep 0|1` 已实装（默认 0；`--extra-args` 已含 `fb_console_keep=` 时不重复）；控制台释放发生在首帧绘制/翻转之前，不覆盖 SpringBoard | **已实现（CLI/semantics 经 verifier harness 验证）；真机未测** | 按 A/B 协议各录一次屏；确认 B 组首帧后出现用户态画面 |
| CS40L26 系统触觉 | `tools/haptic_check.c` + `kernel-0076`（buzz 失败日志、ENXIO、阈值日志、HAL 写失败日志）已随 CI run `49772375219`（0953915）与 `49776335958`（6c47f39）编译/打包（`docs/HAPTICS_BRINGUP.md` §7；A-12.1 判读表 §7.6/§7.7） | **系统级未验收**；底层 PCM→马达路径有工具可独立验证（级别 B） | 原始 artifact `root.img` 启动 OpenLaunchd → `run /sbin/haptic_check tap` / `seq 3` / `hold 300`；再查桌面 `actuator opened` / `the plays` / `tap N` / `vibration N` |
| 构建可追溯 | `pack_record.py` + `pack-darwin26-boot.sh` / `fetch-ci-and-pack.sh` / `boot-now.sh` + `verify-build-gates.sh --pack`；`check.yml` selftest | **已实现并在本地夹具验证；真实 macOS 打包未跑** | 下次打包记录 `boot.img.sha256` / `boot.img.build.json`，`sha256sum -c` 并写入上机台账 |
| 既有功能回归（桌面/显示/触控/蓝牙） | 本轮无真机测试；CI QEMU 冒烟通过（75 补丁、loader、`--built` 通过）；蓝牙本轮未改未测（默认参数风险仍在，见上表） | **未确认（无真机证据）** | 上机后按上表各做 1 项冒烟并记录 H-147+ |
| 补丁栈 / 门禁 | 75 内核 + 7 opencore；`--static` PASS；`--built art4/art5` PASS；`gpu2-metal` run `49941828204` success（0003 编译入 bundle）；早期两次取消属 runner 容量 | **已实现并 CI 验证** | 后续每次补丁/脚本改动仍需 `--static` + `--built` + 新 artifact 复核 |


---

## A-13（a12.8）增量（2026-12-18；均未真机复测，无 H-* 新增）

| 项 | A-13 变更/证据 | 当前判读 | 上机复核动作 |
|---|---|---|---|
| 冷启动 CPU 饥饿 / 系统卡住 | 视频 100–115 s 复核：多服务 stuck、SpringBoard 等 XPC、dom1 busy 95%、93–95 °C held back 2~3/13、GPU 正常；`kernel-0081` 开机 180 s 温控宽限（trip/clear 1000/970，critical 1020 不变）+ `patches/annibale/0001,0002` 后台 QoS（prewarm / ir3 compile queue） | **已实现并编译（kernel `3af7b5da…`、`AnnibaleMetal` `75b833f3…`）；真机未测** | a12.8 镜像 RAM 启动录 5+ 分钟：看 `thermal: boot grace 180 s`、grace 内 `held back` 回落、`diag` 行；按 slow vs stuck 判读表 |
| 着色器缓存跨开机 | `pack-darwin26-boot.sh --shader-cache-dir` + `var.skel f` 行 + `collect-annibale-cache.sh` + `pack_record.shader_cache`；`kernel-0081` init 补两目录 | **机制/夹具已验证（3 文件 126 B、var.skel 7099 B/119 行、`--pack` PASS）；无真实缓存文件、未上机** | 采集 K90/haotian 的 `/private/var/db/annibale-*` → `collect` → 打包；上机看 `diag` swap/`stuck` 是否改善与 `annibale-pipeharvest` 是否被读取 |
| 5 分钟 diag 版 | `diag=1`（300 s / 5 s）内核采样 `diag: t=… temp=… step=… gpu=… swap=… grace=… scmi0=…` + 结束 `swaps X -> Y`；`--diag` 预设 `fb_console_keep=1` | **已实现并编译（kernel `3af7b5da…`）；未上机** | `--diag` 打包 RAM 启动录像 5 分 30 秒；读 `diag` 行判 slow/stuck（不用于判 UI） |
| CI shellcheck | `build-annibale-metal.sh` 逗号数组元素加引号；`--static` 防回归 | **已修复（`check` `50218839009` success）** | 保持 `shellcheck -S warning` 绿 |
| 既有功能回归（桌面/显示/触控/蓝牙/触觉） | 本轮未改 UI/触控/蓝牙/触觉路径；`kernel-0081` 增 `diag`/thermal grace/init 目录；`AnnibaleMetal` 重新编译（QoS 补丁） | **未确认（无真机证据）** | 上机按既有矩阵冒烟；确认 87 补丁 QEMU 冒烟与 `--built` 新产物 PASS（已 PASS） |
| 补丁栈 / 门禁 | 80 内核 + 7 opencore；`--static` PASS；`--built art7` PASS；`check`/`kernel`/`annibale-metal` success | **已实现并 CI 验证** | `pack-darwin26-macos` 默认 run id 已更新为 `50218838966`，重跑结果记录于 EVIDENCE_LEDGER |

---

## A-14（OpenDuet USB2 设备栈，`opencore-0008`）增量（2026-12-18；未上机，无 H-* 新增）

| 项 | A-14 变更/证据 | 当前判读 | 上机复核动作 |
|---|---|---|---|
| OpenDuet USB 设备栈 | 新增 `DuetUsbHw.c` + `DuetUsbGadget.c`、`OpenDuet.c` DTB 解析 + 协议注册表 + `usb_duet_register()`；`patches/opencore-0008` | **已实现/已编译/主机自测 + CI 通过（`docs/USB_DEVICE_STACK.md`）；真机未测** | 含 `opencore-0008` 镜像 RAM `fastboot boot`：先看启动链/桌面/触控/蓝牙无回归，再看 resident loader `fastboot devices`；失败读 `usb: start failed 800000000000010<stage>`（§4 表） |
| A-13.8 缓存导出链路 | 取回步骤（resident loader USB fastboot）不再缺 OpenDuet USB 栈 | **前序步骤 mock/夹具通过；真机整链未测（无 H-147）** | 成功后按 `docs/A13_HAOTIAN_CACHE_EXPORT.md` §3 跑 `export-haotian-cache.sh` → collect → `--shader-cache-dir` |
| 启动链回归（QEMU/真机） | OpenDuet 新增协议注册表与 DTB 属性匹配；QEMU（无 dwc3 节点）不走 USB 初始化 | **QEMU 冒烟由 CI `kernel` 每 push 执行（结果见 EVIDENCE_LEDGER A-14）；真机启动链未确认** | 真机首次启动对比 `loader.efi` 屏幕/桌面流程与既有证据 |
| 补丁栈 / 门禁 | 80 内核 + 8 opencore = 88；`--static` 增 §4b；`check.yml` 增 `scripts/test-duet-usb.sh` 主机自测 | **已实现并本地/CI 验证** | 保持 `apply-patches --check`、`--static`、`--built` 全绿 |
