# MODEM_BRINGUP — 基带 / SIM / 蜂窝（Phase D）

> 证据：**A-08（审计）**。当前状态：**未实现/未适配**。**红线：未经明确授权不得写 EFS/NV/IMEI、不得改基带校准、不得刷基带固件**；先只读分析与安全通信验证。

## 现状
- 上游 `drivers/board/mpss.c`（7203 行）+ `qmi.c`/`ipa.c`/`qrtr_frame.h`/`smem.h`/`smp2p.h`/`glink_queue.h` 为**通用** Modem/QRTR/QMI 栈，面向其它机型；`Documentation/boot-args.md` 的 `modem_step/modrm_*` 是通用调参，**没有 haotian 的本机验证记录**（`EVIDENCE_LEDGER.md` 无任何 modem/SIM/信号条目）。
- `board.dts`/`soc.dtsi` 无 MPSS/SMEM 基带节点；`upstream.lock` 参考仓也无 haotian 基带证据。
- 视频 A-01：boot-args 无 `modem=`，无 modem/QRTR/QMI 日志；`cell.c`/`mpss.c` 未启用。

## 只读取证（必须先做）
1. 本机 FDT：`/soc/qcom,mpss`、`remoteproc`/PAS MPSS 节点、SMEM/SMP2P/GLINK/IPCC/QRTR 节点、modem 内存保留区、电源/时钟/复位；Android `/sys/bus/msm_subsys/devices`、`/sys/kernel/debug/msm_subsys`、`logcat` RIL/`qmi_rmnet`。
2. 确认 Modem 固件文件（`/odm/firmware_mnt/image` 或 `/vendor/firmware_mnt`；仅列出名称/大小/哈希，不写入、不提交公开仓库）。
3. UFS 分区表中 modem 相关分区（`modem_a/b` 等）只读确认。

## 分阶段任务
1. Modem 硬件识别（只读）。
2. 基带电源/时钟/复位与 PAS 认证启动（若为 PAS 架构）。
3. AP↔Modem IPC（SMEM/SMP2P/IPCC/GLINK/QRTR）。
4. QMI 服务注册（至少：`DMS` 设备信息/`NAS` 注册状态/`UIM` SIM 状态）。
5. SIM 卡识别 → 网络搜索 → 注册 → 运营商/信号强度读取。
6. 电话/短信/移动数据/IMS（前置具备后再评估）。

## 区分验收节点（不得混为一谈）
`基带已启动` ≠ `SIM 已识别` ≠ `已注册网络` ≠ `有真实信号值` ≠ `可拨打电话` ≠ `移动数据可用`。禁止伪造信号值/改系统显示属性。
