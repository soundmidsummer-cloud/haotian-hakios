# BUILD_INTEGRITY — 防漏补丁 / 防漏编译 / 可追溯构建体系

> 证据编号：**A-03（构建完整性改造；已由真实 CI run `49750434097`（A-10）与本机复验通过）**。

## 1. 已发现的完整性缺陷（本次审计，2026-12-16）

| 编号 | 缺陷 | 证据 | 处置 |
|---|---|---|---|
| G-01 | `kernel-macos.yml` 的 `paths` 未包含 `scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`tools/*.c|h`、`patches/gpu2/*.patch` 等构建输入；HEAD `2990efb` 只改了 pack 脚本，**只触发 `check`、未触发 `kernel`**，最新 CI 内核停在 `6ee9ace` | run 列表：`49694649749`(6ee9ace, kernel success)、`49694695357`(2990efb, 仅 check) | 已在 push/pull_request 两处 paths 全部补齐 |
| G-02 | 补丁文件重号：`patches/kernel-0071-apfs-…` 与 `patches/kernel-0071-boardgpu-…` 并存，无法从编号判断顺序/唯一性 | `ls patches/kernel-0071*`（原两文件） | 后者改名 `kernel-0072-boardgpu-answer-the-ntnl-tunnel-probe-quietly.patch`，应用顺序（glob 排序）不变，72 个内核补丁顺序校验全绿 |
| G-03 | 无构建清单：无法回答"上机镜像来自哪个 commit/补丁/工具链/产物 SHA256"；`boot.img` 哈希未入库 | `PORT_STATUS.md`/仓库中无 manifest；A-00 §0 | 新增 `scripts/build_manifest.py` + `build-manifest.sh`；CI 产出并上传 `out-artifacts/build-manifest.json` |
| G-04 | 构建后只校验 `Mach-O arm64e`/`__pac_keys`，**不校验关键驱动是否真的编译链接进内核**，历史上出现过"修复未编入/被覆盖"（任务书背景；本次视频也说明注入包可能来自旧 build） | `kernel-macos.yml` 原步骤 130-153 | 新增 `scripts/verify-build-gates.sh --built`：产物 magic + 内核/插件字符串符号门禁 + manifest/SHA256 一致性 |
| G-05 | CI 不校验"驱动源文件是否在构建清单中"、"HAL 插件是否被构建"、"boot-arg 是否默认保留 haptics" | 无对应检查 | 新增 `verify-build-gates.sh --static`，在 `check.yml` 与 `kernel-macos.yml` 都跑 |
| G-06 | 文档补丁计数漂移（README/PORT_STATUS 曾写 55；Round-2 前为 72） | README.md:24, PORT_STATUS.md:14 | 现统一为 **74 kernel + 7 opencore**（见 §5） |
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

### `--static`（每次 push；本机与真实 CI 均通过；脚本共 4 段）
1. 补丁序列编号/重号/空位检查（`build_manifest.py --numbering`，Python）；仓库关键文件存在（board.dts/soc.dtsi/upstream.lock/脚本/tools/mkxpc/工作流）。
2. `kernel-macos.yml` 必须含全部构建输入 path 触发（`board.dts`、`soc.dtsi`、`upstream.lock`、`patches/*.patch`、`patches/gpu2/*.patch`、`tools/*.c`、`tools/*.h`、`tools/**`、`scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`scripts/build-manifest.sh`、`scripts/build_manifest.py`、`scripts/verify-build-gates.sh`、`scripts/apply-patches.sh`、`README.md`）与关键产物字样（`HakiosAudio`、`HakiosAudio.plist`、`libhakios26.dylib`、`libhakios-brightness.dylib`、`mkxpc`、`--static`/`--built` 门禁、`build-manifest.json`）；`check.yml` 必须调静态门禁；`apply-patches.sh --check` 必须在 CI 执行；`kernel-macos.yml` 与 `check.yml` 的 env `KERNEL_SHA`/`BOOTLOADER_SHA` 必须分别等于 `upstream.lock` 的 `[kernel]`/`[bootloader]` `sha`（awk 按 `sync-upstream.sh` 同款解析，不一致即 FAIL）。
3. 内核构建清单（`upstream/kernel/kernel/patches/0001-build.patch`）必须包含：`cs35l43.c`、`dpu_sm8750.c`、`ufs.c`、`ufshc.c`、`synaptics.c`、`bt_uart.c`、`adreno_gen8.c`、`backlight.c`、`buttons.c`、`scmi_perf.c`、`thermal.c`、`haptic.c`、`BoardHaptics.cpp`；源码必须含 haptics 关键调用/日志点、`audio_plugin.c` Actuator 日志（`hakios: audio: the actuator plays:`）及 `kernel-0073` 的 `actuator opened /dev/hakios-haptic`；loader 必须含 `acoustic_id = 8023`。若 `upstream/` 未暂存则打印 skip（本地离线可用）。
4. `pack-darwin26-boot.sh`：`ENABLE_HAPTICS=1`、`cs35l43=5`、`--no-haptics`、`metal=$METAL_MODE`；`fb_console_keep` 诊断补丁存在；`kernel-macos.yml` 使用 `out-artifacts`。

### `--built OUT`（macOS runner 构建与 QEMU 冒烟之后、上传之前；脚本先跑 `--static` 1–4 段，再跑 5–8 段；已对真实 CI artifact 复跑 PASS）
1. 补丁序列编号与仓库关键文件（同 `--static` 第 1 段）。
2. CI 触发与 lock 一致性（同 `--static` 第 2 段）。
3. 内核构建清单与驱动源码（同 `--static` 第 3 段；`upstream/` 未暂存则 skip）。
4. pack 脚本默认值与 boot-args（同 `--static` 第 4 段）。
5. 必需产物存在且非空：`mach.development.bcm2837`、`loader.efi`、`OpenDuet.bin`、`launchd`、`root.img`、`pac_check`、`gpu_check`、`gpu_render`、`SHA256SUMS`、`build-manifest.json`、`darwin26-arm64e/{HakiosAudio,HakiosAudio.plist,libhakios26.dylib,libhakios.dylib,libhakios-statusbar.dylib,libhakios-poster.dylib,libhakios-wallpaper.dylib,libhakios-backlight.dylib,libhakios-brightness.dylib,libhakios-bluetool.dylib,libhakios-console.dylib,libhakios-mad.dylib,libhakios-sb.dylib,liblocationd-silo.dylib,mkxpc,rwtouch,init,child,var_store,SHA256SUMS}`。
6. Magic：kernel/launchd/pac_check/gpu_check/gpu_render 为 64 位 Mach-O（`cffaedfe`/`feedfacf`）；`loader.efi` 为 PE（`MZ`）；`OpenDuet.bin` 是 `OcDuetLib.build()` 生成的**扁平 arm64 镜像**（非 PE，偏移 56 处必须是 `ARMd` 头，且文件大小必须是 4096 的整数倍，见 `xnu-opencore Library/OcDuetLib.py:54-84`）。<br>失败时脚本在 `GITHUB_ACTIONS=true` 下输出 `::error title=build-gate::…`，可在匿名 Actions API 的 check-run annotations 里读到具体失败项（实测 run `49748674782` 即由此定位 `OpenDuet.bin` 误判为 PE）。
7. 符号/字符串：内核必须包含 `cs40l26: LIVE Darwin haptics active`、`AHSFirmwareReadyNotifier registered`、`cs40l26: /dev/hakios-haptic opened by userland`、`first non-zero actuator waveform`、`HakiosGPU`、`AnnibaleGPU`、`HakiosMetal`、`synaptics: `（不要再找只出现在注释里的 `S3910`）、`WCN7861`、`cs35l43`、`dpu_sm8750`、`BoardBluetooth`、`HakiosHaptics`；`HakiosAudio` 必须含 `hakios: audio: the actuator plays:`、`actuator opened /dev/hakios-haptic`（kernel-0073 标记）；plist 必须含 `HakiosAudio`；`loader.efi` 必须含 `product/audio: acoustic-id` 打印串。
8. 一致性：manifest `build.ok == true`、有 `ci_run_id`；manifest 列出的每个文件 SHA256 与磁盘一致；顶层 `SHA256SUMS` 每行与磁盘一致；`darwin26-arm64e/SHA256SUMS` 每行与磁盘一致；manifest `build.darwin26_arm64e_sha256` 每个条目（sha256 与 bytes）都存在于 `darwin26-arm64e/` 且与磁盘一致；任一项不符以 `::error` 注解报出。之后另打印源码状态对比（`build_manifest.py --check`），差异仅提示（允许验证旧产物），不作为 `--built` 失败条件。

## 4. CI 工作流变更

- `kernel-macos.yml`
  - `paths`（push + PR）补齐：`patches/gpu2/*.patch`、`tools/*.c`、`tools/*.h`、`tools/**`、`scripts/pack-darwin26-boot.sh`、`scripts/fetch-ci-and-pack.sh`、`scripts/build-gpu2-metal.sh`、`scripts/build-manifest.sh`、`scripts/build_manifest.py`、`scripts/verify-build-gates.sh`、`scripts/apply-patches.sh`、`README.md`（`README.md` 会被构建步骤拷入设备包）。
  - 补丁应用后：`bash scripts/verify-build-gates.sh --static`。
  - QEMU 冒烟之后新增步骤 **Build manifest + post-build gates**：`build_manifest.py` 写入 `out-artifacts/build-manifest.json`（含 `GITHUB_RUN_ID`、`XNU_ARCH`、Xcode/iPhoneOS SDK、clang 版本、内核/loader/OpenDuet/launchd/root 的 SHA256 及全部产物目录哈希），并执行 `verify-build-gates.sh --built out-artifacts`；失败则不上传。
  - Artifact 上传追加 `out-artifacts/build-manifest.json`（保留 14 天，名称 `haotian-kernel-<sha>`）。
- `check.yml`
  - 补丁应用之后新增 `bash scripts/verify-build-gates.sh --static`（`shellcheck scripts/*.sh tools/*.sh` 保持不变）。
- `gpu2-metal-macos.yml` 未改（其自身构建 gpu2 产物；`patches/gpu2` 已并入 kernel-macos paths，`--static` 校验其存在）。

## 5. 本次提交后的基线数字

- 分支 `haotian/phase1-shell-bringup`；内核补丁 **74** 个（`kernel-0001..0075`，缺 `0005` 已并入上游），opencore 补丁 **7** 个；顺序应用 74/74 通过（`--cached` 模拟，`refs/kernel` 干净树）。
- 新增补丁：`kernel-0073-haptics-audio-plugin-actuator-open-log.patch`（仅日志，A-10 已编译）、`kernel-0074-haptics-cs40l26-tap-write-diagnostics.patch`（仅日志）、`kernel-0075-audio-actuator-and-sink-retry.patch`（用户态设备 fd 重试）。
- 静态门禁输出：`== build gates (static): PASS ==`。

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
- 把"上机 boot.img 的 SHA256 + 源码 commit + CI run id"硬性写进 `scripts/boot-now.sh`/打包脚本输出（当前只到 CI 产物层；本地 `pack-darwin26-boot.sh` 仍不落 build record）。
- `upstream.lock` 仍锁 `f6255b62`；上游 `common` 的 3 个新提交需人工评审后按 D-18 更新并重跑门禁。
- `boot.img` 来源/SHA256 需在下一轮真机测试时按 A-10 的产物哈希补齐台账。
