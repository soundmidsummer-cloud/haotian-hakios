# HakiOS · 小米 15 Pro

**下一轮分项实验**　[O2 切档、RAM 缓存与 GPS](docs/O2_GNSS_TRIALS.md) 覆盖 kernel-0180..0183。新增开关默认关闭，182 kernel + 8 OpenCore。上机结论仍以 fefed35 为准，新增路径均为 PENDING_DEVICE_TEST。

**当前上机入口**　[双网桌面回归与交付包](docs/FULL_RETEST.md) 适用于 `port/iphone17promax`。`fefed35`（`--full --mem-window 16gb`）**已完成 4 轮纯 RAM 实机复测与 5,139 文件 `--cache-export 300` 导出验证**（控制中心运营商叠层与 `cache_dump.c` 递归修复 PASS，补齐 `sensors-dump` 后自动亮度恢复正常）。

**Xiaomi 15 Pro · `haotian` · SM8750 · Adreno 830**<br>
Darwin 26 / iOS 26.6.2 (`23G90`) · XNU 12377 · arm64e

[实机结果](#tested) · [交接文档](docs/HANDOFF.md) · [参考仓库](#references) · [分区准备](docs/PARTITIONS.md) · [部署指南](docs/DEPLOY.md) · [移植手册](docs/PORTING.md) · [故障排查](docs/TROUBLESHOOTING.md) · [English](README_EN.md) · [构建记录](https://github.com/soundmidsummer-cloud/haotian-hakios/actions)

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

**✅ 实测正常** 表示在 haotian 上实际完成了表中操作。**🟡 部分通过** 表示只验证了其中一段。**⚠️ 存在异常** 表示已收到故障反馈，修复后尚待复测。**待验证** 表示仍缺少完整的本机结果。编号对应[历史实测记录](PORT_STATUS.md)，“机主实测”来自本机使用反馈。

| 功能 | haotian 状态 | 实测范围与限制 |
|---|---|---|
| 进入 iOS 桌面与 Metal 2 硬件渲染 | ✅ 实测正常 | H-170 至 H-172（`main` `423ff4b`），SpringBoard 桌面流畅、更改语言注销重启恢复亮屏、切换地区不卡死、0 panic |
| 触摸与实体按键 | ✅ 实测正常 | H-115 至 H-117、H-170 及 H-172 确认触控（`1439x3199 @ 125 Hz`）、电源键与音量键正常；**短按音量上+电源键截图（保存至相册）**与**长按组合键弹出原生「滑动来关机」GUI** 均已通过 |
| 双扬声器外放 | ✅ 实测正常 | H-164、H-168 至 H-172，双 `CS35L43` + AudioReach 外放及来电原生 `Reflection.m4r` 铃声正常，挂断通话后不失效 |
| 原生震动 | ✅ 实测正常 | H-159 至 H-163、H-168 至 H-172，`CS40L26` 桌面触觉震动正常 |
| 自动亮度与控制中心亮度滑块 | ✅ 实测正常 | H-168 至 H-172，ADSP `ssc` 持续上报无冻结，自动与手动亮度均正常 |
| 传感器、自动旋转、气压计与 GNSS/NFC | 🟡 部分通过 | H-172（`kernel-0140..0141`）+ `5eaf88e`/`16dde6e`：自动横竖屏切换正常、`BMP5` 气压计读数正常（`998.192 hPa`）、`ST21NFC@0x08` 默认待机无触控回退；`kernel-0170` 已拦截 `locationd` NULL `strlen` 消除 `SIGSEGV` 循环，`mkxpc` 已准入 `com.apple.gpsd.plist`；**遗留**：`locationd` 转为 `signal 6`（`SIGABRT`）致 `gpsd` 未拉起，地图/天气暂无法定位且伴随发热 |
| Wi-Fi 上网（含 5 GHz） | ✅ 实测正常 | H-167 至 H-172，2.4 GHz 与 5 GHz 扫描、连接及 Safari 浏览网页正常 |
| SIM 检测、5G 注册与纯 5G 上网 | ✅ 实测正常 | **`fd5d99a` + `16dde6e`（`kernel-0167..0171`）双卡独立 NAS 固定、选卡与开关卡已验**：双卡均开时 `nas_client`/`nas_client2` 分别固定 SIM 1 / SIM 2（`dsds: NAS report slot 1, control slot 1`、`中国联通 460-1 NR 4 bars`）；`MobilePhone` / `MobileSMS` 顶部 `SIM 1 \| SIM 2` 选卡与 `wms: confirmed SMS slot` 守卫生效；关闭主卡/副卡时状态栏与控制中心单卡显示均正常（跨重绑缓存运营商名）；「关于本机」正/背面 SIM 信息及真实 QMI DMS 基带版本正常（零伪造标识）；**遗留**：设置顶层「Cellular / 蜂窝网络」仍显示 `Off / 关闭`（`fefed35` 运行时采样证实已扩充 ObjC 代理 0 命中，指向私有 C `_CTServerConnectionGetCellularDataSettings`） |
| 温控、待机功耗与状态栏 | 🟡 部分通过 | **`fefed35`（`kernel-0178..0179`）4 轮纯 RAM 复测**：`memory 13279 MB`（`set aside 13280 MB`），`cache_dump.c` 成功导出 5,139 文件 / `56.46 MB`（`pipeharvest=9`、`aircache=2,126`、`ir3cache=807`、`nircache=2,197`）；热缓存子集（缺 `air`/`nir`）将 `ir3` 命中升至 `235/85` 与 `231/25`，但因缺 `air`/`nir` 与全量 `var.skel` 256 KiB / `32 MiB` 上限限制，加载变慢且主观流畅度/温度无明显改善；物理面板 TE 锁 `~60.3 Hz`；残余 `GeneralMapsWidget`/`STExtractionService` 退出仍在 |
| 控制中心下拉菜单 | ✅ 实测正常 | **`fefed35`（`kernel-0178..0179`）4 轮实机验收通过**：控件对齐顺畅，左上角两行信号格 + 两行运营商（关闭单卡后正常切单卡），**上滑返回桌面无运营商丢失、重复或残影**（`tools/line_ui.m` 移除延迟重绘与无锚点回退）；蜂窝数据按钮呈绿色可点击且切换不回弹，飞行模式不误染绿色，右上角显示电量百分比 |
| 短信（信息） | ✅ 实测正常 | H-169 至 H-172 + `fd5d99a`：`imagent` `apsd` 内联同步 XPC 守卫（`inline=1`）消除白屏死锁；`MobileSMS` 打开及收发正常，支持顶部 `SIM 1 \| SIM 2` 线路选择与 WMS 确认守卫 |
| 语音备忘录（麦克风录音） | ✅ 实测正常 | `d602905`、`063ffc2`、`fd5d99a` 与 `16dde6e` 均已验证录音/回放以及通话挂断后自动恢复正常（通话专用 TX 增益与静音不影响语音备忘录） |
| 电话通话（VoNR / VoLTE） | ✅ 实测正常 | **`fd5d99a` + `16dde6e`（`kernel-0167..0171`）双向通话与静音已验收**：`echo_filter` 回声抑制（`matched=252`）、听筒 `12 dB` + 单声道 `/ 2`、宽音量曲线（`50%=0 dB, 100%=+12 dB`）、步进 `10%`、`echo_filter` 后 `tx_db=12` 增益及 64 位 `voice_soft_limit_i16`；**对方听我方声音清晰响亮、无回音**，**通话中静音（`kern.hakios.voice_mute` + `CXSetMutedCallAction`）对方完全无声、取消静音恢复清晰双向通话**，音量 +/- 与挂断后外放/语音备忘录均正常；支持顶部 `SIM 1 \| SIM 2` 选卡 |
| 蓝牙（Bluetooth） | 🟡 仅内核就绪 | H-141 内核侧已完成 WCN7861（BT 6.0 `hci=14/lmp=14`）与 `BoardBluetooth` / Skywalk 注册（`bt=2 bt_peri=1`）；**未解决**：iOS 用户态 `BTServer` / `bluetoothd` 仍被 `mkxpc.c` 屏蔽、`com.apple.bluetooth*` 仍由 `xpc-sink` 拦截，设置开关/配对/蓝牙音频未打通 |
| NFC | 🟡 仅内核待机 | `kernel-0141`（`ST21NFC@0x08`）默认待机（`nfc_sm8750=0`，与触控无引脚冲突）；**未解决**：`nfcd` 被 `mkxpc.c` 屏蔽、`com.apple.nfcd.hwmanager` 被拦截，读卡/IRQ 与 Wallet/SE 适配未打通 |
| 电池电量与充电 | 🟡 仅只读电量计 | `kernel-0104`（`battery_sm8750=1`）已验证 TI `BQ27Z561@0x55` 只读 SOC/电压/电流/温度（1% 虚报已修）；**未解决**：无 USB 充电器插拔识别（`pmic_glink`/`battmgr`）、闪电/充电 UI 状态与快充/PD 充电管理，见[电池与充电专题](docs/BATTERY_CHARGING_BRINGUP.md) |
| 相机（Camera） | 待实现 | `camerad` / `cameraispd` 被 `mkxpc.c` 屏蔽；尚未实现 SM8750 CCI/CSIPHY/IFE/传感器驱动，也未接入上游 `components/camera/` |
| 指纹 / 生物识别 | 待实现 | `biometrickitd` / `pearld` / `sepd` / `seputil` 被 `mkxpc.c` 屏蔽；无 Apple SEP 硬件，未移植屏下超声波指纹与 BiometricKit 适配 |
| App Store / Apple ID | 待实现 | 未打包上游 `components/apple-id/` 与 `sapd`（约 45 MB 超出 RAM 盘预算，需落盘 `/usr/local/sapd`）；`mobileactivationd` 未激活、`fairplayd` 不可用（禁将 `libhakios-mescal.dylib` 注入 `locationd`） |

**[离线整合、CI 核验与 RAM 验收手册](docs/OFFLINE.md)** · `main` 与 `port/haotian-offline` 同步 · **170 kernel + 8 OpenCore = 178 patches**。

最新真机已验收基线为 **`16dde6e`**（`kernel-0170..0171`，`170 kernel + 8 OpenCore`），详细证据、剩余 3 项问题根因与未验可选项见 **[工程交接文档](docs/HANDOFF.md)** 与 **[证据台账](EVIDENCE_LEDGER.md)**；复现方法见[分项上机](docs/DEPLOY.md#windows)与[长帧排查](docs/TROUBLESHOOTING.md#gpu)。

> **`port/iphone17promax` 分支（2026-12-27）**：目标 Apple 身份 iPhone 17 Pro Max（`iPhone18,2`）、真实硬件仍为 Xiaomi 15 Pro（`16 GB` 物理内存）。六层产品 Profile 在 [`product/iphone17promax.json`](product/iphone17promax.json) 与 [`product/README.md`](product/README.md)。**最新纯 RAM 真机验证基线为 `bb8269c`（`kernel-0174..0177` + `boot/uefi-loader` `memsize` 支持，176 kernel + 8 OpenCore = 184 补丁，`docs/PATCHES.sha256` 198 项）**：① `--mem-window 16gb`（`0x3C0000000`）已实机申请 **`13,280 MB`（`12.97 GiB`）**连续物理内存窗口（默认仍为 `off` / `7.75 GiB`）；② `etc/var.skel` 扩至 `256 KiB` 并物化全部 **499** 文件预热缓存（`backboardd` `2213 ms`、`SpringBoard` `3502 ms`，应用名加载变快、滑动手感有提升，`fb_hz=60 dpu_hz=0` 稳态 `58.4–64.6 fps`）；③ 上游 `xnu-opencore` 404 已镜像至 `mirror/xnu-opencore`（`7f6b518`）。**遗留**：`bb8269c` 测试包漏传 `--cellular data`（已备妥双网负载待验）；`ir3cache`/`nircache` 导出缺口（致 `SpringBoard` 仍编译 107 次 IR3、1 次 `101.1 °C` 尖峰）；`o2_42_02_0a` 面板真 120 Hz TE 仍锁 `60.3 Hz`；身份实际切换待本地 IDNT 就绪，当前 active 仍为 iPhone 16 Pro（1206×2622）。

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
