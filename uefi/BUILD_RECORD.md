# BUILD_RECORD — 构建与测试记录

时间：2026-12-19。所有命令均在 WSL2 Ubuntu 24.04（内核 6.18.58.1-microsoft-standard-WSL2）中执行，工作目录映射到 `E:/uefi`（`/mnt/e/uefi`）。原始输出保存在 `E:/uefi/logs/`。

## 1. 环境

| 项 | 版本 / 值 |
| --- | --- |
| Python | 3.12.3（WSL 系统） |
| Clang / LLD | Ubuntu clang 18.1.3 / Ubuntu LLD 18.1.3；`/usr/lib/llvm-18/bin/ld64.lld`（为构建 kit 安装 `lld` 并软链到 `/usr/local/bin/ld64.lld`） |
| llvm-objcopy | 经 `OcDuetLib.tools()` 找到 |
| gcc | 系统 gcc（主机 C 测试） |
| zstd | 1.5.5（为构建 TWRP kit 安装） |
| 目标仓库 | `E:/uefi/repo` @ `34f62f9b00028eab92c50f7224890354f31160e0`（tag v0.8.0）+ 本次工作区改动（未提交） |

## 2. 基线（修改前）

```sh
cd /mnt/e/uefi/repo/boot/opencore && python3 -m unittest discover -s Utilities/tests
# Ran 67 tests in 1.184s — OK (skipped=7)
# OpenDuet build: 1687552 bytes, warnings 0
```

## 2.1 第二轮（SPMI repeater 支持，2026-12-19 09:05）

第一轮（USB2+ADB）真机验证后，新增 SPMI PMIC arbiter v7 / PMIH010x eUSB2 repeater 支持。最新数据（完整输出 `logs/build_tests.txt`）：

```
compileall-ok
5 boards, 4 SoCs: ok
kconfig: 7 files, 60 symbols, 4 fragments: ok
Ran 75 tests in 2.567s — OK (skipped=7)
sm8750 host test: all checks passed
OpenDuet bytes: 1703936 warnings: 0
sha256 5a354f89454a34d638f9318d680cf36742e8aa8f425e525308598173652e4ede  logs/OpenDuet.fd
```

- 真实 `haotian.dtb` 生成 **232 字节** entry（40 HEAD + 64 SM8750 体 flags=3 + 128 SPMI 体：present=1、12 组参数、core/chnls/obsrvr/cnfg 基址与大小、sid=7、ee=0、channel=0、reg_base=0xfd00）；见 `logs/real_dtb_recipe.txt`。
- 主机模拟新增 SPMI 模型（arbiter core VERSION 0x70020000/FEATURES 0x80060380、APID map 中 PPID 0x7fd 的 579/651 两项与 owner 3/0、observer 与 RW 通道 APID 651），覆盖：已启用零写、未启用初始化（EN_CTL1、12 组调优、清 force、RPTR_OK 轮询）、SPMI 版本非 v7/无 APID/超时/失败（读阶段非致命保留 bootloader 状态）、读回失败与 RPTR_OK 超时（初始化阶段致命并回退）、旧 104 字节无 SPMI 配方仍可用、非法 SPMI 参数零写。
- 第二版 TWRP 套件：`build/Darwin-OpenCore-TWRP-sm8750-spmi.zip`，26,763,971 B，SHA-256 `d9017f5104f90c689abf6076c55da77a85c1f1d993318f32c4adbabe2cc6dc73`；解包核对 `prebuilt/OpenDuet` SHA-256 与 `logs/OpenDuet.fd` 一致（`5a354f89…`），`strings` 含 `SPMI repeater PPID, APID`、`eUSB2 repeater is not up, initializing it`；套件内 `OcUsbLib.py` 含 8 处 `SM8750_SPMI`。构建日志 `logs/kit_build_spmi.txt`（同样有 `llvm-strip` 对 Python 的 warning，EXIT=0）。
- 此版本于 2026-12-19 09:17 在 Xiaomi 15 Pro 上经 `fastboot boot` 真机启动验证：日志确认 SPMI 读通路成功并读到 `eUSB2 repeater already enabled and OK … EN_CTL1|STATUS 0x8080`（零写），随后枚举 `18d1:d001` 与 ADB 正常；实测摘录与判据结果见 `DEVICE_VERIFICATION.md` §10.6、证据见 `EVIDENCE_LEDGER.md` E-15/E-16。产物本身未重新构建（构建于 09:05）。

## 2.2 第二版真机运行归档（无新构建）

- 日志：`logs/device_uefi_log_spmi_round2.txt`（3,237 B，53 行，用户命令 `adb -s UEFI000001 shell log > device_uefi_log_spmi.txt`）。
- 旁证：`logs/device_info_round2.txt`（OpenDuet / MIDR `514f0014` / 1440×3200）、`logs/device_state_round2.txt`（`device`）、`logs/device_windows_pnp_round2.txt`（`USB\VID_18D1&PID_D001\UEFI000001` OK）。
- 说明：Windows `cmd.exe` 无 `grep`，可用 `findstr /C:"SM8750 USB" <file>`；不影响已归档日志的判读。

## 2.3 第三版套件（`--install`，recovery/冷启动测试用，2026-12-19 09:29）

在第二版基础上用同一份修改后源码加 `--install` 构建（`/tmp/kitrepo2`，`python3 tools/opencore-kit.py --twrp --install --python /tmp/cpython-3.12.16-aarch64.tar.zst -o /mnt/e/uefi/build/Darwin-OpenCore-TWRP-sm8750-spmi-install.zip`）：

- 产物：`build/Darwin-OpenCore-TWRP-sm8750-spmi-install.zip`，**26,764,566 B**，SHA-256 `d9d74cd6bbc22d9d0f0ae54e9bf3e70556549dcb3a1f00317411728fcf777c58`；日志 `logs/kit_build_spmi_install.txt`（仅同样 `llvm-strip` 对 Python warning，EXIT=0）。
- 解包核对：`META-INF/com/google/android/update-binary` 第 12 行 `install="--install"`；`prebuilt/OpenDuet` SHA-256 `5a354f89454a34d638f9318d680cf36742e8aa8f425e525308598173652e4ede`（与 `logs/OpenDuet.fd` 一致）；含 `reboot-recovery` 与 SPMI 字符串。
- 用途：TWRP 中刷入后写 **当前槽 `recovery_a`**（先备份到 `/sdcard/Download/Darwin-backup`），boot/Android 不动；用于 §11 冷启动/recovery 路径验证。**已真机执行并失败**：该机 GKI 分体布局下 ABL 不接受该 recovery 镜像（见 §2.4 / `DEVICE_VERIFICATION.md` §11.5，E-17）；`recovery_a` 已刷回 TWRP。

## 2.4 分体 recovery 失败后的双启动候选（2026-12-19 17:50）

- 失败根因与取证见 `DEVICE_VERIFICATION.md` §11.5、`EVIDENCE_LEDGER.md` E-17：该机 `recovery_a` 为 kernel_size=0、由 `boot_a` kernel 启动，套件 recovery 镜像不被 ABL 接受。
- 修改 `repo/boot/opencore/Platform/OpenPick/OpenPick.S`：扫描 DTB 中 `bootmonitor.bootmode=normal|recovery`（该机实测标记），normal→Android、recovery→Darwin。
- `tools/build_dual_boot.py`（WSL，仓库代码 + `logs/install_run/EFI`、`dump`、`boot_a_twrp_backup.img`）：
  - 重建 OpenPick：2,235 B（`logs/install_run/OpenPick.new`）。
  - 候选：`build/Darwin-OpenPick-haotian-boot-test.img`，100,663,296 B，sha256 `fa645ed8f5e5a60ade9185afdd7f292ceb3aab5b79e195e4249b40b7063cfa4b`；header v4、`kernel_size=41,810,832`、`ramdisk_size=0`、`signature_size=0`；AVB footer partition_size 100,663,296；内嵌 Android kernel 与 `boot_a_twrp_backup.img` 的 kernel（36,866,560 B）逐字节一致，`android_at=0x200000`、`darwin_at=0x2600000`（`ARMd`/`ODCF` 正常）。
  - 已刷入真机：普通开机仍为 Android（`c6968f99`）；`adb reboot recovery` 进入 OpenDuet 但 USB 未起、屏幕 `error code 0x15`（缺 RPMh LDO，见 §2.5）。

## 2.5 RPMh USB LDO 版（2026-12-19 18:47，最终测试镜像）

- 新增最小 RPMh 上电（`Platform/OpenDuet/Sm8750Usb.h`，错误码 22–24）：cmd-db `0x81c60000` 查 5 个 LDO 资源地址（`ldob15` 0x40c00 1.8 V、`ldob5` 0x41300 3.104 V、`ldod2` 0x43000 0.88 V、`ldog3` 0x44000 1.2 V、`ldof1` 0x43200 0.88 V）；经 `drv@2` `0x16520000` TCS offset `0xd00` 的 TCS0 发 `VOLTAGE`/`MODE`(7 HPM)/`ENABLE` 命令，等待 IRQ_STATUS 并清理；主机模拟新增 cmd-db 与 RPMh TCS 模型及失败回退用例。
- 重建 OpenDuet：**1,708,032 B，0 warnings，sha256 `e034f7da19079c54bdbea2a6c5887e229cd00d1fa463268c8b03e6172ababbf2`**（`logs/OpenDuet_rpmh.fd`，以及 `logs/install_run/EFI/OC/UEFI/OpenDuet.bin`）；双启动镜像重打：`build/Darwin-OpenPick-haotian-boot-test.img`，100,663,296 B，sha256 **`e8ba3c30fc2704b798b4889a0e05426b4ed42019e2d64e77fce25da911fe32bc`**（`tools/build_dual_boot.py`），已刷入 `boot_a`。
- 验证：75 tests OK（7 skipped）；host harness all checks passed（含 RPMh 断言与两处失败回退）；真机温/冷 recovery 均 ENUMERATED + ADB（`logs/device_uefi_log_cold1.txt`、`device_uefi_log_cold2.txt`）。
- 当前 `boot_a` = 此镜像；恢复原 `boot_a` 用 `logs/install_run/boot_a_twrp_backup.img`（sha256 `4bb4fdaa…`）。

## 2.6 适配分体 GKI 的 TWRP install 套件 + 诊断套件（2026-12-19 19:22，待真机安装）

- **install 适配**：`Library/OcRecoveryLib.py::place_of` 检测 `recovery` 分区 `kernel_size==0`（分体 GKI）时返回 `Place('boot', boot_a, ...)`；`Platform/OpenCore/OpenCore.py` 走既有 `target='boot'` 路径（备份 `boot_a` → `OcDualLib.compose(OpenPick, stock, OpenDuet)` → 写后读回/失败回写 → 清 misc）。`test_recovery.py::WhereItLives.test_a_partition_of_its_own` 更新为期望 `('boot','boot_a')` 与 `beside Android`。`Docs/TWRP.md`、`Platform/OpenRecovery/update-binary` 文案、`README.md` 同步。
- **诊断模式**：`Platform/OpenDuet/Sm8750Usb.h` 增加 `#ifndef SM8750_USB_DIAG / #define SM8750_USB_DIAG 0`；`=1` 时 bringup 前强制 GDSC 关（`SW_COLLAPSE=1`+清 `RETAIN_FF`，等 `CFG_GDSCR.POWER_DOWN`）与 repeater `EN_CTL1=0`（SPMI 写+读回），随后走正常 bringup。主机 harness 增加 diag 分支断言（`-DSM8750_USB_DIAG=1`）。
- **测试**：75 Python tests OK（7 skipped）；host harness 正常与 diag 编译均 `all checks passed`（`logs/build_tests_install.txt`）。
- **产物**（`tools/build_install_kits.sh`，WSL，仓库副本 LF 归一化；`/tmp/kitrepo_boot`、`/tmp/kitrepo_diag` 的 diag 副本 `sed` 把 `SM8750_USB_DIAG` 改为 1 后构建）：
  - `build/Darwin-OpenCore-TWRP-sm8750-install-boot.zip`：26,771,347 B，sha256 `e26f61c7daafc970861718728ee00f6da7113142a8572d9b6dbdf5431ed07a12`；`prebuilt/OpenDuet` sha256 `e034f7da…`（无 DIAG 字符串），`prebuilt/OpenPick` sha256 `a940f294…`。
  - `build/Darwin-OpenCore-TWRP-sm8750-install-diag.zip`：26,771,642 B，sha256 `358c782df386891f6997bcb965badb1dc2bb1d9d0e8befe8524e4b5721606bd1`；`prebuilt/OpenDuet` sha256 `5734db71…`（含 3 条 DIAG 字符串），同一 `prebuilt/OpenPick`。
  - 两个套件的 `OcRecoveryLib.py` 均含 `beside Android`（3 处）。套件构建日志 `logs/kit_build_install_boot_diag.txt`（有既知的 `llvm-strip` 警告，EXIT=0）。**未在手机 TWRP 安装**；步骤/判据见 `DEVICE_VERIFICATION.md` §12。

## 3. 修改后的测试与 OpenDuet 构建

执行脚本与完整输出见 `E:/uefi/logs/build_tests.txt`（第一轮基线）与 **`E:/uefi/logs/build_tests_rpmh.txt`**（最终 RPMh 版：`Ran 75 tests … OK (skipped=7)`、`sm8750 host test: all checks passed`、`OpenDuet bytes: 1708032 warnings: 0`，sha256 `e034f7da…` 与刷机镜像一致）：

```
== compileall ==
compileall-ok
== boards/kconfig checks ==
5 boards, 4 SoCs: ok
kconfig: 7 files, 60 symbols, 4 fragments: ok
== OpenCore tests ==
Ran 74 tests in 2.221s
OK (skipped=7)
== OpenDuet build ==
OpenDuet bytes: 1699840 warnings: 0
== SM8750 host harness ==
sm8750 host test: all checks passed
== sha256 ==
99f1d8f81421b4c618900c0330b16efddd78ecfdd2fa2c4b530301916128d30d  /mnt/e/uefi/logs/OpenDuet.fd
```

说明：
- 74 = 原 67 + 新增 `test_sm8750.py` 7 项；其中主机 C 测试在本环境实际编译运行（gcc），其余 7 个 skip 为仓库原有 skip（与本次无关）。
- OpenDuet（`clang -target aarch64-none-elf -O2 …` + `ld.lld -pie` + `llvm-objcopy -O binary`）：1,699,840 B，**0 警告**（新增模块通过与现有 `-Wall -Wextra`）。
- 主机 C 测试单独命令与输出：

```sh
cd /mnt/e/uefi/repo/boot/opencore/Utilities/tests/sm8750
gcc -std=c11 -O2 -Wall -Wextra -Werror -I../../.. test_sm8750_usb.c -o /tmp/test_sm8750_usb
/tmp/test_sm8750_usb        # sm8750 host test: all checks passed
```

- 新增/修改文件 SHA-256（当前工作区）：
  - `Platform/OpenDuet/Sm8750Usb.h` `0585858ef12eda0d4b2fb104366843f2ccba61177cf9890d9a9ebb9626a5e9c0`
  - `Utilities/tests/test_sm8750.py` `5fcf806c5745c57a997965cae744c40fd9bf3888c84d182b1335a5d69e54f6f2`
  - `Utilities/tests/sm8750/test_sm8750_usb.c` `97772dd217d2798693b16c054329ea885d1b941c9a44e03b1ed821723e8641bb`
  - 完整 unified diff（含未跟踪新文件，共 1822 行）：`E:/uefi/logs/sm8750_usb.patch`

## 4. 用真实 Xiaomi 15 Pro DTB 验证配方生成

脚本 `E:/uefi/tools/verify_real_dtb.py`（WSL 运行），输出 `E:/uefi/logs/real_dtb_recipe.txt`：

```
driver: {"controller": "SM8750", "base": "0xa600000", "node": "/soc/ssusb@a600000", "chip": "sm8750",
 "clocks": "0x1", "steps": [], "gcc": "0x100000", "gcc_size": "0x1f4200",
 "tcsr": "0xf204008", "tcsr_size": "0x3004", "phy": "0x88e3000", "phy_size": "0x29c",
 "dwc3_size": "0x100000", "repeater": "0x1", "iommu": "0x15000000", "stream": "0x40"}
config UEFI>Usb: {"Controller":"SM8750","Base":"0xa600000","Iommu":"0x15000000","Stream":"0x40","Steps":[],
 "Gcc":"0x100000","Tcsr":"0xf204008","Phy":"0x88e3000","GccSize":"0x1f4200","TcsrSize":"0x3004",
 "PhySize":"0x29c","Dwc3Size":"0x100000","Repeater":"0x1"}
check_config Usb errors: []
entry bytes: 104
hex: 4f445553 03000000 03000000 00000000 0000600a00000000 0000001500000000 40000000 00000000
     01000000 00000000 0000100000000000 0840200f00000000 00308e0800000000 421f000000000000
     0430000000000000 9c02000000000000 0000100000000000
usb_lines:
   USB: SM8750 at 0xa600000 (OpenDuet's SM8750 module)
     M31 eUSB2 PHY 0x88e3000, GCC 0x100000, TCSRCC 0xf204008: clocks, resets and PHY are brought up and read back by OpenDuet
     its eUSB2 repeater is in the phone's tree (SPMI): not driven by OpenDuet, left as the bootloader set it
```

## 5. TWRP 套件 ZIP（实际产物）

产物：`E:/uefi/build/Darwin-OpenCore-TWRP-sm8750.zip`
大小：26,753,473 B（25 MiB）；SHA-256：`8ca9633f37d31fc430e4b1c83e5343e52ac4546175f604289fde93e8444cb3b0`
内容（`unzip -l` 共 751 项）：`Darwin-OpenCore/`（OpenCore 源码含本次修改）+ `prebuilt/{OpenDuet,loader.efi,launchd,OpenPick,loaders/…}` + `META-INF/.../update-binary`；不含内核（UEFI alone 套件）。

构建过程（如实记录）：
1. 首次在 `/mnt/e/uefi/repo` 直接运行 `tools/opencore-kit.py` 失败：Windows 侧 Git 检出为 CRLF，`arch/arm64/boot/build.sh` 报 `set: invalid option`。→ 不改动工作区，复制到 `/tmp/kitrepo` 并把跟踪文件 CRLF→LF 后再构建。
2. 第二次失败：`OcRamDiskLib.build_launchd` 找不到 `ld64.lld`。→ `apt-get install -y lld` 并 `ln -sf /usr/lib/llvm-18/bin/ld64.lld /usr/local/bin/ld64.lld`。
3. 第三次成功：

```sh
# 在 /tmp/kitrepo（repo 的 LF 副本，含本次修改）
git add -N boot/opencore/Platform/OpenDuet/Sm8750Usb.h \
           boot/opencore/Utilities/tests/test_sm8750.py \
           boot/opencore/Utilities/tests/sm8750/test_sm8750_usb.c
python3 tools/opencore-kit.py --twrp \
  --python /tmp/cpython-3.12.16-aarch64.tar.zst \
  -o /mnt/e/uefi/build/Darwin-OpenCore-TWRP-sm8750.zip
# EXIT=0
# (llvm-strip warning: can't process non-object and non-archive file: .../bin/python3.12)
# opencore-kit: no kernel ...: this ZIP makes the UEFI alone
# /mnt/e/uefi/build/Darwin-OpenCore-TWRP-sm8750.zip: 25 MiB, 297 files and the built loader, OpenDuet, launchd
```

- 手机 Python 归档：`cpython-3.12.16+20261215-aarch64-unknown-linux-musl-lto+static-full.tar.zst`（70,692,368 B），SHA-256 `b716d364a0e3e9fb58ae3cecbf2aec018f501ee2cde40106086ce2df0c5f15f9` 与 `tools/opencore-kit.py` 的 `PYTHON_SHA256` 一致。
- 套件内 `prebuilt/OpenDuet` SHA-256 = `99f1d8f81421b4c618900c0330b16efddd78ecfdd2fa2c4b530301916128d30d`，与第 3 节构建产物完全一致；对其执行 `strings | grep -c 'SM8750 USB'` = **53**，说明新模块已编入；套件内 `boot/opencore/Library/OcUsbLib.py` 含 27 处 `SM8750`。
- 残留注意：`llvm-strip` 对 Python 可执行文件的 warning（套件构建仍返回 0）；未在手机上实际解包运行该 Python，首次刷入时若套件启动脚本报 Python 错误需回头处理（与本 USB 代码无关）。

## 5.1 真机结果（2026-12-19 08:50–08:53，事后补记）

用该套件在手机上生成的镜像经 `fastboot boot` 临时启动后，真机验证通过：`adb devices -l` → `UEFI000001 device`，Windows PnP → `USB\VID_18D1&PID_D001\UEFI000001`，`adb shell info` / `adb shell log` 正常；完整 50 行 UEFI 日志见 `logs/device_uefi_log.txt`（显示 SM8750 模块全部里程碑、`USB: on the bus. DSTS 0x820001`、`bytes a packet 0x200`、`adb: a computer, version 1000001`）。验证范围与判读见 `DEVICE_VERIFICATION.md` §1.2。

## 6. 未在本工作区完成 / 无法完成

- **未生成/烧录完整 `UEFI-mivendor.img`**：需要用户在手机上运行套件（读取其私有 dump 与分区），本次只交付通用 TWRP 套件。真机上套件会自动按其自身设备树生成 `Darwin-OpenCore/mivendor/UEFI-mivendor.img`。
- 未做真机 USB 枚举/ADB 验证（见 `DEVICE_VERIFICATION.md`）。
- 未构建 loader 的其它测试（`arch/arm64/boot/build.sh` 在 kit 构建中实际编译了 6 个位置版本并成功）。

## 7. 用户在真机上的构建/启动命令（摘要）

```text
1) 手机进入 TWRP，刷入 E:/uefi/build/Darwin-OpenCore-TWRP-sm8750.zip（不写分区）
2) 输出在 /sdcard/Download/Darwin-OpenCore/mivendor/UEFI-mivendor.img
3) 复制到电脑；手机重启到 fastboot：
   fastboot devices
   fastboot boot UEFI-mivendor.img
4) 电脑端：
   adb devices            # 期待 18d1:d001 对应设备
   adb shell info
   adb shell log | tail
```

完整验收与故障恢复步骤见 `DEVICE_VERIFICATION.md`。
