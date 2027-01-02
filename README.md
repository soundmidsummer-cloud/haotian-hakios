# HakiOS · 小米 15 Pro

**当前主线基线（`main` · 2027-01-02 · 整合 `64ed7b2` + `aa42044` + `36c8ad5` + `90bc5b1` + `47fb23e` + `f02aac2`/`0325988` + `d195f9f`/`d73cfeb` + M4 `f4e462b`/`109f9a2` 实机验收 · `236 kernel + 8 OpenCore = 244` 补丁 · `annibale/0001..0007` · 默认纯 RAM 零刷写，M4 持久化与双系统按需显式开启）**　详见[生态对齐路线图](docs/K90_ECOSYSTEM_ROADMAP.md)、[O2 120 Hz / LTPO / 零拷贝验收](docs/O2_120HZ_TRIALS.md)、[M1 录屏与投屏验收](docs/M1_DIAG_RCA_2026-12-28.md)与[M2 蓝牙与隔空投送记录](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md)：
- **显示 / 触控 / GPU 全链路 120 Hz 实机突破（`4ce8e70` + `aa42044` 已并入主线 `kernel-0203..0221` + `annibale/0005..0007`，全部显式开关 opt-in，默认保持 60 Hz 安全基线）**：
  1. **O2 原生 120 Hz + 硬件 LTPO `120↔60 Hz` 空闲降频（`fb_still=1`）**：两轮独立真机复验通过（`o2_track_windows=299/299 ok=1`，`latch taken=3585 dropped=0 estimated=0`；次轮 `5,518` 帧 `TE=5516/5518` `dropped=0`），两轮合计 **`15` 次 `120→60 Hz` 降频 + `15` 次 `60→120 Hz` 唤醒**（含 `7` 次手指按下瞬时唤醒、0 失败、肉眼零闪烁/零亮度跳变），硬件 TE 实证 **`verified 60Hz idle TE dt_us=16564–16600`（`60.24–60.37 Hz`）**。
  2. **`fb_direct=1` DPU 零拷贝直扫 + Memoryless 第二附件（`annibale/0005..0007`）**：独立只读 Stage-1 SMMU `CB 6` 直扫离散 IOSurface，两轮实测 **`3,684～5,176+` 帧零拷贝直扫（`99.97%–99.98%` 命中、`0` SMMU fault）**、`ready→taken` `p50=6.03 ms / p95=8.20 ms`、1-beat (`≤10 ms`) 命中率最高 **`99.8%`**、GPU `fence p50=252.0 ms/s`（降 35%）、`backboardd` GPU 长尾 `p95` 由 `31.74` 压至 **`14.31 ms`（`-54.9%`）**。
  3. **S3910P 240 Hz 硬件报点 + 1 ms / 1000 Hz 活跃轮询（`touch_rate=240 touch_fast=1`）**：活跃手势报点间隔降至 **`p50=5.23–5.36 ms (186–191 Hz)` / `p25=4.40 ms` / `p10=4.28 ms`**（较默认 120 Hz `8.9–15.8 ms` 几乎减半），HID 送达 **`p50=0.127–0.143 ms`**，端到端 `touch→120 Hz 锁存` `p50=13.31–14.07 ms`。
  4. **5,526 文件 Memoryless 预热着色器缓存（`cache_seed=1`）**：`backboardd` 292 管线 **`188 ms`** / `SpringBoard` 118 管线 **`165 ms`**，运行时 `ir3` 命中 **`99.6%–100%`**，活跃 `>=110 fps` 达 **`18.2%`**（`max 121 fps`），TSENS 峰值 **`61.9–64.2°C`**。
- **M4 双系统与 `/private/var` 数据持久化已实机跑通（`f4e462b` + `06d209d` / `91ff0ce` / `109f9a2`，`kernel-0234..0237`，全部显式开关 opt-in，默认仍保持纯 RAM 零刷写）**：
  1. **阶段 1（`f4e462b` / `kernel-0234`）：分区锁定持久化 `/private/var` APFS（`ufs_write=1 var_apfs=1`）**：复用现有 `darwin_var`（`sda36`，4.90 GiB，零改写 LUN 0 GPT），硬件写门禁锁死仅放行 `darwin_var` LBA 的 `WRITE(10)` 与 `SYNCHRONIZE CACHE(10)`，支持 5,526 预热缓存一次性落盘与退出同步；连续两轮真机重启实测 `xid 1 → 15,583 → 22,146`，Wi‑Fi 自动重连、中文系统语言、蓝牙配对与 6,496 条着色器缓存完整保留，事后 LUN 0 主备 GPT 哈希 100% 未变、全盘 `apfsck -cw` 0 损坏（`14,641` 文件、`1.75 GB` 已用）。
  2. **阶段 2（`109f9a2` / `kernel-0235..0237`）：完全离线 `boot_b` 双系统与 GOP 5 秒音量键启动菜单（`dualboot_menu=1`）**：仅刷写 `boot_b`（`sde49` 96 MiB，Android `boot_a` 零触碰且 PC 完整备份）；`XNULoader` 直接向 GOP 帧缓冲绘制 5 秒可视化启动菜单（音量上/下选、电源键确认）、从 ABL FDT 提取 `/chosen/hakios,panel`；高通 SM8750 LUN 4 主/备 GPT + `bBootLunEn`（`1↔2`）硬件切槽经真机 `IBootControl` 抓包 100% 逐字节验证，配合 Android 侧 [haotian-switch-slot.sh](scripts/haotian-switch-slot.sh) 与 1 核极速切槽 + `reboot_now()`；真机跑通完全脱离电脑的 **Android `_a` → 5 秒 GOP 菜单 → 独立 8 核 iOS 26.6.2 → 重启菜单 `[2]` ~2～3 秒硬件切槽自动冷重启直回原厂 Android `_a`** 完整闭环。
  3. **M4 已知后续体验优化项**：① 持久化 `/private/var` 下 `PosterBoard` 触发 `no data store after 30 s`（实测阻塞约 67 秒），导致进入 iOS 桌面之前黑屏偏久；② 独立 `boot_b` 滑动时偶发轻微局部闪烁/撕裂与图标重载，单列为后续专项优化。
- **M1 已 100% 实机验收通过**：控制中心**屏幕录制**（SM8750 Iris VPU35 `882×1920` 硬编保存相册并正常回放，0 崩溃）与 **AirPlay 屏幕镜像**（`1206×2622` 实测 `DataRateLimits` 最高 `21.08 Mbps`、`en0` `40,845` 帧 0 丢包、滑动 `52.9–60.9 fps` / `10.5–21.58 Mbps`，清晰流畅）。
- **M2 与稳定性里程碑实机突破（`07908b9` / `c4de3f2` / `886462a` / `64ed7b2` / `47fb23e` / `d195f9f` / `d73cfeb`）**：
  1. **蓝牙 6.0、A2DP 耳机音频、音量调节与自动重连已实机打通（🟡 iPhone 经典配对与 HFP 麦待修）**：`BTAudioHALPlugin.driver` + `bluetoothaudiod` + `BTServer.avrcp` + `kernel-0228`（UART 故障自恢复 + `BT_Q_NO_SCO` 防卡死）+ `kernel-0233`（`BT_Q_PAGESCAN` 翻译 ACI/BCM Page Scan VSC 并保活 `0x0c1a` + 蓝牙持久化目录）后，实机验证蓝牙开关/重开、小米电视 6 位 SSP 配对、**蓝牙耳机连接、音乐/视频播放、音量调整、开关蓝牙或耳机开关后自动重连**，以及**连接蓝牙耳机时语音备忘录自动回退本机麦录制且保持耳机不断连**；**遗留**：与另一台 iPhone 经典蓝牙直连配对仍超时/失败，蓝牙耳机 HFP/SCO 麦克风尚未实现。
  2. **日常交互专项全部实机打通（`47fb23e` + `d195f9f` + `d73cfeb`）**：**通话默认听筒出声与免提切换**（`kernel-0228`）、**闹钟原生弹窗**（`liveactivitiesd` + `SpringBoard` ActivityKit 放行）、**桌面天气小组件点击响应**（`chronod` 取消默认屏蔽 `WeatherWidget`）与**短信底部回复输入框及收发回执**（`IMCTSMSUtilities` 默认短信应用守卫 + `CTMessage._replyEnabled` / `IMDCTMessageDictionarySendEnabledKey`，实测 `shouldShowEntryView=1 / joinState=3` 并收到对方送达回执）均已实机通过。
  3. **地图与浏览器定位实机正常（🟡 后台 `gpsd` 偶发 `SIGABRT` 待清）**：`c4de3f2` + `36c8ad5` 实机验证 **Apple 地图定位正常显示、Safari 浏览器正常显示当前位置**，`kernel-0224` 消除 `23G90` `locationd` 崩溃（`2 → 0`）；后台 `gpsd` 偶发 `SIGABRT` 待后续完整卫星适配（可选 `gpsd_compat=1`）。
  4. **Wi-Fi 长时稳定与切换修复（✅ 已通过）**：`c4de3f2` 修复 AWDL 静默后 `rxdma_err_dst_ring[0]` 无人收割导致共享 RXDMA 512 缓冲耗尽掉线的问题，实测 20+ 分钟 `link_lost=0`、`refill free 283..296`、`dmaerr 0..9`，机主实测确认不再掉线且重连正常。
  5. **隔空投送（AirDrop）双频发送已全面打通，接收端待收口（🟡 部分通过，`64ed7b2` 实机验收）**：
     - **`886462a`（5 秒静默宽限）**：将 AWDL ROC `dwell wait p50` 由 `1019 ms` 降至 **`13 ms`**，`with_peers` 达 `95.3%–100%`；
     - **`64ed7b2`（RFC 8200 IPv6 分片绕过 WCN7861 `1024 B` 离信道发送上限）**：将 `> 942 B` 以太网 QUIC UDP 报文按 8 字节对齐拆分为 `≤ 968 B`（802.11）标准 IPv6 分片（实机连续完成 **`1,088+`** 次 `1495 B` 全 MTU QUIC 分片传输）；机主实测确认 **5 GHz 本机 → iPhone 发现很快、对端弹窗/验证码正常、文件完整传完且连发第 2 次仍可正常找到对方**，**2.4 GHz 本机 → iPhone 同样顺利传完**（注：连接另一台 iPhone 的个人热点时，苹果机制本身禁止热点宿主开启 AWDL 发现）；
     - **遗留未闭环项**：**另一台 iPhone → 本机（接收端）** 仍待收口（`64ed7b2` 实测 5 GHz 下对端未找到本机，2.4 GHz 下对端可找到本机并 4 次完成 `49970` TCP 握手但本机未拉起 `SharingViewService` 弹窗而一直等待；注：早期 `07908b9` 曾实测通过 2.4 GHz 弹窗+验证码快速收图）。

**历史基线入口**　[O2 120 Hz / LTPO / 零拷贝验收](docs/O2_120HZ_TRIALS.md)（`4ce8e70` / `aa42044`）；[双网桌面回归与交付包](docs/FULL_RETEST.md)（`fefed35` 4 轮纯 RAM 复测与 5,139 文件缓存导出）；[O2 切档、RAM 缓存与 GPS 试验](docs/O2_GNSS_TRIALS.md)（`kernel-0180..0183`）。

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
| 启用 M4 持久化 `/private/var` 或离线 `boot_b` 双系统 | [M4 持久化与双系统部署](docs/DEPLOY.md#m4-dualboot) | 完成 LUN 0/4 与 `boot_a/b` 全备份，验证 `darwin_var` 与 GOP 5 秒菜单往返切槽 |
| 排查卡 Logo、白屏、掉线或发热 | [按最后一个正常事件定位](docs/TROUBLESHOOTING.md) | 得到能复现问题的最小配置和脱敏记录 |
| 维护驱动或适配另一块板 | [移植顺序和验收条件](docs/PORTING.md) | 确认硬件来源、运行路径和回退方法 |

<a id="tested"></a>
## 小米 15 Pro 实机结果

**✅ 实测正常** 表示在 haotian 上实际完成了表中操作。**🟡 部分通过** 表示其中部分能力已通过实测、另有明确遗留项待修。**⚠️ 存在异常** 表示已收到故障反馈，修复后尚待复测。**待实现 / 待验证** 表示尚未实现或缺少完整本机实测。编号对应[历史实测记录](PORT_STATUS.md)，“机主实测”来自本机使用反馈。

| 功能 | haotian 状态 | 实测范围与限制 |
|---|---|---|
| 进入 iOS 桌面、Metal 2 (Memoryless) 渲染与 16 GB 内存窗口 | ✅ 实测正常 | H-170 至 H-172、`bb8269c`、`fefed35`、`64ed7b2` 与 `aa42044`：SpringBoard 桌面流畅、更改语言注销重启恢复亮屏、切换地区不卡死、0 panic；`--mem-window 16gb` 在 16 GB 机型实测申请连续物理内存 **`13,280 MB`（`12.97 GiB`）**（默认保持 `off` / `7.75 GiB`）；`annibale/0005..0007` 移植 Memoryless 第二颜色附件与 A830 32-wave IFPC 修复，GPU `fence p50` 降 **18%–35%**、TSENS 降温 `4.6°C`，0 报错/0 花屏 |
| 屏幕显示、原生 120 Hz、O2 硬件 LTPO 与零拷贝直扫 | ✅ 实测正常（显式开关 opt-in） | **`4ce8e70` + `aa42044` 两轮独立复验（已并入主线 `kernel-0203..0221`，默认保持 60 Hz 拷贝安全基线，详见 [O2 120 Hz 验收](docs/O2_120HZ_TRIALS.md)）**：① **原生 120 Hz 手动 `CTL_START` 锁存**（`fb_match=1 fb_hz=120 dpu_hz=120 fb_step=1 fb_latch=1 dpu_sync=1`）：`o2_track_windows=299/299 ok=1`，`latch taken=3585 dropped=0 estimated=0`（次轮 `5,518` 帧 `TE=5516/5518` `dropped=0`）；② **O2 硬件 LTPO `120↔60 Hz` 空闲降频（`fb_still=1`）**：两轮合计 **`15` 降 `15` 醒**（含 `7` 次手指按下瞬时唤醒、0 失败、肉眼零闪烁），硬件 TE 实证 **`verified 60Hz idle TE dt_us=16564–16600`（`60.24–60.37 Hz`）**；③ **`fb_direct=1` DPU 零拷贝直扫（`apps-smmu CB 6`）**：连续 **`3,684～5,176+` 帧直扫（`99.97%–99.98%` 命中、`0` fault）**，`ready→taken` `p50=6.03 ms / p95=8.20 ms`、1-beat (`≤10 ms`) 命中率最高 **`99.8%`** |
| 触摸（含 240 Hz 硬件报点）与实体按键 | ✅ 实测正常 | H-115 至 H-117、H-170、H-172 及 `aa42044`：默认 `1439x3199 @ 125 Hz` 触控、电源键、音量键、**短按音量上+电源键截图（存相册）**与**长按原生「滑动来关机」GUI** 均正常；**`touch_fast=1 touch_rate=240`（opt-in）两轮独立实机验收**：Synaptics S3910P 硬件报点切至 `240 Hz ok (rc=1)` + `1 ms / 1000 Hz` 活跃轮询，活跃手势报点间隔降至 **`p50=5.23–5.36 ms (186–191 Hz)` / `p25=4.40 ms` / `p10=4.28 ms`**（较默认 120 Hz `8.9–15.8 ms` 几乎减半），HID 送达 **`p50=0.127–0.143 ms`**，端到端 `touch→120 Hz 锁存` `p50=13.31–14.07 ms` |
| 双扬声器外放 | ✅ 实测正常 | H-164、H-168 至 H-172 及 `c4de3f2`（`acoustic-id 8023` + 13 GB RAM），双 `CS35L43` + AudioReach 外放及来电原生 `Reflection.m4r` 铃声正常，挂断通话与断开蓝牙耳机后均不失效 |
| 原生震动 | ✅ 实测正常 | H-159 至 H-163、H-168 至 H-172，`CS40L26` 桌面触觉震动正常 |
| 自动亮度与控制中心亮度滑块 | ✅ 实测正常 | H-168 至 H-172 与 `fefed35`，ADSP `ssc` 持续上报无冻结，自动与手动亮度均正常 |
| 传感器、陀螺仪、水平仪、指南针与气压计 | 🟡 核心可用（指南针精度待优化） | **✅ 已通过（H-172、`f02aac2`、`0325988`，`kernel-0140..0141` + `kernel-0229..0232`）**：自动横竖屏、`BMP5` 气压计（`998.192 hPa`）、**陀螺仪**（`60 Hz / deg/s` + `CLGyro` `0x300` `syncValid`）、**水平仪（测距仪）**均实机正常；**指南针表盘/指针已恢复实时同向旋转**（`Compass`/`Measure` 显式注入并清零 SPU 融合 `0xfdff -> 0xfc87`，高通 `mag_cal` 硬铁偏置锁定拦截 `acc=0/1` ~190 μT 尖峰并首帧输出正常地磁场，配合苹果 `CLCompassCalibratorAKM`）；**🟡 已知局限**：与 iPhone 实机对比**指南针航向仍存在角度偏差**（`ak0991x` 无持久出厂硬铁偏置、`mag_cal` 在 `acc=2` 仍有数 μT 至十余 μT 漂移，且室内无 GPS 定位时缺乏真北磁偏角），暂维持现状、后续按需细调 |
| 定位（Apple 地图 / Safari 浏览器 / GNSS） | 🟡 部分通过 | **✅ 已通过（`c4de3f2` + `36c8ad5`）**：`36c8ad5` 481 s 实机复测确认 **Apple 地图与 Safari 浏览器定位正常**，`kernel-0224` 精准命中 `23G90` `locationd` 并 2 次实机拦截 `#hklocd,accuracy,no-bundle` 消除 `locationd` `SIGABRT`（`2 → 0`）；**🟡 遗留**：`gpsd` 默认保持启动（`23G90` 缺少 Apple SPI 接口仍会中止，完整卫星定位待独立适配），另提供可选 `gpsd_compat=1` 在明确指定时跳过不兼容 `gpsd` 并保留 `locationd` 与 `gnss_probe=1` |
| Wi-Fi 上网（2.4 GHz / 5 GHz 与长时稳定） | ✅ 实测正常 | H-167 至 H-172、`c4de3f2` 及 `64ed7b2`：2.4 GHz 与 5 GHz 扫描、连接、Safari 浏览网页正常；`c4de3f2` 修复 AWDL 静默后 `rxdma_err_dst_ring[0]` 耗尽共享 RXDMA 512 缓冲导致的运行久掉线 / 「无法加入」，机主实测确认长时稳定不掉线且重连正常（`link_lost=0`、`refill free 283..296`、`dmaerr 0..9`） |
| SIM 检测、双卡 5G 注册与纯 5G 上网 | ✅ 实测正常（设置顶层显示待修） | **`fd5d99a` + `16dde6e`（`kernel-0167..0171`）双卡独立 NAS 固定、选卡与开关卡已验**：双卡均开时 `nas_client`/`nas_client2` 分别固定 SIM 1 / SIM 2（`dsds: NAS report slot 1, control slot 1`、`中国联通 460-1 NR 4 bars`）；`MobilePhone` / `MobileSMS` 顶部 `SIM 1 \| SIM 2` 选卡与 `wms: confirmed SMS slot` 守卫生效；关闭主卡/副卡时状态栏与控制中心单卡显示均正常（跨重绑缓存运营商名）；「关于本机」正/背面 SIM 信息及真实 QMI DMS 基带版本正常（零伪造标识）；**🟡 遗留**：设置顶层「Cellular / 蜂窝网络」仍显示 `Off / 关闭`（子页与控制中心按钮正常，`fefed35` 采样证实 ObjC 代理 0 命中，指向私有 C `_CTServerConnectionGetCellularDataSettings`） |
| 控制中心下拉菜单 | ✅ 实测正常 | **`fefed35`（`kernel-0178..0179`）4 轮实机验收通过**：控件对齐顺畅，左上角两行信号格 + 两行运营商（关闭单卡后正常切单卡），**上滑返回桌面无运营商丢失、重复或残影**（`tools/line_ui.m` 移除延迟重绘与无锚点回退）；蜂窝数据按钮呈绿色可点击且切换不回弹，飞行模式不误染绿色，右上角显示电量百分比 |
| 闹钟弹窗与桌面天气小组件 | ✅ 实测正常 | **`d195f9f` 实机验收通过**：① `tools/inject_calls.m` 在 `SpringBoard` 放行 `liveactivitiesd`（`com.apple.sessionservices`）的 `activitykit.alert/output/input` 等端点并将 `libhakios-calls.dylib` 注入 `liveactivitiesd`（`apsd` 旁路 + 同步 XPC 守卫），实机闹钟到点正常弹出原生弹窗；② `tools/inject_chrono26.c` 取消默认屏蔽 `WeatherWidget`（保留 `weather_quiet=1` 可选开关），点击桌面天气小组件正常响应并打开天气应用（注：若仅连接个人热点且周围无固定 Wi-Fi 路由器，因缺乏固定 BSSID 与卫星 GNSS 会提示位置不可用，连常规 Wi-Fi 或手动选城市即可） |
| 短信（信息） | ✅ 实测正常 | **`d195f9f` + `d73cfeb` + `fd5d99a` 实机验收通过**：`imagent` `apsd` 内联同步 XPC 守卫（`inline=1`）消除白屏死锁；`IMCTSMSUtilities` 默认短信应用钩子 + `CTMessage._replyEnabled = !m.alphanumeric` / `IMDCTMessageDictionarySendEnabledKey` + SIM MCC 动态国家码修复收到短信被标只读隐藏输入框的问题；实测 `alpha=0, reply=1/1`、`shouldShowEntryView=1 (isReadOnly=0 hasReply=1 defaultTextApp=1 joinState=3)`，底部回复输入框正常显示、可输入并成功回复短信且收到对方送达回执（`reference 71/72: DELIVERED`）；支持顶部 `SIM 1 \| SIM 2` 选卡 |
| 语音备忘录（麦克风录音） | ✅ 实测正常 | `d602905`、`063ffc2`、`fd5d99a`、`16dde6e` 与 **`47fb23e`** 均已验证录音/回放及挂断后自动恢复；`47fb23e` 新增连接蓝牙耳机时自动回退本机麦录制并保持蓝牙耳机在线不断连，实机验证录放正常 |
| 电话通话（VoNR / VoLTE） | ✅ 实测正常 | **`fd5d99a` + `16dde6e` + `47fb23e`（`kernel-0167..0171` + `kernel-0228`）双向通话、默认听筒与静音已验收**：`kernel-0228` 修复接通后默认外放问题，实机确认**接通默认听筒出声 → 点免提立刻切外放 → 关免提切回听筒**；`echo_filter` 回声抑制（`matched=252`）、宽音量曲线与 `tx_db=12` 上行增益保证**对方听我方声音清晰响亮、无回音**，**通话中静音（`kern.hakios.voice_mute` + `CXSetMutedCallAction`）对方完全无声、取消静音恢复清晰双向通话**，挂断后外放/语音备忘录均正常；支持顶部 `SIM 1 \| SIM 2` 选卡 |
| 屏幕录制（ReplayKit · M1） | ✅ 实测正常 | **`485fb62`（`kernel-0184..0185`，纯 RAM 实机验收通过）**：控制中心录屏经 SM8750 Iris VPU35 `882×1920 avc1` 硬编并通过 `PHAssetChangeRequest` 兜底成功保存至相册；修复 `MiniM2Scaler` `sendAsyncResult64` 二次回调 UAF 后，相册硬解回放正常，全程 0 次 `backboardd`/`SpringBoard`/`Photos` 崩溃，详见 [M1 实机验收](docs/M1_DIAG_RCA_2026-12-28.md) |
| AirPlay 屏幕镜像（M1） | ✅ 实测正常 | **`c4eb961`（`kernel-0184..0186`，纯 RAM 实机验收通过）**：`mkxpc` 完整求值 3,943 项 FeatureFlags 打通控制中心发现连接 + `kernel-0186` Wi-Fi TX 上行解限与 `ath12k` 突发扩容 + VPU35 High@5.1 VBR_CFR/QP 修复 + `MiniM2Scaler` 1:1 双平面 YUV `bcopy` 快路径；`1206×2622` 原生分辨率实测 `DataRateLimits` 上探 `21.08 Mbps`、`en0` `40,845` 帧 `0` 丢包、首帧 IDR `22.9 KB`、实际码率 `4.7–13.16 Mbps`（峰 `21.58 Mbps`）、滑动帧率 `52.9–60.9 fps`、编帧 `3.18–6.06 ms`、0 崩溃，机主实测确认文字图标清晰、滑动跟手 |
| 蓝牙（Bluetooth 6.0、A2DP 耳机与自动重连 · M2-A） | 🟡 部分通过 | **`8a89136` / `25639ec` / `c4de3f2` / `47fb23e` / `d195f9f`（`kernel-0187..0200` + `kernel-0228` + `kernel-0233`，纯 RAM 实机验收）**：**✅ 已通过**：WCN7861 8 Mbps BT 6.0 + `BoardBluetooth` + `BTAudioHALPlugin.driver` + `bluetoothaudiod` + `BTServer.avrcp` + UART 故障自动复位 + `BT_Q_NO_SCO` + `BT_Q_PAGESCAN`（翻译 ACI/BCM Page Scan VSC 并保活 `0x0c1a`）+ 蓝牙持久化目录；设置页开关/重开/扫描正常、小米电视 6 位 SSP 配对码、**蓝牙耳机连接/音乐视频播放/音量调节、开关蓝牙后自动回连、耳机开关后自动回连**，以及**连接蓝牙耳机录语音备忘录自动回退本机麦且不掉线**（`bluetoothd` 0 崩溃，断开后双扬声器不回退）；**🟡 遗留**：① **与另一台 iPhone 经典蓝牙直连配对仍报错/超时无弹窗**；② **蓝牙耳机 HFP/SCO 麦克风与通话音频未实现**（当前由 `BT_Q_NO_SCO` 保护防卡死） |
| 隔空投送（AirDrop）与照片分享（M2-B） | 🟡 部分通过 | **`07908b9` / `c4de3f2` / `886462a` / `64ed7b2`（`kernel-0187..0200`，详见 [M2 排障记录](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md)）**：**✅ 已通过**：照片分享面板秒开（根除 `0x8badf00d`）；AWDL 64 槽无锁 RX 环（`ring_full=0`）+ 5 秒静默宽限（`dwell wait p50 = 13 ms`、`peers > 0 = 100%`）+ 外层 `0x05ec` SNAP 解封 + TCP MSS=864 钳制 + **RFC 8200 IPv6 分片（`1,088+` 次 `1495 B` QUIC 包稳定分片为 `≤ 968 B` 802.11 绕过 WCN7861 `1024 B` 离信道发送硬上限）**；**`64ed7b2` 机主实测确认 5 GHz 本机 → iPhone（发现极快、对端弹窗/验证码正常、文件完整传完且连发第 2 次仍可找到对方）与 2.4 GHz 本机 → iPhone 发送均顺利完成**；**🟡 遗留**：**另一台 iPhone → 本机（接收端）**：`64ed7b2` 实测 5 GHz 下对端提示「未找到用户」、2.4 GHz 下对端可找到本机并 4 次完成 `49970` TCP 握手但本机未拉起 `SharingViewService` 弹窗而一直等待（注：早期 `07908b9` 曾实测通过 2.4 GHz 接收弹窗+验证码快速收图） |
| 温控、待机功耗与着色器缓存 | ✅ 实测正常（5,526 预热缓存已打通） | **`aa42044` 两轮独立复验 + `fefed35` 纯 RAM 验收通过**：① `cache_seed=1` 流式加载 **5,526 文件 Memoryless 预热缓存**（`backboardd` 292 管线 **`188 ms`** / `SpringBoard` 118 管线 **`165 ms`**，运行时 `ir3` 命中 **`backboardd 256/0 (100%)` / `SpringBoard 255/1 (99.6%)`**，`backboardd` GPU fence `p95` 降 **`54.9%`** `31.74→14.31 ms`、活跃 `>=110 fps` 达 `18.2%`）；② 两轮 120 Hz 活跃压测 **TSENS 峰值 `61.9–64.2°C`**（`critical_seen=false`，保持 `58/50/95°C` 温控门限），待机 SoC `41.1–43.8°C`；`cache_dump.c` 递归导出全量缓存已通过；注：无缓存冷启时仍有一次性 `ir3` 编译停顿，残余 `STExtractionService` 退出仍偶发 |
| UEFI 引导、常驻 ADB 与有线 USB | 🟡 部分通过 | **✅ 已通过**：`OpenDuet`（`opencore-0008`）+ 常驻 ADB（`UEFI000001` 推包、启动与串口日志采集）稳定可用；**未实现**：Darwin 运行态有线 USB 数据（`usbmuxd`）。`kernel-0222` 已能上报 5 V DCP 供电状态，反复插拔待验证 |
| NFC | ✅ 硬件、原生 CoreNFC / NearField 与底部弹窗全链路打通 | **✅ Phase 1–4C 全链路实机通过（`1178a54` + `e7423af` + `96893e8` + `90bc5b1`，`kernel-0141` + `kernel-0226..0227` + `tools/hakios_nfcd.m`）**：默认 `nfc_sm8750=0` 且 `hakios_nfcd` 按需双服务拉起（`com.apple.nfcd.service.corenfc` + 只读版 `com.apple.nfcd.hwmanager`，空闲 `0.00 Hz / 0 mW`，与触控无引脚冲突，配置 `32 MB / prio 90` Jetsam 保护）；六阶段纯 RAM 实机验证全部通过——① 只读 `nfc_probe=1`（`sda=1 scl=1 ven=0 egpio=0 i2c_wr=0`）；② 主动 `nfc_sm8750=1` 完成 **ST54L@0x08 NCI 2.0 握手**（`rc=0 ver=0x20 mfr=0x2 i2c_err=0`）；③ `/hakios/bin/nfc_bridge --read` 13.56 MHz 读卡；④ **Phase 4A 未修改 Apple `CoreNFC.framework` 端到端闭环（`e7423af`）**：`readingAvailable base=1 ndef=1 iso15693=1 tag=1 vas=0 payment=0`，`NFCTagReaderSession` 实机读卡交付原生 `<NFCMiFareTag>`（4B UID 已脱敏，`PASS gotTag=1`）；⑤ **Phase 4B 只读版 `com.apple.nfcd.hwmanager` / `NearField.framework` 闭环（`96893e8`）**：`hwSupport=2 radio=1 allowed=1 antenna=1 rdrMode=1 seOff=0 carKey=0 lpem=0 seCount=0 expressEnabled=0`、`payBlocked=1 hceBlocked=1`（并平稳拦截系统后台 `queueLPEMConfigSession` / `queueHostEmulationSession`），`NFHardwareManager startReaderSession:` 实机读出 `NFTag`（`PASS gotTag=1`）；⑥ **Phase 4C 原生 iOS 26 底部 NFC 扫描弹窗闭环（`90bc5b1`）**：`hakios_nfcd` 接入 `Sharing.framework` `SFNFCTagReaderUIController`（`activated ok=1 err=none` → 拉起 `SharingViewService`，0 Jetsam 驱逐），**机主肉眼实机确认**桌面底部完整弹出苹果原生「准备扫描」弹窗与自定义提示语，刷卡触发原生蓝色对勾动画（`nfcTagScannedCount=1`）并自动收起（`dismissed after checkmark`），硬件回退 `VEN=0 / 0.00 Hz` 待机；**🟡 后续可扩展**：NDEF T2T/T4T 实卡写入与控制中心/快捷指令交互复验；Apple Pay / SEP / EMV / VAS / `PaymentTagReader` / `CardSession` / HCE 永久阻断 |
| 电池电量与充电 | 🟡 5 V DCP 部分通过 | `kernel-0104`（`battery_sm8750=1`）读取 TI `BQ27Z561@0x55` 电量、电压、电流及温度，1% 虚报已修。PR #4 提供的 2026-12-28 实机记录（p11/p12/p13）显示 5 V DCP 下 `ext=1 st=1`，净充电电流 `+323～+1286 mA`。`kernel-0222` 默认 `mca_charge=1` 且在写入失败时中止启用并请求关闭；**`kernel-0223` 已于 `36c8ad5` 481 s 纯 RAM 实机验证通过**（3 次 `type=50` 均立即切 `500/500 mA` 保守档并稳定 ~30 s 后恢复 `type=3`，总重配由 `21` 轮/147 写降至 `7` 轮/49 写、`49/49 ok res=0`、电池 `20–30°C`）；`kernel-0225` 进一步统一 `SOC=100%` 满电接电时的状态映射（消除满电负载波动下 `st=4↔1` 导致的图标闪烁，宿主回归已过、待实机确认）。低电量净充入复测、长时插拔及 PD/QC 快充仍待验证/实现。见[电池与充电专题](docs/BATTERY_CHARGING_BRINGUP.md) |
| 相机（Camera · M3） | 待实现 | `camerad` / `cameraispd` 被 `mkxpc.c` 屏蔽；尚未实现 SM8750 CCI/CSIPHY/IFE/传感器驱动，也未接入上游 `components/camera/` |
| 指纹 / 生物识别 | 待实现 | `biometrickitd` / `pearld` / `sepd` / `seputil` 被 `mkxpc.c` 屏蔽；无 Apple SEP 硬件，未移植屏下超声波指纹与 BiometricKit 适配 |
| App Store / Apple ID | 待实现 | 未打包上游 `components/apple-id/` 与 `sapd`（约 45 MB 超出 RAM 盘预算，需落盘 `/usr/local/sapd`）；`mobileactivationd` 未激活、`fairplayd` 不可用（禁将 `libhakios-mescal.dylib` 注入 `locationd`） |
| 双系统与 `/private/var` 数据持久化（M4） | ✅ 已实机跑通（显式开关 opt-in，两项体验待优化） | **✅ 阶段 1 & 阶段 2 均已实机闭环（`f4e462b` + `109f9a2`，`kernel-0234..0237`，默认仍为纯 RAM 零刷写）**：① `ufs_write=1 var_apfs=1` 复用 `darwin_var`（`sda36` 4.90 GiB，零改写 LUN 0 GPT，硬件写门禁严格锁死该分区），两轮重启实测 `xid 1 → 15,583 → 22,146`，Wi‑Fi 自动重连、中文语言、蓝牙配对与 6,496 条着色器缓存完整保留，事后 `apfsck -cw` 0 损坏；② 独立 `boot_b`（`sde49`，原厂 Android `boot_a` 零触碰）+ GOP 5 秒音量键启动菜单（`dualboot_menu=1`）+ 高通 LUN 4 主/备 GPT 与 `bBootLunEn` 精确 A/B 切槽（与 HyperOS `IBootControl` 100% 逐字节一致）+ [haotian-switch-slot.sh](scripts/haotian-switch-slot.sh)，真机跑通完全脱离电脑的 **Android `_a` ↔ 独立 8 核 iOS 26.6.2** 往返闭环（菜单 `[2]` ~2～3 秒极速硬件切槽直回 Android `_a`）；**🟡 后续体验优化**：持久化 `/private/var` 下 `PosterBoard` 建库超时导致进桌面黑屏偏久（~67 s），且独立 `boot_b` 滑动仍有轻微局部闪烁/撕裂与图标重载 |

**[离线整合、CI 核验与 RAM 验收手册](docs/OFFLINE.md)** · **`main` 已完整整合 M1/M2 + O2 120 Hz/LTPO/零拷贝/Memoryless/240 Hz 触控 + NFC + 陀螺仪/水平仪/指南针 + Batch 1/2 日常修复 + M4 双系统与 `/private/var` 持久化** · **236 kernel + 8 OpenCore = 244 patches**（`docs/PATCHES.sha256` 261 项，含 `annibale/0001..0007`、`gpu2`、`uefi` 与归档补丁）。

最新主线（`main@109f9a2`）综合实机验收基线汇总 **`64ed7b2`**（M1 + M2 蓝牙/Wi-Fi/定位/AirDrop 双频发送）、**`aa42044`**（原生 120 Hz + O2 硬件 LTPO `120↔60 Hz` + `fb_direct=1` 零拷贝直扫 + Memoryless + S3910P 240 Hz/1000 Hz 触控 + 5,526 预热缓存）、**`90bc5b1`**（NFC Phase 1–4C 含原生底部弹窗）、**`47fb23e` / `f02aac2` / `0325988`**（通话默认听筒、蓝牙防锁死/回退本机麦、陀螺仪/水平仪/指南针）、**`d195f9f` / `d73cfeb`**（闹钟原生弹窗、桌面天气小组件、蓝牙 Page Scan 自动重连、短信回复框与收发回执）与 **`f4e462b` / `109f9a2`**（M4 分区锁定持久化 `/private/var` APFS + 独立 `boot_b` GOP 5 秒双系统菜单与 ~2～3 秒极速硬件 A/B 切槽）；详细证据与遗留未闭环项见 **[工程交接文档](docs/HANDOFF.md)**、**[O2 120 Hz 验收](docs/O2_120HZ_TRIALS.md)**、**[M1 验收](docs/M1_DIAG_RCA_2026-12-28.md)**、**[M2 排障记录](docs/M2_AIRDROP_BT_AWDL_2026-12-29.md)**、**[阶段验收记录](PORT_STATUS.md)** 与 **[证据台账](EVIDENCE_LEDGER.md)**；复现方法见[分项上机](docs/DEPLOY.md#windows)与[长帧排查](docs/TROUBLESHOOTING.md#gpu)。

> **`main`（2027-01-02，`109f9a2`，累计 236 kernel + 8 OpenCore = 244 补丁，`docs/PATCHES.sha256` 261 项）**：① **显示 / 触控 / GPU 120 Hz 闭环（`4ce8e70` + `aa42044` + `36c8ad5` → `kernel-0203..0221` + `annibale/0005..0007`）**：O2 原生 120 Hz 手动 `CTL_START`（`916/916 ok=1`、`latch=18,177 dropped=0`）、硬件 LTPO `120↔60 Hz`（`verified 60Hz idle TE dt_us=16564–16600`、8 降 8 醒、肉眼零闪烁）、`fb_direct=1` 零拷贝直扫（最高 **`17,669` 帧 / `0` fault**、1-beat 最高 `99.8%`）、Memoryless 第二附件（GPU `fence` 降 18%–35%，`backboardd p95 -54.9%`）、S3910P 240 Hz / 1000 Hz 活跃触控（`p50=5.23–5.36 ms`，HID `0.127–0.143 ms`）与 5,526 文件预热缓存（`ir3` 命中 `99.6%–100%`）；② **M1 已 100% 闭环**：控制中心屏幕录制（`485fb62`）+ AirPlay 屏幕镜像（`c4eb961`）；③ **M2-A 蓝牙、音频与自动重连（`c4de3f2` + `47fb23e` + `d195f9f`）**：开关/重开闭环、小米电视 6 位 SSP、蓝牙耳机 A2DP 音乐/视频正常播放与音量调整、UART 自恢复 + `BT_Q_NO_SCO`、蓝牙下语音备忘录自动回退本机麦不断连、`BT_Q_PAGESCAN` (`kernel-0233`) + 持久化目录实现开关蓝牙/耳机开关自动重连（遗留：iPhone 经典配对超时、HFP/SCO 麦未实现）；④ **日常体验与传感器/定位/充电/NFC（`36c8ad5` + `90bc5b1` + `47fb23e` + `0325988` + `d195f9f` + `d73cfeb`）**：通话默认听筒出声与免提切换正常；闹钟原生弹窗正常（`liveactivitiesd` + `SpringBoard` ActivityKit）；桌面天气小组件点击打开正常；短信底部回复框正常显示且收发获送达回执（`CTMessage._replyEnabled` + `SendEnabledKey` + 默认短信守卫，`shouldShowEntryView=1 / joinState=3`）；陀螺仪、水平仪正常、指南针实时旋转（残余偏角备注留待后续）；Wi-Fi 长时不掉线（`link_lost=0`）；地图与浏览器定位正常且 `locationd` 0 崩溃（`kernel-0224`）；`kernel-0223` 充电 `type=50` 防抖通过（`49/49 ok`）；NFC Phase 1–4C 全链路含原生 iOS 26 底部扫描弹窗实机通过（默认 `VEN=0` 待机，Apple Pay/eSE/HCE/VAS 永久阻断）；⑤ **M2-B AirDrop 双频发送全面打通（`64ed7b2`）**：5 秒宽限 + RFC 8200 IPv6 分片（`1,088+` 次），5 GHz 与 2.4 GHz 本机 → iPhone 发送均顺利完成，剩余接收端弹窗待收口；⑥ **M4 持久化与离线双系统全链路跑通（`f4e462b` + `109f9a2`，`kernel-0234..0237`，显式 opt-in）**：`darwin_var` (`sda36`) 分区锁定持久化 `/private/var` APFS 经两轮重启 `apfsck -cw` 0 损坏，独立 `boot_b`（`boot_a` 零触碰）+ GOP 5 秒音量键启动菜单 + ~2～3 秒极速高通 A/B 硬件切槽完成完全脱离电脑的 Android `_a` ↔ iOS 26.6.2 往返闭环（遗留 `PosterBoard` 持久化慢启动黑屏与独立 `boot_b` 轻微滑动闪烁待后续专项优化）。

> **历史分段基线说明**：早期双卡通话/静音/控制中心基线为 `16dde6e`（`kernel-0170..0171`，178 补丁）；`16 GB` 内存窗口与全量缓存导出基线为 `bb8269c` / `fefed35`（`kernel-0174..0179`），六层产品 Profile 见 [`product/iphone17promax.json`](product/iphone17promax.json) 与 [`product/README.md`](product/README.md)（当前 active 仍为 iPhone 16 Pro `1206×2622`，iPhone 17 Pro Max 身份切换待本地 IDNT 就绪）。

## 启动链和文件边界

```text
主机 fastboot boot（默认纯 RAM）  /  独立 boot_b（M4 显式 opt-in，含 5 s GOP 双系统菜单）
  └─ OpenDuet → XNULoader → XNU
       ├─ md0                   引导 ramdisk、init、适配库与固件
       ├─ /dev/ufs_darwin2      已部署的 Darwin 系统卷（只读）
       └─ /private/var          默认内存文件系统；M4 显式传 ufs_write=1 var_apfs=1 时挂载分区锁定的 /dev/ufs_darwin_var
            init → mkxpc → launchd → backboardd / SpringBoard
```

默认配置下，重启会丢失内存数据卷中的修改；显式开启 M4（`ufs_write=1 var_apfs=1` 与 `dualboot_menu=1`）时，仅写入已锁定的 `darwin_var` 分区或独立 `boot_b` 槽位（原厂 Android `boot_a` 零触碰），详见[M4 持久化与双系统部署](docs/DEPLOY.md#m4-dualboot)与[M4 分区说明](docs/PARTITIONS.md#m4-partitions)。临时启动不执行刷写命令，但运行中的系统、基带和设备固件仍可能改变持久状态。备份后再测试，保留可恢复的 Android 环境。**不要照搬其他设备的分区号、槽位、时钟或电源参数。**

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
