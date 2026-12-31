# haotian 桌面、能耗与 GPS 分项验证

0186、0187 已更改 `--panel-sync`，下表仅记录 0180 的旧参数。当前显示实验见 [O2 面板切档与呈现同步](O2_120HZ_TRIALS.md)。

**d6a0660 基线停测**　[热峰、桌面换 PID、定位退出与离线回放](BASELINE_D6A0660.md) 已更新。TSENS 两次越过 95°C，四阶段采集未完成。暂缓下方上机实验，不升温控阈值。

适用 `port/iphone17promax`，`kernel-0180..0183`，182 个 kernel + 8 个 OpenCore 补丁，清单共 204 项。新增路径均为 **PENDING_DEVICE_TEST**。继续使用 V57AP、1206×2622、AnnibaleMetal、原 splash 映射、单一 SCMI 调频器。只做 RAM 启动，退出实验用原 baseline 冷启动。未使用任何私有 Apple 文件构建公共产物。

## 实测指向什么

证据取自 [83a1b3d 的 fefed35 复测表](FULL_RETEST.md#fefed35-实机复测汇总脱敏2026-12-28)，最新原始日志未随仓库发布。四轮日志摘要中的面板周期 16557–16586 µs，对应 60.29–60.40 Hz。四轮慢等待均为 0，六开关实验曾记录一次 `stale_shown=4`。运动窗峰值 89.5 fps 不能证明 120 Hz。较早 bb8269c 日志第 109、112 行显示 `autoref=80000001` 和 7066 µs 读出。后者比 8333 µs 短，仍不能证明面板已切档。需要区分 DSI 发送、INTF1 扫描计数、窗口服务器节奏、实际光学刷新。

A/B/C 运动窗口分别为 131、80、40、104，时长、缓存和热起点各异。直接比较 170、118、62、128 次长帧会误导。B→C 的 SpringBoard IR3 命中/存储从 99/93 到 231/25，但 backboardd 回放 275 条用了 2743 ms，TSENS 峰值 79.2→86.9 °C。不能单凭这两次启动判定因果。优先验证减少现场编译与同步回放，再试 120 Hz。固定网络、亮度、环境和操作次数，用相近电量计起温交错跑 A/B、B/A。不要把 GPS 冷启动并入功耗对照。

## 独立实验

以下路径相对于按序打完补丁的 `upstream/kernel/`。参数缺省均为 0。每行均可移除该组参数回退。命令中 `--enable` 会替换默认六开关实验集。

|目标|传给 scripts/power-kit.py 的附加参数|实现、观察与停止条件|
|---|---|---|
|排查定位进程冷页退出|虚拟内存单项 `--enable vm_usercopy`|0183 向 XNU `osfmk/arm64/loose_ends.c` 的 `bcopy_phys_internal` 加入独立分支，用户页读写与每 CPU 物理窗口分离，单块 ≤256 B 且不跨任一页。直接映射与物理互拷保持原路径。比较同样启动及地图操作下的 SIGABRT、文件错误、桌面长帧。|
|独立基带搜星|室外明确同意启动接收器后用 `--enable gnss_probe`|0182 `drivers/board/mpss.c:6848–6879` 在 LOC 可用后申请一次约 120 秒的会话，沿用既有 modem tick。只报计数。需要开始、位置报告、有效卫星 fix、结束和引擎关闭证据。已有客户端仍可继续持有会话。仅有 XTRA、请求发送或 GNSS yes 不计成功。|
|真实 gpsd 路径|先 `--enable gnss_live`，与 VM 单独验证后再试 `--enable vm_usercopy gnss_live`|0182 `drivers/board/loc.c:219–275` 和 `components/location/gnss_device.cpp:312–358,651–713`。在原 sysctl 上显式请求 80 B 扩展样本，保留 64 B v2 接口。只接受本会话有效定位、合法 UTC、未重复且年龄 ≤3 秒的报告。仅传 TLV 0x2c 中可确认为 GPS 的 PRN 1–32，无测试文件回退。不构造原始测量。gpsd 现有 1 Hz 计时器每 3 次续约，异常失联 10 秒后撤销请求，正常停止保留原 60 秒热启动宽限。|
|减少开机编译|先 `--cache-trial leaf --shader-cache-dir "$CACHE"`，再单独 `--cache-trial full --shader-cache-dir "$CACHE"`|0181 `init/init.c:1456–1489,1570–1579`。两镜像带相同 HTCACHE1，实验镜像才用 `cache_seed=1` 解包。leaf 仅 AIR/NIR/IR3，full 另含 harvest。用原导出应见 5130 / 5139 个文件和新增 init 检查通过。缺目录、截断、软链、越界或启动失败即退。|
|验证 CA 步长|先 `--enable fb_match fb_step`|0180 `drivers/iokit/MiniIOMobileFramebuffer.cpp:896–897`。步长分别为 32.32 秒和 mach ticks，固定在匹配后的刷新率；不会单独拉高面板频率。|
|物理切档候选|最后 `--panel-sync`|0180 `drivers/board/dpu_sm8750.c:792–850,1085`。实验组 `dpu_sync=1 dpu_hz=120 fb_hz=120 fb_match=1`。绕开旧四轮试写，在 CTL 首次锁存后复用 0174 的 O2 HS 包，正常提交已有 splash 帧。先测 60，再测两窗 120，按实际时间允许 ±1 个计数。失败尝试恢复 60；`restore60=0`、黑屏、闪烁或异常触控立即停止并冷启。|

**定位验收**。保留系统授权流程，开阔处先看 `probe end` 和 `position report`，再单独启动 live 组，授权地图并观察蓝点是否随实际移动，复核天气、拒绝授权、撤销、停止和再打开。依次检查 `hkgnss: device`、`start`、`pvtm-submit-gps`、地图和 `stop`。回调提交不保证 CoreLocation 接受。23G90 实验跳过旧 24B119 二进制和步数偏移，记录当前 PID 主程序范围。崩溃行里的 slide 属于共享缓存，不能用它直接还原主程序。没有匹配映像时只保留数字 PC。参考 [K90 cd05547](https://github.com/iola1999/hackios-xnu-kernel/commit/cd05547fefbb174bd60eb919476e5ac323576c52)、[PLQ110 同版 EFAULT 记录](https://github.com/iidamie/hakios-oneplus-ace6/blob/0cb6e78e/docs/analysis/apfs-cold-page-copy.md)、[libqmi LOC 0x24](https://github.com/linux-mobile-broadband/libqmi/blob/1cad48593c8335b9b18992f97bf5320b110a112a/data/qmi-service-loc.json#L150-L325)。fefed35 各轮有 2/2/1/0 次 SIGABRT 摘要，未证实为同一冷页错误。

**显示验收**。[小米同平台 dsi_panel_switch](https://github.com/dada-aosp/kernel_xiaomi_sm8750-modules/blob/63a82bf942eb6eb2a3fcda36998852005e8335f0/qcom/opensource/display-drivers/msm/dsi/dsi_panel.c#L5915-L5966) 将 O3 特殊处理和通用 timing switch 分开。[K90 CA 时基](https://github.com/iola1999/hackios-xnu-kernel/blob/aca2995634d41e904a43d13a478317468e32c2a4/xnu/files/iokit/Kernel/MiniFramebufferPacing.inc#L9-L47) 仅供单位与属性参考。未照搬面板参数、写 PLL 或裸发 0x2c。旧探测 mask 含跳过项，不能视为面板确认。只有两窗计数、三次连续单帧周期 7.917–8.750 ms 和 `fb_match published 120 Hz` 同时成立才记为启动扫描候选。独立核对持续滑动的运动帧、外部高速录像或 TE 实测。若仅软件节奏翻倍或随后掉回 60，撤回。启动匹配不提供运行中 LTPO 调档。仍为 60 时优先回收本机 stock 的 timing-switch / post-switch、面板模式与 TE 对照后再改时序。

**功耗验收**。每次只比较相同动作的 120/180/300/180 秒四阶段。检查每千运动帧迟到数、最长间隔、TSENS 与电量计温升、同供电条件下电流、SCMI cap/busy、timer trap 与 cputop 时间相关性。60 Hz 阈值 20/34 ms，120 Hz 阈值 12/17 ms，分桶比较，不合并多个累计日志。不同刷新率用同一外部帧间隔标准复核。不能从摘要推导逐帧 P99、IFPC 驻留或陷入归因。建议同档两组重复均减少长帧且稳态温升、放电电流及恢复不恶化才保留。TSENS ≥95°C、持续高 busy 锁底、旧帧、GPU/SMMU 错误、定位异常重启或双网/通话退化都要停止并回退。保持 [D-01 至 D-10](../IPHONE17PROMAX_MIGRATION_STATUS.md) 检查。

## 可复建与回传

在已同步并应用补丁的 Linux/WSL 源码目录，使用同 SHA 绿色构建和本机私有文件。将 494 文件传感器树放入 `work/sensors-dump`，各轮核对 `bl_auto=1`。不要把超大缓存放在自动读取的 `work/haotian-shader-cache` 下。显式 CACHE 指向归档解包后含四个 annibale 目录的父目录。每轮用新 OUT 并只替换表中附加参数。

```bash
export IDNT="$HOME/haotian/identity.bin" FW="$HOME/haotian/fw" CACHE="$HOME/haotian/repack"
export OUT="$PWD/work/gnss-live-$(date +%s)"
python3 scripts/power-kit.py --full --mem-window 16gb --identity "$IDNT" --fw-dir "$FW" --out "$OUT" --enable vm_usercopy gnss_live
(cd "$OUT" && sha256sum -c SHA256SUMS)
# 以下只在有 USB 的主机执行。每次从 bootloader 冷启动，先跑 baseline
bash scripts/run-power.sh baseline
# 重新进入 bootloader 并恢复相近起温后再跑
bash scripts/run-power.sh experiment
```

Windows 可直接在日志目录运行，无需上传原始日志。CMD 里的 `LOG` 改成最后一份完整日志。只回传脱敏结果、配置、操作时间和是否实际定位，保留原文供本机排查。

```bat
set "LOG=Full_post_user.txt"
py -3 scripts\review-boot.py "%LOG%" > summary.json
py -3 scripts\collect-location.py --log "%LOG%" > location.txt
```

`scripts/test-trials.py` 在 GCC/Clang 下执行实际补丁函数，合成 5,139 文件、56,457,228 B 原始数据，核对模式、内容与负例。压缩率和启动耗时取决于真实缓存。归档含头最多 64 MiB、8192 项，最终 APFS 加内核等仍需通过 0x3fff000 字节 XNUP 检查。保留旧逐项模式的 32 MiB 和 256 KiB 限额。内核按 `kernel/UPSTREAM` 锁定 Apple 开源 XNU，运行 `bash upstream/kernel/kernel/assemble.sh /tmp/haotian-xnu` 后用 `CC=gcc python3 scripts/test-usercopy.py /tmp/haotian-xnu` 和 Clang 对照。只测代码语义，真机项目均待复测。

## d6a0660 Windows / gpsd SPI abort

The handset trace for PID 198 records a MobileGestalt denial on thread 1871
(L5577). On thread 2481 it records callback 1, remote interface 2507
(L5729–30), UseNewGnssDeviceManager = 0 (L5827), and a CoreGPS
GnssHalCommSpi.cpp:128 createIoPlugin assertion (L5853). Signal 6 follows
(L5860). Neither the denial nor the preference is proven causal.
At the locked kernel revision see components/location/gnss_device.cpp:451–464
(callback), 770–803 (libolaf and PCI interposition, exported 0xa2b = 2603).
The remote field alone does not identify the loaded library or establish ABI
compatibility. The hook set has no equivalent SPI path. Keep permissions,
transport and ABI intact.

Copy scripts/gps_manager.py and unmodified 04e3ee1 scripts/haotian_trial.py
beside the verified d6a0660 run.py. From Windows CMD run
`python -X utf8 gps_manager.py` offline. Only when cool, attended and in
fastboot with one haotian attached, run `python -X utf8 gps_manager.py --boot`.
Keep idle, language unchanged, no Maps. Exit the temporary system manually at
STOP, abnormal heating/display or completion. The monitor cannot shut it down.
Return only gps-manager-*.share.json. Keep private logs and device files local.

This compares the gps_reason trace flags (scmi_prime_mhz=3513 vm_usercopy=1
applog_name=gpsd) with one Boolean seeded in the temporary root and mobile
com.apple.gpsd domains. The original root ForceGnssDeviceLibraryName is retained
(pack-darwin26-boot.sh:1125–1126,1403). init/init.c:1511–1551 seeds RAM var.
No persistent var flags, gnss_live or gnss_probe. Normal boot without the
add-on restores defaults. This is an opt-in host profile, no new kernel switch.
The _gpsd preference domain may differ. A zero means stop and verify the actual
preference source. A one with spi128 means the selector is insufficient and
the next investigation is the active device library and HAL transport selection.
Missing evidence, PID changes, conflicts, crashes or incomplete monitoring
cannot pass. Even a full 150 seconds with manager 1 and callback 1 establishes
only that no crash was observed. No live device marker is expected in this
profile (kernel-0182 lines 98,177–199). Library selection, SPI avoidance,
fresh QMI reports and actual GPS fix remain PENDING_DEVICE_TEST.

### 210333 handset return and second RAM trial

The 1bf9040 manager experiment stopped early. PID 203 reported manager 0,
callback 1, remote 2507, SPI line 128 assertion and signal 6. Root/mobile
seeding did not change the observed preference. Manager 1 remains untested.
Do not repeat that profile to infer a result for manager 1.

Use the updated gps_manager.py beside the original Windows kit. The independent
`--home` option mirrors the existing root gpsd plist (Boolean and library
name) into a candidate daemon home. The evidence is the log path in
components/location/gnss_device.cpp:281 and the domain at lines 11–13.
Neither establishes the 23G90 preference search path. The two new directories
are root-owned 0755, with a 0644 seed. This may limit daemon preference writes
during this experiment. No existing directory permissions change. Missing,
duplicate or prepopulated home templates abort before packing.

Use `python -X utf8 gps_manager.py --home --live` offline. Only with consent
to possible GNSS activation, append `--boot` for the attended idle run.
Omit --live to isolate home seeding without requesting the live path.
The combined profile changes two inputs and cannot attribute an improvement
to one alone. The independent --live flag enables kernel-0182 gnss_live=1
including the locationd adaptation. No Maps, no probe, no persistent storage.
Use the same stop and rollback procedure as above.

In gps-manager-home-live-*.share.json, forcing means the gpsd log mentioned
the forced library selection, hakios_path means that line also named our path.
Session marker device comes from the live constructor (kernel-0182:98).
It has no PID. Absence is inconclusive. An SPI abort takes precedence even
when device is seen. A 150 s run without observed crashes cannot establish
a fix or prove delivery to CoreLocation. Both remain PENDING_DEVICE_TEST.

### 211314 handset return, PID 200

ff6b09a home + live stopped early with manager 1, forcing true, assertion,
signal 6 and no captured session markers. The previous 203 run showed
manager 0. This establishes that the combined trial changed the observed
preference. The forced selection message precedes dlopen (locked kernel
components/location/gnss_device.cpp:11–17). No path, callback, version or
specific assertion site was exported in this return. Neither recurrence
nor resolution of the SPI failure is established. Do not change ABI based
on 2507 from a different process. The d6a0660 image can be checked with
`llvm-nm -gU lib/libhakios-gnss.dylib` and
`llvm-objdump -d lib/libhakios-gnss.dylib | grep -A2 '<_getGnssDeviceVersion>:'`
in extracted root.zip. Its return instruction sequence uses 0xa2b (2603).

From the Windows kit run the updated script offline with
`python -X utf8 gps_manager.py --review 20261228-211314`.
Only startup.log and raw/*-idle.log under the named private home-live
directory are inputs. Review gps-detail-20261228-211314-*.share.json before
sharing. Source and function identifiers are filtered, arbitrary log text
and absolute paths are excluded. mentions_* flags indicate words seen for
that PID, not proof of failure or call order. If an identifier is missing,
review the matching assertion line locally. Never upload private logs.
Loading, device creation and real positioning remain PENDING_DEVICE_TEST.

### 211314 detail supersedes the home-live boot instructions above

**Do not repeat --home --live --boot on d6a0660 / 23G90.** The new launcher
rejects that combination before USB. Older copies remain capable of starting it.
PID 200's offline detail showed manager 1, forcing, mentions of Hakios,
2507 and 2603, GpsdUtil.cpp:83 assertion in deviceVersionCheck and signal 6.
No session marker was captured. The direct abort is a version check. The
summary does not assign both numbers to specific operands. PID 198 and 203
previously reported remote 2507. Those attempts hit GnssHalCommSpi.cpp:128.
Neither SPI recovery nor QMI delivery is established. Do not disable the
assertion, spoof the version, or substitute a different slot layout blindly.

The locked components/location/gnss_device.cpp:16–27,191–193,197–264,801
and the [original implementation](https://github.com/oosexgang/hakios-xnu-kernel/commit/f1263059a)
have a C factory and a C++ device interface. Both version returns are 0xa2b
(2603). The [23G90 vs 24A435 symbol diff](https://github.com/0xjohnnydev/iPhone18-2-iOS-26.6.2-to-27.0-diff/blob/d6949dcf73675b562a1b7249ded43ddec3789a72/MACHOS/filesystem/usr/libexec/gpsd.md#L3730)
shows removal of gnss::deviceVersionCheck(bool), addition of
GnssDeviceCommon::staticVersionCheck(bool) at line 1312 and a legacy PVTM
callback symbol at line 4279. This is a different model's symbol comparison,
not a target vtable or proof of 24B119 compatibility.

Run scripts/gps_abi.py beside d6a0660 root.zip. No USB or phone boot needed.
Use a local matching 23G90 input. Keep all system files private. With
[blacktop ipsw](https://github.com/blacktop/ipsw/blob/HEAD/www/docs/cli/ipsw/dyld/extract.md)
on PATH, --source invokes dyld extract --slide in a temporary directory.
For a local cache keep the shards and .symbols together. The input build
must be checked separately. The tool cannot infer provenance from a filename.

```bat
python -X utf8 gps_abi.py --source "F:\path\dyld_shared_cache_arm64e"
python -X utf8 gps_abi.py --source "F:\path\23G90_Restore.ipsw"
python -X utf8 gps_abi.py --olaf "F:\path\libolaf.dylib"
```

Choose one. Without arguments only the kit is checked. The SHA-pinned
d6a0660 library resolves all 62 entries including both destructors. Target
support requires a thin arm64 dylib with local symbols and rebased addresses.
Only immediate MOV W0 + RET version functions are recognized. Missing or
unresolved entries are unknown. Compared indices are zero based in the
first 62 slots. Only names are compared, without overload or payload layout
validation. Even complete name agreement cannot certify ABI. Check factory
ownership, calling conventions, callback signatures, Fix and SvInfo layouts
and lifecycle before implementing a 2507 adapter. Share only gps-abi-*.share.json.
The real target, extraction on Windows and GNSS delivery remain PENDING_DEVICE_TEST.

### Read the installed cache when no IPSW is available

The Windows gps_phone.py kit includes an unmodified gps_apfs.py from the
locked kernel tools/apfs/apfs.py (MIT). In the repo the script also accepts
the pinned upstream checkout. The host selects just the libolaf export
metadata, without dumping the partition or the cache. Source layout follows
docs/PARTITIONS.md §1, kernel darwin/tools/mkimage26.py:52,654–657,
fs/apfs/apfs_vfsops.c:1074–1096, init/init.c:506 and
darwin/tools/ram-budget/cache_images.py:34–64. The cache may lack .symbols.
The reader handles plain data and the generator's zlib pieces, up to 1024
reads of 256 KiB. It neither mounts nor writes a phone volume.

Use one authorized haotian with an existing trusted root recovery ADB
shell. Android with pre-existing authorized root can use --su explicitly.
No adb root, installation, reboot, fastboot or UEFI shell. Only use with
darwin2 unmounted, no OTA or concurrent partition operations. The script
checks the shell's mount namespace, product, LUN 0 partition name and
bounds. If privileges or layout do not match, stop. Alternatively use a
local raw darwin2 image. Pick one input.

```bat
python -X utf8 gps_phone.py --adb
python -X utf8 gps_phone.py --adb --su
python -X utf8 gps_phone.py --image "F:\path\darwin2.apfs"
```

Share only gps-phone-NNN.share.json. An unknown build requires provenance
verification. A direct MOV W0 immediate plus RET is reported as the factory
version. Missing exports, other instructions and unresolved metadata do
not establish a match. No object ABI, vtable compatibility, successful
load or positioning claim follows from this value. Host coverage uses
synthetic dyld subcaches in mkapfs images and mocked ADB. Real phone
access, Windows execution and the GPS fix remain PENDING_DEVICE_TEST.

### 23G90 phone reads 001 and 002

Both Windows runs (plain ADB and explicit su) reached the export table in
container 0, identified build 23G90 and found getGnssDeviceVersion,
getVersionString, newGnssDevice and newGnssDeviceTest. Neither matched the
old adjacent MOV W0 / RET pattern. The old reports contain no instruction
classification and cannot be decoded again offline. Use the same working
plain ADB environment once with the updated tool. No second su run.

```bat
python -X utf8 gps_phone.py --adb --review 20261228-211314
```

The optional review reads the named local home-live logs next to the script.
Missing logs do not block the device read. log_labels only retains explicit
2507/2603 role labels for the PID with the version assertion. These labels
are never used as a substitute for factory_version.

The reader now checks libolaf's own Mach-O text section bounds and follows
at most 24 steps from the exact version export. It recognizes immediate
W/X returns, simple copies, frame setup and teardown, hints, direct jumps,
and reads of four-byte constants from read-only __TEXT constant sections.
Calls, conditional paths, unsupported operations, loops and unresolved
returns remain unknown. version_steps and version_reason are classifications
only, without instructions or addresses. A four-digit immediate return is
not proof of object layout or of compatibility. Synthetic tests cover both
2507 and 2603. Actual device result and GPS delivery remain PENDING_DEVICE_TEST.

### Phone 003: gpsd local interface and native library are separate evidence

The 23G90 container 0 report with review 20261228-211314 found all four
exports. PID 200 had a local 2507 label and deviceVersionCheck assertion.
The parser stopped after hint with unsupported-control-or-frame. This does
not identify the next instruction or a libolaf return value. In particular,
the diagnostic's local label belongs to the gpsd log, not to the factory
reader. Compare it with the d6a0660 factory and object values of 2603.
The earlier SPI abort on PID 203 remains a separate finding.

Both d6a0660 home profiles seed ForceGnssDeviceLibraryName, irrespective of
gnss_live. The updated gps_manager.py blocks --boot --home even without
--live, before building or accessing USB. This is a precaution for the
untried home-only variant. Offline builds, review and baseline remain
available. Do not relabel the 2603 implementation as 2507.

The same read-only command above now also handles paired, bounded stack
frames and checks for a unique plain RTTI reference to gnss::GnssAdaptDevice
in libolaf. The result is a prefix of in-image pointers, not a verified
method count. External entries can truncate the run. Adjacent tables can
extend it. slot0_constant is a separate observation under the upstream
slot-zero hypothesis (components/location/gnss_device.cpp:196–201).
Unresolved references, ambiguous tables and dynamic returns fail closed.
No raw bytes, addresses or binaries are exported. Even a prefix of 62 and
a constant of 2507 cannot establish the slot order, signatures, ownership,
payload layout or GPS delivery. The remaining ABI work requires matching
method/structure evidence. No repeated permission trials are indicated.

### Phone 004 and isolated receiver test

The second plain ADB read with the 211314 review progressed through hint,
allocate, save, fp and adrp. unsupported-class-12 is a broad instruction
category (gps_phone.py factory_result). It identifies no specific load or
return value. no-plain-type-reference means the type name was present but
the scanned sections did not yield a plain RTTI link. There is no evidence
of slot count or method compatibility. PID 200 local 2507 is log evidence,
not independent evidence of the Apple factory version. Keep the forced
2603 path off. Repeating that reader or changing ADB permissions is
unnecessary. Matching method signatures, layout and ownership evidence
remain prerequisites for the 2507 userspace port.

To isolate the hardware path use gps_probe.py and the original haotian_trial.py
beside verified d6a0660 run.py. This profile does not start the desktop or
test Maps. It explicitly requests a receiver session without a location app
or a system location permission prompt. Consent to GNSS use is required.
The kernel uses modem_sm8750.c:8746,8965 and mpss.c:6611–6614,6848–6879,
6885–6924 for a one-shot 120 s request. init/init.c:2862–2867 holds PID 1
before configure_inject and run_rc. The kernel and init shipped in the kit
already contain these features. The only appended flags are
scmi_prime_mhz=3513 init_hold_early=1 gnss_probe=1. No GNSS library
overrides or persistent var changes. Host checks confirm the flags and
look for the hold message, not just the command line.

Run the first command offline. Only after it passes, in an open area with
a cool phone, one unlocked haotian in fastboot, USB connected and an
operator present, optionally run the second command.

```bat
python -X utf8 gps_probe.py
python -X utf8 gps_probe.py --boot
```

Expect a stationary boot console. Stop immediately on abnormal heat, loss
of monitoring, black screen, STOP or completion. Hold Power to restart
out of RAM. The script cannot shut down the phone. The console hold does
not time out on its own. The host polls every 5 s, uses the trial's 85 C
TSENS guard, 12 s gap guard, 45 s hold-marker deadline and 180 s observation
window after the first diagnostic. These are host limits, independent of
the kernel receiver window. Keep only gps-receiver-*.share.json for review.
The temporary startup log stays local and is removed on normal cleanup.

receiver-only-confirmed requires one ordered window, start and engine ON,
a valid satellite position (loc.c:268–276, status 0/1, technology bit 0,
nonzero satellite and fix counts), probe end, stop request and subsequent
engine off. A timeout or missing marker cannot pass. No fix in this window
does not prove a broken modem, especially without userland assistance.
This is independent evidence only. Hardware, GPS delivery and 2507 ABI
compatibility remain PENDING_DEVICE_TEST. No historical patch changes.
