# BATTERY_CHARGING_BRINGUP — 电池状态与充电 Phase B

> 证据：**A-06（审计）**。当前状态：**未实现/未接线**（haotian 无证据）。本文件把「电池状态读取」与「充电控制」严格分开。

## 现有通用代码（上游 hakios-xnu-kernel@f6255b62，非 haotian 验证）
- `drivers/board/battery.c` + `battery_core.h`：面向 feature `battery-uefi`，从驻留 UEFI/loader 的 charger 驱动缓存读电池状态（电压/电流/温度/百分比，含 OCV 修正、平滑、静默判定）；`battery_shown=`/`battery_time=` 测试参数。
- `drivers/board/adsp.c` / `adsp` 的 `battmgr=`（QMI 属性号，Linux `qcom_battmgr.c` 对齐）—— 针对另一套 ADSP GLINK charger。
- `drivers/iokit/BoardBattery.cpp`：`HakiosBattery`（`IOPMPowerSource`），由 `battery.c` 的 `HakiosBatteryReport()` 喂数据，向 powerd 呈现电量/充电/电压/电流/温度/时间。
- `drivers/board/charger.c`?（loader 侧 `arch/arm64/boot/src/charger*.c` 为 UEFI charger 相关，需按本机实际充电架构选定）。

## haotian 现状与缺口
- 视频 A-01：boot-args **无** `battery`/`adsp=1`/`battmgr`，日志无 `battery:`/`HakiosBattery`/`IOPMPowerSource`；iOS 电池状态显示未验证。
- 未取得本机充电架构只读证据：PMIC（PMK8550/PM8550/PMIH010x）是否含 charger、charger IC 型号（可能 `qcom,pm8550`/`pmih010x`/外部）、Fuel Gauge（PMIC 或 `qcom,qpnp`…）、USB 检测（`pmic eusb2`）、电池包温度（NTC ADC）。
- 任何充电控制寄存器写入**未经确认禁止**（任务书红线；H-64 已证 USB2 被 PMIH010x SPMI 中继器阻断）。

## 只读取证清单（下次真机/ADB）
1. Android：`dumpsys battery`、`/sys/class/power_supply/*`（`uevent` 中 `type/online/voltage_now/current_now/capacity/temp/charge_type`）、`dumpsys power`；`/proc/device-tree` 中 charger/fg 节点；`dmesg | grep -i "charger\|fg\|bq\|pmic"`。
2. 确认器件与总线（SPMI/I2C/ADSP GLINK）与寄存地图；核对 PMIC owner（SPMI 通道 owner 必须为 APSS）。
3. 确认充电使能路径与保护（JEITA、温度、电压/电流上限）由谁负责。

## 分步实现与验收
- A. 电池状态：先只读采样电压/电流/温度/百分比 → `BoardBattery` 注册 `IOPMPowerSource` → iOS 状态栏/设置显示正确，重启保持一致。
- B. 充电：仅当真实 charger 器件/寄存器被证实且安全条件下，逐步使能 USB 输入检测/充电协商/充电电流（先用 Android 同期读数交叉核对），温度保护与拔出恢复。
- 验收：电量准确、插拔识别、充电状态变化、电压电流在安全范围、重启正常、无异常发热。
