# REFERENCE_AUDIT_AND_DECISIONS — 参考仓库源码级审计与技术决策（Phase 1）

- 审计日期：2026-12-26
- 方法：全部 10 个参考仓浅克隆到 `repos/refs/`（固定提交见各节），逐仓读 README/CHANGELOG/docs/关键源码/目录结构；**未**在真机运行任何参考代码，也**未**把任何参考仓的实测数据当作 haotian 的结果。
- 结论词汇严格按指导文档：`Adopt` 直接采用｜`Adapt` 改参数/ABI/调用路径后适配 SM8750/haotian｜`Prototype` 独立开关实验，不进默认主线｜`Reject` 不适用/冲突｜`Keep` 保留 haotian 现有更成熟实现。

---

## 0. 一页结论

1. **基线主线不动**：haotian 继续以 `oosexgang/hakios-xnu-kernel@f6255b62 + xnu-opencore@4a434f86 + xnu-uefi v0.8.0` 为上游，GPU 用户态继续 **AnnibaleMetal（AIR→NIR→IR3→freedreno/PM4，K90 钉版 `c8102945/3b33f375` + Mesa 26.2.5）**；不迁移到 UniXNU 框架，不回退 metal2vulkan/Turnip。
2. **Chiron 是最高价值参考但不是移植来源**：它运行在 UniXNU 架构 + iOS 27.2 + iPhone 19,7 + 4 KiB 页 + NativeAdreno(Wave 88 起是 AdrenoMetal/Turnip 插件，不是 AnnibaleMetal)，与 haotian 的框架、系统版本、GPU 栈三处都不同。可吸收的是**机制**：4K 引导页表 20→40 页、KVA 预算重排、窗口大小由 ADT/属性显式声明、vsync 定时器/DRR/AutoRefresh 单次触发保护、开机 Turbo 温控守卫、动态调度提示。
3. **K90 是“最贴近的实现参考”**：同为 SM8750 + A830 + iOS 26.6.2 + AnnibaleMetal；haotian 的 AnnibaleMetal 与大量内核补丁均源自 K90。但 haotian 钉的是 K90 较早的 `c8102945`(kernel)/`3b33f375`(userland)，K90 已到 `bcc3590`/`4b1cd7d`，**中间积累的内存窗口、IR3 磁盘缓存权限、GPU 回收、显示时钟等修复尚未进入 haotian**，这是 Phase 3–5 的主要增量来源。
4. **PKR110 只做参数/思路级借鉴**：其 GPU 走 Turnip/metal2vulkan（与路线锁定冲突，且已归档）；可借鉴 256-IB 分块提交、BO 保留池 + 备用池、DPU 三槽 + TE 相位锁、zc reaper，但**所有数值必须按 haotian 的 16 GB 实际内存与 AnnibaleMetal 栈重新评估**，并吸收它已承认的三个负面问题（游戏抖动、横屏控制中心 90° 转置、旋转过渡卡顿）。
5. **ios-hyper 无新增架构可拿**：它与 haotian 的上游同源，`tools/boards.py`（`list/show/status/check/features/gen/compare/new/convert`）和 `board.dts`+`soc.dtsi` 数据包 haotian 上游已经具备；严禁拿它的 SM8850/Adreno 840 代码。
6. **UniXNU-fuxi 的 16 KiB CPU + 4 KiB GPU 混合页表不适用**：haotian 内核是 4 KiB 页（`!ARM_LARGE_MEMORY`），不存在 16K 侧；仅借鉴 EPSS/L3/DDR BCM 的调频调压建模方式（需按 SM8750 参数重写）。
7. **NativeMetal 只保留为实验开关的研究对象**：主线只支持 A740/A750；A830 移植均未合入且面向 macOS；K90 的评估（`docs/analysis/2026-12-25-unixnu-nativemetal.md`）明确“不建议整体切换，按项吸收”。在 A830 的 Graphics/Compute/Blit/Residency/Heap Alias/Fence/Multi-Queue/IOSurface/Scanout/Reset/Recovery 全部验证前，**不得替换 AnnibaleMetal**。
8. **当前最优先的技术治理不是 GPU 性能，而是**：① 7935 MB 物理窗口上限（Phase 3）；② KVA/MiniIOSurface OOM 残余风险确认（Phase 3）；③ 空载 CPU 70% busy / timer trapped 51k–95k/s / `th_trip=580` 锁 `cap=0` 导致的发烫（Phase 5，但影响一切实测数据）；④ 产品身份 6 层解耦（Phase 2）。

---

## 1. 参考 A：Chiron525 / `ios-27.2-on-xiaomi15ultra`（最高优先级）

| 项 | 事实 |
|---|---|
| 仓库 | `https://github.com/Chiron525/ios-27.2-on-xiaomi15ultra` |
| 默认分支/HEAD | `main` / `1c69fbd`（2026-12-25，`Add O1CT0016 touch panel support and clean-room userland builders...`） |
| 规模 | 单一 `main`；工作目录 18 MB（含 `.git`）；无 tag 审计需求 |
| 目标 | Xiaomi 15 Ultra（`xuanyuan`，SM8750，Adreno 830）；**Darwin 27 / iOS 27.2 (24B119)**，身份 `iPhone19,7` / `v64sap` / `iPhone 18 Pro Max`，`board_id=18` |
| 框架 | **UniXNU**（`feeds.toml`：UniXNU `8542980d`、UniXNU-sheng `c8f92b20`），`board.toml` schema_version=2 |
| 页面尺寸 | 4 KiB（Wave 80 补丁打在 `!ARM_LARGE_MEMORY` 分支） |
| GPU 栈 | `package/adreno830/`：`NativeAdreno*`（NativeAdrenoABI v2，NativeMetal 路线）+ 旧 `AdrenoMetal`/Turnip 插件（Boot 444 仍同时带 Turnip Vulkan + 共享系统着色器缓存） |
| 关键文档 | `docs/HANDOFF_BOOT444_BASELINE.md`（Boot 444 / Wave 87+88b，56/56）、`docs/HANDOFF_BOOT394_BASELINE.md`、`porting.toml`（14 个 area） |
| 证据等级 | 维护者真机 1-shot 清洁安装实测；只对 15 Ultra + iOS 27.2 成立；**不能**当作 SM8750 通用结论 |

### 1.1 内存机制（Wave 80，源码级）

| 机制 | 文件 | 内容 |
|---|---|---|
| 引导页表扩容 | `patches/wave80-xnu/zzzz-24B119-wave80-4k-bootstrap-16g.patch` | `osfmk/arm/pmap/pmap.h`：`BOOTSTRAP_TABLE_SIZE` `ARM_PGBYTES*20` → `*40`；注释：4K 页每 GB DRAM 在两条引导映射各占 1 个 L2 页，20 页只够 8 GiB，40 页覆盖 18 GiB 映射 |
| KVA 预算重分配 | `patches/wave80-xnu/zzzz-24B119-wave80-12g-kva-budget.patch` | ① `vm_compressor.c`：`compressor_pool_size` 在 `__arm64__ && !ARM_LARGE_MEMORY` 下上限 4 GiB；② `zalloc.c`：`ZONE_MAP_VA_SIZE` 16 GiB→**12 GiB**（`ZONE_MAP_MAX` 仍 8 GiB）；③ `vm_kern.c`：共享数据 KVA 5/8、私有 3/8（原 1/2）；④ `Makefile.arm64` 给 5 个 VM 文件加 `-mgeneral-regs-only` |
| 启动窗口声明 | `patches/wave80-darwinboot/DarwinBoot.c` + `WindowSize.h` | EFI 应用读 `/chosen/darwinboot-memory-size` 作 `WindowSize`（`WindowSize.h` 限定 1 GiB..16 GiB、2 MiB 对齐）；`AllocateWindow`/`AllocateSpan` 在 conventional memory 里按连续块 `AllocatePages`；`Args->MemorySize = WindowSize`，`MemorySizeActual = WindowSize - Excluded`；把窗口外空闲区间写入 `darwinboot-memory-outside`，窗口内不可用段写 `darwinboot-memory-excluded`，内核侧可排除不连续段 |
| ADT 改写 | `scripts/patch_adt_wave80.py` | UniXNU `devicetree.py` 把初始 `owned_memory_size` 限制在 8 GiB（`0x200000000`）；本脚本把 `/chosen/darwinboot-memory-size` 改为 `0x300000000`（**12 GiB**），并断言 `/chosen/dram-size >= 12 GiB`、补 `/machine-timeouts`；`board.toml` 注释写明两者关系 |
| 12 GiB 结果 | `docs/HANDOFF_BOOT444_BASELINE.md` | 12.000 GiB 物理内存、12 GiB KVA、2 GiB VRAM（`xpool=2048`）、UFS 缓存 `xy-ufs-cache=1536` |

> **对 haotian 的映射关系**：haotian 没有 ADT、没有 `darwinboot-memory-size`、没有 `owned_memory_size`；等价物是上游 loader 的 `window.c:choose_window()` + `conventions.h:MAX_MEM_SIZE` 与 `run.c:boot_args.memSize`。`/chosen/darwinboot-memory-size` 的“显式声明、默认保守、越界拒绝”思想可以照搬（`WindowSize.h` 的边界检查风格）；12 GiB/16 GiB 数值**不能照搬**。

### 1.2 显示 / 刷新率 / 调度（Wave 81–88b）

| 机制 | 文件/参数 | 说明 |
|---|---|---|
| 120 Hz 红蓝脉冲 | `configs/unixnu.toml.example` 启动参数：`vsync=120 xy-drr=1 xy-async-frame=1 xy-quiet-frame=1 ca-memoryless=0 xpool=2048 xgp=1 a830dv=1` | 120 Hz 异步单调保活 + DRR（`xyDrrCurrentHz`、`drrEnabled/drrHz/drrMinHz/drrMaxHz/drrSwitches/drrSwaps/drrPanelOk` 在 `package/display/NativeLegacyDisplay.cpp`） |
| vsync 定时器 | 同上 `NativeLegacyDisplay.cpp:580-808` | GOP scanout 无 vblank 中断时用 work-loop 定时器代替；`vsync=<Hz>` 只有 0/120 两态；`SwapInfo` 异步提交 |
| AutoRefresh 保护 | 同上 + Wave 81 `scripts/patch_adt_wave81.py` | `FlipAutoRefreshEnable` 单次触发保护、面板锁竞争重排、`colorRemapMode=0`；ADT 注入 `island-notch-location=144`、`ui-pip=1` |
| 类 Android 调度器 | `userland/schedd/`（`xuanyuan_schedd.m`、`xy_schedctl.m`、`xuanyuan-android-sched-policy.json`）+ `A830Dcvs`/`NativeLegacyDisplay` 唤醒钩子 + `zzzz-24B119-wave86-android-sched-compat.patch` | 独立用户态 daemon；365 次动态提示命中（自报） |
| 开机 Turbo | `XuanyuanCpuFreq.cpp`（Wave 88b） | `bootActive` 期间 d0 3532 MHz / d1 4320 MHz，<78 °C 守卫、首次触摸或 75 s 退出；`schedd` 过早 `LOW_POWER_IDLE` 的竞态修复 |
| UFS 加速 | `CompressedRoot.c` + `DadaUfs.cpp`（Wave 88b） | 强 SHA-256 块校验前提下改用 raw deflate（`inflateInit2(-15)`）跳过 Adler-32；OS 缓存槽 384→512（+128 MiB） |
| 数据 | `HANDOFF_BOOT444_BASELINE.md` | 清盘锁屏 89.59 s（-24.39 s）、UFS 解压 26.0 s（-33%）；Safari 116.62 FPS；B 站 84.96% 变化率；**均为 15 Ultra + iOS 27.2，不适用于 haotian** |

### 1.3 对 haotian 的结论

| 技术项 | 结论 | haotian 改造方案 |
|---|---|---|
| 4K `BOOTSTRAP_TABLE_SIZE 20→40` | **Adapt** | 只改上游 `kernel/patches/0002` 的 20 那一行；前提：`hw.memsize` 与 `oem memmap` 已确认 ≥12 GiB 可用物理窗口；默认值保持 20，用 boot-arg 或编译期开关控制扩容路径，失败可回退 |
| KVA 预算（compressor≤4 GiB / zone VA / shared 5/8） | **Adapt** | haotian 已有 kernel-0109 的 K90 版（`ZONE_MAP_VA_SIZE=16 GiB`、compressor 4 GiB、`vm_kern` 未改 5/8、`vm_pageout` 用 `sane_size`）。**不要直接把 16 GiB 改成 12 GiB**；先做 Phase 3 Host 计算与真机验证再决定；Chiron 的 `vm_kern` 5/8 可作为备选 |
| `/chosen/darwinboot-memory-size` + `WindowSize.h` 边界 | **Adapt（思想）** | 在 haotian loader `conventions.h`/`window.c` 增加“请求窗口大小”参数（默认现值 7.75 GiB），带 1 GiB..16 GiB、32 MiB 对齐、不超过最大空闲块的校验；`run.c` 的 `memSize` 保持 `win_size - PANIC_LOG_RESERVE` |
| `owned_memory_size=0x200000000` / `darwinboot-memory-size=0x300000000` | **Reject（不适用）** | haotian 无 ADT/owned_memory_size 字段，不能伪造；对应概念由 loader `boot_args.memSize` 表达 |
| `xpool=2048`（2 GiB GPU 池） | **Prototype** | 仅作独立开关评估；haotian 当前 `GPU_KEPT_BYTES=256 MiB`，且 16 GB 与 12 GB 需不同水位；先量 `vm_stat`/`kern.hakios` 指标 |
| vsync 定时器 / DRR / AutoRefresh 单次保护 | **Adapt（Phase 5）** | haotian `MiniIOMobileFramebuffer` 当前 60 FPS 节奏、无 TE/DRR；需学其状态机（`drrSwitches/panelOk/fail/wakes/staticSkips` 计数可直接借鉴命名），但寄存器与 TE 源必须走 haotian 真机 DSI/DPU 路径 |
| `xuanyuan-schedd` 用户态调度 | **Prototype** | 与 haotian 内核 `scmi-gov` 冲突风险高（指导文档禁止冲突的调频机制同时启用）；Phase 5 先修 `scmi-gov` 自身问题，再决定是否做独立开关的实验；绝不同时启用 |
| 开机 Turbo（<78 °C 守卫） | **Adapt（想法）** | 可合入 `scmi_perf.c` 既有 boot-grace 思路；但 haotian 当前问题是空载 `th_trip=580` 长期锁 `cap=0`，先后顺序不能颠倒 |
| Chiron 的 NativeAdreno A830 驱动 | **Reject** | ABI v2，与 haotian `AnnibaleGPU`（MSM GEM 风格 + `annibalemetal_*`）不兼容；仅作寄存器/流程对照 |
| UniXNU 构建/打包体系 | **Reject** | 迁移等于换上游，违反“以 haotian-hakios 为主体” |
| 灵动岛 ADT 注入 / `ui-pip` | **Adapt（Phase 2 身份）** | 只在确认 iPhone 17 Pro Max 的 ADT/设备树属性确有该键时写入；不得凭 Chiron 的 144 数值照抄 |

---

## 2. 参考 B：iola1999 / `hackios-redmi-k90-annibale`（最高优先级）

| 项 | 事实 |
|---|---|
| 仓库 | `https://github.com/iola1999/hackios-redmi-k90-annibale` |
| 默认分支/HEAD | `main` / `18cfc99`（2026-12-26） |
| 子模块 | `hackios-xnu-kernel` → `bcc3590`（`k90-port`）；`hackios-xnu-userland` → `4b1cd7d`（`k90-port`）；`TrollStore` → `4e6559f`（本轮已克隆 kernel 与 userland 固定提交） |
| 目标 | REDMI K90（`annibale`，SM8750，A830，256 GB）**iOS 26.6.2 (23G90) / XNU 12377** —— 与 haotian 同系统、同 SoC、同 GPU、同 Metal 栈 |
| 实机程度 | 完整到“可日常使用”：120 Hz、5G 通话/短信、相机、双系统切换；发行版 v0.3.5 |
| 文档 | `docs/analysis/` 206 篇（含 RCA、负结果、宿主回归）；`CHANGELOG.md`；`docs/progress/` |

### 2.1 本审计重点读到的机制

| 主题 | 出处 | 要点 |
|---|---|---|
| 物理内存窗口 | `docs/analysis/2026-12-10-k90-memory-window.md` | 16 GB 样机：原厂 DTS `ddr_size`=16 GiB、`/memory/reg` 15.1169 GiB、Android MemTotal 14.7597 GiB、UEFI type7 ≈14.75 GiB、**最大连续区间 13 GiB `[0x8c0000000,0xc0000000)`**；loader 请求 `memsize=0x340000000`（13 GiB）；真机 loader 与 XNU 均读回 `13,958,643,712` B；12 GB 机型旧日志为 9 GiB（`max_mem_actual=9663676416`）。明示“当前接口只向 XNU 传一组 physBase/memSize，其他可分配区间需要扩展启动接口”。**警示**：`vm_compression_limit` 达上限或窗口 >13 GiB 时必须重查内核堆 VA 余量 |
| KVA 预算（haotian 已部分移植） | 同上 + K90 xnu 补丁 | zone map 24→16 GiB、compressor 4 GiB、`vm_pressure_response` 用 `sane_size`；旧 24 GiB zone map 在 11 GiB 窗口下曾 `kmem_range_init` panic |
| IR3/AIR 缓存跨进程跨重启 | `docs/analysis/2026-11-09-ir3-disk-cache.md` | 两层：`/private/var/db/annibale-aircache`（拼接后的 AIR，598 文件/4.4 MB）+ `/private/var/db/annibale-ir3cache/<lib UUID>/mesa_shader_cache`（Mesa 26.2.5 补丁 `0015-ir3-disk-cache-darwin-uuid`）。修复三处：① `disk_cache_os.c`/`ir3_disk_cache.c` `#ifdef __APPLE__` 目录 0777、文件 0666（`backboardd` uid 501、`iconservicesagent` uid 254、root 共用；否则 EACCES 导致 `path_init_failed`）；② ramfs `MAP_SHARED` 的 index 脏页在 `ramfs_disk_flush_all()` 用 `ubc_msync(..., UBC_PUSHDIRTY|UBC_SYNC)` 落盘；③ 解锁前 `turnOnScreenFully` 避免 30 s 熄屏窗口误判黑屏。第二次开机命中率 `backboardd` 95.3%、`iconservicesagent` 100%、`MercuryPosterExtension` 100% |
| GPU BO / IOVA 碎片 | `docs/analysis/2026-12-01-rca-g33-gpu-address-space.md` + `hackios-xnu-kernel/xnu/files/iokit/Kernel/AnnibaleGPUMemory.inc` | 分配器 first-fit、不可搬迁、游标在低 `BO_WINDOW=512 MiB` 回卷、keep 池（每客户端 512 项/256 MiB/60 s）贡献碎片；40 MiB 请求在总空闲 203 MiB、最长连续 9.5 MiB 时失败；`gpu_keep=0` 对照：hold 峰值 2549→1913 MiB、free runs 峰值 530→347、低窗 <1 MiB 样本 6/45→0/52；**修复**：`gpuWait()` 等待失败后再扫一次回收并重试，不再开第二轮等待；`NO_RANGE` 日志记录所需连续区间/最长空闲段/最后一次待完成 fence；宿主测试 `test-adreno8-bo.py`、`test-annibale-gpu-lifetime.py` |
| AnnibaleMetal 私有 ABI | `k90-port/tools/userland-driver/`（18,771 行，约 40 个 `.inc` + `annibalemetal.m`） | 运行时 ObjC selector 探测（`-targetDeviceInfo`、`-initLimits`、`-initGPUFamilySupport`），按系统能力启用 bit，不在编译期硬编码 `_MTLDevice` 布局；`annibalemetal_pipecache.inc`/`prewarm.inc` 预热重放；`annibalemetal_residency/heap/queue/...` 分模块。haotian 已用其 `c8102945` 版本 |
| 对 NativeMetal 的评估 | `docs/analysis/2026-12-25-unixnu-nativemetal.md` | NativeMetal 主线只支持 A740/A750，A830 三组移植（#93/#97/#104#106#107）均为 SM8750 平板的 macOS 目标且未合入；iOS 26 的实例是红米 K80（A750）且需 1923 行构建脚本；作者结论“不建议 K90 整体切换，按项吸收”；并指出 K90 两处与原生 Metal 不一致（整数顶点格式绑定 float 被拒 G49、命令缓冲丢工作） |
| 其他 | `docs/analysis/2026-12-22-display-clock-and-scroll-power.md`、`2026-12-23-soc-sleep-standby.md`、`docs/plan/2026-12-20-*.md` 设计系列 | 120 Hz 刷新时钟对齐、待机 0.29 W、按子系统设计文档（显示/调频/温控/蓝牙/充电/传感器/指纹等） |

### 2.2 对 haotian 的结论

| 技术项 | 结论 | 说明 |
|---|---|---|
| AnnibaleMetal 主线（AIR→NIR→IR3→freedreno/PM4） | **Keep** | 已是 haotian 主线；继续以 K90 为上游补丁来源 |
| K90 kernel/userland 版本从 `c8102945/3b33f375` 升级 | **Adapt（Phase 4，谨慎）** | 升级到 `bcc3590/4b1cd7d` 可一次性获得 IR3 缓存权限、GPU 回收重试、120 Hz 时钟等修复，但跨约 1 个月、含 30+ 提交；建议**不整体升级**，按项 cherry-pick/backport 到 haotian 钉版（每个修复独立提交 + 独立开关），避免把 K90 的新行为一次性带入 |
| IR3 磁盘缓存 `0777/0666` 权限修复 | **Adapt（优先，Phase 4）** | haotian 使用同一 Mesa ir3 缓存路径（`pack-darwin26-boot.sh` 预置 `annibale-ir3cache` 目录）；需核对 haotian 的 `/private/var` 是 ramfs 时是否也需要 `ubc_msync` 落盘（haotian 的缓存导出见 `scripts/collect-annibale-cache.sh`、`cache_dump.c`） |
| GPU 回收“等待失败后再扫一次 + `NO_RANGE` 诊断日志” | **Adapt（Phase 4）** | 纯内核 `AnnibaleGPUMemory.inc` 逻辑；直接用 K90 的宿主测试移植验证 |
| GPU_KEPT 256 MiB / 60 s / 4 KiB 起点 | **Keep（当前）** | haotian kernel-0109 已从 640 MiB 降到 256 MiB，理由（多进程 Metal 各钉 640 MiB wired RAM）与 K90 一致；池大小调整见 PKR110 条目，但必须先有量化数据 |
| K90 13 GiB 窗口 / `memsize=0x340000000` | **Adapt（Phase 3）** | 只借“请求上限可配置 + 实际窗口取最大空闲块”的方法；haotian loader 是其自己的 fork，需要在 `window.c`/`conventions.h` 实现；13 GiB 数值取决于真机内存规格（Xiaomi 15 Pro 可能是 12/16 GB） |
| K90 loader 自带 `memsize`/多窗口扩展接口 | **Reject（整体）** | K90 的 loader 是独立 `xnuloader/` UEFI 应用 + 自有 `memsize` 解析；haotian 是 OpenDuet→loader 体系，只取最小上限改动 |
| K90 显示 120 Hz 具体实现 | **Prototype/Adapt（Phase 5）** | 参考其时钟对齐与 VBlank 模型，寄存器/时序按 haotian DSI 面板（`o2_42_02_0a_dsc_cmd`）重新取证 |
| 温控阈值/频率 | **Reject** | 不复制 K90 数值；haotian 的 TSENS/SCMI 域与 K90 不同 |

---

## 3. 参考 C：iola1999 / `hackios-xnu-kernel`（`k90-port`，最高优先级）

| 项 | 事实 |
|---|---|
| 仓库/分支 | `https://github.com/iola1999/hackios-xnu-kernel` / `k90-port` |
| HEAD | `bcc3590`（2026-12-26，`touchid: add QFS4008 driver and 20-vector BGE calibration`） |
| 结构 | `xnu26/patches/`（115 个 patch 文件 + `series` 115 行）+ `xnu26/files/`（4 个文件）+ `xnu/files/`（394 个驱动/子系统文件）+ `xnuloader/`（loader + `mkpayload.py` + `mkstandalone.py`）+ `uefi/`（Mu-Silicium 覆盖）+ `wifi/lx/`（ath12k LinuxKPI 层）+ `tools/userland-driver/`（AnnibaleMetal）+ `tools/tests/`（宿主回归）+ `common/devices/annibale.conf` |
| 与 haotian 的关系 | haotian 的上游 `oosexgang/hakios-xnu-kernel@f6255b62` 是同一代码谱系的较早快照；haotian 以补丁形式改 `drivers/*` 与上游 `kernel/patches/*`；K90 则是在自己分支里维护完整 `xnu26/patches/series` |
| 已知状态（其 README 如实记录） | 独立基带候选验证了 USIM PIN、5G 注册与只读查询，但 WDS 数据收发/Apple 用户态接管仍待验；短信交付、Placement 故障中止等；TouchID 为最新在研 |

### 对 haotian 的结论

| 技术项 | 结论 | 说明 |
|---|---|---|
| 补丁组织方式（每文件一 patch + `series` 归属表 + `xnu/files` 独立目录） | **Keep（haotian 现行）** | haotian 的 `patches/kernel-*.patch` 序列 + `verify-build-gates.sh` 已验证可顺序应用；不迁移到 K90 的 `series` 布局 |
| XNU 12377 具体补丁内容（调度/VM/SMMU/DCVS 等） | **Adapt（按项）** | 只在 haotian 补丁序列上做增量 backport；每项单独 commit，禁止整包 `series` 拷贝 |
| `xnuloader/`（UEFI 应用 + `mkxnuimg.py` + loader 镜像） | **Reject** | 与 haotian OpenDuet→`loader.efi`（`boot/xnuloader`）接口不同；只读其 UFS、USB、看门狗实现作参考 |
| 宿主测试体系（`tools/tests/test-*.py` + `docs/checks.md`） | **Adopt（方法）** | haotian 的 Host 测试偏协议/打包；可补“BO 分配器/GPU 回收/IR3 缓存权限”三类宿主夹具（从 K90 移植，纯主机运行） |
| Wi-Fi/MHI、音频、基带驱动实现 | **Adapt（按问题）** | 同 SM8750 但接线/固件不同；只借根因与状态机，不复制 Board 地址 |

---

## 4. 参考 D：Fcaing / `hakios-pkr110-ios26`（最高优先级，固定归档 commit）

| 项 | 事实 |
|---|---|
| 仓库 | `https://github.com/Fcaing/hakios-pkr110-ios26` |
| 审计固定提交 | `523fd89f14ca52f90584b551d780d649db1a7ae4`（2026-12-23，`fix(restore,usbcdc,ui): ...`），已 checkout；`main` 最新另到 `7bbf208`（2026-12-26，归档后仍有 camera/widgets/apns 提交，不属于本次审计目标） |
| 目标 | 一加 Ace 5 Pro（`pkr110`，SM8750，12 GB LPDDR5X），iOS 26.6.2 (23G90) / XNU 12377；面板 1264×2780@120 Hz，逻辑 `1290×2796`；`hw.memsize=11119099904`（10.355 GiB） |
| 状态 | **Stage 58i 最终归档**（`README.md` 明示停止活跃维护）；`Documentation/known-issues.md` 记录 4 类遗留 |
| 架构 | 自有 kernel 树（`kernel/bsd/...`、`kernel/iokit/...`、两个大 patch）+ `userland/`（`metal_compat.m`、`bb_compat*`、`stage34/35/56/57/58*`）+ `xnuloader/` + `uefi/` + `usbcdc/` + `wifi/lx/` + `vendor/` 内置全部第三方源码（141 MB） |
| GPU 路线 | **Turnip Vulkan + `metal2vulkan` + `AnnibaleGPU`**（`m2v-dyn-fb=1 tu-autotune=4 fb_beat=0 fb_queue=1`）；与 haotian 的“跳过 Vulkan 转译”路线相反 |

### 4.1 可借鉴的具体实现（`CHANGELOG.md` Stage 57/58e–58i、`Documentation/hardware-bringup.md`、`kernel/`）

| 技术项 | 证据/文件 | 数值与做法 |
|---|---|---|
| 256-IB 动态分块提交 | `kernel/iokit/Kernel/AnnibaleGPUSubmit.inc`、`AnnibaleGPUMemory.inc`、`AnnibaleGPU.cpp`（CHANGELOG 58e–58h） | 提交数组动态化 + 每批 ≤256 个 IB 分块提交，消除拉出控制中心时的 GPU 注销 |
| BO 保留池 + 备用池 | 同上 | 保留池 640 MiB / 60 s；`gSpares` 后台预分配上限 192 MiB（`gpu_spare=1`，8 个尺寸档 × 3 BO）；实测 98.6% GMEM（3281/11798 M）、mean 2.30 ms、max 15 ms、0 DeviceLost |
| DPU 三槽零拷贝 + TE | `MiniIOMobileFramebuffer.cpp`、`MiniFramebufferDpuScale.inc` | 三槽紧凑零拷贝（`dadascan_zc=1`、`zc_slots=3`）、`zc reaper` 线程优先级 92、TE 锁 VSync 相位。另注：该文件 141–144 行记录其“帧像素记录缓冲”在 640 MB 时长会话会被 jetsam 杀 SpringBoard、256 MB 才行（与 BO 池无关，但同样说明 12 GB 机上大块 wired 缓冲的风险） |
| QSEED3LITE | `kernel/iokit/Kernel/MiniFramebufferDpuScale.inc`（509 行，`vig0/vig1`、`FLIP_QSEED3_*` 0xa00 偏移） | haotian kernel-0068 已有同源实现（`QSEED_OFFSET 0xa00`），haotian 无需再取 |
| 逻辑/物理分辨率分离 | `hardware-bringup.md` | 逻辑 1290×2796、物理 1264×2780；对应 haotian 逻辑 1206×2622 → 物理 1440×3200 |
| EDR 稳定 | `userland/etc/preferences/com.apple.libEDR.plist` `MinEDRScalingFactorLimit=1.0` | 消除亮度跳变（haotian 可借鉴 plist 项，但需核对 iOS 26.6.2 键名） |
| 温度控制 | `hardware-bringup.md` | 超大核上限锁 `CEILING_MHZ_D1=3514 MHz` 抑制 4.09 GHz 瞬时过热（haotian 当前发热问题另因，**不照搬**阈值，只借鉴“分域上限可设”） |
| 基带鲁棒性 | `annibale_qrtr.c`、`annibale_modem.c`（Stage 58i） | QRTR server 表 128→256 + `QRTR_NEW_LOOKUP` 自动重查、GLINK RX `Z_NOWAIT`→`Z_WAITOK` 回退；haotian `kernel-0136..0139` 的 NAS rebind 可对照 |
| 已知负面问题（必须吸收） | `Documentation/known-issues.md` | ① 部分游戏（`czrxd`）移动抖动（98.6% GMEM 下仍有，疑与输入节拍/帧呈现有关）；② 横屏控制中心 Liquid Glass 采样为 `L(v, 1-u)` 90° 转置；③ 竖↔横开游戏过渡卡顿（旋转 + 首帧分配叠加）；④ 无双卡 DSDS/FaceID/NFC |

### 4.2 对 haotian 的结论

| 技术项 | 结论 | 说明 |
|---|---|---|
| Turnip/metal2vulkan 整栈 | **Reject** | 违反路线锁定（指导文档 §三-D.2）；且项目已归档 |
| 256-IB 动态分块提交 | **Adapt（Phase 4，独立开关）** | haotian `AnnibaleGPU.cpp` 的 `GPU_SUBMIT_BO_CMDS` 等数组为静态上限，照 pkr110 思路做动态化 + 分块；需在 `AnnibaleGPUSubmit.inc`（haotian 钉版）上实现并配宿主夹具 |
| BO 保留池 640 MiB / 备用池 192 MiB | **Prototype（不可照搬）** | haotian kernel-0109 已把 `GPU_KEPT_BYTES` 从 640 MiB 降到 256 MiB（原因：多进程 Metal 客户端各钉 640 MiB wired RAM）；pkr110 是 12 GB 机且走 m2v；必须做成按内存规格/水位动态决定 + 独立开关 + 可一键关闭 |
| 三槽零拷贝 + `zc reaper` 优先级 + TE 相位锁 | **Adapt（Phase 5）** | haotian 已有三槽 39 MiB⊂43 MiB ring 与 QSEED3LITE；缺的是 TE 相位/VSync 对齐与 `zc reaper` 调度；按 haotian DPU/DSI 重新接线 |
| EDR `MinEDRScalingFactorLimit` | **Prototype** | 先核 iOS 26.6.2 plist 键是否存在 |
| 大核频率上限抑制过热 | **Reject（数值）** | 与 haotian 的 `scmi-gov` 现状冲突，需先解 `th_trip=580` 锁 `cap=0`（Phase 5） |
| 归档仓 `vendor/` 整包 | **Reject** | 200 MB 级 vendored 依赖，不得入库 |

---

## 5. 参考 E：melvincarroz / `ios-hyper`（高优先级）

| 项 | 事实 |
|---|---|
| 仓库/HEAD | `https://github.com/melvincarroz/ios-hyper` / `main` / `5d14990`（2026-12-26，`Siri: iOS 27's Apple Intelligence look...`） |
| 目标 | 实体 Xiaomi 17 Pro Max（`POPSICLE`，SM8850，Adreno 840）**iOS 27**；展示身份 `iPhone 18 Pro Max (iPhone19,3)` |
| 来源 | README：`Built on Apple's open-source XNU kernel ...`；目录结构与 `tools/` 与 haotian 上游 `oosexgang/hakios-xnu-kernel` 同源（`components/ darwin/ drivers/ kernel/ tools/boards.py device.py boardfile.py ...`） |
| 设备包 | `arch/arm64/boot/dts/popsicle/{board.dts,soc.dtsi,README.md}`；`_template/` 说明每个键 |
| 扩展机制 | `tools/boards.py` 子命令 `list/show/status/check/features/gen/compare/new/convert`；`features` 与 `HAKIOS_HAS_*`（`board/board.h`）逐位对应；`gen` 同时产出 kernel `board_table.h`、loader `platforms.h`、userland `user_boards.h` |
| 与 haotian 上游的差异 | 对比 `tools/boards.py`：命令集与主要逻辑相同，仅文案/约束微调（如 `display-scan` 描述改“for a command-mode panel only”）；haotian 上游为同一套机制 |

### 对 haotian 的结论

| 技术项 | 结论 | 说明 |
|---|---|---|
| `board.dts`/`soc.dtsi` 分离 + 数据包管理 | **Keep（已具备）** | haotian 主仓根 `board.dts`/`soc.dtsi` 已是该格式；`check.yml` 用 `tools/device.py add` + `boards.py check/status/gen` 验证 |
| `tools/boards.py` 统一 Kernel/Loader/Userland Board Table | **Keep（已具备）** | 无需从 ios-hyper 引入；Phase 6 只在 `check.yml` 增加与本项目相关的额外校验（身份 Profile 一致性脚本） |
| Board Feature 检查 | **Keep（已具备）** | 上游 `boards.py features` 已存在；Phase 2 的 `board.dts` `features` 字串需与新增 Profile 检查对齐 |
| Host 与多设备模拟测试 | **Adapt（方法）** | 参考其 `tools/qemu*` 与 `workbench/` 的结构，补 haotian 自己的内存窗口/profile 宿主测试；不取代码 |
| SM8850/Adreno 840 驱动与参数 | **Reject** | SM8850 ≠ SM8750；一字节都不进 haotian |

---

## 6. 参考 F：UniXNU / `UniXNU-fuxi`（高优先级）

| 项 | 事实 |
|---|---|
| 仓库/HEAD | `https://github.com/UniXNU/UniXNU-fuxi` / `main` / `915ac94`（2026-12-26） |
| 目标 | 小米 13（`fuxi`，SM8550，Adreno 740）；**iOS 27.0.1 (24A446, V57AP)**；UniXNU 框架 |
| 关键配置（`board.toml`） | `[arch] page_size=16384`（**16 KiB CPU + 4 KiB GPU 混合**，对应 `ArmSmmu4K` 组件）；`components` 含 `NativeMetal`、`Adreno740`、`ShengUfs`、`RamBlock`、`AppleKeyStoreState`、`QcomDsiDcsDisplay` 等；`owned_memory_size="0x200000000"`、`owned_memory_excluded_ranges=64`、`owned_memory_outside_ranges=64`、`owned_memory_outside_reserved=["0xd0000000:0x70000"]`、`loader_inputs=true`、`packed_data_ramdisk=true`、`persistent_data=true` |
| 内核启动参数 | `vsync=120 vsync-fixed=1 dpu-scanout=2 dpu-ubwc=2 dpu-vblank=1 ca-triple-buffer=1 fb-gpu=1 fb-bgra=1 gpu-dcvs=1 cpufreq=4 vm_compression_limit=163840 ...` |
| 调频/温控 | `porting.toml`：SM8550 8 核 EPSS 三域 DVFS + L3/LPDDR5X BCM scaling + Edge 调度 + 24 MHz 虚拟时基；`FuxiAdc5Therm.h` 10 路 ADC5 热敏 + MiCode 限值；`drivers/NativeMetal` 为本仓子模块指针（空目录） |
| 补丁 | `patches/xnu/` 23 个 `fuxi-*.patch`（含 `fuxi-psci-idle.patch`、`fuxi-cpu-sched-ccidx.patch`、`fuxi-virtual-timebase-24m.patch`、`fuxi-edge-matrix.patch` 等）；`patches/darwinboot/01-entry-poc-clean.patch` |

### 对 haotian 的结论

| 技术项 | 结论 | 说明 |
|---|---|---|
| 16 KiB CPU + 4 KiB GPU 混合页表（`ArmSmmu4K`） | **Reject（不适用）** | haotian 内核是 4 KiB 页；GPU SMMU 早已 4 KiB 页表（`adreno8` pt 池）；不存在 16K 侧要拆 |
| NativeMetal（`gpu_backend=native`） | **Prototype（仅研究）** | A740 主线不覆盖 A830；且 haotian 已锁 AnnibaleMetal；仅将其 `NativeMetal` 的组件化拆分（AIR→NIR/IR3、PM4、计划层）作为长期研究参考 |
| EPSS 三域 DVFS + L3/DDR BCM | **Adapt（Phase 5 思路）** | haotian 现为 SCMI `cpucp-v2` 2 域（3532.8/4089.6 MHz）；BCM 用 RPMh（`apps_rsc`），与 SM8750 的 `RPMh BCM MC4/SH5` 不同；只能借“分域 + BCM 联动”的建模方式，寄存器/时钟域必须按 SM8750 取证 |
| 温控 ADC 热敏 + MiCode 限值 | **Prototype** | haotian 目前用 TSENS 4 路；可参考多热敏融合策略，不取 SM8550 限值 |
| DPU 9.0 VBlank/UBWC/Triple Buffer/`vsync-fixed` | **Adapt（Phase 5）** | haotian DPU 12.0 + 3 槽已具备部分；UBWC、TE/VBlank 细节按其参数化思路重做 |
| UniXNU 的 `owned_memory_*` 字段族 | **Adapt（Phase 3 对照）** | 说明 UniXNU 体系已经把“窗口内排除段/窗口外区间”做成数据（`owned_memory_excluded_ranges`/`outside_ranges`）；haotian 若要支持不连续 RAM 窗口，需在 loader 侧引入等价概念，但不要伪造 ADT |
| UniXNU 框架整体 | **Reject** | 同 Chiron |

---

## 7. 参考 G：UniXNU / `AdrenoMetal`（Legacy）与 `NativeMetal`

### 7.1 AdrenoMetal（Legacy）

| 项 | 事实 |
|---|---|
| 仓库/HEAD | `https://github.com/UniXNU/AdrenoMetal` / `main` / `a28c12e`（2026-12-18，`docs: mark AdrenoMetal deprecated in favor of NativeMetal ...`） |
| 自述 | “Deprecated / Legacy Fallback ... legacy `metal2vulkan` + Turnip bridge ... kept only as an opt-in fallback (`--gpu-backend m2v`) and historical reference.” 含 `bridge/patches/` 15 个运行时补丁（0001–0096） |
| 结论 | **Reject**：严格只用于历史演进参考（指导文档 §三-B.7），严禁作为迁移来源 |

### 7.2 NativeMetal（主线）

| 项 | 事实 |
|---|---|
| 仓库/HEAD | `https://github.com/UniXNU/NativeMetal` / `main` / `13fdbea`（2026-12-25，`revert: restore main to 349bfcf to isolate fuxi changes from UniXNU-sheng (#131)` ——最近一次是整体回退，仍在活跃震荡） |
| 自述 | “Mainline native **Metal -> Adreno 740/750** GPU driver for UniXNU on macOS 27 and iOS/iPadOS 27, with zero metal2vulkan, Vulkan/Turnip, or libLLVM dependency”；流水线 `objc/NativeAdrenoMetalV2` → `cpp/air-to-nir`（AIR 2.9→NIR→IR3 + atomic v3 磁盘缓存）→ `rust/metal-plan` → `cpp/pm4-a740` → `rust/backend-xnu-adreno` → `UniXNU/Adreno740`；能力：16K/4K 混合、Method 21 `SubmitManifestFlex`、UBWC 4.0 DPU scanout、120 Hz 异步调度、`rust_arm64e_pac.cpp` |
| A830 状态（K90 评估 `2026-12-25-unixnu-nativemetal.md` §5） | 主线遇非 740/750 芯片 ID 直接返回不支持；A830 三组移植（#93、#97、#104/#106/#107）都为 SM8750 平板的 macOS、均未合入；iOS 侧只有红米 K80（A750, iOS 26.6.2）实例且需 1923 行构建脚本；#97 自报拖窗 119.3–119.6 fps、天气 48.8 fps（同机 Turnip 20.6）；第三方数据相互矛盾（离屏 3D 快 3.2–8.5× vs 全屏模糊慢 15.8%，有 3 次 watchdog 恢复记录；另一报告双遍模糊 70 vs 404 fps） |
| 结论 | **Prototype（仅独立实验开关）**：不进默认主线、不替换 AnnibaleMetal；前置门槛=指导文档 §三-B.7 全部 10 项能力在 A830+iOS 26.6.2 真机验证。当前阶段投入产出比低，**Phase 4 不启动**，只在文档登记为观察项 |

---

## 8. 参考 H：UniXNU / `LLM-Docs` 与 `UniXNU`

| 项 | 事实 |
|---|---|
| `LLM-Docs` | `https://github.com/UniXNU/LLM-Docs` / `main` / `90f1a31`（2026-12-18，`docs: overhaul NativeMetal mainline docs, deprecate m2v, and document 16K/4K hybrid page tables and DPU 9.0`）；结构：`native-metal/{README,HYBRID_PAGE_TABLE_AND_DPU,MACOS_METAL_BUNDLE_CONTRACT,NATIVE_METAL_BRINGUP_REPORT_2026-11-30,SHENG_120FPS_ROADMAP,TODO_TRACKER,reviews/*}`、`reports/{SHENG_MC120_OPTIMIZATION_REPORT,TestTodo,2PRs_TodoList}`、`m2v/`（明确标注弃用）；`CONTRIBUTING.md` 规定 Draft 门禁、证据分级、负结果记录、脱敏检查 |
| `UniXNU` | `https://github.com/UniXNU/UniXNU` / `main` / `ccd2dc1`（2026-12-25）；`components.toml` 逐组件钉 `revision`（如 `ArmCpu@42c850d5`、`ArmDTPlatform@e8bd8d5d`）+ `hardware`/`os_abi`/`board_dependencies`/`source_files`/`runtime_identifiers`/`outputs`；`docs/{building,concepts,devices,drivers,guide,porting,reference,xnu}`；`reports/fork-coverage-20261117.md`；许可证 BSD-2-Clause-Patent |
| 结论 | **Adopt（工程规范层面）**：① 组件/上游版本锁定 + 每项记录 revision（haotian 已有 `upstream.lock`，可在文档补 `REFERENCE_PINS`）；② 验收报告与负结果入库（haotian 已有 `DECISIONS.md` + `RESEARCH_LOG.md`，沿用）；③ 浏览器不可见的“已证伪方案”需持续登记（haotian D-02/D-03 已有先例）；④ 按其文档结构对照补 haotian 的缺失说明（如 Driver Catalog 式表格）。**Reject**：其构建框架、组件仓库、native-metal 文档里的具体参数与数值 |

---

## 9. 统一技术决策表（供确认）

| # | 技术项 | 来源（仓@sha） | 结论 | 目标阶段 | 备注 |
|---|---|---|---|---|---|
| 1 | 4K 引导页表 20→40 页（18 GiB 映射） | Chiron@1c69fbd `patches/wave80-xnu/...4k-bootstrap-16g.patch` | **Adapt** | P3 | 默认关；先确认真机 RAM；需同步改 loader `MAX_MEM_SIZE` 与 `oem memmap` 验证 |
| 2 | KVA 预算（compressor≤4 GiB / zone VA / shared 5/8） | Chiron@1c69fbd `...12g-kva-budget.patch`；K90 已部分移植 | **Adapt** | P3 | haotian 已有 kernel-0109（zone 16 GiB/compressor 4 GiB/VMGO 0）；暂不把 16 改 12，不照搬 5/8 |
| 3 | 物理窗口上限与显式声明（`MAX_MEM_SIZE`、`WindowSize` 边界） | Chiron DarwinBoot；K90 `memsize=0x340000000`；Fuxi `owned_memory_*` | **Adapt** | P3 | 只加“可配置上限 + 边界校验 + 默认保守”，不改写 loader 架构 |
| 4 | `/chosen/darwinboot-memory-size` / `owned_memory_size` 字段 | Chiron/Fuxi | **Reject** | — | haotian 无 ADT；机制由 boot_args 表达 |
| 5 | 2 GiB GPU VRAM Pool（`xpool=2048`） | Chiron@1c69fbd | **Prototype** | P4/P5 | 独立开关；按 12/16 GB 实际水位与 `vm_stat` 数据决定 |
| 6 | BO 保留池 640 MiB + 备用池 192 MiB | PKR@523fd89 `AnnibaleGPUMemory.inc` | **Prototype** | P4 | 不可照搬；haotian 已降 256 MiB；须可一键关、可回退 |
| 7 | 256-IB 动态分块提交 | PKR@523fd89 `AnnibaleGPUSubmit.inc` | **Adapt** | P4 | 独立开关；在 haotian 钉版上实现 + 宿主夹具 |
| 8 | GPU 回收“等待失败后再扫一次 + `NO_RANGE` 诊断” | K90@bcc3590 `AnnibaleGPUMemory.inc` | **Adapt** | P4 | 纯内核；带 K90 宿主测试移植 |
| 9 | IR3/AIR 缓存 `0777/0666` 跨 UID 权限 + ramfs `msync` 落盘 | K90@bcc3590 `docs/analysis/2026-11-09-ir3-disk-cache.md` + Mesa 补丁 0015 | **Adapt** | P4 | 先核 haotian 缓存路径与权限；Cache Key 扩展按指导文档 §三-D.2 要求另做设计 |
| 10 | AnnibaleMetal 主线 + 私有 ABI 运行时探测 | K90@bcc3590 `tools/userland-driver/` | **Keep** | — | 继续钉版使用；不整体升级，逐项 backport |
| 11 | 三槽零拷贝 + TE 相位锁 + `zc reaper` 优先级 92 | PKR@523fd89 `MiniIOMobileFramebuffer.cpp` | **Adapt** | P5 | haotian 已有三槽/QSEED3LITE；补 TE/VSync 与线程优先级，需 haotian DPU 取证 |
| 12 | vsync 定时器 / DRR / AutoRefresh 单次触发保护 | Chiron@1c69fbd `NativeLegacyDisplay.cpp` | **Adapt** | P5 | 状态机与计数器可借；寄存器/时序按 haotian 重做 |
| 13 | 类 Android 用户态调度 `schedd` | Chiron@1c69fbd `userland/schedd/` | **Prototype** | P5 | 与 `scmi-gov` 互斥，默认关；先修 `scmi-gov` |
| 14 | Boot Turbo（开机高频 + 温度守卫） | Chiron@1c69fbd `XuanyuanCpuFreq.cpp` | **Adapt** | P5 | 借思路；阈值按 haotian TSENS 重新标定 |
| 15 | EPSS 三域 DVFS + L3/DDR BCM 建模 | Fuxi@915ac94 `porting.toml`、`patches/xnu/*` | **Adapt** | P5 | 仅建模方式；SM8550 参数与寄存器全部丢弃 |
| 16 | 16 KiB CPU + 4 KiB GPU 混合页表 | Fuxi@915ac94 `board.toml [arch] page_size=16384` | **Reject** | — | haotian 为 4 KiB 内核页 |
| 17 | Turnip/metal2vulkan 栈（AdrenoMetal legacy / 一加 pkr110） | AdrenoMetal@a28c12e；PKR@523fd89 | **Reject** | — | 路线锁定红线 |
| 18 | NativeMetal 替换 AnnibaleMetal | NativeMetal@13fdbea | **Prototype（不做）** | 观察 | 主线只支持 A740/A750；A830 未合入；无 10 项能力验证前不得替换 |
| 19 | NativeAdreno A830 内核驱动（Chiron） | Chiron@1c69fbd `package/adreno830/` | **Reject** | — | ABI v2 不兼容 |
| 20 | `boards.py` 设备包/Feature/统一板表 | ios-hyper@5d14990 / 上游 | **Keep（已具备）** | P2 | 只需新增 haotian 自己的 Profile 校验 |
| 21 | 组件/上游 revision 锁定与验收/负结果记录规范 | UniXNU@ccd2dc1；LLM-Docs@90f1a31 | **Adopt** | P1/P6 | 文档级，落在 3 份新文档 + 现有 6 份文档 |
| 22 | UniXNU 构建框架 / ios-hyper 整仓 | Chiron/Fuxi/UniXNU/ios-hyper | **Reject** | — | 换上游等于推倒重来 |
| 23 | K90 `xnuloader`（UEFI 应用 + 镜像装配） | xnu-k90-port@bcc3590 | **Reject** | — | 与 haotian OpenDuet→loader.efi 不同体系 |
| 24 | `GPU_KEPT_BYTES=256 MiB` + 60 s 保留窗口 | haotian kernel-0109 / K90 | **Keep** | — | 当前值合理；任何放大需数据支撑 |
| 25 | 显示分辨率分层（物理 1440×3200 / UI 1320×2868 / QSEED3LITE 缩放） | haotian 现有 + Chiron/PKR 逻辑-物理解耦经验 | **Adapt** | P2/P5 | 1320×2868 只用于身份与 UI 布局；面板输出保持 1440×3200 |

---

## 10. 参考仓锚点汇总

| 字母 | 仓库 | 审计 SHA | 日期 | 许可/备注 |
|---|---|---|---|---|
| A | Chiron525/ios-27.2-on-xiaomi15ultra | `1c69fbd` | 2026-12-25 | MIT（部分上游 SPDX） |
| B | iola1999/hackios-redmi-k90-annibale | `18cfc99`（子模块 kernel `bcc3590` / userland `4b1cd7d` / TrollStore `4e6559f`） | 2026-12-26 | MIT |
| C | iola1999/hackios-xnu-kernel (`k90-port`) | `bcc3590` | 2026-12-26 | APSL-2.0 |
| D | Fcaing/hakios-pkr110-ios26 | `523fd89`（归档；main 最新 `7bbf208` 不计入） | 2026-12-23 | 见其 NOTICE |
| E | melvincarroz/ios-hyper | `5d14990` | 2026-12-26 | 见其 NOTICE |
| F | UniXNU/UniXNU-fuxi | `915ac94` | 2026-12-26 | BSD-2-Clause-Patent |
| G1 | UniXNU/AdrenoMetal | `a28c12e` | 2026-12-18 | 已弃用 |
| G2 | UniXNU/NativeMetal | `13fdbea` | 2026-12-25 | BSD-2-Clause-Patent |
| H1 | UniXNU/LLM-Docs | `90f1a31` | 2026-12-18 | 文档 |
| H2 | UniXNU/UniXNU | `ccd2dc1` | 2026-12-25 | BSD-2-Clause-Patent |

---

## 11. Phase 2 落地状态（2026-12-26，分支 `port/iphone17promax`）

用户已确认 §9 的 25 项决策照此执行。Phase 2 只落地与「分层 Profile / 文档 / 身份硬编码收拢」直接相关的部分；Phase 3–6 项保持未实施。

| §9 # | 结论 | Phase 2 状态 | 落地位置 |
|---|---|---|---|
| 1–4 | Adapt/Reject（窗口上限、引导页表、KVA、ADT 字段） | **1/2 已实施（Phase 3，默认关）**：`kernel-0150` 引导页表 20→40 页、`kernel-0151` loader `memsize` 上限 18 GiB、打包器 `--mem-window 12gb\|16gb`；**3 已复核保持**（zone VA 16 GiB、compressor ≤4 GiB；5/8 仅备选，见 §12）；**4 继续 Reject**（不引入 `darwinboot-memory-size` / `owned_memory_size`） | §12；`IPHONE17PROMAX_MIGRATION_STATUS.md` §3；`HAOTIAN_BASELINE_AUDIT.md` §7 |
| 5、6、8、9 | Prototype/Adapt（BO 池、256-IB、GPU 回收重试、IR3 缓存） | **未实施**（Phase 4） | — |
| 10、24 | Keep（AnnibaleMetal 主线；`GPU_KEPT_BYTES=256 MiB`） | 维持；`scripts/build-annibale-metal.sh` 仍钉 `c8102945/3b33f375` | — |
| 11–15 | Adapt/Prototype（显示同步、调度、温控） | **未实施**（Phase 5） | — |
| 16–19、22、23 | Reject / Prototype（不做：混合页表、Turnip、NativeMetal 替换、NativeAdreno、UniXNU 框架、K90 xnuloader） | 维持 | — |
| 20 | Keep（`boards.py` 设备包 / 统一板表已具备） | 已确认；未引入 ios-hyper 代码；仅在门禁新增 `product_profile.py` 一致性检查 | `scripts/verify-build-gates.sh` §4d |
| 21 | Adopt（revision 锁定、审计与负结果记录规范） | 落地：六层 Profile 数据 + 三份审计文档 + `DECISIONS.md` D-28..D-34 | `product/`、根目录三份新文档 |
| 25 | Adapt（逻辑屏 / 真实面板分层） | 数据层落地：L1 逻辑屏（基线 1206×2622、目标 1320×2868）与 L5 真实面板 1440×3200 分列并校验“不相等”；缩放/触摸实测仍 `PENDING_DEVICE_TEST` | `product/iphone17promax.json`、`IPHONE17PROMAX_MIGRATION_STATUS.md` §2 |

补充事实：

- Phase 2 期间 `origin/main` 由 `35cee16` 前进到 `6d8ef39`（新增 `kernel-0140` SSC sensors/barometer、`kernel-0141` NFC，并改了 `mkxpc.c` 两处互不相关的行），本分支从 `6d8ef39` 派生。
- 本分支的 loader 补丁因此编号为 `kernel-0149`（不改写他人补丁编号，保持 D-15 的连续唯一）。
- 身份硬编码收拢实际多出第 5 处：`tools/mkxpc.c` 的 `V57.Default.plist`（`/System/Library/EventTimingProfiles/` 下的产品名），已一并纳入 `audio_tunings.event_timing_profile`。

---

## 12. Phase 3 落地状态（2026-12-26，分支 `port/iphone17promax`）

| 来源 | 参考机制 | 结论 | haotian 落地（不照搬数值） |
|---|---|---|---|
| K90 `xnuloader`（`memsize` 条目、`MAX_MEM_SIZE_LIMIT`、`min(free, max_mem)`） | payload 指定窗口上限，loader 对齐/截断 | **Adapt** | `kernel-0151`：`memsize`（32 MiB 对齐、截断 18 GiB）；默认仍 `MAX_MEM_SIZE 0x1F0000000`（K90 为 6 GiB / 14 GiB，未采用）；打包器 `--mem-window` 默认 off |
| Chiron Wave 80 `4k-bootstrap-16g` / K90 `pmap.h` 32 页 | 4 KiB 引导页表按窗口上限加页 | **Adapt** | `kernel-0150`：20 → 40 页（2 L1 + 每 GiB 2 张 L2）；18 GiB 需 38 页，K90 的 32 页只够 14 GiB；默认 7.75 GiB 不触达 |
| Chiron `12g-kva-budget`（zone VA 12 GiB、`vm_kern` 5/8） | 16 GiB 窗口下的 KVA 再分配 | **未采纳（备选）** | 静态估算 15 GiB 窗口下 shared ≈3.25 GiB > 3 GiB；保持 zone VA 16 GiB、不预设 5/8（需真机压力数据才另立开关） |
| Chiron `DarwinBoot` `owned_memory_size` / `darwinboot-memory-size`、K90 `memsize` 之外的 ADT 字段 | ADT 内存属性 | **Reject（维持）** | haotian 无 ADT；`memSize` 走 `boot_args`；不伪造 `hw.memsize` |
| K90/PKR110 BO 池、256-IB、IR3 缓存、Chiron DCVS/显示 | GPU / 显示 / 温控 | 留待 Phase 4–5 | 本阶段未动 |

真机验证（D-01..D-03）与主机回归清单见 `IPHONE17PROMAX_MIGRATION_STATUS.md` §3、`EVIDENCE_LEDGER.md` A-39。


### 12.1 Phase 4 落地状态（2026-12-26，A-40）

| 来源 | 参考机制 | 结论 | haotian 落地（不照搬数值） |
|---|---|---|---|
| K90@`bcc3590` `AnnibaleGPUMemory.inc` | `reclaimSpace()` 等待失败后再扫一次（finalRecheck）+ `adreno8_bo_report_final_no_range` 诊断 | **Adapt（已实施）** | `kernel-0152`：`BoardGPU.cpp` 的 `reclaimAddress()`（boot-arg `gpu_reclaim` 默认 1）释放所有客户端 kept + reap → 重试 → 等一个 pending fence ≤50 ms（放锁）→ 最终扫描一次 → 限频 `NO_RANGE` 行（`hakios_gpu_space` 状态）。未引入 K90 多环/多 fence 数组改动（haotian 无该代码路径） |
| PKR110@`523fd89` `AnnibaleGPUSubmit.inc`/`AnnibaleGPU.cpp` | 256-IB 上限 + 按 `nr_cmds` 动态分配地址/字数数组 | **Adapt（已实施，默认关）** | `kernel-0153`：boot-arg `gpu_ib256` 默认 0（保持 128 上限）；=1 时上限 256 + `IONew`/`IODelete`；复用 haotian 后端既有 `ADRENO8_HWCTX_MAX_IBS`=64 的 FIFO 分块与 8192-word ring，不引入任何 Turnip/m2v 代码 |
| K90 `3b33f375` Mesa 0015 + `c8102945` `annibalemetal_stitch.inc` | 跨 UID 缓存权限 0777/0666、Mach-O UUID 命名空间、GPU chip id / ABI / 驱动 feature bits 进入缓存键 | **Adapt（部分既有 + 已加固）** | Mesa 0015 权限/UUID/`renderer` 与 ramfs `msync` 在钉版已存在（不动，`build-annibale-metal.sh` step 2a 失败即停校验）；新增 `patches/annibale/0003`：AIR 键升级 `annibale-air-v3-chip-abi-features`（`-annibaleChipId` + bundle LC_UUID + `RW_AIR_CACHE_DRIVER_FEATURES` + 原有常量/描述符输入） |
| PKR110 `AnnibaleGPUMemory.inc` `gSpares`（8 尺寸×3、192 MiB、后台预分配）、640 MiB kept | BO 保留池 + 备用池 | **Prototype → 暂缓（保持 Keep）** | 评估后不启用：haotian 保持 `GPU_KEPT_BYTES` 256 MiB / 512 槽 / 60 s / `gpu_keep=1` 与内存压力 `trim_all`；12/16 GB 与 wired 数据未回测（D-01/D-08），重访条件见 `DECISIONS.md` D-44 |
| K90 版本 `c8102945/3b33f375` → `bcc3590/4b1cd7d` | 整仓升级 | **维持不整体升级** | 仍钉原版本 + `patches/annibale/0001..0003`；NativeMetal / `xpool=2048` 仅登记不启动 |
