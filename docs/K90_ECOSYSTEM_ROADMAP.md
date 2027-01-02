# K90 生态能力对齐路线图（已合入 `main` · `feat/k90-dualboot-media-camera`）

- **当前主线基线（2027-01-02）**：`109f9a2`（累计 `236 kernel + 8 OpenCore = 244` 补丁 + `annibale/0001..0007`，`docs/PATCHES.sha256` **261** 项；分支起点为 `origin/port/iphone17promax` @ `d6a066007fcbaf241355f3890762ee7221f5f087`）。
- **参考仓库（固定提交）**：
  - `iola1999/hackios-redmi-k90-annibale` @ `d334b078d52bf12e639ae7c63a76e32f9d9a4df5`
  - `iola1999/hackios-xnu-kernel` @ `817bbefac4279ca40a6c10d0e6c5428a2bffae0f`
  - `iola1999/hackios-xnu-userland` @ `9e637a235ce25c0922206cdbbc30157377d1a5d0`
- **安全与默认口径**：所有新增能力默认保持**纯 RAM 只读安全**；任何持久写盘（`ufs_write=1`、`var_apfs=1`）或双系统分区改动均为显式可选开关，绝不自动写入手机分区。私有固件（`vpu35_4v.mbn`、相机标定表等）仅留本机，严禁入库。

## 四阶段里程碑（先纯 RAM 零风险，后持久化）

| 阶段 | 目标能力 | haotian 硬件 / 源码事实 | 依赖私有输入 | 状态 |
| --- | --- | --- | --- | --- |
| **M1（已完成）** | **屏幕录制（ReplayKit）+ 屏幕镜像（AirPlay）** | 共享 SM8750 Iris VPU35：`qcom,vidc@aa00000`、`videocc@aaf0000`、`video_region@9c300000`（`8 MiB`）、`apps-smmu@15000000`（SID `0x1940` / `0x1947`）、PAS `9`；`MiniM2Scaler`（`AppleM2ScalerCSCDriver` 固定点缩放、零除法 `420f↔420v` 转换、1:1 双平面 YUV `bcopy` 快路径与安全异步回调）；`libhakios-vt.dylib`（`/dev/hakios-iris` + `VCPHEVC` + `org.hackios.avc.iris` + `RPMovieWriter` SDR 缩放与 `PHPhotoLibrary` 兜底 + `airplayd` TCP/AVC/`420v` 默认值）；`kernel-0186` Wi-Fi TX 解限与 5 GHz VHT80 速率上报 | 机主从 Android 提取本机 `/vendor/firmware/vpu35_4v.mbn` 至本地 `FW_DIR` | **100% 全链路纯 RAM 实机验收通过并固化（`485fb62` + `c4eb961`）**：① 屏幕录制：控制中心录屏 → VPU35 `882×1920` 硬编 → 相册保存 → 相册正常回放（0 崩溃）；② 屏幕镜像：`1206×2622` 原生分辨率 VPU35 High@5.1 VBR_CFR 硬编，实测 `DataRateLimits` 最高 `21.08 Mbps`、`en0` `40,845` 帧 `0` 丢包、滑动 `52.9–60.9 fps` / `10.5–21.58 Mbps`、首帧 IDR `22.9 KB`、编帧 `3.18–6.06 ms`、0 崩溃，机主确认文字图标清晰、滑动跟手（详见 `docs/M1_DIAG_RCA_2026-12-28.md` §9–§10） |
| **M2（主体实机验收通过，接收端弹窗 & iPhone 经典配对/HFP 待收口）** | **蓝牙 6.0 / A2DP 音频 / 隔空投送（AirDrop）** | 复用已验 H-141 `WCN7861` 蓝牙（`bluetoothd` `H4:POSIX` + `BT_Q_ACI_VSC` + `BoardBluetooth` + `Keychains` + `BTAudioHALPlugin.driver` + `bluetoothaudiod` + `BTServer.avrcp` + `kernel-0228` UART 自动恢复/`BT_Q_NO_SCO` + `kernel-0233` `BT_Q_PAGESCAN` 自动重连）+ `com.apple.wifip2pd` + `Photos`/`SharingUIService` `cb_barrier` + `awdl0` / `IO80211P2PInterface` / `ath12k` AWDL 5 s 静默宽限 + RFC 8200 IPv6 分片 + RXDMA 错误环收割 | 已有 `brhbtfw20.tlv`、`brhbtnv20.bin`、`brhperifw20.tlv`、`brhperinv20.bin`、`tmel_peach_20.elf` | **M2-A（含耳机音量、本机麦回退与自动重连）与 M2-B 双频发送均已实机验收通过（`c4de3f2` / `886462a` / `64ed7b2` / `47fb23e` / `d195f9f`）**（详见 `docs/M2_AIRDROP_BT_AWDL_2026-12-29.md`）：① **已通过**：设置蓝牙开关/重开闭环、小米电视 6 位 SSP 配对、**蓝牙耳机连接、音乐/视频 A2DP 播放、音量调整、开关蓝牙/耳机开关后自动重连**以及**连接蓝牙耳机录语音备忘录自动回退本机麦不断连**；Wi-Fi 长时稳定不掉线且重连正常（`link_lost=0`）；Apple 地图与 Safari 浏览器定位正常；照片分享秒开；**5 GHz 本机 → iPhone（发现极快、对端弹窗/验证码正常、完整传完、连发第 2 次正常）与 2.4 GHz 本机 → iPhone 隔空投送发送均顺利完成**（RFC 8200 IPv6 分片实测完成 `1,088+` 次 `1495 B` QUIC 传输）；② **部分通过 / 遗留**：**另一台 iPhone → 本机（接收端）**（`64ed7b2` 下 5 GHz 对端未找到本机，2.4 GHz 对端 4 次完成 TCP `49970` 握手但 `SharingViewService` 未拉起弹窗；注：早期 `07908b9` 曾实测通过 2.4 GHz 接收）、与另一台 iPhone 经典蓝牙直连配对超时无弹窗，以及 HFP/SCO 麦克风未实现（由 `BT_Q_NO_SCO` 保护防卡死） |
| **M3** | **相机（Camera）** | SM8750 CAMSS（`qcom,cam-cpas@ac13000`、`camera_region@9b300000` `8 MiB`、`camera_2_region@9bb00000` `8 MiB`、`qcom,cam-sensor0..3`、`cam_cc_titan_top_gdsc`）；按 `cam=1..5` 分级勘察与软件 ISP 出图（`camera_device`/`camera_isp`） | 机主从 Android 提取本机 `/vendor/lib64/camera/com.qti.sensormodule.*.bin` 与 `com.qti.tuned.*.bin` | 待启动（本地 `camera-fw` 已就绪） |
| **M4（阶段 1 & 2 已实机闭环，两项体验待优化）** | **双系统与 `/private/var` 数据持久化** | **阶段 1（`f4e462b` / `kernel-0234`）**：分区锁定 SM8750 `ufs_write=1`（仅放行 LUN 0 `darwin_var` / `sda36` 4.90 GiB LBA 的 `WRITE(10)` 与 `SYNCHRONIZE CACHE(10)`，零改写 LUN 0 GPT）+ 持久化 `/private/var` APFS（`var_apfs=1`）+ 5,526 缓存一次性落盘与退出刷盘；**阶段 2（`06d209d` / `91ff0ce` / `109f9a2` / `kernel-0235..0237`）**：独立 `boot_b`（`sde49` 96 MiB，Android `boot_a` 零触碰）+ `XNULoader` 5 秒 GOP 帧缓冲音量键双系统菜单（`dualboot_menu=1`）+ ABL FDT `/chosen/hakios,panel` 提取 + 硬件锁定高通 SM8750 LUN 4 主/备 GPT（`bak_lba - 6 = 504825`）与 `bBootLunEn`（`1↔2`）切槽 + `scripts/haotian-switch-slot.sh` + 1 核极速切槽与 `reboot_now()` | 本机 LUN 0/4 GPT 与原厂 96 MiB `boot_a`/`boot_b` PC 全备份，及用户明确授权 | **✅ 阶段 1 & 2 均已实机闭环（显式 opt-in，默认仍纯 RAM 零刷写）**：① 阶段 1 两轮重启 `xid 1 → 15,583 → 22,146`，Wi‑Fi 自动重连、中文语言、蓝牙配对与 6,496 条缓存完整保留，LUN 0 主备 GPT 哈希 100% 未变，全盘 `apfsck -cw` RC=0（0 损坏、`14,641` 文件、`1.75 GB` 已用）；② 阶段 2 实机跑通完全脱离电脑的 **Android `_a` → GOP 5 秒菜单 → 独立 8 核 iOS 26.6.2 → 菜单 `[2]` ~2～3 秒极速硬件切槽直回 Android `_a`**（`bBootLunEn=0x01`、LUN 4 GPT CRC32 校验通过、`boot_a` 零改动）；**🟡 遗留后续优化**：持久化 `/private/var` 下 `PosterBoard` 建库超时黑屏（~67 s）与独立 `boot_b` 轻微滑动闪烁/图标重载 |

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

### M2 蓝牙 6.0、A2DP 音频、Wi-Fi 稳定性与隔空投送实机验收（2026-12-29 ~ 2026-12-31，`6248d09` → `c4de3f2` → `886462a` → `64ed7b2`，详见 `docs/M2_AIRDROP_BT_AWDL_2026-12-29.md`）
- **`8df3e41` → `6248d09`（`kernel-0187..0189`）**：根除照片分享 4× `0x8badf00d` 卡死；打通 23G90 `bluetoothd`（`H4:POSIX` / `BT_CHIP=ACI BT` / `/private/var/Keychains` / `BT_Q_ACI_VSC` 9 字节回显），0 崩溃运行并激活 Apple Continuity Type `0x05` AirDrop BLE 广播。
- **`8a89136` → `25639ec` → `07908b9` → `c4de3f2`（`kernel-0190..0200`）**：
  - 闭环蓝牙开关（关闭正常变灰不回弹不闪退、重开重扫列表）与小米电视 6 位 SSP 配对码；
  - 补齐 `BTAudioHALPlugin.driver` + `bluetoothaudiod` + `com.apple.BTServer.avrcp.plist` + `pandora_sink` BT 放行，**实机验收蓝牙耳机配对连接与音乐/视频音频切至耳机正常播放（控制中心显示耳机图标）**，双扬声器 `acoustic-id 8023` 不回退；
  - 修复 AWDL 静默后 `rxdma_err_dst_ring[0]` 无人收割导致共享 RXDMA 512 缓冲耗尽掉线 / 「无法加入」，**机主实测 20+ 分钟长时稳定不掉线且重连正常**（`link_lost=0`、`refill free 283..296`、`dmaerr 0..9`）；
  - 同轮机主实测确认 **Apple 地图定位与 Safari 浏览器位置均正常显示**。
- **`886462a` → `64ed7b2`（当前 `main` 最新实机基线，`199 kernel + 8 OpenCore = 207` 补丁）**：
  - `886462a` 引入 5 秒 AWDL 静默宽限，将 ROC `dwell wait p50` 由 `1019 ms` 降至 **`13 ms`**，`peers > 0` 达 `95.3%–100%`；
  - `64ed7b2` 在 `tools/nw_awdl_haotian.c` 实现 RFC 8200 §4.5 标准 IPv6 分片（将 `> 942 B` 以太网 QUIC UDP 报文按 8 字节对齐拆分为 `≤ 968 B` 802.11 帧，绕过 WCN7861 `WMI_OFFCHAN_DATA_TX` `1024 B` 硬上限，实测连续完成 **`1,088+`** 次 `1495 B` QUIC 分片传输）；
  - **已实机验收通过**：**5 GHz 本机 → iPhone**（发现极快、对端弹窗/验证码正常、文件完整传完、连发第 2 次仍可找到对方）与 **2.4 GHz 本机 → iPhone**（文件顺利传完）；
  - **2027-01-01/02 后续收口（`47fb23e` / `d195f9f`，`kernel-0228` + `kernel-0233`）**：蓝牙耳机音量调整、BT UART 自动恢复 + `BT_Q_NO_SCO`、连接蓝牙耳机时语音备忘录自动回退本机麦不断连，以及 `BT_Q_PAGESCAN` 开关蓝牙/耳机开关自动重连均已实机验收通过；
  - **剩余待收口项**：① **另一台 iPhone → 本机（接收端）**：`64ed7b2` 下 5 GHz 对端未找到本机，2.4 GHz 对端可找到本机并 4 次完成 `49970` TCP 握手但本机未拉起 `SharingViewService` 弹窗（已备妥仓库外 `OS_ACTIVITY_DT_MODE=1` 诊断载荷 `m2-64ed7b2-sdiag.xnup` 供下轮抓取 `sharingd`/`rapportd` 日志）；② 与另一台 iPhone 经典蓝牙直连配对超时无弹窗及 HFP/SCO 麦克风。

### M4 双系统与 `/private/var` 数据持久化实机闭环（2027-01-02，`f4e462b` → `06d209d` → `91ff0ce` → `109f9a2`，`kernel-0234..0237`）
- **阶段 1（`4c7f7fb` → `f4e462b`，`kernel-0234`，`ufs_write=1 var_apfs=1`）**：
  - 复用本机既有 `darwin_var`（`sda36`，4.90 GiB，零改写 LUN 0 GPT）；硬件写门禁在 `ufs.c` CDB 层严格白名单锁定仅放行 `darwin_var` LBA 范围内的 `WRITE(10)` 与 `SYNCHRONIZE CACHE(10)`，任何越界写均被拒绝并记录；
  - 支持 5,526 预热着色器缓存一次性落盘（`.hakios-cache-seeded` 标记）与退出时 `apfs_rw_sync_all()` + UFS 刷盘；
  - **实机两轮连续重启验收（`c6968f99`）**：Boot #1（360 s / 9,599 swaps / 峰值 74.2°C，`xid 1 → 15,583`）与 Boot #2（270 s / 3,953 swaps / 峰值 68.8°C，`xid 15,583 → 22,146`）跨重启完整保留 Wi‑Fi 自动重连、中文系统语言、蓝牙配对与 6,496 条着色器缓存；事后核对 LUN 0 主/备 GPT SHA-256 100% 未变，全盘 `apfsck -cw` 退出 RC=0（0 损坏、`14,641` 文件、`1.75 GB` 已用）。
- **阶段 2（`06d209d` → `91ff0ce` → `33330e6` → `109f9a2`，`kernel-0235..0237`，`dualboot_menu=1`，CI `53289369222`/`53289369288`/`53289369175` 全绿）**：
  - `06d209d`（`kernel-0235`）：实现 `XNULoader` 5 秒音量键双系统启动菜单、ABL FDT `/chosen/hakios,panel` 提取（实机 949 KB FDT 返回 `o2_42_02_0a_dsc_cmd`）、硬件锁定高通 SM8750 LUN 4 主/备 GPT（动态读取并校验真机 Backup GPT 条目 LBA `bak_lba - 6 = 504825`）与 `bBootLunEn`（`1↔2`）切换（C 代码对照小米 15 Pro HyperOS Stable AIDL `IBootControl/default` 双向抓包 100% 逐字节一致），以及 Android 侧 [`scripts/haotian-switch-slot.sh`](../scripts/haotian-switch-slot.sh)；
  - `91ff0ce`（`kernel-0236`）：解决 `OpenDuet.fd` `con_out` 仅输出 UART 导致无屏显问题，改为直接向 1440×3200 GOP 帧缓冲绘制 5 秒可视化启动菜单与倒计时进度条，并修复 `haotian-switch-slot.sh` Parcel 制表符解析；
  - `33330e6` → `109f9a2`（`kernel-0237`）：解决 `OpenDuet` 无串口 `rt_reset_system(0,0,0,NULL)` 驻屏 60 秒问题，切槽路径改用 1 核极速启动参数 + `reboot_now()` `(0,0,4,"now")` 将菜单 `[2]` 切回 Android 耗时由 ~65 s 压至 **~2～3 秒**，并在 `init/init.c` 清理持久化 `annibale-pipeharvest` 过期管线；
  - **完全离线真机闭环验收**：先经零刷写 `fastboot boot` 预演通过，再仅刷入 `boot_b`（`sde49` 96 MiB，原厂 Android `boot_a` `4bb4fdaa38badca5...` 零触碰且 PC 全备份），实机跑通 **Android `_a` → `haotian-switch-slot.sh --to b` → 5 秒 GOP 菜单 → 独立 8 核 iOS 26.6.2（中文/Wi‑Fi 自动重连/120 Hz）→ 重启菜单 `[2]` ~2～3 秒极速硬件切槽直回 Android `_a`**（`ro.boot.slot_suffix=_a`、`bBootLunEn=0x01`、LUN 4 GPT CRC32 通过、`boot_a` 零改动）；
  - **单列后续专项优化项**：① 持久化 `/private/var` 下 `PosterBoard` 触发 `no data store after 30 s`（实测 `t=36s..103s` 阻塞 ~67 s）致进桌面黑屏偏久；② 独立 `boot_b` 滑动仍有轻微局部闪烁/撕裂与图标重载。部署与回退步骤见 [DEPLOY.md §6](DEPLOY.md#m4-dualboot) 与 [PARTITIONS.md §7](PARTITIONS.md#m4-partitions)。
