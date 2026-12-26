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
| 进入 iOS 桌面与 Metal 2 硬件渲染 | ✅ 实测正常 | H-170（`main` `9bc46a1` / `375583d`），SpringBoard 桌面流畅、更改语言注销重启恢复亮屏、切换地区不再卡死、0 panic |
| 触摸与实体按键 | ✅ 实测正常 | H-115 至 H-117 及 H-170 确认触控、电源键与音量键正常；**短按音量上+电源键截图（真实画面并成功保存至相册）**与**长按组合键弹出原生「滑动来关机」GUI** 均已通过 |
| 双扬声器外放 | ✅ 实测正常 | H-164、H-168、H-169，双 `CS35L43` + AudioReach 外放及来电原生 `Reflection.m4r` 铃声播放/停止均正常 |
| 原生震动 | ✅ 实测正常 | H-159 至 H-163、H-168、H-169，`CS40L26` 桌面触觉震动正常 |
| 自动亮度与控制中心亮度滑块 | ✅ 实测正常 | H-168、H-169，ADSP `ssc` 持续上报无冻结，自动与手动亮度均正常 |
| Wi-Fi 上网（含 5 GHz） | ✅ 实测正常 | H-167（`main` `864f2ff`）及 H-169 回归正常，2.4 GHz 与 5 GHz 扫描、连接及 Safari 浏览网页正常 |
| SIM 检测、5G 注册与纯 5G 上网 | ✅ 实测正常 | H-168 至 H-171，状态栏双卡 + `5G` 图标常驻、中国联通 5G NR 注册与纯 5G 高速上网 0 错；关于本机显示真实 QMI DMS 基带固件版本 `MPSS.DE.7.0.c5-00042-PAKALA...` 与正/背面双卡信息（MCC/MNC/VoLTE 绑定内核实测，零伪造标识）；`kernel-0132..0135`（`dfa4c21`）已实测通过**关闭主号后副卡 5G 浏览网页与拨打 `10010`** 且正面 SIM 显示 `已关闭`；`kernel-0136`（`2bc1b89`）已提交修复禁用主卡行空白及副卡 NR5G SA NAS `0x4D` 状态（待真机复测） |
| 状态栏电量与温控 | 🟡 部分通过 | `BQ27Z561` 电量可读；稳态 SoC 热点约 `52.3–55.3°C`，但 H-171 反馈 `手机明显发烫`（空载 CPU 0/1 持续 ~70–73% busy、定时器陷阱 `51k–95k/s`、`th_trip=580/th_clear=500` 长期锁 `cap=0`），待排查优化 |
| 短信（信息） | ✅ 实测正常 | H-169（`07e8be4`..`990ffe9`）：`imagent` `apsd` 内联同步 XPC 守卫（`inline=1`）彻底消除白屏死锁，`MobileSMS` 打开正常并实测收发短信 |
| 语音备忘录（麦克风录音） | ✅ 实测正常 | H-169 至 H-171：`mic8750` 选中 `WCD9395` `swr_mic2/3`（`live=1 bad=0`），录制/波形/回放均正常，且在 `dfa4c21` 实测**通话挂断后仍保持正常** |
| 电话通话（VoNR / VoLTE） | 🟡 部分通过 | H-169 至 H-171：`mode=8` 主/被叫信令呼通、全屏 `InCallService` UI、原生 `Reflection.m4r` 铃声、**关主号后副卡直拨 `10010`** 均正常；`kernel-0135` 默认关闭实验性语音图（`g_voice_audio_enable=0`）保证挂断后双扬声器与语音备忘录零污染；**遗留**：接通后双向语音待按 ACDB 完整实现多 SG + IMCL + MDSP 语音桥接 |

本仓库现已收口为**单一 `main` 主线分支**（`origin/main` = `6d8ef39`，`kernel-0140` sensors / `kernel-0141` NFC 之后）。**最近真机验收基线为 `dfa4c21`（`kernel-0135`，`H-171`）**；`dfa4c21..6d8ef39` 的提交（`kernel-0136..0141`、用户态 audiomxd / sensors / GNSS / NFC 等）尚未见于真机验收记录。补丁计数口径：`patches/kernel-*.patch` 141 + `patches/opencore-*.patch` 8 = 149。完整基线、防坑清单与后续路线见 **[工程交接文档](docs/HANDOFF.md)**；复现方法见[分项上机](docs/DEPLOY.md#windows)与[长帧排查](docs/TROUBLESHOOTING.md#gpu)。

> **`port/iphone17promax` 分支（2026-12-26）**：目标 Apple 身份 iPhone 17 Pro Max（`iPhone18,2`）、真实硬件仍为 Xiaomi 15 Pro。六层产品 Profile（L1 Apple 身份 / L2 板 / L3 SoC / L4 GPU / L5 真实面板 / L6 iOS 26.6.2）在 [`product/iphone17promax.json`](product/iphone17promax.json) 与 [`product/README.md`](product/README.md)；审计与决策见 [HAOTIAN_BASELINE_AUDIT.md](HAOTIAN_BASELINE_AUDIT.md)、[REFERENCE_AUDIT_AND_DECISIONS.md](REFERENCE_AUDIT_AND_DECISIONS.md)、[IPHONE17PROMAX_MIGRATION_STATUS.md](IPHONE17PROMAX_MIGRATION_STATUS.md)。身份实际切换待本地 IDNT 与目标系统卷目录名就绪（`product/README.md` 有步骤），当前 active 仍为 iPhone 16 Pro（1206×2622）。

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
