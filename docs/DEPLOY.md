# 从源码到临时启动

[首页](../README.md) / [文档索引](README.md) / 部署

本页针对 Xiaomi 15 Pro（haotian）和 Darwin 26 / 23G90。已有完整 Windows P8 包可跳到[分项测试](#windows)。下文的 Bash 命令在同一个终端、同一份独立检出中依次执行。任一步失败先停止。

<a id="source"></a>
## 1. 在电脑上验证源码

建议 Linux 或 WSL2 Ubuntu，使用 Linux 文件系统以保留大小写、符号链接与可执行位。准备 Git、Bash、Python 3.12、GNU coreutils、make、C 编译器、dtc。下载 CI 产物另需 [GitHub CLI](https://cli.github.com/)。此阶段无需手机。

```bash
git clone --branch main https://github.com/soundmidsummer-cloud/haotian-hakios.git
cd haotian-hakios
rev=$(git rev-parse HEAD)
echo "$rev"
bash scripts/sync-upstream.sh
bash scripts/apply-patches.sh --check
bash scripts/apply-patches.sh
bash scripts/verify-build-gates.sh --static
python3 scripts/pack_record.py selftest
```

同步脚本按锁文件检出上游，补丁会修改这些工作树。再次同步时若提示本地修改，先保存自己的工作或另建干净检出。下文使用 `--no-sync` 复用刚刚打过补丁的目录。

```bash
mkdir -p work/pkg/haotian
cp board.dts soc.dtsi README.md work/pkg/haotian/
python3 upstream/kernel/tools/device.py add --from "$PWD/work/pkg"
python3 upstream/kernel/tools/boards.py check
python3 upstream/kernel/tools/boards.py status haotian
```

检查输出中应出现 `haotian: Xiaomi 15 Pro (sm8750)`。板级检查验证描述能被工具读取，无法验证实物接线。

<a id="build"></a>
## 2. 从主线同一次运行下载内核与 Metal

在 [kernel 工作流](../.github/workflows/kernel-macos.yml) 中选择 `main`，核对完整提交号。已有成功产物时直接使用。缺少时，有权限的维护者可在 [Actions](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/workflows/kernel-macos.yml) 选择 **Run workflow → main → arm64e**。

推送和手动运行的主线 arm64e 构建会调用 [device-metal](../.github/workflows/annibale-metal-macos.yml)。[device-pack](../.github/workflows/pack-darwin26-macos.yml) 等待 boot-payload 和 device-metal 均成功后试打包并发布验证记录。私有固件和启动镜像不会随验证记录发布。PR 和普通 arm64 对照构建不生成这套联合产物。

```bash
gh auth status
gh run list --workflow kernel-macos.yml --branch main --commit "$rev" --json databaseId,headSha,event,status,conclusion
```

选择 `conclusion=success` 且包含以下两份产物的同一个运行 ID。使用新目录避免混入旧文件。

```bash
read -rp 'main arm64e kernel run ID > ' run_id
stage="$PWD/work/$rev"
mkdir "$stage" &&
gh run download "$run_id" -n "haotian-kernel-$rev" -D "$stage/kernel" &&
gh run download "$run_id" -n "haotian-annibale-metal-arm64e-$rev" -D "$stage/metal" &&
(cd "$stage/kernel" && sha256sum -c SHA256SUMS) &&
(cd "$stage/kernel/darwin26-arm64e" && sha256sum -c SHA256SUMS) &&
(cd "$stage/metal" && sha256sum -c SHA256SUMS.txt)
```

所有文件都应返回 OK。旧版本或单独运行 Metal 的产物无法满足 Windows 同次构建检查。QEMU 验证组件交接，不能验证手机上的无线、屏幕或音频。

## 3. 核对本机输入并生成镜像

| 位置 | 内容与来源 |
|---|---|
| `work/fw/` | 本机适配的 `gen80000_zap.mbn`、`gen80000_gmu.bin`、`gen80000_sqe.fw`、`gen80000_aqe.fw` |
| `work/identity.bin` | 自备的有效 V57AP IDNT 文件。保留在本地 |
| 手机 `/dev/ufs_darwin2` | 已部署且匹配的 Darwin 系统卷。CI 的 `root.img` 用于 OpenLaunchd 测试，不能替代此卷 |
| `upstream/bootloader/out/haotian/EFI/` | 如使用已有的本机 EFI 采集，核对配置和 DTB。缺少时脚本会提示使用默认 GOP 参数，无法据此确认该机固件兼容 |

首次部署先按[手机端分区准备](PARTITIONS.md)检查实际布局。已有可用的 `darwin2` 卷可直接复用。缺少系统卷时请先完成容量检查、备份及部署验证。打包命令不会创建分区或安装系统卷。缺少固件或身份文件时请停在电脑校验阶段。

先打包关闭 Wi-Fi 和蜂窝的桌面基线，保持温控开启。这个例子生成包含载荷的单一 boot 镜像。

```bash
img="$stage/desktop.img"
bash scripts/pack-darwin26-boot.sh --no-sync \
  --artifact-dir "$stage/kernel" --annibale-dir "$stage/metal" \
  --metal 2 --fw-dir "$PWD/work/fw" --identity "$PWD/work/identity.bin" \
  --root-apfs ufs_darwin2 --wifi-stage 0 --cellular off --no-bt \
  --fb-console-keep 0 --extra-args 'th_boot_grace=0' --out "$img" &&
python3 scripts/pack_record.py verify --img "$img"
```

保留镜像、同目录的 `.sha256` 和 `.build.json`。检查 `manifest_head`、启动参数和载荷大小。XNUP 上限为 `0x03fff000` 字节，超过时先移除可选缓存，保持 UFS DMA 预留区不变。切换模式时给 `img` 换一个文件名再打包，脚本会清理同名旧输出。

<a id="boot"></a>
## 4. 临时启动单镜像

先备份用户数据，确认已解锁、本机恢复路径可用、系统卷匹配。安装 [Android Platform-Tools](https://developer.android.com/tools/releases/platform-tools)。在 Android 已授权调试时运行 `adb shell getprop ro.product.device`，应得到 `haotian`。手动进入 bootloader 后，确认只有一台目标设备，且当前终端可见 USB。WSL 无法识别设备时不要继续发送命令。

```bash
fastboot devices
fastboot getvar product
```

再次确认产品名为 `haotian` 后，才运行以下命令。该脚本会校验记录并倒计时启动。

```bash
bash scripts/boot-now.sh --in-fastboot --img "$img"
```

通过条件依次为锁屏可见、能上滑、桌面能启动应用。若出现异常发热、温度达到 95 °C 或无线固件连续复位，立即结束测试并重启降温。不要凭经验切换 A/B 槽。出现异常时参阅[排障指南](TROUBLESHOOTING.md)。

<a id="windows"></a>
## 5. 已有 Windows P8 测试包时

先按[手机端只读检查](PARTITIONS.md)确认目标系统卷。**再看目录内容。** 完整包需要配套的 `boot-p8-adb.img`、五份 `.xnup`、校验文件、`READY`、`revision.txt` 和启动脚本。将官方 `platform-tools` 放在包内，安装 USB 驱动，解压到新的可写目录。现成包直接运行 `8-Verify.cmd`，无需 gh 或 WSL。

单独下载 [scripts/device-test](../scripts/device-test/) 得到的是脚本源码。其 `0-Prepare.cmd` 依赖已有私有 build 目录、gh.exe 和 WSL，且 [Prepare.ps1](../scripts/device-test/Prepare.ps1) 按 `revision.txt` 匹配同一成功 kernel 运行中未过期的内核和 Metal（优先 `main`，不硬编码单一分支，亦支持 `-Branch` 或 `branch.txt` 限定分支）。不要把第 3 步的镜像改名充当 P8 驻留引导。

每轮只连接一台 haotian，确认模式后键入 `YES`。驻留引导保留一个 CPU，载荷用七核。每换一种模式都先重启回 Android 并降温。

| Windows 入口 | 单镜像对应参数 | 观察项目 |
|---|---|---|
| 1-Desktop | `--wifi-stage 0 --cellular off` | 桌面、触控、外放、震动、电量 |
| 2-WiFi | `--wifi-stage 4 --cellular off` | 关联、DHCP、DNS、HTTPS、关开 |
| 3-Register | `--wifi-stage 0 --cellular register` | SIM 与 NAS 注册，IPA 关闭 |
| 4-Data | `--wifi-stage 0 --cellular data` | 仅蜂窝访问未缓存网页，核对收发计数 |
| 5-Full | `--wifi-stage 4 --cellular data` | Wi-Fi 断开及恢复时分别新建连接 |

表中只对照无线模式。P8 的附加参数见 [assemble.py](../scripts/device-test/assemble.py)。移动数据、通话和短信可能计费。采集默认 180 秒，结束后手机仍会运行。用 `6-Capture.cmd` 续采或 `7-Analyze.cmd` 分析本地日志。
