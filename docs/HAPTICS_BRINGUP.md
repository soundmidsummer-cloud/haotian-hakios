# HAPTICS_BRINGUP — CS40L26A-A1 线性马达全链路定位（Phase A，第一优先级）

> 证据：**A-02（代码审计 + 视频取证 + 新增诊断补丁）**；不宣称本轮完成了任何真机验收。历史上 H-134..H-137 只证明"内核直接写马达可振"；H-142 系列之后的 Darwin 桌面触觉链路**尚未验收**。

## 0. 一句话结论

**内核侧从供电/复位到马达的路径在最新镜像中已启动并自我报告正常**（视频 7.1 s：`cs40l26: LIVE Darwin haptics active (/dev/hakios-haptic, tap=buzz32ms/0, buzz=130Hz/0x48)`、`HakiosHaptics: AHSFirmwareReadyNotifier registered`），**但整个 200 s 录屏内没有出现任何一次"用户态打开 `/dev/hakios-haptic`、写入 Actuator 波形、或触发 tap/vibration"的日志**。震动不工作的断点位于 **iOS 触觉服务器 / 音频 HAL 路由 → audio_plugin Actuator → /dev/hakios-haptic** 这一段，或"桌面被控制台覆盖/卡顿导致没有触觉事件"这一段；需要下一次上机用新加的日志一锤定音。

## 1. 全调用链逐层核对

| # | 层 | 代码/位置 | 状态 | 依据 |
|---|---|---|---|---|
| 1 | iOS 触觉事件源（SpringBoard/UIKit/CoreHaptics 按键反馈等） | 系统闭源 | **未证**：视频里界面被 `fb_console_keep=1` 控制台覆盖，SpringBoard 又被判定无响应，无法产生可验证的触觉事件 | A-01 |
| 2 | 系统触觉服务 `com.apple.audio.hapticd` / AudioToolbox `AVHapticServer` | 系统闭源，需 `AHSFirmwareReadyNotifier` 才启动 `HapticServerManager::Initialize` 监听 | 未证已启动：视频只见 notifier 注册（内核侧），未见 haptic server 相关日志；`audio_plugin.c` 头注释明确：没有该 service，iOS 的触觉"go nowhere"（CoreHaptics `NSCocoaErrorDomain 4099`） | 代码 `BoardHaptics.cpp:4-15`；A-01 |
| 3 | IOKit 通知服务 `AHSFirmwareReadyNotifier` | `drivers/iokit/BoardHaptics.cpp`（`HakiosHapticsReady()` attach 到 platform 并 `registerService()`；`HakiosHapticsGone()` 故障时撤销） | **已证注册**（视频 7.1 s 日志）。匹配按类名 `IOServiceMatching("AHSFirmwareReadyNotifier")`，类名匹配成立的前提是内核里该类 `OSDefineMetaClassAndStructors` 被编入 `iokitcpp`（`kernel/patches/0001-build.patch:224` 已列 `iokit/Kernel/BoardHaptics.cpp optional iokitcpp`） | A-01；`verify-build-gates.sh --static` 已加构建清单+源码检查；`--built` 检查内核含 `AHSFirmwareReadyNotifier registered` 字符串 |
| 4 | 马达驱动服务（CS40L26A）创建 `/dev/hakios-haptic` | `drivers/board/cs35l43.c` `cs40_serve_thread()`：`cdevsw_add` + `devfs_make_node(... "hakios-haptic")`，`cs40_haptic_write()` 接收 PCM 帧，状态机 `IDLE/TAP/LOOP/REST` | **已证激活**（视频 7.1 s + 9 s `/dev/hakios-haptic` 节点存在）。boot-arg `cs35l43=5` 由 `pack-darwin26-boot.sh` 默认附加（`ENABLE_HAPTICS=1`，`--no-haptics` 可关） | A-01 |
| 5 | 硬件供电/复位/SPMI 写 | PM8550 GPIO1 SPMI `0x188` ch608（H-134 实证 owner=0, type 0x10/0x12）；I2C@0x43 唤醒 `DEVID=0x40a260`；ROM 控表 `0x02807008..7010`、`BUZZ_LEVEL=0x48`（`BST_IPK=0`） | 历史真机验收（H-134..H-137）；本次视频 boot 阶段服务进入 active 无 fault 日志 | H-134..H-137 |
| 6 | ROM 波形/时长 | `cs40_play_tap()`：`BUZZ_DUR=8`（32 ms 130 Hz）→ `MBOX 0x01800080`（`CS40_MBOX_BUZ_PLAY`）；`cs40_play_buzz()`：`BUZZ_DUR=50`（200 ms 130 Hz，`LOOP` 时 180 ms 续播，最长 `CS40_HAPTIC_MAX_MS=1000`，6 s 热预算，看门狗 `CS40_GUARD_MS=1250`） | 历史 H-137 实证 200 ms/130 Hz 无破音；`0069` 将 tap 改为 32 ms buzz、`CS40_SILENT_BELOW` 256→64 | 代码 hunk `kernel-0069` |
| 7 | `audio_plugin.c` 的 `Actuator` 设备 | `components/audio/audio_plugin.c`：object 7 `Actuator`（1 输出 1 声道），`start_io()` 首次调用 `haptic_open()` → `open("/dev/hakios-haptic", O_WRONLY|O_NONBLOCK)`；`do_io_operation(WriteMix → OBJECT_ACTUATOR_OUTPUT)` → `actuator_write()` → `write(fd, samples, frames*2)`，首次非零峰值打印 `hakios: audio: the actuator plays: …` | **未证**：视频 46 s 系统确实在询问我们的 `Actuator`/`Hawking`/`Codec` 对象属性（说明 HAL 插件已加载、对象已枚举），但**没有** `actuator opened` / `the actuator plays` / `the actuator stops` 任一日志 → `start_io` 从未在 Actuator 上发生（未被 VirtualAudio 选中/启动），也没有任何写波形 | A-01（03/04 截图）；本次新增诊断日志（§3） |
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
2. **构建门禁**（`scripts/verify-build-gates.sh`）：静态确认 `0001-build.patch` 含 `cs35l43.c`、`BoardHaptics.cpp`；源码含 `HakiosHapticsReady();` 调用与各日志点；`pack-darwin26-boot.sh` 默认 `ENABLE_HAPTICS=1` + `cs35l43=5`；构建后 `--built` 确认内核二进制含 `cs40l26: LIVE Darwin haptics active`、`AHSFirmwareReadyNotifier registered`、`/dev/hakios-haptic opened by userland`、`HakiosHaptics`。
3. **文档/证据**：A-01/A-02 已入 `EVIDENCE_LEDGER.md`。

## 4. 下一次上机验证步骤（按顺序，一次启动即可判定断点）

准备：`pack-darwin26-boot.sh --metal 1`（不带 `fb_console_keep` 或将其关闭，保证桌面可见可交互），boot-args 保持默认 `cs35l43=5`、`acoustic_id=8023`；构建需含 `kernel-0073`。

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
