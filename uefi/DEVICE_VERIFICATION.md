# DEVICE_VERIFICATION — 真机验证报告（Xiaomi 15 Pro / SM8750 / USB + ADB）

> **当前状态：已在 Xiaomi 15 Pro 真机上验证通过（DEVICE_VERIFIED，2026-12-19，`fastboot boot` 临时启动路径，USB 2 Device Mode + ADB）。**
> 证据：本机直连设备 `UEFI000001`（`adb devices -l` → `device`；`adb get-state` → `device`），`adb shell info` 显示 OpenDuet、MIDR `0x514f0014`、屏幕 1440×3200；`adb shell log` 含完整的 SM8750 模块里程碑日志、`USB: a computer has chosen it, bytes a packet 0x200`、`adb: a computer, version 1000001`；Windows PnP 枚举为 `USB\VID_18D1&PID_D001\UEFI000001`（Status OK）。原始记录：`logs/device_uefi_log.txt`、`logs/device_adb_devices.txt`、`logs/device_info.txt`、`logs/device_windows_pnp.txt`。
>
> **第二版（2026-12-19 09:17 真机验证）**：`build/Darwin-OpenCore-TWRP-sm8750-spmi.zip`（sha256 `d9017f51…`，26,763,971 B）已刷入并在 `fastboot boot` 路径启动：真机日志出现 `SM8750 USB: eUSB2 repeater on SPMI is in the recipe…`、`SPMI repeater PPID, APID 0x000007fd0000028b`（PPID 0x7fd → APID 651）、`SPMI arbiter core VERSION, FEATURES 0x8006038070020000`（v7 / 896 APID）、`eUSB2 repeater already enabled and OK … EN_CTL1|STATUS 0x8080`（`EN_CTL1=0x80` 已使能、`STATUS=0x80` RPTR_OK；进入只读分支、**零写**），随后 `PHY, clocks and wrapper up`、`18d1:d001` 枚举与 ADB 正常（`logs/device_uefi_log_spmi_round2.txt`、`logs/device_info_round2.txt`、`logs/device_windows_pnp_round2.txt`；§10.6）。**SPMI 读通路与“已启用则零写”分支已 DEVICE_VERIFIED；repeater 未启用时的写/初始化分支仍未在真机触发（仅主机模拟/构建级）。** 第一版套件 `build/Darwin-OpenCore-TWRP-sm8750.zip`（sha256 `8ca9633f…`）保留作已验证对照。
>
> **第三阶段（2026-12-19 18:00–18:55 真机验证，recovery 启动路径）**：`-install` 写 `recovery_a` 因该机 GKI 分体布局失败（§11.5）后，改为 `boot_a` 双启动（OpenPick 识别 `bootmonitor.bootmode=normal|recovery`，Android kernel 逐字节保留）。首次 recovery 启动进入 OpenDuet 但 USB 无枚举，屏幕显示错误码 `0x15`（`SM8750_ERR_REPEATER`）——根因是冷/温 recovery 启动时 5 个 USB LDO 未由 RPMh 投票使能（`fastboot boot` 由 ABL 打开）。加入最小 RPMh LDO 上电（cmd-db → `drv@2` TCS：`ldob15` 1.8 V、`ldob5` 3.104 V、`ldod2` 0.88 V、`ldog3` 1.2 V、`ldof1` 0.88 V）后重建并刷入 `boot_a`：**正常开机仍进 Android；`adb reboot recovery`（温）与完全关机后音量上+电源（冷，用户 18:52 执行）都进入 UEFI 且枚举 `UEFI000001`、ADB 正常**（`logs/device_uefi_log_cold1.txt`、`logs/device_uefi_log_cold2.txt`、`logs/device_windows_pnp_cold2.txt`；§11.6）。注意：两次日志仍显示 `GDSC was already on` 与 `repeater already enabled and OK … 0x8080`，即 ABL 在 recovery 启动时（USB 线连接）仍初始化了 GDSC 与 repeater，**GDSC 从关到开和 repeater 写/初始化分支在真机仍未触发**（仅主机模拟覆盖）。**19:08 追加**：拔掉 USB 线关机冷启动、25 秒后再插线，仍成功枚举/ADB，但启动阶段日志仍为 `was already on` / `already enabled and OK`（§11.7）。
>
> **验证范围（未覆盖项保持未验证）**：已真机验证的是 `fastboot boot` 后的 USB 2 High-Speed ADB、SPMI repeater 状态读取与零写分支，以及 `boot_a` 双启动下 `recovery` 启动路径的 UEFI USB2 + ADB（含 RPMh USB LDO 投票执行）。仍未真机触发：GDSC 从关到开、repeater 未启用时的 SPMI 写/初始化分支、`sm8750_usb_shutdown`/失败回退/SMMU 改写；未实现/未验证：热插拔/Type-C 角色切换、USB3（QMP 未启动，也不应验收 USB3）、RPMh CX/互连投票、大流量与长时间稳定性。下文 §1.2 为第一版实测记录，§10.1–§10.6 为第二版 SPMI 步骤与实测，§11 为 recovery 启动路径全过程。

## 1. 已有真机证据（修改前基线，来自用户 `recovery.log`）

- v0.8.0 的 UEFI 已在 Xiaomi 15 Pro 上启动成功（`REPORT.md`：loader、framebuffer、GICv3、UEFI 均 ok）。
- USB：`USB: no driver: /soc/ssusb@a600000/dwc3@a600000: its USB 2 PHY is none known here (qcom,usb-m31-eusb2-phy, qcom,usb-ssphy-qmp-dp-combo). The UEFI starts, but does not answer adb`。
- 该基线只用于对照"修改前失败点"；新驱动通过后的真机证据见 §1.2。

### 1.2 2026-12-19 真机验证结果（实测，L1）

用户先提供 `adb devices` 截图（`UEFI000001  device`）；随后在本机（设备保持连接）直接采集：

| 检查 | 命令 / 来源 | 实测输出 | 结论 |
| --- | --- | --- | --- |
| ADB 设备 | `adb devices -l` | `UEFI000001 device product:UEFI model:UEFI device:UEFI transport_id:6` | 通过 |
| ADB 状态 | `adb -s UEFI000001 get-state` | `device` | 通过 |
| 设备信息 | `adb -s UEFI000001 shell info` | `OpenDuet (Darwin OpenCore), a UEFI with no kernel in its image`；`processor MIDR 514f0014, EL1`；`screen 1440 x 3200 at fc800000, 5760 bytes a line`；`log 2657 bytes of OpenDuet's, 265 of the loader's` | 通过（1440×3200 与 Xiaomi 15 Pro 一致） |
| 主机枚举 | Windows `Get-PnpDevice`（`InstanceId -match 'VID_18D1'`） | `FriendlyName: UEFI`；`InstanceId: USB\VID_18D1&PID_D001\UEFI000001`；`Status: OK`；`Class: USBDevice` | 通过（VID 0x18D1 / PID 0xD001） |
| UEFI 日志归档 | `adb -s UEFI000001 shell log` | 50 行，见 `logs/device_uefi_log.txt` | 通过 |

**`adb shell log` 关键行（原文节选，`logs/device_uefi_log.txt`）**：

```
OpenDuet: USB controller 0x000000000a600000
OpenDuet:   its id 0x0000000033313130
OpenDuet:   halted 0x0000000000000001
...
OpenDuet: USB: an SM8750 DWC3 controller at 0x000000000a600000
OpenDuet: USB: SM8750: the OpenDuet module brings up its clocks, reset and M31 eUSB2 PHY, blocks 0x0000000000000004
OpenDuet: SM8750 USB: GCC 0x0000000000100000
OpenDuet: SM8750 USB: TCSRCC 0x000000000f204008
OpenDuet: SM8750 USB: M31 eUSB2 PHY 0x00000000088e3000
OpenDuet: SM8750 USB: DWC3 0x000000000a600000
OpenDuet: SM8750 USB: eUSB2 repeater is in the phone's tree; SPMI is not driven here, it stays as the bootloader set it 0x0000000000000001
OpenDuet: SM8750 USB: TCSRCC USB2 reference clock gate on at 0x000000000f206008
OpenDuet: SM8750 USB: USB30 primary GDSC was already on, CFG_GDSCR 0x0000000004070000
OpenDuet: SM8750 USB: USB30 core reset asserted 200 us and released, GCC BCR 0x0000000000139000
OpenDuet: SM8750 USB: USB30 master clock source CFG (200 MHz) 0x0000000000000105
OpenDuet: SM8750 USB: mock UTMI clock source CFG (19.2 MHz) 0x0000000000000001
OpenDuet: SM8750 USB: clock gate on, gate 0x000000000013908c / 139090 / 139018 / 139028 / 13902c   (5 行)
OpenDuet: SM8750 USB: M31 eUSB2 PHY reset pulsed 5 us, GCC BCR 0x0000000000112000
OpenDuet: SM8750 USB: M31 eUSB2 PHY initialized, COMMON0 0x000000006b6b6b6b
OpenDuet: SM8750 USB: DWC3 wrapper on UTMI PIPE clock, session forced valid 0x000000000a6f8800
OpenDuet: SM8750 USB: PHY, clocks and wrapper up: device mode may start 0x00000000088e3000
OpenDuet: USB: the controller's id 0x0000000033313130
OpenDuet: USB: its stream passes the IOMMU, as it was left 0x0000000000000003
OpenDuet: USB: on the bus. DSTS 0x0000000000820001
usb: started
OpenDuet: USB: a computer has chosen it, bytes a packet 0x0000000000000200
...
adb: a computer, version 1000001
```

**判读要点**

- 修改前基线中的 `USB: no driver … its USB 2 PHY is none known here` 已消失；运行期正确选中 `SM8750` 模块，并打印 4 个块地址（与 haotian DTB 一致）。
- TCSRCC 门控读回、master RCG `0x105`（200 MHz）、UTMI RCG `0x001`（19.2 MHz）、5 路门控、M31 复位、QSCRATCH 全部成功，无 `failed`/`rolling back`/错误码日志。
- **`COMMON0 0x6b6b6b6b` 说明**：PHY 寄存器读回把字节复制到 32 位（`0x6b × 4`）；模块的终态校验为 `(back & 0x77) == 0x63`，`0x6b & 0x77 = 0x63` 通过。低字节 bit0=1、bit1=1、FSEL=6、bit2=0、bit4=0，bit3 为额外保留位。日志打印的是完整 32 位读回值，属正常现象而非错误。
- GDSC 本次为 `was already on, CFG_GDSCR 0x04070000`（bit16 POWER_UP=1，且带 bit17/18/26 状态位）；与 `fastboot boot` 刚跑过 ABL fastboot 的状态一致，所以本次**未实际执行**“GDSC 从关到开”的路径（该路径由 `gdsc_stuck` 之外的主机测试覆盖，真机上的 GDSC 上电路径仍未单独验证）。
- IOMMU：`its stream passes the IOMMU, as it was left 0x3`（S2CR 已是 bypass/通过状态）；本次未触发 SMMU 改写路径。
- DWC3 控制器 id `0x33313130`（kind `0x3331`，DWC3 新核）被现有 `dwc3_start()` 正确识别；`DSTS 0x820001`，随后 `on the bus`、主机选择配置（bulk 包 0x200=512 字节）、`usb: started`、`adb: a computer, version 1000001`。
- eUSB2 repeater：模块未写任何 SPMI 寄存器（日志明示），USB 已枚举成功 → **在本次 `fastboot boot` 路径下，ABL 留下的 repeater 状态足以使 eUSB2 链路工作**。这不等于冷启动/recovery 启动也能工作（R2 仍开放）。
- 同日志可见与本次无关的现象：`UFS: a command not done in 10 s, LUN 0`、`partitions 0x0000000000000000`；loader 日志中 `platform qemu-virt`、`display: unknown framebuffer; keeping the firmware mode`。这些不属于 USB 改动范围，未处理，仅如实记录（UFS 超时可能是 `fastboot boot` 时序/供电所致，需另行排查）。

## 2. 待验证产物

| 项 | 值 |
| --- | --- |
| TWRP 套件（无内核，UEFI alone；刷入不写分区） | `E:/uefi/build/Darwin-OpenCore-TWRP-sm8750.zip` |
| 大小 / SHA-256 | 26,753,473 B / `8ca9633f37d31fc430e4b1c83e5343e52ac4546175f604289fde93e8444cb3b0` |
| 内含 OpenDuet | SHA-256 `99f1d8f81421b4c618900c0330b16efddd78ecfdd2fa2c4b530301916128d30d`，`strings` 含 53 处 `SM8750 USB`（新模块已编入） |
| 内含 OpenCore 源码 | 含 `OcUsbLib.py`（SM8750 识别/配方）与 `Sm8750Usb.h`（已核对） |
| 已知构建 warning | `llvm-strip` 对套件内 Python 可执行文件报 "can't process non-object…"（套件 EXIT=0；未在手机上运行过套件 Python，若 TWRP 中套件脚本报 Python 错请反馈） |
| **第二版套件（已真机验证 2026-12-19 09:17，含 SPMI repeater）** | `E:/uefi/build/Darwin-OpenCore-TWRP-sm8750-spmi.zip`；26,763,971 B；SHA-256 `d9017f5104f90c689abf6076c55da77a85c1f1d993318f32c4adbabe2cc6dc73`；内含 `prebuilt/OpenDuet` SHA-256 `5a354f89454a34d638f9318d680cf36742e8aa8f425e525308598173652e4ede`（1,703,936 B，0 warnings 构建）；`strings` 含 `SPMI repeater PPID, APID` 等新模块字符串；真机运行证据见 §10.6 |

若需自行重建：见 `BUILD_RECORD.md` §5（需要 Linux/WSL、clang/lld/ld64.lld/zstd 与手机 Python 归档；注意仓库新文件须 `git add -N` 或 `git add` 后 `opencore-kit.py` 才会打包）。

## 3. 前提与安全须知

1. Bootloader 已解锁；已安装 TWRP（或可运行套件的 recovery）。
2. **只使用临时启动路径**：TWRP 套件只生成 `UEFI-mivendor.img`，不写任何分区；用 `fastboot boot` 从内存启动。**不要**在验证通过前使用 `-install` 套件或刷写 boot/recovery/任何分区。
3. 备份：确认已有原厂 `boot`/`recovery` 镜像备份；本流程本身不改分区。
4. 退出：UEFI 无操作约 15 秒后长按电源键即可回到 Android（REPORT/README 描述）。验证全程保持电脑 USB 直连（避免 Hub）。
5. 只验收 **USB 2（High/Full Speed）设备模式**；不要以 USB3/SuperSpeed 作为验收条件（QMP USB3 未启动）。

## 4. 步骤

### 步骤 1 — 在 TWRP 中生成镜像（手机端，约 1–2 分钟）

1. 将 `Darwin-OpenCore-TWRP-sm8750.zip` 拷到手机存储（如 `/sdcard/Download/`）。
2. TWRP → Install → 选择该 ZIP → 滑动确认。
3. 完成后查看 `/sdcard/Download/Darwin-OpenCore/mivendor/`：应有 `UEFI-mivendor.img`（约 96 MiB）与 `REPORT.md`；屏幕输出应不再出现旧版的 `USB: no driver: … qcom,usb-m31-eusb2-phy`，而应出现（或 `REPORT.md`/输出中）：
   ```
   USB: SM8750 at 0xa600000 (OpenDuet's SM8750 module)
     M31 eUSB2 PHY 0x88e3000, GCC 0x100000, TCSRCC 0xf204008: clocks, resets and PHY are brought up and read back by OpenDuet
     its eUSB2 repeater is in the phone's tree (SPMI): not driven by OpenDuet, left as the bootloader set it
   ```
   > 若仍报旧版 "its USB 2 PHY is none known here" 或 "M31 … only driven on SM8750" 等：说明套件不是新版或手机树与公开 haotian DTB 不同，记录屏幕/REPORT 并停止，见 §5 构建期错误。
4. 用 `adb pull /sdcard/Download/Darwin-OpenCore/mivendor/UEFI-mivendor.img` 或 MTP 拷到电脑。

### 步骤 2 — 临时启动

```sh
adb reboot bootloader            # 或按键进 fastboot
fastboot devices                 # 应列出一台设备
fastboot boot UEFI-mivendor.img
```

- 预期：屏幕亮起进入 OpenDuet/菜单（不写分区，约 15 s 无操作自动退出/长按电源退出）。
- 保持数据线连接电脑；不要拔线。

### 步骤 3 — 采集运行日志与模块读回结果

**3a. 屏幕/串口（ADB 尚未通时唯一通道）**：UEFI 画面底部会逐行显示 OpenDuet 日志。请拍照记录 `SM8750 USB:` 与 `USB:` 开头的所有行。成功的模块日志应**依次出现**（值为十六进制）：

```
SM8750 USB: GCC 0x100000
SM8750 USB: TCSRCC 0xf204008
SM8750 USB: M31 eUSB2 PHY 0x88e3000
SM8750 USB: DWC3 0xa600000
SM8750 USB: eUSB2 repeater is in the phone's tree; SPMI is not driven here, it stays as the bootloader set it
SM8750 USB: TCSRCC USB2 reference clock gate on at 0xf206008
SM8750 USB: USB30 primary GDSC ... (already on, CFG_GDSCR 0x10000… 或 on, CFG_GDSCR 0x10000)
SM8750 USB: USB30 core reset asserted 200 us and released, GCC BCR 0x139000
SM8750 USB: USB30 master clock source CFG (200 MHz) 0x105
SM8750 USB: mock UTMI clock source CFG (19.2 MHz) 0x1
SM8750 USB: clock gate on, gate 0x13908c / 0x139090 / 0x139018 / 0x139028 / 0x13902c   (5 行)
SM8750 USB: M31 eUSB2 PHY reset pulsed 5 us, GCC BCR 0x112000
SM8750 USB: M31 eUSB2 PHY initialized, COMMON0 0x63
SM8750 USB: DWC3 wrapper on UTMI PIPE clock, session forced valid 0xaf8800
SM8750 USB: PHY, clocks and wrapper up: device mode may start 0x88e3000
USB: on the bus. DSTS 0x…
USB: a computer has chosen it, bytes a packet 0x200
```

若出现 `SM8750 USB: bring-up failed, error code N` → 直接查 §5 错误码表；若出现 `rolling back` 行，记录其后所有行。

**3b. ADB 已通后取完整日志**：

```sh
adb devices
adb shell log > phone_uefi_log.txt          # OpenDuet 日志（含本模块日志）
adb shell log | grep "SM8750 USB"           # 只取模块行
```

把 `phone_uefi_log.txt` 与照片一同归档。

### 步骤 4 — 寄存器读回验证

模块对每次写入都做读回并在不匹配时报错，因此成功路径本身即读回通过。真机上额外核对（从日志/`adb shell log` 确认）：

| 寄存器（绝对地址） | 位/值 | 期望 | 对应日志 |
| --- | --- | --- | --- |
| TCSRCC+0x2000 = 0xf206008 | bit0 | 1（时钟门控开） | `TCSRCC USB2 reference clock gate on at 0xf206008` |
| GCC+0x39008 = 0x139008 | bit16 POWER_UP | 1（上电完成） | `GDSC … CFG_GDSCR` 值含 bit16 |
| GCC+0x39004 = 0x139004 | bit0 SW_COLLAPSE / bit11 RETAIN_FF | 0 / 1 | 无错误即通过 |
| GCC+0x39030+4 = 0x139034 | 掩码 0x10371f | `0x105` | `master clock source CFG (200 MHz) 0x105` |
| GCC+0x39048+4 = 0x13904c | 掩码 0x10371f | `0x001` | `mock UTMI clock source CFG (19.2 MHz) 0x1` |
| GCC 0x13908c/0x139090/0x139018/0x139028/0x13902c | bit0 / (bit31=0) | 1 / 0 | `clock gate on, gate 0x…` |
| GCC 0x112000 / 0x139000 | bit0 | 0（复位释放） | `M31 eUSB2 PHY reset pulsed…` / `USB30 core reset…` |
| PHY 0x88e3054 | 0x77 掩码 | `0x63`（PHY_EN | SIDDQ_SEL | FSEL=38.4 MHz） | `M31 eUSB2 PHY initialized, COMMON0 0x63` |
| PHY 0x88e3064 | bits[3:2] | `0x4`（SUSPEND_N 有效，SEL 释放） | 由逐写读回保证 |
| QSCRATCH 0xaf8808/0xaf8830/0xaf8810 | 见设计 §4.4 | 由逐写读回保证 | `DWC3 wrapper on UTMI PIPE clock, session forced valid 0xaf8800` |

> 注意：`0xaf8800` 是 DWC3 基址 0xa600000 + QSCRATCH 0xf8800；`0x139xxx` 是 GCC 0x100000 + 偏移。只按实际 dump 的设备树地址读取（若你的 dump 地址不同，以构建期输出为准）。

### 步骤 5 — USB 枚举验证

电脑端（保持线缆，Linux 推荐；Windows 看设备管理器）：

```sh
# Linux
lsusb | grep -i 18d1
dmesg | tail -20        # 期待 new high-speed USB device ... idVendor=18d1, idProduct=d001
# 通用
adb devices
```

判据（与 `arch/arm64/boot/src/usb.c` 描述符一致）：
- ADB 模式：VID `0x18d1`，PID `0xd001`，接口 class `0xff` / subclass `0x42` / protocol `0x01`，Bulk IN `0x81`、Bulk OUT `0x01`；`lsusb` 显示 `18d1:d001`。
- 若出现 `18d1:d00d`（fastboot 模式）或 `0x0f` 类接口，说明 loader 当前在 fastboot 协议；在 `fastboot` 下执行 `fastboot oem adb` 切回 ADB（README/TWRP.md 描述）。
- 只应以 High/Full Speed 枚举；不应出现 SuperSpeed（USB3 未启用）。

### 步骤 6 — ADB 连接与服务验证

```sh
adb devices                 # 期待：<serial>  device（不是 unauthorized/offline）
adb shell info              # 期待：处理器与屏幕信息（OpenDuet 的 adb shell 命令）
adb shell log | head -80    # 含 SM8750 USB: 里程碑行与 USB: on the bus
```

通过判据：`adb devices` 出现 `device` 且 `adb shell info` 有输出；`adb shell log` 中可见第 3 步的模块日志。此时可在 `PORT_STATUS.md` 将"真机验证"及相应 DWC3 Device Mode / Endpoint / Gadget / ADB 项改为 `DEVICE_VERIFIED`，并附日志/照片/`lsusb` 输出。

### 步骤 7 — 失败排查

**构建期（TWRP 套件输出 / REPORT.md）**

| 报错关键字 | 含义 | 处理 |
| --- | --- | --- |
| `USB: no driver: … its USB 2 PHY is none known here (qcom,usb-m31-eusb2-phy…)` | 仍是旧版套件 | 确认刷入的是 `Darwin-OpenCore-TWRP-sm8750.zip`（SHA-256 见 §2） |
| `only driven on SM8750` | 根 compatible/PHY compatible 不匹配 SM8750 判定 | 检查套件是否新版；把手机 dump 的 `dtb/android.dtb` 节点贴出 |
| `TCSR_USB2_CLKREF_EN` | PHY 的 clocks 未指向 TCSRCC 的 clock 2 | 记录 DTB 中 `hsphy@88e3000` 的 clocks，说明板级时钟不同 |
| `reset is not one of GCC` / `GCC of SM8750` / `TCSRCC of SM8750` | 缺 GCC/TCSRCC 节点或 PHY 复位不属于 GCC | 检查 dump DTB 节点名/compatible（可能被 DTBO overlay 改写） |
| `bytes in the tree; SM8750's … need` | 设备树 reg 大小不足（DTBO 截断？） | 把完整 `reg`、`reg-names` 贴出 |

**运行期（屏幕 / `adb shell log`）**

| 日志 / 错误码 | 含义 | 优先排查 |
| --- | --- | --- |
| 没有任何 `SM8750 USB:` 行，且屏幕仍显示旧 USB 行 | 配方未进入 payload / usb_find 未选中 | 确认镜像重新生成、payload 含 `usb-driver`；`opencore build` 输出 |
| `error code 1`（ERR_ARG） | 运行期参数/地址/大小校验失败 | 配方损坏或 DTB 地址超出 32 位 |
| `error code 3`（ERR_NO_ANSWER）+ `no answer from TCSRCC/GCC/M31 eUSB2 PHY/DWC3 wrapper at` | 该块首读总线异常 | 对应块无时钟/无供电或地址错；先看日志停在哪一块（若为 M31 PHY，重点怀疑 R3 供电/PMIC 0.88V/1.2V 未开） |
| `error code 4` | TCSR_USB2_CLKREF_EN 读回不是 1 | TCSRCC 基址/时钟门控被其它固件改写 |
| `error code 5` | USB30 GDSC 5 ms 内未上电 | CX/MMCX/RPMh 供电或 GDSC 配置（R3） |
| `error code 6/8/10/11/12/13` | 某寄存器读回不符（日志含地址/期望/读回值） | 记录具体日志行；可能是该块在 SM8750 上行为/复位状态与 Linux 期望不同，或硬件未上电 |
| `error code 7 / 9` | RCG UPDATE 或门控 halt 超时 | 时钟源未运行（GPLL0/BI_TCXO）或被其它子系统占用 |
| 模块全部里程碑成功，但 `lsusb` 无 `18d1` | DWC3/PHY 初始化完成但主机看不到设备 | ① eUSB2 repeater（R2，最可能；ABL 状态未保持或无 SPMI 初始化）；② QSCRATCH 位（R1）；③ VBUS/线缆/Type-C 角色（R4）；④ RPMh 互连/供电（R3）。日志应有 `DWC3 wrapper…`、`USB: on the bus. DSTS`；把 DSTS 值与 10 s 日志 `USB: 10 s and no computer. DSTS …` 贴出 |
| 枚举出 `18d1:d00d` 而不是 `d001` | 处于 fastboot 协议 | `fastboot oem adb` 或重启重试；确认 `adb` 模式由 loader 启动 |
| `adb devices` 出现但 unauthorized/offline | ADB 鉴权/状态问题（loader 的 adb 无授权弹窗；通常为描述符/协议） | 记录 `adb devices -l`、`dmesg`、`adb shell log` |
| 枚举为 SuperSpeed 但 ADB 不通 | 不应发生（未启动 QMP USB3） | 换 USB2 口/线；不要按 USB3 验收 |

### 步骤 8 — 故障恢复方案

| 场景 | 操作 |
| --- | --- |
| 手机停在 UEFI / 黑屏 / 无响应 | 长按电源键约 15 秒强制重启回 Android（TWRP 套件未写任何分区） |
| 想回到 fastboot | 重启进 bootloader；`fastboot devices`；`fastboot reboot` |
| 之前误用 `-install` 套件 | 用该套件保留的分区备份恢复 recovery（见 TWRP.md）；或 `fastboot flash recovery <备份镜像>` |
| 需要重新取基线 | 重新用官方 `Darwin-OpenCore-TWRP.zip`（v0.8.0）或本套件重新生成镜像；`fastboot boot` 均从内存启动，不持久化 |
| 电脑无法识别设备 | 换 USB 2 数据线/直连口；Linux `dmesg -w` 观察；Windows 设备管理器查看未知设备/驱动 |

### 步骤 9 — 验收记录（2026-12-19 已填写）

| 检查点 | 判据 | 实测 | 结论 |
| --- | --- | --- | --- |
| V1 构建期配方 | 套件输出含 `SM8750 at 0xa600000` 与 M31/TCSRCC/GCC 三行 | 本次构建 `logs/real_dtb_recipe.txt` 含三行；真机运行日志 `USB: an SM8750 DWC3 controller at 0x000000000a600000`，且 4 个块地址与配方一致 | ✅ 通过 |
| V2 模块上电日志 | 出现 `PHY, clocks and wrapper up` 且无 `failed`/`rolling back` | `logs/device_uefi_log.txt` 含 `PHY, clocks and wrapper up: device mode may start 0x…88e3000`；全篇无 `failed`/`rolling back`/错误码 | ✅ 通过 |
| V3 寄存器读回 | §4 表关键值（0x63、0x105、0x1、门控、GDSC、TCSRCC）匹配 | 日志：TCSRCC `0xf206008`；GDSC `CFG_GDSCR 0x04070000`（bit16=1）；master `0x105`；UTMI `0x001`；5 路门控 `0x13908c/139090/139018/139028/13902c`；M31 `(0x6b6b6b6b & 0x77)=0x63`；QSCRATCH `0x0a6f8800` | ✅ 通过（含 §1.2 的读回说明） |
| V4 USB 枚举 | 主机出现 `18d1:d001`（High/Full Speed） | Windows PnP：`USB\VID_18D1&PID_D001\UEFI000001`，Status OK；DWC3 日志 `DSTS 0x820001`、`bytes a packet 0x200`（512 B，High Speed） | ✅ 通过 |
| V5 ADB 连接 | `adb devices` 显示 `device` 且 `adb shell info` 有输出 | `adb devices -l` → `UEFI000001 device`；`adb get-state` → `device`；`adb shell info` 输出 OpenDuet/MIDR `514f0014`/1440×3200；`adb shell log` 可读 | ✅ 通过 |
| V6 日志归档 | 日志/证据文件已附 | `logs/device_uefi_log.txt`、`device_adb_devices.txt`、`device_info.txt`、`device_windows_pnp.txt`；用户截图（`UEFI000001 device`） | ✅ 通过 |

**归档信息**：Xiaomi 15 Pro（haotian，SM8750；`adb shell info` 1440×3200、MIDR `0x514f0014`）；日期 2026-12-19 08:50–08:53（GMT+8）；Android/TWRP 版本与镜像 SHA-256 未单独记录（套件 ZIP SHA-256 `8ca9633f37d31fc430e4b1c83e5343e52ac4546175f604289fde93e8444cb3b0`，实际刷入的 `UEFI-mivendor.img` 由手机侧套件生成）；测试人：用户（Vae）真机 + 本机自动采集。

**验证范围声明**：以上结论覆盖 `fastboot boot` 临时启动后的 USB 2 High-Speed Device Mode + ADB。以下仍未验证 / 未实现，`PORT_STATUS.md` 不得据此扩大结论：

- 冷启动（`recovery` 分区直接启动、ABL 未跑 USB）时的 eUSB2 repeater（PMIH010x SPMI）：第二版已实现 SPMI 读与按需初始化（见 §10、§10.6），但 `fastboot boot` 下 repeater 已由 ABL 使能（`already enabled and OK`，零写），**写/初始化分支与冷启动/recovery 路径均未真机触发**。
- 热插拔、Type-C 角色切换 / PD：`NOT_IMPLEMENTED`。
- USB3 / SuperSpeed（QMP PHY 未启动）：`NOT_IMPLEMENTED`，不得宣称可用。
- `sm8750_usb_shutdown`、GDSC 从关到上电路径、SMMU 改写路径：仅主机模拟 / 交叉编译验证（本次真机上 GDSC 已由 bootloader 打开、SMMU 流已是 pass、未触发回退/下电）。

## 10. 第二版套件（SPMI eUSB2 repeater）真机验证步骤与实测

> **实测结论（2026-12-19 09:17，§10.6）**：S1/S2/S3/S4 全部通过；SPMI 读通路已在真机执行，读到 repeater `already enabled and OK`（EN_CTL1 `0x80`、STATUS `0x80`）并按设计**零写**，枚举/ADB 与第一版相同。写/初始化分支（`is not up, initializing it`）本次未触发，保持 BUILD_VERIFIED + 主机模拟证据。

### 10.1 目的与判据

第二版唯一功能差异：配方增加 128 字节 SPMI 体（`Spmi`），OpenDuet 在 M31 PHY 之前读取 PMIH010x repeater 状态（`RPTR_STATUS 0x08` / `EN_CTL1 0x46`，经 SPMI arbiter v7、PPID `0x7fd`、APID 651/EE0）：
- 若 repeater 已使能且 OK（`fastboot boot` 预期如此）：只读、**不写任何 SPMI 寄存器**，USB 行为与第一版相同；
- 若未使能：写 `EN_CTL1=0x80`、按 DTB 写 12 组 device 调优参数、清 `0xE8/0xED`、轮询 `RPTR_OK`（≤10 ms）、读回；
- 若 SPMI 读失败：非致命，记录日志并保留 bootloader 状态继续上电（不破坏第一版已验证路径）。

**成功判据（S1–S4）**：
- S1：设备树构建输出含 `eUSB2 repeater on SPMI slave 7 at 0xfd00`（`logs/real_dtb_recipe.txt` 已显示）；
- S2：真机 `adb shell log` 出现 `SM8750 USB: SPMI repeater PPID, APID 0x000007fd0000028b`（PPID 0x7fd、APID 651）与 `SPMI arbiter core VERSION, FEATURES`（VERSION `0x70020000`、FEATURES `0x80060380`）；
- S3：随后出现以下二者之一：
  - `SM8750 USB: eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS 0x…80…`（`fastboot boot` 最可能；且不应有 `SPMI` 写导致的变化）；
  - 或 `eUSB2 repeater is not up, initializing it` → `eUSB2 repeater initialized and OK, EN_CTL1|STATUS …`；
  - 若出现 `could not be read (SPMI APID)` / `status could not be read over SPMI`：记录该行与后续 `SPMI ...` 错误行——说明 SPMI 访问未成功，但端口仍按原路径继续（检查 `PHY, clocks and wrapper up` 与 ADB 是否照常）；
- S4：`PHY, clocks and wrapper up`、`USB: on the bus`、主机 `18d1:d001`、`adb devices` → `device`、`adb shell info` 正常（与第一版一致）。

### 10.2 操作

1. 备份/退出当前 UEFI（长按电源约 15 秒回 Android，或在 UEFI 里 `adb reboot`/`adb shell poweroff`）；确认 `adb`/`fastboot` 可用。
   - 注意：UEFI 里执行 `adb reboot bootloader`（或 `recovery`/`edl`）只会**普通重启到 Android**，并打印 `a plain restart: the UEFI has no way to ask this phone's bootloader for bootloader`（`arch/arm64/boot/src/adb.c` 的 `adb_reset`）。loader 没有设置高通 boot mode 的通道，进 fastboot 需在 Android 下 `adb reboot bootloader`，或关机后按住音量下+电源。
2. TWRP 刷入 `Darwin-OpenCore-TWRP-sm8750-spmi.zip`（仍只生成 `UEFI-mivendor.img`，不写分区）；核对屏幕/REPORT 的 USB 行含 `eUSB2 repeater on SPMI slave 7 at 0xfd00`。
3. 取出新镜像，重启到 fastboot：`fastboot boot UEFI-mivendor.img`，保持线缆连接。
4. 电脑采集并回传：

```sh
adb devices -l
adb -s UEFI000001 shell info
adb -s UEFI000001 shell log > device_uefi_log_spmi.txt
grep -E "SM8750 USB: (SPMI|eUSB2|eUSB2 repeater|PHY, clocks)" device_uefi_log_spmi.txt
# Windows 枚举
Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match 'VID_18D1' }
```

5. 若成功走 `already enabled` 分支，再评估冷启动/recovery 路径测试（风险更高：需 `-install` 套件或换启动方式；在未确认 SPMI 初始化分支本身前，不建议直接改 recovery 分区；可先由第二版在 `fastboot boot` 下验证 SPMI 读通路，冷启动留待下一步）。

### 10.3 记录表（已填）

| 检查点 | 判据 | 实测 | 结论 |
| --- | --- | --- | --- |
| S1 配方 | 构建输出含 `eUSB2 repeater on SPMI slave 7 at 0xfd00` | 第二版构建输出与 `logs/real_dtb_recipe.txt` 含该行（232 字节 entry）；真机日志第 5 行 `eUSB2 repeater on SPMI is in the recipe; its status is read and it is enabled only if not already up 0x1` | ✅ 通过 |
| S2 SPMI 发现 | 日志含 `SPMI repeater PPID, APID`（PPID 7fd/APID 651）与 core VERSION/FEATURES | `SM8750 USB: SPMI repeater PPID, APID 0x000007fd0000028b`（APID `0x28b`=651）；`SPMI arbiter core VERSION, FEATURES 0x8006038070020000`（VERSION `0x70020000` v7、FEATURES `0x80060380`） | ✅ 通过 |
| S3 repeater 状态/初始化 | 出现 `already enabled and OK` 或 `initialized and OK`（或记录失败行） | `SM8750 USB: eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS 0x0000000000008080`（`EN_CTL1=0x80` RPTR_EN、`STATUS=0x80` RPTR_OK）；**只读分支、未写任何 SPMI 寄存器**；无 `is not up`/`could not be read`/`failed`/`rolling back` | ✅ 通过（仅读 + 零写分支） |
| S4 端口与 ADB | `PHY, clocks and wrapper up`、`18d1:d001`、`adb shell info` | `M31 eUSB2 PHY initialized, COMMON0 0x6b6b6b6b` → `DWC3 wrapper on UTMI PIPE clock, session forced valid 0xa6f8800` → `PHY, clocks and wrapper up`；`USB: on the bus. DSTS 0x820001`；`adb devices -l` → `UEFI000001 device`；Windows PnP `USB\VID_18D1&PID_D001\UEFI000001` OK；`adb shell info` → OpenDuet / MIDR `514f0014` / 1440×3200 | ✅ 通过 |

**归档**：`logs/device_uefi_log_spmi_round2.txt`（用户采集的 53 行真机日志）、`logs/device_info_round2.txt`、`logs/device_state_round2.txt`、`logs/device_windows_pnp_round2.txt`；证据条 `EVIDENCE_LEDGER.md` E-15/E-16。

> 注：Windows `cmd.exe` 没有 `grep`；在 cmd 下可用 `findstr /C:"SM8750 USB" device_uefi_log_spmi.txt`，或直接查看已归档日志。用户执行时 `adb devices -l` 返回 `UEFI000001 device`，日志文件 3,237 B / 53 行。

### 10.4 失败排查（第二版新增）

| 日志 / 错误码 | 含义 | 处理 |
| --- | --- | --- |
| `SPMI arbiter is not the v7 this module knows, core VERSION …` | 读到的 VERSION 非 v7 | 记录 VERSION；可能 SPMI core 地址/映射不同，保留日志 |
| `no SPMI APID of this EE holds the repeater PPID, EE\|PPID …` | APID map/owner 表未找到 EE0 拥有 PPID 0x7fd 的项 | 用 `adb shell peek 0xc402000 0x400`、`peek 0xc42d000` 复查 |
| `SPMI read did not finish` / `write did not finish` + STATUS 值 | 通道超时（STATUS 无 DONE） | 记录 STATUS；检查 `0xc400000`、通道地址（0xc445160 / 0xc78b000）是否可读 |
| `SPMI ... failed/denied/dropped`（STATUS 含 bit1/2/3） | 事务失败/被拒 | 记录 STATUS 与地址；EE 权限或 APID 选择问题 |
| `eUSB2 repeater readback failed, offset` | 写后读回不一致 | 记录 offset 与 写/读值 |
| `eUSB2 repeater did not report RPTR_OK, STATUS`（error code 21） | 初始化后 10 ms 内 RPTR_OK 未置位 | 记录 EN_CTL1/STATUS；可能需要 repeater 供电（vdd18/vdd3，RPMh/PMIC LDO 默认状态）或 SPMI 参数 |
| `eUSB2 repeater could not be read (SPMI APID)…` / `status could not be read over SPMI…` | SPMI 读阶段失败，模块按设计保留 bootloader 状态继续 | 端口应仍按第一版工作；把该日志与前置 `SPMI` 行回传 |

### 10.5 若第二版在 `fastboot boot` 下反而 ADB 不通

1. 长按电源 15 秒回 Android（未写分区）。
2. 用第一版套件（已验证）重新生成镜像并 `fastboot boot` 恢复验证；
3. 把第二版的 `adb shell log`（若 ADB 在但信息不同）或屏幕照片（若 ADB 不在）回传；优先怀疑 SPMI 初始化分支被误触发或写寄存器失败导致回退，检查日志中 `repeater` 与 `rolling back` 行。

### 10.6 第二版实测记录（2026-12-19 09:17，`fastboot boot` 路径）

**运行镜像**：第二版套件 `build/Darwin-OpenCore-TWRP-sm8750-spmi.zip`（sha256 `d9017f51…`）生成的 `UEFI-mivendor.img`，经 `fastboot boot` 临时启动；未写任何分区。用户命令输出：`adb devices -l` → `UEFI000001 device product:UEFI model:UEFI device:UEFI transport_id:12`；`adb -s UEFI000001 shell log > device_uefi_log_spmi.txt`（3,237 B，53 行）。

**关键日志（原文摘录，`logs/device_uefi_log_spmi_round2.txt`）**：

```
OpenDuet: USB: an SM8750 DWC3 controller at 0x000000000a600000
OpenDuet: SM8750 USB: GCC 0x0000000000100000
OpenDuet: SM8750 USB: TCSRCC 0x000000000f204008
OpenDuet: SM8750 USB: M31 eUSB2 PHY 0x00000000088e3000
OpenDuet: SM8750 USB: DWC3 0x000000000a600000
OpenDuet: SM8750 USB: eUSB2 repeater on SPMI is in the recipe; its status is read and it is enabled only if not already up 0x0000000000000001
OpenDuet: SM8750 USB: TCSRCC USB2 reference clock gate on at 0x000000000f206008
OpenDuet: SM8750 USB: USB30 primary GDSC was already on, CFG_GDSCR 0x0000000004070000
OpenDuet: SM8750 USB: USB30 core reset asserted 200 us and released, GCC BCR 0x0000000000139000
OpenDuet: SM8750 USB: USB30 master clock source CFG (200 MHz) 0x0000000000000105
OpenDuet: SM8750 USB: mock UTMI clock source CFG (19.2 MHz) 0x0000000000000001
OpenDuet: SM8750 USB: clock gate on, gate 0x000000000013908c (+ 139090 / 139018 / 139028 / 13902c)
OpenDuet: SM8750 USB: SPMI repeater PPID, APID 0x000007fd0000028b
OpenDuet:   SPMI arbiter core VERSION, FEATURES 0x8006038070020000
OpenDuet: SM8750 USB: eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS 0x0000000000008080
OpenDuet: SM8750 USB: M31 eUSB2 PHY reset pulsed 5 us, GCC BCR 0x0000000000112000
OpenDuet: SM8750 USB: M31 eUSB2 PHY initialized, COMMON0 0x000000006b6b6b6b
OpenDuet: SM8750 USB: DWC3 wrapper on UTMI PIPE clock, session forced valid 0x000000000a6f8800
OpenDuet: SM8750 USB: PHY, clocks and wrapper up: device mode may start 0x00000000088e3000
OpenDuet: USB: on the bus. DSTS 0x0000000000820001
usb: started
OpenDuet: USB: a computer has chosen it, bytes a packet 0x0000000000000200
adb: a computer, version 1000001
```

**解读**：
- **SPMI 读通路已在真机实际执行成功**：模块按 `core+0x0/0x4` 读出 v7、按 APID map + owner 表在 EE0 下选中 APID 651（`0x28b`），并通过 observer/RW 通道读出 repeater `STATUS=0x80`（RPTR_OK）与 `EN_CTL1=0x80`（RPTR_EN），进入 `already enabled and OK` 分支——**未执行任何 SPMI 写**（日志无 `is not up, initializing it`、无 `failed`/`rolling back`）。
- **与第一版对照**：后续所有上电/枚举/ADB 行与第一版一致（`COMMON0 0x6b6b6b6b`、`DSTS 0x820001`、`bytes a packet 0x200`、`adb: a computer, version 1000001`）；附加的 SPMI 只读探测未改变 bootloader 留下的状态，未破坏端口。
- `EN_CTL1|STATUS 0x8080` 编码为 `(EN_CTL1 << 8) | STATUS`：`EN_CTL1=0x80`（bit7 RPTR_EN）、`STATUS=0x80`（bit7 RPTR_OK）。
- 旁证：`adb shell info` → OpenDuet / MIDR `514f0014` / 1440×3200 / 5760 bytes a line；Windows PnP → `USB\VID_18D1&PID_D001\UEFI000001` OK / USBDevice；`adb get-state` → `device`。
- 本次日志仍含与本项目无关的 `UFS: a command not done in 10 s, LUN 0`、`partitions 0` 与 loader 的 `platform qemu-virt`（两版一致，未处理）。

**本次仍未验证**：
1. **repeater 未启用时的写/初始化分支**（写 `EN_CTL1=0x80`、12 组调优、清 `0xe8/0xed`、轮询 RPTR_OK、读回）在真机未触发——仍只有主机模拟/构建级证据（E-15）。
2. **冷启动 / `recovery` 分区启动**：ABL 未初始化 USB 时是否需 UEFI 自己初始化 repeater、以及 repeater/PHY 的 PMIC 供电（RPMh 未实现）是否就绪，未测试；下一步评估该路径前需明确恢复方案（长按电源回 Android；两版套件均不写分区）。→ 已另行准备 `--install` 套件与 §11 测试步骤（尚未执行）。→ **后续进展见 §11.5–§11.6**：`-install` 不适用于该机分体 recovery；改走 `boot_a` 双启动 + RPMh USB LDO 后温/冷 recovery 路径 UEFI USB2+ADB 已 DEVICE_VERIFIED。
3. RPMh、Type-C/热插拔、USB3、真机失败回退/`sm8750_usb_shutdown`/GDSC 从关到开/SMMU 改写、大流量与长时间稳定性。

## 11. recovery 分区 / 冷启动路径验证（待执行，风险较高）

### 11.1 目的与已确认条件

目的：测试 **ABL 未运行 fastboot USB 初始化** 时，UEFI 从 `recovery` 分区启动能否自行完成 GDSC 从关到开、repeater 未启用时的 SPMI 写/初始化、M31 PHY 上电并让主机枚举/ADB 工作。这是 §10.6 未触发的分支（`is not up, initializing it`）以及冷启动场景的首次真机验证。

2026-12-19 09:29 `fastboot getvar` 实测条件（设备当时在 fastboot）：
- `product: haotian`、`current-slot: a`、`unlocked: yes`、`critical unlocked: yes`
- `partition-size:recovery_a = 0x6400000`（100 MiB）、`recovery_b = 0x6400000`、`boot_a/boot_b = 0x6000000`
- PC 上已有有效备份：`D:\platform-tools\haotian_backup_20261022_210848\partitions\recovery_a.img`（100 MiB，`ANDROID!` 头，2026-10-22）、`TWRP-3.7.1-16-sm8750_thales-2026-08-11.img`（100 MiB，`ANDROID!` 头）；`recovery_b.img` 全 0（未用槽）。
- 手机架构为独立 recovery 分区（非 boot 内 ramdisk），`-install` 套件会写 **`recovery_a`**，**不碰 `boot`/Android**。

**用于本次测试的套件**（已构建，未运行）：
- `E:/uefi/build/Darwin-OpenCore-TWRP-sm8750-spmi-install.zip`，**26,764,566 B**，SHA-256 `d9d74cd6bbc22d9d0f0ae54e9bf3e70556549dcb3a1f00317411728fcf777c58`
- 内含 `prebuilt/OpenDuet` SHA-256 `5a354f89454a34d638f9318d680cf36742e8aa8f425e525308598173652e4ede`（与第二版一致）、`reboot-recovery`、`update-binary` 中 `install="--install"`；构建日志 `logs/kit_build_spmi_install.txt`。
- 套件逻辑（`OcRecoveryLib.place_of` / `take_place`）：识别 `recovery_a` 有 `ANDROID!` 头 → 先把当前 `recovery_a` 备份到 `/sdcard/Download/Darwin-backup/haotian-recovery_a-<sha12>.img` 并校验 → 把 UEFI 镜像写入 `recovery_a` → 读回校验（不符自动把备份写回）→ 清除 `misc` 的 `boot-recovery` 记录 → 提示并在 10 秒后重启进 recovery（即 UEFI）。如任一步检查不过会停止且不写分区。

### 11.2 风险与回退（务必先读）

- **只写 `recovery_a`，不写 `boot`**：普通开机仍进 Android；`Vol Up + Power` 才进入 recovery→UEFI。
- 安装前的自动备份在手机 `/sdcard/Download/Darwin-backup/`；另有 PC 上 `recovery_a.img` 与 TWRP 镜像。**测试前先把 `/sdcard/Download/Darwin-backup/` 里的备份拷到电脑**（TWRP 装完自动重启前可 `adb pull`，或重启回 Android 后再拉）。
- 若 UEFI 冷启动失败（无 ADB、屏幕停在错误日志）：**长按电源 10–15 秒**强制重启，普通启动应回 Android；若仍异常，进 fastboot：
  ```bat
  fastboot getvar current-slot
  fastboot flash recovery_a recovery_a.img          :: 或 TWRP-3.7.1-16-sm8750_thales-2026-08-11.img
  fastboot erase misc
  ```
- **不要**在 Android 里选“重启到 recovery”、恢复出厂或 OTA：会留下 `misc` 的 recovery 指令，使每次普通开机都进 UEFI；退出方法是从 fastboot `fastboot erase misc` 或恢复 recovery。
- 部分厂商 Android 首次启动会写回自带 recovery（TWRP.md 提示）；如发生，UEFI 消失，重新刷入套件即可。
- 冷启动时若 PMIH010x 供电/PMIC LDO 未由 ABL 保持，repeater 可能 10 ms 内不置 `RPTR_OK`（模块返回错误码 21 并回退）；若 SPMI 读失败则按设计非致命、保留状态继续但端口可能不枚举。这些都会在屏幕日志中显示，需拍照回传。

### 11.3 操作步骤（Windows cmd）

```bat
cd /d D:\platform-tools\haotian_backup_20261022_210848\partitions

:: 0. 当前应已在 fastboot（fastboot devices 可见）；若在 Android 先 adb reboot bootloader
fastboot devices

:: 1. 临时启动 TWRP（不刷入）
fastboot boot TWRP-3.7.1-16-sm8750_thales-2026-08-11.img

:: 2. 等 TWRP 起来后，把 install 套件推到手机
adb devices
adb push E:\uefi\build\Darwin-OpenCore-TWRP-sm8750-spmi-install.zip /sdcard/

:: 3. 在 TWRP 界面：Install → 选择该 zip → Swipe to confirm flash
::    屏幕应出现：
::    "The UEFI is in the recovery's place. Android starts as before."
::    "What was in recovery_a: /sdcard/Download/Darwin-backup/haotian-recovery_a-<hash>.img"
::    "The phone restarts into the UEFI in 10 seconds."
```

> 该次自动重启紧接 TWRP 之后，可能仍残留 TWRP/ABL 的 USB/供电状态，**不算真正冷启动**；先按下面 A 验证 recovery 启动通路，再做 B 的真正冷启动。

**A. 安装后的 recovery→UEFI 启动验证（温启动）**

```bat
adb devices -l
adb -s UEFI000001 shell log > recovery_warm_log.txt
findstr /C:"SM8750 USB" /C:"SPMI" /C:"USB:" recovery_warm_log.txt
```

**B. 真正冷启动（断电后再进 recovery）**

```bat
:: 1. 从 UEFI 重启回 Android（普通重启）
adb -s UEFI000001 reboot

:: 2. 等 Android 起来后确认（序列号应为 c6968f99，而不是 UEFI000001）
adb devices -l
adb -s c6968f99 shell getprop ro.boot.slot_suffix

:: 3. 关机：长按电源选关机，或执行（需 root）adb -s c6968f99 reboot -p；等 5~10 秒
:: 4. 按住 音量上 + 电源 开机，进入 recovery（即 UEFI）
:: 5. 电脑采集
adb devices -l
adb -s UEFI000001 shell log > device_uefi_log_cold.txt
findstr /C:"SM8750 USB" /C:"SPMI" /C:"USB:" device_uefi_log_cold.txt
```

**C. 退出与恢复**

```bat
:: UEFI 内退出：普通重启回 Android
adb -s UEFI000001 reboot

:: 需要恢复 recovery（任选其一）：
::   手机备份：adb pull /sdcard/Download/Darwin-backup/haotian-recovery_a-*.img .
::   fastboot flash recovery_a haotian-recovery_a-<hash>.img
:: 或 PC 原备份 / TWRP：
fastboot flash recovery_a recovery_a.img
fastboot flash recovery_a TWRP-3.7.1-16-sm8750_thales-2026-08-11.img
fastboot erase misc
```

### 11.4 判据（待填）

| 检查点 | 判据 | 实测 | 结论 |
| --- | --- | --- | --- |
| C1 安装 | TWRP 输出 `The UEFI is in the recovery's place` 且列出 `haotian-recovery_a-*.img` 备份 | 安装/备份/写入本身成功，但重启落 fastboot（GKI 分体布局，§11.5）；改走 `boot_a` 双启动 | ❌ 通过恢复分区（不可用）→ 已改用 `boot_a` |
| C2 温 recovery 启动 | `adb devices -l` 出现 `UEFI000001 device`；日志有 `SM8750 USB` 全套里程碑 | 首次（无 RPMh）：进 UEFI 但 USB 未起、屏幕 `error code 0x15`；加 RPMh LDO 后：`UEFI000001 device`，61 行日志齐全（§11.6） | ✅ 通过（加 RPMh 后） |
| C3 冷启动 GDSC | 日志中出现 GDSC 从未开→开：`USB30 primary GDSC on, CFG_GDSCR`（若仍为 `was already on`，说明不是彻底断电，需确认关机方式） | 关机 + 音量上+电源冷启动日志仍为 `USB30 primary GDSC was already on, CFG_GDSCR 0x04070000`（ABL/电源域保持） | ☐ 未触发（仍 was already on；仅主机模拟） |
| C4 repeater 写/初始化分支 | 日志出现 `eUSB2 repeater is not up, initializing it; EN_CTL1\|STATUS 0x…` → `eUSB2 repeater initialized and OK, EN_CTL1\|STATUS 0x8080`（无 `did not report RPTR_OK`/`failed`/`rolling back`） | 冷启动日志仍为 `already enabled and OK … 0x8080`（ABL 已使能） | ☐ 未触发（仅主机模拟） |
| C5 冷启动枚举/ADB | 冷启动后 `PHY, clocks and wrapper up`、`18d1:d001`、`adb shell info` 正常 | 2026-12-19 18:52 关机后音量上+电源：`UEFI000001 device transport_id:14`，`adb shell info` 正常，Windows PnP `USB\VID_18D1&PID_D001\UEFI000001` OK | ✅ 通过 |
| C6 Android 未受影响 | 普通开机回 Android（`c6968f99`），boot/数据正常 | 刷 `boot_a` 双启动后在 `normal` 标记下正常启动 Android（`c6968f99`） | ✅ 通过 |

**失败诊断**：若 C4 停在 `did not report RPTR_OK, STATUS`（错误 21）或 `GDSC did not power up`（超时），说明冷启动缺少 RPMh/PMIC 供电或 GDSC 上电条件，屏幕会显示具体行与错误码——**拍照回传**，不要反复热插拔；此时按 §11.2 恢复。若 C2/C5 无 `UEFI000001`，先拍下 UEFI 屏幕当前行。

### 11.5 第一次尝试结果（2026-12-19 17:45）：失败；根因与修正方案

**结果**：TWRP 刷入 `Darwin-OpenCore-TWRP-sm8750-spmi-install.zip` 的日志显示第 4 步成功——先备份当前 `recovery_a` 到 `/data/media/0/Download/Darwin-backup/haotian-recovery_a-457af179cdd0.img`（104,857,600 B），再 `writing recovery_a: 102400 KiB`；`recovery_a.json` 记录 original `457af179cdd0…`、written `c2a32dc6…`。但手机随后重启进入 **fastboot**，没有进入 UEFI。

**已取回的产物**（`E:/uefi/logs/install_run/`）：安装日志 `recovery.log`、TWRP 备份 `haotian-recovery_a-457af179cdd0.img`、本轮生成的 fastboot 镜像 `UEFI-install.img`、`EFI/`、`dump/`。因未进 UEFI，没有这次运行的 OpenDuet/loader 日志。

**根因（由镜像头部与 AOSP GKI 规范确认）**：
- 本机是高通 GKI 分体布局：`boot_a`（96 MiB）为 header v4、`kernel_size=36,866,560`、`ramdisk_size=0`；`recovery_a`（100 MiB）为 header v4、**`kernel_size=0`**、`ramdisk_size` 为 recovery ramdisk（TWRP 58,026,999 B；原厂 30,178,398 B）。AOSP 规定 Android 12+ 带 A/B 专用 recovery 分区的设备使用 `BOARD_EXCLUDE_KERNEL_FROM_RECOVERY_IMAGE=true`：recovery 镜像不含 kernel，由 bootloader 把 **boot 的 kernel 与 recovery 的 ramdisk** 组合启动。
- 套件 `OcDuetLib.in_place_of` 对 `kernel_size=0` 的 recovery 用 boot kernel 的打包方式把 OpenDuet 写进 recovery 的 **kernel 段**，并把 ramdisk 换成 5 字节 `dummy`。重建出的镜像（`tools/repro_install_image.py` → `logs/install_run/recovery_repro.img`）头部为：header v4、`kernel_size=1,964,944`、`ramdisk_size=5`，与安装写入大小 102,400 KiB 一致。
- ABL 启动 recovery 时取 `boot_a` 的 Android kernel，搭配被换成 `dummy` 的 recovery ramdisk，启动失败而退回 fastboot。**不是 SM8750 USB/ADB 代码问题，也不是镜像没写进去或校验失败。**

**已恢复的状态**（2026-12-19 17:50–17:58）：
- `recovery_a` 已刷回备份的 TWRP：`fastboot flash recovery_a haotian-recovery_a-457af179cdd0.img`；TWRP 与 Android 均正常。
- 从 TWRP 只读备份当前 `boot_a`：`logs/install_run/boot_a_twrp_backup.img`（100,663,296 B，sha256 `4bb4fdaa38badca51004693e50e434e595a4aa76e200fc4667d53f861b38b8ad`；与 10 月 22 日 `boot_a.img` 不同，以此份为准）。`boot_a` 未被修改。

**修正方案（当时候选已构建、未刷入；后续已按此方案刷入并验证，见 §11.6）**：
- recovery 启动用 `boot_a` 的 kernel，故不能在 recovery 分区单独放 OpenDuet；需把 **OpenPick + Android kernel + OpenDuet** 组合进 `boot_a`（`OcDualLib.compose`）：正常开机走 Android，**音量上 + 电源**（recovery 启动）走 UEFI。
- 该机两种启动在 DTB `/chosen/bootargs` 中有可靠标记（真机 Android 与 TWRP 的 `/proc/device-tree/chosen/bootargs` 实测）：
  - 正常启动：`bootmonitor.bootmode=normal`（`/proc/bootconfig` 有大量 `androidboot.*`，**没有** `androidboot.force_normal_boot=1`，现有 OpenPick 会误判，故必须加此判断）；
  - recovery 启动：`bootmonitor.bootmode=recovery`。
- 已在 `Platform/OpenPick/OpenPick.S` 增加 `bootmonitor.bootmode=normal|recovery` 识别（`normal` → Android；`recovery` → 置已见 `androidboot` 标志 → Darwin），重建 OpenPick（2,235 B）。
- 候选镜像：`E:/uefi/build/Darwin-OpenPick-haotian-boot-test.img`，100,663,296 B，sha256 `fa645ed8f5e5a60ade9185afdd7f292ceb3aab5b79e195e4249b40b7063cfa4b`；header v4、`kernel_size=41,810,832`、`ramdisk_size=0`、`signature_size=0`、AVB footer 96 MiB；内嵌 Android kernel（36,866,560 B）与当前 `boot_a` **逐字节一致**；`android_at=0x200000`、`darwin_at=0x2600000`（`ARMd`/`ODCF` 均校验）。构建脚本 `tools/build_dual_boot.py`。**尚未刷入真机。**

**下一步（需用户确认后执行）**：
1. 在 fastboot 下把候选刷入 `boot_a`：`fastboot flash boot_a E:\uefi\build\Darwin-OpenPick-haotian-boot-test.img`（先确认 `logs/install_run/boot_a_twrp_backup.img` 在手）。
2. 正常开机应进 Android（OpenPick 识别 `bootmonitor.bootmode=normal` → Android kernel）；`adb devices` 应为 `c6968f99`，确认 kernel/系统正常。
3. 关机后按 **音量上 + 电源**（recovery 启动）：OpenPick 识别 `bootmonitor.bootmode=recovery` → OpenDuet → **冷启动 UEFI**。采集 `adb -s UEFI000001 shell log > device_uefi_log_cold1.txt`，重点看 GDSC 从关到开与 `eUSB2 repeater is not up, initializing it` → `initialized and OK`。
4. 任何异常：进 fastboot 后 `fastboot flash boot_a E:\uefi\logs\install_run\boot_a_twrp_backup.img` 恢复；必要时 `fastboot erase misc`。

> **后续（2026-12-19 18:00–18:55）**：本方案已实际执行，见 §11.6（首次 recovery 启动因缺 RPMh 供电报 `error code 0x15`，加入 RPMh USB LDO 后温/冷 recovery 均成功）。

### 11.6 第二次/第三次尝试（2026-12-19 18:00–18:55）：`boot_a` 双启动 + RPMh LDO → recovery 启动路径成功

**1) 刷入第一批 `boot_a` 双启动候选（sha256 `fa645ed8…`）**
- `fastboot flash boot_a E:\uefi\build\Darwin-OpenPick-haotian-boot-test.img` 后普通重启：Android 正常（`adb devices` → `c6968f99 device`），OpenPick 把 `bootmonitor.bootmode=normal` 正确路由到原 Android kernel。
- `adb -s c6968f99 reboot recovery`：OpenDuet/HackiOS UEFI 界面出现（OpenPick 的 `recovery` 路由成功），但主机无 USB 枚举、无 ADB；屏幕底部显示 **`SM8750: the port was not started, error code 0x15`**（0x15 = 21 = `SM8750_ERR_REPEATER`，已把该错误码加到屏幕可见行：`USB: SM8750: the port was not started, error code …`）。

**2) 根因确认：5 个 USB LDO 未由 RPMh 开启**
- 0x15 意味着 SPMI 读写 repeater 寄存器都成功，但模块检测到 repeater 未使能，写入 `EN_CTL1=0x80`、12 组调优、清 `e8/ed` 后 10 ms 内 `STATUS.RPTR_OK` 仍不置位 → 回退。
- 查 haotian DTB：repeater `vdd18`/`vdd3` 与 M31 PHY `vdd`/`vdda12`/`refgen` 全是 RPMh 管理的 PMIC LDO（`/soc/rsc@16500000/drv@2` 下的 `rpmh-regulator-*`）：`ldob15` 1.8 V、`ldob5` 3.104 V、`ldod2` 0.88 V、`ldog3` 1.2 V、`ldof1` 0.88 V。`fastboot boot` 时由 ABL 打开；`boot_a` recovery 启动时 ABL 未开这些 LDO，repeater 数字寄存器可读写但模拟部分无电。
- 只读 `peek`（`fastboot boot` 已知可用镜像）确认：cmd-db 在 `0x81c60000`（version 1、magic `0x0c0330db`），5 个资源地址 `0x40c00`（ldob15）、`0x41300`（ldob5）、`0x43000`（ldod2）、`0x44000`（ldog3）、`0x43200`（ldof1）（`logs/cmddb_peek.bin`）；RSC `drv@2` 基址 `0x16520000`，TCS 偏移 `0xd00`，version major 3，TCS0 初始空。

**3) 实现最小 RPMh USB LDO 上电（`Sm8750Usb.h`，在 M31 PHY 和 SPMI repeater 之前）**
- 从 cmd-db 查 5 个资源地址；对每个 LDO 经 `drv@2` TCS0 发 3 条命令（`VOLTAGE`=mV、`MODE`=7 HPM、`ENABLE`=1），等待 IRQ_STATUS 完成位并清理 TCS；带 10 万 µs 超时与错误码 **22**（cmd-db 不可用/缺 LDO）、**23**（TCS 超时）、**24**（RSC 布局/寄存器错误）。
- 重建（18:47）：OpenDuet **1,708,032 B，0 warnings，sha256 `e034f7da19079c54bdbea2a6c5887e229cd00d1fa463268c8b03e6172ababbf2`**；双启动镜像 `build/Darwin-OpenPick-haotian-boot-test.img`（100,663,296 B，sha256 **`e8ba3c30fc2704b798b4889a0e05426b4ed42019e2d64e77fce25da911fe32bc`**，header v4、kernel_size 41,810,832、ramdisk_size 0、Android kernel 逐字节一致、OpenDuet 在 `darwin_at`）。
- 测试：75 Python tests OK（7 skipped）；C 主机模拟新增 cmd-db/RPMh TCS 模型与 5 个 LDO 投票断言、cmd-db magic 失败与 TCS 超时回退断言，`sm8750 host test: all checks passed`（`logs/build_tests_rpmh.txt`）。

**4) 刷入 RPMh 版候选后的真机结果**
- 正常开机：Android 正常（`c6968f99 device`）。
- **温 recovery 启动**（Android 内 `adb reboot recovery`）：进入 UEFI，`adb devices -l` → `UEFI000001 device`；日志 61 行（`logs/device_uefi_log_cold1.txt`）含：`SM8750 USB: powering the USB LDOs over RPMh, drv 0x0000000016520000`、5 条 `RPMh LDO on, resource address 0x0000000000040c00 / 0x41300 / 0x43000 / 0x44000 / 0x43200`，随后 SPMI、M31、QSCRATCH、`USB: on the bus. DSTS 0x820001`、`adb: a computer, version 1000001`；Windows PnP `USB\VID_18D1&PID_D001\UEFI000001` OK（`logs/device_windows_pnp_cold1.txt`）。
- **关机后音量上 + 电源冷启动**（用户 18:52 执行）：UEFI 枚举 `UEFI000001 device transport_id:14`，`adb shell info` 正常，Windows PnP OK；日志 61 行（`logs/device_uefi_log_cold2.txt`、`logs/device_adb_devices_cold2.txt`、`logs/device_info_cold2.txt`、`logs/device_windows_pnp_cold2.txt`），USB 相关行与 cold1 完全一致（diff 为空）。
- **仍然未触发的分支**：cold1/cold2 日志均为 `USB30 primary GDSC was already on, CFG_GDSCR 0x04070000` 与 `eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS 0x8080`。说明在当前操作条件下（USB 线插着，ABL 走 recovery 启动流程）ABL 仍打开了 GDSC 与 repeater；**GDSC 从关到开、repeater 未启用时的写/初始化分支在真机仍未触发**，继续只有主机模拟证据。RPMh 5 个 LDO 命令本身已执行并记录，但本次无法通过结果区分它们是“必要”还是“ABL 已经打开后的幂等写入”。

**5) 当前 `boot_a` 状态与恢复**
- 当前 `boot_a` = `build/Darwin-OpenPick-haotian-boot-test.img`（RPMh 版，sha256 `e8ba3c30…`）：正常开机走 Android，音量上+电源或 `adb reboot recovery` 走 UEFI。
- 恢复原 `boot_a`：`fastboot flash boot_a E:\uefi\logs\install_run\boot_a_twrp_backup.img`（sha256 `4bb4fdaa…`）；必要时 `fastboot erase misc`。`recovery_a` 已是原 TWRP（`haotian-recovery_a-457af179cdd0.img`），未变。
- 注意事项：不要用 `-install` 套件写 `recovery_a`（对分体 GKI 不适用，§11.5）；该机 `adb reboot bootloader` 在 UEFI 里只做普通重启。

### 11.7 无 USB 线冷启动再插线（2026-12-19 19:03–19:08）：仍成功，GDSC/repeater 仍为 bootloader 已初始化

**操作**（用户执行）：UEFI 中拔掉 USB 线 → 长按电源关机 → 不插线按 **音量上 + 电源** → 等约 25 秒进入 UEFI → 再插回 USB 线 → 10 秒后主机检查。

**结果**：
- 设备枚举正常：`adb devices -l` → `UEFI000001 device ... transport_id:16`；`adb shell info` 正常；Windows PnP → `USB\VID_18D1&PID_D001\UEFI000001` OK（`logs/device_adb_devices_cold3_nocable.txt`、`logs/device_info_cold3.txt`、`logs/device_windows_pnp_cold3.txt`）。
- 日志 `logs/device_uefi_log_cold3_nocable.txt`（64 行）**在启动阶段（未插线）**仍然记录：
  - `USB30 primary GDSC was already on, CFG_GDSCR 0x04070000`
  - `eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS 0x8080`
  - 5 条 `RPMh LDO on, resource address …`（`0x40c00/0x41300/0x43000/0x44000/0x43200`）
  - 完整 M31/QSCRATCH/`PHY, clocks and wrapper up`
- 前 52 行与 cold2 完全一致；差异只有冷启动时未插线导致 DWC3 等待主机出现的 3 行：
  - `USB: 10 s and no computer. DSTS 0x00000000008e0001`
  - `events 0x0000000000000000`、`IOMMU's faults 0x0000000000000000`
  插线后 `adb: a computer, version 1000001` 正常（UEFI 启动后主机侧热插入也能枚举，因 QSCRATCH 已强制 session/VBUS valid）。

**结论**：
1. **不插 USB 线的关机冷启动（recovery 路径）同样能进入 UEFI 并在之后插线枚举、ADB 正常**；UEFI 启动期间主机侧未连接只是 `10 s and no computer`，不影响其后接入。
2. 但即使未插线冷启动，ABL 仍把 GDSC 与 repeater 初始化好了（`was already on` / `already enabled and OK 0x8080`）——说明在该机 `boot_a` recovery 启动流程中，ABL 无论线缆是否连接都会打开这些电源/PHY 资源。**因此 GDSC 从关到开与 repeater 未启用时的写/初始化分支在该启动架构下无法用真机触发**，继续只保留主机模拟/构建级证据（`BUILD_VERIFIED`），不标 `DEVICE_VERIFIED`。
3. 该测试也说明当前实现下“UEFI 起来后再插线”的主机侧热插入可枚举（但 Type-C 角色切换/PD 仍未实现，仅限线缆预插或启动后接入的 device 模式）。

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

> **前置（重要）**：当前 `boot_a` 是已验证的 OpenPick 双启动镜像，此时任何“重启到 recovery”都会走 OpenPick → UEFI，而不会进 TWRP。要进 TWRP 安装套件，先恢复原厂 `boot_a`（`recovery_a` 里仍是 TWRP，原厂 kernel + TWRP ramdisk = TWRP 可启动）：
> ```bat
> adb -s UEFI000001 reboot
> :: 等回 Android 后
> adb reboot bootloader
> fastboot flash boot_a E:\uefi\logs\install_run\boot_a_twrp_backup.img
> fastboot reboot recovery
> ```
> （当前正常双启动镜像保存在 `E:\uefi\build\Darwin-OpenPick-haotian-boot-test.img`，随时可 `fastboot flash boot_a` 恢复。装套件时它会先把此时的原厂 `boot_a` 备份到 `/sdcard/Download/Darwin-backup`。）

1. 手机进入 fastboot（上面第 2 步）并启动 TWRP（`fastboot reboot recovery`；或关机后音量上+电源）。TWRP 起来后 `adb devices` 应显示 TWRP 的序列号（非 `UEFI000001`、非 `c6968f99`）。
2. 推送诊断套件并安装：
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
3. 自动重启进入 UEFI（诊断版）后采集：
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
