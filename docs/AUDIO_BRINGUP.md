# AUDIO_BRINGUP — 双 CS35L43-A1 扬声器外放（Phase B）

> 证据：**A-04（审计）**、A-01（视频）、H-133/H-134。当前状态：**未实现/未验收**（只有双功放识别 + CS40L26A 触觉；HAL 插件已装载但无音频 I/O 实证）。

## 已确认（本机）
- 双 `CS35L43-A1` `@0x40`（Bottom，复位 TLMM gpio107，irq gpio84）/`@0x42`（Top，复位 gpio108，irq gpio66），I2C@980000（SDA gpio64 / SCL gpio65，100 kHz GPIO 位操作），DEVID `0x35a42` REVID `0xa1` FABID `0x69`（H-133）；`CS40L26A` 触觉 `@0x43`（复位 PM8550 GPIO1 SPMI 0x188，irq gpio197，DEVID `0x40a260` REVID `0xa1`，H-134）；ODM 固件 `B/T-cs35l43-*.bin`、`cs35l43-dsp1-spk-prot.wmfw` 存在于本机固件（HARDWARE_MATRIX）。
- **HAL 插件已安装并绑定**：`components/audio/audio_plugin.c` 编译为 `HakiosAudio`，`scripts/pack-darwin26-boot.sh:330` 建 `/lib/HakiosAudio.driver`，`:363-364` 放入二进制与 `Info.plist`，`:695` 在 manifest 中以符号链接 `hal/HakiosAudio.driver -> /hakios/lib/HakiosAudio.driver` 暴露；`init/init.c:315-320` 把它 bind 到系统卷的 `/flash/System/Library/Audio/Plug-Ins/HAL/HakiosAudio.driver`。
- 插件对外提供 `Speaker` / `Hawking` / `Actuator` / `Codec` 四个对象，按标准 `AudioServerPlugIn` 属性族回答（设备 UID/名称、流格式、音量控制 `'levl'/'vlme'`、数据源 `'dsrc'`、零时间戳等）；`Speaker` 输出写 `/dev/hakios-audio`，`Actuator` 输出写 `/dev/hakios-haptic`，`Codec` 输入读 `/dev/hakios-mic`。
- iOS 侧 `VirtualAudio.plugin` 按 `AID8023` 选择 Speaker/Actuator；需 `/Library/Audio/Tunings/AID8023` 与 `/product/audio/acoustic-id=8023`（loader `kernel-0070`）。
- 视频 A-01：`HakiosAudio` 对象被查询（`Codec`/`Hawking`/`Actuator`），其中 `srnd`、`aerE`、`cfsz`、`ds0r`、`evAd`、`evAS`、`dsHS`、`dsDr` 等选择器被答"does not have"（插件 `unknown()` 日志）。这些**不是**标准 `AudioServerPlugIn` 属性，`property()` 中未实现；它们是 Apple 私有选择器，**语义与是否为 VirtualAudio 路由所必需均未知**——不得臆造返回值。**无** `hakios: audio: playing`、`stopped after ... frames`、`the actuator plays:` 日志 → 没有实际 I/O。

## 内核侧驱动现状（审计结论）
- **`drivers/board/audio.c`（`/dev/hakios-audio`）**：`hakios_audio_init()` 由 `drivers/board/drivers.c:144` 无条件调用，节点始终存在。写入路径 `audio_write -> audio_play` 只做统计与可选录制（`rec_sound=N`）：累计写入帧数/非静音帧/峰值，写者停下后在日志给出一行 `hakios-audio: ... written`；只有 `audio_sink` 非 NULL 时才把 PCM 交给消费者（`virtio_sound.c:392` 在 QEMU 下注册，`sound.c:1490` 仅在 `sound=4` 的 DSP 路径成功时注册扬声器 sink）。**haotian 上没有任何 sink 消费者**：写入 `/dev/hakios-audio` 只会被计数/记录，不会出声。音量 ioctl（`HAKIOS_AUDIO_SET_VOLUME`）只保存在 `volume_below/volume_muted/volume_generation`，同样无人消费。
- **`drivers/board/sound.c` / `drivers/board/speaker.c`**：为 **Awinic AW88261** 功放所写（`speaker.c` 头注释、`sound.c` 头注释；寄存器/ACF 配置 `aw882xx_acf.bin` 均为 AW88261），由 feature `HAKIOS_HAS_SPEAKER_AW88261`（`board.h:52`）门控，并依赖 `board.dts` 的 `speaker { }` 与 `soc.dtsi` 的 `smmu { audio-stream }`、`adsp { }`、`ipc { }`、`lpass { }`。在 haotian 上**自禁用**：`sound.c:1540-1544` 因 `board.dts` 的 features 未列 `speaker-aw88261` 打印 `sound: disabled: this board's board.dts lists no "speaker-aw88261"` 并置 `level = 0`；`speaker.c:1168-1171`（以及 `speaker.c:692-694` 的探测）同样自禁用。**它们不是 CS35L43 驱动**，仅靠 boot-arg 无法为 haotian 启用。
- **`drivers/board/cs35l43.c`**（boot-arg `cs35l43=N`，默认 0 关闭）：步骤 1–2 只读/半只读地看 TLMM 引脚并读 `0x40/0x42/0x43` 的 DEVID/REVID/FABID/RELID（`cs35l43=2` 仅短暂拉高复位脚再恢复）；步骤 3–4 对 PMIH010x hv-haptics 只读 SPMI 探测、按 owner 条件释放 PM8550 GPIO1、唤醒 CS40L26A ROM 并做 130 Hz/200 ms buzz；步骤 5 是**运行中的 Darwin 触觉服务**：配置 CS40L26A ROM 波形并创建 `/dev/hakios-haptic`，把 `Actuator` 的 PCM 波形变成马达脉冲。对 CS35L43 扬声器**没有**功放初始化、`cs35l43-dsp1-spk-prot.wmfw`/`B/T-cs35l43-*.bin` 加载、音量控制、TDM/I2S/ASM/ADM 播放链路，也不消费 `/dev/hakios-audio`。
- **haotian 设备树缺音频节点**：`board.dts:19` 的 `features` 只有 `buttons-pmic`、`cpufreq-scmi`、`touch-synaptics`、`bluetooth-wcn-uart`（无 `adsp`、无 `speaker-aw88261`）；`board.dts` 无 `adsp { }`、无 `speaker { }`；`soc.dtsi` 只有 `smmu { apps }`，无 `audio-stream`，无 `lpass { }`，无 `ipc { }`。因此上游 ADSP/sound 路径在补齐这些**经本机证据核实**的数据之前不可启用（ADSP 固件 `adsp.mdt` 分区与 memory-region、`ipc { aoss/ipcc/smem }`、LPASS/TDM/SoundWire 引脚、SMMU `audio-stream` SID 目前都没有 haotian 证据）。

## 内核补丁 kernel-0075（fd 重试，改善但不解决出声）
- `patches/kernel-0075-audio-actuator-and-sink-retry.patch`（基于已含 `kernel-0073` 的 `components/audio/audio_plugin.c`）：
  - `haptic_open()`：只要存储的 fd `< 0` 就在每次 `Actuator` 启动时重新 `open("/dev/hakios-haptic")`（保留 `__atomic` load/store），不再把失败永久锁存为 -2；成功每次打印 0073 的成功行，失败行只打印一次（`static bool`），避免重试刷屏；每轮仍复位 `haptic_played/peak/bursts/in_burst`。
  - 新增 `sink_open()`：`sink < 0` 时打开 `/dev/hakios-audio`；在 `initialize()` 中调用（与原先一致），并在 `start_io()` 中当 `d->object == OBJECT_SPEAKER` 且 `first` 时、`"playing"` 之前调用。消息仍为 `hakios: audio: the speaker is with the HAL (%s: %s)`，成功一次、失败一次。`do_io_operation()` 未改，I/O 线程不新增 `open()`；不改协议/时序/属性/boot-arg。
- **限制**：仅消除"节点比插件晚出现时的永久失败"。要听到/感知到，仍需 `/dev/hakios-haptic` 由 `cs35l43=5` 提供，且 `/dev/hakios-audio` 有真实消费者（CS35L43 扬声器驱动）；当前二者在 haotian 上均未就绪，不能声称编译或真机验证。

## 缺口
1. 内核侧 `/dev/hakios-audio` 的消费者：CS35L43 初始化（I2C 寄存器配置、复位/中断、`cs35l43-dsp1-spk-prot.wmfw` 加载）、DSP/ADSP AudioReach（或 LPAIF/I2S/TDM 直驱）到两颗功放的 PCM 通路，以及音量控制（`HAKIOS_AUDIO_SET_VOLUME`）落到功放。
2. 音频拓扑（ADSP/ LPASS / I2S / SoundWire）须按本机 FDT + Android AudioReach 配置核实，**不得套用 dada/dodge 或 AW88261 的 `sound.c` 数据**。
3. 用户态：私有选择器 `srnd`/`aerE`/`cfsz`/`ds0r`/`evAd`/`evAS`/`dsHS`/`dsDr` 的语义与必要性未知（不臆造）；`Speaker` 会话启动（`start_io` → `hakios: audio: playing`）未见。

## 只读设备取证清单（下次真机/ADB；全部只读，禁止寄存器写入）
1. FDT：`adb shell 'ls /proc/device-tree/soc'` 查看 `lpass`/`adsp`/`lpi_pinctrl`/`swr`/`wsa`/`ipc`/`smem` 等节点是否存在；读取其 `compatible`/`reg`/`interrupts`/`memory-region`；查 `/proc/device-tree/reserved-memory` 中 adsp/pil 区域；也可 `adb pull /sys/firmware/fdt` 离线看。重点确认 `qcom,lpass`、`adsp`（`qcom,adsp`/`qcom,sm8750-adsp`）、`qcom,smem`、`qcom,ipcc`、`qcom,lpi-pinctrl`、`qcom,swr-mstr`、`qcom,wsa*`、`qcom,msm-audio-ion`/`apps-smmu` 的 `audio-stream` SID。
2. Android 音频配置（只读列出/拉取）：`/vendor/etc/audio/`、`audio_platform_info*.xml`、`mixer_paths*.xml`、`audio_policy_configuration*.xml`；`tinymix`（或 `tinymix -D 0`）列出 TDM/I2S/SoundWire/CS35L43 相关控件与路由。
3. 运行栈：`dumpsys media.audio_flmtx`、`dumpsys media.audio_policy`；`logcat -d | grep -i 'cs35l43\|lpass\|adsp\|audio'`；`getprop | grep -i audio`。
4. 固件：`ls -l /vendor/firmware/cs35l43* /vendor/firmware/*cs35l43*`（以及 `B/T-cs35l43-*.bin`、`cs35l43-dsp1-spk-prot.wmfw` 的确切路径、大小、哈希）。
5. `dmesg | grep -i 'cs35l43\|lpass\|adsp\|asoc\|wsa\|swr'`（需 Android 可读）。
6. 以上均只读；不触发固件加载、不写 I2C/SPMI/PMIC/charger 寄存器。现有 `cs35l43=1/2` 只读探测属既有机带工具，不在本次扩展。

## 安全边界
- **不写 charger/PMIC 寄存器**；不在未核实前新增任何 I2C/SPMI 寄存器写入、DRAM/ADSP 固件加载或内存区域声明；不套用其它机型的固件/拓扑/引脚。
- 不实现/不硬编码未知私有 HAL 属性；任何属性补充须有 Apple HAL 行为或等价证据。
- 不采集 IMEI/序列号等无关唯一标识。

## 下一步（按顺序）
1. 只读核对本机音频拓扑：完成上方取证清单（FDT 中 `lpass`/`adsp`/`smem`/`ipc` 节点、`/vendor/etc` 音频 xml、`tinymix`、`dumpsys media.audio_flmtx`、`cs35l43*` 固件）。
2. 先验证 `/dev/hakios-audio` 写入计数（`rec_sound=N` 或内核日志）与 `cs35l43=5` 提供的 `/dev/hakios-haptic`；`kernel-0075` 只在节点就绪后才起作用。
3. 依据证据决定 ADSP AudioReach 还是 LPAIF/I2S 直驱 CS35L43；单颗 Bottom → 双颗立体声；音量 ioctl 与 `cs35l43-dsp1-spk-prot.wmfw` 保护固件加载。
4. 验收：左右声道可行发声、系统提示音、音量调节、持续播放、重启可播、无爆音/失真/过热。

## 验收判据
以真实扬声器出声与用户可闻为唯一标准；`HakiosAudio` 日志 `playing`/`the actuator plays:`/`stopped after N frames` 以及内核 `hakios-audio: ... written` 仅作辅助证据。
