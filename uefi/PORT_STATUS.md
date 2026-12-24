# PORT_STATUS — Xiaomi 15 Pro (SM8750) USB

状态标签：`NOT_IMPLEMENTED` / `IMPLEMENTED` / `BUILD_VERIFIED` / `DEVICE_VERIFIED`。

**最新更新：2026-12-19 18:55（GMT+8）**
- **第一版套件（sha256 `8ca9633f…`）**：`fastboot boot` 路径 USB 2 High-Speed Device Mode + ADB **DEVICE_VERIFIED**（`UEFI000001 device`、`18d1:d001`、`adb shell info/log`；`DEVICE_VERIFICATION.md` §1.2）。
- **第二版套件（sha256 `d9017f51…`，含 SPMI repeater）**：`fastboot boot` 路径下 SPMI PMIC arbiter v7 发现与 repeater 状态读取 **DEVICE_VERIFIED**（`SPMI repeater PPID, APID 0x000007fd0000028b`、`already enabled and OK … 0x8080`，零写；§10.6）。
- **第三阶段（`boot_a` 双启动 + RPMh USB LDO）**：`-install` 写 `recovery_a` 因 GKI 分体布局失败（§11.5）；改为 `boot_a` 双启动（OpenPick 识别 `bootmonitor.bootmode=normal|recovery`）+ 最小 RPMh USB LDO 上电（cmd-db → `drv@2` TCS：`ldob15`/`ldob5`/`ldod2`/`ldog3`/`ldof1`）。修复了首次 recovery 启动的 `error code 0x15`；**`adb reboot recovery`（温）与关机后音量上+电源（冷）都能进入 UEFI 并枚举 `UEFI000001`、ADB 正常**（§11.6，`logs/device_uefi_log_cold1.txt`、`logs/device_uefi_log_cold2.txt`）。
- **无 USB 线冷启动 + 启动后插线（19:03–19:08，§11.7）**：拔线关机 → 音量上+电源 → 等 25 s → 插线，仍枚举 `UEFI000001`（`transport_id:16`）并 ADB 正常（`logs/device_uefi_log_cold3_nocable.txt`，64 行；启动阶段多出 `USB: 10 s and no computer. DSTS 0x8e0001`，插线后成功）。**但未插线冷启动时 ABL 仍已打开 GDSC 与 repeater**（日志仍为 `was already on` / `already enabled and OK 0x8080`），故 GDSC 从关到开、repeater 写/初始化分支在该 `boot_a` recovery 启动架构下无法真机触发（仅主机模拟）。
- **本仓整合侧（2026-12-20，H-157 / A-26）**：新增 `uefi/patches/0002-opendu-hand-ufs-to-the-os.patch`——`duet_main` 仅在 `payload == NULL` 时 `ufs_start()`，带载荷的 OpenDuet 不再初始化 UFS（保留 ABL 的 UFS-PowerDown 交接态，内核 `ufs_sm8750` 据此注册 `/dev/ufs_darwin*`）；CI `OpenDuet.fd` `a7066062…`（1,708,032 B）。详见仓根 `EVIDENCE_LEDGER.md` H-157。
- **TWRP install 适配 + 诊断套件（19:2x，BUILD_VERIFIED，待真机安装）**：`OcRecoveryLib.place_of` 识别分体 GKI recovery（`kernel_size=0`）后改为写 **`boot_a` 双启动**（备份 boot_a、读回校验、失败回写）；`Darwin-OpenCore-TWRP-sm8750-install-boot.zip`（正常版，sha256 `e26f61c7…`）与 `...-install-diag.zip`（诊断版，`SM8750_USB_DIAG=1`，强制 GDSC/repeater 先关闭再正常初始化，sha256 `358c782d…`）。75 tests OK、host harness 正常与 diag 模式均 all checks passed。**未在真机安装/启动**，步骤见 `DEVICE_VERIFICATION.md` §12。

| 功能 / 模块 | 状态 | 说明与证据 |
| --- | --- | --- |
| 代码审计 / 硬件证据整理 | 完成（文档） | `USB_DRIVER_AUDIT.md`、`HARDWARE_EVIDENCE.md`、`EVIDENCE_LEDGER.md` |
| M31 PHY 设备树识别 + SM8750 配方（GCC/TCSRCC/PHY/DWC3、IOMMU stream、repeater 标志） | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED**（`fastboot boot` 与 recovery 启动路径） | 真机日志：`USB: an SM8750 DWC3 controller at 0xa600000`，块地址与 DTB 一致；232 字节配方由真实 `haotian.dtb` 生成（`logs/real_dtb_recipe.txt`） |
| SM8750 配方 v3 + 可选 SPMI 体（128 字节：4 区域基址/大小、sid=7、ee=0、channel=0、reg_base=0xfd00、12 组调优参数） | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED** | 75 tests OK；真实 DTB 生成 232 字节；真机日志显示 SPMI 体被正确解析使用（`PPID, APID 0x000007fd0000028b`、arbiter `0x70020000`） |
| SM8750 GCC/TCSRCC 上电（TCSR 门控、USB30 GDSC、控制器复位、master 200 MHz、UTMI 19.2 MHz、5 路门控） | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED**（GDSC 当时已由 bootloader 打开） | 真机日志与 `peek`：GDSCR `0xfa22f800`、CFG_GDSCR `0x04070000`、master CFG `0x105`、TCSR 门控 1、5 路门控 on；**GDSC 从关到开路径真机仍未触发**（仅在主机模拟覆盖，`recovery`/冷启动日志也为 `was already on`） |
| M31 eUSB2 PHY 初始化（复位 5 µs、18 条寄存器、读回、终态 `&0x77=0x63`） | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED** | 真机日志 `COMMON0 0x6b6b6b6b`（字节复制读回，掩码通过）；真机 `peek` 确认 `0x54=0x6b6b6b6b`、`0x64=0x07070707` |
| QSCRATCH 包装器配置（UTMI 作 PIPE 时钟、强制 VBUS/session valid） | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED** | 真机 `peek`：`0xa6f8808=0x0000000d`、`0xa6f8830=0x01000000`、`0xa6f8810=0x10100000`；DWC3 `on the bus` |
| DWC3 集成 / Device Mode / Endpoint / Gadget / ADB 服务 | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED**（USB2 High-Speed，小流量命令；`fastboot boot` 与 recovery 启动两条路径） | `UEFI000001 device`、`18d1:d001`、`adb shell info/log`；`DSTS 0x820001`、包 512 B、`adb: a computer, version 1000001` |
| 错误码与模块日志 | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED**（错误 22–24 的真机失败路径未触发） | 真机日志完整里程碑无错误；错误 16–24 由主机模拟覆盖；真机曾出现 `error code 0x15`（21）并据此定位缺 RPMh 供电 |
| 失败安全回退、重复调用幂等、`sm8750_usb_shutdown` | **IMPLEMENTED / BUILD_VERIFIED** | 主机模拟覆盖（含 cmd-db 失败/TCS 超时回退）；**真机未触发失败回退、未调用 shutdown**，不标 DEVICE_VERIFIED |
| **TWRP `--install` 套件适配分体 GKI（写 `boot_a` 双启动而非 `recovery_a`）** | **IMPLEMENTED / BUILD_VERIFIED**（待真机 TWRP 安装） | `OcRecoveryLib.place_of`：recovery 存在但 `kernel_size=0` → `Place('boot', boot_a, …)`；OpenCore 走既有 `target='boot'` 路径（`stock_of` 备份 boot_a、`for_place` 用 `OcDualLib.compose(OpenPick, stock, OpenDuet)`、`take_place` 写后读回/失败回写/清 misc）。更新 `test_recovery.py`，75 tests OK；构建 `build/Darwin-OpenCore-TWRP-sm8750-install-boot.zip`（sha256 `e26f61c7…`）；`prebuilt/OpenDuet`=`e034f7da…`、`prebuilt/OpenPick` 含 `bootmonitor.bootmode` |
| **诊断模式（`SM8750_USB_DIAG=1`：强制 GDSC 关 / repeater 未使能）** | **IMPLEMENTED / BUILD_VERIFIED**（待真机诊断套件安装） | `Sm8750Usb.h` 编译期钩子：bringup 前 GDSC `SW_COLLAPSE=1`+清 `RETAIN_FF` 并等 `POWER_DOWN`；SPMI 写 `EN_CTL1=0` 并读回，再走正常初始化；主机 harness 以 `-DSM8750_USB_DIAG=1` 编译并带 Diag 断言（all checks passed）。诊断套件 `build/Darwin-OpenCore-TWRP-sm8750-install-diag.zip`（sha256 `358c782d…`，`prebuilt/OpenDuet` sha256 `5734db71…`，含 3 条 DIAG 字符串）；正常套件 `prebuilt/OpenDuet` 无 DIAG 字符串 |
| **SPMI PMIC arbiter v7 发现（VERSION/FEATURES/APID map/owner table）** | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED** | 真机日志：`SPMI repeater PPID, APID 0x000007fd0000028b`、`SPMI arbiter core VERSION, FEATURES 0x8006038070020000`（v7 / 896 APID）；只读 `peek` 证据 `logs/device_peek_spmi.txt` |
| **eUSB2 repeater（PMIH010x，PPID 0x7fd，窗口 0xfd00）状态读取与按需初始化** | 状态读取 + 已启用零写分支 **DEVICE_VERIFIED**；未启用时的写/初始化分支 **IMPLEMENTED / BUILD_VERIFIED**（仅主机模拟） | 代码：读 STATUS(0x08)/EN_CTL1(0x46)；已 OK 且已使能则**零写**；未启用则写 EN_CTL1=0x80、按 DTB 写 12 组调优、清 0xe8/0xed、轮询 RPTR_OK(≤10 ms)、读回；SPMI 读失败非致命；初始化失败回退。真机三条路径（`fastboot boot`、温 recovery、冷 recovery）均为 `already enabled and OK … 0x8080`，**初始化写分支真机仍未触发**（首次 recovery 无 RPMh 时曾走到写后 RPTR_OK 超时 → 0x15） |
| 冷启动 / `recovery` 启动路径 USB | **DEVICE_VERIFIED**（`boot_a` 双启动 + OpenPick；温 recovery、关机+音量上+电源冷启动、无 USB 线冷启动后插线均通过；含 RPMh USB LDO 上电） | 2026-12-19 18:49–19:08：`adb reboot recovery`、关机+音量上+电源、拔线关机+音量上+电源+启动 25 s 后插线三种方式都进入 UEFI，`UEFI000001 device`、`18d1:d001`、ADB/info 正常（`logs/device_uefi_log_cold1.txt`、`_cold2.txt`、`_cold3_nocable.txt`），正常开机仍进 Android（`c6968f99`）。**注意**：三种方式日志均为 `GDSC was already on` / `repeater already enabled and OK 0x8080`（ABL 在 recovery 启动时无论线缆与否都打开了它们），所以 GDSC 从关到开与 repeater 写初始化仍未真机触发；无 USB 线启动时日志多出 `USB: 10 s and no computer. DSTS 0x8e0001`，插线后枚举正常（主机侧接入） |
| **RPMh USB LDO 上电（`ldob15` 1.8 V、`ldob5` 3.104 V、`ldod2` 0.88 V、`ldog3` 1.2 V、`ldof1` 0.88 V）** | **IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED**（5 个 LDO 投票在真机 recovery 启动中执行并记日志） | `Sm8750Usb.h`：cmd-db（`0x81c60000`）查 5 个资源地址 → `drv@2`（`0x16520000`，TCS offset `0xd00`）TCS0 发 `VOLTAGE`/`MODE`(HPM 7)/`ENABLE` 三命令；超时与错误码 22/23/24；主机模拟覆盖 cmd-db 缺失、TCS 超时与回退。真机日志 5 条 `RPMh LDO on, resource address …`（cold1/cold2）；**局限**：本次 ABL 已打开电源，无法用结果证明这些投票是必要的；未实现 CX/MMCX/互连带宽投票 |
| **RPMh 其它电源域（CX/MMCX）与互连（usb-ddr / apps-usb）投票** | **NOT_IMPLEMENTED** | 未实现；仅 USB LDO 电压/模式/使能；高负载与深冷启动可能还需 |
| **USB Type-C 角色切换 / PD / CC 检测**（`wcd939x`、PMIC GLINK） | **NOT_IMPLEMENTED** | 未实现；仅在线缆已插、bootloader device 角色下验证；无 USB 线冷启动后插线可枚举（主机侧接入，§11.7），但 Type-C 角色反转/PD 未验证 |
| SMMU 改写路径（`dwc3_iommu_open` 绕过） | **IMPLEMENTED / BUILD_VERIFIED**（真机未触发） | 真机日志：stream 0x40 已是 pass（S2CR 值 `0x3`），未进入改写分支；改写逻辑沿用 `Dwc3.h`（红木已验证过） |
| QMP USB3/DP Combo PHY 与 USB3 SuperSpeed | **NOT_IMPLEMENTED**（明确不纳入） | 未写 QMP/GDSC USB3 PHY 任何寄存器；**严禁把 USB2 枚举报告为 USB3 可用** |
| EUD 寄存器 | **NOT_IMPLEMENTED** | 主线 M31 驱动不使用；仅记录 |
| 许可证审查 | 完成 | GPL-2.0-only 参考仅作事实核对，未复制代码；项目许可证未改（设计文档 §8） |
| README / PORT_STATUS / EVIDENCE_LEDGER 更新 | 完成 | 已含两版套件、双启动镜像、RPMh 与三阶段真机结果/未覆盖项 |

## 最终目标达成度

- **`fastboot boot` 路径 USB 2 Device Mode + ADB Shell**：**DEVICE_VERIFIED**（第一版套件，2026-12-19）；第二版附加 SPMI 只读探测后仍正常（§10.6）。
- **恢复启动路径（`boot_a` 双启动：正常开机 Android / 音量上+电源 UEFI）USB 2 + ADB Shell**：**DEVICE_VERIFIED**（2026-12-19 18:52 冷/温 recovery + 19:08 无 USB 线冷启动后插线，§11.6–§11.7），含 RPMh USB LDO 投票执行。
- **SPMI 读通路 + “repeater 已启用则零写”分支**：**DEVICE_VERIFIED**。
- **repeater 未启用时的写/初始化分支、GDSC 从关到开、SMMU 改写、失败回退、`sm8750_usb_shutdown`**：代码/主机模拟 **BUILD_VERIFIED**，真机未触发（repeater 写分支在无 RPMh 时曾走到 RPTR_OK 超时 0x15）。
- **未实现/未验证**：Type-C/热插拔、USB3、RPMh CX/互连投票、大流量与长时间稳定性。
- 真机日志中与本项目无关的现象：`UFS: a command not done in 10 s, LUN 0`、`partitions 0`、loader 打印 `platform qemu-virt`；未处理，需另行排查。
