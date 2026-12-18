# A-13.8 — 按 K90 仓库移植着色器缓存自举链路（haotian / Xiaomi 15 Pro，无 K90 设备）

> 轮次：**A-13.8（a12.8/B 续作）**｜分支 `haotian/phase1-shell-bringup`｜代码提交 `9a78a98` + 修正 `18e0af5`；工作流默认 run 更新 `65e2c9e`。
> **口径**：CI 编译 PASS ≠ 真机 PASS；本环境无 `adb`/`fastboot` 设备，未上机，**未新增任何 `H-*`，下一条真机编号仍为 H-147**。
> 本文说明"不用 K90 设备、按 K90 仓库的机制给小米 15 Pro 移植着色器缓存"实际能落地什么、缺什么、以及怎么用。

## 1. 先说结论：K90 仓库里到底有什么

对 K90 锁定仓库（`iola1999/hackios-xnu-kernel@c8102945` 的 `k90-port` 分支、`iola1999/hackios-xnu-userland@3b33f37`）与 haotian 现有栈逐项核对：

| 项 | K90 仓库 | haotian 现状（本轮之前） |
|---|---|---|
| AnnibaleMetal 缓存代码 | `annibalemetal_prewarm.inc`（HARVEST/PREWARM）、`annibalemetal_stitch.inc`（AIR）、`annibalemetal_pipecache.inc`、`air_metal_nircache.inc` | **已移植**：`scripts/build-annibale-metal.sh` 按 K90 pin 编译 `AnnibaleMetal.bundle` + `libannibaleair.dylib`；Mesa `-Dshader-cache=enabled` + `0015-ir3-disk-cache-darwin-uuid.patch`；a12.8 已加四个缓存目录与 `var.skel` 种子通道 |
| 缓存产生方式 | **运行期在设备上产生**（SpringBoard/backboardd/iconservicesagent 建管线时写入 `/private/var/db/annibale-*`）；仓库、Release 包（v0.3.3/v0.3.4 已查）**都不含缓存文件** | 同左，haotian 自己也能产生 |
| 跨开机保留 | `/private/var` 是 **`darwin_var` 上的持久 APFS 数据卷**（K90 `init_mount.inc:279-309` 挂 `/dev/disk1s2` rw；内核 `annibale_ufs.c` 原生写 `darwin_var`） | `/private/var` 是**每次开机新建的 RAM fs**；UFS 栈严格只读（D-13/D-20），旧 `var_store` 持久化需要 `ufs_write=1` + `board.dts storage { }`，haotian `board.dts` 无 `storage { }` |
| 导出给主机的通道 | loader 自己有 USB 设备栈（K90 的 UEFI 来自 U-Boot/原厂 USB DXE）；`kern.annibale.outbox` 写内核连续内存，loader 收尾 `oem recording`/`get_staged`（另有 `oem sound` 同槽）取回 | 内核**已有等价出站槽**：`/dev/hakios-out`（boot-arg `out_mb=N`，`drivers/board/audio.c` 的 `out_init/out_write`）写一块连续内存并挂到 `loader_sound[3]`；loader 已支持收尾 `oem sound` + `get_staged`。**但 OpenDuet（`upstream/bootloader@4a434f86`）没有 USB 栈**（H-48/H-62/H-64、D-02），loader 无法从宿主机收命令 |

也就是说：**"按 K90 仓库移植" 的缓存产生端早已就位，真正缺的是 K90 的"持久 `/private/var` 或 USB 出站通道"二者之一。** 本轮把零闪存路线（出站取回）按 K90 的 outbox 机制在 haotian 上做齐，并把通道现状写成可判定事实。

## 2. 本轮移植的零闪存链路（K90 outbox → haotian `/dev/hakios-out`）

```
haotian 一次 RAM 启动（--metal 2 AnnibaleMetal + libannibaleair）
  SpringBoard/backboardd/... 建管线 → 写 /private/var/db/annibale-{pipeharvest,aircache,ir3cache,nircache}
  /etc/rc 首行 "/hakios/bin/cache_dump SECS &"（后台，init 在 exec launchd 前 fork）
  cache_dump 等 SECS 秒 → 把四个目录流式写入 /dev/hakios-out（out_mb= 指定缓冲）
  内核在 loader_return_after=SECS 到点回到 loader；run.c 把 loader_sound 记为 sound_data
  loader: fastboot oem sound → fastboot get_staged cache.outbox（RWOUT001 + HTCACHE1 流）
  主机 scripts/export-haotian-cache.sh:
      cache_archive.py unpack → collect-annibale-cache.sh → work/haotian-shader-cache
  下次打包 pack-darwin26-boot.sh --shader-cache-dir work/haotian-shader-cache
      → var.skel d/f 行把缓存随镜像带入，每次开机复制进 RAM /private/var/db（a12.8 既有机制）
```

与 K90 的对应关系：

| K90 | haotian（本轮新增/复用） |
|---|---|
| 内核 `kern.annibale.outbox` sysctl（`annibale_threads.c:428-513`，写 `loader_recording`） | 复用上游 `drivers/board/audio.c` **`/dev/hakios-out`**（`out_mb=N`，写 `loader_sound`；上限 256 MB；与 `rec_sound` 互斥）——不新增内核驱动 |
| `annsh`/`outbox` 工具把文件写进 sysctl | **`tools/cache_dump.c`**（libmini 静态 arm64，直接写 `/dev/hakios-out`，按 64 KiB 分块，HTCACHE1 流） |
| 主机 `k90auto` `run-auto.py` + `oem stop`/`oem recording`/`get_staged` | **`scripts/export-haotian-cache.sh`**：`pack --cache-export/--emit-run-files` → `fastboot boot resident.img` → `stage run.payload` → `oem run` → 轮询 `getvar result` → `oem sound`/`get_staged` → `oem log` → `reboot` |

### 2.1 关键文件

- `tools/cache_dump.c`：`cache_dump [SECS]`（1..3600，默认 1 个参数由 rc 传入）。等待后打开 `/dev/hakios-out`，按顺序遍历 `annibale-pipeharvest`、`annibale-aircache`、`annibale-ir3cache`、`annibale-nircache`（相对 `/private/var/db/`），只发普通文件（`lstat` 判型，跳过符号链接与点文件，深度 ≤8）。输出（小端）：`HTCACHE1` + 循环 `{u16 path_len; u32 data_len; path; data}` + 终止符 `u16 0; u32 0`。设备自己在前面有 8 字节 `RWOUT001`。
  - 写失败/短读：打印 `cache_dump: FAIL ...` 并退出 3；打开失败退出 2；用法错误退出 4；成功打印 `cache_dump: PASS N files, M bytes written to /dev/hakios-out`。
- `scripts/cache_archive.py`：`verify` / `unpack` / `selftest`。严格校验：可带/不带 `RWOUT001` 前缀、`HTCACHE1` 魔数、路径不得绝对/`..`/反斜杠/NUL、顶层只能是四个 `annibale-*` 目录、重复路径拒绝、数据截断拒绝、终止符后不得有多余字节、上限 200k 项 / 256 MiB 单文件 / 512 MiB 总数据。`selftest` 22 项（正例 + 22 种坏流）。
- `scripts/pack-darwin26-boot.sh` 新增：
  - 必需产物加 `darwin26-arm64e/cache_dump` 并复制到镜像 `/hakios/bin/cache_dump`（始终，类似 `haptic_check`）；
  - `--cache-export SECS`：`/etc/rc` 首行写 `/hakios/bin/cache_dump SECS &`（仍在下一行 `exec /hakios/bin/mkxpc` 或 `/sbin/launchd.darwin`；与 `--rc-cmd` 互斥），cmdline 追加 `out_mb=N`（`--outbox-mb`，默认 64，范围 1..256；`--extra-args` 已含 `out_mb=` 时不重复）；
  - `--emit-run-files DIR` + `--run-secs N`：额外写 `DIR/resident.img`（只含 `loader.efi` + `usb=1` 的 XNUP，供 `fastboot boot` 起来驻留 loader）与 `DIR/run.payload`（不含 loader 的 kernel+ramdisk(+identity) XNUP，cmdline 追加 `loader_return_after=N`，N > `--cache-export` 秒）、`DIR/run.cmdline`；
  - `pack_args` 记录 `cache_export_secs`、`outbox_mb`、`run_secs`。
- `scripts/export-haotian-cache.sh`：主机编排。支持 `--prepare-only`（只产出镜像/运行文件，不碰设备）、`--serial`、`--dump-secs`（默认 90）、`--run-secs`（默认 dump+60）、`--outbox-mb`（默认 64）、`--work-dir`、`--collect-out`（默认 `work/haotian-shader-cache`，非空则拒绝，不删用户目录）。
- CI：`kernel-macos.yml` 在 macOS 上编译并 ad-hoc 签名 `darwin26-arm64e/cache_dump`（与 mkxpc/init 同款 libmini 静态 arm64 构建）；`check.yml` 增加 `cache_archive.py selftest`；`verify-build-gates.sh` 静态/`--built` 断言 `cache_dump` 产物、字符串、脚本与门禁；`pack-darwin26-macos.yml` 默认 `kernel_run_id` 更新到含 `cache_dump` 的 run。

### 2.2 为什么只覆盖 `--metal 2`（AnnibaleMetal）

四个 `annibale-*` 缓存目录由 **AnnibaleMetal + libannibaleair（Mesa Freedreno）** 写入/读取。`--metal 1`（HakiosMetal）+ `gpu2-metal` 是另一套用户态 Metal 栈（A-01 视频里的 `metal=1` + `gpu2-metal` heap OOM 即该栈）；**`--metal 1` 不会产生也不会使用这些 Annibale 缓存**。要验证本链路，导出启动必须用 `--metal 2`（需 `--annibale-dir`/`--fw-dir`，H-85/H-84 门禁）。

## 3. 怎么用（有 USB loader 通道时）

```bash
# 1) 打包导出启动（不动设备）：
bash scripts/export-haotian-cache.sh \
  --artifact-dir <kernel artifact> --fw-dir <fw dir> \
  --annibale-dir <annibale artifact> [--identity <idnt>] \
  --metal 2 --dump-secs 90 --run-secs 150 --outbox-mb 64 \
  --prepare-only

# 2) 完整流程（resident loader 能应答 fastboot 的 UEFI/loader 上）：
bash scripts/export-haotian-cache.sh --artifact-dir ... --fw-dir ... --annibale-dir ... --metal 2
#    成功结尾：READY: caches collected into work/haotian-shader-cache

# 3) 用采集到的缓存重新打包（每次开机由 var.skel f 行复制进 RAM /private/var）：
bash scripts/pack-darwin26-boot.sh --no-sync --artifact-dir ... --fw-dir ... --annibale-dir ... \
  --metal 2 --shader-cache-dir work/haotian-shader-cache --out work/darwin26/boot-a13-cache.img
bash scripts/verify-build-gates.sh --pack work/darwin26
```

导出启动的 `run.log` 中可核对：`hakios-out: /dev/hakios-out takes N MB for the bench`、`cache_dump: waiting S s ...`、`cache_dump: PASS N files, M bytes written to /dev/hakios-out`、`the kernel left a sound recording: K bytes at ...`。
限制：`out_mb` 最大 256 MB；单次 `cache_dump`；归档超限时设备端按 ENOSPC 报 FAIL（重试可调大 `--outbox-mb`）；`--cache-export` 启动不做正常桌面使用，仅用于导出。

## 4. **当前真正卡住的环节（必须明确）**

> **A-14 更新（2026-12-18）**：本节记录的阻塞已由 `patches/opencore-0008-opendu-usb-device-stack.patch` 解决——OpenDuet 现自带 USB2 设备模式栈（SPMI v7 → PMIH010x eUSB2 中继器 → M31 eUSB2 PHY → DWC3 High-Speed → `HAKIOS_USB_DEVICE_GUID` 协议），已编译、主机自测与 CI 通过，**未上机**（详见 [`docs/USB_DEVICE_STACK.md`](USB_DEVICE_STACK.md)）。下方文字保留为 A-13.8 的原始记录；路径 A/B 继续作为备选。

`export-haotian-cache.sh` 的第 2 步（`fastboot boot resident.img` 后等 `fastboot getvar board`）依赖 **驻留 loader 在 USB 上应答 fastboot 协议**。haotian 当前 boot 链是 `OpenDuet`（`upstream/bootloader@4a434f86`）：OpenDuet 只实现内存/GOP/文本/时钟/变量等极简 UEFI 服务，**没有 USB 设备栈**（README 与 `OpenDuet.c`；H-48、H-62、H-64 真机实测 loader 的 `locate_protocol` 拿不到 USB；D-02 已停掉 OpenDuet 内重写 DWC3+PMIC eUSB2 中继器+PHY 的方案）。K90 的 outbox 取回能工作，是因为 K90 的 loader 运行在自带 USB DXE 的 UEFI（U-Boot/原厂）上。

所以在当前 haotian OpenDuet 栈上：

- 第 1/3/4 步（打包导出启动、解包/收集/回填镜像的打包门禁）**已实现并通过 CI + 本地 mock/夹具验证**；
- 第 2 步 **`cache_dump` 确实能在真机上跑并把缓存写进 `/dev/hakios-out`**（代码/构建已具备，但**未上机验证**；`/dev/hakios-out` 与 `loader_sound` 是上游既有路径，未经本链路真机测试），而 **主机取回这一步在当前 OpenDuet 下无法完成**。

### 4.1 两条可选的打通路径（都涉及既有决策，本轮未擅自越界）

- **路径 A（不写闪存，推荐）**：把 haotian 的引导换成/补上带 USB DXE 的 UEFI，沿用本文链路取回一次缓存后回填镜像。D-02 已记录方向：本地（不进公开库）使用 `iola1999/hackios-mu-silicium`（`PakalaPkg`）加载手机自身 `uefi.img` 的原厂 USB DXE。这是 K90 仓库体系里的做法；工作量和风险主要在 UEFI 适配，不在缓存代码。
- **路径 B（K90 的另一半做法：持久 `/private/var`）**：K90 最新仓库已不用出站，而是直接让 `/private/var` 挂在持久 `darwin_var` APFS 上。haotian 要这样做需开放对自有数据分区的写入：上游已有 `ufs_write=1` + `var_store`/`var_apfs` 代码，但需要 `board.dts` 的 `storage { }`（GPT 类型/唯一 GUID、起止块、LUN、可写窗口）与手机真实分区表匹配，并明确解除 D-13/D-20 的"零闪存写入"红线。**在得到你明确授权和分区表数据之前不启用任何 flash 写命令。**
- 零闪存且不改 UEFI 的选项只剩"屏幕/摄像头传数据"，带宽和可靠性都不适合 MB 级缓存，不作为方案。

## 5. 本轮验证记录（无真机、无 H-*）

| 项 | 结果 |
|---|---|
| `cache_archive.py selftest` | **22 passed, 0 failed**（含 22 种畸形流拒绝） |
| `verify-build-gates.sh --static` | **PASS**（新增 `cache_dump`/`--cache-export`/`--emit-run-files`/`/hakios/bin/cache_dump`/`out_mb=`/导出脚本/归档脚本断言） |
| `pack_record.py selftest` | **30 passed, 0 failed**（既有） |
| `check` CI | run `50229892631`（`9a78a98`）success；`18e0af5` 的 `50230612349` success；`65e2c9e` 的 `50231712027` success（shellcheck 通过） |
| `kernel` CI | 首次 run `50229892695`（`9a78a98`）在 step 13 **失败**：`tools/cache_dump.c:247: error: conflicting types for 'main'`（libmini 原型为 `main(argc, argv, envp)`）；修正 `18e0af5` 后 run **`50230612340` success**，artifact **`17197253809`**（8,473,289 B），manifest sha256 `2a397ec25c6c65bab278a2acad37df8c0f039ea5f8e38af7a64115cbd2e2debc`，head `18e0af5f` clean，kernel `65f1e9d0…`（22,197,120 B），`darwin26-arm64e/cache_dump` **`5dc7537d4df49eb90c47562f810cc6d30aef0cd36ed2d8a7bd4c0b8664c9a355`**（53,824 B，arm64 Mach-O，含 `/dev/hakios-out`、`HTCACHE1`、四个 `annibale-*` 目录名）；本机对下载的 `work/tmp/art8` 实跑 `--built` **PASS** |
| `pack-darwin26-macos` CI | 首次 push run `50229892819`（`9a78a98`）因默认 `kernel_run_id` 仍指旧 run 失败（预期）；默认改为 `50230612340` 后 run **`50231711937`**（`65e2c9e`）**success**，provenance artifact `17197693923`：`boot.img` 20,037,632 B sha256 `57fc8a835f805755fb2a20f92624a52b306321c5011cbea84163cadcdb48d9ff`，kernel `65f1e9d0…`，4 固件哈希一致，`pack_args.cache_export_secs=0`、`outbox_mb=64`、`run_secs=180`（默认打包不受影响） |
| 本地真实 artifact 夹具打包+导出 mock | 用 `work/tmp/art8` + mock fastboot（`work/tmp/mock-fb/fastboot`）跑完整 `export-haotian-cache.sh`：产出 `resident.img` 73,728 B（XNUP `loader.efi`+`usb`）、`run.payload` 26,391,912 B（`kernel`+`ramdisk`+`cmdline`，含 `out_mb=16 loader_return_after=8`）；mock 取回 540 B outbox → 解包 5 文件/253 B（四目录 2/1/1/1）→ `collect-annibale-cache.sh` 5 文件 + SHA256SUMS；再用 `--shader-cache-dir` 回填：`shader-cache: 5 files, 253 bytes staged`、`var.skel 7484 bytes, 121 lines`，`verify-build-gates.sh --pack` **PASS** |
| 参数负例 | `--run-secs ≤ --cache-export`、`--cache-export` 与 `--rc-cmd` 同用、`--outbox-mb 300`、`--cache-export 3601`、`--run-secs 0` 均 exit 2；`--extra-args "out_mb=32"` 时不再重复注入；`--prepare-only` 正常；无设备时导出脚本 exit 1 |
| A-14 OpenDuet USB 栈（`opencore-0008`） | 本机 clang `-Werror` 编译 + 扁平镜像链接；`scripts/test-duet-usb.sh`（`tools/duet_usb_selftest.c` 模拟 DWC3，wasm32+node 本地实跑）**PASS**；`--static` §4b、`apply-patches --check` 88 补丁 PASS；**未上机、无 H-147**（见 [`docs/USB_DEVICE_STACK.md`](USB_DEVICE_STACK.md)） |
| **未做** | 真机 `fastboot boot/stage/oem run/oem sound/get_staged`（无设备；OpenDuet USB 栈由 A-14 `opencore-0008` 实现但未真机验证，见 §4 与 `docs/USB_DEVICE_STACK.md`）；真实 haotian 缓存采集；`cache_dump` 真机运行；`--metal 2` 真机验证；**无 H-147** |

## 6. 对 a12.8 原计划的修正

- a12.8 原计划"把编译好的缓存放进镜像"在实现上分为两段：**进镜像**（`--shader-cache-dir` + `var.skel`）与**取得缓存**。没有 K90 设备时，取得缓存不能靠导出 K90，只能靠 **haotian 自己跑一次 `--metal 2` 后由 outbox 取回**（本文）；而该取回依赖 USB loader，或改用持久 `darwin_var`（需授权，路径 B）。
- 视频里的当前镜像走的是 `--metal 1`（HakiosMetal/gpu2），**Annibale 缓存对它无效**；若下一次仍用 `--metal 1`，应靠 a12.8 的温控宽限/后台 QoS/diag 判定 slow vs stuck，而不是这四个缓存目录。
- 非 K90 设备不再需要：`export-k90-cache.sh` 保留作备用（若以后拿到 K90 缓存），主路径改为本文的 `export-haotian-cache.sh`。
