# FRAMEBUFFER_CONSOLE_BRINGUP — `fb_console_keep`、内核文本控制台何时退场，与 SpringBoard 呈现的边界

> 证据/状态：**A-12（Round-2，文档级）**。本轮**没有任何真机测试**（设备未连接；HakiOS 启动后本身也没有 adb），所有代码结论来自源码审阅，视频结论来自 A-01 的抽帧复核。
> 行号以 base `9c188c8` 为准：
> - `upstream/kernel/...` 指应用 `patches/kernel-0001..0075` 之后、`scripts/apply-patches.sh` 生成的**被 gitignore 的检出**（不随提交；`upstream/kernel/kernel/patches/0002-platform-arm64.patch` 属上游仓库，也不在本仓）。本文同时给出 `patches/kernel-0061-…` 等 hunk 行号以便长期引用。
> - Apple XNU 的 `osfmk/console/video_console.c`、`osfmk/console/serial_console.c`、`pexpert/arm/pe_init.c`、`pexpert/arm/pe_kprintf.c`、`osfmk/console/serial_general.c` 不在本仓；本地摘录在 `work/tmp/a12-fb/`（ignored 临时文件），本文写作 `[xnu] work/tmp/a12-fb/video_console.c:LINE`。
> - 抽帧为 A-01 的 `IMG_3299.MOV` 抽出的 `work/video/frames/*.jpg`（不入库；入库的 8 张截图为 `docs/assets/video-2026-12-16/`，其中 `06_…_180s.jpg` 与 `work/video/frames/full_180.jpg` 字节相同）。

## 0. 结论速览

1. `fb_console_keep` 是 `MiniIOMobileFramebuffer` 的诊断 TUNABLE，**默认 0**（`upstream/kernel/drivers/iokit/MiniIOMobileFramebuffer.cpp:128-129`；由 `patches/kernel-0061-inject26-edr-and-fb-console-keep.patch:9-10` 引入）。
2. **`keep=0`（默认）**：第一个用户态 4 字节（BGRA/l10r）图层，或 QSEED3LITE 单层快路径帧，进入 `show()` 时调用 `PE_initialize_console(NULL, kPEGraphicsMode)` + `PE_initialize_console(NULL, kPEReleaseScreen)`，内核文本控制台**在此之后永久停止绘制**；无串口机型上还会使 `disableConsoleOutput=TRUE`，之后连 `kprintf` 的 console 输出也不再发出。这是正常启动路径。
3. **`keep!=0`**：`show()` 仍等 GPU 栅栏、仍打印 `swap ID (#N)`、仍归还 swap 队列并递增 `fSwapsShown`，但**整段绘制/拷贝/翻转都被跳过**：没有任何用户态帧被送到面板；面板一直扫描内核文本控制台写入的启动帧缓冲（`0xFC800000`）。因此 2026-12-16 诊断视频 199.8 s 全是控制台，是**呈现被抑制**的结果，不是"文本盖在 SpringBoard 画面上"。
4. 控制台**不会覆盖**已呈现的 SpringBoard 扫描输出：`keep=0` 时控制台在首帧绘制/翻转**之前**就被停用；`keep!=0` 时根本没有用户态帧上屏。两者唯一共享的物理内存是 `0xFC800000`（启动帧缓冲 = QSEED 三缓冲 slot0 / 双缓冲 buf0，见 §1.4）。
5. 视频 A-01 **证明**：用户态进程活着，持续提交 swap，且这些 swap 被内核接收、GPU 完成（复核帧可读 `swap 1201 (#1200)`@120 s、`swap 4001 (#4000)`@180 s、`swap 4901 (#4900)`@195 s，均 `0 failed` 的 surface probe 同时出现）。**不证明**：UI 完整、可交互、设置/电话可用，或 gpu2-metal 128 KiB 堆 OOM 与 SpringBoard 被采样的因果关系。
6. 复测不需要新补丁：**默认镜像就是 `keep=0`**。A/B 协议见 §3；`--fb-console-keep 0|1` 已在 A-12 实装（§4）。

## 1. 机制

### 1.1 开关：`fb_console_keep`

- 定义：`/* Boot-arg fb_console_keep=1: keep text console visible instead of drawing swaps to the panel (diagnostic). */` + `static TUNABLE(uint32_t, gKeepConsole, "fb_console_keep", 0);`（`MiniIOMobileFramebuffer.cpp:128-129`；patch hunk `kernel-0061…patch:9-10`，整文件另有 `edr_server` 改动）。
- 标准 XNU TUNABLE：内核启动的 tunables 初始化阶段从 boot-args 取键 `fb_console_keep`；未给出或 `=0` → `gKeepConsole==0`；任意非零值 → "keep"。它是启动期读取的只读值，**没有 sysctl/IOKit 运行时开关**。
- 在 `show()` 里仅在两处使用：`:2572`（决定是否额外打印 `swap ID (#N)` 行）与 `:2579`（是否跳过绘制/翻转）；另外 `MiniIOMobileFramebufferShow()`（`:3680-3699`）**不检查**它（见 §1.3）。

### 1.2 `keep!=0` 时 `show()` 做什么、不做什么

入口链：用户态 `IOMobileFramebuffer.framework` → `kFBMethodSwapBegin`（selector 4，返回递增的 swap ID，`:3324-3330`）→ `kFBMethodSwapEnd`（selector 5）→ `IOMobileFramebuffer::present()`（`:2302-2370`，把 swap 拷入 `fSwap[]` 队列、唤醒 presenter 线程；队列满时在 `:2320-2328` 等空位）→ presenter 线程 `:2379-2405` 取出一项调用 `show(swap, surfaces)`（`:2398`）。

`show()`（`:2410` 起）：

| 阶段 | keep!=0 时行为 | 位置 |
|---|---|---|
| 等 GPU 完成各 surface | **照做**：`MiniIOSurfaceDrawn(surfaces[layer], SWAP_GPU_MS)`，超时（`SWAP_GPU_MS=500`，`:93`；`MiniIOSurfaceDrawn` 等 GPU fence 最多给定时长，`BoardGPU.cpp:364-378`）则丢弃该 swap、**不**打印 `swap ID (#)`、不递增 `fSwapsShown`、直接 return | `:2457-2478` |
| 打印 swap 行 | **照做**（前 8 个，或 keep 下第 10/20/50/整百个）：`swap %u (#%u): surfaces … layers set … cleared …`；`#N` 是本次之前的 `fSwapsShown`（先打印 `:2573-2577`，后自增 `:2907`） | `:2571-2577` |
| 首帧提示 | 首次进入时置 `fGraphics=true`，打印 `first graphical frame (fb_console_keep=1: keeping text console visible)` | `:2585-2588` |
| 绘制 / 合成 / 拷贝 / DPU flip / 记录 | **全部跳过**：`QSEED3LITE 快路径`（`scale_begin`/`copyRawRows`/`scale_commit`，`:2608-2701`）、多图层 draw、`drawLayer`、`copyBackBuffer`、`hakios_dpu_sm8750_flip`、`flipShow`/`flipShowSurface` 都在 `} else {`（`:2590-2879`）里 | `:2579-2590` / `:2590-2879` |
| 释放 swap 队列 | **照做**：`fSwapFirst` 前进、`fSwapsWaiting--`、`IOLockWakeup`，再 `fSwapsShown++` | `:2898-2902`、`:2907` |
| 释放控制台 | **不调用**：keep 分支没有 `PE_initialize_console(... kPEReleaseScreen)` | `:2579-2590` |

所以"swap 被 ack"不等于"帧上屏"：keep!=0 下 `SwapEnd` 不会被卡住，swap 队列正常回退，日志照打；但面板上的像素只会来自内核控制台对启动帧缓冲的写入。`layer` 位、`surfaces` 数只是被统计与打印。

### 1.3 `keep=0` 时谁在何时释放控制台

三个触发点（各处的**首次**调用释放控制台并置"已绘制"标志——前两处是成员 `fGraphics`，第三处是函数内 `static graphics`；之后不再调用）：

| 触发点 | 条件 | 顺序 | 位置 |
|---|---|---|---|
| QSEED3LITE 单层快路径 | `fFlipCount==0 && fSm8750Dpu` 且本 swap 是单层 4 字节整屏 layer0；`hakios_dpu_sm8750_scale_begin()` 返回非空槽 | 先 `!fGraphics` → 释放两连，**然后**才 `copyRawRows` 并 `scale_commit`（提交 QSEED 并 kick DPU） | `:2640-2647`、`:2686` |
| `drawLayer` 4 字节层（含 l10r） | `s->info.bytesPerElement==4 && s->info.planeCount==0` | 先 `!fGraphics` → 释放两连，**然后** `drawLayer(s, src, dst)`、`copyBackBuffer`、`flipShow`/`flipShowSurface`/DPU flip | `:2838-2844`、`:2846`、`:2862-2878` |
| `MiniIOMobileFramebufferShow()`（内核 GPU 直接展示，绕过 drawLayer） | 首次调用且 `vinfo.v_baseaddr!=0 && vinfo.v_depth==32` | 先释放两连，再逐行 `memcpy` 到 `vinfo.v_baseaddr` | `:3680-3698`；调用者 `drivers/iokit/BoardGPU.cpp:2225`（HakiosGPU 直接显示 ioctl）与 `drivers/board/adreno.c:3024`（Adreno 测试路径），**不受 `gKeepConsole` 保护** |

释放两连是 `PE_initialize_console(NULL, kPEGraphicsMode); PE_initialize_console(NULL, kPEReleaseScreen);`。对 `info==NULL`，`PE_initialize_console` 落到 `initialize_screen(NULL, op)`（`[xnu] work/tmp/a12-fb/pexpert_arm_pe_init.c:218-270`，其中 `kPEReleaseScreen` 分支 `:242-259`；`PE_create_console` 在 `:547-562`）。`initialize_screen(NULL, op)`（`[xnu] work/tmp/a12-fb/video_console.c:2797`）里：

- `kPEGraphicsMode`：只置 `gc_graphics_boot=TRUE; gc_desire_text=FALSE`（`:2935-2938`）。
- `kPEReleaseScreen`（`:3006-3022`；本仓补丁 hunk `upstream/kernel/kernel/patches/0002-platform-arm64.patch:2386-2390` 只多加一行 `hakios_bar_gone=TRUE`，其余是 XNU 原逻辑）：
  - `gc_acquired = FALSE; gc_desire_text = FALSE;`
  - `gc_enable(FALSE);`
  - 若 `gc_graphics_boot==FALSE` 则 `break`（`-v` 启动时 `v_display=0` → `PE_create_console` 选 `kPETextMode`，`run.c:317-336`、`[xnu] pe_init.c:546-562`，所以后续进度条清理不走，但 `gc_enable(FALSE)` 已执行）。
- `gc_enable(FALSE)`（`video_console.c:341-358`）：
  - 若 `console_is_serial()==FALSE` → `disableConsoleOutput = TRUE`（`:351-355`）；
  - `gc_enabled = FALSE`（`:356`）；
  - `gc_ops.enable(FALSE)` → `vc_enable(FALSE)` → `vc_render_font(0)`（`:357`、`:1695-1698`）。
- 效果：
  - **视频控制台**：`vcputc_options()` 仅在 `gc_initialized && gc_enabled` 时绘制（`:1231-1246`），所以无论串口与否，文字都不再画到帧缓冲。
  - **console 输出闸门**：`disableConsoleOutput` 使 `_cnputs`、`console_write`、`console_write_unbuffered` 直接 return（`[xnu] osfmk_console_serial_console.c:281,526,611`；变量声明 `:157`）。**本机启动是 video console**：`cons_ops_index` 初值 `VC_CONS_OPS`（`[xnu] osfmk_console_serial_console.c:134-136`），`serial_console_enabled` 初值 false，仅当 boot-arg `serial=` 含 `SERIALMODE_OUTPUT` 且串口存在才置 true 并 `switch_to_serial_console()`（Apple XNU `osfmk/arm/arm_init.c`：`serial_console_enabled` 初值 false、仅 `serialmode & SERIALMODE_OUTPUT` 且串口存在时置 true 并 `switch_to_serial_console()`；本仓补丁只在该段前后加 `loader_checkpoint`，上下文见 `0002-platform-arm64.patch:126-146`）；`run.c:343-352` 只在 `PLAT->uart!=0` 且载荷参数无 `serial=` 时加 `serial=3 `。A-01 视频 12 s 帧的 `kern.bootargs` 开头为 `debug=0x8 lowdma=0xbb000000 lowdma_mb=120 hw_wdt_pet=1 -v console_screen=1 …`（`work/video/frames/s_12.jpg`），**没有 `serial=`（也没有 `serial=3`）**，故 `console_is_serial()==FALSE`（`[xnu] serial_general.c:99-103`）→ `disableConsoleOutput=TRUE`。
  - `PE_kputc` 在 `serial_init()==0` 的无串口真机上是 `console_write_unbuffered`（`[xnu] pexpert_arm_pe_kprintf.c:62-73`；真机无串口见 `docs/EVIDENCE.md:1593`），该函数也受 `disableConsoleOutput` 闸门（`osfmk_console_serial_console.c:611`）。因此释放之后，**`printf/kprintf` 不再到达屏幕**（但仍写入内核 msgbuf，见 §1.6）。
- 注意 `console_screen=1` 只在 serial console（`SERIAL_CONS_OPS`）时把字符同时送视频控制台（`0002-platform-arm64.patch:2103-2127` 对 `serial_console.c` 的 hunk）；本机不在 serial console，`console_screen=1` 不改变上述结论。默认 CMDLINE 的 `-v` 也不改变结论（只是 `gc_graphics_boot=FALSE`）。

### 1.4 控制台像素 vs SpringBoard 扫描输出：谁会覆盖谁

- 控制台画到 `vinfo.v_baseaddr`（`video_console.c:1343`、`:1428`、`:1566`、`:1710` 等）；该虚拟地址映射加载器留下的启动帧缓冲（loader `run.c:330`：`ba->video.v_baseAddr = SCREEN.base`、宽高/步长取自 `SCREEN`），物理地址是 `0xFC800000`（`HARDWARE_MATRIX.md:31`；`docs/HAOTIAN_FULL_PORT_AUDIT.md:58,67`；DPU 侧同址 `dpu_sm8750.c:128-129` `SPLASH_PHYS 0xfc800000`）。
- `IOMobileFramebuffer::start()`（`:886`）把 `fBase = fBootBase = (uint8_t *)vinfo.v_baseaddr`（`:921`），`dpu_flip=1` 时以 `(vinfo.v_physaddr, fBootBase, …)` 调 `hakios_dpu_sm8750_init()`（`:971-976`；非 flip 模式走 `flipStart()`）。
- DPU 侧缓冲区（`dpu_sm8750.c`）：
  - `dpu_flip=1 dpu_scale=1`（`--metal 1` 默认，脚本 `:737-765` 决定加入 `dpu_flip=1` / `dpu_scale=1`）：三槽 QSEED 环 `scale_pa[0..2] = fb_phys + i*0xD00000` = `0xFC800000 / 0xFD500000 / 0xFE200000`（`:128-133`、`:811-816`）；`scale_commit` 把 pipe 指到 `scale_pa[draw_slot]` 并 kick（`:939-944`）。
  - 非缩放双缓冲：`buffer_pa[0]=fb_phys`、`buffer_pa[1]=pa1`（`:793-796`）；`flip` 把 pipe 指到 `buffer_pa[next]`（`:1022`）。
  - **slot0 / buffer0 就是 0xFC800000**，即内核控制台正在写的那块启动帧缓冲。
- 因此：
  - `keep=0` 且走正常用户态路径：控制台在首帧**绘制/拷贝/翻转之前**被停用（§1.3 表格顺序）；此后控制台不再写 `0xFC800000`，该内存被用户态帧（QSEED slot0 或 buf0，或其它槽）正常复用；用户态帧经 `hakios_dpu_sm8750_scale_commit()`/`hakios_dpu_sm8750_flip()`/`flipShowSurface()` 交给 DPU 扫描。**不存在"控制台随后覆盖 SpringBoard 扫描输出"**。
  - `keep!=0`：`show()` 从不绘制/拷贝/翻转，DPU pipe 从未被指向任何用户态帧，面板一直在扫描启动帧缓冲 `0xFC800000`（那里只有控制台文字）。**不存在 SpringBoard 扫描输出可被覆盖**。
  - 共享内存本身不是问题：`keep=0` 的释放发生在首帧提交/绘制之前，同一时刻起控制台停笔。仅在"首次释放之前"（启动日志阶段）控制台与（尚未存在的）首帧共享这块内存，这是正常设计。
  - `dpu_flip=0`/`metal=0` 的纯 CPU 路径：`fBase=fBootBase`，同样先释放再 `drawLayer` 写同一帧缓冲，结论相同（`show()` `:2839-2846`）。

### 1.5 为什么 A-01 视频 199.8 s 都是控制台：boot-args 来自 `--extra-args`

- 打包脚本默认 boot-args **不含** `fb_console_keep`：`scripts/pack-darwin26-boot.sh:727` 的 `CMDLINE=` 初始串里没有它；整脚本里唯一追加它以外的途径是 `--extra-args`（usage `:95`，解析 `:148`），在 `:835-837` 原样拼到 `CMDLINE` 末尾。
- 脚本自动追加顺序（`--metal 1` 时）：`adreno8=14 adreno8_preempt=1`（`:734-736`）→ `dpu_flip=1`（`:746`）→ `dpu_scale=1`（`:764`）→ `pandora_tu_debug=nocb`、`th_trip=850`、`th_clear=780`、`th_critical=1020`、`th_period_ms=500`（`:770-791`，各遇 `--extra-args` 同名则跳过）→ `cs35l43=5`（`:792-797`，遇 `cs35l43=` 跳过）→ 可能的 `bt=2 bt_peri=1`（`:798-833`）→ `EXTRA_ARGS`（`:835-837`）。
- 视频 boot-args 实际顺序（`work/video/frames/args_b.jpg`、`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md:40-46`）：`… dpu_flip=1 dpu_scale=1 pandora_tu_debug=nocb th_trip=850 th_…=780 th_critical=1020 th_period_ms=500 cs35l43=5 fb_console_keep=1`——与"脚本自动参数在前、`EXTRA_ARGS` 最后"逐项吻合，且 `fb_console_keep=1` 位于 `cs35l43=5` 之后、为最后一个参数。**结论：录制者是 `pack-darwin26-boot.sh --extra-args "… fb_console_keep=1"`（或等价手动打包）把这个诊断参数加进去的；默认镜像没有它。**
- `work/video/frames/s_12.jpg`（T+12 s）上 PID1 `mkxpc` 打印的整串 `mkxpc: kern.bootargs = debug=0x8 lowdma=0xbb000000 lowdma_mb=120 hw_wdt_pet=1 -v console_screen=1 console_scale=2 crash_console=1 launchd_unsecure_cache=1 ignition_level=1 unentitled_ios_sim_launch=1 exec_env=backboardd,SpringBoard:CA_DISABLE_SECURE_INDICATOR=1 cpus=8 rd=md0 ufs_probe=4 root_apfs=ufs_darwin2 scmi_perf=2 scmi_perf_doorbell=2 backlight=2 thermal=2 buttons=1 touchscreen=1 metal=1 adreno8=14 adreno8_preempt=1 dpu_flip=1 dpu_scale=1 pandora_tu_debug=nocb th_trip=850 th_clear=780 th_critical=1020 th_period_ms=500 cs35l43=5 fb_console_keep=1` 一次读完：① **没有 `serial=`**（开头即 `debug=0x8 lowdma=…`，不是 `debug=0x8 serial=3 …`；对照 `run.c:352` 与 `tools/mkxpc.c:1944`）→ 本机 console 是 video console，§1.3 的 `disableConsoleOutput=TRUE` 成立；② 基础串正是脚本 `:727` 的 `-v console_screen=1 console_scale=2 crash_console=1 …`，`fb_console_keep=1` 只出现在整串最末尾 → 只能是 `:835-837` 追加的 `EXTRA_ARGS`（或 `--fb-console-keep 1`，A-12 后）。
- 视频里控制台文字一直更新到 195–199 s（`full_195.jpg` 仍出现新的 `swap 4901 (#4900)` 与 `sample SpringBoard` 行，`full_199.jpg` 仍在滚动），这也证明三个释放触发点（§1.3）整场都未执行；即 `keep=1` 分支把这些调用整个跳过了，而不是"释放了但看不见"。

### 1.6 控制台释放之后：屏幕与日志还剩什么

- **屏幕**：控制台停笔；若用户态帧正常，屏上是用户态画面（§3 的 B 组要验证的正是这个）；若用户态没有可呈现的帧，屏上保持释放前的最后内容（可能停在最后几行内核文本/黑屏/启动图），且不会再有新日志出现。
- **`printf` 行**：不进屏幕（§1.3 闸门），但照常进内核消息缓冲 `msgbuf`；内核返回加载器时 `loader_return()` 的 `loader_log_append_msgbuf()` 把它们并入加载器日志（`upstream/kernel/arch/arm64/kernel/loader_return.c:562-585,660`）；panic 文本同理由 panic buffer 并入（`:648-682`）。
- **加载器日志（loader log）**：1.5 MiB 常驻缓冲区（头 256 KiB + 环形 1 MiB；`loader_return.c:37-39,90`），内核运行期间持续写入、随内核返回加载器交回（或加载器在运行时取走）。与 console 是否释放无关、始终可用的写入者：
  - `hakios_say()` / 驱动 `say()`：`loader_log_line()` 必写；仅在中断开启时额外 `printf`（`upstream/kernel/drivers/board/log.h:29-56`）。`dpu_sm8750` 的 `dpu_say` 即走它（`dpu_sm8750.c:44`）。
  - `hakios_tl()`：`loader_log_line()` 必写；仅 `tl_console=1` 才额外 `printf`（`upstream/kernel/drivers/board/input.c:44-78`）。`MiniIOMobileFramebuffer.cpp:45-47`、`MiniIOSurface.cpp:37-39` 把这两个文件里的 `IOLog` 重定向到它——所以这两个文件的 `IOLog` 行（如 `fps: …`，`:2545`）运行时即进 loader 日志。**注意 `swap … (#N)`（`:2574-2577`）、`the GPU is not done …`（`:2464-2466`）、`first graphical frame …`（`:2587`）用的是 `printf`**：它们进内核 msgbuf，在返回加载器时并入 loader 日志（§下条），不实时进 loader 日志。
  - `/dev/console` 写入：`kmoutput()` 对每个字符先 `loader_log_putc()`，再 `console_write()`（`0002-platform-arm64.patch:25-37` 对 `bsd/dev/arm/km.c` 的 hunk；后者会受 `disableConsoleOutput` 闸门，但 loader 日志照收）。
  - 用户态崩溃报告：`hk_crash_log_line()` 必写 `loader_log_line()`；`crash_console=1`（默认 CMDLINE 带，`:727`）时额外 `printf`（仅当 console 还活着，即在 keep=1 或首帧释放前可见）；`kernel-0062` hunk `patches/kernel-0062-crash-console-and-sb26-fixes.patch:11-33`、`loader_return.c:1017-1034`。
  - 串口机型的 `PE_kputc = serial_putc_crlf` 会 `loader_log_putc()`（`0002-platform-arm64.patch:2535-2543` 对 `pe_kprintf.c` 的 hunk）；本机 `serial_init()==0`，`PE_kputc=console_write_unbuffered`，该钩子不承载本机 `kprintf`，`kprintf` 靠 `msgbuf` 在返回时并入。
- **屏幕外/取回日志的手段**（均非本轮真机验证）：
  - 加载器日志实时取回：上游 `bench` 的 `BENCH_FOLLOW=N` 每 N 秒取一次加载器日志（`upstream/kernel/bench:38,351-374`）；需要 `bench` 驻留加载器工作流，本仓未验证 haotian 是否已接入该通道。
  - `boot_log=1`：PID1/`mkxpc` 把 stdout/stderr 落到数据卷 `/private/var/log/hakios-boot.log`（`upstream/kernel/init/init.c:2746-2763`；`tools/mkxpc.c:2007-2023`）。`boot_log_dump=1`：下次启动时把上次的该文件打印到 `/dev/console`（`tools/mkxpc.c:1966-2005`；`init.c:2716-2737`），在控制台尚在时（启动早期，或 keep=1 全程）可见。
  - `--console-log "NAMES"`：注入 `libhakios-console.dylib` 到指定进程（脚本 `:80,140,449`）；库把被注入进程的 stderr `dup2` 到 `/dev/console`（`upstream/kernel/darwin/userland/console_log.c:1-19`），于是其 stderr 经 `kmoutput` 进 loader 日志（以及 console，若未释放）。
  - 摄像头录屏：HakiOS 起来后没有 adb（`scripts/watch-screen.py:10-14` 注释说明 Android 不在时 `adb screencap` 不可用），实拍/外接摄像头是唯一屏幕观测手段；仓库带 `scripts/watch-screen.py --record` / `scripts/watch-boot.sh`（需 opencv-python+numpy，本轮未运行）。
- **没有的**：`fb_console_keep` 无运行时切换，无法在机上把控制台"叫回来"；要恢复屏上内核日志只能重新打包（A 模式）重启；没有串口可看 `printf`。

## 2. A-01 视频能证明什么 / 不能证明什么

复核方式：从 `work/video/frames/` 的 2160×3840 抽帧 `ffmpeg -vf crop=…` 放大读取（裁剪件在 `work/tmp/a12-fb-r2/`，不入库）；视频为 A-01（`IMG_3299.MOV`，199.8 s，对应 `6ee9ace` 内核构建，`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md:10-19`），不是本轮新真机测试。

**能证明（帧上直接读到）**

| 事实 | 位置/读数 |
|---|---|
| 完整 boot-args（T+12 s，PID1 `mkxpc: kern.bootargs = …`）为 `debug=0x8 lowdma=0xbb000000 lowdma_mb=120 hw_wdt_pet=1 -v console_screen=1 … metal=1 adreno8=14 adreno8_preempt=1 dpu_flip=1 dpu_scale=1 … cs35l43=5 fb_console_keep=1`：无 `serial=`；`fb_console_keep=1` 是最后一个参数 | `work/video/frames/s_12.jpg`（首行/末行）；尾行另见 `args_b.jpg`；脚本 `:727,770-797,835-837` |
| 屏幕全程是内核文本控制台，文字持续滚动到最后一帧 | `s_12.jpg`、`full_195.jpg`、`full_199.jpg` |
| `show()` 持续收到并"应答" swap，且每个打印出的 swap 都通过了 GPU 完成检查：`swap 1201 (#1200): surfaces 1 0 0 0` @120 s；`swap 4001 (#4000): surfaces 3 0 0 0, layers set 0xf cleared 0x0` @180 s；`swap 4901 (#4900): surfaces 3 0 0 0, layers set 0xf cleared 0x0` @195 s | `full_120.jpg`、`full_180.jpg`（= `docs/assets/video-2026-12-16/06_backboardd_springboard_180s.jpg`）、`full_195.jpg`；`#N` 定义见 §1.2。达到 `:2574` 打印前必过 `:2457-2478` 的 `MiniIOSurfaceDrawn` 检查，否则 swap 被丢弃且不打印 |
| 速率：120→180 s 约 46.7 次/s，180→195 s 约 60 次/s；`#N` 与 swap ID 基本 1:1（`4001`/`#4000`、`4901`/`#4900`） | 同上三帧的读数差 |
| `gpu2-metal(backboardd 39): surface probe: 119 frames (0 failed) since; last target surface 70 1206x2622 'BGRA' pf 80; …` 等 0 失败探测在 120/180 s 持续出现 | `full_180.jpg`；`c180_swap.jpg` 裁剪 |
| `hakios26: sample SpringBoard …` 线程采样与 `hakios GPU: … submissions in 5000 ms` 等在 180–199 s 持续出现（SpringBoard 主线程被判定长时间不响应） | `full_195.jpg`、`full_180.jpg`、`full_199.jpg` |
| 控制台继续产生新文字 ⇒ §1.3 三处释放从未执行 ⇒ `show()` 走的是 `keep!=0` 分支（`MiniIOMobileFramebufferShow` 也未被调用） | 同上；`:2579-2590` |

> 与早先转述数字的差异（本轮核对）：任务背景/口头记录里"swap 到 #5808、约 150 次/s"**未在抽帧中复现**；帧上可读的是上表 `#1200@120 s`、`#4000@180 s`、`#4900@195 s`（~47–60 次/s）。另外 "dpu_sm8750: ACTIVE … buf0=0xfc800000"、"QSEED3LITE triple-buffer ready" 两行**未在已审阅的可读抽帧中核实到**（不据此立论；boot-args 的 `dpu_flip=1 dpu_scale=1` 已核实）。引用时以上表为准。

**不能证明**

- **UI 完整/可交互**：`keep=1` 下 `show()` 不绘制、不翻转，任何用户态帧都没上过屏；视频里没有锁屏/桌面/图标/设置画面，也没有任何触控操作。不能推出"SpringBoard 已可交互"，也不能推出"SpringBoard 一定卡死到不可交互"——被采样只说明主线程被判定长时间无响应（与 UI 卡住一致，但交互性未测）。
- **渲染画面是否正确**：GPU 只把像素写进 MiniIOSurface 内核缓冲（由 `MiniIOSurfaceDrawn` 的 fence 判定完成），从未被拷贝到 `0xFC800000` 或 DPU 槽；贴图 OOM（`gpu2-metal … heap texture 122x122 … OutOfMemory(Heap)`）只说明部分纹理申请被拒，屏上没显示出来，无法判断剩余画面是什么样。
- **OOM 与 SpringBoard 卡顿的因果**：两者在同一录屏同时出现；"gpu2-metal 128 KiB 堆 OOM 导致 SpringBoard 无响应"是合理假设，未证实。
- **触控/外放/马达可用性**：屏上控制台不阻断触控事件本身（backboardd 输入路径独立），但本次无人操作；无用户态 `/dev/hakios-haptic`/`Actuator` I/O 日志、音轨无 130 Hz 谱（`DIAGNOSTIC_VIDEO_ANALYSIS.md §4`），不能据此判定驱动失效。
- **`keep=0` 时的实际表现**：视频没跑过 `keep=0`；"首帧释放控制台后能看到 UI"是代码推断，待 §3 的 B 组验证。

## 3. A/B 复测协议（安全、可重复、零闪存写入）

前提：沿用既有 RAM 启动方式（`fastboot boot`，不写闪存；`DECISIONS.md` D-01），同一枚 kernel/loader/ramdisk 产物（建议用含 `kernel-0073..0076` 与 `haptic_check` 的新 CI artifact，如 run `49776335958` / artifact `16987868158`；避免旧包 `libhakios-mad` 注入造成的 `mobileactivationd signal 5`），A、B 两次只差 `fb_console_keep` 一个参数（`metal`、`dpu_flip`、`dpu_scale`、`bt`、`cs35l43` 等完全相同）。不涉及任何寄存器/闪存写；如发生内核 panic 属既有风险，不在本节测试范围。

| | **A 组（现状复现 / 对照）** | **B 组（默认）** |
|---|---|---|
| 打包 | `scripts/pack-darwin26-boot.sh --metal 1 --extra-args "fb_console_keep=1"`（A-12 之后可写 `--fb-console-keep 1`） | `scripts/pack-darwin26-boot.sh --metal 1`（**不加任何 `fb_console_keep`**；A-12 之后可显式 `--fb-console-keep 0`） |
| boot-args | 末尾有 `… cs35l43=5 fb_console_keep=1` | 无 `fb_console_keep`（等价 keep=0） |
| 代码路径 | `show()` 走 `:2579-2590`，skip 绘制/翻转；控制台不释放 | 首帧（4 字节层或 QSEED 快路径）触发 `PE_initialize_console(kPEGraphicsMode)+kPEReleaseScreen`，控制台停用；帧正常绘制/拷贝/DPU flip |
| 预期屏幕 | 与 A-01 视频同类：启动日志接管屏幕，之后一直滚动内核文本到结束；永不出现 UI | 内核日志在屏幕上滚动，直到第一帧用户态帧被提交；之后内核文本**突然停止**（屏上可能残留最后几行，然后被首帧像素替换/或黑屏/或显示桌面）。之后控制器不应再刷新内核日志 |
| 证据采集 | 摄像头/手机录屏整段（参考 A-01 方式）；如需内核侧证据，返回加载器取 loader 日志 | 同左。**重点录下"文本停止滚动"的时刻**，以及此后屏幕内容（锁屏/主屏/黑屏/静止图）；保留 loader 日志（`swap` 行、`the GPU is not done…`、gpu2-metal 行、DPU 行） |
| 判定（B 组） | — | ① B 在文本停止后出现可辨认的 SpringBoard 画面（锁屏/主屏/通知/壁纸）并可看到对触控的视觉变化 → **`fb_console_keep=1` 是 A-01 看不到 UI 的直接原因**；剩下的是 UI 能否完整/稳定（gpu2 堆 OOM 等另查）。<br>② 文本停止后屏幕黑/停在旧画面/静止不完整图形，同时 loader 日志（返回加载器后，含 msgbuf）里 `swap … (#N)` 继续增长（例如 N 远超 100，或到达 A-01 同等量级 `#4000` 以上）且无大量 `the GPU is not done… dropped` → 用户态帧已提交、GPU 已完成，但画面没正确显示在面板上 → 另查 DPU 呈现路径（可再对比 `--dpu-flip 0`/`--metal 0` 纯 CPU draw 路径、`--dpu-scale 0`、`scanoutOf` 直扫 surface 路径）。<br>③ 屏幕上内核文本**一直滚动不停**（不是"停了但没 UI"）且 loader 日志有 swap 增长 → 没有任何 4 字节层/快路径帧到达 `show()`（或到达的都是非 4 字节/被丢弃的 swap）→ 查用户态是否只提交了 YUV/空 swap，而非 `fb_console_keep` 的问题。<br>④ 屏幕文本停住但 loader 日志里 swap 很少或停止 → 用户态在首帧后即停止提交（崩溃/卡死）；查 `crash_console` 行、`mobileactivationd`/SpringBoard 崩溃报告与 gpu2 OOM 日志。 |
| 关键旁证 | A 组应看到 swap 持续增长、控制台文本不停 | B 组应为：① `dpu_sm8750:` 的 flip 统计行（`… frames flipped (… hw-scaled, …)`，`dpu_sm8750.c:949-953,1030-1034`，第 1 帧及每 1024 帧）与 `QSEED3LITE active: …`（`:931-937`，首个缩放帧）走 `dpu_say`→`hakios_say`→`loader_log_line`，**运行时即进 loader 日志**，并能看到计数随 swap 增长；② `swap … (#N)`（`MiniIOMobileFramebuffer.cpp:2573-2577` 的 `printf`）只在**返回加载器后的 loader 日志** msgbuf 段里核对（§1.6）；`fps:` 等 `IOLog` 行（经 `hakios_tl`）运行时即入 loader 日志；gpu2-metal 用户态日志若写 `/dev/console` 也经 `kmoutput` 即写入 loader 日志。A 组因为 `show()` 不调用任何绘制/翻转/缩放函数，loader 日志里只应有 init 阶段的 `ACTIVE`/`triple-buffer ready` 行，**不应**有 `frames flipped`/`QSEED3LITE active` 增长 |
| 回滚 | 无需操作；不落盘 | 重新以 A 方式（或直接用默认不加参数）打包并 `fastboot boot` 即可回到任一模式；没有持久化状态 |

**风险与限制**

- B 组一旦释放控制台：屏幕再也不能看内核日志（`printf` 既不出屏也不进 console ring；只进 msgbuf/loader log）。若此时用户态挂死且无取回日志通道，将只剩"屏幕最后画面"这一条线索。因此 B 组必须依赖 loader 日志（返回加载器取回，或 `bench`/`BENCH_FOLLOW` 之类通道），并在测试前确认取回手段可用；否则先跑 A 组确认日志能取回。
- 无串口；无运行时开关；`fb_console_keep` 非 0 即 keep，不只是 `=1`。
- 若测试计划里曾用 `gpu_render`/`kHakiosShow` 这类直接展示工具（走 `MiniIOMobileFramebufferShow`，`:3680-3699`），它在 `keep=1` 下**也会**释放控制台并直接往 `0xFC800000` 写像素（不检查 `gKeepConsole`）；正常 `keep=1` 录屏里没出现它（§2）。
- 摄像头录屏需要自动对焦/曝光稳定以读出文字；可按 A-01 办法后处理抽帧。`scripts/watch-screen.py --record` 依赖主机 opencv，本轮未验证可用。

**建议的记录项**：两次 `boot.img` 的路径/SHA256 与 `build-manifest.json` 摘要（见 `docs/BUILD_INTEGRITY.md` §6 的待办）、CI run/commit、A/B 各自 boot-args 全文、录屏文件、返回的 loader 日志（`swap` 最大 `#N`、DPU flip 统计、gpu2 OOM、SpringBoard 采样/崩溃行）、屏幕观察结论（按上表 ①②③④）。真机测试编号沿用 `H-*`（下一条 H-147；`DECISIONS.md` D-17）。

## 4. `--fb-console-keep 0|1`（A-12 已实装）

`scripts/pack-darwin26-boot.sh` 在 A-12 已加入 `--fb-console-keep 0|1`（默认 `0`）：变量默认 `:44`、usage `:98`、解析 `:157`、取值校验 `:184-186`、追加块 `:877-882`；`CMDLINE` 初始串在 `:805`，`EXTRA_ARGS` 在末尾 `:920-921` 拼接。语义（与 A-12 合并后脚本一致）：

- usage 增加：`--fb-console-keep 0|1  Append fb_console_keep=1 to boot-args (default: 0; keeps the kernel framebuffer console on screen above the Metal UI; skipped when --extra-args already sets fb_console_keep=)`。
- 变量默认 `FB_CONSOLE_KEEP=0`；解析 `--fb-console-keep VALUE`；校验仅允许 `0|1`，其它值 stderr 报错并 `exit 2`（与 `--dpu-flip`/`--dpu-scale` 相同的风格）。
- 在 `cs35l43=5` 自动追加块之后、`EXTRA_ARGS` 最终拼接之前：若 `FB_CONSOLE_KEEP=1` 且 `case " $EXTRA_ARGS "` 不含 `" fb_console_keep="` 子串，则 `CMDLINE="$CMDLINE fb_console_keep=1"`。
- 优先级/边界（按上述语义推导，文档以此为准）：
  - `--fb-console-keep 0`（默认）或未给：不追加；若 `--extra-args` 里含 `fb_console_keep=1`，仍会由 `EXTRA_ARGS` 追加 → 实际 keep=1（`--extra-args` 总是最后拼接，覆盖同键）。
  - `--fb-console-keep 1` 且 `--extra-args` 未提 `fb_console_keep=`：追加一次 `fb_console_keep=1`（在 `EXTRA_ARGS` 之前，例如出现在 `cs35l43=5` 之后、`bt=`/extra 之前）。
  - `--fb-console-keep 1` 且 `--extra-args` 已含 `fb_console_keep=…`：跳过自动追加，以 `EXTRA_ARGS` 的值为准（例如 `--extra-args "fb_console_keep=0"` 最终为 0）。匹配是"空格包围的 `fb_console_keep=`"子串判断（与脚本对 `th_trip=`、`cs35l43=` 等既有写法一致），不解析 token 边界以外的语义。
  - 注入字符串只有 `=1`；要显式关掉可 `--fb-console-keep 0`（不追加），或 `--extra-args` 写 `fb_console_keep=0` 作最后兜底。
- 例：`pack-darwin26-boot.sh --metal 1 --fb-console-keep 1` ≡ `--metal 1 --extra-args "fb_console_keep=1"`（boot-args 等价，诊断用）；默认 `--metal 1` 即 B 组（keep=0）。
- 行号偏移：加入 usage/变量/解析/校验/追加后，`CMDLINE` 初始串（现 `:727`）与其后追加块、`EXTRA_ARGS`（现 `:835-837`）会整体下移十几到二十余行；引用脚本时以"`CMDLINE=` 初始串"、"`EXTRA_ARGS` 追加 `if`"等锚点为准（本文 §1.5 的 `scripts/pack-darwin26-boot.sh:727,:835-837` 等为 base `9c188c8` 行号）。

## 5. 需要更正的既有文档（协调者执行；行号 = base `9c188c8`）

问题归类：把"`keep=1` 使用户态帧未被 `show()` 绘制/翻转呈现、屏上只有内核控制台"写成"文本控制台覆盖/盖住/占据 UI/图形输出"；由线程采样推断"未进入可用交互状态/不可交互"；由并存推断 gpu2 堆 OOM 是卡顿原因；把"去掉 `fb_console_keep`"说成"保证桌面可见可交互"。未发现任何文档声称默认镜像带 `fb_console_keep=1`（`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md:17` 已正确说明它非默认，可补一句它由 `--extra-args` 追加）。以下 `→` 后为建议替换文本（整行替换或指定片段替换）：

**docs/DIAGNOSTIC_VIDEO_ANALYSIS.md**

- `:19`（"整个 199.8 s 期间屏幕被内核文本控制台占满"）→ 在"但 boot-args 打开了 `fb_console_keep=1`"后改为："（经 `--extra-args` 附加，非脚本默认），`show()` 因此跳过所有用户态帧的绘制与翻转（`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §1.2），整个 199.8 s 面板只扫描内核文本控制台写入的启动帧缓冲——**视频里看不到任何 iOS 桌面画面、图标、壁纸、锁屏、设置界面**，也不能观察手指触控或马达/扬声器的物理动作。用户所述"已进入 iOS 桌面"在本视频中只能由后台进程日志（SpringBoard/backboardd 存活、swap 持续被 `show()` 接收并完成 GPU 栅栏）间接支持，不能由画面直接证实。"
- `:35`（末格"渲染在跑但画面帧很少、UI 逻辑卡在等待/轮询"）→ "SpringBoard 主线程被判定长时间不响应（触发线程采样）；但 swap 提交持续且均通过 GPU 完成检查（帧上可读 180 s `swap 4001 (#4000)`、195 s `swap 4901 (#4900)`，约 47–60 次/s）；`fb_console_keep=1` 使这些帧未被呈现到面板；UI 逻辑卡在等待/轮询为推断"
- `:36`（末格"系统未崩溃，但 SpringBoard 未进入可用交互状态，直到录屏结束"）→ "系统未崩溃；SpringBoard 主线程持续被采样（判定不响应）；是否进入可交互状态未验证（本次无触控操作，且画面被 `fb_console_keep=1` 抑制呈现）"
- `:51`（"`fb_console_keep=1` 是录制时附加的诊断参数，导致文本控制台覆盖全部图形输出。"）→ "`fb_console_keep=1` 是录制时经 `--extra-args` 附加的诊断参数（不是脚本默认；它在视频 boot-args 中位于脚本自动追加的 `cs35l43=5` 之后、为最后一个参数）。`keep=1` 时 `show()` 仍接收并统计每个 swap，但跳过全部绘制/拷贝/翻转（`MiniIOMobileFramebuffer.cpp:2579-2590`），屏幕显示的仍是内核控制台；不是"文本盖在 SpringBoard 画面上"。"
- `:57`（末格"后台 SpringBoard/backboardd 存活；**画面无法证实桌面已显示**；且 SpringBoard 被判定长时间无响应（反复线程采样）"）→ "后台 SpringBoard/backboardd 存活，swap 持续被内核接收并完成 GPU 栅栏（180 s `swap 4001 (#4000)`、195 s `swap 4901 (#4900)`），但被 `fb_console_keep=1` 抑制呈现；**画面无法证实桌面已显示**；且 SpringBoard 主线程被判定长时间无响应（反复线程采样）"
- `:61`（末格"显示控制器与背光在工作；UI 渲染存在 gpu2-metal 堆 OOM 与 SpringBoard 卡顿"）→ "显示控制器与背光在工作；用户态 swap 持续到达 `show()`、backboardd surface probe 0 failed 持续出现，但 `fb_console_keep=1` 下未被呈现，画面正确性无法判断；SpringBoard 侧有 gpu2-metal 堆 OOM 日志与线程采样"
- `:63`（句末"或"没有触发触觉事件"（界面被日志覆盖也不可交互）"）→ "或"没有触发触觉事件"（屏上只有内核控制台不阻断触控事件本身，但本次无人操作、SpringBoard 被采样，交互性未证）"
- `:100`（"不能据此认定"桌面已正常显示/可交互"：画面全程被 `fb_console_keep=1` 文本控制台占据。"）→ "不能据此认定"桌面已正常显示/可交互"：`fb_console_keep=1` 使用户态帧全程未被呈现，画面只有内核文本控制台（机制见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`）；同时 SpringBoard 主线程被判定不响应，交互性未测。"
- `:17`（可选补充）→ "…不是 `pack-darwin26-boot.sh` 默认行为；视频 boot-args 的顺序（脚本自动追加的 `dpu_flip=1 dpu_scale=1 … cs35l43=5` 之后才是 `fb_console_keep=1`）与脚本 `:835-837` 把 `EXTRA_ARGS` 追加在末尾一致，即录制者用 `--extra-args` 传入。"

**docs/HAPTICS_BRINGUP.md**

- `:7`（"或"桌面被控制台覆盖/卡顿导致没有触觉事件"这一段"）→ "或"用户态帧未被呈现（`fb_console_keep=1`）/SpringBoard 卡顿导致没有触觉事件"这一段"
- `:13`（"**未证**：视频里界面被 `fb_console_keep=1` 控制台覆盖，SpringBoard 又被判定无响应，无法产生可验证的触觉事件"）→ "**未证**：视频里 `fb_console_keep=1` 使用户态帧不被呈现（屏上只有文本控制台），SpringBoard 主线程又被判定无响应；本次无人操作，无法产生可验证的触觉事件"
- `:50`（"（不带 `fb_console_keep` 或将其关闭，保证桌面可见可交互）"）→ "（`fb_console_keep` 默认 0——不要传 `--extra-args fb_console_keep=1` 或 `--fb-console-keep 1`；这只是让用户态帧能被呈现，桌面是否可见/可交互仍需现场判定）"
- `:75`（"录屏中屏幕全程被 `fb_console_keep=1` 的内核文本控制台占满，SpringBoard 又因 gpu2-metal 堆 OOM（…）被反复采样/卡住"）→ "录屏以 `fb_console_keep=1` 录制，`show()` 未呈现任何用户态帧（屏上全程是内核文本控制台）；同一录屏中 gpu2-metal 堆 OOM 日志（128 KiB 堆，`heap texture 122x122 … 61440 available … OutOfMemory(Heap)`）反复出现、SpringBoard 被反复线程采样（两者因果未证）"
- `:90`（"（关闭 `fb_console_keep`，保证桌面可见、SpringBoard 可交互）"）→ "（`fb_console_keep=0`/默认，让用户态帧能被呈现；桌面可见性与交互性现场判定）"

**docs/REGRESSION_MATRIX.md**

- `:12`（"**部分回归**：进程存活；gpu2-metal heap OOM、SpringBoard 被采样、mobileactivationd signal 5（旧包注入）"）→ "**部分回归**：进程存活、swap 持续被内核接收（180 s `#4000`、195 s `#4900`），但录制用了 `fb_console_keep=1`、用户态帧未被呈现；gpu2-metal heap OOM、SpringBoard 被采样、mobileactivationd signal 5（旧包注入）"
- `:16`（"视频被文本控制台覆盖，无法看画面 | 关 `fb_console_keep` 后目视"）→ "视频经 `--extra-args` 加了 `fb_console_keep=1`，`show()` 跳过绘制/翻转、画面只有内核文本控制台，无法看画面 | 用默认（`fb_console_keep=0`）重打包后目视，协议见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3"

**PORT_STATUS.md**

- `:119`（"视频画面全程被内核文本控制台占据（`fb_console_keep=1`），不能据此验证…"）→ "视频以 `--extra-args "fb_console_keep=1"` 录制：`show()` 不呈现任何用户态帧，面板全程只有内核文本控制台（不是 console 覆盖 UI；机制与 A/B 复测见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`），不能据此验证桌面外观、触控、外放、电池、Wi-Fi 等。"
- `:141`（"触觉断点最可能是无事件（控制台遮挡 + gpu2 堆 OOM/SpringBoard 卡顿）"）→ "触觉断点最可能是无事件（用户态帧未呈现 + gpu2 堆 OOM/SpringBoard 被采样；因果未证）"

**docs/HAOTIAN_FULL_PORT_AUDIT.md**

- `:62`（"部分：QEMU 冒烟通过；真机 SpringBoard/backboardd 存活但界面被 `fb_console_keep` 覆盖且 SpringBoard 卡顿/采样"）→ "部分：QEMU 冒烟通过；真机 SpringBoard/backboardd 存活、swap 持续到达 `show()`（180 s `swap 4001 (#4000)`、195 s `swap 4901 (#4900)`），但 `fb_console_keep=1` 使 `show()` 跳过绘制/翻转、屏上只有内核控制台；SpringBoard 被采样（判定不响应）"
- `:203`（"③ 桌面界面可见且 SpringBoard 不卡（关闭 `fb_console_keep` 或提供可切换日志）；"）→ "③ 桌面界面可见且 SpringBoard 不卡（用默认 `fb_console_keep=0` 重打包；无运行时切换，改用 A 模式需重新打包；见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`）；"

**docs/FINAL_HAOTIAN_PORT_REPORT.md**

- `:37`（"…mobileactivationd signal 5、控制台覆盖（`fb_console_keep=1`）。"）→ "…mobileactivationd signal 5、`fb_console_keep=1` 使 `show()` 不呈现用户态帧（屏上全程只有内核文本控制台；非 console 覆盖 UI）。"
- `:53`（"复测 SpringBoard 可响应、桌面可见（先不带 `fb_console_keep=1`）"）→ "复测 SpringBoard 可响应、桌面可见（用默认 `fb_console_keep=0` 重打包，即不加 `--extra-args fb_console_keep=1`；见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3）"

**docs/ALS_BRINGUP.md**

- `:11`（"`fb_console_keep=1` 让文本控制台盖住界面"）→ "`fb_console_keep=1` 使用户态帧不被 `show()` 绘制/翻转（屏上只有文本控制台，非 console 盖住界面）"
- `:51`（"`fb_console_keep=1` 隐藏 UI"）→ "`fb_console_keep=1` 使用户态帧不被呈现（UI 因此不可见；机制见 `docs/FRAMEBUFFER_CONSOLE_BRINGUP.md`）"
- `:69`（"**不带 `fb_console_keep`**（或 =0）"）→ "**不带 `fb_console_keep`**（默认 0；不要传 `--extra-args fb_console_keep=1` 或 `--fb-console-keep 1`）"

**EVIDENCE_LEDGER.md**

- `:81`（A-01 行）→ 在"`metal=1 … cs35l43=5 fb_console_keep=1`"后补："（`fb_console_keep=1` 经 `--extra-args` 附加；`show()` 仍接收 swap 并等 GPU 完成——180 s `swap 4001 (#4000)`、195 s `swap 4901 (#4900)`——但不绘制/翻转呈现）"
- `:120`（"（屏幕被 `fb_console_keep=1` 控制台覆盖 + SpringBoard 被 gpu2-metal 128 KiB 堆 OOM 卡住）"）→ "（`fb_console_keep=1` 使用户态帧全程未被呈现 + SpringBoard 被反复采样，同录屏存在 gpu2-metal 128 KiB 堆 OOM 日志；因果未证）"

**RESEARCH_LOG.md**

- `:174`（"…gpu2-metal heap 131072 B（已用 69632）拒绝 69632 B 的 122×122 纹理 → SpringBoard 卡顿被采样；…"）→ "…gpu2-metal heap 131072 B（已用 69632）拒绝 69632 B 的 122×122 纹理；同录屏 SpringBoard 被反复采样（swap 仍持续到 195 s `swap 4901 (#4900)`，但 `fb_console_keep=1` 未呈现用户态帧；因果未证）；…"

**HARDWARE_MATRIX.md**（可选）

- `:67`（"SpringBoard 无响应被采样"）→ "SpringBoard 被反复采样（判定不响应；交互性未测）"

已核对**不需要**改动的相关表述（避免误改）：`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md:17`（说明 `fb_console_keep=1` 非默认——正确，可补 §1.5 证据）；`docs/REGRESSION_MATRIX.md:3-4`；`docs/BUILD_INTEGRITY.md:40`（只称诊断补丁存在）；`docs/HAPTICS_BRINGUP.md:7` 末句之外的行；`docs/EVIDENCE.md:2852`（A-01 摘要，无 console 机制错误表述，可酌情加"`fb_console_keep=1` 为 `--extra-args` 附加、`show()` 未呈现"）；`docs/HAOTIAN_FULL_PORT_AUDIT.md:21,58,67,135,151`；`README.md`（未涉及）；`DECISIONS.md`（未涉及）。

## 6. 本轮状态与仍需真机验证

- **本轮未做**：任何真机启动、A/B 测试、`--fb-console-keep` 实装后运行、日志取回通道实测；未修改任何脚本/内核（本文所在提交仅新增本文件）。
- **代码层已核对（本仓 base `9c188c8` + `work/tmp/a12-fb` XNU 摘录）**：§1 全部行号与调用链；§5 全部待改行号。
- **需真机验证（下一轮）**：
  1. B 组（默认 `keep=0`）下控制台是否在首帧释放、屏上是否出现 SpringBoard 画面；按 §3 的 ①②③④ 判读，必要时加测 `--dpu-flip 0`/`--dpu-scale 0` 隔离 DPU 路径。
  2. B 组释放后 loader 日志是否仍收齐 `swap`/驱动 `hakios_say`/`hakios_tl`/`/dev/console` 行；实际取回通道（返回加载器取回或 `bench` `BENCH_FOLLOW`）在 haotian 上是否可用。
  3. `boot_log=1`/`boot_log_dump=1`（是否需并入 `--extra-args`，数据卷是否可写 — 取决于 `var_apfs`/加密卷状态）与 `--console-log "SpringBoard backboardd"` 在真机上是否按 §1.6 落盘/落 loader 日志。
  4. `--fb-console-keep`（已实装）：打包输出 boot-args 与 §4 语义一致（0 默认不出现；1 追加一次；与 `--extra-args` 的覆盖顺序）。
  5. 若 B 组能显示 UI：再复测桌面完整性/触控，并回到 `HAPTICS_BRINGUP.md` §4 的触觉级别 C 验收；若 B 组仍不可用：按 §3 ② / ④ 分别定位（DPU 呈现 vs 用户态卡死/gpu2 堆 OOM）。

## 7. A-12 实现状态补充

- `--fb-console-keep 0|1` 已实装于 `scripts/pack-darwin26-boot.sh`，CLI 语义（默认 0 不追加；1 追加一次；非法值 exit 2；`--extra-args` 已含 `fb_console_keep=` 时不重复追加）经 Round-3 verifier 与本轮 harness 验证；**未真机运行**，A/B 复测协议仍按 §3。
- CI：`kernel` run `49772375219`（HEAD `0953915`，75 补丁）success，`check` run `49772376670` success；本文件新增于 A-12，未修改内核/脚本。
