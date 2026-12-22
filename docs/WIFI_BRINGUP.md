# WIFI_BRINGUP — WCN7861 / FastConnect 7900 Wi-Fi（Phase C）与蓝牙回归说明

## 当前分支的移植进度与复测方法

一份 6831ed9 实机日志中，固件加载后首扫出现 WMI credits 归零，扫描失败并出现 12 次固件重启。另一轮能扫描但连接转圈。未确认这两种现象有同一原因。当前分支保留 e889a39 的两份 credits、关闭 coex 和 250 ms 等待，并参考小米 15 V97i 增加首次扫描的单次延迟重试和超时诊断。详见 [联合验证](DADA_NETWORK.md)。

已有补丁 0089 接入 PCIe、MHI、ath12k、en0 和 Apple80211，0092 解析 iOS 26 的关联请求。0093 和 `tools/ath12k-station.patch` 需要一起构建。新版本优先使用显式 `wifi_mac`，其次使用 loader 提供的 `/chosen/mac-address-wifi0`，最后沿用旧固定地址。更换地址可能影响路由器的白名单和 DHCP 保留地址。

### 构建与两组 RAM 试验

1. 在本分支运行仓库的内核构建流程，按顺序应用至 0094。用 tools/mk-ath12k-haotian.sh 重新生成驱动，和新内核一起链接。仅重新打包旧内核不会带入这些改动。
2. 保留已有设备固件、身份、图形和启动参数。使用 `scripts/pack-darwin26-boot.sh` 时加 `--wifi-stage 4`，等效于原先的 `--extra-args "wifi_sm8750=4"`，二选一。默认仍关闭。0 关闭，1 读取时钟和引脚，2 训练 PCIe 链路，4 启动完整驱动。不要手填 lowdma 地址，loader 负责保留内存。
3. 先用原有硬件封装测试。若仍无租约，在相同热点上仅追加 `wifi_native_tx=1` 到已有的 `--extra-args`，使用相同新内核再进行一次 RAM 启动。此项改用原生 802.11 ToDS 帧和 LLC/SNAP，硬件仍负责加密。两次应看到 `wifi: connected; TX Ethernet` 和 `wifi: connected; TX native`。测试普通 WPA2-Personal/CCMP，不支持仅 WPA3 的热点。保持自动 IP 和 DNS，暂时关闭蜂窝数据以免影响联网判断。
4. 验收需核对地址、子网掩码、网关和 DNS 与路由器相符，实际访问网关、解析域名、用 Safari 加载新 HTTPS 页面，再关闭重开 Wi-Fi、切换热点、重启重连。同步复核蓝牙。不要写入手机分区。

### 日志判读

从启动日志中过滤 `grep -E 'wlan8750:|wifi: (connected|DHCP|associated|key handshake)|net: en0|apple80211: join|failed to transmit'`。分享前隐去网络名称、设备地址等标识。无需提供密码。

| 最后观察到的事件 | 下一步核对 |
|---|---|
| 只有扫描或 `associated` | 检查 `sta_join result`、密钥安装与断开原因。界面图标不能证明握手成功 |
| `sta_join result=0`，没有 `DHCP queued` | 查看 en0 链路事件和 configd 是否开始 DHCP，检查静态配置或缓存租约 |
| `DHCP dropped` 或 `DHCP TX freed without status` | 分别检查主机队列和 ath12k 的发送错误 |
| `DHCP queued DISCOVER` 或 `REQUEST` | 表示进入队列。观察后续 `DHCP TX 802.11 ACK` 或 `no 802.11 ACK`。无线确认只证明链路层确认 |
| 有无线确认但无 `DHCP rx OFFER` 或 `ACK` | 对照路由器 DHCP 日志，区分上行未到服务端、服务端未响应和无线下行未交给 en0 |
| `DHCP rx ACK` | 驱动已交给网络栈，检查实际租约、默认路由和 DNS。续租可以直接从 REQUEST 开始 |

### 主机回归

应用补丁后，内核 `workbench/run.sh` 包括 `apple80211_test join_ios26`、`wifi_sm8750_test dhcp`、`wifi_sm8750_test join` 及原有 station 场景。生成 ath12k 源码后，在 Linux 用 `CC=clang bash scripts/test-wifi-station.sh work/ath12k-build` 运行模拟 AP。测试通过不代表实机获得租约。

---

以下为 0089 之前的历史审计和蓝牙记录，原始计划中的 `wifi_step` 已由上述 `wifi_sm8750` 参数取代。

## 1. 已确认 / 证据分级

### 1.1 蓝牙侧真机实证（H-138..H-141，同一颗芯片）
- 芯片：`WCN7861 / Peach v2 / FastConnect 7900`（Android 实时取证 `0x110e`、`brhbtfw20`，`/dev/ttyHS0`）。H-141 验收：8 Mbps 固件加载 + `post-FW HCI_Reset` + `BD_ADDR 02:87:50:15:00:01` + `BoardBluetooth` 注册服务。
- 同芯片上已实证的资源：BT 走 `QUP2 SE6 uart@898000`（8 Mbps）、`sleep_clk` PMK8550 GPIO3 (`0x0ba`)、`wcn_sw=gpio18/19`、AOSS QMP `0x0c300000`（`wlan_pdc s5f` 4 条消息已在 BT 路径用过）、8 路 RPMh HPM。
- 这些结果证明的是 **BT 路径**；Wi-Fi 路径（PCIe/MHI）的寄存器、时钟、复位、GPIO 必须另行取证。

### 1.2 Wi-Fi 侧（证据分级，勿混用）
- `wlan_en = gpio16`：有 **H-139** 取证背景（H-139 记录提及需补 `WLAN_EN` 时序），但尚未在 haotian 自身 FDT / Android 侧单独闭环 → Phase C 第 1 步复核。
- `pcie@1c00000`（`0000:01:00.0`，PCI ID `0x110e`）：目前**仅见于本仓 `HARDWARE_MATRIX.md` / `DRIVER_AUDIT.md`**（审计汇总），不是本机 FDT/lspci 原始取证 → 必须在 Phase C 第 1 步用本机 `/sys/firmware/fdt` 反编译 + Android `lspci -nn` / dmesg 确认 RC 基址、PHY、时钟、复位、`0x110e` 枚举后方可写进驱动或 `board.dts`。

## 2. 现有代码能做什么、不能做什么（审计纠正）

| 文件 / 资源 | 事实 | 结论 |
|---|---|---|
| `drivers/board/wifi.c`（约 4229 行） | **另一套 SoC 的 WCN6750 / WPSS 路径**（SM7325 风格：WPSS 启动、SMEM/SMP2P/IPCC/AOP 邮箱、`wpss.mdt`、ath11k 步骤等），由 `HAKIOS_HAS_WIFI_WCN6750`（`board.dts` 特性 `wifi-wcn6750`）门控，且依赖 SoC 文件里的 `ipc { }` 节点；本仓 `board.dts`/`soc.dtsi` 两者都没有，入口（`wifi.c:3157`、`wifi.c:4098`）直接拒绝并打印提示 | **从未触碰 haotian 硬件**；**禁止**把 WCN6750/WPSS 流程（或强行补 `wifi-wcn6750`/`ipc{}` 来过门禁）套到 WCN7861 PCIe/MHI 上 |
| `drivers/iokit/BoardWLAN.cpp` | 通用、可发现（discoverable）的 IOKit WLAN 骨架：注册 `IO80211Controller`/`IONetworkInterface`、`wlan` 节点与 `local-mac-address`，供 `wifid`/Settings 发现接口 | 可原样复用，但**不提供**任何硬件 bring-up；没有真实数据通道前只是空壳 |
| `drivers/board/ipa.c` | IPA 4.11 / GSI 2.11：**modem ↔ AP 数据面**（QMAP、GSI ring），启动说明见文件头 | 属于 modem 数据面，**不是 Wi-Fi 数据通道**，不要写进 Wi-Fi 计划 |
| AOSS QMP (`0x0c300000`) | `bt_uart.c` 的 `aoss_qmp_init_wlan_pdc()` 直接映射并发 4 条 `wlan_pdc (s5f)` 消息，**没有共享锁**（`adsp.c`/`mpss.c` 注释提到 QMP 打开「与 Wi-Fi 启动共用同一把锁」，但 `bt_uart.c` 未走该锁） | 若新增 Wi-Fi 侧 QMP 用户（PDC/WLAN 初始化），必须先引入**共同的 QMP 互斥锁**并让 BT/ADSP/modem/Wi-Fi 共用，避免并发写 mailbox |

## 3. 参考实现（只对照方法，不搬寄存器/GPIO）

两套参考端口都针对 **WCN7850 / Peach 系**（PCI `17cb:1107/110e` 类似家族），本仓 `upstream.lock` 已锁定；`k90` 分支已前移，引用时注意差异。

1. **dodge（`wuxianlin/hakios_devices_dodge`）**：在 **loader（UEFI）侧**完成电源轨/时钟/PCIe RC/MHI/固件 bring-up，再通过**带版本号的 handoff（lease）**把已初始化的设备交给内核；内核侧只负责协议栈与 OS 对接。适合「内核早期不方便做的 PCIe/MHI 时序全部前移」。
2. **iola1999 `hackios-xnu-kernel@k90-port`**：在**内核侧**用 PCIe RC + MHI + **ath12k（经 LinuxKPI 编译/桥接）** 完成 bring-up，路径同样经过 `mhi_pcie*.c`、`ath12k` 移植补丁与 `mk-ath12k` 式构建脚本。

> 两种方法都**未**在 haotian 上跑过；选择前先完成第 1 步取证，并评估 `BoardWLAN.cpp` 与所选数据面（ath12k/LinuxKPI 或自写）的接口边界。

### 3.1 参考端口的 WCN7850 (peach) 固件证据路径（**不是** haotian 的结论）
- `/vendor/firmware_mnt/image`：`amss20.bin`、`amss20_peach.bin`、`bdwlan.elf`、`phy_ucode20.elf`、`aux_ucode20.elf`（另有按 board id 命名的 `bdwlan.eNN` / `bdwlan<hi>.e<lo>`、`amss.bin` 等）。
- `/odm/etc/wifi/peach`：`bdwlan_odm.elf`、`regdb_odm.bin`。
- **haotian 必须自行核对**本机 Android 分区（`/vendor/firmware_mnt/image`、`/odm/etc/wifi/...`、`/vendor/etc/wifi/...`）里真实的文件名与目录：WCN7861 的固件命名、ODM 覆盖路径、board id 选择规则可能与 WCN7850 参考不同；未核对前不得写死到代码或 `board.dts`。同样，本仓没有 `bdwlang`、`/odm/firmware` 这类字段/路径的证据（旧版本文的这两处说法已删除）。

## 4. 分阶段任务（Phase C；Wi-Fi 闸门 `wifi_step` 分步）
| 阶段 | 内容 | 判据 |
|---|---|---|
| 1 硬件枚举 | 只读核对本机 FDT（反编译 `/sys/firmware/fdt`）中 PCIe RC 节点（`pcie@1c00000` 目前仅为审计记录，需本机确认基址/PHY/时钟/复位）、`wlan_en` GPIO（`gpio16` 需本机确认）与 Android `lspci -nn`/dmesg（`0x110e`） | 拿到 RC/PHY 基址与电源/时钟/复位/GPIO 清单，全部来自本机取证 |
| 2 供电/复位/PCIe 链路 | 按本机清单做电源轨、复位、PCIe RC + PHY 初始化、链路训练、枚举 `17cb:110e` | 读到 vendor/device ID、BAR |
| 3 MHI | MHI 主机接口（WLAN 固件启动/数据通道，与蓝牙 QUP PERI 不同） | MHI 状态寄存器就绪/通道枚举 |
| 4 固件加载 | 按第 3.1 节**本机核对后**的 Wi-Fi 固件清单加载（amss/phy ucode/aux ucode/board data/regdb 等）；校准/NV 只读，不写 | 固件加载成功、WLAN 固件 ready |
| 5 WLAN 固件初始化 | AOSS/QMP/PDC（`wlan_pdc s5f` 已在 BT 路径用过；**先补共享 QMP 锁**） | 固件返回能力信息 |
| 6 主机数据通道 | ring/CE，对接 `BoardWLAN.cpp`（`wlan` 节点 / `IO80211Controller`）或 LinuxKPI 数据面 | 主机-固件收发通 |
| 7 扫描 | 扫描结果 |
| 8 关联 | WPA2/WPA3 连接 |
| 9 IP/DNS | DHCP/ARP/DNS |
| 10 Safari 联网 | HTTP/HTTPS 页面可开、长稳不崩 |

## 5. 蓝牙回归状态与打包链（2026-12-16 修订）

- **H-141**：真机以**显式** `bt=2 bt_peri=1` 验收；`boot-args.md` 语义：`bt=2` 把控制器交给 Darwin（`BoardBluetooth`），`bt_peri=1` 做 WCN7861 PERI + TME-L + BT 全套固件加载；`bt=0`/缺省为关闭。**本次修订未重跑 H-141，也未有新真机测试。**
- **`scripts/pack-darwin26-boot.sh`**（本次已改）：
  - 默认 `ENABLE_BT=auto`：仅当 `FW_DIR` 非空**且** 其顶层同时存在 5 个固件文件 `brhperifw20.tlv`、`brhperinv20.bin`、`tmel_peach_20.elf`、`brhbtfw20.tlv`、`brhbtnv20.bin` **且** `--extra-args` 中没有 `bt=` 词元时，才在 CMDLINE（`cs35l43` 块之后）追加 `bt=2 bt_peri=1`；否则不追加并打印一行原因（无 `--fw-dir`，或列出缺失的文件名）。
  - `--bt`：强制追加 `bt=2 bt_peri=1`（`--extra-args` 已含 `bt=` 时不动）；若固件不全则打印警告但仍追加（`bt_uart.c` 会报 `PERI fw /fw/... missing` 并中止蓝牙 bring-up）。
  - `--no-bt`：不追加。
  - 语义边界：`--fw-dir` 仍受 H-84 门禁约束（目录内需有 `gen80000_zap.mbn`）；固件路径以 `/fw` 为准（`board.dts bluetooth { }` 未设 `firmware` 属性，`bt_uart.c` 默认目录即 `"fw"`）。
- **`scripts/fetch-ci-and-pack.sh`**（本次已改）：OpenCore 路径不再把 `OC/Firmware/fw-bt` 单独铺到 `root/fw-bt`，而是与本地 `work/fw` 一起**合并进 `root/fw`**（`root/fw` 不存在时创建，`copytree(..., dirs_exist_ok=True)`；两者任一存在都会生成 `/fw`），与 `bt_uart.c` 默认查找目录一致。
- **已知隐患（待真机验证）**：`bt_uart.c` 在 HCI 固件阶段写死本地 BD_ADDR `02:87:50:15:00:01`（`drivers/board/bt_uart.c:1709` 附近，注释为 Locally-administered unicast LE），而 `drivers/iokit/BoardBluetooth.cpp` 发布的是 loader 写入 `/chosen/mac-address-bluetooth0` 的 identity address（`local-mac-address`）。若两者不一致，Darwin 侧看到的控制器地址与 HCI 读回/设置地址可能不符 → 已标记为设备验证项（核对 H-141 日志中的 live BD_ADDR 与 `/chosen` 地址）。

## 6. 验收判据
扫描→连接→获取 IP→Safari 实际联网→重启重连；PCIe 枚举成功/固件启动/图标出现均不算完成。蓝牙侧回归需在新镜像上重验 `post-FW HCI_Reset`、live BD_ADDR 与 `BoardBluetooth` 服务注册（不再以 H-141 旧记录替代）。
