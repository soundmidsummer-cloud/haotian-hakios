# WIFI_BRINGUP — WCN7861 / FastConnect 7900 Wi-Fi（Phase C）

> 证据：**A-07（审计）**。当前状态：**未实现**。

## 已确认的本机硬件（DRIVER_AUDIT / HARDWARE_MATRIX）
- `WCN7861 / Peach v2`（与蓝牙同芯片，蓝牙侧已验收 H-138..H-141）：BT 走 `QUP2 SE6 @0x898000` 8 Mbps，`sleep_clk` PMK8550 GPIO3 (`0x0ba`)、`wcn_sw=gpio18/19`、AOSS QMP `0x0c300000`、8 路 RPMh HPM 已在蓝牙路径实证。
- Wi-Fi 侧：`pcie@1c00000`（`0000:01:00.0`，PCI ID `0x110e`，`wlan_en=gpio16`）。
- 现有 `drivers/board/wifi.c`（4229 行）是**另一套 SoC 的 WCN6750 路径**（WPSS 启动、SMEM/SMP2P/IPCC/AOP 邮箱、`wpss.mdt` 等），**不是** haotian 的 PCIe/MHI 架构；`drivers/iokit/BoardWLAN.cpp` 为通用 IOKit WLAN 骨架。**禁止把 WCN6750 流程套到 WCN7861 PCIe 上**。

## 分阶段任务
| 阶段 | 内容 | 判据 |
|---|---|---|
| 1 硬件枚举 | 只读核对本机 FDT 中 `pcie@1c00000`（RC 寄存器/PHY/时钟/复位/`wlan_en` gpio16）与 Android `lspci`/dmesg | 拿到 RC/PHY 基址与电源/时钟清单 |
| 2 供电/复位/PCIe 链路 | PCIe RC 初始化、PHY、链路训练、枚举 `0x110e` | 读到 vendor/device ID、BAR |
| 3 MHI | MHI 主机接口（WLAN 固件启动通道，与蓝牙 PERI 不同） | MHI 状态寄存器就绪/通道枚举 |
| 4 固件加载 | `bdwlang`/WLAN 固件名按本机 `/odm/firmware`（与已有 `brh*`/`tmel*` 同源清单核对）；校准文件只读核对（不写 NV） | 固件加载成功、WLAN 固件 ready |
| 5 WLAN 固件初始化 | AOSS/QMP/PDC/WLAN PDC（`wlan_pdc s5f` 已在蓝牙路径用过） | 固件返回能力信息 |
| 6 主机数据通道 | ring/CE、Skywalk 对接 | 主机-固件收发通 |
| 7 扫描 | 扫描结果 |
| 8 关联 | WPA2/WPA3 连接 |
| 9 IP/DNS | DHCP/ARP/DNS |
| 10 Safari 联网 | HTTP/HTTPS 页面可开、长稳不崩 |

## 参考
- `iola1999/hackios-xnu-kernel@k90-port`、`wuxianlin/hakios_devices_dodge` 有 WCN7850/Peach 系 MHI/ath12k 经验可**对照方法**，但寄存器/GPIO/供电必须以 haotian 自身 FDT 证据为准（`upstream.lock` 中两参考已锁定，`k90` 分支已前移需注意差异）。

## 验收判据
扫描→连接→获取 IP→Safari 实际联网→重启重连；PCIe 枚举成功/固件启动/图标出现均不算完成。
