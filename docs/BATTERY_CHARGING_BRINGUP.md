# BATTERY_CHARGING_BRINGUP — 电池状态与充电 Phase B

> **状态更新（2026-12-27，`16dde6e` / `main`）**：**只读电量计已通过真机验收**——`kernel-0104`（`battery_sm8750=1`）经 QUP1 SE5 读取 TI `BQ27Z561@0x55`（SOC/电压/电流/温度准确，1% 虚报已由复读去抖修复，状态栏与控制中心百分比正常）。**尚未解决**：USB 充电器插拔识别（ADSP `PMIC_RTR_ADSP_APPS` `battmgr`）、充电状态/闪电图标联动、快充/PD 充电控制。以下 A-06 审计正文保留为历史依据，后续充电开发仍须先完成 Android 只读取证，严禁未经核验写 PMIC/充电寄存器。

> 证据：**A-06（审计）**、A-01（视频）。以下历史审计记录于 `kernel-0104` 之前，把「电池状态读取」与「充电控制」严格分开。

## 现有通用代码（上游 hakios-xnu-kernel@f6255b62 + 本仓库补丁；均非 haotian 验证）
- 内核 `drivers/board/battery.c` + `battery_core.h` + `drivers/iokit/BoardBattery.cpp`：面向 feature `battery-uefi`（`drivers/board/board.h:36` `HAKIOS_HAS_BATTERY_UEFI`），只读取 loader 发布的只读缓存页（电压/电流/温度/百分比，含 OCV 回退、平滑、静默判定），并由 `HakiosBatteryReport()` → `HakiosBattery`（`IOPMPowerSource`）呈现给 powerd；`battery_shown=`/`battery_time=` 为测试参数。内核侧不直接访问充电器硬件。
- **loader 侧（实际文件，纠正旧稿的 `drivers/board/charger.c`——该文件不存在）**：
  - `arch/arm64/boot/src/charger.c`（由 `arch/arm64/boot/loader.c:37` include，不单独编译）：UEFI 充电协议只读查询 `charger_poll()`；`charger.c:18-20` 明确 "Read-only status query. No TakeAction call and no charger-limit writes are made here."，只调用固件的 `get_battery_presence` / `get_charger_presence` / `get_battery_voltage` / `get_charging_action`；`charger.c:30` 未使能时直接返回。共享页 `charger_shared` 定义于 `arch/arm64/boot/src/othercore.c:317`。
  - `arch/arm64/boot/src/charger_start.c`（由 `loader.c:46` include）：`charger_start()` 在 `charger_start.c:9` 检查 `!PLAT->uefi_charger` 即返回；否则 `LocateProtocol` 找 `QCOM_CHARGER_EX_GUID` / `QCOM_CHARGER_GUID`，`charger_start.c:18-19` 置 `charger_enabled`，随后首次 `charger_poll()` 并打印 `battery: ChargerEx=... QcomCharger=...` / `battery: flags=... SOC=...`。
  - loader 的 `PLAT->uefi_charger` 来自板级 `board.dts` 的 `loader { uefi-charger; }`（模板见 `arch/arm64/boot/dts/_template/board.dts:286` 与 `Documentation/porting.md:191`）。
- `drivers/board/adsp.c` 的 `battmgr=`（QMI 属性号，对齐 Linux `qcom_battmgr.c`，`adsp.c:2669-2716` 注释与常量）：另一条经 ADSP GLINK（`PMIC_RTR_ADSP_APPS` 通道）只读查询电池/充电器状态的路径，仅 `adsp=1` 且 DSP 起来后才运行。

## 实际使能门控（全部为 AND 关系；缺一即静默不生效）
1. **feature `battery-uefi`**：`board.dts` 的 `features` 必须含 `battery-uefi`（`battery.c:471` 检查 `HAKIOS_HAS_BATTERY_UEFI`，否则直接 return）。haotian `board.dts:19` 的 features 只有 `buttons-pmic`、`cpufreq-scmi`、`touch-synaptics`、`bluetooth-wcn-uart`，**没有** `battery-uefi`。
2. **loader `uefi-charger`**：`board.dts` 的 `loader { }` 必须写 `uefi-charger;`（生成 `PLAT->uefi_charger`）；否则 `charger_start.c:9` 直接返回，loader 从不询问固件。haotian `board.dts:117-119` 的 `loader { }` 只有 `fb-base`，**没有** `uefi-charger`。
3. **boot-arg `battery=1`**：`arch/arm64/boot/src/run.c:238` 解析出 `battery_requested`；`run.c:260-262` 据此调用 `charger_start()`；`run.c:436-446` 据此把 `battery_shared_pa=0x<地址>` 追加进内核 boot args。内核 `battery.c:472` 同样要求 boot-arg `battery=1`。
4. **内核 `battery_shared_pa`**：`battery.c:474-478` 解析该参数（缺省即打印 `battery: xnuloader did not provide battery_shared_pa` 并返回）；`battery.c:481-485` 校验共享页 magic/version/size，成功才在 `battery.c:487` 打印 `battery: Qualcomm UEFI cache at pa ...; polling every 5 seconds`。
- 结论：haotian 当前 `battery=1` 即使加上，也过不了门控 1、2（缺 feature 与 `uefi-charger`）；仅 `battery=1` 而不带 `battery_shared_pa` 也过不了门控 4。loader 与内核必须成对启用，且当前 boot-args 无 `battery`（A-01）。
- **`adsp=1` 的 battmgr 路径同样不可达**：`hakios_adsp_init()`（`adsp.c:3331-3346`）要求 boot-arg `adsp=1`（或 `adsp_step=N`）且 board 有 `HAKIOS_HAS_ADSP` + `adsp { firmware, memory, memory_size }`，还要求 `soc.dtsi` 提供 `ipc { aoss, ipcc, smem, smem_lock }` 与 `rpmh`。haotian `board.dts` 无 `adsp { }` 且 features 无 `adsp`，`soc.dtsi` 无 `ipc { }`/`lpass { }`/`smem`，故 `adsp=1` 只会得到 `adsp: ... this board's board.dts lists no "adsp"`。另外 haotian 的 Android 究竟走 UEFI charger 还是 ADSP battmgr（`pmic_glink`）本身尚无只读证据。

## haotian 现状与缺口
- 视频 A-01：boot-args **无** `battery`/`adsp=1`/`battmgr`，日志无 `battery:`/`HakiosBattery`/`IOPMPowerSource`；iOS 电池状态显示未验证。
- 未取得本机充电架构只读证据：PMIC（PMK8550/PM8550/PMIH010x）是否含 charger、charger IC 型号（可能 `qcom,pm8550`/`pmih010x`/外部）、Fuel Gauge（PMIC 或 `qcom,qpnp`…）、USB 检测（`pmic eusb2`/`pmic_glink`）、电池包温度（NTC ADC）；以及固件是否带 Qualcomm UEFI charger 协议（否则 `uefi-charger` 无意义）。
- 任何充电控制寄存器写入**未经确认禁止**（任务书红线；H-64 已证 USB2 被 PMIH010x SPMI 中继器阻断）。

## 只读取证清单（下次真机/ADB；全部只读，不采集 IMEI/序列号）
1. Android 电池/电源状态：`dumpsys battery`；`/sys/class/power_supply/*/uevent`（关注 `type/online/voltage_now/current_now/capacity/temp/charge_type/status/health/present` 等字段，逐个 power_supply 节点，如 `battery`、`usb`、`main`、`battery-charger`）；`dumpsys power`。
2. `/proc/device-tree`（或 `/sys/firmware/fdt`）只读查看 charger/fg/pmic 相关节点：`pmic_glink`（`qcom,pmic-glink`/`qcom,glink*`）、`battery-charger`（`qcom,battery-charger`）、`qcom,battery-data`、`qcom,qpnp-*`/`qcom,spmi-*`、`qcom,pmk8550`/`pm8550`/`pmih010x` 的 compatible/reg/interrupts/io-channels；确认是否存在 `qcom,pmic-glink` 及其 `cooling`/`charger` 子节点。
3. 内核/固件日志：`dmesg | grep -i "charger\|fg\|bq\|pmic\|glink\|battery\|qpnp"`（Android 可读时）；`ls /sys/class/power_supply/`。
4. 固件与协议线索：`ls -l /vendor/firmware/`（及 `/vendor/firmware_mnt/image/`）中 battery/charger/fg/pmic/glink 相关固件文件清单；`/vendor/etc/` 下 charger/battery 配置；`getprop | grep -i "charger\|battery\|pmic"`。若后续构建带 `uefi-charger` 的 loader，仅在日志中记录 `battery: ChargerEx=... QcomCharger=...` 是否找到协议（不写寄存器）。
5. 不读取/不记录 IMEI、序列号等唯一标识；若 `dumpsys battery` 输出含 `Serial number` 字段，仅记录"有该字段/已忽略"，不抄录其值。
6. 确认器件与总线（SPMI/I2C/ADSP GLINK）与寄存地图；核对 PMIC owner（SPMI 通道 owner 必须为 APSS）。
7. 确认充电使能路径与保护（JEITA、温度、电压/电流上限）由谁负责（固件或 OS）。

## 安全边界
- 只做只读状态查询；**禁止** charger/PMIC 寄存器写入、充电使能、电流/电压上限设置、TakeAction、SPMI/I2C 写入及其它不可逆操作，除非有本机证据并单独评审。
- `battery-uefi` 路径保持只读：loader `charger_poll()` 只调固件 get 接口（`charger.c:38-53`），内核只消费共享缓存页。
- `adsp=1`/battmgr 路径不得在缺少 haotian `adsp { }`/`ipc { }` 证据时启用；不加载未核实的 ADSP 固件。
- 不采集 IMEI/序列号等无关唯一标识。

## 分步实现与验收
- A. 电池状态（只读）：先完成上方取证，确定本机走 UEFI charger（`battery-uefi` + loader `uefi-charger` + `battery=1`）还是 ADSP battmgr（`adsp=1`）；再只读采样验证（loader 缓存 / battmgr 属性与 Android 同期读数交叉核对）→ `BoardBattery` 注册 `IOPMPowerSource` → iOS 状态栏/设置显示正确，重启保持一致。
- B. 充电：仅当真实 charger 器件/寄存器被证实且安全条件下，逐步使能 USB 输入检测/充电协商/充电电流（先用 Android 同期读数交叉核对），温度保护与拔出恢复。
- 验收：电量准确、插拔识别、充电状态变化、电压电流在安全范围、重启正常、无异常发热。
