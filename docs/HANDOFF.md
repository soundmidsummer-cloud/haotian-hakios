# HakiOS · 小米 15 Pro (`haotian`) 工程交接文档

**最新主线（`main`）真机交接（2027-01-02 · 整合 `64ed7b2` + `aa42044` + `36c8ad5` + `90bc5b1` + `47fb23e` + `f02aac2`/`0325988` + `d195f9f`/`d73cfeb` + M4 `f4e462b`/`109f9a2` · `236 kernel + 8 OpenCore = 244` 补丁 · `annibale/0001..0007` · `docs/PATCHES.sha256` 261 项）**　请优先阅读 [O2 120 Hz / LTPO / 零拷贝验收](O2_120HZ_TRIALS.md)、[M1 录屏与投屏验收](M1_DIAG_RCA_2026-12-28.md)、[M2 蓝牙与 AirDrop 排障](M2_AIRDROP_BT_AWDL_2026-12-29.md) 与 [生态对齐路线图](K90_ECOSYSTEM_ROADMAP.md)。
- **✅ 已实机验收通过并同步至 `main`（默认纯 RAM 零刷写，`13,280 MB` RAM 窗口；M4 持久化与双系统按需显式开启）**：
  - **M4 双系统与 `/private/var` 数据持久化（`f4e462b` + `06d209d`/`91ff0ce`/`109f9a2`，`kernel-0234..0237`，显式 opt-in）**：① **阶段 1（`ufs_write=1 var_apfs=1`）** 复用 `darwin_var`（`sda36`，4.90 GiB，零改写 LUN 0 GPT，硬件写门禁锁定仅允许该分区），两轮重启实测 `xid 1 → 15,583 → 22,146`，Wi‑Fi 自动重连、中文系统语言、蓝牙配对与 6,496 条着色器缓存跨重启保留，`apfsck -cw` 0 损坏（`14,641` 文件、`1.75 GB` 已用）；② **阶段 2（`dualboot_menu=1`）** 仅刷写 `boot_b`（`sde49` 96 MiB，Android `boot_a` `4bb4fdaa38badca5...` 零触碰）+ GOP 5 秒可视化音量键启动菜单 + ABL FDT `/chosen/hakios,panel` 提取 + 硬件锁定高通 LUN 4 主/备 GPT（`bak_lba - 6 = 504825`）与 `bBootLunEn`（`1↔2`）切槽（C 代码对照真机 `IBootControl` 100% 逐字节匹配）+ `scripts/haotian-switch-slot.sh` + 1 核极速切槽与 `reboot_now()`，实机跑通完全离线 **Android `_a` → 5 秒 GOP 菜单 → 独立 8 核 iOS 26.6.2 → 菜单 `[2]` ~2～3 秒极速硬件切槽直回 Android `_a`**。
  0. **O2 原生 120 Hz + 硬件 LTPO `120↔60 Hz` + `fb_direct=1` 零拷贝直扫 + Memoryless + S3910P 240 Hz/1000 Hz 触控 + 5,526 预热缓存（`4ce8e70` + `aa42044` 两轮独立复验 → `kernel-0201..0221` + `annibale/0005..0007`，显式开关 opt-in）**：`o2_track_windows=299/299 ok=1`、`latch taken=3585 dropped=0 estimated=0`（次轮 `5,518` 帧 `TE=5516/5518`、`dropped=0`）、`verified 60Hz idle TE dt_us=16564–16600`（两轮合计 15 降 15 醒含 7 次触控瞬时唤醒、0 失败、肉眼零闪烁）、零拷贝 `3,684～5,176+` 帧 `99.97%–99.98%` 命中/`0` fault、1-beat 最高 `99.8%`、S3910P 240 Hz 报点 `p50=5.23–5.36 ms`（HID `0.127–0.143 ms`）、5,526 缓存 `ir3` 命中 `99.6%–100%`（`backboardd` GPU fence `p95 -54.9%` `31.74→14.31 ms`）、TSENS 峰值 `61.9–64.2°C`。
  1. **M1 媒体 100% 闭环**：控制中心**屏幕录制**（`485fb62`，SM8750 Iris VPU35 `882×1920` 硬编存相册并硬解回放，0 崩溃）与 **AirPlay 屏幕镜像**（`c4eb961`，`1206×2622` 最高 `21.08 Mbps` / `52.9–60.9 fps` / `en0` `40,845` 帧 0 丢包，清晰流畅）。
  2. **Wi-Fi 长时稳定与切换修复（`c4de3f2`）**：修复 AWDL 静默后 `rxdma_err_dst_ring[0]` 耗尽 RXDMA 512 缓冲导致的运行久掉线 / 「无法加入」，20+ 分钟 `link_lost=0`、`refill free 283..296`，机主实测确认不再掉线且重连正常。
  3. **Apple 地图与 Safari 浏览器定位（`c4de3f2` + `36c8ad5`）**：实机验证地图与浏览器位置均正常显示，`kernel-0224` 消除 `23G90` `locationd` 崩溃（`2 → 0`）；后台 `gpsd` 偶发 `SIGABRT` 待后续完整卫星适配（可选 `gpsd_compat=1`）。
  4. **蓝牙 6.0、SSP 配对、A2DP 耳机音频与自动重连（`8a89136` / `25639ec` / `c4de3f2` / `47fb23e` / `d195f9f`，`kernel-0228` + `kernel-0233`）**：设置页开关 ON/OFF/重开闭环、小米电视 6 位 SSP 配对码、**蓝牙耳机播放/音量调整/开关蓝牙自动回连/耳机开关自动回连**、**连接蓝牙耳机时语音备忘录自动回退本机麦录制并保持耳机不断连**，双扬声器不回退。
  5. **日常交互专项 Batch 1 & Batch 2（`47fb23e` + `f02aac2`/`0325988` + `d195f9f`/`d73cfeb`）**：**通话默认听筒出声与免提切换**（`kernel-0228`）、**陀螺仪与水平仪正常、指南针实时旋转**（`kernel-0229..0232`，残余偏角备注）、**闹钟原生弹窗**（`liveactivitiesd` + `SpringBoard` ActivityKit 放行）、**桌面天气小组件点击打开正常**（`chronod` 取消默认屏蔽 `WeatherWidget`）、**短信底部回复输入框与收发回执**（`IMCTSMSUtilities` 默认短信应用守卫 + `CTMessage._replyEnabled = !m.alphanumeric` / `IMDCTMessageDictionarySendEnabledKey`，`d73cfeb` 实测 `alpha=0, reply=1/1`、`shouldShowEntryView=1 / joinState=3` 并获两条 `REPORT: DELIVERED`）。
  6. **NFC Phase 1–4C 全链路（`1178a54` / `e7423af` / `96893e8` / `90bc5b1`）**：默认 `nfc_sm8750=0` 待机 + 按需 `hakios_nfcd`，实机通过 ST54L@0x08 硬件、未修改 `CoreNFC`、只读 `NearField` 与原生 iOS 26 底部「准备扫描」弹窗及蓝色对勾动画自动收起。
  7. **照片分享与隔空投送（AirDrop）双频发送（`e6acb3c` / `886462a` / `64ed7b2`）**：照片分享秒开；5 秒 AWDL 静默宽限（`dwell wait p50` `13 ms`、`peers > 0 = 100%`）+ **RFC 8200 IPv6 分片**（`≤ 968 B` 802.11 绕过 WCN7861 `1024 B` 离信道硬上限，实测完成 `1,088+` 次 `1495 B` QUIC 传输）；**5 GHz 本机 → iPhone（发现极快、对端弹窗/验证码正常、完整传完且连发第 2 次正常）与 2.4 GHz 本机 → iPhone 发送均顺利完成**。
- **🟡 部分通过 / 遗留待收口项**：
  1. **AirDrop 接收端（另一台 iPhone → 本机）**：`64ed7b2` 下 5 GHz 对端未找到本机，2.4 GHz 对端 4 次完成 TCP `49970` 握手但本机未拉起 `SharingViewService` 弹窗（早期 `07908b9` 曾实测通过 2.4 GHz 接收）；已备妥本机诊断包 `m2-64ed7b2-sdiag.xnup` 供下轮抓取 `sharingd`/`rapportd` `OS_ACTIVITY_DT_MODE=1` 日志（注：连 iPhone 个人热点时苹果机制限制热点宿主停发 AWDL）。
  2. **蓝牙遗留项**：与另一台 iPhone 经典蓝牙直连配对超时无弹窗；蓝牙耳机 HFP/SCO 麦克风与通话音频未实现（由 `BT_Q_NO_SCO` 保护防卡死）。
  3. **既有未闭环项**：M4 持久化 `PosterBoard` 建库超时黑屏（~67 s）与独立 `boot_b` 轻微滑动闪烁/图标重载；设置首页「Cellular / 蜂窝网络」仍 `Off / 关闭`（`_CTServerConnectionGetCellularDataSettings`）；23G90 完整卫星 GNSS（后台 `gpsd` 缺 Apple SPI）；指南针残余航向偏差；低电量充电复测与 PD/QC 快充；相机（M3）、指纹、App Store。

**历史阶段交接**　[Full 双网桌面回归](FULL_RETEST.md)（`fefed35` / `kernel-0178..0179` 4 轮复测、控制中心残影修复与 5,139 文件缓存导出）；[O2 切档、RAM 缓存与 GPS](O2_GNSS_TRIALS.md)（`kernel-0180..0183`）。

**更新日期**：2027-01-02（`main@109f9a2` 整合 `64ed7b2` + `aa42044` + `36c8ad5` + `90bc5b1` + `47fb23e` + `f02aac2`/`0325988` + `d195f9f`/`d73cfeb` + M4 `f4e462b`/`109f9a2` 实机验收基线，`236 kernel + 8 OpenCore = 244` 补丁 + `annibale/0001..0007`）
**目标机型**：Xiaomi 15 Pro（`haotian` / `2410DPN6CC`）· Snapdragon 8 Elite (`SM8750`) · Adreno 830  
**系统组合**：Darwin 26 / iOS 26.6.2 (`23G90`) · XNU 12377 (`arm64e`)  
**唯一主线**：`https://github.com/soundmidsummer-cloud/haotian-hakios`（主线 `main` 与 `feat/k90-dualboot-media-camera` 同步）

---

### `port/iphone17promax` 最新真机验收基线：`fefed35`（`kernel-0178..0179`，178 kernel + 8 OpenCore = 186 补丁，`docs/PATCHES.sha256` 200 项）

- **CI 构建**：`check` `52128205661`、`kernel` `52128205704`、`annibale-metal` `52128205674`、`cellular-dylib` `52128205641`（全部 `success`）。
- **已真机验证通过（纯 RAM 零 flash，`set aside 13280 MB` / `memory 13279 MB`，4 轮均 `42 checks, 0 failed`、0 fault / 0 panic、`wds_start_seen=true`）**：
  1. **控制中心运营商叠层（`tools/line_ui.m`）**：4 轮实测均无丢失、重复或残影；`dpu_slow_waits=0`；仅 Option A `experiment` 出现 1 次 `stale_shown=4` 突发（主观未感知，其余 3 轮均为 `0`）。
  2. **`tools/cache_dump.c` 递归修复**：`--cache-export 300`（`out_mb=64`、`bl_auto=1`）成功导出 **`5,139` 文件 / `56,457,228 B`**（`pipeharvest=9`、`aircache=2,126`、`ir3cache=807`、`nircache=2,197`），校验解包无误。
  3. **自动亮度前置条件与回归**：补齐 `work/sensors-dump`（494 文件）后自动注入 `bl_auto=1`；B 轮（`als_samples=53`）与 C 轮（`als_samples=24`）自动亮度恢复正常，双网/通话/短信/录音/外放/震动/截图零回退。
  4. **热缓存子集对比（C 轮 `repack-fit256k`：`pipeharvest=9` + `ir3cache=680`，无 `air`/`nir`）**：`ir3` 命中大幅提升（`backboardd` `39/153 → 235/85`、`SpringBoard` `99/93 → 231/25`），运行时管线构建锐减（`backboardd` `181/0 → 36/290`、`SpringBoard` `116/63 → 3/270`）；但因缺 `aircache`/`nircache` 且开机同步回放 `275` 个 `.harvest` 耗时 `2,743 ms`，壁纸/设置图标加载变慢、TSENS 峰值升至 `86.9 °C`（对比 B 轮冷缓存 `79.2 °C`），主观流畅度与温度无明显改善。
- **详细对比表与日志摘要**：见 [FULL_RETEST.md](FULL_RETEST.md#fefed35-实机复测汇总脱敏2026-12-28)。

### 历史基线：`bb8269c`（`kernel-0174..0177`，176 kernel + 8 OpenCore = 184 补丁，`docs/PATCHES.sha256` 198 项）

- **CI 构建**：`check` `52119586070`（产物 `haotian-uefi-loader-bb8269c...` id `17980441014`，`310,038 B`）、`kernel` `52119585927`、`annibale-metal` `52119586033`、`cellular-dylib` `52119585933`（全部 `success`；上游 `oosexgang/xnu-opencore` 已在 `7f6b518` 镜像至本仓 `mirror/xnu-opencore`）。
- **本地纯 RAM 产物与日志**（不入 git）：
  - `boot-bb8269c-adb-resident.img`（`100,663,296 B`，`sha256=d9d49e25c5d0ec9dcf1fffea277d11baf38bd001309b0ac1506cf622fdd774dc`，含 `memsize` 支持）
  - `Full-bb8269c-16gb-499cache.xnup`（`38,200,472 B`，`sha256=fdd512bdc684fbd43298f33be71bb539a43d1d00cd08472a013751bb49b60afc`；该轮漏传 `--cellular data`，仅含 `wifi_sm8750=4`）
  - 已备妥含双网完整负载：`Full-bb8269c-16gb-499cache-cell.xnup`（`38,200,488 B`，`sha256=119ca56bc5c96af4437216d671912afb0b3767f85e82648e5bd833553b03a66e`，含 `wifi_sm8750=4` + `modem_sm8750=1`）
  - 日志：`uefi_memory.txt`（`1,073 B`）、`uefi_prestart.txt`（`3,770 B`）、`Full_bb8269c_t95.txt`（`281,316 B`，`sha256=162513445452f242...`）、`Full_bb8269c_post_user.txt`（`982,195 B`，9,712 行，`sha256=56b2df90aea28b8a...`）
- **已真机验证通过**：
  1. **16 GB SKU 内存窗口解锁（`--mem-window 16gb` → `0x3C0000000`）**：UEFI 空闲总量 `15,235 MB`，最大连续块 `8c0000000 - bfedd0000`（`13,293 MB`），常驻 ADB `loader.efi` 成功申请 `phys window 8c0000000 size 33e000000, claim status 0` / **`set aside 13280 MB of RAM`（`12.97 GiB`，较原 `7,936 MB` 提升 `+5.22 GiB`）**，0 VM/bootstrap panic。
  2. **`etc/var.skel` 256 KiB（`kernel-0177`）+ 499 文件交互缓存**：`var.skel` `120,119 B` / 664 行一次物化成功（`=== 42 checks, 0 failed ===`），`backboardd` 预热 `2503 -> 2213 ms`（`-11.6%`），`SpringBoard` 预热 `4029 -> 3502 ms`（`-13.1%`），`rows 0 0` 高温降频 `3 -> 1` 次（峰值 `101.1 °C`，稳态 `53.0–68.8 °C`），机主确认应用名加载变快、滑动手感有提升、温热，0 panic / 0 SError / 0 GPU fault。
  3. **DPU 扫描遥测与 `fb_hz=60` 稳定性**：`intf1 tear: vsync=00180031`，`panel scan: 16585 us, read out in 7066 us (2208 ns/line)`（`~60.3 Hz`），稳态 `58.4–64.6 fps`（`half < 17 ms`、`95% < 18–23 ms`）；`WCN7861` `en0` Wi-Fi 正常扫描热点。
- **本轮已知遗留**：
  - `Full-bb8269c-16gb-499cache.xnup` 漏传 `--cellular data`（无 `modem_sm8750=1`）；旧版对照可用已备好的同版本 cell 载荷。本轮重打包使用 `--full`。
  - `haotian-shader-cache` 仅含 1 个 `ir3cache`（`332 B`）和 2 个 `nircache`（`9,316 B`），`SpringBoard` 开机记录到 107 stores。TSENS 尖峰与之后 197–200 秒掉帧分属不同时段，因果待测。
  - 面板 `o2_42_02_0a` 真 120 Hz 物理 TE 仍锁 `60.3 Hz`（4 组 DCS 变体均发送 `0x3ff` 无错），日常维持 `fb_hz=60 dpu_hz=0`。
  - 开机壁纸仍先黑后显（`PosterBoard` `30s` `build data store`）。

---

### `main` 基线：`16dde6e`（`kernel-0170..0171`，170 kernel + 8 OpenCore = 178 补丁）

- **CI 构建**：
  - `5eaf88e`（`kernel-0170`）：`check` `52086222539` / `cellular-dylib` `52086222715` / `kernel` `52086222564`（全部 `success`）
  - `16dde6e`（`kernel-0171`）：`check` `52092295229` / `cellular-dylib` `52092295167` / `kernel` `52092295494`（全部 `success`；`docs/PATCHES.sha256` 192 项）
- **本地纯 RAM 载荷**：
  - `work/accept-5eaf88e/Full.xnup`（`32,238,624 B`，`sha256=30a9e9843292d6af...`）
  - `work/accept-16dde6e/Full.xnup`（`32,247,056 B`，`sha256=1c08b7ea88b97350...`；默认开启 `voice_audio=1`、`voice_echo=1`、`voice_tx_gain_db=12`、`voice_mute=0`；启用 `scmi_scene=1 th_ladder=1 adreno8_early=1 net_idle=1 wifi_quiet=1`）
- **本地实机日志**（不入 git）：
  - `work/accept-5eaf88e/logs/Full_t95.txt`（`315,114 B`，`3,799` 行，`sha256=ea541d1fa7988a087638fff5ba3647c2b1482ae3140afc637537694c`）与 `Full_post_user.txt`（`1,329,981 B`，`13,110` 行，`sha256=40f23ca81a4ca0fec11175ba626d8883e10ba38a07894cdccb3a8db24a814979`）
  - `work/accept-16dde6e/logs/Full_t95.txt`（`302,599 B`，`3,697` 行，`sha256=7b72700459a58b04fed0f2882443ac55b00b3cadc3a0d454a2d68698cd3bcce6`）与 `Full_post_user.txt`（`1,330,063 B`，`13,211` 行，`sha256=836eafb2619337bfc19f3ea6039fe546536b5713f795ee36a5127383ea6cc1b9`）

#### `5eaf88e` + `16dde6e` 已真机验证通过项
1. **通话中麦克风静音 / 取消静音（`kern.hakios.voice_mute` + `CXSetMutedCallAction`）**：`voice8750: tx_mute -> 1` / `0`（`rc=0`），静音时保持采集排空但将上行 PCM 清零，**机主实测确认：静音后对方听不到我方声音，取消静音后恢复清晰双向通话**（`rx_done=1029..2001 rx_bad=0 tx_done=852..1727`），通话起停自动复位，挂断后双扬声器与语音备忘录恢复正常。
2. **控制中心蜂窝数据按钮（`5eaf88e` 固化）**：真实控件 `CCUIRoundButton id="cellular-button"` 已接入 `MODE_DATA_OFF` 切换（`en=1 sel=1`），**机主实测确认：呈绿色可点击、切换开关不回弹，飞行模式不受影响**。
3. **关闭主卡 / 副卡后的控制中心单卡显示（`16dde6e` 固化）**：`sim_mask 0x3 -> 0x2 -> 0x3 -> 0x1 -> 0x3`（`SIM slot 1/2 provisioning -> DISABLED/ENABLED`），单卡模式下正常显示当前开启卡的运营商名称与信号格，重开双卡后恢复两行显示，且缓存各槽位最后有效运营商名防止重绑闪空。
4. **`locationd` 空指针 `SIGSEGV` 拦截与小组件抑制（`5eaf88e` + `16dde6e`）**：`locationd: null-str-guard active` 命中 `guarded NULL strlen (#1..#2)` 消除此前 `SIGSEGV` 循环；`[hakios26-chrono]` 抑制 `com.apple.weather.widget` / `com.apple.stocks.widget`，`GCWidgets` / `StocksWidget` 退出归零；`pandora-sink` 接管 `34 services (17 immediate-reject)`；`mkxpc` 纳入 `com.apple.gpsd.plist` / `com.apple.locationd.plist`（`core=1`）；`hakios-line-ui` 构造函数同步打开 `/dev/console` 日志生效；待机 SoC `43.8 °C`（`0` 内核 panic/fault，`0` `SpringBoard`/`Preferences` 崩溃）。
5. **控制中心返回桌面无拖影（`5eaf88e` 曾验证通过，`16dde6e` 出现回退，见下方遗留 #1）**。

#### 历史待办（16dde6e，处理进度见本页开头）
1. **控制中心返回桌面拖影回退（`16dde6e`）**：`5eaf88e` 已确认无拖影；`16dde6e` 在 `my_stbar_layout` 可见分支新增了 160 ms 延迟 `scheduleRefresh()`（在收起动画期间触发重绘）及 `bar` 宿主回退，导致拖影再现。本轮移除该触发，设备复测待完成。
2. **设置顶层「Cellular / 蜂窝网络」仍显示 `Off / 关闭`**：`16dde6e` 探测日志已定位根因（`L8628-L8634`）：`SwiftUI.ListCollectionViewCell` 的 `acc="" els=[]`（纯 SwiftUI 绘制）；`_CTServerConnectionGetCellularDataSettings` 存在（`getSettings=1`）；`CoreTelephonyClient` 暴露 `getInternetDataStatusBasicSync:`、`getInternetDataStatusSync:`、`getInternetDataStatus:`、`getInternetDataStatusBasic:`、`getDataStatusBasic:completion:`、`getDataStatusBasic:error:`，尚未在 `HakiosFakeCommCenter` / CT C 钩子中应答。
3. **地图 / 天气定位未生效与前台发热/卡顿**：`com.apple.gpsd.plist` 已准入（`core=1`）且 `kernel-0170` 已消除 `locationd` `SIGSEGV`，但 `locationd` 现转为 `signal 6`（`SIGABRT`，`L3566/L3780/L4219`）在拉起 `gpsd` 前退出；残余 `STExtractionService` `ns=28 code=0x105` 仍偶发退出。

### `port/iphone17promax` 分支特有记录（已合入 `main` `afa9097`）

- 当前实机 IDNT 为 `iPhone18,3` / `V57AP` / `t8150`，逻辑屏 `1206×2622`；目标 `iPhone18,2` / `V54AP`（`1320×2868`）仍缺匹配的 IDNT 与音频配置。不得依据受窗口限制的 `hw.memsize` 反推物理内存。
- 本分支独有的显示与窗口补丁在合入 `main` `kernel-0167..0171` 后已顺延为 **`kernel-0172`**（`opt-in-wide-qseed-pair`，`dpu_wide=1` 可选双缓冲）与 **`kernel-0173`**（`resident-window-guards`，驻留内存窗口对齐与重复条目检查），均保持默认关闭、`PENDING_DEVICE_TEST`。
- 分支历史 `f3efb21`（`kernel-0169..0171`）的双卡独立上报、WMS 守卫、回声抑制与 DSP 有效采样长度已并入 `main` 的 `kernel-0167..0168`；完整历史记录见 `port/iphone17promax` 提交 `f3efb21`..`63fb109`。

### 未解决子系统与后续攻关总清单（下次接手速查）

| 优先级 / 子系统 | 当前现状 | 阻塞根因 | 相关文件与下一步 |
|---|---|---|---|
| **P1 M4 体验专项优化（双系统闭环已打通 ✅）** | **✅ 阶段 1 & 2 已实机闭环（`f4e462b` + `109f9a2`，`kernel-0234..0237`）**：`darwin_var` (`sda36`) 持久化 `/private/var` APFS 两轮重启 `apfsck -cw` 0 损坏；独立 `boot_b` + GOP 5 秒音量键启动菜单 + ~2～3 秒极速高通 A/B 硬件切槽往返实测通过（`boot_a` 零改动） | ① 持久化 `/private/var` 上 `PosterBoard` 触发 `no data store after 30 s`（实测 `t=36s..103s` 阻塞 67 s）致进桌面黑屏偏久；② 独立 `boot_b` 滑动时仍有轻微局部闪烁/撕裂与图标重载 | `patches/kernel-0234..0237`、`scripts/haotian-switch-slot.sh`、`scripts/test-sm8750-dualboot.py`、`scripts/test-sm8750-ufs-write.py`：后续专项排查 `PosterBoard` 持久化存储路径及 `boot_b` 独立显示/`IconServices` 竞争 |
| **P0 M2-B 隔空投送（AirDrop）接收端弹窗** | **双频发送已通过（`64ed7b2`）**：5 GHz 与 2.4 GHz 本机 → iPhone 均完整传完（RFC 8200 IPv6 分片 `1,088+` 次）；早期 `07908b9` 曾实测通过 2.4 GHz 接收 | `64ed7b2` 实测另一台 iPhone → 本机：5 GHz 下对端提示未找到用户；2.4 GHz 下对端可找到本机并 4 次完成 `49970` TCP 握手但本机未拉起 `com.apple.SharingViewService` 弹窗 | 详见 [`docs/M2_AIRDROP_BT_AWDL_2026-12-29.md`](M2_AIRDROP_BT_AWDL_2026-12-29.md)；用已备妥的 `OS_ACTIVITY_DT_MODE=1` 诊断载荷抓取 `sharingd`/`rapportd`/`SharingViewService` 日志并同时核查 5 GHz 接收发现 |
| **P1 蓝牙遗留项（iPhone 经典配对与 HFP 麦 · M2-A 收尾）** | **✅ 已通过（`c4de3f2` + `47fb23e` + `d195f9f`，`kernel-0228` + `kernel-0233`）**：蓝牙 6.0 开关/重开、小米电视 SSP 配对、蓝牙耳机 A2DP 播放与音量调整、语音备忘录自动回退本机麦不断连、开关蓝牙与耳机开关后自动重连（`BT_Q_PAGESCAN` + `MobileBluetooth` 目录）均已实机通过 | 与另一台 iPhone 经典蓝牙直连配对仍超时无弹窗；蓝牙耳机 HFP/SCO 麦克风与通话音频未实现（当前由 `BT_Q_NO_SCO` 保护防卡死） | `patches/kernel-0228`、`patches/kernel-0233`、`drivers/board/bt_host.c`：后续按需排查 iPhone 经典蓝牙配对握手及 HFP/SCO 时钟与 PCM 路由 |
| **日常交互 Batch 1 & Batch 2（已打通 ✅）** | **✅ 全部实机验收通过（`47fb23e` + `d195f9f` + `d73cfeb`）**：① 通话默认听筒出声与免提切换；② 闹钟原生弹窗（`liveactivitiesd` + `SpringBoard` ActivityKit）；③ 桌面天气小组件点击响应（`chronod` 放行 `WeatherWidget`，可选 `weather_quiet=1`）；④ 蓝牙自动重连（`kernel-0233`）；⑤ 短信底部回复输入框与回复送达回执（`CTMessage._replyEnabled` + `SendEnabledKey` + `IMCTSMSUtilities`，`shouldShowEntryView=1 / joinState=3`，`REPORT: DELIVERED`） | 已固化并通过 `scripts/test-batch1-daily.py` 与 `scripts/test-batch2-daily.py` CI 门禁 | `tools/inject_calls.m`、`tools/inject_chrono26.c`、`tools/inject_sms.m`、`patches/kernel-0228`、`patches/kernel-0233` |
| **P1 陀螺仪 / 水平仪 / 指南针（核心已打通，指南针精度备注）** | **✅ 陀螺仪与水平仪正常、指南针表盘恢复同向旋转（`f02aac2` + `0325988`，`kernel-0229..0232`）**：`Compass`/`Measure` SPU 融合清零（`0xfdff -> 0xfc87`），`deg/s` 陀螺仪与 `CLGyro` `0x300` `syncValid` 生效，`mag_cal` 单调偏置锁定实机拦截多次 `acc=0/1` ~190 μT 尖峰并首帧输出正常地磁场（`|B|=38.9 μT`），放开苹果 `CLCompassCalibratorAKM` | 与实机 iPhone 对比**指南针航向仍存在角度偏差**（`ak0991x` 无持久出厂硬铁偏置、`mag_cal` 在 `acc=2` 仍有数 μT 至十余 μT 漂移，且室内无 GPS 定位时缺乏真北磁偏角补偿）；按机主决定暂维持现状 | `patches/kernel-0229..0232`、`scripts/test-compass-magcal.py`、`scripts/pack-darwin26-boot.sh`：后续若需进一步收窄角度误差，可排查 `ak0991x` `mag_cal` 在 `acc=2` 时的步进平滑/死区或真北磁偏角来源 |
| **P1 定位后台 `locationd` / `gpsd`** | **`36c8ad5` 481 s 实机复测通过**：Apple 地图与 Safari 浏览器定位正常，`kernel-0224` 精准命中 `23G90` UUID 并 2 次实机拦截 `#hklocd,accuracy,no-bundle` 使 `locationd` 0 崩溃（`2 → 0`）；`tools/mkxpc.c` 提供可选 `gpsd_compat=1`（默认仍启动 `gpsd`） | `23G90` `gpsd` 依赖本机不存在的 Apple SPI 接口且 GNSS 适配库版本不匹配，完整卫星定位需另做适配；可选 `gpsd_compat=1` 待按需实机复测 | `patches/kernel-0224-locationd-bundle-probe.patch`、`scripts/test-locationd-bundle.py`、`tools/mkxpc.c`：已固化 23G90 `locationd` 稳定性，后续按需推进卫星定位适配或验证 `gpsd_compat=1` |
| **着色器全量缓存（已打通 ✅）** | **`aa42044` `cache_seed=1` 已实机验收通过**：流式预热 5,526 文件 Memoryless 缓存（`backboardd 188 ms` / `SpringBoard 165 ms`，`ir3` 命中 `99.6%–100%`，TSENS 峰值 `64.2°C`） | 已突破旧 `var.skel` 256 KiB 上限，冷启无缓存时仍有一次性 `ir3` 编译停顿 | 按需使用 `cache_seed=1` 打包预热缓存 APFS |
| **原生 120 Hz + O2 硬件 LTPO + 零拷贝（已打通 ✅）** | **`4ce8e70` + `aa42044` 已实机验收通过并并入 `main`（`kernel-0203..0221` + `annibale/0005..0007`）**：原生 120 Hz（`299/299 ok=1`、`estimated=0`）、硬件 LTPO `120↔60 Hz`（`verified 60Hz idle TE dt_us=16564`、8 降 8 醒）、`fb_direct=1` 零拷贝（`3,684` 帧 `99.97%` 命中、`0` fault、1-beat `99.8%`）、S3910P 240 Hz / 1000 Hz 触控（`p50=5.36 ms`） | 默认保持 60 Hz 拷贝安全基线，所有新能力均需显式 boot-args 开启；独立高速摄影核验待做 | 推荐参数见 [`docs/O2_120HZ_TRIALS.md`](O2_120HZ_TRIALS.md) |
| **控制中心拖影（已修复 ✅）** | **`fefed35` 4 轮实机验收通过** | `tools/line_ui.m` 已移除布局延迟重绘和无锚点回退 | 已固化，后续回归保持观察慢拉与快速撤回 |
| **P0 设置顶层「蜂窝网络」仍 `Off / 关闭`** | 进入子页后开关与双卡均正常，仅首页右侧显示 `Off / 关闭` | **`fefed35` 运行时采样证实**：`SettingsApp.CellularTelephonyStateProvider`（`coreTelephonyServerConnection`、`CT C syms getSettings=1`、`SwiftUI.ListCollectionViewCell acc="" els=[]`）对已扩充的 ObjC 代理选择器（`getInternetDataStatus*` / `getDataStatusBasic*` / `PSCellularDataSettingsDetail` 等）**运行时 0 次命中** | 核查私有 C ABI `_CTServerConnectionGetCellularDataSettings` 签名与 `coreTelephonyServerConnection` 实际返回路径 |
| **P1 电池充电状态与充电管理** | **`kernel-0222` + `kernel-0223`（`36c8ad5` 481 s 实机验证通过：3 次 `type=50` 均立即切 `500/500 mA` 保守档并稳定 ~30 s 后恢复 `type=3`，总写由 147 降至 49 次 `49/49 ok`，电池 `20–30°C`）+ `kernel-0225`（统一 `SOC=100%` 状态映射消除满电图标闪烁，宿主回归已过）**；PR #4 提供的 2026-12-28 真机 p11/p12/p13（5V DCP）实测净充电 `+323~+1286mA`；`kernel-0104` 只读电量计保持正常 | `kernel-0225` 满电图标实机确认、低电量净充入与回读值复测、PD/QC 高压快充协商（当前仅 5V 保守档位）、拔插/过热长时老化观察 | [`docs/BATTERY_CHARGING_BRINGUP.md`](BATTERY_CHARGING_BRINGUP.md)：保留 BQ27Z561 净电流为充电生效判据，后续再接入快充协议与老化验证 |
| **P2 NFC（`ST21NFC@0x08` + 原生 CoreNFC / NearField / 底部扫描弹窗）** | **✅ Phase 1–4C 全链路实机通过（`1178a54` + `e7423af` + `96893e8` + `90bc5b1`，`kernel-0141` + `kernel-0226..0227` + `tools/hakios_nfcd.m`）**：默认 `nfc_sm8750=0` + 按需双服务 `com.hakios.corenfc.plist`（空闲 `0.00 Hz / 0 mW`，与触控零冲突，`32 MB / prio 90` Jetsam 保护）；① `nfc_probe=1` 只读探测；② `nfc_sm8750=1` NCI 2.0 握手；③ `/hakios/bin/nfc_bridge --read` 实体卡读取；④ **Phase 4A 未修改 Apple `CoreNFC.framework`（`e7423af`）**：`readingAvailable base=1 ndef=1 iso15693=1 tag=1 vas=0 payment=0`，`NFCTagReaderSession` 交付 `<NFCMiFareTag>`（4B UID 已脱敏，`PASS gotTag=1`）；⑤ **Phase 4B 只读版 `com.apple.nfcd.hwmanager` / `NearField.framework`（`96893e8`）**：`hwSupport=2 radio=1 allowed=1 antenna=1 rdrMode=1 seOff=0 carKey=0 lpem=0 seCount=0 expressEnabled=0`、`payBlocked=1 hceBlocked=1`（并拦截 5 个系统后台进程发出的 LPEM/HCE 请求），`startReaderSession:` 实机交付 `NFTag`（`PASS gotTag=1`）；⑥ **Phase 4C 原生 iOS 26 底部 NFC 扫描弹窗（`90bc5b1`）**：`SFNFCTagReaderUIController activated ok=1 err=none` → 拉起 `SharingViewService`（`swaps: 3 → 82 → 460`，0 Jetsam 驱逐），**机主实机肉眼确认**底部完整弹出苹果原生「准备扫描」弹窗与自定义提示语，刷卡触发原生蓝色对勾动画（`nfcTagScannedCount=1`）并自动收起（`dismissed after checkmark`），硬件回退 `VEN=0 / 0.00 Hz` 待机 | NDEF T2T/T4T 实卡写入与控制中心/快捷指令交互复验；无 Apple SE / `passd` 硬件（Apple Pay / EMV / VAS / `PaymentTagReader` / `CardSession` / HCE 永久阻断） | `tools/hakios_nfcd.m`、`tools/hakios_nfcd_core.h`、`tools/nfc_corenfc_test.m`、`scripts/test-sm8750-nfc.py`：按需补测 NDEF T2T/T4T 写入或转向其他模块（继续严守默认待机与 Apple Pay/eSE 拦截红线） |
| **P2 App Store / Apple ID** | 当前 RAM 镜像未打包上游 `components/apple-id/`（`libhakios-store.dylib`、`libhakios-mescal.dylib`、`inject_fairplay.c`、`inject_mad.c`）与 `sapd`；`mobileactivationd` `signal 5` 未激活，`fairplayd` 不可用 | `sapd` 及其 SAP 缓存约 **45 MB**，超出 64 MiB RAM ramdisk 预算，需落盘 `/usr/local/sapd` | `upstream/kernel/components/apple-id/`、`scripts/pack-darwin26-boot.sh`：落盘持久化 `sapd` + 启用 `STOREFRONT=1` 构建链并验证 `23G90` 上 `appstored`/`amsaccountsd`/`accountsd`（**禁止**把 `libhakios-mescal.dylib` 注入 `locationd` 以防死锁） |
| **P3 相机（Camera / M3）** | 完全未启动：`tools/mkxpc.c` `deny[]` 屏蔽 `camerad` / `cameraispd` | haotian 无 SM8750 CCI/CSIPHY/IFE/传感器上电采集驱动，也未接入上游 `components/camera/` | 详见 [`docs/K90_ECOSYSTEM_ROADMAP.md`](K90_ECOSYSTEM_ROADMAP.md) M3；本地私有 `camera-fw` 已就绪，待 M2 收口后启动 |
| **P3 指纹 / 生物识别** | 完全未启动：`tools/mkxpc.c` `deny[]` 屏蔽 `biometrickitd`、`pearld`、`sepd`、`seputil` | 本机无 Apple SEP 硬件；未移植 SM8750 屏下超声波指纹驱动与 BiometricKit 适配 | 远期高难度项：需评估屏下超声波指纹硬件协议/TEE 边界与 Apple SEP/BiometricKit 契约 |
| **P3 残余后台退出与未验变体** | `GCWidgets`/`StocksWidget` 退出已归零；`STExtractionService`（`ns=28 code=0x105`）仍偶发退出 | 可选变体（`bb=1` Route B、`gpu_reclaim=1`、`gpu_ib256=1`、`iPhone 17 Pro Max` IDNT）仍为 `PENDING_DEVICE_TEST` | 按 [`docs/OFFLINE.md`](OFFLINE.md) 单独开关逐项回归，不混入默认基线 |

---

### 历史基线：`fd5d99a`（`kernel-0167..0169`，168 kernel + 8 OpenCore = 176 补丁）

- **CI 构建**：`check` `52081421847` / `cellular-dylib` `52081421838` / `annibale-metal` `52081421862` / `kernel` `52081421937`（全部 `success`；`docs/PATCHES.sha256` 190 项）
- **本地纯 RAM 载荷**：`work/accept-fd5d99a/Full.xnup`（`32,238,624 B`，`sha256=8ac9720daed6a239...`；默认开启 `voice_audio=1`、`voice_echo=1`、`voice_tx_gain_db=12`；启用 `scmi_scene=1 th_ladder=1 adreno8_early=1 net_idle=1 wifi_quiet=1`）
- **本地实机日志**（不入 git）：`work/accept-fd5d99a/logs/Full_t95.txt`（`306,932 B`，`3,770` 行，`sha256=189ada3cc4600109...`）与 `Full_post_user.txt`（`1,330,492 B`，`13,623` 行，`sha256=68e0a77104b4047812b7af4e9d7c104c55220a4c485338c0381e9c11072e919a`）

#### `fd5d99a` 已真机验证通过项
1. **双向通话音质（响亮清晰、无回音、无溢出破音）**：`vsid=0x11dc5000`，`rx_done=2914 rx_bad=0 rx_peak=26657 tx_sent=2583 tx_done=2583 tx_peak=32170 vol=100 tx_db=12`，`echo filter=1 matched=252 last_lag_samples=3888`；`mic8750: capture short_periods=0 voice_trim_samples=0 peak=24119 rails=0`（通话期间），`cs35l43-spk: route -> EARPIECE (top_gain=12dB bottom=off)` / `SPEAKER (top_gain=15dB bottom=on)`，`buttons: volume up -> 85% -> 95% -> 100% (q15=130452)`，挂断拆除 `w1=0`。**机主实测确认：对方听我方声音清晰响亮、无回音；本端听感及机身音量 +/- 正常；挂断后双扬声器与语音备忘录恢复正常。**
   - 同步修复了 CI 单测捕获的 `kernel-0166` `voice_soft_limit_i16` 32 位有符号溢出（改为 `int64_t`），避免高增益下削波回绕。
2. **双卡独立 NAS 固定、电话/短信选卡与开关卡**：`dsds: NAS report slot 1, control slot 1`、`MobilePhone sets voice_slot 1 -> 2`（`wms: confirmed SMS slot 2`）、`Preferences sets sim_mask 0x3 -> 0x1 -> 0x3` 交接正常；关闭主卡/副卡后状态栏显示正常。
3. **控制中心双卡两行显示与飞行模式误染修复**：机主确认左上角已为**两行信号格 + 两行运营商**、第一行带 `5G` 且无 `4/4` 重叠；**飞行模式不再被误染绿色**。
4. **温控与稳定性**：待机 SoC 降至 **`41.1 °C`**（`held back 0 of 15`，rows `15 11`），`batt8750: SOC accepted`（`73 -> 72 -> 71`，`4067 mV`），0 内核故障/Panic，0 `SpringBoard`/`Preferences` 崩溃。

#### 仍待下一轮收尾的 UI / 系统问题（含实测定位线索）
1. **设置顶层「Cellular / 蜂窝网络」右侧仍显示 `Off / 关闭`**：`hakios-line-ui: Settings cellular row` 未触发，说明 iOS 26 SwiftUI 根列表单元格文本/结构与当前 `settingsRow()` 匹配规则不一致。
2. **控制中心展开面板「蜂窝数据」按钮仍为灰色，点击后回弹**：本轮一次性 CC 探测日志已精准抓获真实控件：`hakios-line-ui: SpringBoard[29]: CC[6] cls=CCUIRoundButton f=(85,85,26,26) id="cellular-button" lbl="" en=0 sel=0`（实际 `accessibilityIdentifier` 为 `"cellular-button"` 且 `en=0`，而非 `com.apple.control-center.CellularData`）。
3. **双卡切换至副号后的控制中心状态栏与返回桌面拖影**：将蜂窝数据切到副号后控制中心双卡状态栏显示异常；且从控制中心上滑返回桌面时，附加在 `CCUI` `STUIStatusBar` 上的双卡叠层存在短暂运营商拖影。
4. **残余后台退出与定位**：`STExtractionService`、`locationd`（`SIGSEGV`，定位/地图暂不可用）、`GCWidgets`、`StocksWidget` 仍周期性退出。

---

### 历史基线：`063ffc2`（`kernel-0166`，165 kernel + 8 OpenCore 补丁）

- **CI 构建**：`check` `52057601411` / `cellular-dylib` `52057599639` / `annibale-metal` `52057599687` / `kernel` `52057599711`（全部 `success`）
- **本地纯 RAM 载荷**：`work/accept-063ffc2/Full.xnup`（`32,195,840 B`，`sha256=6b6dd81d8af3d505`；未传 `voice_audio=1`，默认开启语音音频；启用 `scmi_scene=1 th_ladder=1 adreno8_early=1 net_idle=1 wifi_quiet=1`）
- **本地实机日志**（不入 git）：`work/accept-063ffc2/logs/Full_t95.txt` 与 `Full_post_user.txt`

#### `063ffc2` 已真机验证通过项
1. **默认开启双向通话音频（固化）**：`g_voice_audio_enable=1` 默认生效，已移除 set-only `mod cfg DEC/ENC/MRX/MTX` 调试探测。实测约 60 秒通话（`vsid=0x11dc5000`）：`rx_done=3588 rx_bad=0 rx_peak=23513 tx_sent=3046 tx_done=3046 tx_peak=3253`，`duplex/VCAP/VPLAY stop`、`VCPM uncal` 与 `close` 全部 `OK (w1=0)`。
2. **通话中硬件音量调节与音质**：`kern.hakios.voice_volume`（`0..100`，`75 = 0 dB`）+ `buttons.c` 音量 +/- 按下与长按回调（每步 `±6%`）+ `fill_period()` 平滑斜坡与 `±26000` 软限幅生效。日志实证 `voice8750: volume -> 76% (q15=33534) -> 70% (q15=26029)`；机主确认声音大小明显变化、无咔哒声/破音，挂断后双扬声器与语音备忘录恢复正常。
3. **双卡独立 QMI NAS2 与状态栏/关于本机**：`NAS:`（SIM 1）与 `NAS[sub1]:`（SIM 2）均实时注册 `中国联通 (460-1)`、`NR -96..-80 dBm`、4 格信号；`ims_wds[0]`/`[1]` 均为 `status=2`、`imsa status=2`、数据会话 `10.13.172.171`；实拍确认顶部状态栏双 SIM 4+4 信号格与 `5G` 图标正常，「关于本机」正面/背面 SIM 卡信息正常。
4. **待机功耗/温控明显改善与 0 故障**：`scmi-scene` 累计 `idle=3828`、`limited=15004`；待机电池温度 `37.5 °C`、整机电流 `-499..-692 mA`；待机 SoC 最热点 `46.5–46.9 °C`（零限频），`timer reads trapped` 回落至 `747–791 /s`；全日志 **0 次** `panic` / `Data Abort` / `SMMU fault` / `NO_RANGE`。
   - 对比 `d602905`（`kernel-0165`）：`d602905` 仍保留作为首个双向通话里程碑（连续 4 通、双卡、EVS 16 kHz / 8 kHz、听筒+免提，日志 `work/accept-d602905/logs/Voice_after_call.txt` 与 `Voice_volume_test.txt`）。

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
