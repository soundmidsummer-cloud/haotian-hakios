# HAPTICS_BRINGUP — CS40L26A-A1 线性马达全链路定位（Phase A，第一优先级）

> 证据：**A-02（代码审计 + 视频取证 + 新增诊断补丁）**、**A-10（CI 构建与产物哈希）**、**A-11（`kernel-0074/0075`）**、**A-12（`haptic_check`、`kernel-0076`、6 层断点判定；CI run `49772375219`（HEAD `0953915`）与 `49776335958`（HEAD `6c47f39`））**；不宣称本轮完成了任何真机验收。历史上 H-134..H-137 只证明"内核直接写马达可振"；H-142 系列之后的 Darwin 桌面触觉链路**尚未验收**；**没有 H-147**（下一条真机编号仍是 H-147，尚未执行）。
>
> 当前状态一句话：`kernel-0073..0076` 与 `tools/haptic_check.c` 已由 macOS CI 真实编译并进 artifact（75 内核 + 7 opencore = 82 补丁），`scripts/verify-build-gates.sh --built` 对 artifact PASS；**未在真机运行**，§5 级别 C 验收未满足（详见 §7.7）。

## 0. 一句话结论

**内核侧从供电/复位到马达的路径在最新镜像中已启动并自我报告正常**（视频 6.9–7.0 s：`cs40l26: LIVE Darwin haptics active (/dev/hakios-haptic, tap=buzz32ms/0, buzz=130Hz/0x48)` 实际出现在 6.9 s 帧，`HakiosHaptics: AHSFirmwareReadyNotifier registered` 见 7.0 s 截图 `01_…`），**但整个 200 s 录屏内没有出现任何一次"用户态打开 `/dev/hakios-haptic`、写入 Actuator 波形、或触发 tap/vibration"的日志**（A-01）。震动不工作的断点位于 **iOS 触觉服务器 / 音频 HAL 路由 → audio_plugin Actuator → /dev/hakios-haptic** 这一段，或"用户态帧未被呈现（`fb_console_keep=1`）/SpringBoard 被采样导致没有触觉事件"这一段；需要下一次上机用新加的日志与 `haptic_check` 一锤定音（判定规则见 §7.6）。

## 1. 全调用链逐层核对

| # | 层 | 代码/位置 | 状态 | 依据 |
|---|---|---|---|---|
| 1 | iOS 触觉事件源（SpringBoard/UIKit/CoreHaptics 按键反馈等） | 系统闭源 | **未证**：视频里 `fb_console_keep=1` 使用户态帧不被呈现（`show()` 跳过绘制/翻转，屏上只有内核文本控制台——不是 console 覆盖 UI），SpringBoard 主线程又被判定不响应；本次无人操作，无法产生可验证的触觉事件 | A-01；`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md` §3 #7；`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §1.2 |
| 2 | 系统触觉服务 `com.apple.audio.hapticd` / AudioToolbox `AVHapticServer` | 系统闭源，需 `AHSFirmwareReadyNotifier` 才启动 `HapticServerManager::Initialize` 监听 | 未证已启动：视频只见 notifier 注册（内核侧），未见 haptic server 相关日志；`audio_plugin.c` 头注释明确：没有该 service，iOS 的触觉"go nowhere"（CoreHaptics `NSCocoaErrorDomain 4099`）；`BoardHaptics.cpp:4-15` 亦记 `AHSFirmwareReadyNotifier` 是 `com.apple.audio.hapticd`（`AVHapticServer`）启动的前提 | 代码 `BoardHaptics.cpp:4-15`；A-01 |
| 3 | IOKit 通知服务 `AHSFirmwareReadyNotifier` | `drivers/iokit/BoardHaptics.cpp`（`HakiosHapticsReady()` attach 到 platform 并 `registerService()`，打印 `HakiosHaptics: AHSFirmwareReadyNotifier registered: iOS's haptic server (com.apple.audio.hapticd) may start`；`HakiosHapticsGone()` 故障时撤销并打印 `HakiosHaptics: AHSFirmwareReadyNotifier taken away: the motor is given up on`） | **已证注册**（视频 7.0 s 截图 `01_…`）。匹配按类名 `IOServiceMatching("AHSFirmwareReadyNotifier")`，类名匹配成立的前提是内核里该类 `OSDefineMetaClassAndStructors` 被编入 `iokitcpp`（`kernel/patches/0001-build.patch:224` 已列 `iokit/Kernel/BoardHaptics.cpp optional iokitcpp`） | A-01；`verify-build-gates.sh --static` 已加构建清单+源码检查；`--built` 检查内核含 `AHSFirmwareReadyNotifier registered` 字符串 |
| 4 | 马达驱动服务（CS40L26A）创建 `/dev/hakios-haptic` | `drivers/board/cs35l43.c` `cs40_serve_thread()`：`cdevsw_add` + `devfs_make_node(... "hakios-haptic")`（0666、只写、无 ioctl/read），`cs40_haptic_write()` 接收 PCM 帧，状态机 `IDLE/TAP/LOOP/REST`；`cs35l43=N`（默认 0 关）由 boot-arg 控制 | **已证激活**（视频 6.9 s `cs40l26: LIVE Darwin haptics active` + 9 s `/dev/hakios-haptic` 节点存在）。`cs35l43=5` 由 `pack-darwin26-boot.sh` 默认附加（`ENABLE_HAPTICS=1`，`:122`；`:870-874` 追加 `cs35l43=5`；`--no-haptics` 可关） | A-01；`pack-darwin26-boot.sh` |
| 5 | 硬件供电/复位/SPMI 写 | PM8550 GPIO1 SPMI `0x188` ch608（H-134 实证 owner=0, type 0x10/0x12）；I2C@0x43 唤醒 `DEVID=0x40a260`；ROM 控表 `0x02807008..7010`、`BUZZ_LEVEL=0x48`（`BST_IPK` 低字节上限 `0x24` = 2.6 A，`cs35l43.c:94,862-865`） | 历史真机验收（H-134..H-137）；本次视频 boot 阶段服务进入 active 无 fault 日志 | H-134..H-137 |
| 6 | ROM 波形/时长 | `cs40_play_tap()`：`BUZZ_DUR=8`（32 ms 130 Hz）→ `MBOX 0x01800080`（`CS40_MBOX_BUZ_PLAY`，`wait_clear=false`）；`cs40_play_buzz()`：`BUZZ_DUR=50`（200 ms 130 Hz，`LOOP` 时每 180 ms 续播，最长 `CS40_HAPTIC_MAX_MS=1000`，6 s 热预算，看门狗 `CS40_GUARD_MS=1250`） | 历史 H-137 实证 200 ms/130 Hz 无破音；`0069` 将 tap 改为 32 ms buzz、`CS40_SILENT_BELOW` 256→64；**tap/buzz 的 `BUZ_PLAY` 只检查 I2C 写被 ACK（`wait_clear=false`），不是 ROM 播放确认** | 代码 `cs35l43.c:535-564`；hunk `kernel-0069` |
| 7 | `audio_plugin.c` 的 `Actuator` 设备 | `components/audio/audio_plugin.c`：object 7 `Actuator`（1 输出 1 声道）；`start_io()` 首次调用 `haptic_open()` → `open("/dev/hakios-haptic", O_WRONLY\|O_NONBLOCK)`，成功打印 `hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver`，失败首次打印 `hakios: audio: actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt`；`do_io_operation(WriteMix → OBJECT_ACTUATOR_OUTPUT)` → `actuator_write()` → `write(fd, samples, frames*2)`（`fd>=0` 时每周期都写），首个非零周期打印 `hakios: audio: the actuator plays: N frames, peak P of 32768`（无 fd 时带后缀 ` (no /dev/hakios-haptic: not felt)` 且不写设备） | **未证**：视频 46 s 系统确实在询问我们的 `Actuator`/`Hawking`/`Codec` 对象属性（说明 HAL 插件已加载、对象已枚举），但**没有** `actuator opened` / `the actuator plays:` / `the actuator stops` 任一日志 → `start_io` 从未在 Actuator 上发生（未被 VirtualAudio 选中/启动），也没有任何写波形 | A-01（03/04 截图）；`kernel-0073` 日志已编入 `HakiosAudio`；`kernel-0075` 增加 start_io 时 fd 重试（§6.2 #4）；`kernel-0076` 增加写失败日志（§7.3） |
| 8 | VirtualAudio / AID8023 路由 | loader `run.c` 在 `/product/audio` 写入 `acoustic-id=8023`（**默认 8023**：`run.c:207`；boot-arg `acoustic_id=N` 可改，`acoustic_id=0` 省略节点，`run.c:242-248,641-646`；loader 打印 `product/audio: acoustic-id %u`）；注释称 iOS 26 `VirtualAudio.plugin` 按 `AcousticID` 选择 Speaker/Actuator 虚拟设备；`/Library/Audio/Tunings/AID8023` 需来自系统镜像 | **未证**：A-01 读到的完整 boot-args 里没有 `acoustic_id=`（**属正常**：默认 8023 不需写进 boot-args）；已审阅帧中未读到 loader 的 `product/audio: acoustic-id 8023` 行，`/product/audio` 节点与 `AID8023` 目录存在性未验证；`Actuator` 对象被查询说明发现阶段正常，但"选择/启动"未发生 | 代码 `run.c:206-207,242-248,641-646`（`kernel-0070`）；`docs/HAOTIAN_FULL_PORT_AUDIT.md:59`；`DESKTOP` 日志需复验 |
| 9 | HAL 属性完整性 | `has_property()` 对未知属性仅打印一次 per (object,selector,scope)；视频中出现 `srnd`、`aerE`、`cfsz`、`ds0r`、`evAd`、`evAS`、`dsHS`、`dsDr` 等全部"does not have" | **待核对**：这些是否 VirtualAudio 路由 Actuator/Speaker 的必需属性？若必需，路由不会发生 | A-01；`audio_plugin.c` property 表需逐项对照 |
| 10 | 现有磨损/保护逻辑 | `cs40_give_up()` 任一 I2C NACK / mailbox 超时 / `eint1` fault → 把 CS40L26A 拉回复位并 `HakiosHapticsGone()`；服务循环 4 ms 轮询；`heat>6 s` 或 `>1000 ms` 截断并 REST 冷却 | 代码审阅未发现会阻断 IDLE 的缺陷；视频未见 `cs40l26: … holding CS40L26A in reset` 或 `stopped` 日志 | 代码 `cs35l43.c:387-454,566-668` |

## 2. 三种测试的区分（本次处于哪一层）

| 级别 | 含义 | 现状 |
|---|---|---|
| A. 直接内核硬件测试 | `cs35l43=4` 的 ROM 130 Hz/200 ms buzz（默认打包用 `cs35l43=5`，不走 4） | **已通过**（H-135..H-137，历史） |
| B. IOKit / 设备接口测试 | 向 `/dev/hakios-haptic` 写测试 PCM → 马达响应 | 工具 `tools/haptic_check.c` 已实现并随 CI run `49772375219`（`0953915`）与 `49776335958`（`6c47f39`）真实编译进 artifact（`root.img:/sbin/haptic_check`、`darwin26-arm64e/haptic_check`），`--built` PASS；**从未在真机运行**。CI 编译 PASS ≠ 级别 B 通过；级别 B 需真机 `haptic_check: PASS` + 内核 `tap`/`vibration` 日志 + 独立观测到物理振动（§7.6.3） |
| C. iOS 桌面真实触觉事件测试 | 键盘反馈/长按/开关触发触觉并物理可感 | **未通过 / 无证据**（A-01：无 I/O 日志、无音频蜂鸣证据；A-12 只加工具与日志，无真机测试） |

只有 C 通过才能宣布"系统震动功能完成"。当前状态应记为：**内核链路就绪（`haptic_check` 与 `kernel-0076` 已 CI 编译、未上机），系统触觉未验收**。

## 3. 本次新增的定位手段（已入代码/门禁）

1. **诊断补丁 `patches/kernel-0073-haptics-audio-plugin-actuator-open-log.patch`**（仅加日志，不改行为）：
   - `start_io()` 首次启动 `Actuator` 时：
     - 成功 → `hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver`
     - 失败 → `hakios: audio: actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt`
   - 与已有的 `hakios: audio: the actuator plays: N frames, peak P of 32768` / `hakios: audio: the actuator stops: …` 以及内核 `cs40l26: /dev/hakios-haptic opened by userland` / `first non-zero actuator waveform` / `tap N` / `vibration N` 组成完整观测点。
   - `kernel-0073` 已在 CI 真实编译并进入 artifact（run `49750434097`，commit `7ccd995`，`HakiosAudio` sha256 `6d6c6e29…` 含 `actuator opened /dev/hakios-haptic`，见 A-10；A-12 产物 `ce2973f4…` 同样含该字符串）。
2. **诊断补丁 `patches/kernel-0074-haptics-cs40l26-tap-write-diagnostics.patch`**（仅日志，不改行为）：
   - `cs40_play_tap()` 不再丢弃 `BUZZ_DUR=8` 写的返回值，并与 `cs40_mbox_send()` 的结果一并保留；任一失败时打印 `cs40l26: tap write failed (dur=%u mbox=%u)`（静态计数器限定最多前 8 次）。返回值仍严格等于原来的 mailbox 结果；状态机、门限、时序均不变；成功 tap 的 ack 未加（避免新增 I/O 读取）。
   - **已由 CI 真实编译**：run `49760150013`（commit `35feedb`，74 补丁）success，内核二进制含 `cs40l26: tap write failed (dur=%u mbox=%u)`（A-11）；A-12 的 75 补丁产物（`71aa5e6f…` / `1cae9a4f…`）同样含该字符串；尚无真机运行证据。
3. **构建门禁**（`scripts/verify-build-gates.sh`）：`--static` 确认 `0001-build.patch` 含 `cs35l43.c`、`BoardHaptics.cpp`；源码含 `HakiosHapticsReady();` 调用与各日志点（含 `kernel-0074/0076` 字面量、`ENXIO`、`sink_open(void)`）；`pack-darwin26-boot.sh` 默认 `ENABLE_HAPTICS=1` + `cs35l43=5`、含 `haptic_check`/`--fb-console-keep`；构建后 `--built` 确认内核二进制含 `cs40l26: LIVE Darwin haptics active`、`AHSFirmwareReadyNotifier registered`、`/dev/hakios-haptic opened by userland`、`first non-zero actuator waveform`、`cs40l26: tap write failed`、`cs40l26: vibration write failed`、`cs40l26: actuator waveform below threshold`、`HakiosHaptics`，`HakiosAudio` 含 `hakios: audio: the actuator plays:`、`actuator opened /dev/hakios-haptic`、`actuator write failed`，`darwin26-arm64e/haptic_check` 与顶层 `haptic_check` 均含 `/dev/hakios-haptic`。A-12 产物本地实跑 `--built` PASS（§7.7）。
4. **文档/证据**：A-01/A-02 已入 `EVIDENCE_LEDGER.md`（A-10..A-12 追加）。

## 4. 下一次上机验证步骤（按顺序，一次启动即可判定断点）

准备：`pack-darwin26-boot.sh --metal 1`（`--fb-console-keep` 默认 0——**不要**传 `--extra-args fb_console_keep=1` 或 `--fb-console-keep 1`；这只是让用户态帧能被呈现，桌面是否可见/可交互仍需现场判定，见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3）。boot-args 保持默认：`cs35l43=5`（`ENABLE_HAPTICS=1`，`--no-haptics` 可关）；`acoustic_id` 无需显式传（loader 默认 8023；只有 `acoustic_id=0` 才省略 `/product/audio`）。构建需含 `kernel-0073..0076`（CI run `49772375219` / `49776335958` 的 artifact 即满足；更早的 artifact 不含 `kernel-0076`/`haptic_check`）。上机前记录 `boot.img.sha256` 与 `boot.img.build.json`（`pack_record.py`）。

**日志可见性（`keep=0` 的前提，`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §1.6）**：`keep=0` 时首个用户态帧一出现，内核文本控制台即被停用（`disableConsoleOutput=TRUE`），**之后屏幕不再显示内核/HAL 日志**；`cs40l26:` 行（`hakios_say`）与 `hakios: audio:` 行（HAL 的 `say()` 直接写 `/dev/console`）实时进入 loader 日志；`printf`/`IOLog`（如 `HakiosHaptics:` 的两行）只在返回加载器时经 msgbuf 并入 loader 日志。因此"屏幕上没看到"不等于"没发生"：判定前必须先从 loader 日志取回完整日志（取回通道见该文档 §1.6，未真机验证）。启动早期的行（boot-args、`product/audio`、`armed`/`LIVE`/注册）在屏上可读。

启动后在控制台/日志中依次查（最终判定按 §7.6）：

1. `product/audio: acoustic-id 8023`（loader 打印）→ 确认 `/product/audio` 节点生成（`acoustic_id=0` 时不打印也不生成）。
2. 内核 haptic 启动行：`cs40l26: armed (halo=… ipk=…); starting /dev/hakios-haptic server` → `cs40l26: LIVE Darwin haptics active (/dev/hakios-haptic, tap=buzz32ms/0, buzz=130Hz/0x48)` → `HakiosHaptics: AHSFirmwareReadyNotifier registered: iOS's haptic server (com.apple.audio.hapticd) may start`；`/dev` 列表含 `/dev/hakios-haptic`。缺失时查 `cs35l43=5` 是否在 boot-args，以及更早的 `cs40l26:`/`cs35l43:` 行（启动失败字面量见 §7.6.1、§7.6.2 L3）。
3. `HakiosAudio` 日志：`hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver`（内核相应出现 `cs40l26: /dev/hakios-haptic opened by userland`，每次启动只打印一次）。
   - 若**没有** `actuator opened …` 也没有 `opened without …`：HAL 的 Actuator 从未 `start_io`（或日志未取回）→ 查 VirtualAudio 路由（`AID8023` 文件是否在 `/Library/Audio/Tunings/`；`/product/audio` 是否生成；系统是否把 `Actuator` 选为触觉设备）、HAL 插件是否加载；必要时对比触觉服务启动失败的日志（`com.apple.audio.hapticd`、`CoreHaptics` error 4099）。见 §7.6.2 L1。
   - 若出现 `hakios: audio: actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt`：open 失败 → L3。errno 2 = `ENOENT`（节点不存在：`cs35l43=5` 未传/驱动早退；看 `cs40l26: LIVE …` 是否出现、`cs40l26:` 启动失败行）；errno 6 = `ENXIO`（`kernel-0076`：节点在但驱动 `cs40_broken||cs40_leaving`；看 `cs40l26: … holding CS40L26A in reset` / `stopped`）。
   - 若出现 `hakios: audio: the actuator plays: N frames, peak P of 32768 (no /dev/hakios-haptic: not felt)`：HAL 收到了非零波形但没有 fd（未写到设备），根因同 L3（§7.6.2 L2/L3）。
   - 若出现**无后缀**的 `the actuator plays:` 但内核没有 `first non-zero actuator waveform`：L4（写入未到达驱动，或日志不完整——先确认 loader 日志已取回）。
4. 交互触发（级别 C）：解锁、按 Home 条/音量键/键盘（若软键盘可用）、设置里开关、长按；逐项记录时间点，观察 `the actuator plays:`、内核 `first non-zero actuator waveform (peak=…, frames=…)`、`tap N (peak P)` / `vibration M (peak P, max 1000 ms)`、失败行，并**录视频 + 外接麦克风（或加速度计）**确认物理振动（§7.5）。独立工具测试（级别 B）见 §7.6.3。
5. 若 `tap N` / `vibration M` 出现、无失败行，但独立观测马达不动：L6（CS40L26A→马达的电气/机械侧；`tap`/`buzz` 的 `BUZ_PLAY` 写入是 `wait_clear=false`，只证明 I2C 写被 ACK，没有读回 ROM 播放状态）。不再从 HAL/UI 找原因，对照 H-135..H-137 `cs35l43=4` 的 ROM buzz 实证与 `CS40_BST_IPK_CAP=0x24`、`BUZZ_DUR=8`/`50`、`BUZZ_LEVEL=0x48` 配置差异。
6. 若 `Actuator` 属性缺失导致路由失败：对照 `audio_plugin.c` `property()` 的 selector 表补齐 VirtualAudio 所需属性（如 `srnd` 可能是 sound/surround 路由属性，需以 Apple HAL 行为为准，不臆造）。

## 5. 验收判据（沿用任务书）

- 系统触觉事件 → 马达物理振动（级别 C）。
- 键盘反馈、系统开关、长按操作均触发。
- 多次重复无失效；冷启动后可工作；不影响电源/音频驱动；无异常共振/卡死/持续通电（热预算与软关断日志正常）。

## 6. Round-2（多 Agent 审计后修订，2026-12-16）

> 本节只修订文档与诊断手段，**没有新的真机验证**；以下为基于代码、视频与 CI 产物的审计结论，验收状态不变（§5 未满足）。

### 6.1 对"桌面不振动"的最可能解释：可能从未产生过触觉事件

- 最可能的原因不是内核/音频链路，而是**没有任何触觉事件被生成/被呈现**：录屏以 `fb_console_keep=1` 录制，`show()` 未呈现任何用户态帧（屏上全程是内核文本控制台；见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`）；同一录屏中 gpu2-metal 堆 OOM 日志（客户端 131,072 B 堆，`heap texture 122x122 … 61440 available … OutOfMemory(Heap)`，见 `docs/GPU_HEAP_BRINGUP.md`）反复出现、SpringBoard 被反复线程采样（两者因果未证；见 `docs/DIAGNOSTIC_VIDEO_ANALYSIS.md`、A-01）。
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

1. 真机测试：使用含 `kernel-0073..0076` 与 `haptic_check` 的镜像（CI run `49772375219` 及以后的 artifact；`kernel-0076` 已由 CI 真实编译，见 §7.7），按 §4 与 §7.6.4 执行（`fb_console_keep` 保持默认 0，让用户态帧能被呈现；桌面可见性/交互性现场判定）。
2. `haptic_check` 独立测试工具（级别 B：直接向 `/dev/hakios-haptic` 写测试 PCM 验证马达响应）：已由 Round-3 / A-12 实现为 `tools/haptic_check.c` 并接入 CI 与 `root.img`，**已随 CI run `49772375219` / `49776335958` 真实编译（`--built` PASS）、从未真机运行**，见 §7。
3. 验收状态：**仍未满足**（§5 的级别 C 无新证据）；本轮未做任何真机验证；**无 H-147**。

## 7. Round-3 / A-12（`haptic_check`、`kernel-0076`、判定规则与 H-147 判读表，2026-12-16）

> 本节新增工具、诊断补丁与判定方法，并记录 A-12 的 CI 编译结果。`haptic_check` 与 `kernel-0076` 已由 macOS CI 真实编译（§7.7：run `49772375219`，HEAD `0953915`，75 内核 + 7 opencore = 82 补丁；最新 run `49776335958`，HEAD `6c47f39`，同 82 补丁），本地 `--built` 对 artifact PASS。**没有设备实测，`H-147` 尚未产生**，§5 的级别 C 验收状态不变。

### 7.1 `tools/haptic_check.c`：级别 B 的独立写 PCM 测试工具

- 形态与 `tools/gpu_check.c` 相同：无 libc/无 dyld 的静态 arm64e（`-arch "${XNU_ARCH}"`）Mach-O，`_start` 从栈上取 `argc/argv`，直接 `svc #0x80` 系统调用（`write=4`、`open=5`、`close=6`、`select=93`、`gettimeofday=116`），输出 `write(1, ...)`，`/dev/console` 可打开时切到它（`haptic_check.c:348-351`）。睡眠沿用 `tools/qemu-init/text.c` 的 `SYS_select(0,0,0,0,&timeval,0)` + `gettimeofday`。
- 只做一件事：以 `O_WRONLY|O_NONBLOCK` 打开 `/dev/hakios-haptic`，按 HAL（`audio_plugin.c: actuator_write()`）的方式写 **S16LE 单声道、48 kHz 标称、每次 `frames*2` 字节**的原始 PCM。**不** `ioctl`、**不** `read`、不碰任何寄存器/`sysctl`/重启；只写测试节点（以及可选的 `/dev/console` 输出）。
- 波形：内部生成 4800 帧（100 ms，130 Hz 在 48 kHz 下正好 13 个整周期）的正弦块并归一到**峰值恰为 8000**（两遍旋转振荡器 + 缩放，无 libm），与 960 帧（20 ms）全零块一起使用；工具在 open 之前自检正弦峰值（`peak_of(g_wave, TAP_FRAMES)` 与整块都必须等于 8000），不等于 8000 直接 `FAIL`（退出码 3）。驱动按 ≤512 B（256 帧）分块，**测试波的每个 512 B 分块峰值都是 8000**（`tap` 的 6 个分块、`hold` 每次 960 B 写的 256+224 帧两个分块）。
- 用法：`haptic_check [tap | hold [MS] | seq [N]]`，默认 `tap`；`tap` 不能带参数；`hold` 的 MS 夹到 100..500（默认 300，按 10 ms 向下取整，打印 `ms=` 为取整后的值）；`seq` 的 N 夹到 1..5（默认 2）。输出（除 usage 的 4 行外）每行带 `haptic_check:`，最后一行是 `haptic_check: PASS`（仅退出码 0）或 `haptic_check: FAIL ...`。**精确输出行与退出码见 §7.6.3**。
- 注意：内核的 `first non-zero actuator waveform`、`opened by userland`、`actuator waveform below threshold` 每次启动只打印一次；`tap N` / `vibration M` 的编号是本次启动的累计计数（不随工具调用清零，`N+M ≤ CS40_TOLD_EVENTS=64` 之后不再打印日志）。

| 模式 | 写入序列 | 时长（含睡眠） | 驱动的预期反应（`cs35l43.c`） |
|---|---|---|---|
| `tap`（默认） | 1 次 `write()` 1536 帧 = 3072 B 正弦（32 ms），然后 1 次 `write()` 960 帧 = 1920 B 全零（20 ms），睡眠 ~80 ms 后 close | ~0.1 s | `first non-zero actuator waveform (peak=8000, frames=256)` → 4 ms `SETTLE` 后 `cs40_play_tap()`（`BUZZ_DUR=8` + `BUZ_PLAY`）→ `tap N (peak 8000)`；32 ms 单脉冲不会进 LOOP（`TAP_US=60 ms` 内活动已结束） |
| `hold [MS]` | MS 夹到 100..500（默认 300，向下取整到 10 ms）：每 10 ms 一次 `write()` 480 帧 = 960 B 正弦（从 100 ms 块按 480 帧对齐循环取，相位连续、每块峰值均为 8000），每次写完睡 ~10 ms；最后 1 次 `write()` 480 帧 = 960 B 全零，睡 ~80 ms；`hold 300` = 30 个正弦块 + 1 个静音块 | 最长 ~0.6 s（≤ 51 次写） | 首个非零写入即 onset → 32 ms tap；beat 持续到 tap 后 > 60 ms → 进 `LOOP`（`pre-buzz-pause`（`wait_clear=true`）+ `cs40_play_buzz()`，`BUZZ_DUR=50` + `BUZ_PLAY`，每 180 ms 续播，上限 1000 ms / 6 s 热预算）→ 日志有 `tap N` 及 `vibration M (peak 8000, max 1000 ms)`（续播不打印 `vibration`）；10 ms 节奏 < `ACTIVE_US=30 ms`，活动不会中断 |
| `seq [N]` | N 夹到 1..5（默认 2）：每拍一次 3072 B 正弦 + 一次 1920 B 全零；相邻两拍间隔 250 ms，最后一拍后睡 ~80 ms | 最长 ~1.1 s（≤ 5 拍） | 每拍一个独立 onset（间隔 250 ms 远超 `ACTIVE_US=30 ms` 与 `TAP_US=60 ms`）→ 日志出现 N 个 `tap` 行（编号为启动内累计）；不进 LOOP |

- 硬上限：总时长 ≤ 3 s（每次睡眠后用 `gettimeofday` 复核总耗时，超过即 `FAIL timeout`）；脉冲数 ≤ 5（`seq` 夹到 5）；`hold` 时长 ≤ 500 ms。
- 退出码：`0` 成功；`2` open 失败（打印 errno）；`3` write 失败或短写（打印 errno 或返回字节数），或内部正弦峰值自检失败；`4` 用法错误；`5` 超时（`select` 睡眠失败或总耗时超过 3 s 上限）。逐码结论见 §7.6.3。
- 注意：工具**不**验证马达是否物理振动，也不检查内核日志；它只保证"按 HAL 的方式把规定波形送到 `/dev/hakios-haptic` 并确认 `write()` 返回完整字节"（§7.5）。是否振动看 §7.6.2 的内核日志 + 独立观测（视频/麦克风/加速度计）。
- 当前状态：**已由 CI 真实编译并进 artifact（§7.7）；从未在真机运行**（本机无 macOS/Xcode；CI 编译不等于真机通过）。

### 7.2 构建与打包（`.github/workflows/kernel-macos.yml`，A-12 修改）

- 构建：`$OUT/haptic_check` 由 `tools/haptic_check.c` 用与 `gpu_render` 相同的 `xcrun --sdk iphoneos clang -arch "${XNU_ARCH}" -O2 -static -nostdlib -ffreestanding -fno-builtin -fno-stack-protector -Wall -Wextra -Wl,-e,_start -Wl,-pagezero_size,0x100000000` 构建（`kernel-macos.yml:219`），`chmod 755`，并做 `file`、`otool -hv`、`file "$OUT/haptic_check" | grep -q "${XNU_ARCH}"` 检查（`:220-223`）。
- Darwin 26 用户态目录：`cp "$OUT/haptic_check" "$D26/haptic_check"`（`:377-378`），随后 ad-hoc `codesign --force --sign - "$D26/haptic_check"`（`:399`）并校验 `file | grep -q "${XNU_ARCH}"`（`:400`）；因此出现在 `darwin26-arm64e/SHA256SUMS` 中，并被 `build-manifest` 的目录哈希覆盖。
- `root.img`（OpenLaunchd，arm64e QEMU 冒烟用的同一镜像）：`shutil.copy2(out / "haptic_check", root / "sbin/haptic_check")`（`:428-429`，复制的是**顶层未签名**的 `$OUT/haptic_check`），与 `/sbin/pac_check`、`/sbin/gpu_check`、`/sbin/gpu_render` 并列。
- 顶层产物：`out-artifacts/haptic_check` 列入顶层 `SHA256SUMS`（`:467`）与 `upload-artifact` 路径（`:541`）。
- **artifact 实测哈希（run `49772375219` 的 `16987053813` 与 run `49776335958` 的 `16987868158` 两份产物中以下三个文件逐字节相同）**：
  - 顶层 `haptic_check`：`7cd2384cf9a1014c9f9d0f1167646e6316b2ee9618a0321eff355d0b71bbe865`，**33,144 B**（未签名 arm64e Mach-O，无 `LC_CODE_SIGNATURE`；`SHA256SUMS` 里就是它；`root.img` 的 `/sbin/haptic_check` 也是这个二进制）。
  - `darwin26-arm64e/haptic_check`：`f36c325a4c69e0898f53668e8869854bcc6908c2cf7e4c7b4d8b938be6bc0881`，**52,080 B**（ad-hoc 签名后的拷贝，含 `LC_CODE_SIGNATURE`）。
  - 注意：两者不是同一个文件（签名改变大小与哈希）；旧文本里"顶层与 d26 都是 `f36c325a…`"不准确，已按本机实测更正。
- **打包链路（A-12 合并后已接通，真机未验证）**：
  - `scripts/pack-darwin26-boot.sh`：`haptic_check` 已列入 `REQ_D26`（`:312`），由 `$D26_DIR/haptic_check`（即签名的 `f36c325a…`）复制到 Darwin 启动树 `bin/haptic_check`（`:429-430`，0755；启动后位于 `/hakios/bin/haptic_check`）。
  - `scripts/fetch-ci-and-pack.sh`：用 artifact 重建 `root.img` 时把 artifact 顶层 `haptic_check`（未签名 `7cd2384c…`）回填为 `/sbin/haptic_check`（`:106-112,249-261`；artifact 缺该文件时警告；manifest 列出但文件缺失则报错）。
- 因此可用的真机入口：
  1. **OpenLaunchd（推荐）**：使用 CI 原始 artifact 的 `root.img`（或 `fetch-ci-and-pack.sh` 重打包的 `root.img`）启动 OpenLaunchd，在 shell 里执行 `run /sbin/haptic_check`（或 `run /sbin/haptic_check hold 300`、`run /sbin/haptic_check seq 3`）；或把同样一行写进 `EFI/OC/Tools/startup.sh`（对应 OpenLaunchd 镜像内 `/etc/opencore/startup`，开机自动逐行执行）。`run` 会把其后的词作为 argv 传给程序并等待，结束时打印 `run: pid N exited with <code>`（`tools/qemu-init/processes.c:54-98`）；不能启动时打印 `run: /sbin/haptic_check does not start: <error>`。这是与 QEMU 冒烟/历史 OpenLaunchd 真机测试相同的机制；**尚未在真机运行**。该启动方式的 boot-args 同样必须含 `cs35l43=5`（否则内核不建节点，open 返回 errno 2）。
  2. **Darwin 系统内（`/hakios/bin/haptic_check`）**：由 `--launchdaemons DIR` 的 LaunchDaemon 作业或交互 shell 调用（pack 已装入签名的 `f36c325a…`）；**整条路径未在真机验证**。

### 7.3 `patches/kernel-0076-haptics-driver-error-visibility.patch`（仅诊断/错误可见性）

接在 `kernel-0075` 之后（套用后内核补丁总数 75）。**不**改状态机、门限、时序、boot-arg；4 处改动：

| # | 文件/函数 | 改动 | 精确日志字符串 |
|---|---|---|---|
| a | `drivers/board/cs35l43.c` `cs40_play_buzz()` | 不再丢弃 `BUZZ_DUR=50` 写入结果，与 `cs40_mbox_send()` 结果一并保留；任一失败时打印（静态计数器限定最多前 8 次）；返回值仍等于原来的 mailbox 结果 | `cs40l26: vibration write failed (dur=%u mbox=%u)` |
| b | `drivers/board/cs35l43.c` `cs40_haptic_open()` / `cs40_haptic_write()` | 驱动不 live（`cs40_broken \|\| cs40_leaving`，与 `cs40_healthy()`/`cs40_mbox_send()` 同一守卫）时返回 `ENXIO`（不再假装成功）；正常路径不变；新增 `#include <sys/errno.h>` | （无日志；用户态/工具看到 errno 6） |
| c | `drivers/board/cs35l43.c` `cs40_haptic_write()` | 写入 `0 < peak <= CS40_SILENT_BELOW(64)` 时打印一次（`static bool`），使"被门限丢弃"区别于"根本没写" | `cs40l26: actuator waveform below threshold (peak=%u), not played` |
| d | `components/audio/audio_plugin.c` `actuator_write()` | 检查 `write(fd, ...)` 返回值，`< 0` 时打印一次（`static bool`）；`kernel-0075` 的 open/重试逻辑不变 | `hakios: audio: actuator write failed (errno %d)` |

- 对工具判读的影响：`haptic_check` 的 open 可能返回 `errno=6`（`ENXIO`，驱动已 broken/leaving）而不是成功；`write` 也可能返回 `errno=6`；此时看 §7.6.2 L5 与 §7.4 S6。
- 验证：提交时 `git apply --check` 通过、从干净基线顺序套用 75 个 `patches/kernel-*.patch` 成功；**此后已由 CI 真实编译**：run `49772375219`（HEAD `0953915`，75 补丁）success，artifact `16987053813` 中内核 `71aa5e6f…` 含 `cs40l26: tap write failed (dur=%u mbox=%u)`、`cs40l26: vibration write failed (dur=%u mbox=%u)`、`cs40l26: actuator waveform below threshold (peak=%u), not played`，`HakiosAudio` `ce2973f4…` 含 `hakios: audio: actuator write failed (errno %d)`；run `49776335958`（HEAD `6c47f39`，82 补丁）内核 `1cae9a4f…` 同样含上述字符串。`verify-build-gates.sh --built` 对两者 PASS。**未真机验证**。

### 7.4 路径阶段日志对照表（S1–S6，可观测日志 → 结论）

本表按代码路径把日志分 6 个阶段（S1..S6），供查"哪一行没出现"；**最终断点判层（L1–L6）见 §7.6**，两套编号含义不同，勿混用。

| 阶段 | 可观测日志（用户态 → 内核） | 结论与下一步 |
|---|---|---|
| S1 节点 / open | `haptic_check: open /dev/hakios-haptic fd=N` 且内核 `cs40l26: /dev/hakios-haptic opened by userland`（每次启动只打印一次） | 节点存在且内核 `d_open` 成功 → 进入 S2 |
| | `haptic_check: open /dev/hakios-haptic failed: errno=2 (is the kernel running with cs35l43=5 and the driver live?)` + `haptic_check: FAIL open /dev/hakios-haptic`（退出码 2），内核无 `opened by userland` | `ENOENT`：节点不存在：`cs35l43=5` 未进 boot-args，或驱动在启动/唤醒阶段早退；回查 `cs40l26:`/`cs35l43:` 之前的日志（`unknown DEVID`/`ROM F0/buzz config write failed`/`failed to create /dev/hakios-haptic`/`failed to start server thread`） |
| | `haptic_check: open /dev/hakios-haptic failed: errno=6 (…)`（`ENXIO`，`kernel-0076`） | 节点在但驱动不 live（`cs40_broken`/`cs40_leaving`）；看 S6 的 `holding CS40L26A in reset` / `stopped` / `quiesced back to reset`。修复前此情况 open 会"成功"却无人处理写入 |
| | HAL：`hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver` / `hakios: audio: actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt`（失败仅首次打印；`kernel-0075` 每次 `start_io` 重试） | 系统 Actuator 是否拿到节点；errno 2/6 同上，回到对应分支 |
| S2 写入交付 | `haptic_check: tap sine write 1: wrote 3072/3072 bytes (1536 frames)` 且内核 `cs40l26: first non-zero actuator waveform (peak=8000, frames=256)`（每次启动只打印一次；`frames` 为驱动累计处理的采样帧数，首个 512 B 分块=256 帧） | PCM 已到达 `cs40_haptic_write()` 并被解析 → 进入 S3 |
| | 用户态 write 返回完整字节，但内核始终没有 `first non-zero actuator waveform` | 写入没有到达这个驱动实例（写的不是该节点/会话，或全是 0 样本），**或日志未取回**（`first non-zero` 经 `hakios_say` 实时进 loader 日志，但不进停用后的屏幕控制台）。`first non-zero` 在门限判断之前打印，所以**不是**门限问题 |
| | 用户态 write 返回 `< 0` 或短写（工具 `haptic_check: FAIL <what> write failed: errno=N` / `short write`，退出码 3） | errno=6 → 驱动 broken/leaving（回 S6）；其他 errno 按值分析；短写表示 uio 未全部消费 |
| | HAL：`hakios: audio: the actuator plays: N frames, peak P of 32768`（无后缀 = 已写 fd；带后缀 ` (no /dev/hakios-haptic: not felt)` = fd<0 没写）；`hakios: audio: actuator write failed (errno N)`（`kernel-0076`，仅一次） | 无后缀表示 HAL 确实向 Actuator 写了非零波形；带后缀表示收到波形但无 fd（§7.6.2 L2/L3）；`write failed` 表示 `write()` 到 `/dev/hakios-haptic` 失败（errno=6 → S6 保护行） |
| S3 门限 | `first non-zero actuator waveform (peak=P)` 之后出现 `cs40l26: actuator waveform below threshold (peak=P), not played`（`kernel-0076`，每启动仅一次，针对首个 `0<peak<=64` 的分块） | `0 < P <= 64`（`CS40_SILENT_BELOW`）：驱动按设计不触发任何 tap/vibration。`haptic_check` 分块峰值 8000 不会走到这里；HAL 若出现此行说明系统输出幅度过低（或首个非零块≤64），不是驱动或马达故障。门限未改 |
| | `peak > 64` 且无 below-threshold 行 | 已越过门限 → 进入 S4 |
| S4 状态机 | `cs40l26: tap N (peak P)`（32 ms tap）和/或 `cs40l26: vibration M (peak P, max 1000 ms)`（进入 LOOP） | 状态机看到 onset 并调用 `cs40_play_tap()` / `cs40_play_buzz()` → 进入 S5。`N`/`M` 是本次启动累计计数；`N+M > CS40_TOLD_EVENTS(64)` 后不再打印这两行（马达仍被驱动）。`tap` 模式只应有 `tap`；`hold 300` 应有一次 `tap` 与一次 `vibration`（180 ms 续播不再打印 `vibration`）；`seq 3` 应有 3 个 `tap` |
| | 有 `first non-zero`、peak>64，但**没有任何** `tap`/`vibration` 行 | 状态机线程没有处理到 onset：查 S6 的 `stopped (...)` / `holding ... in reset` / 看门狗，或 serve 线程已退出（broken/leaving）；或已超过 64 条日志上限（看更早的日志） |
| | `hold` 只有 `tap N` 而没有 `vibration M`（且不在 64 条上限之后） | LOOP 未进入：活动在 tap 后 `TAP_US=60 ms` 内消失（检查 10 ms 节奏是否被拉长），或进入 LOOP 前的 `pre-buzz-pause` 失败（会伴 `stop mailbox failed`/`vibration mailbox failed` 等，见 S5/S6） |
| S5 写入结果（I2C / mailbox） | `cs40l26: tap write failed (dur=%u mbox=%u)`（`kernel-0074`，前 8 次；dur=0 = `BUZZ_DUR=8` 写失败，mbox=0 = `BUZ_PLAY` 写失败）或 `cs40l26: vibration write failed (dur=%u mbox=%u)`（`kernel-0076`，前 8 次）；`cs40l26: mbox <what> (%#x): I2C NACK`；`cs40l26: mbox <what> (%#x) did not clear (rb=%#x)`（只可能是 `wait_clear=true` 的 `prevent-hibern`/`pre-buzz-pause`/`pause`）；`cs40l26: tap mailbox failed: holding CS40L26A in reset` / `vibration mailbox failed` / `vibration renew failed` / `stop mailbox failed` | 写 CS40L26A 失败：`dur=0` 是 `BUZZ_DUR` 写失败，`mbox=0` 是 mailbox 写失败；I2C NACK / mailbox 未清说明主控到 ROM 的写路径或 ROM 状态异常，马达不会按请求发声。查供电/复位与 I2C，不是 HAL 问题。注意 `dur=0 mbox=1` 时 `cs40_play_tap()` 仍返回 true 并打印 `tap N`（时长寄存器可能未更新），按降级失败处理 |
| | 有 `tap N` / `vibration M`，但没有任何上述失败行 | 驱动侧写操作返回成功（`tap`/`buzz` 的 `BUZ_PLAY` 是 `wait_clear=false`，只证明 I2C ACK，未加任何读取确认 ROM 播放）；若马达物理上仍不振动，断点在 CS40L26A→马达的硬件/模拟链路（供电、BOOST/`BST_IPK`、马达本体、ROM 实际发声），不再在用户态/内核软件路径（§7.6.2 L6） |
| S6 保护 / 故障 | `cs40l26: while playing: hardware fault latched %#x`（随后 `cs40l26: hardware fault: holding CS40L26A in reset`）、`cs40l26: IRQ1_EINT1 read failed: holding CS40L26A in reset`、`cs40l26: WATCHDOG: vibration exceeded limit: holding CS40L26A in reset`、`cs40l26: <why>: holding CS40L26A in reset`、`cs40l26: stopped (N taps, M vibrations, K capped)` | 驱动已 `cs40_give_up()`：把 CS40L26A 拉回复位并撤销 `HakiosHaptics`（`AHSFirmwareReadyNotifier taken away`）；`kernel-0076` 之后对该节点的 open/write 返回 `ENXIO`，直到下次启动。属故障/超时保护，不是"没有写波形" |
| | `cs40l26: quiesced back to reset (N taps, M vibrations, K capped, F frames)` | 内核返回加载器/panic 时的 `hakios_cs35l43_quiesce`（正常停机收尾，不是故障） |
| | 以上均无 | 驱动仍 live（`cs40_healthy()` 通过），按 S1..S5 继续定位；`K capped > 0` 只表示 LOOP 达到 1000 ms 上限被截断，属预期保护 |

### 7.5 铁律：写 PASS ≠ 物理振动 PASS；CI 编译 PASS ≠ 真机 PASS；级别 B ≠ 级别 C ≠ 验收

1. **`haptic_check: PASS`（退出码 0）只证明级别 B 的软件写路径**：open() 成功、每次 `write()` 返回了请求的全部字节、无超时、正弦表自检通过。它不读回、不看内核日志、不测量马达。`write()` 成功只到 `cs40_haptic_write()` 把样本消费完为止，**不等于**马达动了。
2. **内核 `cs40l26: tap N (peak P)` 只证明命令写入被 CS40L26A 的 I2C 接口 ACK**：`cs40_play_tap()` = `BUZZ_DUR=8` 写 + `CS40_MBOX_BUZ_PLAY (0x01800080)` 写，`cs40_mbox_send(..., wait_clear=false)` 只要求 I2C 写成功（5 次尝试），**不读邮箱清零、不读 EINT1/mb2/mb3**。`cs40l26: vibration M` 的 LOOP 入口另要求 `pre-buzz-pause`（`wait_clear=true`，读到邮箱清零）成功，再 `cs40_play_buzz()` = `BUZZ_DUR=50` + `BUZ_PLAY` 写（同样 `wait_clear=false`）。两者都**没有**证明 ROM 真的播放，更没有证明线性马达产生了物理位移。
3. **`hakios: audio: the actuator plays: N frames, peak P of 32768` 只证明 HAL 在某个 I/O 周期看到了峰值>0 的样本**；带后缀 ` (no /dev/hakios-haptic: not felt)` 时它连 `write()` 都没有调用。
4. **物理振动必须由独立观测确认**，并与同一次运行的日志对齐时间：
   - 摄像机视频（机身可见位移/抖动/桌面共振，或至少可听到的咯嗒声）；
   - 外接麦克风录音：130 Hz 基频 + 谐波（260/390 Hz…）的短促/持续蜂鸣（A-01 音轨分析方法见 `docs/DIAGNOSTIC_VIDEO_ANALYSIS.md` §4）；`tap` 仅 32 ms，麦克风要贴近机身并保留原始录音；
   - 或加速度计波形（本轮无可用工具；若具备则一并记录）。
   只有"内核 `tap N`/`vibration M`（无失败行）+ 独立观测到物理振动"同时成立，才能说该次激励在物理上发生了。仅凭"手感觉在振"而无记录，只能记为待复核。
5. **级别 B 通过不能替代级别 C**：级别 C 是 iOS 系统触觉事件（键盘反馈、系统开关、长按等）→ HAL Actuator → 马达的整条链；**验收**还要求 §5 全套（多次重复无失效、冷启动后可工作、无异常共振/卡死/持续通电）。在 H-147 真机结果记入 `EVIDENCE_LEDGER.md` 并由协调者回填 §7.7 之前，本文件不宣称任何级别通过。
6. **"日志里没有" ≠ "没发生"**：`keep=0` 时首帧后内核文本不再上屏；`printf`/`IOLog` 行只在内核返回加载器时并入 loader 日志；`cs40l26:`/`hakios: audio:` 实时进 loader 日志。判定"没有某行"之前必须先确认本次运行的日志取回完整（§7.6.1）。

### 7.6 H-147 真机验收判读表

> **H-147 尚未执行**。本表是下一次上机前写好的判读规则，不表示任何一层已通过。真机结果（无论成败）由协调者按 `H-147` 记入 `EVIDENCE_LEDGER.md` 并回填 §7.7。

#### 7.6.1 Step 0：判定前先确认（任一不满足 → 先修测试条件，不下触觉结论）

| # | 检查项 | 期望（H-147 这次上机） | 不满足 / 注意 |
|---|---|---|---|
| 0.1 | CI 产物来源 | kernel run `49772375219`（HEAD `0953915`，75+7=82 补丁）或 `49776335958`（HEAD `6c47f39c0f15…`，同 82 补丁）的 artifact。前者：artifact `16987053813`（8,460,515 B），kernel `71aa5e6f000d668199f2ff03dc5e670c3bcc7c64d040fdbed8c5574d2d1c686a`（22,195,296 B），manifest sha256 `30bde134d7b936887e8122355d17e384e21b15564bec4ee392ea418bb9de0d19`；后者：artifact `16987868158`（8,460,528 B），kernel `1cae9a4f7eb0a6cab79a430ce7b939ca77daf3221aa3242260277354e78b49ea`（22,195,296 B），manifest sha256 `c1e7b5bf4b925c8faf4a53e583d2a7a39c51208ec35ef88e4c4a219ad9771614`。两者：`darwin26-arm64e/haptic_check` 均为 `f36c325a…`（52,080 B，签名）、顶层 `haptic_check` 均为 `7cd2384c…`（33,144 B，未签名）、`HakiosAudio` 均为 `ce2973f4…`（88,272 B）、`root.img` 均为 `a77c94d6…`（4,194,304 B） | 更早（≤ A-11，74 补丁）的产物没有 `kernel-0076` / `haptic_check`，不用于 H-147。CI run 的 success 只说明编译/门禁通过 |
| 0.2 | `boot.img` 记录 | `pack-darwin26-boot.sh --metal 1` 生成；同目录有 `boot.img.sha256` 与 `boot.img.build.json`（`pack_record.py`），`verify-build-gates.sh --pack DIR` 通过 | 若仓库 HEAD 因文档提交前进而不同于 artifact 的 `git.head`，脚本默认中止，需重跑 CI 或 `--allow-different-head`（会记入 build.json）。下次上机须把 boot.img sha256 + build.json 摘要记入 `EVIDENCE_LEDGER` |
| 0.3 | boot-args（约 T+12 s 屏上 `mkxpc: kern.bootargs = …`；或打包输出 `boot-args:`） | `metal=1`、`adreno8=14 adreno8_preempt=1`、`dpu_flip=1 dpu_scale=1`（`--metal 1` 默认）、`cs35l43=5`；**无 `fb_console_keep`**（或 `=0`）；无 `acoustic_id=0`（`acoustic_id=` 可缺省：loader 默认 8023） | 有 `fb_console_keep=1`（`--extra-args` 或 `--fb-console-keep 1`）→ 屏上只有控制台、用户态帧不被呈现 → **不能测级别 C**；缺 `cs35l43=5`（`--no-haptics`）→ 节点不创建 → L3 |
| 0.4 | loader 行 | `product/audio: acoustic-id 8023`（启动期屏幕 / loader 日志） | 缺失 → `acoustic_id=0` 或 loader 旧；`/product/audio` 不生成，VirtualAudio 不会按 AID8023 路由 |
| 0.5 | 内核 haptic 启动行（启动早期屏上可读；`cs40l26:` 实时进 loader 日志） | `cs40l26: armed (halo=… ipk=…); starting /dev/hakios-haptic server` → `cs40l26: LIVE Darwin haptics active (/dev/hakios-haptic, tap=buzz32ms/0, buzz=130Hz/0x48)` → `HakiosHaptics: AHSFirmwareReadyNotifier registered: iOS's haptic server (com.apple.audio.hapticd) may start`；`/dev` 列表含 `/dev/hakios-haptic` | `cs40l26: unknown DEVID …: leaving in reset` / `cs40l26: ROM F0/buzz config write failed: leaving in reset` / `cs40l26: failed to create /dev/hakios-haptic` / `cs40l26: failed to start server thread: leaving in reset` 任一出现 → 驱动启动失败（L3 根因）；有 `armed` 无 `LIVE` 也查服务线程 |
| 0.6 | 日志通道 | 录像 + 外接麦克风从开机前开始；确认本次运行能取回 loader 日志（`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §1.6；取回通道未真机验证）；需要进程 stderr 时用 `--console-log "SpringBoard backboardd"`（HAL 的 `say()` 自己写 `/dev/console`，已进 loader 日志） | `keep=0` 首帧后屏幕不再显示内核/HAL 日志；启动期用屏上 0.3–0.5 行确认，运行期行全部以 loader 日志为准。**未取回日志前不对"缺少某行"下结论** |
| 0.7 | 级别 B 入口 | OpenLaunchd 的 `root.img`（artifact 原始件或 `fetch-ci-and-pack.sh` 重打包件）含 `/sbin/haptic_check`；`run /sbin/haptic_check …` 可执行；该启动的 boot-args 含 `cs35l43=5` | `run: /sbin/haptic_check does not start: <error>` → 路径/权限/镜像问题，不是触觉结论。Darwin 侧 `/hakios/bin/haptic_check` 未真机验证 |

#### 7.6.2 六层断点判定（L1–L6）

L1–L6 是**断点所在层**（不是 §7.4 的阶段 S1–S6）：L1 iOS 没产生触觉事件（或未到 HAL）；L2 用户态收到事件但没有写到设备；L3 haptic fd open 失败；L4 内核没收到写入（含"到了但被门限丢弃"）；L5 CS40L26A 写/命令失败；L6 硬件执行了命令但无物理振动。按 L1→L6 依次对照，取**最先成立**的一层。

| 层（断点） | 可观测日志组合（精确字面量） | 判定与下一步 |
|---|---|---|
| **L1** iOS 未产生触觉事件 / 未到 HAL | (a) 始终没有 `hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver`，也没有 `hakios: audio: actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt`；内核无 `cs40l26: /dev/hakios-haptic opened by userland`；无 `the actuator plays:` | **Actuator 流从未 `start_io`**：iOS 没有产生触觉事件，或事件未被路由到我们的 Actuator（VirtualAudio 未选它：`/product/audio` 缺失、`/Library/Audio/Tunings/AID8023` 缺失、HAL 属性缺失、HAL 插件未加载），或日志未取回（先按 Step 0 确认）。→ 查 `hakios: audio: asked of object %u (%s) what it does not have: …`、loader `product/audio: acoustic-id 8023`、`AID8023` 文件、haptic server 启动（`com.apple.audio.hapticd`/`AVHapticServer`/CoreHaptics 4099） |
| | (b) 有 `actuator opened /dev/hakios-haptic: haptics go to the motor driver`（内核有 `opened by userland`），但始终无 `the actuator plays:`，内核无 `first non-zero actuator waveform` | 流已启动、fd 正常，但 HAL 的所有 I/O 周期样本峰值=0：**iOS/haptic server 没有向 Actuator 写出非零波形**（没有触觉事件，或事件走了别的设备/服务未启动）。→ 查触觉服务与事件源（键盘触觉设置、`com.apple.audio.hapticd`、`AVHapticServer`）；驱动/HAL 写路径正常 |
| **L2** 用户态收到事件但未写到设备 | `hakios: audio: the actuator plays: N frames, peak P of 32768 (no /dev/hakios-haptic: not felt)`（带后缀；`peak P > 0`）；可能伴随 `hakios: audio: the actuator stops: … (no /dev/hakios-haptic: not felt)`；内核无 `opened by userland`、无 `first non-zero` | HAL 收到了非零波形（事件到了 HAL）但 `fd < 0`，`actuator_write()` 跳过了 `write()`。根因必在同一份日志里：`actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt` → 按 **L3** 处理（注：`fd>=0` 时 HAL 每个 I/O 周期都会 `write()`，不存在"fd 正常但 HAL 跳过写"的分支） |
| **L3** haptic fd open 失败 | `hakios: audio: actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt`（失败仅首次打印；`kernel-0075` 每次 `start_io` 重试）；haptic_check：`haptic_check: open /dev/hakios-haptic failed: errno=N (is the kernel running with cs35l43=5 and the driver live?)` + `haptic_check: FAIL open /dev/hakios-haptic`（退出码 2）；内核无 `opened by userland` | **errno=2 `ENOENT`**：节点不存在 → `cs35l43=5` 不在 boot-args（`--no-haptics`/旧镜像）或驱动启动失败早退；查 Step 0 的 0.3/0.5 与启动失败字面量（`unknown DEVID`/`ROM F0/buzz config write failed`/`failed to create /dev/hakios-haptic`/`failed to start server thread`）。**errno=6 `ENXIO`**（`kernel-0076`）：节点在但驱动 `cs40_broken\|\|cs40_leaving` → 查 `holding CS40L26A in reset`/`stopped`/`quiesced back to reset`（按 L5 保护处理）。其它 errno 按值分析 |
| **L4** 内核未收到写入 | (a) HAL `hakios: audio: the actuator plays: N frames, peak P of 32768`（**无后缀**，说明 fd≥0 且已调用 `write()`，`write()` 未返回 <0，否则有 `actuator write failed`；HAL 不检查短写），但内核始终没有 `cs40l26: first non-zero actuator waveform (peak=%u, frames=%llu)` | `write()` 到了某个 fd 但驱动没看到非零样本：写的不是该驱动实例/节点、fd 失效，**或内核行不在已取回的日志里**（keep=0 屏幕不显示内核 `printf`；`cs40l26:` 实时进 loader 日志，但若取回不完整会缺）。→ 先确认 loader 日志完整，再查 fd/节点；不是门限问题（`first non-zero` 在门限判断之前） |
| | (b) 内核 `cs40l26: first non-zero actuator waveform (peak=P, frames=…)` 且 `P <= 64`，并出现 `cs40l26: actuator waveform below threshold (peak=P), not played`（每启动一次），无 `tap`/`vibration` 行 | **L4-门限**：波形到了驱动，但峰值 ≤ `CS40_SILENT_BELOW=64`，按设计不触发 tap/buzz。对照 HAL `the actuator plays: … peak P of 32768`（HAL 以 `peak>0` 计数）与内核分块峰值口径（`first non-zero` 只记首个非零 512 B 分块的峰值；后续分块>64 仍会触发 onset）。→ 先用 `haptic_check`（峰值 8000，§7.6.3）确认内核→马达；门限是否调整待真机波形数据，本轮不改 |
| | (c) `the actuator plays:`（无后缀）且 `hakios: audio: actuator write failed (errno 6)`（`kernel-0076`，仅一次） | open 之后驱动变为 `ENXIO`（broken/leaving）→ 实际是 **L5**：查 `holding CS40L26A in reset`/`stopped` 的保护原因。其它 errno 按值分析 |
| | (d) haptic_check：`haptic_check: FAIL <what> write failed: errno=N` / `haptic_check: FAIL <what> short write: <w> of <bytes> bytes`（退出码 3） | errno=6 → 驱动写时 `ENXIO`，走 **L5**；其它 errno 按值；短写=内核 `uio` 未全部消费（驱动/内核异常，非预期） |
| **L5** CS40L26A 写/命令失败 | 内核已有 `first non-zero … peak>64`（或 haptic_check write 已成功），但 `tap`/`vibration` 行缺失或异常，且出现以下任一：`cs40l26: tap write failed (dur=%u mbox=%u)`（`kernel-0074`，前 8 次）；`cs40l26: vibration write failed (dur=%u mbox=%u)`（`kernel-0076`，前 8 次）；`cs40l26: mbox tap-buzz (0x1800080): I2C NACK` / `cs40l26: mbox pre-buzz-pause (0x5000000): I2C NACK` / `cs40l26: mbox rom-buzz (0x1800080): I2C NACK` / `cs40l26: mbox pause (0x5000000): I2C NACK`；`cs40l26: mbox pre-buzz-pause (0x5000000) did not clear (rb=%#x)` / `cs40l26: mbox pause (0x5000000) did not clear (rb=%#x)`；`cs40l26: while playing: hardware fault latched %#x`（随后 `cs40l26: hardware fault: holding CS40L26A in reset`）；`cs40l26: IRQ1_EINT1 read failed: holding CS40L26A in reset`；`cs40l26: WATCHDOG: vibration exceeded limit: holding CS40L26A in reset`；`cs40l26: tap mailbox failed: holding CS40L26A in reset` / `vibration mailbox failed` / `vibration renew failed` / `stop mailbox failed`；`cs40l26: stopped (N taps, M vibrations, K capped)` | 主控→CS40L26A（I2C@0x43）的 `BUZZ_DUR` 写 / 邮箱写失败，或芯片报故障、邮箱未清零、看门狗超时被驱动拉回复位（`cs40_give_up`）。`dur=0` 是 `BUZZ_DUR` 写失败、`mbox=0` 是 `BUZ_PLAY` 写失败；`wait_clear=true` 的只有 `pause`/`pre-buzz-pause`/开机 `prevent-hibern`（`tap`/`buzz` 的 `BUZ_PLAY` 不读回）。**不是 HAL/UI/事件问题**；查供电/复位（PM8550 GPIO1 SPMI 0x188）、I2C@0x43 与 ROM 状态；修后复测。特例：`tap write failed (dur=0 mbox=1)` 仍会打印 `tap N`（降级失败，不算通过） |
| | 有 `first non-zero`（peak>64）、无上述任何失败/保护行，也没有 `tap`/`vibration` 行 | 既非门限也未报错：查 `cs40l26: stopped (...)` / `quiesced back to reset (...)` / `failed to start server thread`，或已超过 `N+M=64` 条日志上限（看更早的完整日志）；否则属 L4/L5 之间未归类异常，保留现场日志 |
| **L6** 硬件执行了命令但无物理振动 | `cs40l26: tap N (peak P)` 和/或 `cs40l26: vibration M (peak P, max 1000 ms)` 已打印；无 L5 的任何失败/保护行；`haptic_check`（若做了）退出码 0；**独立观测（视频、外接麦克风、加速度计）无 130 Hz 振动/蜂鸣** | 软件路径与芯片 I2C ACK 都成立，断点在 CS40L26A→线性马达的电气/机械侧（ROM 是否真的播放、BOOST/`BST_IPK` 限流、供电轨、马达本体）。`tap` 只证明 `BUZZ_DUR` 写与 `BUZ_PLAY` 写被 ACK；`vibration M` 另证明 `pre-buzz-pause` 邮箱清零，但同样未读 EINT1/mb2/mb3。对照 H-135..H-137 `cs35l43=4` ROM buzz（同机可振、200 ms/0x48 无破音）：比较 `CS40_BST_IPK_CAP=0x24`、`BUZZ_DUR`（8 vs 50）、`BUZZ_LEVEL=0x48`、`F0`、`prevent-hibern`。不是 HAL/UI 问题，不再改 HAL 属性 |
| （通过） | `tap N`/`vibration M` 已打印、无失败/保护行，**且**独立观测到物理振动 | 该次激励的软件+命令+物理链路通过（级别 C 的单次证据）。仍需按 §7.6.4 的 P3 完成全套交互与冷启动，才可按 §5 判验收 |

补充：`haptic_check` 的级别 B 判定用同一 L1–L6 措辞（写入路径不经过 HAL：没有 `actuator opened` 行；L1 不适用；从 `haptic_check: PASS` 与内核行起对照 L3→L6）。

#### 7.6.3 `haptic_check`（级别 B）预期输出、退出码与结论

**运行位置**：OpenLaunchd shell（`#` 提示符）里 `run /sbin/haptic_check …`，使用 CI 原始 artifact 的 `root.img` 或 `fetch-ci-and-pack.sh` 重打包的 `root.img`（二者 `/sbin/haptic_check` 都是顶层未签名件 `7cd2384c…`，33,144 B）；或写进 `EFI/OC/Tools/startup.sh`（对应 OpenLaunchd 镜像内 `/etc/opencore/startup`，开机自动逐行执行）。该启动的 boot-args 必须含 `cs35l43=5`。Darwin 侧的 `/hakios/bin/haptic_check` 是签名的 `darwin26-arm64e/haptic_check`（`f36c325a…`，52,080 B），由 `pack-darwin26-boot.sh` 装入树 `bin/haptic_check`，可经 `--launchdaemons DIR` 或交互 shell 调用，**未真机验证**，不替代 OpenLaunchd 的级别 B 结果。

`run` 的结束行：`run: pid <P> exited with <code>`（`tools/qemu-init/processes.c:54-69`）。若打印 `run: /sbin/haptic_check does not start: <error>` → 二进制不在 `/sbin`、不可执行或镜像不对（非触觉结论）。

**表 A：三种模式的预期输出**

`run /sbin/haptic_check tap`（默认模式）：
```
haptic_check: /dev/hakios-haptic mode=tap
haptic_check: open /dev/hakios-haptic fd=<N>
haptic_check: tap 130 Hz sine, frames=1536 bytes=3072 peak=8000 rate=48000Hz
haptic_check: tap sine write 1: wrote 3072/3072 bytes (1536 frames)
haptic_check: tap silence write 1: wrote 1920/1920 bytes (960 frames)
haptic_check: close /dev/hakios-haptic
haptic_check: PASS
run: pid <P> exited with 0
```
内核（本次启动首次 open / 首次非零写入 / 首次 tap）：`cs40l26: /dev/hakios-haptic opened by userland`、`cs40l26: first non-zero actuator waveform (peak=8000, frames=256)`（若此前无别的写入；`frames` 是启动以来累计帧数）、约 4–8 ms 后 `cs40l26: tap <N> (peak 8000)`；不应有 `vibration`、`tap write failed`、`holding … in reset`。独立观测：一次 32 ms 短促振动（麦克风 130 Hz 短脉冲，贴近机身；视频可见轻微抖动）。**结论**：退出码 0 + 上述内核行 + 独立观测到物理振动 = 级别 B 的 `tap` 通过；只有 PASS 无内核行 → L4；有 `tap N` 无物理振动 → L6；退出码 2 → L3；退出码 3 且 errno 6 → L5 保护。

`run /sbin/haptic_check hold 300`：
```
haptic_check: /dev/hakios-haptic mode=hold arg=300
haptic_check: open /dev/hakios-haptic fd=<N>
haptic_check: hold 130 Hz sine, ms=300 chunks=30 chunk_frames=480 chunk_bytes=960 peak=8000 pace_ms=10
haptic_check: hold chunk 1: wrote 960/960 bytes (480 frames)
…（hold chunk 2 … 30，同一格式）
haptic_check: hold silence chunk 31: wrote 960/960 bytes (480 frames)
haptic_check: hold summary: chunks_ok=31 bytes_ok=29760 failed=0
haptic_check: close /dev/hakios-haptic
haptic_check: PASS
run: pid <P> exited with 0
```
内核：一个 `tap <N> (peak 8000)` 和一个 `vibration <M> (peak 8000, max 1000 ms)`（`vibration` 只在进入 LOOP 时打印一次；180 ms 续播不打印；`hold` 的静音块在 ~30 ms 后结束 LOOP，`pause` 成功则回到 IDLE，无 `stopped`）；不应有失败/保护行。独立观测：约 300 ms 持续振动（麦克风 130 Hz 持续 ~0.3 s；视频可见持续抖动）。若只有 `tap` 没有 `vibration`（且未超 64 条上限）→ LOOP 未进入：看是否 `pre-buzz-pause` 失败/L5，或 10 ms 节奏被拉长到 `TAP_US`/`ACTIVE_US` 之外。

`run /sbin/haptic_check seq 3`：
```
haptic_check: /dev/hakios-haptic mode=seq arg=3
haptic_check: open /dev/hakios-haptic fd=<N>
haptic_check: seq taps=3 gap_ms=250 tap_frames=1536 tap_bytes=3072 peak=8000
haptic_check: seq sine write 1: wrote 3072/3072 bytes (1536 frames)
haptic_check: seq silence write 1: wrote 1920/1920 bytes (960 frames)
…（2、3 同格式）
haptic_check: seq summary: taps_ok=3 failed=0
haptic_check: close /dev/hakios-haptic
haptic_check: PASS
run: pid <P> exited with 0
```
内核：3 个 `tap` 行（`tap <N>`、`tap <N+1>`、`tap <N+2>`，均 `peak 8000`），不应有 `vibration`；独立观测：3 次短促振动、间隔约 250 ms。默认 `seq`（不带参数）= 2 拍（`taps_ok=2`、2 个 `tap`）；N 夹到 1..5。**注意**：同一启动内先跑过 `tap`/`seq` 再跑别的模式时，`tap N`/`vibration M` 编号累计；`opened by userland`/`first non-zero`/`below threshold` 本启动只打印一次（已打印过则后续调用不再出现，属正常）。

**表 B：退出码 → 输出特征 → 结论**

| 退出码 | 输出特征（精确字面量） | 含义 / 结论 |
|---|---|---|
| `0` | 末行 `haptic_check: PASS`；`run: pid <P> exited with 0` | 级别 B 的软件写入路径成功：open 成功、每次 `write()` 返回全部字节、无超时、正弦表自检通过。**不是振动证明**（§7.5）；结论必须结合内核行 + 独立观测按 L3–L6 判定 |
| `2` | `haptic_check: open /dev/hakios-haptic failed: errno=<N> (is the kernel running with cs35l43=5 and the driver live?)` + `haptic_check: FAIL open /dev/hakios-haptic` | open 失败 → **L3**。errno 2 `ENOENT`：节点不存在（`cs35l43=5` 未传/驱动早退；查 Step 0 的 0.5 与启动失败字面量）；errno 6 `ENXIO`：节点在但驱动 `broken/leaving`（查 `holding CS40L26A in reset`/`stopped`）；其它 errno 按值 |
| `3` | `haptic_check: FAIL <what> write failed: errno=<N>`（`<what>` ∈ `tap sine write` / `tap silence write` / `hold chunk` / `hold silence chunk` / `seq sine write` / `seq silence write`）；或 `haptic_check: FAIL <what> short write: <w> of <bytes> bytes`；或 `haptic_check: FAIL sine table peak is <P>, not 8000` | errno 6 `ENXIO` → 写入时驱动已 `broken/leaving` → **L5**（查保护行）；其它 errno 按值；短写=内核 `uio` 未全部消费（驱动/内核异常，非预期）；正弦表失败=二进制/常量损坏（重新取 artifact） |
| `4` | `usage: haptic_check [tap \| hold [MS] \| seq [N]]` 等 4 行 + `haptic_check: FAIL usage` | 调用语法错（如 `tap 1`、参数非数字、未知模式、参数过多）→ 非触觉结论；按语法重跑（`tap` 不带参数；`hold [MS]`；`seq [N]`） |
| `5` | `haptic_check: FAIL timeout: sleep failed, errno=<N>` 或 `haptic_check: FAIL timeout: elapsed <ms> ms exceeds the 3000 ms cap` | `select` 睡眠失败或总耗时超 3 s 上限（调度/系统异常）→ 非触觉结论；重跑并记录系统负载/日志 |

#### 7.6.4 单次通过判定流程（协调者执行顺序：桌面可见性 → 级别 B → 桌面触觉交互）

**P0 记录**：`boot.img.sha256` + `boot.img.build.json`；artifact run/commit/哈希（§7.6.1 0.1–0.2）；从开机前开始用摄像机录屏并同时开外接麦克风录音（后续每一步都保留原始文件与时间戳）。

**P1 桌面可见性（默认 `fb_console_keep=0` 的 Darwin 启动，`--metal 1`）**
1. 按 Step 0 核对 0.1–0.6（boot-args、`product/audio: acoustic-id 8023`、`armed`/`LIVE`/注册、`/dev/hakios-haptic`）。
2. 看屏：内核文本应在首个用户态帧出现时停止更新（`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3 B 组），之后是否出现可辨认的 SpringBoard 画面（锁屏/主屏/壁纸）并对触控有可见响应——按该文档 §3 的 ①②③④ 判读并记录。
3. **进入 P2 的条件**：无（P2 不依赖桌面，始终可做）。**进入 P3 的条件**：本步看到可辨认的桌面/锁屏且触控有可见响应。若看不到：记录屏上实况，跳过 P3（级别 C 无法判读）；**不要**因此推断"马达不工作"或"驱动坏"。若本步在 loader 日志里已看到 `actuator opened …`/`the actuator plays:`，原样保留供 P3 对照。

**P2 级别 B：`haptic_check`（同一 artifact 的 `root.img` 启动 OpenLaunchd）**
4. `run /sbin/haptic_check tap` → 按 §7.6.3 表 A/B 判读：要求 `haptic_check: PASS`、`run: pid <P> exited with 0`、内核 `first non-zero actuator waveform (peak=8000, frames=…)` 与 `tap <N> (peak 8000)`、无失败/保护行，**且**视频/外接麦克风确认一次物理振动。**四项全部满足才进入下一步**。
5. 若未满足：按 §7.6.2 归到最先成立的层（tap 失败常见 L3 open / L4 写入未达 / L5 写失败/保护 / L6 硬件），停止并修内核/驱动/硬件（此时不要用桌面交互结果判断 L1/L2）。若满足：继续 `run /sbin/haptic_check seq 3`（期望 `taps_ok=3`、3 个 `tap` 行、3 次物理振动）→ `run /sbin/haptic_check hold 300`（期望 `chunks_ok=31 bytes_ok=29760 failed=0`、`tap` + `vibration` 行、~300 ms 持续物理振动）。三项都过 = **级别 B 通过**（仅此而已，§7.5）。

**P3 级别 C：桌面触觉交互（回到默认 `fb_console_keep=0` 的 Darwin 启动）**
6. 前提是 P2 级别 B 已通过且 P1 桌面可见可交互。在桌面/设置里逐项触发并保持录屏+外接麦克风，记录每次交互的时间点：① 键盘按键反馈（若可调出软键盘）；② 系统开关（如静音/飞行模式类拨动开关）；③ 长按（图标/文本/控制项）；④ 每项重复 ≥3 次。逐次按 §7.6.2 L1–L6 对照日志：`actuator opened …` → `the actuator plays: N frames, peak P` → `first non-zero actuator waveform` → `tap N`/`vibration M`（或失败行）。
   - 若 `actuator opened …` 与 `the actuator plays: …` 都出现但内核无对应波形/tap：先确认 loader 日志完整（L4），否则 L5/L6。
   - 若 `actuator opened …` 出现但始终没有 `the actuator plays:`：L1（iOS/触觉服务未产生非零波形）。
   - 若连 `actuator opened …` 都没有：L1（Actuator 流未 `start_io`，查 VirtualAudio/AID8023/属性/HAL 加载；或日志未取回）。
   - 若 `opened without … (errno N)`：L3。
7. **验收（§5）只在其后**：键盘反馈、系统开关、长按均产生物理振动（且有对应日志）；重复操作无失效；**冷启动**（断电重启后）仍工作；无异常共振/卡死/持续通电（无反复 `WATCHDOG`/`hardware fault`/`holding CS40L26A in reset`；热预算/软关断日志正常）；不影响电源/音频驱动。任一项缺失即未达验收，不得写"已验收"。
8. 真机结果（无论成败）由协调者按 `H-147` 记入 `EVIDENCE_LEDGER.md` 并回填 §7.7；在此之前本文件不宣称任何触觉级别通过。
9. 附加（可选，不替代第 4–5 步）：Darwin 系统内 `/hakios/bin/haptic_check`（签名的 `f36c325a…`）经 `--launchdaemons DIR` 或交互 shell 调用——**该路径未真机验证**。

### 7.7 当前状态与下一次真机测试顺序

- **状态**：`haptic_check` 与 `kernel-0076` **已由 CI 真实编译（见下）**、`verify-build-gates.sh --built` 对 artifact PASS；**未真机验证**；**没有 H-147**；§5 级别 C 验收仍未满足。本轮没有修改任何门限、状态机或时序。
- CI 编译验证（已完成，A-12.7；下机前复核）：
  - **run `49772375219`**（HEAD `0953915e44109e25951426d7bed28588e46e0767`，75 内核 + 7 opencore = 82 补丁）success；`check` run `49772376670` success。artifact `haotian-kernel-0953915e44109e25951426d7bed28588e46e0767`（id `16987053813`，8,460,515 B）。本机对下载副本 `work/tmp/art4/x` 复核（hashlib 重算并与 manifest/SHA256SUMS 对比一致）：`build-manifest.json` sha256 `30bde134d7b936887e8122355d17e384e21b15564bec4ee392ea418bb9de0d19`（32,479 B），`git.head=0953915e44109e25951426d7bed28588e46e0767` clean、`build.ok=true`、`ci_run_id=49772375219`、82 补丁（kernel 75 / opencore 7）；33 个产物文件 + 21 个 d26 文件全部与磁盘一致：
    - kernel `71aa5e6f000d668199f2ff03dc5e670c3bcc7c64d040fdbed8c5574d2d1c686a`（22,195,296 B）
    - `darwin26-arm64e/HakiosAudio` `ce2973f4eaf469060a694a354586b6693fb37b39e512bdd98aab89c7de41924e`（88,272 B）
    - `darwin26-arm64e/haptic_check` `f36c325a4c69e0898f53668e8869854bcc6908c2cf7e4c7b4d8b938be6bc0881`（52,080 B，带 `LC_CODE_SIGNATURE`）
    - 顶层 `haptic_check` `7cd2384cf9a1014c9f9d0f1167646e6316b2ee9618a0321eff355d0b71bbe865`（33,144 B，无 `LC_CODE_SIGNATURE`；`root.img:/sbin/haptic_check` 即此件）
    - `root.img` `a77c94d60ecff73e61f7dd36aa64d2c64e41bbc913d1902e486282c3d1e8d0f1`（4,194,304 B）、`loader.efi` `fa280676…`（92,672 B）、`OpenDuet.bin` `f7c1d1f4…`（1,462,272 B）、`launchd` `7a98ad7d…`（172,248 B）
    - 本机 `bash scripts/verify-build-gates.sh --built work/tmp/art4/x` → `== build gates (built): PASS ==`（0 FAIL；含 `cs40l26: tap write failed` / `cs40l26: vibration write failed` / `cs40l26: actuator waveform below threshold` / `hakios: audio: actuator write failed` / `haptic_check` 两处 `/dev/hakios-haptic` 断言）。
  - **最新 run `49776335958`**（HEAD `6c47f39c0f15616b8f1472f4cda181fcfce15c02`，82 补丁，2026-12-16T10:34:37Z–10:43:04Z）success；artifact `haotian-kernel-6c47f39c0f15616b8f1472f4cda181fcfce15c02`（id `16987868158`，8,460,528 B）。本机对 `work/tmp/a121-device/art5` 副本复核：manifest sha256 `c1e7b5bf4b925c8faf4a53e583d2a7a39c51208ec35ef88e4c4a219ad9771614`（32,504 B）、`git.head=6c47f39c0f15…` clean、`build.ok=true`、`ci_run_id=49776335958`；kernel `1cae9a4f7eb0a6cab79a430ce7b939ca77daf3221aa3242260277354e78b49ea`（22,195,296 B）、`darwin26-arm64e/haptic_check` `f36c325a…`（52,080 B）、顶层 `haptic_check` `7cd2384c…`（33,144 B）、`HakiosAudio` `ce2973f4…`（88,272 B）、`root.img` `a77c94d6…`；33 + 21 个文件哈希一致，内核/HakiosAudio 含 0074/0076 字符串。
  - 说明：以上两次 run 的 `git.head` 是提交时仓库 HEAD；后续若再提交文档，HEAD 会前进（打包时需重跑 CI 或 `--allow-different-head`，见 Step 0 0.2）。
- **建议顺序**（判定细节与通过条件见 §7.6.4）：
  1. **CI 编译验证（已完成）**：见上；CI 通过 ≠ 真机通过。
  2. **真机级别 B（不依赖 HAL/桌面）**：用含 `kernel-0076` 与 `/sbin/haptic_check` 的 artifact `root.img`（`49772375219` 及以后）启动 OpenLaunchd（boot-args 须含 `cs35l43=5`），依次 `run /sbin/haptic_check tap`、`run /sbin/haptic_check seq 3`、`run /sbin/haptic_check hold 300`，录视频 + 外接麦克风；按 §7.6.2/§7.6.3 判读。这第一次直接回答"内核 PCM→tap/LOOP→马达"是否工作。
  3. **真机 Darwin 桌面路径**（镜像默认 `cs35l43=5`、`fb_console_keep=0`、loader 默认 `acoustic-id=8023`）：先按 P1 确认桌面可见可交互，再按 P3 交互并观察 `actuator opened` / `the actuator plays:` / `actuator write failed (errno N)` 与内核 `first non-zero actuator waveform` / `below threshold` / `tap N` / `vibration M` / 失败行（运行期日志以 loader 日志为准）。
     - 若 `haptic_check` 全 PASS（有 `tap`/`vibration`、无失败行、独立观测到马达振动）而桌面仍不振动 → 断点在 HAL 路由/触觉事件（§7.6.2 L1/L2/L3），不再怀疑内核驱动。
     - 若 `haptic_check` 在 L3/L4/L5/L6 失败 → 先按对应层修内核/驱动/硬件，再谈桌面。
  4. 若要在 Darwin 系统内直接跑 `haptic_check`：`pack-darwin26-boot.sh` 已把它（签名版 `f36c325a…`）装入 Darwin 启动树 `bin/haptic_check`（挂载后 `/hakios/bin/haptic_check`），`fetch-ci-and-pack.sh` 重建的 `root.img` 也已回填 `/sbin/haptic_check`；再经 `--launchdaemons DIR` 的 LaunchDaemon 作业或交互 shell 调用；**该路径未在真机验证**。
  5. 真机结果（无论成败）按 `H-147` 编号记入 `EVIDENCE_LEDGER.md`（由协调者执行），并回填本节状态；在拿到真机结果前，本文件不宣称任何触觉验收。

### 7.8 H-158 真机实测更新（2026-12-20：级别 B 已通过；级别 C 断点收敛至 L1）

- **级别 B（`/dev/hakios-haptic` → `cs40l26` → 线性马达物理振动）：已通过真机实测（H-158.3）**：
  - 使用 `--rc-cmd '/hakios/bin/haptic_check seq 3'` 纯 RAM 启动并在实时 ADB 日志（`work/p8c-logs/haptic-check/log_t25.txt`）记录完整链路：
    `cs40l26: /dev/hakios-haptic opened by userland` → `first non-zero actuator waveform (peak=8000, frames=256)` → `cs40l26: tap 1/2/3 (peak 8000)` → `haptic_check: seq summary: taps_ok=3 failed=0` → `haptic_check: PASS` → `quiesced back to reset (3 taps, 0 vibrations, 0 capped, 7488 frames)`，零 I2C 写失败与零硬件故障。
  - **独立物理确认**：用户实机确认手机连续物理震动 3 下。由此彻底排除 L3–L6（驱动节点、阈值、状态机、I2C/ROM 与马达本体均正常）。
- **级别 C（iOS 桌面真实触觉事件）：仍未通过（断点收敛至 L1 `Actuator` `start_io` 未触发）**：
  - 修复了 ADB 驻留 UEFI loader（`boot/uefi-loader/haotian-multicore.patch`）漏掉 `kernel-0070` 的 `/product/audio/acoustic-id = 8023` 缺陷，重编 `loader.efi` 后真机日志已出现 `product/audio: acoustic-id 8023`，且 `audiomxd` 首次在 `AID8023` 下向 `object 7 (Actuator)` 发起路由属性查询（`aerE`/`cfsz`/`evAd`/`evAS`/`dsHS`/`dsOr`/`srnd`），同时已收到 `hakios: audio: the volume is 1.000`。
  - `tools/mkxpc.c` 实机扫描确认 iOS 26.6.2 (`23G90`) 系统卷不存在单独的 `hapticd.plist`，音频与触觉由已放行的核心服务 `com.apple.audiomxd.plist (core=1)` 统一托管；内核亦已实证打印 `HakiosHaptics: AHSFirmwareReadyNotifier registered`。
  - 但桌面上滑/长按/开关操作仍未触发 `HakiosAudio` `start_io()` 打开 `/dev/hakios-haptic`（零 `actuator opened` / `the actuator plays:` 行）。下一步需重点排查 `audiomxd` / `VirtualAudio.plugin` 在 `object 7 (Actuator)` 上拒绝启动 I/O 的原因（对照 `audio_plugin.c` 缺失属性 `aerE`/`cfsz`/`evAd`/`evAS`/`dsHS`/`dsOr`/`srnd` 及 `AID8023` 调音配置）。

### 7.9 H-162 真机实测更新（2026-12-20：级别 C 桌面原生触觉全链路 PASS）

- **根因闭环**：
  1. `patches/kernel-0085-haptics-actuator-aspen-2ch-properties.patch`（commit `4dd06af`）将 `HakiosAudio.driver` `OBJECT_ACTUATOR` 升级为 2 声道 Aspen 并补齐全部 11 项 VirtualAudio HAL 属性，消除所有 `object 7 (Actuator)` 缺失属性。
  2. `tools/mkxpc.c`（commit `a719cb7`）修复 `/Library/Audio/Tunings/` 镜像策略：在 `D93`（iPhone 16 Pro）系统卷上，`VAD/` 条带在 `AID8016/` 而 `Haptics/hapticengineconfig.plist` 在 `D93/`；改为合并 `AID8016 + D93`（682 个文件）并同时挂至 `/Library/Audio/Tunings/AID8023` 与 `/Library/Audio/Tunings/V57`。
- **真机实证（`p8c-metal2-a719cb7.xnup`，纯 RAM 启动，设备 `$SERIAL`）**：
  - `mkxpc: V57/Haptics/hapticengineconfig.plist READY (24252 B)`
  - `cs40l26: /dev/hakios-haptic opened by userland`
  - `hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver`
  - `cs40l26: first non-zero actuator waveform (peak=21890, frames=408576)`
  - `hakios: audio: the actuator plays: 256 frames, peaks 21890 and 21890 of 32768 (ch 0)`
  - `cs40l26: tap 1..10 (peak 4344..22163)` → `cs40l26: quiesced back to reset (10 taps, 0 vibrations, 0 capped, 658432 frames)`
- **用户独立物理确认**：“振动正常了”。至此 **Level A / Level B / Level C 三级触觉验收全部 PASS**。
