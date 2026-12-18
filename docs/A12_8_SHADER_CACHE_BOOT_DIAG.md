# A-13（a12.8）— 着色器缓存进镜像、开机温控宽限、编译线程后台 QoS 与 5 分钟 diag 版

> 说明：任务/版本名 **a12.8**。证据台账里 `A-12.8` 已是 A-12 轮次的 verifier 条目，为避免重号，
> 本轮工程证据记为 **A-13**（见 `EVIDENCE_LEDGER.md`）。**本轮无真机测试（adb/fastboot 无设备），
> 未新增任何 `H-*`；下一条真机编号仍为 H-147。**

## 1. 背景：视频 100–115 s 复核结论（用户观察）

- 按电源键和点屏幕都没反应 → **不是锁屏自动熄屏；是系统卡住了**。
- 100–115 s 日志：
  - 内核接连报 `memorystatus_perform_idle_demotion() timed out stuck process`，涉及
    `appstored`、`networkserviceproxy`、`eligibilityd`、`frauddefensed`、`localizationswitcherd`、`aonsensed`
    —— 多个后台服务同时卡住，不只 SpringBoard；
  - SpringBoard 停在 `xpc_connection_send_message_with_reply_sync` 等别的服务回话；
  - CPU 一直占满：`scmi-gov` 显示 dom1 `busy=95%`；温度 93–95 °C，反复 `held back 2~3 of 13`；
  - GPU 正常：`backboardd` 提交 0 错误、持续换帧，SpringBoard 也在一条条建管线。
- 推断（**尚未真机验证**）：K90 的 Metal 在 SpringBoard 里要在 CPU 上把着色器翻译、编译一遍；
  每次开机 `/private/var` 都是空的、没有现成缓存，所以每次全部重编；CPU 占满 + 过热压频，
  其它服务排不上 CPU 一个个卡住，SpringBoard 等不到回话，桌面画不出来，按键也没人处理。
- 这段结论来自用户对录像的复核，**不是新的 H-* 真机记录**；本文件记录的是据此实现的 a12.8 改动。

## 2. 机制与证据（代码在树内）

### 2.1 K90 已有的跨开机缓存（`iola1999/hackios-xnu-kernel@c8102945` / userland）

| 缓存 | 位置（`/private/var/db/`） | 产生者 | 作用 |
|---|---|---|---|
| pipeline harvest | `annibale-pipeharvest/<progname>.harvest` | `annibalemetal_prewarm.inc`（HARVEST，默认开） | 记录每次建管线消费的**输入**（AIR 模块、entry、shape、linked-function 图；magic `ANNHARV1`） |
| pipeline prewarm | 同上（读） | `annibalemetal_prewarm.inc`（PREWARM，首个 device 起后台线程） | 按 harvest 文件顺序重建进进程内管线缓存（`annibalemetal_pipecache.inc`），真实请求微秒级命中 |
| AIR | `annibale-aircache/<sha256>.air` | `annibalemetal_stitch.inc` | 拼接/特化函数的 AIR 位码（K90 真机记录 598 files / 4.4 MB） |
| ir3 disk cache | `annibale-ir3cache/<libannibaleair LC_UUID>/mesa_shader_cache/` | Mesa `0015-ir3-disk-cache-darwin-uuid.patch`（`-Dshader-cache=enabled`） | 编好的 ir3 着色器变体（K90 第二次开机 backboardd 95.3%、iconservicesagent 100% 命中） |
| NIR | `annibale-nircache/` | K90 `annibale-*` 栈 | NIR 缓存 |

K90 的 `/private/var` 在真机是持久数据卷（或 var_store 种子），所以这些目录跨开机保留。
K90 的 `userland/var.skel.extra` 另外把四个目录声明为 `d 777 0 0 /private/var/db/annibale-*`。

### 2.2 haotian 的差距

- `init/init.c` 每次开机把 `/private/var` 挂成**全新 RAM 文件系统**，再按 `etc/var.skel` 建目录、
  按 `f` 行从镜像拷文件（`pack-darwin26-boot.sh` 第 560 行注释）；`--var-apfs` 因 `ufs_probe=4`
  严格只读被阻断（`var_store` 也要写 flash 分区，同样不可用）。
- 因此 K90 的三类缓存目录在 haotian 上**每次开机都是空的**：AnnibaleMetal 每次都要全量翻译/编译。
- `patches/kernel-0080` 只在 `init.c` 里建了 `annibale-aircache` / `annibale-ir3cache` 两个目录，
  **缺** `annibale-nircache` / `annibale-pipeharvest`；也没有任何缓存文件随镜像进入 `/private/var`。
- `scripts/build-annibale-metal.sh` 编译的 `AnnibaleMetal.bundle` 取自 K90 pin `c8102945`，
  该版本已 `#include "annibalemetal_prewarm.inc"` 与 `annibalemetal_pipecache.inc`；
  Mesa 以 `-Dshader-cache=enabled` 构建。**机制已在二进制里，缺的是"开机即有缓存"与 CPU 竞争控制。**

## 3. a12.8 四项改动

### 3.1 着色器缓存进镜像（`--shader-cache-dir` + var.skel `f` 行 + kernel-0081 目录）

1. `scripts/collect-annibale-cache.sh --from <pulled /private/var/db> [--out DIR]`
   - 从 K90/haotian 拉回的 var db 里收集 `annibale-{pipeharvest,aircache,ir3cache,nircache}`
     中存在者到 `work/haotian-shader-cache`（默认）；校验 `.harvest` magic `ANNHARV`、`.air` 非空；
     在输出目录**外侧**写 `<out>.SHA256SUMS`（避免被当作缓存文件打进镜像）。
2. `scripts/pack-darwin26-boot.sh --shader-cache-dir DIR`（未给时自动使用已存在的
   `work/haotian-shader-cache`）：
   - 把缓存文件复制到镜像 `$TREE/etc/hakios-varcache/<缓存目录>/<相对路径>`；
   - 在 `etc/var.skel` 追加 `d 777 0 0 /private/var/db/...`（含嵌套子目录）与
     `f 666 0 0 /private/var/db/<目录>/<文件> /etc/hakios-varcache/<目录>/<文件>`；
   - `init.c` 的 `mount_writable()` 每次启动按 `var.skel` 的 `f` 行把文件复制到 RAM `/private/var`
     （`copy_file(in_image(f[5]), f[4], mode, uid, gid)`）→ **每次开机缓存就位，不写任何闪存**；
   - 限制：总大小 ≤ 32 MiB（超出报错；64 MiB XNUP 红线另由脚本第 4 段检查）、单路径 < 200 字节
     （`in_image()` 256 字节缓冲）、var.skel 总长 < 32768 字节（脚本打印 `var.skel N bytes, M lines`）；
   - `scripts/pack_record.py --shader-cache-dir`：在 `<img>.build.json` 记录
     `shader_cache {dir, files{rel: {sha256, bytes}}, total_bytes}`，`verify` 校验每个文件哈希与
     `total_bytes`；`pack_args` 记录 `shader_cache_dir`。
3. `patches/kernel-0081`（`init/init.c`）：在 kernel-0080 的 air/ir3 旁补建
   `/private/var/db/annibale-nircache` 与 `/private/var/db/annibale-pipeharvest`（0777），
   与 K90 `var.skel.extra` 的四目录一致。
4. **缓存文件来源（现状）**：本仓库**尚无真实** `*.harvest` / `*.air` / ir3 缓存文件（无 K90/haotian
   设备可取）。不传 `--shader-cache-dir` 时打包行为与之前完全一致（只是多了四个空目录）。
   导出用 `scripts/export-k90-cache.sh`（见 §3.1.1），再 `collect-annibale-cache.sh` 放进
   `work/haotian-shader-cache`，下一次打包自动进镜像。
   `.harvest` 是输入侧记录，prewarm 重建仍要一次 ir3 编译（已在后台 QoS，见 3.2）；`ir3cache`
   是编译产物，两者都带上收益最大。
   跨设备复用（K90 的 harvest 喂给 haotian 同一版 AnnibaleMetal + 同一 iOS 26 系统）**未真机验证**；
   格式按 `struct rwa_render_shape` 大小自我版本化，不匹配会截断重收（`prewarm.inc` 注释）。

#### 3.1.1 从 K90 导出（`scripts/export-k90-cache.sh`）

K90 的 HakiOS **没有 adbd**（`hackios-xnu-userland` 只带 `annsh`，主机经 fastboot loader 的
`oem sh`/`oem push` 通道操作）；K90 的 `/private/var` 是 `darwin_var` 上的持久 APFS 卷。
因此导出有两条路：

```bash
# 1) K90 的 k90auto 通道（真实 K90 HakiOS 用这条）：REPO 是 hackios-redmi-k90-annibale 的本地克隆，
#    ROUND_DIR 是 run-auto.py 的轮次目录（或 "-" 表示已留机/直接启动、没有 run-auto 的 HakiOS）。
scripts/export-k90-cache.sh --k90auto <K90_REPO> --round <ROUND_DIR> --out work/tmp/k90-cache-export

# 2) 设备有可读的 adb shell（Android root 挂到该卷、或带 adbd 的构建）时：
scripts/export-k90-cache.sh --adb [SERIAL] --out work/tmp/k90-cache-export

# 归一化并放入默认打包目录：
scripts/collect-annibale-cache.sh --from work/tmp/k90-cache-export --out work/haotian-shader-cache
```

- `--k90auto` 用 K90 仓库的 `tools/k90auto/rsh.py`（`ls <dir>`，按 `annsh` 的
  `d/f/l <size> <name>` 行解析，跳过 `.`/`..` 与符号链接）与 `tools/k90auto/fetch.py`
  （`outbox` 或 `annsh cat` 分块，逐文件校验）递归取四个目录；单文件失败即非零退出。
  前提是设备处于 K90 的测试环境（带 `annsh` 的 HakiOS 在跑，或 loader 可 `oem sh`），
  具体见 K90 仓库 `tools/k90auto/README.md`（`fetch.py`/`rsh.py`/`push-tree.py` 章节）。
- `--adb` 先确认设备、打印 `ro.product.model`/`ro.product.device`，检查
  `/private/var/db/annibale-*` 是否存在；有 `tar` 用 `adb exec-out tar` 一次取回，否则逐目录
  `adb pull`。看不到目录时直接报错并提示改用 `--k90auto`（不会盲拉）。
- 输出目录与设备布局一致（`annibale-pipeharvest/…` 等），可直接交给
  `collect-annibale-cache.sh --from`。
- **现状**：当前环境 `adb devices`/`fastboot devices` 均为空，且 K90 仓库/Release、GitHub 代码搜索、
  网页搜索均无公开的 K90 缓存样本；`export-k90-cache.sh` 的两条传输路径仅用 mock K90 仓库
  （假的 `rsh.py`/`fetch.py`）与 mock `adb` 做了端到端演练（导出 5 个文件 → collect 5 文件/327 B →
  `--shader-cache-dir` 打进镜像 `shader-cache: 5 files, 327 bytes staged`、`var.skel 7462 bytes, 121 lines`），
  **未对真实 K90 运行**。

### 3.2 开机温控宽限 + 编译线程后台 QoS

- **温控宽限**（`patches/kernel-0081`，`drivers/board/thermal.c` + `thermal_core.h`）：
  - 新 boot-arg `th_boot_grace=SEC`（默认 **180**，0 关）。`hakios_thermal_init()` 计算
    `grace_policy = th_boot_policy(policy)`：`trip += 150`（默认打包参数 `th_trip=850` → **100.0 °C**），
    `clear = trip - 30`（**97.0 °C**），`critical` 不变（**102.0 °C**），trip 上限 `critical - 2 °C`、
    不低于原值，保证 `clear < trip < critical`。
  - `th_thread()` 在窗口内用 `grace_policy` 代替 `in_force`：93–95 °C 落在 ≤97.0 °C 的 clear 之下，
    每个 look 归还一档（`pack` 默认 `th_period_ms=500` → 约 1.5 s 回到顶档）；≥100 °C 重新压；
    ≥102 °C 立即最低。到期打印 `thermal: boot grace over: ...` 并恢复稳态策略。
  - 启动日志：`thermal: boot grace 180 s: trip 100.0 C, clear 97.0 C, critical 102.0 C`。
  - `workbench/thermal_test.c` 增加 `th_boot_policy()` 主机测试（含边界/上限夹取）。
- **编译线程后台 QoS**（`patches/annibale/0001`, `0002`；`build-annibale-metal.sh` 在 K90 patch 之后套用并 grep 验证）：
  - `0001-annibalemetal-prewarm-qos-background.patch`：`annibalemetal_prewarm.inc` 的
    `rw_prewarm_thread` 由 `QOS_CLASS_UTILITY` 降为 **`QOS_CLASS_BACKGROUND`**；
  - `0002-mesa-ir3-compile-queue-qos-background.patch`：Mesa `ir3_gallium.c` 的
    `ir3_queue_thread_qos()`（K90 `ir3-compile-steal.patch` 设为 `USER_INITIATED`）降为
    **`QOS_CLASS_BACKGROUND`**；需要着色器的 draw 仍由 `ir3_get_shader()` 以调用线程自己的 QoS
    **steal** 该 job 自行运行（K90 既有机制），因此前台不会等待后台线程。
  - `.github/workflows/annibale-metal-macos.yml` 的 path trigger 增 `patches/annibale/*.patch`。

### 3.3 diag 版（日志打满 5 分钟）

- **内核采样线程**（`kernel-0081`，`diag=1`，`diag_sec=300` 默认，`diag_period_ms=5000` 默认）：
  - 每 5 s 打印一行（`hakios_say` → 内核控制台 + loader 日志），300 s 后打总结：
    ```
    diag: window 300 s, period 5000 ms, swaps at start 0
    diag: t=5s temp=93.4 C step=2/13 gpu=450 swap=12 grace=175s scmi0=12/12(cap=12,busy=95%) scmi1=...
    ...
    diag: window 300 s complete: swaps 0 -> 1234
    ```
  - 新增导出：`hakios_thermal_status()`（hottest/step/most/grace 剩余）、
    `hakios_scmi_perf_status()`（每域 current/top/cap + 上一 tick 的 busiest CPU 百分比；
    `scmi_perf.c` 新增 `scmi_gov_busy[]`）、`hakios_fb_swaps_shown()`（`MiniIOMobileFramebuffer.cpp`
    的 `gSwapsShownTotal`，**keep=1 时 `show()` 只 ack 不绘制也计数**）。
- **打包预设** `pack-darwin26-boot.sh --diag`：
  - 追加 `diag=1 diag_sec=300 diag_period_ms=5000 tl_console=1`（已有同名 boot-arg 不重复）；
  - 若未显式给 `--fb-console-keep`，默认 `fb_console_keep=1`（屏幕显示内核控制台，用于录像；
    显式 `--fb-console-keep 0` 可覆盖）；
  - `pack_args.diag=1` 写入 build.json。
- **判读（slow vs stuck）**：

  | 观察（5 分钟录像） | 结论 | 修法方向 |
  |---|---|---|
  | `swap` 持续上涨（几十/秒）、`busy` 高、温度在 grace 后回落、`stuck process` 不新增 | **很慢但在推进** | 缓存/预热/编译 QoS（本轮改动）优先 |
  | `swap` 长时间冻结（数秒~数十秒无变化）且伴随 `memorystatus ... stuck process`、XPC 等待 | **真卡死** | 查具体服务卡点（XPC 同步等待、watchdog、内存/调度），不是"再等等" |
  | `diag` 行完全不出现 | 内核未启动/未进 `hakios_thermal_init`/`thermal=0` | 先看启动日志与 boot-args |

  注意：`--diag` 默认 keep=1，SpringBoard 画面不会呈现（`show()` 跳过绘制），所以**不能**用它判
  "桌面出来了没有"，只能判"用户态窗口服务还在不在提交帧"（`swap` 计数）与温度/CPU/SCMI 状态。

### 3.4 shellcheck 引号报错（CI `check` run `50068430802`）

- 根因：`ef369d07` 引入的 `scripts/build-annibale-metal.sh:222` 数组元素
  `-Dgallium-drivers=softpipe,freedreno` 含逗号未加引号，`shellcheck -S warning` 报
  **SC2054**（`Lint port scripts` 步骤失败）。
- 修复：改为 `"-Dgallium-drivers=softpipe,freedreno"`；`verify-build-gates.sh --static` 增断言防止回归。

## 4. 本轮工程验证（无真机、无 H-*）

| 项 | 结果 |
|---|---|
| `apply-patches.sh --check` | **PASS**，87 个补丁（80 kernel + 7 opencore）顺序应用；`kernel-0081` 在 0080 树上 clean |
| `build_manifest.py --numbering` | `patch series ok: 87 patches` |
| `verify-build-gates.sh --static` | **PASS**（含 kernel-0081、`patches/annibale`、`--shader-cache-dir`、`--diag`、collect 脚本、annibale workflow trigger 等新断言） |
| `pack_record.py selftest` | **30 passed, 0 failed**（新增 shader_cache 正/反向 4 项） |
| 夹具打包 `--ramdisk-only` | `shader-cache: 3 files, 126 bytes staged (annibale-pipeharvest=1, annibale-aircache=1, annibale-ir3cache=1)`；`var.skel 7099 bytes, 119 lines`；`diag diag=1 diag_sec=300 diag_period_ms=5000 tl_console=1; fb_console_keep=1` |
| 夹具打包 `boot.img` + 记录 | `boot.img` 8,077,312 B；`pack_record.py verify` **PASS**；`verify-build-gates.sh --pack` **PASS**；`build.json` 含 `shader_cache` 3 文件/126 B、`pack_args.diag=1`、cmdline 含 `diag=1 ... tl_console=1 fb_console_keep=1` |
| `collect-annibale-cache.sh` | 正例收集 2 文件并写 SHA256SUMS；坏 magic `.harvest` 被拒（exit 1） |
| 未做 | new `kernel` CI 构建/产物下载、`annibale-metal` CI 重编、真机；设备未连接，**无 H-147** |

## 5. 下一次上机（a12.8 版）

1. 等新 `kernel`/`annibale-metal`/`gpu2-metal` CI 产物（含 kernel-0081、后台 QoS 的 `AnnibaleMetal.bundle`）。
2. 导出/收集缓存（有 K90 时）：`bash scripts/export-k90-cache.sh --k90auto <K90_REPO> --round <ROUND>`
   → `bash scripts/collect-annibale-cache.sh --from work/tmp/k90-cache-export --out work/haotian-shader-cache`；
   没有 K90 时直接跳过此步（或省略 `--shader-cache-dir`；空目录会报错——不要传空目录）。
3. 打包（仅 RAM 启动）：
   ```bash
   bash scripts/pack-darwin26-boot.sh --no-sync \
     --artifact-dir <kernel artifact> --annibale-dir <annibale artifact> --gpu2-dir <gpu2 artifact> \
     --metal 2 --shader-cache-dir work/haotian-shader-cache --diag --out out/a128-diag.img
   ```
   （不需要 `--diag` 时省略即可；`--metal 2` 需要 H-84/H-85 产物与 `--fw-dir`。）
4. `sha256sum -c out/a128-diag.img.sha256`；`python3 scripts/pack_record.py verify --img ... --repo .`；
   `bash scripts/verify-build-gates.sh --pack out/`。
5. `fastboot boot out/a128-diag.img`（**只 RAM 启动；禁止 flash/erase/-w/分区写入**），录像 ≥5 分 30 秒。
6. 看：`thermal: boot grace 180 s: ...` 是否出现且 grace 内 `held back` 回到 0/低档；
   `diag: t=...` 每 5 s 一行、`swap` 是否增长；`diag: window 300 s complete: swaps X -> Y`；
   `memorystatus ... stuck process` / `xpc_connection_send_message_with_reply_sync` 是否仍出现。
   按 §3.3 表判 **slow** / **stuck**；若要判桌面是否呈现，用 `--fb-console-keep 0` 的正常（非 `--diag`）镜像。

## 6. 边界与未完成

- **无真实缓存文件**：仓库没有 `*.harvest` / `*.air` / ir3 缓存样本；`export-k90-cache.sh` 只用
  mock K90 仓库 / mock adb 做了端到端演练，未对真实 K90 运行（当前无任何 adb/fastboot 设备连接）；
  `--shader-cache-dir` 的端到端只用合成夹具（magic/路径/上限/记录/门禁）验证过。
  "K90 的 harvest 在 haotian 上跨设备复用"未真机验证。
- **温控宽限**只在开机窗口（默认 180 s，可 `th_boot_grace=0` 关）放宽 trip/clear，`critical` 不变；
  窗口后恢复 `th_trip/th_clear/th_critical`；未改 scmi_gov 稳态算法。
- **后台 QoS** 只改 prewarm 线程与 ir3 compile-queue 线程；真实 SpringBoard draw 的 QoS 不动。
- **diag** 依赖 `thermal != 0`（默认 `thermal=2`；`hakios_thermal_init` 在 `mode==0` 提前返回，
  diag 线程在其之前创建所以也支持 `thermal=0`，但此时 `temp=na`）。`--diag` 默认 keep=1 不显示 UI。
- **未上机**；无 `H-147`；不改任何 flash 写入/分区路径，不触碰 EFS/NV/IMEI/校准。


## 7. 续作 A-13.8（无 K90）：haotian 自举导出缓存（cache_dump → /dev/hakios-out → oem sound）

> 完整说明见 [`docs/A13_HAOTIAN_CACHE_EXPORT.md`](A13_HAOTIAN_CACHE_EXPORT.md)。要点：
> - K90 仓库不含缓存文件，缓存由设备运行期产生且靠 K90 持久 `/private/var`（`darwin_var`）留存；haotian 的 `/private/var` 是 RAM fs。无 K90 设备时改为**haotian 自己跑一次 `--metal 2` 后导出**：
>   `tools/cache_dump.c`（/etc/rc 后台）→ `/dev/hakios-out`（`out_mb=N`，写 `loader_sound`）→ loader 收尾 `oem sound`/`get_staged` → `scripts/cache_archive.py unpack` → `collect-annibale-cache.sh` → 下次 `--shader-cache-dir` 回填镜像。
> - `pack-darwin26-boot.sh` 新增 `--cache-export SECS`、`--outbox-mb MB`、`--emit-run-files DIR`、`--run-secs N`（写 `resident.img` + `run.payload`）；`scripts/export-haotian-cache.sh` 编排整条链路。
> - **已实现并验证**：`cache_dump` macOS CI 编译（artifact `17197253809`，`5dc7537d…`，53,824 B）、`--built`、`--pack`、mock/夹具端到端（5 文件/253 B）与 CI `kernel` `50230612340` / `pack-darwin26-macos` `50231711937` success。
> - **仍阻塞**：驻留 loader 在 USB 上应答 fastboot 需要带 USB 的 UEFI；当前 OpenDuet（`4a434f86`）没有 USB 栈（H-48/H-62/H-64、D-02），故真机取回步骤未打通。两条路径见新文档 §4（A：K90 体系带 USB DXE 的 UEFI；B：经明确授权的持久 var/分区写）。未上机、无 H-147。
> - **注意**：`annibale-*` 缓存只属于 `--metal 2`（AnnibaleMetal + libannibaleair）；视频里的 `--metal 1`（HakiosMetal/gpu2）不使用这些缓存。
