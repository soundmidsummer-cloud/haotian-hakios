# REGRESSION_MATRIX — 既有成果保护矩阵

> 每次合入新功能后逐项打勾；任一项从 `PASS` 变 `FAIL/UNKNOWN` 必须先恢复再继续叠加功能。
> 编号沿用证据台账；本次(2026-12-16)状态来自视频 A-01 与代码审计 A-00，不代表新一轮真机测试。

| 保护项 | 关键实现/补丁 | 历史验收证据 | 默认真机启动参数是否包含 | 2026-12-16 当前判读 | 本轮复核动作 |
|---|---|---|---|---|---|
| OpenDuet（四色/`PLATFORM HAOTIAN`/`0xFC800000`） | opencore-0001..0007 | H-35, H-47, H-79 | 是（OpenDuet.bin 每次打包） | 未在本轮重验（设备断开） | Phase A 首启看 `PLATFORM HAOTIAN` |
| loader.efi（`0xB9000000`、8 核 MPIDR、arm64e PAC） | kernel-0003, 0037 | H-81, H-142 | 是 | 未重验；`--built` 门禁将校验 `loader.efi` 存在/MZ 与 `acoustic_id=8023` | 新 CI 产物过 `--built` |
| XNU 12377（`arm64e`） | kernel-0037, 0039 | H-142, H-145 | `XNU_ARCH=arm64e` | 视频运行中的是 arm64e 构建（`6ee9ace`） | 每次 kernel 构建校验 Mach-O arm64e + `__pac_keys` |
| OpenLaunchd / PID 1 | init/*, `mkxpc.c` | H-90, H-93 | `mkxpc` 存在即启用 | 视频看到 `process 1, started as /sbin/launchd` | 不破坏 rc/inject 顺序 |
| iOS 26 桌面（SpringBoard/backboardd） | inject dylibs + gpu2-metal | H-83..H-85（旧血缘）；Phase 8 日志 | 是（`darwin26-arm64e`） | **部分回归**：进程存活；gpu2-metal heap OOM、SpringBoard 被采样、mobileactivationd signal 5（旧包注入） | Phase A 首修 heap OOM；确认 `libhakios-mad` 不再注入 |
| ARM64e PAC | kernel-0037, 0039, `pac_check` | H-142 | 是 | 代码未动 | 复跑 `/sbin/pac_check` 两轮 |
| 8 核 SMP | kernel-0003, 0037 | H-94, H-142 | `cpus=8` | boot-args 含 `cpus=8` | 看 `8 processors running` |
| GPU / `HakiosGPU` / OLED 渲染 / DCVS / HWSCHED | kernel-0009..0016, 0038, 0040, 0041, 0045 | H-119..H-128, H-143..H-146 | `adreno8=14 adreno8_preempt=1 metal=1` | 视频中 `HakiosGPU` 有提交统计（6–292 次/5 s，按阶段）且无 fault | 复跑 `gpu_check`/`gpu_render`（若打包进镜像） |
| 显示 1440×3200 | MiniIOMobileFramebuffer + dpu | H-93, H-144 | `dpu_flip=1 dpu_scale=1` | 视频被文本控制台覆盖，无法看画面 | 关 `fb_console_keep` 后目视 |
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
