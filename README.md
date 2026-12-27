# HakiOS · 小米 15 Pro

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
| 传感器、自动旋转、气压计与 GNSS/NFC | 🟡 部分通过 | H-172（`kernel-0140..0141`）：自动横竖屏切换正常、`BMP5` 气压计读数正常（`998.192 hPa`）、`ST21NFC@0x08` 默认待机无触控回退；**遗留**：`locationd` 仍空指针 `SIGSEGV` 循环，定位/地图暂不可用 |
| Wi-Fi 上网（含 5 GHz） | ✅ 实测正常 | H-167 至 H-172，2.4 GHz 与 5 GHz 扫描、连接及 Safari 浏览网页正常 |
| SIM 检测、5G 注册与纯 5G 上网 | ✅ 实测正常 | **`063ffc2`（`kernel-0166`）双卡独立 QMI NAS2 已验**：`NAS:`（SIM 1）与 `NAS[sub1]:`（SIM 2）均实时注册 `中国联通 (460-1)`、`NR -96..-80 dBm` 4 格；顶部状态栏双 SIM 4+4 信号格与 `5G` 图标正常，「关于本机」正/背面 SIM 信息及真实 QMI DMS 基带版本正常（零伪造标识）；**遗留**：设置顶层「Cellular / 蜂窝网络」仍显示 `Off >`，电话/短信 App 无法选择 SIM 1 / SIM 2 |
| 温控、待机功耗与状态栏 | 🟡 部分通过 | **`063ffc2`（`kernel-0166`）叠加 `kernel-0155` 场景调频与阶梯温控（`scmi_scene=1 th_ladder=1 adreno8_early=1 net_idle=1 wifi_quiet=1`）后待机明显回落**：待机电池 **`37.5 °C`** / **`-499..-692 mA`**、SoC 最热点 **`46.5–46.9 °C`**（零限频）、`timer reads trapped` **`747–791 /s`**、0 内核故障；Wi-Fi 连接/断开切换与 `5G` 角标恢复均正常；**遗留**：高负载/操作期间机身温度仍偏高（残余 `STExtractionService` 12×、`locationd` 8×、`GCWidgets` 5×、`StocksWidget` 3× 退出） |
| 控制中心下拉菜单 | 🟡 部分通过 | **`063ffc2`（`kernel-0166`）**：控件对齐、顺畅不卡顿，左上角已显示 4 格信号 `中国联通`（不再是 `.... 副号`），右上角已恢复电量百分比（`80%`）；**遗留**：展开面板「蜂窝数据」按钮仍为灰色，且左上角仍仅显示 1 行运营商 |
| 短信（信息） | ✅ 实测正常 | H-169 至 H-172：`imagent` `apsd` 内联同步 XPC 守卫（`inline=1`）彻底消除白屏死锁，`MobileSMS` 打开及收发短信正常；**遗留**：无法在发短信时选择 SIM 1 / SIM 2 |
| 语音备忘录（麦克风录音） | ✅ 实测正常 | `d602905` 与 `063ffc2` 均已验证录音/回放以及通话挂断后自动恢复正常 |
| 电话通话（VoNR / VoLTE） | ✅ 实测正常 | **`d602905`（`kernel-0165`）+ `063ffc2`（`kernel-0166`）双向通话已真机验收**：打通 SM8750 完整 AudioReach VCPM 语音图（`RAT` 端点、`SMART_SYNC` `0xb00000e6`、`MFC_RX` `0xb00000e9`、48 kHz TX 节拍），**默认开启 `g_voice_audio_enable=1`**；连续 4 通（SIM 1/2，EVS 16 kHz 与 8 kHz）+ ~60 秒通话（`rx_done=3588 rx_bad=0 rx_peak=23513 tx_sent=3046 tx_done=3046 tx_peak=3253`）无 20 秒掉线，听筒/免提在线切换、双方清晰可闻；**机身音量 +/- 按下与长按调节明显变化、平滑无咔哒声/破音**；挂断后双扬声器与语音备忘录恢复正常；**遗留**：电话 App 暂无法选择 SIM 1 / SIM 2 |

**[离线整合、CI 核验与 RAM 验收手册](docs/OFFLINE.md)** · `main` 与 `port/haotian-offline` 同步 · **165 kernel + 8 OpenCore = 173 patches**。

最新真机已验收基线为 **`063ffc2`**（`kernel-0166`，`165 kernel + 8 OpenCore`），详细证据、待修 4 项与未验可选项见 **[工程交接文档](docs/HANDOFF.md)** 与 **[证据台账](EVIDENCE_LEDGER.md)**；复现方法见[分项上机](docs/DEPLOY.md#windows)与[长帧排查](docs/TROUBLESHOOTING.md#gpu)。

> **`port/iphone17promax` 分支（2026-12-26）**：目标 Apple 身份 iPhone 17 Pro Max（`iPhone18,2`）、真实硬件仍为 Xiaomi 15 Pro。六层产品 Profile（L1 Apple 身份 / L2 板 / L3 SoC / L4 GPU / L5 真实面板 / L6 iOS 26.6.2）在 [`product/iphone17promax.json`](product/iphone17promax.json) 与 [`product/README.md`](product/README.md)；审计与决策见 [HAOTIAN_BASELINE_AUDIT.md](HAOTIAN_BASELINE_AUDIT.md)、[REFERENCE_AUDIT_AND_DECISIONS.md](REFERENCE_AUDIT_AND_DECISIONS.md)、[IPHONE17PROMAX_MIGRATION_STATUS.md](IPHONE17PROMAX_MIGRATION_STATUS.md)。身份实际切换待本地 IDNT 与目标系统卷目录名就绪（`product/README.md` 有步骤），当前 active 仍为 iPhone 16 Pro（1206×2622）。分支已含 Phase 2 六层 Profile 与硬编码收拢、Phase 3 内存窗口开关（`--mem-window`，默认 off 7.75 GiB）、Phase 4 GPU（AIR 缓存键加固、`gpu_reclaim` 经 0160 默认 0、`gpu_ib256` 默认 0、BO kept 256 MiB 不变）；整合编号见 docs/HANDOFF.md。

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
