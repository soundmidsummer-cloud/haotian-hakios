# PORT_STATUS — Xiaomi 15 Pro (`haotian`) / SM8750 / Adreno 830

> **`main` 最新综合真机验收基线（2027-01-02，整合 `64ed7b2` M1/M2 + `aa42044` 120 Hz/LTPO/零拷贝/Memoryless/240 Hz 触控/5,526 缓存 + `36c8ad5` / `90bc5b1` / `47fb23e` / `f02aac2` / `0325988` / `d195f9f` / `d73cfeb` + M4 `f4e462b` / `109f9a2`；默认纯 RAM 零刷写，M4 持久化与双系统按需显式开启）**
> - 补丁计数：`patches/kernel-*.patch` **236** + `patches/opencore-*.patch` **8** = **244**（`kernel-0001..0004, 0006..0237` + `patches/annibale/0001..0007`，`docs/PATCHES.sha256` **261** 项）。
> - **M4 双系统与 `/private/var` 数据持久化实机闭环（`f4e462b` + `06d209d` / `91ff0ce` / `109f9a2`，`kernel-0234..0237`，CI `check` `53289369222` / `cellular-dylib` `53289369288` / `kernel` `53289369175` 全绿）**：
>   - **✅ 阶段 1：分区锁定持久化 `/private/var` APFS（`f4e462b`，`kernel-0234`，`ufs_write=1 var_apfs=1`）**：复用现有 `darwin_var`（`sda36`，4.90 GiB，零改写 LUN 0 GPT）；硬件写门禁仅放行 LUN 0 `darwin_var` LBA 范围内的 `WRITE(10)` 与 `SYNCHRONIZE CACHE(10)`；5,526 着色器缓存一次性落盘（`.hakios-cache-seeded`），退出时执行 `apfs_rw_sync_all()` + UFS 刷盘；两轮连续真机重启实测 `xid 1 → 15,583 → 22,146`（Boot #1 360 s / 9,599 swaps / 峰值 74.2°C；Boot #2 270 s / 3,953 swaps / 峰值 68.8°C），Wi‑Fi 自动重连、中文系统语言、蓝牙配对与 6,496 条着色器缓存跨重启保留；事后 LUN 0 主备 GPT 哈希 100% 未变，全盘 `apfsck -cw` 退出 RC=0（0 损坏、`14,641` 文件、`1.75 GB` 已用）。
>   - **✅ 阶段 2：完全离线 `boot_b` 双系统与 GOP 5 秒音量键启动菜单（`109f9a2`，`kernel-0235..0237`，`dualboot_menu=1`）**：先通过零刷写 `fastboot boot` 预演通过，再仅刷写 `boot_b`（`sde49` 96 MiB，原厂 Android `boot_a` `4bb4fdaa38badca5...` 零触碰且 PC 全备份）；`XNULoader` 直接向 GOP 帧缓冲绘制 5 秒可视化启动菜单（音量上/下移动、电源键确认）并从 ABL FDT 提取 `/chosen/hakios,panel`（真实 949 KB FDT 验证准确返回 `o2_42_02_0a_dsc_cmd`）；高通 SM8750 LUN 4 主/备 GPT（动态识别 Backup GPT 条目 LBA `bak_lba - 6 = 504825`）+ UFS `bBootLunEn`（`1↔2`）硬件切槽经真机 `IBootControl` 抓包 100% 逐字节匹配，配合 `scripts/haotian-switch-slot.sh` 与 1 核极速切槽 + `reboot_now()` `(0,0,4,"now")`；实机完整跑通 **Android `_a` → 切槽重启 → 5 秒 GOP 菜单 → 离线 8 核 iOS 26.6.2 → 重启菜单选 `[2]` ~2～3 秒极速硬件切槽直回原厂 Android `_a`**（`bBootLunEn=0x01`、LUN 4 GPT CRC32 校验通过、`boot_a` 零改动）。
>   - **🟡 M4 遗留后续体验优化（单列专项）**：① 持久化 `/private/var` 上 `PosterBoard` 触发 `no data store after 30 s`（实测 `t=36s..103s` 阻塞 67 秒）导致进 iOS 桌面之前黑屏偏久；② 独立 `boot_b` 下滑动仍有轻微局部闪烁/撕裂与图标重载（`init/init.c` 已清理持久化 `annibale-pipeharvest` 过期管线，剩余显示/`IconServices` 细节待专项优化）。
> - **日常体验专项 Batch 1 & Batch 2 全部实机验收通过（`47fb23e` + `d195f9f` + `d73cfeb`，`kernel-0228` + `kernel-0233`，CI `check` `53241522732` / `cellular-dylib` `53241522806` / `kernel` `53241522811` 全绿）**：
>   - **✅ 通话默认听筒 + 蓝牙防锁死 + 蓝牙下语音备忘录回退本机麦（`47fb23e`，`kernel-0228`）**：实机确认通话接通默认走听筒、点免提切外放、关免提回听筒；BT UART 故障自动恢复 + `BT_Q_NO_SCO` 防卡死；连接蓝牙耳机时语音备忘录自动回退本机麦录制且播放正常、耳机保持在线不掉线。
>   - **✅ 闹钟原生弹窗（`d195f9f`）**：`tools/inject_calls.m` 在 `SpringBoard` 放行 `liveactivitiesd`（`com.apple.sessionservices`）的 `activitykit.alert/output/input` 等端点并注入 `liveactivitiesd`（`apsd` 旁路 + 同步 XPC 守卫），机主实测闹钟响铃正常弹出原生弹窗。
>   - **✅ 桌面天气小组件（`d195f9f`）**：`tools/inject_chrono26.c` 取消默认屏蔽 `WeatherWidget`（保留 `weather_quiet=1` 可选开关），实测点击小组件正常打开天气应用（注：仅连个人热点且周围无固定 Wi-Fi 路由器时因缺固定 BSSID 与卫星 GNSS 会提示位置不可用）。
>   - **✅ 蓝牙自动重连（`d195f9f`，`kernel-0233`）**：`BT_Q_PAGESCAN (0x400)` 翻译 ACI/BCM Page Scan VSC（`0xfd08/0xfe49/0xff7d/0xfe58` → `0x0c1a`）、保活 Page Scan 并在 Classic ACL 断开事件后主动恢复，配合 `MobileBluetooth` / `Preferences/Bluetooth` 目录；机主实测开关蓝牙后自动回连设备、耳机开关后自动回连蓝牙。
>   - **✅ 短信底部回复输入框与回复发送（`d195f9f` + `d73cfeb`）**：`tools/inject_sms.m` 补齐 `IMCTSMSUtilities` 默认短信应用守卫、MCC 动态国家码、以及 `CTMessage._replyEnabled = !m.alphanumeric` / `IMDCTMessageDictionarySendEnabledKey`（解决 `CTMessage` 默认只读导致 `IMChat.joinState=4` 隐藏输入框）；`d73cfeb` 实机日志实证 `alpha=0, reply=1/1`、`shouldShowEntryView=1 (isReadOnly=0 hasReply=1 defaultTextApp=1 joinState=3)`，机主实测回复输入框正常显示、可输入并成功回复短信，两条回复经 QMI WMS 送出并获对方送达回执（`reference 71/72: DELIVERED`）。
> - **陀螺仪、水平仪与指南针实机里程碑（`f02aac2` + `0325988`，`kernel-0229..0232`）**：
>   - **✅ 已通过**：清零 `locationd` 与应用进程内 `CoreMotion` 的 SPU 融合位（`0xfdff -> 0xfc87`）、修复 `inject26.c` 陀螺仪 `rad/s → deg/s`（57.3×）单位转换与 `FIELD_IS_BUILT_IN=1` / `CLGyro` `0x300` `syncValid` 位、在 `pack-darwin26-boot.sh` / `tools/mkxpc.c` 解决 `@apps` 截断漏注 `Compass`/`Measure`，并在 `drivers/board/ssc.c` 实现 `mag_cal` 高精度硬铁偏置单调锁定（拦截 `acc=0/1` ~190 μT 尖峰并避免首帧注入原始 ~276 μT 尖峰，放开苹果 `CLCompassCalibratorAKM`）。机主两轮纯 RAM 实机确认：**陀螺仪正常、水平仪（测距仪）正常、指南针表盘/指针已恢复实时同向旋转**（`0325988` 首帧去偏置地磁场 `|B|=38.9 μT`，0 Panic）。
>   - **🟡 已知局限（暂维持现状）**：与实机 iPhone 对比，**指南针航向仍存在角度偏差**（`ak0991x` 无持久出厂硬铁偏置、`mag_cal` 在 `acc=2` 仍有数 μT 至十余 μT 漂移，且室内无 GPS 定位时缺乏真北磁偏角补偿），已备注留待后续按需细调。
> - **O2 原生 120 Hz + 硬件 LTPO + `fb_direct=1` 零拷贝 + Memoryless + S3910P 240 Hz/1000 Hz + 5,526 缓存已两轮独立实机验收并合入 `main`（`kernel-0201..0221` + `annibale/0005..0007`，全部显式开关 opt-in，默认保持 60 Hz 安全基线；详见 [`docs/O2_120HZ_TRIALS.md`](docs/O2_120HZ_TRIALS.md)）**：
>   - 两轮独立 170 s 实测均通过：`o2_track_windows=299/299 ok=1`、`latch taken=3585 dropped=0 estimated=0`（次轮 `5,518` 帧 `TE=5516/5518`、`dropped=0`）；**O2 硬件 LTPO（`fb_still=1`）** 两轮合计 15 降 15 醒（含 7 次触控瞬时唤醒、0 失败、肉眼零闪烁，**`verified 60Hz idle TE dt_us=16564–16600`** = `60.24–60.37 Hz`）；**`fb_direct=1` 零拷贝（`CB 6`）** `3,684～5,176+` 帧 `99.97%–99.98%` 命中、`0` fault、1-beat 最高 `99.8%`；**S3910P `240 Hz ok (rc=1)` + `1 ms/1000 Hz` 活跃轮询**（`p50=5.23–5.36 ms / 186–191 Hz`，HID `0.127–0.143 ms`，`touch→120 Hz 锁存 p50=13.31–14.07 ms`）；**5,526 文件预热缓存**（`backboardd 188 ms` / `SpringBoard 165 ms`，`ir3` 命中 `99.6%–100%`，`backboardd` GPU fence `p95` 降 `54.9%` `31.74→14.31 ms`，活跃 `>=110 fps` `18.2%`），TSENS 峰值 **`61.9–64.2°C`**。
> - **M1（屏幕录制 + AirPlay 屏幕镜像）已 100% 实机验收通过并固化**（详见 [`docs/M1_DIAG_RCA_2026-12-28.md`](docs/M1_DIAG_RCA_2026-12-28.md) §9–§10 与 [`docs/K90_ECOSYSTEM_ROADMAP.md`](docs/K90_ECOSYSTEM_ROADMAP.md)）：
>   - **控制中心屏幕录制（`485fb62`）**：SM8750 Iris VPU35 `882×1920 avc1` 硬编保存至相册并通过相册硬解正常回放；修复 `MiniM2Scaler` `sendAsyncResult64` 二次回调 UAF 后全程 0 次 `backboardd` / `SpringBoard` / `Photos` 崩溃。
>   - **控制中心 AirPlay 屏幕镜像（`c4eb961`）**：Wi-Fi TX 上行解限（`kernel-0186` + `ath12k` 突发/队列扩容）+ Iris VPU35 High@5.1 VBR_CFR + QP 上下限修复（`kernel-0184`）+ `MiniM2Scaler` 1:1 双平面 YUV `bcopy` 快路径（`kernel-0185`）；`1206×2622` 实测 `DataRateLimits` 上探 `21.08 Mbps`、`en0` `tx=40845 drop=0`、首帧 IDR `22.9 KB`、实际码率 `4.7–13.16 Mbps`（瞬时峰值 `21.58 Mbps`）、滑动帧率 `52.9–60.9 fps`、编帧 `3.18–6.06 ms`、0 崩溃，机主实测确认文字图标清晰度与滑动流畅度明显提升。
> - **M2（蓝牙 6.0 / A2DP 耳机 / AirDrop）与 Wi-Fi / 定位稳定性里程碑（`6248d09` → `8a89136` → `25639ec` → `07908b9` → `c4de3f2` → `886462a` → `64ed7b2`，详见 [`docs/M2_AIRDROP_BT_AWDL_2026-12-29.md`](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md)）**：
>   - **✅ 已实机验收通过**：
>     1. **Wi-Fi 长时稳定与切换（`c4de3f2`）**：修复 AWDL 静默后 `rxdma_err_dst_ring[0]` 无人收割导致共享 RXDMA 512 缓冲耗尽掉线 / 「无法加入」；实测 20+ 分钟 `link_lost=0`、`refill free 283..296`、`dmaerr 0..9`，机主确认长时不掉线且重连正常。
>     2. **Apple 地图与 Safari 浏览器定位（`c4de3f2`）**：实机验收确认地图与浏览器均正常显示位置（后台 `gpsd` 偶发 `SIGABRT` 待后续清理，不影响当前定位显示）。
>     3. **照片分享面板秒开（`e6acb3c` / `6248d09`）**：根除 4× `0x8badf00d` 卡死。
>     4. **蓝牙 6.0 开关、SSP 配对与 A2DP 耳机音频播放（`8a89136` / `25639ec` / `c4de3f2`）**：设置开关 ON/OFF/重开正常变灰不回弹不闪退、扫描列表正常、连接小米电视弹 6 位 SSP 配对码、**蓝牙耳机连接后音乐/视频音频切至耳机正常播放且控制中心显示耳机图标**（双扬声器 `acoustic-id 8023` 不回退，`bluetoothd` 0 崩溃）。
>     5. **隔空投送（AirDrop）5 GHz 与 2.4 GHz 双频发送（`886462a` + `64ed7b2`）**：5 秒 AWDL 静默宽限（ROC `dwell wait p50` `1019 ms -> 13 ms`、`peers > 0 = 95.3%–100%`）+ **RFC 8200 IPv6 分片**（`≤ 968 B` 802.11 绕过 WCN7861 `1024 B` 离信道硬上限，实测完成 `1,088+` 次 `1495 B` QUIC 分片）；机主实测确认 **5 GHz 本机 → iPhone（发现极快、对端弹窗/验证码正常、文件完整传完且连发第 2 次仍可找到对方）与 2.4 GHz 本机 → iPhone 均顺利传完**。
>   - **🟡 部分通过 / 遗留待修复**：
>     1. **隔空投送接收端（另一台 iPhone → 本机）**：`64ed7b2` 下 5 GHz 对端提示未找到用户，2.4 GHz 对端可找到本机并 4 次完成 `49970` TCP 握手但本机未拉起 `SharingViewService` 弹窗而一直等待（注：早期 `07908b9` 曾实测通过 2.4 GHz 弹窗+验证码快速收图）；待通过 `sharingd`/`rapportd` `OS_ACTIVITY_DT_MODE=1` 日志收口。
>     2. **蓝牙遗留项**：A2DP 播放、音量调整、语音备忘录回退本机麦及开关蓝牙/耳机开关自动重连均已通过；仍遗留与另一台 iPhone 经典蓝牙配对超时无弹窗，以及蓝牙耳机 HFP/SCO 麦克风未实现（当前由 `BT_Q_NO_SCO` 保护防卡死）。
>     3. **其它已知遗留**：设置顶层「Cellular / 蜂窝网络」仍 `Off / 关闭`（指向私有 C `_CTServerConnectionGetCellularDataSettings`）；后台 `gpsd` 偶发 `SIGABRT`（23G90 缺 Apple SPI，完整卫星定位待独立适配）；指南针航向残余偏差；M4 持久化 `PosterBoard` 慢启动黑屏与独立 `boot_b` 轻微滑动闪烁；PD/QC 快充与低电量/长时充电复测、相机（M3）、指纹、App Store 待后续阶段攻关（注：M4 持久化 `/private/var` + 离线 `boot_b` 双系统往返、NFC Phase 1–4C 含原生底部弹窗、5,526 文件暖缓存与 O2 原生 120 Hz / 硬件 LTPO 均已实机打通）。
> - **基础充电（`kernel-0222..0223` + `kernel-0225`，部分通过）**　[PR #4 的历史实机记录](docs/BATTERY_CHARGING_BRINGUP.md)显示 5 V DCP 下净充电 `+323～+1286 mA`；`kernel-0223` 已于 `36c8ad5` 481 s 实机验证 `type=50` 防抖与 30 s 平稳恢复（`49/49 ok`）；`kernel-0225` 统一满电状态映射（宿主回归已过）；低电量净充入复测与 PD/QC 快充仍待推进。

> **历史基线记录（2026-12-27，`16dde6e` / `kernel-0170..0171`，170 + 8 = 178 补丁，早先 `main` 快照）**
> - 补丁计数：`patches/kernel-*.patch` **170** + `patches/opencore-*.patch` **8** = **178**（`docs/PATCHES.sha256` 192 项）。
> - 已真机验证通过（汇总 `5eaf88e` + `16dde6e`）：通话静音/取消静音生效（`kern.hakios.voice_mute` + `CXSetMutedCallAction`，静音对方无声、取消静音恢复清晰双向通话，挂断后双扬声器与语音备忘录正常）；控制中心「蜂窝数据」按钮（`CCUIRoundButton id="cellular-button"`）绿色可点击、切换不回弹且飞行模式不受影响；关闭主卡或副卡后控制中心单卡显示运营商与信号格正常、启用双卡恢复两行显示；`locationd` NULL `strlen` 守卫消除 `SIGSEGV` 循环；`GCWidgets`/`StocksWidget` 退出归零（`pandora-sink` 34 服务）；`mkxpc` 准入 `com.apple.gpsd.plist` 与 `com.apple.locationd.plist`（`core=1`）；待机 SoC `43.8 °C`，0 内核故障。
> - 仍待修复（含 `16dde6e` 根因与全量未解决子系统清单，详见 [`docs/HANDOFF.md`](docs/HANDOFF.md) 与 [`docs/OFFLINE.md`](docs/OFFLINE.md)）：
>   - **控制中心与设置 UI**：① 控制中心返回桌面拖影在 `16dde6e` 回退（`5eaf88e` 已无拖影，需移除 `my_stbar_layout` 可见分支 160 ms `scheduleRefresh()` 与 `bar` 宿主回退）；② 设置顶层「蜂窝网络」仍显示 `Off / 关闭`（`SwiftUI.ListCollectionViewCell` `acc="" els=[]`，需补齐 `_CTServerConnectionGetCellularDataSettings` 与 `CoreTelephonyClient` `getInternetDataStatus*`/`getDataStatusBasic*` 应答）。
>   - **GNSS / `gpsd` 定位**：`com.apple.gpsd.plist` 已准入（`core=1`），`kernel-0170` 已消除 `locationd` `SIGSEGV`，但 `locationd` 转为 `signal 6`（`SIGABRT`）导致 `gpsd` 未被拉起、地图/天气无定位且前台发热卡顿；残余 `STExtractionService` `ns=28 code=0x105` 偶发退出。
>   - **蓝牙用户态**：内核侧 H-141（BT 6.0 / `BoardBluetooth`）已验；用户态 `BTServer` / `bluetoothd` 仍被 `mkxpc.c` 屏蔽、`com.apple.bluetooth*` 仍由 `xpc-sink` 拦截。
>   - **NFC**：`kernel-0141`（`ST21NFC@0x08`）仅默认待机（`nfc_sm8750=0`）；`nfcd` 被屏蔽、无 Apple SE / `passd`。
>   - **电池充电**：只读 `BQ27Z561@0x55` 电量计已验；USB 插拔识别（`pmic_glink`/`battmgr`）、充电 UI 与充电控制未实现，详见 [`docs/BATTERY_CHARGING_BRINGUP.md`](docs/BATTERY_CHARGING_BRINGUP.md)。
>   - **相机 / 指纹 / App Store**：`camerad`/`cameraispd` 被屏蔽且无 SM8750 相机驱动；`biometrickitd`/`pearld`/`sepd`/`seputil` 被屏蔽且无 Apple SEP/屏下指纹适配；上游 `components/apple-id/` 与 ~45 MB `sapd` 未打包（超出 RAM 盘预算）、`mobileactivationd` 未激活、`fairplayd` 不可用。
> - 历史基线：`fd5d99a`（`kernel-0167..0169`，168 + 8 = 176 补丁）与 `063ffc2`（`kernel-0166`，165 + 8 = 173 补丁，见 `EVIDENCE_LEDGER.md`）。

> 这是按当时构建记录的验收快照。后续代码与待回归项见[主线首页](README.md)，设备测试方法见[部署指南](docs/DEPLOY.md)。

> **`port/iphone17promax` 分支口径（2026-12-27）**
> - **最新真机验证基线**：**`bb8269c`**（`kernel-0174..0177` + `boot/uefi-loader` `memsize` 支持 + `7f6b518` `mirror/xnu-opencore` 镜像修复）；`patches/kernel-*.patch` 当前 **176** + `patches/opencore-*.patch` **8** = **184**（`docs/PATCHES.sha256` **198** 项；`patches/annibale/` 4 项与历史归档补丁不计入主序列）。
> - **已真机验证（纯 RAM，0 故障）**：`--mem-window 16gb`（`0x3C0000000`）在常驻 ADB 模式下成功申请 **`13,280 MB`（`12.97 GiB`）**连续物理窗口（UEFI 空闲 `15,235 MB`，最大连续块 `13,293 MB`，`claim status 0`）；`kernel-0177` 将 `etc/var.skel` 扩至 `256 KiB` 并一次物化全部 **499** 文件交互缓存（`120,119 B`，`42 checks, 0 failed`），`backboardd` 预热 `2503 -> 2213 ms`、`SpringBoard` 预热 `4029 -> 3502 ms`，`rows 0 0` 高温降频 `3 -> 1` 次，机主确认应用名加载变快、滑动手感有提升（`fb_hz=60 dpu_hz=0` 稳态 `58.4–64.6 fps`），`WCN7861` `en0` Wi-Fi 扫描正常。
> - **待推进 / 已知局限**：该轮测试包漏传 `--cellular data`（已备妥本地 `Full-bb8269c-16gb-499cache-cell.xnup` 待验）；`haotian-shader-cache` 仅含 1 个 `ir3cache` / 2 个 `nircache` 致开机仍编 107 次 IR3（1 次 `101.1 °C` 尖峰）；`o2_42_02_0a` 面板物理 TE 仍锁 `60.3 Hz`（`16585 us` 刷新、`7066 us` 读出），日常保持 `fb_hz=60 dpu_hz=0`；开机壁纸仍先黑后显。
> - Phase 1–4 审计、决策与六层产品 Profile 见 `HAOTIAN_BASELINE_AUDIT.md`、`REFERENCE_AUDIT_AND_DECISIONS.md`、`IPHONE17PROMAX_MIGRATION_STATUS.md`；本文件下方的历史节保持原样，不再改写。

本快照使用以下六种验收状态。

| 状态 | 含义 |
|---|---|
| 未实现 | 没有代码 |
| 已实现 | 有代码/配置，逻辑完整，但未经编译 |
| 已编译 | 本版本产物真实存在，路径与哈希可查 |
| 已通过设备测试 | 在 `$SERIAL` 真机上运行并留有日志/实拍证据 |
| 已完成验收 | 设备测试通过且功能符合验收标准，有日志+截图 |
| 存在阻塞 | 缺少本机无法获得的前置条件，已写明是什么 |

最后更新：2026-12-20（H-158/A-27：`7b4ac9a` Phase 8C 硬件 `metal=1` iOS 26.6.2 桌面真机实拍与防卡死修复 6,580 帧 0 故障、`haptic_check seq 3` Level B 物理震动 3 下 PASS、`uefi-loader` 补齐 `acoustic-id=8023`、`metal=2` 60 FPS 黑屏定位与 `949 KB` FDT 导出；此前 H-157/A-26 UFS 交接与软件桌面、H-156/A-25、H-155/A-24；真机仅 RAM，未刷写）｜ 基线：`hakios-xnu-kernel@f6255b62` + 82 补丁（`kernel-0001..0004, 0006..0083`，`0005` 已并入上游）、`xnu-opencore@4a434f8` + 8 补丁（`opencore-0001..0008`）、提供的 `xnu-uefi@v0.8.0 (34f62f9b)` + `uefi/patches/0001..0002` + `boot/uefi-loader/haotian-multicore.patch`

---

## 0. 当前全局结论

1. **Phase 1 真机闭环已通过（H-93）**：
   - 真机完整跑通 `OpenDuet` → `loader.efi`（`PLATFORM HAOTIAN`、`1440×3200@0xFC800000`、8 核枚举）→ XNU 12377 (`console_scale=2` 16×32 大字可读) → PID 1 `OpenLaunchd` (`OC: OpenCore HakiOS 0.7.5`) → `startup.sh` → `#` 交互式 Shell；`recount` 小核越界修复（已并入上游 `0bec4f51`）与 `kernel-0006`（无串口 Panic 双重影修复）均获真机实证。
2. **Phase 2 五大核心子系统与硬件 RTC 已在真机全部验证通过（H-94..H-110, H-117, H-118），并已完成代码安全加固与主机单测全绿修复（H-113, H-114）**：
   - **8 核 SMP（`cpus=8`，H-94）**：6×Oryon-M + 2×Oryon-L (`Aff2=1`) 全部拉起，真机实证 `hw.ncpu: 8`、`8 processors running`。
   - **SPMI v7、PMIC 按键与 RTC（`buttons-pmic` / `rtc`，H-95..H-97, H-118）**：SM8750 v7 仲裁器（`0x70020000`, 896 通道）定位 ch501 (PMK8550 PON) / ch618 (PM8550 GPIO6)，三键按下/松开均有记录，1256 次读 0 失败；PMK8550 RTC (`0x6100`, ch51) 正常读通。
   - **CPU 调频（`cpufreq-scmi`，H-100..H-101）**：`cpucp-v2` 双字门铃（`scmi_perf_doorbell=2`）实测 SCMI 4.0、2 调频域（sustained `3.53 GHz @ L17` / `4.09 GHz @ L15`），抬档后启动时间由 ~35 s 缩短至 **5.44–7.33 s**。
   - **温控（`thermal`，H-102..H-105, H-117）**：四路 TSENS 35–40 °C 稳态读数成立，且已在 **H-117** 真机实证连续 6 级降档（`89.9 °C → 65.7 °C`）。
   - **MIPI DCS 硬件背光（`backlight`，H-106..H-110, H-113, H-114）**：DSI 控制器 2.9 (`0x20090000`, `ctrl 0x1f5`) 写 `0x51`（2 字节 MSB-first, 15..16383）后屏幕实际变亮，`dispcc` 扩至 `0x10000` 并恢复 `CFG_GDSCR (+4)` 保护后真机零警告通过。
3. **Phase 3 触控（`Synaptics S3910VA0A0-15.20`）已在真机完成验收（H-112, H-115..H-117）**：
   - 实时 `/sys/firmware/fdt` `boards.py compare` **33 项一致、0 差异**；攻克 `tlmm.h` `EGPIO_APPS (BIT 12)`、`SYNA_MAX_PAYLOAD = 4096` 与 HBP→LBP 切换，真机实测 3 指并发 559 帧 `0x11` 报告 0 帧错、`"touch-synaptics"` 已写入 `board.dts`。
4. **Phase 4 UFS 4.0 存储只读唤醒与 GPT 分区识别已在真机完成验收（H-129..H-132，零闪存写入）**：
   - 查明 ABL `UFSDxe` 退出前对 `WLUN 0xD0` 下发 `START STOP UNIT (PC=3 = UFS-PowerDown)`（`abl_upiu=62d00001 ... 1b 30`）；经 RPMh 8 路电源轨 + SM8750 Pin 215 `UFS_RESET` (`0x0f1e2004/0x0f1e3000`) 脉冲 + `HCE` + `DME_LINKSTARTUP` (`7.89 ms`) + `NOP_OUT` (`360 µs`) + `fDeviceInit` (`polls=2`)，在 `< 4 GiB` DMA（`apps-smmu CB0 M=0`）上一次读通三星 **`SAMSUNG KLUFG4NHHB-F0G1` rev `1700`**、容量 **`128,635,904 × 4096 B`（490 GiB）** 及 LUN 0 `"EFI PART"` 64 项真实 GPT 分区表（`switch/ssd/dbg/bk01/secinfo/bk03/bk04/keystore...`）。
5. **Phase 5 Adreno 830 (Gen8) GPU 全 12 步内核闭环已在真机完成验收（H-119..H-128）**：
   - 真机跑通 CX GDSC → KGSL-SMMU CB2/CB0 → GMU CM3 → HFI v2.7.1 + START/DCVS → `OOB_GPU` GX 3D 核唤醒 → SQE/AQE `CP_INIT` → TrustZone PAS 13 本机 `gen80000_zap.mbn` 认证 (`0x9b09a000`, `17.1 ms`) → `CP_SET_PROTECTED_MODE(0)` (`8 µs`) → 非安全态 `CP_MEM_WRITE 0xcafebabe` (`8 µs PASSED`)，与 Phase 1–4 同启稳态 **`39.2 °C`** 进 `#` Shell。
6. **Phase 6 线性马达（`CS40L26A-A1`）与蓝牙 6.0（`FastConnect 7900 / WCN7861` → Darwin `BoardBluetooth`）均已在真机完成验收（H-133..H-141）**：
   - 双 `CS35L43-A1` 功放 `@0x40/@0x42` 识别通过（H-133）；`CS40L26A-A1` 线性马达经 SPMI v7 写通道实证 130 Hz / 200 ms 无破音共振振动与软关断（H-134..H-137）；
   - **`FastConnect 7900 / WCN7861` 蓝牙 6.0 全栈闭环验收（H-138..H-141）**：实证 `PMK8550 GPIO3 (0x0ba)` 32.768 kHz `sleep_clk` + `gpio18/19 func 1` + AOSS QMP `4/4 wlan_pdc (s5f)` + 8 路 HPM → `SE_UART_MANUAL_RFR (0x2ac)` 切 **8 Mbps** → 装载 `brhperifw20.tlv` / `brhperinv20.bin` / `tmel_peach_20.elf` → `ACTIVATE BT` → 装载 `brhbtfw20.tlv` / `brhbtnv20.bin` → `HCI_Reset` → **`patch 0x6d50→0x80ab`, `hci=14/lmp=14 (BT 6.0) mfr=0x1d`, `BD_ADDR 02:87:50:15:00:01`** → **正式注册 Darwin `BoardBluetooth`（IOKit `"bluetooth"` + `/dev/btwake` + Skywalk `com.apple.uart.sk.bluetooth`）**！
7. **Phase 7A ARM64e 原生硬件 PAC (`HAS_STD_PAC`) 已在真机 8 核 Oryon 一次验收通过（H-142）**：
   - `patches/kernel-0037` 修复核 0 直接引导 `secondary_cpu_entry` 次核 PAC 密钥交接与 `XNU_ARCH=arm64e` 构建参数；真机实拍 `Mach-O 64-bit arm64e` 内核拉起全部 8 核 Oryon（`8 processors running`），独立 `CPU_SUBTYPE_ARM64E` 程序 `/sbin/pac_check` 两轮均通过 `pacia/autia+blraa`、`pacib/pacda/pacdb+pacga`、`4020 rounds key stability`（每进程独立随机 IA/IB 密钥）及 `bent_return` 篡改签名返回地址触发 **`SIGBUS (sig=10)`** 硬件击杀，与 Phase 2–6 全驱动（含 WCN7861 8 Mbps `BoardBluetooth`）并发稳态 **`32.3 °C`** 进 `#`！
8. **Phase 7B Adreno 830 `BoardGPU` (`HakiosGPU`) IOKit 服务与用户态 `arm64e` 提交已在真机一次验收通过（H-143）**：
   - `patches/kernel-0038` + `tools/gpu_check.c`：`adreno8=13` 将 Step 12 非安全态直连环（8192 dw）与 KGSL-SMMU CB0（1024 页动态 39-bit 页表池 + 脏页刷 cache + `TLBIASID/TLBSYNC`）晋升为常驻 IOKit `HakiosGPU` 服务并路由全部 17 个 `hakios_gpu_*` 钩子；独立 `arm64e` `/sbin/gpu_check` 真机一次全过 5 项测试（`GET_PARAM`、CB0 动态映射、4× `CP_MEM_WRITE` IB 提交/栅栏等待/DRAM 读回、16 轮连续提交压测 `subs=17 total=117us` 平均 ~6.9 µs/次、`GEM_CLOSE` TLB 解映射），与 `pac_check` + 8 核全栈并发稳态 **`33.0 °C`** 进 `#`！
9. **Phase 7C Step 1 Adreno 830 原生 1440×3200 硬件渲染直出小米 15 Pro OLED 屏幕已在真机一次验收通过（H-144）**：
   - `tools/gpu_render.c`（`/sbin/gpu_render`, `43629a1`, CI `47806333055`）：100% 由 Adreno 830 `RB_A2D` / `GRAS_A2D (0x8500)` / `RB_CCU_CACHE_CNTL (0x88e5=0x087009F0)` + `CP_BLIT` 硬件渲染原生 `1440×3200` `18 MiB` BGRA8888 画面，CPU 预毒化 `0x11223344` 后 **`DRAM VERIFY: PASS 11/11`**，经 `kHakiosShow` 实时播放 90 帧动画并定格硬件遥测画面：**`FRAMES: 91  TOTAL: 370287 US`**、**`AVG GPU: 4069 US/FRAME`**（约 **245.7 FPS** 原生 2K+ 硬件渲染速率）、**`RB A2D + CB0 SMMU + KSHOW OK`**！
10. **Phase 7C Step 2A Adreno 830 活体 GMU 动态 DCVS 调频（`160..832 MHz`）与 Oryon `ISAR2` PAC 上报已在真机一次验收通过（H-145）**：
    - `patches/kernel-0039..0040`（`c8eaee1`, CI `47812686305`）：`commpage.c` 补齐 `ID_AA64ISAR1.APA/ISAR2.APA3`（真机实测 `FEAT_PAuth/PAuth2/FPAC = 1`）；Adreno 830 活体 GMU HFI msg `30` 动态 DCVS 调频器真机实拍 **`DCVS: 160->342 MHZ (1 VOTES)`**、**`LIVE GPU CLOCK: 342 MHZ`**、**`GPU: 4077 -> 1911 US/F`（`523.3 FPS`）**、**`SPEEDUP: 2.1X`**（实测 `2.133×` vs 频率比 `2.1375×` 达 **99.8% 线性缩放**）！
11. **Phase 7C Step 2B Adreno 830 GMU HWSCHED + `SCM_MP_ASSIGN` 安全 CB3 + 双硬件环 `RB0`/`RB1` 抢占已在真机完成验收（H-146）**：
    - `patches/kernel-0041`（`1f39e93`, CI `47826734200`）+ `tools/gpu_render.c`：`adreno8=14 adreno8_preempt=1` 在 GMU CM3 释放复位前建立 HWSCHED 17-header HFI 表 + VRB/Trace；经 `HFI MEM_ALLOC (msg 20)` + `SCM_MP_ASSIGN` 将 `32.875 MiB` 安全抢占记录移交至 `CB3 / SID 2`（`0xf0000000`, `23 pt`, `163 data regs`, `s2cr2=0x303 fsr=0`）；完成 `13 MEM_ALLOCs` + `HWSCHED START ACKed` + `powerup_list` (`ifpc=81 pre=26 dyn=60`) + `RAW131 CP_INIT` + `PAS 13 ZAP (16.98 ms)` + `RAW131 post-ZAP 0x600dc0de` + 双硬件上下文注册（`RB0 id=1 prio=0` / `RB1 id=2 prio=1`）及双环冒烟；用户态 `arm64e` `/sbin/gpu_render` 真机实拍 **`HWSCHED PREEMPT: PASS`**、**`RB0 6645US < RB1 34915US OK`（`5.25×` 硬件抢占胜出，RB1 在途期间 RB0 完成抢占且双环 DRAM 像素/marker 全验）**、**`DCVS: 160->342 MHZ (1 VOTES)`**、**`GPU: 4080->1912 US (2.1X)`**、**`HWSCHED RB0+RB1 + CB3 + DCVS OK`**！
12. **Phase 8A/8B/8C 与上游 `f6255b62` 同步 + 全仓系统性代码审计修复已完成（本地全项单测通过，CI 验证中）**：
    - **上游同步（D-14）**：`upstream.lock` 与 `.github/workflows/kernel-macos.yml` 升级至 `oosexgang/hakios-xnu-kernel@f6255b62`；移除已并入上游的 `kernel-0005`（`recount`），54 个补丁无冲突变基并保留上游 `buf_map_range`/`ArcturusDevice`/`inj26.sh` (`inject_shader_hud.m` + `cb_barrier.c`) 改进。
    - **系统性修复（`patches/kernel-0056` + `opencore-0004/0005/0007` + `tools/` + `scripts/`）**：修复 `pack-darwin26-boot.sh` 内置 `var.skel` 目录倒置（`/private/var/mobile` 落后于子目录导致截断）、`init/init.c` `failed[64]` 悬垂栈指针与 `=0` 参数解析、`tools/mkxpc.c` 启动日志路径冲突/截断与 `bplist00`/XML1 边界问题、`adreno_gen8.c`/`BoardGPU.cpp`/`ufs.c`/`bt_uart.c`/`synaptics.c`/`cs35l43.c`/`scmi_perf.c` 电源/内存/超时与 `loader_return` 停机钩子、`tools/gpu_render.c` 双环无重叠验证及全部打包/采集脚本健壮性问题。

---

## 1. 基础设施与知识体系

| 项 | 状态 | 证据 / 文件 |
|---|---|---|
| 真机硬件档案与 FDT 取证 | 已完成验收 | [`HARDWARE_MATRIX.md`](HARDWARE_MATRIX.md)、[`docs/HARDWARE_PROFILE.md`](docs/HARDWARE_PROFILE.md)（H-01..H-17, H-88） |
| 驱动审计矩阵与安全前置条件 | 已实现 | [`DRIVER_AUDIT.md`](DRIVER_AUDIT.md) |
| 证据总台账与研究/决策记录 | 已实现 | [`EVIDENCE_LEDGER.md`](EVIDENCE_LEDGER.md)、[`RESEARCH_LOG.md`](RESEARCH_LOG.md)、[`DECISIONS.md`](DECISIONS.md)（含 D-13, D-14） |
| 设备包 `board.dts` + `soc.dtsi`（含 `tlmm=0x0f100000` 与 SM8750 `qup1_se0` 时钟修正） | 已完成验收 | `boards.py check` 通过；实时真机 FDT `compare` **33 项一致、0 差异**（H-86, H-112） |
| 顺序补丁栈（75 内核 + 7 引导） | **已实现并已由 macOS CI 真实验证（A-10/A-11/A-12）** | `scripts/apply-patches.sh --check` 顺序校验全绿；基线 `hakios-xnu-kernel@f6255b62` + `kernel-0001..0004, 0006..0076`、`opencore-0001..0007`；`init_test` 1910 项 + `ufs_driver_test`/`adreno_driver_test`/`touch_synaptics_test`/`scmi_perf_test`/`mkxpc HOST_TEST` 全绿 |
| GitHub Actions `check.yml` + `kernel-macos.yml`（默认 `arm64e` + QEMU `cortex-a710` 双核 PAC 门禁 + `darwin26-arm64e/`） | 已实现 | 自动打齐全部 75+7 补丁并运行 `mkxpc HOST_TEST`，产出 `arm64e` `kernel` + `loader.efi` + `OpenDuet.bin` + `launchd` + `pac_check`/`gpu_check`/`gpu_render`/`haptic_check` + `root.img` + 完整 `darwin26-arm64e/` 用户态 |
| 笔记本拉包脚本 & Phase 8 Darwin 26 打包脚本 | 已实现 | [`scripts/fetch-ci-and-pack.sh`](scripts/fetch-ci-and-pack.sh)（严格校验 `SHA256SUMS` 并保留 CI 测试工具与固件）与 [`scripts/pack-darwin26-boot.sh`](scripts/pack-darwin26-boot.sh)（含 H-84/H-85、LF `0100755` manifest、64 MiB 红线、`var.skel` 校验与 `--metal` 模式） |

---

## 2. 启动链

| 项 | 状态 | 说明 |
|---|---|---|
| 手机侧只读 dump | 已完成验收 | 固件 1138 文件、stock DTB、AVB footer、分区表（H-23） |
| ABL 引导 `OpenDuet` | **已通过设备测试** | Header v2/v4 均被接受；真机四色条纹全亮（H-35, H-47, H-70） |
| `loader.efi` 真机识别板级、8 核枚举与 `arm64e` PAC 签名 | **已完成验收** | 真机屏幕实拍 `PLATFORM HAOTIAN`、`1440×3200@FC800000`、`0..500 10000 10100`、`__DATA,__pac_keys` + `secondary_cpu_entry` 8 核同步（H-79, H-81, H-142） |
| XNU 内核真机早期初始化 + `console_scale=2` | **已通过设备测试** | 真机 16×32 字体跑过 VM、Edge 调度器、安全策略至 `GenericARMPE::start`（H-82, H-91） |
| XNU → PID 1 `OpenLaunchd` Shell（QEMU `cortex-a710` 双核 `arm64e`） | **已完成验收** | `47826734200` 完整跑通 2 核 `arm64e` + 两轮 `/sbin/pac_check` 至 `#` 提示符（H-90, H-142..H-146） |
| **XNU → PID 1 `OpenLaunchd` Shell（真机）** | **已完成验收（H-93, H-142..H-146）** | 真机在 `arm64e` 8 核内核下跑出 PID 1 `launchd`、`/sbin/pac_check` 4 项全过、`/sbin/gpu_check` 5 项全过、`/sbin/gpu_render` 1440×3200 OLED 硬件渲染 + GMU 动态 DCVS + HWSCHED RB0/RB1 硬件抢占验收 |

---

## 3. 内核子系统与硬件功能状态

| 子系统 | 状态 | 当前情况与下一步准入条件 |
|---|---|---|
| CPU 单核 (`cpus=1`) + 内存 + GICv3 + Timer | **已通过设备测试（H-93）** | 真机 `#` Shell 下 `hw.ncpu: 1`、`memory 7935 MB`；单核闭环完成 |
| SMP 8 核 (`cpus=8`, Oryon 6+2) | **已完成验收（H-94, H-142）** | 真机 `processors 8`、`hw.ncpu: 8`、`8 processors running`；`kernel-0003` (`Aff2=1`) + `kernel-0037` (`arm64e` 次核 PAC 同步) 均成立 |
| **ARM64e 原生硬件 PAC (`HAS_STD_PAC` + `ISAR2.APA3`)** | **已完成验收（H-142, H-145）** | `patches/kernel-0037, 0039` + `tools/pac_check.c`：真机 8 核 `arm64e` 内核 + `commpage` 补齐 `ISAR1.APA/ISAR2.APA3` + 独立 `CPU_SUBTYPE_ARM64E` `/sbin/pac_check` 两轮全过（`bent_return` 触发 `SIGBUS (sig=10)` 硬件击杀） |
| 显示（GOP 帧缓冲 + `console_scale=2` + `kHakiosShow` + `metal=1/2`） | **基础呈现已完成验收（H-91, H-144, H-145）；`metal=2` 已实现待真机验证** | `1440×3200@32bpp`（BGRA8888）；`patches/kernel-0045` 保留 `metal=1` (`HakiosMetal`) 并新增 `metal=2` 发布 `AnnibaleMetal` / `AnnibaleMetalDevice` |
| DCS 硬件背光 (`backlight`) | **已通过设备测试（H-110, H-114）** | `backlight=2` 写 `0x51` 后屏幕实际变亮：DSI 控制器 2.9 / `ctrl 0x1f5` / `status 0`；面板 15..16383、2 字节 MSB first |
| 按键 (`buttons-pmic`) & RTC (`spmi`) | **按键与 RTC 均已完成验收（H-95..H-97, H-118）** | v7 仲裁器 896 通道；PON ch501 / GPIO6 ch618（1256 读 0 失败）；PMK8550 RTC (`0x6100`, ch51, type `0x7`) 真机实证读通 |
| 温控 (`thermal`) & DDR 带宽探查 (`ddr-rpmh`) | **thermal 已完成验收（H-102/H-104/H-117）**；`ddr-rpmh` 未验 | `thermal=1` 四路 TSENS 稳态；`thermal=2` 实证连续 6 级降档（`89.9→65.7 °C`）并已接入 GPU DCVS 温控限频 |
| CPU 调频 (`cpufreq-scmi`) | **已通过设备测试（H-100/H-101）** | `scmi_perf_doorbell=2` 双字门铃；协议 4.0、2 域；`scmi_perf=2` 抬档后启动 35 s → 5.44–7.3 s |
| 触摸屏 (**Synaptics S3910P**, `synaptics,tcm-spi`) | **已完成验收（H-115..H-117）** | `qup1_se0` (`0xa80000`, `gpio32..35` + `TLMM BIT 12 EGPIO_APPS`) Mode-0 GPIO SPI 实测 `S3910VA0A0-15.20` (`build 4432581`), HBP→LBP (`1439x3199`, 10 指), 3 指并发坐标 559 帧 0 错、`54.9 °C`；`"touch-synaptics"` 已写入 `board.dts` |
| **UFS 4.0 存储（只读唤醒 + `/dev/ufs_darwin` 原生块设备）** | **只读唤醒与 GPT 已完成验收（H-129..H-132）；Phase 8A `ufs_probe=4` 块设备与 `0xBD000000` DMA 已实现（主机 52 项单测全绿，待真机验证）** | `patches/kernel-0017..0027, 0042, 0044`：从 ABL `UFS-PowerDown` 唤醒读通三星 `KLUFG4NHHB-F0G1` 490 GiB + 64 分区 GPT；Phase 8A 活体 DMA 迁至 `0xBD000000` 避开 64 MiB 载荷窗、4 KiB 整块直读免 bounce `memcpy`、`ufs_serve` 补 `buf_map` 回退、`!FAKEKERNEL_H` 隔离裸机探测 |
| USB (DWC3 + PMIC eUSB2 repeater) | **已编译 / 主机自测通过 / H-147 真机只读取证（USB 枚举未验收）** | `opencore-0008` 在 OpenDuet 实现 SPMI v7 → PMIH010x eUSB2 中继器 → M31 eUSB2 PHY → DWC3 设备模式 (USB2 HS) → `HAKIOS_USB_DEVICE_GUID` 协议；`docs/USB_DEVICE_STACK.md`；H-147 只读核对真机 DTB/iomem/sysfs（全部硬件常量一致，发现并修复 `qcom,param-override-seq` 容量缺陷），**未启动 HakiOS、未验证 USB 枚举** |
| **GPU (`Adreno 830` / Gen8 + `HakiosGPU` / `AnnibaleGPU` + OLED 渲染 + GMU DCVS + HWSCHED RB0/RB1 抢占)** | **Steps 1–14 + OLED 渲染 + GMU DCVS + HWSCHED 双环抢占已完成验收（H-119..H-128, H-143..H-146）；Phase 8C `AnnibaleGPU`/`metal=2` 兼容层已实现待真机验证** | `patches/kernel-0009..0016, 0038, 0040..0041, 0045`：`HakiosGPU` + OLED 渲染 + GMU DCVS + HWSCHED RB0/RB1 抢占真机全通；`kernel-0045` 补齐 `GPU_ID=830`、`GMEM_BASE=0x04000000`、`AnnibaleGPU` (`IOGPU`) 别名、24B `annibale_gem_new` (`handle+iova`) 与 `type==1` RunningBoard 客户端 |
| 扬声器 (`CS35L43`×2) / 马达 (`CS40L26A`) / **蓝牙 6.0 (`FastConnect 7900 / WCN7861`)** | **立体声双扬声器外放（H-164）、Level C 线性马达震动（H-162/H-164）与蓝牙 6.0 (`BoardBluetooth`，H-138..H-141) 均已完成真机验收** | `patches/kernel-0028..0036, 0085, 0088`：UFS LUN 4 只读加载 SM8750 LPASS ADSP (`460 ms READY`) + AudioReach `SG_PLAY/SG_SPEAKER` + Secondary MI2S (`GPIO121..124`) + 双 `CS35L43-A1` (`@0x40/@0x42`, `PLL LOCKED`, `guard.c` 保护) 接入 `/dev/hakios-audio`，与同总线 `CS40L26A-A1` (`114 taps, 18 vibrations`) 并发零冲突；蓝牙 6.0 8 Mbps 注册 Darwin `BoardBluetooth` |
| Wi-Fi (`FastConnect 7900 / WCN7861` PCIe `0x110e`) | 已有扫描反馈，DHCP 与联网待真机复测 | 0089、0092、0093 及 ath12k 发送路径，见 [Wi-Fi 复测](docs/WIFI_BRINGUP.md) |
| **iOS 26 (`23G90`) `arm64e` 桌面用户态 (`sda35` + `darwin26-arm64e/`)** | **已通过真机测试（H-157：`metal=0` 桌面用户态运行；GPU 加速桌面待测）** | `patches/kernel-0042..0045` + `uefi/patches/0002`（UFS 交接）+ XNUP `identity` + `.github/workflows/kernel-macos.yml` (`darwin26-arm64e/` 完整 dylib/工具链) + `scripts/pack-darwin26-boot.sh`；真机 RAM：sda35 APFS 只读挂载、`init 40 checks 0 failed`、`backboardd`/`PosterBoard`/`SpringBoard`、`fps 137.9`、触控上报、ADB `UEFI000001` 在线 |

---

## 4. 下一步操作清单（立即可执行）

1. **Phase 8 真机实测（`sda35` iOS 26.6.2 `23G90` → SpringBoard 桌面）**：
   - **已完成（H-157 / A-26，仅 RAM）**：`uefi/patches/0002` 让提供 OpenDuet 带载荷不初始化 UFS；Phase 8 载荷 + XNUP `identity`（本地 IPSW DeviceTree 生成）经 `boot-p8-adb.img` → `adb push` → `adb shell start` 启动 `metal=0` 软件桌面（SpringBoard/backboardd/PosterBoard 运行、`fps 30–60`、触控上报、ADB `UEFI000001` 在线）。
   - **待续**：以 `scripts/pack-darwin26-boot.sh --metal 1/2 --fw-dir ... --gpu2-dir ... [--air-dylib ...]` 验证 `HakiosMetal`/`AnnibaleGPU` 硬件加速 SpringBoard 桌面（需先取 `gpu2-metal`/`annibale-metal` CI artifact 与固件）。
2. **可选外设补完（按需并行）**：
   - Wi-Fi (`FastConnect 7900 / WCN7861` PCIe `0x110e`) PCIe RC + MHI + `ath12k`；双 `CS35L43-A1` ADSP/LPAIF 出声。


---

## 2026-12-16 修订（审计 + 视频 + 构建完整性；证据 A-00..A-09，无新增真机测试）

- 分支/基线：`haotian/phase1-shell-bringup` HEAD `2990efb`；`upstream.lock` kernel 上游 `common` 已移至 `e0a081ab`（BoardGPU/Arcturus 等 3 提交，待人工复核，不自动升级）；`k90-port` 参考同样前移。
- CI：最新成功 kernel 构建 `49694649749` = `6ee9ace`（`01:47Z`）；HEAD `2990efb`（仅改 pack 脚本）未触发 kernel；已在 `kernel-macos.yml` 补齐 paths（`scripts/*`、`tools/*`、`gpu2` 补丁）并加静态/后置门禁与 `build-manifest.json`。
- 视频 A-01（`IMG_3299.MOV`，对应 `6ee9ace` 构建，boot-args `metal=1 cs35l43=5 fb_console_keep=1`）：
  - 已证：`cs40l26: LIVE Darwin haptics active`、`AHSFirmwareReadyNotifier registered`、`/dev/hakios-haptic` 存在；UFS/Adreno/背光/SCMI/thermal 启动日志正常；全程无 panic。
  - 阻塞：gpu2-metal `heap texture 122x122 ... OutOfMemory(Heap)`（SpringBoard）；SpringBoard 被反复线程采样（无响应）；mobileactivationd `signal 5`（旧包 `libhakios-mad` 注入，`d5c95ff` 已停注）；音频 HAL 对象多项属性（`srnd` 等）缺失；**无**任何用户态打开 `/dev/hakios-haptic` 或 `the actuator plays:` 日志（内核服务已启动；无用户态/HAL I/O 证据，断点待 kernel-0073 日志定位，见 HAPTICS_BRINGUP.md）。
  - 视频以 `--extra-args "fb_console_keep=1"` 录制：`show()` 不呈现任何用户态帧，面板全程只有内核文本控制台（不是 console 覆盖 UI；机制与 A/B 复测见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`），不能据此验证桌面外观、触控、外放、电池、Wi-Fi 等。
- 状态更正：
  - 震动：**未完成验收**（内核就绪，用户态无 I/O；见 `docs/HAPTICS_BRINGUP.md`；新增 `kernel-0073` 诊断日志）。
  - 双扬声器外放 / 自动亮度 / 电池状态 / 充电 / Wi-Fi / 基带：**未实现/未接线**（见 `docs/*_BRINGUP.md`）。
  - 蓝牙：历史验收 H-138..H-141 有效，但 pack 默认 boot-args 无 `bt=2 bt_peri=1` → 默认镜像不启用，存在回归风险（`docs/REGRESSION_MATRIX.md`）。
  - `metal=2`/`AnnibaleGPU`、`ufs_probe=4` 块设备：仍为"已实现待真机复验"。
- 新增文档：`docs/HAOTIAN_FULL_PORT_AUDIT.md`、`DIAGNOSTIC_VIDEO_ANALYSIS.md`、`HAPTICS_BRINGUP.md`、`BUILD_INTEGRITY.md`、`REGRESSION_MATRIX.md`、`AUDIO_BRINGUP.md`、`ALS_BRINGUP.md`、`BATTERY_CHARGING_BRINGUP.md`、`WIFI_BRINGUP.md`、`MODEM_BRINGUP.md`、`FINAL_HAOTIAN_PORT_REPORT.md`。

---

## 2026-12-16 CI 验证补充（A-10）

- `kernel` run **`49750434097`**（macos-15，`7ccd995`，08:14:36Z–08:21:22Z）**全部步骤 success**：72+7 补丁应用、`--static` 门禁、XNU arm64e 构建、loader、OpenDuet/OpenLaunchd/QEMU `cortex-a710` 冒烟、manifest 生成、`--built` 门禁、artifact 上传（含 `out-artifacts/build-manifest.json`）。
- `check` run `49750434149` success（Linux 侧补丁、静态门禁、shellcheck、boards.py、loader.efi 验证均通过）。
- 失败→修正记录：`49746352817`/`49747012846`/`49748674782` 均卡在新增的 `--built` 门禁（`S3910` 仅注释出现；`OpenDuet.bin` 实为扁平 `ARMd` 镜像非 PE），修正后一次通过。
- 新产物 `haotian-kernel-7ccd995…`（`16976053988`，8,446,272 B）manifest：`kernel=eec5efd1…`、`loader=fa280676…`、`opencore=f7c1d1f4…`、`launchd=7a98ad7d…`、`root=2cb30ca0…`；`HakiosAudio=6d6c6e29…` 已含 `kernel-0073` 诊断字符串；本地对下载产物复跑 `--built` PASS。
- 下一步（Phase A 仍未完成，需真机）：修 gpu2-metal heap OOM/SpringBoard 卡顿；用新 `HakiosAudio` 日志判定触觉断点；恢复蓝牙默认参数。

## 2026-12-16 Round-2（多 Agent 审计/修复，A-11）
- 7 个并行只读子 Agent + 6 个 worktree 修复分支 + 独立复核（PASS WITH FIXES）；合并后提交 `cd4be9b`，文档修正 `35feedb`。
- 新增 `kernel-0074`（CS40L26 tap 诊断日志）、`kernel-0075`（Actuator/Speaker fd 重试）；补丁栈 **74 内核 + 7 opencore**。门禁加固；`pack-darwin26-boot.sh` 在 `--fw-dir` 含 5 个 WCN7861 固件时自动 `bt=2 bt_peri=1`（`--bt/--no-bt`）；`fetch-ci-and-pack.sh` 将 `fw-bt` 合并进 `/fw`。
- CI：`kernel` run **`49760150013`**（`35feedb`）success（74 补丁编译、`--built` 门禁、artifact `16981771782`）；`check` run `49760150048` success。产物 `kernel=14a18722…`、`HakiosAudio=8642700d…`、manifest `1f054ea5…`；内核含 `cs40l26: tap write failed (dur=%u mbox=%u)`。
- 文档更正：`ALS_BRINGUP.md`/`MODEM_BRINGUP.md` 重写（上游 ALS 链路已存在；mpss.c 为 SM7325 专用）；触觉断点最可能是无事件（用户态帧未呈现 + gpu2 堆拒绝/SpringBoard 被采样；因果未证）。真机验收状态未变。

---

## 2026-12-16 A-12 轮次：桌面稳定性、触觉事件与震动闭环（多 Agent：GPU 堆诊断 / 帧缓冲控制台 / 触觉工具与驱动可见性 / boot.img 指纹）

- 执行方式：5 个独立子 Agent（Round-1 只读：`a12-gpu` / `a12-fb` / `a12-haptics` / `a12-build` / `a12-verifier`；Round-2 修复：`a12-gpu-r2` / `a12-fb-r2` / `a12-haptics-r2` / `a12-build-r2` 在独立 worktree `wt/a12-*`；Round-3 复核：`a12-verifier-r2`），协调者合并提交 `b320351`（gpu）→`135432f`（haptics）→`55c3128`（build）→`56b7c28`（fb）→`0953915`（verifier 文档修正）。基线 `9c188c8` 与 A-11 全部成果保留。证据编号 **A-12**（`EVIDENCE_LEDGER.md` A-12.1–A-12.8）；**本轮无真机测试、无 H-147**。

- 结论与状态（均未真机验收）：
  - **gpu2-metal 堆拒绝（已定位，机制更正）**：131,072 B 是客户端（SpringBoard/CoreAnimation）传给 `newHeapWithDescriptor:` 的 `MTLHeapDescriptor.size`（=2×65,536），不是 `BoardGPU.cpp`/内核的 128 KiB 上限；`heapTextureSizeAndAlignWithDescriptor:` 与分配器同用 `heap_plan` → 同答 69,632 B @4,096（无不一致，**未创建 0004**）；122×122 BGRA8 纹理第二块放不下（61,440 < 69,632）→ `OutOfMemory(Heap)`；dada 前端在拒绝日志后已回退为独立纹理，是否成功视频未记录；与 SpringBoard 被采样的因果未证。新增 `patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch`（纯诊断：拒绝字段/前 8 次建堆/兜底 ok-failed 计数），`build-gpu2-metal.sh` 套用，`gpu2-metal-macos.yml` 增 `patches/gpu2/*.patch` 触发。**编译已通过（A-12.1）**：`gpu2-metal` run `49941828204`（HEAD `6c47f39`，2026-12-17T00:38:32Z）success，artifact `17066535929` 中 `HakiosMetal`（sha256 `5c9c2c14…`，19,437,968 B）含 0003 全部诊断格式串；早期 `49772375184`/`49776048019` 系 runner 容量被取消（非代码）。**仍未上机**。
  - **帧缓冲控制台与 SpringBoard（已确认关系，不再误判）**：`fb_console_keep` 默认 0；`pack-darwin26-boot.sh` 默认 CMDLINE 不含该参数，视频的 `fb_console_keep=1` 是录制者经 `--extra-args` 追加；`keep=1` 时 `show()` 跳过绘制/拷贝/翻转（仍 ack swap），`keep=0` 在首帧/首次 show 即释放控制台（`kPEReleaseScreen`→`gc_enable(FALSE)`→非串口 `disableConsoleOutput`），控制台**不会**覆盖已呈现的 SpringBoard。视频 swap 复核：#1200@120 s、#4000@180 s、#4900@195 s（约 47–60/s），证明 SpringBoard/backboardd 一直在渲染提交，但被 keep=1 抑制呈现；交互性未测。新增打包选项 `--fb-console-keep 0|1`（默认 0）。**待真机**：默认 keep=0 重打包做 A/B（协议见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3）。
  - **触觉**：接口 `/dev/hakios-haptic` 0666 只写、S16 mono LE 48 kHz、peak>64 激活、单次 32 ms 写入=一次 tap；新增 `tools/haptic_check.c`（`tap`/`hold [MS]`/`seq [N]`，≤5 脉冲/≤3 s，只用现有接口）；新增 `patches/kernel-0076-haptics-driver-error-visibility.patch`（buzz 失败日志、`cs40_haptic_open/write` 死驱动返回 ENXIO、0<peak≤64 一次性日志、HAL 写失败日志）；`kernel-macos.yml` 构建/签名/打包/上传 `haptic_check`；`pack-darwin26-boot.sh` 装入 Darwin 树 `bin/haptic_check`、`fetch-ci-and-pack.sh` 回填 `/sbin/haptic_check`。系统级触觉仍**未验收**（无设备；下次按 `docs/HAPTICS_BRINGUP.md` §7.6.4/§7.7：先 `run /sbin/haptic_check`，再看桌面触觉日志）。
  - **boot.img 指纹（已实现）**：`scripts/pack_record.py` + `pack-darwin26-boot.sh` / `fetch-ci-and-pack.sh` / `boot-now.sh` 三处挂钩：打包完成即写 `<img>.sha256` 与 `<img>.build.json`（记录 boot sha256/bytes、kernel/loader/OpenDuet/launchd/root/identity 哈希、artifact manifest sha256/head/ci_run_id、repo head/clean、cmdline、pack-args）；打包前清理旧图并校验 manifest 哈希/head（`--allow-different-head`）；`boot-now.sh` 发送前校验记录；`verify-build-gates.sh` 新增 `--pack DIR` 门禁；`--static/--built` 增 0074/0076/haptic_check 断言；`check.yml` 增 selftest。
  - **补丁栈**：**75 内核 + 7 opencore = 82**（新增 `kernel-0076`；`0005` 空位保留；`0001..0004, 0006..0076`）。
  - **CI（真实运行，HEAD `0953915`）**：`check` run `49772376670` success（静态门禁 + `pack_record.py selftest` + shellcheck + loader）；`kernel` run **`49772375219`** success（75 补丁、XNU arm64e、`haptic_check`、QEMU 冒烟、`--built` 门禁、上传）；artifact `haotian-kernel-0953915…`（id `16987053813`，8,460,515 B，API digest `sha256:e683b5f4…`）已下载：manifest sha256 `30bde134…`、head `0953915…` clean、82 补丁；`kernel=71aa5e6f…`、`loader=fa280676…`、`OpenDuet=f7c1d1f4…`、`launchd=7a98ad7d…`、`root=a77c94d6…`、`HakiosAudio=ce2973f4…`、顶层 `haptic_check=7cd2384c…`（33,144 B，未签名）、`darwin26-arm64e/haptic_check=f36c325a…`（52,080 B，签名）；本地 `--built work/tmp/art4/x` **PASS**、`--pack` 夹具 **PASS**；HEAD `6c47f39` 的 `kernel` run `49776335958` 亦 success（artifact `16987868158`，manifest `c1e7b5bf…`，kernel `1cae9a4f…`）。`gpu2-metal` 早期 run 被 runner 容量取消，A-12.1 的 `49941828204` success（artifact `17066535929`）。

- 新增/更新文档：`docs/GPU_HEAP_BRINGUP.md`（新）、`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`（新）、`docs/HAPTICS_BRINGUP.md` §7（新）、`docs/BUILD_INTEGRITY.md`（A-12 章节）、`BUILDING.md`（A-12）、`EVIDENCE_LEDGER.md`（A-12.1–A-12.8）、`REGRESSION_MATRIX.md`（A-12 增量）、`FINAL_HAOTIAN_PORT_REPORT.md` §7、`DIAGNOSTIC_VIDEO_ANALYSIS.md`/`DRIVER_AUDIT.md`/`HAOTIAN_FULL_PORT_AUDIT.md`/`ALS_BRINGUP.md`/`RESEARCH_LOG.md`/`HARDWARE_MATRIX.md`/`README.md`（计数与口径更正）。

- 仍未完成（需真机/后续）：A/B 控制台真机复测与桌面可交互性（默认 keep=0）；0003 的 gpu2-metal macOS 构建与真机日志（`heap created` / `fallback ok|failed`）；`haptic_check` 真机运行（级别 B）与系统触觉（级别 C）验收；`boot.img` 实跑 macOS 打包落盘；蓝牙默认参数回归复核（本轮未改未测）；自动亮度/音频/电池充电/Wi-Fi/基带专项（自 A-11 起无变化）。

---

## 2026-12-17 A-12.1 轮次：真机验证准备与遗留收敛

- 执行方式：3 个独立子 Agent 并行（`a121-gpu`：wt/a121-gpu `384fe2b`；`a121-haptics`：wt/a121-haptics `f9d366e`；`a121-device`：wt/a121-device `99a059c`+`0535803`），合并前独立复核 `a121-verifier`（**PASS WITH FIXES，仅文档**）；协调者合并 `e6af4cc`/`a0183a7`/`50c4588` 并落地全部修正 `faff106`。证据编号 **A-12.1**（`EVIDENCE_LEDGER.md` A-12.1.1–A-12.1.7）。**无真机测试、无 H-147**。

- 结果：
  - **GPU 0003 已真实编译（A-12.1.2）**：`gpu2-metal` run `49941828204`（HEAD `6c47f39`，2026-12-17T00:29:49Z–00:38:32Z）**success**；artifact `17066535929`（11,823,933 B，zip sha256 `b5407cfd…`）；`HakiosMetal` 19,437,968 B sha256 `5c9c2c14…` 实测含 0003 全部格式串（`heap created #%d…`、`optimized=%d…`、`heap fallback ok/failed…`）。早期 `49772375184`/`49776048019` 为 runner 容量取消（非代码）。**未上机**。
  - **触觉文档/判读表（A-12.1.3）**：`docs/HAPTICS_BRINGUP.md` 清除 A-11 遗留口径；与 `FRAMEBUFFER_CONSOLE_BRINGUP.md` 统一；新增"写 PASS ≠ 物理振动 PASS"规则、H-147 判读表（Step 0 / L1–L6 / haptic_check 精确输出与退出码 / P1→P2→P3 单次顺序）、§7.7 状态；区分顶层 `haptic_check` `7cd2384c…`（33,144 B，未签名，`root.img:/sbin`）与 d26 `f36c325a…`（52,080 B，签名）。
  - **真机 runbook（A-12.1.4）**：新增 `docs/A12_1_DEVICE_TEST_RUNBOOK.md`（384 行）：基于最新 kernel run `49776335958`（HEAD `6c47f39`，artifact `16987868158`，manifest `c1e7b5bf…`，kernel `1cae9a4f…`）与 `pack_record/--pack` 夹具验证；含镜像/源码/artifact 绑定检查、仅 RAM `fastboot boot` 的安全步骤（禁止 flash/erase/分区写入）、10 步真机检查清单、触觉级别 B/C 记录模板（H-147/H-148 留空）、清理回滚。真实 macOS 打包产物 `boot.img*` 仍不存在。
  - **合并后 CI（A-12.1.6，HEAD `faff106`）**：`check` run `49946021676` success；`kernel` run **`49946021651`** success（00:56:26Z–01:03:50Z）；artifact `17067990808`（8,460,524 B，API digest `sha256:4ad2e3e8…`）已下载：manifest `e972796b…`、head `faff106` clean、82 补丁、kernel `1adb5b41…`、其余二进制与 `6c47f39` 一致；本地 `--built work/tmp/art6/x` **PASS**；最终证据提交 `6de88bb` 的 `check` run `49947388370` success。`pack-darwin26-boot.sh` 修正了 `--fb-console-keep` 帮助文本（原"above the Metal UI"改为"show() 跳过用户态绘制/翻转、非覆盖"），因此本 HEAD 触发新 kernel 构建。

- 下一步（仍需真机，按 `docs/A12_1_DEVICE_TEST_RUNBOOK.md`）：macOS 上按 A.3 打包并落 `boot.img.sha256`/`boot.img.build.json` → `pack_record.py verify` + `verify-build-gates.sh --pack` → 仅 RAM `fastboot boot` → 依次 A/B 桌面可见性、`haptic_check`（级别 B）、桌面触觉（级别 C）、冷启动；结果按 H-147 起记入 `EVIDENCE_LEDGER.md`。`docs/HAPTICS_BRINGUP.md` §7.6/§7.7 与 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3 为判读依据。

- **收尾复核（A-12.1.8，2026-12-17）**：HEAD `89f4c2e` 干净、75+7+3 补丁、`--static` / `--built work/tmp/art6/x` PASS、最新 `check` run `49947511419` success，无新 CI 漂移；设备仍未连接，**无 H-147**。已执行 D-18 要求的上游 diff 人工审阅：`common` `f6255b62→e0a081ab`、`k90-port` `aca29956→c8102945`（其余 same）；上游 3 提交为 mescal Weather 签名、Arcturus `CAMetalLayer` drawable 解卡与客户端 gating、BoardGPU `GPU_BUFFER_MAX` 4 GiB / hang blame / spare buffers，其中内核 GEM 上限**不同于** A-12 的 nativemetal Metal heap 根因。实测 75 个内核补丁在 `e0a081ab` 树上 **62 通过 / 13 拒绝**（首个 `kernel-0041`，H-146 真机验收项），故**维持 `upstream.lock` 与 workflow SHA 不变、不吸收上游**；另查明 schedule `check` run `49818071333`（`main` 分支 `4a961ba`）的两处失败属 `main` 独立问题，非本分支回归。详见 `DECISIONS.md` D-18 补充 / D-19、`docs/BUILD_INTEGRITY.md` §9、`EVIDENCE_LEDGER.md` A-12.1.8。落账提交 `a0c1419`（纯文档）的 `check` run `49948586214` success；文档-only 不触发 `kernel`，现行 kernel 产物仍为 `faff106` run `49946021651` / artifact `17067990808`。
- **A-12.2 产物收敛与真机准备（2026-12-17）**：在 `3947d63`（`check` `49948796852` success）上下载并实测核验独立双产物（Kernel `49946021651` / `17067990808` @ `faff106`，`--built` 全 8 段 PASS，kernel `1adb5b415ddf9d8f…`；GPU2 `49941828204` / `17066535929` @ `6c47f39`，`SHA256SUMS.txt` 4/4 OK + 0003 字符串 5/5 命中），确认两产物至当前 HEAD 均无代码变更；修正 `docs/A12_1_DEVICE_TEST_RUNBOOK.md` 陈旧基线引用并新增 `docs/A12_2_BUILD_AND_DEVICE_READINESS.md`；门禁（`apply-patches --check`、`--static`、`--built`、`pack_record.py selftest`、`shellcheck`）全 PASS；当前环境非 macOS 且无设备连接，`boot.img` 打包 / `--pack` / 真机测试均 BLOCKED / NOT TESTED，**无 H-147**。
- **A-12.2b Google Drive 4 个 GPU 固件自动获取与云端 macOS 打包接入（2026-12-17）**：核验 4 个 Xiaomi 15 Pro Adreno 830 GPU 固件并纠偏原列表中 3 个对调的 File ID（`gen80000_zap.mbn` `e8890669…` 12,088 B 命中 H-84、`gen80000_gmu.bin` `1ad8175e…` 88,896 B、`gen80000_sqe.fw` `9c8f009b…` 111,892 B、`gen80000_aqe.fw` `f04cb97e…` 25,340 B）；新增 `scripts/fetch-haotian-fw.sh`、扩展 `scripts/pack_record.py`（自动记录/校验 `--fw-dir` 与 `--gpu2-dir` 哈希，`selftest` 26/26 PASS）、新增 `.github/workflows/pack-darwin26-macos.yml`（`macos-15` 临时目录自动拉取固件、执行 `pack-darwin26-boot.sh` + `--pack` 门禁并在 `if: always()` 清理私有固件与 `boot.img`，仅上传非敏感 `.sha256`/`.build.json`/`fw-SHA256SUMS.txt`）。本机已完成端到端打包校验（`boot.img` `6d8761d5…`、`--pack` PASS、4/4 固件哈希一致，临时文件已清理）；仍无连接设备，**无 H-147**。

---

## 2026-12-18 A-13（a12.8）轮次：着色器缓存进镜像、开机温控宽限、编译线程后台 QoS 与 5 分钟 diag 版

- 提交 `f3d4447`（基线 `ef369d07`）。补丁栈 **80 内核（1..81，0005 空位）+ 7 opencore = 87**，另 `patches/annibale/0001,0002` 与 `patches/gpu2/0003,0004` 为 out-of-series。**无真机测试、无 H-147。** 详见 [`docs/A12_8_SHADER_CACHE_BOOT_DIAG.md`](docs/A12_8_SHADER_CACHE_BOOT_DIAG.md)。

- 背景（用户复核视频 100–115 s，非新 H-*）：按电源键/点屏无反应 → 系统卡住而非熄屏；`memorystatus ... stuck process`（appstored/networkserviceproxy/eligibilityd/frauddefensed/localizationswitcherd/aonsensed）、SpringBoard 等 `xpc_connection_send_message_with_reply_sync`、`scmi-gov` dom1 busy 95%、93–95 °C `held back 2~3 of 13`、GPU 正常换帧。推断为冷缓存全量编译着色器 + 过热压频导致服务饥饿（未真机验证）。

- **a12.8 改动（四项）**：
  1. 着色器缓存进镜像：`collect-annibale-cache.sh`（校验 `.harvest` magic `ANNHARV1`、`.air` 非空）+ `pack-darwin26-boot.sh --shader-cache-dir DIR`（stage 到 `etc/hakios-varcache/...`，在 `etc/var.skel` 追加 `d 777` 与 `f 666` 行，由 `init.c` 每次开机复制到 `/private/var/db/annibale-*`；默认自动用 `work/haotian-shader-cache`；上限 32 MiB/路径<200 B）；`pack_record.py` 记录 `shader_cache`（selftest 30/30）；`kernel-0081` 在 `init.c` 补建 `annibale-nircache`/`annibale-pipeharvest`。**仓库尚无真实缓存文件**，不传参数时行为不变。
  2. 开机温控宽限：`kernel-0081` `th_boot_grace` 默认 180 s，窗口内 `th_boot_policy` 把 trip/clear 提到 100.0/97.0 °C（打包默认 850/780），critical 102.0 °C 不变；到期恢复稳态。编译线程后台 QoS：`patches/annibale/0001`（prewarm `QOS_CLASS_BACKGROUND`）、`0002`（Mesa ir3 compile queue `QOS_CLASS_BACKGROUND`，draw 仍可 steal）；`build-annibale-metal.sh` 套用并 grep 验证。
  3. diag 版：`kernel-0081` `diag=1` 采样线程每 5 s 打印 `diag: t=… temp=… step=… gpu=… swap=… grace=… scmi0=…`，300 s 后 `diag: window 300 s complete: swaps X -> Y`；新增导出 `hakios_thermal_status`/`hakios_scmi_perf_status`/`hakios_fb_swaps_shown`；`pack-darwin26-boot.sh --diag` 追加 `diag=1 diag_sec=300 diag_period_ms=5000 tl_console=1` 并默认 `fb_console_keep=1`；`pack_args.diag` 记录。
  4. shellcheck：`build-annibale-metal.sh` `-Dgallium-drivers=softpipe,freedreno` 加引号（SC2054）；静态门禁防回归。

- **CI（HEAD `f3d4447`）**：`check` `50218839009` success（含 shellcheck）；`kernel` `50218838966` success，artifact `17191658702`（8,466,388 B，manifest `f6c02ea4…`，head `f3d4447` clean，87 补丁，kernel `3af7b5da…`，init `3035c60f…`），本地 `--built work/tmp/art7` **PASS**；`annibale-metal` `50218839072` success，artifact `17192457215`（`AnnibaleMetal` `75b833f3…` 含 `annibale-pipeharvest` 串、`libannibaleair.dylib` `6d6e103f…`）；`pack-darwin26-macos` `50218838989` 因默认 `kernel_run_id` 仍指旧 run `49946021651` 在新 `--built` 门禁失败（已更新默认到 `50218838966`，重跑注记见 `EVIDENCE_LEDGER.md` A-13）。本地夹具：`--shader-cache-dir`+`--diag` 打包 + `pack_record verify` + `--pack` **PASS**；`collect` 正/反向通过。
- **仍无真机**：无 H-147；真实缓存文件待从 K90/haotian 采集；a12.8 镜像上机判读按 `docs/A12_8_SHADER_CACHE_BOOT_DIAG.md` §5 执行。

- **A-13 补充（`6835d6e`）**：`pack-darwin26-macos` `50220196971` **success**（provenance `17193043368`：`boot.img` 20,029,440 B sha256 `587ae590…`，kernel `3af7b5da…`，4 固件哈希一致，`--metal 1` 默认路径，`diag=0`/`shader_cache_dir=""`）；`check` `50220197056` success；`kernel` `50220197159` success。说明默认打包路径在 macOS 上真实通过且新 kernel 产物（含 0081）可直接打包；`--diag`/`--shader-cache-dir` 的 macOS 真机打包仍需按 `docs/A12_8_SHADER_CACHE_BOOT_DIAG.md` §5 执行（本轮只做了本地夹具验证）。仍无真机、无 H-147。

- **A-13.7 K90 缓存导出工具（无设备）**：`adb devices`/`fastboot devices` 为空，K90 仓库/Release/公开搜索无缓存样本，故真实导出未执行。新增 `scripts/export-k90-cache.sh`（`--k90auto REPO --round ROUND_DIR` 走 K90 `rsh.py ls` + `fetch.py`；`--adb [SERIAL]` 走可读 adb shell）。mock 演练：mock K90 树 5 文件/327 B → export → collect → 打进镜像（`shader-cache: 5 files, 327 bytes staged`、`var.skel 7462 bytes, 121 lines`）；`--adb` 无设备退出 1。待连接 K90 后按 `docs/A12_8_SHADER_CACHE_BOOT_DIAG.md` §3.1.1 执行真实导出 → collect → 用 `--shader-cache-dir` 打包 → haotian RAM 启动验证（§5，仍无 H-147）。


- **A-13.8 无 K90 自举导出链路（无真机）**：按 K90 仓库机制把 haotian 自己的 Annibale 缓存导出/回填链路做齐：`tools/cache_dump.c`（libmini arm64，写 `/dev/hakios-out`，`HTCACHE1` 流）+ `scripts/cache_archive.py`（严格解包/selftest 22/22）+ `scripts/pack-darwin26-boot.sh --cache-export/--outbox-mb/--emit-run-files/--run-secs` + `scripts/export-haotian-cache.sh`（resident loader）→ `collect-annibale-cache.sh` → `--shader-cache-dir`。CI：`kernel` `50230612340` success，artifact `17197253809`（kernel `65f1e9d0…`，`darwin26-arm64e/cache_dump` `5dc7537d…` 53,824 B），`--built work/tmp/art8` PASS；`pack-darwin26-macos` `50231711937` success（`boot.img` 20,037,632 B sha256 `57fc8a83…`，kernel `65f1e9d0…`）；`check` `50231712027` success。mock/夹具端到端 5 文件/253 B → 回填 `var.skel 7484 B/121 行` + `--pack` PASS。**阻塞**：真机取回需带 USB 的 UEFI/loader，当前 OpenDuet 无 USB（H-48/H-62/H-64、D-02）；未启用任何 flash 写（D-13/D-20）；未上机、无 H-147。详见 [`docs/A13_HAOTIAN_CACHE_EXPORT.md`](docs/A13_HAOTIAN_CACHE_EXPORT.md)。

---

## 2026-12-18 A-14（USB 设备栈）轮次：OpenDuet USB2 设备模式 + 复用 resident loader 导出链路

- 触发：用户「把 USB 修复了」——解决 A-13.8 的取回阻塞（OpenDuet 无 USB，H-48/H-62/H-64、D-02）。补丁栈 **80 内核 + 8 opencore = 88**（新 `opencore-0008-opendu-usb-device-stack.patch`）；**无真机、无新 H-***。详见 [`docs/USB_DEVICE_STACK.md`](docs/USB_DEVICE_STACK.md)。
- 实现：`Platform/OpenDuet/DuetUsbHw.c`（SPMI v7 通道查找/读写 → PMIH010x `0xfd00` eUSB2 中继器使能与调参 → M31 eUSB2 PHY 复位/时序 + `tcsrcc` USB2 clkref / `gcc` QUSB2PHY reset 两个位 → DWC3 软复位/设备模式/4 KiB 事件环/高速 DCFG）与 `DuetUsbGadget.c`（EP0 控制状态机 + bulk 0x01/0x81 + `HAKIOS_USB_DEVICE_GUID` 协议）；`OpenDuet.c` 增 DTB 解析（`snps,dwc3`/`*-m31-eusb2-phy`/`*-eusb2-repeater` + 调参属性）与 UEFI 协议注册表，启动 loader 前发布协议。硬件寄存器序列取自主线 `phy-qcom-eusb2-repeater`、`phy-qcom-m31-eusb2`、`gcc/tcsrcc-sm8750`、`dwc3` 与 K90 裸机 SPMI 先例；**仅写 USB 链路寄存器**，不动闪存/分区/其它 PMIC/GPIO。
- 验证（无硬件）：本机 clang 按 CI 参数 `-Werror` 编译 OpenDuet 通过并本地链接扁平镜像（`ARMd`/`ODCF` 正确）；`tools/duet_usb_selftest.c`（模拟 DWC3 + 真实 `DuetUsbGadget.c`）经 `scripts/test-duet-usb.sh`（本机 wasm32+node 路径）**PASS**；`--static` §4b 断言 PASS；`apply-patches --check` 88 补丁 PASS；CI（`c58fdde`）：`check` **`50238596411`** success（含 step 10 主机自测、step 14 OpenDuet `-Werror`），`kernel` **`50238596382`** success（macOS 重建 + QEMU 冒烟，artifact `17201141707`，manifest `2c34cea7…`，head clean，`OpenDuet.bin` `50af560d…` 1,490,944 B），本地 `--built work/tmp/art9` **PASS**；详见 `EVIDENCE_LEDGER.md` A-14。
- 真机待做（仅 RAM）：用含 `opencore-0008` 的镜像确认启动链无回归；`fastboot boot resident.img` 看 `fastboot devices` 是否出现 `xnuloader`，失败时读 loader 屏幕 `usb: start failed 800000000000010<stage>` 表定位（stage 1..7 见 `docs/USB_DEVICE_STACK.md` §4）；成功则跑 `scripts/export-haotian-cache.sh` 取回 outbox；结果从 H-147 起记。


---

## 2026-12-18 A-15 / H-147 轮次：真机只读取证核对 USB 设备树，修复 override 容量并补硬件层自测

- 触发：真机 `c6968f99`（`haotian`/`2410DPN6CC`，Android 17，root `u:r:ksu:s0`）通过 adb 连接——此前所有 A-* 轮次都无设备。`fastboot devices` 仍为空（设备在 Android adb 模式）。证据编号 **H-147**（真机只读取证，H-146 之后第一条 H-*），代码修正与回归测试编 **A-15**。详见 `EVIDENCE_LEDGER.md` H-147.1–H-147.5 / A-15.1–A-15.3、`docs/USB_DEVICE_STACK.md` §2.1、`DECISIONS.md` D-27。
- **H-147 结论**：只读读取 `/sys/firmware/devicetree/base`、`/proc/iomem`、`/sys/bus/spmi/devices`、`getprop`，原始快照 `work/tmp/h147/device-evidence.txt`（160 行）。`opencore-0008` 的 SPMI 四组基址（`0x0c400000/0x0c42d000/0x0c440000/0x0c500000`）、`ppid=0x7fd`、`repeater_slave=7`/`0xfd00`、`dwc3@a600000`/`hsphy@88e3000` 基址、`(value, register)` override 顺序、TCSR `0x0f206008` / GCC `0x00112000` 两个位与 `read_tree` 的 cells 处理**全部与真机一致**；`/proc/iomem` 与主线 `tcsrcc-sm8750.c`/`gcc-sm8750.c`/`phy-qcom-eusb2-repeater.c` 交叉印证。**未写任何寄存器、未 flash/erase、未重启、未启动 HakiOS**。
- **发现的缺陷**：真机 `qcom,param-override-seq` 为 **96 B = 24 u32 = 12 对**（`0x50..0x5b`），而 `opencore-0008` 的 `overrides[16]` + 循环上限仅容纳约 7 对，会漏写 `0x58..0x5b` 四个中继器调参寄存器。
- **A-15 修复与回归（无真机写入）**：`DuetUsbHw.c` 增 `USB_OVERRIDE_MAX 32` + 编译期容量断言并放大缓冲；`OpenDuet.c` 的 `read_tree` 与 `usb_repeater_init` 循环上限同步；新增 `DUET_USB_HW_TEST` 守卫，使真实 `DuetUsbHw.c` 可被主机模型 include。`patches/opencore-0008-...patch` 同步（干净树顺序 `git apply --cached` 8 补丁 PASS，`apply-patches.sh --check` 88 补丁 PASS）。新增 `tools/duet_usb_hw_selftest.c` + `scripts/test-duet-usb-hw.sh` 与 `check.yml` 步骤：本机 wasm32+node 与 gadget 自测均 PASS，`--static` PASS，`OcDuetLib.build`（`-Werror`）本地产出 `OpenDuet.bin` 1,490,944 B / 0 warning；负例截回 16 u32 精确 FAIL 4 项，证明自测覆盖该缺陷。
- **CI（HEAD `d34a06d`）**：`check` **`50244533314`** success（step 11 新增硬件层自测、shellcheck、OpenDuet `-Werror` 全过）；`kernel` **`50244533124`** success（artifact `17203576552`，8,483,973 B，manifest `4b325d73…`，`OpenDuet.bin` `77f424d0…` 1,490,944 B），本地 `--built work/tmp/h147/art` **PASS**。
- **仍未完成**：`fastboot boot` / resident loader / `export-haotian-cache.sh` 未运行；USB 枚举、`fastboot devices` 出现 `xnuloader`、stage 1..7 判读、`cache_dump` 真机运行、缓存取回与 a12.8 镜像桌面回归均**未验收**。真机日志从 **H-148** 起记。

## 2026-12-18 H-150 / A-18：A-17 修复后第二次真机 RAM 启动（枚举仍 FAIL）

- **新产物与镜像**：`kernel` run `50255365680` success / artifact `17208908005`，`OpenDuet.bin 0f8136e0…`（A-17 connect 顺序修复，与 A-15 差 4,088 B）；CI pack `50258075522` success（provenance `17209545691`）；本机 `resident.img 0b89c0bc…` 解包实证携带该 OpenDuet；`verify`/`--pack`/`sha256sum -c` 全 PASS。
- **真机（仅 RAM）**：`fastboot boot` OKAY 后 60 s `fastboot devices` 全空、`getvar board` 超时、设备管理器无枚举（用户确认），屏幕仍 `USB: STARTED` + `PLATFORM HAOTIAN`；§6 步骤 2 第二次 **FAIL**，**不记为 USB 枚举通过**。零 flash/erase/分区写入；`fastboot reboot` 无设备可用，需用户长按电源 10 s+ 手动恢复。
- **证据更正**：H-149.1 把 `VID_0000&PID_0002(设备描述符请求失败)` 当作本次 EP0 超时的证据不成立（两条为 `CM_PROB_PHANTOM` 幻影设备，上次到达 2026-11 月）；本次 Windows 事件日志无新设备到达/枚举事件，「失败点在 EP0」退回未证实。A-17 修复保留但真机证明不足以解决枚举，下一步回到「主机侧是否检测到连接/D+ 上拉」。详见 `EVIDENCE_LEDGER.md` H-150 与 `docs/USB_DEVICE_STACK.md` §6.2/§6.3。

## 2026-12-18 H-151 / A-19：主机侧排查定位 soft-connect 边沿缺失并修复（未上机）

- **根因**：对照 Linux/U-Boot，`dwc3_core_soft_reset()` 应在置 `CSftRst` 时同时清 `RUN_STOP`；旧 `usb_dwc3_core_init()` 保留 ABL 的 `RUN_STOP=1`，A-17 又移除 EP0 后的 stop，使 `usb_dwc3_run()` 的 `|= RUN_STOP` 成为空操作 → 无 0→1 soft-connect 边沿 → 解释 H-150 主机侧零新设备到达事件。
- **修复**（`opencore-0008`）：CSftRst 同写清 `RUN_STOP`/`ULSTCHNGREQ`、1.90a+ 轮询 20 ms×10；`run()` 清 `KEEP_CONNECT`。H-149 修复保留。
- **验证**：双 wasm 自测 PASS、2 组负例精确 FAIL、`--static`（新增 5 断言）/`apply-patches --check` 88/`numbering` 88/`pack_record selftest` 30/30/`OcDuetLib.build` 1,490,944 B·0 warning 全 PASS。
- **边界**：未上机/未重启/未 flash，不记为枚举验收。下一步：新 kernel artifact → 重打 `resident.img` → 按 B.2 上机，判读 `fastboot devices` 的 `xnuloader` 与 Windows **本次新设备到达事件**。详见 `EVIDENCE_LEDGER.md` H-151、`docs/USB_DEVICE_STACK.md` §6.4。

## 2026-12-18 H-152 / A-20：A-19 修复后第三次真机 RAM 启动（枚举仍 FAIL）

- **新产物与镜像**：`kernel` run `50265933096` success / artifact `17212418344`，`OpenDuet.bin 8f26101e…`（A-19 修复版，与上一轮上机的 A-17 `0f8136e0…` 差 4,012 B）；CI pack `50267605069` success；本机 `resident.img 9cf8e2b5…` 解包实证携带该 OpenDuet 且不同于 H-150 镜像；`verify`/`--pack`/`sha256sum -c` 全 PASS。
- **真机（仅 RAM）**：`fastboot boot` OKAY 后 60 s `fastboot devices` 全空、`getvar board` 超时、用户截图仍 `USB: STARTED` / `XNULOADER V3 | UEFI RECOVERY` / `PLATFORM HAOTIAN`；§6 步骤 2 第三次 **FAIL**，**不记为 USB 枚举通过**。零 flash/erase/分区写入；`fastboot reboot` 无设备可用，需用户长按电源 10 s+ 手动恢复。
- **主机侧判读**：Windows PnP 基线（17:29:53）后仅 2 条 ABL 接口意外删除（1010），`Configuration` 0 事件、幻影设备 `LastArrival` 仍为 2026-11 月，`Status=OK` 的 USB 设备中无 `xnuloader` —— **无任何本次新设备到达/枚举事件**，与 H-150.4 一致。A-19 找回 0→1 soft-connect 边沿的真实缺陷修复**仍不足以**解决枚举；「`XNULOADER V3 | UEFI RECOVERY` 是屏幕标语、非设备管理器里的 xnuloader 设备」。
- **边界**：本轮未定位新根因、未改任何代码/补丁。三次真机均「屏幕 `USB: STARTED` + 主机零到达事件」，下一步需取得 `DCTL`/`DSTS`、eUSB2 repeater `RPTR_STATUS`/D+ 上拉、ABL 交出 PHY 状态等实机值再动代码。详见 `EVIDENCE_LEDGER.md` H-152 与 `docs/USB_DEVICE_STACK.md` §6.5。


## 2026-12-19 A-21：启动链工程整合（OpenDuet UEFI → XNULoader → XNU → Darwin；无真机操作）

> **本轮仅源码核对、构建、CI 与 QEMU 验证；未连接/刷写手机，未改任何原厂分区，未改变真机稳定启动路径。**
> 细节契约见 `docs/BOOT_CHAIN_INTERFACE.md`；证据编号见 `EVIDENCE_LEDGER.md` A-21。

| 项 | 状态 | 说明 / 证据 |
| --- | --- | --- |
| 提供的 OpenDuet UEFI 保留与模块化（`uefi/`） | **已编译 / 已归档 / 真机结论沿用交付文档** | 源码快照 `uefi/repo`（xnu-uefi `v0.8.0`/`34f62f9b`）+ `uefi/patches/0001`（17 文件，实测可干净应用且与快照一致）；`uefi/build.sh` 不改写 UEFI，只调用其 `OcDuetLib.build`；CI `OpenDuet.fd` 1,708,032 B `856f10dd…`，保留实测件 `uefi/logs/OpenDuet_rpmh.fd e034f7da…`；75 项 Python 测试 + SM8750 主机 C harness 在 CI 通过。USB2+ADB 真机结论仍以 `uefi/PORT_STATUS.md` 为准，不扩大。 |
| XNULoader 独立模块（`boot/xnuloader/`） | **已编译 / 已归档** | 位于锁定 `hakios-xnu-kernel@f6255b62` 的 `arch/arm64/boot/`（`upstream.lock [xnuloader]` 别名，APSL-2.0）；`XNULOADER v3`；适配器强制 haotian `PAYLOAD_BASE=0xB9000000` / `MAX=0x04000000`；本机与 CI 均复现 `loader.efi 92,672 B fa280676…`（与 A-20 真机件一致）；`platform_haotian` 由本仓 `board.dts`/`soc.dtsi` 生成，无 `annibale`/K90 参数。 |
| 启动链接口核对（EFI/GOP/内存映射/FDT/boot_args/Mach-O/ExitBootServices） | **已实现 / 已验证（源码+产物+QEMU）** | `scripts/test-boot-interface.py`：check 171/171、uefi job 178/178、最终严格 207/207 全过；提供 UEFI 实现 XNULoader 实际使用的 14 BS + 2 RT + ConOut/配置表/RNG；**XNULoader 有意不调用 ExitBootServices**（UEFI 常驻，`loader_save_ctx`/`loader_return_stub`，`jump_to_kernel` 关 MMU/Cache、`x0=boot_args_pa`），已为显式断言。 |
| 统一载荷打包与 SHA256（`boot-payload/`） | **已编译 / 已校验** | `pack_boot_payload.py`：37 文件、`MANIFEST.json`（`hakios.boot-payload/1`）+ `SHA256SUMS` 全量校验；`haotian-unified.xnup` 26,484,400 B `8007e204…`（loader/kernel/ramdisk + haotian `first_bootargs` cmdline）；`haotian-boot-payload-arm64e.tar.gz` 16,197,705 B `8d5917f7…`，`verify PASS` + `shasum -c OK`。 |
| QEMU 可行性门禁（两条链） | **QEMU PASS（非真机）** | `kernel-macos.yml` run `50490142876`：`stable-opendu`（`OpenDuet.bin 8f26101e…`，与 A-20 一致）与 `uefi-module`（`OpenDuet.fd 856f10dd…`）均跑通 OpenDuet → XNULoader → XNU (`fedc1444…`) → OpenLaunchd shell，3.24 s / 3.26 s，7 个阶段标记 + `ROUNDTRIP-OK`/`KEYMEM mism=0`/`pac_check` 两轮全过；本机 WSL QEMU 8.2 另验证提供 UEFI 加载主仓 XNULoader 时串口阶段与 `payload at 0xb9000000` 正常。 |
| CI 工作流与 Artifact 归档 | **已实现 / CI success** | `check` run `50490142855` success；`kernel` run `50490142876` success（`uefi`/`xnuloader`/`xnu`/`boot-payload`）；归档 `haotian-kernel-8c2bd48…`（41,377,641 B，id `17311005824`）+ 组件 `haotian-uefi`/`haotian-xnuloader`/`haotian-xnu`；严格门禁与 `--built` PASS。 |
| 真机稳定路径 / XNU / GPU 功能 | **保持不变** | 未改 `patches/kernel-*.patch`、`patches/opencore-*.patch`、GPU/Metal/触控/音频/蓝牙/触觉驱动与稳定 `OpenDuet.bin` 构建；提供的新 UEFI 仅作为 `OpenDuet.fd` 进入统一载荷与 QEMU 验证，未替换 `boot.img` 打包所使用的 `OpenDuet.bin`，未上机。 |


## 2026-12-19 H-153 / A-22：提供 OpenDuet.fd + 统一载荷真机 RAM 启动成功（首次）

- **授权**：用户在本轮末尾指示「真机启动」；只做 `fastboot boot`（RAM 引导），未 `flash`/`erase`/`set-active`/写任何分区；设备 `c6968f99`（`haotian`/`2410DPN6CC`，slot `a`，已解锁，4271 mV）。
- **镜像**：`work/realdevice/boot-xnuuefi-unified.img`（100,663,296 B，sha256 `b72a56b8…`；v4 + AVB footer 同原厂 `boot_a`）= 提供 UEFI `OpenDuet.fd 856f10dd…`（1,708,032 B）+ 统一 `haotian-unified.xnup 8007e204…`（`loader.efi fa280676…`/`kernel fedc1444…`/`ramdisk a77c94d6…`/cmdline 173 B）；`payload_base=0xB9000000`、fb `0xFC800000/1440×3200`，解包自检通过。
- **结果**：`fastboot boot` → `Sending … OKAY [ 2.068s]` / `Booting OKAY [ 0.157s]`；用户 21:14 实拍显示 `OpenCore HakiOS 0.7.5` → `Darwin Kernel Version 12377.121.6: Sat Dec 19 12:59:07 UTC 2026` → `board haotian (Xiaomi 15 Pro)` / `processors 8` / `memory 7935 MB` / `machine arm64` → `hw.board.name: haotian`、`hw.ncpu: 8` → `PID 1 launchd`、`kernel_task` → `OC: Handing over to the shell`，`#` 提示符与 `thermal 33.0/32.6 °C`、`buttons 1256 reads 0 failed`、`scmi-gov dom0=0/15 dom1=0/13` 可见。
- **证据**：照片 `docs/assets/ram-boot-2026-12-19/00_opendu-fd-unified-shell.jpg`（sha256 `8a4dd322…`）；`EVIDENCE_LEDGER.md` H-153.1–H-153.4；`work/realdevice/{build_ram_boot.py,boot-xnuuefi-unified.img,fastboot_boot.txt}`。
- **边界**：仅一次 RAM 启动；`UEFI000001` ADB 未出现（统一载荷直接跳 XNU，符合预期）；未验证 USB3/Type-C、GPU/Metal 用户态、触觉/音频/蓝牙功能；未改稳定 `OpenDuet.bin` 打包路径。重启回 Android 后无持久改动。


## 2026-12-19 H-154 / A-23：补回 `usb-driver` 配方，恢复 USB 枚举与 ADB（真机）

- **用户反馈**：`no USB driver for this phone`、USB 枚举/ADB 丢失。**根因**：提供 OpenDuet 的 SM8750 USB 驱动代码仍在 `OpenDuet.fd`，但 232 B 的 `usb-driver` 机型配方由 XNUP 载荷条目传入；A-21 统一载荷打包漏了该条目（`usb_find(NULL,0)`）。主仓 XNULoader 在带 `kernel` 载荷时不调用 USB，且其 USB 服务为 fastboot 协议不含 ADB；ADB 在提供的 xnu-uefi loader 中。**不是手机驱动被改动或删除。**
- **修复（已入库）**：`scripts/pack_boot_payload.py` 从 `uefi/logs/install_run/EFI/OC/config.plist` 的 `UEFI > Usb` 经提供 `OcUsbLib.entry()` 生成 232 B 配方（sha256 `667461ae4396191c71f54bfb1860497e1cdc5af5de883d04981fdb9dd39f5fd5`，与 `uefi/logs/real_dtb_recipe.txt` 一致）写入 `haotian-unified.xnup` 的 `usb-driver` 条目并在 `verify` 强校验；`test-boot-interface.py` 增加对应断言（源码 `181/181`、重打严格 `222/222` PASS）。
- **真机验证（21:29，仅 `fastboot boot` RAM，未刷写）**：`work/realdevice/boot-xnuuefi-adb.img`（100,663,296 B，sha256 `7b676005945912a72c617e49ded9c22ddc4bb6464ff47ea68791aa177e4c4c61`；提供 `OpenDuet.fd 856f10dd…` + 提供的 ADB loader `cccfe6fa…`（257,536 B）+ `usb-driver 667461ae…`）→ `adb devices -l` 枚举 **`UEFI000001 device`**；`adb shell info` 正常；`adb shell log` 60 行含完整 SM8750 USB 上电（GCC/TCSRCC/M31 PHY/5 个 RPMh LDO/SPMI repeater `already enabled and OK 0x8080`/DWC3 wrapper/`USB: on the bus. DSTS 0x820001`/`adb: a computer, version 1000001`）。
- **附加**：经 ADB 推送统一 XNUP + `adb shell start`：默认 `bootcpu=7` 因 haotian Aff2 大核（0x10100）在提供 loader v0.8.0 中无探测报 `PSCI error 6`；`start bootcpu=0` 后内核运行但 nested panic，未继续；直接启动 Darwin 仍用 `boot-xnuuefi-unified.img`（H-153）。结束时已 `adb shell reboot` 回 Android（`c6968f99`）。
- **证据**：`EVIDENCE_LEDGER.md` H-154.1–H-154.5 / A-23.1–A-23.2；`work/realdevice/{build_adb_boot.py,boot-xnuuefi-adb.img,adb/,adb_boot2_fastboot.txt}`（原始日志含设备标识，不入库）。


## 2026-12-20 H-155 / A-24：ADB 常驻路径打通（提供 loader Aff2/PAC 兼容 + `adb shell start` → Darwin `#` Shell）

- **解决 H-154.4 未打通项**：`adb shell start` 默认 `bootcpu=7` 在 haotian 上原报 `PSCI error 6`；`bootcpu=0` 时因内核 `psci_smp.c` 读 `hakios,secondary-entry` 而提供 loader v0.8.0 写旧名 `darwin,secondary-entry`，次核无 PAC-key stub → `PAC failure ... IB key` nested panic。
- **修复（入库）**：`boot/uefi-loader/haotian-multicore.patch`（sha256 `9d2a2986…`）+ `boot/uefi-loader/build.sh`：移植主仓 loader 的 bootcpu `/cpus` Aff2 探测与分类、`hakios,secondary-entry` 属性名、`secondary_cpu_entry` clean 0x200；`loader.efi` 258,048 B sha256 `8504f428…`（`/Brepro`）。`uefi/repo` 未改。
- **真机（08:51，仅 RAM `fastboot boot`，未写分区）**：`boot-xnuuefi-adb.img`（100,663,296 B，sha256 `78af295c…` = `OpenDuet.fd 856f10dd…` + 本 loader `8504f428…` + `usb-driver 667461ae…`）→ `UEFI000001` 枚举 → `adb push haotian-unified.xnup /ram/` → `adb shell start` → `cores … 10100 10000 500 400 300 200 100`、`secondary-entry found … 0xbfeff1240`、CPU_ON cpu1..6 经 loader stub、`GenericARMPE: all 7 processors are running (RRRRRRR)` → Boot Menu → `OC: OpenCore HakiOS 0.7.5` → `Darwin Kernel Version 12377.121.6` → `startup.sh` → PID 1 `launchd` → `#`；期间 `UEFI000001` 保持在线、`adb shell log` 实时可读（283→297 行）。
- **边界**：ADB 模式保留 loader core 0 → 7 核；自动启动镜像 `boot-xnuuefi-unified.img`（主仓 XNULoader）仍 8 核无 ADB；早期 `hakios: user exception … ia key set` 数条非致命（系统继续到 `#`），未深究。证据 `EVIDENCE_LEDGER.md` H-155 / A-24；原始日志 `work/realdevice/adb/`。

## 2026-12-20 H-156 / A-25：Phase 8 后的 ADB 可用性（真机 RAM 验证）

- **默认 Phase 8 打包无 ADB**：`pack-darwin26-boot.sh` 用稳定 `OpenDuet.bin` + 主仓 XNULoader（USB 仅 fastboot 协议；Darwin 用户态无 adbd），调试靠屏幕/`boot_log`/`--console-log`。
- **Phase 8 + 提供的 UEFI ADB 模式**：用 `boot/uefi-loader/build.sh` 的 ADB loader（`8504f428…`）+ 提供 `OpenDuet.fd` + Phase 8 ramdisk/kernel/配方（`p8-adb.xnup` 26,650,216 B `05891541…`；`boot-p8-adb.img` 100,663,296 B `dcaa5d90…`）上机：ADB `UEFI000001` 全程在线（`adb shell log` 实时 902 行；内核停机后仍在线），内核 7 核、Darwin/init/驱动/触控/触觉均跑起。
- **阻塞（非 ADB）**：提供 OpenDuet 启动时自己驱动 UFS（`list at 0xff7f0000`、10 s 超时），内核 `ufs_probe=4` stage2 见控制器非 idle（`hce=0x1 hcs=0x10f dbr=0x1 is=0x400`）拒绝 → `/dev/ufs_darwin2` 未注册 → `mount /dev/ufs_darwin2: No such file or directory`（36 checks, 1 failed）→ `/hakios` 未挂 → `exec /hakios/bin/mkxpc: No such file or directory` → 约 39.9 s PowerOff。需让提供 OpenDuet 退出前停 UFS 或内核探测时复位接管（HCE reset）。仅 RAM，未写分区；结束已回 Android。
- 证据：`EVIDENCE_LEDGER.md` H-156 / A-25、`docs/BOOT_CHAIN_INTERFACE.md` §8、`work/realdevice/p8-adb/`。

## 2026-12-20 H-157 / A-26：OpenDuet UFS 交接修复 → Phase 8 桌面用户态真机运行

- **修复（入库）**：提供的 OpenDuet `duet_main` 仅在 `payload == NULL` 时调用 `ufs_start()`（带载荷时保留 ABL 的 UFS-PowerDown 交接态给内核）。`uefi/patches/0002-opendu-hand-ufs-to-the-os.patch`（`8701cf23…`）；`uefi/module.json` 补丁系列 0001+0002（17 文件）；本地新 `OpenDuet.fd` 1,708,032 B `b99abba0…`（CI macOS 另算）。
- **真机（09:17/09:22，仅 RAM，无分区写入）**：`/dev/ufs_darwin READY`（39 分区、SAMSUNG KLUFG4NHHB 490 GiB GPT 64 项、139 µs 级读）、`init 40 checks 0 failed`、sda35 APFS「Root」244,629 文件只读挂载、`vfs_switch_root`、`/hakios` bind、mkxpc 534 daemons+31 angels；补 XNUP `identity`（IDNT 7,192 B `52b8a19b…`，IPSW `DeviceTree.d93ap.im4p` 经 `mkidentity.py --blob` 本地生成，不入库）后 `identity: from the payload (t8140, 1206x2622)`、`libignition: hardware target d93ap`、ignition complete → real iOS `launchd`（FIPSPOST 全过）→ `backboardd[39]` 3× `1206x2622 BGRA` 表面 → `PosterBoard` 锁屏海报 → `SpringBoard[30]`（`metal=0`、`fps: 137.937 … 42.2/s`）→ 触控 `input: DOWN/UP finger 0` 47+ 次；ADB `UEFI000001` 全程在线（日志 760→2772 行）。
- **边界**：7 核、`metal=0` 软件渲染（未带 GPU 固件/HakiosMetal）、`mobileactivationd signal 5` 仍在、重复 `start` 需冷启动复位 UFS。证据 `EVIDENCE_LEDGER.md` H-157 / A-26、`work/realdevice/p8-adb2/`。

- **CI（commit `845e2b5`）**：`check` run `50564966325` success；`kernel` run `50564966337` success（`uefi`/`xnuloader`/`xnu`/`boot-payload` 4 job 全绿）；`uefi` job 顺序应用 `0001`+`0002`、75 tests OK、接口 `190/190`，CI 构建 `OpenDuet.fd` 1,708,032 B sha256 `a706606243ad4c5ec3cfa1ca909aee8d54b43e98a55b9a9cd0edc36a93647be3`（本地 LLVM 构建 `b99abba0…`）。

## 2026-12-20 H-159 – H-162 / A-28：`metal=2` 60.0 FPS 全彩桌面与原生 Level C 桌面震动双双 PASS

- **`metal=2`（`AnnibaleMetal` / Mesa 26.2.5 Freedreno）全彩 60.0 FPS 无黑屏（commits `4dd06af` / `0e06d52` / `b517b0d`）**：
  - `tools/mkxpc.c` 保留原生 `/System/Library/xpc/launchd.plist` 全部 5 个非 `LaunchDaemons` 顶层键（`SystemLibraryTreeState`、`AppExtensions` 等）→ 恢复 `MTLCompilerService`，消除黑屏与 shader 特化失败。
  - `patches/kernel-0086-metal2-gpu-coherent-memorybuffer-and-vmgo-kdata.patch` 合入 `VMGO_MAX_KDATA_SIZE = MiB(1)` + `MiniIOSurface` OOM 回收（彻底消除 78 MB OOM 黑屏），并实现零拷贝 `0x7c` `memoryBuffer` + `gpu_coherent=1`（`backboardd` `refresh` 218.6 ms → 0 µs、`encode` 223.1 ms → 0.83 ms）。
  - 真机（`a719cb7`，仅 RAM，零分区写入）：300 s **7,602 次硬件 DPU 翻转**，实测稳态 **60.0 FPS**（`298/301 < 18 ms`，最长 `18 ms`，0 OOM / 0 GPU fault / 0 SIGSEGV），用户确认桌面渲染正常、流畅度显著提升且不再黑屏。
- **桌面原生 Level C 震动 PASS（commits `4dd06af` / `a719cb7`）**：
  - `kernel-0085` 补齐 `HakiosAudio` `Actuator` 2ch Aspen + 11 项 VirtualAudio 属性；`tools/mkxpc.c` 合并 `AID8016 + D93` 至 `/Library/Audio/Tunings/{V57,AID8023}`，补齐缺失的 `V57/Haptics/hapticengineconfig.plist`（24,252 B）。
  - 真机完整打通 `CoreHaptics → AudioToolbox → VirtualAudio → HakiosAudio → /dev/hakios-haptic → CS40L26A-A1`（`10 taps`、`658,432 frames`，0 错误），**用户实机确认“振动正常了”**。
- **残余项与下一步**：活跃交互与持续 60 Hz 合成期机身仍偏烫（`0x47`/`0x7e`/`0x9` 内核 CPU 占用 + `scmi0 floor=8` + 未进 IFPC）；外放音频（`CS35L43-A1`）与 Wi-Fi（`WCN7861`）待推进。证据详见 `EVIDENCE_LEDGER.md` H-159–H-162 / A-28。

## 2026-12-20 H-163 / A-29：`metal=2` 低温 60.0 FPS 优化真机验收 PASS（`kernel-0087`）

- **根因定位与修复（commit `9605132`，`patches/kernel-0087-metal2-cool-60fps-power-and-smmu-opt.patch` + `scripts/pack-darwin26-boot.sh`）**：
  1. **7 核 ADB 模式 SCMI 大小核簇映射反转**：此前 `scmi_perf.c` 硬编码 `c >= 6 -> dom1`，在 7 核 ADB 驻留模式下将实际大核（逻辑 CPU 0..1）错算到小核簇、小核（逻辑 CPU 2..6）错算到大核簇，导致大核锁死 1.017 GHz 满载且 5 颗小核长期顶在 3.53 GHz，同时温控下限被卡在 `floor=8`（~2.2 GHz）。改为基于 `topology->cpus[c].l2_access_penalty == 0` 准确映射（`dom0=0x7c` / `dom1=0x3`）、放宽温控下限至 `floors 0 0`（384/1017 MHz），并收敛调频目标（75% 负载、150 ms 回落、300 ms 触控提频）。
  2. **SMMU 页表 O(1) 缓存与移除 120 Hz 冗余 `TLBIASID`**：`adreno_gen8.c` 为 `adreno8_pt_pool` 增加 L1/L2 索引缓存并移除 `adreno8_gpu_mapped()` 冗余整表 `TLBIASID`（保留 `unmap` 区间刷新），`--metal 2` 默认 `gpu_coherent=1 adreno8_dcvs_drain=0 th_trip=720 th_clear=640 th_critical=950`。
- **真机实测（仅 RAM，零分区写入，`$SERIAL`）**：
  - 开机亮桌面由 ~150 s 缩短至 **~85 s**；5 颗小核簇 `scmi0` 稳态由 `12–15/15 (84–94%)` 降至 **`2–4/15 (10–19%)`**；
  - `annibaledrm[39]` `0x7e` + `0x9` 内核 CPU 耗时由 `1,022.9 ms / 4 s`（25.6% 单核）降至 **`55.1 ms / 4 s`**（**1.38% 单核，提速 18.6×**）；
  - 全程 **`9,564` 次硬件 DPU 翻转（`0 slow waits`）**、稳态锁定 **60.0 FPS**（`301/301 < 18 ms`，最长 `17 ms`，驱动 `0.69 ms/帧`）、`0` OOM / `0` GPU fault / `0` SIGSEGV；
  - Level C 原生震动保持正常（`7 taps`、`699,648 frames`）；**用户实机确认“滑动流畅度和震动反馈都正常，发烫明显降低了”**，已安全重启回 Android。
- **下一步可选方向**：① 攻克外放音频（双 `CS35L43-A1` ADSP/LPAIF 出声）；② 攻克 Wi-Fi（`WCN7861` PCIe RC + MHI + `ath12k`）；③ 120 Hz 面板 DCS 切频 + `psci_idle` C4 进一步压低待机温度。证据详见 `EVIDENCE_LEDGER.md` H-163 / A-29。

## 2026-12-20 H-164 / A-30：立体声双扬声器外放全链路真机验收 PASS（`kernel-0088`）

- **全栈实现（commit `9fe483e`，`patches/kernel-0088-audio-sm8750-adsp-audioreach-cs35l43-speakers.patch` + `scripts/pack-darwin26-boot.sh`）**：
  1. **UFS LUN 4 只读固件加载（`ufs.c`）**：参数化 `ufs_probe_exec_ro_lun()` 仅允许 LUN 0/4 只读 `READ(10)`，新增 `TUR + REQUEST SENSE` 清除 LUN 4 上电 `UNIT ATTENTION`，直接从手机自带 `modem_a`（`sde7`）FAT16 `/image/` 流式读取 `adsp_dtb`（1 段）与 `adsp`（55 段，`69.5 MiB`），**零字节增加 64 MiB XNUP 载荷、零闪存写入**。
  2. **SM8750 LPASS ADSP & GLINK/GPR（`adsp_sm8750.c`，`adsp_sm8750=1`）**：RPMh ARC `lcx.lvl`/`lmx.lvl`（`0x180`）+ AOSS QMP `load_state` + 2 MiB 滑动窗口流式写入 TrustZone 保留区 + `PAS 0x24`/`PAS 1` 认证复位，**460 ms** 达成 `SM8750 LPASS ADSP READY!`，打开 `GLINK 'adsp_apps'` 通道，退场干净下发 `PAS_SHUTDOWN`。
  3. **AudioReach + SMMU + 双 `CS35L43-A1`（`audio_sm8750.c` + `cs35l43.c`，`audio_sm8750=1/2`）**：Apps SMMU `0x1001/0x1081/0x1061 -> bypass CB82`、TLMM `GPIO121..124` Secondary MI2S（`i2s1 func 1`）、`lowdma` 64 KiB DMA 环、`SG_PLAY + SG_SPEAKER` 图运行；共享 `cs35_bus_mtx` 驱动 `GPIO67 LOW`（顶扬声器）并配置 `@0x40`（底 slot 0）/`@0x42`（顶 slot 1）48 kHz 16-bit I2S DSP bypass + `guard.c`（200 Hz HPF + 振幅/热保护）+ 5 秒静音自动下电，注册 `/dev/hakios-audio` 音频输出槽。
- **真机实测（仅 RAM，零分区写入，`$SERIAL`）**：
  - 双 `CS35L43-A1`（`dev=0x35a42 rev=0xa1`）均 **`PLL LOCKED`**（`EINT1=0x8000` 零错、`EINT2=0x600037`），启动测试音 `sent=25 done=25 bad=0`；
  - 实时 iOS 26 桌面连续播放 10 段系统铃声/音效（累计 **44.24 s**，含 17.47 s 连续铃声，**0 丢帧**），同总线 `CS40L26A` Level C 震动同步触发 **`114 taps, 18 vibrations, 1,908,736 frames`** 零冲突；
  - 60 FPS 硬件翻转 `4,102` 帧、机身稳态 `65.7–70.3 °C`，干净退场（`adsp8750: quiesced (PAS_SHUTDOWN sent)`、`cs40l26: quiesced back to reset`）并安全重启回 Android。**用户真机确认双扬声器外放、震动与流畅度均无问题。**
- **默认配置与下一步**：`scripts/pack-darwin26-boot.sh` 已对 `--metal 2` 默认开启 `adsp_sm8750=1 audio_sm8750=1`（支持 `--no-speaker` / `--speaker-test-tone`）。后续可选方向：① Wi-Fi（`WCN7861` PCIe RC + MHI + `ath12k`）；② 120 Hz + 准 LTPO 功耗进一步优化。证据详见 `EVIDENCE_LEDGER.md` H-164 / A-30。

## 2026-12-21 H-158 / A-27：SM8750（haotian）基带 Phase 1 真机通过（仅 RAM）

- **实现**：`patches/kernel-0090-modem-sm8750-mpss-bringup.patch`（commit `5178bf9`，接 `kernel-0089`）新增 `drivers/board/modem_sm8750.c`（`modem_sm8750=1`，默认关闭，仅 `haotian`）；`drivers.c` 接线；`kernel/patches/0001-build.patch` 构建清单（`+108,70`）；`workbench/modem_sm8750_test.c` + `run.sh`；`verify-build-gates.sh` §3b 与 `--built` 内核字符串门禁。未改动 `mpss.c`/`ipa.c`/`nas.c`/`cell.c` 的 SM7325 稳定路径与默认打包参数。
- **真机结果（`c6968f99`，`fastboot boot` + `adb push` 仅 RAM，无 flash/dd）**：内核 `73686414…`；`p1-modem-v2.xnup` `1c04e660…`；ADB 镜像 `cc34fa9f…`。
  - SMEM 分区 `0x81de7000`；`HYP_ASSIGN` DSM1/2 → VMID 15 均 `0/0`；AOSS modem-on 送达；RPMh `cx.lvl≥384`/`mss.lvl≥320` voted；
  - `modem_dtb` PAS 38 `0x9b000000/0x80000`（1 段 113,976 B）`INIT/MEM_SETUP/AUTH` 全 `0/0`；
  - `modem` PAS 4 `0x8ba00000/0xf600000`（41 段 74,162,892 B）全 `0/0`；
  - SMP2P READY `0x6` +745 ms；GLINK 版本同意、`IPCRTR` 双向 OPEN、10 intents；
  - QRTR node 0 HELLO 应答，服务表 2 项：`66(0x42) v1 i180`、`43(0x2b) v2 i18`；`SUMMARY: BRING-UP OK at step 9; ... services=2`；
  - 首轮 `ef4dbfbb…` 因头页在 4 GiB 以上被 TZ 拒（`x0=-3145797`）；改用 `cdsp_region@9d200000` 低 4G 窗口后通过。
- **CI（`5178bf9`）**：`check` `50706134939` success；`kernel` `50706135006` success（uefi/xnuloader/xnu/boot-payload）。
- **边界**：无分区写入、无 SIM/数据/VoLTE/VoNR；modem 仅公布 SSCTL+注册表（缺 RMTFS），下一步 Phase 2：RMTFS + QMI UIM/DMS/NAS；证据 `EVIDENCE_LEDGER.md` H-158 / `docs/EVIDENCE.md` H-158、`docs/MODEM_BRINGUP.md`。

## 2026-12-21 H-165 / A-31：SM8750（haotian）基带 Phase 2 真机通过（RMTFS + QRTR TFTP + QMI DMS/NAS/UIM，仅 RAM）

- **实现**：`patches/kernel-0091-modem-sm8750-rmtfs-qmi-phase2.patch`（commit `c8d0bdb`，接 `kernel-0090`）在 `drivers/board/modem_sm8750.c` 增加 RMTFS（service 14：UFS LUN5 `modemst1/2/fsc/fsg` 整读进 RAM + 4 MiB 共享缓冲 `0x9d400000`，写只落 RAM 影子）、QRTR TFTP（service `0x1000` v1 i0：`/readonly/firmware/image/...` 从 UFS LUN4 FAT16、`/readwrite/...` 内存；RFC 1350+选项，块 ≤512 B、窗口 ≤16）、QMI 客户端 DMS（`0x2d`/`0x2e` online + low-power 回退）/ UIM（`0x2f` 双槽卡状态、`0x46`/`0x38`、`SIM STATE` max）/ NAS（`0x24`+`0x4f` 注册/信号/Current PLMN TLV `0x12`，UTF-16LE 名称转 UTF-8；控制 `0x34`/`0x22`/`0x4d`）；`board/nas.c` 进入补丁；`board/mpss.c` 发布 `kern.hakios.cellular_{up,registered,bars,dbm,radio,operator,sim}`；`tools/inject_cellular.m`→`libhakios-cellular.dylib`（`PSCapabilityManager` 对 `cellular-data` 答 YES）。主机测试 `workbench/modem_sm8750_test.c` 5 场景（`smem`/`glink_qrtr`/`rmtfs`/`qmi`/`tftp`）全 `ok`；静态门禁 PASS。
- **真机结果（内核 `4622acf2…`，CI `kernel=50725280585`；载荷 `p2-adb-v8.xnup` `df7bbe07…`；ADB 镜像 `cc34fa9f…`；仅 RAM，无 flash/dd）**：
  - 关键根因：无 TFTP 时 DMS 停在 offline、`SET online` 返回 QMI error 60 `InvalidTransition`；补 TFTP 后 modem 读取 `modem_pr/mcfg/...`（v8：`tftp: 67 requests (66 RRQ, 1 WRQ), 1003828 bytes out, 5 bytes in`）与 `/readwrite/mcfg.tmp`，`QMI DMS: set operating mode: result 0, error 0` → `QMI DMS: THE MODEM IS ONLINE`；
  - `QMI UIM: SIM STATE 2 (READY)`（槽 1 USIM READY、槽 2 detected；`SIM STATE` 取最大）；
  - `nas: current PLMN 460-1 "中国联通" (TLV 0x12, 13 bytes: cc 01 01 00 08 2d 4e fd 56 54 80 1a 90)` → `NAS: REGISTERED WITH A NETWORK, network 中国联通 (460-1), signal -93 dBm (NR), 4 bars`；
  - `SUMMARY: BRING-UP OK at step 10; dsm=1 aoss=1 rails=1 dtb=1 fw=1 smp2p=0x6 glink_agreed=1 ipcrtr_open=1 qrtr_peer=0 hellos=1 services=59 lookups=0 rx=527 tx=2157 rmtfs=1 tftp=1 qmi=1 dms_online=1 sim=2 nas=there registered=1 bars=0`；约 190 s 窗口保持注册；
  - `hakios-cell: SpringBoard[31]: kernel state: sim=2 up=1 registered=1 bars=4 data=0`；v6 中 `Preferences[305]` 加载并挂钩 `PSCapabilityManager` 3 方法（可视设置行未取证，见边界）。
- **边界**：`data=0`（IPA/WDS=Phase 3）、无 VoLTE/VoNR（Phase 4/5）；v5/v7 各见过一次 ~120–130 s `not registered (460-1)` + `LTE service 3 (LIMITED_REGIONAL)`，v6/v8 未复现，已加 `nas: registration …` 诊断；`Preferences` 可视验证受 `metal=0` 下 `backboardd` 崩溃干扰；`/dev/console` 回显把 UTF-8 高位截 7-bit（sysctl/内核日志数据正确）。证据：`EVIDENCE_LEDGER.md` H-165 / A-31、`docs/MODEM_BRINGUP.md`、`work/realdevice/p2-adb/log_v8_*.txt`（不入库）。


## 2026-12-22 H-166 / A-32：短信（QMI WMS + `/dev/hakios-sms`）与电话 UI（CallKit provider）

- **代码**（commit `c9e09b2`，接在 `3ea62d8` 之后；后续小修的 hash 以分支最新为准）：`patches/kernel-0096-modem-sms-wms.patch` 给 `drivers/board/modem_sm8750.c` 增加 QMI WMS（service 5：Set Event Report / Set Routes / List Messages / Raw Read / Raw Send / Send Ack、TPDU 队列、`/dev/hakios-sms` 0666、`kern.hakios.sms_received/sms_sent/sms_send_failed/sms_reference`、`modem_sms_off=1`），并加入 `workbench` 的 `wms` 主机场景；`tools/inject_sms.m`（imagent / MessagesBlastDoorService / UnknownSendersBlastDoorService / MobileSMS；空 `LPImage` 崩溃修复；kernel `sandbox_blastdoor` 负责 BlastDoor）与 `tools/inject_calls.m`（callservicesd / InCallService 的 `com.apple.coretelephony` CallKit provider，修复 Phone.app 空白；`/dev/hakios-voice` 缺失时拨号明确失败）由 `kernel-macos.yml` 与 `cellular-dylib.yml` 编译，`pack-darwin26-boot.sh` 注入 `etc/inject.conf`，`verify-build-gates.sh` 增加静态/产物门禁。
- **验证**：主机 `wms` 及原有 7 场景全过（`gcc -Wall -Wextra -Werror`）；`verify-build-gates.sh --static` PASS；GitHub Actions `cellular-dylib` run `51054430925`（提交 `4594b95`，单 `macos-15-intel` job）成功构建并签名 `libhakios-cellular.dylib`、`libhakios-sms.dylib`、`libhakios-calls.dylib`（此前 run `51053014837` 也成功）；`kernel` 工作流 run `51054431186` 排队中（构建 0096 内核与完整用户态）。
- **状态**：短信 WMS/`/dev/hakios-sms`/`libhakios-sms` 与 Phone UI `libhakios-calls` = **IMPLEMENTED / BUILD_VERIFIED**；**真机未验证**（按 `docs/DADA_NETWORK.md` 步骤测试；之前 `fastboot boot` 的 Wi-Fi/移动数据/ADB 结论保持）。VoLTE/IMS 通话、`/dev/hakios-voice`、VoNR = **NOT_IMPLEMENTED**；振动/声音/触控/GPU 渲染路径未改动，真机回归仍待确认。


## 2026-12-25 H-167 / A-33：`main` 主线收口（含至 `kernel-0126`）全链路编译与真机 RAM 复测通过

- **分支与 CI 收口**：原 `haotian/dada-network`（至 `3a1cf60` / `kernel-0126`）已 100% 合入 `main`；修复 [Prepare.ps1](scripts/device-test/Prepare.ps1) 硬编码分支过滤（改为按 `revision.txt` 跨分支匹配、优先 `main`，并兼容 PowerShell 5.1）及 [build-annibale-metal.sh](scripts/build-annibale-metal.sh) `shellcheck SC2155`（提交 `864f2ff`）；远端旧分支（`haotian/dada-network`、`haotian/dada-network-uim-als`、`haotian/evidence-h83-h85`、`haotian/legacy-patches`、`haotian/phase1-shell-bringup`）已全部清理，仓库仅保留 `main`。
- **CI 验证（`main` `864f2ff`）**：`check` run `51695561672` 全绿；`kernel` run `51695561790` 全部 6 个 Job 全绿（`uefi` / `xnu` / `xnuloader` / `device-metal` / `boot-payload (QEMU)` / `device-pack`）。
- **真机 RAM 复测（`Full-864f2ff.xnup` 30.60 MiB，仅 RAM 启动、零分区写入）**：
  - **实测正常**：SpringBoard 桌面滑动流畅（Metal 2，0 panic / 0 crash）、双 `CS35L43` 外放、`CS40L26` 震动、后置 `tcs3408` 自动亮度与控制中心下拉亮度滑块、2.4 GHz & 5 GHz Wi-Fi（国家码 `US`，扫描/连接/浏览正常）、双卡就绪 + 中国联通 5G NR 注册 + `en1` 纯 5G 浏览网页 + TrustZone QTEE（`qteels rc=0`）、`BQ27Z561` 电量与温控（SoC 热点 `54.6–55.7°C`）。
  - **已知遗留**：① **语音备忘录**点击红色录制按钮后立即停止（内核 `WCD9395` 自采 94080 帧 `bad=0`，但录音未进入持续采集）；② **电话（VoNR / VoLTE）**拨号可弹出呼叫界面但停留在 `Calling` 无法接通（日志 `voice: call 1 state=1 dir=1 type=2 mode=4`），作为被叫时提示无法接通，基带 VoNR/VoLTE 与 IMS 语音链路仍待移植完善。详见 `EVIDENCE_LEDGER.md` H-167 / A-33。

## 2026-12-25 H-168 / A-34：ADSP GLINK / IPA 稳定化与 VoNR/VoLTE 双向呼通真机实测（`kernel-0129`）

- **代码与 CI（`main` `1f83aaf`）**：合入 `patches/kernel-0129-fix-adsp-glink-mic-and-ipa-gsi-ev-ring.patch`（`adsp_sm8750.c` 处理 `GLINK_READ_NOTIFY (13)`/`GLINK_SIGNALS (15)` + `smem_rd32()` `dmb sy` + 踢门铃与 500 ms SMP2P 监控；`audio_sm8750.c`/`mic_sm8750.c` 串行化 SMMU bypass 与 `mic_ring_flush()` + 125 ms 预热；`ipa.c` 在 `channel_events()` 中先敲 `event_doorbell()` 再敲 `channel_doorbell()` 并补 GSI 5.0 错误诊断；`modem_sm8750.c` 在 `ims_wds` 启动时修复 bitmap）。CI `check` run `51714903581` = PASS，`kernel` run `51714903562` = PASS。
- **真机 RAM 实测（`Full-1f83aaf.xnup`，30.62 MiB，`32,110,272 B`，`sha256=3c9d6a8ff9c9d283…`，经 `boot-p8-adb-aid8023.img` + `UEFI000001` 纯 RAM 启动、零分区写入）**：
  - **已实测通过**：① **ADSP GLINK 运行期冻结彻底消除**：`adsp8750: SMP2P slave-kernel runtime change: 0x2 -> 0x6`、0 次 `GLINK RX unknown`、0 次 ADSP 崩溃，`ssc` 持续上报 **32,620+ 条**报告，自动亮度恢复正常；② **MPSS `ERR_FATAL` 与 IPA GSI `0x03035000` 彻底消除**：全程约 19 分钟 **0 次 `SMP2P 0x106`、0 次 `ERR_FATAL`、0 次 `gsi-err-poll`**，双卡持续驻留中国联通 `460-1` 5G NR（`-87..-107 dBm`，3–4 格），`en1` 累计收发 **10,289 TX / 57,432 RX 帧（约 80.2 MB）** 且 0 IPA/GSI 错误，纯 5G 浏览网页快速稳定；③ **VoNR/VoLTE（`mode=8`、`type=2`）双向呼叫信令接通**：主叫 `state=4 -> 1 -> 5 -> 3 (CONNECTED)`、被叫 `state=2 (INCOMING)` → `callservicesd[124]: iOS took the incoming call (ringing)`，且通话期间蜂窝信号不再消失；④ 双 `CS35L43` 外放、`CS40L26` 震动、Metal 2 桌面、`BQ27Z561` 电量与温控（SoC 热点约 `52.3–54.9°C`）均正常。
  - **5 项遗留问题与日志根因**（无原始日志/个人信息入库）：
    1. **短信（`MobileSMS`）打开全白**：`imagent[140]` 经 `/dev/hakios-sms` + `MessagesBlastDoorService[442]` 实际已收到 `10010` 短信（95 字符）并交由 `SMSServiceSession`；随后 `IDSFoundation`（`IDSAWDSubmitBlockAsync`）绕过 ObjC `APSConnection` mock 直接在 `ApplePushService` 内向未运行的 `apsd` 发起同步 XPC（`xpc_connection_send_message_with_reply_sync`），导致 `imagent` 主队列死锁（`STALLED at tick=51`），进而阻塞 `MobileSMS[495]` 的 `requestSetupXPCObjectWithClientID:...` 同步调用。
    2. **通话 UI 缩入灵动岛 / 缺少全屏拨号界面**：`callservicesd[124]` 提示 `CXStartCallAction (CallKit sees delegate nil)`，且 `runningboardd[29]` 强杀 `InCallService[401]`（`SIGKILL namespace 15 code 0x2182baad`）；在通话 1 活跃期间 `MobilePhone` 重复拨号返回 `call=nil`。
    3. **来电无铃声 + VoNR 接通后无双向语音（对方听不到声音）**：3 次来电均未触发 `audio8750: speakers ON`；VoNR `state=3` 仅完成 QMI Voice / IMS 信令，SM8750 尚缺 ADSP AudioReach Modem Voice 语音通路（`MVM/CVS/CVP` 或 MPSS vocoder 与 ADSP 扬声器/麦克风桥接），且麦克风硬件自采仍满量程饱和。
    4. **语音备忘录点击录制立刻停止 + `mic8750` 满量程饱和**：`VoiceMemos[485]` 通过 `AVAudioSession setActive=1`、权限与 `AVAssetWriter startWriting -> 1`，但未触发 `Codec StartIO`（伴随 `Codec` 缺少 `'dsOr'`/`'aerE'`/`'cfsz'`/`'evAd'`/`'evAS'`/`'dsHS'`/`'srnd'` 属性）；内核 `mic8750` 在 125 ms 预热后 6 通道仍饱和于 `32767/32768`。
    5. **状态栏 `5G` 图标偶发消失（实际 5G 仍可上网）**：内核全时段保持 `NR 3–4 bars`、`data=1` 与 `en1` 正常流量（累计 80.2 MB），问题位于 UI 层（`STUIStatusBar` 局部更新或灵动岛 pill 挤占，同时 `ims_wds` 在运行中停止了辅 PDN 但 MPSS 仍保持 IMS 呼叫可用）。详见 `EVIDENCE_LEDGER.md` H-168 / A-34。

## 2026-12-25 H-169 / A-35：语音备忘录真实录音、短信修复、全屏拨号/回拨、原生铃声与语言重启防死锁真机验收（`kernel-0130`，`07e8be4`..`990ffe9`）

- **代码与 CI（`main`）**：
  - `07e8be4`（`kernel-0130`，CI `kernel` `51736687941` / `check` `51736687938` / `cellular-dylib` `51736687994` = PASS）：[tools/inject_sms.m](tools/inject_sms.m) 内联 + GOT `apsd sync-XPC guard`；[tools/inject_calls.m](tools/inject_calls.m) `InCallService` 全屏拉起与原生 `Reflection.m4r` 来电铃声；[tools/inject_cellular.m](tools/inject_cellular.m) 状态栏 `5G` 刷新；[patches/kernel-0130-fix-mic-sm8750-capture-and-probe.patch](patches/kernel-0130-fix-mic-sm8750-capture-and-probe.patch) 扩展 `mic8750` 8 通道探针并自动选择非饱和模拟麦（`SWR_MIC0..3`）。
  - `85b0d93`（CI `kernel` `51740965130` / `check` `51740964990` / `cellular-dylib` `51740965048` = PASS）：`ringtone_deactivate_session()` 在挂断后释放 `callservicesd` 音频会话（修复 VoiceMemos `561017449 '!pri'`）；状态栏次卡阈值放宽至 `sim2 >= 1`。
  - `b338c14`（CI `kernel` `51745950446` / `check` `51745950326` / `cellular-dylib` `51745950524` = PASS）：`VoiceMemos` 侧 `ActivityKit`/`BoardServices` 同步 XPC 与 `BSServiceConnection` 拦截，`CTXPCMobileEquipmentInfoRequest` 与 `getActivationPolicyState:` 应答。
  - `5a89b16`（CI `kernel` `51755896400` 5/5 编译 Job PASS / `check` `51755896346` / `cellular-dylib` `51755896325` = PASS）：将 `ActivityKit`/`ChronoServices`/`sessionservices` 同步 XPC 与 `BSServiceConnection` 防护扩展至 `SpringBoard`/`InCallService`/`MobilePhone`（解决更改语言重启黑屏死锁）；`tu_launch_fn` 直拨修复「最近通话」历史号码回拨；主队列强化去电全屏 `InCallService` 拉起；修正 `CTMobileEquipmentInfo.setBaseVersion:`。
  - `990ffe9`（CI `kernel` `51760837471` 5/5 编译 Job PASS / `check` `51760837414` / `cellular-dylib` `51760837364` = PASS）：收紧 `com.apple.chrono`/`chronod`/`chronoservices` 匹配消除 `locationd.synchronous` 误拦截；补充 `HasBaseband`/`BasebandVersion` 混淆键及双卡 `CTXPCServiceSubscriptionContext`/`CTCellularPlanItem` 暴露。
- **真机 RAM 实测通过（全部仅 `fastboot boot` + `/ram/*.xnup`，零分区写入）**：
  1. **语音备忘录真实录音与回放（✅ 已完成验收）**：`mic8750` 稳定选中 `swr_mic2/3`（`live=1 bad=0`，告别 `32768` 死值），`b338c14` 起实测录制 **`1,256,640` 帧**、波形随人声跳动、停止后回放有声，且 `990ffe9` 回归正常。
  2. **短信（`MobileSMS` + `imagent`，✅ 已完成验收）**：`07e8be4` 起彻底消除白屏卡死并实测收发短信，`990ffe9` 回归正常。
  3. **全屏拨号 UI + 最近通话历史回拨 + 原生来电铃声（✅ 信令与 UI 通过）**：拨号盘拨打 `10010` 与「最近通话」回拨均稳定弹出全屏 `InCallService` UI，来电正常播放原生 `/Library/Ringtones/Reflection.m4r` 并在挂断后停止释放会话。
  4. **状态栏双卡 + `5G` 图标常驻（✅ 已完成验收）**及**更改语言注销重启恢复亮屏（✅ 已通过）**；桌面/Metal 2、双 `CS35L43` 外放、`CS40L26` 震动、自动与手动亮度、双频 Wi-Fi、纯 5G 高速上网均无回归，全程 0 panic / 0 `ERR_FATAL` / 0 `gsi-err-poll`。
- **遗留待办项**：
  1. **通话接通后双向语音**（VoNR/VoLTE `state=3` 仍无通话声音）：待在已验证可用的 `swr_mic2/3` + 双 `CS35L43` 基础上桥接 SM8750 **ADSP AudioReach Modem Voice** 通路。
  2. **设置 → 关于本机 / 蜂窝网络双卡详情明细**：已显示 `Front SIM`/`Back SIM`/`No SIM restrictions`，但区块内部明细与调制解调器固件栏仍为空白，且蜂窝网络页面尚未正确渲染双卡卡片。
  3. **截图保存与长按组合键关机 GUI**：短按电源 + 音量上键可触发快门音并唤醒 `ScreenshotServicesService`，但未落盘至相册；长按组合键（`buttons:` 已正常上报 1.5–6.7 s）未弹出关机滑块界面。详见 `EVIDENCE_LEDGER.md` H-169 / A-35。

## 2026-12-25 H-170 / A-36：真实基带/MCC/MNC/IMS 合规透出、截图存相册、长按关机 GUI 与双卡单活根因分析（`kernel-0131`，`375583d`..`9bc46a1`）

- **代码与 CI（`main`）**：
  - `375583d`（`kernel-0131`，CI `kernel` `51797108620` 6/6 PASS / `check` `51797108448` PASS / `cellular-dylib` `51797108459` PASS）：[patches/kernel-0131-modem-real-baseband-mcc-mnc-ims-sysctls.patch](patches/kernel-0131-modem-real-baseband-mcc-mnc-ims-sysctls.patch) 新增 QMI `DMS_GET_DEVICE_REV_ID (0x0023)` 与 `mpss.c` sysctl `kern.hakios.cellular_baseband`、`cellular_mcc`、`cellular_mnc`；[tools/inject_cellular.m](tools/inject_cellular.m) 移除 `SM8750-MPSS` 回退、运营商 MCC/MNC 硬编码表及 VoLTE 写死 `YES`（改绑 `ims_registered == 2 && ims_voice >= 1`）。
  - `9bc46a1`（CI `cellular-dylib` `51802813774` PASS / `check` `51802813677` PASS）：[tools/inject_calls.m](tools/inject_calls.m) `sb_capture_fb_uiimage()` 扫描活体 `backboardd` BGRA swapchain（`IOSurfaceGetSeed` 择优）并经 `PHPhotoLibrary performChanges` 直存相册；[tools/inject_cellular.m](tools/inject_cellular.m) 隐藏虚假「关闭蜂窝网络」、接入 `PSUITurnOnThisLineSpecifier`、`notify_post("com.hakios.cellular.prefs.changed")` 状态栏同步与 `PSUICellularController specifiers` 追踪。
- **真机 RAM 实测通过（全部仅 `fastboot boot` + `/ram/*.xnup`，零分区写入）**：
  1. **真实基带与关于本机（✅ 已完成验收）**：日志实证 `QMI DMS: device rev "MPSS.DE.7.0.c5-00042-PAKALA_GEN_PACK-1.119719.115.185927.3  1  [Nov 24 2026 13:04:42]" (result 0 error 0)`、`中国联通 (460-1), -76 dBm (NR), 4 bars`、`IMS registration status=2, voice=2 sms=2`；关于本机正确显示真实版本与正/背面双卡信息，零伪造 IMEI/MEID/ICCID/号码。
  2. **短按截图真实画面并保存至相册（✅ 已完成验收）**：左下角缩略图显示真实屏幕画面，`SpringBoard: direct PHPhotoLibrary save -> ok=1 err=nil`，打开「照片」确认已保存。
  3. **长按组合键关机 GUI（✅ 已完成验收）**及**切换地区不再卡死（✅ 已通过）**；桌面/Metal 2、双 `CS35L43` 外放、`CS40L26` 震动、自动/手动亮度、双频 Wi-Fi、纯 5G 上网、语音备忘录录音回放、短信、全屏拨号/历史回拨、原生铃声全部无回归，0 panic / 0 `ERR_FATAL`。
- **遗留待办与根因定位**：
  1. **通话接通后双向语音**（VoNR/VoLTE `state=3` 仍无通话声音）：待桥接 SM8750 **ADSP AudioReach Modem Voice** 通路。
  2. **双卡启停 / 数据与默认语音切槽未达基带底层**：UI 与状态栏同步已生效（`SIM slot 1 enabled -> 0 (s1=0 s2=1 data=2)`、`statusbar: synced`），但关闭主号后拨号仍走主号——根因为内核 `modem_sm8750.c` 目前是单活 Sub 0 架构（UIM 仅激活首张卡为 Primary GW，`WDS`/`IMSA`/`IMSS`/`WMS` 均固定 `BIND_SUB(0)`，`VOICE_DIAL_CALL` 未发 `VOICE_BIND_SUBSCRIPTION`，且 `/dev/hakios-voice` 与 `kern.hakios.cellular_mode` 尚未传递目标卡槽/每卡启停）。详见 `EVIDENCE_LEDGER.md` H-170 / A-36。

## 2026-12-26 H-171 / A-37：真双卡 DSDS 副卡 5G 上网与拨号实测通过、通话零污染保护（`kernel-0132..0135`）及 `kernel-0136` NR5G SA NAS / 禁用行 UI 修复

- **代码与 CI（`main`）**：
  - `1afd71e` + `828020c`（`kernel-0132`）：SM8750 真双卡 DSDS（`cellular_sim_mask` / `cellular_data_slot` / `cellular_voice_slot`、UIM 分槽启停、WDS/DSD/Voice/IMSA/IMSS/WMS 订阅绑定）、听筒路由、`modem_apps` GPR、5 GHz Wi-Fi（`ath12k`）。
  - `e561312`（`kernel-0133`）：DSDS 切换与初版 SM8750 语音音频图试验（实测精简 2 模块 `SCENARIO=3` VCPM 会死锁 ADSP `APM`）。
  - `d5297c0`（`kernel-0134`，CI `check` `51881879813` / `kernel` `51881879807` / `cellular-dylib` `51881879711` PASS）：并发双槽 `ims_pdn[2]`（slot 0 → MUX 2 `pdp_id=1`，slot 1 → MUX 3 `pdp_id=2`）、`nas.c` 忽略非请求 `0x24` (`flags==4`)、`adsp_sm8750.c` `gpr fail` 限流、`audio_sm8750.c` 语音 token 过滤与 `kern.hakios.voice_audio_enable` 开关、About `已关闭` / `Off`。
  - `dfa4c21`（`kernel-0135`，CI `check` `51887207910` / `cellular-dylib` `51887207930` / `kernel` `51887207982` 6/6 PASS — **当前真机已验收基线**）：修复 `uim_receive()` 与 `sim_reprobe_us` 在 DEACTIVATE 时误清 `nas_ctl_asked`（新增 `uim_prov_act_pending_mask` + `nas_ctl_pending_mask`）、修正 `imsa`/`imss` `BIND_SUB` 日志、`g_voice_audio_enable = 0` 默认关闭（支持 `voice_audio=1` 显式开启）、`my_plan_cell_refresh()` 居中标签补齐。
  - `2bc1b89`（`kernel-0136`，`143 patches`，CI `check` `51892603907` / `cellular-dylib` `51892603933` PASS、`kernel` `51892603983` 构建中）：`nas.h`/`nas.c` 增加 `0x0045` 响应日志并轮询解析 `0x004D` (`NR5G TLV 0x4A` + LTE/WCDMA/GSM)；`modem_sm8750.c` 在 `UIM_CHANGE_PROVISIONING_SESSION` 完成后经 `nas_rebind_pending` 重绑 `nas_client` & `nas_ctl_sub`；`inject_cellular.m` 修复 `selectedPlanItems`、禁用行强制 `PSUICellularPlanTableCell` 并显式可见、About 背面 SIM 补齐 `蜂窝网络技术`。
- **真机 RAM 实测通过（`Full-dfa4c21.xnup`，`32,206,336 B` / `30.71 MiB`，`sha256=9ccb5cb6d7e19623…`，经 `work/realdevice/p8-adb-aid8023/boot-p8-adb-aid8023.img` 纯 RAM 启动，`42 checks, 0 failed`）**：
  - 关闭主号并关闭 Wi-Fi 后，**副卡（Slot 2）可正常打开网页与拨打 `10010`**；
  - 拨打 `10010` 并挂断后，**双 `CS35L43` 外放与语音备忘录录音/回放均保持正常**（不再被 ADSP 语音图死锁破坏）；
  - 关于本机正面 SIM 卡 4 行均干净显示 `已关闭`；
  - 5 GHz Wi-Fi 加入与上网、震动、自动/手动亮度、短信、短按截图存相册、长按组合键关机 GUI（机主已抓日志核实原生 Face ID iPhone 逻辑正确）、纯 5G 上网、真实基带版本全部回归通过。
- **遗留问题与交接**：详见 [docs/HANDOFF.md](docs/HANDOFF.md)（① `kernel-0136` 待真机复测禁用主卡行空白与副卡 `无服务`/1 格；② 空载 CPU 0/1 持续 ~70% busy、`timer reads trapped: 51k–95k/s`、`th_trip=580/th_clear=500` 锁 `cap=0` 导致机身明显发烫；③ 通话双向语音待按 `Mi_acdb_cal.acdb` 完整实现多 SG + IMCL `0x08001061` + MDSP 语音信箱）。

## 2026-12-26 H-172 / A-38 和 H-173 / A-39

机主确认 `423ff4b` 待机发热和流畅度改善，控制中心控件对齐、下拉顺畅，双卡被叫均弹出全屏界面。Wi-Fi 连接时隐藏 5G，关闭后图标残留。电池图标消失且出现 1% 误报。控制中心只显示一张卡、数据按钮灰色。地图定位和通话双向声音仍不可用。

`957b6d7` 增加真实链路检查、主电池项更新、容量读取异常处理、控制中心订阅查询和定位启动诊断。静态门禁通过 150 个补丁，容量处理通过 9 个本地用例。详细复测步骤见 [交接文档](docs/HANDOFF.md)。

H-173 的三项 CI 均通过。纯 RAM 启动 `VoiceTest-957b6d7`，42 项启动检查通过。状态栏主电池项和 SOC 一致，位置服务仍崩溃。版本和复测证据见 [H-173 交接](docs/HANDOFF.md)。

机主复测确认 H-173 电池开机正常随后变为 0，Wi-Fi 关闭后图标残留，控制中心单卡且数据按钮灰色。地图无法定位，语音备忘录呼啸、通话双向无声。以上功能均未验收。

## 2026-12-26 H-174 / A-40

`5dc3ccb` 发布 en0 链路、复读电量跳变、延时恢复轮询、更新电池项和副卡标签。151 个补丁通过静态门禁，GCC 和 Clang 19 下均通过 19 个电量测试。实测见 [交接文档](docs/HANDOFF.md)。

普通包通过 42 项纯 RAM 启动检查，蜂窝数据会话已建立。H-174 已确认设置中关闭 Wi-Fi 后图标消失、5G 恢复。控制中心单卡与蜂窝按钮灰色仍在。电池图标恢复后出现误报，日志捕获 89% → 0% → 89%。

## 2026-12-26 H-175 / A-41

`c4952e4` 增加跨轮次异常电量确认。32 项本地测试分别在 GCC 和 Clang 19 下通过，静态门禁覆盖 152 个补丁。`d3f6ada` 另修正百分比文本丢失。最新上机仍为 H-174，控制中心照片仅见「副号」，同期日志显示双卡开启、默认数据为主卡。定位、双向通话和录音音质未验收。

## 2026-12-29 M1（`feat/k90-dualboot-media-camera`）：屏幕录制闭环验收与屏幕镜像实测固化（`d9f1fce`..`485fb62`）

- **最新纯 RAM 实机固化基线**：**`485fb62`**（`184 kernel + 8 OpenCore = 192` 补丁，CI `check` `52494157523` / `kernel` `52494157744` 均 `success`，内核 SHA-256 `83dcf48c22813898...`，载荷 `m1-485fb62.xnup` `35.94 MiB`，`cpus=7`，零分区写入）。
- **已实机验收通过 — 屏幕录制（ReplayKit）保存与相册回放**：
  - SM8750 Iris VPU35（`kernel-0184`）+ `MiniM2Scaler`（`kernel-0185`）+ `libhakios-vt.dylib` 完成控制中心录屏 `882×1920 avc1` 实时硬编、`creationRequestForAssetFromVideoAtFileURL:` 相册入库兜底（规避 tmpfs `move=1` 的 `PHPhotosErrorDomain:3302`）与临时文件清理。
  - 修复 `MiniM2Scaler` 在同步返回 `kIOReturnUnsupported`（Photos 播放视频时的 `420v -> [8v0` 格式）时重复触发 `sendAsyncResult64` 导致的 `backboardd` 二次回调 UAF 崩溃（`CA::WindowServer::msr_transfer_complete + 116`）；机主实测**录屏保存正常、相册打开回放正常**，全程 0 次 `backboardd` / `SpringBoard` / `Photos` 崩溃。
- **已连通待优化 — 屏幕镜像（AirPlay）**：
  - `mkxpc` FeatureFlags 求值（3,943 项开关、`AirPlay/airplayd=1`）+ `ath12k` `FIF_ALLMULTI`/GTK 组播修复 + Iris AVC `2880×1440` 上限扩展已打通局域网 AirServer 发现、连接与手机屏幕画面显示（`en0` 0 丢包）。
  - 机主实测确认**画质清晰度与流畅度尚未改善**：日志（`boot-m1-485fb62/m1-485fb62-retest.log`）证实 `airplayd` `DataRateLimits` 被拥塞控制从 `750 KB/s` 降至 `129 KB/s`（`~1.03 Mbps`）、`ExpectedFrameRate 60 -> 30`、`1206×2622` 首帧 IDR 仅 `9.8 KB`，留作后续专项优化（详单见 [docs/M1_DIAG_RCA_2026-12-28.md](docs/M1_DIAG_RCA_2026-12-28.md) §9 与 [docs/K90_ECOSYSTEM_ROADMAP.md](docs/K90_ECOSYSTEM_ROADMAP.md)）。

