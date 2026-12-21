# MODEM_BRINGUP — 基带 / SIM / 蜂窝（Phase D）

> 状态（2026-12-21）：**Phase 1（SM8750 MPSS 启动与链路）已实现、真机 RAM 验证通过并纳入补丁与 CI**（`patches/kernel-0090-modem-sm8750-mpss-bringup.patch`，commit `5178bf9`；boot-arg `modem_sm8750=1`，默认关闭）。
> QMI/UIM/数据/VoLTE/VoNR 仍在后续阶段；本轮不改 `mpss.c`（SM7325 redwood 路径）与任何默认启动参数。
> **红线（不变）**：未经明确授权不得写 EFS/NV/IMEI、不得改基带校准、不得刷基带固件或 UFS 分区；不采集/打印 IMEI/IMSI/ICCID；真机验证只用 `fastboot boot`（RAM），不 `flash`、不 `dd`。
> 证据：`EVIDENCE_LEDGER.md` H-158 / A-27（实现、CI、真机日志见其后条目）。

## 0. 关键结论（先看）

- 上游 `drivers/board/mpss.c`（7,203 行，`board/ipa.c`、`board/nas.c`、`board/cell.c` 配套）是 **SM7325（POCO X5 Pro / redwood）专用**，仍由 `HAKIOS_HAS_MODEM_SM7325`（`board.h:60`）和 `modem=1` 门禁挡住；haotian 的 `board.dts` 不列该特性，**不启用、不改写**。
- haotian（SM8750 / Xiaomi 15 Pro）的基带 Phase 1 走**独立驱动** `drivers/board/modem_sm8750.c`（由 `drivers/board/drivers.c` 在 `hakios_wifi_sm8750_init()` 之后调用），由 `modem_sm8750=1` 显式开启，且只接受 `hakios_board()->name == "haotian"`。
- Phase 1 只用**本机 FDT/固件**的数值（下表），没有抄 K90 的板级参数；同代 SM8750 共享的协议常量（SMEM 项号 428/435/421、GLINK 478/479/480、IPCC client 2、PAS 38/4 的用途）在 K90 参考实现与 haotian FDT 中分别核对后采用。
- 固件**只读流式**来自 UFS LUN 4 `modemfirmware`/`modem` 分区的 `/image`（`hakios_ufs_modem_fw_stream()`）：`modem_dtb.mdt/.b00..b02`、`modem.mdt/.b00..b40`；不向 XNUP 载荷增加任何字节，不写分区。
- `modem_sm8750=1` 的 9 步：SMEM 勘测 → DSM1/2 `HYP_ASSIGN` → SMP2P/GLINK 项准备 → AOSS QMP `modem on` + RPMh `cx/mss` 投票 → `modem_dtb`（PAS 38）→ `modem`（PAS 4）→ 等 SMP2P READY → GLINK `IPCRTR` 双向打开 → QRTR HELLO/服务表。
- 主机测试 `workbench/modem_sm8750_test.c`（`smem`、`glink_qrtr` 两场景，`workbench/run.sh` 自动运行）在 `fakekernel` 上验证 SMEM TOC 扫描与 GLINK/QRTR 回环（HELLO 应答、服务登记）。

## 1. haotian / SM8750 硬件映射（只读 FDT 与 Android 侧证据）

| 项 | 值 | 来源 |
|---|---|---|
| SMEM | `0x81D00000`, `0x200000`（host 0=AP / 1=MPSS） | `/reserved-memory/smem_region@81d00000` |
| TCSR 自旋锁 | `0x01F43000` | H-88 / H-140 相邻证据 |
| SMP2P 项 | 428（我方 `master-kernel`）、435（modem `slave-kernel`）、421（crash reason） | haotian SMEM TOC / K90 同代项号 |
| GLINK 项 | 478 descriptor（32 B）、479 我方队列、480 modem 队列 | 同上 |
| IPCC | `0x00406000`，client 2（MPSS），signal 0 GLINK / 2 SMP2P | `/soc/qcom,ipcc@406000` + `qcom,smp2p-modem`/`glink-edge` mboxes |
| AOSS QMP | `0x0C300000`（经 `hakios_aoss_qmp_send()`） | H-140/H-141 已验证 |
| RPMh | `cmd-db 0x81C60000`、`rsc 0x16520000`、`tcs-offset 0xd00`；`cx.lvl ≥ 384`、`mss.lvl ≥ 320` | `soc.dtsi rpmh { }`、H-88；`hakios_rpmh_arc_vote()` |
| PAS `modem_dtb` | id 38，`0x9B000000` / `0x80000`，`modem_dtb.mdt + .b00..b02` | `/soc/remoteproc-mss@04080000`（`firmware-name`、`qcom,pas-id` 同代） |
| PAS `modem` | id 4，`0x8BA00000` / `0xF600000`，`modem.mdt + .b00..b40` | `mpss_region@8ba00000`、`qcom,mss` |
| DSM1 / DSM2 | `0x84A00000`/`0x4900000`，`0x89300000`/`0xA80000`；`HYP_ASSIGN` 独占 VMID 15 (MSA) RW | `dsm_partition_1/2_region`；sun 的 `sun_mpss_resource`（`region_assign_shared=0`） |
| 固件位置 | `/vendor/modem_firmware/image/`（UFS LUN 4：`modem_a/modemfirmware_a` GPT，`/image` 目录） | Android 只读列举（文件大小 7,192/9,016 B 的 `.mdt`，`modem.b00..b40`） |
| QRTR/GLINK | AP 为 node 1；channel `IPCRTR`；modem 在 HELLO 中自报 node | board/wifi.c、mpss.c 同协议 |

> 说明：`mpss_region` 大小 `0xF600000`（246 MiB）与 SMEM 大小均与 redwood 数值巧合相同，但地址不同；`modem_dtb` 单独 PAS 38 与 DSM 分配是 SM8750（sun）相对 SM7325 新增的必需步骤。

## 2. 阶段划分与当前状态

| 阶段 | 内容 | 状态 |
|---|---|---|
| **Phase 1** | SMEM/TOC 勘测、DSM `HYP_ASSIGN`、AOSS/RPMh、`modem_dtb`+`modem` PAS 认证、SMP2P、GLINK `IPCRTR`、QRTR 控制面（HELLO/服务表） | **已实现**（`kernel-0090`；boot-arg `modem_sm8750=1`，主机测试通过） |
| **Phase 2** | RMTFS（service 14：`modemst1/2/fsc/fsg` 从 UFS 只读进 RAM，写只落 RAM 影子）、QMI `DMS 0x02` online、`UIM 0x0b` SIM 状态、`NAS 0x03` 注册/信号；`sysctl` 暴露给用户态/UI | 待做 |
| **Phase 3** | IPA（haotian `ipa@3e00000` / GSI `3e04000`，固件 `ipa_fws.mdt` 位于 `firmware_mnt`）、`WDS 0x01` 数据会话、`rmnet` 接口（en1/数据通道） | 待做 |
| **Phase 4** | IMS：`IMSA 0x21`、`IMSS 0x12`、QMI Voice `0x09`、IMS PDN + 宿主替身（参考 ios-hyper 设计，不复制代码），VoLTE 通话 | 待做 |
| **Phase 5** | VoNR（NR voice）：在 Phase 4 基础上验证 `NR5G` 接入与 IMS voice over NR | 待做 |

## 3. Phase 1 驱动实现（`drivers/board/modem_sm8750.c`，kernel-0090）

- **入口**：`hakios_modem_sm8750_init()`（`drivers.c`），仅当 `modem_sm8750=1` 且 board 为 `haotian` 时启动内核线程 `modem-sm8750`。
- **可调 boot-arg**（全部默认关闭/保守）：
  - `modem_sm8750=1`：执行 Phase 1 全流程并保持链路线程（应答 QRTR）。
  - `modem_sm8750_step=N`（1..9）：执行到第 N 步后停止并打印 SUMMARY（逐机调试）。
  - `modem_sm8750_listen=S`：QRTR 监听秒数（默认 4，最大 60）。
  - `modem_sm8750_nodsm=1`：跳过两次 DSM `HYP_ASSIGN`（用于判别 TrustZone 是否必需）。
- **步骤与日志串**（`adb shell log` 可读，前缀 `modem8750:`）：
  1. `step 1: shared memory survey` — 按 `$TOC`/`$PRT` 规则打印分区与项（不写）；缺分区即停。
  2. `step 2: TrustZone HYP_ASSIGN` — DSM1/2 独占 VMID 15；输出 `HYP_ASSIGN ... ok/FAILED`。
  3. `step 3: SMP2P item and GLINK queues` — 缺项时在硬件锁保护下分配 428（340 B）/478（32 B）/479（16 KiB 或沿用现有 ≥1024 B 队列）；描述符清零。
  4. `step 4: AOSS QMP "modem on" and RPMh votes` — `hakios_aoss_qmp_send("{class: image, res: load_state, name: modem, val: on}")`，`cx.lvl>=384`、`mss.lvl>=320`。
  5. `step 5: modem_dtb (PAS 38)` — 元数据页放进低 4G 窗口（FDT 保留且空闲的 `cdsp_region@9d200000` 经 `VM_WIMG_DEFAULT` 映射：dtb 头 `0x9d200000`、modem 头 `0x9d210000`、`HYP_ASSIGN` 页 `0x9d220000`；高于 4 GiB 的页会被 TZ 拒绝）；`PAS_INIT_IMAGE`（先 `0x82`，再 `0x62` 备用）→ `PAS_MEM_SETUP(38, 0x9B000000, 0x80000)` → 2 MiB 滑动窗口流式写段（`.bNN`）→ `PAS_AUTH_AND_RESET(38)`。
  6. `step 6: modem image (PAS 4)` — 同法载入 `0x8BA00000/0xF600000` 并 `PAS_AUTH_AND_RESET(4)`。
  7. `step 7: waiting for SMP2P READY` — 轮询项 435 `slave-kernel`：bit0 FATAL / bit1 READY；同时处理 SSR `RESTART_DONE/ACK` 握手；失败时打印项 421 的 modem 最后留言。
  8. `step 8: GLINK version and IPCRTR` — `VERSION(1, INTENT_REUSE=1)` 握手；应答 modem 的 `OPEN "IPCRTR"` 并发起我方 `OPEN`（cid 1）；双向 open 后提供 10 个 intent（5×2048、3×8192、2×17408）；每 500 ms 未开则重发 VERSION（最多 5 s）。
  9. `step 9: listening to QRTR` — HELLO 应答（每个 channel opening 一次）、`NEW_SERVER` 登记并打印服务号（`0x02 DMS/0x03 NAS/0x0b UIM/...`）、`NEW_LOOKUP` 回空终止、`DEL_SERVER/BYE` 移除、`confirm` 回 `RESUME_TX`；数据报按 intent 重装。
- **安全边界**：不写任何分区/`modemst`/`fsc`/`fsg`；不触碰 SIM；不发送 QMI/数据会话；不摘 `done-reuse`；`hakios_modem_sm8750_quiesce()` 仅做 SMP2P stop + `PAS_SHUTDOWN` + AOSS off + 撤回投票（未自动挂到关机路径时不影响 RAM 验证）。
- **测试与门禁**：
  - 主机：`workbench/modem_sm8750_test.c`（`smem`：TOC/分区/项/分配幂等；`glink_qrtr`：VERSION→OPEN→OPEN_ACK→INTENT→TX_DATA→QRTR HELLO 应答→NEW_SERVER 登记），已加入 `workbench/run.sh`。
  - 静态：`scripts/verify-build-gates.sh` §3b 校验地址/PAS/项号/通道/接线/补丁内容，并断言 `pack-darwin26-boot.sh` 默认不输出 `modem_sm8750=`；`--built` 校验内核镜像含 `modem8750: SUMMARY` 与 `SM8750 MPSS bring-up` 字符串。
  - 编译接入：`kernel/patches/0001-build.patch` 增加 `bsd/dev/board/modem_sm8750.c standard`（注意其 hunk 行数已同步 `+108,70`）。
- **已知设计取舍**：
  - 不从 `/fw` 或 XNUP 带固件（73 MiB+）；UFS LUN4 流式读取与 `adsp_sm8750` 同一路径，走 `hakios_ufs_sm8750_ready()` 等待。
  - RMTFS 未启用：按 redwood 经验 modem 仍会先建立 GLINK/QRTR 与公布服务表；但"上线/注册/数据"需 Phase 2 的 RMTFS（读取只读、写只落 RAM），其共享缓冲区将用低 4G 保留区 + `tz_assign_mem(..., shared=1)`（Phase 2 实施，不碰 flash）。
  - `mpss.c` 的 SM7325 路径、`board/ipa.c`、`board/nas.c`、`board/cell.c` 未改动。

## 4. 真机验证方法（仅 RAM）

1. CI（`kernel-macos.yml`）产出 `haotian-xnu-<sha>`；取 `mach.development.bcm2837`（新内核，含 `modem8750: SUMMARY`）。
2. 用已验证的 **ADB 常驻链**（提供的 `OpenDuet.fd` + `boot/uefi-loader` 的 `haotian-multicore` loader + `usb-driver` 配方）构造 RAM 镜像，在现有 Phase 8 cmdline 追加 `modem_sm8750=1 modem_sm8750_listen=6`（可加 `modem_sm8750_step=N` 分步）。
3. `adb reboot bootloader` → `fastboot boot <img>` → `adb devices` 见 `UEFI000001` → `adb push` 统一载荷 `/ram/` → `adb shell start`。
4. `adb -s UEFI000001 shell log` 抓取 `modem8750:` 行：
   - 期望：`SUMMARY: BRING-UP OK ... dsm=1 aoss=1 rails=1 dtb=1 fw=1 smp2p=0x2 glink_agreed=1 ipcrtr_open=1 ... services=N`；
   - 失败时看所在 step 的 `TrustZone/PAS/GLINK` 行与项 421 crash reason。
5. 结束：`adb -s UEFI000001 shell reboot` 回 Android；全程无 `fastboot flash` / `dd`。

## 5. 验收节点（不得混为一谈）

`基带已启动`（Phase 1：SMP2P READY + GLINK/QRTR 有服务） ≠ `SIM 已识别`（Phase 2 UIM） ≠ `已注册网络`（Phase 2 NAS） ≠ `有真实信号值` ≠ `可拨打电话`（Phase 4 VoLTE） ≠ `移动数据可用`（Phase 3） ≠ `VoNR 可用`（Phase 5）。禁止伪造信号值/修改系统显示属性；SIM/网络/通话证据必须来自 modem 实际返回。

## 6. 待取证与后续风险

- 真机 Phase 1 日志（SMP2P READY 时延、GLINK 打开耗时、QRTR 服务表清单、`modem_dtb`/`modem` 各段加载成功与否）待本提交 CI 完成后上机采集并写入 H-158。
- 待确认：本机 TrustZone 对 `PAS_INIT_IMAGE` 的 arginfo 选择（`0x82`/`0x62` 已做回退）；`modem.mdt` 的段数/文件哈希标志；AOSS `"modem on"` 是否需在 DSM 分配前/后（K90 为 AOSS→投票→DSM，本轮为 DSM→AOSS→投票；如失败可调整顺序）。
- Phase 2 需新增 RMTFS 端口与 QMI 客户端，并在 `tools/boards.py`/文档中登记新 boot-arg；仍不写 `modemst*` 分区。
- 参考：`melvincarroz/ios-hyper`（POPSICLE/SM8750 级，iOS 27，无许可证）证明 VoLTE 需 `IMSA 0x21` + QMI `0x302` IMS 宿主 + `QMI Voice 0x09`；VoNR 其未覆盖，需 Phase 5 另做。


## 7. 真机 Phase 1 验证结果（2026-12-21，仅 RAM）

- **内核**：`73686414a038c9e0b90bb962891ca1b429b357be9d71a27c18c2d3bf3fedad82`（22,989,176 B，CI `kernel` run `50706135006`，commit `5178bf9`）；**载荷** `p1-modem-v2.xnup` `1c04e660…`（27,449,536 B，Phase 8 `metal=0` cmdline + `modem_sm8750=1 modem_sm8750_listen=8`）；**ADB 镜像** `boot-p8-adb.img` `cc34fa9f…`（OpenDuet `b99abba0…` + ADB loader `8504f428…` + `usb-driver 667461ae…`）。全程 `fastboot boot` + `adb push`，**无 flash/dd/分区写入**。
- **链路**：`adb reboot bootloader` → `fastboot boot` → `UEFI000001` → `adb push /ram/` → `adb shell start`。`adb shell log` 抓取 815/972 行，`SUMMARY` 后 ADB 持续在线；结束后 `adb shell reboot` 回 Android（`c6968f99`）。
- **逐步结果**（日志摘录见 `docs/EVIDENCE.md` H-158）：
  - step 1：SMEM 分区 `0x81de7000`（`0x7c000`，cacheline 32）：既有 478（32 B）/479（16384 B），无 428/435/480/421；
  - step 2：`HYP_ASSIGN` DSM1 `0x84a00000/0x4900000`、DSM2 `0x89300000/0xa80000` → VMID 15 独占，均 `returned 0, answer 0`；
  - step 3：新建 SMP2P 项 428（`0xeb070`，340 B，"master-kernel"）并敲 IPC C2/S2；
  - step 4：AOSS QMP `{class: image, res: load_state, name: modem, val: on}` 送出；RPMh `cx.lvl >= 384`、`mss.lvl >= 320` 均 voted；
  - step 5：`modem_dtb.mdt` 5,396 B，1 段 113,976 B，span `0x1c000`；`PAS_INIT_IMAGE(38)` / `PAS_MEM_SETUP(38, 0x9b000000, 0x80000)` / `PAS_AUTH_AND_RESET(38)` 全部 `0/0`；
  - step 6：`modem.mdt` 9,016 B，41 段 74,162,892 B，span `0xe400000`；`PAS_INIT_IMAGE(4)` / `PAS_MEM_SETUP(4, 0x8ba00000, 0xf600000)` / `PAS_AUTH_AND_RESET(4)` 全部 `0/0`；
  - step 7：SMP2P `slave-kernel` `0x4`（+734 ms）→ `0x6`（bit1 READY + bit2 HANDOVER）**+745 ms**；
  - step 8：GLINK 版本同意（features `0x1`）；modem 打开 `IPCRTR`（cid 1），我方 `OPEN` 获 `OPEN_ACK`，双向 OPEN；提供 10 intents；
  - step 9：QRTR node 0 HELLO 应答；服务表在无 RMTFS 时仅 2 项：`66 (0x42) v1 i180 port1`、`43 (0x2b) v2 i18 port4`；modem 另开 `SSM_RTR_MODEM_APPS`（cid 2，未应答，日志已记录）；`SUMMARY: BRING-UP OK at step 9; dsm=1 aoss=1 rails=1 dtb=1 fw=1 smp2p=0x6 glink_agreed=1 ipcrtr_open=1 qrtr_peer=0 hellos=1 services=2 lookups=0 rx=3 tx=1`。
- **首轮失败的修正**：内核 `ef4dbfbb…` 在第 5 步 `PAS_INIT_IMAGE(38)` 报 `x0=-3145797`，因 `kmem_alloc_contig` 返回的头页物理地址 `0x8c7804000` > 4 GiB（SM8750 TZ 拒收）；改用低 4G 保留窗口后一次通过。该事实再次验证：本机 `cdsp_region@9d200000` 可用作元数据/（Phase 2）RMTFS 共享缓冲，未与低 `lowdma=0xb9000000` XNUP 窗口及 `0x9b…`/`0x9c…` 保留区冲突。
- **当前边界（如实）**：`services=2` 仅为 SSCTL(66)+注册表(43)；modem 尚"等待文件系统服务"，**未出现 DMS/NAS/UIM**，因此尚未到"SIM 识别/网络注册/数据/VoLTE/VoNR"任一节点。下一步 Phase 2：实现 RMTFS（UFS LUN5 只读 + RAM 影子，TZ shared buffer）与 QMI 客户端。
