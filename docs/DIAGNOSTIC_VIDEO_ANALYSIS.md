# DIAGNOSTIC_VIDEO_ANALYSIS — 最新上机视频 `IMG_3299.MOV` 逐段诊断

- 证据编号：**A-01（视频证据，非新增真机实测）**；本文只陈述视频里能直接看到/听到的事实，不把视频未见等同于"未发生"。
- 来源：<https://drive.google.com/file/d/1jYNx6LGCs4eVNIiJT9rLqt7MqB6KHZft/view?usp=drivesdk>
- 实际下载：`IMG_3299.MOV`，`627,570,636 B`，`sha256: 4376fd59…`（完整下载，非仅封面）。
- 媒体参数：HEVC `3840×2160`（显示旋转 `-90°`，竖屏 `2160×3840`）、30 fps、`199.82 s`、`6351` 帧；音轨 AAC 48 kHz 立体声 → 分析降为 16 kHz 单声道 WAV。
- 分析方法：`ffmpeg` 每 1–2 s 抽帧 + 场景检测 + 关键时段原分辨率裁切放大逐行读屏；音轨做 RMS 包络与 FFT 频谱检查。抽取的原始帧不入库，入库的是 `docs/assets/video-2026-12-16/` 下 8 张裁切截图。
- 时间轴约定：`T+mm:ss.s` 为视频播放位置；手机屏幕内日志自带的时间戳（`2026-12-16 01:48:xx`）为 UTC。

## 0. 视频对应的是哪一次构建（溯源）

| 线索 | 视频中的值 | 对应 |
|---|---|---|
| 屏幕日志墙钟 | `2026-12-16 01:48:13` UTC 起的 `launchd` 启动 | 视频录制于 2026-12-16 09:48 CST 之后 |
| CI 构建 | 该时刻前最后一次成功 kernel 构建：run `49694649749`（commit `6ee9ace`，`01:39:29–01:47:30Z`） | **视频对应 `6ee9ace` 的 kernel 构建产物** |
| 分支当前 HEAD | `2990efb`（09:39 CST 推送，仅改 `scripts/pack-darwin26-boot.sh` 两行 inject.conf） | HEAD 未重新触发 kernel 工作流（见 `docs/BUILD_INTEGRITY.md` G-01） |
| 打包 | 视频 boot-args 含 `fb_console_keep=1` | 非仓库默认值（`kernel-0061` 的诊断可选项）；由录制者经 `--extra-args` 附加，**不是** `pack-darwin26-boot.sh` 默认行为；视频 boot-args 中它位于脚本自动追加的 `cs35l43=5` 之后（最后一个参数），与脚本把 `EXTRA_ARGS` 追加在末尾的顺序一致 |

> 结论：这是当前分支最新 kernel 构建跑在真机上的 log 录屏，但 boot-args 打开了 `fb_console_keep=1`（经 `--extra-args` 附加，非脚本默认），`show()` 因此跳过所有用户态帧的绘制与翻转（`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §1.2），整个 199.8 s 面板只扫描内核文本控制台写入的启动帧缓冲——**视频里看不到任何 iOS 桌面画面、图标、壁纸、锁屏、设置界面**，也不能观察手指触控或马达/扬声器的物理动作。用户所述"已进入 iOS 桌面"在本视频中只能由后台进程日志（SpringBoard/backboardd 存活、swap 持续被 `show()` 接收并完成 GPU 栅栏）间接支持，不能由画面直接证实。

## 1. 时间线总览

| 时间 | 屏幕/日志内容（实录） | 对应驱动/子系统 | 判读 |
|---|---|---|---|
| `T+00:00–00:02.9` | 屏幕黑（手机未亮屏，画面反光可见录制用手机） | — | 录制起点，尚未显示 |
| `T+00:03` | 首次画面变化：开始刷内核启动日志 | console | 启动开始（从 RAM boot） |
| `T+00:04–00:06` | 字符大量重影/叠印的早期内核日志；`adreno8: step 1..5` 读 `qfprom=0x221c8000`、`gcc=0x1000000`、`gmu` 读写回环 `PASSED`；`ufs: SAMSUNG KLUFG4NHHB-F0G1 rev 1700`、`CAPACITY 128635904 x 4096`、`64 parts`、`ufs_darwin READY` | UFS、Adreno Gen8、GCC/GPUCC | UFS 只读块设备与 GPU 冷启动链路在本镜像仍工作 |
| `T+00:06–00:08` | `adreno8` 走到 `step 14 ... HWSCHED START ACKed`、`PAS 13 gen80000_zap.mbn ...`；`cs40l26: LIVE Darwin haptics active (/dev/hakios-haptic, tap=buzz32ms/0, buzz=130Hz/0x48)`；`HakiosHaptics: AHSFirmwareReadyNotifier registered: iOS's haptic server (com.apple.audi…`；`backlight: DCS ... 15..16383`、`dsi0 0x20090000 ctrl 0x1f5 (on)` | CS40L26A、BoardHaptics（AHSFirmwareReadyNotifier）、背光 | **内核侧震动服务、通知器、/dev/hakios-haptic 均已就位**（截图 `01_...`） |
| `T+00:08–00:11` | init/mkxpc 建卷：`/dev` 节点列表中出现 `/dev/hakios-haptic`、`/dev/hakios-audio`；大量 `/hakios/lib/libhakios*.dylib` 体积列 | init、mkxpc | 用户态配对设备节点存在（截图 `02_...`） |
| `T+00:12–00:13` | 打印完整 `boot-args`（见 §2） | loader | 关键参数确认：`metal=1`、`cs35l43=5`、`touchscreen=1`、`thermal=2`、`backlight=2`、`ufs_probe=4`、`root_apfs=ufs_darwin…`、`fb_console_keep=1`（截图 `00_...`） |
| `T+00:13–00:18` | `launchd` 启动；`FIPSPOST_USER` keybag 检查：`/private/var/keybags/systembag.kb` 不存在等"data volume not initialized"类提示；`load_init_program: attempting to load /usr/appleinternal/sbin/launchd.development / /sbin/launchd`；`=== init: process 1, started as /sbin/launchd ===` | launchd/init、数据卷 | 用户态正常接手；keybag 缺失属新数据卷首次启动的正常输出 |
| `T+00:20–00:30` | launchd 拉起系统服务；`thermal: hottest sensor 74.9 → 93.8 → 70.7 °C`；`scmi-perf: fast channel` 写入；`xpcroleaccountd`、`dirs_cleaner`、`tzinit`、`finish-restore`、`launchd_cache_loader`、`mobileassetd`… | thermal/scmi_perf/launchd | 启动后短时高温（最高约 93.8 °C）随后回落；SCMI 调频生效 |
| `T+00:45–00:56` | `mobileactivation[85]/[89] signal 5 pc …`、`posterboard: failed to delete identity: 5`、`SpringBoard: watching its poster setup (all three steps)`；`hakios: audio: asked of object 7 (Actuator)/5 (Hawking)/9 (Codec) what it does not have: 'srnd' (0x73726e64)`（多次）；`gpu2-metal(backboardd 39): surface taken in: 1 1206x2622 pf 80`、`HakiosGPU: surface 1 for pid 39 (1266x2622 'BGRA')` | mobileactivationd、PosterBoard、HakiosAudio 插件、GPU | ① mobileactivationd 收到 SIGTRAP(signal 5) 崩溃——对应 `d5c95ff` 已移除 `libhakios-mad.dylib` 注入的旧问题（说明视频所用包仍带该注入或等效旧打包）；② 音频 HAL 插件对象存在但被问及 `srnd` 等属性时答复"没有"；③ backboardd 的 Metal 表面已建立（截图 `03_...`、`05_...`） |
| `T+00:56–01:10` | `SBSUIWallpaperService`/`wallpaper missing`/`poster setup` 反复；`gpu2-metal(SpringBoard 30): heap texture refused: 122x122 pf 80 usage 5 mips 1 (size 69632 align 4096) in a heap of 131072, 69632 used, 131072 allocated, 61440 available at its alignment; type 0, at any offset: heap texture: OutOfMemory(Heap)` 连续出现 | SpringBoard、gpu2-metal（AnnibaleMetal/Turnip 路径） | **确定性放不下（客户端自选的 131,072 B 堆）**：该堆 = 2×65,536，已放一块 69,632 B 纹理、剩 61,440 B，第二块放不下；查询与分配同为 69,632 B @ 4,096（非硬编码 128 KiB、非内核 BoardGPU 限制）；dada 前端在拒绝日志之后兜底为独立纹理，是否成功未记录；详见 `docs/GPU_HEAP_BRINGUP.md`（截图 `04_...`） |
| `T+01:10–01:45` | SpringBoard 线程被反复采样：`hakios26: sample SpringBoard t… fr lldbdispatch.dylib`、`libsystem_pthread`、`dispatch`、随后 `lilvulkan_freedreno.dylib`、`HakiosMetal` 帧；`pandora-metal wrapped: N cleanings, 0 MiB in …`；`HakiosGPU: 119 submissions in 5016 ms: 2036 command buffers …`；`gpu2-metal(backboardd 39): surface probe: 109–116 frames (0 failed)`；`thermal 75–84 °C` | SpringBoard 卡顿/挂起检测、backboardd、HakiosGPU、gpu2-metal | SpringBoard 主线程被判定长时间不响应（触发线程采样）；但 swap 提交持续且均通过 GPU 完成检查（帧上可读 180 s `swap 4001 (#4000)`、195 s `swap 4901 (#4900)`，约 47–60 次/s）；`fb_console_keep=1` 使这些帧未被呈现到面板；UI 逻辑卡在等待/轮询为推断 |
| `T+01:45–01:59.8` | 持续采样 `SpringBoard t0…t9`（帧落在 `lilvulkan_freedreno`/`HakiosMetal`）；`gpu2-metal(backboardd 39): surface probe: 113–120 frames (0 failed)`；`HakiosGPU: 6–292 submissions …`；无 panic，无看门狗复位 | 同上 | 系统未崩溃；SpringBoard 主线程持续被采样（判定不响应）；是否进入可交互状态未验证（本次无触控操作，且画面被 `fb_console_keep=1` 抑制呈现） |

## 2. 视频中读到的 boot-args（`T+00:13`，逐字识别，左端被屏幕裁剪）

```
… boot-args = debug=0x8 lo… [行首被截断]
…eb00000 … mb=128 hw_wdt_pet=1 -v console_screen=1 console_scale=2 crash_console=…
…unch_unsecure_cache=1 ignition_level=1 unentitled_ios_sim_launch=1 exec_env=backboardd;SpringBoard;CA_DISABLE_SECURE_INDICATOR=1 cpus=8 rd=md0 ufs_probe=4 root_apfs=ufs_darwin…
…scmi_perf=2 scmi_perf_doorbell=2 backlight=2 thermal=2 buttons=1 touchscreen=1 metal=1
…adreno8=14 adreno8_preempt=1 dpu_flip=1 dpu_scale=1 pandora_tu_debug=nocb th_trip=850 th_…=780 th_critical=1020 th_period_ms=500 cs35l43=5 fb_console_keep=1
```

要点：
- `metal=1`（不是 `metal=2`）：HakiosGPU/HakiosMetal 路径；同一镜像里 `gpu2-metal`（AnnibaleMetal/Turnip）也在被 SpringBoard/backboardd 使用，两条 Metal 栈同时在线（与代码 `BoardGPU.cpp`/`gpu2-metal` 逻辑需对照）。
- `cs35l43=5` **确实在 boot-args 里**，且内核日志证实已进入 `LIVE Darwin haptics active`——所以"震动不工作"**不是内核没有启动 CS40L26A 服务**。
- `fb_console_keep=1` 是录制时经 `--extra-args` 附加的诊断参数（不是脚本默认；`keep=1` 时 `show()` 仍接收并统计每个 swap、等 GPU 栅栏完成，但跳过全部绘制/拷贝/翻转，`MiniIOMobileFramebuffer.cpp:2579-2590`，屏上仍是内核控制台——不是"文本盖在 SpringBoard 画面上"）。

## 3. 逐项诊断结论（对应用户 12 问）

| # | 检查项 | 视频可见事实 | 结论/边界 |
|---|---|---|---|
| 1 | iOS 桌面真实运行状态 | 画面始终为文本控制台；日志里 SpringBoard(pid 30) 心跳/采样、backboardd(pid 39) 表面探测持续存在 | 后台 SpringBoard/backboardd 存活，swap 持续被内核接收并完成 GPU 栅栏（180 s `swap 4001 (#4000)`、195 s `swap 4901 (#4900)`），但被 `fb_console_keep=1` 抑制呈现；**画面无法证实桌面已显示**；且 SpringBoard 主线程被判定长时间无响应（反复线程采样） |
| 2 | 桌面应用启动 | 45–55 s 可见 `mobileactivationd` `signal 5` 崩溃、PosterBoard 身份删除失败；未见解锁/桌面完成日志 | 桌面 UI 启动链**存在故障**（至少录制此包如此） |
| 3 | 设置/电话以外系统功能 | 日志中仅见服务拉起（launchd、audio 插件、Bluetooth 相关库文件）；未见设置/电话界面 | 无法从视频确认除日志外的功能可用性 |
| 4 | 触控 | `touchscreen=1` 已传入，`/dev/rwtouch` 等节点在 `/dev` 列表中；视频里无人触碰屏幕 | 驱动侧参数存在，不等于触控功能通过；**本次视频不能验证触控** |
| 5 | 显示与图形渲染 | DSI `0x20090000 ctrl 0x1f5 on`、`backlight: dcs` 成功；backboardd/SpringBoard 的 surface/graphics 日志持续 | 显示控制器与背光在工作；用户态 swap 持续到达 `show()`、backboardd surface probe 0 failed 持续出现，但 `fb_console_keep=1` 下未被呈现，画面正确性无法判断；SpringBoard 侧有 gpu2-metal 堆拒绝日志（见 `docs/GPU_HEAP_BRINGUP.md`）与线程采样 |
| 6 | 亮度调节 | 仅见背光驱动初始 `15..16383` 成功日志；未见任何亮度变更/自动亮度日志 | 初始背光正常；**无自动亮度/传感器 lux 证据** |
| 7 | 震动测试及表现 | 内核 7 s 打出 `cs40l26: LIVE Darwin haptics active` + `AHSFirmwareReadyNotifier registered`；`/dev/hakios-haptic` 存在；**全程未见** `cs40l26: /dev/hakios-haptic opened by userland`、`cs40l26: tap N`、`vibration N`、`hakios: audio: the actuator plays:` 任一后续日志；音轨也无 130 Hz 蜂鸣特征（见 §4） | 内核侧已就绪；**从用户态到马达的这一段在本次录屏中没有任何一次事件**。没有证据说明驱动坏了，证据指向"iOS/音频 HAL 没有向 Actuator 写波形"或"没有触发触觉事件"（屏上只有内核控制台不阻断触控事件本身，但本次无人操作、SpringBoard 被采样，交互性未证） |
| 8 | 外放音频 | `Actuator`/`Hawking`/`Codec`/`Speaker` HAL 对象被系统询问属性（`srnd`、`aerE`、`cfsz`、`ds0r`、`evAd`、`evAS`、`dsHS`、`dsDr` 等均答"没有"）；未见 `hakios: audio: the actuator plays:` 或扬声器输出帧计数；音轨仅有环境噪声与突发拍击(见 §4) | HAL 插件已加载并被 VirtualAudio 查询，但**没有音频/触觉 I/O 的实证**；双 CS35L43 出声链路仍未打通 |
| 9 | 蓝牙/Wi-Fi 界面及状态 | 未见 Wi-Fi/BT 状态日志；boot-args 无 `bt=`（也未禁用），无 `wifi_step=` | 本次启动未启用蓝牙固件加载参数（H-141 的 `bt=2 bt_peri=1` 未传），不能据此判断蓝牙回归；Wi-Fi 无实现、无日志 |
| 10 | 电池信息与充电状态 | 未见 `battery:`/`charger:`/`IOPMPowerSource`/`adsp=`/`battmgr=` 相关日志，boot-args 无 `adsp=1`/`battmgr`/`battery` 参数 | 本镜像**未启用**电池/充电链路；iOS 电池显示与充电未验收 |
| 11 | 明显系统服务/驱动错误 | ① `mobileactivationd` signal 5 多次；② gpu2-metal `heap texture refused … OutOfMemory(Heap)` 多次；③ SpringBoard 线程被持续采样（无响应）；④ 音频属性大量 `does not have`；⑤ 部分日志行字符叠印/重影（多核并发 console 输出无行锁或滚屏残留，待核实，非 panic） | ①②③ 是与"能进桌面"目标直接冲突的阻塞；④ 需逐一核对 HAL 属性是否必需；⑤ 仅为观感缺陷待定位 |
| 12 | 内核日志/错误提示 | 全程无 `PANIC:`、无看门狗复位；`thermal` 峰值 93.8 °C 后回落；`ufs_probe=4`、`adreno8=14`、`cs35l43=5`、`backlight=2` 均正常输出 | 内核稳定；问题集中在 SpringBoard/gpu2-metal 与用户态服务 |

## 4. 音轨分析（是否能"听到"震动/外放）

- 音量：`mean_volume -37.6 dB`，`max_volume -12.5 dB`；无语音叙述（能量无语音包络；无语音识别必要）。
- 0.25 s 窗 RMS 超过 `-32 dB` 的片段集中在 `54.2–54.5 s`、`107.0–108.0 s`、`115.5–121.5 s`、`124.5–127.8 s`、`133.7 s`、`147.0–147.4 s`。
- 频谱：这些峰均为**宽带突发**（峰值 214–240 Hz、374–386 Hz、757 Hz 等，或 137 Hz 单次短促峰，无 130 Hz 及其 2/3 次谐波梳状谱），与"手指碰触手机/桌面敲击/环境人声"一致；**没有任何一处呈现 200 ms 持续 130 Hz 线性马达蜂鸣**（若马达振动，机身会通过空气传声形成 130 Hz + 260 Hz 谐波谱）。
- 结论：音轨同样**未记录到任何一次马达工作**；也无可辨的扬声器播放内容。

## 5. 可执行修复线索（按优先级）

1. **gpu2-metal 堆拒绝（A-12 已更正根因，见 `docs/GPU_HEAP_BRINGUP.md`）**：131,072 B 是客户端（CoreAnimation/SpringBoard）传给 `newHeapWithDescriptor:` 的 `MTLHeapDescriptor.size`（=2×65,536），不是 `BoardGPU.cpp`/内核的 128 KiB 上限；运行时 `heapTextureSizeAndAlignWithDescriptor:` 与分配器用同一 `heap_plan` 回答 69,632 B @ 4,096，因此该堆只能放一块 122×122 BGRA8 纹理。dada 的 nativemetal 前端在拒绝日志之后已兜底为独立纹理（是否成功、是否与 SpringBoard 采样有因果均未证）。A-12 增诊断补丁 `patches/gpu2/0003`（拒绝字段、前 8 次建堆、兜底成功/失败计数），不改堆大小。
2. **SpringBoard 无响应**：与 #1 及 `pandora-metal`/`HakiosMetal` 双栈并存有关，需在修堆后复测并采集 SpringBoard 采样帧符号（`lilvulkan_freedreno`/`HakiosMetal`）。
3. **mobileactivationd `signal 5`**：对照 `d5c95ff` 已移除 `libhakios-mad.dylib` 注入；确认最新打包不再注入该 dylib（当前 `pack-darwin26-boot.sh` 已无该注入，说明录制包来自旧包或额外参数）。
4. **震动"没反应"**：内核链路与通知器已实证启动，下一步不是改马达驱动，而是验证 `AHSFirmwareReadyNotifier` 是否被 `audiomxd`/`AVHapticServer` 看到、`AID8023` 调音文件是否随系统镜像存在、以及界面可交互后是否有 `hakios: audio: the actuator plays:` / `cs40l26: opened by userland` 日志（详见 `docs/HAPTICS_BRINGUP.md`）。
5. **音频 `srnd` 等属性缺失**：属 HAL 插件属性答复，需对照 `audio_plugin.c` 的 `property()` 表逐项判断哪些是 VirtualAudio 路由所必需（如 `srnd` 可能是 speaker route 的必需属性），否则即使有播放也不会被路由到 Speaker/Actuator。

## 6. 截图索引（`docs/assets/video-2026-12-16/`）

| 文件 | 视频时间 | 内容 |
|---|---|---|
| `00_bootargs_13s.jpg` | 13.0 s | boot-args 全行（`metal=1`, `cs35l43=5`, `fb_console_keep=1`） |
| `01_haptics_service_and_adreno_7s.jpg` | 7.0 s | `HakiosHaptics: AHSFirmwareReadyNotifier registered`、`backlight: dcs … 15..16383`、thermal/HakiosGPU/`load_init_program`（多核 console 叠印；`cs40l26: LIVE Darwin haptics active` 实际出现在 6.9 s 帧，未单独入库；原 7.1 s 帧为 init/APFS 段，已更正） |
| `02_dev_nodes_9s.jpg` | 9.0 s | `/dev` 节点列表含 `/dev/hakios-haptic`、`/dev/hakios-audio` |
| `03_audio_objects_srnd_46s.jpg` | 46.0 s | `hakios: audio: asked of object 5/7 (Hawking/Actuator) what it does not have: 'aerE' 'cfsz' 'ds0r' …` |
| `04_gpu2_heap_oom_90s.jpg` | 90.0 s | `gpu2-metal(SpringBoard 30): … heap texture: 122x122 … 69632 … 61440 available … OutOfMemory(Heap)` |
| `05_poster_setup_45s.jpg` | 45.0 s | mobileactivationd `signal 5`、`posterboard: failed to delete identity: 5`、`SpringBoard: watching its poster setup` |
| `06_backboardd_springboard_180s.jpg` | 180.0 s | backboardd/SpringBoard Metal 提交与 `pandora-metal wrapped` 统计 |
| `07_springboard_sample_190s.jpg` | 190.0 s | SpringBoard 线程采样（`lilvulkan_freedreno`、`HakiosMetal` 帧） |

## 7. 本次视频不能得出的结论（边界）

- 不能据此认定"桌面已正常显示/可交互"：`fb_console_keep=1` 使用户态帧全程未被呈现，画面只有内核文本控制台（机制见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`）；同时 SpringBoard 主线程被判定不响应，交互性未测。
- 不能据此判断触控、自动亮度、电池显示、充电、外放、Wi-Fi、蓝牙、蜂窝/基带当前状态。
- 不能据此认定震动驱动失效：内核服务与通知器有日志，但用户态没有任何一次写入 `Actuator` 或打开 `/dev/hakios-haptic` 的记录。
- 视频对应 `6ee9ace` 构建，不是分支 HEAD `2990efb`（后者未触发 kernel 构建）。


## 8. 用户复核：100–115 s 是系统卡住（不是锁屏熄屏）与 a12.8 响应

- 现象：按电源键与点屏都无反应 → **不是锁屏自动熄屏，是整个系统卡住了**。
- 100–115 s 日志：内核接连报 `memorystatus_perform_idle_demotion() timed out stuck process`，涉及
  `appstored`、`networkserviceproxy`、`eligibilityd`、`frauddefensed`、`localizationswitcherd`、`aonsensed`；
  SpringBoard 等在 `xpc_connection_send_message_with_reply_sync`；`scmi-gov` 显示 dom1 `busy=95%`，
  93–95 °C 反复 `held back 2~3 of 13`；GPU 正常（backboardd 0 错误、持续换帧、SpringBoard 继续建管线）。
- 推断（未真机验证）：K90 的 Metal 需在 CPU 上翻译/编译着色器；每次开机 `/private/var` 是空的
  没有缓存 → 全量重编 → CPU 满载 + 过热压频 → 后台服务抢不到 CPU 卡住 → SpringBoard 等不到回话 →
  桌面画不出、按键无人处理。
- 对应改动（a12.8 / 证据 A-13，见 [`docs/A12_8_SHADER_CACHE_BOOT_DIAG.md`](A12_8_SHADER_CACHE_BOOT_DIAG.md)）：
  着色器缓存经 `var.skel f` 行进镜像并在每次开机物化到 `/private/var/db/annibale-*`；
  `th_boot_grace` 开机 180 s 抬高温控 trip/clear；AnnibaleMetal prewarm 与 Mesa ir3 compile-queue
  线程降 `QOS_CLASS_BACKGROUND`；`--diag` 5 分钟内核采样（`diag: t=... swap=...`）区分"慢但在推进"与"真卡死"。
