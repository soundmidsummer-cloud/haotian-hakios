# 文档索引

[项目首页](../README.md) · [English](../README_EN.md)

先看[手机端分区准备](PARTITIONS.md)，确认能否复用现有系统卷。新部署按[部署指南](DEPLOY.md)执行。遇到异常先看[故障排查](TROUBLESHOOTING.md)。更换硬件或修改驱动前，先看[移植手册](PORTING.md)。

## 按问题查找

| 问题 | 工程入口 | 专题与证据 |
|---|---|---|
| **O2 原生 120 Hz、硬件 LTPO、零拷贝直扫、Memoryless、S3910P 240 Hz 与 5,526 缓存验收在哪？** | [O2 120 Hz 实机验收](O2_120HZ_TRIALS.md) | [O2 移植评审](O2_120HZ_PORT.md) · [逐项验收](O2_ACCEPTANCE.md) · [证据台账](../EVIDENCE_LEDGER.md) |
| **M1（录屏 / AirPlay 投屏）与 M2（蓝牙 6.0 / A2DP 耳机 / 隔空投送 AirDrop）最新实机验收与排障在哪？** | [生态对齐路线图](K90_ECOSYSTEM_ROADMAP.md) | [M1 录屏与投屏验收](M1_DIAG_RCA_2026-12-28.md) · [M2 蓝牙与 AirDrop 排障](M2_AIRDROP_BT_AWDL_2026-12-29.md) · [阶段验收](../PORT_STATUS.md) · [证据台账](../EVIDENCE_LEDGER.md) |
| **M4（持久化 `/private/var` APFS、独立 `boot_b` 5 秒 GOP 双系统菜单与高通 A/B 硬件切槽）如何部署与验收？** | [部署指南 · M4 双系统](DEPLOY.md#m4-dualboot) | [分区准备 · M4 分区](PARTITIONS.md#m4-partitions) · [生态对齐路线图](K90_ECOSYSTEM_ROADMAP.md) · [工程交接文档](HANDOFF.md) |
| **`main`（`244` 补丁，`kernel-0222..0237` 含充电/定位/NFC/陀螺仪指南针/闹钟弹窗/天气小组件/蓝牙自动重连/短信回复/M4 持久化与离线 `boot_b` 双系统）最新工程交接与历史复测在哪？** | [工程交接文档](HANDOFF.md) | [双网桌面回归](FULL_RETEST.md) · [阶段验收](../PORT_STATUS.md) · [证据台账](../EVIDENCE_LEDGER.md) |
| **遗留未闭环项（M4 持久化 `PosterBoard` 慢启动与独立 `boot_b` 轻微闪烁、AirDrop 接收端、iPhone 经典配对/HFP、指南针残余偏角、设置蜂窝 `Off`、完整卫星 GNSS、充电复测与快充、相机、指纹、App Store）总清单在哪？** | [工程交接文档 · 未解决总清单](HANDOFF.md) | [离线整合清单](OFFLINE.md) · [电池与充电](BATTERY_CHARGING_BRINGUP.md) |
| 如何确认机型和板级资源？ | [硬件矩阵](../HARDWARE_MATRIX.md) | [设备特征](HARDWARE_PROFILE.md) · [采集证据](EVIDENCE.md) · [证据台账](../EVIDENCE_LEDGER.md) |
| 镜像来自哪次构建？ | [构建完整性](BUILD_INTEGRITY.md) | [构建记录](../BUILDING.md) · [产物校验](../scripts/pack_record.py) |
| 谁负责加载内核和传输日志？ | [启动接口](BOOT_CHAIN_INTERFACE.md) | [USB 栈](USB_DEVICE_STACK.md) · [屏幕控制台](FRAMEBUFFER_CONSOLE_BRINGUP.md) |
| 如何定位桌面卡顿？ | [GPU 内存](GPU_HEAP_BRINGUP.md) | [缓存启动诊断](A12_8_SHADER_CACHE_BOOT_DIAG.md) · [本机缓存导出](A13_HAOTIAN_CACHE_EXPORT.md) |
| Wi-Fi 与移动数据如何分开验证？ | [网络联合验证](DADA_NETWORK.md) | [Wi-Fi](WIFI_BRINGUP.md) · [基带](MODEM_BRINGUP.md) |
| 外设从哪里入手？ | [音频](AUDIO_BRINGUP.md) · [触觉](HAPTICS_BRINGUP.md) | [环境光](ALS_BRINGUP.md) · [电量与充电](BATTERY_CHARGING_BRINGUP.md) |
| 如何追溯移植决策？ | [决策记录](../DECISIONS.md) · [研究日志](../RESEARCH_LOG.md) | [驱动审计](../DRIVER_AUDIT.md) · [PKR110 对照](PKR110_PORTING_AUDIT.md) |

## 历史实验

下面的报告解释特定版本上的观察。复现旧结果时要同时核对当时的提交、设备、固件和启动参数。旧文中的分区编号、恢复命令和“当前状态”仅对应其记录环境。

- [合并时的原始首页](https://github.com/soundmidsummer-cloud/haotian-hakios/blob/25e035fcf73f775ac24fab54b12953af3654b3e5/README.md) · [阶段验收快照](../PORT_STATUS.md)
- [早期发现](FINDINGS-2026-11-28.md) · [初始计划](PORT_PLAN.md) · [回归矩阵](REGRESSION_MATRIX.md)
- [A-12.1 设备测试](A12_1_DEVICE_TEST_RUNBOOK.md) · [A-12.2 就绪检查](A12_2_BUILD_AND_DEVICE_READINESS.md) · [实机录像分析](DIAGNOSTIC_VIDEO_ANALYSIS.md)
- [完整性审计](HAOTIAN_FULL_PORT_AUDIT.md) · [阶段总结](FINAL_HAOTIAN_PORT_REPORT.md)
