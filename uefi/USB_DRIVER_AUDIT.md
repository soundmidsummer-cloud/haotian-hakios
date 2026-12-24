# USB_DRIVER_AUDIT — HackiOS UEFI v0.8.0  USB 代码审计（Xiaomi 15 Pro / SM8750）

审计对象：`https://github.com/oosexgang/xnu-uefi` 标签 `v0.8.0`，commit `34f62f9b00028eab92c50f7224890354f31160e0`（2026-12-18），克隆于 `E:/uefi/repo`。
审计日期：2026-12-19。行号均指修改前（标签 v0.8.0）的文件。

---

## 1. 审计范围与方法

- 读取全部 USB 相关源码与构建/配置代码：`OcUsbLib.py`、`OcProfileLib.py`、`OcConfigurationLib.py`、`OpenCoreBuild.py`、`OpenCoreBoot.py`、`OpenCore.py`、`Platform/OpenDuet/OpenDuet.c`、`Usb.h`、`Dwc3.h`、`Musb.h`、`arch/arm64/boot/src/usb.c` 及 `adb.c` 接口。
- 核对用户提供的 `recovery.log` / `REPORT.md` 基线。
- 对照 Linux 主线 SM8750 驱动、U-Boot SM8750 补丁、Xiaomi 15 Pro（haotian）原生 DTB 与 CLO DTS 确认 SoC/板级差异（证据见 `HARDWARE_EVIDENCE.md`）。
- 运行原有 67 项测试作为基线（修改前：`Ran 67 tests … OK (skipped=7)`；修改后 74 项，见 `BUILD_RECORD.md`）。

---

## 2. 启动链与 USB 数据流（入口定位）

```
[PC: TWRP zip / opencore 工具]
   │  读取手机 dump（dtb/android.dtb、props.json、usb.json[UDC 列表] …）
   ▼
OcProfileLib.profile()                      boot/opencore/Library/OcProfileLib.py:266
   │  p['usb'] = OcUsbLib.driver(root, regs, held)
   ▼
OcUsbLib.driver()                           Library/OcUsbLib.py:210
   │  held（/sys/class/udc 列表）优先；无则按设备树找 what_it_is() ∈ {MUSB, DWC3}
   ├─ MUSB  → musb()  → clock_steps + phy_steps（MediaTek，纯寄存器步骤）
   └─ DWC3  → dwc3()  → qcom_clock_steps/power_steps + snps/qusb phy steps + around_steps（QSCRATCH）
   ▼
OpenCoreBuild.make_config() → usb_of()      Platform/OpenCore/OpenCoreBuild.py:145,151
   │  config.plist  UEFI > Usb { Controller, Base, Steps, Iommu?, Stream? }
   ▼
OpenCoreBoot.uefi_alone()                   Platform/OpenCore/OpenCoreBoot.py:253
   │  driver = OcUsbLib.entry(config['UEFI']['Usb'])
   │  payload 条目 "usb-driver"（magic ODUS, version 2, kind 1|2, steps…）
   ▼
OpenDuet (UEFI)                             Platform/OpenDuet/OpenDuet.c
   ├─ 早期 usb_stop(usb_dwc3)               :2938  —— 先判断 usb_off_already()（:2818）避免读无时钟 DWC3
   ├─ usb_find(payload 的 usb-driver)       :3008 / Usb.h:455 —— 校验配方，选 usb_port（musb_port/dwc3_port）
   └─ loader 经 EFI_USB_DEVICE_PROTOCOL 调用 usb_start_ex()  Usb.h:418
         ├─ usb_steps_run() 执行最多 128 条 "write/change/until/wait" 步骤（:384）
         ├─ usb_port->start() → dwc3_start()（Dwc3.h:513）或 musb_start()
         └─ loader 轮询 handle_event → adb.c / fastboot 协议
```

关键结论：**所有 Qualcomm 机型的 USB 上电逻辑都走"构建期生成裸寄存器步骤（最多 128 条），运行期 `usb_steps_run` 顺序执行"这一条路径**；DWC3 仅要求找到三类 USB2 PHY 之一（`qcom,usb-hsphy-snps-femto`、`qcom,qusb2phy-v2`、`qcom,qusb2phy`）。

---

## 3. 现有 USB 能力矩阵（修改前）

| 层 | 现有能力 | 位置 | 缺口（相对 SM8750） |
| --- | --- | --- | --- |
| 控制器识别 | `what_it_is()` 识别 DWC3 / MTU3 / MUSB；`dwc3()` 要求外层节点兼容 `qcom,dwc-usb3*` 且有 reg | OcUsbLib.py:197-208, 252-258 | 不认 `qcom,sm8750-dwc3` 外层（主线命名）；对 haotian 的 `qcom,dwc-usb3-msm` 可识别 |
| USB2 PHY | SNRPS femto、QUSB2、QUSB2 v2（寄存器序列来自 DT 或固定表） | OcUsbLib.py:125-149 | **不认 M31 eUSB2（两种 compatible）** → 直接报 "its USB 2 PHY is none known here" |
| SM8750 时钟 | `QCOM_CLOCKS` 表含 kona/sm8250/lahaina/sm8350/sm8450/sm7325/… 无 sm8750 | OcUsbLib.py:48-68 | SM8750 的 GCC USB30 布局完全不同（0x390xx、共享 RCG、GDSC 0x39004） |
| GDSC 语义 | `power_steps()`：清 gdscr bit0，轮询 gdscr bit31 | OcUsbLib.py:113-114 | SM8750 GDSC 带 `POLL_CFG_GDSCR`：完成位在 **gdscr+4 的 bit16**，且需 RETAIN_FF(bit11) 与等待字段；旧步骤会误判超时 |
| 参考时钟 | TCSRCC 门控未处理（老 SoC 无此门控或由其它步骤覆盖） | — | SM8750 M31 需要 TCSRCC +0x2000 bit0（`TCSR_USB2_CLKREF_EN`） |
| PHY 复位 | 老 SoC 在 GCC 0x12000 统一脉冲（硬编码 `QCOM_NEW` 行第 6 项，实际 `qcom_clock_steps` 未使用 reset 列） | OcUsbLib.py:48,101-110 | SM8750 M31 需 GCC_QUSB2PHY_PRIM_BCR 先 assert 5 µs 再 deassert，且复位前后有顺序要求 |
| DWC3 包装器 | `around_steps()` 写 QSCRATCH +0xf8800 的 0x08/0x30/0x10 | OcUsbLib.py:152-157 | 直接沿用（依据 `dwc3-qcom.c` 对所有 `qcom,snps-dwc3` 一致映射）；SM8750 行为待真机确认（风险 R1） |
| 步骤执行器 | `usb_steps_run()`：`duet_probe` 防总线异常、`until` 20 ms 超时、失败即拒绝启动 | Usb.h:384-416 | **无逐写读回**、无分层错误码、无失败回退（已写寄存器不回滚）、无幂等/下电管理 |
| 设备模式驱动 | `Dwc3.h`：轮询式 DWC3，EP0 + EP1 IN/OUT，仅 USB2 High/Full Speed；DMA 只用自己的静态缓冲区，缓存维护，SMMU stream 直通/绕过 | Dwc3.h:1-584 | SM8750 控制器实例是否与其它 Qcom 一致未验证；SMMU 流号来自 DT（0x40） |
| SMMU | `dwc3_iommu_open()`：qsmmu-v500 流未配置则找空 context bank 设为 bypass；`dwc3_iommu_back()` 还原 | Dwc3.h:71-177 | 复用；haotian apps-smmu 0x15000000 与红木同为 qsmmu-v500 |
| 设备协议/Gadget | `usb_device_protocol`（与 U-Boot 相同）；loader `usb.c` 以 `start_ex()` 启动，ADB 描述符 VID `0x18d1` PID `0xd001`、接口 class 0xff/subclass 0x42/proto 0x01 | Usb.h:37-59, Dwc3.h:581-584；`arch/arm64/boot/src/usb.c:28,55-66` | 已存在；只需 OpenDuet 控制器路径通 |
| ADB 服务 | loader `adb.c` 实现 ADB 传输/命令（`adb shell`、`log`、`partitions` 等） | `arch/arm64/boot/src/adb.c` | 已存在；Xiaomi 15 Pro 未验证 |

---

## 4. 对照基线 `recovery.log` 的逐步定位

用户日志（2026-12，v0.8.0 TWRP 套件）：

```
USB: no driver: /soc/ssusb@a600000/dwc3@a600000: its USB 2 PHY is none known here
  (qcom,usb-m31-eusb2-phy, qcom,usb-ssphy-qmp-dp-combo).
The UEFI starts, but does not answer adb
```

对应代码路径：
1. `OcUsbLib.driver()` 从 `usb.json`/树中选中 `/soc/ssusb@a600000/dwc3@a600000`，`what_it_is()` 判为 `DWC3`。
2. `dwc3()` 向上找到外层 `/soc/ssusb@a600000`（`qcom,dwc-usb3-msm`）；读取 `usb-phy` 两个 phandle：hsphy（`qcom,usb-m31-eusb2-phy`）与 ssphy（`qcom,usb-ssphy-qmp-dp-combo`）。
3. PHY 选择循环只查 `(SNPS, QUSB_V2, QUSB)`，M31 不匹配 → `phy is None` → `UsbError("its USB 2 PHY is none known here (qcom,usb-m31-eusb2-phy, qcom,usb-ssphy-qmp-dp-combo)")`。
4. `usb_lines()` 将 `why` 渲染为上面两行；`make_config()` 不写 `UEFI > Usb`；payload 无 `usb-driver` 条目。
5. OpenDuet `usb_find(NULL, 0)` 打印 "USB: no driver for this phone in the image"；`usb_port == NULL`，`EFI_USB_DEVICE_PROTOCOL` 不安装；loader 只启动屏幕/菜单，ADB 不在线。

结论：基线失败点**唯一且明确在构建期的 PHY 识别**；但仅补 PHY 识别还不够——SM8750 的时钟/GDSC/TCSRCC/复位与旧 Qcom 行不同，必须在运行期有可信的初始化与读回。

---

## 5. SM8750 相关缺口逐项确认

1. **M31 eUSB2 PHY**：`qcom,usb-m31-eusb2-phy`（haotian/下游）与 `qcom,sm8750-m31-eusb2-phy`（主线）均未识别。PHY 寄存器 0x3c…0x17c，需 38.4 MHz FSEL、复位序列；Linux/U-Boot 驱动均为 GPL-2.0-only。
2. **SM8750 GCC**：`gcc-sm8750.c` 中 USB30：GDSC 0x39004（`POLL_CFG_GDSCR | RETAIN_FF_ENABLE`）、BCR 0x39000、分支 0x3908c/0x39090/0x39018/0x39028/0x3902c、共享 RCG 0x39030（200 MHz）/0x39048（19.2 MHz，只读后分频 0x39060 不动）、复位 0x12000（QUSB2PHY_PRIM）。`QCOM_CLOCKS` 无 sm8750，且旧表结构无法表达共享 RCG 与 GDSC CFG 状态位。
3. **TCSRCC**：`tcsrcc-sm8750.c` 中 `TCSR_USB2_CLKREF_EN` 在 TCSRCC 基址 +0x2000 bit0（无 halt 状态位，`BRANCH_HALT_DELAY`）。旧库从未触碰 TCSRCC。
4. **USB Device Controller / DWC3**：已存在 `Dwc3.h`（轮询、无中断、仅 USB2）；`dwc3_start()` 已有 GSNPSID 检查、CSFTRST、GCTL 强制 device、GUCTL1 bit26（新核 USB2 时钟位）、SMMU 流直通。需确保 `usb_off_already()` 在 SM8750 上不会提前读无时钟的 DWC3 寄存器。
5. **USB Gadget / ADB**：已存在（loader 侧 `usb_device_protocol` + `adb.c`）。不属于本次新增，但此前只在 POCO X5 Pro（redwood，DWC3）等机型验证，**不能把它的历史验证当作 Xiaomi 15 Pro 已验证**。
6. **USB Type-C 角色切换**：OpenDuet 没有任何 Type-C/PD/CC 栈；现有 DWC3 路径通过 GCTL 强制 device、QSCRATCH 强制 VBUS/session valid。haotian 的 `qcom,wcd_usbss`（`wcd939x_i2c@e`）与 `extcon` 属下游 Android 角色切换栈，UEFI 未实现。
7. **eUSB2 repeater（新发现，关键）**：haotian 的 `hsphy@88e3000` 带 `usb-repeater = <&pmih010x_eusb2_repeater>`，该节点位于 `/soc/qcom,spmi@c42d000/qcom,pmih010x@7/eusb2-repeater@fd00`（SPMI 从设备 USID 7，地址 0xfd00）。Linux/U-Boot 的 M31 上电依赖 repeater 侧 PHY 初始化；OpenDuet 无 SPMI 驱动，**未实现**，仅在配方中标记并在日志明示。
8. **RPMh 电源与互连**：haotian DTB 中 M31 供电为 `pm_v8d_l2`（0.88 V）、`pm_v8g_l3`（1.2 V）、`pm_vxf_l1`（refgen），DWC3 有 `usb-ddr`/`apps-usb` 互连与 CX 功耗域。OpenDuet 无 RPMh 客户端，**未实现**；依赖 bootloader 留下的供电/投票。

---

## 6. 既有验证状态（不得混用）

| 机型 | 控制器 | 已有证据 | 对 Xiaomi 15 Pro 的意义 |
| --- | --- | --- | --- |
| POCO X5 Pro (redwood, sm7325) | DWC3（SNPS femto PHY） | UEFI 下 adb 工作（README/Changelog） | 证明 `Dwc3.h` 设备模式与 SMMU 绕过、loader ADB 栈本身可用；**不证明** SM8750 的时钟/PHY/QSCRATCH 可用 |
| MediaTek 机型 | MUSB | 仅代码，未有手机确认（README） | 与本次无关 |
| Xiaomi 15 Pro (haotian, sm8750) | DWC3 + M31 + QMP | 仅 `recovery.log`：无驱动、不响应 adb | 本次目标；修改后仍需真机验证 |

---

## 7. 本次修改的影响面与回归控制

- **旧机型路径不变**：仅当控制器为 DWC3 且所选 USB2 PHY 兼容 M31、且根节点为 `qcom,sun*`/`qcom,sm8750*` 时才进入新分支；其余仍走 version 2 配方与 `qcom_clock_steps`/`snps_steps`/`qusb_steps`/`around_steps`。原 67 项测试全部保持通过。
- **新配方独立版本**：version 3 / kind 3；OpenDuet `usb_recipe_good()` 对 version 2 逻辑原样保留，仅新增 version 3 分支；`usb_find()` 对 version 2 行为不变。
- **早期 `usb_off_already()`**：仅对 version 3 配方新增 GDSC+master 门控探测；version 2 原逻辑未变。
- **配置兼容**：`UEFI > Usb` 新键全部可选（schema 中带 `?`），旧 `config.plist` 不受影响。
- **未触碰**：`Musb.h`、`Dwc3.h`、`loader`（`arch/arm64/boot/`）、启动链、UFS/显示/内核加载路径、许可证文件。

---

## 8. 审计结论

1. v0.8.0 的 USB 架构对 Qualcomm 设备是"树驱动 + 裸步骤"；它没有 SM8750 的时钟/PHY 知识，也没有读回与回退，因此 SM8750 不只是"加一个 PHY 表项"即可，需要独立的、带寄存器读回和回退的上电模块。
2. 已实现的新路径在构建期由手机自身设备树取地址并做严格校验，在运行期由 `Sm8750Usb.h` 完成 TCSRCC→GDSC→复位→RCG→门控→M31 复位/寄存器→QSCRATCH 的顺序，并逐写读回。
3. 仍有三项明确未实现且必须在真机验收时盯住：**eUSB2 repeater（SPMI）**、**RPMh 供电/互连**、**Type-C 角色**。它们不影响本次代码编译与主机测试，但直接决定真机首次启动 USB 是否枚举。
