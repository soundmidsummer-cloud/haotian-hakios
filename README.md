# HakiOS · 小米 15 Pro

**Xiaomi 15 Pro · `haotian` · SM8750 · Adreno 830**<br>
Darwin 26 / iOS 26.6.2 (`23G90`) · XNU 12377 · arm64e

[部署指南](docs/DEPLOY.md) · [移植手册](docs/PORTING.md) · [故障排查](docs/TROUBLESHOOTING.md) · [English](README_EN.md) · [构建记录](https://github.com/soundmidsummer-cloud/haotian-hakios/actions)

本仓库维护小米 15 Pro 的板级描述、XNU 与 OpenDuet 补丁、Darwin 用户态适配和启动工具。上游源码按 [upstream.lock](upstream.lock) 检出。主线用 `fastboot boot` 临时加载启动镜像，Darwin 从手机上已有的系统卷启动。

> [!IMPORTANT]
> **仅适用于已核实的 haotian。** 参考设备为 2410DPN6CC。运行 iOS 桌面需要已解锁的引导程序和预先部署的 `ufs_darwin2`。没有该卷时，可以在电脑完成源码校验，请停在上机步骤之前。仓库不提供 Apple 系统卷、设备身份或厂商固件。

## 从哪里开始

| 你的目标 | 入口 | 完成标志 |
|---|---|---|
| 第一次读代码，手边没有手机 | [校验源码与板级描述](docs/DEPLOY.md#source) | 补丁按顺序应用，板级检查通过 |
| 从 main 生成临时启动镜像 | [构建与打包](docs/DEPLOY.md#build) | 内核和 Metal 对应同一提交，镜像记录校验通过 |
| 已有完整 Windows 测试包 | [分项上机](docs/DEPLOY.md#windows) | 先验证桌面，再独立验证两种网络 |
| 排查卡 Logo、白屏、掉线或发热 | [按最后一个正常事件定位](docs/TROUBLESHOOTING.md) | 得到能复现问题的最小配置和脱敏记录 |
| 维护驱动或适配另一块板 | [移植顺序和验收条件](docs/PORTING.md) | 确认硬件来源、运行路径和回退方法 |

## 已知可用范围

基线为合入主线的 [3a1cf60](https://github.com/soundmidsummer-cloud/haotian-hakios/commit/3a1cf607afc3fe6dedc0754f9638b381fc4186c1)，补丁序列到 `kernel-0126`。下表区分此前 haotian 实机反馈和这次仍需回归的行为。每次换内核、用户态库、固件或系统卷，都应重新记录结果。

| 子系统 | 已有证据 | 仍需验证 |
|---|---|---|
| 启动、显示、输入 | 已有进入桌面的实机记录，触摸和实体键可用 | 冷启动耗时、连续唤醒、边缘触控 |
| 图形 | 有 Adreno 830 硬件渲染记录，当前打包默认 Metal 2 | 桌面滑动长帧及温控降频，见 [GPU 诊断](docs/TROUBLESHOOTING.md#gpu) |
| 音频、触觉 | 外放、震动已有可用反馈 | 最新 Codec 改动后复测双声道、录音和路由切换 |
| 电量、亮度 | 状态栏电量可显示，具备背光控制路径 | 电量变化、自动亮度明暗响应、手动覆盖 |
| Wi-Fi | 实机曾通过 Wi-Fi 在 Safari 浏览网页 | 分别复测 2.4 GHz、5 GHz、关开和重新关联 |
| 蜂窝 | 已有 SIM 检测和注册路径 | 设置与状态栏一致性、独立移动数据上下行、双卡、通话与短信 |
| 系统应用 | 有设置和信息的适配代码 | 设置首次白屏、信息无响应仍需按版本复测 |

5 GHz 是 Wi-Fi 频段，5G 是蜂窝接入制式。两者分别验收。摄像头、蓝牙、定位、持续充电与待机等能力，未列入本表的部分均未在此版本作出可用承诺。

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

## 来源和许可

感谢 [HakiOS XNU](https://github.com/oosexgang/hakios-xnu-kernel)、[xnu-opencore](https://github.com/oosexgang/xnu-opencore) 和 [xnu-uefi](https://github.com/oosexgang/xnu-uefi)。文档编排参考 [NX789J 项目](https://github.com/GIT-LINCC/nx789j-hakios-ios26)。其他机型的实验结果仅用于提出待验证的问题。

各部分的 MIT、APSL 2.0 归属见 [NOTICE.md](NOTICE.md)。本项目为独立研究，与 Apple、Qualcomm、Xiaomi 无隶属关系。
