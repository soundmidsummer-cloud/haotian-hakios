小米 15 Pro haotian · Darwin 26 23G90 · Metal 2 上机测试

仅限已解锁并已部署 ufs_darwin2 的小米 15 Pro。备份后再操作。脚本仅执行 fastboot boot，未包含刷写、解锁、清除分区命令。系统运行和基带联网仍可能改变设备状态。默认使用 RAM /private/var。测试包只供本人使用，不公开上传。

准备
1. 解压完整 ZIP 到本地可写目录，例如 C:\Haotian。保留 build 和 revision.txt。确保至少 3 GB 可用空间。
2. Windows 安装 GitHub CLI 和 WSL Ubuntu（需要 bash、Python 3.10+、sha256sum）。在 PowerShell 执行 gh auth login。需要有读取仓库 Actions 产物的权限。将 Google 官方 Android SDK Platform-Tools 解压到本目录的 platform-tools 子目录。安装手机 USB 驱动。
3. 运行 0-Prepare.cmd。它不操作手机。它按 revision.txt 的提交号自动匹配同一次成功 kernel 构建中的 arm64e 内核和 AnnibaleMetal（多分支存在同一提交时优先 main，也支持传 -Branch 或放置 branch.txt 指定分支）。下载及组装在本机进行。版本不符、任务仍排队、失败、产物过期或校验失败都会停止。不要手工替换旧内核。可在 https://github.com/soundmidsummer-cloud/haotian-hakios/actions 查询。构建通过后重新运行即可。若产物过期，需重新运行对应提交的 kernel 工作流。
4. 8-Verify.cmd 可离线复查 5 份载荷。准备成功后无需再次下载。所有模式使用相同的 Metal 2、AIR、GPU 固件、双扬声器、触觉驱动和温控。ADB 常驻需要保留一个 CPU，系统使用七核。常驻引导和身份沿用此前 P8 诊断环境。新内核、用户态和 GPU 包从 CI 获取。

测试
只连接目标手机。可从已授权 USB 调试的 Android 或 Fastboot 开始。每次选择一个模式，确认后键入 YES。每次换模式都先重启回 Android 并让手机降温。不要在同一 UEFI 会话重复 start。
1-Desktop.cmd  关闭 Wi-Fi 和蜂窝。确认能上滑进桌面、滚动流畅。在低音量播放本地声音验证双扬声器，用触觉反馈验证震动。若卡 Logo，先停止并保存日志。
2-WiFi.cmd  仅 Wi-Fi。检查扫描、连接 WPA2、获取地址、DNS、HTTPS 以及关闭重开。
3-Register.cmd  仅蜂窝注册，禁用 IPA。检查 SIM 和注册状态。
4-Data.cmd  仅移动数据。可能产生费用。验证 en1 获得地址并能实际浏览网页。
5-Full.cmd  Wi-Fi 和移动数据共存。可能产生费用。检查关闭 Wi-Fi 后网页能否经蜂窝加载，恢复 Wi-Fi 后再次验证。此包不含电话、短信和 IMS 验证。
6-Capture.cmd  只采集当前 UEFI 会话日志。7-Analyze.cmd  分析已有日志。
采集默认 180 秒。窗口退出不会停止手机。异常发热、达到 95°C 或固件反复重启请立即停止。可在本目录 PowerShell 执行 .\platform-tools\adb.exe -s UEFI000001 shell reboot，无响应时长按电源重启。不要关闭温控。
logs 下按时间保存报告。boot-report.txt 提供启动和硬件事件，wifi-report.txt 辅助定位网络问题。日志事件不能代替实际出声、触感、画面和联网测试。原始日志可能包含密钥和标识，请勿公开。
