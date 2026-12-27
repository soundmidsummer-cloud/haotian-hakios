# haotian 离线整合与 RAM 验收

**状态口径（2026-12-27）**：`main` 基线为 `16dde6e`（`kernel-0170..0171`，170 + 8 = 178 补丁）；**`port/iphone17promax` 最新纯 RAM 真机验收基线为 `bb8269c`（`kernel-0174..0177` + `boot/uefi-loader` `memsize` 支持，176 kernel + 8 OpenCore = 184 补丁，`docs/PATCHES.sha256` 198 项）**——已验证 `--mem-window 16gb`（`13,280 MB` / `12.97 GiB` 物理内存窗口）、`etc/var.skel` `256 KiB` 缓冲区物化全量 499 文件缓存（`backboardd` `2213 ms`、`SpringBoard` `3502 ms`）、`fb_hz=60 dpu_hz=0` 稳态 `58.4–64.6 fps` 与 `WCN7861` `en0` Wi-Fi 扫描。`bb8269c` 实测包漏传 `--cellular data`（已补打本地 `Full-bb8269c-16gb-499cache-cell.xnup` 待验）。其余未单独上机验证的可选变体（`bb=1` Route B、`gpu_reclaim=1`、`gpu_ib256=1`、`iPhone 17 Pro Max` IDNT）仍为 **`PENDING_DEVICE_TEST`**。active 仍为 iPhone 16 Pro，17 Pro Max 目标依赖对应 IDNT 和系统卷，不能混装。全程保留原有启动镜像和备份，不写分区。

## 冲突与证据

|范围|处理与验证|
|---|---|
|共同基点 02ae7da|main 0b6b8ca 独有 11 提交，port f6c6dc3 独有 21 提交。后续纳入 aca9bc5 的 LLVM 修复。README、README_EN、EVIDENCE_LEDGER 手工合并。另八处共享文件为两个 CI、PORT_STATUS、HANDOFF、pack、verify、inject_calls、mkxpc。|
|0143–0148 六处重号|保留 main 电量、Wi-Fi、Route B。port 原 0143–0149 顺移为 0149–0155，依次为身份、页表、窗口、地址回收、IB、计时和 SCMI、场景功耗。保留历史 0005 空号。完整路径与文件摘要见 [PATCHES.sha256](PATCHES.sha256)，包含非默认历史栈，不能混用。|
|0156|只读语音开关，VSID 和会话代次一起发布，断开服务与关机清理，避免快速重拨沿用失败状态。GCC/Clang 运行 13 处拒绝、取消、双卡切换和 bb26 宿主套件。modem_apps 的 GET_SPF_STATE 探测只打印原始字，须把 op、token、w0 和 w1 配对。单独 w1=1 无法证明 PCM 失败原因。|
|0157|WCD9395 模拟 +12 dB，SoundWire TX 降 6 dB，播放再降 6 dB。初始化同步衰减，另可减 0–18 dB。48 kHz、16 位单声道、960 帧即 1920 B/20 ms。audiomxd 的服务应答不能证明硬件回环。须分离耳机回放、扬声器和静音采集。|
|0158|locationd 签名和计步指纹改用完整长度受检的读取。gpsd 的 GNSS 库与 locationd 两行注入独立。缺 23G90 主程序、匹配 UUID 的 dyld_shared_cache_arm64e 及分片/符号、同一故障的 Binary Images、线程栈和各自 slide。PC 0x2a53a5e04 与 LR 0x100046304 分别归属映像后再解滑，禁止套用别次地址。|
|0159|原 cellular_sim 取两卡最大值，现增加真实槽 1。修复 SIM 热变化缓存、主行无标签和 getActiveContexts: 转发缺口。数据开关读 cellular_mode，实际连接读 cellular_data，不能互推。单 NAS 客户端仅向已确认槽发布本次轮询读数，另一槽无样本时为 0，不证明无信号。双客户端并发、23G90 实际按钮 selector 与视图行数尚未证实。|
|0160|GPU 回收改为可选。核对 BoardGPU、Adreno 计时、SCMI 限幅、五场景、热滞回和网络退避，执行 test-power 和 test-gpu-phase4。静态和模型不能排除定时器陷入、锁竞争与真实负载下的抖动。|
|0161|为上游 workbench 补齐无触摸、无显示和无 GPU 活动的输入。直接调频模型固定 scmi_gov=0，稳态温控模型固定 th_boot_grace=0。仅测试设置，保留原断言。|
|0162|GLINK 未入队的 RX 缓冲延后重试，按槽清零失败计数。单槽连续四次拒绝后停止本会话并释放麦克风，不重发 DSP 持有的缓冲。队列成功但 DSP 无回调仍需实机定位。|
|0163–0165|SM8750 VCPM 语音图（VSID 绑定、4 表校准、RAT 端点、`SMART_SYNC` `0xb00000e6`、`MFC_RX` `0xb00000e9`、48 kHz TX 节拍）。**`d602905`（`kernel-0165`）已实机验证双向通话有声（4/4 通，双卡，听筒+免提，挂断后外放与录音恢复，0 内核故障）。**|
|0166|固化通话音频默认开启（`g_voice_audio_enable=1`，`bb=1` 或 `voice_audio=0` 时关闭），移除 set-only `mod cfg` 探测；新增通话音量 `kern.hakios.voice_volume` + 音量键回调 + 平滑斜坡与软限幅；新增独立 `nas_client2`（SIM 2）真实 NAS sysctl。**`063ffc2` 已实机验证并同步 `main`**。|
|0167|双卡独立 NAS 固定与 WMS 确认守卫：`nas_client` 固定 SIM 1、`nas_client2` 固定 SIM 2，切换数据/语音至副号不丢主卡采样，`wds_advance` 检查目标卡注册状态，新增 `kern.hakios.cellular_sms_slot_applied`。|
|0168|播放参考相关回声抑制（`echo_filter`，`voice_echo=0` 可关）与 DSP 有效采样长度读取 / 40–60 ms 采集延迟封顶（`short_periods`、`voice_trim_samples`）。|
|0169|听筒硬增益 `12 dB` + `/ 2` 单声道混音、`voice_vol_to_q15` 宽曲线（`50%=0 dB, 100%=+12 dB`）与 `10%` 音量键步进、`echo_filter` 后通话专用上行增益 `kern.hakios.voice_tx_gain_db`（默认 `12 dB`，免提 `+3 dB`），并将 `fill_period()`/`voice_post_write()`/`voice_soft_limit_i16()` 全改为 `int64_t` 运算。**`fd5d99a` 已实机验证并同步 `main`**：双向通话清晰响亮无回音（`rx_done=2914 rx_bad=0 rx_peak=26657 tx_done=2583 tx_peak=32170 vol=100 tx_db=12 echo matched=252`）、电话/短信选卡与开关卡正常、控制中心两行信号格 + 运营商第一行 `5G` 无重叠且飞行模式不再误染、待机 SoC `41.1 °C`、0 故障。**待修**：① 设置顶层「Cellular / 蜂窝网络」仍显示 `Off / 关闭`；② 控制中心蜂窝按钮灰色点击回弹（探测到 `CC[6] CCUIRoundButton id="cellular-button" en=0 sel=0`）；③ 切副号后控制中心状态栏异常与返回桌面运营商拖影；④ 残余 `STExtractionService` / `locationd` / `GCWidgets` / `StocksWidget` 退出。|
|0170|`locationd` 空字符串保护（`__DATA,__interpose` `hk_strlen`/`hk_strnlen`/`hk_strcmp`/`hk_strncmp`）；配合 `inject_chrono26.c` 抑制 `GCWidgets`/`StocksWidget`/`WeatherWidget`、`pandora-sink` 接管 34 服务与 `line_ui.m` `cellular-button` 接线。**`5eaf88e` 已实机验证**：蜂窝按钮绿色可点不回弹、返回桌面无拖影、`locationd` 命中 `guarded NULL strlen (#1..#2)` 消除 `SIGSEGV`、`GCWidgets`/`StocksWidget` 退出归零。|
|0171|通话上行静音 `kern.hakios.voice_mute`（静音时保持采集排空、上行 PCM 清零，起停自动复位）并放开 `#hklocd,*` 诊断至 `/dev/console`；配合 `inject_calls.m` 接入 `CXSetMutedCallAction`、`line_ui.m` 单卡控制中心与构造函数日志、`inject_cellular.m` 运营商名缓存及 `mkxpc.c` 准入 `com.apple.gpsd.plist`/`com.apple.locationd.plist`。**`16dde6e` 已实机验证并同步 `main`**：静音对方无声、取消静音恢复双向通话，单卡控制中心正常。**遗留 3 项**：① `16dde6e` 返回桌面拖影回退；② 设置顶层「蜂窝网络」仍 `Off / 关闭`（`SwiftUI.ListCollectionViewCell` `acc="" els=[]` + 未应答 `getInternetDataStatus*`/`getDataStatusBasic*`）；③ `locationd` 转为 `signal 6`（`SIGABRT`）致 `gpsd` 未拉起，残余 `STExtractionService` `ns=28 code=0x105`。|
|0172–0173|`port/iphone17promax` 可选双缓冲宽屏 `dpu_wide=1` 与常驻窗口对齐/重复 `memsize` 守卫（均默认关闭，未影响默认基线）。|
|0174–0176|SM8750 `INTF1` TE 扫描遥测（`panel scan: 16585 us, read out in 7066 us`，`intf1 tear: vsync=00180031`）、`dpu_hz` 开关及 4 组 120 Hz DCS 探测（HS/LP、Page 0、MAFR `6b 00`、`2f 00`/`2f 32`、`8c`）。均 `0x3ff` 无错，物理 TE 仍锁 `~60.3 Hz`，日常保持 `fb_hz=60 dpu_hz=0`。|
|0177|`init/init.c` `etc/var.skel` 缓冲区 `32 KiB -> 256 KiB`（同步放宽 `pack-darwin26-boot.sh` 校验上限），并向 `boot/uefi-loader` 移植 `memsize` 窗口支持。**`bb8269c` 已真机验证**：`set aside 13280 MB of RAM`（`claim status 0`）、499 文件缓存一次物化（`var.skel 120,119 B`，`42 checks, 0 failed`），`backboardd` `2213 ms` / `SpringBoard` `3502 ms`，`rows 0 0` `3 -> 1` 次，0 故障。|
|上游|五个 checkout 保持 upstream.lock。定时 sync-upstream.sh --check 会另行报告浮动 ref。核查时 kernel common 到 af2c28996a，含 BoardGPU 和板工具变化，参考 k90-port 到 9c4ad31dae。均未擅自换钉。Annibale 构建另锁内核 c8102945、用户态 3b33f375、Mesa 26.2.5。|

## 未解决子系统清单

|子系统|现状|主要阻塞 / 下一步|
|---|---|---|
|着色器 `ir3cache` / `nircache` 导出缺口|499 文件已物化，但 `ir3cache` 仅 1 个 / `nircache` 仅 2 个|`SpringBoard` 仍现场编译 107 次 IR3（1 次 `101.1 °C` 尖峰与短暂掉帧）；需排查 `cache_dump` 导出覆盖范围|
|真 120 Hz 物理 TE 切换|DPU 就绪（`7066 us` 读出），物理 TE 仍 `60.3 Hz`|4 组 DCS 变体未切换 TE；对照厂商 `mi_dsi_panel` 帧同步命令，破解前保持 `fb_hz=60 dpu_hz=0`|
|控制中心拖影回退|`5eaf88e` 正常、`16dde6e` 回退|移除 `tools/line_ui.m` `my_stbar_layout` 可见分支 160 ms `scheduleRefresh()` 与 `bar` 宿主回退|
|设置顶层「蜂窝网络」`Off`|子页正常，首页仍 `Off / 关闭`|`SwiftUI.ListCollectionViewCell` `acc="" els=[]`；补齐 `_CTServerConnectionGetCellularDataSettings` 与 `CoreTelephonyClient` `getInternetDataStatus*`/`getDataStatusBasic*`|
|GNSS / `gpsd` 定位|QMI LOC 已通、`com.apple.gpsd.plist` 已准入|`locationd` 在 `23G90` 转为 `signal 6`（`SIGABRT`）未拉起 `gpsd`；需核对 `23G90` 符号与中止原因|
|蓝牙用户态|内核 H-141（BT 6.0 / `BoardBluetooth`）已验|`tools/mkxpc.c` 屏蔽 `BTServer`/`bluetoothd`、`xpc-sink` 拦截 `com.apple.bluetooth*`；放行前需单独验证配对与音频|
|NFC|`kernel-0141` `ST21NFC@0x08` 默认待机（`nfc_sm8750=0`）|`nfcd` 被屏蔽、`com.apple.nfcd.hwmanager` 被拦截；无 Apple SE/`passd` 硬件|
|电池充电|`kernel-0104` `BQ27Z561@0x55` 只读电量计已验|缺 USB 插拔（`pmic_glink`/`battmgr`）、充电 UI 与充电控制；先 Android 只读取证，详见 [BATTERY_CHARGING_BRINGUP.md](BATTERY_CHARGING_BRINGUP.md)|
|相机|未启动|`camerad`/`cameraispd` 被屏蔽；无 SM8750 CCI/CSIPHY/IFE/传感器驱动，未接 `components/camera/`|
|指纹 / 生物识别|未启动|`biometrickitd`/`pearld`/`sepd`/`seputil` 被屏蔽；无 Apple SEP 与屏下超声波指纹适配|
|App Store / Apple ID|未打包|上游 `components/apple-id/` 与 ~45 MB `sapd` 超出 RAM 盘预算需落盘 `/usr/local/sapd`；`mobileactivationd` 未激活（禁将 `libhakios-mescal.dylib` 注入 `locationd`）|
|残余退出与实验项|`GCWidgets`/`StocksWidget` 已归零|`STExtractionService` `ns=28 code=0x105` 偶发退出；`bb=1`、`gpu_reclaim=1`、`gpu_ib256=1`、`17 Pro Max` IDNT 仍为 `PENDING_DEVICE_TEST`|

## 独立开关与回退

|参数|默认及实验|
|---|---|
|mic_pad_db|本轮新增，0 关闭，1–18 为附加数字衰减 dB，Mic 用 6|
|voice_audio / bb / voice_echo|`voice_audio` 默认 `1`（显式传 `voice_audio=0` 或 `bb=1` 时关闭）；`voice_echo` 默认 `1`（`voice_echo=0` 可对照）；可读写 `kern.hakios.voice_volume`（`0..100`，`50=0 dB`，默认 `75≈+6.1 dB`，`100=+12 dB`）、`kern.hakios.voice_tx_gain_db`（`0..24`，默认 `12 dB`，免提 `+3 dB`）与 `kern.hakios.voice_mute`（`0/1`，通话起停自动复位为 `0`，由 `CXSetMutedCallAction` 驱动）；只读 `kern.hakios.cellular_sms_slot_applied` 确认 WMS 线路；打包拒绝重复或冲突|
|gpu_reclaim / gpu_ib256|均 0，各自 1 开启。默认 128 IB，kept 256 MiB|
|scmi_scene / th_ladder / adreno8_early / net_idle / wifi_quiet / metal_quiet|均默认关闭，逐项置 1。保留 scmi_gov，禁止叠加 xuanyuan-schedd|
|nfc_sm8750 / --mem-window|0 待机 / 默认 `off` (`7.75 GiB`)。`port/iphone17promax` **`bb8269c` 已真机验证 `--mem-window 16gb` (`0x3C0000000`)**：在 16 GB 机型常驻 ADB 模式下成功申请 `13,280 MB`（`12.97 GiB`）连续物理窗口（须先 `push` 载荷再 `images`/`start`）|
|diag|默认关闭。功耗组用 1800 秒，每 5 秒，覆盖 780 秒四阶段|

## 仅供机主在独立本地克隆中执行

须具备 gh、Python 3、Bash、adb、fastboot、sha256sum。使用历史 P8C 私有材料，work/private 下放 fw/ 和 SHA256SUMS（在 fw 内）、identity.bin、usb.bin、loader.efi、boot-p8c-adb-resident.img。只接受 assemble.py 固定摘要，缺失或不符立即停止。历史 loader 不验证新 loader 扩窗。不要上传任何私有输入、输出或日志。

```bash
set -euo pipefail
git switch port/haotian-offline
git pull --ff-only
sha=$(git rev-parse HEAD)
branch=$(git branch --show-current)
pick_run() {
  gh run list -b "$branch" --commit "$sha" -w "$1" -s success -L 1 --json databaseId --jq '.[0].databaseId // empty'
}
for wf in check.yml cellular-dylib.yml kernel-macos.yml annibale-metal-macos.yml; do
  id=$(pick_run "$wf")
  test -n "$id" || { echo "STOP $wf $sha"; exit 1; }
  echo "$wf $id"
done
sha256sum -c docs/PATCHES.sha256
bash scripts/sync-upstream.sh
bash scripts/apply-patches.sh --check
bash scripts/apply-patches.sh
bash scripts/verify-build-gates.sh --static
umask 077
input=$PWD/work/private
out=$PWD/work/accept-$sha
mkdir "$out"
printf '%s\n' "$sha" > "$out/revision.txt"
cp "$input/boot-p8c-adb-resident.img" "$out/boot-p8-adb.img"
test ! -e "$input/kernel" && test ! -e "$input/metal" || exit 1
gh run download "$(pick_run kernel-macos.yml)" -n "haotian-kernel-$sha" -D "$input/kernel"
gh run download "$(pick_run annibale-metal-macos.yml)" -n "haotian-annibale-metal-arm64e-$sha" -D "$input/metal"
python3 scripts/device-test/assemble.py "$out" "$input"
(cd "$out" && sha256sum -c *.xnup.sha256)
```

确认仅连接目标手机，已在 fastboot 且系统卷为匹配的 ufs_darwin2。以下函数只在机主开始上机时使用。每次先回到 fastboot，单次只投一个载荷。异常时停止负载，重启回原系统或执行基线。

```bash
boot_ram() (
  set -eu
  cd "$out"
  test "$(cat READY)" = "$sha"
  sha256sum -c "$1.xnup.sha256"
  echo '0dc314300135be085d6840743332164c658d12b5cf33f9dca4eae3066976d52b  boot-p8-adb.img' | sha256sum -c -
  fastboot boot boot-p8-adb.img
  adb -s UEFI000001 wait-for-device
  adb -s UEFI000001 push "$1.xnup" /ram/
  adb -s UEFI000001 shell start
)
boot_ram Desktop
# 每次回 fastboot 后单独运行以下一条。Full 是整合默认回退。
# boot_ram WiFi
# boot_ram Register
# boot_ram Data
# boot_ram Full
# boot_ram Mic
# boot_ram Voice
# boot_ram RouteB
# boot_ram GPU
# boot_ram Power
# boot_ram Scenes
# boot_ram Ladder
```

- Desktop 验证桌面 Metal 2、滚动、亮度、触控、按键、截图、旋转、气压、马达、双扬声器、蓝牙和 NFC 待机。禁止 panic、SMMU fault、NO_RANGE 或触控退化。
- WiFi、Register、Data、Full 逐级检查 2.4/5 GHz、断链图标、注册与实际流量。两卡均开、逐一关闭、换数据卡、飞行模式，记录展开面板行数、标签、槽位、数据按钮请求与实际会话。分别测试来电。连续观察电量超过历史跳变窗口，核对 SOC、deferred、accepted、published 与低电量提示。
- Mic 与 Full 同场景录音，比对底噪、削顶、短读与呼啸。Voice 仅用可控普通号码，双向听感且 before stop 前 rx_done 和 tx_done 持续增长才通过。挂断回收不计，检查外放与录音恢复。RouteB 单独核对 QMUX、CommCenter、ABM、CarrierBundles、真实 IMS 注册与网络，不与 Voice 叠用。
- 定位启动地图后执行 `python3 scripts/collect-location.py > "$out/location-summary.txt"`，核对进程存活、GNSS 真定位及同进程映像资料。脚本只提取现有日志字段，缺失时还需要机主本地崩溃报告。不要保存坐标。
- Power、Scenes、Ladder 各自启动后运行下列采集，每次更换变量。冷态 120 秒、升温 180 秒、稳态 300 秒、冷却 180 秒。亮度和负载固定，观察逐级限频、滞回、恢复、空闲、timer trap 以及失联。缺温度、时间停滞、故障或明显过热立即中止。采集文件仅本地保留。

```bash
phase=Power
python3 scripts/collect-power.py --serial UEFI000001 "$out/$phase"
```
