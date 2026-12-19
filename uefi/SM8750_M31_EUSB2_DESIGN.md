# SM8750_M31_EUSB2_DESIGN — 设计说明与实现映射

适用硬件：Qualcomm SM8750（Snapdragon 8 Elite），目标机 Xiaomi 15 Pro（haotian）。
实现位置：`E:/uefi/repo/boot/opencore/`（BSD-2-Clause 工程，v0.8.0 + 本次改动）。

---

## 1. 目标与非目标

**目标**
- 在 OpenCore 构建期从手机自身设备树识别 SM8750 的 M31 eUSB2 HS PHY 及其 GCC/TCSRCC/DWC3 块，生成带校验的 version 3 配方。
- 在 OpenDuet 运行期由**独立模块** `Sm8750Usb.h` 完成：MMIO 边界与可达性检查、TCSRCC USB2 参考时钟门控、USB30 主 GDSC、USB30 复位、master/UTMI 时钟源与 5 路门控、M31 PHY 复位与寄存器初始化（含必要延时与逐写读回）、DWC3 QSCRATCH 包装器配置、完整日志、错误码、失败安全回退、幂等重入与下电。
- 之后复用现有 `Dwc3.h` 进入 USB 2 Device Mode，由 loader 的既有 Gadget/ADB 栈响应主机。
- 不破坏现有其它机型/启动链。

**非目标（明确未实现，不得据此宣称）**
- PMIH010x eUSB2 repeater：第一轮仅检测/日志；**第二轮已实现 SPMI 状态读取与按需初始化（见 §11）**；真机已验证 SPMI 读通路与“已启用则零写”分支（`EN_CTL1=0x80`/`STATUS=0x80`，`DEVICE_VERIFICATION.md` §10.6、§11.6）。
- RPMh：**已实现最小 USB LDO 上电（§12：cmd-db 查 5 个 LDO 资源地址，经 `drv@2` TCS0 发 voltage/mode/enable 命令）**；CX/MMCX 与互连（usb-ddr/apps-usb）投票仍未实现。
- USB Type-C PD/CC 角色检测与切换。
- QMP USB3/DP Combo PHY、USB3 SuperSpeed、EUD 调试。
- 任何真机行为结论（待 `DEVICE_VERIFICATION.md`）。

---

## 2. 总体架构

```
构建期（Python, 运行于 TWRP 手机端或开发机，对 dump 构建）
  OcProfileLib.profile()
    └─ OcUsbLib.driver() → dwc3() → m31_usb()
         · 读 root/DWC3 外层/PHY 节点（reg、reg-names、clocks、resets、usb-repeater、iommus）
         · 找 GCC 节点（qcom,sm8750-gcc | qcom,sun-gcc）、TCSRCC 节点（qcom,sm8750-tcsrcc | qcom,sun-tcsrcc）
         · 校验：SoC 为 SM8750；PHY clocks 含 (TCSRCC phandle, 2)；PHY resets[0] == GCC phandle；
                 各块大小 ≥ 最小覆盖；GCC/TCSRCC/PHY 与 DWC3 不重叠；地址 4 字节对齐
         · 输出 p['usb'] = {controller:'SM8750', base, iommu?, stream?, gcc, gcc_size, tcsr, tcsr_size,
                            phy, phy_size, dwc3_size, repeater, steps: []}
  OpenCoreBuild.usb_of() → config.plist  UEFI > Usb {...}
  OcUsbLib.entry() → payload 条目 "usb-driver"：version 3, kind 3, count 0, HEAD + struct sm8750_usb

运行期（OpenDuet, C）
  usb_find()                          Usb.h    校验 version 3 配方 → kept 拷贝 → sm8750_cfg / sm8750_port
  loader 调 usb_start_ex()
    └─ sm8750_port_start()
         ├─ sm8750_usb_bringup(cfg, dwc3_base, dwc3_size)   Sm8750Usb.h
         │    TCSRCC clkref → GDSC → USB30 BCR 复位脉冲 → master/UTMI RCG → 5 路门控
         │    → M31 复位(assert 5 µs/deassert) → M31 18 条寄存器序列 + 终态校验 → QSCRATCH
         └─ dwc3_start()                                   Dwc3.h   现有设备模式初始化
  loader 轮询 handle_event() → adb.c（Gadget: VID 0x18d1, PID 0xd001）
```

---

## 3. version 3 配方格式（与 Python/C 双边一致）

`Usb.h` 中 `struct usb_recipe`（40 字节，`<4sIIIQQII`）不变，仅 `version=3, kind=3, count=0, base=dwc3, iommu, stream`；其后紧跟 `struct sm8750_usb`（64 字节，`<II7Q`）：

| 偏移（entry 内） | C 字段 | 类型 | 含义 | haotian 值 |
| --- | --- | --- | --- | --- |
| 0 | magic | char[4] | `"ODUS"` | `4f445553` |
| 4 | version | u32 | 3 | 3 |
| 8 | kind | u32 | 3 = SM8750 | 3 |
| 12 | count | u32 | 0（无裸步骤） | 0 |
| 16 | base | u64 | DWC3 控制器基址 | `0x0a600000` |
| 24 | iommu | u64 | apps-smmu 基址（可 0） | `0x15000000` |
| 32 | stream | u32 | IOMMU 流号 | `0x40` |
| 36 | pad | u32 | 0 | 0 |
| 40 | flags | u32 | bit0 = 树中接了 eUSB2 repeater | 1 |
| 44 | reserved | u32 | 0 | 0 |
| 48 | gcc | u64 | GCC 基址 | `0x00100000` |
| 56 | tcsr | u64 | TCSRCC 的 reg 起始地址 | `0x0f204008` |
| 64 | phy | u64 | M31 eUSB2 PHY 基址 | `0x088e3000` |
| 72 | gcc_size | u64 | GCC reg 大小 | `0x1f4200` |
| 80 | tcsr_size | u64 | TCSRCC reg 大小 | `0x3004` |
| 88 | phy_size | u64 | PHY reg 大小 | `0x29c` |
| 96 | dwc3_size | u64 | DWC3 外层 reg 大小 | `0x100000` |

总长 104 字节；C 侧 `_Static_assert(sizeof(struct sm8750_usb) == 64)`。`usb_recipe_good()` 对 v3 要求 `kind==3 && count==0 && size >= 40+64`；`entry()` 对缺失/错位/过小/重叠/带 Steps 一律抛 `UsbError`。真实 haotian.dtb 生成结果见 `logs/real_dtb_recipe.txt`。

**地址来源**：以上基址与大小全部取自手机自己的设备树（OC 解析）；**块内偏移与位定义是 SM8750 SoC 常量**（见 §4），不来自其它 SM8750 机型的板级参数。所有块由构建期与运行期两次校验对齐/大小/重叠（运行期还要求 32 位地址、≥0x1000）。

---

## 4. 寄存器依据（SM8750）

### 4.1 GCC（基址 0x100000；Linux `gcc-sm8750.c` / 绑定 `qcom,sm8750-gcc`）

| 偏移 | 名称 | 关键位 | 用途 |
| --- | --- | --- | --- |
| `0x39000` | USB30_PRIM_BCR | bit0 = reset assert | 控制器复位脉冲（assert 200 µs → deassert 200 µs） |
| `0x39004` | USB30_PRIM_GDSCR | bit0 SW_COLLAPSE(0=on)、bit11 RETAIN_FF、`[23:12]` 等待字段 | 上电并保持寄存器状态 |
| `0x39008` | USB30_PRIM_CFG_GDSCR | bit16 POWER_UP_COMPLETE、bit15 POWER_DOWN_COMPLETE | GDSC 状态轮询（`POLL_CFG_GDSCR`） |
| `0x39030` | USB30_PRIM_MASTER_CLK_SRC (RCG2) | CMD +0（bit0 UPDATE、bit1 ROOT_EN、bit31 ROOT_OFF）；CFG +4（div[4:0]、src[10:8]、mode[13:12]、hw[20]） | 200 MHz = GPLL0 main 600 MHz / 3 → CFG `0x105` |
| `0x39048` | USB30_PRIM_MOCK_UTMI_CLK_SRC (RCG2) | 同上 | 19.2 MHz = BI_TCXO / 1（src 0）→ CFG `0x001` |
| `0x39018` | USB30_PRIM_MASTER_CLK | bit0 enable；bit31 halt（BRANCH_HALT） | 门控 + 等运行 |
| `0x3902c` | USB30_PRIM_MOCK_UTMI_CLK | 同上 | 门控 + 等运行 |
| `0x39028` | USB30_PRIM_SLEEP_CLK | 同上 | 门控 + 等运行 |
| `0x3908c` | CFG_NOC_USB3_PRIM_AXI_CLK | bit0 enable（BRANCH_HALT_VOTED，无 halt 位） | 门控 |
| `0x39090` | AGGRE_USB3_PRIM_AXI_CLK | 同上 | 门控 |
| `0x12000` | QUSB2PHY_PRIM_BCR | bit0 = reset assert | M31 PHY 复位 |

- 未触碰 `0x39060`（mock UTMI 只读后分频）与 USB3 PHY 相关：`0x39064`/`0x39068`/`0x39070`、GDSC `0x50018`、BCR `0x50000/0x50008`。
- GDSC 上电细节（Linux `gdsc.c`）：`gdsc_init` 写入等待字段（en_rest=2, en_few=2, clk_dis=0xf → `0x22f000`，掩码 `0x00fff000`）；`gdsc_enable` 清 SW_COLLAPSE → 等 CFG_GDSCR bit16 → udelay(1) → 置 RETAIN_FF(bit11)（`gdsc_retain_ff_on` 写在 GDSCR 本身）。

### 4.2 TCSRCC（基址 = DT `reg` 起始 0xf204008；Linux `tcsrcc-sm8750.c`）

| 相对偏移 | 名称 | 位 | 说明 |
| --- | --- | --- | --- |
| `0x2000` | TCSR_USB2_CLKREF_EN | bit0 = enable | 无状态位（`BRANCH_HALT_DELAY`），读回校验 + 10 µs 稳定延时 |

绝对地址 `0xf206008`（= 0xf204008 + 0x2000），与 haotian DTB `clocks = <... (93,2)>` 对应。

### 4.3 M31 eUSB2 HS PHY（基址 0x88e3000；Linux `phy-qcom-m31-eusb2.c`，U-Boot 补丁同表）

| 偏移 | 名称 | 掩码 / 值 | 顺序 |
| --- | --- | --- | --- |
| `0x3c` | UTMI_CTRL0 | SLEEPM bit0 = 1 | reset 表 |
| `0x50` | UTMI_CTRL5 | POR bit1 = 1；后清 0 | setup → reset |
| `0x54` | HS_PHY_CTRL_COMMON0 | PHY_ENABLE bit0=1；FSEL `[6:4]`=6（0x60）；SIDDQ_SEL bit1=1；SIDDQ bit2=0 | setup / fsel / reset |
| `0x64` | HS_PHY_CTRL2 | USB2_SUSPEND_N_SEL bit3=1→0；USB2_SUSPEND_N bit2=1 | reset |
| `0x94` | CFG0 | UTMI_PHY_CMN_CTRL_OVERRIDE_EN bit1=1→0 | setup → reset 末 |
| `0xb8` | FSEL_SEL | FSEL_SEL bit0=1 | setup |
| `0x154` | CFG1 | PLL_EN bit0=0 | setup |
| `0x15c` | XCFGI_7_0 | PLL_LOCK_TIME `[1:0]`=0 | override |
| `0x168` | XCFGI_31_24 | HSTX_SLEW `[2:0]`=0 | override |
| `0x16c` | XCFGI_39_32 | HSTX_PE `[3:2]`=0 | override |
| `0x17c` | XCFGI_71_64 | HSTX_SWING `[3:0]`=7 | override |

驱动初始化顺序（每一步 RMW + 读回校验）：
1. `0x94` set bit1
2. `0x50` set bit1
3. `0x54` set bit0
4. `0x154` clear bit0
5. `0xb8` set bit0
6. `0x54` FSEL=0x60
7. `0x16c` HSTX_PE=0
8. `0x17c` HSTX_SWING=7
9. `0x168` HSTX_SLEW=0
10. `0x15c` PLL_LOCK_TIME=0
11. `0x64` set bit3
12. `0x64` set bit2
13. `0x3c` set bit0
14. `0x54` set bit1
15. `0x54` clear bit2
16. `0x50` clear bit1
17. `0x64` clear bit3
18. `0x94` clear bit1
终态校验：`COMMON0 & 0x77 == 0x63`（bit0=1, bit1=1, FSEL bits5:6=11, bit2=0, bit4=0）。

> **真机观测（2026-12-19）**：SM8750 上 `COMMON0` 读回为 `0x6b6b6b6b`（同一字节在 32 位内复制四次，且含额外 bit3=1）；`0x6b & 0x77 = 0x63`，掩码校验按预期通过。模块逐写读回均以掩码比较，因此不受该硬件读回格式影响；日志打印完整 32 位值，看到 `0x6b6b6b6b` 属正常。

### 4.4 DWC3 包装器 QSCRATCH（DWC3 基址 + `0xf8800`；Linux `dwc3-qcom.c`）

| 偏移 | 名称 | 操作 |
| --- | --- | --- |
| `0x08` | GENERAL_CFG | 置 PIPE_UTMI_CLK_DIS(bit8) → 200 µs → 置 PIPE_UTMI_CLK_SEL(bit0)+PIPE3_PHYSTATUS_SW(bit3) → 200 µs → 清 bit8 |
| `0x30` | SS_PHY_CTRL | 置 LANE0_PWR_PRESENT(bit24) |
| `0x10` | HS_PHY_CTRL | 置 UTMI_OTG_VBUS_VALID(bit20) + SW_SESSVLD_SEL(bit28) |

含义：USB3 QMP/PIPE 未启动时让 DWC3 用 UTMI 作为 PIPE 时钟；无 Type-C 协议栈时强制 VBUS/session valid 让控制器进入 device 连接。每步读回校验位值。

---

## 5. 初始化序列（`sm8750_usb_bringup`）

前提：loader 调 `usb_start_ex()` 时 UEFI 已完成 MMU 映射（MMIO 恒等映射，`OpenDuet.c map_all()`），EFI Boot Services 可用（`bs_stall` 用于微秒延时）。

| 步 | 动作 | 延时 / 轮询 | 失败错误码 | 回退 |
| --- | --- | --- | --- | --- |
| 0 | 参数校验（空、>32 位、<0x1000、未 4 字节对齐、大小 < 最小值） | — | `ERR_ARG(1)` | 无写入 |
| 1 | 日志打印 4 个基址与 repeater 提示 | — | — | — |
| 2 | TCSRCC 门控：`duet_probe` + 置 bit0 + 读回 | 10 µs 稳定 | `ERR_NO_ANSWER(3)` / `ERR_TCSR(4)` | 仅当原本为 0 才在回退中清 0 |
| 3 | GDSC：`duet_probe`；已上电则仅补 RETAIN_FF；否则写等待字段→清 SW_COLLAPSE→轮询 CFG bit16→置 RETAIN_FF | 1 µs；轮询 5 ms（10 µs/次） | `ERR_GDSC_TIMEOUT(5)` / `ERR_GDSC_READBACK(6)` | 仅当本次上电则置 SW_COLLAPSE=1 并等 bit15 下电 |
| 4 | USB30 核心复位脉冲：BCR assert → 200 µs → deassert → 200 µs | 200 µs ×2 | `ERR_RESET(11)` | — |
| 5 | master RCG 0x39030：若 CFG&mask ≠ 0x105，则 ROOT_EN→等 ROOT_OFF=0→写 CFG→UPDATE→等完成→读回→清 ROOT_EN | 轮询上限 10 ms / 20 ms | `ERR_RCG_TIMEOUT(7)` / `ERR_RCG_READBACK(8)` | 保存旧 CFG，回退时恢复并 UPDATE |
| 6 | mock UTMI RCG 0x39048：同上，目标 0x001 | 同上 | 同上 | 同上 |
| 7 | 5 路分支门控：置 bit0 + 读回；master/sleep/utmi 等 bit31=0 | 轮询上限 10 ms | `ERR_CLK_READBACK(10)` / `ERR_CLK_TIMEOUT(9)` | 仅关闭本次打开的门控 |
| 8 | M31 块可达性 `duet_probe`（+0x54） | — | `ERR_NO_ANSWER(3)` | 不触碰 PHY |
| 9 | M31 复位：GCC 0x12000 assert → 读回 → **5 µs** → deassert → 读回 | 5 µs | `ERR_RESET(11)` | 回退时重新 assert 保持复位 |
| 10 | M31 18 条寄存器序列（§4.3），每条 RMW+读回；终态 COMMON0 校验 | — | `ERR_PHY_READBACK(12)` | 回退时 assert 复位 |
| 11 | QSCRATCH 0x08/0x30/0x10（§4.4），逐写读回 | 200 µs ×2 | `ERR_NO_ANSWER(3)` / `ERR_WRAPPER(13)` | 同上，PHY 复位 + 关时钟/GDSC |
| 12 | 置 `ready=1`，日志 "PHY, clocks and wrapper up" | — | — | — |

**顺序理由**
- 先开参考时钟与 GDSC，再释放/脉冲复位，再配置 RCG，最后开门控：与现有 Qcom 其它机型的 `power_steps → reset pulse → RCG → branches` 结构一致，也符合 Linux `dwc3-qcom`（GDSC→reset→clocks）的大顺序。
- 共享 RCG 在配置期间强制 ROOT_EN（仿 `clk_rcg2_shared_ops`），避免根关闭时 UPDATE 不生效；配置完成后释放，由分支门控接管。
- PHY 复位在时钟/门控稳定之后、PHY 寄存器写之前；仅在 assert 与 deassert 之间插入驱动规定的 5 µs。
- QSCRATCH 放在 PHY 初始化之后、`dwc3_start()`（会做 DCTL.CSFTRST 与 GCTL 设备模式）之前。

**幂等与电源状态**
- `sm8750.ready==1` 时再次 `sm8750_usb_bringup()` 直接返回 `SM8750_OK`，不产生任何 MMIO 写（主机测试断言写计数不变）。
- 失败路径回退后 `ready=0`，可重试。
- `sm8750_usb_shutdown()`：按所有权恢复——PHY 保持复位、本次开的分支门控关闭、本次改的 RCG 恢复原 CFG、本次上电的 GDSC 下电（等 bit15）、本次开的 TCSRCC 门控关闭；原本由 bootloader 打开的位不动。正常 `usb_off` 路径只调用 `dwc3_off()` 停控制器，**不**下电 PHY/时钟，保证再次 `usb_start_ex()` 快速可重入（与其它机型行为一致）。

**错误码表**：见 `Sm8750Usb.h` 顶部 `enum sm8750_usb_status`（1–14，15 为内部读回哨兵）；`sm8750_usb_error_name()` 提供文本名。

**日志**：所有失败均有 `SM8750 USB: ...` 前缀的 `say()` 行（含基址、偏移、期望/读回值、错误码、回退动作）；成功路径输出约 15 行里程碑日志，模组最后输出 `SM8750 USB: PHY, clocks and wrapper up: device mode may start`。

---

## 6. MMIO 安全与读回

- `sm8750_bounds()`：基址 32 位有效（≥0x1000、4 字节对齐）、块大小 ≤16 MiB、块内偏移+4 ≤ size。
- 每个块的**首读**都经 `duet_probe()`（`OpenDuet.S` 的异常表式探测），总线 abort 转为 `ERR_NO_ANSWER` 日志而不是崩溃；已确认可达后才使用普通 volatile 访问 + `dsb sy`。
- 每次修改用 `sm8750_update()`：读-改-写-读回，按 `clear|set` 掩码比较读回值，任何不匹配即返回失败。
- 早期 `usb_off_already()` 对 version 3：先 `duet_probe` GCC 的 CFG_GDSCR（bit16）与 master 门控（bit0），任一未就绪则认定 bootloader 未留控制器运行，跳过 `usb_stop()` 读取 DWC3 寄存器，避免无时钟读挂死。

---

## 7. DWC3 与 ADB 集成（第三阶段）

- `Usb.h` 新增 `sm8750_port`：`start = sm8750_port_start`（先 `sm8750_usb_bringup`，失败返回 `EFI_DEVICE_ERROR` 并记录错误码；成功调用现有 `dwc3_start`），其余操作（off/poll/high/answer/accept/refuse/address/bulk_on/hold/held/end）直接复用 `Dwc3.h`。
- `dwc3_start()` 行为（未改动）：`GSNPSID` 校验 DWC3 版本 → `DCTL.CSFTRST` 软复位 → 关 SUSPHY → `GCTL` 置 device 模式与时钟不停 → 新核 `GUCTL1 bit26` → `dwc3_iommu_open()`（stream 0x40）→ 事件缓冲 → 配置 EP0/EP1 → `DEVTEN` → `DCTL.RUN`。只跑 USB 2 High/Full Speed；不启动 QMP USB3 PHY。
- 主机侧 ADB 枚举：loader `usb.c` 的 ADB 描述符 VID `0x18d1`、PID `0xd001`，接口 class `0xff`/subclass `0x42`/protocol `0x01`（标准 ADB interface），两个 Bulk 端点 0x01 OUT / 0x81 IN；`adb.c` 是既有 ADB 服务。**本任务没有修改 loader**。
- 验收边界：USB 枚举只证明 DWC3 device 模式与 EP 通路；`adb devices` 出现且 `adb shell info` 有输出才证明 Gadget/ADB；二者都通过且 `adb shell log` 含本模块日志才可写 DEVICE_VERIFIED。

---

## 8. 许可证审查（GPL-2.0-only）

**审查对象**
- Linux `drivers/phy/qualcomm/phy-qcom-m31-eusb2.c`：`GPL-2.0-only`（版权 Qualcomm Innovation Center）。
- U-Boot 补丁 `phy: qcom: add SM8750 M31 eUSB2 HS-PHY driver`（`m31-uboot.patch.txt`）：文件头 `SPDX-License-Identifier: GPL-2.0-only`，"Based on Linux …"。
- 其它参考：`gcc-sm8750.c`、`tcsrcc-sm8750.c` 为 `(GPL-2.0-only OR BSD-2-Clause)`；`gdsc.c/h`、`clk-rcg2.c`、`dwc3-qcom.c`、`phy-qcom-eusb2-repeater.c` 为 GPL-2.0；`sm8750.dtsi` 为 BSD-3-Clause（仅作数据/地址事实）。

**结论与措施**
1. 未将任何 GPL-2.0-only 文件复制、改写、翻译或拼接入本仓库；未把其注释、函数结构或表直接拷贝。
2. `Sm8750Usb.h` 是面向本工程"步骤/读回/回退"架构的独立实现（自写 RMW、探测、轮询、所有权回退、状态机与日志）；仅使用**硬件事实**——寄存器偏移、位定义、初始化数值顺序与延时数值——这些属于接口/硬件事实，不受版权保护。表中数值（如 FSEL=6、HSTX_SWING=7、等待时间 5 µs）来自公开上游驱动，属功能必需且不构成表达性代码复制。
3. 仓库既有许可证（loader APSL-2.0、其余 MIT/BSD-2-Clause，见 `NOTICE.md`、各文件 SPDX）未被改动；新增文件 `Sm8750Usb.h` 沿用本目录 BSD-2-Clause，测试文件沿用仓库测试惯例。
4. U-Boot 补丁只用于交叉确认初始化顺序与寄存器表，不作为目标机硬件验证证据（其验证对象是 OnePlus Pad 3）。
5. 如需进一步降低合规争议，可在上游项目许可证允许时改为引用 Linux 驱动；当前交付按"不复制 GPL 代码"的标准执行。

---

## 9. 限制、假设与风险

| 编号 | 风险/限制 | 影响 | 现状与缓解 |
| --- | --- | --- | --- |
| R1 | QSCRATCH 的 UTMI 选 PIPE 时钟与强制 session valid 在 SM8750 上按 `dwc3-qcom.c` 通用逻辑实现，未在 SM8750 真机确认 | 若 register/bit 行为不同，DWC3 可能不进入 device 或主机不枚举 | 每步读回校验；失败会停在 `ERR_WRAPPER`；真机首测观察 DSTS/枚举 |
| R2 | eUSB2 repeater（PMIH010x）在 SPMI 上：已实现 SPMI v7 状态读取/按需初始化（§11），并实现 RPMh USB LDO 上电（§12）；真机三条路径均读到 `already enabled and OK`（ABL 已使能），**未启用时的写/初始化分支仍未在真机触发**（无 RPMh 时曾走到写后 RPTR_OK 超时 0x15） | 若 SPMI 访问失败或 repeater 未供电，eUSB2 链路不到连接器，主机无枚举 | SPMI 读失败非致命；`boot_a` 双启动 recovery 路径已 DEVICE_VERIFIED（§12，含 RPMh LDO 投票）；写/初始化分支仅主机模拟 |
| R3 | RPMh：已实现 5 个 USB LDO 的 voltage/mode/enable 投票（§12，真机日志 5 条 `RPMh LDO on`）；CX/MMCX、互连带宽投票未实现 | 若 bootloader 完全未供电或带宽不足，PHY 不工作或高速传输不稳 | 真机 recovery 路径已执行 LDO 投票并成功枚举；但测试时 ABL 也已开启 GDSC/repeater，LDO 投票的必要性待“彻底无 USB 状态”场景验证；高负载/长时传输未测 |
| R4 | 无 Type-C 角色检测/PD | 仅在线缆已插入且控制器默认 device 时可用；不处理角色反转/热插拔 | 强制 DWC3 device + QSCRATCH session valid；ABL fastboot 路径通常已满足 |
| R5 | M31 初始化顺序/终态只做读回，未验证 PLL lock/眼图等模拟指标 | 寄存器写对但 PHY 模拟未锁定仍可能不枚举 | 真机日志 + 枚举验证；必要时读更多 PHY 状态或对照厂商序列 |
| R6 | 只验证 USB2 High/Full Speed；QMP USB3 未启动 | 不应宣称 USB3；主机若只认 SuperSpeed 需强制 USB2 | 文档与状态表明确标注；真机只按 USB2 验收 |
| R7 | 硬件证据 E-03 来自第三方公开 haotian DTB 副本而非用户自己的 `dump/dtb/android.dtb` | 若用户机器/版本不同（DTBO 覆盖差异）地址可能不同 | 构建期地址全部取自用户 dump 的 DTB 并做兼容/时钟/复位连线校验；不匹配时会在构建期报明确原因而不是误用 |
| R8 | 未实现 EUD、未触碰 `tcsr_dyn_en_dis`（0x1fc6000） | 可能影响调试/省电功能，不影响基本 USB2 | 记录为未实现 |
| R9 | 主机测试是模拟寄存器，不是硅验证 | 测试通过≠真机工作 | 状态严格区分 BUILD_VERIFIED 与 DEVICE_VERIFIED |

---

## 10. 测试矩阵（BUILD_VERIFIED 范围）

**Python（`Utilities/tests/test_sm8750.py`，8 项）**：手机树识别与字段（含 SPMI/repeater 参数）、232 字节 entry（含 SPMI 体）与无 SPMI 时 104 字节旧格式、profile→config→payload→usb_lines、非 SM8750/缺 TCSR 时钟/非 GCC 复位/缺 GCC/PHY 块过小拒绝、SPMI 缺失/ee 非法时降级为无 SPMI、无 repeater 提示、非法 entry（含 SPMI 字段/Params）拒绝、主机 C 测试调用。合计 75 tests（原 67 + 8）。

**C 主机模拟（`Utilities/tests/sm8750/test_sm8750_usb.c`，按 haotian 地址建模）**：
- 成功路径：所有终态寄存器位（TCSR/GDSC/BCR/RCG/5 门控/PHY 各寄存器/QSCRATCH）；日志里程碑；二次调用零写入；shutdown 恢复（门控关、GDSC 下电、PHY 复位、RCG 还原、TCSR 关）；shutdown 后再 bring-up 成功。
- M31 读回失败（0x17c 注入）：返回 12、日志含偏移、回退完整（PHY 保持复位、门控关、RCG 还原、GDSC 下电、TCSR 关）、清除故障后重试成功。
- GDSC 超时：返回 5、仅回退 TCSR。
- 无应答（TCSR 探测失败：无任何写；PHY 探测失败：回退已做步骤）。
- RCG UPDATE 卡死 / 门控 halt 卡死：超时错误与重试。
- 非法参数：NULL、非对齐、块过小、DWC3 块不覆盖 QSCRATCH、无 DWC3 基址 → 1 且零写。

**交叉编译（WSL, clang 18 / lld 18）**：第一轮（无 SPMI）OpenDuet 1,699,840 B；第二轮（含 §11 SPMI repeater）OpenDuet 1,703,936 B，0 warnings，sha256 `5a354f89454a34d638f9318d680cf36742e8aa8f425e525308598173652e4ede`（原 1,687,552 B）。完整记录见 `BUILD_RECORD.md`。

> **真机更新（2026-12-19，`fastboot boot` 路径）**：R1、R5 在该路径已由真机证实（QSCRATCH/上电序列成功、`18d1:d001` 枚举、ADB 会话正常）；R2、R3 在该路径显示 ABL 留下的状态足够（GDSC 已上电、SMMU 已 pass、repeater 未驱动仍工作），但**冷启动/recovery 路径与热插拔仍未验证**；R4 仅在线缆已插、bootloader 处于 device 角色下验证；R7 真机日志中的块地址与本次 haotian DTB 一致；R9 仍然成立（失败回退/下电/改 SMMU 路径未在真机触发）。详见 `DEVICE_VERIFICATION.md` §1.2。

**未覆盖**：真实硅上电时序、RPMh、主机枚举、loader ADB（待真机）。→ 2026-12-19 已覆盖 `fastboot boot` 路径的主机枚举与 ADB；SPMI repeater（§11）与 RPMh USB LDO（§12）已实现并在真机 recovery 启动路径执行；GDSC 从关到开、repeater 写/初始化分支、CX/互连投票、失败回退/下电仍未真机覆盖。


---

## 11. 第二轮：SPMI eUSB2 repeater（PMIH010x）状态读取与按需初始化

### 11.1 背景与证据

- 手机 DTB：`/soc/hsphy@88e3000` 的 `usb-repeater` 指向 `/soc/qcom,spmi@c42d000/qcom,pmih010x@7/eusb2-repeater@fd00`（`qcom,pmic-eusb2-repeater`，reg 0xfd00；父 PMIC `reg=<7 0>` → SID 7）；repeater 的 `qcom,param-override-seq` 为 12 组 `(value, offset)`：device 调优序列（offset 0x50..0x5b）。
- 手机 DTB SPMI：`qcom,spmi-pmic-arb`，reg-names `cnfg`(0xc42d000,0x4000)、`core`(0xc400000,0x3000)、`chnls`(0xc500000,0x400000)、`obsrvr`(0xc440000,0x80000)、`intr`(0xc4c0000,0x10000)；`qcom,ee=0`、`qcom,channel=0`、`qcom,bus-id=0`。
- 真机只读 `peek`：core VERSION `0x70020000`（v7）、FEATURES `0x80060380`（896 APIDs）；PPID `0x7fd` 在 APID 579（owner 3=EE3）与 651（owner 0=EE0）；observer 通道 `0xc440000+0x20*651=0xc445160` 与 RW 通道 `0xc500000+0x1000*651=0xc78b000` 可读且 STATUS=1（`logs/device_peek_spmi.txt`）。
- Linux 参照：`drivers/spmi/spmi-pmic-arb.c`（v7 `offset = 0x20*apid`（OBS）/`0x1000*apid`（RW），APID map 在 `core+0x2000+4*apid`，owner 表在 `cnfg+4*apid`，命令 `(opcode<<27)|((addr&0xff)<<4)|byte_count`，opcode `EXT_WRITEL=0`、`EXT_READL=1`，STATUS bit0 DONE、bit1 FAILED、bit2 DENIED、bit3 DROPPED，timeout 1 ms）、`drivers/base/regmap/regmap-spmi.c`（16 位地址 >0xFF 用 EXT_READL/EXT_WRITEL）、`drivers/phy/qualcomm/phy-qcom-eusb2-repeater.c`（`STATUS 0x08 bit7 RPTR_OK`、`EN_CTL1 0x46 bit7 RPTR_EN`、host force `0xE8/0xED` bit6 在 device 模式清零）。

### 11.2 配方扩展（向后兼容）

`SM8750` 配方 flags 新增 bit1 `SM8750_FLAG_SPMI`（=2）；置位时在 64 字节 `struct sm8750_usb` 之后追加 128 字节 `struct sm8750_spmi`（`<II8Q6I32s`），总 entry 232 字节；旧 recipe（无 SPMI 体）仍为 104 字节并被接受（模块日志说明 repeater 留给 bootloader）。

| 偏移（body 内） | 字段 | 值（haotian） |
| --- | --- | --- |
| 0 | present / param_count | 1 / 12 |
| 8..71 | core,core_size, chnls,chnls_size, obsrvr,obsrvr_size, cnfg,cnfg_size | 0xc400000,0x3000; 0xc500000,0x400000; 0xc440000,0x80000; 0xc42d000,0x4000 |
| 72..95 | sid, ee, channel, reg_base, reserved0, reserved1 | 7, 0, 0, 0xfd00, 0, 0 |
| 96..127 | params[16][2]（offset,value） | (0x50,0x00)(0x51,0x0e)(0x52,0x01)(0x53,0x07)(0x54,0x03)(0x55,0x03)(0x56,0x00)(0x57,0x06)(0x58,0x02)(0x59,0x03)(0x5a,0x01)(0x5b,0x02) |

构建期 `OcUsbLib.sm8750_spmi()` 逐项校验；config.plist 以 `UEFI > Usb > Spmi` 子字典承载；`entry()` 校验地址对齐/最小尺寸（core≥0x3000、chnls≥0x400000、obsrvr≥0x8000、cnfg≥0x1000）、EE/SID/Channel 范围、RegBase 256 字节窗口与 Params（≤16 对，0..0xff）。

### 11.3 运行期流程（`sm8750_repeater_ensure`，位于 5 路门控之后、M31 复位之前）

1. **PPID** = `((sid & 0xf) << 8) | ((reg_base >> 8) & 0xff)` = `0x7fd`。
2. **APID 发现**：`touch` core 首读；要求 VERSION ∈ [0x70000000,0x80000000)；读 FEATURES，`count = FEATURES & 0x7ff`（896），校验 map/owner 表不越界；遍历 `core+0x2000+4i` 找 PPID 0x7fd，读 `cnfg+4i` owner，`(owner & 7)==ee` 时记录（取最后一项，等价 Linux 选择规则；haotian 选 **651**）。
3. **读 repeater 状态**（OBS 通道，`0xc445160`）：`EXT_READL` opcode=1、low=`(reg_base+offset)&0xff`、bc=0；轮询 STATUS DONE（≤2 ms，10 µs 步长），检查 FAILED/DENIED/DROPPED，读 `RDATA0` 低字节。读 `0x08`(STATUS)、`0x46`(EN_CTL1)。
4. **判定**：
   - `RPTR_OK(bit7)` 且 `RPTR_EN(bit7)` 已置位：`already enabled and OK, left as the bootloader set it`，**零写**（`fastboot boot` 预期分支）。
   - 否则视为未启用：进入初始化（见 5）。
   - **读阶段失败（APID 发现/状态读错误/超时）**：日志 `eUSB2 repeater could not be read (SPMI APID)…` 或 `status could not be read over SPMI…`，返回成功并保留 bootloader 状态——不破坏已验证的 fastboot 路径；冷启动时该日志即诊断线索。
5. **初始化**（RW 通道，`0xc78b000`，每次写后都经 OBS 读回校验，`SM8750_ERR_SPMI_READBACK`）：
   - 写 `EN_CTL1(0x46)=0x80`；
   - 按 `params` 写 12 组 device 调优寄存器（0x50..0x5b）；
   - 写 `0xE8=0`、`0xED=0`（device 模式清 host workaround）；
   - 轮询 `RPTR_STATUS(0x08).bit7` ≤10 ms（100 µs 步长）；超时 → `SM8750_ERR_REPEATER(21)`；
   - 读回 `EN_CTL1` bit7 必须为 1；
   - 成功日志 `eUSB2 repeater initialized and OK, EN_CTL1|STATUS`。
6. **失败策略**：初始化阶段任何失败返回错误码，由 `sm8750_usb_bringup` 执行既有回退（PHY 复位、关本次开的门控/RCG/GDSC/TCSR）；repeater 自身不回滚（共享板级资源，保持使能更安全）。

### 11.4 新增错误码

`16 ERR_SPMI_VERSION`（非 v7 / FEATURES 不可用）、`17 ERR_SPMI_APID`（无本 EE 所有的 APID）、`18 ERR_SPMI_TIMEOUT`（通道 DONE 超时）、`19 ERR_SPMI_FAIL`（FAILED/DENIED/DROPPED）、`20 ERR_SPMI_READBACK`（repeater 写后读回不符）、`21 ERR_REPEATER`（RPTR_OK 超时/EN_CTL1 未使能）。读阶段错误码记录在日志但按 §11.3-4 非致命。

### 11.5 测试与状态

- 主机模拟（`test_sm8750_usb.c`）：v7 core/map/owner/通道模型；已启用零写；未启用初始化（EN_CTL1、调优选通、force 清零、RPTR_OK 轮询、APID 651 而非 579）；非 v7/无 APID/超时/失败（读阶段非致命 + 日志 + PHY 仍上电）；读回失败与 RPTR_OK 超时（初始化阶段致命 + 回退）；旧 104 字节无 SPMI 配方；SPMI 参数非法零写。
- 构建：OpenDuet 1,703,936 B，0 warnings，sha256 `5a354f89454a34d638f9318d680cf36742e8aa8f425e525308598173652e4ede`；75 tests OK；套件 `build/Darwin-OpenCore-TWRP-sm8750-spmi.zip`（sha256 `d9017f51…`，`prebuilt/OpenDuet` 哈希一致）。
- **状态：IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED（状态读取 + 已启用零写分支；`fastboot boot`、温 recovery、冷 recovery 三条路径）**。2026-12-19 09:17 第二版套件真机日志：`SPMI repeater PPID, APID 0x000007fd0000028b`、`SPMI arbiter core VERSION, FEATURES 0x8006038070020000`、`eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS 0x8080`（`EN_CTL1=0x80`、`STATUS=0x80`），无写、无失败/回退，随后枚举与 ADB 正常（`DEVICE_VERIFICATION.md` §10.6，`logs/device_uefi_log_spmi_round2.txt`）；18:49/18:52 的 recovery 温/冷启动日志同样为 `already enabled and OK … 0x8080`（§12）。**未启用→写/初始化/轮询/读回/回退分支仅主机模拟覆盖，真机未触发。**

---

## 12. RPMh USB LDO 上电与 recovery 启动路径（第三阶段，2026-12-19 18:0x–18:55）

### 12.1 背景与根因

- 该机是 GKI 分体布局（`boot_a` 持 kernel、`recovery_a` 只持 ramdisk，`recovery_a` 的 `kernel_size=0`），`-install` 套件把 OpenDuet 写进 recovery 的 kernel 段被 ABL 拒绝（重启落 fastboot，§11.5）。改为 `boot_a` 双启动：OpenPick 识别 DTB `/chosen/bootargs` 的 `bootmonitor.bootmode=normal|recovery`（normal→Android kernel；recovery→OpenDuet），Android kernel 与 OpenPicked 之前的 `boot_a` 逐字节一致。
- 首次 recovery 启动（`boot_a` 候选 `fa645ed8…`）进入 OpenDuet 但 USB 无枚举，屏幕显示 `SM8750: the port was not started, error code 0x15`（21 = `SM8750_ERR_REPEATER`）：SPMI 读写都成功，但 repeater 写 `EN_CTL1=0x80` + 12 组调优后 10 ms 内 `RPTR_OK` 不置位。
- DTB 中 repeater `vdd18`/`vdd3` 与 M31 `vdd`/`vdda12`/`refgen` 均为 `/soc/rsc@16500000/drv@2/rpmh-regulator-*` 管理的 PMIC LDO；`fastboot boot` 由 ABL 打开，recovery 启动时未开。repeater 数字寄存器可经 SPMI 读写，但模拟前端无电。

### 12.2 实现（`Sm8750Usb.h`，在 M31 PHY 与 SPMI repeater 之前执行）

- **cmd-db**（`0x81c60000`，0x20000 B）：校验 version=1、magic `0x0c0330db`；按 `8 + i*16` 读 RSC 头（slave id / header offset），条目区 `0x90 + hoff`，每条 24 B（type[8] + prio[8] + addr[4] + len[2] + offset[2]）；按 8 字节 type 匹配 5 个 LDO：`ldob15`、`ldob5`、`ldod2`、`ldog3`、`ldof1`。
- **RSC `drv@2`**（`0x16520000`，0x10000 B）：version major ≥3 用 v3 TCS 布局，`tcs_offset=0xd00`；CONTROL `+0x24`、CMD_ENABLE `+0x2c`，slot0 msgid/addr/data 在 `+0x34/+0x38/+0x3c`，步长 `0x18`。TCS0 空闲后在 3 个 slot 写入 `MSGID 0x00010108`（8B write + response）与 `addr+0/4/8`、`data=电压(mV)/1/7(HPM)`，启用 bitmask–1，写 CONTROL `ENABLE|TRIGGER`，轮询 IRQ_STATUS bit0（≤100 ms），再清 CONTROL/CMD_ENABLE/IRQ。启动时清 IRQ 并等待 TCS 空闲（≤10 ms）。
- **5 个 LDO 投票**：`ldob15` 1800 mV（repeater vdd18）、`ldob5` 3104 mV（vdd3）、`ldod2` 880 mV（M31 vdd）、`ldog3` 1200 mV（vdda12）、`ldof1` 880 mV（refgen）；全部 HPM 模式 7、ENABLE=1。
- **新增错误码**：`22 ERR_RPMH_CDB`（cmd-db 不可读/缺 LDO）、`23 ERR_RPMH_TIMEOUT`（TCS 未完成/忙）、`24 ERR_RPMH`（RSC 版本或寄存器无应答）。失败由 `sm8750_usb_bringup` 统一回退（关已开门控/GDSC/TCSR，保持 PHY 复位）。
- **安全**：所有访问经 `sm8750_read/write` 边界与 `sm8750_touch` 探针；TCS 操作有上限等待，异常时尽力清 CONTROL/CMD_ENABLE；不改动 cmd-db 与其它 RPMh 资源。

### 12.3 主机模拟与构建

- `test_sm8750_usb.c` 新增 cmd-db 与 RPMh TCS0 模型（v3 布局、5 个 LDO 地址、触发即完成、IRQ 状态）、15 条 LDO 投票断言（地址/电压/模式/使能），以及 cmd-db magic 错误（22）回退、TCS 永不完成（23）超时回退用例。
- 最终构建：OpenDuet **1,708,032 B，0 warnings，sha256 `e034f7da19079c54bdbea2a6c5887e229cd00d1fa463268c8b03e6172ababbf2`**；75 Python tests OK（7 skipped）；`sm8750 host test: all checks passed`（`logs/build_tests_rpmh.txt`）。
- 双启动镜像：`build/Darwin-OpenPick-haotian-boot-test.img`，100,663,296 B，sha256 `e8ba3c30fc2704b798b4889a0e05426b4ed42019e2d64e77fce25da911fe32bc`，header v4 `kernel_size=41,810,832`、`ramdisk_size=0`，Android kernel 与 `boot_a` 备份一致；刷入 `boot_a` 后正常开机仍进 Android，recovery 启动走 UEFI。

### 12.4 真机结果与未触发项

- **温 recovery**（Android `adb reboot recovery`，18:49）：`UEFI000001 device`；日志 61 行含 5 条 `RPMh LDO on, resource address 0x40c00/0x41300/0x43000/0x44000/0x43200`、SPMI/M31/QSCRATCH、`USB: on the bus. DSTS 0x820001`、`adb: a computer, version 1000001`（`logs/device_uefi_log_cold1.txt`）。
- **冷 recovery**（用户关机后音量上+电源，18:52）：`UEFI000001 device transport_id:14`，`adb shell info`、Windows PnP 均正常；日志 61 行（`logs/device_uefi_log_cold2.txt`），USB 行与温启动完全一致。
- **无 USB 线冷启动 + 启动后插线**（用户拔线关机 → 音量上+电源 → 25 s 后插线，19:08）：`UEFI000001 device transport_id:16`，Windows PnP OK；日志 64 行（`logs/device_uefi_log_cold3_nocable.txt`），前 52 行与 cold2 一致，未插线阶段多 3 行 `USB: 10 s and no computer. DSTS 0x00000000008e0001`（已强制 session，等待主机），插线后 `adb: a computer, version 1000001`。
- **状态：recovery 启动路径 USB2 + ADB = DEVICE_VERIFIED（`boot_a` 双启动，三条路径：温、冷、无 USB 线冷启动后插线）；RPMh USB LDO 上电 IMPLEMENTED / BUILD_VERIFIED / DEVICE_VERIFIED（命令执行层面）。**
- **未触发**：三次日志仍为 `GDSC was already on`（CFG `0x04070000`）与 repeater `already enabled and OK … 0x8080`——即使完全不插 USB 线冷启动，ABL 在 recovery 启动流程中仍打开了 GDSC 与 repeater，故 GDSC 从关到开、repeater 写/初始化分支在该启动架构下无法真机触发；RPMh LDO 投票的必要性也需 ABL 未开电源的场景进一步验证。CX/MMCX 与互连投票未实现。

---

## 13. TWRP install 适配与诊断模式（2026-12-19 19:22，BUILD_VERIFIED）

### 13.1 install 适配分体 GKI

- `OcRecoveryLib.place_of`：`recovery` 分区头 `kernel_size==0` → 返回 `Place('boot', boot_a, ...)`；`OpenCore.recovery` 的 `target='boot'` 分支备份 `boot_a`、`OcDualLib.compose(OpenPick, stock, OpenDuet)` 生成双启动镜像、写后读回（失败回写）、清 misc 后重启进入 recovery（OpenPick → OpenDuet）。
- 由此 `--install` 套件在该机不再写无效的 `recovery_a`，而是写入 `boot_a`；正常开机 Android、音量上+电源 UEFI。
- 套件：`build/Darwin-OpenCore-TWRP-sm8750-install-boot.zip`（26,771,347 B，sha256 `e26f61c7…`）；诊断版 `...install-diag.zip`（26,771,642 B，sha256 `358c782d…`）。未真机安装。

### 13.2 诊断模式（编译期 `SM8750_USB_DIAG=1`）

- 强制 GDSC 关：若 `CFG_GDSCR.POWER_UP` 已置位，写 `GDSCR.SW_COLLAPSE=1` + 清 `RETAIN_FF`，轮询 `CFG_GDSCR.POWER_DOWN`（≤5 ms），日志 `DIAG forcing USB30 primary GDSC off` / `DIAG USB30 primary GDSC forced off`；随后正常 `sm8750_gdsc_on()` 走 `USB30 primary GDSC on` 分支。
- 强制 repeater 未使能：读 `EN_CTL1`/`STATUS` 后经 SPMI 写 `EN_CTL1=0` 并读回，日志 `DIAG forcing eUSB2 repeater off` / `DIAG eUSB2 repeater forced off`；随后正常 `sm8750_repeater_ensure()` 走 `is not up, initializing it` → 写 `EN_CTL1=0x80`、12 组调优、清 `e8/0xed`、轮询 `RPTR_OK`、读回 → `initialized and OK`。
- 仅诊断构建启用；正常构建预处理器剔除该代码（正常套件 `prebuilt/OpenDuet` 无 DIAG 字符串，sha256 与之前一致 `e034f7da…`；诊断套件 `prebuilt/OpenDuet` sha256 `5734db71…`）。
- 主机 harness 以 `-DSM8750_USB_DIAG=1` 编译通过并验证 diag 日志/分支（all checks passed）；真机安装/启动待 `DEVICE_VERIFICATION.md` §12。
