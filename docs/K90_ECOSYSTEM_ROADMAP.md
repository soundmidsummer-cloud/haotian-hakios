# K90 生态能力对齐路线图（`feat/k90-dualboot-media-camera`）

- **基线提交**：`origin/port/iphone17promax` @ `d6a066007fcbaf241355f3890762ee7221f5f087`（`182 kernel + 8 OpenCore = 190` 补丁，含 O2 刷新率试验、流式全量着色器缓存、`gnss_live`、`vm_usercopy`）。
- **参考仓库（固定提交）**：
  - `iola1999/hackios-redmi-k90-annibale` @ `d334b078d52bf12e639ae7c63a76e32f9d9a4df5`
  - `iola1999/hackios-xnu-kernel` @ `817bbefac4279ca40a6c10d0e6c5428a2bffae0f`
  - `iola1999/hackios-xnu-userland` @ `9e637a235ce25c0922206cdbbc30157377d1a5d0`
- **安全与默认口径**：所有新增能力默认保持**纯 RAM 只读安全**；任何持久写盘（`ufs_write=1`、`var_apfs=1`）或双系统分区改动均为显式可选开关，绝不自动写入手机分区。私有固件（`vpu35_4v.mbn`、相机标定表等）仅留本机，严禁入库。

## 四阶段里程碑（先纯 RAM 零风险，后持久化）

| 阶段 | 目标能力 | haotian 硬件 / 源码事实 | 依赖私有输入 | 状态 |
| --- | --- | --- | --- | --- |
| **M1（已完成）** | **屏幕录制（ReplayKit）+ 屏幕镜像（AirPlay）** | 共享 SM8750 Iris VPU35：`qcom,vidc@aa00000`、`videocc@aaf0000`、`video_region@9c300000`（`8 MiB`）、`apps-smmu@15000000`（SID `0x1940` / `0x1947`）、PAS `9`；`MiniM2Scaler`（`AppleM2ScalerCSCDriver` 固定点缩放、零除法 `420f↔420v` 转换、1:1 双平面 YUV `bcopy` 快路径与安全异步回调）；`libhakios-vt.dylib`（`/dev/hakios-iris` + `VCPHEVC` + `org.hackios.avc.iris` + `RPMovieWriter` SDR 缩放与 `PHPhotoLibrary` 兜底 + `airplayd` TCP/AVC/`420v` 默认值）；`kernel-0186` Wi-Fi TX 解限与 5 GHz VHT80 速率上报 | 机主从 Android 提取本机 `/vendor/firmware/vpu35_4v.mbn` 至本地 `FW_DIR` | **100% 全链路纯 RAM 实机验收通过并固化（`485fb62` + `c4eb961`）**：① 屏幕录制：控制中心录屏 → VPU35 `882×1920` 硬编 → 相册保存 → 相册正常回放（0 崩溃）；② 屏幕镜像：`1206×2622` 原生分辨率 VPU35 High@5.1 VBR_CFR 硬编，实测 `DataRateLimits` 最高 `21.08 Mbps`、`en0` `40,845` 帧 `0` 丢包、滑动 `52.9–60.9 fps` / `10.5–21.58 Mbps`、首帧 IDR `22.9 KB`、编帧 `3.18–6.06 ms`、0 崩溃，机主确认文字图标清晰、滑动跟手（详见 `docs/M1_DIAG_RCA_2026-12-28.md` §9–§10） |
| **M2（阶段性验收，M2-B 推进中）** | **隔空投送（AirDrop）** | 复用已验 H-141 `WCN7861` 蓝牙（`bluetoothd` `H4:POSIX` + `BT_Q_ACI_VSC` + `BoardBluetooth` + `Keychains`）+ `com.apple.wifip2pd` + `Photos`/`SharingUIService` `cb_barrier` + `awdl0` / `IO80211P2PInterface` / `ath12k` AWDL 分时通道驻留 | 已有 `brhbtfw20.tlv`、`brhbtnv20.bin`、`brhperifw20.tlv`、`brhperinv20.bin`、`tmel_peach_20.elf` | **M2-A 蓝牙与照片分享已真机验收通过（`6248d09`），M2-B 双向发现待攻克**（详见 `docs/M2_AIRDROP_BT_AWDL_2026-12-29.md`）：① **已通过**：`bluetoothd[204]` 0 崩溃活体运行（`382 TX / 2672 RX / 0 drop`），BLE 扫描与 Apple Type `0x05` AirDrop 广播均成功（`status=0`），机主实测「设置 → 蓝牙」开启并列出周边设备，「照片 → 选图 → 分享」正常打开不卡死；② **未通过**：双向 AirDrop 均显示无人/未找到用户，日志已锁定测试窗内 `wlan8750` `scan timeout` / `sta_join timed out`（`ath12k` 无后续输出）、0 次 `awdl0` ioctl / `lx: AWDL dwell` 与 `bluetoothd` 调试刷屏，下一步清日志并根治 `haotian_wifi_thread`/`ath12k` 失活与 AWDL 发现 |
| **M3** | **相机（Camera）** | SM8750 CAMSS（`qcom,cam-cpas@ac13000`、`camera_region@9b300000` `8 MiB`、`camera_2_region@9bb00000` `8 MiB`、`qcom,cam-sensor0..3`、`cam_cc_titan_top_gdsc`）；按 `cam=1..5` 分级勘察与软件 ISP 出图（`camera_device`/`camera_isp`） | 机主从 Android 提取本机 `/vendor/lib64/camera/com.qti.sensormodule.*.bin` 与 `com.qti.tuned.*.bin` | 待 M2 后启动 |
| **M4** | **双系统与数据保留** | `darwin_var` 可写 APFS（`/private/var`）+ `darwin_nvram`（NVRAM 与 panic 日志）+ A/B 槽位切换菜单；仅在完成 GPT 备份与空闲区核验后显式启用 `ufs_write=1` / `var_apfs=1` | 本机 GPT 备份与用户明确确认 | 待 M3 后启动 |

## M1 关键设计决策

1. **零启动副作用**：`hakios_iris_sm8750_init()` 仅注册字符设备 `/dev/hakios-iris`（`0666`），在 `init()` 与 `open()` 阶段不触碰任何 MMIO、SMMU、RPMh 或固件；所有硬件上电与 `vpu35_4v.mbn` 认证都在首次 `ioctl` 时按需执行（缺固件时安全返回错误，不影响桌面/双网/音频启动）。
2. **复用现有 SCM / CMD_DB / RPMh 基础设施**：不复制 K90 整套 `annibale_rpmh.c`，而是在 `iris_sm8750_hw.c` 中通过 haotian 已有的 `drivers/board/cmd_db.h`、`drivers/board/rpmh.h` 与 `drivers/board/scm.h` 实现最小 ARC（`mxc.lvl` / `mmcx.lvl`）与 BCM（`MM0` / `MC0`）投票封装（含 `adreno8_scm_call4` 同款 4 参 SMC 通道）。
3. **非破坏性打包**：`scripts/pack-darwin26-boot.sh` 仅在产物含 `libhakios-vt.dylib` 时将其加入 `videocodecd mediaplaybackd replayd airplayd` 的注入清单；仅在 `FW_DIR` 含 `vpu35_4v.mbn` 时将其随镜像暂存至 `/fw-gpu/vpu35_4v.mbn` 与 `/hakios/fw/vpu35_4v.mbn`；移除预置的 `wirelessdisplay_max_count: 0`，使系统默认值允许虚拟显示屏镜像会话。
4. **H.264 `ProfileLevel` 与 ReplayKit 缩放**：遵循 K90 `issue 29` 实测结论，`replayd` 内 SDR 录屏若超出 Iris 单边 `1920` / 像素 `1920×1080` 上限，自动等比缩放到 `882×1920` 并走 `org.hackios.avc.iris` 硬件 H.264 编码（声明 `High AutoLevel` / `profile_idc=100`）；`airplayd` 注册进程内默认值 `wirelessdisplay_encoder_codec_type=avc1` 与 `AVConferenceBasedScreenMirroring=NO`（TCP 镜像路径，规避 macOS 原版接收器 UDP 黑屏）。

## M1 机主固件提取与验收命令（待 CI 绿灯后执行）

切回 Android 后，提取本机 Iris 固件到仓库外私有目录（**不要提交到 git**）：

```sh
adb pull /vendor/firmware/vpu35_4v.mbn <本地私有 FW_DIR>/
# 可选：为后续 M3 相机提前备份（同样不入 git）
adb pull /vendor/lib64/camera/ <本地私有 fw-camera/>
```

上机验证清单（纯 RAM，零 flash）：
1. 核对 `/dev/hakios-iris` 已创建，无启动回退（桌面/双网/自动亮度/通话/短信/外放/录音/震动正常）。
2. 控制中心录屏 5–10 秒并停止，确认相册生成可播放的 H.264 MP4（无 `-11834/-12908` 与 `-11847`）。
3. 控制中心屏幕镜像连接同一局域网 Mac（macOS 原版隔空播放接收器或 UxPlay），确认桌面画面实时同步、翻页流畅且断开正常。

## 真机验证进展与当前状态（2026-12-28）

### 里程碑提交与门禁
- `38db08d`：建立 `feat/k90-dualboot-media-camera` 分支，合入 `kernel-0184`（SM8750 Iris VPU35）、`kernel-0185`（`MiniM2Scaler` + `MiniIOSurface` 共享事件）、`tools/vt/` 与 `libhakios-vt.dylib` 构建/打包接线。
- `399067f` → `b1d5ca7`：修复 XNU 12377 编译差异（`mmio.h`/`rpmh.h`/`cmd_db.h`/`scm.h`/`fcntl.h`/`uio.h` 限定至 `iris_sm8750_hw.c`、引入 `<vm/vm_kern_xnu.h>`、`MACH_PORT_NAME_NULL` → `0`、补齐 `MiniM2Scaler.cpp` `setNumber`）。
- `b81fb4f`：修复停止录屏后桌面卡死（`iris_rpmh_multimedia(0, ...)` 不再清零共享 SM8750 `MMCX`/`MXC`/`MC0`/`SH0`/`ACV`/`SH1`/`MM1` 轨；`ACV` 掩码保留 GPU `0x4` 位改用 `0xc`；`iris_opp_vote_rails()` 钳制下限为 `ANNIBALE_RPMPD_LEVEL_NOM`），补齐 `var.skel` 的 `/private/var/mobile/Library/ReplayKit`，并在启用 `libhakios-vt.dylib` 时跳过 `libhakios-audiomxd.dylib` 桩以直连真实 `airplayd`。4 条 CI（`kernel`、`check`、`annibale-metal`、`cellular-dylib`）全部 `success`，`--built` 与 `pack_record.py verify --gates` 全部 `PASS`。
- `a889bef` → `88cfdfe` → `7111fa1`：`mediaserverd` 加入 `libhakios-vt.dylib` 注入、`m2_log` 加入启动参数白名单、`mkxpc.c` 为 `airplayd`/`replayd`/`mDNSResponder` 开启控制台输出并为 `cloudphotod`/`mediaanalysisd` 保留 `LaunchEvents`、修复 `kernel-0184` `iris_sm8750.c` hunk 行数（`+353 → +355`）及 `keep_launch_events_job` 声明顺序；`a889bef` 的 `annibale-metal`（`52286987860`）与 `check`（`52286987852`）均 `success`。
- `7bb601b` → `082c933`：将 `com.apple.airplayd.plist` 设为 `core=1` 常驻、在 `videotoolbox_replaykit.mm` 钩入 iOS 26.2 实际 `RPMovieWriter` / `RPPhotosUtility` 方法（修复 MRR `WrapCtx` block 编译错误）、在 `videotoolbox_avc.mm` 新增 `dlsym` 版 `DNSServiceBrowse("_airplay._tcp")` 探针。`082c933` 的 `kernel`（`52309716331`）与 `check`（`52309716355`）全部 `success`。

### 本机私有输入已就绪（均位于仓库外 `work/`，严禁入库）
- `F:\ios-haotian\work\fw-gpu\vpu35_4v.mbn`（`2,413,256 B`，SHA-256 `1692bbca3cd93be85eb4cbf576c19505bcb2a3eb15216eff7af9dd181b5a3fcc`）
- `F:\ios-haotian\work\bt-fw\tmel_peach_20.elf`（SHA-256 核验一致，供 M2 备用）
- `F:\ios-haotian\work\camera-fw\`：`CAMERA_ICP.mbn`、`CAMERA_ICP_1.mbn` 与 25 个 haotian `sensormodule`/`sensor`/`actuator`/`ois`/`eeprom` 模块（供 M3 备用）
- `F:\ios-haotian\work\dualboot-gpt-inventory.txt`：已只读确认本机现有 Darwin 分区布局（`darwin=sda35 16 GiB`、`darwin_var=sda36 ~4.9 GiB`、`darwin_nvram=sda37 32 MiB`、`darwin_data=sda38 4 GiB`、`darwin2=sda39 24 GiB`，供 M4 备用）

### 纯 RAM 真机实测结论（`7111fa1` / `082c933` 零断层日志复测，详见 `docs/M1_DIAG_RCA_2026-12-28.md`）
- **常规回归全部通过**：自动亮度、Wi-Fi / 5G / 双卡、电话、短信、语音备忘录、双扬声器外放、震动、短按截图、长按关机滑块均正常；`13,280 MB` RAM 窗口生效，`wifi_quiet=1` 将 `ath12k` 日志压至 `4–7` 行，彻底消除 255 秒日志断层，0 panic。
- **已验证打通 — SM8750 Iris VPU35 硬编码与安全下电**：
  - `RPMovieWriter` 将 `1206×2622 hvc1` 重写为 `882×1920 avc1`；`RPMh`、`apps-smmu CB 81`（SID `0x1940` / `0x1947`）、`PAS 9` 验签（15 段）与 `HFI Gen2` 全部成功。
  - `mediaplaybackd` 打开 `sid=1`（`882×1920`, `60 fps`）成功产出 H.264 帧（首帧 `40,308 B` / `45,503 B`），停录后 `close done`、`PAS 9 shutdown succeeded` 且双电源域安全关闭，无桌面卡死。
- **待后续解决（根因与方案已归档至 `docs/M1_DIAG_RCA_2026-12-28.md`）**：
  1. **屏幕录制未保存到相册**：`082c933` 在 `finishWritingWithHandler:` 回调中抛出 `-[NSURL domain]: unrecognized selector` 导致 `replayd` `SIGABRT`（反证回调首参实为 `NSURL *` 而非 `NSError *`，且 `RPMovieWriter` 已产出 URL）。下一步移除/修正该回调钩子并加 `isKindOfClass:[NSError class]` 守卫，复测获取 `stat` 文件大小与 `RPPhotosUtility` 真实 `NSError`。
  2. **屏幕镜像未发现局域网接收端**：`airplayd` 已 `core=1` 常驻且 `DNSServiceBrowse("_airplay._tcp")` 返回 `err=0 fd=4`，但 `en0` 联网后 300 秒内 0 回调。源码核查显示 `net.c` 的 `SIOCADDMULTI` 为空操作且 `tools/ath12k-station.patch` / `nw_sta.c` 从未调用 `configure_filter(..., FIF_ALLMULTI)`。下一步在 `ath12k-station.patch` 放行 `FIF_ALLMULTI` 并加 `en0` mDNS 组播收包计数日志。

### 纯 RAM 真机实测闭环与当前固化结论（2026-12-29，`d9f1fce` → `aadcb62` → `485fb62`）
- **`d9f1fce`**：`mkxpc.c` 实现完整 `/System/Library/FeatureFlags/Domain/*.plist`（`bplist00` + XML1）求值与 `<false/>` `MachServices` 剪枝（实机加载 3,943 项开关、`AirPlay/airplayd=1`），彻底打通控制中心 AirPlay 发现与局域网 AirServer 连接；`var.skel` 补齐 TCC / Photos / ReplayKit 目录；`videotoolbox_replaykit.mm` 合入 K90 捕获端一阶段缩放（`1206×2622 → 882×1920`）。
- **`aadcb62`**：将 Iris VPU35 AVC 编码上限从 `1920×1080` 放宽至 `2880×1440`（放行 AirPlay `1206×2622` 竖屏硬编），`assetsd` 加入 `libhakios-vt.dylib` 注入，并在 `videotoolbox_replaykit.mm` 中为 `PHPhotosErrorDomain:3302`（`move=1`）增加 `creationRequestForAssetFromVideoAtFileURL:` 兜底。实机首次同时实现 **AirServer 显示手机屏幕画面** 与 **录屏成功保存到相册**。
- **`485fb62`（CI `check` `52494157523` / `kernel` `52494157744` 均 `success`）**：
  - 修复 `MiniM2Scaler.cpp` 在同步返回 `kIOReturnUnsupported`（实机证实为 Photos 回放时的 `420v -> [8v0` 压缩格式）时仍发送 `sendAsyncResult64` 导致的 `backboardd` 二次回调 UAF 崩溃（`CA::WindowServer::msr_transfer_complete + 116`）；将 `MiniM2Scaler` 的 `IOLog` 重定向至 `hakios_tl` 并消除 `m2VideoRange` / `BGRA -> 420f/420v` 每像素 64 位除法；`videotoolbox_avc.mm` 新增 `DataRateLimits`/`RealTime`/`MaxKeyFrameIntervalDuration` 支持并禁止活跃 VPU 会话因 `ExpectedFrameRate` 变化重建。
  - **已实机验收通过**：控制中心**屏幕录制保存正常、相册点击回放正常**（连续两轮录屏 `82 KB` 与 `1.02 MB` 均成功入库与硬解回放，全程 0 次 `backboardd` / `SpringBoard` / `Photos` 崩溃）。
- **`d0cbe58` → `c4eb961`（当前纯 RAM 固化基线，M1 100% 闭环 + M2-A 初验；CI `check` `52519884164` / `kernel` `52519884203` 均 `success`，`185 kernel + 8 OpenCore = 193` 补丁）**：
  - **`d0cbe58`**：合入 `kernel-0186`（Wi-Fi TX pacing 默认 `2 -> 0 ms`、活跃休眠 `2 -> 1 ms`、5 GHz VHT 80 MHz `433.3 Mbps` 上报、`SFAirDropDiscoveryController` 离线守护）、`ath12k` 发送突发/队列扩容（`4->16` / `16->48` / `256->512`）、`airplayd` 单步 `420v` 采集与 60 帧统计日志，以及 `mkxpc`/`pack-darwin26-boot.sh` 对 `com.apple.wifip2pd` 与 `--bt-fw-dir` 蓝牙用户态的准入；实机将 `DataRateLimits` 从 `1.03 Mbps` 释放至 `12.77 Mbps`（0 丢包），并借实测日志精准锁定 VPU35 `~925 kbps` 模糊与 `MiniM2Scaler` `420v -> 420v` 掉帧两大真因。
  - **`c4eb961`**：在 `kernel-0184` 为 Iris VPU35 补齐 High Profile (`4`)、Level 5.1 (`15`)、CABAC (`1`)、`HFI_RC_VBR_CFR (0)`、`TIME_DELTA_BASED_RATE_CONTROL=0`、双端口 `TOTAL_BITRATE`、`1.5× PEAK_BITRATE` 与 `MIN/MAX_QP_PACKED`（I≤24 / P≤26）；在 `kernel-0185` 为 1:1 双平面 YUV（`420v -> 420v`）补齐安全 `bcopy()` 快路径（单帧由 `~14 ms` 降至 `<0.5 ms`）。
  - **M1 实机终局验收通过**：`1206×2622` AirPlay 屏幕镜像实测 `DataRateLimits` 上探 **`21.08 Mbps`**、`en0` **`tx=40845 drop=0`**、首帧 IDR **`22,923 B`**（`2.57×`）、实际码率稳态 **`4.7–5.4 Mbps`** / 滑动 **`10.5–13.16 Mbps`** / 峰值 **`21.58 Mbps`**（**5–10×** 跃升）、帧率滑动 **`52.9–60.9 fps`**（峰值 **`60.9 fps`**）、VPU35 编帧 **`3.18–6.06 ms`**、0 崩溃，机主确认**文字与图标清晰度明显变清、滑动流畅度明显更跟手**。
  - **M2-A 实机初验**：WCN7861 8 Mbps BT 6.0 固件加载（`BD_ADDR 02:87:50:15:00:01`）、`com.apple.wifip2pd` 与 `SFAirDropDiscoveryController` 离线守护均已生效；锁定 `BoardBluetooth.cpp` 因 `/chosen/mac-address-bluetooth0` 缺失/全 0 提前返回 `ENXIO` 导致 `bluetoothd` 报 `Unable to match bluetooth service in device tree`，下一跳补齐回退 MAC 并推进 M2-B 内核 `awdl0`/AWDL 引擎。

### M2 隔空投送纯 RAM 实机阶段验收与排障进展（2026-12-29，`8df3e41` → `e6acb3c` → `6248d09`，详见 `docs/M2_AIRDROP_BT_AWDL_2026-12-29.md`）
- **`8df3e41` → `e6acb3c` → `6248d09`（`kernel-0187..0189`，`188 kernel + 8 OpenCore = 196` 补丁；`6248d09` 4/4 CI 全绿：`kernel` `52546172213`、`check` `52546172494`、`annibale-metal` `52546172417`、`cellular-dylib` `52546172199`）**：
  - 攻克 4 处实机阻断：① `Photos`/`SharingUIService` 移入 `mkxpc` `seed_apps[]` 与显式注入清单，根除照片点击分享 4× `0x8badf00d` 卡死；② 对齐 23G90 `bluetoothd` `BT_HCI_TRANSPORT=H4:POSIX`、`BT_CHIP=ACI BT`、`/dev/uart.bluetooth` 与 `BlueTool` `manufacturer=15`；③ `var.skel` 补齐 `/private/var/Keychains`（`755 64:64`）与蓝牙目录，解决 `reason=130`；④ `kernel-0189` 新增 `BT_Q_ACI_VSC`（`0x100`，`bt_quirks=0x1ff`）9 字节回显，根除 `aci_vsc.c:135` `SIGABRT`。
  - **已实机验收通过**：**设置 → 蓝牙**显示开启并列出周边蓝牙设备（`bluetoothd[204]` 0 崩溃，`382 TX / 2672 RX / 777 local / 0 drop`，BLE 扫描收到真实 OTA `id:4C` 帧，Apple Continuity Type `0x05` AirDrop BLE 广播 `status=0` 成功进入 `Advertising(2)`）；**照片 → 任选照片 → 分享**正常打开不再卡死；内核 `awdl0` 已挂载且 `wifip2pd` 已注册 `HakiosAwdlClient` 事件监听器。
  - **未完全打通（下一步主攻 M2-B）**：本机分享面板显示「无人」、另一台开启「所有人 10 分钟」的 iPhone/Mac 同样显示「未找到用户」。完整实机日志已归档至仓库外 `F:\ios-haotian\work\boot-m2-6248d09\m2-6248d09-airdrop-test.log`（及 `boot1.log`/`boot2.log`），已定位测试窗内 `wlan8750` 连续 `scan timeout` / `sta_join timed out` 且 `ath12k` 无后续输出、0 次 `awdl0` ioctl / `lx: AWDL dwell`、以及 `bluetoothd` `OS_ACTIVITY_DT_MODE=YES` 刷屏冲刷环形缓冲三大线索；下一步先停用 `bluetoothd` 调试刷屏，增加 `wifip2pd`/`awdl0`/`haotian_wifi_thread` 精简诊断并排查 `ath12k` 失活与 AWDL 发现通道。
