# HakiOS · 小米 15 Pro (`haotian`) 工程交接文档

**更新日期**：2026-12-27（`063ffc2` / `kernel-0166` 已完成真机验收并同步至 `main`）
**目标机型**：Xiaomi 15 Pro（`haotian` / `2410DPN6CC`）· Snapdragon 8 Elite (`SM8750`) · Adreno 830  
**系统组合**：Darwin 26 / iOS 26.6.2 (`23G90`) · XNU 12377 (`arm64e`)  
**唯一主线**：`https://github.com/soundmidsummer-cloud/haotian-hakios`（主线 `main` 与整合分支 `port/haotian-offline` 同步）

---

### port/iphone17promax 分支复测补充（`f3efb21` 已上机，部分待确认）

当前实机 IDNT 为 iPhone18,3 / V57AP / t8150，逻辑屏 1206×2622。iPhone18,2 / V54AP 仍缺匹配的 IDNT 与音频配置。保留分支显示实验为 kernel-0167，0168 增加驻留内存窗口和重复条目检查。不得依据受窗口限制的 hw.memsize 反推物理内存。

- **已观察**　双卡打开，数据和语音切副号后主卡信号虚点。默认语音 2→1 后数据 2→1，WDS 切回主卡，机主确认主卡格数恢复。旧代码可将两路 NAS 同时绑到副卡。0169 在双卡独立上报已确认时固定两路采样，控制仍随数据卡。复测时分别切数据、语音，再一起切，核对两路独立格数与控制中心两行运营商。
- **待验收**　设置顶层与内页一致、控制中心展开后的蜂窝按钮与真实开关一致。电话与短信提供共享默认线路菜单，未做逐会话记忆。短信需 WMS 确认线路，切换中应拒发，重试不得换卡。由机主自行验证实际发出线路。
- **回音**　机主反馈听筒、免提远端均有大回音。旧包一次通话 RX 完成 2778、坏帧 0，TX 完成 2313/2313。计数无法判断声学质量。0170 使用限幅后播放参考做延时估计和相关分量消减。低音量分别验证两条路由及双方同时说话，挂断后看 matched 和 last_lag_samples。可用 `voice_echo=0` 对照。原始日志和音频不入库。
- **负载**　限制部分服务的重复拉起并补充 GCWidgets、StocksWidget 匹配。对比相同时长的退出次数、温度和定位可用性。限频不能证明 locationd 崩溃已修复。

#### `f3efb21` / P8C 实机记录

- [check](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/52063641245)、[kernel](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/52063641243)、[cellular-dylib](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/52063641220)、[annibale-metal](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/52063641196) 均成功。使用该提交的 kernel 工件内 Darwin 26 库与同版 Metal。沿用 `063ffc2` 命令行、261632 字节驻留 loader 和 V57 身份。Full-f3efb21.xnup 为 32230288 字节，SHA-256 为 `5043c1ca015e6e8fb9bbee3754a70bb317b598a993a15cbb74b29cab87cc8a1e`。纯 RAM 启动 42 项检查全部通过，蜂窝数据会话已建立。
- 双卡默认主号时 SpringBoard 记录 bars=4、bars2=4。关闭主号后 WMS 确认副号。重新启用主号，双卡均开、数据与语音均为副号时，短暂重绑后出现 `NAS report slot 1, control slot 2`，两路均获得 NR 4 格。该状态仅维持数秒，仍需双卡保持启用并单独切换两项默认值，观察 15 秒以上。关闭副号后数据、语音、WMS 自动回主号，再次启用副号后默认值保持主号。
- 电话和短信进程均加载线路选择库。机主只看到 SIM 1，无法切换。控制中心蜂窝按钮灰色，运营商只显示一行，桌面和控制中心出现多余的 P、S 前缀。控制中心初次加载时 CellularDataVC=0，SpringBoard 的 CTXPCGetSignalStrengthInfoRequest、CTXPCSubscriptionNameRequest 返回 ENOTSUP。不能由内核上报推断界面已通过。
- 启动后的前 540 秒按进程名与 PID 去重。STExtractionService 被终止 14 次，locationd 崩溃 4 次（后两次间隔约 120 秒），GCWidgets 和 StocksWidget 分别出现 4、3 次 watchdog 终止，另有一次 StocksWidget SIGTERM。Preferences 发生一次 0x8badf00d 超时。SoC 最热传感器峰值 70.3 °C，第 480–540 秒中位 44.6 °C。不同负载窗口不可直接比较。发热、重复退出仍未通过。

- 后续两次通话 TX 分别完成 2706/2706、6471/6471，RX 坏帧均为 0。回声匹配 25、22 次，最后匹配的参考延迟分别约 300、288 ms。机主报告本端疑似听见自己，听筒和免提的对端均只有杂音。麦克风原计数 3180480、7577280 样本，驱动每个 DSP 完成事件固定记 960 样本，上行实际有效样本数尚不明。

#### kernel-0171 复测目标
按 DSP 完成长度读取，短包不取旧数据。仅通话读取积压超过 60 ms 时丢弃旧数据到 40 ms。挂断后核对 short_periods、voice_trim_samples 和双方听感。电话及短信改为并列选卡，仍共用默认线路。撤销 P/S 前缀，控制中心仅在匹配到单个运营商标签且两路均注册时尝试双行。需核实实际画面和蜂窝按钮交互。保留原生定位服务及当前麦克风输入，不把编译通过视作实机通过。

### 最新真机验收基线：`063ffc2`（`kernel-0166`，165 kernel + 8 OpenCore 补丁）

- **CI 构建**：`check` `52057601411` / `cellular-dylib` `52057599639` / `annibale-metal` `52057599687` / `kernel` `52057599711`（全部 `success`）
- **本地纯 RAM 载荷**：`work/accept-063ffc2/Full.xnup`（`32,195,840 B`，`sha256=6b6dd81d8af3d505`；未传 `voice_audio=1`，默认开启语音音频；启用 `scmi_scene=1 th_ladder=1 adreno8_early=1 net_idle=1 wifi_quiet=1`）
- **本地实机日志**（不入 git）：`work/accept-063ffc2/logs/Full_t95.txt` 与 `Full_post_user.txt`

#### `063ffc2` 已真机验证通过项
1. **默认开启双向通话音频（固化）**：`g_voice_audio_enable=1` 默认生效，已移除 set-only `mod cfg DEC/ENC/MRX/MTX` 调试探测。实测约 60 秒通话（`vsid=0x11dc5000`）：`rx_done=3588 rx_bad=0 rx_peak=23513 tx_sent=3046 tx_done=3046 tx_peak=3253`，`duplex/VCAP/VPLAY stop`、`VCPM uncal` 与 `close` 全部 `OK (w1=0)`。
2. **通话中硬件音量调节与音质**：`kern.hakios.voice_volume`（`0..100`，`75 = 0 dB`）+ `buttons.c` 音量 +/- 按下与长按回调（每步 `±6%`）+ `fill_period()` 平滑斜坡与 `±26000` 软限幅生效。日志实证 `voice8750: volume -> 76% (q15=33534) -> 70% (q15=26029)`；机主确认声音大小明显变化、无咔哒声/破音，挂断后双扬声器与语音备忘录恢复正常。
3. **双卡独立 QMI NAS2 与状态栏/关于本机**：`NAS:`（SIM 1）与 `NAS[sub1]:`（SIM 2）均实时注册 `中国联通 (460-1)`、`NR -96..-80 dBm`、4 格信号；`ims_wds[0]`/`[1]` 均为 `status=2`、`imsa status=2`、数据会话 `10.13.172.171`；实拍确认顶部状态栏双 SIM 4+4 信号格与 `5G` 图标正常，「关于本机」正面/背面 SIM 卡信息正常。
4. **待机功耗/温控明显改善与 0 故障**：`scmi-scene` 累计 `idle=3828`、`limited=15004`；待机电池温度 `37.5 °C`、整机电流 `-499..-692 mA`；待机 SoC 最热点 `46.5–46.9 °C`（零限频），`timer reads trapped` 回落至 `747–791 /s`；全日志 **0 次** `panic` / `Data Abort` / `SMMU fault` / `NO_RANGE`。
   - 对比 `d602905`（`kernel-0165`）：`d602905` 仍保留作为首个双向通话里程碑（连续 4 通、双卡、EVS 16 kHz / 8 kHz、听筒+免提，日志 `work/accept-d602905/logs/Voice_after_call.txt` 与 `Voice_volume_test.txt`）。

#### 仍待下一轮解决的问题
1. **设置顶层「Cellular / 蜂窝网络」仍显示 `Off >`**：进入内部页面则正确显示 `Primary >` 且两张卡均为 `On >`（iOS 26 顶层行可能经 SwiftUI/独立数据源绕过了 `PSTableCell`/`PSSpecifier` getter hook）。
2. **控制中心展开面板「蜂窝数据」按钮仍为灰色，且控制中心左上仅显示 1 行运营商（`中国联通`）**：虽不再出现 `.... 副号`，但展开连接面板与双卡行显示仍需继续排查实际数据源。
3. **电话 App 与短信 App 无法选择 SIM 1 / SIM 2**：拨号/发短信缺少双卡线路切换入口。
4. **高负载/操作期间机身温度仍偏高**：日志中仍存在 `STExtractionService`（12 次 `SIGKILL ns=28 0x105`）、`locationd`（8 次 `SIGSEGV`）、`GCWidgets`（5 次）、`StocksWidget`（3 次）重复退出，待继续治理。

---

> [整合矩阵、边界、开关与上机命令](OFFLINE.md) · `main@0b6b8ca` + `port/iphone17promax@aca9bc5` · 161 kernel + 8 OpenCore。以下 H 编号均为历史，整合版所有上机项均为 `PENDING_DEVICE_TEST`。

## 1. 当前仓库与基线状态

- **最新已真机验收基线（`H-172`）**：**`423ff4b`**（`kernel-0142`，**`149 patches`**）
  - CI：`check` `51924141896` / `cellular-dylib` `51924141913` / `kernel` `51924141966`（全部 6/6 Job 绿灯）
  - 载荷：`work/p8c-ci/p8c-423ff4b.xnup`（`31,899,840 B` / `30.42 MiB`，`sha256=962534be89d5e3f2`）
  - 启动镜像：`work/p8c-ci/boot-p8c-adb-resident.img`（含 `261,632 B` `loader.efi`，纯 RAM 启动、零分区写入）
  - 实测日志：`work/p8c-logs/423ff4b/log_post_user.txt`（`1,331,005 B` / `14,192` 行，不入 git）
- **早期验收基线（`H-171`）**：`dfa4c21`（`kernel-0135`，`142 patches`；`Full-dfa4c21.xnup` `32,206,336 B`，`sha256=9ccb5cb6d7e19623bdfb9a33f8513aa1fd45c24228ebedda640b797ae1ebd553`）

### H-175 当前交接

**保留 H-172 的功耗、流畅度、双卡全屏来电与 H-174 的 Wi-Fi 图标修复。** 最新真机为 `5dc3ccb`，最新驱动为 `c4952e4`（`kernel-0145`）。普通包 `d3f6ada` 还包含电池百分比显示修正，尚未上机。

| 功能 | 已确认 | 仍需验证 |
|---|---|---|
| Wi-Fi 和 5G | H-174 在设置中关掉 Wi-Fi 后，机主确认 Wi-Fi 图标消失、5G 恢复。驱动和界面数据均为 0 → 1 → 0。 | 保留断链时显式禁用 Wi-Fi 项的逻辑。 |
| 电量 | H-174 主电池图标恢复。机主看到横向小电池，随后出现 1% 和低电量提示。同期 SpringBoard 连续记录 `soc=89 published=89`、`soc=0 published=0`、`soc=89 published=89`。 | H-175 大幅跳变隔一秒再读，检查 `SOC jump deferred`、`SOC accepted`、`published` 和实际提醒。须覆盖原来数分钟后才出现的跳变。 |
| 控制中心 | 控件对齐、滚动正常。副卡数据项为启用、4 格，屏幕仍只有一张卡，蜂窝按钮灰色。 | 检查展开面板和按钮实际查询的数据源。当前两路共用信号读数。 |
| 地图 | `23G90` 上确认定位服务重复崩溃，旧版规则不匹配。 | 需要同版定位符号或可核对的本地系统文件。 |
| 录音与通话 | 两个模拟输入均出现呼啸。通话接通后无有效收发。 | 默认继续关闭实验语音，检查通话会话建立和实际 PCM 收发。 |

`kernel-0145` 的驱动回归测试为 10 项 SOC 复读、13 项跨周期检查和 9 项容量处理。上述序列证明至少有一次 0 值已进入状态栏数据源，尚不能确定每次弹窗都来自同一种硬件错误。保留真正的低电量读数，禁止用固定百分比掩盖故障。

**控制中心照片与日志对照**。H-174 照片左上只显示「副号」，右上有 Wi-Fi 和电池图标，缺少百分比。同期日志中两张卡均启用，默认数据卡为主卡，蜂窝数据已连接，电池发布值为 87%。无法从照片判断数据实际走哪张卡，也不能由按钮颜色推断数据断开。检查单卡显示时要区分状态栏视图数量与 SIM 数量。SpringBoard 在本轮出现过重启，复测时检查重启后的显示是否持续正确。

切换 Wi-Fi 的日志中，原生电池项含 `detailString=90%`，刷新后容量仍为 90，百分比字符串消失。`d3f6ada` 优先保留容量匹配、启用且有文本的原生项，必要时补写百分比。复测对照 `native`、`published`、`detail` 和控制中心实拍，分别确认容量、文字和误报。此改动未解决单行信号和灰色按钮。

**H-175 主机验证**。GCC 和 Clang 19 均通过全部 32 项电量检查。语音通路建立、拆除和 13 项故障注入检查通过。静态门禁覆盖 152 个补丁。以上结果不能证明手机上电量正确或通话有声。

### H-174 复测记录

`5dc3ccb`（`kernel-0144`，151 个补丁）基于 H-173 实测反馈。普通包使用 P8C、`mic_adc=3`、`voice_audio=0`。构建见 [kernel](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/51934441510)、[cellular-dylib](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/51934441642) 和 [check](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/51934441515)。

- 在驱动直接发布只读 `kern.hakios.en0_link_active`，断链时显式清除旧 Wi-Fi 项。核对 `statusbar: en0=`、`wifi=` 及关闭后 5G 是否恢复。
- 首次低读数或 SOC 跳变超过 3 个百分点时复读，最多采样三次，无法确认则丢弃。连续失败后延时重试。每次刷新独立电池项，对照 `battery: soc=` 和 `published=`，同时核对屏幕数值。正常的 0% 和 1% 不设下限。
- 控制中心副卡条目补本地线路标签，不借用主卡运营商名称。现有信号格来自共享读数，不能证明双路独立测量。机主确认数据按钮仍为灰色。
- 对已应用补丁的内核树运行 `python3 scripts/test-sm8750-gauge.py`。H-174 本地 GCC 和 Clang 19 均通过当时的 19 个用例，H-175 已扩充到 32 项。

本次三项 CI 成功。普通包 `p8c-5dc3ccb.xnup` 为 31,904,240 B，SHA-256 为 `bb7fc730eae99dddf03f789fd45bd844d2a2998634310c99ee3f65907d60e671`。纯 RAM 启动通过 42 项检查，蜂窝数据已连接。开机连续两次 SOC 90%。未开启实验通话音频。SpringBoard 在电量从 90% 变为 89% 时同步发布了两个正确值。Wi-Fi 断开、连接、再断开时，内核 en0 和状态栏 wifi 均记录 0 → 1 → 0。定位进程仍在相同位置崩溃。

### H-173 基线与证据

- `957b6d7`（`kernel-0143`，150 个补丁）基于 `02ae7da`。保留 H-172 的温控、控制中心布局、双卡全屏来电及 P8C 启动方式。构建见 [kernel](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/51931149789)、[cellular-dylib](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/51931149772) 和 [check](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/51931149619)。
- 普通包沿用 `mic_adc=3 voice_audio=0`。H-173 独立测试包用 `mic_adc=4 voice_audio=1`，用于对比另一条经开机探测有信号的模拟麦克风输入并测试通话。不要把实验参数写入日常配置。对比时须记录输入通道和听感。
- 原始日志、身份文件、固件、音频校准数据和整包只留本地。复测看 [阶段记录](../PORT_STATUS.md) 与 [证据台账](../EVIDENCE_LEDGER.md)。

### H-173 构建与上机结果

三项 CI 全部通过。两个本地包均为 31,903,968 B。校验原始 CI 压缩包、内核清单、Metal 文件及 XNUP 解析回读后，仅启动了 VoiceTest。已核对加载器、USB 描述和设备身份与 `423ff4b` 一致。待机抽样一个 10 秒窗口内总 CPU 时间为 1.686 秒，随后热点为 41.1 °C。

| 本地产物 | SHA-256 |
|---|---|
| `p8c-957b6d7.xnup` | `670f4d712956a056cf30b1a69fa55b53b16d195ddb9b900feff32fe20c0a00df` |
| `VoiceTest-957b6d7.xnup` | `1b4ba9632bad2fd6495aeec4452caadd2c35dd8357bc43b49631fcc83371ed7d` |

- 42 项启动检查通过，数据会话已建立。HAL 跳过 3 个插件。系统电量计与状态栏主电池项均为 96%，两次容量回退为 5543/5774 mAh。SpringBoard 查询订阅信息得到应答，双卡启用时副卡项启用且为 4 格。日志已捕获 en0 从 up 到 down。机主确认开机显示正常，随后电量变为 0，Wi-Fi 断开图标仍在，控制中心仍为单卡且蜂窝按钮灰色。一次失败读取虽出现 soc=0，但 ok=0 的样本未发布。
- 定位未通过。`23G90` 上现有 10 处兼容检查均报告版本不符。启动日志中最初 15 次崩溃分别扣除共享缓存与进程偏移后均为 `PC=0x2a53a5e04`、`LR=0x100046304`。本机现有两份定位程序的版本均为 `24B119`，需使用 `23G90` 同版本符号核对，不可直接套用旧版位置。

- 机主确认地图仍不能定位。第 4 路麦克风录音峰值 679、满幅 0，回放仍有呼啸。通话启用参考支路后依旧双向无声，挂断前 `rx_done=0 tx_sent=4 tx_done=0 rx_peak=0`，关闭后才归还。启动时 `modem_apps` 已双向打开，但状态探测返回 `w1=1`，没有证据证明调制解调器语音会话已建立。不能仅据音频图启动成功判为通话通过。通话后热点一度为 64.6 °C，随后回落到 42.3 °C。

### 近期提交演进（`H-170` → `H-172`）

| 提交 | 补丁 | 核心内容 | 状态 |
|---|---|---|---|
| `4b1b2cd` / `9bc46a1` / `375583d` | `kernel-0131` | 真实 QMI DMS 基带版本 / MCC / MNC / IMS 合规透出、截图存相册、长按关机 GUI、切换地区不卡死 | ✅ 已真机验收（`H-170`） |
| `1afd71e` + `828020c` | `kernel-0132` | SM8750 真双卡 DSDS（`cellular_sim_mask` / `data_slot` / `voice_slot`、UIM 分槽启停、WDS/DSD/Voice/IMSA/IMSS/WMS 订阅绑定）、听筒路由、`modem_apps` GPR、5 GHz Wi-Fi（`ath12k`） | ✅ 已合入主线 |
| `e561312` | `kernel-0133` | 双卡 DSDS 切换与初版 SM8750 语音音频图试验 | ✅ 已合入主线（发现精简 VCPM 图会卡死 ADSP） |
| `d5297c0` | `kernel-0134` | 并发双槽 `ims_pdn[2]`、`nas.c` 忽略非请求 `0x24` (`flags==4`)、`adsp_sm8750.c` `gpr fail` 限流、`kern.hakios.voice_audio_enable` 开关、About `已关闭` / `Off` | ✅ CI 全绿 & 已真机实测 |
| `dfa4c21` | `kernel-0135` | 修复 UIM DEACTIVATE 误清 `nas_ctl_asked`、`g_voice_audio_enable = 0` 默认关闭（保护双扬声器与语音备忘录）、`my_plan_cell_refresh()` 居中标签补齐 | ✅ 已真机验收（`H-171`） |
| `2bc1b89` | `kernel-0136` | `nas.c` 轮询解析 `0x004D` (`NR5G TLV 0x4A`)、UIM 完成后 `nas_rebind_pending` 重绑、`PSUICellularPlanTableCell` 禁用行修复、背面 SIM `蜂窝网络技术` | ✅ 已合入主线 |
| `8438074` + `6e3c441` | `kernel-0137` | 按卡号解析 SIM 开关、刷新活跃线路、默认启用 SoundWire 麦克风、将成对 RX/TX VCPM 语音图置于 `g_voice_audio_enable=0` 守卫后 | ✅ 已合入主线 |
| `928d7f8` | `kernel-0138` | SoundWire 余量与每次采集轨计数、单卡状态刷新与开关缓存 | ✅ 已合入主线 |
| `7f975ea` | `kernel-0139` | 仅在接通通话时打开麦克风、试验远端参考支路与状态更新恢复 | ✅ 已合入主线 |
| `35cee16` | 用户态 | 移植 `nx789j` `libhakios-audiomxd.dylib`（`endpointmanager.xpc` 匿名 stub）、调优 `xpc-sink` 与状态栏信号格 | ✅ 已合入主线 |
| `6d8ef39` + `8d357e4` | `kernel-0140..0141` | SSC → IOHID26 传感器/自动旋转/BMP5 气压计、`locationd`/`gpsd`/`XTRA`、`ST21NFC@0x08`（默认 `nfc_sm8750=0` 待机）及 CI 编译修复 | ✅ 旋转/气压计/NFC 待机已实测 |
| `64b7d02` | `kernel-0142` | 并发第二路 SIM2 QMI Voice 客户端（`voice_port2` 绑定 `sub=1`，`kcid = cid + 16`）、全屏来电 UI hooks、`inject.conf` 拆分 `locationd` 双行、`locationd`/`gpsd`/`InCallService` 目录与 plist | ✅ **已真机验收（`H-172`：主/副卡均全屏来电）** |
| `a004c42` | 用户态 | 状态栏在 `en0` 连接时显示 Wi-Fi 图标并隐藏 `5G` 角标、放行 `SpringBoard` → `chronod` 恢复控制中心控件、补齐 `ControlCenter`/`chronod`/`wifid` `var.skel` 目录 | ✅ **已真机验收（`H-172`）** |
| `423ff4b` | 用户态/`mkxpc` | 剪除已禁用守护进程对应的 Audio HAL 插件（`BTAudioHALPlugin`、`usbaudiodxpc`）、`xpc-sink` 扩至 32 服务（15 即时拒绝 + 17 自适应退避）、移植 `libhakios-chrono.dylib`（HEIC→PNG + `0x3e9` widget 守卫）、清理 `audiomxd` 双重日志并加 16 槽查找诊断 | ✅ **当前真机验收基线（`H-172`：待机 CPU/温控根治）** |

---

## 2. 铁律与环境防坑清单

1. **严格纯 RAM 启动（严禁刷写）**：
   - 只允许 `fastboot boot` + `adb push /ram/`，**严禁**任何 `fastboot flash` / `dd` 写入 UFS/EFS/NV/LUN5 分区。
2. **必须使用的 RAM 启动镜像与 `loader.efi`**：
   - **✅ 必须使用**：`F:\ios-haotian\work\p8c-ci\boot-p8c-adb-resident.img`（搭配 `work/p8c-ci/p8c-stageA-r2-8dc169c.xnup` 中的 `261,632 B` Resident-ADB `loader.efi`；历史兼容包为 `work/realdevice/p8-adb-aid8023/boot-p8-adb-aid8023.img`）。
   - **❌ 严禁使用**：旧版 `F:\ios-haotian\work\realdevice\boot-xnuuefi-adb.img`（缺少 UFS handoff 补丁，会破坏 `/dev/ufs_darwin2` 挂载）。
3. **触摸与 NFC GPIO 物理隔离红线**：
   - `haotian` Synaptics S3910 SPI 使用 `GPIO 32..35`；`ST21NFC@0x08` 仅允许使用 `GPIO 40/41/42/99/75/46` 且默认 `nfc_sm8750=0` 待机。
4. **`com.hakios.xpc-sink.plist` 防碰撞红线**：
   - **严禁**接管活跃或受专用机制保护的服务：`com.apple.airplayd`、`com.apple.coremedia.endpointmanager.xpc`、`com.apple.fairplayd.*`、`com.apple.locationd.*`、`com.apple.wifid`、`com.apple.audioanalyticsd`、`com.apple.remindd`、`com.apple.Maps.*`、`com.apple.CommCenter.*`、`com.apple.chronod*`、`com.apple.cloudd`。
   - `StatusKit.*`、`backupd`、`wifianalyticsd*`、`bluetooth*`/`BTServer*`/`BTAudioHALPlugin.xpc`/`usbaudiod` **必须留在自适应退避队列**（`ImmediateRejectServices` 之外），防止无退避重连风暴。
5. **语音音频默认守卫**：
   - 保持 `g_voice_audio_enable = 0` 默认关闭（仅允许 `voice_audio=1` 显式试验），确保通话挂断后双扬声器与语音备忘录零污染。
6. **基带 10 项合规红线（零伪造）**：
   - 禁止伪造或写死：IMEI/MEID、RF 校准、发射功率/PA、支持频段、MCC/MNC、APN、PCI/ARFCN、5G NSA/SA 状态、IMS/VoLTE/VoNR 参数、Modem 固件版本（须从 QMI 真实读取）。
7. **仓库清洁与 Windows 宿主规则**：
   - 保护 `main`，实验提交仅进入工作分支；严禁提交 `work/`、原始日志、个人电话号码或临时脚本；不要修改 `upstream/kernel` 与 `upstream/bootloader`。
   - PowerShell 5.1 使用 `;` 与 `$LASTEXITCODE`（禁用 `&&`/`||`）；Git Bash 须设置 `export TMPDIR=/f/ios-haotian/work/tmp` 与 `PATH=/f/ios-haotian/work/tmp/bin:$PATH`。

---

## 3. 真机已验收功能清单

### H-174 新增通过项（`5dc3ccb`）

- **Wi-Fi 与 5G 图标切换**。连接 Wi-Fi 后显示 Wi-Fi 并隐藏 5G。在设置里关闭 Wi-Fi 后，机主确认 Wi-Fi 图标消失、5G 重新出现。内核链路和界面发布值同步变化。
- **普通包启动与蜂窝连接**。P8C 纯 RAM 启动通过 42 项检查。双卡开启时默认数据卡为主卡，蜂窝数据会话已建立。控制中心显示仍有误。

### H-172 保留项（`423ff4b`）

- ✅ **待机发热与 CPU 负载明显改善（`423ff4b` 实测数据）**：
  - 待机总 CPU（375 进程）：`16.1–24.1 s / 10 s` → **`1.70–1.71 s / 10 s`**（下降约 **10×–14×**）；
  - `launchd[1]`：`7,585–8,494 ms / 10 s` → **`7–8 ms / 10 s`**（下降约 **1,000×**）；
  - `audiomxd`：`3,850–4,932 ms / 10 s` → **`0–25 ms / 10 s`**（且 `hakios-audiomxd26` 首次触发 `served first 'gemp' with objectID=0`）；
  - `timer reads trapped`：`121k–149k /s`（`0 times parked`）→ **`2,021–2,666 /s`（`parked now`）**（下降约 **55×**）；
  - `scmi-gov`：`dom0=0/15(cap=15 busy=0%) dom1=3/11(cap=11 busy=8%)`（零热限频）；
  - 稳态 SoC 最热点温度：`55.3–59.6 °C` → **`38.0 °C`**（整机放电电流由 `-1,234 mA` 回落至 **`-581..-636 mA`**；机主确认体感明显凉爽且流畅，0 panic / 0 `ScreenTimeWidgetExtension` `0x3e9` SIGKILL）。
- ✅ **双卡主/副卡全屏来电界面（`64b7d02` / `kernel-0142`）**：主卡（SIM1）与副卡（SIM2）作为被叫时均确定弹出原生全屏 `InCallService` 来电界面（`preferredPresentationMode -> 2` + `voice_port2`）。
- ✅ **控制中心布局与流畅度（`a004c42` + `423ff4b`）**：控件对齐、顺畅不卡顿（`libhakios-chrono.dylib` 拦截 `public.heic -> public.png` 并抑制 `PassbookWidgets`/`HomeWidget`/`HealthBalance`/`Sleep`/`ScreenTime` 看门狗循环）。
- ✅ **状态栏 Wi-Fi 图标（连接态）**：连接 Wi-Fi 后状态栏正确出现 Wi-Fi 图标并隐藏 `5G` 角标。H-174 补验断开状态。
- ✅ **传感器、自动旋转、气压计与 NFC 待机（`kernel-0140..0141`）**：自动横竖屏切换正常、`BMP5` 气压计上报（`998.192 hPa`）、`/dev/hakios-nfc` 默认待机且 Synaptics 触控零回退。
- ✅ **继承已验收项（`H-170..H-171`）**：Metal 2 桌面与 0 panic、语言/地区切换恢复、Synaptics S3910 触控、实体键/短按截图存相册/长按组合键「滑动来关机」GUI、双 `CS35L43` 扬声器外放（通话挂断后正常）、`CS40L26` 震动、自动与手动亮度、2.4/5 GHz Wi-Fi 上网、5G NR 与副卡 DSDS 上网/`10010` 拨号、关于本机真实基带版本、`MobileSMS` 短信、语音备忘录可录放（音质另见第 4 节）。

---

## 4. 残余问题与下一轮精准入口

### 电池与状态栏

H-174 已通过 Wi-Fi 断链显示复测。保留 `kern.hakios.en0_link_active` 检查，接口启用本身不足以证明已连接。

早期日志明确出现 `mainBatteryEntry`，容量为 95。刷新时需要保留原生电池项。新代码按 `kern.hakios.battery_soc` 更新容量和详情，不用固定值。H-172 电量计为 93%–96%，曾在 SOC 94% 时读到 `rem=0 full=5774`。驱动现校验两个可选寄存器，满充容量异常时复用上次有效值，剩余容量异常时按 SOC 和有效满充容量换算。

**1% 提示的来源尚未确认。** `BoardBattery.cpp` 从 `percent_hundredths` 设置 CurrentCapacity，零电荷量会跳过 AppleRawCurrentCapacity 更新。单次 rem=0 不足以证明系统按 0/5774 显示 1%。复测应同时记录电量计、状态栏和弹窗，不掩盖真实低电量。

### 控制中心和双卡

H-172 下拉流畅且对齐，但只显示一个信号，蜂窝图标灰色。早期日志确认扩展已加载，后台回收本身不能说明失败。SpringBoard 现仅代答订阅、双卡能力和数据开关查询，其余请求原样转发。验证两卡启用、分别关卡、Wi-Fi 断开、蜂窝数据手动开关，核对显示和真实数据会话。保留两张卡的全屏来电行为。

### 定位与地图

H-172 能读到 XTRA 状态，`locationd` 仍多次以信号 11 退出，故障地址为零。新代码按主可执行映像查找进程，保护计步回调中的空指针，向控制台输出 `#hklocd,patch` 匹配结果与主映像 slide。按同一进程的主映像 slide 还原 LR，避免混用共享缓存 slide。须验证进程持续运行以及地图获取真实位置。不要记录或提交坐标。

### 电话与录音

- `928d7f8` 实验包中，主卡来电和副卡外拨都接通。两次语音图 open、prepare、start 成功，但通话中 `rx_done=0 tx_sent=4 tx_done=0`，挂断后才变为 4/4，接收峰值为零。挂断回收缓冲区不能算通话成功。`7f975ea` 增加远端参考分支，接听后才开麦，并在关闭前记录计数。应对照 `before stop`、持续收发和双方听感。
- 录音有声但机主仍听见呼啸。一次低音量回放对应采集峰值 3430、满幅样本 0、首样本延迟 0.16 秒、一次短读。需分别排查输入及播放链路。保留通话默认关闭的保护。
- HAL 排除表补入设备实际使用的 `CarPlayHalogen.driver`。检查待机 CPU 与热反馈，不改 H-172 温控阈值。

---

## 5. 常用命令速查

```powershell
# 1. 查看仓库状态（勿误提交 work/ 或临时文件）
git -C F:\ios-haotian status -s

# 2. 抓取运行中 iOS 26 的完整实机日志（原始字节，避免 PowerShell 重定向乱码）
python -c "import subprocess, pathlib; pathlib.Path(r'f:\ios-haotian\work\p8c-logs\live.txt').write_bytes(subprocess.run(['adb','-s','UEFI000001','shell','log'],capture_output=True,timeout=30).stdout)"

# 3. 纯 RAM 启动 H-172 已验收载荷（历史基线）（严禁 fastboot flash）
fastboot boot F:\ios-haotian\work\p8c-ci\boot-p8c-adb-resident.img
adb -s UEFI000001 push F:\ios-haotian\work\p8c-ci\p8c-423ff4b.xnup /ram/
adb -s UEFI000001 shell start

# 4. 运行静态构建门禁（当前 169 patches；本地 upstream 未打补丁时的 13 项提示属预期）
& 'C:\Program Files\Git\bin\bash.exe' -c 'export TMPDIR=/f/ios-haotian/work/tmp; export PATH=/f/ios-haotian/work/tmp/bin:$PATH; bash scripts/verify-build-gates.sh --static'
```
