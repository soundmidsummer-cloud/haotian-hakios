# haotian 的两条 OpenDuet 路径

2026-12-19，在 `a852109`（H-152）基础上只读核对已有本地文件。本轮未连接设备、未重建本地 UEFI。主线新增 `opencore-0009` 的现场屏显仍待验证。H-152 的 `xnuloader` 枚举结论仍为失败。

## 保留本地 ADB 工程

`E:\uefi` 与 `E:\ios-haotian\uefi` 为两个独立目录。两边的 `repo` 都指向 [xnu-uefi v0.8.0](https://github.com/oosexgang/xnu-uefi/tree/34f62f9b00028eab92c50f7224890354f31160e0)，HEAD 分离，有 14 个已跟踪文件修改和 3 个新文件，包含 `boot/opencore/Platform/OpenDuet/Sm8750Usb.h`。两边 `git ls-files -co --exclude-standard` 对应的 314 个文件、`build` 下 6 个产物、`logs` 下 71 个文件及 `tools` 下 24 个文件逐项 SHA256 相同。不要清理、同步覆盖或直接将这些目录上传 CI。公开 tag 缺少这些修改。正式接入前须单独整理可复现的源代码差异和依赖，排除设备备份、分区镜像及个人设备数据。

根据本地 `Library/OcDualLib.py`、`OcDuetLib.py`、`OcBootImageLib.py` 的格式，读取 `build/Darwin-OpenPick-haotian-boot-test.img` 的 OPCK → ODCF → XNUP 得到下表。OpenPick 依据 `bootmonitor.bootmode` 选择原 Android 或 OpenDuet。下列镜像只作旧证据，安装 ZIP 和诊断 ZIP 均不用于本轮。

| 对象 | 字节 | SHA256 |
| --- | ---: | --- |
| 本地双启动镜像 | 100663296 | `e8ba3c30fc2704b798b4889a0e05426b4ed42019e2d64e77fce25da911fe32bc` |
| 镜像中已配置的 OpenDuet | 1708032 | `79c8963afe243c40a3403eb0cdb6310dfc089cd21efd688d8df64e254a05b452` |
| 镜像中 loader.efi | 260608 | `e42124b2558f9a47b7b1f875851b59dee2edf7aab086efd1aafd88774eb619d1` |
| 镜像中 usb-driver，ODUS v3 kind 3 | 232 | `667461ae4396191c71f54bfb1860497e1cdc5af5de883d04981fdb9dd39f5fd5` |
| 本地 Sm8750Usb.h | — | `56e21ec1ee3a37b3a7ef665590edc43e4af378a9cb6b87286ad410bd8f8fe92e` |
| logs/device_uefi_log_cold3_nocable.txt | 3902 | `36c9aefe9a2ebbf139754b5efdc5ecbfa79df047090cb390222e727fec05d45e` |

镜像 XNUP 还含 `dualboot=1`、`usb=1`，无 kernel。ODCF 基址为 `0xd0000000`，窗口 64 MiB。暂存的 `logs/install_run/EFI` 使用 `mivendor` 和 `0xf0000000`，其 OpenDuet.bin 与镜像中同长度区域相差 95,767 字节，BOOTAA64.EFI 哈希也不同。不要用暂存目录推断镜像内容。

## 与主线交叉核对

主线按 [upstream.lock](../upstream.lock) 检出源码并顺序应用相应的板级补丁，再分别编译 xnu-opencore `4a434f86` 的 OpenDuet 与 hakios-xnu-kernel `f6255b62` 的 `arch/arm64/boot/loader.efi`。CI 的 loader 要求 `0xb9000000` 和 64 MiB 窗口。打包时也要核实实际 ODCF，避免混用 EFI 配置。H-152 的 resident 镜像中 XNUP 只含 loader 和 usb 标志，loader 走 fastboot 协议，等待主机发送 XNUP。完整镜像则由 loader 向 XNU 移交控制权。保留两套代码与产物边界。

| 对照项 | 本地已有证据 | H-152 主线 |
| --- | --- | --- |
| 主机 | `device_adb_devices_cold3_nocable.txt`、`device_windows_pnp_cold3.txt` 记录 `UEFI000001`、`18D1:D001`、Status OK。loader 显示 `platform qemu-virt` | `PLATFORM HAOTIAN`，预期 `xnuloader`、`18D1:D00D`。ABL 离开后 60 秒无新设备到达 |
| 时钟与 PHY | `Sm8750Usb.h` 配置 USB30 核心复位、RCG 及 5 路分支，M31 后执行 `sm8750_wrapper_config`，QSCRATCH 选择 UTMI PIPE 并设置 session valid | `opencore-0008` 有 TCSRCC、PHY 复位、M31 与 DWC3 核心初始化，缺少上述 wrapper 配置 |
| 电源与中继器 | 首版 `device_uefi_log.txt` 未驱动 SPMI 即已连接。第二版及冷启动读到 PPID 0x7fd、APID 0x28b、EN_CTL1 与 STATUS 为 0x8080，保留原状态。冷启动版还对 USB LDO 做 RPMh 投票 | `usb_repeater_init` 先写使能和调参再读 STATUS。启动成功只说明内部检查通过 |
| 数据与存储 | cold3 先记录 DSTS 0x00820001，未接线 10 秒后为 0x008e0001 且事件为零，接线后每包 512 字节并完成 ADB 握手。同一日志包含 UFS 命令超时、0 分区及 misc 读取失败 | 仍需验证实际控制传输及缓存取回。已有 UFS 探测和本地 ADB 均无法证明 APFS 启动 |

这些差异只供排查，尚不能把故障归因于某个寄存器。先比较下述屏显与 Windows 同次到达事件。若无事件，再结合本机 DTB 和已工作的代码审查 wrapper、时钟、供电及 DMA。避免直接搬运整套初始化。旧 loader 的 `src/adb_push.c` 支持 RAM 传输，但板型、核心分配、PAC、地址窗口和存储行为未经主线联合验证。本轮不启动该路径。

## 主线 opencore-0009 的现场判读

补丁在 `usb_dwc3_run` 成功后记录 DCTL、DSTS。若超过 5 秒仍未接受首次 SET_CONFIGURATION，下一次 HandleEvent 在处理已有事件后通过 OpenDuet 的 framebuffer 控制台输出一次。无新增等待、USB 寄存器写入或 SPMI 事务。首次配置成功会取消屏显，断线后也不再绘制，直到重新 StartEx。原有启动阶段报错仍按 [USB_DEVICE_STACK.md](USB_DEVICE_STACK.md) 判读。

请在独立主线 resident 测试中拍下 `USB: STARTED` 以下 5 行以及同次主机时间。所有字段均为十六进制。

* `RUN DCTL … DSTS …` 与 `NOW DCTL … DSTS …` 分别记录启动成功和超时采样值。
* `RPTR … EVT …` 为初始化时已读的 RPTR_STATUS 和已处理的事件字总数。RPTR 不反映后续状态变化。
* `RST … CONN …` 为 USB reset 和 ConnectDone 次数。
* `SETUP … LAST …` 为已解析的 SETUP 数与最后一个原始事件字。EVT 为零时忽略 LAST。

零事件不能单独证明 D+ 或 EP0 故障。没有屏显也不能判成功，须同时有新到达的主机接口和有效协议交互。测试若卡住，按 H-152 记录由用户长按电源 10 秒以上返回正常 Android 路径。构建回滚使用 H-152 同套 loader、OpenDuet 和配置，避免用旧镜像覆盖现有启动分区。旧版的枚举失败仍需保留记录。

补丁 SHA256 为 `d52ca45643bb1da59c6fb464c0c01f7d3f2c20701559ed6f645becea23b00029`。WSL Ubuntu 24.04 临时索引从锁定提交依次应用 9 个 OpenDuet 补丁通过。两项 USB 主机自测通过，覆盖无主机超时、诊断不写控制器、不追加 SPMI 读取、计数及成功配置后取消。通过 `OcDuetLib.build` 加 `-Werror` 独立构建，clang/LLD 18.1.3、GNU objcopy 2.42，`work/h153/uefi-diag/OpenDuet.bin` 为 1490944 字节，SHA256 `6e512856c6c977f8816e88cec41d72d1f9590e1d0936084f4ba45f049257b022`。此为主线本地交叉编译记录，尚待真机验证。

## 只读采集本地 UEFI 的 ADB 证据

仅在用户已进入现有 UEFI ADB 环境时运行以下 PowerShell。命令只在电脑的新目录内写文件。此接口的 shell 由本地 loader 的 `arch/arm64/boot/src/adb.c` 实现，不能直接执行 Darwin 或 Android 程序。主线 resident 若只提供 fastboot，请跳过此段。

```powershell
$dir = Join-Path $env:TEMP ("haotian-uefi-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $dir -ErrorAction Stop | Out-Null
$serial = 'UEFI000001'
adb devices -l
$state = adb -s $serial get-state
if ($LASTEXITCODE -ne 0 -or $state -ne 'device') { throw 'UEFI ADB 未在线，停止采集' }
foreach ($cmd in 'info','log') {
    $lines = adb -s $serial shell $cmd
    if ($LASTEXITCODE -ne 0 -or !$lines) { throw "采集 $cmd 失败" }
    $lines | Set-Content -LiteralPath (Join-Path $dir "$cmd.txt") -Encoding utf8
}
Get-Content -LiteralPath (Join-Path $dir 'info.txt')
Get-Content -LiteralPath (Join-Path $dir 'log.txt') | Select-String 'DSTS|repeater|a computer|UFS|platform'
Get-ChildItem -LiteralPath $dir -File | Get-FileHash -Algorithm SHA256 | Format-List Path,Hash
```

预期 info 含 OpenDuet、MIDR 514f0014、1440 × 3200，log 含主机选择及 ADB 握手。保存日志、拍照与同一构建的 SHA256，按实测另登记 H 编号。只读采集无需设备回滚。
