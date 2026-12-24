# OpenDuet USB 设备栈（A-14 / `opencore-0008`）

> 状态：**已实现、已编译、主机自测与 CI 通过；H-147 真机只读取证修正 `qcom,param-override-seq` 容量；H-148 首次、H-150 第二次（A-17 修复后）、H-152 第三次（A-19 修复后）真机 RAM 启动，三次主机枚举均 FAIL（屏幕 `USB: STARTED` 但主机侧零新设备到达事件）；H-149 的 PnP 证据经 H-150.4 更正（幻影设备）；H-151 主机侧对照主线定位并修复 `CSftRst` 未清 `RUN_STOP` 导致的 soft-connect 边沿缺失（A-19），H-152 真机证明该修复仍不足以解决枚举；USB 枚举与缓存取回仍未验收（下一条真机证据从 H-153 起）。**
> 背景：A-13.8 的 haotian 缓存取回卡在「OpenDuet 没有 USB 栈」（H-48/H-62/H-64、D-02）；用户明确要求「把 USB 修复了」，
> 本轮按主线 Linux 驱动与 K90 裸机 SPMI 先例，在 `upstream/bootloader/Platform/OpenDuet` 实现了 USB2 设备模式全链路，
> 替代 D-02 的「停研」决定（见 `DECISIONS.md` D-26）。

## 1. 改动文件

| 文件 | 作用 |
|---|---|
| `Platform/OpenDuet/DuetUsbHw.c`（新，`#include` 入 `OpenDuet.c`） | 硬件链路：SPMI v7 读写 → PMIC eUSB2 中继器 → M31 eUSB2 PHY → DWC3 核心复位/设备模式/事件环；DTB 配置结构 `usb_hw` 与属性名匹配辅助 |
| `Platform/OpenDuet/DuetUsbGadget.c`（新） | DWC3 设备模式 gadget（EP0 控制传输状态机 + bulk OUT 0x01 / IN 0x81）与 HakiOS `usb_device_protocol` 实现（`start_ex/send/handle_event/allocate_transfer_buffer/...`）及协议发布 |
| `Platform/OpenDuet/OpenDuet.c` | `read_tree` 解析 `snps,dwc3`、`*-m31-eusb2-phy`、`*-eusb2-repeater` 节点与 `qcom,tune-*`/`qcom,squelch-detector-bp`/`qcom,param-override-seq`；新增 UEFI 协议注册表（`publish_protocol`、`bs_install_protocol_interface`、`bs_locate_protocol`）；启动 loader 前 `usb_duet_register()` |
| `patches/opencore-0008-opendu-usb-device-stack.patch` | 上述改动的顺序补丁（`opencore-0001..0008`，共 8 个 OpenCore 补丁） |
| `tools/duet_usb_selftest.c` + `scripts/test-duet-usb.sh` | 无硬件主机自测：模拟 DWC3 控制器，驱动真实 `DuetUsbGadget.c` 完成枚举、控制传输、bulk 收发、STALL、reset/disconnect |
| `tools/duet_usb_hw_selftest.c` + `scripts/test-duet-usb-hw.sh` | 无硬件主机自测：稀疏 SPMI v7 仲裁器模型驱动真实 `DuetUsbHw.c`，校验 haotian 12 对 `qcom,param-override-seq` 全量写入（H-147 / A-15） |
| `scripts/verify-build-gates.sh` / `.github/workflows/check.yml` | 新源码/补丁/自测步骤的静态门禁与 CI 执行 |

**安全边界**：除 USB 链路自身外只写两个时钟/复位位（主线上电必需）：`tcsrcc` 的 `TCSR_USB2_CLKREF_EN`（`0x0f204008+0x2000` bit0）与 `gcc` 的 `GCC_QUSB2PHY_PRIM_BCR`（`0x00100000+0x12000` bit0，读改写）；PMIC 只写 `PMIH010x` 的 eUSB2 中继器外设（外设 `0xfd00`，寄存器 `0x46/0x50..0x5b/0xe8/0xed/0x08`）。不触碰其它 PMIC 寄存器、GPIO、闪存/分区，不启用 `ufs_write`；仍只支持 RAM `fastboot boot`。

## 2. 硬件链路与寄存器依据

| 环节 | 地址 / 资源 | 依据 | 实现 |
|---|---|---|---|
| SPMI v7 仲裁器 | `core=0x0c400000`、`cnfg=0x0c42d000`、`obsrvr=0x0c440000`、`chnls=0x0c500000`，EE=0 | 真机 H-88/H-95（v7，896 通道）；内核 `drivers/board/spmi.h`；K90 loader `spmi_obsrv_read` / `loader_spmi_reboot_private.h` 写通道 `0x0c500000+0x1000*n` | 按 `core+0x2000+4n` 的 `ppid=(map>>8)&0xfff` 找 `0x7fd`（slave 7，外设 `0xfd`）且 `cnfg+4n & 7 == 0` 的通道；读：`obsrvr+0x20n`，`cmd=(13<<27)|(reg<<4)`，状态 `+0x08` DONE bit0 / 错误 bit1..3，数据 `+0x18`；写：`chnls+0x1000n`，数据 `+0x10`，`cmd=(reg<<4)`（extended write long），状态 `+0x08` |
| PMIC eUSB2 中继器 | `pmih010x@7/eusb2-repeater@fd00`（`qcom,pmic-eusb2-repeater`），外设 `0xfd00` | H-64；主线 `drivers/phy/qualcomm/phy-qcom-eusb2-repeater.c`；厂商 `drivers/usb/repeater/repeater-qti-pmic-eusb2.c`；haotian 主线化 DTS `sm8750-xiaomi-haotian.dts` | 写 `EN_CTL1(0x46)=0x80`；默认表 `IUSB2(0x51)=8, SQUELCH_U(0x54)=3, PREEM(0x57)=5`；若 DT 有 `qcom,param-override-seq` 按 `(value, reg)` 对写入；主线 DT 属性 `qcom,tune-usb2-preem/amplitude/disc-thres`、`qcom,tune-res-fsdif`、`qcom,squelch-detector-bp`（`-6000..1000` 映射 0..7）覆盖；无任何调参时用 haotian 实测值 `preem=3, amplitude=0xa, squelch=-2000(idx 4)`；设备模式清 `FORCE_EN_5(0xe8)=0`、`FORCE_VAL_5(0xed)=0`；轮询 `RPTR_STATUS(0x08)` bit7 `RPTR_OK`（5 × 20 ms） |
| M31 eUSB2 PHY | `hsphy@88e3000`（`qcom,usb-m31-eusb2-phy` / `qcom,sm8750-m31-eusb2-phy`）；`tcsr_clkref=0x0f206008`；`gcc_bcr=0x00112000` | H-64；主线 `drivers/phy/qualcomm/phy-qcom-m31-eusb2.c`；`tcsrcc-sm8750.c`（enable_reg `0x2000` bit0，tcsrcc reg `0x0f204008`）；`gcc-sm8750.c`（`GCC_QUSB2PHY_PRIM_BCR=0x12000`） | 使能 clkref；PHY 复位 assert 5 µs → 释放；按主线顺序 setup（`0x94 bit1`、`0x50 bit1`、`0x54 bit0`、`0x154 bit0=0`、`0xb8 bit0`、`0x54 FSEL=6(38.4 MHz)`）→ override（`0x16c bits3:2=0`、`0x17c bits3:0=7`、`0x168 bits2:0=0`、`0x15c bits1:0=0`）→ reset 序（`0x64 bit3=1,bit2=1`、`0x3c bit0=1`、`0x54 bit1=1,bit2=0`、`0x50 bit1=0`、`0x64 bit3=0`、`0x94 bit1=0`）；每次读改写并回读校验 |
| DWC3 控制器 | `dwc3@a600000`（`snps,dwc3`，`0x0A600000+0xD93C`） | H-51/H-55（寄存器存活、软复位/事件环/EP0 配置可行）；U-Boot/Linux `drivers/usb/dwc3/{core,gadget,ep0}.c` 与 `core.h`；归档 `patches/archived-experiments/opencore-0004-...patch` 的寄存器偏移 | 20 ms 软复位超时；`GCTL` 置 `PRTCAPDIR=device(2)` + `DSBLCLKGTNG`；`DCFG` 速度=HS(0)、地址 0、清 `LPMCap(bit22)`；`GUSB2PHYCFG0` 清 `SUSPHY(6)/ENBLSLPM(8)`（若软复位清掉 `USBTRDTIM` 则恢复 8-bit 值 9）；`GUSB3PIPECTL0` 清 `SUSPHY(17)`；4 KiB 事件环（对齐 4K，清零并 `dc cvac`）；`DEVTEN=0x0f`（disconnect bit0 / USB reset bit1 / connect done bit2 / link status bit3，按 U-Boot/Linux 位定义，**纠正归档实验里偏移一位的 0x0E**）；EP0 OUT(物理 0)/IN(物理 1) 配置 64 B；`RUN_STOP` 先停 200 ms 再启（H-57 重枚举需要）；不启用 QMP/combo SS PHY，仅 USB2 High-Speed |

## 2.1 真机设备树核对（H-147，只读取证）

设备 `c6968f99`（`haotian` / `2410DPN6CC`，Android 17，内核 `6.6.118-android15-8-gf72a02f47f4b-abogki551678766-4k`），`adb shell id` 为 root（`u:r:ksu:s0`）。真机 `/sys/firmware/devicetree/base`（= `/proc/device-tree`）、`/proc/iomem`、`/sys/bus/spmi/devices` 与 `getprop` **只读**取值；原始快照 `work/tmp/h147/device-evidence.txt`。**未写任何寄存器、未 flash/erase、未重启、未启动 HakiOS。**

| 项 | 真机实测 | `opencore-0008` 的取值 | 结论 |
|---|---|---|---|
| `/` cells | `#address-cells=2`, `#size-cells=2`；`/soc` 为 `1/1` | `read_tree` 按父节点 cells 解析 `reg` | 一致 |
| DWC3 | `ssusb@a600000`（`qcom,dwc-usb3-msm`，`qcom,use-eusb2-phy`）；子 `dwc3@a600000` compatible `snps,dwc3`，`reg=0x0a600000,0xd93c`，`dr_mode=otg`，`maximum-speed=super-speed-plus`，`snps,usb2-gadget-lpm-disable` / `snps,dis_u2_susphy_quirk` | `dwc3_base=0x0a600000`，`GCTL/DCFG/GUSB2PHYCFG0` 偏移 `0xc110/0xc700/0xc200`，清 LPMCap/SUSPHY | 一致；`/proc/iomem` 的 `0a60c100-0a60d93b` 覆盖 `0xc110` 偏移 |
| M31 eUSB2 PHY | `hsphy@88e3000` compatible `qcom,usb-m31-eusb2-phy`；`reg=0x088e3000,0x29c` + `0x088e2000,0x40` + `0x0c278000,0x4`（`eusb2_phy_base` / `eud_enable_reg` / `eud_detect_reg`）；`usb-repeater` phandle `0x68f` | `hsphy_base=0x088e3000` | 一致；`iomem` 三段同名映射逐字节吻合 |
| SPMI 总线 | `qcom,spmi@c42d000`（`qcom,spmi-pmic-arb`），`qcom,ee=0`，`qcom,channel=0`，`#address-cells=2/#size-cells=0`；`reg` = `cnfg 0x0c42d000/0x4000`、`core 0x0c400000/0x3000`、`chnls 0x0c500000/0x04000000`、`obsrvr 0x0c440000/0x80000`、`intr 0x0c4c0000/0x10000` | 四组固定基址与 `USB_SPMI_EE=0` | 一致；`iomem` 有 `0c42d000-0c430fff : spmi-0 cnfg` 与 `0c4c0000-0c4cffff : spmi-0 intr` |
| PMIC / repeater | `qcom,pmih010x@7`（`qcom,spmi-pmic`，`#address-cells=1/#size-cells=0`，`reg` 首格 `7`）→ `eusb2-repeater@fd00`（`qcom,pmic-eusb2-repeater`，`reg=0xfd00`，phandle `0x68f`） | `repeater_slave=7`（父节点 reg 首格）、`repeater_base=0xfd00`、`ppid=0x7fd` | 一致；`/sys/bus/spmi/devices` 有 `0-07` / `1-07` |
| 调参属性 | `qcom,param-override-seq` **96 B = 24 u32 = 12 对**，寄存器 `0x50..0x5b`；`qcom,host-param-override-seq` 同为 96 B；**无** `qcom,tune-*` / `qcom,squelch-detector-bp` | 原实现 `overrides[16]` 只装得下约 7–8 对 | **不一致 → H-147 发现缺陷，A-15 修复**（见下） |
| 时钟/复位 | `tcsrcc` = `clock-controller@f204008` (`0x0f204008`+`0x3004`)；`gcc` = `clock-controller@100000` (`0x00100000`)，`iomem` 显示 `00100000-002f41ff` | `TCSR_USB2_CLKREF_EN = 0x0f204008+0x2000 = 0x0f206008` bit0；`GCC_QUSB2PHY_PRIM_BCR = 0x00100000+0x12000 = 0x00112000` bit0 | 与主线 `tcsrcc-sm8750.c`（`enable_reg=0x2000`）、`gcc-sm8750.c`（`[GCC_QUSB2PHY_PRIM_BCR] = { 0x12000 }`）一致 |

厂商 `repeater-qti-pmic-eusb2.c` 的 `eusb2_repeater_update_seq()` 为 `eusb2_repeater_reg_write(er, seq[i+1], seq[i])`，即 **`(value, register)`** 顺序；真机序列展开为 `0x50=0x00, 0x51=0x0e, 0x52=0x05, 0x53=0x07, 0x54=0x03, 0x55=0x03, 0x56=0x00, 0x57=0x06, 0x58=0x02, 0x59=0x03, 0x5a=0x01, 0x5b=0x02`。主线 `phy-qcom-eusb2-repeater.c` 的 `0x08/0x46/0x50..0x59` 定义也与实现一致。平台驱动列表含 `eusb2-repeater`、`msm_m31_eusb2_phy`、`msm-dwc3`、`dwc3-qcom`，印证 eUSB2 链路假设。

**修复（A-15）**：`DuetUsbHw.c` 增 `#define USB_OVERRIDE_MAX 32` + 编译期容量断言，`read_tree` 与 `usb_repeater_init` 的循环上限同步改为 `USB_OVERRIDE_MAX`；新增硬件层主机自测（12 对全写），负例（截断到 16 u32）实测恰好漏掉 `0x58..0x5b` 并报 FAIL。

## 3. 协议与设备状态机

- 发布 GUID `HAKIOS_USB_DEVICE_GUID`（`{0x0ebd8a1f,0x88b5,0x4b1e,{0xa6,0x59,0x8d,0x79,0xf2,0x94,0x2b,0x31}}`），供 loader `src/usb.c` 的 `locate_protocol` 找到；结构布局与 `arch/arm64/boot/efi.h` 一致（`revision/start/send/handle_event/allocate/free/stop/abort_xfer/set_endpoint_stall_state/start_ex`）。
- **端点**：物理 0 = EP0 OUT、1 = EP0 IN、2 = bulk OUT（地址 0x01）、3 = bulk IN（地址 0x81）；每个端点 1 个 TRB（无链），所有传输前 `dc cvac`、控制器写回后 `dc ivac`（H-59）。
- **控制请求**：`GET_DESCRIPTOR`（Device：改写 `bcdUSB=0x0200`、`bMaxPacketSize0=64`；Configuration/Other-speed、String、Device Qualifier）、`SET_ADDRESS`（写 `DCFG`）、`SET/GET_CONFIGURATION`（1=使能 bulk 端点并投递 `Connected`；0=关闭并投递 `Disconnected`）、`SET/GET_INTERFACE`、`GET_STATUS`（device/interface/endpoint halt）、`SET/CLEAR_FEATURE`（endpoint HALT → `SETSTALL/CLEARSTALL`；device remote wakeup 接受）；不支持的标准/厂商请求 `SETSTALL(ep0)` 并重装 setup TRB。
- **控制阶段**：setup TRB（`CONTROL_SETUP`）→ 3 阶段 IN 数据即时启动（`CONTROL_DATA`）→ 数据完成后等 `XferNotReady(CONTROL_STATUS)` 启动 `STATUS3`；无数据请求直接等 `XferNotReady(CONTROL_STATUS)` 启动 `STATUS2`；状态完成重装 setup TRB。
- **批量端点**：`send()` 排队（OUT 自动向上取整到 512 字节整包，完成事件回报 `min(实际, 请求)` 字节并拷回用户缓冲；IN 原样长度）；`XferNotReady` 触发 `STARTTRANSFER`，若 `XferNotReady` 先到则 `pending_nrdy` 让下一次 `send()` 立即启动；完成投递 `TransferNotification`（端点地址 0x01/0x81、状态、字节数、缓冲指针）。
- **总线事件**：Disconnect → 已配置则 `bulk_disable` + `Disconnected`；USB Reset → 清地址、关 bulk、若 EP0 在数据/状态阶段则 `ENDTRANSFER` 并重装 setup TRB、否则保持已装备的 setup TRB；Connect Done → 按 64 字节重发 EP0 `SETEPCONFIG`。
- **缓冲**：`allocate_transfer_buffer` 用 `bs_allocate_pages` 优先 `AllocateMaxAddress < 4 GiB`（失败再 Any），`room = roundup(size,4K)+4K`（loader 的 2×1 MiB rx/tx）；`free_transfer_buffer` 释放。
- **DTB 配置与回退**：`read_tree` 按 `compatible` 捕获 `snps,dwc3`（base/size）、`*-m31-eusb2-phy`（base）、`*-eusb2-repeater`（`reg` 首格=外设基址，父节点 `reg` 首格=SPMI slave；SPMI 总线 `#address-cells=2`、PMIC 节点 `#address-cells=1` 均按首格处理）。SPMI 四组基址为 haotian 固定值（H-88）；无 `snps,dwc3` 节点（QEMU）时 `usb_hw_start` 返回 stage 1，不影响正常有 payload 的启动链。

## 4. 失败阶段码（真机上 loader 屏幕直接可见）

`start_ex` 失败时返回 `EFI_ERR(0x100 + stage)`；loader 打印 `usb: start failed 800000000000010<stage>` 然后驻留（`USB recovery unavailable; holding in loader`）：

| stage | 含义 |
|---|---|
| 1 | 设备树没有 `snps,dwc3` 节点（或 DWC3 核心初始化未知错误） |
| 2 | SPMI：仲裁器不是 v7，或找不到 `0x7fd` 且属 EE0 的通道 |
| 3 | 中继器：SPMI 写失败，或 `RPTR_STATUS` bit7 未在 5×20 ms 内置位（可能 PMIC 供电/ABL 状态不同） |
| 4 | M31 PHY 寄存器读回校验失败（时钟/复位或供电未就绪） |
| 5 | DWC3 软复位 20 ms 超时 |
| 6 | EP0 `DEPSTARTCFG/SETEPCONFIG/SETTRANSFRESOURCE` 命令失败 |
| 7 | `RUN_STOP` 后 `DSTS.DEVCTRLHLT` 未清（控制器未进入运行） |

## 5. 已完成的验证（无硬件）

| 项 | 结果 |
|---|---|
| 本机 clang 按 `OcDuetLib.FLAGS` + `-Werror` 编译 `OpenDuet.c` | 通过（0 warning）；本地以 `ld.lld` + `llvm-objcopy` 生成扁平镜像 `ARMd`/`ODCF` 头正确 |
| `bash scripts/test-duet-usb.sh`（本机用 `DUET_USB_WASM=1` + clang wasm32 + node 实跑） | **PASS**：`DEVTEN=0xF`、EP0/EP1 配置参数、GET_DESCRIPTOR(Device/Config/Qualifier/String)、SET_ADDRESS、SET_CONFIGURATION（DEPSTARTCFG param 2、bulk phys2/phys3 type=2 maxp=512 epnum=2/3 fifo=0/1、DALEPENA bits 2/3、Connected 事件）、fastboot 风格 OUT 接收（含 pending XferNotReady 两条路径）、IN 发送、未知请求 STALL+重装 setup、endpoint HALT/GET_STATUS/CLEAR_FEATURE、reset→Disconnected→重枚举→Connected、disconnect→Disconnected、`stop` |
| `scripts/verify-build-gates.sh --static` | PASS（§4b 增 `USB_OVERRIDE_MAX`、容量断言、`test-duet-usb-hw.sh`、`tools/duet_usb_hw_selftest.c` 与补丁内修复的断言） |
| `bash scripts/test-duet-usb-hw.sh`（本机 wasm32 + node；CI 原生 clang） | **PASS**：稀疏 SPMI v7 模型下 `usb_repeater_init()` 写全 12 对 `0x50..0x5b`，`EN_CTL1=0x80`、`RPTR_STATUS=0x80`、设备模式清 `0xe8/0xed`；负例把容量截回 16 u32 时精确 FAIL 4 项 + 「no override pair was dropped」 |
| 真机只读取证（H-147） | **完成**：见 §2.1；确认全部硬件常量与 DTB 解析假设，发现并修复 override 容量缺陷 |
| `scripts/apply-patches.sh --check` | PASS（80 kernel + 8 opencore，`opencore-0008` 在 0007 之后顺序应用且与工作树逐文件一致） |
| QEMU 启动链（CI `kernel` 工作流） | `kernel` run `50244533124`（`d34a06d`）**success**：macOS 重建 `OpenDuet.bin` `77f424d0…`（1,490,944 B）+ QEMU 冒烟 + `--built` 门禁；artifact `17203576552`，本地 `--built work/tmp/h147/art` PASS（见 `EVIDENCE_LEDGER.md` A-15.2） |
| **真机 RAM 启动（H-148，2026-12-18）** | **§6 步骤 2 FAIL（主机枚举）**：`fastboot boot resident.img`（A-15 `OpenDuet.bin 77f424d0…`）后 loader 屏幕实拍显示 `USB: STARTED`，其含义仅为 `HAKIOS_USB_DEVICE_GUID.start_ex` 未返回 `EFI_ERROR`（控制器内部初始化未走到 §4 失败分支），**不检查** `UsbDeviceStateConnected`；`fastboot devices` 连续 60 s 为空，Windows PnP 无 `VID_18D1&PID_D00D`/`xnuloader`，设备停在 loader 屏幕由用户手动重启回 Android。**不记为设备端 PASS**（更正见 `EVIDENCE_LEDGER.md` H-148.7） |
| **A-17 / H-149（2026-12-18，已更正）** | 主机侧 Windows PnP：`fastboot boot` 后 1 s `VID_18D1&PID_D00D` 被意外删除；定位并修复 `usb_dwc3_run()` 在 EP0 setup TRB 之后清 `RUN_STOP` 的缺陷（见 §6.2）。**更正（H-150.4）**：当时把 `VID_0000&PID_0002(设备描述符请求失败)` 当作「本次 D+ 拉起 + GET_DESCRIPTOR 超时」的证据不成立——两条均为 `CM_PROB_PHANTOM` 幻影设备，上次到达为 2026-11 月；本次事件日志无任何新设备到达/枚举事件，「失败点收敛到 EP0」退回未证实 |
| **真机 RAM 启动（H-150，2026-12-18）** | **§6 步骤 2 再次 FAIL（主机枚举）**：A-17 修复后的 `OpenDuet.bin 0f8136e0…` 经新 kernel artifact `17208908005` 重打成 `resident.img 0b89c0bc…`（解包实证见 §6.3）后 `fastboot boot`，60 s `fastboot devices` 全空、`getvar board` 超时、设备管理器无枚举；用户实拍仍为 `USB: STARTED` + `PLATFORM HAOTIAN`（无 `usb: start failed`）。**不记为 USB 通过**，A-17 修复不足以解决枚举 |
| **A-19 / H-151（2026-12-18，未上机）** | 对照主线定位 `CSftRst` 未清 `RUN_STOP` + A-17 移除 EP0 后 stop → `RUN_STOP` 全程为 1、无 0→1 soft-connect 边沿，可解释 H-150 的零主机连接事件；修复 connect 路径并加 2 组负例精确 FAIL（见 §6.4），`--static`/双自测/编译全 PASS |
| **真机 RAM 启动（H-152，2026-12-18）** | **§6 步骤 2 第三次 FAIL（主机枚举）**：A-19 修复后的 `OpenDuet.bin 8f26101e…` 经新 kernel artifact `17212418344` 重打成 `resident.img 9cf8e2b5…`（解包实证见 §6.5）后 `fastboot boot`，60 s `fastboot devices` 全空、`getvar board` 超时；Windows PnP 基线后仅 2 条 ABL 接口意外删除（1010）、`Configuration` 0 事件、**无本次新设备到达事件**；用户实拍仍 `USB: STARTED` / `XNULOADER V3 | UEFI RECOVERY` / `PLATFORM HAOTIAN`。**不记为 USB 通过**，A-19 修复仍不足以解决枚举，未改任何代码/补丁 |
| **未做** | **USB 枚举/主机取回仍未验收**：`stage`/`oem run`/`oem sound`/`get_staged`、`export-haotian-cache.sh`、`cache_dump` 真机运行、真实缓存取回、`--metal 2` 真机均未做。H-147 仅只读取证，H-148/H-150/H-152 共三次 RAM 启动均枚举 FAIL；真机后续日志自 **H-153** 起 |

## 6. 下一次真机验证（仅 RAM，零闪存写入）

1. `fastboot boot` 一个含 `opencore-0008` 的镜像（CI `kernel` 产物 `OpenDuet.bin` 或 `pack-darwin26-boot.sh` 打出的镜像）：
   - 先确认既有能力不回归：能进桌面/触控/蓝牙行为同前（本轮未改内核/loader 代码，只改 OpenDuet + 新增协议发布）。
2. 用 `export-haotian-cache.sh` 或 `--emit-run-files` 生成 `resident.img`：`fastboot boot resident.img` 后 `fastboot devices` 应出现设备（描述符 `xnuloader`）；若失败，拍下 loader 屏幕上的 `usb: start failed 800000000000010N`，按 §4 定位。
3. 成功后 `fastboot getvar board`、`fastboot stage run.payload`、`fastboot oem run`、`fastboot getvar result`、`fastboot oem sound`、`fastboot get_staged cache.outbox` 走完整导出（`docs/A13_HAOTIAN_CACHE_EXPORT.md` §3）。
4. 真机日志/视频从 **H-148** 起记入 `EVIDENCE_LEDGER.md`（H-147 已用于只读取证）。

### 6.1 H-148 实测（2026-12-18，首次上机）

`fastboot boot work/tmp/h147/run/resident.img`（81,920 B，sha256 `df1e25c8…`，内核段解包实证携带 A-15 的
`OpenDuet.bin 77f424d0…` 与 `usb=True` XNUP payload）：`Sending OKAY [0.004s]` / `Booting OKAY [0.159s]`，
随后 60 s 内 `fastboot devices` 始终为空。用户提供的 loader 屏幕实拍
（`work/tmp/h148/usb-started-poco-banner.jpg`，sha256 `77a777fe…`）显示：

```
XNULOADER V3  |  UEFI RECOVERY
CURRENTEL=1 MIDR=514F0014 ... CNTFRQ=19200000
DISPLAY 1440 X 3200 AT FC800000
PLATFORM HAOTIAN
USB: STARTED
```

- `USB: STARTED` = `src/usb.c:96`，打印条件仅为 `USB->start_ex(&set)` 非 `EFI_ERROR` 且两个 transfer
  buffer 分配成功（`:86-96`）。这意味着 §4 的 stage 1..7 初始化**没有返回错误码**——DTB 解析、SPMI v7、
  PMIC eUSB2 repeater 12 对 override、M31 PHY、TCSR/GCC、DWC3 软复位、EP0、`RUN_STOP` 的代码路径走完，
  但 `usb.c:121-123` 的 `usb_connected` 需 `UsbDeviceEventDeviceStateChange` 事件才置位，本轮**无该事件证据**。
  因此这**不是**「链路已通」或「USB 设备栈跑通」的实证；DTB/平台移植的核心证据仍是 H-147 与 `PLATFORM HAOTIAN`。
- 屏幕上的 `OPEN XNU BOOT ENVIRONMENT / POCO X5 PRO` 是 `src/console.c:40` `console_banner()` 的
  **硬编码显示文案**（上游 POCO X5 Pro 5G 首次 bring-up 遗留），与设备树无关；平台实参由
  `loader.c:100` 的 `PLAT->name` 给出，此处为 `HAOTIAN`。该文案应修，但不是 DTB 未移植的证据。
- **§6 步骤 2 判 FAIL**：无 `xnuloader`/`VID_18D1&PID_D00D` 设备，`getvar board` 一直 `< waiting for any
  device >`。`DuetUsbGadget.c:765-777` 的 disconnect→200 ms→reconnect 已执行仍无效。下一步排查方向：
  eUSB2 repeater 电源轨与 `RPTR_STATUS` 上机值（§7）、DWC3 连接/链路状态事件、主机侧重新插拔/驱动匹配。
- 边界：仅 `adb reboot bootloader` + `fastboot boot`，零闪存写入；**设备未自动回 Android**，停在 loader
  屏幕，由用户手动重启恢复（与 `docs/EVIDENCE.md`「挂住、USB 无枚举、需长按电源恢复」那次一致）。

### 6.2 A-17 / H-149 排查（2026-12-18，主机侧取证 + connect 顺序修复）

**证据**：`Microsoft-Windows-Kernel-PnP/Device Management` ID 1010 在 `15:25:31`（`fastboot boot` 后 1 s）
记录 `VID_18D1&PID_D00D` 被「意外删除」；`Get-PnpDevice` 有两条
`未知 USB 设备(设备描述符请求失败)` = `USB\VID_0000&PID_0002\...&8` / `&9`。
`VID_0000&PID_0002` 是 Windows 在**检测到 D+ 上拉但 GET_DESCRIPTOR 超时**时给的占位符，因此：

- ~~排除「D+ 未拉起 / repeater 电源轨 / 物理链路断开」；失败点在 **EP0 控制传输**。~~ **已由 H-150.4 更正**：两条 `VID_0000&PID_0002` 均为 `CM_PROB_PHANTOM` 幻影设备（`LastArrivalDate` 2026/11/19 与 2026/11/18），不是本次上机产生；本次 Windows 事件日志只有 2 条 1010 意外删除（ABL ADB 接口与 fastboot 接口正常消失），**没有任何新设备到达/枚举事件**，故「主机看到连接」与「失败点在 EP0」均退回未证实。本节其余代码审计（H-149.3/4）与 A-17 修复仍成立为真实代码缺陷，但 H-150 真机证明该修复不足以解决枚举。
- 真机 DTB 实证五条 USB supply 全是 **RPMH regulator**（`rsc@16500000/drv@2/rpmh-regulator-*`：
  `vdd18→pm_humu_l15`、`vdd3→pm_humu_l5`、`vdd→pm_v8d_l2`、`vdd_refgen→pm_v8f_l1`、`vdda12→pm_v8g_l3`），
  OpenDuet 无 RPMh 驱动，只能依赖 ABL 保持投票；`gcc_usb30_prim_gdsc`/`gcc_usb3_phy_gdsc` 为 `enabled`。
- 逐项审计 M31 三张序列表、repeater init、DWC3 CSftRst/DCFG/GCTL/DEVTEN/事件环/事件位域/
  `STARTTRANSFER` 参数顺序，**与主线 Linux、U-Boot、vendor 全部对齐**，无「写错寄存器」型缺陷。

**修复**：`start_ex` 顺序为 `usb_hw_start()` → `usb_dwc3_ep0_init()`（装备 EP0 setup TRB）→ `usb_dwc3_run()`。
旧 `usb_dwc3_run()` 在 EP0 之后清 `RUN_STOP` 停控制器、静默 200 ms 再起，未按 databook 先发
`DEPENDXFER`，把已装备的 setup TRB 卡死；主线 `dwc3_gadget_soft_connect()` 是
CSftRst → event buffers → gadget start → `run_stop(true)`，从不中途 stop。现把 200 ms 静默移到
`usb_dwc3_core_init()` 的 CSftRst 之后，`usb_dwc3_run()` 只使能事件并起控制器。
`duet_usb_selftest.c` 新增 `RUN_STOP not cleared after EP0 setup TRB (H-149)` 断言，负例精确 FAIL。

**未验收（本轮）**：A-17 修复仅主机/CI 验证。**已于 H-150 上机，结果 FAIL**（见 §6.3）。

### 6.3 H-150 实测（2026-12-18，A-17 修复后第二次真机 RAM 启动）

新 `kernel` run `50255365680` / artifact `17208908005` 给出 `OpenDuet.bin 0f8136e0…`（与 A-15 `77f424d0…` 差 4,088 B）。
本机重打 `resident.img 0b89c0bc…`（81,920 B）：v4 `kernel_size=71,481`，gzip 解压 1,583,712 B =
`configure(OpenDuet.bin)` 1,490,944 B + `usb=True` XNUP payload 92,768 B，配置块仅 19 字节差异、后缀逐字节等于重建值，
**实证携带 A-17 修复后的 OpenDuet**。CI pack `50258075522` success（provenance `17209545691`）；
本机 `boot.img bb8b3a51…` 的 `verify`/`--pack`/`sha256sum -c` 全 PASS。

`adb reboot bootloader` → 6 s 后 `fastboot boot`：`Sending OKAY [0.004s]` / `Booting OKAY [0.157s]`；
**60 s 轮询 `fastboot devices` 全空**、`getvar board` 超时、`adb devices` 空、设备管理器无枚举（用户确认）。
用户屏幕实拍（`work/tmp/a17/device/usb-started-no-enum.jpg`，sha256 `a6a5da72…`）仍显示
`USB: STARTED` / `PLATFORM HAOTIAN` / `WATCHDOG: ...`，无 `usb: start failed 800000000000010N`；
该打印只说明 `start_ex` 未返回 `EFI_ERROR`，**不产生主机枚举证据**。

**主机侧新证据（推翻 H-149.1 的收敛）**：`VID_0000&PID_0002\...&8/&9` 是 `CM_PROB_PHANTOM` 幻影设备，
上次到达分别为 2026/11/19、2026/11/18；`VID_18D1&PID_D00D\...&9` 的 `LastArrival=16:36:50`/
`LastRemoval=16:36:51` 只是 ABL fastboot 接口在 `fastboot boot` 后正常消失。本次
`Kernel-PnP/Device Management` 仅 2 条 1010 意外删除、`Configuration`/`DeviceInstall` 均 0 事件、
`Status=OK` 的 USB 设备中无 `xnuloader`/`VID_18D1&PID_D00D`。**没有任何新设备到达/枚举事件** →
「D+ 已拉起、GET_DESCRIPTOR 超时、失败点在 EP0」退回未证实。

**判读结论**：§6 步骤 2 第二次 **FAIL**；A-17 修复保留（对照主线的真实缺陷）但**不足以**解决枚举。
下一步回到「主机侧是否检测到总线连接/D+ 上拉」：核对 `DCTL.RUN_STOP` 置位后是否真正 soft-connect
（主线 `__dwc3_gadget_start` 的 `DCTL`/`DCFG`/`DALEPENA`/`DEPSTARTCFG` 与 `Connected` 事件）、
eUSB2 repeater 的 D+ 上拉与 `RPTR_STATUS` 上机值、ABL 交出 PHY/repeater 时的状态保留，
并在 Windows 开 `Kernel-PnP/Configuration` 与 USB 端口连接事件日志取证。**本轮未定位根因、未改任何代码/补丁**。

**边界/恢复**：仅 RAM `fastboot boot`，零闪存写入；`timeout 5 fastboot reboot` 因无枚举设备未生效，
需用户长按电源 10 s+ 手动重启回 Android。

### 6.4 H-151 / A-19（2026-12-18，主机侧排查：找回 soft-connect 边沿，未上机）

H-150 把判据回退到「主机侧是否检测到总线连接/D+ 上拉」后，逐项对照 Linux `drivers/usb/dwc3` 与 U-Boot 副本，
找到能解释「零新设备到达事件」的确定性缺陷：

- 主线 `dwc3_core_soft_reset()`：同一笔 DCTL 写里 `CSftRst=1` **且** `RUN_STOP=0`（并经
  `dwc3_gadget_dctl_write_safe()` 清 `ULSTCHNGREQ_MASK`）；`dwc3_gadget_run_stop(is_on=true)` 随后置 `RUN_STOP`
  （1.94a+ 先清 `KEEP_CONNECT`），产生 **0→1 soft-connect 边沿**。
- 旧 `usb_dwc3_core_init()` 只置 `CSftRst`、**保留 ABL fastboot 的 `RUN_STOP=1`**；A-17 又移除了 EP0 之后的
  stop/静默/重新 run，于是 `usb_dwc3_run()` 的 `|= RUN_STOP` 是空操作，`DSTS.DEVCTRLHLT` 本就为 0、循环立刻成功
  → 屏幕 `USB: STARTED`，但控制器从未 soft-connect、D+ 上拉从未拉起。**与 H-150.4 的主机侧零事件吻合**。

**修复**（`opencore-0008`）：CSftRst 写同时清 `RUN_STOP`/`ULSTCHNGREQ`，轮询按 1.90a+ 改 20 ms × 10；
`usb_dwc3_run()` 追加清 `KEEP_CONNECT`。H-149 的 EP0 顺序修复保留。

**验证**：gadget/硬件两个 wasm 自测 PASS（硬件自测首次真正驱动 `usb_hw_start()` 并建模 DWC3 寄存器文件）；
负例把旧代码塞回精确 FAIL `CSftRst clears RUN_STOP left set by ABL (H-151)` 与
`KEEP_CONNECT cleared on gadget start (H-151)`；`--static`（§4b 新增 5 条）、`apply-patches --check` 88、
`numbering` 88、`pack_record.py selftest` 30/30、`OcDuetLib.build` 1,490,944 B / 0 warning 全 PASS。

**边界/下一步**：本轮未上机、未改设备状态、未 flash，`OpenDuet.bin` 已变但**不记为枚举验收**。
下一次需新 kernel artifact → 重打 `resident.img` → 按 B.2 上机；判读 `fastboot devices` 是否出现 `xnuloader`
、Windows 是否出现**本次新设备到达事件**（禁用幻影设备当证据）；仍无到达事件则查 `DCTL`/`DSTS` 实机值与
eUSB2 repeater 的 `RPTR_STATUS`/D+ 上拉。

### 6.5 H-152 实测（2026-12-18，A-19 修复后第三次真机 RAM 启动）

新 `kernel` run `50265933096` / artifact `17212418344` 给出 `OpenDuet.bin 8f26101e…`
（与上一轮上机的 A-17 `0f8136e0…` 差 4,012 B，即 A-19 修复）。CI pack `50267605069` success。
本机重打 `resident.img 9cf8e2b5…`（81,920 B）：v4 `kernel_size=71,503`，gzip 解压 1,583,712 B =
`configure(OpenDuet.bin)` 1,490,944 B + `usb=True` XNUP payload 92,768 B，配置块仅 19 字节差异、
后缀逐字节等于重建值，**实证携带 A-19 修复后的 OpenDuet 且不同于 H-150 的镜像**；
本机 `boot.img d2977845…` 的 `verify`/`--pack`/`sha256sum -c` 全 PASS。

`adb reboot bootloader` → 6 s 后 `fastboot boot`：`Sending OKAY [0.004s]` / `Booting OKAY [0.156s]`
（09:37:15Z）；**60 s 轮询 `fastboot devices` 全空**、`getvar board` 超时、`adb devices` 空。
用户屏幕实拍（`work/tmp/a20/device/usb-started-no-enum.jpg`，sha256 `b88b85bf…`，143,984 B）仍显示
`USB: STARTED` / `XNULOADER V3 | UEFI RECOVERY` / `PLATFORM HAOTIAN` / `POCO X5 PRO` / `WATCHDOG: ... SINCE_PET=1221`，
无 `usb: start failed 800000000000010N`。**`XNULOADER V3 | UEFI RECOVERY` 只是 loader 的标语文本，
不是设备管理器里的 `xnuloader` USB 设备**（H-148.7 的口径不变）。

**主机侧判读点（H-150.4 方法复用）**：上机前基线 17:29:53 local，`Kernel-PnP/Device Management`
与 `Configuration` 近 5 分钟均 0 事件；基线后 `Device Management` 仅 2 条 1010 意外删除
（`17:37:08 VID_18D1&PID_4E11` ADB 接口、`17:37:16 VID_18D1&PID_D00D` ABL fastboot 接口），
`Configuration` 0 事件；`VID_0000&PID_0002` 两条幻影设备 `LastArrivalDate` 仍为 2026/11/19 与
2026/11/18（未变），`VID_18D1&PID_D00D\...&9` 的 `LastArrival=17:37:15`/`LastRemoval=17:37:16`
恰为 `fastboot boot` 瞬间 ABL 接口消失。`Status=OK` 的 USB 设备中无 `xnuloader`。
**仍无任何本次新设备到达/枚举事件** → A-19 找回的 0→1 soft-connect 边沿**未**换来主机可见的连接。

**判读结论**：§6 步骤 2 第三次 **FAIL**；A-19 修复保留（对照主线的真实缺陷）但真机证明
**仍不足以**解决枚举。三次不同 `OpenDuet.bin` 下均「屏幕 `USB: STARTED` + 主机零到达事件」，
把疑点从 gadget 层顺序缺陷推向**设备侧连接态本身**，但 `RUN_STOP` 之后的 `DCTL`/`DSTS` 实机值、
eUSB2 repeater `RPTR_STATUS` 与 D+ 上拉、ABL 交出 PHY/repeater 时的状态保留均无实机取值，
**本轮不新增收敛型结论、未改任何代码/补丁**。下一步应取得这些实机值（例如 OpenDuet 屏幕可见的
诊断打印，不写闪存）或更底层的 USB 端口连接事件，再动代码。

**边界/恢复**：仅 RAM `fastboot boot`，零闪存写入；`timeout 5 fastboot reboot` 因无枚举设备未生效，
需用户长按电源 10 s+ 手动重启回 Android。

## 7. 已知限制

- 仅 USB2 High-Speed（480 Mbps）：未上电 QMP/combo SS PHY、`X` 不支持 SuperSpeed/BOS；fastboot 不需要。
- 未做 USB 低功耗（LPM/U1/U2），`DCFG.LPMCap` 清零、`bcdUSB=0x0200`，避免主机侧 L1 休眠导致掉线（参考 U-Boot 胶水注释）。
- 中继器的 `vdd18`/`vdd3`、PHY 的 `vdd`/`vdda12` 按规定为 always-on/ABL 留存，不在 OpenDuet 里通过 RPMh/SPMI 调 LDO；若真机 stage 3/4 报错，先确认 ABL 是否把这些电源轨或 repeater 复位保留下来。
- 未实现 adb、存储/分区栈；OpenDuet 仍只有内存/GOP/文本/时钟/变量 + 本次新增的 USB 设备协议。
- H-147 是在 **Android 侧 root adb** 下读取设备树/iomem/sysfs，不是 HakiOS 下的 USB 栈实测：`/dev/mem` 不存在（`devmem` 不可用），因此未直接读 SPMI 仲裁器通道表或 repeater 寄存器当前值；`ppid=0x7fd` 的通道号、EE 归属与 `RPTR_STATUS` 上机值仍待 HakiOS 首启确认。
