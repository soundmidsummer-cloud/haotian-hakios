# 故障排查 · 从最后一个正常事件开始

[首页](../README.md) / [部署指南](DEPLOY.md) / 排障

**先判断设备是否仍在运行。** 温度与调度信息持续刷新，说明至少有内核任务在执行。即使屏幕停留在 Logo，也应先找出启动链最后一个正常事件。遇到异常发热、内部传感器达到 95 °C 或固件反复重启，立即重启降温。关闭采集窗口不会关闭手机。

## 启动与采集

| 最后观察到的事件 | 该事件能证明什么 | 下一步 |
|---|---|---|
| fastboot 返回 OKAY | 镜像已发送，启动请求已接受 | 核对镜像类型。使用 P8 驻留包时等待 UEFI ADB 并发送 XNUP |
| `jumping to` | loader 准备交接 | 找内核心跳、CPU 初始化或 panic。检查日志传输是否中断 |
| `mount /dev/ufs_darwin2: No such file or directory` | 启动环境未找到目标节点 | 对照[分区指南](PARTITIONS.md)检查 PARTNAME、LUN 0 枚举和实际启动参数。先排除 UFS 初始化失败，避免重复建分区 |
| `mount the Darwin volume read only` 前的成功标记 | 目标卷已挂载 | 查看 init 自检、dyld、mkxpc 和 launchd，核对系统 build |
| `Early boot complete` | launchd 早期阶段结束 | 查 SpringBoard、backboardd 是否退出或重复启动 |
| `created surface` | 已分配图形缓冲区 | 检查首帧呈现、背光及 `fb_console_keep`。该参数为 1 时会保留控制台 |
| 桌面可用，设置或信息白屏 | 问题可以按应用复现 | 分别记录首次打开和第二次打开耗时，检查 Preferences、MobileSMS、imagent 的退出原因及 XPC 等待 |

Windows 报 `gh.exe` 缺失时先区分包类型。现成包从 8-Verify 开始，源码打包才需要对应工具。报告脚本异常时保留原始文件并用 7-Analyze 重读。没有报告时先看日志是否实际增长。

## 网络

1. **Wi-Fi**　先关闭蜂窝。检查 PCIe → MHI → QMI firmware ready → 扫描 → 关联 → DHCP → DNS → HTTPS。若 `firmware-2.bin` 缺失后仍成功加载 `amss20.bin` 并进入 Mission Mode，继续查后续事件。反复出现 `wmi credits 0`、命令超时和固件复位时，保留第一次超时前后的队列信息。
2. **SIM 与注册**　在 Register 模式记录实际插槽、SIM 就绪状态、NAS 注册及设置界面。只有一条信号数据时不能推断第二张卡的状态。若卡已就绪但设置仍显示无卡，检查订阅映射与用户态服务。
3. **移动数据**　在 Data 模式验证 IPA、WDS 会话、en1 地址和路由。记下请求前后两次 `cell: so far` 计数。只有上行增长时先查下行和会话，双向都有增长再分辨 DNS、TLS 和应用超时。移动数据可能计费。
4. **共存**　Full 模式下断开 Wi-Fi，再访问新的未缓存地址。重新关联后重复。记录每次连接使用的接口，避免把已有 Wi-Fi 连接算成蜂窝成功。

<a id="gpu"></a>
## 图形、光感和音频

- **滑动卡顿**　保持壁纸、亮度、起始温度一致，重复相同滑动。对齐 Metal 加载、GPU 提交、`fps`、`longest`、`waiting for the GPU` 和 `thermal`。启动参数只能表达选择的路径。平均帧率会掩盖偶发长帧。
- **自动亮度**　先测手动调节，再测遮挡与照亮。沿 DSP / FastRPC、SSC 传感器发现、有效光照样本、亮度策略、DCS 写入逐层记录。能调背光不能证明传感器在采样。
- **音频**　低音量分别播放左右声道，再单独做短录音和回放。记录音频服务是否重启、输入路由与波形变化。扬声器可用不能证明麦克风正常。

## 分享最小证据

附上测试模式、版本、复现步骤和相对时间。检查 `boot-report.txt` 后再分享。原始日志可能包含 PAC 密钥、设备标识、号码、SIM 标识、SSID 与 MAC 地址。只截取必要事件，删除个人信息，保留错误码和时间差。
