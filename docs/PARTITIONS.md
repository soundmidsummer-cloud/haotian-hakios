# 手机端分区准备 · Xiaomi 15 Pro

[首页](../README.md) / [部署指南](DEPLOY.md) / 手机端存储

**目标**　在 haotian 的 UFS LUN 0 上提供一个名为 `darwin2` 的独立 GPT 分区，内容为适配本项目的 Darwin 26 / 23G90 原始 APFS 系统镜像。启动时 XNU 注册 `/dev/ufs_darwin2`，init 只读挂载该卷。

> [!WARNING]
> 修改 GPT 和写入系统卷都会持久改变手机，选错目标可能导致数据丢失或无法开机。以下步骤区分只读检查和写入操作。主线已有从预置卷启动的实机记录；下述新建分区流程尚未在空白设备上完整验收。先备份到电脑并确认能进入本机适用的恢复环境。

## 先选路径

| 本机情况 | 下一步 |
|---|---|
| 之前已用 `root_apfs=ufs_darwin2` 进入过桌面，系统版本未变 | 只做第 1 节核对，直接回到[部署指南](DEPLOY.md)。换内核或 XNUP 通常无需重分区 |
| 看得到 `darwin2`，内容未知 | 核对容量、来源及备份，按第 5 节只读回读。不明内容不要覆盖 |
| 只有 `darwin` 或历史记录里的 `sda35` | 先查实际 PARTNAME 和镜像版本。不要把旧卷重命名，也不要假定它是空闲空间 |
| 没有 `darwin2`，GPT 存在足够大的连续空闲区 | 按第 2 至 5 节准备、创建、写入并验证 |
| 手机设置显示空间充足，但 GPT 没有连续空闲区 | 见[没有未分配空间](#no-space)。先停在只读检查阶段 |

## 1. 从 Android 核对机型与分区名（只读）

在电脑终端执行。只连接一台已授权 USB 调试的手机，产品名应为 `haotian`。Windows 用户可以在 platform-tools 目录用 `.\adb.exe` 代替 `adb`。

```bash
adb devices
adb shell getprop ro.product.device
adb shell getprop ro.boot.slot_suffix
adb shell ls -l /dev/block/by-name/darwin2
adb shell ls -l /dev/block/by-name/userdata
adb shell cat /proc/partitions
```

记下当前槽位和符号链接实际指向。若 Android 拒绝访问或没有统一的 by-name 目录，在可信 Recovery 中用 root shell 查询 `/sys/class/block/*/uevent` 的 `PARTNAME`。权限错误或链接缺失不能单独证明分区不存在。

| 层次 | 名称或参数 | 用途 |
|---|---|---|
| GPT 分区名 | `darwin2` | 名称区分大小写，必须唯一。不要把 `ufs_` 写入 GPT 名称 |
| Android / Recovery | `/dev/block/by-name/darwin2` | 指向实际分区的链接，编号随设备布局变化 |
| Darwin | `/dev/ufs_darwin2` | [UFS 驱动](../patches/kernel-0042-ufs-sm8750-native-blockdev.patch)从 LUN 0 分区名生成节点 |
| 启动参数 | `ufs_probe=4 root_apfs=ufs_darwin2` | [主线打包脚本](../scripts/pack-darwin26-boot.sh)的默认路径。参数值不含 `/dev/` |
| 引导与数据 | `rd=md0`、`/private/var` | 引导 ramdisk 和默认内存数据卷。默认纯 RAM 路径无需另建 `darwin_var`、`darwin_data` 或 `darwin_nvram`；M4 显式持久化与双系统分区说明见 [第 7 节](#m4-partitions) |

旧记录中的 `/dev/ufs_darwin READY` 对应名为 `darwin` 的分区。它和 `darwin2` 可以同时存在。也不要将 APFS 内部卷名、GPT 分区名和 Linux 块设备编号混为一谈。

## 2. 备份并测量空闲区（只读检查）

先将个人数据、恢复所需文件和本机原厂镜像保存到电脑，确认备份可读。正在进行 OTA、快照合并或存储报错时暂停。以下示例要求可信 Recovery 提供 root shell、sgdisk、blockdev、dd、stat、awk、sha256sum。不要在运行中的 Android 上调整系统磁盘。

在电脑执行 `adb shell`，进入 **Recovery shell**。先查看磁盘拓扑。

```sh
id
ls -l /dev/block/by-name
cat /proc/mounts
cat /proc/swaps
for dev in /sys/class/block/sd?; do
    echo "$dev"
    readlink -f "$dev/device"
    cat "$dev/queue/logical_block_size"
done
```

根据 SCSI 设备路径末尾的 LUN 编号、分区链接和 GPT 内容交叉确认 UFS LUN 0。排除外接盘。将下方的 `DISK` 设为已核实的**整盘节点**，不要填分区节点。示例不预填盘符。

```sh
printf 'LUN 0 disk path > '
read -r DISK
test -b "$DISK" || exit 1
blockdev --getss "$DISK"
sgdisk --print "$DISK"
sgdisk --verify "$DISK"
sgdisk --first-aligned-in-largest "$DISK"
sgdisk --end-of-largest "$DISK"
```

当前 SM8750 路径按 4096 字节逻辑块、128 字节 GPT 表项读取。若逻辑块大小不同、GPT 主副本不一致、表项异常或分区重叠，停止。最后两条分别给出最大空闲区的对齐起点和末尾 LBA。核对该区间不与任何现有分区相交，也没有被厂商另作保留。不要用 `df` 的剩余容量或 Linux 的 512 字节扇区数代替这里的 LBA。

在 Recovery 里将当前 GPT 导出到临时目录。该命令只读手机分区表，备份文件写入 `/tmp`。

```sh
sgdisk --backup=/tmp/haotian-before.gpt "$DISK"
sha256sum /tmp/haotian-before.gpt
sgdisk --print "$DISK" > /tmp/haotian-before.txt
```

另开**电脑终端**，将两份文件拉到本机专用备份目录。不要覆盖以前的备份。

```bash
adb pull /tmp/haotian-before.gpt .
adb pull /tmp/haotian-before.txt .
sha256sum haotian-before.gpt
```

Windows 可用 `Get-FileHash .\haotian-before.gpt -Algorithm SHA256`。两端摘要必须一致。GPT 备份只能恢复分区描述，无法还原分区中的文件、加密密钥或被覆盖的数据。

<a id="no-space"></a>
### 没有未分配空间

原厂布局可能把剩余空间全部分给 `userdata`。删除照片、清理应用或恢复出厂设置都不会自动在 GPT 上留下可用区间。不要直接截短分区尾部，也不要套用其他设备的扇区表。

先离线确认文件系统类型、加密映射、元数据和原厂恢复要求。保留数据的方案必须先由匹配工具完成文件系统缩容并验证文件系统末端，再调整外层映射和分区边界。无法证明支持缩容时，按需要清空数据的重建方案评估。主线没有经过验证的 haotian 加密 userdata 缩容或重建脚本。未取得对应机型和固件的可靠方案前，请保留原布局。得到独立空闲区后，从第 2 节重新测量和备份。

## 3. 用实际镜像计算分区大小（电脑离线）

自备可启动的 23G90 原始 APFS 系统镜像。请勿使用压缩包、IPSW、DMG、Android sparse 镜像、整个磁盘的 GPT 镜像、CI 的 OpenLaunchd `root.img`、引导 ramdisk 或 `.xnup`。核对镜像来源、系统版本和原始 SHA-256。下面的 Python 代码只读本地文件并计算边界，不能验证 iOS 文件完整性。

```python
from pathlib import Path
import hashlib
import struct

image = Path(input("Raw APFS image > "))
size = image.stat().st_size
with image.open("rb") as f:
    f.seek(32)
    magic, block, count = struct.unpack("<4sIQ", f.read(16))
    if magic != b"NXSB" or block != 4096 or not count or count * block > size or size % 4096:
        raise SystemExit("Stop: check raw APFS format and length")
    f.seek(0)
    print("SHA256", hashlib.file_digest(f, "sha256").hexdigest())
first = int(input("First aligned free LBA > "))
last = int(input("Last free LBA (inclusive) > "))
start = (first + 255) // 256 * 256
blocks = size // 4096
end = start + (blocks + 255) // 256 * 256 - 1
if first <= 0 or end > last:
    raise SystemExit("Stop: insufficient contiguous space")
print("START", start, "END", end, "IMAGE_BLOCKS", blocks, "IMAGE_BYTES", size)
```

使用 Python 3.11 或更高版本。每 256 个 4 KiB 逻辑块为 1 MiB，终点包含在区间内。分区可以比原始镜像稍大。回读时只校验镜像实际字节数。

## 4. 新建单个分区（持久写入）

**只适用于已确认未分配的空间。** 已有 `darwin2` 的设备跳过本节。先卸载目标磁盘上的文件系统，确认没有活动的交换区、设备映射、快照或其他使用者。无法离线操作就停止。保留原有分区编号和全部边界，不碰 `boot_a/b`、`super`、`metadata`、基带或校准分区。

在同一 Recovery shell 中，选择一个已确认空闲的 GPT 表项编号 `N`，使用当前表已有范围内的低编号。当前驱动最多扫描前 256 项、收录 160 个分区。填写第 3 节计算的起止 LBA。先执行模拟，`--pretend` 必须保留。

```sh
printf 'Free entry number, START, END > '
read -r N START END
for v in "$N" "$START" "$END"; do
    case "$v" in ""|0*|*[!0-9]*) exit 1 ;; esac
done
test "$START" -le "$END" || exit 1
test "$START" -ge "$(sgdisk -F "$DISK")" || exit 1
test "$END" -le "$(sgdisk -E "$DISK")" || exit 1
sgdisk --pretend --new="${N}:${START}:${END}" \
  --typecode="${N}:7C3457EF-0000-11AA-AA11-00306543ECAC" \
  --change-name="${N}:darwin2" --print --verify "$DISK"
```

对照电脑备份，确认模拟输出只新增一项，编号、起止、名称与预期全部相同。这里使用标准 Apple APFS 类型 GUID。不要让工具顺带修复其他表项。确认准备写入后，才在同一会话单独执行下一段。若模拟报错或会话中断，从第 2 节重新核对。

```sh
test -b "$DISK" && test "$(blockdev --getss "$DISK")" = 4096 || exit 1
test ! -e /dev/block/by-name/darwin2 || exit 1
printf 'Type the exact disk path again > '
read -r CONFIRM
test "$CONFIRM" = "$DISK" || exit 1
test "${N:?}" -gt 0 && test "${START:?}" -le "${END:?}" || exit 1
test "$START" -ge "$(sgdisk -F "$DISK")" || exit 1
test "$END" -le "$(sgdisk -E "$DISK")" || exit 1
sgdisk --new="${N}:${START}:${END}" \
  --typecode="${N}:7C3457EF-0000-11AA-AA11-00306543ECAC" \
  --change-name="${N}:darwin2" "$DISK" &&
sgdisk --verify "$DISK" && sgdisk --info="$N" "$DISK"
```

重新进入 Recovery，重复第 2 节的磁盘识别和 GPT 检查。确认新节点指向刚创建的 LUN 0 分区，且其他分区未变。出现旧分区表仍在使用、链接未刷新或边界变化时不要继续。

## 5. 写入系统卷并回读

将镜像放在 Recovery 可读取、支持大文件的独立存储上。先核对镜像摘要。目标必须为本次新建、未挂载且无使用者的独立分区。已部署的系统只做回读，无需重复写入。

在 **Recovery shell** 中确认目标和源文件。将输出的真实节点、PARTNAME、分区编号、容量与第 4 节逐项核对。

```sh
TARGET=$(readlink -f /dev/block/by-name/darwin2)
test -b "$TARGET" || exit 1
echo "$TARGET"
cat "/sys/class/block/${TARGET##*/}/uevent"
blockdev --getsize64 "$TARGET"
cat /proc/mounts
printf 'Image block count from step 3 > '
read -r IMAGE_BLOCKS
```

**仅新建空分区执行以下写入。** 在前面已核实的同一 shell 内，输入镜像文件绝对路径（摘要使用小写十六进制）。确认摘要与电脑一致、容量足够，再执行最后的 dd 命令。不要把整盘 `DISK` 作为输出。

```sh
printf 'Raw image path > '
read -r IMAGE
test -f "$IMAGE" || exit 1
sha256sum "$IMAGE"
```

```sh
set -eu
test "$TARGET" = "$(readlink -f /dev/block/by-name/darwin2)"
grep -qx 'PARTNAME=darwin2' "/sys/class/block/${TARGET##*/}/uevent"
case "$IMAGE_BLOCKS" in ""|0*|*[!0-9]*) exit 1 ;; esac
test -f "/sys/class/block/${TARGET##*/}/partition"
HOLDERS=$(ls -A "/sys/class/block/${TARGET##*/}/holders")
test -z "$HOLDERS"
DEVNUM=$(cat "/sys/class/block/${TARGET##*/}/dev")
MOUNTS=$(awk -v device="$DEVNUM" '$3 == device {print $5}' /proc/self/mountinfo)
test -z "$MOUNTS"
printf 'Type the expected SHA-256 from the computer > '
read -r EXPECTED
ACTUAL=$(sha256sum "$IMAGE")
test "${ACTUAL%% *}" = "$EXPECTED"
test "$(stat -c %s "$IMAGE")" -eq "$((IMAGE_BLOCKS * 4096))"
test "$(blockdev --getsize64 "$TARGET")" -ge "$((IMAGE_BLOCKS * 4096))"
dd if="$IMAGE" of="$TARGET" bs=4194304 conv=fsync
```

写入后重启到 Recovery，再次确认节点和 `IMAGE_BLOCKS`。在支持该命令的环境中回读原始镜像长度。核对 dd 的读取计数、错误输出和最终 SHA-256。任何不一致都应停止。

```sh
dd if="$TARGET" bs=4096 count="$IMAGE_BLOCKS" | sha256sum
```

无需再格式化分区。先确认 Android 能正常启动并读取原数据，再按[临时启动步骤](DEPLOY.md#boot)验证桌面。检查日志依次出现 `/dev/ufs_darwin2 as the root`、`[ ok ] mount the Darwin volume read only`、`the system image is the root`。

## 6. 回退与求助

- 只更换临时启动包时，重启回 Android 即可结束本轮，新增的 GPT 分区仍保留。
- 如果本次只在原有空闲区新增了一个分区，优先保留该分区。确需撤销时，在离线环境中比对前后 GPT，仅移除自己新增且已备份的条目，再检查主副 GPT 与 Android。删除条目不会自动扩展 userdata。
- 如果原有条目发生变化、分区丢失或数据无法解密，停止写入。按本机原厂恢复方案处理，禁止加载其他手机的 GPT。不要通过格式化、切槽或重锁引导程序尝试修复。
- 排障时提供机型、固件版本、逻辑块大小、脱敏后的分区名称与容量，以及第一条挂载错误。不要公开原始 GPT、设备 GUID、私有镜像或完整启动日志。

<a id="m4-partitions"></a>
## 7. M4 可选持久化与离线双系统分区说明（显式 opt-in）

当在已核实的 haotian 上显式开启 M4（`ufs_write=1 var_apfs=1` / `dualboot_menu=1`，详见 [部署指南 §6](DEPLOY.md#m4-dualboot)）时，仅涉及以下既有分区，**不改动 LUN 0 GPT 布局，且绝不触碰 Android `boot_a`**：

| 分区名 | 本机实测节点与位置 | 大小 | M4 用途与硬件安全边界 |
|---|---|---|---|
| `darwin_var` | LUN 0（本机实测 `sda36`） | 4.90 GiB | M4 阶段 1 持久化 `/private/var` APFS 卷；`kernel-0234` 在 SM8750 UFS CDB 层硬锁白名单，仅允许该分区起止 LBA 范围内的 `WRITE(10)` 与 `SYNCHRONIZE CACHE(10)`，零改写 LUN 0 主/备 GPT；实机两轮重启后 `apfsck -cw` 退出 `RC=0`（0 损坏） |
| `boot_a` | LUN 4（本机实测 `sde14`） | 96 MiB | 原厂 Android 引导镜像；**全程只读保护、严禁刷写**，保证任意时刻 `fastboot --set-active=a` 均可直接回退原厂 Android |
| `boot_b` | LUN 4（本机实测 `sde49`） | 96 MiB | M4 阶段 2 独立双系统引导槽位（先零刷写 `fastboot boot` 预演并完整备份原厂 `boot_b` 后按需刷入）；`kernel-0235..0237` 仅在切槽指令（`dualboot_switch_slot=other`）下按高通 SM8750 实机布局更新 LUN 4 主/备 GPT（动态识别 Backup GPT 条目 LBA `bak_lba - 6 = 504825`，C 代码与 HyperOS `IBootControl` 双向抓包 100% 逐字节一致）并翻转 UFS `bBootLunEn`（`1↔2`） |

> **备份硬要求**：执行 M4 操作前，必须将本机 LUN 0 主/备 GPT、`darwin_var` 备份、LUN 4 主/备 GPT 以及原厂 96 MiB `boot_a` / `boot_b` 镜像保存至电脑仓库外目录并校验 SHA-256。不要照搬其他设备的分区编号（如 `sda36` / `sde49`），务必在每台机器上通过 `/dev/block/by-name/` 现场核实。
