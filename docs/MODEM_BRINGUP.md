# MODEM_BRINGUP — 基带 / SIM / 蜂窝（Phase D）

> 当前分支新增 0094 会话校验、重连与数据接口测试，使用方法见 [联合验证](DADA_NETWORK.md)。下文是真机基线。

> 状态（2026-12-21）：**Phase 1（SM8750 MPSS 启动与链路）与 Phase 2（RMTFS + QRTR TFTP + QMI DMS/NAS/UIM + 蜂窝 sysctl/UI 注入）均已实现并经真机 RAM 验证**（`patches/kernel-0091-modem-sm8750-rmtfs-qmi-phase2.patch`，commit `c8d0bdb`；boot-arg `modem_sm8750=1`，默认关闭，仅 `haotian`）。
> 真机最终轮（内核 `4622acf2…`）：`QMI DMS: THE MODEM IS ONLINE`、`QMI UIM: SIM STATE 2 (READY)`、`NAS: REGISTERED WITH A NETWORK, network 中国联通 (460-1), signal -93 dBm (NR), 4 bars`、`SUMMARY: BRING-UP OK at step 10; ... rmtfs=1 tftp=1 qmi=1 dms_online=1 sim=2 nas=there registered=1 bars=4`。
> 移动数据（IPA/WDS）、VoLTE（IMS/Voice）、VoNR 仍在 Phase 3/4/5；本轮仍不改 SM7325 `mpss.c` 路径与默认启动参数。
> **红线（不变）**：未经明确授权不得写 EFS/NV/IMEI、不得改基带校准、不得刷基带固件或 UFS 分区；不采集/打印 IMEI/IMSI/ICCID；真机验证只用 `fastboot boot`（RAM）+ `adb push`，不 `flash`、不 `dd`。
> 证据：`EVIDENCE_LEDGER.md` H-158 / A-27（Phase 1）、H-165 / A-31（Phase 2）；`docs/EVIDENCE.md` H-158 / H-165。

## 0. 关键结论（先看）

- 上游 `drivers/board/mpss.c`（`board/ipa.c`、`board/nas.c`、`board/cell.c` 配套）是 **SM7325（POCO X5 Pro / redwood）专用**，仍由 `HAKIOS_HAS_MODEM_SM7325`（`board.h:60`）和 `modem=1` 门禁挡住；haotian 的 `board.dts` 不列该特性，**不启用、不改写**其 SM7325 路径。
- haotian（SM8750 / Xiaomi 15 Pro）的基带驱动是 `drivers/board/modem_sm8750.c`（由 `drivers/board/drivers.c` 在 `hakios_wifi_sm8750_init()` 之后调用），由 `modem_sm8750=1` 显式开启，且只接受 `hakios_board()->name == "haotian"`。
- 固件**只读流式**来自 UFS LUN 4 `modemfirmware`/`modem` 分区的 `/image`（`hakios_ufs_modem_fw_stream` / `hakios_ufs_modem_fw_read`）：`modem_dtb.mdt/.b00..b02`、`modem.mdt/.b00..b40`；不向 XNUP 载荷增加任何字节，不写分区。
- **Phase 2 三个关键发现**：
  1. **QRTR TFTP（service `0x1000`，v1，i0）是 modem 上线的必要条件**：只有 RMTFS 时 modem 仍停在 QMI DMS `offline`，`SET operating mode online` 返回 QMI error 60（`InvalidTransition`；offline 只接受 `reset`）；补上 TFTP 后 modem 先读取 `modem_pr/mcfg/...` 配置（`mbn_hw.dig`/`mbn_sw.dig`、`rf_config_*.mbn`、`rffe_*.mbn` 等；v8 一轮 66 个 RRQ + 1 个 WRQ，约 1.0 MB）并与 `/readwrite/mcfg.tmp` 交互，随后 DMS `SET online` 成功（result 0）→ `THE MODEM IS ONLINE`。
  2. **NAS `Get Serving System`（`0x24`）的 Current PLMN 是 TLV `0x12`**（TLV `0x10` 只是 roaming indicator）；本机中国联通网络的描述串是 **UTF-16LE**（TLV 原始字节 `cc 01 01 00 08 2d 4e fd 56 54 80 1a 90` = 460-1 `中国联通`），已转为 UTF-8 发布。
  3. **UIM 双槽**：槽 1 USIM READY、槽 2 仅 detected；`SIM STATE` 取所有槽/应用的最大值（2 = READY），不被后面的槽覆盖回 1。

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
| 低 4G 元数据窗口 | `cdsp_region@9d200000`：dtb 头 `0x9d200000`、modem 头 `0x9d210000`、HYP_ASSIGN 页 `0x9d220000` | H-158 首轮 TZ 拒收后的修正 |
| RMTFS 共享缓冲 | `0x9d400000` / `0x400000`，`HYP_ASSIGN` 共享给 VMID 15 | 同上（CDSP 未启动） |
| 固件位置 | `/vendor/modem_firmware/image/`（UFS LUN 4：`modem_a/modemfirmware_a` GPT，`/image` 目录） | Android 只读列举（`modem.mdt` 9,016 B、`modem.b00..b42`、`modem_dtb.*`、`modem_pr/{mcfg,so}`） |
| QRTR/GLINK | AP 为 node 1；channel `IPCRTR`；modem 在 HELLO 中自报 node 0 | board/wifi.c、mpss.c 同协议 |

> 说明：`mpss_region` 大小 `0xF600000`（246 MiB）与 SMEM 大小均与 redwood 数值巧合相同，但地址不同；`modem_dtb` 单独 PAS 38 与 DSM 分配是 SM8750（sun）相对 SM7325 新增的必需步骤。

## 2. 阶段划分与当前状态

| 阶段 | 内容 | 状态 |
|---|---|---|
| **Phase 1** | SMEM/TOC 勘测、DSM `HYP_ASSIGN`、AOSS/RPMh、`modem_dtb`+`modem` PAS 认证、SMP2P、GLINK `IPCRTR`、QRTR 控制面（HELLO/服务表） | **已实现，真机通过**（`kernel-0090`，H-158 / A-27） |
| **Phase 2** | RMTFS（service 14：`modemst1/2/fsc/fsg` 从 UFS LUN5 只读进 RAM，写只落 RAM 影子）、QRTR TFTP（`0x1000`：`/readonly/firmware/image/...` 从 UFS LUN4，`/readwrite/...` 内存）、QMI `DMS 0x02` online、`UIM 0x0b` SIM 状态、`NAS 0x03` 注册/信号/运营商、`kern.hakios.cellular_*` sysctl、`libhakios-cellular.dylib` 注入 | **已实现，真机通过**（`kernel-0091`，H-165 / A-31） |
| **短信（WMS）** | `QMI WMS 0x05`（Set Event Report / Set Routes / List / Raw Read / Raw Send / Ack）、`/dev/hakios-sms`、`kern.hakios.sms_*`、`libhakios-sms.dylib`（imagent + BlastDoor + MobileSMS） | **已实现，主机测试与 macOS CI 通过；待真机**（`kernel-0096` + `c9e09b2`，H-166 / A-32） |
| **电话 UI（CallKit provider）** | `libhakios-calls.dylib` 在 `callservicesd` 注册 `com.apple.coretelephony` in-process source/provider，修复 Phone.app 空白 | **已实现，macOS CI 编译通过；待真机**（`c9e09b2`，H-166 / A-32）；VoLTE/IMS 语音未实现 |
| **Phase 3** | IPA（haotian `ipa@3e00000` / GSI `3e04000`，固件 `ipa_fws.mdt` 位于 `firmware_mnt`）、`WDS 0x01` 数据会话、`rmnet` 接口（en1/数据通道） | **已实现，主机测试通过；真机待复测**（`kernel-0094` + `kernel-0095` 的 `net_test cell`/`cellular_mode`；`wds`/`ipa_qmi` 场景通过） |
| **Phase 4** | IMS：`IMSA 0x21`、`IMSS 0x12`、QMI Voice `0x09`、IMS PDN + `/dev/hakios-voice`、`libhakios-calls` 接通真实语音、VoLTE 通话 | 待做（当前仅完成 Phone UI provider；`/dev/hakios-voice` 未实现） |
| **Phase 5** | VoNR（NR voice）：在 Phase 4 基础上验证 `NR5G` 接入与 IMS voice over NR | 待做 |

## 3. Phase 1 驱动实现（`drivers/board/modem_sm8750.c`，kernel-0090）

- **入口**：`hakios_modem_sm8750_init()`（`drivers.c`），仅当 `modem_sm8750=1` 且 board 为 `haotian` 时启动内核线程 `modem-sm8750`。
- **步骤与日志串**（`adb shell log` 可读，前缀 `modem8750:`）：
  1. `step 1: shared memory survey` — 按 `$TOC`/`$PRT` 规则打印分区与项（不写）；缺分区即停。
  2. `step 2: TrustZone HYP_ASSIGN` — DSM1/2 独占 VMID 15。
  3. `step 3: SMP2P item and GLINK queues` — 缺项时在硬件锁保护下分配 428（340 B）/478（32 B）/479（16 KiB 或沿用现有 ≥1024 B 队列）；描述符清零。
  4. `step 4: AOSS QMP "modem on" and RPMh votes` — `{class: image, res: load_state, name: modem, val: on}`，`cx.lvl>=384`、`mss.lvl>=320`。
  5. `step 5: modem_dtb (PAS 38)` — 低 4G 元数据窗口；`PAS_INIT_IMAGE`（先 `0x82`，再 `0x62` 备用）→ `PAS_MEM_SETUP(38, 0x9B000000, 0x80000)` → 2 MiB 滑动窗口流式写段 → `PAS_AUTH_AND_RESET(38)`。
  6. `step 6: modem image (PAS 4)` — 同法载入 `0x8BA00000/0xF600000` 并 `PAS_AUTH_AND_RESET(4)`。
  7. `step 7: waiting for SMP2P READY` — 轮询项 435 `slave-kernel`（bit0 FATAL / bit1 READY），失败时打印项 421 的 modem 最后留言。
  8. `step 8: GLINK version and IPCRTR` — `VERSION(1, INTENT_REUSE=1)` 握手；应答 modem 的 `OPEN "IPCRTR"` 并发起我方 `OPEN`（cid 1）；双向 open 后提供 10 个 intent（5×2048、3×8192、2×17408）；第一个 `GLINK_INTENT` 记录 modem RX intent 尺寸。
  9. `step 9: RMTFS ... and the QMI clients` — RMTFS、TFTP、QMI 客户端端口与 `our_servers[0..1]` 注册（见 §4）。
  10. `step 10: servicing QRTR` — 8 s 采样后转入常驻循环：`glink_process_rx → tftp_tick → qrtr_flush_tx → qmi_tick`（`QRTR` 发送队列 32 项、单包 ≤2048 B）。
- **安全边界**：不写任何分区/`modemst`/`fsc`/`fsg`；不触碰 SIM 存储；`hakios_modem_sm8750_quiesce()` 只做 SMP2P stop + `PAS_SHUTDOWN` + AOSS off + 撤回投票。

## 4. Phase 2 实现（`kernel-0091`）

### 4.1 RMTFS（QRTR service 14, v1, instance 0）
- 四个文件系统分区整读进内核内存（UFS LUN 5 GPT）：`modemst1` 8 MiB、`modemst2` 8 MiB、`fsc` 1 MiB、`fsg` 8 MiB（`hakios_ufs_read_partition`）。
- modem 通过 QMI service 14 打开 `/boot/modem_fs1`、`/boot/modem_fs2`、`/boot/modem_fsc`、`/boot/modem_fsg`，申请 4 MiB 共享缓冲（`ALLOC_BUFF`→ `0x9d400000`，`tz_assign_mem(..., VMID 15, shared=1)` 已 `HYP_ASSIGN`），用 `RW_IOVEC` 按 512 B 扇区读写；**写只进内存影子，绝不写 UFS**。
- 实现 OPEN/CLOSE/RW_IOVEC/ALLOC_BUFF/GET_DEV_ERROR；真机 `rmtfs: 9 requests, 3 reads (8192 sectors), 3 writes (24576 sectors), 0 refused`。

### 4.2 QRTR TFTP（service `0x1000`，v1，instance 0）
- 与 Linux `tqftpserv` 同协议：`/readonly/firmware/image/<rel>` → UFS LUN 4 FAT16 `modemfirmware` 卷的 `/image/<rel>`（`hakios_ufs_modem_fw_read`；4 槽固件缓存、单个 ≤8 MiB）；`/readwrite/<name>` → 纯内存文件（8 个、单个 ≤1 MiB，重启即失）。
- RFC 1350 + 选项 RFC 2347/2348/2349/7440：`blksize`（OACK 截到 ≤512 B，使 4 字节头 + 块 + 32 B QRTR 头 ≤2048 B 单包）、`timeoutms`（回显）、`tsize`（真实大小）、`wsize`（≤16）、`rsize`、`seek`。stat（`rsize=0 seek=0`）回 OACK，客户端随后以 ERROR 9 `End of Transfer` 结束；缺文件回 ERROR 1、只读树 WRQ 回 ERROR 2、选项错误回 ERROR 8；发送队列满时由 `tftp_tick()` 下一轮回补。
- 注册在 `our_servers[1]`（`instance = 1 | (0<<8)`），HELLO 或注册后 `NEW_SERVER` 通告（与 RMTFS 同样处理“HELLO 早于 step 9”）。

### 4.3 QMI 客户端（DMS `0x02` / UIM `0x0b` / NAS `0x03`）
- **DMS**：`0x2d GET_OPERATING_MODE`（打印 mode 0 online/1 low power/3 offline/5 shutting down/6 persistent LPP、offline reason、hardware restriction）、`0x2e SET_OPERATING_MODE online`（被拒时先试 low-power 一次，之后最多 12 次 online；成功打印 `THE MODEM IS ONLINE`）。
- **UIM**：`0x2f GET_CARD_STATUS`（READY 前 2 s、READY 后 30 s 轮询），解析 primary GW/slot/application/PIN 状态；`SIM STATE` 0 none / 1 present / 2 READY（取各槽最大值）；逻辑槽 1 默认时 `0x46 SWITCH_SLOT` 指到 READY 物理槽；需要时 `0x38 CHANGE_PROVISIONING_SESSION`（AID）。
- **NAS 报告客户端**（`board/nas.c`，经 `hakios_nas_client_*`）：每秒发 `0x24 Get Serving System` + `0x4f Get Signal Info`；解析 TLV `0x01` 注册态、TLV `0x12` Current PLMN（MCC/MNC 各 u16 LE + 1 字节长度 + 描述串；ASCII 直用，UTF-16LE 转 UTF-8，其余保留可打印字节）、信号 TLV `0x17` NR -96 偏移 / `0x14` LTE / `0x13` WCDMA / `0x12` GSM；变化时经 `nas_changed()` 发布并打印 `NAS: ...`、`nas: registration ...`、`nas: current PLMN ...`（含 TLV 原始十六进制）。
- **NAS 控制客户端**：`0x34 Get System Selection Preference`、`0x22 INITIATE NETWORK REGISTER (automatic)`；SIM READY 后每 30 s `0x4d Get System Info`（GSM/WCDMA/LTE service status、SIM reject info）。

### 4.4 sysctl 与 UI 注入
- `kern.hakios.cellular_{up,registered,bars,dbm,radio,operator,sim,data}`（`board/mpss.c` 的 `hakios_cellular_publish[_sim]`；`operator` 为 UTF-8 网络名，未注册时为空；`sim` 0/1/2）。
- `tools/inject_cellular.m` → `libhakios-cellular.dylib`（CI 构建，`pack-darwin26-boot.sh` 注入 `etc/inject.conf`，加载到 SpringBoard/Preferences）：对 `PSCapabilityManager` 的 `-capabilityBoolAnswer:`、`-capabilityAnswer:`、`-hasCapabilities:` 三个方法挂钩，仅对 `cellular-data` 答 YES；加载时打印 `hakios-cell: <proc>[pid]: loaded (Preferences=…)` 与 `kernel state: sim= up= registered= bars= data= operator="…"`。

### 4.5 可调 boot-arg
- `modem_sm8750=1`：执行全流程并保持链路线程（默认关闭）。
- `modem_sm8750_step=N`（1..10）：执行到第 N 步后停并打印 SUMMARY。
- `modem_sm8750_listen=S`（默认 4，最大 60）：step 10 采样秒数。
- `modem_sm8750_nodsm=1`：跳过两次 DSM `HYP_ASSIGN`。
- `modem_sm8750_normtfs=1`：不提供 RMTFS（调试用）。

### 4.6 主机测试与门禁
- `workbench/modem_sm8750_test.c` 5 场景（`workbench/run.sh` 与 WSL `work/tmp/wsl_modem_test.sh` 全 `ok`）：`smem`、`glink_qrtr`、`rmtfs`、`qmi`（DMS/UIM 双槽/SIM READY/NAS 460-1 `TEST` + UTF-16LE `中国联通`→UTF-8 + 信号）、`tftp`（NEW_SERVER 通告、stat OACK 六选项 + ERROR 9、1024→512 截断读 5000 B 全文件/窗口 2、`/readwrite` WRQ 1124 B + 回读 stat、缺失文件 ERROR 1、只读 WRQ ERROR 2）。
- 静态门禁：`scripts/verify-build-gates.sh --static` PASS（含 `kernel-0091` 序列、`--built` 内核字符串 `modem8750: SUMMARY`/`SM8750 MPSS bring-up` 等）。

## 5. 真机验证方法（仅 RAM）

1. CI（`kernel-macos.yml`）产出 `haotian-xnu-<sha>`；取 `mach.development.bcm2837` 与 `darwin26-arm64e/` 等放入 artifact 目录。
2. WSL 生成 ramdisk（如需自动打开设置页验证 UI 注入）：`bash scripts/pack-darwin26-boot.sh --no-sync --artifact-dir <dir> --metal 0 --fb-console-keep 0 --allow-different-head --ramdisk-only --rc-pre-cmd "/hakios/bin/rwtouch wait 105 open com.apple.Preferences" --out <apfs>`。
3. `python work/realdevice/build_modem_payload.py <mach.development.bcm2837> <out.xnup> <apfs>`（cmdline 含 `modem_sm8750=1 modem_sm8750_listen=8`，`identity.bin` 仅本地）。
4. `adb -s <android> reboot bootloader` → `fastboot boot work/realdevice/p8-adb2/boot-p8-adb.img` → `adb devices` 见 `UEFI000001` → `adb push <out.xnup> /ram/` → `adb shell start` → `adb shell log > log.txt`；结束 `adb shell reboot` 回 Android。全程无 `fastboot flash` / `dd`。

## 6. 验收节点（不得混为一谈）

`基带已启动`（Phase 1） ≠ `SIM 已识别`（Phase 2 UIM） ≠ `已注册网络`（Phase 2 NAS） ≠ `有真实信号值` ≠ `短信收发`（WMS，2026-12-22 实现待真机） ≠ `Phone UI 可打开`（CallKit provider，2026-12-22 实现待真机） ≠ `可拨打电话`（Phase 4 VoLTE） ≠ `移动数据可用`（Phase 3） ≠ `VoNR 可用`（Phase 5）。**Phase 2 已达成：基带已启动 + SIM 已识别（READY）+ 已注册网络（460-1 中国联通）+ 有真实信号值（NR -93 dBm / 4 bars）**；数据真机与 VoLTE/VoNR 仍未。禁止伪造信号值/修改系统显示属性；SIM/网络/通话证据必须来自 modem 实际返回。

## 7. 真机验证结果（2026-12-21，仅 RAM，零分区写入）

### 7.1 Phase 1（H-158，内核 `73686414…`，commit `5178bf9`）
- `SUMMARY: BRING-UP OK at step 9; dsm=1 aoss=1 rails=1 dtb=1 fw=1 smp2p=0x6 glink_agreed=1 ipcrtr_open=1 qrtr_peer=0 hellos=1 services=2 lookups=0 rx=3 tx=1`；无 RMTFS 时 modem 只公布 `66(0x42)`、`43(0x2b)`。
- 首轮 `ef4dbfbb…` 第 5 步 `PAS_INIT_IMAGE(38)` 报 `x0=-3145797`（头页 > 4 GiB 被 TZ 拒收）；改用 `cdsp_region@9d200000` 低 4G 窗口后通过。

### 7.2 Phase 2（H-165 / A-31）
- 迭代（均为真机 RAM）：`v4` 内核 `2cbefb27…`（CI `50721615268`，commit `bbb89d5`：首次 TFTP 成功）→ `v5` `09a3c1b2…`（CI `50722727584`，`0a75974`：SIM READY、SUMMARY `dms_online=1 sim=2 registered=1`）→ `v6` `a3cc0efe…`（CI `50723828741`）→ `v7` `7d5e55f7…`（CI `50724503091`，`df1547c`：nas.c 进补丁，460-1 生效）→ `v8` `4622acf2…`（CI `50725280585`，artifact `17406725469`，commit `c8d0bdb`：UTF-16LE→UTF-8，最终轮）。
- 最终轮（v8，载荷 `p2-adb-v8.xnup` `df7bbe07…` 27,508,192 B；ADB 镜像 `boot-p8-adb.img` `cc34fa9f…`）关键日志：
  - `modem8750: tftp: service 4096 (version 1, instance 0) is offered on port 16389; /readonly/firmware/image from UFS, /readwrite in memory`
  - `modem8750: tftp: WRQ /readwrite/server_check.txt (0 bytes) blksize 512 wsize 10 rsize 0 seek 0 -> OACK`
  - `modem8750: tftp: RRQ /readonly/firmware/image/modem_pr/mcfg/configs/mcfg_ddr/rf/rf_config_1024_0_0.mbn (68008 bytes) blksize 512 wsize 10 rsize 68008 seek 0 -> OACK`
  - `modem8750: rmtfs: 9 requests, 3 reads (8192 sectors), 3 writes (24576 sectors), 0 refused; tftp: 67 requests (66 RRQ, 1 WRQ), 1003828 bytes out, 5 bytes in; NAS polls 1 changes 3`
  - `modem8750: QMI DMS: operating mode is 5 (...); result 0 error 0` → `QMI DMS: set operating mode: result 0, error 0 (transaction 2)` → `QMI DMS: THE MODEM IS ONLINE`
  - `QMI UIM: SLOT 1: THE CARD IS PRESENT (1) ... application 0: type 2, state 7 (READY), PIN1 state 3, retries 3`；`SLOT 2 ... state 1 (detected)` → `QMI UIM: SIM STATE 2 (READY)`
  - `nas: current PLMN 460-1 "中国联通" (TLV 0x12, 13 bytes: cc 01 01 00 08 2d 4e fd 56 54 80 1a 90)` → `modem8750: NAS: REGISTERED WITH A NETWORK, network 中国联通 (460-1), signal -93 dBm (NR), 4 bars`
  - `SUMMARY: BRING-UP OK at step 10; dsm=1 aoss=1 rails=1 dtb=1 fw=1 smp2p=0x6 glink_agreed=1 ipcrtr_open=1 qrtr_peer=0 hellos=1 services=59 lookups=0 rx=527 tx=2157 rmtfs=1 tftp=1 qmi=1 dms_online=1 sim=2 nas=there registered=1 bars=0`（bars 随后由 NAS 信号更新为 4）
  - `hakios-cell: SpringBoard[31]: kernel state: sim=2 up=1 registered=1 bars=4 data=0 operator=…`（console 回显把 UTF-8 高位截 7-bit；内核日志与 sysctl 为正确 UTF-8 `中国联通`）
- **本轮修掉的问题**：`SIM STATE` 被第二个槽（detected）覆盖回 1；Current PLMN 误读 TLV `0x10`（roaming indicator）应为 `0x12`；`board/nas.c` 改动未进入 `kernel-0091`（补丁文件清单漏项）；描述串按 ASCII 处理导致中文乱码（实为 UTF-16LE）；`nas:` 诊断用 `printf` 不进 `adb shell log`（改 `hakios_say`）。
- **边界与遗留（如实）**：
  1. **移动数据仍未通**（`data=0`）：IPA/GSI 与 `WDS` 属 Phase 3；VoLTE/VoNR 属 Phase 4/5。
  2. **间歇掉注册**：v5（约 123 s）与 v7（约 130 s）出现 `NAS: not registered (460-1)` + `QMI NAS: LTE service 3 (LIMITED_REGIONAL)`（信号仍 NR -95/-98 dBm）；v6（至 160 s）与 v8（至 190 s）未复现；已在 `board/nas.c` 加 `nas: registration … serving system says %u … PLMN TLV 0x12 present/absent` 诊断，复现时据此区分 0 none / 2 searching / 3 denied。
  3. **Settings Cellular 行可视验证未完成**：v6 中 `hakios-cell: Preferences[305]: loaded (Preferences=1)`、3 个 `PSCapabilityManager` 方法已挂钩、`kernel state: sim=2 up=1 registered=1 bars=4`，但在能力查询前 `backboardd` 在 `metal=0` 软件渲染下崩溃（`crash backboardd[41] signal 6 ... QuartzCore`）触发 runningboardd 批量杀进程；`rwtouch open com.apple.Preferences` 仍打印 `FAILED`（最小 userland 的 `notify_post` 路径不可靠，偶尔 Preferences 仍被拉起）。需在稳定桌面配置（`metal=2`）下复测可视行。
  4. UFS 读 `/image` 时对 `modem_a` 的逐分区 `not found` 日志较吵（实际从 `modemfirmware_a` 命中）。
  5. TFTP 吞吐：modem 请求 `blksize=7680, wsize=10`，OACK 回 `blksize=512, wsize=10`（modem 接受截断）；约 1 MB 配置在开机阶段 1–2 s 内完成。


## 8. 2026-12-22：短信（QMI WMS）与电话 UI（`kernel-0096` + `c9e09b2`）

- **内核**：`patches/kernel-0096-modem-sms-wms.patch` 在 `drivers/board/modem_sm8750.c` 增加 WMS（service 5）客户端：Set Event Report 0x01、Set Routes 0x32、List Messages 0x31、Raw Read 0x22、Raw Send 0x20、Send Ack 0x37；收到 TPDU（去掉 SMSC 地址）排入 `/dev/hakios-sms`（0666），读取返回 `R <unix time> <TPDU hex>\n`，写入 `S <TPDU hex>` 发送。新增 `kern.hakios.sms_received / sms_sent / sms_send_failed / sms_reference`；`modem_sms_off=1` 关闭。现有 step 1–10、DMS/UIM/NAS/WDS/IPA 流程不改；`wms` 作为可选客户端失败不阻塞注册与数据。
- **用户态**：`tools/inject_sms.m`（`libhakios-sms.dylib`，注入 `imagent`、`MessagesBlastDoorService`、`UnknownSendersBlastDoorService`、`MobileSMS`）负责接收解码、发送编码、BlastDoor 与 MobileSMS 空图标启动崩溃修复；`tools/inject_calls.m`（`libhakios-calls.dylib`，注入 `callservicesd`、`InCallService`）注册 `com.apple.coretelephony` CallKit provider，让 Phone.app 不再空白；`/dev/hakios-voice` 未实现时拨号明确失败，不伪造通话。
- **离线验证**：`workbench/modem_sm8750_test.c` 新增 `wms` 场景，主机 `gcc -Wall -Wextra -Werror` 全部 8 个场景（`smem`/`glink_qrtr`/`rmtfs`/`qmi`/`tftp`/`wds`/`ipa_qmi`/`wms`）通过；`scripts/verify-build-gates.sh --static` PASS；`cellular-dylib` 工作流 `macos-15-intel` job 成功编译并签名三个 arm64e dylib。
- **待真机**：按 `docs/DADA_NETWORK.md` §短信与电话 UI 测试短信收发、`/dev/hakios-sms`、Phone.app 打开与既有振动/声音/触控/GPU 回归；VoLTE/IMS、VoNR 与真实通话未实现。
