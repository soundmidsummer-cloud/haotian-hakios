# HakiOS · 小米 15 Pro (`haotian`) 工程交接文档

**更新日期**：2026-12-26（对应 `H-171` / `A-37`）  
**目标机型**：Xiaomi 15 Pro（`haotian` / `2410DPN6CC`）· Snapdragon 8 Elite (`SM8750`) · Adreno 830  
**系统组合**：Darwin 26 / iOS 26.6.2 (`23G90`) · XNU 12377 (`arm64e`)  
**唯一主线**：`https://github.com/soundmidsummer-cloud/haotian-hakios`（仅保留 **`main`** 分支）

---

> **2026-12-26 注（`port/iphone17promax` 分支）**：`origin/main` 已前进到 `6d8ef39`（`kernel-0140..0141` + 用户态 sensors/GNSS/NFC）；**最近真机验收基线仍为本文所记的 `dfa4c21`（`kernel-0135` / `H-171`）**。本文中的 “142/143 patches” 是当时口径，当前补丁计数为 `patches/kernel-*.patch` 141 + `patches/opencore-*.patch` 8 = 149（含本分支 `kernel-0142`；计数口径见 `HAOTIAN_BASELINE_AUDIT.md` §2）。身份/硬件分层与 Phase 1/2 状态见 `IPHONE17PROMAX_MIGRATION_STATUS.md`。

## 1. 当前仓库与基线状态

- **最新已真机验收基线（`H-171`）**：`dfa4c21`（`kernel-0135`，`142 patches`）
  - CI：`check` `51887207910` / `cellular-dylib` `51887207930` / `kernel` `51887207982`（全部 6 个 Job 绿灯）
  - 载荷：`Full-dfa4c21.xnup`（`32,206,336 B` / `30.71 MiB`，`sha256=9ccb5cb6d7e19623bdfb9a33f8513aa1fd45c24228ebedda640b797ae1ebd553`）
  - 启动镜像：`work/realdevice/p8-adb-aid8023/boot-p8-adb-aid8023.img`（`42 checks, 0 failed`）
- **最新已实现待真机复测提交**：`2bc1b89`（`kernel-0136`，`143 patches`）
  - 静态门禁：`verify-build-gates.sh --static` PASS（`143 patches`）
  - CI：`check` `51892603907` PASS、`cellular-dylib` `51892603933` PASS、`kernel` `51892603983` 构建中

### 近期提交演进（`H-170` → `H-171` / `kernel-0136`）

| 提交 | 补丁 | 核心内容 | 状态 |
|---|---|---|---|
| `4b1b2cd` / `9bc46a1` / `375583d` | `kernel-0131` | 真实 QMI DMS 基带版本 / MCC / MNC / IMS 合规透出、截图存相册、长按关机 GUI、切换地区不卡死 | ✅ 已真机验收（`H-170`） |
| `1afd71e` + `828020c` | `kernel-0132` | SM8750 真双卡 DSDS（`cellular_sim_mask` / `data_slot` / `voice_slot`、UIM 分槽启停、WDS/DSD/Voice/IMSA/IMSS/WMS 订阅绑定）、听筒路由、`modem_apps` GPR、5 GHz Wi-Fi（`ath12k`） | ✅ 已合入主线 |
| `e561312` | `kernel-0133` | 双卡 DSDS 切换与初版 SM8750 语音音频图试验 | ✅ 已合入主线（发现部分 VCPM 图会卡死 ADSP） |
| `d5297c0` | `kernel-0134` | 并发双槽 `ims_pdn[2]`（slot 0 → MUX 2 `pdp_id=1`，slot 1 → MUX 3 `pdp_id=2`）、`nas.c` 忽略非请求 `0x24` (`flags==4`)、`adsp_sm8750.c` `gpr fail` 限流、`audio_sm8750.c` 语音 token 过滤与 `kern.hakios.voice_audio_enable` 开关、About `已关闭` / `Off` | ✅ CI 全绿 & 已真机实测 |
| `dfa4c21` | `kernel-0135` | 修复 `uim_receive()` 与 `sim_reprobe_us` 在 DEACTIVATE 时误清 `nas_ctl_asked`（新增 `uim_prov_act_pending_mask` + `nas_ctl_pending_mask`）、修正 `imsa`/`imss` `BIND_SUB` 日志、`g_voice_audio_enable = 0` 默认关闭（保护双扬声器与语音备忘录）、`my_plan_cell_refresh()` 居中标签补齐 | ✅ **当前真机验收基线（`H-171`）** |
| `2bc1b89` | `kernel-0136` | `nas.h`/`nas.c` 日志化 `0x0045` 并轮询解析 `0x004D` (`NR5G TLV 0x4A` + LTE/WCDMA/GSM)；`modem_sm8750.c` 在 `UIM_CHANGE_PROVISIONING_SESSION` 完成后 `nas_rebind_pending` 重绑 `nas_client` & `nas_ctl_sub`；`inject_cellular.m` 修复 `selectedPlanItems`、禁用行强制 `PSUICellularPlanTableCell` 并取消隐藏、About 背面 SIM 补齐 `蜂窝网络技术` | ⏳ `check`/`cellular-dylib` 已绿，`kernel` 构建中，待真机复测 |

---

## 2. 铁律与环境防坑清单

1. **严格纯 RAM 启动（严禁刷写）**：
   - 只允许 `fastboot boot` + `adb push /ram/`，**严禁**任何 `fastboot flash` / `dd` 分区写入。
2. **必须使用的 RAM 启动镜像**：
   - **✅ 必须使用**：`F:\ios-haotian\work\realdevice\p8-adb-aid8023\boot-p8-adb-aid8023.img`（`100,663,296 B`，包含 `0002-opendu-hand-ufs-to-the-os.patch` 与 `acoustic-id 8023`）。
   - **❌ 严禁使用**：旧版 `F:\ios-haotian\work\realdevice\boot-xnuuefi-adb.img`（缺少 UFS handoff 补丁，会导致 OpenDuet 探测 UFS LUN 0 10 秒超时并破坏 `/dev/ufs_darwin2` 挂载）。
3. **打包 XNUP 必须保留已验证的 `loader.efi`**：
   - 保留 `260,608 B` 的 `loader.efi`（`sha256=4471bb6e3c058e9a...`，参考 `F:\ios-haotian\work\boot-e561312\Full-e561312.xnup`）。
4. **基带 10 项合规红线（零伪造）**：
   - 禁止伪造或写死：IMEI/MEID、RF 校准、发射功率/PA、支持频段、MCC/MNC、APN、PCI/ARFCN、5G NSA/SA 状态、IMS/VoLTE/VoNR 参数、Modem 固件版本（须从 QMI DMS/NAS/IMSA/Modem 真实读取）。
5. **仓库清洁与安全边界**：
   - 仅保留单一 `main` 分支；严禁提交原始设备日志、个人电话号码、`work/` 目录及未跟踪的 `scripts/pack_test_tmp.sh`。
6. **Windows 宿主环境规则**：
   - PowerShell 5.1 使用 `;` 与 `$LASTEXITCODE`（不要用 `&&`/`||`）；
   - Git Bash 必须设置 `TMPDIR=/f/ios-haotian/work/tmp`；
   - 不要在同一条命令行中混用 `git` 与 `gh.cmd`。

---

## 3. 真机已验收功能清单（`dfa4c21` / `H-171`，严禁回退）

- ✅ **桌面与 GPU**：SpringBoard + Metal 2 硬件渲染流畅，0 panic，更改语言注销重启恢复亮屏，切换地区不再卡死。
- ✅ **双扬声器外放**：双 `CS35L43` 外放正常，**且拨打 `10010` 并挂断后外放不再失效**。
- ✅ **语音备忘录（硬件麦克风）**：`WCD9395` `swr_mic2/3` 录音与回放正常，**且拨打 `10010` 并挂断后录音/回放不再失效**。
- ✅ **5 GHz / 2.4 GHz Wi-Fi**：扫描、加入 5 GHz 网络并正常浏览网页。
- ✅ **纯 5G 上网与副卡 DSDS 业务**：关闭主号并关闭 Wi-Fi 后，**副卡（Slot 2）可正常打开网页并拨打 `10010`**；主号启用时纯 5G 浏览正常。
- ✅ **关于本机**：显示真实 QMI DMS 基带版本 `MPSS.DE.7.0.c5-00042-PAKALA...`，关闭主号后正面 SIM 卡 4 行均显示 `已关闭`。
- ✅ **短信（`MobileSMS`）**、**`CS40L26` 震动**、**自动与手动亮度**、**短按截图并保存至相册**。
- ✅ **长按组合键关机 GUI**：音量加/减 + 电源键按住约 1.5s 弹出原生「滑动来关机」。机主已抓日志核实并确认这是原生 Face ID iPhone 正确逻辑，**不要修改 `tools/inject_calls.m` 的组合键逻辑**。

---

## 4. 三条在研主线的精确状态与下一步

### 主线 B：双卡 DSDS 完整闭环（收尾阶段）

- **已达成（`dfa4c21`）**：关闭主号后，副卡 5G 上网与 `10010` 拨号完全正常，正面 SIM 卡在关于本机 cleanly 显示 `已关闭`。
- **残余 2 项问题及根因（已在 `2bc1b89` / `kernel-0136` 修复，待真机复测）**：
  1. **状态栏仅 1 格且关于本机背面 SIM 卡显示 `无服务`**：`boot-dfa4c21/boot-posttest-utf8.log` 显示 `nas: bind reporting client to sub 1` 发生在 UIM DEACTIVATE 完成前；DEACTIVATE 结束后 `0x24`（Serving System）掉至 `0 (none)` 并永久卡住，尽管 `0x4f` 持续上报 `-79..-92 dBm (NR)` 且副卡 5G/VoNR 正常。`kernel-0136` 新增 `0x0045` 结果日志、`0x004D` (`NR5G TLV 0x4A` + LTE/WCDMA/GSM) 轮询解析（`registered = serving_reg || sysinfo_reg`），以及在 `UIM_CHANGE_PROVISIONING_SESSION` 完成后 `nas_rebind_pending` 重绑 `nas_client` 与 `nas_ctl_sub`（不发 `INITIATE_NETWORK_REGISTER`）。
  2. **设置 → 蜂窝网络禁用主卡行空白（~44pt 仅 `>`）**：禁用态行未按 `PSUICellularPlanTableCell` 渲染或居中标签被隐藏。`kernel-0136` 在 `tools/inject_cellular.m` 新增 `my_selected_plan_items()`、`my_plg_specifiers()` 强制 `cellClass` 与非空标题、`my_plan_cell_refresh()` 对禁用行显式显示 `_centeredBadgeView`/`_centeredNameLabel`/`_statusLabel` 并分流 `on=0` 日志，同时在关于本机背面 SIM 卡补齐 `HAKIOS_SIM2_RADIO`（`蜂窝网络技术`）。
- **下一步实操**：
  1. 待 `kernel` CI `51892603983` 绿灯后下载 `kernel` + `cellular-dylib` 产物；
  2. 保留 `260,608 B` `loader.efi` 打包 `Full-2bc1b89.xnup`，通过 `boot-p8-adb-aid8023.img` 纯 RAM 启动；
  3. 重点核对真机现象与日志标记：
     - `nas: BIND_SUBSCRIPTION result=`
     - `nas: sysinfo reg`（NR5G TLV `0x4A` 值）
     - `PLG spec cls=PSUICellularPlanTableCell`
     - `PlanCell ... on=0 hB= hCB= hN= hCN= hS=`

### 主线 C：机身明显发烫 / 空载 CPU 功耗优化（待启动）

- **`dfa4c21` 日志关键证据**：
  - `scmi-gov`：`dom0=0/15(cap=0 busy=19%) dom1=0/11(cap=0 busy=72%) changes=98 cpus=[0:72% 1:69% 2:19% 3:5% 4:1% 5:2% 6:0%]`（两颗大核空载长期占用 ~70–73%，且 `th_trip=580/th_clear=500` 将两域长期锁死在 `cap=0`，`changes=98` 不再波动）；
  - `cpufreq.c`：`timer reads trapped: 51k–95k/s`（大量 EL0 定时器读取陷阱）；
  - `batt8750`：持续放电 `-780..-1073 mA`，电芯 `T=37.3–40.5°C`；
  - 高频噪声：`wifi8750/ath12k` `mgmt rx` 占 **2,326 行**、`annibalemetal` `tl: cnt` 占 **779 行**、后台出现 `com.apple.WebKit.WebContent` `SIGKILL` 循环。
- **下一步定位动作**：
  1. 用启动参数 `cputop=10`（`drivers/board/cputop.c`）或采样确认究竟哪个进程/线程导致 CPU 0/1 长期 70%  busy 及 `56k–95k/s` 定时器陷阱；
  2. 降噪 `ath12k` `mgmt rx` 等无谓高频日志；
  3. 复核 `th_trip=580/th_clear=500` 与 `scmi-gov` 调频行为。

### 主线 A：VoNR / VoLTE 通话双向语音（受守卫保护，待独立设计）

- **为何必须保留 `g_voice_audio_enable = 0` 默认守卫**：在 `e561312` 与 `d5297c0` 实测中，仅打开精简 2 模块 `SCENARIO=3` VCPM 子图会导致 ADSP `APM` 永久死锁，连带破坏双 `CS35L43` 外放和语音备忘录。在 `dfa4c21` 默认关闭后（支持 `voice_audio=1` 或 `kern.hakios.voice_audio_enable` 显式开启），外放和语音备忘录在通话后均 100% 恢复正常。
- **`Mi_acdb_cal.acdb` 关键逆向事实**：
  - `SG_VOICE_RX (0xb0000040)` 实际使用独立容器 ID `0xe000004e`，包含 6 个模块（`0x07001057`、`0x07001009`、`0x07001088`、`0x07001096`、`0x07001018`、`0x07001074`）、5 个 VCPM Tag (`0x08001162`) 与 4 条连向 `SG_VOICE_TX (0xb000003f)` 的 IMCL 控制链路 (`0x08001061`, `0x41aa`/`0x41ac`)。
  - 小米 15 参考包 `dada-en3f-audio21-complete-20261225` 的 `hakios_dada_audio.c` **不包含**任何通话语音/VCPM/mailbox 实现。
- **后续路线**：待主线 B 与发热收敛后，按 ACDB 完整 PAL `Voice.cpp` 多 SG + IMCL + MDSP 语音信箱架构在 `voice_audio=1` 开关后逐步联调。

---

## 5. 常用命令速查

```powershell
# 1. 查看仓库状态（确认不误提交 scripts/pack_test_tmp.sh 与 work/）
git -C F:\ios-haotian status -s

# 2. 运行静态构建门禁（必须通过，当前 143 patches）
& 'C:\Program Files\Git\bin\bash.exe' -lc "export TMPDIR=/f/ios-haotian/work/tmp; cd /f/ios-haotian && bash scripts/verify-build-gates.sh --static"

# 3. 补丁反向应用校验
& 'C:\Program Files\Git\bin\bash.exe' -lc "cd /f/ios-haotian/upstream/kernel && git apply --reverse --check /f/ios-haotian/patches/kernel-0136-dsds-nas-nr5g-rebind-and-ui.patch"

# 4. 查询最新 CI 状态（勿与 git 写在同一行）
& "C:\Users\Administrator\.gemini\config\plugins\github\skills\github\scripts\gh.cmd" run list --repo soundmidsummer-cloud/haotian-hakios --limit 6
```
