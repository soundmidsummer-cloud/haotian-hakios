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

<a id="m4-dualboot"></a>
## 6. M4 可选：持久化 `/private/var` 与离线 `boot_b` 双系统（显式 opt-in）

> [!WARNING]
> **默认主线仍为纯 RAM 零刷写。** 以下 M4 功能均需显式参数开启；任何写入 `darwin_var` 或刷入 `boot_b` 之前，必须先把本机 **LUN 0 主/备 GPT + `darwin_var` 头部、LUN 4 主/备 GPT、原厂 96 MiB `boot_a` 与原厂 96 MiB `boot_b`** 完整备份至电脑并核验 SHA-256。**严禁刷写或修改原厂 Android `boot_a`。**

### 6.1 阶段 1：分区锁定持久化 `/private/var` APFS（`kernel-0234`）

复用本机已有的 `darwin_var`（实测 `sda36`，4.90 GiB，零改写 LUN 0 GPT，见 [PARTITIONS.md §7](PARTITIONS.md#m4-partitions)）。内核写门禁在 CDB 层严格锁死只放行 `darwin_var` LBA 范围内的 `WRITE(10)` 与 `SYNCHRONIZE CACHE(10)`，任何越界写均被拒绝。

- 显式附加参数：`ufs_write=1 var_apfs=1`（配合 `cache_seed=1` 时首次启动会将 5,526 预热着色器缓存一次性写入持久卷并落盘 `.hakios-cache-seeded` 标记，后续重启不再重复复制）。
- 退出时自动执行 `apfs_rw_sync_all()` + UFS `SYNCHRONIZE CACHE(10)` 刷盘；可在切回 Android 后用只读 `apfsck -cw` 校验持久卷完整性（实机两轮连续重启 `xid 1 → 15,583 → 22,146` 校验 `RC=0`、0 损坏）。

### 6.2 阶段 2：离线 `boot_b` 双系统与 GOP 5 秒音量键启动菜单（`kernel-0235..0237`）

1. **打包独立 96 MiB 双系统镜像**：使用同一成功 `main` CI 的内核、Metal、本机匹配固件与 5,526 预热缓存打包独立启动镜像（附加 `ufs_write=1 var_apfs=1 dualboot_menu=1`，总容量精确匹配 `boot_b` 96 MiB 且 XNUP 位于 64 MiB 限额内）。
2. **先零刷写预演**：始终先用 `fastboot boot <boot-ios-standalone.img>` 纯 RAM 预演，确认 5 秒 GOP 帧缓冲菜单、面板 `/chosen/hakios,panel` 自动识别与 iOS 桌面正常后，再决定是否写入 `boot_b`。
3. **仅刷写 `boot_b` 并回读核验**：
   ```bash
   fastboot flash boot_b boot-ios-standalone.img
   ```
   刷入后务必核对 `boot_a` SHA-256 与原厂备份 100% 一致、`boot_b` 与刚刷入的镜像一致，确认 `boot_a` 零触碰。
4. **完全脱离电脑的双向切换**：
   - **Android `_a` → iOS `_b`**：在 Android Root Shell 运行 [`scripts/haotian-switch-slot.sh`](../scripts/haotian-switch-slot.sh) `--to b`（调用系统 `IBootControl` 切活动槽并更新 UFS `bBootLunEn=0x02`）后重启；
   - **GOP 5 秒音量键菜单**：手机直接绘制 5 秒可视化启动菜单（音量上/下选择、电源键确认，超时默认进入 `[1]`）：
     - `[1] Boot iOS 26.6.2 (8-core)`：启动独立 8 核 iOS 26.6.2（持久化中文、Wi‑Fi 自动重连、120 Hz）；
     - `[2] Switch to Android & Reboot`：走 1 核极速切槽路径（`dualboot_switch_slot=other`），在硬件写门禁下更新高通 SM8750 LUN 4 主/备 GPT（`bak_lba - 6 = 504825`）与 `bBootLunEn=0x01` 并执行 `reboot_now()`，**约 2～3 秒冷重启直回原厂 Android `_a`**；
     - `[3] Reboot to Fastboot`：进入 Fastboot 维护。
   - **应急回退**：任何情况下长按进入 Fastboot 执行 `fastboot --set-active=a` 即可立即回到零改动的原厂 Android `_a`，或用电脑备份还原原厂 96 MiB `boot_b`。

> **已知后续专项优化项（不影响安全回退）**：① 持久化 `/private/var` 上 `PosterBoard` 触发 `no data store after 30 s`（实测阻塞约 67 s），导致进桌面之前黑屏偏久；② 独立 `boot_b` 滑动仍有轻微局部闪烁/撕裂与图标重载，单列为后续专项优化。
