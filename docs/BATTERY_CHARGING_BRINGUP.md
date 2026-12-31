# BATTERY_CHARGING_BRINGUP — 电池状态与充电 Phase B

## 主线合并与写入失败处理（2026-12-31）

`kernel-0222` 默认使用 `mca_charge=1`。设置 `mca_charge=0` 可关闭 MCA 充电控制写入，`mca_charge=2` 仅采集快照。这两个模式都不会主动写入充电开关。

- 首次配置、更换充电器类型和切换温区时，驱动按顺序等待每项写入的匹配应答。前六项中任一项发送失败、超时或返回错误，就中止本轮配置，不发送 `en=1`。
- 任何一步失败（包括 `en=1` 未确认）都会请求 `en=0`。在关闭得到确认前，每轮只重试关闭，即使遥测暂时缺失也不会重新启用。关闭确认后，最早在下一轮有效采样时重新检查温区和供电条件，并从头配置。链路中断时无法保证硬件已关闭。
- 合并时在宿主机用 GCC 和 Clang 运行 `scripts/test-sm8750-mca.py`，对七个写入位置分别模拟发送失败、固件拒绝、超时和序号不匹配，并覆盖重配、关闭重试和恢复。
- `kernel-0223-mca-type-recovery.patch` 修复实机观察到的供电类型 `3 ↔ 50` 反复切换导致的连续重配：一旦采到 `type=50` 立即降回 `500/500 mA` 保守档并保持，须连续 15 轮（约 30 s）采到同一已知类型才允许升档；采样失效、过温保持、禁用重试、写失败或拔线均会清零计数（仅拔线 `bus <= 4 V` 退出恢复态），同时遥测接口继续上报原始类型。**已在 `36c8ad5`（481 s 纯 RAM 满电复测）实机验证通过**：3 次偶发 `type=50` 均立即切 `500/500 mA` 并于稳定约 30 s 后平稳恢复 `type=3`，总重配由 `2ae95c1` 的 21 轮（147 次写）降至 7 轮（49 次写，全部 `ok res=0`），电池包温 `20–30°C`。
- `kernel-0225-battery-full-status-consistency.patch` 修复 `36c8ad5` 满电（`SOC=100%`）实测发现的充电图标闪烁：`battery_sm8750.c` 原逻辑在 `SOC=100%` 时，净电流 `> 20 mA` 报 `st=4`（充满），而负载升高使净电流 `<= 20 mA` 且 MCA 仍为 `1..4` 时漏判 `soc >= 100` 反报 `st=1`（充电中），导致 `IsCharging` 随负载波动反复翻转。统一抽出 `bq_charge_status()` 使两条分支在 `SOC=100%` 下保持一致，已纳入 `scripts/test-sm8750-gauge.py`（GCC / Clang 12 项状态用例通过），待真机复测确认。以下低电量净充入数据来自 PR #4 提供的历史记录，低电量场景尚未在合并后复测。

## 5 V DCP 真机记录（2026-12-28）

> **MCA GLINK 写通道与充电使能已通过真机轻载 + iOS 桌面态实测**：`adsp_sm8750.c` 新增 `opcode=2` 写属性，按 charger type / 温区/JEITA 写入 `0x2008 icl`、`0x2005 ichg`、`0x2006 iterm`、`0x2007 vterm`、`0x201c cp`、`0x2019 suspend=0`、`0x2003 en=1`，全部返回 `res=0`。实测 Mac USB（`type=3` DCP，5V）：
> - **p11 轻载**（`init_hold_early=1`）：BQ27Z561 净电流 `-618mA → +1286 → +1245 → +1191mA`，电压 `3442 → 3733mV`，SOC `1% → 4%`，`ext=1 st=1`。
> - **p12 iOS 桌面**（`ANNIBALE_PREWARM_OFF=1`，SpringBoard 启动运行中）：BQ 连续 `+477 → +366 → +323mA` 净充电，`V=3653mV`、`ext=1 st=1`，电池包温约 `32–36°C`（SoC 启动瞬时 70–76°C，未触发 85°C 限频）。
> - **p13 新温区/JEITA 逻辑回归**（最新内核）：`type=1 → type=3` 自动重配，BQ 净充电 **`+1219mA`**，`SOC=5% V=3735mV rem=212mAh`，`ext=1 st=1`。
> - **生产镜像**：`work/debug/full-redwood-boot.img`（AVB，sha256 `cff5d00438e292960c910e76c248724a876fc90b11c5c4238b3cdba29f260f6b`，内核 `68d19cb030dc88ca7ebe76e8a87ad02af81e6d2858140ac5aa5474feab82f45b`），含 `ANNIBALE_PREWARM_OFF=1` + 默认 `mca_charge=1`；校验 PASS 后已 `fastboot flash boot_b` 返回 `OKAY` 并 `fastboot reboot`（整机状态栏/充电图标与长时间老化观察待用户确认）。
> **仍待验证/未做**：PD/QC 高压快充协商（当前仅 5V DCP 1.5A/2A 等固定保守档位，无 9V 快充协议栈）、拔插/过热自动重配长时间老化测试，以及生产镜像刷入后 iOS 桌面实际观察。

> **历史状态（2026-12-27，`16dde6e` / `main`）**：**只读电量计已通过真机验收**——`kernel-0104`（`battery_sm8750=1`）经 QUP1 SE5 读取 TI `BQ27Z561@0x55`（SOC/电压/电流/温度准确，1% 虚报已由复读去抖修复，状态栏与控制中心百分比正常）。

## MCA GLINK 协议与充电控制（2026-12-28 实测）

- **来源**：`work/mca-research/`（由本机 Android DTBO 与 stock `mca_adsp_glink.ko` / `mca_qcom_subpmic_proxy.ko` / `mca_strategy_buckchg.ko` / `mca_buckchg_jeita.ko` 反汇编核对，参考仓库见 `work/mca-research/*.json`；不提交）。核心实现位于 `adsp_sm8750.c`、`battery_sm8750.c`、`haotian_mca.h`（补丁 [`kernel-0222-basic-charging-mca.patch`](../patches/kernel-0222-basic-charging-mca.patch)；两棵源码树同步：`upstream/kernel/drivers/board/` 与 `upstream/xnu-12377-hakios/bsd/dev/board/`）。
- **PMIC_RTR_ADSP_APPS MCA 帧格式（276/280B）**：
  - 请求：`owner=0x800a, type=1, opcode(1=读/2=写), property@0xc, seq@0x10, data@0x14[256]`（总长 276）。
  - 应答：`owner@0, type@4, opcode@8, property@0xc, result@0x10, seq@0x14, data@0x18[256]`（总长 280）；`result=0` 成功。
  - 重要：`mca_adsp_glink` 仅识别 `opcode=2` 的写应答；我方 `a8750_battmgr_input()` 同时解析 `opcode=1/2`，`a8750_mca_write_raw()` 发送 276B 写帧并等待 opcode/property/seq 匹配且 `len>=0x18`。
- **已用属性（stock proxy 映射核对）**：
  - `0x2001 chg_status`（0 inhibit, 1 trickle, 2 precharge, 3 fullon, 4 taper, 5 termination, 6 pause, 7 charging_disabled, 8 invalid）
  - `0x2002 chg_type`、`0x2003 enable_chg`(u8)、`0x2005 ichg`(u32 mA)、`0x2006 iterm`(u32 mA)、`0x2007 vterm`(u32 mV)、`0x2008 input_curr_lmt`(u32 mA)、`0x2009 input_volt_lmt`(u32 mV)、`0x2012 aicl_enable`(u8)、`0x2019 input_suspend`(u8)、`0x201c cp_state`(u8)、`0x2026 pack_vbat`(mV)、`0x2027 pack_ibat`(mA，负=充电)、`0x2029 aicl_status`、`0x202a pack_tbat`(°C)、`0x20002 bus_volt`(µV)。
  - 注意：实测 `0x2005/0x2006` 回读为 `0`、`0x2007` 回读与写入值不一致（MCA 固件语义/只写特性）；充电是否生效应以 BQ27Z561 净电流、电压与 SOC 为准。
- **写入策略（`a8750_mca_apply_charging()`，对齐 DT `mca_strategy_buckchg_class` 保守档）**：
  - `type=1 SDP`: icl 500 / fcc 500；`type=2 CDP`: 900/900；`type=3 DCP`: 1500/2000；`type=5..8 HVDCP`: 1200/1600；`type=10/11 PD/PPS`: 1600/2000；未知：500/500。
  - JEITA/温区：`a8750_temp_zone()` 将 `< -5°C`、`-5–0°C`、`0–5°C`、`5–10°C`、`10–48°C`、`48–55°C`、`>=55°C` 分档；`>=55°C` 或 `<-5°C` 写 `en=0` 禁止充电，降回 `<48°C` 且 `>=-5°C` 自动重配；`48–55°C` 限流（fcc≤2940 / vterm=4060）；`<0°C` 882/4530；`0–5°C` 1176/4530；`5–10°C` 1764/4530；`10–48°C` vterm=4510 / iterm=294。
  - 顺序：`icl` → `ichg` → `iterm` → `vterm` → `cp=0` → `suspend=0` → `en=1`，并打印 `pre/post` 快照及每条 `res`。仅当七项写入都收到匹配的成功应答（`res=0`）时才标记配置成功。驱动在轮询时检查充电器类型和温区变化。
  - 支持 `mca_charge=1`（默认，快照+使能）、`=0`（关闭写入）、`=2`（仅快照）；充电控制依赖 `adsp_sm8750=1` 与 `battmgr`（默认开启）。`battery_sm8750=1` 负责读取 BQ 电量计并上报状态，不能用来关闭 MCA 写入。
- **真机实测（p11-charge，`mca_charge=1 init_hold_early=1 backlight=0`，Mac USB 5V DCP）**：
  - 首次遥测：`en=1, ichg=0, iterm=0, vterm=5200, icl=100, ivl=0, vsysmin=3319, aicl_en=0, suspend=0, cp=0`。
  - `type=1` 首配（icl=500/fcc=500）后仍净放电；类型变为 `type=3` 重配（icl=1500/fcc=2000）后，BQ27Z561 连续读数：`SOC=1% V=3583mV I=+1286mA` → `SOC=2% V=3647mV I=+1256mA` → `SOC=3% V=3706mV I=+1245mA`，MCA `vbat 3558→3733mV, ibat≈-1215~-1294mA`，最高 SoC 温 `41.1°C`（gauge 31.1°C），`MCA link` 映射 `ext=1, mapped_status=1`。
  - 对照历史 p9-07（未写 MCA，墙充 DCP）：BQ `I=-1260~-1682mA`，SOC `6%→4%`，证明写 MCA 是充电生效的关键。
- **真机实测（p12 iOS 桌面态，最新全量内核 + `ANNIBALE_PREWARM_OFF=1`）**：SpringBoard/backboardd/annibalemetal 正常启动，`type=3 tbat=33C icl=1500 fcc=2000` 全部 `res=0`，BQ 连续净充电 `+477 → +366 → +323mA`（`V=3653mV`、`ext=1 st=1`），MCA `ibat=-414/-736mA`（负=充电）；SoC 启动阶段 70–76°C，电池包温 32–36°C。
- **真机实测（p13 新温区逻辑回归）**：首次 `type=1` 500/500，自动切 `type=3` 1500/2000 重配（全部 `res=0`），BQ `-780 → +326 → +1219mA`，`SOC=5% V=3735mV rem=212mAh`，`ext=1 st=1`，`init_hold_early` 正常。
- **历史刷机记录（2026-12-28）**：`work/debug/full-redwood-boot.img`（AVB 100,663,296B，sha256 `cff5d004...`，内嵌 `work/debug/full-redwood.img` sha256 `377bd637...`）经 `fastboot flash boot_b` 刷入 `boot_b`（`OKAY`），`current-slot: b`，刷前 `battery-voltage: 3690mV`，随后 `fastboot reboot`。
- **轻载测试法**：`init_hold_early=1` 使 PID1 完成挂载自检后进入 `usleep` 循环，不执行 `/etc/rc`（不启动 launchd/SpringBoard），但内核线程（ADSP/battmgr/battery）继续运行，配合 `backlight=0` 大幅降低功耗；p9 ADB loader 下仍可用 `adb -s UEFI000001 shell log` 取内核日志，结束用 `shell stop` + `shell fastboot` 回 fastboot。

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
