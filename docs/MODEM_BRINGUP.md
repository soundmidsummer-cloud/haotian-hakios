# MODEM_BRINGUP — 基带 / SIM / 蜂窝（Phase D）

> 证据：**A-08（只读审计，2026-12-16；Round-2 修订）**。当前状态：**未适配 / 未验证**；haotian 无任何基带真机证据（`EVIDENCE_LEDGER.md` 无 `H-*` 基带条目）。
> **红线**：未经明确授权不得写 EFS/NV/IMEI、不得改基带校准、不得刷基带固件或 UFS 分区；先只读分析与安全通信验证。

## 0. 关键结论（先看）

- 上游 `drivers/board/mpss.c`（7203 行）+ `ipa.c`/`qmi.c`/`qrtr_frame.h`/`glink_queue.h`/`smem.h`/`smp2p.h` **不是通用栈**，而是 **SM7325（POCO X5 Pro / redwood）专用**（`mpss.c:2,7116-7122`；`ipa.c:58`；`Documentation/porting.md:394-397`；`features.md:32,45`）。
- 它在 haotian 内核里会被编译（Kconfig default y），但被板级门禁挡住、**完全惰性**：`HAKIOS_HAS_MODEM_SM7325 = 1u << 18`（`board.h:60`），`mpss.c:7162-7165` 在 `soc_override()` 之前直接 return（`drivers.c:139-140`）。haotian `board.dts:19` 的 `features` 只有 `buttons-pmic, cpufreq-scmi, touch-synaptics, bluetooth-wcn-uart`，无该位；`soc.dtsi` 无 `ipc { }`/`smem`；`Documentation/boot-args.md` 里 `modem*`/`soc_*` 参数都先过此门禁，传了也无效。
- **红线风险**：若有人给 haotian 打开 `modem-sm7325` + `modem=1`，`mpss.c` 的 RMTFS 会写回 `modemst1/modemst2/fsc/fsg`（`mpss.c:3761-3771,3811-3813,3327,3736`）。在未获明确授权前禁止启用。
- 参考仓 **iola1999 的 k90-port（K90/annibale，同为 SM8750）已有 SM8750 基带 bring-up 实现**，只作**方法**参考；其 PAS id（4/38）、地址、路径、固件名不得直接套到 haotian。

## 1. 本机已有相邻证据（非基带）
- `smem_region` `0x81D00000` / `0x200000`（`hwlocks = tcsr_mutex 3`）：来自同版 DTBO（`HARDWARE_MATRIX.md:27`，H-88）——**是 SMEM 线索，但不是基带已启动的证据**。
- AOSS QMP `0x0c300000` + IPCC `0x00406000` 已在蓝牙路径真机验证（H-140/H-141，kernel-0033；`bt_uart.c:313,348-349`）。

## 2. 参考方法（只读对照，禁止抄值）
- **k90-port / annibale（SM8750，`annibale_modem.c` / `annibale_modem_boot.inc:871-990`）**：
  - `modem=1` 只读调查（SMEM 分区、固件存在性）；
  - `modem=2` 仅做 `modem_dtb` PAS 鉴权；
  - `modem=3` 全流程：AOSS `"image load_state modem on"` → RPMh 代理投票 → TZ `HYP_ASSIGN` DSM1/2 → PAS 鉴权 `modem_dtb`（pas 38）再 `modem.mdt`（pas 4）→ SMP2P READY → GLINK → QRTR → RMTFS（服务 14，UFS 分区影子读写）→ QMI `UIM 0x0b` / `DMS 0x02` / `NAS 0x03` / `WDS 0x01` / Voice / WMS / PDC。
  - 前置：adreno8 完成、ADSP 已起；固件 `modem.mdt`、`modem_dtb.mdt`、`ipa_fws.mdt` 在 modemfirmware/modem 分区或 `/fw`。
- **dodge（OnePlus 13，SM8750）**：cellular 未完成（`device.conf:25`），soc args 备好 IPA/SMEM/IPCC 地址，注明 DT 的 `remoteproc-mss@04080000`（`"qcom,sun-modem-pas"`）无 `pas-id`。
- **dada（Xiaomi 15，SM8750）**：modem 未开始（README:26）。

## 3. 只读取证清单（下一次 Android 可用时；全部只读，不 `dd`/不写，不采集 IMEI/IMSI/ICCID）

```sh
adb shell su -c 'cat /proc/cmdline'
adb exec-out su -c 'cat /sys/firmware/fdt' > haotian.fdt        # 主机侧 dtc/fdtdump 分析
adb shell su -c 'ls -la /proc/device-tree'
```
- FDT 待确认节点（名称是本机待验证的预期，不是已证实）：`remoteproc-mss@…`（`qcom,sun-modem-pas`）、`qcom,ipa`（`qcom,ipa_fws`、`ipa_smmu_ap/uc` 的 `iommus`）、`qcom,ipcc`、`power-controller@…`（`qcom,aoss-qmp`）、`qcom,tcsr-mutex`、`reserved-memory` 的 `mpss_region`/`smem_region`/`ipa_gsi_region`/`ipa_fw_region`/`qcom,rmtfs_sharedmem`、`qcom,smp2p-modem`、`qcom,glink/modem`、`qcom,msm-imem`、DSM 区、`/soc/qcom,smem`。
- `getprop | grep -iE 'baseband|radio|qmi|sim|slot'`（**不要**采集/打印 IMEI/IMSI/ICCID）。
- `dumpsys telephony.registry`、`dumpsys isub`、`service list | grep -iE 'phone|isub|ims|qti'`。
- `ls -l /dev/rmnet* /dev/ipa* /dev/mhi* /dev/qrtr* /sys/class/net/`；`cat /sys/class/net/rmnet0/operstate`。
- `ls -l /sys/bus/msm_subsys/devices/*/`（`name,state,restart_count,firmware_name`）；`/sys/class/remoteproc/remoteproc*/{name,state,firmware}`；`su -c 'ls /sys/kernel/debug/msm_subsys /sys/kernel/debug/remoteproc'`（debugfs 可能未挂）。
- `mount | grep -i firmware`；`ls -l /vendor/firmware_mnt/image | grep -iE 'modem|ipa|mba|qdsp'`；仅记名称/大小/sha256。
- `ls -l /dev/block/by-name/ | grep -iE 'modem|fsg|fsc|modemst|ipa'`（只列名）。
- `logcat -b radio -d -t 300`；`su -c 'dmesg | grep -iE "mpss|ipa|qrtr|glink|smp2p|remoteproc|subsys"'`。

## 4. 分阶段任务（前置具备后再推进）
1. Modem 硬件识别（只读；先拿到本机 FDT/固件/分区名单）。
2. 基带电源/时钟/复位与 PAS 鉴权启动（SM8750 路线需参考 K90 方法并按本机 FDT 核对 pas-id/保留区）。
3. AP↔Modem IPC：SMEM / SMP2P / IPCC / GLINK / QRTR。
4. QMI 服务注册（至少 `DMS` 设备信息 / `NAS` 注册状态 / `UIM` SIM 状态）。
5. SIM 卡识别 → 网络搜索 → 注册 → 运营商/信号强度读取。
6. 电话/短信/移动数据/IMS（基础链路具备后再评估）。

## 5. 区分验收节点（不得混为一谈）
`基带已启动` ≠ `SIM 已识别` ≠ `已注册网络` ≠ `有真实信号值` ≠ `可拨打电话` ≠ `移动数据可用`。禁止伪造信号值/修改系统显示属性。

## 6. 本轮（Round-2）状态与后续门禁建议
- 本轮仅修订本文档，无代码改动、无真机测试。
- 建议（**尚未实现**）在 `scripts/verify-build-gates.sh --static` 增加两道门禁：`board.dts` 的 `features` 不得包含 `modem-sm7325`；`pack-darwin26-boot.sh` 的默认 CMDLINE 不得输出 `modem=`/`modem_step=`，直到专门设计出独立只读取证阶段（避免误触 RMTFS 写回红线）。

## 7. 未知 / 待设备取证
haotian modem PAS id（K90 的 4/38 仅为 sun 线索）、mpss 保留区/DSM 区、固件名与大小、modem 分区名、IPA/GSI/SMMU 流、AOSS 是否接受本机 `"modem: on"`（本机只验过 `wlan_pdc`）、RPMh mss/cx 投票、实体卡 UIM 状态——均待上列只读取证。
