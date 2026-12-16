# AUDIO_BRINGUP — 双 CS35L43-A1 扬声器外放（Phase B）

> 证据：**A-04（审计）**。当前状态：**未实现/未验收**（只有双功放识别 H-133）。

## 已确认
- 双 `CS35L43-A1` `@0x40/@0x42` I2C@980000（gpio64/65），DEVID `0x35a42` REVID `0xa1` FABID `0x69`；复位 TLMM gpio107/108（EGPIO_APPS）；irq gpio84/66（H-133）；ODM 固件 `B/T-cs35l43-*.bin`、`cs35l43-dsp1-spk-prot.wmfw` 存在于本机固件（HARDWARE_MATRIX）。
- HAL 插件 `components/audio/audio_plugin.c` 已构建并安装为 `/hakios/lib/HakiosAudio.driver`，由 `init.c` bind 到 `/System/Library/Audio/Plug-Ins/HAL/HakiosAudio.driver`；插件把 `Speaker` 输出写 `/dev/hakios-audio`（`sink`），`Actuator` 写 `/dev/hakios-haptic`，`Codec` 读 `/dev/hakios-mic`。
- iOS 侧 `VirtualAudio.plugin` 按 `AID8023` 选择 Speaker/Actuator；需 `/Library/Audio/Tunings/AID8023` 与 `/product/audio/acoustic-id=8023`（loader `kernel-0070`）。
- 视频 A-01：`HakiosAudio` 对象被查询（`Codec`/`Hawking`/`Actuator`），`srnd`、`aerE`、`cfsz`、`ds0r`、`evAd`、`evAS`、`dsHS`、`dsDr` 等属性答"does not have"；**无** `hakios: audio: playing`、`stopped after ... frames`、`the actuator plays:` 日志 → 没有实际 I/O。

## 缺口
1. 内核侧 `/dev/hakios-audio` 的消费者（驱动链路）：`cs35l43.c` 目前只做到识别与 CS40L26；**未实现** CS35L43 初始化（I2C 配置/固件 `cs35l43-dsp1-spk-prot.wmfw` 加载）、DSP/ADSP AudioReach（或 LPAIF/I2S/SoundWire 实际总线）以及把 PCM 送到两颗功放。
2. 音频拓扑（I2S/SoundWire/ADSP）需按本机 FDT + Android AudioReach 配置核实，不得套用 dada/dodge。
3. 用户态：`Speaker` 会话的启动（`start_io` → `hakios: audio: playing`）与属性完整性。

## 下一步（按顺序）
1. 只读核对本机音频拓扑：ADSP `adsp=` 是否可能启动（`Documentation/boot-args.md` `adsp=1`、`sound=N`、`mic=N`）；FDT 中 `qcom,lpass`/`lpi-pinctrl`/`wsa`/`swr` 节点与 Android `dumpsys media.audio_flmtx`/`tinymix` 对照。
2. 先打通 `/dev/hakios-audio` 计数（哪些路径写入），再决定 ADSP AudioReach 还是 LPAIF 直驱 CS35L43。
3. 单颗 Bottom → 双颗立体声；左/右声道、音量 ioctl（`HAKIOS_AUDIO_SET_VOLUME`）、`cs35l43-dsp1-spk-prot.wmfw` 保护固件加载。
4. 验收：左右声道可行发声、系统提示音、音量调节、持续播放、重启可播、无爆音/失真/过热。

## 验收判据
以真实扬声器出声与用户可闻为唯一标准；`HakiosAudio` 日志 `playing`/`the actuator plays:`/`stopped after N frames` 作为辅助证据。
