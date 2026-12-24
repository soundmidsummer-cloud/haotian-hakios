# 项目交付索引 — Xiaomi 15 Pro (SM8750) M31 eUSB2 PHY 与 UEFI USB Device / ADB

工作区：`E:/uefi`
目标仓库：`https://github.com/oosexgang/xnu-uefi`，标签 `v0.8.0`（HackiOS UEFI 0.8.0），克隆在 `E:/uefi/repo/`
参考源码与提取物：`E:/uefi/reference/`（Linux 主线、U-Boot 邮件列表补丁、haotian 设备树与 DTS）
构建/测试/真机原始日志：`E:/uefi/logs/`

> **当前结论（2026-12-19 18:55 更新）**
> 1. **`fastboot boot` 路径已真机验证（DEVICE_VERIFIED）**：Xiaomi 15 Pro 上 SM8750 的 M31 eUSB2 PHY、GCC/TCSRCC 时钟/复位/GDSC、DWC3 包装器与 USB 2 High-Speed Device Mode + ADB 全流程成功（第一版套件 `8ca9633f…`，`logs/device_uefi_log.txt`）。
> 2. **SPMI eUSB2 repeater 支持（第二版套件 `d9017f51…`）已真机验证**：`SPMI repeater PPID, APID 0x000007fd0000028b`、`arbiter core VERSION/FEATURES 0x8006038070020000`、`already enabled and OK … 0x8080`（零写），枚举与 ADB 正常（`DEVICE_VERIFICATION.md` §10.6）。
> 3. **recovery 启动路径（第三阶段）已真机验证**：`-install` 写 `recovery_a` 因该机 GKI 分体布局失败（§11.5）；改为 `boot_a` 双启动（OpenPick 识别 `bootmonitor.bootmode=normal|recovery`，Android kernel 逐字节保留）+ 最小 RPMh USB LDO 上电（cmd-db → `drv@2` TCS：`ldob15` 1.8 V、`ldob5` 3.104 V、`ldod2` 0.88 V、`ldog3` 1.2 V、`ldof1` 0.88 V）。首次 recovery 启动的 `error code 0x15` 已定位并修复；**`adb reboot recovery`（温）、关机后音量上+电源（冷，18:52）、无 USB 线冷启动 25 s 后插线（19:08）三种方式都能进入 UEFI 并枚举 `UEFI000001`、ADB 正常**，正常开机仍进 Android（`logs/device_uefi_log_cold1.txt`、`cold2.txt`、`cold3_nocable.txt`；§11.6–§11.7）。
> 4. **仍未真机触发**：GDSC 从关到开、repeater 未启用时的 SPMI 写/初始化分支（三次 recovery 日志均为 `GDSC was already on`、`repeater already enabled and OK 0x8080`，连不插线冷启动也一样——ABL 在 recovery 启动时无条件打开它们）、失败回退、`sm8750_usb_shutdown`、SMMU 改写（仅主机模拟/构建级）。**未实现**：RPMh CX/互连投票、Type-C 角色/热插拔、USB3/QMP、大流量与长时间稳定性验证。
> 5. **新增 TWRP install 套件（2026-12-19 19:2x，BUILD_VERIFIED，待真机安装）**：`-install` 逻辑已适配分体 GKI recovery——检测到 `recovery` 分区无内核时自动改为把双启动镜像写入 **`boot_a`**（备份 `boot_a` 后读回校验、失败回写），不再写无效的 `recovery_a`。`build/Darwin-OpenCore-TWRP-sm8750-install-boot.zip` 为正常版；`build/Darwin-OpenCore-TWRP-sm8750-install-diag.zip` 为诊断版（`SM8750_USB_DIAG=1`，启动时先强制关闭 USB30 GDSC 与 repeater 再走正常 bringup，用于真机触发 GDSC 上电分支与 repeater 初始化写分支）。步骤/判据见 `DEVICE_VERIFICATION.md` §12。

## 交付文档

| 文件 | 内容 |
| --- | --- |
| `USB_DRIVER_AUDIT.md` | 第一阶段：v0.8.0 工程 USB 代码审计（入口、现有驱动、缺口、基线复现） |
| `SM8750_M31_EUSB2_DESIGN.md` | 设计、寄存器依据、初始化顺序、错误码、回退、**SPMI repeater 实现（§12）**、许可证审查、DWC3 集成 |
| `HARDWARE_EVIDENCE.md` | SM8750 / Xiaomi 15 Pro 硬件证据链：手机原生 DTB、CLO DTS、Linux、U-Boot 补丁、**真机日志与真机寄存器 peek（SPMI v7/APID 651/PPID 0x7fd）** |
| `BUILD_RECORD.md` | 构建环境、命令、输出、测试结果、真实 DTB 生成的 232 字节配方、两版 TWRP 套件与哈希、未完成项 |
| `DEVICE_VERIFICATION.md` | 真机验证全过程：第一版（§1.2）、第二版 SPMI（§10.6）、第三阶段 recovery/冷启动 + `boot_a` 双启动 + RPMh（§11.5–§11.6）与未覆盖项声明 |
| `PORT_STATUS.md` | 每项功能的状态矩阵（NOT_IMPLEMENTED / IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED） |
| `EVIDENCE_LEDGER.md` | 证据台账（每条结论的来源、可信级别、局限） |

## 产物与证据

| 路径 | 说明 |
| --- | --- |
| `build/Darwin-OpenCore-TWRP-sm8750.zip` | 第一版套件（已真机验证，sha256 `8ca9633f37d3…`），保留作对照 |
| `build/Darwin-OpenCore-TWRP-sm8750-spmi.zip` | **第二版套件**（含 SPMI repeater 支持，26,763,971 B，sha256 `d9017f5104f94…`），**已真机验证 SPMI 读通路/零写分支**；写/初始化分支待触发 |
| `logs/device_*.txt` | 第一版真机证据：`device_uefi_log.txt`、`device_adb_devices.txt`、`device_info.txt`、`device_windows_pnp.txt`、`device_peek_spmi.txt`（真机寄存器只读 peek） |
| `build/Darwin-OpenCore-TWRP-sm8750-spmi-install.zip` | **第三版测试套件（`--install`，26,764,566 B，sha256 `d9d74cd6…`）**：写 `recovery_a`；在分体 GKI 机器上**已实测失败**（重启落 fastboot，§11.5），`recovery_a` 已刷回 TWRP，不再使用 |
| `build/Darwin-OpenPick-haotian-boot-test.img` | **当前 `boot_a` 双启动镜像（已真机验证）**：OpenPick 识别 `bootmonitor.bootmode=normal\|recovery` + Android kernel 逐字节保留 + OpenDuet（含 SPMI repeater 与 RPMh USB LDO），100,663,296 B，sha256 `e8ba3c30…`。正常开机→Android，音量上+电源 / `adb reboot recovery`→UEFI。原 `boot_a` 备份在 `logs/install_run/boot_a_twrp_backup.img`（sha256 `4bb4fdaa…`） |
| `build/Darwin-OpenCore-TWRP-sm8750-install-boot.zip` | **新版 TWRP install 套件（正常版，适配本机）**：26,771,347 B，sha256 `e26f61c7daafc970861718728ee00f6da7113142a8572d9b6dbdf5431ed07a12`；安装时自动备份 `boot_a` 并写入双启动镜像（OpenPick + Android kernel + OpenDuet/RPMh），正常开机 Android、音量上+电源进 UEFI；**待真机安装**（§12） |
| `build/Darwin-OpenCore-TWRP-sm8750-install-diag.zip` | **新版 TWRP install 套件（诊断版）**：26,771,642 B，sha256 `358c782df386891f6997bcb965badb1dc2bb1d9d0e8befe8524e4b5721606bd1`；在正常版基础上 `SM8750_USB_DIAG=1`，启动时强制先把 USB30 GDSC 与 eUSB2 repeater 置为关闭/未使能，用于验证 GDSC 关→开与 repeater 写/初始化分支；**待真机安装**（§12） |
| `build/Darwin-OpenCore-TWRP-sm8750-install.zip`（旧） | 旧 `-install` 套件（写 `recovery_a`，分体 GKI 上失败，§11.5），保留作对照，不再使用 |
| `logs/device_*_round2.txt` | 第二版真机证据：`device_uefi_log_spmi_round2.txt`（53 行，SPMI/repeater 日志）、`device_info_round2.txt`、`device_state_round2.txt`、`device_windows_pnp_round2.txt` |
| `logs/device_*_cold1.txt` / `*_cold2.txt` / `*_cold3*` | 第三阶段真机证据：温 recovery（18:49）、冷 recovery（18:52）、无 USB 线冷启动后插线（19:08）的日志、`adb devices`、`info`、Windows PnP；`logs/cmddb_peek.bin`（cmd-db dump） |
| `logs/install_run/` | 分体 recovery 取证与产物：安装日志、TWRP recovery 备份、`boot_a_twrp_backup.img`、`EFI/`、`dump/`、`OpenDuet.bin`（sha256 `e034f7da…`）、`OpenPick.new` |
| `logs/build_tests.txt`、`logs/build_tests_rpmh.txt`、`logs/real_dtb_recipe.txt`、`logs/kit_build_spmi*.txt`、`logs/sm8750_usb.patch` | 构建/测试/真实 DTB 配方/套件构建/完整补丁 |

## 代码与测试（仓库 `E:/uefi/repo` 内）

| 路径 | 变更 |
| --- | --- |
| `boot/opencore/Platform/OpenDuet/Sm8750Usb.h` | **新**：独立 SM8750 上电模块（MMIO 边界检查 + `duet_probe`；TCSRCC 参考时钟门控；USB30 GDSC；控制器复位；共享 RCG 200 MHz / 19.2 MHz；5 路分支；**RPMh USB LDO 上电（cmd-db → `drv@2` TCS，5 个 LDO）**；SPMI PMIC arbiter v7 发现 + 仅 repeater 窗口读写 + 读回；M31 复位与 18 条寄存器序列；QSCRATCH；逐写读回、错误码 1–24、日志、按所有权回退、幂等重入、`sm8750_usb_shutdown`） |
| `boot/opencore/Platform/OpenPick/OpenPick.S` | 识别 DTB `/chosen/bootargs` 的 `bootmonitor.bootmode=normal\|recovery`（Android 正常启动 → Android；音量上+电源 recovery → OpenDuet） |
| `boot/opencore/Library/OcUsbLib.py` | 识别 M31 PHY；解析 haotian 的 SPMI arbiter 与 repeater 节点（reg-names、sid、ee、reg_base、`qcom,param-override-seq`）；生成 version 3 / kind 3 配方（104 字节基础体 + 存在时追加 128 字节 SPMI 体 = 232 字节）；全字段校验 |
| `boot/opencore/Platform/OpenDuet/Usb.h` | v3 配方解析（含可选 SPMI 体）、`sm8750_port` 集成：`sm8750_usb_bringup(cfg, spmi, dwc3, size)` → `dwc3_start` |
| `boot/opencore/Platform/OpenDuet/OpenDuet.c` | `usb_off_already` 对 v3 先查 GDSC 与 master 门控，电源/时钟不在时不探测 DWC3 |
| `boot/opencore/Library/OcConfigurationLib.py` | `UEFI > Usb` 增加 `Gcc/Tcsr/Phy/…/Repeater/Spmi` 可选键 |
| `boot/opencore/Platform/OpenCore/OpenCoreBuild.py` | 把 SM8750 字段（含 `Spmi` 子字典）写入 `config.plist` |
| `boot/opencore/Platform/OpenCore/OpenCore.py` | `usb_lines()` 描述 SM8750 配方与 SPMI repeater 路径 |
| `boot/opencore/Utilities/tests/test_sm8750.py` | **新**：8 个 Python 测试（识别、232/104 字节配方、配置→payload、拒绝非 SM8750/断链、SPMI 缺失降级、非法配方、主机 C 测试） |
| `boot/opencore/Utilities/tests/sm8750/test_sm8750_usb.c` | **新**：C 模块主机模拟测试（寄存器空间 + SPMI arbiter v7/repeater 模型；成功/幂等/下电/回退/PHY 读回失败/GDSC 超时/无应答/RCG/门控超时/SPMI 版本/无 APID/超时/失败/读回失败/RPTR_OK 超时/旧 104 字节配方/非法参数） |

文档同步更新：`repo/README.md`、`repo/boot/opencore/Platform/OpenDuet/README.md`、`repo/boot/opencore/Docs/Configuration.md`。

## 快速复现（WSL Ubuntu 24.04，clang/lld/gcc/Python 3.12）

```sh
cd /mnt/e/uefi/repo/boot/opencore
python3 -m unittest discover -s Utilities/tests            # 75 tests, OK (7 skipped)
python3 - <<'PY'
import sys; from pathlib import Path; sys.path.insert(0,'.')
from Library import OcDuetLib
OcDuetLib.build(Path('/tmp/OpenDuet.fd')); print('warnings', len(OcDuetLib.warnings))
PY
cd Utilities/tests/sm8750 && gcc -std=c11 -O2 -Wall -Wextra -Werror -I../../.. test_sm8750_usb.c -o /tmp/t && /tmp/t
```

真机结论：`fastboot boot` 路径（第一版/第二版）与 `boot_a` 双启动下的 recovery 启动路径（温/冷，第三阶段含 RPMh LDO）均 DEVICE_VERIFIED（USB2 小流量 ADB）；日志 `logs/device_uefi_log*.txt`。未覆盖项见 `DEVICE_VERIFICATION.md` 顶部声明与 `BUILD_RECORD.md`。
