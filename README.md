# HakiOS · 小米 15 Pro

**当前主线基线（`main` · 2026-12-31 · 含 `64ed7b2` 实机验收 · `199 kernel + 8 OpenCore = 207` 补丁 · 纯 RAM 零刷写）**　详见[生态对齐路线图](docs/K90_ECOSYSTEM_ROADMAP.md)、[M1 录屏与投屏验收](docs/M1_DIAG_RCA_2026-12-28.md)与[M2 蓝牙与隔空投送记录](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md)：
- **M1 已 100% 实机验收通过**：控制中心**屏幕录制**（SM8750 Iris VPU35 `882×1920` 硬编保存相册并正常回放，0 崩溃）与 **AirPlay 屏幕镜像**（`1206×2622` 实测 `DataRateLimits` 最高 `21.08 Mbps`、`en0` `40,845` 帧 0 丢包、滑动 `52.9–60.9 fps` / `10.5–21.58 Mbps`，清晰流畅）。
- **M2 与稳定性里程碑实机突破（`07908b9` / `c4de3f2` / `886462a` / `64ed7b2`）**：
  1. **蓝牙 6.0 与蓝牙耳机 A2DP 音频已实机打通（🟡 音量联动待修）**：`BTAudioHALPlugin.driver` + `bluetoothaudiod` + `com.apple.BTServer.avrcp.plist` + `pandora_sink` BT 放行后，实机验证蓝牙开关/重开、小米电视 6 位 SSP 配对、**蓝牙耳机连接与音乐/视频音频切至耳机播放（控制中心正常显示耳机输出图标）**；**遗留**：机身音量键 / 控制中心滑块暂未联动调节耳机音量。
  2. **地图与浏览器定位实机正常（🟡 后台 `gpsd` 偶发 `SIGABRT` 待清）**：`c4de3f2` 实机验证 **Apple 地图定位正常显示、Safari 浏览器正常显示当前位置**（后台 `gpsd` 偶发 `SIGABRT` 不影响当前地图/浏览器定位，待后续专项清理）。
  3. **Wi-Fi 长时稳定与切换修复（✅ 已通过）**：`c4de3f2` 修复 AWDL 静默后 `rxdma_err_dst_ring[0]` 无人收割导致共享 RXDMA 512 缓冲耗尽掉线的问题，实测 20+ 分钟 `link_lost=0`、`refill free 283..296`、`dmaerr 0..9`，机主实测确认不再掉线且重连正常。
  4. **隔空投送（AirDrop）双频发送已全面打通，接收端待收口（🟡 部分通过，`64ed7b2` 实机验收）**：
     - **`886462a`（5 秒静默宽限）**：将 AWDL ROC `dwell wait p50` 由 `1019 ms` 降至 **`13 ms`**，`with_peers` 达 `95.3%–100%`；
     - **`64ed7b2`（RFC 8200 IPv6 分片绕过 WCN7861 `1024 B` 离信道发送上限）**：将 `> 942 B` 以太网 QUIC UDP 报文按 8 字节对齐拆分为 `≤ 968 B`（802.11）标准 IPv6 分片（实机连续完成 **`1,088+`** 次 `1495 B` 全 MTU QUIC 分片传输）；机主实测确认 **5 GHz 本机 → iPhone 发现很快、对端弹窗/验证码正常、文件完整传完且连发第 2 次仍可正常找到对方**，**2.4 GHz 本机 → iPhone 同样顺利传完**；
     - **遗留未闭环项**：**另一台 iPhone → 本机（接收端）** 仍待收口（`64ed7b2` 实测 5 GHz 下对端未找到本机，2.4 GHz 下对端可找到本机并 4 次完成 `49970` TCP 握手但本机未拉起 `SharingViewService` 弹窗而一直等待；注：早期 `07908b9` 曾实测通过 2.4 GHz 弹窗+验证码快速收图）。

**历史基线入口**　`port/iphone17promax` [双网桌面回归与交付包](docs/FULL_RETEST.md)（`fefed35` 完成 4 轮纯 RAM 复测、控制中心残影修复与 5,139 文件缓存导出）；[O2 切档、RAM 缓存与 GPS 试验](docs/O2_GNSS_TRIALS.md)（`kernel-0180..0183`）。

**Xiaomi 15 Pro · `haotian` · SM8750 · Adreno 830**<br>
Darwin 26 / iOS 26.6.2 (`23G90`) · XNU 12377 · arm64e

[实机结果](#tested) · [生态路线图](docs/K90_ECOSYSTEM_ROADMAP.md) · [M1 录屏/投屏](docs/M1_DIAG_RCA_2026-12-28.md) · [M2 蓝牙/AirDrop](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md) · [交接文档](docs/HANDOFF.md) · [参考仓库](#references) · [分区准备](docs/PARTITIONS.md) · [部署指南](docs/DEPLOY.md) · [移植手册](docs/PORTING.md) · [故障排查](docs/TROUBLESHOOTING.md) · [English](README_EN.md) · [构建记录](https://github.com/soundmidsummer-cloud/haotian-hakios/actions)

本仓库维护小米 15 Pro 的板级描述、XNU 与 OpenDuet 补丁、Darwin 用户态适配和启动工具。上游源码按 [upstream.lock](upstream.lock) 检出。主线用 `fastboot boot` 临时加载启动镜像，Darwin 从手机上已有的系统卷启动。

> [!IMPORTANT]
> **仅适用于已核实的 haotian。** 参考设备为 2410DPN6CC。运行 iOS 桌面需要已解锁的引导程序和在 GPT 分区 `darwin2` 上部署的系统卷（XNU 节点 `/dev/ufs_darwin2`）。没有该卷时，可以在电脑完成源码校验，请停在上机步骤之前。仓库不提供 Apple 系统卷、设备身份或厂商固件。

## 从哪里开始

| 你的目标 | 入口 | 完成标志 |
|---|---|---|
| 第一次读代码，手边没有手机 | [校验源码与板级描述](docs/DEPLOY.md#source) | 补丁按顺序应用，板级检查通过 |
| 判断是否需要重新分区 | [手机端分区准备](docs/PARTITIONS.md) | 核对 LUN 0、GPT 名称、镜像容量及回读摘要 |
| 从 main 生成临时启动镜像 | [构建与打包](docs/DEPLOY.md#build) | 内核和 Metal 对应同一提交，镜像记录校验通过 |
| 已有完整 Windows 测试包 | [分项上机](docs/DEPLOY.md#windows) | 先验证桌面，再独立验证两种网络 |
| 排查卡 Logo、白屏、掉线或发热 | [按最后一个正常事件定位](docs/TROUBLESHOOTING.md) | 得到能复现问题的最小配置和脱敏记录 |
| 维护驱动或适配另一块板 | [移植顺序和验收条件](docs/PORTING.md) | 确认硬件来源、运行路径和回退方法 |

<a id="tested"></a>
## 小米 15 Pro 实机结果

**✅ 实测正常** 表示在 haotian 上实际完成了表中操作。**🟡 部分通过** 表示其中部分能力已通过实测、另有明确遗留项待修。**⚠️ 存在异常** 表示已收到故障反馈，修复后尚待复测。**待实现 / 待验证** 表示尚未实现或缺少完整本机实测。编号对应[历史实测记录](PORT_STATUS.md)，“机主实测”来自本机使用反馈。

| 功能 | haotian 状态 | 实测范围与限制 |
|---|---|---|
| 进入 iOS 桌面、Metal 2 渲染与 16 GB 内存窗口 | ✅ 实测正常 | H-170 至 H-172、`bb8269c`、`fefed35` 及 `64ed7b2`：SpringBoard 桌面流畅、更改语言注销重启恢复亮屏、切换地区不卡死、0 panic；`--mem-window 16gb` 在 16 GB 机型实测申请连续物理内存 **`13,280 MB`（`12.97 GiB`）**（较默认 `7.75 GiB` 扩充 `+5.22 GiB`，默认仍保持 `off` 安全兜底） |
| 屏幕显示与刷新率 | 🟡 部分通过 | **✅ 已通过**：原生 `1440×3200` OLED（逻辑 `1206×2622`）60 Hz 稳态显示 **`58.4–64.6 fps`**；**🟡 遗留**：面板 `o2_42_02_0a` 真 120 Hz 物理 TE 仍锁 `~60.3 Hz`（4 组 DCS 变体均未切频，日常保持 `fb_hz=60 dpu_hz=0`） |
| 触摸与实体按键 | ✅ 实测正常 | H-115 至 H-117、H-170 及 H-172 确认触控（`1439x3199 @ 125 Hz`）、电源键与音量键正常；**短按音量上+电源键截图（保存至相册）**与**长按组合键弹出原生「滑动来关机」GUI** 均已通过 |
| 双扬声器外放 | ✅ 实测正常 | H-164、H-168 至 H-172 及 `c4de3f2`（`acoustic-id 8023` + 13 GB RAM），双 `CS35L43` + AudioReach 外放及来电原生 `Reflection.m4r` 铃声正常，挂断通话与断开蓝牙耳机后均不失效 |
| 原生震动 | ✅ 实测正常 | H-159 至 H-163、H-168 至 H-172，`CS40L26` 桌面触觉震动正常 |
| 自动亮度与控制中心亮度滑块 | ✅ 实测正常 | H-168 至 H-172 与 `fefed35`，ADSP `ssc` 持续上报无冻结，自动与手动亮度均正常 |
| 传感器、自动旋转与气压计 | ✅ 实测正常 | H-172（`kernel-0140..0141`）：自动横竖屏切换正常、`BMP5` 气压计读数正常（`998.192 hPa`） |
| 定位（Apple 地图 / Safari 浏览器 / GNSS） | 🟡 部分通过 | **✅ 已通过（`c4de3f2`）**：机主实测确认 **Apple 地图定位正常显示、Safari 浏览器正常显示当前位置**；**🟡 遗留**：后台 `gpsd` 仍偶发 `SIGABRT`（不影响当前地图/浏览器定位，待后续专项清理） |
| Wi-Fi 上网（2.4 GHz / 5 GHz 与长时稳定） | ✅ 实测正常 | H-167 至 H-172、`c4de3f2` 及 `64ed7b2`：2.4 GHz 与 5 GHz 扫描、连接、Safari 浏览网页正常；`c4de3f2` 修复 AWDL 静默后 `rxdma_err_dst_ring[0]` 耗尽共享 RXDMA 512 缓冲导致的运行久掉线 / 「无法加入」，机主实测确认长时稳定不掉线且重连正常（`link_lost=0`、`refill free 283..296`、`dmaerr 0..9`） |
| SIM 检测、双卡 5G 注册与纯 5G 上网 | ✅ 实测正常（设置顶层显示待修） | **`fd5d99a` + `16dde6e`（`kernel-0167..0171`）双卡独立 NAS 固定、选卡与开关卡已验**：双卡均开时 `nas_client`/`nas_client2` 分别固定 SIM 1 / SIM 2（`dsds: NAS report slot 1, control slot 1`、`中国联通 460-1 NR 4 bars`）；`MobilePhone` / `MobileSMS` 顶部 `SIM 1 \| SIM 2` 选卡与 `wms: confirmed SMS slot` 守卫生效；关闭主卡/副卡时状态栏与控制中心单卡显示均正常（跨重绑缓存运营商名）；「关于本机」正/背面 SIM 信息及真实 QMI DMS 基带版本正常（零伪造标识）；**🟡 遗留**：设置顶层「Cellular / 蜂窝网络」仍显示 `Off / 关闭`（子页与控制中心按钮正常，`fefed35` 采样证实 ObjC 代理 0 命中，指向私有 C `_CTServerConnectionGetCellularDataSettings`） |
| 控制中心下拉菜单 | ✅ 实测正常 | **`fefed35`（`kernel-0178..0179`）4 轮实机验收通过**：控件对齐顺畅，左上角两行信号格 + 两行运营商（关闭单卡后正常切单卡），**上滑返回桌面无运营商丢失、重复或残影**（`tools/line_ui.m` 移除延迟重绘与无锚点回退）；蜂窝数据按钮呈绿色可点击且切换不回弹，飞行模式不误染绿色，右上角显示电量百分比 |
| 短信（信息） | ✅ 实测正常 | H-169 至 H-172 + `fd5d99a`：`imagent` `apsd` 内联同步 XPC 守卫（`inline=1`）消除白屏死锁；`MobileSMS` 打开及收发正常，支持顶部 `SIM 1 \| SIM 2` 线路选择与 WMS 确认守卫 |
| 语音备忘录（麦克风录音） | ✅ 实测正常 | `d602905`、`063ffc2`、`fd5d99a` 与 `16dde6e` 均已验证录音/回放以及通话挂断后自动恢复正常（通话专用 TX 增益与静音不影响语音备忘录） |
| 电话通话（VoNR / VoLTE） | ✅ 实测正常 | **`fd5d99a` + `16dde6e`（`kernel-0167..0171`）双向通话与静音已验收**：`echo_filter` 回声抑制（`matched=252`）、听筒 `12 dB` + 单声道 `/ 2`、宽音量曲线（`50%=0 dB, 100%=+12 dB`）、步进 `10%`、`echo_filter` 后 `tx_db=12` 增益及 64 位 `voice_soft_limit_i16`；**对方听我方声音清晰响亮、无回音**，**通话中静音（`kern.hakios.voice_mute` + `CXSetMutedCallAction`）对方完全无声、取消静音恢复清晰双向通话**，音量 +/- 与挂断后外放/语音备忘录均正常；支持顶部 `SIM 1 \| SIM 2` 选卡 |
| 屏幕录制（ReplayKit · M1） | ✅ 实测正常 | **`485fb62`（`kernel-0184..0185`，纯 RAM 实机验收通过）**：控制中心录屏经 SM8750 Iris VPU35 `882×1920 avc1` 硬编并通过 `PHAssetChangeRequest` 兜底成功保存至相册；修复 `MiniM2Scaler` `sendAsyncResult64` 二次回调 UAF 后，相册硬解回放正常，全程 0 次 `backboardd`/`SpringBoard`/`Photos` 崩溃，详见 [M1 实机验收](docs/M1_DIAG_RCA_2026-12-28.md) |
| AirPlay 屏幕镜像（M1） | ✅ 实测正常 | **`c4eb961`（`kernel-0184..0186`，纯 RAM 实机验收通过）**：`mkxpc` 完整求值 3,943 项 FeatureFlags 打通控制中心发现连接 + `kernel-0186` Wi-Fi TX 上行解限与 `ath12k` 突发扩容 + VPU35 High@5.1 VBR_CFR/QP 修复 + `MiniM2Scaler` 1:1 双平面 YUV `bcopy` 快路径；`1206×2622` 原生分辨率实测 `DataRateLimits` 上探 `21.08 Mbps`、`en0` `40,845` 帧 `0` 丢包、首帧 IDR `22.9 KB`、实际码率 `4.7–13.16 Mbps`（峰 `21.58 Mbps`）、滑动帧率 `52.9–60.9 fps`、编帧 `3.18–6.06 ms`、0 崩溃，机主实测确认文字图标清晰、滑动跟手 |
| 蓝牙（Bluetooth 6.0、配对与 A2DP 耳机音频 · M2-A） | 🟡 部分通过 | **`8a89136` / `25639ec` / `c4de3f2`（`kernel-0187..0200`，纯 RAM 实机验收）**：**✅ 已通过**：WCN7861 8 Mbps BT 6.0 + `BoardBluetooth` + `BTAudioHALPlugin.driver` + `bluetoothaudiod` + `BTServer.avrcp`；设置页开启扫描、关闭正常变灰不回弹不闪退、重开重扫列表、连接小米电视弹出 6 位 SSP 配对码、**连接蓝牙耳机后音乐/视频 A2DP 音频切至耳机正常发声且控制中心显示耳机图标**（`bluetoothd` 全程 0 崩溃，断开后双扬声器不回退）；**🟡 遗留**：① **机身音量键 / 控制中心滑块暂未联动改变耳机音量**（待 AVRCP Absolute Volume / 软件增益适配）；② **与另一台 iPhone 经典蓝牙直连配对仍报错/超时无弹窗**；③ 蓝牙耳机通话/麦克风（HFP/SCO）尚未验证 |
| 隔空投送（AirDrop）与照片分享（M2-B） | 🟡 部分通过 | **`07908b9` / `c4de3f2` / `886462a` / `64ed7b2`（`kernel-0187..0200`，详见 [M2 排障记录](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md)）**：**✅ 已通过**：照片分享面板秒开（根除 `0x8badf00d`）；AWDL 64 槽无锁 RX 环（`ring_full=0`）+ 5 秒静默宽限（`dwell wait p50 = 13 ms`、`peers > 0 = 100%`）+ 外层 `0x05ec` SNAP 解封 + TCP MSS=864 钳制 + **RFC 8200 IPv6 分片（`1,088+` 次 `1495 B` QUIC 包稳定分片为 `≤ 968 B` 802.11 绕过 WCN7861 `1024 B` 离信道发送硬上限）**；**`64ed7b2` 机主实测确认 5 GHz 本机 → iPhone（发现极快、对端弹窗/验证码正常、文件完整传完且连发第 2 次仍可找到对方）与 2.4 GHz 本机 → iPhone 发送均顺利完成**；**🟡 遗留**：**另一台 iPhone → 本机（接收端）**：`64ed7b2` 实测 5 GHz 下对端提示「未找到用户」、2.4 GHz 下对端可找到本机并 4 次完成 `49970` TCP 握手但本机未拉起 `SharingViewService` 弹窗而一直等待（注：早期 `07908b9` 曾实测通过 2.4 GHz 接收弹窗+验证码快速收图） |
| 温控、待机功耗与着色器缓存 | 🟡 部分通过 | **`fefed35`（`kernel-0178..0179`）4 轮纯 RAM 复测**：待机 SoC `41.1–43.8 °C`，`cache_dump.c` 递归导出全量 **5,139 文件 / `56.46 MB`**（`pipeharvest=9`、`aircache=2,126`、`ir3cache=807`、`nircache=2,197`）验收通过；**🟡 遗留**：全量缓存超出 `var.skel` 256 KiB / `32 MiB` 暂存上限（需 `init.c` 支持归档解压，仅装入缺 `air`/`nir` 子集时加载变慢且温度无改善）；残余 `GeneralMapsWidget`/`STExtractionService` 退出仍在 |
| UEFI 引导、常驻 ADB 与有线 USB | 🟡 部分通过 | **✅ 已通过**：`OpenDuet`（`opencore-0008`）+ 常驻 ADB（`UEFI000001` 推包、启动与串口日志采集）稳定可用；**未实现**：Darwin 运行态有线 USB 数据（`usbmuxd`）与 USB 充电器插拔识别 |
| NFC | 🟡 仅内核待机 | `kernel-0141`（`ST21NFC@0x08`）默认待机（`nfc_sm8750=0`，与触控无引脚冲突）；**未解决**：`nfcd` 被 `mkxpc.c` 屏蔽、`com.apple.nfcd.hwmanager` 被拦截，读卡/IRQ 与 Wallet/SE 适配未打通 |
| 电池电量与充电 | 🟡 仅只读电量计 | `kernel-0104`（`battery_sm8750=1`）已验证 TI `BQ27Z561@0x55` 只读 SOC/电压/电流/温度（1% 虚报已修）；**未解决**：无 USB 充电器插拔识别（`pmic_glink`/`battmgr`）、闪电/充电 UI 状态与快充/PD 充电管理，见[电池与充电专题](docs/BATTERY_CHARGING_BRINGUP.md) |
| 相机（Camera · M3） | 待实现 | `camerad` / `cameraispd` 被 `mkxpc.c` 屏蔽；尚未实现 SM8750 CCI/CSIPHY/IFE/传感器驱动，也未接入上游 `components/camera/` |
| 指纹 / 生物识别 | 待实现 | `biometrickitd` / `pearld` / `sepd` / `seputil` 被 `mkxpc.c` 屏蔽；无 Apple SEP 硬件，未移植屏下超声波指纹与 BiometricKit 适配 |
| App Store / Apple ID | 待实现 | 未打包上游 `components/apple-id/` 与 `sapd`（约 45 MB 超出 RAM 盘预算，需落盘 `/usr/local/sapd`）；`mobileactivationd` 未激活、`fairplayd` 不可用（禁将 `libhakios-mescal.dylib` 注入 `locationd`） |
| 双系统与 `/private/var` 数据持久化（M4） | 待实现 | 当前主线均为**纯 RAM 引导零刷写**，重启不保留 `/private/var` 数据；持久化方案（`ufs_write=1` / `var_apfs=1`）待 M3 后按需显式启用 |

**[离线整合、CI 核验与 RAM 验收手册](docs/OFFLINE.md)** · **`main` 与 `feat/k90-dualboot-media-camera` 同步** · **199 kernel + 8 OpenCore = 207 patches**（`docs/PATCHES.sha256` 221 项，含附属 `annibale`/`gpu2`/`uefi`/归档补丁）。

最新主线（`main`）真机已验收基线为 **`64ed7b2`**（`kernel-0184..0200`，199 kernel + 8 OpenCore = 207 补丁，使用 `acoustic-id 8023` + 13 GB RAM 的纯 RAM 启动方案 `boot-uefi-adb-aid8023-13g.img`）；详细证据、已通过项与遗留未闭环项见 **[工程交接文档](docs/HANDOFF.md)**、**[阶段验收记录](PORT_STATUS.md)**、**[证据台账](EVIDENCE_LEDGER.md)**、**[M1 验收](docs/M1_DIAG_RCA_2026-12-28.md)** 与 **[M2 排障记录](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md)**；复现方法见[分项上机](docs/DEPLOY.md#windows)与[长帧排查](docs/TROUBLESHOOTING.md#gpu)。

> **`main`（2026-12-31，已合并 `feat/k90-dualboot-media-camera` 与 `port/iphone17promax` 全部实机验收成果）**：最新纯 RAM 真机验收基线为 **`64ed7b2`**（`kernel-0184..0200`，累计 **199 kernel + 8 OpenCore = 207 补丁**）。① **16 GB RAM 窗口与缓存导出（`bb8269c` / `fefed35`）**：`--mem-window 16gb` 实机申请 `13,280 MB`（`12.97 GiB`）连续物理内存，控制中心返回桌面残影 4/4 轮验收通过，`cache_dump.c` 递归导出 5,139 文件 / `56.46 MB`；② **M1 已 100% 闭环**：控制中心屏幕录制（`485fb62`，VPU35 硬编存相册并正常回放）+ AirPlay 屏幕镜像（`c4eb961`，`1206×2622` 最高 `21.08 Mbps` / `52.9–60.9 fps` 清晰跟手）；③ **M2-A 蓝牙开关、SSP 配对与 A2DP 蓝牙耳机音频已实机验收**：`8a89136` 开关闭环、`25639ec` 小米电视 6 位配对码、**`c4de3f2` 蓝牙耳机配对连接后音乐/视频音频切至耳机正常播放且控制中心显示耳机图标**（遗留：耳机音量滑块/按键联动待修）；④ **Wi-Fi 长时稳定与地图/浏览器定位已实机验收**：`c4de3f2` 彻底修复 AWDL 静默后 `rxdma_err_dst_ring[0]` 耗尽 RXDMA 缓冲导致的掉线与「无法加入」（机主实测确认不掉线且重连正常，`link_lost=0`、`refill free 283..296`），且 Apple 地图与 Safari 浏览器定位均正常显示（后台 `gpsd` 偶发 `SIGABRT` 待清）；⑤ **M2-B AirDrop 双频发送全面打通，接收端待收口**：`886462a` 5 秒静默宽限将 ROC `dwell wait p50` 降至 `13 ms`、`peers > 0` 达 `95.3%–100%`；**`64ed7b2` 引入 RFC 8200 IPv6 分片绕过 WCN7861 `1024 B` 离信道发送硬上限（实测完成 `1,088+` 次 `1495 B` QUIC 分片），实机验证 5 GHz（发现快/弹窗验证/传完/连发第 2 次正常）与 2.4 GHz 本机 → iPhone 发送均顺利完成**；剩余仅「另一台 iPhone → 本机」接收端弹窗未拉起（5 GHz 未找到用户 / 2.4 GHz 4 次完成 TCP `49970` 握手但 `SharingViewService` 未拉起），详见 [`docs/M2_AIRDROP_BT_AWDL_2026-12-29.md`](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md) 与 [`docs/K90_ECOSYSTEM_ROADMAP.md`](docs/K90_ECOSYSTEM_ROADMAP.md)。

> **历史分段基线说明**：早期双卡通话/静音/控制中心基线为 `16dde6e`（`kernel-0170..0171`，178 补丁）；`port/iphone17promax` 16 GB 窗口与 5,139 文件缓存基线为 `bb8269c` / `fefed35`（`kernel-0174..0179`），六层产品 Profile 见 [`product/iphone17promax.json`](product/iphone17promax.json) 与 [`product/README.md`](product/README.md)（当前 active 仍为 iPhone 16 Pro `1206×2622`，iPhone 17 Pro Max 身份切换待本地 IDNT 就绪；`o2_42_02_0a` 物理 TE 仍锁 `~60.3 Hz`）。

## 启动链和文件边界

```text
主机 fastboot boot
  └─ OpenDuet → XNULoader → XNU
       ├─ md0                   引导 ramdisk、init、适配库与固件
       ├─ /dev/ufs_darwin2      已部署的 Darwin 系统卷
       └─ /private/var          默认使用内存文件系统
            init → mkxpc → launchd → backboardd / SpringBoard
```

默认配置下，重启会丢失内存数据卷中的修改。临时启动不执行刷写命令，运行中的系统、基带和设备固件仍可能改变持久状态。备份后再测试，保留可恢复的 Android 环境。**不要照搬其他设备的分区号、槽位、时钟或电源参数。**

## 代码地图

| 路径 | 职责 |
|---|---|
| [board.dts](board.dts) · [soc.dtsi](soc.dtsi) | 板级接线与 SoC 资源描述，配合[硬件矩阵](HARDWARE_MATRIX.md)核对 |
| [patches](patches/) · [uefi](uefi/) | 按目标维护内核、OpenCore 与独立 UEFI 修改 |
| [boot](boot/) · [启动接口](docs/BOOT_CHAIN_INTERFACE.md) | 组件交接、XNUP 布局、启动测试 |
| [tools](tools/) | mkxpc、图形测试、音频及蜂窝等用户态适配 |
| [scripts](scripts/) · [CI](.github/workflows/) | 同步、验证、构建、组装与采集 |
| [专题索引](docs/README.md) | 供应链、驱动专题、设备证据及历史实验 |

<a id="references"></a>
## 参考仓库与实测归属

下表链接到参考项目的固定版本。实机结论由各项目维护者报告，只适用于对应机型。点击项目名可核对原文和限制。

| 参考项目 | 该机型公开报告的可用功能 | 本项目参考范围 |
|---|---|---|
| [小米 15 · dada](https://github.com/superboyyy/hakios-arm64e-dada/tree/f1ae906fcc43ba8f763663257724ba938fb820ab) | 桌面、触摸、扬声器播放、GPU 渲染 | SM8750 时钟与 GPU 初始化。无线另参照 [dada V97i 源码归档](docs/DADA_NETWORK.md)，两者版本不同 |
| [REDMI K90 · annibale](https://github.com/iola1999/hackios-redmi-k90-annibale/tree/d334b078d52bf12e639ae7c63a76e32f9d9a4df5) | 多点触控、实体键、硬件渲染，部分图形场景仍在优化 | [AnnibaleMetal 构建](scripts/build-annibale-metal.sh)使用固定的内核与用户态源码。K90 的刷新率只适用于其测试条件 |
| [一加 Ace 5 Pro · PKR110](https://github.com/Fcaing/hakios-pkr110-ios26/tree/523fd89f14ca52f90584b551d780d649db1a7ae4) | 触控、按键、双频 Wi-Fi、蜂窝数据 | [跨机型对照审计](docs/PKR110_PORTING_AUDIT.md)。小米板级接线、供电及私有协议单独核验 |
| [红魔 10 Pro · NX789J](https://github.com/GIT-LINCC/nx789j-hakios-ios26/tree/983e37628dbc24e7e64622d621de0b0daad4566b) | 显示触控、GPU、Wi-Fi、5G/LTE 数据、VoLTE 和短信 | 文档结构、功能状态与部署说明。该机型的分区布局和测试结果不适用于 haotian |

## 上游与许可

基础组件来自 [HakiOS XNU](https://github.com/oosexgang/hakios-xnu-kernel)、[xnu-opencore](https://github.com/oosexgang/xnu-opencore) 和 [xnu-uefi](https://github.com/oosexgang/xnu-uefi)。上游版本与参考源码分别见 [upstream.lock](upstream.lock) 和各组件构建脚本。

各部分的 MIT、APSL 2.0 归属见 [NOTICE.md](NOTICE.md)。本项目为独立研究，与 Apple、Qualcomm、Xiaomi 无隶属关系。
