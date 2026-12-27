# HAOTIAN_BASELINE_AUDIT — haotian-hakios 基线审计（Phase 1/2）

- 审计日期：2026-12-26（Asia/Shanghai）
- 审计对象：`https://github.com/soundmidsummer-cloud/haotian-hakios`
- 本分支：`port/iphone17promax`，自 `origin/main` = `6d8ef3914b75e45cf19227355cedb92eea63b0e1`（2026-12-26 15:01:55 +0800）派生；Phase 4 已并入 `origin/main` = `02ae7da`（含 `kernel-0142-dsds-dual-voice-clients`）
- **最近真机验收基线：`main` 的 `423ff4b`（`kernel-0142` / `H-172`）**（合入 main 后更新；审计时的最近基线为 `dfa4c21` / `kernel-0135` / H-171）；本分支 Phase 3/4 的改动未见真机验收记录
- 规则：真机 / Host / CI 状态区分来源。本文件中的“本机验证”均为审计者在 Windows + Git Bash 的静态/沙盒复跑；**没有**真机操作，也**没有**重新查询 GitHub Actions API（匿名配额耗尽，见 §1），CI 结论一律标注为“仓库文档记录，待复核”。

---

## 1. 环境自检结果

| 项 | 结果 | 影响 |
|---|---|---|
| 宿主 | Windows + Git Bash（MINGW64） | 不能构建 Darwin/arm64e；只能静态 / 补丁 / Host 测试 |
| git | 2.55.0.windows.3；仓库 `.gitattributes` 为 `* text=auto eol=lf`；本工作区已设 `core.autocrlf=false`、`core.eol=lf` | 新文件一律 LF + 无 BOM UTF-8；唯独上游快照 `uefi/repo/.../*.bat` 按其自身 `eol=crlf` 属性保持 CRLF（索引内仍是 LF） |
| 工具链 | Python 3.13.12、Node 22.23.4、PyYAML 6.0.4 可用；**无** clang/gcc/make/dtc/shellcheck/gh | XNU/UEFI/arm64e 编译交由 macOS CI；`shellcheck` 门禁本机不可跑 |
| adb/fastboot | `D:\platform-tools` 存在，本轮未使用 | 真机验证由机主执行 |
| 网络 | github.com / api.github.com 可达 | 克隆、dry-run 正常 |
| GitHub REST API | 审计与 Phase 2 期间均返回 `API rate limit exceeded`（共享出口 IP） | 本轮**未复核** Actions run 状态 |
| 推送能力 | 系统级 `credential.helper=manager` 生效；`git push --dry-run` 通过 | Phase 2 可推送本分支；`main` 未动 |
| 远端变化 | 审计期间 `origin/main` 由 `7f975ea` → `35cee16`（14:44）→ `6d8ef39`（15:01，标注为 `kernel-0140..0141 + userland`）；本分支以 `6d8ef39` 为基线 | 新提交占用了 `kernel-0140/0141` 两个编号，本分支的 loader 补丁顺延为 `kernel-0149` |

---

## 2. 远端仓库事实（截至分支派生时刻 `6d8ef39`）

| 项 | 事实 |
|---|---|
| 默认分支 | `main`（长期唯一分支）；`pr1..pr3` 为 2026-12-02 旧引用 |
| 提交总数 | 471（首提交 `bb782e8` 2026-12-02；`6d8ef39` 为第 471 个） |
| tag | 0 个 |
| 子模块 | 无 `.gitmodules` |
| 补丁计数（分支 HEAD） | 审计时为 `patches/` 共 149（`kernel-*.patch` 141 + `opencore-*.patch` 8）；合入 main `02ae7da` 与 Phase 3/4 后为 **154（`kernel-*.patch` 146 + `opencore-*.patch` 8）**：`kernel-0140..0142` 来自 main（SSC sensors、NFC、DSDS dual voice），本分支为 `kernel-0149`（loader 产品字符串 boot-arg）、`kernel-0150`（40 页引导页表）、`kernel-0151`（loader `memsize`）、`kernel-0152`（GPU 回收重试 + NO_RANGE）、`kernel-0153`（`gpu_ib256`）。非序列目录：`patches/annibale`(3)、`patches/gpu2`(4)、`patches/archived-experiments`(2)、`patches/legacy-haotian`(2)；`uefi/patches`(2) |
| CI 工作流 | `check.yml`、`kernel-macos.yml`、`pack-darwin26-macos.yml`、`cellular-dylib.yml`、`annibale-metal-macos.yml`、`gpu2-metal-macos.yml`；本分支已把 `'port/**'` 加入触发分支（详见 `IPHONE17PROMAX_MIGRATION_STATUS.md`） |
| 许可 | MIT + APSL-2.0（`NOTICE.md`） |

### 2.1 上游锁定（`upstream.lock`，D-18：不自动跟随上游）

| 组件 | 仓库 | ref | sha | 角色 |
|---|---|---|---|---|
| kernel | `oosexgang/hakios-xnu-kernel` | `common` | `f6255b626910bede2f147b91f763af359119fd9f`（2026-12-11） | main：XNU 12377 补丁 `0001..0007` + `kernel/overlay/` + `drivers/*` + `arch/arm64/boot`（XNULoader） |
| bootloader | `oosexgang/xnu-opencore` | `main` | `4a434f86b9c651ad4da0dcd67a363463f96af5a2`（2026-12-01） | OpenDuet / OpenCore |
| xnuloader | 同 kernel，`arch/arm64/boot` | — | 同上 | 不是独立仓库 |
| uefi | `oosexgang/xnu-uefi` | tag `v0.8.0` | `34f62f9b00028eab92c50f7224890354f31160e0` | 快照在仓内 `uefi/repo`（非 git 克隆） |
| reference.sm8750-sibling | `superboyyy/hakios-arm64e-dada` | `main` | `f1ae906fcc43ba8f763663257724ba938fb820ab` | 仅参考 |
| reference.sm8750-k90 | `iola1999/hackios-xnu-kernel` | `k90-port` | `aca2995634d41e904a43d13a478317468e32c2a4` | 仅参考（AnnibaleMetal 构建另钉 `c8102945`） |

### 2.2 上游代码结构要点（影响所有后续改法）

- 上游 `hakios-xnu-kernel` 自带 `kernel/patches/{0001..0007}-*.patch` + `series` + `kernel/overlay/`，由 `kernel/assemble.sh` 组装 Apple XNU 源码树。
- **haotian 的 `kernel-*.patch` 打在“上游仓库文件”上**：既改 `drivers/board/*.c`、`drivers/iokit/*.cpp`、`init/init.c`，也直接改上游 `kernel/patches/0001..0007`（nested patch）。
- 内核 `ARM64_BOARD_CONFIG_BCM2837`、**4 KiB 页**（`!ARM_LARGE_MEMORY`）：`pmap.h` 引导页表 `BOOTSTRAP_TABLE_SIZE = ARM_PGBYTES * 20`（覆盖 8 GiB，上游 `0002-platform-arm64.patch`）；loader `conventions.h` `MAX_MEM_SIZE = 0x1F0000000`（7.75 GiB）。
- 设备包：根 `board.dts` + `soc.dtsi` 经上游 `tools/boards.py` 的 `gen` 生成 kernel `board_table.h` / loader `platforms.h` / userland `user_boards.h`；内核按 `/chosen/darwin-board` 选行。
- 上游 `kernel/README.md` 写“plain arm64 (no pointer authentication)”，而 haotian `kernel-0037/0039` 改为 arm64e + 原生 PAC（`XNU_ARCH=arm64e`、`commpage` 补 `ISAR1.APA/ISAR2.APA3`）。

---

## 3. 本机可复现验证（沙盒 `.audit/sandbox/p2`：分支工作树副本 + 干净的上游 `f6255b62` / `4a434f86`）

| 验证 | 命令（沙盒内） | 结果 |
|---|---|---|
| 补丁序列顺序可应用 | `bash scripts/apply-patches.sh --check` | **PASS**：141 kernel（含 `kernel-0149`）+ 8 opencore 全部 `applies cleanly (sequential)` |
| 应用补丁（沙盒内） | `bash scripts/apply-patches.sh` | **PASS**（仅改写沙盒副本，不影响 `repos/upstream`） |
| 静态构建门禁 | `bash scripts/verify-build-gates.sh --static` | **PASS**（0 FAIL；含新增 §4d 产品 Profile 检查） |
| 打包自测 | `python scripts/pack_boot_payload.py --selftest` | PASS |
| 构建记录自测 | `python scripts/pack_record.py selftest` | PASS（30 passed, 0 failed） |
| 缓存归档自测 | `python scripts/cache_archive.py selftest` | PASS（22 passed, 0 failed） |
| 产品 Profile 自测 | `python scripts/product_profile.py selftest` | PASS（14 ok, 0 failed，合成 IDNT blob，不含 Apple 数据） |
| 补丁编号校验 | `python scripts/build_manifest.py --repo . --numbering` | PASS：`patch series ok: 149 patches` |
| 启动接口契约 | `python scripts/test-boot-interface.py --repo . --uefi-upstream uefi/repo` | 178/179 PASS；唯一 FAIL 为 `--uefi-upstream is a git checkout`（仓内 `uefi/repo` 是快照，环境限制） |
| YAML 解析 | PyYAML `safe_load` 六个 workflow | 全部通过（`check.yml` 的步骤名曾含未转义冒号，已修正） |
| bash 语法 | `bash -n scripts/{verify-build-gates,pack-darwin26-boot,export-haotian-cache}.sh` | 通过 |
| Python 语法 | `python -m py_compile scripts/product_profile.py` | 通过 |
| shellcheck / 真实编译 | 未运行 | 本机无 shellcheck / 无 macOS 工具链；由 CI 执行 |

> 结论：**分支上补丁栈 + 静态门禁 + Host 自测自洽**；这不等于真机可用，也不等于 CI 已绿。

---

## 4. 提交演进（`H-167` 及之后）

| 提交 | 日期 | 内容 | 证据状态（文档口径） |
|---|---|---|---|
| `864f2ff` | 12-25 | H-167 收口（含 `kernel-0126`） | 真机（H-167） |
| `1f83aaf` | 12-25 | `kernel-0129` ADSP GLINK / mic ring / IPA GSI doorbell | H-168 真机 |
| `07e8be4`、`85b0d93`、`b338c14`、`5a89b16`、`990ffe9` 等 | 12-25 | `kernel-0130` + 用户态：imagent XPC、全屏拨号/铃声、VoiceMemos、关于本机、双卡 | H-169 真机 |
| `375583d`、`9bc46a1` 等 | 12-25 | `kernel-0131`：真实 DMS 基带版本、MCC/MNC/IMS sysctl；截图存相册、关机 GUI | H-170 真机 |
| `1afd71e`、`828020c`、`e561312`、`d5297c0` | 12-25/26 | `kernel-0132..0134`：DSDS、双槽 IMS PDN、voice_audio 开关 | 部分真机（H-171 体系） |
| `dfa4c21` | 12-26 | `kernel-0135`：UIM/NAS DEACTIVATE 修复、`g_voice_audio_enable=0` 守卫、居中标签 | **最近真机验收基线（H-171）** |
| `2bc1b89` | 12-26 | `kernel-0136`：NAS `0x0045/0x004D` 解析、NAS rebind、禁用行 UI | 文档：待真机复测 |
| `b114f9c` | 12-26 | 新增 `docs/HANDOFF.md` | 文档 |
| `8438074` | 12-26 | SIM 开关按 plan 解析、SoundWire mic 设备 profile | 未见真机记录 |
| `6e3c441`、`928d7f8`、`7f975ea` | 12-26 | `kernel-0137..0139`：VCPM 双侧图仍挂 `voice_audio` 守卫、mic headroom、远讲参考分支 | 未见真机记录 |
| `35cee16` | 12-26 14:44 | 移植 NX789J `audiomxd` XPC stub、xpc-sink 调参、状态栏信号格 | 未见真机记录 |
| `6d8ef39` | 12-26 15:01 | `kernel-0140`（SSC→IOHID26 sensors/barometer）、`kernel-0141`（ST21NFC NFC）、GNSS locationd/gpsd/XTRA、`tools/nfc_bridge.c` | 未见真机记录 |

> 关键事实：**最新 `main`（`6d8ef39`）≠ 最近验收基线（`dfa4c21`）**；`dfa4c21..6d8ef39` 共 8 个提交未见于真机验收记录。本分支的所有真机相关判断仍以 `dfa4c21` 为基线，新增内容一律 `PENDING_DEVICE_TEST`。

---

## 5. 子系统状态分类

图例：`R` 仓库文档记录的真机实测；`CI` 仅文档记录的 CI 通过（本轮未复核）；`H` 本分支 Host/静态验证；`I` 已实现未见真机；`A` 已知异常/待复测；`P` `PENDING_DEVICE_TEST`。

| 子系统 | 代表实现（文件/补丁） | 最高状态 | 说明 / 缺口 |
|---|---|---|---|
| 启动链 OpenDuet→XNULoader→XNU | `opencore-0001..0008`；`uefi/patches/0001..0002`；`boot/xnuloader`；`boot/uefi-loader` | R + H | H-153..H-157 真机链路；`acoustic-id 8023`；UFS handoff 必带 |
| XNU 内核 / VM / PAC | `kernel-0001..0141`；`kernel-0037`(arm64e PAC)、`0039`(commpage ISAR2)、`0109`(KVA/VMGO/GPU_KEPT) | R | 8 核 SMP、PAC；4 KiB 页 |
| Darwin 用户态 / 注入 | `tools/{mkxpc.c,inject_*.m,inject_*.c,nfc_bridge.c}`；`scripts/pack-darwin26-boot.sh` | R / CI | `mkxpc` 与 `inject_calls.m` 已改为读产品 Profile 生成头文件（本分支）；`6d8ef39` 的传感器/GNSS/NFC 用户态未见真机 |
| 内存（物理窗口 / KVA / IOSurface / 显存池） | upstream `arch/arm64/boot/src/{window.c,conventions.h,run.c}`；`kernel-0086/0109`；`BoardGPU.cpp` | R（旧日志）+ I | `memory 7935 MB`；`MiniIOSurface OOM` 由 `kernel-0109` 缓解；根因见 §7 |
| GPU 内核驱动 | `drivers/board/{adreno_gen8.c,adreno.c,gen8_regs.h}`；`kernel-0009..0016,0038..0041,0077,0080..0087` | R | GMU/HFI/DCVS、PAS13 zap、HWSCHED RB0/RB1、CB3、CB0 SMMU |
| GPU/Metal 用户态（AnnibaleGPU/AnnibaleMetal/HakiosGPU） | `drivers/iokit/{BoardGPU.cpp,MiniIOSurface.cpp,MiniIOMobileFramebuffer.cpp}`；`scripts/build-annibale-metal.sh`（K90 `c8102945/3b33f375` + Mesa 26.2.5 + `patches/annibale/0001..0002`） | R | Metal 2 桌面 60 FPS（H-168/H-170）；`GPU_KEPT_BYTES=256MiB` |
| gpu2（metal2vulkan/NativeMetal 试验） | `patches/gpu2/0001..0004`；`scripts/build-gpu2-metal.sh` | I | 实验开关，非默认 |
| 显示 / DPU | `MiniIOMobileFramebuffer.cpp` + `kernel-0068`(DPU flip/QSEED3LITE/3-slot ring 39 MiB ⊂ 43 MiB splash)、`kernel-0084` | R | 面板 1440×3200；UI 画布 1206×2622（当前基线）；当前 60 FPS 节奏，**120 Hz / TE / DRR 未实现** |
| 触控 / 按键 | `synaptics.c`、`buttons.c`、`rtc.c`（SPMI v7） | R | H-112/H-115..H-117、H-170 |
| 声音 / 震动 | `cs35l43.c`、`audio_sm8750.c`、`adsp_sm8750.c`、`mic_sm8750.c`、CS40L26 | R | 双扬、录音、震动、铃声；**通话双向语音缺**（`voice_audio` 守卫关闭） |
| Wi-Fi / BT | `wifi_sm8750.c`、ath12k；`bt_uart.c`(WCN7861 8 Mbps) | R | 2.4/5 GHz；WCN7861 `BoardBluetooth` |
| 蜂窝 / 基带 | `modem_sm8750.c`、`nas.c`、`uim*`、`ims*`、`wms`、`ipa.c`、`qrtr`、`rmtfs` | R + I | DSDS、5G 上网、短信、10010、真实基带版本；`kernel-0136..0139` 待复测；**通话无语音** |
| 传感器 / 电池 / 电源 | `ssc.c`、`bq27z561`、`thermal.c`、`scmi_perf.c`、`cpufreq.c`；`kernel-0140`（SSC→IOHID26 / barometer） | R + A + I | ALS/亮度/电量/温控；**空载 CPU0/1 ~70% busy、timer trapped 51k–95k/s、`th_trip=580/th_clear=500` 锁 `cap=0` → 发烫（A）**；`kernel-0140` 未见真机 |
| NFC | `tools/nfc_bridge.c`、`kernel-0141` | I | 最新 main 合入，未见真机记录 |
| UFS / APFS | `ufs.c`、上游 `fs/apfs`、`kernel-0042..0044,0107` | R | 只读 `darwin2` + RAM `/private/var`；QTEE/`qteels` |
| 身份 / 产品 Profile | `product/iphone17promax.json`、`scripts/product_profile.py`、`tools/hakios_product_profile.h`、`kernel-0149` | H（新） | Phase 2 建立六层 Profile；`active` 仍为 `iphone16pro`（1206×2622 / D93 体系），目标 `iphone17promax` 待 IDNT 与系统卷目录名后切换 |
| CI | 6 个 workflow | 文档：绿 | 文档记录 `dfa4c21` 的 `check`/`cellular-dylib`/`kernel` 6/6 绿；`2bc1b89` 之后未复核；本分支结果待本轮推送后由 Actions 产生 |

---

## 6. 文档/元数据不一致清单及处理

| # | 位置 | 问题 | 本轮处理 |
|---|---|---|---|
| B-1 | GitHub 仓库 About | 仍写 `... Nothing boots yet ...`，与 README 实测严重矛盾 | **未改**（需网页/API 权限；请仓库所有者更新 About） |
| B-2 | `README.md` / `docs/HANDOFF.md` / `PORT_STATUS.md` | 基线写 `dfa4c21`，而 `main` 已到 `6d8ef39`，未区分“最新 main / 最近验收基线” | **已修**：各文档显式写两行口径（见本文件、`README.md`、`PORT_STATUS.md` 顶部、`IPHONE17PROMAX_MIGRATION_STATUS.md`）；`HANDOFF.md` 顶部加注 |
| B-3 | `docs/HANDOFF.md` | 写 “142/143 patches”，无口径 | **已注**：`HANDOFF.md` 顶部注明当时口径与当前计数（141 kernel + 8 opencore = 149） |
| B-4 | `scripts/{pack-darwin26-boot,export-haotian-cache}.sh`、`scripts/pack_record.py` | 帮助文案写 `V57AP IDNT blob`，与当前实际身份（`t8140/d93ap`）不符 | **已修**：改为中性「目标产品自己的 IDNT blob」 |
| B-5 | `PORT_STATUS.md` 头部 | “最后更新 2026-12-20”与正文至 H-171 不符 | **已加**顶部 `port/iphone17promax` 分支说明与计数口径（不改历史节） |
| B-6 | 上游 `kernel/README.md` | 写 “plain arm64 (no pointer authentication)”；haotian 实际 arm64e+PAC | 本文件与 `HARDWARE_MATRIX.md` 显式声明差异（不改上游） |
| B-7 | `tools/mkxpc.c` | `AID8023`、`V57`、`AID8016`、`D93`、`V57.Default.plist` 多套命名硬编码 | **已收拢**：全部改由 `product/iphone17promax.json` → `tools/hakios_product_profile.h` 的宏提供（行为与当前基线逐字节等价） |

---

## 7. 内存现状：从源码读出的链（静态，未上机）

```
物理 DRAM（文档口径 16 GB：docs/HARDWARE_PROFILE.md §4 MemTotal 14.76 GiB、ddr_size 0x10；
           但 Darwin 侧 hw.memsize 尚未读取，规格参数化在 product profile 之外，标 PENDING_DEVICE_TEST）
  └─ UEFI memory map（OpenDuet；loader "oem memmap" 可打印）
       └─ 上游 loader: arch/arm64/boot/src/window.c choose_window()
            - 取最大 EfiConventionalMemory 连续块，BASE_ALIGN = 32 MiB 对齐，避开 PAYLOAD_BASE 0xB9000000..0xBD000000（64 MiB）
            - 上限 MAX_MEM_SIZE = 0x1F0000000（7.75 GiB；conventions.h:18，注释 "the kernel's bootstrap page tables cover 8"）
            - Phase 3 新增可选上限 MAX_MEM_SIZE_LIMIT = 0x480000000（18 GiB；kernel-0151 的 payload "memsize" 条目），
              配套引导页表 20→40 页（kernel-0150；2 L1 + 每 GiB 2 张 L2，18 GiB 用 38 页）
            - win_size = min(最大空闲块, MAX_MEM_SIZE)；另保留 LOW_DMA_SIZE = 128 MiB（<4 GiB 设备 DMA）
       └─ run.c:  boot_args.memSize = memSizeActual = win_size - PANIC_LOG_RESERVE(1 MiB)
            → 0x1F0000000 - 0x100000 = 0x1EF00000 = 7935 MiB
            → 日志 `memory 7935 MB` 的来源（不是总 RAM，不是可用 RAM）
       └─ XNU（4 KiB 页）：pmap.h BOOTSTRAP_TABLE_SIZE = ARM_PGBYTES * 20（覆盖 8 GiB）
            + kernel-0109（套用 K90）：ZONE_MAP_VA_SIZE 24→16 GiB、compressor ≤4 GiB、
              vm_pageout 用 sane_size、VMGO_MAX_KDATA_SIZE=0、vm_kern 共享数据区约 5.4 GB
            + BoardGPU GPU_KEPT_BYTES 640→256 MiB
       └─ MiniIOSurface：kmem_alloc(KMA_DATA_SHARED) 分配后备存储
            OOM `no memory for ... (19 surfaces, 78 MB in use)` 属于 KMA_DATA_SHARED 虚拟地址区被
            VMGO 守卫块/碎片耗尽（VA 耗尽，不是物理 RAM 用尽）；kernel-0109 已按 K90 方案处理
```

**结论**：内存治理有两个独立问题——
1. **物理窗口上限**（`memory 7935 MB`）：受 `MAX_MEM_SIZE` 7.75 GiB 与 8 GiB 引导页表上限约束，10 GiB+ 物理 RAM 闲置；Phase 3 已实现独立扩窗开关（`kernel-0150` 引导页表 20→40 页、`kernel-0151` payload `memsize` 上限 18 GiB、打包器 `--mem-window 12gb|16gb`，默认 off 仍为 7.75 GiB），细节与两档参数、KVA 静态估算见 `IPHONE17PROMAX_MIGRATION_STATUS.md` §3。
2. **内核 VA 碎片/OOM**：`KMA_DATA_SHARED` 被 VMGO 切碎；`kernel-0109` 已缓解，Phase 3 未改其 KVA 值（zone VA 16 GiB、compressor ≤4 GiB），需真机确认是否归零（D-02）。

> 红线：`MAX_MEM_SIZE` / 引导页表 / KVA / `memSize` 的调整必须以真机 `hw.memsize`、`oem memmap` 与物理 RAM 规格确认为前提（Xiaomi 15 Pro 有 12 GB / 16 GB 两档；本分支按“先参数化、等真机读数再定默认值”处理）。`owned_memory_size` / `darwinboot-memory-size` 属 UniXNU/ADT 体系，haotian 不引入。
