
## 12. TWRP install 套件（适配 `boot_a` 双启动）与诊断套件（待真机安装）

### 12.1 变更

- `OcRecoveryLib.place_of`：若 `recovery` 分区镜像的 `kernel_size == 0`（分体 GKI，recovery 由 boot kernel 启动），返回 `Place('boot', boot_a, ...)`；OpenCore 的 `target='boot'` 路径据此备份 `boot_a`、用 `OcDualLib.compose(OpenPick, stock, OpenDuet)` 生成双启动镜像、写后读回校验（失败回写）、清 misc，并重启进入 recovery（即 OpenPick → OpenDuet）。
- 修复了 §11.5 的 `-install` 失败根因（不再把 UEFI 写进 `recovery_a` 的 kernel 段 + dummy ramdisk）。
- 诊断套件额外以 `SM8750_USB_DIAG=1` 编译 `Sm8750Usb.h`：bringup 前强制关闭 USB30 GDSC（`SW_COLLAPSE=1`、清 `RETAIN_FF`、等待 `CFG_GDSCR.POWER_DOWN`）并经 SPMI 把 repeater `EN_CTL1` 清 0，再走正常流程（预期日志出现 `DIAG forcing USB30 primary GDSC off` → `USB30 primary GDSC on`，以及 `DIAG forcing eUSB2 repeater off` → `eUSB2 repeater is not up, initializing it` → `initialized and OK`）。

### 12.2 产物（BUILD_VERIFIED，未真机安装）

| 套件 | 大小 | SHA-256 | 说明 |
| --- | --- | --- | --- |
| `build/Darwin-OpenCore-TWRP-sm8750-install-boot.zip` | 26,771,347 B | `e26f61c7daafc970861718728ee00f6da7113142a8572d9b6dbdf5431ed07a12` | 正常版（OpenDuet sha256 `e034f7da…`） |
| `build/Darwin-OpenCore-TWRP-sm8750-install-diag.zip` | 26,771,642 B | `358c782df386891f6997bcb965badb1dc2bb1d9d0e8befe8524e4b5721606bd1` | 诊断版（OpenDuet sha256 `5734db71…`，含 3 条 `DIAG` 字符串） |

两者内含相同 `prebuilt/OpenPick`（sha256 `a940f294…`，含 `bootmonitor.bootmode` 识别）；`OcRecoveryLib.py` 含 `beside Android` 分支。测试：75 Python tests OK（7 skipped）；host harness 正常与 `-DSM8750_USB_DIAG=1` 均 `all checks passed`（`logs/build_tests_rpmh.txt` + 本次运行）。

### 12.3 安装步骤（先诊断版，再正常版）

> ⚠️ 写入 **`boot_a`**（比 recovery 风险高）。套件自动把当前 `boot_a` 备份到 `/sdcard/Download/Darwin-backup/haotian-boot_a-<hash>.img` 并记录 `boot_a.json`，写后读回校验，不一致时自动回写。确保电量 >50%。

1. 手机目前可在 UEFI 或 Android；进入 fastboot：`adb reboot bootloader`（若在 UEFI，`adb -s UEFI000001 reboot` 回 Android 再 `adb reboot bootloader`）。
2. 手机 `recovery_a` 里仍是 TWRP：`fastboot boot TWRP-3.7.1-16-sm8750_thales-2026-08-11.img` 可能超 boot 缓冲（之前 `Bad Buffer Size`）；用 `fastboot reboot recovery` 从 TWRP 分区启动，或音量下+电源进 fastboot 后用 TWRP 的刷入方式。
3. 推送诊断套件并安装：
   ```bat
   adb push E:\uefi\build\Darwin-OpenCore-TWRP-sm8750-install-diag.zip /sdcard/
   ```
   TWRP → Install → 选 `Darwin-OpenCore-TWRP-sm8750-install-diag.zip` → 滑动确认。屏幕应出现：
   ```
   == 1. Reading the phone
   == 2. Building its EFI folder
   == 3. Making the UEFI (OpenDuet and the loader, no kernel)
   == 4. Putting it in boot beside Android
     haotian (Xiaomi 15 Pro), SM8750
     copying boot_a to /…/Darwin-backup/haotian-boot_a-<hash>.img
     boot_a: Android's kernel and RAM disk as they were, the UEFI beside them
     writing boot_a: 98304 KiB
     misc no longer asks for recovery: the next ordinary start is Android
   The UEFI is in boot beside Android. Android starts as before.
   The UEFI: the phone off, then volume up + power (or a restart to recovery).
   The phone restarts into the UEFI in 10 seconds.
   ```
4. 自动重启进入 UEFI（诊断版）后采集：
   ```bat
   adb devices -l
   adb -s UEFI000001 shell info
   adb -s UEFI000001 shell log > diag_uefi_log.txt
   findstr /C:"DIAG" /C:"GDSC" /C:"repeater" /C:"PHY, clocks" /C:"USB: on the bus" diag_uefi_log.txt
   ```

### 12.4 判据

| 检查点 | 判据 | 结论 |
| --- | --- | --- |
| D1 install 目标 | TWRP 输出 `== 4. Putting it in boot beside Android`、备份 `haotian-boot_a-*.img`、`writing boot_a`、读回通过 | ☐ 待测 |
| D2 重启路径 | 自动重启或关机后音量上+电源进入 UEFI；正常重启开机仍进 Android（`c6968f99`） | ☐ 待测 |
| D3 GDSC 强制分支 | 日志 `DIAG forcing USB30 primary GDSC off, CFG_GDSCR 0x04070000` → `DIAG USB30 primary GDSC forced off` → `USB30 primary GDSC on, CFG_GDSCR`（不再 `was already on`）→ PHY/枚举正常 | ☐ 待测 |
| D4 repeater 强制分支 | 日志 `DIAG forcing eUSB2 repeater off, EN_CTL1\|STATUS 0x8080` → `DIAG eUSB2 repeater forced off` → `eUSB2 repeater is not up, initializing it` → `eUSB2 repeater initialized and OK … 0x8080`（无 `did not report RPTR_OK`/`rolling back`） | ☐ 待测 |
| D5 端口与 ADB | `PHY, clocks and wrapper up`、`18d1:d001`、`adb shell info/log` 正常 | ☐ 待测 |
| D6 正常版恢复 | 安装 `install-boot.zip`（正常版）后重启/UEFI/Android 正常，日志不再有 DIAG 行（回到 `was already on` / `already enabled`） | ☐ 待测 |

**失败处理**：诊断版若在强制关闭后无法重新上电/初始化，屏幕会显示 `SM8750: the port was not started, error code …`，无 ADB；长按电源 10–15 秒重启 → 正常启动会走 OpenPick 回 Android（诊断版只在 recovery 启动时由 OpenPick 进入；普通启动仍进 Android）。如 boot_a 双启动镜像异常，进 fastboot 执行：

```bat
fastboot flash boot_a E:\uefi\logs\install_run\boot_a_twrp_backup.img
fastboot erase misc
```

（该文件是原 `boot_a` 备份，sha256 `4bb4fdaa…`；当前 `boot_a` 为已验证的 RPMh 双启动镜像 `e8ba3c30…`。）**安装后不建议再用 `-install` 写 `recovery_a`（已弃用）。**
