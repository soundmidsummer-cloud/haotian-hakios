# ALS_BRINGUP — 自动亮度（环境光传感器）Phase B

> 证据：**A-05（审计）** + Round 2 对 `upstream/kernel`（`upstream.lock` 固定 `f6255b6`）的逐行只读复核。
> 当前状态：**上游已有端到端 ALS→自动亮度链路；haotian 未配置、无器件落点证据、未上机验证**（本轮只改文档，未改任何代码）。
> 重要区分：`backlight=2` 已通过 MIPI DCS `0x51` 写 15..0x3fff（H-110/H-114）证明**手动/内核背光控制**可用；**手动背光 ≠ 自动亮度**。

## 已知
- 手动背光：`drivers/board/backlight.c`（`board.dts` 的 `backlight {}`、DCS 0x51、`backlight=2`），真机已验证（H-110/H-114）。
- **上游已实现完整的 ALS→自动亮度链路**（下节），不需要从零设计；**自动回路由内核完成**，不依赖 CoreBrightness 是否接受 HID 光服务。
- **haotian 缺失**：`board.dts` 无 `adsp { }`/sensors/ALS 节点，`features` 无 `"adsp"`；`soc.dtsi` 无 `ipc { }`、无 `lpass`；打包 CMDLINE 无 `bl_auto=1 adsp=1 sensors=1`；**尚无器件落点证据**说明 haotian 的 ALS 挂在 ADSP/SSC（QMI）还是 AP 侧 I2C/SPMI。
- 当前上机状态不允许目视验收：`fb_console_keep=1` 使用户态帧不被 `show()` 绘制/翻转（屏上只有文本控制台，非 console 盖住界面），且 SpringBoard 被反复采样（A-01，`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md`、`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`）。

## 上游已有的端到端链路（代码事实，已逐行核对）

### 1. 内核背光与自动回路：`drivers/board/backlight.c` + `backlight_core.h`
- sysctl `hw.backlight.{level,auto,power,lux,shown,raw,cap,offset,backend,als}`（`backlight.c:666-731`）：`level` 0..1000、`auto` 0/1、`power` 0 灭/1 亮/2 dim、`lux` 环境光（**单位毫勒克斯**，千分之一 lux，`:15-16, :708-709`，可写=virtual 传感器）、`shown/raw/cap/offset` 只读、`backend`=`dcs|soft|none`、`als`=读数来源（默认 `"virtual"`，`:192, :719-731`）。
- 默认：`user_level=600`（`:186`）、`automatic=0`（`:187`）、环境光 300 lux=`300000` mlx（`:191`）。boot-arg `bl_level`（`:742-744`）、`bl_auto=1` 启动即自动（`:745-747`；`Documentation/boot-args.md:57,63`）。
- `hakios_als_report(millilux, source)`（`:653-662`）：真实传感器读数入口；写 `ambient_mlx/ambient_source`，automatic 时唤醒线程。无传感器报数前来自 `hw.backlight.lux`。
- 线程 `bl_thread`（`:544-617`）50 ms tick：自动时目标 `bl_auto_target(lux, auto_offset)`；滞回 `bl_lux_moved`（变化超过约 1/5 才跟随，滤 flicker，`:151-162, :584-588`）；步进 `bl_step`（变亮约 1 s、变暗约 4 s，`:164-191`）；手动约 0.2 s 到位；automatic 下写 `level` 会移动 `auto_offset`（`:679-685`）。
- 曲线/滞回/步进/DCS 打包都在 `backlight_core.h`：`bl_auto_curve`（`:116-119`：0 lux→60，300 lux→530，30000 lux→1000）、`bl_auto_target`（`:141-148`）、`bl_step`（`:164-191`）、`bl_dcs_brightness_words`（`:215-254`，0x51 1/2 字节、MSB/LSB、word 对齐）。
- host 测试已有：`workbench/backlight_test.c`（曲线/步进/DCS 打包）、`workbench/backlight_driver_test.c`（驱动本体，含 aarch64/QEMU 运行）、`workbench/brightness_slider_test.c`（`components/brightness/inject_brightness.c` 本体）；`workbench/run.sh:113,147,220`。
- haotian 补丁只改了 SM8750 的 gdscr 判定与 dispcc 映射大小（`patches/kernel-0007`），未改自动逻辑。

### 2. 传感器 hub：`drivers/board/ssc.c` + `fastrpc.c` + `adsp.c`
- `ssc.c`：QMI service **400**（`:49`）在 ADSP 的 QRTR 路由上，protobuf 协议（请求/事件/属性/stream/on-change 514，头注释 `:1-30`）；传感器类型表含 `"ambient_light"`（`:79`）且标为 on-change；`wanted` 默认已含 `HAKIOS_MOTION_LIGHT`（`:85-88`），hub 找到后自动以 on-change 启动（`:426-430`、`:896-929`），无需用户态先请求。
- 光样本：`sample_event()` 把浮点 lux 位模式转成毫勒克斯后调用 `hakios_als_report(millilux, "stk3a5x")`（`ssc.c:668-673`，调用在 `:672`）。
- 启动条件：boot-arg `sensors` 非 0（`ssc.c:993-995`）；`adsp.c:3321` 在 "THE AUDIO DSP IS UP AND LINKED" 之后先 `hakios_fastrpc_dsp_up()`（`:3320`）再 `hakios_ssc_dsp_up(&qrtr_ops)`（`:3321`）。`fastrpc.c` 扮演 Android `sscrpcd sensorspd`：为 DSP 的 sensors 域提供 registry/config 文件（镜像 `/fw/sensors/manifest` 及其列表，`fastrpc.c:996-1002`、头注释 `:1-30`），hub 读到 registry 后才能 lookup 到传感器（`ssc.c:945-947` 注释：DSP up 后约 35 s；每 5 s 一轮、最多 36 轮，`:950-966`）。
- `adsp.c:3338-3350` 三重门：boot-arg `adsp=1`（或 `adsp_step`）+ `HAKIOS_HAS_ADSP` 且 `adsp.*` 非空 + `rpmh` 与 `ipc` 字段全非 0，缺一即打印 disabled 并返回。
- 构建列表：`ssc.c`/`fastrpc.c`/`backlight.c`/`adsp.c` 已都是 `standard`（`kernel/patches/0001-build.patch:99-100,129,134`），haotian 无需改构建。

### 3. 用户态：`inject.c` 与两个亮度库
- `userland/userland/src/inject.c` 的 `ssc_motion_start()`（`:1493`）**仅当 `kern.bootargs` 字面包含 `sensors=1` 才继续**（`:1501-1503`）；创建 `{0xff00,4}` 光传感器 HID 服务 `"HakiOS ambient light sensor"`，属性 `ALSSensorType=0`（无色通道/单色）（`:1522-1541`）。
- 50 Hz `motion_tick` 读 `kern.hakios.motion_ring`（`:1391`），`motion_light()`（`:1250-1276`，由 `:1461` 调用）用 `IOHIDEventCreateAmbientLightSensorEvent(NULL, now, lux, 0)`（声明 `:1151`，调用 `:1271`）上报；每个新读数发一次，客户端要报告时每秒重发。
- `brightness_fixes()`（`:782-795`，把 `-[BLControl waitForALSArrival]` 换成不等待 5 s）标注 `unused`，**当前未启用**（原因见 `:3263-3269`：启用后 backboardd 不接触控服务）；即 backboardd 目前仍等 5 s ALS 到达。
- `components/brightness/inject_brightness.c` → `libhakios-brightness.dylib`（注入 SpringBoard/backboardd/Preferences，`darwin/userland/root26-darwin.sh:465`）：hook `BrightnessSystem(Client)` 的 `setProperty:forKey:`/`copyPropertyForKey:`，`DisplayBrightness`↔`hw.backlight.level`（×1000）、`DisplayBrightnessAuto`↔`hw.backlight.auto`；auto 时读回 `DisplayBrightness` 取 `hw.backlight.shown`（`:112-160`）。`bl_trace=1` 记录所有键。
- `components/brightness/inject_backlight.c` → `libhakios-backlight.dylib`（只注入 SpringBoard，`root26-darwin.sh:460-461`）：**只写 `hw.backlight.power`**（按显示模式名给 0/1/2，`:94-118, :167-168, :197-198`），不碰 level/auto。

## haotian 缺什么
1. `board.dts`：`features` 仅 `"buttons-pmic","cpufreq-scmi","touch-synaptics","bluetooth-wcn-uart"`（`:19`），**无 `"adsp"`**（内核 feature 枚举 `drivers/board/board.h:30-70` 里也没有 `"sensors"`，`sensors` 只由 boot-arg 控制）；无 `adsp { firmware, memory, memory-size }`（模板 `arch/arm64/boot/dts/_template/board.dts:219-230`）；无任何 sensors/ALS 节点。
2. `soc.dtsi`：有 `rpmh { cmd-db, rsc, tcs-offset }`（`:43-48`），但**无 `ipc { aoss, ipcc, smem, smem-size, smem-lock }`**（模板 `_template/soc.dtsi:136-145`），也无 `lpass`。因此即使加 `adsp=1`，当前也只会在 `adsp.c:3341-3350` 打印 disabled 后返回，ADSP→SSC 不会启动。
3. `scripts/pack-darwin26-boot.sh:727` 的 CMDLINE 含 `backlight=2`，**无 `bl_auto=1`、`adsp=1`、`sensors=1`**；临时可用 `--extra-args` 追加（`:148`）。
4. 器件证据：仓库内没有 haotian 的 FDT/Android 只读证据能判定 ALS 落点；**不得假设**它与上游 redwood 一样是 hub 上的 `ambient_light`。
5. `/fw/sensors`：`fastrpc.c` 需要镜像带 `sensors/manifest` 及 registry/config（本工作树 `upstream/kernel/firmware/` 只有 README，redwood 的文件未随仓）；haotian 的必须从本机 Android 分区只读提取。
6. ADSP 固件与 `adsp { }` 本身未配置（`adsp.mdt`+`adsp.bNN` 需本机签名固件，与 `AUDIO_BRINGUP.md` 同一前提）。

## 已发现的具体约束/缺陷（Round 2 代码复核，均未修）
- `ssc.c:672` 把来源名硬编码为 `"stk3a5x"`：对 haotian 是错的，并会让 `hw.backlight.als` 误报器件名（需 kernel 补丁，本轮 doc-only 未改）。
- `ssc.c:937-943` 只等 `ssc.peer`（service 400 到达）**10 s**（1000×10 ms）；超时打印 `no sensor hub (service 400) ... no sensors` 并结束线程。`hakios_ssc_dsp_up()` 仅在 `adsp.c:3321` 调用一次、无重试 → 若 hub 注册晚于 10 s，本次启动永久无传感器。
- `ssc.c`/`fastrpc.c` **无 host 测试**：`workbench/adsp_driver_test.c:101-106` 直接 stub 掉 `hakios_ssc_dsp_up`/`hakios_fastrpc_*` 并注明 "not under test here"；`workbench/run.sh:147` 列表无 ssc/fastrpc 测试。
- `ALSSensorType=0` 为单色传感器：CoreBrightness 的 ALS 管理器是否接受该 HID 服务、Settings 自动亮度开关是否回显，**未验证**（内核自动回路不依赖它）。
- 目视验收被阻塞：`fb_console_keep=1` 使用户态帧不被呈现（UI 因此不可见；机制见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`），同录屏中 SpringBoard 被反复采样（判定不响应；A-01）。

## 必须先做的只读定位（下次真机/ADB 可用时）
1. Android 侧（只读，不写任何分区）：`dumpsys sensorservice`（找 ambient light / RGB sensor 的型号、type、bus、handle）；`/sys/class/sensors/*`、`/sys/bus/iio/devices/*`；`/vendor/etc/sensors/*.json` 与 `/vendor/etc/sensors/config/*.json`、`/mnt/vendor/persist/sensors/registry/`（即 `fastrpc.c` 需要提供的文件，只读）；`dmesg | grep -iE "sensor|als|stk|light|lpass|adsp|ssc"`；`getprop | grep -iE "adsp|sensor|ssc"`。
2. FDT（只读）：`/sys/firmware/fdt` 或 `/proc/device-tree` 中 `qcom,lpass`/`qcom,adsp`/`qcom,ssc`/`sensorspd`、`"ambient"`/`"light"` 字符串、`qcom,spmi-adc`/PMIC AMOLED/OLEDB 通道、I2C/SPMI 上的 ALS 节点、中断与供电；`reserved-memory` 中 adsp 区域；`qcom,qmp-mbox`/`qcom,ipcc`/`qcom,smem`/`tcsr_mutex`。
3. 判定挂载点：ADSP/SSC（QMI 服务 400）还是 AP 侧 I2C/SPMI/PMIC ADC。**不得猜测型号或套用他机节点**。
4. 确认硬件能力：屏幕下 ALS 是否真实存在、是否仅支持背光/显示控制。

## 实现路线（定位后）
1. **默认：复用上游流水线，不写新驱动**（当证据表明 ALS 是 SSC hub 传感器，类型名以本机 Android sensors HAL/registry 为准）：
   - `board.dts` 加 `features` 的 `"adsp"` 与 `adsp { firmware, memory, memory-size }`；`soc.dtsi` 加 `ipc { }`（均取自本机 FDT/固件分区）。
   - 从本机 Android 只读提取 registry/config → 镜像 `/fw/sensors/` + manifest。
   - boot-args：`adsp=1 sensors=1 bl_auto=1`（或在 Settings 打开自动亮度，经 `hw.backlight.auto`）。
   - 视证据用 kernel 补丁修 `ssc.c:672` 来源名与 `:937` 等待窗口（本轮未做）。
2. **仅当证据显示 ALS 在 AP 侧 I2C/SPMI/PMIC ADC**：按真实总线写只读 lux 驱动（中断/轮询、电源、时钟），样本只调用 `hakios_als_report(millilux, "本机器件名")`；曲线/滞回/步进/DCS 打包/用户态全部复用。
3. 用户态无需新代码：`inject.c` 的 HID 光服务与 `libhakios-brightness` 已存在；`brightness_fixes()` 是否重启取决于 backboardd/触控回归，不影响内核自动回路。

## 真机验证要求（本轮均未做）
前置：内核含上述 dts/boot-args；`backlight=2`；**不带 `fb_console_keep`**（默认 0；不要传 `--extra-args fb_console_keep=1` 或 `--fb-console-keep 1`）；SpringBoard 可见可交互（现场判定）；`bl_auto=1`（或 Settings 自动亮度开关）且 `adsp=1 sensors=1`。
- 只读观察：`hw.backlight.als` 为真实器件名（非 `virtual`，也不应错成 `stk3a5x`）；`hw.backlight.lux`（毫勒克斯）随遮挡变化；`hw.backlight.backend=dcs`、`hw.backlight.auto=1`、`hw.backlight.shown/raw` 随之移动。
- 日志：`adsp: THE AUDIO DSP IS UP AND LINKED ...`；无 `adsp: ... lists no "adsp"` / `SoC file does not say ...`；无 `ssc: no sensor hub (service 400) ...`；`fastrpc: attach to the sensors' domain: done`；`ssc: the light sensor is there (after N s)` / `started (on change)` / `light sensor sample ...`；`hakios: motion: light <N> lux`（HID 服务路径）；`hakios-brightness: ... DisplayBrightnessAuto`（Settings 路径）。
- 设置界面：自动亮度开关与 `hw.backlight.auto` 一致（CoreBrightness 接受度，未验证项）。

## 验收判据
必须由真实传感器读数驱动屏幕亮度变化；不得用固定值或仅手动滑动代替。**手动背光已验证 ≠ 自动亮度**。
1. 遮挡/暗环境亮度下降，强光上升（`shown`/`raw` 与 `lux` 对应变化）。
2. 多次明暗切换不闪烁、不抖动（滞回生效），变化为渐变（变亮约 1 s、变暗约 4 s）。
3. 锁屏/解锁、息屏/亮屏、重启后自动亮度仍生效且无需手动干预；息屏期间不写错亮度。
4. 自动模式下拖滑块可偏移曲线，关闭再开自动复位；`auto=0` 时 ALS 变化不改变亮度。
截至本轮：**haotian 上没有任何一项自动亮度验证通过**（无器件证据、无配置、无上机验证）。
