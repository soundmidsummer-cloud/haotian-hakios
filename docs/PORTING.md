# 移植手册 · 从板级证据到用户态

[首页](../README.md) / [文档索引](README.md) / 移植

先确定一台可恢复的测试机、一份已知能启动的镜像和一个可重复的失败场景。记录完整提交号、上游锁、固件版本、系统卷版本与实际 `cmdline`。每轮只改变一个条件。若同时替换固件、内核和适配库，后续即使恢复正常也很难定位原因。

## 1. 识别可以复用的部分

| 层 | 首先核对 | 复用条件 |
|---|---|---|
| SoC | [soc.dtsi](../soc.dtsi)、中断、时钟、IOMMU、DMA 窗口 | IP 版本、地址范围和资源所有权均匹配 |
| 板级 | [board.dts](../board.dts)、实际生效的设备树、板号与面板 | GPIO 极性、供电、复位时序、总线和外设型号均有本机证据 |
| 固件 | 芯片修订、板级数据、原厂固件和校准来源 | 同一硬件组合，能复现加载顺序和握手结果 |
| 用户态 | 系统 build、框架版本、实际启动的服务及其接口 | 在目标系统上观察到调用和返回，缺少服务时能退出或降级 |

小米 15（dada）、一加 PKR110 和红魔 NX789J 的资料可帮助识别公共接口。不要据此为 haotian 填入其他设备的私有消息、校准文件、PMIC 通道或分区号。参考[硬件矩阵](../HARDWARE_MATRIX.md)、[采集说明](EVIDENCE.md)和[参考机型审计](PKR110_PORTING_AUDIT.md)。新板使用独立设备代号和板级描述，先保留现有 haotian 测试路径。

## 2. 按依赖顺序验收

| 阶段 | 最小可观察结果 | 失败时优先检查 |
|---|---|---|
| 引导 | OpenDuet 输出、loader 接收载荷、XNU 心跳 | [启动链交接](BOOT_CHAIN_INTERFACE.md)、内存保留区、串口或 USB 日志 |
| 存储与进程 | 目标卷只读挂载，init 完成，launchd 启动 | 卷名、版本、身份文件、可执行位、动态库缓存 |
| 交互 | 首帧显示、按键、触摸坐标与方向正确 | 显示时序、背光、触控中断、输入事件投递 |
| 电源与图形 | 温度可读、限频有效、滑动能持续呈现 | GPU 固件、队列等待、帧提交、频率和温度时间线 |
| 外设 | 左右声道、录音回放、震动、明暗变化分别可复现 | DSP 握手、功放和麦克风各自路由、传感器数据和控制策略 |
| 无线 | 分别通过 Wi-Fi、注册、纯数据，再测共存 | [分项测试](DEPLOY.md#windows)和[分层排障](TROUBLESHOOTING.md) |

允许从失败阶段退回上一个已验证配置。触摸故障先看控制器是否上报，画面停滞先看提交和呈现，蜂窝故障先看收发方向。避免用固定状态栏、伪造订阅或固定 DNS 掩盖问题。

## 3. 找到真正参与构建的文件

[同步并应用补丁](DEPLOY.md#source)后，在上游工作树查看叠加后的最终代码。上游目录由脚本生成，交付时将修改放回本仓库。检查新代码是否经过编译、链接、打包、启动参数和服务加载的完整路径。

```bash
git grep -n 'modem_sm8750' -- scripts/pack-darwin26-boot.sh tools
git grep -n 'libhakios-sms' -- .github/workflows scripts/pack-darwin26-boot.sh
git -C upstream/kernel status --short
bash scripts/pack-darwin26-boot.sh --print-radio-args --wifi-stage 0 --cellular register
```

最后一条应包含 `wifi_sm8750=0 modem_sm8750=1 modem_sm8750_noipa=1`。它仅解析参数，不访问设备。

- **内核和 OpenCore**　[apply-patches.sh](../scripts/apply-patches.sh) 顺序处理顶层 `patches/*.patch`。添加补丁时以完整现有序列应用后的源码为基准，避免把前序修改再带一遍。新增源文件还要检查构建清单。
- **Metal 和独立 UEFI**　分别检查 [Metal 构建脚本](../scripts/build-annibale-metal.sh) 与 [UEFI 目录](../uefi/)。子目录中的补丁不会自动进入顶层序列。
- **Wi-Fi**　从 [生成脚本](../tools/mk-ath12k-haotian.sh) 追到最终 station 代码。生成对应源码后可运行[主机模拟测试](../scripts/test-wifi-station.sh)，实机还要验证射频和断线重连。
- **应用与系统服务**　从 [mkxpc.c](../tools/mkxpc.c) 检查 job，再对照[蜂窝](../tools/inject_cellular.m)、[信息](../tools/inject_sms.m)、[电话](../tools/inject_calls.m)与[打包脚本](../scripts/pack-darwin26-boot.sh)中的进程列表。库已复制到 ramdisk 只能证明文件存在。

## 4. 提交可复查的结果

从另一份干净检出重复[源码校验](DEPLOY.md#source)。提交说明应能回答以下问题。

```text
目标设备 / 板号 / 系统 build
基准提交 → 待测提交 / 工作流 ID / 镜像 SHA-256
本轮唯一变量 / 启动模式 / 实际参数
复现步骤 / 预期结果 / 实际结果 / 成功次数与总次数
故障前最后一个正常事件 / 首个异常事件 / 时间差
回退后是否恢复 / 未覆盖场景 / 脱敏证据
```

不要提交原始固件、设备树转储、个人身份、密钥或完整手机日志。提交前检查暂存区，特别留意生成目录与未跟踪文件。
