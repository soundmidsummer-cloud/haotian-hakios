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
| **M1（本轮）** | **屏幕录制（ReplayKit）+ 屏幕镜像（AirPlay）** | 共享 SM8750 Iris VPU35：`qcom,vidc@aa00000`、`videocc@aaf0000`、`video_region@9c300000`（`8 MiB`）、`apps-smmu@15000000`（SID `0x1940` / `0x1947`）、PAS `9`；`MiniM2Scaler`（`AppleM2ScalerCSCDriver` 固定点缩放与 `420f↔420v` 范围转换）；`libhakios-vt.dylib`（`/dev/hakios-iris` + `VCPHEVC` + `org.hackios.avc.iris` + `RPMovieWriter` SDR 缩放钩子 + `airplayd` TCP/AVC 默认值） | 机主从 Android 提取本机 `/vendor/firmware/vpu35_4v.mbn` 至本地 `FW_DIR` | 代码与主机自测实现中 |
| **M2** | **隔空投送（AirDrop）** | 复用已验 H-141 `WCN7861` 蓝牙（`BTServer`/`bluetoothd` 解禁）+ `com.apple.wifip2pd` 恢复 + `awdl0` / `lx_awdl` / `nw_awdl_proto` / `IO80211P2PInterface` 同步分时收发 | 已有 `brhbtfw20.tlv`、`brhbtnv20.bin`、`brhperifw20.tlv`、`brhperinv20.bin`、`tmel_peach_20.elf` | 待 M1 上机验收后启动 |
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
