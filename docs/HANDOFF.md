# HakiOS · 小米 15 Pro (`haotian`) 工程交接文档

**更新日期**：2026-12-27（分支证据 A-42，最近真机基线 H-172）<br>
**目标机型**：Xiaomi 15 Pro（`haotian` / `2410DPN6CC`）· Snapdragon 8 Elite (`SM8750`) · Adreno 830  
**系统组合**：Darwin 26 / iOS 26.6.2 (`23G90`) · XNU 12377 (`arm64e`)  
**唯一主线**：`https://github.com/soundmidsummer-cloud/haotian-hakios`（主线 `main`，本交接分支 `port/iphone17promax`）

---

## 当前分支交接 · 2026-12-27

`port/iphone17promax` 含 149 个 kernel 补丁与 8 个 opencore 补丁，共 157 个。另有独立 Annibale 补丁 4 个。当前完整提交号与云端归档摘要见交付包 ci.json。最近真机验收仍为 `423ff4b`（H-172），以下 main 记录保留为历史背景。分支新增行为均待真机验证。

- **显示**。原 13 MiB 三槽容不下 1320×2868×4。kernel-0150 新增默认关的 `dpu_wide=1`，在同一 43 MiB splash 内复用已有两个 1440×3200 缓冲区。没有扩大 SMMU 映射。缩放相位、坐标、双槽提交、超时拒写、局部合成、退出恢复已做宿主验证。只有真机能验证面板显示、功耗和延迟。
- **载荷核验**。使用 `bash scripts/run-power.sh baseline` 或 `experiment`。运行前用 UEFI 的 `images` 核对 XNUP、RAM disk 和命令行。仅 `info` 不包含内核与载荷详情，旧交付脚本不适用于本次测试。
- **独立开测**。先按 [功耗与显示手册](POWER_HANDOFF.md) 打常规对照，再用全新 OUT 与 `--display-test`。两组保持 d93ap 身份，均请求 1320×2868，仅实验组开启双槽。只要尺寸、槽位或日志条件未满足，就不能认定目标已上屏。异常立即停载，冷启动常规 baseline。
- **身份**。active 仍为 `iphone16pro`。IDNT、Audio Tunings 和 EventTimingProfiles 依赖本机私有证据。[产品预检](../product/README.md) 只读核对，绝不激活或提交私有内容。D-04 与 D-05 分开判定。
- **功耗**。0148 为回收与锁修复，0149 和 Annibale 0004 的六个试验开关与显示开关互相独立。默认单一 scmi-gov。详见 [静态审计](HAOTIAN_POWER_AUDIT.md) 与 [迁移清单](../IPHONE17PROMAX_MIGRATION_STATUS.md)。

## 1. 当前仓库与基线状态

- **最新已真机验收基线（`H-172`）**：**`423ff4b`**（`kernel-0142`，**`149 patches`**）
  - CI：`check` `51924141896` / `cellular-dylib` `51924141913` / `kernel` `51924141966`（全部 6/6 Job 绿灯）
  - 载荷：`work/p8c-ci/p8c-423ff4b.xnup`（`31,899,840 B` / `30.42 MiB`，`sha256=962534be89d5e3f2`）
  - 启动镜像：`work/p8c-ci/boot-p8c-adb-resident.img`（含 `261,632 B` `loader.efi`，纯 RAM 启动、零分区写入）
  - 实测日志：`work/p8c-logs/423ff4b/log_post_user.txt`（`1,331,005 B` / `14,192` 行，不入 git）
- **上一验收基线（`H-171`）**：`dfa4c21`（`kernel-0135`，`142 patches`；`Full-dfa4c21.xnup` `32,206,336 B`，`sha256=9ccb5cb6d7e19623bdfb9a33f8513aa1fd45c24228ebedda640b797ae1ebd553`）

### 近期提交演进（`H-170` → `H-172`）

| 提交 | 补丁 | 核心内容 | 状态 |
|---|---|---|---|
| `4b1b2cd` / `9bc46a1` / `375583d` | `kernel-0131` | 真实 QMI DMS 基带版本 / MCC / MNC / IMS 合规透出、截图存相册、长按关机 GUI、切换地区不卡死 | ✅ 已真机验收（`H-170`） |
| `1afd71e` + `828020c` | `kernel-0132` | SM8750 真双卡 DSDS（`cellular_sim_mask` / `data_slot` / `voice_slot`、UIM 分槽启停、WDS/DSD/Voice/IMSA/IMSS/WMS 订阅绑定）、听筒路由、`modem_apps` GPR、5 GHz Wi-Fi（`ath12k`） | ✅ 已合入主线 |
| `e561312` | `kernel-0133` | 双卡 DSDS 切换与初版 SM8750 语音音频图试验 | ✅ 已合入主线（发现精简 VCPM 图会卡死 ADSP） |
| `d5297c0` | `kernel-0134` | 并发双槽 `ims_pdn[2]`、`nas.c` 忽略非请求 `0x24` (`flags==4`)、`adsp_sm8750.c` `gpr fail` 限流、`kern.hakios.voice_audio_enable` 开关、About `已关闭` / `Off` | ✅ CI 全绿 & 已真机实测 |
| `dfa4c21` | `kernel-0135` | 修复 UIM DEACTIVATE 误清 `nas_ctl_asked`、`g_voice_audio_enable = 0` 默认关闭（保护双扬声器与语音备忘录）、`my_plan_cell_refresh()` 居中标签补齐 | ✅ 已真机验收（`H-171`） |
| `2bc1b89` | `kernel-0136` | `nas.c` 轮询解析 `0x004D` (`NR5G TLV 0x4A`)、UIM 完成后 `nas_rebind_pending` 重绑、`PSUICellularPlanTableCell` 禁用行修复、背面 SIM `蜂窝网络技术` | ✅ 已合入主线 |
| `8438074` + `6e3c441` | `kernel-0137` | 按卡号解析 SIM 开关、刷新活跃线路、默认启用 SoundWire 麦克风、将成对 RX/TX VCPM 语音图置于 `g_voice_audio_enable=0` 守卫后 | ✅ 已合入主线 |
| `928d7f8` | `kernel-0138` | SoundWire 余量与每次采集轨计数、单卡状态刷新与开关缓存 | ✅ 已合入主线 |
| `7f975ea` | `kernel-0139` | 仅在接通通话时打开麦克风、试验远端参考支路与状态更新恢复 | ✅ 已合入主线 |
| `35cee16` | 用户态 | 移植 `nx789j` `libhakios-audiomxd.dylib`（`endpointmanager.xpc` 匿名 stub）、调优 `xpc-sink` 与状态栏信号格 | ✅ 已合入主线 |
| `6d8ef39` + `8d357e4` | `kernel-0140..0141` | SSC → IOHID26 传感器/自动旋转/BMP5 气压计、`locationd`/`gpsd`/`XTRA`、`ST21NFC@0x08`（默认 `nfc_sm8750=0` 待机）及 CI 编译修复 | ✅ 旋转/气压计/NFC 待机已实测 |
| `64b7d02` | `kernel-0142` | 并发第二路 SIM2 QMI Voice 客户端（`voice_port2` 绑定 `sub=1`，`kcid = cid + 16`）、全屏来电 UI hooks、`inject.conf` 拆分 `locationd` 双行、`locationd`/`gpsd`/`InCallService` 目录与 plist | ✅ **已真机验收（`H-172`：主/副卡均全屏来电）** |
| `a004c42` | 用户态 | 状态栏在 `en0` 连接时显示 Wi-Fi 图标并隐藏 `5G` 角标、放行 `SpringBoard` → `chronod` 恢复控制中心控件、补齐 `ControlCenter`/`chronod`/`wifid` `var.skel` 目录 | ✅ **已真机验收（`H-172`）** |
| `423ff4b` | 用户态/`mkxpc` | 剪除已禁用守护进程对应的 Audio HAL 插件（`BTAudioHALPlugin`、`usbaudiodxpc`）、`xpc-sink` 扩至 32 服务（15 即时拒绝 + 17 自适应退避）、移植 `libhakios-chrono.dylib`（HEIC→PNG + `0x3e9` widget 守卫）、清理 `audiomxd` 双重日志并加 16 槽查找诊断 | ✅ **当前真机验收基线（`H-172`：待机 CPU/温控根治）** |

---

## 2. 铁律与环境防坑清单

1. **严格纯 RAM 启动（严禁刷写）**：
   - 只允许 `fastboot boot` + `adb push /ram/`，**严禁**任何 `fastboot flash` / `dd` 写入 UFS/EFS/NV/LUN5 分区。
2. **必须使用的 RAM 启动镜像与 `loader.efi`**：
   - **✅ 必须使用**：`F:\ios-haotian\work\p8c-ci\boot-p8c-adb-resident.img`（搭配 `work/p8c-ci/p8c-stageA-r2-8dc169c.xnup` 中的 `261,632 B` Resident-ADB `loader.efi`；历史兼容包为 `work/realdevice/p8-adb-aid8023/boot-p8-adb-aid8023.img`）。
   - **❌ 严禁使用**：旧版 `F:\ios-haotian\work\realdevice\boot-xnuuefi-adb.img`（缺少 UFS handoff 补丁，会破坏 `/dev/ufs_darwin2` 挂载）。
3. **触摸与 NFC GPIO 物理隔离红线**：
   - `haotian` Synaptics S3910 SPI 使用 `GPIO 32..35`；`ST21NFC@0x08` 仅允许使用 `GPIO 40/41/42/99/75/46` 且默认 `nfc_sm8750=0` 待机。
4. **`com.hakios.xpc-sink.plist` 防碰撞红线**：
   - **严禁**接管活跃或受专用机制保护的服务：`com.apple.airplayd`、`com.apple.coremedia.endpointmanager.xpc`、`com.apple.fairplayd.*`、`com.apple.locationd.*`、`com.apple.wifid`、`com.apple.audioanalyticsd`、`com.apple.remindd`、`com.apple.Maps.*`、`com.apple.CommCenter.*`、`com.apple.chronod*`、`com.apple.cloudd`。
   - `StatusKit.*`、`backupd`、`wifianalyticsd*`、`bluetooth*`/`BTServer*`/`BTAudioHALPlugin.xpc`/`usbaudiod` **必须留在自适应退避队列**（`ImmediateRejectServices` 之外），防止无退避重连风暴。
5. **语音音频默认守卫**：
   - 保持 `g_voice_audio_enable = 0` 默认关闭（仅允许 `voice_audio=1` 显式试验），确保通话挂断后双扬声器与语音备忘录零污染。
6. **基带 10 项合规红线（零伪造）**：
   - 禁止伪造或写死：IMEI/MEID、RF 校准、发射功率/PA、支持频段、MCC/MNC、APN、PCI/ARFCN、5G NSA/SA 状态、IMS/VoLTE/VoNR 参数、Modem 固件版本（须从 QMI 真实读取）。
7. **仓库清洁与 Windows 宿主规则**：
   - 仅保留单一 `main` 分支；严禁提交 `work/`、原始日志、个人电话号码或临时脚本；不要修改 `upstream/kernel` 与 `upstream/bootloader`。
   - PowerShell 5.1 使用 `;` 与 `$LASTEXITCODE`（禁用 `&&`/`||`）；Git Bash 须设置 `export TMPDIR=/f/ios-haotian/work/tmp` 与 `PATH=/f/ios-haotian/work/tmp/bin:$PATH`。

---

## 3. 真机已验收功能清单（`423ff4b` / `H-172`，严禁回退）

- ✅ **发热与待机 CPU 风暴已根治（`423ff4b` 实测数据）**：
  - 待机总 CPU（375 进程）：`16.1–24.1 s / 10 s` → **`1.70–1.71 s / 10 s`**（下降约 **10×–14×**）；
  - `launchd[1]`：`7,585–8,494 ms / 10 s` → **`7–8 ms / 10 s`**（下降约 **1,000×**）；
  - `audiomxd`：`3,850–4,932 ms / 10 s` → **`0–25 ms / 10 s`**（且 `hakios-audiomxd26` 首次触发 `served first 'gemp' with objectID=0`）；
  - `timer reads trapped`：`121k–149k /s`（`0 times parked`）→ **`2,021–2,666 /s`（`parked now`）**（下降约 **55×**）；
  - `scmi-gov`：`dom0=0/15(cap=15 busy=0%) dom1=3/11(cap=11 busy=8%)`（零热限频）；
  - 稳态 SoC 最热点温度：`55.3–59.6 °C` → **`38.0 °C`**（整机放电电流由 `-1,234 mA` 回落至 **`-581..-636 mA`**；机主确认体感明显凉爽且流畅，0 panic / 0 `ScreenTimeWidgetExtension` `0x3e9` SIGKILL）。
- ✅ **双卡主/副卡全屏来电界面（`64b7d02` / `kernel-0142`）**：主卡（SIM1）与副卡（SIM2）作为被叫时均确定弹出原生全屏 `InCallService` 来电界面（`preferredPresentationMode -> 2` + `voice_port2`）。
- ✅ **控制中心下拉菜单（`a004c42` + `423ff4b`）**：控件对齐、顺畅不卡顿（`libhakios-chrono.dylib` 拦截 `public.heic -> public.png` 并抑制 `PassbookWidgets`/`HomeWidget`/`HealthBalance`/`Sleep`/`ScreenTime` 看门狗循环）。
- ✅ **状态栏 Wi-Fi 图标（连接态）**：连接 Wi-Fi 后状态栏正确出现 Wi-Fi 图标并隐藏 `5G` 角标（断开残留与电量图标问题见第 4 节）。
- ✅ **传感器、自动旋转、气压计与 NFC 待机（`kernel-0140..0141`）**：自动横竖屏切换正常、`BMP5` 气压计上报（`998.192 hPa`）、`/dev/hakios-nfc` 默认待机且 Synaptics 触控零回退。
- ✅ **继承已验收项（`H-170..H-171`）**：Metal 2 桌面与 0 panic、语言/地区切换恢复、Synaptics S3910 触控、实体键/短按截图存相册/长按组合键「滑动来关机」GUI、双 `CS35L43` 扬声器外放（通话挂断后正常）、`CS40L26` 震动、自动与手动亮度、2.4/5 GHz Wi-Fi 上网、5G NR 与副卡 DSDS 上网/`10010` 拨号、关于本机真实基带版本、`MobileSMS` 短信、语音备忘录录音与回放（通话挂断后正常）。

---

## 4. 残余问题与下一轮精准入口

1. **状态栏 Wi-Fi 断开残留、顶部电池图标缺失与电量虚报 `1%`**
   - **Wi-Fi 断开残留（`tools/inject_cellular.m`）**：关闭 Wi-Fi 后（日志 `L10099: net: en0's link (haotian WCN7861 (ath12k)) is down`），顶部 Wi-Fi 图标未消失；`wifi_en0_connected()`（约 `L5603`）仅检查 `getifaddrs`（未读取 `SIOCGIFMEDIA` / `IFM_ACTIVE` 链路状态），`en0` down 后仍可能判定为连接。
   - **顶部电池图标缺失（`tools/inject_cellular.m`）**：核查 `augment_status_data_ex()`（约 `L5830`）在同时存在 `wifiEntry` + 双 `cellularEntry` 时是否覆盖或挤压 `STStatusBarDataBatteryEntry` 尾槽宽度，并关注日志 `L13830: exec: batteryintelligenced[221] ends by signal 9, reason namespace 1 code 0x11`。
   - **电量虚报 `1%`（已确认 100% 为虚报，根因已定位）**：`423ff4b` 全程真实电量为 **`SOC=93%–96%`、`V=4321–4354 mV`、`rem=5347–5499 / full=5774 mAh`、`cyc=133`**；但在日志 `L6979` 捕获到瞬态异常 **`batt8750: BQ27Z561@0x55: SOC=94% V=4321mV I=-1148mA T=25.70C rem=0 full=5774 cyc=133`**（同时在 `L991`/`L2354`/`L3352`/`L8906` 出现 4 次 QUP1 SE5 GPIO52/53 读取失败）。`patches/kernel-0104-battery-sm8750-bq27z561.patch`（`battery_sm8750_thread` 第 242–264 行）忽略了 `(void)bq_read_u16_retry(BQ_REG_REM_CAP, &rem)` 失败并将 `rem > 10000u` 清零，随后把 **`b.charge_uah = 0`、`b.full_uah = 5774000`** 直接上报给 `hakios_battery_report(&b)` → `BoardBattery.cpp` (`IOPMPowerSource`)，导致 iOS 按 `0 / 5774 mAh` 钳位弹出 **`1%`** 低电量提示。**下轮修法**：在 `battery_sm8750_thread` 缓存 `last_rem` / `last_full`（当 `soc >= 2%` 或 `mv >= 3400 mV` 时绝不上报 `charge_uah=0`，回退至 `last_rem` 或 `(soc * last_full) / 100`），并复核 `BoardBattery.cpp` 的 `CurrentCapacity` 与 `percent_hundredths` 优先级。
2. **控制中心仅显示单卡信号 & 蜂窝数据图标灰色**
   - 实测现象：下拉控制中心控件对齐且流畅，但只显示 1 张 SIM 卡信号，蜂窝数据图标呈灰色。
   - 排查入口：检查 `tools/inject_cellular.m` 对 `ToggleCellularDataModeExtension` 与 `ControlCenterControlsExtension` 的开关状态/图标着色 hook（注意日志 `L13840..13847` 两扩展在后台按 `code 0x11` 退出属系统回收）。
3. **定位 / 地图无法使用（`locationd` 仍 `SIGSEGV` 循环）**
   - `423ff4b` 已验证双行修复生效（`DYLD_INSERT_LIBRARIES=/hakios/lib/liblocationd-silo.dylib:/hakios/lib/libhakios-locationd.dylib`，且 `CLMescalSigner` 守卫已打印），但 `locationd` 仍触发 3 次空指针崩溃：`hakios: crash locationd[588/662/706] signal 11 pc 2ae009e04 far 0 esr 92000005 slide 8c64000`（`x0=x1=x2=0`，`lr` 位于 `locationd` 主映像）。
   - 排查入口：用 `pc - slide` / `lr - slide` 对齐 `23G90` `locationd` 符号，检查 `inject_locationd_gnss.c` 的初始化钩子。
4. **VoLTE / VoNR 通话双向无声（受守卫保护）**
   - 保持 `g_voice_audio_enable = 0` 默认关闭。
   - 小米 15 Pro 真机 Android ACDB 拓扑已只读归档至本地 `work/haotian-acdb/`（含 `sun_mtp/`、`sun_qrd/`、`sun_qrd_sku2/`、`IDP_UPD/` 及 `audio_policy_configuration.xml`，不入 git），供后续在 `voice_audio=1` 开关下完整实现多 SG + IMCL + MPSS Domain 1 语音会话。
5. **Audio HAL 剪枝补齐 1 项文件名（`tools/mkxpc.c`）**
   - `423ff4b` 日志显示系统实际插件名为 `CarPlayHalogen.driver`（而非 `CarPlay.driver`），故本次跳过 2 个（`BTAudioHALPlugin`、`usbaudiodxpc`）；下轮将 `CarPlayHalogen.driver` 加入跳过列表即可。

---

## 5. 常用命令速查

```powershell
# 1. 查看仓库状态（勿误提交 work/ 或临时文件）
git -C F:\ios-haotian status -s

# 2. 抓取运行中 iOS 26 的完整实机日志（原始字节，避免 PowerShell 重定向乱码）
python -c "import subprocess, pathlib; pathlib.Path(r'f:\ios-haotian\work\p8c-logs\live.txt').write_bytes(subprocess.run(['adb','-s','UEFI000001','shell','log'],capture_output=True,timeout=30).stdout)"

# 3. 纯 RAM 启动已打包载荷（严禁 fastboot flash）
fastboot boot F:\ios-haotian\work\p8c-ci\boot-p8c-adb-resident.img
adb -s UEFI000001 push F:\ios-haotian\work\p8c-ci\p8c-423ff4b.xnup /ram/
adb -s UEFI000001 shell start

# 4. 运行静态构建门禁（当前 149 patches；本地 upstream 未打补丁时的 13 项提示属预期）
& 'C:\Program Files\Git\bin\bash.exe' -c 'export TMPDIR=/f/ios-haotian/work/tmp; export PATH=/f/ios-haotian/work/tmp/bin:$PATH; bash scripts/verify-build-gates.sh --static'
```
