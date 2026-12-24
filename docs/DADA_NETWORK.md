# 小米 15 Pro 无线和蜂窝联合验证

以 haotian 的 e889a39 为基线。参考 [小米 15 dada V97i](https://drive.google.com/file/d/1t5vUOPNpAHzflbBnh8gwPRzOg80c8Phz/view) 的 current/wifi/nw_sta.c、wmi.c 和 versions/dada-port97i/hakios_nx789j_modem.c。下载归档 SHA256 为 6ce70c41555937d01c8f8828f75af6bb34576187fcfe8c13753bd36f7f5d9533。保留 haotian 板级供电、PCIe、IPA 端点、固件选择和触摸配置。未导入 dada 的固件、校准数据、二进制文件或 CommCenter 桥接。参考项目的独立注册结果不能证明 iOS 数据连通。

## 从源码构建

执行仓库原有的 kernel 工作流。0093、0094 和 tools/mk-ath12k-haotian.sh 的站点及首扫补丁需一起构建。使用本分支相同提交的产物和自己已验证的身份、显示、根卷配置。不要复用旧内核。默认关闭两路无线。可用 bash scripts/pack-darwin26-boot.sh --print-radio-args 加下表的参数预览，正式打包时去掉 --print-radio-args。不要重复在 --extra-args 中指定同名开关。

|顺序|额外参数|真机通过条件|
|---|---|---|
|桌面| `--wifi-stage 0 --cellular off` |锁屏可见，滑动响应，桌面可打开应用|
|WLAN| `--wifi-stage 4 --cellular off` |en0 首扫、WPA2 关联、DHCP ACK、网关、DNS 和 HTTPS，关闭重开后可重连|
|独立注册| `--wifi-stage 0 --cellular register` |不启用 IPA，记录 SIM READY、NAS 注册、信号和持续在线状态|
|移动数据| `--wifi-stage 0 --cellular data` |可产生流量费用。验证 IPA 就绪、DPM 打开、WDA raw IP/QMAP、WDS 有效 IPv4、en1 DHCP 和实际 DNS/HTTPS 收发|
|共存| `--wifi-stage 4 --cellular data` |关闭 Wi-Fi 后新连接走蜂窝，重新开启后切回 Wi-Fi，检查路由、DNS、温度和重连|

只做 RAM 临时启动。不要刷写分区或修改 EFS/NV。异常发热或无线固件反复重启立即停止。画面卡住先排查桌面。日志删去身份、密钥、运营商标识及网络地址。移动数据模式使用已有 en1 路径。短信走 QMI WMS（`modem_sm8750.c` → `/dev/hakios-sms` → `libhakios-sms.dylib`）；电话界面由 `libhakios-calls.dylib` 的 CallKit provider 支撑，但 VoLTE/IMS 语音尚未实现（没有 `/dev/hakios-voice`，拨号会明确失败），也不含 VoNR。外部回显与 DNS 探测仅在开启 modem_ipa_data_trace 时运行。

## 离线检查

- 在补丁已应用的环境执行 bash scripts/verify-build-gates.sh --static。内核 workbench/run.sh 覆盖 modem_sm8750_test wds、cell_driver_test、nas_test、wifi_sm8750_test、station_test、apple80211_test。
- 在 Linux 对生成目录执行 CC=gcc bash scripts/test-wifi-station.sh work/ath12k-build。模拟第一次扫描返回 -EAGAIN，等待 1.5 秒后仅重试一次。覆盖两种封装和重连。故障恢复最多执行两次固件重启，超时日志增加 HTC 端点和剩余 credits。
- 蜂窝测试模拟错误端点、过期响应、重复结果、截断应答、NO_EFFECT、WDS 服务撤销与重开、IPv4 和 DNS 更新。主机测试不覆盖真实射频、基带固件、运营商策略或实际路由。


## 短信与电话 UI（2026-12-22，`kernel-0096` + `libhakios-sms` / `libhakios-calls`）

以 `c9e09b2` 为基线（接在 `3ea62d8` 之后）。短信和电话用户态组件参考本地 `ios-hyper`（Xiaomi 17 Pro Max / iOS 27，`components/sms`、`components/calls`）的已验证结构，适配 haotian（SM8750 / iOS 26 23G90）的基带驱动和启动参数；不复制其设备树、固件或 CommCenter 桥接。

### 1. 内核：QMI WMS 与 `/dev/hakios-sms`（`patches/kernel-0096-modem-sms-wms.patch`）

- `drivers/board/modem_sm8750.c` 新增 QMI WMS 客户端（service 5），在 step 9 与 DMS/NAS/UIM/WDS 一起打开，不改变既有 IPA/数据/注册流程。
- 启动时发送 Set Event Report（0x01，新消息通知）、Set Routes（0x32，收到的短信保留并通知、状态报告透传）、List Messages（0x31，SIM 与 modem 两个存储）、读取已有消息；收到新消息通知或新消息透传时用 Raw Read（0x22）取回 TPDU；收到并透传时回 Send Ack（0x37）。
- 写入 `/dev/hakios-sms` 的 `S <TPDU hex>` 走 Raw Send（0x20）；被网络临时拒绝时按 HyperOS 的 RIL 行为最多重试一次。`modem_sms_off=1` 可关闭 WMS 与节点；设备节点权限 0666。
- 新增 sysctl：`kern.hakios.sms_received`（累计收到）、`sms_sent`、`sms_send_failed`、`sms_reference`（最近一次网络接受的 TP-MR）。串口日志新增 `modem8750: wms:` 里程碑行，不打印短信正文、号码或 PDU 内容。
- 主机测试 `workbench/modem_sm8750_test.c` 新增 `wms` 场景：验证 WMS 初始化请求、新消息通知触发 Raw Read、Raw Read 应答把 TPDU 放进 `/dev/hakios-sms` 队列、读空、写入触发 Raw Send、成功应答计数与 reference；主机 `gcc -Wall -Wextra -Werror` 通过，现有 `smem/glink_qrtr/rmtfs/qmi/tftp/wds/ipa_qmi` 全部保持通过。

### 2. 用户态：`libhakios-sms.dylib` 与 `libhakios-calls.dylib`

- `tools/inject_sms.m`（编译为 `/hakios/lib/libhakios-sms.dylib`，arm64e）：
  - 注入 `imagent`、`MessagesBlastDoorService`、`UnknownSendersBlastDoorService`、`MobileSMS`（见 `etc/inject.conf`）。
  - `imagent`：每 2 s 读 `/dev/hakios-sms`，解码 GSM 03.40 SMS-DELIVER（GSM 7-bit / UCS-2、多段长短信、状态报告），构造 `CTMessage` 交给 SMS 服务会话；发送时拦截一对一短信，编码 SMS-SUBMIT 写入 `/dev/hakios-sms`，等内核计数变化后再告诉会话成功/失败。
  - `MobileSMS`：修复无数据 `LPImage`（“共享给你”的应用图标）导致的启动崩溃——无图数据时用透明 1x1 PNG，不再白屏/崩溃。
  - BlastDoor 的 `sandbox_check(pid, NULL, 0)` 由内核的 `sandbox_blastdoor`（默认开启，进程名含 `BlastDoo`）回答，不再需要 ElleKit 钩子；仅当启动参数含 `modem_sm8750=1` 且无 `modem_sms_off=1` 时启用短信收发。
  - 适配 iOS 26/27：接收会话同时尝试 `_processReceivedDictionary:storageContext:receivedViaRelay:withCompletionBlock:` 与旧版无 `receivedViaRelay:` 的选择器；发送侧同时挂钩 `sendMessage:toChat:style:`、`...account:`、`toChatID:identifier:` 等已知入口，缺失的选择器只记日志。
- `tools/inject_calls.m`（编译为 `/hakios/lib/libhakios-calls.dylib`，arm64e）：
  - 注入 `callservicesd` 与 `InCallService`。在 `callservicesd` 的 `CXCallSourceManager` 中注册标识为 `com.apple.coretelephony` 的 in-process CallKit call source/provider，使 Phone.app 的拨号、通话记录和通话中界面不再空白。
  - 若系统版本缺少 `initWithConfiguration:callSource:` 等私有初始化器或抛异常，只记录日志并退出 provider 注册，不拖垮 `callservicesd`/Phone；CallKit 类晚加载时最多重试 10 s。
  - 内核 `/dev/hakios-voice` 尚未实现（VoLTE/IMS 语音未移植）：`inject_calls` 在设备缺失时只记一次日志，拨号动作会明确失败并结束（不伪造通话成功、不挂起 UI）。
- 构建接入：`kernel-macos.yml` 的 `xnu` job 编译并签名两个新 dylib；`cellular-dylib.yml` 单作业同时编译三个 dylib（arm64e）；`scripts/pack-darwin26-boot.sh` 的 `REQ_D26` 与 `etc/inject.conf` 注入新库；`scripts/verify-build-gates.sh --static/--built` 增加对应门禁。

### 3. 真机验证步骤（仅 RAM，`fastboot boot`；无 flash/dd）

1. 用包含本提交的 `kernel` 工作流产物按原流程打包 `boot.img`（`--cellular data` 或 `--cellular register`，两者都令 `modem_sm8750=1`；`Desktop`/`--cellular off` 不启用短信）。
2. 启动后先看日志：
   ```
   modem8750: wms: /dev/hakios-sms ready
   modem8750: QMI clients opened: ... WMS yes ...
   modem8750: wms: the text message service is at node ... port ...
   hakios-sms: imagent[...]: /dev/hakios-sms open: texts are received
   hakios-sms: imagent[...]: built in (libhakios-sms) ...
   hakios-calls: callservicesd[...]: loaded: waiting for callservicesd's call source manager
   hakios-calls: callservicesd[...]: our call source "com.apple.coretelephony" is in callservicesd's manager ...
   ```
   若 WMS 日志没有出现，检查 `modem_sm8750` 是否为 1、`modem_sms_off` 是否为 0、modem 是否走到 step 10。
3. **短信**：用另一台手机给本机 SIM 发一条短信，打开“信息”App 应能看到新会话；在“信息”里给该号码回一条，观察日志 `modem8750: wms: sending a text ...` 与 `wms: sent: ... took it`。核对对方收到、本机气泡状态与重启后记录。
4. **电话 UI**：打开“电话”App，应出现底部标签页、拨号键盘和通话记录（不再空白）；输入号码拨号会立即提示失败并结束（预期行为：VoLTE 尚未实现，日志有 `/dev/hakios-voice cannot be opened` 一次）。短信不依赖 `/dev/hakios-voice`。
5. 保留既有回归：振动、双扬声器外放、触控、`metal=2` GPU 渲染、蓝牙、Wi-Fi 与移动数据应保持之前的表现（本次不修改这些路径的代码）。结束后 `adb shell reboot` 回 Android，或长按电源重启。

**状态**：内核 WMS/SMS 与用户态 SMS/Phone provider 均为 **IMPLEMENTED / BUILD_VERIFIED**（主机测试 + macOS CI `cellular-dylib` run `51054430925` 成功编译；真机尚未验证）。真机短信收发与 Phone UI 验证通过前不要标记 `DEVICE_VERIFIED`；VoLTE/IMS 通话、VoNR、IMS 数据仍 **NOT_IMPLEMENTED**。
