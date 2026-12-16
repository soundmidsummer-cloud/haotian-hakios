# HAPTICS_BRINGUP — CS40L26A-A1 线性马达全链路定位（Phase A，第一优先级）

> 证据：**A-02（代码审计 + 视频取证 + 新增诊断补丁）**、**A-10（CI 构建与产物哈希）** 及 §6 Round-2、§7 Round-3 / A-12 修订；不宣称本轮完成了任何真机验收。历史上 H-134..H-137 只证明"内核直接写马达可振"；H-142 系列之后的 Darwin 桌面触觉链路**尚未验收**。

## 0. 一句话结论

**内核侧从供电/复位到马达的路径在最新镜像中已启动并自我报告正常**（视频 7.0 s：`cs40l26: LIVE Darwin haptics active (/dev/hakios-haptic, tap=buzz32ms/0, buzz=130Hz/0x48)`、`HakiosHaptics: AHSFirmwareReadyNotifier registered`），**但整个 200 s 录屏内没有出现任何一次"用户态打开 `/dev/hakios-haptic`、写入 Actuator 波形、或触发 tap/vibration"的日志**。震动不工作的断点位于 **iOS 触觉服务器 / 音频 HAL 路由 → audio_plugin Actuator → /dev/hakios-haptic** 这一段，或"桌面被控制台覆盖/卡顿导致没有触觉事件"这一段；需要下一次上机用新加的日志一锤定音。

## 1. 全调用链逐层核对

| # | 层 | 代码/位置 | 状态 | 依据 |
|---|---|---|---|---|
| 1 | iOS 触觉事件源（SpringBoard/UIKit/CoreHaptics 按键反馈等） | 系统闭源 | **未证**：视频里界面被 `fb_console_keep=1` 控制台覆盖，SpringBoard 又被判定无响应，无法产生可验证的触觉事件 | A-01 |
| 2 | 系统触觉服务 `com.apple.audio.hapticd` / AudioToolbox `AVHapticServer` | 系统闭源，需 `AHSFirmwareReadyNotifier` 才启动 `HapticServerManager::Initialize` 监听 | 未证已启动：视频只见 notifier 注册（内核侧），未见 haptic server 相关日志；`audio_plugin.c` 头注释明确：没有该 service，iOS 的触觉"go nowhere"（CoreHaptics `NSCocoaErrorDomain 4099`） | 代码 `BoardHaptics.cpp:4-15`；A-01 |
| 3 | IOKit 通知服务 `AHSFirmwareReadyNotifier` | `drivers/iokit/BoardHaptics.cpp`（`HakiosHapticsReady()` attach 到 platform 并 `registerService()`；`HakiosHapticsGone()` 故障时撤销） | **已证注册**（视频 7.0 s 日志）。匹配按类名 `IOServiceMatching("AHSFirmwareReadyNotifier")`，类名匹配成立的前提是内核里该类 `OSDefineMetaClassAndStructors` 被编入 `iokitcpp`（`kernel/patches/0001-build.patch:224` 已列 `iokit/Kernel/BoardHaptics.cpp optional iokitcpp`） | A-01；`verify-build-gates.sh --static` 已加构建清单+源码检查；`--built` 检查内核含 `AHSFirmwareReadyNotifier registered` 字符串 |
| 4 | 马达驱动服务（CS40L26A）创建 `/dev/hakios-haptic` | `drivers/board/cs35l43.c` `cs40_serve_thread()`：`cdevsw_add` + `devfs_make_node(... "hakios-haptic")`，`cs40_haptic_write()` 接收 PCM 帧，状态机 `IDLE/TAP/LOOP/REST` | **已证激活**（视频 7.0 s + 9 s `/dev/hakios-haptic` 节点存在）。boot-arg `cs35l43=5` 由 `pack-darwin26-boot.sh` 默认附加（`ENABLE_HAPTICS=1`，`--no-haptics` 可关） | A-01 |
| 5 | 硬件供电/复位/SPMI 写 | PM8550 GPIO1 SPMI `0x188` ch608（H-134 实证 owner=0, type 0x10/0x12）；I2C@0x43 唤醒 `DEVID=0x40a260`；ROM 控表 `0x02807008..7010`、`BUZZ_LEVEL=0x48`（`BST_IPK=0`） | 历史真机验收（H-134..H-137）；本次视频 boot 阶段服务进入 active 无 fault 日志 | H-134..H-137 |
| 6 | ROM 波形/时长 | `cs40_play_tap()`：`BUZZ_DUR=8`（32 ms 130 Hz）→ `MBOX 0x01800080`（`CS40_MBOX_BUZ_PLAY`）；`cs40_play_buzz()`：`BUZZ_DUR=50`（200 ms 130 Hz，`LOOP` 时 180 ms 续播，最长 `CS40_HAPTIC_MAX_MS=1000`，6 s 热预算，看门狗 `CS40_GUARD_MS=1250`） | 历史 H-137 实证 200 ms/130 Hz 无破音；`0069` 将 tap 改为 32 ms buzz、`CS40_SILENT_BELOW` 256→64 | 代码 hunk `kernel-0069` |
| 7 | `audio_plugin.c` 的 `Actuator` 设备 | `components/audio/audio_plugin.c`：object 7 `Actuator`（1 输出 1 声道），`start_io()` 首次调用 `haptic_open()` → `open("/dev/hakios-haptic", O_WRONLY|O_NONBLOCK)`；`do_io_operation(WriteMix → OBJECT_ACTUATOR_OUTPUT)` → `actuator_write()` → `write(fd, samples, frames*2)`，首次非零峰值打印 `hakios: audio: the actuator plays: …` | **未证**：视频 46 s 系统确实在询问我们的 `Actuator`/`Hawking`/`Codec` 对象属性（说明 HAL 插件已加载、对象已枚举），但**没有** `actuator opened` / `the actuator plays` / `the actuator stops` 任一日志 → `start_io` 从未在 Actuator 上发生（未被 VirtualAudio 选中/启动），也没有任何写波形 | A-01（03/04 截图）；本次新增诊断日志（§3）；`kernel-0075` 增加 start_io 时 fd 重试（见 §6.2 #4） |
| 8 | VirtualAudio / AID8023 路由 | `run.c` 在 `/product/audio` 写入 `acoustic-id=8023`；注释称 iOS 26 `VirtualAudio.plugin` 按 `AcousticID` 选择 Speaker/Actuator 虚拟设备；`/Library/Audio/Tunings/AID8023` 需来自系统镜像 | **未证**：视频 boot-args 行被截断未能看到 `acoustic_id` 值，`/product/audio` 节点与 `AID8023` 目录存在性未验证；`Actuator` 对象被查询说明发现阶段正常，但"选择/启动"未发生 | 代码 `run.c:634-650`、`kernel-0070`；`DESKTOP` 日志需复验 |
| 9 | HAL 属性完整性 | `has_property()` 对未知属性仅打印一次 per (object,selector,scope)；视频中出现 `srnd`、`aerE`、`cfsz`、`ds0r`、`evAd`、`evAS`、`dsHS`、`dsDr` 等全部"does not have" | **待核对**：这些是否 VirtualAudio 路由 Actuator/Speaker 的必需属性？若必需，路由不会发生 | A-01；`audio_plugin.c` property 表需逐项对照 |
| 10 | 现有磨损/保护逻辑 | `cs40_give_up()` 任一 I2C NACK / mailbox 超时 / `eint1` fault → 把 CS40L26A 拉回复位并 `HakiosHapticsGone()`；服务循环 4 ms 轮询；`heat>6 s` 或 `>1000 ms` 截断并 REST 冷却 | 代码审阅未发现会阻断 IDLE 的缺陷；视频未见 `cs40l26: … holding CS40L26A in reset` 或 `stopped` 日志 | 代码 `cs35l43.c` |

## 2. 三种测试的区分（本次处于哪一层）

| 级别 | 含义 | 现状 |
|---|---|---|
| A. 直接内核硬件测试 | `cs35l43=4` 的 ROM 130 Hz/200 ms buzz | **已通过**（H-135..H-137，历史） |
| B. IOKit / 设备接口测试 | 向 `/dev/hakios-haptic` 写测试 PCM → 马达响应 | 无独立工具；H-134..H-137 未覆盖 Darwin 路径的 PCM 写入，仅覆盖 ROM buzz；**未做** |
| C. iOS 桌面真实触觉事件测试 | 键盘反馈/长按/开关触发触觉并物理可感 | **未通过 / 无证据**（A-01：无 I/O 日志、无音频蜂鸣证据） |

只有 C 通过才能宣布"系统震动功能完成"。当前状态应记为：**内核链路就绪，系统触觉未验收**。

## 3. 本次新增的定位手段（已入代码/门禁）

1. **诊断补丁 `patches/kernel-0073-haptics-audio-plugin-actuator-open-log.patch`**（仅加日志，不改行为）：
   - `start_io()` 首次启动 `Actuator` 时：
     - 成功 → `hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver`
     - 失败 → `hakios: audio: actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt`
   - 与已有的 `hakios: audio: the actuator plays: N frames, peak P` / `the actuator stops: …` 以及内核 `cs40l26: /dev/hakios-haptic opened by userland` / `first non-zero actuator waveform` / `tap N` / `vibration N` 组成完整观测点。
   - `kernel-0073` 已在 CI 真实编译并进入 artifact（run `49750434097`，commit `7ccd995`，`HakiosAudio` sha256 `6d6c6e29…` 含 `actuator opened /dev/hakios-haptic`，见 A-10）。
2. **诊断补丁 `patches/kernel-0074-haptics-cs40l26-tap-write-diagnostics.patch`**（仅日志，不改行为）：
   - `cs40_play_tap()` 不再丢弃 `BUZZ_DUR=8` 写的返回值，并与 `cs40_mbox_send()` 的结果一并保留；任一失败时打印 `cs40l26: tap write failed (dur=%u mbox=%u)`（静态计数器限定最多前 8 次）。返回值仍严格等于原来的 mailbox 结果；状态机、门限、时序均不变；成功 tap 的 ack 未加（避免新增 I/O 读取）。
   - **已由 CI 真实编译**：run `49760150013`（commit `35feedb`，74 补丁）success，内核二进制含 `cs40l26: tap write failed (dur=%u mbox=%u)`（A-11）；尚无真机运行证据。
3. **构建门禁**（`scripts/verify-build-gates.sh`）：静态确认 `0001-build.patch` 含 `cs35l43.c`、`BoardHaptics.cpp`；源码含 `HakiosHapticsReady();` 调用与各日志点；`pack-darwin26-boot.sh` 默认 `ENABLE_HAPTICS=1` + `cs35l43=5`；构建后 `--built` 确认内核二进制含 `cs40l26: LIVE Darwin haptics active`、`AHSFirmwareReadyNotifier registered`、`/dev/hakios-haptic opened by userland`、`HakiosHaptics`。
4. **文档/证据**：A-01/A-02 已入 `EVIDENCE_LEDGER.md`。

## 4. 下一次上机验证步骤（按顺序，一次启动即可判定断点）

准备：`pack-darwin26-boot.sh --metal 1`（不带 `fb_console_keep` 或将其关闭，保证桌面可见可交互），boot-args 保持默认 `cs35l43=5`、`acoustic_id=8023`；构建需含 `kernel-0073`/`kernel-0074`。

启动后在控制台/日志中依次查：

1. `product/audio: acoustic-id 8023`（loader 打印）→ 确认 `/product/audio` 节点生成。
2. `HakiosAudio` 日志：`hakios: audio: Actuator ...` 是否出现 `actuator opened /dev/hakios-haptic`。
   - 若**没有**该行：HAL 的 Actuator 从未 `start_io` → 查 VirtualAudio 路由（`AID8023` 文件是否在 `/Library/Audio/Tunings/`；系统是否把 `Actuator` 选为触觉设备）。必要时对比 HID/触觉服务启动失败的日志（`com.apple.audio.hapticd`、`CoreHaptics` error 4099）。
   - 若出现 `opened without /dev/hakios-haptic (errno N)`：节点未建（`cs35l43=5` 未传/驱动早退），看内核 `cs40l26:`。
   - 若出现成功但随后**没有** `the actuator plays:`：触觉服务没有向该设备写波形（服务未起、属性缺失、或没有触觉事件）。
3. 交互触发：解锁、按 Home 条/音量键/键盘（若 Sphere 键盘可用）、设置里开关；观察 `the actuator plays:`、`cs40l26: tap N` / `vibration N`，并**录视频+外部麦克风**确认物理振动。
4. 若 `the actuator plays:` 出现但马达不动：内核 `cs40_haptic_write` → 状态机（`CS40_SILENT_BELOW=64`、`CS40_ACTIVE_US=30000`、`CS40_SETTLE_US=4000`、`CS40_TAP_US=60000`）与 `cs40_health`（`eint1` fault 位）；结合 `cs40l26: stopped (...)` 判断是否 `give_up`。
5. 若 `Actuator` 属性缺失导致路由失败：对照 `audio_plugin.c` `property()` 的 selector 表补齐 VirtualAudio 所需属性（如 `srnd` 可能是 sound/surround 路由属性，需以 Apple HAL 行为为准，不臆造）。

## 5. 验收判据（沿用任务书）

- 系统触觉事件 → 马达物理振动（级别 C）。
- 键盘反馈、系统开关、长按操作均触发。
- 多次重复无失效；冷启动后可工作；不影响电源/音频驱动；无异常共振/卡死/持续通电（热预算与软关断日志正常）。

## 6. Round-2（多 Agent 审计后修订，2026-12-16）

> 本节只修订文档与诊断手段，**没有新的真机验证**；以下为基于代码、视频与 CI 产物的审计结论，验收状态不变（§5 未满足）。

### 6.1 对"桌面不振动"的最可能解释：可能从未产生过触觉事件

- 最可能的原因不是内核/音频链路，而是**没有任何触觉事件被生成**：录屏中屏幕全程被 `fb_console_keep=1` 的内核文本控制台占满，SpringBoard 又因 gpu2-metal 堆 OOM（128 KiB 堆，`heap texture 122x122 … 61440 available … OutOfMemory(Heap)`）被反复采样/卡住（见 `docs/DIAGNOSTIC_VIDEO_ANALYSIS.md`、A-01）。
- 内核/音频链路在视频里**零 I/O 日志**：没有 `actuator opened …`、`the actuator plays:`、`/dev/hakios-haptic opened by userland`、`tap N` / `vibration N`（A-01、A-02），因此"马达不工作"目前不能归因于驱动。
- `kernel-0073` 已由 CI 真实编译并进入产物（run `49750434097`，commit `7ccd995`；artifact 中 `HakiosAudio` sha256 `6d6c6e2987bd…`，含 `actuator opened /dev/hakios-haptic` 字符串），A-02 原先"未编译（无 macOS）"的记载已按 A-10 更正。

### 6.2 审计发现的薄弱点（不改变验收结论）

| # | 薄弱点 | 现状 / 处理 |
|---|---|---|
| 1 | `cs40_play_tap()` 丢弃 `BUZZ_DUR` 写的返回值，且无 ack（`EINT1`/mailbox 回执）日志 | `kernel-0074`（仅诊断）：保留 `BUZZ_DUR` 写与 mailbox 两个结果，任一失败时打印 `cs40l26: tap write failed (dur=%u mbox=%u)`，静态计数限定最多前 8 次；返回值不变。成功 tap 的 ack 未加（避免新增 I/O 读取改变时序） |
| 2 | 门限口径不一致：用户态 `audio_plugin.c` 以 `peak > 0` 计数（`the actuator plays` / `haptic_played`），内核以 `peak > CS40_SILENT_BELOW`（=64，`kernel-0069` 由 256 下调）才认为"听到"；峰值 1..64 的波形只会在用户态日志出现、内核不触发 tap | ~~记录在案~~ **`kernel-0076` 已补可观测性（不改阈值）**：`0 < peak <= 64` 的写入在内核只打印一次 `cs40l26: actuator waveform below threshold (peak=%u), not played`，使"被门限丢弃"可与"根本没有写入"区分（见 §7.3）；是否继续调门限仍需真机波形数据后再定，本轮不改阈值 |
| 3 | `CS40_ACTIVE_US = 30000`（30 ms "仍在发声"窗口）与未知的 HAL I/O 周期可能失配：若相邻非静音写入间隔超过 30 ms 或 HAL 写入节奏长于 30 ms，连续波形会被判成新的 onset（多次 tap）或判为静音回落 | 记录为待验证项；真机上对照 `first non-zero actuator waveform`、`tap N` 与用户态 `the actuator plays` 的时间戳确认，本轮不改时序 |
| 4 | ~~`audio_plugin.c` 的 haptic fd 失败会把 `haptic` 锁存为 `-2` 不再重试~~ **已由音频模块 `kernel-0075` 修正**：`haptic_open()` 在存储 fd `< 0` 时每次 `start_io` 重试（成功逐次记录，失败仅首次记录）；`/dev/hakios-audio` 的 `sink` 同样改为在 `initialize()` 与 Speaker `start_io` 时重开（`sink_open()`），I/O 线程不打开设备 | 见 `patches/kernel-0075-audio-actuator-and-sink-retry.patch`；未真机验证。`kernel-0076` 另在 `actuator_write()` 的 `write()` 失败时打印一次 `hakios: audio: actuator write failed (errno %d)`，并让内核在驱动不 live 时对 open/write 返回 `ENXIO`（见 §7.3） |

### 6.3 下一步（与 §4 相同，未变）

1. 真机测试：使用含 `kernel-0073`..`kernel-0076` 的镜像（`kernel-0076` 需 CI 先真实编译），按 §4 执行（关闭 `fb_console_keep`，保证桌面可见、SpringBoard 可交互）。
2. `haptic_check` 独立测试工具（级别 B：直接向 `/dev/hakios-haptic` 写测试 PCM 验证马达响应）：已由 Round-3 / A-12 实现为 `tools/haptic_check.c` 并接入 CI 与 `root.img`，**本机未编译、CI 待编、未真机运行**，见 §7。
3. 验收状态：**仍未满足**（§5 的级别 C 无新证据）；本轮未做任何真机验证。

## 7. Round-3 / A-12（`haptic_check`、`kernel-0076` 与 6 层判定表，2026-12-16）

> 本节只新增工具、诊断补丁与判定方法，**没有任何新的真机验证**。`haptic_check` 与 `kernel-0076` 在本机（无 macOS/Xcode）**未编译**，需等 `kernel-macos.yml` 在 macOS runner 上真实编译；截至提交没有设备实测，**`H-147` 尚未产生**，§5 的级别 C 验收状态不变。

### 7.1 `tools/haptic_check.c`：级别 B 的独立写 PCM 测试工具

- 形态与 `tools/gpu_check.c` 相同：无 libc/无 dyld 的静态 arm64e（`-arch "${XNU_ARCH}"`）Mach-O，`_start` 从栈上取 `argc/argv`，直接 `svc #0x80` 系统调用（`write=4`、`open=5`、`close=6`、`select=93`、`gettimeofday=116`），输出 `write(1, ...)`，`/dev/console` 可打开时切到它（与 `gpu_check.c` 一致）。睡眠沿用 `tools/qemu-init/text.c` 的 `SYS_select(0,0,0,0,&timeval,0)` + `gettimeofday`。
- 只做一件事：以 `O_WRONLY|O_NONBLOCK` 打开 `/dev/hakios-haptic`，按 HAL（`audio_plugin.c: actuator_write()`）的方式写 **S16LE 单声道、48 kHz 标称、每次 `frames*2` 字节**的原始 PCM。**不** `ioctl`、**不** `read`、不碰任何寄存器/`sysctl`/重启；只写测试节点（以及可选的 `/dev/console` 输出）。
- 波形：内部生成 4800 帧（100 ms，130 Hz 在 48 kHz 下正好 13 个整周期）的正弦块并归一到**峰值恰为 8000**（两遍旋转振荡器 + 缩放，无 libm），与 960 帧（20 ms）全零块一起使用；每次写之前工具自检峰值，不等于 8000 直接 `FAIL`（退出码 3）。
- 用法：`haptic_check [tap | hold [MS] | seq [N]]`，默认 `tap`。输出每行带 `haptic_check:` 与（open 相关行）`/dev/hakios-haptic`，最后一行是 `haptic_check: PASS` 或 `haptic_check: FAIL ...`。

| 模式 | 写入序列 | 时长（含睡眠） | 驱动的预期反应（`cs35l43.c`） |
|---|---|---|---|
| `tap`（默认） | 1 次 `write()` 1536 帧 = 3072 B 正弦（32 ms），然后 1 次 `write()` 960 帧 = 1920 B 全零（20 ms），睡眠 ~80 ms 后 close | ~0.1 s | `first non-zero actuator waveform (peak=8000, frames=...)` → 4 ms `SETTLE` 后 `cs40_play_tap()`（`BUZZ_DUR=8` + `BUZ_PLAY`）→ `tap N (peak 8000)`；32 ms 单脉冲不会进 LOOP（`TAP_US=60 ms` 内活动已结束） |
| `hold [MS]` | MS 夹到 100..500（默认 300，向下取整到 10 ms）：每 10 ms 一次 `write()` 480 帧 = 960 B 正弦（从 100 ms 块按 480 帧对齐循环取，相位连续、每块峰值均为 8000），每次写完睡 ~10 ms；最后 1 次 `write()` 480 帧 = 960 B 全零，睡 ~80 ms | 最长 ~0.6 s（≤ 51 次写） | 首个非零写入即 onset → 32 ms tap；若 beat 持续到 tap 后 > 60 ms → 进 `LOOP`（`pre-buzz-pause` + `cs40_play_buzz()`，`BUZZ_DUR=50` + `BUZ_PLAY`，每 180 ms 续播，上限 1000 ms / 6 s 热预算）→ 日志有 `tap N` 及 `vibration M (peak 8000, max 1000 ms)`；10 ms 节奏 < `ACTIVE_US=30 ms`，活动不会中断 |
| `seq [N]` | N 夹到 1..5（默认 2）：每拍一次 3072 B 正弦 + 一次 1920 B 全零；相邻两拍间隔 250 ms，最后一拍后睡 ~80 ms | 最长 ~1.1 s（≤ 5 拍） | 每拍一个独立 onset（间隔 250 ms 远超 `ACTIVE_US=30 ms` 与 `TAP_US=60 ms`）→ 日志出现 `tap 1`..`tap N`（受 `CS40_TOLD_EVENTS=64` 限制） |

- 硬上限：总时长 ≤ 3 s（每次睡眠后用 `gettimeofday` 复核总耗时，超过即 `FAIL timeout`）；脉冲数 ≤ 5（`seq` 夹到 5）；`hold` 时长 ≤ 500 ms。
- 退出码：`0` 成功；`2` open 失败（打印 errno）；`3` write 失败或短写（打印 errno 或返回字节数），或内部正弦峰值自检失败；`4` 用法错误；`5` 超时（`select` 睡眠失败或总耗时超过 3 s 上限）。
- 注意：工具**不**验证马达是否物理振动，也不检查内核日志；它只保证"按 HAL 的方式把规定波形送到 `/dev/hakios-haptic` 并确认 `write()` 返回完整字节"。是否振动看 §7.4 的内核日志 + 视频/麦克风。
- 当前状态：**从未运行**（本机不能编译、无设备）。

### 7.2 构建与打包（`.github/workflows/kernel-macos.yml`，本轮修改）

- 构建：`$OUT/haptic_check` 由 `tools/haptic_check.c` 用与 `gpu_render` 相同的 `xcrun --sdk iphoneos clang -arch "${XNU_ARCH}" -O2 -static -nostdlib -ffreestanding -fno-builtin -fno-stack-protector -Wall -Wextra -Wl,-e,_start -Wl,-pagezero_size,0x100000000` 构建，`chmod 755`，并做 `file`、`otool -hv`、`file "$OUT/haptic_check" | grep -q "${XNU_ARCH}"` 检查。
- Darwin 26 用户态目录：复制为 `$D26/haptic_check`（artifact 中 `darwin26-arm64e/haptic_check`，`chmod 755`），ad-hoc `codesign --force --sign -` 并校验 `file | grep -q "${XNU_ARCH}"`；因此出现在 `darwin26-arm64e/SHA256SUMS` 中，并被 `build-manifest` 的目录哈希覆盖。
- `root.img`（OpenLaunchd，arm64e QEMU 冒烟用的同一镜像）：`/sbin/haptic_check`（0755），与 `/sbin/pac_check`、`/sbin/gpu_check`、`/sbin/gpu_render` 并列。
- 顶层产物：`out-artifacts/haptic_check` 列入顶层 `SHA256SUMS` 与 `upload-artifact` 路径。
- **打包脚本未改（不属本轮文件所有权）**：
  - `scripts/pack-darwin26-boot.sh` 仍只校验/复制 `init child var_store rwtouch HakiosAudio HakiosAudio.plist *.dylib` —— `haptic_check` 目前在 artifact 的 `darwin26-arm64e/` 里，但**不会**被该脚本装进 Darwin RAM 启动树（`/hakios/...`）。
  - `scripts/fetch-ci-and-pack.sh` 在用 artifact 重建 `root.img` 时只回填 `pac_check/gpu_check/gpu_render` —— 经它重建的 `root.img` **不含** `/sbin/haptic_check`；只有直接使用 CI 原始 artifact 的 `root.img` 才有。
- 因此本轮可用的真机入口：
  1. **OpenLaunchd（推荐，路径已由构建产出）**：使用 CI 原始 artifact 的 `root.img` 启动 OpenLaunchd，在 shell 里执行 `run /sbin/haptic_check`（或 `run /sbin/haptic_check hold 300`、`run /sbin/haptic_check seq 3`）；或把同样一行写进 `EFI/OC/Tools/startup.sh`（对应 OpenLaunchd 镜像内 `/etc/opencore/startup`，开机自动逐行执行）。`run` 会把其后的词作为 argv 传给程序（`tools/qemu-init/main.c`）。这是与 QEMU 冒烟中 `run /sbin/pac_check` 相同的机制；**尚未在真机运行**。
  2. **Darwin 系统内（`darwin26-arm64e/haptic_check`）**：需先由打包脚本把文件安装进 Darwin 启动树，再经 `--launchdaemons DIR` 的 LaunchDaemon 作业或交互 shell 调用；**当前打包脚本未安装它，该路径未打通、未验证**。

### 7.3 `patches/kernel-0076-haptics-driver-error-visibility.patch`（仅诊断/错误可见性）

接在 `kernel-0075` 之后（套用后内核补丁总数 75）。**不**改状态机、门限、时序、boot-arg；4 处改动：

| # | 文件/函数 | 改动 | 精确日志字符串 |
|---|---|---|---|
| a | `drivers/board/cs35l43.c` `cs40_play_buzz()` | 不再丢弃 `BUZZ_DUR=50` 写入结果，与 `cs40_mbox_send()` 结果一并保留；任一失败时打印（静态计数器限定最多前 8 次）；返回值仍等于原来的 mailbox 结果 | `cs40l26: vibration write failed (dur=%u mbox=%u)` |
| b | `drivers/board/cs35l43.c` `cs40_haptic_open()` / `cs40_haptic_write()` | 驱动不 live（`cs40_broken \|\| cs40_leaving`，与 `cs40_healthy()`/`cs40_mbox_send()` 同一守卫）时返回 `ENXIO`（不再假装成功）；正常路径不变；新增 `#include <sys/errno.h>` | （无日志；用户态/工具看到 errno 6） |
| c | `drivers/board/cs35l43.c` `cs40_haptic_write()` | 写入 `0 < peak <= CS40_SILENT_BELOW(64)` 时打印一次（`static bool`），使"被门限丢弃"区别于"根本没写" | `cs40l26: actuator waveform below threshold (peak=%u), not played` |
| d | `components/audio/audio_plugin.c` `actuator_write()` | 检查 `write(fd, ...)` 返回值，`< 0` 时打印一次（`static bool`）；`kernel-0075` 的 open/重试逻辑不变 | `hakios: audio: actuator write failed (errno %d)` |

- 对工具判读的影响：`haptic_check` 的 open 可能返回 `errno=6`（`ENXIO`，驱动已 broken/leaving）而不是成功；`write` 也可能返回 `errno=6`；此时看 §7.4 第 6 层。
- 验证（提交时）：`git apply --check` 在当前已打 74 补丁的树上通过；从干净基线顺序套用 75 个 `patches/kernel-*.patch` 到临时 index 成功（树哈希见提交说明）；**未编译**（需 CI），未真机验证。

### 7.4 6 层诊断判定表（可观测日志 → 结论）

按 L1→L6 顺序对照；用户态行来自 `haptic_check`（或 HAL 的 `hakios: audio:` 日志），内核行来自 `cs40l26:` 日志（`hakios_say` 打印到内核日志/控制台）。

| 层 | 可观测日志（用户态 → 内核） | 结论与下一步 |
|---|---|---|
| L1 节点 / open | `haptic_check: open /dev/hakios-haptic fd=N` 且内核 `cs40l26: /dev/hakios-haptic opened by userland` | 节点存在且内核 `d_open` 成功 → 进入 L2 |
| | `haptic_check: open /dev/hakios-haptic failed: errno=2`（ENOENT），内核无 `opened by userland` | 节点不存在：`cs35l43=5` 未进 boot-args，或驱动在 step3/唤醒阶段早退；回查 `cs40l26:`/`cs35l43:` 之前的日志 |
| | `haptic_check: open /dev/hakios-haptic failed: errno=6`（ENXIO，`kernel-0076`） | 节点在但驱动不 live（`cs40_broken`/`cs40_leaving`）；看 L6 的 `holding CS40L26A in reset` / `stopped`。修复前此情况 open 会"成功"却无人处理写入 |
| | HAL：`hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver` / `... opened without /dev/hakios-haptic (errno N): haptics will not be felt` | 系统 Actuator 是否拿到节点；errno 2/6 同上，回到对应分支 |
| L2 写入交付 | `haptic_check: tap sine write 1: wrote 3072/3072 bytes (1536 frames)` 且内核 `cs40l26: first non-zero actuator waveform (peak=8000, frames=...)` | PCM 已到达 `cs40_haptic_write()` 并被解析（`frames` 为累计帧数，按 ≤512 B 分块）→ 进入 L3 |
| | 用户态 write 返回完整字节，但内核始终没有 `first non-zero actuator waveform` | 写入没有到达这个驱动实例（写的不是该节点/会话，或全是 0 样本）。`first non-zero` 在门限判断之前打印，所以**不是**门限问题 |
| | 用户态 write 返回 `< 0` 或短写（工具 `FAIL ... write failed: errno=N` / `short write`，退出码 3） | errno=6 → 驱动 broken/leaving（回 L6）；其他 errno 按值分析；短写表示 uio 未全部消费 |
| | HAL：`hakios: audio: the actuator plays: N frames, peak P of 32768`；`kernel-0076` 的 `hakios: audio: actuator write failed (errno %d)` | 前者说明 HAL 确实向 Actuator 写了非零波形；后者说明 `write()` 到 `/dev/hakios-haptic` 失败一次（errno=6 → L6） |
| L3 门限 | `first non-zero actuator waveform (peak=P)` 之后出现 `cs40l26: actuator waveform below threshold (peak=P), not played`（`kernel-0076`，仅一次） | `0 < P <= 64`（`CS40_SILENT_BELOW`）：驱动按设计不触发任何 tap/vibration。`haptic_check` 峰值 8000 不会走到这里；HAL 若出现此行说明系统输出幅度过低，不是驱动或马达故障。门限未改 |
| | `peak > 64` 且无 below-threshold 行 | 已越过门限 → 进入 L4 |
| L4 状态机 | `cs40l26: tap N (peak P)`（32 ms tap）和/或 `cs40l26: vibration M (peak P, max 1000 ms)`（LOOP） | 状态机看到 onset 并调用 `cs40_play_tap()` / `cs40_play_buzz()` → 进入 L5。`tap` 模式只应有 `tap N`；`hold` 应同时有 `tap N` 与 `vibration M`；`seq N` 应有 `tap 1..N` |
| | 有 `first non-zero`、peak>64，但**没有任何** `tap`/`vibration` 行 | 状态机线程没有处理到 onset：查 L6 的 `stopped (...)` / `holding ... in reset` / 看门狗，或 serve 线程已退出（broken/leaving）。不是波形/门限问题 |
| | `hold` 模式只有 `tap N` 而没有 `vibration M` | LOOP 未进入：活动在 tap 后 `TAP_US=60 ms` 内消失（检查 10 ms 节奏是否被拉长），或进入 LOOP 前的 `pre-buzz-pause` 失败（会伴 `stop mailbox failed` / `vibration mailbox failed`，见 L5） |
| L5 写入结果（I2C / mailbox） | `cs40l26: tap write failed (dur=%u mbox=%u)`（`kernel-0074`）或 `cs40l26: vibration write failed (dur=%u mbox=%u)`（`kernel-0076`），各限前 8 次；或 `cs40l26: mbox <what> (%#x): I2C NACK` / `did not clear (rb=%#x)` / `stop mailbox failed` | 写 CS40L26A 失败：`dur=0` 是 `BUZZ_DUR` 写失败，`mbox=0` 是 mailbox 写失败；I2C NACK / mailbox 未清说明主控到 ROM 的写路径或 ROM 状态异常，马达不会按请求发声。查供电/复位与 I2C，不是 HAL 问题 |
| | 有 `tap N` / `vibration M`，但没有任何上述失败行 | 驱动侧写操作返回成功（注意：成功 ack 仍未新增验证，未加任何读取）；若马达物理上仍不振动，断点在 CS40L26A→马达的硬件/模拟链路（供电、BOOST/`BST_IPK`、马达本体、ROM 实际发声），不再在用户态/内核软件路径 |
| L6 保护 / 故障 | `cs40l26: hardware fault latched %#x`、`cs40l26: IRQ1_EINT1 read failed`、`cs40l26: WATCHDOG: vibration exceeded limit`、`cs40l26: <why>: holding CS40L26A in reset`、`cs40l26: stopped (N taps, M vibrations, K capped)` | 驱动已 `cs40_give_up()`：把 CS40L26A 拉回复位并撤销 `HakiosHaptics`；`kernel-0076` 之后对该节点的 open/write 返回 `ENXIO`，直到下次启动。属故障/超时保护，不是"没有写波形" |
| | 以上均无 | 驱动仍 live（`cs40_healthy()` 通过），按 L1..L5 继续定位；`K capped > 0` 只表示 LOOP 达到 1000 ms 上限被截断，属预期保护 |

### 7.5 当前状态与下一次真机测试顺序

- **状态**：`haptic_check` 与 `kernel-0076` **未编译**（本机无 macOS/Xcode，等 CI）、**未真机验证**；**没有 H-147**；§5 级别 C 验收仍未满足。本轮没有修改任何门限、状态机或时序。
- 建议顺序：
  1. **CI 编译验证**：推送后确认 `kernel-macos.yml` 顺序套用 75 个补丁、构建并校验 `haptic_check`（arm64e、`otool`、签名、`root.img` `/sbin/haptic_check`、顶层与 `darwin26-arm64e/SHA256SUMS` 均含它），以及 `--built` 门禁/产物字符串含 `cs40l26: vibration write failed (dur=%u mbox=%u)`、`cs40l26: actuator waveform below threshold (peak=%u), not played`、`hakios: audio: actuator write failed (errno %d)`。（门禁脚本归其他模块，若尚未加这些字符串检查则人工在产物上核对。）
  2. **真机级别 B（不依赖 HAL/桌面）**：用含 `kernel-0076` 的原始 artifact `root.img` 启动 OpenLaunchd，依次 `run /sbin/haptic_check tap`、`run /sbin/haptic_check seq 3`、`run /sbin/haptic_check hold 300`，录视频 + 外部麦克风；按 §7.4 L1→L6 判读。这第一次直接回答"内核 PCM→tap/LOOP→马达"是否工作。
  3. **真机 Darwin 桌面路径**（镜像默认 `cs35l43=5`、`acoustic_id=8023`、关闭 `fb_console_keep`）：按 §4 观察 `actuator opened` / `the actuator plays:` / `actuator write failed (errno N)` 与内核 `tap N` / `vibration M` / 失败行。
     - 若 `haptic_check` 全 PASS（有 `tap`/`vibration`、无失败行、马达物理振动）而桌面仍不振动 → 断点在 HAL 路由/触觉事件（§4 步骤 2/5），不再怀疑内核驱动。
     - 若 `haptic_check` 在 L1/L4/L5/L6 失败 → 先按对应层修内核/驱动，再谈桌面。
  4. 若要在 Darwin 系统内直接跑 `haptic_check`：先由 `pack-darwin26-boot.sh` 的所有者把 `darwin26-arm64e/haptic_check` 装入 Darwin 启动树（以及让 `fetch-ci-and-pack.sh` 在重建 `root.img` 时回填 `haptic_check`），再经 `--launchdaemons DIR` 的 LaunchDaemon 作业或交互 shell 调用；**该路径未打通、未验证**。
  5. 真机结果（无论成败）按 `H-147` 编号记入 `EVIDENCE_LEDGER.md`（由协调者执行），并回填本节状态；在拿到真机结果前，本文件不宣称任何触觉验收。
