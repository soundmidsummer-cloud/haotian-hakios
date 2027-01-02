# M2 隔空投送（AirDrop / BT 6.0 / AWDL）实机移植与排障记录（2026-12-29 ~ 2026-12-31）

- **最新主线基线（已同步 `main`）**：**`64ed7b2`**（`199 kernel + 8 OpenCore = 207` 补丁；在 M1 100% 闭环基线 `c4eb961` 与 M2-A 初始基线 `6248d09` 上持续演进，完整后期里程碑见 §7）。
- **测试边界**：全程**纯 RAM 引导零刷写**（`boot-uefi-adb-aid8023-13g.img` + `UEFI000001` 常驻 ADB），不触碰任何手机分区；私有固件与完整串口日志均留存于仓库外 `F:\ios-haotian\work\`，严禁入库。
- **当前验收结论速览（截至 `64ed7b2`）**：
  - **✅ 已真机验证通过（PASSED）**：
    1. **M2-A 蓝牙 6.0、开关、SSP 配对与 A2DP 耳机音频播放（`6248d09` → `8a89136` → `25639ec` → `c4de3f2`）**：WCN7861 8 Mbps BT 6.0 + `H4:POSIX` + `BT_Q_ACI_VSC` + `Keychains` + `BTAudioHALPlugin.driver` + `bluetoothaudiod` + `BTServer.avrcp` 零崩溃稳定运行；设置页蓝牙开启/关闭变灰不回弹不闪退/重开重扫列表、小米电视 6 位 SSP 配对码、**蓝牙耳机配对连接与音乐/视频音频切至耳机正常发声（控制中心显示耳机图标，双扬声器不回退）**。
    2. **照片分享面板卡死（`0x8badf00d`）彻底解决（`e6acb3c` / `6248d09`）**：照片点击分享秒开不卡死。
    3. **Wi-Fi 长时稳定与切换彻底修复（`c4de3f2`）**：AWDL 空闲期收割 `rxdma_err_dst_ring[0]` 彻底消除 RXDMA 512 缓冲耗尽掉线 / 「无法加入」（20+ 分钟 `link_lost=0`、`refill free 283..296`，重连正常）；同轮实机验收 **Apple 地图与 Safari 浏览器定位正常显示**。
    4. **M2-B 隔空投送双频发送全面打通（`886462a` + `64ed7b2`）**：5 秒 AWDL 静默宽限（`dwell wait p50` `1019 ms -> 13 ms`、`peers > 0 = 100%`）+ **RFC 8200 IPv6 分片**（`1,088+` 次 `1495 B` QUIC 分片为 `≤ 968 B` 802.11 绕过 WCN7861 `1024 B` 离信道硬上限）；机主实测确认 **5 GHz 本机 → iPhone（发现极快、弹窗/验证码正常、传完且连发第 2 次仍可找到对方）与 2.4 GHz 本机 → iPhone 发送均顺利完成**。
  - **🟡 部分通过 / 遗留待收口（OPEN）**：
    1. **M2-B 隔空投送接收端（另一台 iPhone → 本机）**：`64ed7b2` 实测 5 GHz 下对端提示「未找到用户」、2.4 GHz 下对端可找到本机并 4 次完成 `49970` TCP 握手但本机未拉起 `SharingViewService` 弹窗而一直等待（早期 `07908b9` 曾实测通过 2.4 GHz 接收弹窗+验证码快速收图）；详见 §7.3。
    2. **蓝牙遗留项（2027-01-01/02 后续更新）**：**蓝牙耳机音量调整、BT UART 自动恢复 + `BT_Q_NO_SCO`、连接蓝牙耳机时语音备忘录自动回退本机麦不断连，以及开关蓝牙/耳机开关后自动重连（`BT_Q_PAGESCAN`）均已于 `47fb23e`（`kernel-0228`）与 `d195f9f`（`kernel-0233`）实机验收通过**；当前仍遗留与另一台 iPhone 经典蓝牙直连配对超时无弹窗，以及蓝牙耳机 HFP/SCO 麦克风与通话音频未实现（由 `BT_Q_NO_SCO` 保护防卡死）。

> 注：下方 §1–§6 为 `6248d09` 初始阶段记录（保留原始排障证据链），§7 为 2026-12-30 至 `64ed7b2` 的最新实机验收与剩余项。

---

## 1. 提交与补丁演进链（`8df3e41` → `e6acb3c` → `6248d09`）

| 提交 SHA | 核心改动 | CI 运行记录（全部 `success`） |
| --- | --- | --- |
| **`8df3e41`** | 新增 [`patches/kernel-0187-m2-bt-state-and-awdl-core.patch`](../patches/kernel-0187-m2-bt-state-and-awdl-core.patch)（修复 `kern.hakios.bt_state` 与 `BoardBluetooth` 回退 MAC、移植内核 `awdl0` / `IO80211P2PInterface` / `HakiosAwdlClient` 与 `apple80211` AWDL ioctl 路由）、[`tools/nw_awdl_haotian.c`](../tools/nw_awdl_haotian.c) 与 [`tools/mk-ath12k-haotian.sh`](../tools/mk-ath12k-haotian.sh)（WCN7861 `ath12k` AWDL 分时通道驻留与原始 802.11 Action/数据帧收发） | 初轮 `check` 暴露 `wifi_sm8750_test.c` 缺弱符号桩（于 `e6acb3c` 修复）；上机暴露 23G90 `bluetoothd` H4:POSIX 差异与照片分享 `0x8badf00d` |
| **`e6acb3c`** | 新增 [`patches/kernel-0188-m2-bt-h4posix-and-awdl-weak.patch`](../patches/kernel-0188-m2-bt-h4posix-and-awdl-weak.patch)：`BoardBluetooth.cpp` 注册 `"BSD Name"="uart.bluetooth"` 与 `transport-encoding=1`；`bt_host.c` 创建 `/dev/uart.bluetooth` 与 `/dev/cu.bluetooth` 并匹配低 16 位 `0x5412`；`apple80211.c` 在无 `awdl0` 时保持 13 字节 `CARD_CAPABILITIES`（保 `apple80211_test`）、有 `awdl0` 时上报 21 字节 + bit 32；`inject_bluetool.c` 缩短等待上限至 25 s 并返回 `manufacturer=15`；`inject26.c` 为 `SharingUIService` 增加守卫；`wifi_sm8750_test.c` 补齐 `hakios_awdl_*` 与 `read_random` 桩。同步更新 [`tools/mkxpc.c`](../tools/mkxpc.c)（`com.apple.bluetoothd.plist` 注入 `BT_HCI_TRANSPORT=H4:POSIX`、`BT_CHIP=ACI BT`、`OS_ACTIVITY_DT_MODE=YES`；将 `Photos` 与 `SharingUIService` 置入 `@apps` 头部防截断）与 [`scripts/pack-darwin26-boot.sh`](../scripts/pack-darwin26-boot.sh) | `kernel` `52540311656` ✅<br>`check` `52540311460` ✅<br>`annibale-metal` `52540311514` ✅<br>`cellular-dylib` `52540311620` ✅ |
| **`6248d09`** | 新增 [`patches/kernel-0189-m2-bt-aci-vsc-reply.patch`](../patches/kernel-0189-m2-bt-aci-vsc-reply.patch)：`drivers/board/bt_hci.h` 新增 `BT_Q_ACI_VSC`（`0x100`，纳入 `BT_Q_DEFAULT=0x1ff`），为 23G90 `BT_CHIP=ACI BT` 未知厂商 VSC 返回至少 9 字节并在 `ev[7]` 回显子操作码（对齐 K90 `annibale_bt_ios.c`）；更新 `workbench/bt_hci_test.c` 保留 Broadcom 精确校验并新增 `BT_Q_ACI_VSC` 单测。更新 [`scripts/pack-darwin26-boot.sh`](../scripts/pack-darwin26-boot.sh) 内置 `var.skel` 补齐 `/private/var/Keychains`（`755 64:64`）、`/private/var/db/bluetooth`、`/private/var/root/Library/Keychains`、`/private/var/mobile/Library/{Bluetooth,Keychains}`；同步更新 [`scripts/test-m1-iris-vt.py`](../scripts/test-m1-iris-vt.py) | `kernel` `52546172213` ✅<br>`check` `52546172494` ✅<br>`annibale-metal` `52546172417` ✅<br>`cellular-dylib` `52546172199` ✅ |

---

## 2. 实机四连排障闭环（已全部解决）

1. **`8df3e41` 照片点击分享卡死（4× `0x8badf00d` 看门狗强杀）**：
   - **根因**：`bluetoothd` 启动循环阻塞 CoreBluetooth 同步 XPC 栅栏，且 `@apps` 超过 2,800 B 截断导致 `Photos` 与 `SharingUIService` 未加载 `libhakios-statusbar.dylib`（`cb_barrier.c`）。
   - **修复（`e6acb3c`）**：在 `mkxpc.c` 的 `seed_apps[]` 头部固定 `Photos` 与 `SharingUIService`，在 `pack-darwin26-boot.sh` 显式写入 `inject.conf` 并把 `SharingUIService` 纳入 `libhakios26.dylib`。
   - **验证（`6248d09`）**：机主实测确认照片点击分享正常打开，无卡顿与 `0x8badf00d`。
2. **`8df3e41` `bluetoothd` 读完 `FindLocalMacAddress` 后静默退出**：
   - **根因**：iOS 26.6.2 (23G90) `bluetoothd` 需要 `BT_HCI_TRANSPORT=H4:POSIX`、`BT_CHIP=ACI BT` 环境变量，依赖 `/dev/uart.bluetooth`、`"BSD Name"="uart.bluetooth"`、`transport-encoding=1` 以及 `BlueTool` 返回 `manufacturer=15`。
   - **修复（`e6acb3c`）**：`kernel-0188` + `mkxpc.c` 补齐上述节点、属性与环境变量。
3. **`e6acb3c` `bluetoothd` 启动期报 `reason=130` Keychain 失败（`Identity Root result 5`）**：
   - **根因**：`pack-darwin26-boot.sh` 内置 `var.skel` 缺少 `/private/var/Keychains`，导致 `securityd` 无法创建 `keychain-2.db`。
   - **修复（`6248d09`）**：`var.skel` 补齐 `/private/var/Keychains`（`755 64:64`）及蓝牙/密钥链目录；实机 `boot1.log` 显示 `IRK`/`DHK`/`IR` 均顺利落库。
4. **`e6acb3c-kc` `bluetoothd` 在 `Stack/vsc/aci/aci_vsc.c:135` 触发 `SIGABRT`**：
   - **根因**：在 `BT_CHIP=ACI BT` 模式下，未知 ACI VSC（如 `BD_VSC_LE_META_ENA_FEATURES`）返回 0 字节负载触发断言 `ByteStream_NumReadBytesAvail(*pBs) >= 1`。
   - **修复（`6248d09`）**：`kernel-0189` 增加 `BT_Q_ACI_VSC`（`0x100`，`bt_quirks=0x1ff`）返回 ≥9 字节并回显 `ev[7]=sub`。实机 `bluetoothd[204]` 零崩溃常驻。

---

## 3. `6248d09` 真机实测已验证通过项（纯 RAM 证据）

- **纯 RAM 产物**：`F:\ios-haotian\work\boot-m2-6248d09\m2-6248d09.xnup`（`38,104,824 B`，`36.34 MiB`，`sha256=9b63f688000f09ec...`）、`boot-m2-6248d09.img`（`14,966,784 B`，`sha256=647e5994137dc983...`），`pack_record.py verify --gates` 全绿。
- **M2-A 蓝牙 6.0 实机日志证据（`m2-6248d09-boot1.log` / `boot2.log` / `airdrop-test.log`）**：
  - 内核注册：`bt: service "bluetooth" registered (BSD Name uart.bluetooth, address 96:0e:a2:ff:36:9d, transport H4:POSIX)`，`bt_quirks=0x1ff`。
  - 长期稳定零崩溃：`bluetoothd[204]` 全程 **0 次崩溃 / 0 次断言**；`airdrop-test.log L10827` 实测：`bt: 382 packets to the controller, 2672 from it, 777 answered here; dropped 0 bytes to it, 0 packets from it; channel open`。
  - BLE 扫描与真实空中帧接收：`Scan state change: Idle(1) -> Starting(2) -> Scanning(3)`，持续收到周边真实 Apple Continuity/iBeacon `id:4C` 广播（例如 `L11579: Setting mfgr data:4C 00 10 05 79 1C AC 13 04 len:9 id:4C`）。
  - AirDrop BLE 广播与扫描均已激活：`sharingd`（`pid:46`）持续发起 `SharingAirDrop scan`（`com.apple.Sharing.AirDrop`，`L3489/L5270/L6979/L8083/L9015/L10084/L11118`），并成功开启 Apple Continuity Type `0x05`（AirDrop）BLE 广播：
    - `L4379/L6468`: `Received 'start advertising' request from session "CBStackAdvertiserNC-0x7AAD001E", with manufacturer data [ 17 FF 4C 00 05 12 40 2D 59 61 00 00 ... ]`
    - `L4365/L6474`: `[1] Starting Non Connectable Advertising instance Apple Types [ 5 ], interval=30ms / 181.25ms`
    - `L4388/L6483`: `Started advertising successfully status=0` → `Advertising state change: Starting(1) --> Advertising(2) stack:ON`
  - **机主主观验收**：**「设置 → 蓝牙」显示开启并正常列出周边蓝牙设备**；**「照片 → 任选照片 → 分享」正常打开不卡死**。
- **内核 `awdl0` 基础挂载正常**：
  - `L171-L172`: `HakiosWLAN: published IO80211P2PInterface awdl0` / `net: awdl0 attached (3a:8e:65:5a:d6:a2), parent en0`。
  - `boot1.log L3480`: `HakiosWLAN: awdl0 event listener registered`（`wifip2pd[142]` 成功连接内核 `HakiosAwdlClient`）。
  - `L2383`: `hakios26: SpringBoard: SFAirDropDiscoveryController init guard installed (AWDL native mode)`。

---

## 4. 未解决项分析：M2-B 隔空投送双向显示「无人 / 未找到用户」

根据完整留存的 `m2-6248d09-boot1.log`、`m2-6248d09-boot2.log` 与 `m2-6248d09-airdrop-test.log` 交叉取证，已锁定三条高价值根因线索：

1. **线索一（最关键）：AirDrop 测试窗口内 `wlan8750` / `ath12k` 发生扫描与关联持续超时，且 `ath12k` 不再输出任何日志**
   - 在早期 `m2-6248d09-boot2.log L8784`，Wi-Fi 扫描完全正常：`wlan8750: sta_scan done (bss=53)`。
   - 但在机主执行隔空投送测试的 `m2-6248d09-airdrop-test.log` 窗口（`23:18:28–23:20:34`）内，Wi-Fi 射频侧全面超时：
     - `L5255`: `wlan8750: scan timeout`
     - `L5257-L5258`: `apple80211: join(v2): ver=1 mode=2 auth=0x1/0x8 ssid_len=4 ...` → `wlan8750: sta_join(ssid_len=4 sec=1)`
     - `L7597`: `wlan8750: sta_join timed out`
     - `L8668` / `L9792` / `L11064`: 连续 3 次 `wlan8750: scan timeout`
   - **关键异常**：自 `L5255` 至日志末尾 `L11584`，整个窗口内出现 **0 行 `wifi8750/ath12k:` 输出**（连 `wifi: scan starts` 都没有）。这强烈指向 `haotian_wifi_thread` 或 `ath12k` 驱动在 `boot2` 之后、测试窗口之前进入了阻塞/卡死状态——高度怀疑是首次 AWDL 通道切换（`nw_awdl_haotian.c`）或蓝牙+Wi-Fi 并发 WMI/扫描路径导致工作线程挂起，进而同时阻断了 `en0` 与 `awdl0`！
2. **线索二：测试窗口内 0 次 `awdl0` ioctl（`96/97/117/120/134/415`）与 0 行 `lx: AWDL dwell`**
   - 尽管 `awdl0` 已发布、`wifip2pd` 已注册事件监听器且 `sharingd` 已在 BLE 侧开启 AirDrop 广播（Type `0x05`）与扫描，但在 `23:18:28–23:20:34` 窗内未观测到任何 `AWDL_PEER_SERVICE_REQUEST` 或 `lx: AWDL dwell`。
   - 存在两种可能（需下一轮无刷屏日志直接区分）：① 首次 AWDL 请求在环形缓冲区回绕前已触发并卡死了 `haotian_wifi_thread`；② `wifip2pd` / `sharingd` 在 `awdl0` `IFF_UP`、`SIOCSIFLLADDR`、某条缺失的 `IO80211P2PInterface` ioctl 或未开启 Wi-Fi 关联前未下发 `AWDL_PEER_SERVICE_REQUEST`。
3. **线索三：`bluetoothd` `OS_ACTIVITY_DT_MODE=YES` 刷屏冲刷 1.3 MiB 环形缓冲区**
   - `bluetoothd` 现已稳定运行，但 `com.apple.bluetoothd.plist` 中仍保留 `OS_ACTIVITY_DT_MODE=YES`，每秒向控制台打印大量 `[Server.LE.Scan]` 匹配规则，每分钟消耗 ~1 MiB 环形缓冲，恰好把 `boot2`（`bss=53`）到 `23:18:28` 之间 `ath12k` 失活与 `wifip2pd` 首次交互的现场冲出缓冲。
4. **次级观察（待并查）**：
   - `L11131` / `L11509` 出现 `VSC BD_VSC_LE_META_CONFIG_ADV_MATCHING_ADDRESS_LIST, not supported` 与 `VSC BD_VSC_OLYMPIC_ADV_DUPLICATE_FILTER_BYPASS_CONFIG, not supported`。虽然 `bluetoothd` 已收到真实 OTA `4C 00 10 05 ...` 广播，但仍需确认另一台 iPhone/Mac 的 AirDrop Type `0x05` 广播是否被 `sharingd` 正常接收，以及本机发出的 Type `0x05` 广播能否被对端触发 AWDL 探测（对端若收到 BLE Type `0x05` 广播后切至 AWDL 信道 6/44/149 却收不到本机 AWDL PSF/MIF 帧，也会表现为「未找到用户」）。

---

## 5. 下一次分析与修复优先级清单

1. **先清日志噪音、保现场**：
   - 从 `tools/mkxpc.c` 的 `com.apple.bluetoothd.plist` 移除 `OS_ACTIVITY_DT_MODE=YES`（保留 `BT_HCI_TRANSPORT=H4:POSIX` 与 `BT_CHIP=ACI BT`）。
   - 为 `com.apple.wifip2pd.plist`（及必要时 `com.apple.sharingd.plist`）打开精简诊断输出，并在 `wifi_sm8750_wlan.c` / `apple80211.c` / `nw_awdl_haotian.c` 为 `awdl0` 每次 ioctl、`IFF_UP`、`haotian_wifi_thread` 状态与 `ath12k` AWDL 进入/退出加上低频关键日志。
2. **首要根治 `wlan8750` / `ath12k` 失活卡死**：
   - 核查 `tools/nw_awdl_haotian.c` 与 `drivers/board/wifi_sm8750.c` / `wifi_sm8750_wlan.c`：检查 `haotian_wifi_thread` 是否会在 `awdl_dwell`、`ath12k_wmi_vdev_create` / `scan_stop` / `channel_switch` 或 BT 并发共存路径中死等完成量/互斥锁；验证关闭 `wifi_awdl` 对比时 `en0` 是否永不超时，从而 100% 确认卡死归因。
3. **打通 `wifip2pd` → `awdl0` → `ath12k` 真实空中帧收发**：
   - 对照 K90 `nw_awdl.c` 与 `apple80211.c` 检查 `wifip2pd` 在 iOS 26.6.2 (23G90) 下发的前置 ioctl 序列、`awdl0` link-local IPv6（`fe80::`）与 `mDNSResponder` 在 `awdl0` 上的 `_airdrop._tcp` 注册。
   - 验证本机与邻近 iPhone/Mac 在信道 6 / 44 / 149 上完成双向 AWDL PSF/MIF 同步与 `_airdrop._tcp` 发现，最终验收双向照片隔空投送传输。

---

## 6. 仓库外已归档实机日志与产物清单（不入 git）

全部留存于本机 `F:\ios-haotian\work\`，供下次直接复盘：

| 目录 / 文件 | 大小 | 行数 | SHA-256（前 16 位） | 说明 |
| --- | --- | --- | --- | --- |
| `boot-m2-6248d09/m2-6248d09-boot1.log` | `312,729 B` | `3,645` | `897ceb9606fe38fd` | `6248d09` 早期启动：`bt_quirks=0x1ff`、`awdl0` 挂载、`Keychains` 落库、`HakiosWLAN: awdl0 event listener registered` |
| `boot-m2-6248d09/m2-6248d09-boot2.log` | `1,330,392 B` | `13,486` | `e04073f7c738a460` | `6248d09` 进桌面后：`bluetoothd[204]` 活体零崩溃、BLE 扫描与空中 `id:4C` 帧、`wlan8750: sta_scan done (bss=53)` |
| `boot-m2-6248d09/m2-6248d09-airdrop-test.log` | `1,328,485 B` | `11,578` | `35739e1e54cd4f80` | `6248d09` 完整复测日志（蓝牙设备列表 + 照片分享面板 + 双向隔空投送）：含 BLE Type `0x05` 广播 `status=0`、`bt: 382 TX / 2672 RX / 0 drop` 及 `wlan8750` `scan timeout` / `sta_join timed out` 现场 |
| `boot-m2-6248d09/m2-6248d09.xnup` | `38,104,824 B` | — | `9b63f688000f09ec` | `6248d09` 纯 RAM 引导载荷（`36.34 MiB`） |
| `boot-m2-6248d09/boot-m2-6248d09.img` | `14,966,784 B` | — | `647e5994137dc983` | `6248d09` 纯 RAM `boot.img` |
| `boot-m2-e6acb3c-kc/m2-e6acb3c-kc-boot3.log` | `791,730 B` | `6,484` | `d0d8623e7c4f0f53` | `e6acb3c` + Keychain 诊断：`aci_vsc.c:135` `SIGABRT` 定位日志 |
| `boot-m2-e6acb3c-kc/m2-e6acb3c-kc-boot4.log` | `1,326,863 B` | `9,963` | `787a5c5900d14ad9` | `e6acb3c` + Keychain 续抓日志 |
| `boot-m2-8df3e41/m2-8df3e41-share-hang2.log` | `1,330,421 B` | `13,195` | `79372fd69db04ce0` | `8df3e41` 照片分享 4× `0x8badf00d` 卡死定位日志 |

---

## 7. 2026-12-30 后续演进与真机里程碑固化（`8a89136` → `23edcd4` → `07908b9` → `c4de3f2`）

在 `6248d09` 之后，经连续 7 轮纯 RAM 真机验证（统一采用含 `loader.efi 8b143d0e`、`acoustic-id 8023`、13 GB RAM 与 `usb-driver 667461ae` 的 `boot-uefi-adb-aid8023-13g.img`），M2 蓝牙音频、Wi-Fi 长时稳定性、定位以及 AirDrop 收发取得以下关键固化成果：

### 7.1 已实机验证通过项（PASSED — 2026-12-30）

1. **蓝牙 6.0 开关、SSP 配对与 Classic A2DP 蓝牙耳机音频（`8a89136` / `25639ec` / `07908b9` / `c4de3f2`）**：
   - `8a89136` 修复蓝牙关闭/重开回弹与闪退（设置页关闭正常变灰、重开正常重扫设备列表）。
   - `25639ec` 实机连接小米电视正常弹出 6 位 SSP 配对码。
   - `07908b9` + `c4de3f2` 在 `tools/mkxpc.c` 中放行 `BTAudioHALPlugin.driver`（`783,888 B`）、提升 `com.apple.bluetoothaudiod.plist` 与 `com.apple.BTServer.avrcp.plist` 为核心作业，并在 `g_native_bt` 下解除 `BTServer` 拒绝规则（配合 `pack-darwin26-boot.sh` 对 `pandora_sink` 的 BT 服务放行）。
   - **`c4de3f2` 真机实测确认**：配对连接蓝牙耳机后播放视频/音乐，**声音成功切换至蓝牙耳机正常播放，控制中心音频输出图标正常显示耳机**，且外放扬声器（`acoustic-id 8023`）与断开恢复均保持正常。
   - **遗留微调项**：耳机连接期间滑块/按键音量调节尚未改变耳机音量（待后续专项核查 `BTAudioHALPlugin` Absolute Volume / Software Volume 与 `BTAvrcp` 联动）。
2. **Wi-Fi 长时运行稳定性彻底修复（`c4de3f2`）**：
   - **根因（`m2-07908b9-wifidrop.log` 实锤）**：WCN7861（`rxdma1_enable=false`）的 STA REO 路径与监听目的环 `rxdma_err_dst_ring[0]` 共用 512 槽位 `rx_refill_buf_ring`。AWDL 静默退出后硬件仍持续向 `rxdma_err_dst_ring[0]` 写入约 10 帧/秒，无人收割导致 `dmaerr` 涨至 `351`、`rx rings refill free` 耗尽至 `511/512`，引发断联及重连收不到 4-way EAPOL M1（「无法加入」）。
   - **修复与实机验证**：`tools/mk-ath12k-haotian.sh` 在 `nw_wifi_step()` 中于非监听空闲期自动调用 `ath12k_wifi7_dp_rx_mon_dest_drain(ar)` 并在空槽 > 3/4 时强制补齐。**`c4de3f2` 实机复测（`m2-c4de3f2-retest.log`，17,074 行，20+ 分钟含双频切换）实测 `link_lost=0`、`rx rings refill free` 稳定在 `283..296`、`dmaerr` 保持 `0..9`**，彻底消除长时掉线与「无法加入」。
3. **地图与浏览器定位（`c4de3f2` 实机确认）**：
   - **机主实机验收确认**：Apple 地图定位正常显示、Safari 浏览器正常显示当前位置。（注：串口仍可见后台 `gpsd` 偶发 `SIGABRT` 重启，不影响当前地图/浏览器定位，后续单独收口。）
4. **隔空投送（AirDrop）收发链路里程碑（`23edcd4` / `07908b9` / `c4de3f2`）**：
   - `23edcd4`：64 槽无锁 SPSC RX 环（`NW_AWDL_DATA_RING=64`，实测 `ring_full=0`）+ `kernel-0198` `awdl0` RX TCP MSS=864 钳制（TCP 938 B 帧达成 0 次 `status 1` 失败）。
   - `07908b9`：放通 `SharingViewService` / `AirDrop` 守卫与 `WMI_SCAN_PRIORITY_HIGH`（`dwell wait` 中位数降至 `14 ms`），**实机验证 2.4 GHz 接收（iPhone → 本机）正常弹窗 + 验证码 + 快速收图**。
   - `c4de3f2`：`kernel-0200` 默认关闭 `awdl_udp_cap`（恢复 `1262 B` QUIC Initial 放行）+ `WMI_VDEV_PARAM_FRAGMENTATION_THRESHOLD=2346` + 三信道轮询，**实机验证 2.4 GHz 发送（本机 → iPhone）正常发现用户并完成发图**。

### 7.2 `886462a` & `64ed7b2` 真机突破：5 秒静默宽限 + RFC 8200 IPv6 分片打通双频发送（2026-12-30）

1. **`886462a`（5 秒静默宽限消除 `1019 ms` ROC 冷启动死循环，CI `kernel 52750531850` ✅ / `check 52750531830` ✅）**：
   - **根因（`m2-c4de3f2-retest.log` 实锤）**：`en0` 在 `5300 MHz` 关联时，`wifip2pd` 瞬态刷新服务导致 `awdl_svc.length` 短暂归零，`nw_awdl_run()` 立刻调用 `nw_awdl_quiesce()` 销毁 `vdev 1/2`，次轮重建冷启动 ROC 耗时 `1018–1185 ms`（`p50=1019 ms`，148/161 次 dwell 停在 `2437 MHz`）。
   - **修复与实机数据（`m2-886462a-retest.log`，`13,795` 行）**：在 [`tools/nw_awdl_haotian.c`](../tools/nw_awdl_haotian.c) 加入 `idle_since_us` 5 秒宽限与三信道轮询延续，实机 `DWELLS=465`、`freqs={'5745': 325, '2437': 133, '5220': 8}`、`with_peers=443/465 (95.3%)`、`vdev2_del=2`、**`dwell wait p50` 由 `1019 ms` 骤降至 `13 ms`（`min=7 ms`）**，`DECAP 1096/1503`、`ring_full=0`。
   - **同时实机锁死 QUIC 发送失败的唯一硬卡点**：`m2-886462a-retest.log` 统计显示，WCN7861 Peach v2（`QCC2072`）的 `WMI_OFFCHAN_DATA_TX_SEND_CMD` 存在 **`1024 B` 802.11 帧长硬上限**——所有 `≤ 970 B` 帧（`100..964 B`）100% 返回 `status 0`（`< 1 ms` 完成），而所有 `> 1024 B` 帧（`1092 / 1130 / 1235 / 1288 / 1520 / 1521 B` QUIC Initial/Handshake/1-RTT）100% 挂死至 ROC 取消并返回 `status 1`（累计 119 次失败，即使已设 `rts_threshold=2347` 与 `frag_threshold=2346` 仍无法规避）。
2. **`64ed7b2`（RFC 8200 §4.5 IPv6 分片发送路径，CI `kernel 52756673910` ✅）**：
   - **修复方案（[`tools/nw_awdl_haotian.c`](../tools/nw_awdl_haotian.c) `send_eth_packet()`）**：对发往 `awdl0` 且 `> 942 B` 以太网长度的 IPv6（UDP/TCP/ICMPv6）报文，按 RFC 8200 §4.5 的 8 字节对齐 `880 B` 载荷块拆分为标准 IPv6 分片（`Next Header = 44`，单片最大 `942 B` Ethernet = **`968 B` 802.11**，严格低于 `1024 B` 固件上限），并在同一 50 ms AWDL dwell 内背靠背发完，单 dwell 最大突发数由 `16` 提至 `32`，对端 iPhone/Mac 的 XNU `frag6_input` 透明重组为完整 `1262 B` / `1495 B` QUIC UDP 报文；同时在 [`tools/mk-ath12k-haotian.sh`](../tools/mk-ath12k-haotian.sh) 将大包日志阈值调至 `900 B` 并在 [`scripts/test-m1-iris-vt.py`](../scripts/test-m1-iris-vt.py) 补充契约测试。
   - **实机验证通过项（`m2-64ed7b2-retest.log`，`14,229` 行，纯 RAM 实测）**：
     - **5 GHz 本机 → 另一台 iPhone（PASSED）**：机主实测确认**发现速度很快、对端正常弹窗并核验验证码、照片完整传完，且连续发第 2 次仍能正常找到对方**；
     - **2.4 GHz 本机 → 另一台 iPhone（PASSED）**：机主实测确认**照片顺利完整传完**；
     - **实机内核指标**：全过程完成 **`1,088+`** 次 `1495 B` / `1311 B` 全 MTU QUIC IPv6 分片（`AWDL ipv6 frag #832..#1088 err=0`），`968 B` 离信道发送成功，`peers > 0` 达 **`279 / 279 (100%)`**，Wi-Fi 长时稳定不掉线且双频切换正常。

### 7.3 剩余唯一未闭环项：另一台 iPhone → 本机（接收端）

- **实机现象（`64ed7b2`）**：
  - 5 GHz 下另一台 iPhone 提示「未找到用户」；
  - 2.4 GHz 下另一台 iPhone 可以找到本机，但发起发送后一直显示「等待中」，本机无接收界面弹出。
- **日志现场证据（`m2-64ed7b2-retest.log`）**：
  - 对端 iPhone 已 **4 次**成功连接本机 `49970` 端口（`61545 / 61547 / 61548 / 61549 → 49970`）并全部完整走完 TLS 与 5 轮 TCP 控制/配对交互（直至 `rx 562 / tx 840 / rx 306 / tx 170 / rx 86` ACK）；
  - 但本机全程未拉起 **`com.apple.SharingViewService`**（对照此前 `07908b9` 成功弹窗并快速收图时，`wifid` 会话列表中明确出现 `"com.apple.SharingViewService"`）。
- **下一步**：已就地重打诊断包 `F:\ios-haotian\work\boot-m2-64ed7b2\m2-64ed7b2-sdiag.xnup`（内核与 `64ed7b2` 完全一致，开启 `exec_env=sharingd,rapportd,SharingViewService,AirDrop:OS_ACTIVITY_DT_MODE=1` 并将 `rapportd` 接入控制台），下次纯 RAM 引导抓一次接收端现场 `os_log` 即可直接锁定并修复接收端弹窗与 5 GHz 发现问题。

### 7.4 仓库外新增归档日志（不入 git）

- `F:\ios-haotian\work\boot-m2-07908b9\m2-07908b9-retest.log`（`13,402` 行，2.4 GHz 快速收图验证）
- `F:\ios-haotian\work\boot-m2-07908b9\m2-07908b9-wifidrop.log`（`13,791` 行，RXDMA 511/512 饿死定位）
- `F:\ios-haotian\work\boot-m2-c4de3f2\m2-c4de3f2-ready.log` & `m2-c4de3f2-retest.log`（`17,074` 行，`link_lost=0`、BT A2DP 耳机出声、地图/浏览器定位及 1019 ms quiesce 死循环定位）
- `F:\ios-haotian\work\boot-m2-886462a\m2-886462a-ready.log`、`m2-886462a-retest.log`（`13,795` 行，`dwell wait p50 = 13 ms`、锁定 WCN7861 `> 1024 B` 离信道发送 119 次 `status 1` 硬上限）& `m2-886462a-retest2.log`（`13,318` 行）
- `F:\ios-haotian\work\boot-m2-64ed7b2\m2-64ed7b2-ready.log`（`2,665` 行）& `m2-64ed7b2-retest.log`（`14,229` 行，5 GHz 与 2.4 GHz 本机发送全面验收通过、`1,088+` 次 IPv6 分片、接收端 4 次 `49970` 握手与 `SharingViewService` 未拉起现场）
