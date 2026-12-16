# BUILD_INTEGRITY — 防漏补丁 / 防漏编译 / 可追溯构建体系

> 证据编号：**A-03（构建完整性改造，静态门禁本机通过；真机/CI 复验待下一次 macOS 运行）**。

## 1. 已发现的完整性缺陷（本次审计，2026-12-16）

| 编号 | 缺陷 | 证据 | 处置 |
|---|---|---|---|
| G-01 | `kernel-macos.yml` 的 `paths` 未包含 `scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`tools/*.c|h`、`patches/gpu2/*.patch` 等构建输入；HEAD `2990efb` 只改了 pack 脚本，**只触发 `check`、未触发 `kernel`**，最新 CI 内核停在 `6ee9ace` | run 列表：`49694649749`(6ee9ace, kernel success)、`49694695357`(2990efb, 仅 check) | 已在 push/pull_request 两处 paths 全部补齐 |
| G-02 | 补丁文件重号：`patches/kernel-0071-apfs-…` 与 `patches/kernel-0071-boardgpu-…` 并存，无法从编号判断顺序/唯一性 | `ls patches/kernel-0071*`（原两文件） | 后者改名 `kernel-0072-boardgpu-answer-the-ntnl-tunnel-probe-quietly.patch`，应用顺序（glob 排序）不变，72 个内核补丁顺序校验全绿 |
| G-03 | 无构建清单：无法回答"上机镜像来自哪个 commit/补丁/工具链/产物 SHA256"；`boot.img` 哈希未入库 | `PORT_STATUS.md`/仓库中无 manifest；A-00 §0 | 新增 `scripts/build_manifest.py` + `build-manifest.sh`；CI 产出并上传 `out-artifacts/build-manifest.json` |
| G-04 | 构建后只校验 `Mach-O arm64e`/`__pac_keys`，**不校验关键驱动是否真的编译链接进内核**，历史上出现过"修复未编入/被覆盖"（任务书背景；本次视频也说明注入包可能来自旧 build） | `kernel-macos.yml` 原步骤 130-153 | 新增 `scripts/verify-build-gates.sh --built`：产物 magic + 内核/插件字符串符号门禁 + manifest/SHA256 一致性 |
| G-05 | CI 不校验"驱动源文件是否在构建清单中"、"HAL 插件是否被构建"、"boot-arg 是否默认保留 haptics" | 无对应检查 | 新增 `verify-build-gates.sh --static`，在 `check.yml` 与 `kernel-macos.yml` 都跑 |
| G-06 | 文档补丁计数漂移（README/PORT_STATUS 仍写 55，实际 71→72） | README.md:24, PORT_STATUS.md:14 | 本次统一为 72 kernel + 7 opencore（见 §5） |
| G-07 | `upstream.lock` 的 `common` 已被上游推进 3 个提交（`e0a081ab`），`pins` 定时任务失败（run `49669118112`）——按设计提示需人工复核，但门禁不区分"锁定未动"与"上游有更新" | `sync-upstream.sh --check` 输出 | 保留 `pins` 语义；在 AUDIT §0 记录；升级上游须单独决策 |
| G-08 | 历史遗留：`pack-darwin26-boot.sh` 默认 boot-args 不含 `bt=2 bt_peri=1`，蓝牙 H-141 成果在默认镜像里不会自动启动 | pack 脚本 CMDLINE | 登记为回归风险（REGRESSION_MATRIX），需专项决策默认值 |
| G-09 | 最新 `boot.img` 未记录来源/SHA256；本次无法从匿名 API 下载 CI 产物（403）核对 | A-00 §0 | 本次起每次打包/上机必须在台账记录 manifest 摘要；下一轮真机测试填表 |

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

### `--static`（每次 push；本机已通过）
1. 补丁序列编号/重号/空位检查（Python）。
2. 仓库关键文件存在（board.dts/soc.dtsi/upstream.lock/脚本/tools/mkxpc/工作流）。
3. `kernel-macos.yml` 必须含全部构建输入 path 触发（board/soc/lock/patches/tools/scripts/gpu2 补丁）与关键产物字样（`HakiosAudio`、`HakiosAudio.plist`、`libhakios26.dylib`、`libhakios-brightness.dylib`、`mkxpc`、`--static`/`--built` 门禁、`build-manifest.json`）；`check.yml` 必须调静态门禁；`apply-patches.sh --check` 必须在 CI 执行。
4. 内核构建清单（`upstream/kernel/kernel/patches/0001-build.patch`）必须包含：`cs35l43.c`、`dpu_sm8750.c`、`ufs.c`、`ufshc.c`、`synaptics.c`、`bt_uart.c`、`adreno_gen8.c`、`backlight.c`、`buttons.c`、`scmi_perf.c`、`thermal.c`、`haptic.c`、`BoardHaptics.cpp`；源码必须含 haptics 关键调用/日志点与 `audio_plugin.c` Actuator 日志；loader 必须含 `acoustic_id = 8023`。
5. `pack-darwin26-boot.sh`：`ENABLE_HAPTICS=1`、`cs35l43=5`、`--no-haptics`、`metal=$METAL_MODE`；`fb_console_keep` 诊断补丁存在。
6. 若 `upstream/` 未暂存则跳过第 4 步并打印 skip（本地离线可用）。

### `--built OUT`（macOS runner 构建与 QEMU 冒烟之后、上传之前；本机以合成产物树自测通过）
1. 必需产物存在且非空：`mach.development.bcm2837`、`loader.efi`、`OpenDuet.bin`、`launchd`、`root.img`、`pac_check`、`gpu_check`、`gpu_render`、`SHA256SUMS`、`build-manifest.json`、`darwin26-arm64e/{HakiosAudio,HakiosAudio.plist,libhakios26.dylib,libhakios.dylib,libhakios-*.dylib,SHA256SUMS}`。
2. Magic：kernel/launchd/pac_check/gpu_check/gpu_render 为 64 位 Mach-O（`cffaedfe`/`feedfacf`）；`loader.efi` 为 PE（`MZ`）；`OpenDuet.bin` 是 `OcDuetLib.build()` 生成的**扁平 arm64 镜像**（非 PE，偏移 56 处必须是 `ARMd` 头 + 4 KiB 对齐，见 `xnu-opencore Library/OcDuetLib.py:54-84`）。<br>失败时脚本在 `GITHUB_ACTIONS=true` 下输出 `::error title=build-gate::…`，可在匿名 Actions API 的 check-run annotations 里读到具体失败项（实测 run `49748674782` 即由此定位 `OpenDuet.bin` 误判为 PE）。
3. 符号/字符串：内核必须包含 `cs40l26: LIVE Darwin haptics active`、`AHSFirmwareReadyNotifier registered`、`cs40l26: /dev/hakios-haptic opened by userland`、`first non-zero actuator waveform`、`HakiosGPU`、`AnnibaleGPU`、`HakiosMetal`、`S3910`、`WCN7861`、`cs35l43`、`dpu_sm8750`、`BoardBluetooth`、`HakiosHaptics`；`HakiosAudio` 必须含 `hakios: audio: the actuator plays:`；plist 必须含 `HakiosAudio`。
4. 一致性：manifest `build.ok == true`、有 `ci_run_id`；manifest 列出的每个文件 SHA256 与磁盘一致；`SHA256SUMS` 每行与磁盘一致。
5. 源码状态对比仅提示（允许验证旧产物），不作为 `--built` 失败条件。

## 4. CI 工作流变更

- `kernel-macos.yml`
  - `paths`（push + PR）补齐：`patches/gpu2/*.patch`、`tools/*.c`、`tools/*.h`、`tools/**`、`scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`scripts/build-manifest.sh`、`scripts/build_manifest.py`、`scripts/verify-build-gates.sh`、`scripts/apply-patches.sh`。
  - 补丁应用后：`bash scripts/verify-build-gates.sh --static`。
  - QEMU 冒烟之后新增步骤 **Build manifest + post-build gates**：`build_manifest.py` 写入 `out-artifacts/build-manifest.json`（含 `GITHUB_RUN_ID`、`XNU_ARCH`、Xcode/iPhoneOS SDK、clang 版本、内核/loader/OpenDuet/launchd/root 的 SHA256 及全部产物目录哈希），并执行 `verify-build-gates.sh --built out-artifacts`；失败则不上传。
  - Artifact 上传追加 `out-artifacts/build-manifest.json`（保留 14 天，名称 `haotian-kernel-<sha>`）。
- `check.yml`
  - 补丁应用之后新增 `bash scripts/verify-build-gates.sh --static`（`shellcheck scripts/*.sh tools/*.sh` 保持不变）。
- `gpu2-metal-macos.yml` 未改（其自身构建 gpu2 产物；`patches/gpu2` 已并入 kernel-macos paths，`--static` 校验其存在）。

## 5. 本次提交后的基线数字

- 分支 `haotian/phase1-shell-bringup`；内核补丁 **72** 个（`kernel-0001..0073`，缺 `0005` 已并入上游），opencore 补丁 **7** 个；顺序应用 72/72 通过（`--cached` 模拟，`refs/kernel` 干净树）。
- 新增补丁 `kernel-0073-haptics-audio-plugin-actuator-open-log.patch`（仅日志）。
- 静态门禁输出：`== build gates (static): PASS ==`。

## 6. 仍需人工/后续完成

- 触发一次新的 `kernel` 工作流（HEAD 含 0070..0073、pack 脚本、workflow 自身），由真实构建验证 `--built` 门禁与 manifest 生成；并把该 run 的 `build-manifest.json` 摘要记入 `EVIDENCE_LEDGER.md`。
- 把"上机 boot.img 的 SHA256 + 源码 commit + CI run id"作为硬要求写进 `scripts/boot-now.sh` 输出/台账（当前无自动写入）。
- 为 `pack-darwin26-boot.sh` 增加"打印 manifest 摘要 + 将 `boot.img` SHA256 写入 `work/darwin26/build-record.json`"（建议，未在本次改动以保持变更面最小）。
