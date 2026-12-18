# BUILD_INTEGRITY — 防漏补丁 / 防漏编译 / 可追溯构建体系

> 证据编号：**A-03（构建完整性改造；已由真实 CI run `49750434097`（A-10）与 run `49760150013`（A-11，`35feedb`，74 kernel + 7 opencore 补丁编译通过）及本机复验通过）**。
>
> A-12 Round-2 加固（§7、§8：`pack_record.py` 构建记录、`--pack` 门禁、打包信任检查、0076/haptic_check 门禁字面量）**仅在本机用合成夹具与本机 `--static`/`--built` 复跑验证，未经过真实 macOS 打包或真机首启**；CI 产物仍不含 `boot.img`（打包在本机 macOS 进行）。

## 1. 已发现的完整性缺陷（本次审计，2026-12-16）

| 编号 | 缺陷 | 证据 | 处置 |
|---|---|---|---|
| G-01 | `kernel-macos.yml` 的 `paths` 未包含 `scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`tools/*.c|h`、`patches/gpu2/*.patch` 等构建输入；HEAD `2990efb` 只改了 pack 脚本，**只触发 `check`、未触发 `kernel`**，最新 CI 内核停在 `6ee9ace` | run 列表：`49694649749`(6ee9ace, kernel success)、`49694695357`(2990efb, 仅 check) | 已在 push/pull_request 两处 paths 全部补齐 |
| G-02 | 补丁文件重号：`patches/kernel-0071-apfs-…` 与 `patches/kernel-0071-boardgpu-…` 并存，无法从编号判断顺序/唯一性 | `ls patches/kernel-0071*`（原两文件） | 后者改名 `kernel-0072-boardgpu-answer-the-ntnl-tunnel-probe-quietly.patch`，应用顺序（glob 排序）不变，72 个内核补丁顺序校验全绿 |
| G-03 | 无构建清单：无法回答"上机镜像来自哪个 commit/补丁/工具链/产物 SHA256"；`boot.img` 哈希未入库 | `PORT_STATUS.md`/仓库中无 manifest；A-00 §0 | 新增 `scripts/build_manifest.py` + `build-manifest.sh`；CI 产出并上传 `out-artifacts/build-manifest.json` |
| G-04 | 构建后只校验 `Mach-O arm64e`/`__pac_keys`，**不校验关键驱动是否真的编译链接进内核**，历史上出现过"修复未编入/被覆盖"（任务书背景；本次视频也说明注入包可能来自旧 build） | `kernel-macos.yml` 原步骤 130-153 | 新增 `scripts/verify-build-gates.sh --built`：产物 magic + 内核/插件字符串符号门禁 + manifest/SHA256 一致性 |
| G-05 | CI 不校验"驱动源文件是否在构建清单中"、"HAL 插件是否被构建"、"boot-arg 是否默认保留 haptics" | 无对应检查 | 新增 `verify-build-gates.sh --static`，在 `check.yml` 与 `kernel-macos.yml` 都跑 |
| G-06 | 文档补丁计数漂移（README/PORT_STATUS 曾写 55；Round-2 前为 72） | README.md:24, PORT_STATUS.md:14 | A-11 起 74 kernel + 7 opencore；A-12 合并 kernel-0076 后为 **75 kernel + 7 opencore**（74+7 为 CI run `49760150013` 的数字，见 §5） |
| G-07 | `upstream.lock` 的 `common` 已被上游推进 3 个提交（`e0a081ab`），`pins` 定时任务失败（run `49669118112`）——按设计提示需人工复核，但门禁不区分"锁定未动"与"上游有更新" | `sync-upstream.sh --check` 输出 | 保留 `pins` 语义；在 AUDIT §0 记录；升级上游须单独决策 |
| G-08 | 历史遗留：`pack-darwin26-boot.sh` 默认 boot-args 不含 `bt=2 bt_peri=1`，蓝牙 H-141 成果在默认镜像里不会自动启动 | pack 脚本 CMDLINE | 登记为回归风险（REGRESSION_MATRIX），需专项决策默认值 |
| G-09 | 最新 `boot.img` 未记录来源/SHA256；本次无法从匿名 API 下载 CI 产物（403）核对 | A-00 §0 | **A-12 Round-2 脚本层已修复**（未真机验证）：`scripts/pack_record.py` 在每次打包后写 `boot.img.sha256` + `boot.img.build.json`（镜像 SHA256/字节、kernel/loader/OpenDuet/launchd/root/identity 输入哈希、artifact manifest sha256/head/ci_run_id/补丁数、repo HEAD）；`verify-build-gates.sh --pack DIR` 复验；`boot-now.sh` 拒绝无记录镜像。真机首启仍须把 `boot.img` sha256 + build.json 摘要记入 `EVIDENCE_LEDGER` |

## 2. `build-manifest.json` 字段（schema 1）

由 `scripts/build_manifest.py`（`scripts/build-manifest.sh` 包装）生成：

- `schema`, `generated_at`, `tool`
- `git`: `branch`, `head`, `head_subject`, `head_date`, `worktree_clean`, `worktree_changes`, `submodules`
- `upstream_lock`: `file`, `sha256`, `entries`（四个仓库的 repo/ref/sha/role）
- `patch_series`: `count`, `by_group`（数量/首尾号）, `patches[]`（`file`,`group`,`number`,`sha256`,`bytes`）, `out_of_series`（`patches/gpu2/` 等）, `problems`
- `build`（仅 CI/带构建参数时非空）: `ok`, `ci_run_id`, `ci_workflow`, `command`, `xnu_version`, `xnu_arch`, `compiler`, `sdk`, `config`, `artifacts{name:{path,sha256,bytes}}`, `artifact_file_sha256{rel:{sha256,bytes}}`, `darwin26_arm64e_sha256{file:{sha256,bytes}}`

校验：
- `scripts/build_manifest.py --check build-manifest.json`：核对当前 checkout 的 `git/upstream_lock/patch_series` 与构建时一致（忽略 worktree 脏净）；
- `--numbering`：编号连续（允许 `kernel-0005` 已并入上游的历史空位 `ALLOWED_GAPS`）、无重号、非序列目录显式允许；
- 本地生成示例：`bash scripts/build-manifest.sh --out build-manifest.json`。

## 3. `scripts/verify-build-gates.sh`

### `--static`（每次 push；脚本共 4 段）
1. 补丁序列编号/重号/空位检查（`build_manifest.py --numbering`，Python）；仓库关键文件存在（board.dts/soc.dtsi/upstream.lock/脚本/`scripts/pack_record.py`/tools/mkxpc/`tools/haptic_check.c`/工作流）。
2. `kernel-macos.yml` 必须含全部构建输入 path 触发（`board.dts`、`soc.dtsi`、`upstream.lock`、`patches/*.patch`、`patches/gpu2/*.patch`、`tools/*.c`、`tools/*.h`、`tools/**`、`scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`scripts/build-manifest.sh`、`scripts/build_manifest.py`、`scripts/verify-build-gates.sh`、`scripts/apply-patches.sh`、`README.md`）与关键产物字样（`HakiosAudio`、`HakiosAudio.plist`、`libhakios26.dylib`、`libhakios-brightness.dylib`、`mkxpc`、`--static`/`--built` 门禁、`build-manifest.json`、`tools/haptic_check.c`、`haptic_check`）；`gpu2-metal-macos.yml` 的 paths 必须含 `patches/gpu2/*.patch` 与 `scripts/build-gpu2-metal.sh`；`check.yml` 必须调静态门禁；`apply-patches.sh --check` 必须在 CI 执行；`kernel-macos.yml` 与 `check.yml` 的 env `KERNEL_SHA`/`BOOTLOADER_SHA` 必须分别等于 `upstream.lock` 的 `[kernel]`/`[bootloader]` `sha`（awk 按 `sync-upstream.sh` 同款解析，不一致即 FAIL）。
3. 内核构建清单（`upstream/kernel/kernel/patches/0001-build.patch`）必须包含：`cs35l43.c`、`dpu_sm8750.c`、`ufs.c`、`ufshc.c`、`synaptics.c`、`bt_uart.c`、`adreno_gen8.c`、`backlight.c`、`buttons.c`、`scmi_perf.c`、`thermal.c`、`haptic.c`、`BoardHaptics.cpp`；源码必须含 haptics 关键调用/日志点、`audio_plugin.c` Actuator 日志（`hakios: audio: the actuator plays:`）、`kernel-0073` 的 `actuator opened /dev/hakios-haptic`、`kernel-0075` 的 `sink_open(void)`、`kernel-0076` 的 `hakios: audio: actuator write failed (errno %d)`；`cs35l43.c` 必须含 `kernel-0074` 的 `cs40l26: tap write failed (dur=%u mbox=%u)`、`kernel-0076` 的 `cs40l26: vibration write failed (dur=%u mbox=%u)`、`cs40l26: actuator waveform below threshold (peak=%u), not played` 与 `ENXIO`；loader 必须含 `acoustic_id = 8023`。若 `upstream/` 未暂存则打印 skip（本地离线可用）。
4. `pack-darwin26-boot.sh`：`ENABLE_HAPTICS=1`、`cs35l43=5`、`--no-haptics`、`metal=$METAL_MODE`；`fb_console_keep` 诊断补丁存在；`kernel-macos.yml` 使用 `out-artifacts`；A-12 新增：pack 脚本含 `pack_record.py`、`--fb-console-keep`、`fb_console_keep=1`、`haptic_check`、`--allow-different-head`、`build-manifest.json`、打包前删除旧镜像+sidecar（`rm -f "$OUT_IMG" "${OUT_IMG}.sha256" "${OUT_IMG}.build.json"`）、原子写（`os.replace(tmp_img, out_img)`）；`fetch-ci-and-pack.sh` 含 `pack_record.py`、`RUN_HEAD`、`haptic_check`；`boot-now.sh` 含 `pack_record.py` 与 `--allow-unrecorded`；`pack_record.py` 含 `.build.json`、`.sha256`、`selftest`；`tools/haptic_check.c` 含 `/dev/hakios-haptic` 与 `haptic_check: PASS`。

### `--pack DIR`（本机打包后；`boot-now.sh` 之前）
DIR 必须含 `boot.img` + `boot.img.sha256` + `boot.img.build.json`。逐项以 `ok`/`FAIL` 输出（`GITHUB_ACTIONS=true` 时失败项带 `::error title=build-gate::`），任一失败退出码非 0。实现为 `pack_record.py verify --img DIR/boot.img --repo <repo> --gates` 包装：
- `boot.img` 存在非空；`.sha256` 恰为一行 `<64 位小写 hex>  boot.img\n` 且等于实际 SHA256；
- `.build.json` 可解析、`schema==1`、`tool=="pack_record.py"`、`producer` 非空、`recorded_at` 为 UTC ISO；`boot_img.name/sha256/bytes` 与实际一致；
- `inputs.*`（kernel/loader/open_det/launchd/root_img/identity 中已记录的）文件仍在 → SHA256/字节必须与记录一致（文件不在仅打印 note，不算失败）；
- artifact manifest 仍在 → `manifest_sha256`、`git.head`、`build.ci_run_id` 与记录一致；位于 artifact 目录内（或同名）的已记录输入必须等于 manifest `build.artifact_file_sha256` 对应项；
- `repo.head` 必须等于当前 `git rev-parse HEAD`（不一致 = 记录过期 → 失败）。

### `--built OUT`（macOS runner 构建与 QEMU 冒烟之后、上传之前；脚本先跑 `--static` 1–4 段，再跑 5–8 段；已对真实 CI artifact 复跑 PASS）
1. 补丁序列编号与仓库关键文件（同 `--static` 第 1 段）。
2. CI 触发与 lock 一致性（同 `--static` 第 2 段）。
3. 内核构建清单与驱动源码（同 `--static` 第 3 段；`upstream/` 未暂存则 skip）。
4. pack 脚本默认值与 boot-args（同 `--static` 第 4 段）。
5. 必需产物存在且非空：`mach.development.bcm2837`、`loader.efi`、`OpenDuet.bin`、`launchd`、`root.img`、`pac_check`、`gpu_check`、`gpu_render`、`haptic_check`、`SHA256SUMS`、`build-manifest.json`、`darwin26-arm64e/{HakiosAudio,HakiosAudio.plist,libhakios26.dylib,libhakios.dylib,libhakios-statusbar.dylib,libhakios-poster.dylib,libhakios-wallpaper.dylib,libhakios-backlight.dylib,libhakios-brightness.dylib,libhakios-bluetool.dylib,libhakios-console.dylib,libhakios-mad.dylib,libhakios-sb.dylib,liblocationd-silo.dylib,mkxpc,rwtouch,init,child,var_store,haptic_check,SHA256SUMS}`。
6. Magic：kernel/launchd/pac_check/gpu_check/gpu_render/haptic_check 为 64 位 Mach-O（`cffaedfe`/`feedfacf`）；`loader.efi` 为 PE（`MZ`）；`OpenDuet.bin` 是 `OcDuetLib.build()` 生成的**扁平 arm64 镜像**（非 PE，偏移 56 处必须是 `ARMd` 头，且文件大小必须是 4096 的整数倍，见 `xnu-opencore Library/OcDuetLib.py:54-84`）。<br>失败时脚本在 `GITHUB_ACTIONS=true` 下输出 `::error title=build-gate::…`，可在匿名 Actions API 的 check-run annotations 里读到具体失败项（实测 run `49748674782` 即由此定位 `OpenDuet.bin` 误判为 PE）。
7. 符号/字符串：内核必须包含 `cs40l26: LIVE Darwin haptics active`、`AHSFirmwareReadyNotifier registered`、`cs40l26: /dev/hakios-haptic opened by userland`、`first non-zero actuator waveform`、`cs40l26: tap write failed`（kernel-0074）、`cs40l26: vibration write failed`、`cs40l26: actuator waveform below threshold`（kernel-0076）、`HakiosGPU`、`AnnibaleGPU`、`HakiosMetal`、`synaptics: `（不要再找只出现在注释里的 `S3910`）、`WCN7861`、`cs35l43`、`dpu_sm8750`、`BoardBluetooth`、`HakiosHaptics`；`HakiosAudio` 必须含 `hakios: audio: the actuator plays:`、`actuator opened /dev/hakios-haptic`（kernel-0073 标记）、`actuator write failed`（kernel-0076 标记）；`darwin26-arm64e/haptic_check` 与顶层 `haptic_check` 都必须含 `/dev/hakios-haptic`；plist 必须含 `HakiosAudio`；`loader.efi` 必须含 `product/audio: acoustic-id` 打印串。
8. 一致性：manifest `build.ok == true`、有 `ci_run_id`；manifest 列出的每个文件 SHA256 与磁盘一致；顶层 `SHA256SUMS` 每行与磁盘一致；`darwin26-arm64e/SHA256SUMS` 每行与磁盘一致；manifest `build.darwin26_arm64e_sha256` 每个条目（sha256 与 bytes）都存在于 `darwin26-arm64e/` 且与磁盘一致；任一项不符以 `::error` 注解报出。之后另打印源码状态对比（`build_manifest.py --check`），差异仅提示（允许验证旧产物），不作为 `--built` 失败条件。

## 4. CI 工作流变更

- `kernel-macos.yml`
  - `paths`（push + PR）补齐：`patches/gpu2/*.patch`、`tools/*.c`、`tools/*.h`、`tools/**`、`scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`scripts/build-manifest.sh`、`scripts/build_manifest.py`、`scripts/verify-build-gates.sh`、`scripts/apply-patches.sh`、`README.md`（`README.md` 会被构建步骤拷入设备包）。
  - 补丁应用后：`bash scripts/verify-build-gates.sh --static`。
  - QEMU 冒烟之后新增步骤 **Build manifest + post-build gates**：`build_manifest.py` 写入 `out-artifacts/build-manifest.json`（含 `GITHUB_RUN_ID`、`XNU_ARCH`、Xcode/iPhoneOS SDK、clang 版本、内核/loader/OpenDuet/launchd/root 的 SHA256 及全部产物目录哈希），并执行 `verify-build-gates.sh --built out-artifacts`；失败则不上传。
  - Artifact 上传追加 `out-artifacts/build-manifest.json`（保留 14 天，名称 `haotian-kernel-<sha>`）。
- `check.yml`
  - 补丁应用之后新增 `bash scripts/verify-build-gates.sh --static`（`shellcheck scripts/*.sh tools/*.sh` 保持不变）。
  - A-12 新增步骤 `python3 scripts/pack_record.py selftest`（在静态门禁之后、shellcheck 之前；临时目录内构造合成夹具，覆盖正/反向用例）。
  - 注：`tools/haptic_check.c`、`kernel-macos.yml` 的 `haptic_check` 构建/上传/codesign 与 `gpu2-metal-macos.yml` 的 `patches/gpu2/*.patch` path 触发由 haptics/GPU 代理并行提交，不在本文件所属改动内；`--static` §1/§2 会校验它们已合入。
- `gpu2-metal-macos.yml`：A-12 已把 `'patches/gpu2/*.patch'` 加入其 `push.paths`（`:12`），改 gpu2 补丁会触发独立的 gpu2 构建；kernel-macos 仍不构建 gpu2，内核 artifact 不含 `HakiosMetal.bundle`。

## 5. 本次提交后的基线数字

- 分支 `haotian/phase1-shell-bringup`；内核补丁 **75** 个（`kernel-0001..0076`，缺 `0005` 已并入上游；其中 `kernel-0076` 由 A-12 haptics 代理并行提交，合入前为 74 个——A-11 CI 产物 `49760150013` 即 74+7），opencore 补丁 **7** 个；顺序应用通过（A-11 真实 CI 74/74，`--cached` 模拟，`refs/kernel` 干净树）。
- 新增补丁：`kernel-0073-haptics-audio-plugin-actuator-open-log.patch`（仅日志，A-10 已编译）、`kernel-0074-haptics-cs40l26-tap-write-diagnostics.patch`（仅日志）、`kernel-0075-audio-actuator-and-sink-retry.patch`（用户态设备 fd 重试）、`kernel-0076-haptics-driver-error-visibility.patch`（cs40l26 振动写失败/阈值日志 + ENXIO 返回 + audio_plugin 写失败日志；并行代理提交）。
- 静态门禁输出：`== build gates (static): PASS ==`（A-12 新增字面量需 0076 与 haptics/GPU 代理的 `tools/haptic_check.c`、`kernel-macos.yml`、`gpu2-metal-macos.yml` 合入后才在整树通过；合入前仅在新增项上报 FAIL）。

## 5.1 真实 CI 验证结果（2026-12-16，提交 `09088a9`→`7ccd995`）

| 运行 | Commit | 结果 | 说明 |
|---|---|---|---|
| check `49746352925` | `09088a9` | success | Ubuntu 侧 72+7 补丁、`--static`、shellcheck 全通过 |
| kernel `49746352817` | `09088a9` | failure @ step 14 | 门禁误判 `S3910`（只在 `synaptics.c` 注释里，未编入二进制） |
| kernel `49747012846` | `ab523bc` | failure @ step 14 | 改用 `synaptics: `；随后暴露 `OpenDuet.bin` 不是 PE（`magic 40000014`，偏移 56 是 `ARMd`，为 `OcDuetLib.build()` 的扁平 arm64 镜像） |
| kernel `49748674782` | `e078c89` | failure @ step 14 | 给门禁加 `::error` annotation 后精确读到 `FAIL OpenDuet.bin: not a PE/COFF image (magic 40000014)` |
| **kernel `49750434097`** | **`7ccd995`** | **success** | 全流程 success：补丁、`--static`、XNU arm64e、loader、OpenDuet/OpenLaunchd/QEMU 冒烟、manifest、`--built`、上传 artifact `haotian-kernel-7ccd995…`（`16976053988`，8,446,272 B） |
| check `49750434149` | `7ccd995` | success | 同上 Linux 侧复核 |
| check `49757240372` / `49760150048` | `cd4be9b` / `35feedb` | success | Round-2 后：74+7 补丁、新静态门禁（workflow SHA 对账、0073 字面量等）、shellcheck 全过 |
| kernel `49757240216` | `cd4be9b` | failure（外部原因） | step 11 失败于 `build.sh: download failed: … MacOSX26.5.sdk.tar.xz`（与补丁无关）；rerun 因 macOS runner 容量被取消 |
| **kernel `49760150013`** | **`35feedb`** | **success** | **74 补丁（含 0074/0075）编译通过**、loader、QEMU 冒烟、manifest、更新后的 `--built` 门禁（darwin26 SHA256SUMS/映射、0073 标记、loader acoustic-id 等）、上传 artifact `haotian-kernel-35feedb…`（`16981771782`，8,446,628 B） |

- 下载的 `build-manifest.json`（`sha256: ffe61b19…`）：`head=7ccd99574d35`（clean）、`lock sha256 2f34c0c3…`、79 补丁（kernel 72/opencore 7）、`xnu-arch=arm64e`、`compiler Homebrew clang 23.1.7`、`sdk iPhoneOS 18.5`、`build.ok=true`、`ci_run_id=49750434097`、31 个产物文件 + 20 个 `darwin26-arm64e` 文件全部 SHA256。
- 关键产物 SHA256：kernel `eec5efd1…`（22,195,168 B）、loader.efi `fa280676…`、OpenDuet.bin `f7c1d1f4…`、launchd `7a98ad7d…`、root.img `2cb30ca0…`、`HakiosAudio 6d6c6e29…`（已含 `kernel-0073` 的 `actuator opened /dev/hakios-haptic: …` 诊断字符串）、`libhakios26.dylib 5c7a707d…`。
- 本地对下载产物复跑 `verify-build-gates.sh --built <artifact>/` → `PASS`。
- **35feedb 产物（A-11）**：`build-manifest.json` sha256 `1f054ea5…`，head `35feedb2e5ee`（clean）、81 补丁（74+7）、`kernel=14a187227caf94b4…`（22,195,240 B，含 0074 字符串 `cs40l26: tap write failed (dur=%u mbox=%u)`）、`HakiosAudio=8642700dc5c3ca84…`（88,208 B，含 0073 字符串）、loader/opencore/launchd/root 哈希同前；本地 `--built work/tmp/art3/x` PASS。更新后的门禁脚本已真实运行于 macOS runner 并随产物上传 manifest。
- 另下载核对旧 artifact（6ee9ace，`16952832267`）：13 个内核字面量、`synaptics: `、`HakiosAudio` 插件标记与 plist 均命中。

## 6. 仍需人工/后续完成

- ~~触发一次新的 `kernel` 工作流验证 `--built` 门禁与 manifest 生成~~ — **已完成（run `49750434097` success）**；该 run 的 manifest 摘要与 SHA256 已记入 `EVIDENCE_LEDGER.md` A-10。
- ~~把"上机 boot.img 的 SHA256 + 源码 commit + CI run id"硬性写进 `scripts/boot-now.sh`/打包脚本输出~~ — **A-12 已在脚本层实现（§7），仅本机合成夹具验证**；真机首启仍待执行。
- `upstream.lock` 仍锁 `f6255b62`；上游 `common` 的 3 个新提交需人工评审后按 D-18 更新并重跑门禁。
- `boot.img` 来源/SHA256 需在下一轮真机测试时按 A-10 的产物哈希补齐台账。

## 7. A-12 Round-2：`boot.img` 构建记录与打包信任链（`scripts/pack_record.py`）

仅用 Python 标准库（`hashlib`/`json`/`pathlib`/`subprocess`），Windows/Linux/macOS 同行为；记录 JSON 为确定性的 `sort_keys` + 2 空格缩进 + 结尾 LF，写入用同目录临时文件 + `os.replace`。

### 7.1 三个子命令

- `pack_record.py write --img FILE --producer NAME [--artifact-dir DIR] [--manifest FILE] [--kernel F --loader F --openduet F --launchd F --root F --identity F] [--cmdline S] [--repo DIR] [--pack-args JSON] [--allow-different-head] [--now ISO]`
  - 在镜像**完全写完后**计算 SHA256/字节，在镜像旁写：
    - `<img>.sha256`：`<64 位小写 hex>  <镜像 basename>\n`，可在该目录直接 `shasum -a 256 -c boot.img.sha256` / `sha256sum -c boot.img.sha256`；
    - `<img>.build.json`（schema 1）。
  - `--manifest` 省略时自动取 `<artifact-dir>/build-manifest.json`（存在则用）。
  - artifact manifest `git.head` 与 `--repo` HEAD 不同 → 默认拒绝（exit 1）；`--allow-different-head` 时才继续并把 `artifact.allow_different_head=true`、`head_matches_repo=false` 写入记录。
- `pack_record.py verify --img FILE [--repo DIR] [--gates]`：校验 `.sha256`/`.build.json`/输入文件/artifact manifest/`repo.head` 新鲜度，规则见 §3 `--pack`；`--gates` 输出 `ok <msg>`/`fail <msg>` 供门禁转为 `ok`/`FAIL`。退出码 1 = 任一失败。
- `pack_record.py selftest`：`tempfile` 内造合成镜像 + 产物 + manifest + 临时 git 仓库；正向 write/verify；反向：镜像改 1 字节、`.sha256` 缺失/错误/文件名不符、manifest 产物哈希被改（含记录里的 `manifest_sha256` 同步被改的情形）、输入文件被改、输入文件缺失仅 note、repo HEAD 前进、head 不同时 write 无/有 `--allow-different-head`。输出 `PASS`/`FAIL` 行与 `== pack_record.py selftest: N passed, M failed ==`，全过才 exit 0（本机 22 passed, 0 failed；未在 `check.yml` 之外的平台运行过）。

### 7.2 `<img>.build.json` 字段（schema 1）

- `schema`: 1；`tool`: `"pack_record.py"`；`recorded_at`: UTC ISO（`YYYY-MM-DDTHH:MM:SSZ`，可用 `--now` 覆盖）；`producer`: 打包脚本名。
- `boot_img`: `{path(abs), name, sha256, bytes}`（镜像写完后实测）。
- `inputs`: `kernel`/`loader`/`open_det`/`launchd`/`root_img`/`identity` 中实际传入的键，值为 `{path(abs), sha256, bytes}`；未传入的键省略。
- `artifact`: `{dir, manifest_path, manifest_sha256, manifest_head, manifest_head_clean, ci_run_id, ci_workflow, patch_count:{kernel, opencore}|null, head_matches_repo:bool|null, allow_different_head:bool}`；无 manifest 时除 `dir`/`allow_different_head` 外为 `null`。
- `repo`: `{root, head, branch, worktree_clean}`（未传 `--repo` 或非 git 时后三项为 `null`）。
- `cmdline`: 写入的 boot-args；`pack_args`: 打包选项 JSON 对象（`pack-darwin26-boot.sh` 记录 `metal_mode/metal_arg/extra_args/fb_console_keep/enable_haptics/enable_bt/dpu_flip/dpu_scale/var_apfs/run_id`；`fetch-ci-and-pack.sh` 记录 `ci_run_id/pack`）。

### 7.3 打包脚本信任检查与输出变更

- `scripts/pack-darwin26-boot.sh`
  - 新增 `--fb-console-keep 0|1`（默认 0）：为 1 且 `--extra-args` 未含 `fb_console_keep=` 时追加 `fb_console_keep=1`；非法值 exit 2；`--extra-args` 已设置时不覆盖（值 0 也保留）。
  - 新增 `--allow-different-head`（见 usage）。
  - `REQ_D26` 加入 `haptic_check`，`darwin26-arm64e/haptic_check` 复制到树内 `bin/haptic_check`（0755，manifest 中为 0100755）；旧 CI 产物缺 `haptic_check` 会在预检阶段明确报错（`missing required darwin26-arm64e artifact: haptic_check`）。
  - 参数校验后、同步/打包前删除旧 `$OUT_IMG`、`$OUT_IMG.sha256`、`$OUT_IMG.build.json`，失败运行不会留下"看起来是当前产物"的旧镜像；最终镜像先写同目录 `.tmp` 再 `os.replace`。
  - 存在 `$ARTIFACT_DIR/build-manifest.json` 时（§1b）：要求 `build.ok == true`；`mach.development.bcm2837`、`loader.efi`、`OpenDuet.bin` 的 SHA256/字节必须等于 manifest `build.artifact_file_sha256[rel]`；`git.head != repo HEAD` 默认中止（提示重跑 CI 或 `--allow-different-head`）。无 manifest 时打印 warning 继续（记录无 manifest 来源）。
  - 打包成功后调用 `pack_record.py write`（`--kernel/--loader/--openduet/--root <生成的 ramdisk>/--identity(可选)/--cmdline/--repo/--artifact-dir/--manifest(存在时)/--allow-different-head/--pack-args`），输出 `boot.img sha256: <hex>` 与记录路径；原有 `READY:`/`boot-args:` 行保持不变。
- `scripts/fetch-ci-and-pack.sh`
  - 下载后要求 artifact 含 `build-manifest.json`；`gh run view "$RUN_ID" --json headSha` 取 workflow run head；要求 manifest `git.head == run head`、`build.ok == true`、`build.ci_run_id == RUN_ID`，否则中止；打印 manifest sha256/head/ci_run_id/补丁数。
  - `OpenDuet.bin`/`launchd`/`root.img` 缺失改为硬失败（列出缺失项）；EFI 安装改为无条件复制，不再"缺了就保留旧的本地 EFI 文件"。
  - 重建 `root.img` 时把 artifact 的 `haptic_check`（优先顶层 `$ART_DIR/haptic_check`）复制到 `root/sbin/haptic_check`（0755）；artifact 无 `haptic_check` 打 warning（旧产物），manifest 列出 `haptic_check` 但文件缺失则报错，复制失败则硬失败。
  - `Platform.OpenCore pack/info` 之后写入 `out/haotian/boot.img.sha256` + `.build.json`（`--launchd/--root` 记录 artifact 的 launchd/root.img；repo HEAD 与 build head 不同时打印说明并传 `--allow-different-head`，因为 manifest 已绑定并校验到 workflow run head）；结尾打印 `boot.img sha256`、`manifest head (workflow run)`、build record 路径。
- `scripts/boot-now.sh`
  - 新增 `--img FILE`（默认不变）与 `--allow-unrecorded`；参数解析改为循环（未知参数 exit 2）。
  - 在 `adb reboot` / `fastboot` 之前：`<img>.sha256` 或 `<img>.build.json` 缺失 → 拒绝（exit 1），除非 `--allow-unrecorded`（打印 WARNING 后跳过记录校验）；两者齐全 → `pack_record.py verify --img` 必须通过（实际 SHA256 == `.sha256` == `build.json boot_img.sha256`；输入/manifest 一致），否则中止；随后打印 `boot.img sha256`、`recorded_at`、`manifest_head`、`ci_run_id`。
- `scripts/verify-build-gates.sh --pack DIR`：见 §3；`check.yml` 新增 `pack_record.py selftest` 步骤。

## 8. 跨代理同步清单（A-12 门禁依赖的字面量/文件）

`--static`/`--built` 的下列新增断言要求合并后的树满足；本分支单独运行时这些项会 FAIL（属预期，未放宽门禁）：

| 位置 | 依赖 | 负责方 |
|---|---|---|
| `tools/haptic_check.c` | 含 `/dev/hakios-haptic`、`haptic_check: PASS` | haptics 代理（`wt/a12-haptics` 已含） |
| `.github/workflows/kernel-macos.yml` | 含 `tools/haptic_check.c`、`haptic_check`（构建顶层 `$OUT/haptic_check` 与 `$D26/haptic_check`、签名、写入 `root/sbin/haptic_check`、上传 `out-artifacts/haptic_check`） | haptics/协调者（非本代理所有权） |
| `.github/workflows/gpu2-metal-macos.yml` | `on.push.paths` 含 `'patches/gpu2/*.patch'` | 协调者（非本代理所有权） |
| `patches/kernel-0076-*.patch` + 应用到上游的内核树 | `cs35l43.c`：`cs40l26: vibration write failed (dur=%u mbox=%u)`、`cs40l26: actuator waveform below threshold (peak=%u), not played`、`ENXIO`；`audio_plugin.c`：`hakios: audio: actuator write failed (errno %d)`、`sink_open(void)`（0075） | haptics 代理（`wt/a12-haptics` 已含） |
| 新 CI 产物 | `darwin26-arm64e/haptic_check`、顶层 `haptic_check`、内核含 0074/0076 字符串、`HakiosAudio` 含 `actuator write failed` | 合并后下一次 `kernel-macos.yml` run |

旧产物 `work/tmp/art3/x`（A-11）复跑 `--built` 只在上述新增项（`haptic_check` 文件/字符串、0076 内核/插件字符串）上报 FAIL；§7 manifest/SHA256SUMS 一致性仍 PASS。

### A-12 CI 验证（真实运行，2026-12-16）

- 分支 `haotian/phase1-shell-bringup`，HEAD `0953915`（75 内核 + 7 opencore = 82 补丁）。
- `check` run **`49772376670`**：**success**（步骤：顺序补丁检查并应用、静态门禁、`pack_record.py selftest`、shellcheck、`board` 检查、loader.efi、OpenCore 补丁等）。
- `kernel` run **`49772375219`**（2026-12-16T10:23:11Z–10:30:38Z）：**success** —— 75 补丁应用、XNU arm64e 编译、`loader.efi`、`haptic_check` 构建/签名、OpenDuet/OpenLaunchd/QEMU 冒烟、manifest 生成、`--built` 门禁、artifact 上传全部通过。
- Artifact `haotian-kernel-0953915e44109e25951426d7bed28588e46e0767`（id `16987053813`，8,460,515 B，API digest `sha256:e683b5f4…`）已下载核对：`build-manifest.json` sha256 `30bde134d7b936887e8122355d17e384e21b15564bec4ee392ea418bb9de0d19`、`head=0953915…` clean、`build.ok=true`、`patch_series` 82（kernel 75 / opencore 7）、33 个产物 + 21 个 d26 文件哈希全部与磁盘一致；关键哈希：kernel `71aa5e6f…`（22,195,296 B）、loader `fa280676…`、OpenDuet `f7c1d1f4…`、launchd `7a98ad7d…`、root.img `a77c94d6…`（4,194,304 B）、HakiosAudio `ce2973f4…`（88,272 B）、顶层 `haptic_check` `7cd2384c…`（33,144 B，未签名；`root.img:/sbin/haptic_check` 即此件）、`darwin26-arm64e/haptic_check` `f36c325a…`（52,080 B，ad-hoc 签名）。本地 `verify-build-gates.sh --built` 对该 artifact **PASS**（含 0074/0076 字符串与 haptic_check 断言）。
- `--pack` 门禁：用该 artifact 的 manifest 与合成 `boot.img` 跑 `pack_record.py write` → `verify-build-gates.sh --pack` **PASS**；篡改镜像字节后 2 FAIL；`sha256sum -c boot.img.sha256` OK。
- `gpu2-metal`：`49772375184`、`49776048019` 两次运行均因 macOS runner 容量被 GitHub 系统取消（`The job was not acquired by Runner of type hosted even after multiple attempts`），非代码失败；**A-12.1 成功构建**：`workflow_dispatch` run **`49941828204`**（HEAD `6c47f39`，2026-12-17T00:29:49Z–00:38:32Z）`conclusion=success`，artifact `17066535929`（11,823,933 B，zip sha256 `b5407cfd…`），`HakiosMetal` sha256 `5c9c2c143e2fe054648f3e62598ecb721187b4ab799ee8c5cb8d78413b99a6b0`（19,437,968 B）中核对到 0003 全部诊断格式串；**仍未上机**。

旧产物 `work/tmp/art3/x`（A-11）复跑 `--built` 只在上述新增项（`haptic_check` 文件/字符串、0076 内核/插件字符串）上报 FAIL；§7 manifest/SHA256SUMS 一致性仍 PASS。

## 9. 已知非回归性 CI 信号：`pins` 漂移告警与 `main` 分支 schedule 失败（A-12.1.8 / D-18 / D-19）

判定本分支健康度**只看** `haotian/phase1-shell-bringup` 上 push/dispatch 触发的 `check` / `kernel` / `gpu2-metal` runs，以及本地 `--static` / `--built` / `--pack`。以下两类失败是设计内/分支外的信号，不得记为目标分支回归：

1. **`pins` 定时任务（`check.yml`）失败 = 上游 pin 漂移告警，不是构建失败。** 该 job 带 `if: github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'`，运行 `bash scripts/sync-upstream.sh --check`，用 `git ls-remote <repo> refs/heads/<ref>` 对比 `upstream.lock` 中的 `sha`。当前实际状态：`kernel@common` pin `f6255b626910…` → 远端 `e0a081abc507…`、`sm8750-k90@k90-port` pin `aca2995634d4…` → 远端 `c8102945b3dd…`（`bootloader@main 4a434f86b9…`、`sm8750-sibling@main f1ae906fcc4…` 仍相同）；本分支直接运行该脚本同样报两项 MOVED 并 exit 1。按 D-18，**不自动更新 lock**。
2. **schedule run `49818071333` 在 `main` 分支上，与本分支无关。** 定时事件检出默认分支 `main`（`4a961bace6a6…`），env 为 `KERNEL_SHA: d07af09f92ab…`（`ref main`）、`BOOTLOADER_SHA: 4a434f86b9…`，与本分支 `[kernel] ref=common / sha=f6255b62` 是不同 pin 集：
   - job `upstream commits vs upstream.lock`：`kernel MOVED pinned d07af09f92, upstream e0a081abc5 (main)`、`sm8750-k90 MOVED pinned aca2995634, upstream c8102945b3 (reference)` → `an upstream pin moved: review the diff, then update upstream.lock deliberately.`（exit 1）。
   - job `patches, device package, OpenDuet & scripts`：`apply-patches.sh --check` 在 `d07af09` 的 `main` 补丁栈上于 `kernel-0067-sm8750-scmi-fastchannel-and-adreno8-1100mhz.patch` 失败（`drivers/board/adreno.c:3472`、`adreno_gen8.c:1954`、`drivers/iokit/BoardGPU.cpp:69`、`include/board/input.h:166` 均 `patch does not apply`），后续 7 个步骤 skipped。属 `main` 分支补丁栈与上游漂移的独立问题。

**上游 diff 已按 D-18 人工审阅，结论为不吸收（详见 `DECISIONS.md` D-18 补充）**：`f6255b62..e0a081ab` 为 3 提交 / 3 文件 / `609 insertions, 53 deletions`（mescal Weather 签名、ArcturusEngineCA `CAMetalLayer` drawable unstick + 客户端 gating、BoardGPU `GPU_BUFFER_MAX` 256 MiB→4 GiB / hang blame / spare buffers）。其中 BoardGPU 改动是内核 `HakiosGPU::gemNew` 的 GEM buffer 上限，**不同于** A-12 定位的 nativemetal 用户态 Metal heap（131,072 B 堆 / 69,632 B 纹理），不构成对 `docs/GPU_HEAP_BRINGUP.md` 的反驳。实测把本分支 75 个内核补丁顺序 `git apply --check` 到 `e0a081ab` 导出树：**62 通过 / 13 拒绝**（首个 `kernel-0041-adreno-gen8-hwsched-preempt.patch`，H-146 真机验收项；另含 `0045`/`0056`/`0059`/`0064`/`0065`/`0066`/`0067`/`0068`/`0069`/`0071`/`0074`/`0076`）。吸收新 pin 需变基至少 13 个补丁且踩到已真机验收成果，故本轮维持 `KERNEL_SHA=f6255b62`、`BOOTLOADER_SHA=4a434f86` 与 `--static` 的 workflow/upstream.lock SHA 对账不变。

**当前分支的绿色基线（对照用，A-12.2 核对）**：审计起始 HEAD `3947d63`，`check` `49948796852` success；`kernel` `49946021651`（`faff106`）success，artifact `17067990808`，manifest `e972796b…`；`gpu2-metal` `49941828204`（`6c47f39`）success，artifact `17066535929`；本地 `--static`、`apply-patches --check`、`pack_record.py selftest`、`shellcheck` 均 PASS（详见 `docs/A12_2_BUILD_AND_DEVICE_READINESS.md`）。


## 10. A-13（a12.8）新增门禁与验证（2026-12-18）

- **补丁栈**：`patches/kernel-0081-a12-8-boot-thermal-grace-diag-and-annibale-cache-dirs.patch`（第 80 个 kernel 补丁，序列 `1..4, 6..81`）；`patches/annibale/0001,0002` 为 out-of-series（`build_manifest.py` `OUT_OF_SERIES_PREFIXES` 已加 `annibale/`），由 `scripts/build-annibale-metal.sh` 套用并在构建中 grep `QOS_CLASS_BACKGROUND` 验证；`annibale-metal-macos.yml` 的 push paths 增 `patches/annibale/*.patch`。
- **`--static` 新断言**：`thermal.c` 含 `th_boot_grace`/`diag: t=`；`thermal_core.h` 含 `th_boot_policy`；`scmi_perf.c` 含 `hakios_scmi_perf_status`；`MiniIOMobileFramebuffer.cpp` 含 `hakios_fb_swaps_shown`；`init.c` 含 `/private/var/db/annibale-pipeharvest`；`pack-darwin26-boot.sh` 含 `--shader-cache-dir`/`varcache.skel`/`annibale-pipeharvest`/`diag=1 diag_sec=300 diag_period_ms=5000`/`tl_console=1`；`pack_record.py` 含 `shader_cache`；`collect-annibale-cache.sh` 含 `ANNHARV`；`build-annibale-metal.sh` 含 `patches/annibale`/`QOS_CLASS_BACKGROUND`/`"-Dgallium-drivers=softpipe,freedreno"`（防 SC2054 回归）；`annibale-metal-macos.yml` 触发路径；`check.yml` shellcheck 步骤存在。
- **`--built` 新断言**：kernel 含 `thermal: boot grace`、`diag: t=`；`darwin26-arm64e/init` 含 `/private/var/db/annibale-pipeharvest`。旧 artifact（`faff106` 及更早）会在这两项上报 FAIL（预期：不含 kernel-0081）；新 artifact `17191658702`（`f3d4447`）本地 `--built work/tmp/art7` 全 8 段 **PASS**。
- **打包/记录**：`pack_record.py` 新增 `--shader-cache-dir`（写 `shader_cache{dir,files{sha256,bytes},total_bytes}`，verify 校验每文件哈希与 `total_bytes`，selftest 30/30）；`pack-darwin26-boot.sh` 把 `diag`、`shader_cache_dir` 写入 `pack_args`；`verify-build-gates.sh --pack` 经 `pack_record.py verify --gates` 覆盖。
- **夹具实测**：`--shader-cache-dir`（3 文件/126 B，含嵌套 ir3 路径）+ `--diag` 在 `work/tmp/art6/x` 上跑通 `--ramdisk-only` 与完整 `boot.img`（8,077,312 B）；`var.skel` 7099 B/119 行；boot-args 末尾 `... cs35l43=5 fb_console_keep=1 diag=1 diag_sec=300 diag_period_ms=5000 tl_console=1`；`pack_record.py verify` 与 `--pack` **PASS**；`collect-annibale-cache.sh` 正例 + 坏 magic 拒绝通过。
- **CI（`f3d4447`）**：`check` `50218839009` success；`kernel` `50218838966` success（artifact `17191658702`，manifest `f6c02ea4…`，head clean，80 kernel + 7 opencore）；`annibale-metal` `50218839072` success（artifact `17192457215`，`AnnibaleMetal` `75b833f3…` 含 `annibale-pipeharvest`）；`pack-darwin26-macos` `50218838989` 因默认 `kernel_run_id` 仍为旧 `49946021651` 而在新 `--built` 门禁失败——已把默认值/回退值改为 `50218838966` 并触发下一次重跑。


## 11. A-13.8 新增门禁与验证（2026-12-18，无 K90 缓存自举导出）

- **新产物与文件**：`darwin26-arm64e/cache_dump`（libmini 静态 arm64，`tools/cache_dump.c`）；`scripts/cache_archive.py`（`verify`/`unpack`/`selftest`）；`scripts/export-haotian-cache.sh`；`scripts/pack-darwin26-boot.sh` 新选项 `--cache-export SECS` / `--outbox-mb MB`（1..256，默认 64） / `--emit-run-files DIR` / `--run-secs N`（须大于 `--cache-export`）；与 `--rc-cmd` 互斥；`pack_args` 增 `cache_export_secs`/`outbox_mb`/`run_secs`。
- **`--static` 新断言**：`tools/cache_dump.c` 含 `/dev/hakios-out`、`HTCACHE1`、`annibale-pipeharvest`；pack 脚本含 `--cache-export`、`--emit-run-files`、`/hakios/bin/cache_dump`、`out_mb=$OUTBOX_MB`；导出脚本含 `--cache-export`、`oem sound`、`get_staged`；`cache_archive.py` 含 `HTCACHE1`；`need_file` 覆盖新脚本/工具；`check.yml` 增 `cache_archive.py selftest`（22 项）。
- **`--built` 新断言**：`darwin26-arm64e/cache_dump` 必须存在且为 64 位 Mach-O（`macho` 魔数），并含 `/dev/hakios-out`、`HTCACHE1`、`annibale-ir3cache` 字符串；`build_manifest.py` 的 `darwin26_arm64e_sha256` 自动包含该文件。旧 artifact（无 `cache_dump`）会 FAIL（预期）；新 artifact `17197253809`（`18e0af5`）本地 `--built work/tmp/art8` 全 8 段 PASS。
- **CI 证据**：`check` `50229892631`/`50230612349`/`50231712027` success；`kernel` 首跑 `50229892695` 失败于 `cache_dump.c:247` `conflicting types for 'main'`（libmini 原型 `main(argc, argv, envp)`），修正后 `50230612340` success；`pack-darwin26-macos` 默认 `kernel_run_id` 改 `50230612340`（`65e2c9e`）后 `50231711937` success（provenance `17197693923`，`boot.img` 20,037,632 B `57fc8a83…`）。
- **未上机**：`cache_dump` 未在真机运行、真实缓存未采集；取回步骤依赖 loader USB fastboot，当前 OpenDuet 无 USB（H-48/H-62/H-64、D-02）；未启用任何闪存写（D-13/D-20）；无 H-147。详见 `docs/A13_HAOTIAN_CACHE_EXPORT.md`。

## 12. A-14（OpenDuet USB 设备栈，opencore-0008）新增门禁与验证（2026-12-18）

- **补丁栈**：新增 `patches/opencore-0008-opendu-usb-device-stack.patch`（新 `Platform/OpenDuet/DuetUsbHw.c`、`DuetUsbGadget.c`，改 `OpenDuet.c`）；`opencore-0001..0008` 共 8 个，总 80+8=88。
- **`--static` 新断言（§4b）**：补丁文件存在；`DuetUsbHw.c` 含 `usb_repeater_init`/`USB_SPMI_CHNLS`/`M31_XCFGI_71_64`/`DWC3_GEVNTADRLO`；`DuetUsbGadget.c` 含 `usb_duet_start_ex`/`0x0ebd8a1f`/`usb_ep0_inspect_setup`；`OpenDuet.c` 含 `usb_duet_register();`/`publish_protocol`；`check.yml` 含 `scripts/test-duet-usb.sh`；`tools/duet_usb_selftest.c` 含 `getvar:board`。
- **主机自测**：`scripts/test-duet-usb.sh`（`tools/duet_usb_selftest.c` 包含真实 `DuetUsbGadget.c`，在模拟 DWC3 寄存器/命令/事件上跑）在 `check.yml` 执行；覆盖枚举、控制传输、bulk 0x01/0x81、STALL、HALT、reset/disconnect；**不依赖设备**。
- **CI**：见 `EVIDENCE_LEDGER.md` A-14——`check` `50238596411` success（含 step 10 主机自测 + step 14 OpenDuet `-Werror`）；`kernel` `50238596382` success（macOS 重建 `OpenDuet.bin` + QEMU 启动链冒烟 + `--built`，artifact `17201141707`，`OpenDuet.bin` `50af560d…` 1,490,944 B，manifest `2c34cea7…`）。
- **未上机**：无真机、无 H-147；真机步骤与失败阶段码见 `docs/USB_DEVICE_STACK.md` §4/§6。
  - **A-15 补充**：H-147 完成真机只读取证（非 HakiOS 启动）；`opencore-0008` 增 `USB_OVERRIDE_MAX 32` 容量断言、新增 `tools/duet_usb_hw_selftest.c` / `scripts/test-duet-usb-hw.sh` 与 `check.yml` 步骤、`--static` §4b 新增 8 条断言；干净树顺序应用与 OpenDuet `-Werror` 构建均 PASS。USB 枚举仍待 H-148。CI：`check` `50244533314` / `kernel` `50244533124`（`d34a06d`）均 success，artifact `17203576552`（manifest `4b325d73…`，`OpenDuet.bin` `77f424d0…`），`--built work/tmp/h147/art` PASS。
