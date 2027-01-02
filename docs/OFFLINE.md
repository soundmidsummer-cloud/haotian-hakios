# haotian 离线整合与 RAM 验收

**状态口径（2027-01-02）**：**`main@109f9a2` 已整合 `64ed7b2`（M1/M2）、`aa42044`（原生 120 Hz + O2 硬件 LTPO + `fb_direct=1` 零拷贝 + Memoryless + S3910P 240 Hz/1000 Hz 触控 + 5,526 预热缓存）、`36c8ad5`（充电防抖与 `locationd` 崩溃归零）、`90bc5b1`（NFC Phase 1–4C 含原生底部弹窗）、`47fb23e`/`0325988`（通话默认听筒、蓝牙防锁死与回退本机麦、陀螺仪/水平仪/指南针）、`d195f9f`/`d73cfeb`（闹钟原生弹窗、桌面天气小组件、蓝牙 Page Scan 自动重连、短信底部回复输入框与收发回执）及 M4 `f4e462b`/`109f9a2`（分区锁定持久化 `/private/var` APFS + 独立 `boot_b` GOP 5 秒双系统菜单与 ~2～3 秒极速高通 A/B 硬件切槽），累计 `236 kernel + 8 OpenCore = 244` 补丁 + `annibale/0001..0007`（`docs/PATCHES.sha256` 261 项）**——所有新增显示/触控/缓存开关、`gpsd_compat=1`、`weather_quiet=1`、`nfc_probe=1`、`ufs_write=1`、`var_apfs=1` 与 `dualboot_menu=1` 均默认关闭，保留 60 Hz 纯 RAM 零刷写安全基线。其余未单独上机验证的可选变体（`bb=1` Route B、`gpu_reclaim=1`、`gpu_ib256=1`、`iPhone 17 Pro Max` IDNT）仍为 **`PENDING_DEVICE_TEST`**。active 仍为 iPhone 16 Pro，17 Pro Max 目标依赖对应 IDNT 和系统卷，不能混装。全程保留原有启动镜像和备份，仅 M4 阶段 2 在用户明确授权并验证备份后按需刷入 `boot_b`（绝不触碰 `boot_a`）。

## 冲突与证据

|范围|处理与验证|
|---|---|
|共同基点 02ae7da|main 0b6b8ca 独有 11 提交，port f6c6dc3 独有 21 提交。后续纳入 aca9bc5 的 LLVM 修复。README、README_EN、EVIDENCE_LEDGER 手工合并。另八处共享文件为两个 CI、PORT_STATUS、HANDOFF、pack、verify、inject_calls、mkxpc。|
|0143–0148 六处重号|保留 main 电量、Wi-Fi、Route B。port 原 0143–0149 顺移为 0149–0155，依次为身份、页表、窗口、地址回收、IB、计时和 SCMI、场景功耗。保留历史 0005 空号。完整路径与文件摘要见 [PATCHES.sha256](PATCHES.sha256)，包含非默认历史栈，不能混用。|
|0156|只读语音开关，VSID 和会话代次一起发布，断开服务与关机清理，避免快速重拨沿用失败状态。GCC/Clang 运行 13 处拒绝、取消、双卡切换和 bb26 宿主套件。modem_apps 的 GET_SPF_STATE 探测只打印原始字，须把 op、token、w0 和 w1 配对。单独 w1=1 无法证明 PCM 失败原因。|
|0157|WCD9395 模拟 +12 dB，SoundWire TX 降 6 dB，播放再降 6 dB。初始化同步衰减，另可减 0–18 dB。48 kHz、16 位单声道、960 帧即 1920 B/20 ms。audiomxd 的服务应答不能证明硬件回环。须分离耳机回放、扬声器和静音采集。|
|0158|locationd 签名和计步指纹改用完整长度受检的读取。gpsd 的 GNSS 库与 locationd 两行注入独立。缺 23G90 主程序、匹配 UUID 的 dyld_shared_cache_arm64e 及分片/符号、同一故障的 Binary Images、线程栈和各自 slide。PC 0x2a53a5e04 与 LR 0x100046304 分别归属映像后再解滑，禁止套用别次地址。|
|0159|原 cellular_sim 取两卡最大值，现增加真实槽 1。修复 SIM 热变化缓存、主行无标签和 getActiveContexts: 转发缺口。数据开关读 cellular_mode，实际连接读 cellular_data，不能互推。单 NAS 客户端仅向已确认槽发布本次轮询读数，另一槽无样本时为 0，不证明无信号。双客户端并发、23G90 实际按钮 selector 与视图行数尚未证实。|
|0160|GPU 回收改为可选。核对 BoardGPU、Adreno 计时、SCMI 限幅、五场景、热滞回和网络退避，执行 test-power 和 test-gpu-phase4。静态和模型不能排除定时器陷入、锁竞争与真实负载下的抖动。|
|0161|为上游 workbench 补齐无触摸、无显示和无 GPU 活动的输入。直接调频模型固定 scmi_gov=0，稳态温控模型固定 th_boot_grace=0。仅测试设置，保留原断言。|
|0162|GLINK 未入队的 RX 缓冲延后重试，按槽清零失败计数。单槽连续四次拒绝后停止本会话并释放麦克风，不重发 DSP 持有的缓冲。队列成功但 DSP 无回调仍需实机定位。|
|0163–0165|SM8750 VCPM 语音图（VSID 绑定、4 表校准、RAT 端点、`SMART_SYNC` `0xb00000e6`、`MFC_RX` `0xb00000e9`、48 kHz TX 节拍）。**`d602905`（`kernel-0165`）已实机验证双向通话有声（4/4 通，双卡，听筒+免提，挂断后外放与录音恢复，0 内核故障）。**|
|0166|固化通话音频默认开启（`g_voice_audio_enable=1`，`bb=1` 或 `voice_audio=0` 时关闭），移除 set-only `mod cfg` 探测；新增通话音量 `kern.hakios.voice_volume` + 音量键回调 + 平滑斜坡与软限幅；新增独立 `nas_client2`（SIM 2）真实 NAS sysctl。**`063ffc2` 已实机验证并同步 `main`**。|
|0167|双卡独立 NAS 固定与 WMS 确认守卫：`nas_client` 固定 SIM 1、`nas_client2` 固定 SIM 2，切换数据/语音至副号不丢主卡采样，`wds_advance` 检查目标卡注册状态，新增 `kern.hakios.cellular_sms_slot_applied`。|
|0168|播放参考相关回声抑制（`echo_filter`，`voice_echo=0` 可关）与 DSP 有效采样长度读取 / 40–60 ms 采集延迟封顶（`short_periods`、`voice_trim_samples`）。|
|0169|听筒硬增益 `12 dB` + `/ 2` 单声道混音、`voice_vol_to_q15` 宽曲线（`50%=0 dB, 100%=+12 dB`）与 `10%` 音量键步进、`echo_filter` 后通话专用上行增益 `kern.hakios.voice_tx_gain_db`（默认 `12 dB`，免提 `+3 dB`），并将 `fill_period()`/`voice_post_write()`/`voice_soft_limit_i16()` 全改为 `int64_t` 运算。**`fd5d99a` 已实机验证并同步 `main`**：双向通话清晰响亮无回音（`rx_done=2914 rx_bad=0 rx_peak=26657 tx_done=2583 tx_peak=32170 vol=100 tx_db=12 echo matched=252`）、电话/短信选卡与开关卡正常、控制中心两行信号格 + 运营商第一行 `5G` 无重叠且飞行模式不再误染、待机 SoC `41.1 °C`、0 故障。**待修**：① 设置顶层「Cellular / 蜂窝网络」仍显示 `Off / 关闭`；② 控制中心蜂窝按钮灰色点击回弹（探测到 `CC[6] CCUIRoundButton id="cellular-button" en=0 sel=0`）；③ 切副号后控制中心状态栏异常与返回桌面运营商拖影；④ 残余 `STExtractionService` / `locationd` / `GCWidgets` / `StocksWidget` 退出。|
|0170|`locationd` 空字符串保护（`__DATA,__interpose` `hk_strlen`/`hk_strnlen`/`hk_strcmp`/`hk_strncmp`）；配合 `inject_chrono26.c` 抑制 `GCWidgets`/`StocksWidget`/`WeatherWidget`、`pandora-sink` 接管 34 服务与 `line_ui.m` `cellular-button` 接线。**`5eaf88e` 已实机验证**：蜂窝按钮绿色可点不回弹、返回桌面无拖影、`locationd` 命中 `guarded NULL strlen (#1..#2)` 消除 `SIGSEGV`、`GCWidgets`/`StocksWidget` 退出归零。|
|0171|通话上行静音 `kern.hakios.voice_mute`（静音时保持采集排空、上行 PCM 清零，起停自动复位）并放开 `#hklocd,*` 诊断至 `/dev/console`；配合 `inject_calls.m` 接入 `CXSetMutedCallAction`、`line_ui.m` 单卡控制中心与构造函数日志、`inject_cellular.m` 运营商名缓存及 `mkxpc.c` 准入 `com.apple.gpsd.plist`/`com.apple.locationd.plist`。**`16dde6e` 已实机验证并同步 `main`**：静音对方无声、取消静音恢复双向通话，单卡控制中心正常。**遗留 3 项**：① `16dde6e` 返回桌面拖影回退；② 设置顶层「蜂窝网络」仍 `Off / 关闭`（`SwiftUI.ListCollectionViewCell` `acc="" els=[]` + 未应答 `getInternetDataStatus*`/`getDataStatusBasic*`）；③ `locationd` 转为 `signal 6`（`SIGABRT`）致 `gpsd` 未拉起，残余 `STExtractionService` `ns=28 code=0x105`。|
|0172–0173|`port/iphone17promax` 可选双缓冲宽屏 `dpu_wide=1` 与常驻窗口对齐/重复 `memsize` 守卫（均默认关闭，未影响默认基线）。|
|0174–0176|SM8750 `INTF1` TE 扫描遥测（`panel scan: 16585 us, read out in 7066 us`，`intf1 tear: vsync=00180031`）、`dpu_hz` 开关及 4 组 120 Hz DCS 探测（HS/LP、Page 0、MAFR `6b 00`、`2f 00`/`2f 32`、`8c`）。均 `0x3ff` 无错，物理 TE 仍锁 `~60.3 Hz`，日常保持 `fb_hz=60 dpu_hz=0`。|
|0177|`init/init.c` `etc/var.skel` 缓冲区 `32 KiB -> 256 KiB`（同步放宽 `pack-darwin26-boot.sh` 校验上限），并向 `boot/uefi-loader` 移植 `memsize` 窗口支持。**`bb8269c` 已真机验证**：`set aside 13280 MB of RAM`（`claim status 0`）、499 文件缓存一次物化（`var.skel 120,119 B`，`42 checks, 0 failed`），`backboardd` `2213 ms` / `SpringBoard` `3502 ms`，`rows 0 0` `3 -> 1` 次，0 故障。|
|0178–0183|`fefed35`（4 轮复测验收控制中心无拖影与 `cache_dump.c` 递归导出 5,139 文件 / `56.46 MB`）及 `O2` 刷新率/流式缓存/GNSS/用户拷贝试验开关（详见 `FULL_RETEST.md` 与 `O2_GNSS_TRIALS.md`）。|
|0184–0186|SM8750 Iris VPU35 硬编解码（`/dev/hakios-iris`）、`MiniM2Scaler`（`AppleM2ScalerCSCDriver` 1:1 YUV `bcopy` 与异步回调 UAF 修复）及 Wi-Fi TX 上行解限 / 5 GHz VHT80 速率上报。**`485fb62` + `c4eb961` 已 100% 实机验收 M1**：控制中心屏幕录制保存相册并正常回放、AirPlay `1206×2622` 屏幕镜像最高 `21.08 Mbps` / `52.9–60.9 fps` 清晰流畅（详见 `M1_DIAG_RCA_2026-12-28.md`）。|
|0187–0200|WCN7861 蓝牙 6.0 用户态（`H4:POSIX` / `BT_Q_ACI_VSC` / `Keychains` / 开关与 SSP 配对 / `BTAudioHALPlugin` + `bluetoothaudiod` + `BTServer.avrcp` A2DP 耳机音频）、`awdl0` / `IO80211P2PInterface` / `ath12k` AWDL 引擎（64 槽 RX 环、5 s 静默宽限、RXDMA 错误环收割防掉线、`0x05ec` SNAP 解封、TCP MSS=864 钳制、RFC 8200 IPv6 分片绕过 `1024 B` 离信道发送硬上限）。**`c4de3f2` / `886462a` / `64ed7b2` 已实机验收**：Wi-Fi 长时不掉线且重连正常、地图与浏览器定位正常、蓝牙开关/SSP/A2DP 耳机音频正常、5 GHz 与 2.4 GHz 本机 → iPhone 隔空投送发送均顺利完成；蓝牙耳机音量调整、蓝牙下语音备忘录回退本机麦及自动重连随后已于 `47fb23e` / `d195f9f`（`kernel-0228` / `0233`）解决，当前仅余另一台 iPhone → 本机接收端弹窗、iPhone 经典配对超时与 HFP/SCO 麦（详见 `M2_AIRDROP_BT_AWDL_2026-12-29.md`）。|
|0201–0221 + `annibale/0005..0007`|由 `port/iphone17promax`（`4ce8e70` + `aa42044`）顺延整合：GNSS QMI 探测（`0201..0202`）、O2 面板原生 120 Hz 手动 `CTL_START` 与锁存 Present/FrameInfo（`0203..0214`）、S3910P 500 Hz 双速触控与 `fb_dirty`/`adreno8_hurry`/`fb_lead_us=0`（`0215..0218`）、`fb_direct=1` SM8750 `apps-smmu CB 6` 零拷贝直扫（`0219`）、S3910P `240 Hz` 硬件报点 + `1 ms/1000 Hz` 活跃轮询（`0220`）、O2 硬件 LTPO `120↔60 Hz` 空闲降频 `fb_still=1`（`0221`），以及 Memoryless 第二颜色附件 + A830 32-wave IFPC（`annibale/0005..0007`）。**`4ce8e70` + `aa42044` 已实机验收通过**（全部显式开关 opt-in，详见 `O2_120HZ_TRIALS.md`）。|
|0222–0225|SM8750 MCA 5 V DCP 基础充电控制与写入失败保护（`0222`）、`type=50` 瞬时降档与 30 s 恢复防抖（`0223`，`36c8ad5` 481 s 实机验证 `49/49 ok`）、23G90 `locationd` 包信息空指针守卫（`0224`，`36c8ad5` 实机 2 次拦截使 `locationd` 崩溃归零，另在 `mkxpc.c` 提供可选 `gpsd_compat=1`）、`SOC=100%` 满电状态映射一致化（`0225`）。|
|0226–0227|`ST21NFC@0x08` / ST54L 停机清理、双脉冲复位、只读 `nfc_probe=1` 与 `hakios_say()` 遥测；配合 `tools/hakios_nfcd.m` + `com.hakios.corenfc.plist`（默认 `nfc_sm8750=0` 空闲待机）在 `1178a54` / `e7423af` / `96893e8` / `90bc5b1` 实机打通 NFC Phase 1–4C 全链路（含原生 iOS 26 底部「准备扫描」弹窗、蓝色对勾动画与自动收起）。|
|0228–0232|Batch 1 日常修复与运动传感器链路：通话默认听筒路由、BT UART 自动恢复 + `BT_Q_NO_SCO`、蓝牙下语音备忘录回退本机麦（`0228`，`47fb23e` 实机通过）；`locationd` 与应用进程 SPU 融合清零（`0xfdff -> 0xfc87`）、陀螺仪 `rad/s -> deg/s` + `CLGyro 0x300`、显式 `@apps` 注入 `Compass`/`Measure`、`ssc.c` `mag_cal` 单调偏置锁定与苹果 `CLCompassCalibratorAKM`（`0229..0232`，`f02aac2` / `0325988` 实机验收陀螺仪、水平仪与指南针实时旋转，指南针残余偏角备注）。|
|0233 + Batch 2 用户态|`BT_Q_PAGESCAN (0x400)` 翻译 ACI/BCM Page Scan VSC（`0xfd08/0xfe49/0xff7d/0xfe58` → `0x0c1a`）、保活 Page Scan 并在 Classic ACL 断开后恢复 + 蓝牙持久化目录（`0233`）；配合 `tools/inject_calls.m`（`liveactivitiesd` + `SpringBoard` ActivityKit 放行）、`tools/inject_chrono26.c`（取消默认屏蔽 `WeatherWidget`，新增 `weather_quiet=1`）与 `tools/inject_sms.m`（`IMCTSMSUtilities` 默认短信应用守卫 + `CTMessage._replyEnabled = !m.alphanumeric` + `IMDCTMessageDictionarySendEnabledKey` + MCC 动态国家码）。**`d195f9f` + `d73cfeb` 已实机验收全部 4 项**：闹钟弹窗、桌面天气小组件打开、蓝牙开关/耳机开关自动重连、短信底部回复框与回复送达回执（`shouldShowEntryView=1 / joinState=3`、`REPORT: DELIVERED`）。|
|0234–0237|M4 持久化与离线双系统：`0234` 实现 SM8750 分区锁定 `ufs_write=1`（仅放行 LUN 0 `darwin_var` LBA 的 `WRITE(10)`/`SYNCHRONIZE CACHE(10)`）+ 持久化 `/private/var` APFS（`var_apfs=1`）+ 5,526 缓存一次性落盘与退出同步（`f4e462b` 两轮重启 `xid 1 → 15,583 → 22,146`，全盘 `apfsck -cw` RC=0 零损坏）；`0235..0237` 实现 `XNULoader` 5 秒 GOP 帧缓冲音量键双系统启动菜单（`dualboot_menu=1`）、ABL FDT `/chosen/hakios,panel` 提取、硬件锁定高通 LUN 4 主/备 GPT（`bak_lba - 6 = 504825`）+ `bBootLunEn`（`1↔2`）切槽（C 代码对照真机 `IBootControl` 100% 逐字节一致）、1 核极速切槽 + `reboot_now()` `(0,0,4,"now")` 及持久化 `annibale-pipeharvest` 清理，配合 `scripts/haotian-switch-slot.sh`。**`109f9a2` 已实机跑通完全脱离电脑的 Android `_a` ↔ `boot_b` iOS 26.6.2 往返闭环（菜单 `[2]` ~2～3 秒直回 Android `_a`，`boot_a` 零改动）**；遗留 `PosterBoard` 持久化 `no data store after 30 s`（~67 s 黑屏）与独立 `boot_b` 轻微滑动闪烁待后续专项优化。|
|上游|五个 checkout 保持 upstream.lock。定时 sync-upstream.sh --check 会另行报告浮动 ref。核查时 kernel common 到 af2c28996a，含 BoardGPU 和板工具变化，参考 k90-port 到 9c4ad31dae。均未擅自换钉。Annibale 构建另锁内核 c8102945、用户态 3b33f375、Mesa 26.2.5。|

## 未解决子系统清单

|子系统|现状|主要阻塞 / 下一步|
|---|---|---|
|M4 持久化启动与独立 `boot_b` 显示优化|**阶段 1 & 2 均已实机跑通（`f4e462b` + `109f9a2`）**：`/private/var` APFS 零损坏持久化、GOP 5 秒菜单、~2～3 秒极速硬件切槽回 Android `_a` 均已验证|持久化 `/private/var` 下 `PosterBoard` 触发 `no data store after 30 s`（~67 s 黑屏）；独立 `boot_b` 滑动仍有轻微局部闪烁/撕裂与图标重载；单列后续专项优化|
|M2-B 隔空投送接收端（iPhone → 本机）|**5 GHz 与 2.4 GHz 本机 → iPhone 发送已通过（`64ed7b2`）**；早期 `07908b9` 曾通过 2.4 GHz 接收|`64ed7b2` 下 5 GHz 对端未找到本机，2.4 GHz 对端 4 次完成 TCP `49970` 握手但 `SharingViewService` 未拉起弹窗；下一步用 `OS_ACTIVITY_DT_MODE=1` 抓 `sharingd`/`rapportd` 日志收口|
|蓝牙 iPhone 经典配对与 HFP 麦|**蓝牙 6.0 开关、小米电视 SSP 配对、A2DP 耳机播放、音量调整、语音备忘录回退本机麦及开关蓝牙/耳机开关自动重连均已通过（`c4de3f2` / `47fb23e` / `d195f9f`）**|与另一台 iPhone 经典蓝牙直连配对仍超时无弹窗；HFP/SCO 麦克风与通话音频未实现（由 `BT_Q_NO_SCO` 保护防卡死）|
|设置顶层「蜂窝网络」`Off`|子页与控制中心按钮正常，首页仍 `Off / 关闭`|`fefed35` 采样证实 ObjC 代理 0 命中；需核查私有 C `_CTServerConnectionGetCellularDataSettings`|
|后台 `gpsd` 偶发 `SIGABRT`|**Apple 地图与 Safari 浏览器定位已正常显示且 `locationd` 0 崩溃（`36c8ad5`，`kernel-0224`）**|23G90 `gpsd` 依赖缺失的 Apple SPI 接口仍会中止（可选 `gpsd_compat=1` 跳过）；完整卫星定位待独立适配|
|NFC|`1178a54` + `e7423af` + `96893e8` + `90bc5b1`（`kernel-0141` + `kernel-0226..0227` + `hakios_nfcd`）`ST21NFC@0x08` / ST54L 默认待机（`nfc_sm8750=0`，按需双服务 `com.hakios.corenfc.plist` + `32 MB / prio 90` Jetsam 保护）；已实机通过 Phase 1–3 硬件/RF 读卡、**Phase 4A 原生 Apple `CoreNFC.framework`**（`base=1 ndef=1 iso15693=1 tag=1 vas=0 payment=0`，`<NFCMiFareTag>` `PASS`）、**Phase 4B 只读版 `com.apple.nfcd.hwmanager` / `NearField.framework`**（`hwSupport=2 radio=1 payBlocked=1 hceBlocked=1`，`startReaderSession:` 实机交付 `NFTag` `PASS`）与 **Phase 4C 原生 iOS 26 底部 NFC 扫描弹窗**（`SFNFCTagReaderUIController → SharingViewService`，机主实测确认底部「准备扫描」弹窗、刷卡蓝色对勾动画与自动收起，自动回退 `VEN=0 / 0.00 Hz`）|NDEF T2T/T4T 实卡写入待验；无 Apple SE/`passd` 硬件（Apple Pay/EMV/VAS/HCE 永久阻断）|
|电池充电|`kernel-0104` 读取 BQ 电量计，`kernel-0222..0223` 支持 MCA 5 V DCP 充电与 `type=50` 防抖（`36c8ad5` 481 s 实机通过 `49/49 ok`），`kernel-0225` 统一满电状态映射（宿主回归已过）|低电量净充入复测、满电图标实机确认、插拔与温控老化待验，PD/QC 快充未实现。见 [BATTERY_CHARGING_BRINGUP.md](BATTERY_CHARGING_BRINGUP.md)|
|相机（M3）|未启动|`camerad`/`cameraispd` 被屏蔽；无 SM8750 CCI/CSIPHY/IFE/传感器驱动，未接 `components/camera/`|
|指纹 / 生物识别|未启动|`biometrickitd`/`pearld`/`sepd`/`seputil` 被屏蔽；无 Apple SEP 与屏下超声波指纹适配|
|App Store / Apple ID|未打包|上游 `components/apple-id/` 与 ~45 MB `sapd` 超出 RAM 盘预算需落盘 `/usr/local/sapd`；`mobileactivationd` 未激活（禁将 `libhakios-mescal.dylib` 注入 `locationd`）|
|残余退出与实验项|`GCWidgets`/`StocksWidget` 已归零|`STExtractionService` `ns=28 code=0x105` 偶发退出；`bb=1`、`gpu_reclaim=1`、`gpu_ib256=1`、`17 Pro Max` IDNT 仍为 `PENDING_DEVICE_TEST`|

## 独立开关与回退

|参数|默认及实验|
|---|---|
|mic_pad_db|本轮新增，0 关闭，1–18 为附加数字衰减 dB，Mic 用 6|
|voice_audio / bb / voice_echo|`voice_audio` 默认 `1`（显式传 `voice_audio=0` 或 `bb=1` 时关闭）；`voice_echo` 默认 `1`（`voice_echo=0` 可对照）；可读写 `kern.hakios.voice_volume`（`0..100`，`50=0 dB`，默认 `75≈+6.1 dB`，`100=+12 dB`）、`kern.hakios.voice_tx_gain_db`（`0..24`，默认 `12 dB`，免提 `+3 dB`）与 `kern.hakios.voice_mute`（`0/1`，通话起停自动复位为 `0`，由 `CXSetMutedCallAction` 驱动）；只读 `kern.hakios.cellular_sms_slot_applied` 确认 WMS 线路；打包拒绝重复或冲突|
|gpu_reclaim / gpu_ib256|均 0，各自 1 开启。默认 128 IB，kept 256 MiB|
|scmi_scene / th_ladder / adreno8_early / net_idle / wifi_quiet / metal_quiet|均默认关闭，逐项置 1。保留 scmi_gov，禁止叠加 xuanyuan-schedd|
|nfc_sm8750 / nfc_probe / --mem-window|`nfc_sm8750=0`（默认待机 `0.00 Hz / 0 mW`）、`nfc_probe=0`（置 `1` 只读探测，置 `nfc_sm8750=1` 启用 ST54L@0x08 + `hakios_nfcd` Phase 1–4C）；`--mem-window` 默认 `off` (`7.75 GiB`)，`bb8269c` 已真机验证 `--mem-window 16gb` (`0x3C0000000`) 在 16 GB 机型常驻 ADB 模式下成功申请 `13,280 MB`（`12.97 GiB`）连续物理窗口（须先 `push` 载荷再 `images`/`start`）|
|fb_match / fb_hz / dpu_hz / fb_still / fb_direct / touch_rate / touch_fast / cache_seed|均默认关闭（保持 60 Hz 拷贝安全基线）；`aa42044` 两轮独立复验通过推荐 120 Hz + O2 硬件 LTPO + `fb_direct=1` 零拷贝 + S3910P 240 Hz/1000 Hz + 5,526 预热缓存组合，完整参数见 [`docs/O2_120HZ_TRIALS.md`](O2_120HZ_TRIALS.md)|
|mca_charge / gpsd_compat / weather_quiet|`mca_charge` 默认 `1`（5 V DCP 基础充电 + `kernel-0223` `type=50` 降档防抖，`=0` 禁写、`=2` 仅快照）；`gpsd_compat` 默认 `0`（保持启动 `gpsd`，置 `1` 时跳过 23G90 不兼容 `gpsd` 并保留 `locationd`）；`weather_quiet` 默认 `0`（桌面天气小组件可正常响应，置 `1` 时静默屏蔽）|
|ufs_write / var_apfs / dualboot_menu / dualboot_switch_slot|M4 显式 opt-in，全部默认关闭（默认纯 RAM 零刷写）；`ufs_write=1 var_apfs=1` 开启分区锁定 `darwin_var` 持久化 `/private/var` APFS（`kernel-0234`）；`dualboot_menu=1` 在独立 `boot_b` 开启 GOP 5 秒音量键双系统启动菜单（`kernel-0235..0237`），菜单 `[2]` 通过 `dualboot_switch_slot=other` 经 1 核极速路径切回 Android `_a`；Android 侧切槽脚本见 [`scripts/haotian-switch-slot.sh`](../scripts/haotian-switch-slot.sh)|
|diag|默认关闭。功耗组用 1800 秒，每 5 秒，覆盖 780 秒四阶段|

## 仅供机主在独立本地克隆中执行

须具备 gh、Python 3、Bash、adb、fastboot、sha256sum。使用历史 P8C 私有材料，work/private 下放 fw/ 和 SHA256SUMS（在 fw 内）、identity.bin、usb.bin、loader.efi、boot-p8c-adb-resident.img。只接受 assemble.py 固定摘要，缺失或不符立即停止。历史 loader 不验证新 loader 扩窗。不要上传任何私有输入、输出或日志。

```bash
set -euo pipefail
git switch port/haotian-offline
git pull --ff-only
sha=$(git rev-parse HEAD)
branch=$(git branch --show-current)
pick_run() {
  gh run list -b "$branch" --commit "$sha" -w "$1" -s success -L 1 --json databaseId --jq '.[0].databaseId // empty'
}
for wf in check.yml cellular-dylib.yml kernel-macos.yml annibale-metal-macos.yml; do
  id=$(pick_run "$wf")
  test -n "$id" || { echo "STOP $wf $sha"; exit 1; }
  echo "$wf $id"
done
sha256sum -c docs/PATCHES.sha256
bash scripts/sync-upstream.sh
bash scripts/apply-patches.sh --check
bash scripts/apply-patches.sh
bash scripts/verify-build-gates.sh --static
umask 077
input=$PWD/work/private
out=$PWD/work/accept-$sha
mkdir "$out"
printf '%s\n' "$sha" > "$out/revision.txt"
cp "$input/boot-p8c-adb-resident.img" "$out/boot-p8-adb.img"
test ! -e "$input/kernel" && test ! -e "$input/metal" || exit 1
gh run download "$(pick_run kernel-macos.yml)" -n "haotian-kernel-$sha" -D "$input/kernel"
gh run download "$(pick_run annibale-metal-macos.yml)" -n "haotian-annibale-metal-arm64e-$sha" -D "$input/metal"
python3 scripts/device-test/assemble.py "$out" "$input"
(cd "$out" && sha256sum -c *.xnup.sha256)
```

确认仅连接目标手机，已在 fastboot 且系统卷为匹配的 ufs_darwin2。以下函数只在机主开始上机时使用。每次先回到 fastboot，单次只投一个载荷。异常时停止负载，重启回原系统或执行基线。

```bash
boot_ram() (
  set -eu
  cd "$out"
  test "$(cat READY)" = "$sha"
  sha256sum -c "$1.xnup.sha256"
  echo '0dc314300135be085d6840743332164c658d12b5cf33f9dca4eae3066976d52b  boot-p8-adb.img' | sha256sum -c -
  fastboot boot boot-p8-adb.img
  adb -s UEFI000001 wait-for-device
  adb -s UEFI000001 push "$1.xnup" /ram/
  adb -s UEFI000001 shell start
)
boot_ram Desktop
# 每次回 fastboot 后单独运行以下一条。Full 是整合默认回退。
# boot_ram WiFi
# boot_ram Register
# boot_ram Data
# boot_ram Full
# boot_ram Mic
# boot_ram Voice
# boot_ram RouteB
# boot_ram GPU
# boot_ram Power
# boot_ram Scenes
# boot_ram Ladder
```

- Desktop 验证桌面 Metal 2、滚动、亮度、触控、按键、截图、旋转、气压、马达、双扬声器、蓝牙和 NFC 待机。禁止 panic、SMMU fault、NO_RANGE 或触控退化。
- WiFi、Register、Data、Full 逐级检查 2.4/5 GHz、断链图标、注册与实际流量。两卡均开、逐一关闭、换数据卡、飞行模式，记录展开面板行数、标签、槽位、数据按钮请求与实际会话。分别测试来电。连续观察电量超过历史跳变窗口，核对 SOC、deferred、accepted、published 与低电量提示。
- Mic 与 Full 同场景录音，比对底噪、削顶、短读与呼啸。Voice 仅用可控普通号码，双向听感且 before stop 前 rx_done 和 tx_done 持续增长才通过。挂断回收不计，检查外放与录音恢复。RouteB 单独核对 QMUX、CommCenter、ABM、CarrierBundles、真实 IMS 注册与网络，不与 Voice 叠用。
- 定位启动地图后执行 `python3 scripts/collect-location.py > "$out/location-summary.txt"`，核对进程存活、GNSS 真定位及同进程映像资料。脚本只提取现有日志字段，缺失时还需要机主本地崩溃报告。不要保存坐标。
- Power、Scenes、Ladder 各自启动后运行下列采集，每次更换变量。冷态 120 秒、升温 180 秒、稳态 300 秒、冷却 180 秒。亮度和负载固定，观察逐级限频、滞回、恢复、空闲、timer trap 以及失联。缺温度、时间停滞、故障或明显过热立即中止。采集文件仅本地保留。

```bash
phase=Power
python3 scripts/collect-power.py --serial UEFI000001 "$out/$phase"
```
