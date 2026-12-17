# A12_1_DEVICE_TEST_RUNBOOK — RAM 启动与触觉级别 B/C 真机测试执行手册（含 boot.img 指纹链与记录模板）

> 性质：**可执行手册 + 记录模板**，不是测试结果。截至 **A-12.2** 仍**没有真机**（`adb devices` / `fastboot devices` 为空，未运行 `fastboot boot`，未写/擦任何分区）、**没有在 macOS 上真实打包**（无真实 `boot.img` / `boot.img.sha256` / `boot.img.build.json`）。
> 本文最初撰写于 A-12.1（`6c47f39`），已于 A-12.2 同步至最新目标分支基线（`3947d63` 及之后的纯文档提交；完整产物收敛见 [`docs/A12_2_BUILD_AND_DEVICE_READINESS.md`](A12_2_BUILD_AND_DEVICE_READINESS.md)）；**未在真机上执行过的步骤均标"未验证"**。
> 状态口径沿用 `PORT_STATUS.md`：触觉**系统级（级别 C）未验收**，`haptic_check`（级别 B）从未运行；下一条真机证据编号为 **H-147**（仅真实设备运行才可占用，本轮不得预填）。

---

## A. 前置条件与来源绑定

### A.1 必须持有的文件（缺一不可）

| 文件 | 作用 | 现状 |
|---|---|---|
| `boot.img` | 待发送镜像（`fastboot boot` 目标） | 尚无真实产物（需 macOS 打包，见 A.3） |
| `boot.img.sha256` | 单行 `<64hex>  boot.img\n`，由 `pack_record.py write` 在镜像写完后生成（`scripts/pack_record.py:9-13,270`） | 同上 |
| `boot.img.build.json` | schema 1 构建记录：镜像 sha256/bytes、kernel/loader/OpenDuet/launchd/root(/identity) 输入哈希、artifact manifest sha256/head/ci_run_id/补丁数、repo head/clean、cmdline、pack_args（`scripts/pack_record.py:250-266`） | 同上 |
| **Kernel artifact 目录**（含 `build-manifest.json`、`mach.development.bcm2837`、`loader.efi`、`OpenDuet.bin`、`root.img`、`darwin26-arm64e/`） | `pack_record.py verify` 用它交叉核对 manifest 哈希（`scripts/pack_record.py:384-451`）；**artifact 被删/移走则这些交叉项只打印 note、不失败**，所以测试期间保留原目录 | 最新 run **`49946021651`**（`faff106`，artifact **`17067990808`**）已于 CI/A-12.1.6 核对（A.2.1） |
| **GPU2 artifact 目录**（含 `HakiosMetal.bundle/`、`NativeAdrenoMetal.clients`、`SHA256SUMS.txt`） | **独立于 Kernel artifact**；`--metal 1` 需经 `--gpu2-dir DIR` 传入含 `0003` 诊断的 `HakiosMetal.bundle`（`pack-darwin26-boot.sh:439-453`）；`pack_record.py` 不单独记录该目录哈希，须在会话头 D.1 人工登账 | 最新 run **`49941828204`**（`6c47f39`，artifact **`17066535929`**）已于 A-12.1.2 核对（A.2.2） |

> 记录模板（D 节）要求填 `boot.img` 路径 + sha256 + `build.json` 的 `artifact.manifest_head`/`ci_run_id` + GPU2 artifact id/`HakiosMetal` sha256——来自上面两份产物与 sidecar，**不能只抄 CI run 号，也不能把 GPU2 误认为包含在 Kernel artifact 内**。

### A.2 最新 CI 产物基线（Kernel 与 GPU2 独立记录）

#### A.2.1 Kernel 产物（最新 run `49946021651`，`faff106`）

- 工作流：`kernel-macos.yml`，`push`，分支 `haotian/phase1-shell-bringup`，`head_sha = faff106c50ec25d2dd2202ca73257b493283017a`（`faff106`），2026-12-17T00:56:26Z–01:03:49Z，job `153945819770`，conclusion **success**。`faff106` 之后至 `3947d63` 及 A-12.2 均为纯文档提交（未改动内核/补丁/工具/脚本，不触发 `kernel-macos.yml`）。
- Artifact：id **`17067990808`**，名 `haotian-kernel-faff106c50ec25d2dd2202ca73257b493283017a`，zip `8,460,524 B`，API digest `sha256:4ad2e3e89ca8d7499487a86470a928ee01f4f8947196aade1e94c7a89863dd71`，创建于 `2026-12-17T01:03:44Z`，`expired: false`。
- `build-manifest.json`（A-12.1.6 `work/tmp/art6/x` 实测，`EVIDENCE_LEDGER.md:172`）：sha256 `e972796b04d6a3f7156244dc8747af3e8b34959b973f43d3530045e80371319d`；`git.head = faff106c50ec25d2dd2202ca73257b493283017a`、`branch = haotian/phase1-shell-bringup`、`worktree_clean = true`；`build.ok = true`、`build.ci_run_id = "49946021651"`、`xnu_arch = arm64e`；`upstream_lock.sha256 = 2f34c0c3…`（kernel `f6255b62…`、bootloader `4a434f86…`）；补丁 **kernel 75 + opencore 7 = 82**，`problems = []`。
- 关键产物（均在 artifact 顶层或 `darwin26-arm64e/` 下，以 A-12.1.6 实测为准）：

| 文件 | sha256 | bytes | 形态 |
|---|---|---|---|
| `mach.development.bcm2837` | `1adb5b415ddf9d8fb004e85dfbbcdf1300b5842f3004bbb4a956bc4b8d2deb5a` | 22,195,296 | Mach-O 64（`cffaedfe`，arm64e） |
| `loader.efi` | `fa2806767e8ba2855913503a6aaa2052f1e14943b99fc1453352ad63b86afb54` | 92,672 | PE（`MZ`），含 `product/audio: acoustic-id` |
| `OpenDuet.bin` | `f7c1d1f42bb726dffdb22d4817ca46373b702f1df83c41e21e71f6b47a69934a` | 1,462,272 | 扁平 arm64（magic `40000014`，偏移 56 为 `ARMd`，4,096 倍数） |
| `launchd` | `7a98ad7d69e1589c410381dfa1cfb37c7c06a9d403dbf10bd85248fdfbd3ce2f` | 172,248 | Mach-O 64 |
| `root.img` | `a77c94d60ecff73e61f7dd36aa64d2c64e41bbc913d1902e486282c3d1e8d0f1` | 4,194,304 | APFS（OpenLaunchd 根，含 `/sbin/haptic_check`） |
| `darwin26-arm64e/HakiosAudio` | `ce2973f4eaf469060a694a354586b6693fb37b39e512bdd98aab89c7de41924e` | 88,272 | Mach-O 64 arm64e（含 `actuator opened /dev/hakios-haptic`、`the actuator plays:`、`actuator write failed`） |
| `darwin26-arm64e/haptic_check` | `f36c325a4c69e0898f53668e8869854bcc6908c2cf7e4c7b4d8b938be6bc0881` | 52,080 | Mach-O 64 arm64e（ad-hoc 签名；`pack-darwin26-boot.sh` 装入 Darwin 树 `bin/haptic_check`） |
| `haptic_check`（顶层） | `7cd2384cf9a1014c9f9d0f1167646e6316b2ee9618a0321eff355d0b71bbe865` | 33,144 | Mach-O 64 arm64e（未签名；`fetch-ci-and-pack.sh` 优先回填 `/sbin/haptic_check`） |

- 两者 `haptic_check` 均含 `/dev/hakios-haptic`、`haptic_check: PASS`、`haptic_check: FAIL open /dev/hakios-haptic`、`usage: haptic_check [tap | hold [MS] | seq [N]]`、`haptic_check: open /dev/hakios-haptic fd=`、`haptic_check: tap 130 Hz sine, frames=1536 bytes=3072 peak=`、`haptic_check: hold summary: chunks_ok=`、`haptic_check: seq summary: taps_ok=`；均**不是** fat 包，`cpusubtype 0x80000002`（arm64e）。可执行位由 `pack-darwin26-boot.sh:430` 与 `fetch-ci-and-pack.sh:258` 在打包时赋予 `0755`。
- 内核字符串实测命中：`cs40l26: LIVE Darwin haptics active`、`cs40l26: /dev/hakios-haptic opened by userland`、`first non-zero actuator waveform`、`cs40l26: tap write failed`、`cs40l26: vibration write failed`、`cs40l26: actuator waveform below threshold`、`AHSFirmwareReadyNotifier registered`、`HakiosHaptics`、`HakiosGPU`、`AnnibaleGPU`、`HakiosMetal`、`fb_console_keep`、`dpu_flip=`、`metal=`。
- 门禁：`kernel-macos.yml` run `49946021651` 及 A-12.1.6/A-12.1.8 本地 `verify-build-gates.sh --built` 均 PASS。内核连续 CI 重编非位一致（`0953915` `71aa5e6f…` → `6c47f39` `1cae9a4f…` → `faff106` `1adb5b41…`，字节数同为 `22,195,296`），**记录指纹时以实际打包所用 artifact 的 `build-manifest.json` 64 位值为准**。

#### A.2.2 GPU2 产物（最新 run `49941828204`，`6c47f39`，独立工作流）

- 工作流：`gpu2-metal-macos.yml`，`workflow_dispatch`，分支 `haotian/phase1-shell-bringup`，`head_sha = 6c47f39c0f15616b8f1472f4cda181fcfce15c02`（`6c47f39`），2026-12-17T00:29:49Z–00:38:32Z，job `153931596503`，conclusion **success**。`6c47f39` 之后对 GPU2 构建输入（`patches/gpu2/`、`scripts/build-gpu2-metal.sh`、`gpu2-metal-macos.yml`）仅修改了 `patches/gpu2/README.md`（纯文档），3 个 GPU2 补丁（`0001`–`0003`）与脚本无代码变更。
- Artifact：id **`17066535929`**，名 `haotian-gpu2-metal-arm64e-6c47f39c0f15616b8f1472f4cda181fcfce15c02`，zip `11,823,933 B`，API digest `sha256:b5407cfd4734e6909605c9ee29897bda85b79fc47f311dbd2cce6f1ed573c1ab`，创建于 `2026-12-17T00:38:22Z`，`expired: false`。
- 关键文件（A-12.1.2 实测，`docs/GPU_HEAP_BRINGUP.md:271-277`）：
  - `HakiosMetal.bundle/HakiosMetal`：`5c9c2c143e2fe054648f3e62598ecb721187b4ab799ee8c5cb8d78413b99a6b0`（19,437,968 B，arm64e，已核对含 `0003` 全部格式串）
  - `HakiosMetal.bundle/libvulkan_freedreno.dylib`：`8d46c2846f992c27977bd3910a7e770e2feb5e65ee11d76d212204c702a2ccc0`（17,444,096 B，arm64e）
  - `HakiosMetal.bundle/Info.plist`：`097b8dbf2b67f03c6f67a16146ce2a1d38a6722ab8fc3153acf85fd0320c0be5`（605 B）
  - `SHA256SUMS.txt`：`c18dbe37e97a243f338d77434dd891afc486b5db2324c0f48df258b628058d9e`
- 与 `pack-darwin26-boot.sh` 兼容：解压目录顶层直接包含 `HakiosMetal.bundle/`，传 `--gpu2-dir <解压目录>` 即可被 `:439-453` 识别；默认写入 4 进程白名单（`backboardd,SpringBoard,PosterBoard,CollectionsPoster`），不用 artifact 里的 `*\n`。

### A.3 在 macOS 上打出镜像（两种既有流程，均**未在真实 macOS 上由本轮执行**）

两条流程都会在镜像旁写 `boot.img.sha256` + `boot.img.build.json`（`pack_record.py write`），并把先前的旧镜像+旧 sidecar 删掉/覆盖（`pack-darwin26-boot.sh:190-194,1045-1075`；`fetch-ci-and-pack.sh:308-316`）。

**流程 1（推荐：Darwin 26 桌面/触觉镜像）** —— `scripts/pack-darwin26-boot.sh`，选项名以 `--help`（`:49-108`）为准：

```sh
# 1. 下载两份独立 CI artifact（需 gh 已登录）：
gh run download 49946021651 --repo soundmidsummer-cloud/haotian-hakios --dir work/ci-artifact/49946021651
gh run download 49941828204 --repo soundmidsummer-cloud/haotian-hakios --dir work/ci-artifact/49941828204

# 2. 先校验 Kernel artifact 门禁（--built）：
bash scripts/verify-build-gates.sh --built work/ci-artifact/49946021651/haotian-kernel-faff106c50ec25d2dd2202ca73257b493283017a

# 3. 打包（--metal 1 需 --fw-dir 含 gen80000_zap.mbn/gmu/sqe/aqe，H-84 硬门禁；
#    若当前分支 HEAD 在 faff106 之后的纯文档提交上，须显式 --allow-different-head，或先 workflow_dispatch 重编 kernel-macos.yml）：
bash scripts/pack-darwin26-boot.sh --metal 1 \
  --artifact-dir work/ci-artifact/49946021651/haotian-kernel-faff106c50ec25d2dd2202ca73257b493283017a \
  --gpu2-dir work/ci-artifact/49941828204/haotian-gpu2-metal-arm64e-6c47f39c0f15616b8f1472f4cda181fcfce15c02 \
  --fw-dir work/fw \
  --fb-console-keep 0 \
  --allow-different-head \
  --out work/darwin26/boot-darwin26-metal1.img
# 成功结尾打印：READY: <OUT_IMG> / boot-args: <CMDLINE> / fastboot boot "<OUT_IMG>"
# 同时在 <OUT_IMG> 旁写 <OUT_IMG>.sha256 与 <OUT_IMG>.build.json
```

- 默认 `--metal 0`（`:34,167-172`）；`--fb-console-keep` 默认 `0`（`:44,98-100,184-187,877-882`）；haptics 默认开启（`ENABLE_HAPTICS=1`，`:122,870-875`，追加 `cs35l43=5`；`--no-haptics` 关）；`--metal 1` 自动追加 `dpu_flip=1`（`:815-826`）与 `dpu_scale=1`（`:827-846`）及 `pandora_tu_debug=nocb th_trip=850 th_clear=780 th_critical=1020 th_period_ms=500`（`:848-869`）。
- 信任检查（`:252-305`）：artifact 有 `build-manifest.json` 时要求 `build.ok==true`、`mach.development.bcm2837`/`loader.efi`/`OpenDuet.bin` 的 sha256+bytes 等于 manifest `build.artifact_file_sha256`；manifest `git.head != repo HEAD` 默认中止（exit 1），`--allow-different-head` 才放行并记入 `artifact.allow_different_head=true`。
- **默认输出路径**：省略 `--out` 时为 `work/darwin26/boot-darwin26-metal${METAL_MODE}.img`（`:191,965`）——与 `boot-now.sh` 的默认路径**不同**（见 B.1），务必显式 `--out` 且之后始终显式 `--img`。
- **HEAD 前进后的处理（当前即为此情形）**：`kernel-macos.yml` 的 `push.paths` 不含 `docs/`（`.github/workflows/kernel-macos.yml:18-35`），`faff106` 之后的 `6de88bb`..`3947d63` 及 A-12.2 均为文档提交，未触发新内核构建。因此用 run `49946021651`（`manifest.head = faff106`）在当前分支 HEAD 上打包时，有两种合规方式：① 显式传 `--allow-different-head`（`build.json` 记录 `head_matches_repo=false, allow_different_head=true`，且 `record.repo.head` 绑定当前 HEAD）；② 若需要 `head_matches_repo=true`，先在当前 HEAD 上通过 `workflow_dispatch` 重跑 `kernel-macos.yml` 并改用新 run ID/artifact。任何情况下 `record.repo.head` 必须等于**打包时**仓库 HEAD，`boot-now.sh`/`--pack` 的 `verify` 才通过。
- 该脚本要求 artifact 的 `darwin26-arm64e/haptic_check`（`REQ_D26`，`:311-323`），并把它装到 Darwin 启动树 `bin/haptic_check`（`:429-430`，即启动后 `/hakios/bin/haptic_check`）。
- `--console-log "NAMES"`（`:82,148,526-528`）把 `/hakios/lib/libhakios-console.dylib <NAMES>` 追加进 `/etc/inject.conf`（诊断用，未真机验证）。

**流程 2（OpenLaunchd 级别 B 镜像）** —— `scripts/fetch-ci-and-pack.sh`：

```sh
# 前置：gh 已登录；upstream/bootloader/out/haotian/dump（或 out/mivendor/dump）已从手机采集过一次
#       （没有 dump 时脚本在完成下载/校验后打印 NOTE 并 exit 0，不打包：fetch-ci-and-pack.sh:166-176）
bash scripts/fetch-ci-and-pack.sh --run-id 49946021651
# 产物：upstream/bootloader/out/haotian/boot.img (+ .sha256 + .build.json)，结尾打印
#   READY / boot.img sha256 / manifest head (workflow run 49946021651) / build record / boot-now 提示（:319-325）
```

- 选项仅 `--run-id ID`、`--branch BRANCH`、`--keep-config`（`:8,21-28`）。信任检查：artifact 必须带 `build-manifest.json`，`git.head == gh run view <id> headSha`、`build.ok==true`、`build.ci_run_id == RUN_ID`（`:59-95`）；`OpenDuet.bin`/`launchd`/`root.img` 必需（`:116-122`）；SHA-256 逐项核对（`:124-160`）；重建 `root.img` 时把 artifact 顶层 `haptic_check` 回填为 `/sbin/haptic_check`（0755；`:249-261`）。
- 该流程会用 `Platform.OpenCore pack` 重打 OpenCore EFI 镜像，**不经过** `pack-darwin26-boot.sh` 的 boot-args 组装；该镜像的 boot-args 是否含 `cs35l43=5` 在仓库中无记载 → 级别 B 启动后必须先看到内核 `cs40l26: LIVE Darwin haptics active` 才算前置成立（见 C.8，未验证）。

**合成夹具验证（非真实打包）**：A-12.1 在 `work/tmp/a121-device/fixture/` 走完整链（`pack_record.py write` → `verify` PASS → `--pack` PASS → `sha256sum -c` OK；破坏字节/错 sha/改 manifest/过期 HEAD 均 FAIL）；A-12.2 复跑 `pack_record.py selftest`（22 passed / 0 failed）与 `--static` PASS。**这些只证明工具链正确，不证明任何真实镜像。**

### A.4 发送（`boot-now.sh` / `fastboot boot`）前必须在打包机上逐项通过的验收检查

设 `IMG=<实际 boot.img 绝对路径>`，`ART=<该镜像的 Kernel artifact 目录>`，`REPO=<当前 haotian/phase1-shell-bringup 检出>`：

1. 镜像校验和（与记录一致；`boot.img.sha256` 格式是 `<64hex>  boot.img\n`，与 `sha256sum -c` / `shasum -a 256 -c` 兼容）：
   ```sh
   (cd "$(dirname "$IMG")" && sha256sum -c "$(basename "$IMG").sha256")   # 期望: boot.img: OK（macOS: shasum -a 256 -c boot.img.sha256）
   ```
2. 记录自洽 + 输入/artifact manifest 交叉核对 + repo 头新鲜度（`--repo` 必给；记录里的 `repo.head` 必须等于 `REPO` 当前 HEAD）：
   ```sh
   python3 scripts/pack_record.py verify --img "$IMG" --repo "$REPO"     # 期望末行: == pack record: PASS ==
   bash scripts/verify-build-gates.sh --pack "$(dirname "$IMG")"         # 期望末行: == build gates (pack): PASS ==
   ```
   手上没有 `verify` 整段输出时，`--pack` 是最低要求（它就是 `pack_record.py verify --img DIR/boot.img --repo <repo> --gates` 的包装，`scripts/verify-build-gates.sh:41-65`）。**任一 FAIL 不得发送。**
3. 打开 `$IMG.build.json` 人工核对以下字段（使用 run `49946021651` 时，除非你用新 dispatch 重编了更新的 kernel run）：
   - `schema == 1`、`tool == "pack_record.py"`、`producer == "pack-darwin26-boot.sh"`（或 `"fetch-ci-and-pack.sh"`）、`recorded_at` 为 UTC；
   - `boot_img.sha256`/`bytes`/`name` 与实际文件一致；
   - `artifact.manifest_head == "faff106c50ec25d2dd2202ca73257b493283017a"`、`artifact.ci_run_id == "49946021651"`、`artifact.manifest_sha256 == "e972796b04d6a3f7156244dc8747af3e8b34959b973f43d3530045e80371319d"`、`artifact.patch_count == {"kernel":75,"opencore":7}`；
   - 在 `faff106` 之后的纯文档 HEAD 上打包时：`artifact.head_matches_repo == false`、`artifact.allow_different_head == true`（若重新 dispatch 编了当前 HEAD 的 kernel，则应为 `true` / `false`）；
   - `inputs.kernel.sha256 == 1adb5b41…`（以 `build-manifest.json` 64 位值为准）、`inputs.loader.sha256 == fa280676…`、`inputs.open_det.sha256 == f7c1d1f4…`；
   - `repo.head` 等于打包时当前分支 `git rev-parse HEAD`；
   - **独立核对 GPU2**：若打包传入 `--gpu2-dir`，另核对 `SHA256SUMS.txt` 与 artifact `17066535929`（`HakiosMetal` `5c9c2c14…`、`libvulkan_freedreno.dylib` `8d46c284…`），并填入 D.1 会话头。
4. boot-args（`$IMG.build.json` 的 `cmdline` 或 pack 脚本结尾 `boot-args:` 行）：
   - **必须包含** `metal=1`、`cs35l43=5`、`dpu_flip=1`、`dpu_scale=1`、`ufs_probe=4 root_apfs=ufs_darwin`、`cpus=8`、`touchscreen=1 buttons=1 backlight=2 thermal=2 scmi_perf=2 scmi_perf_doorbell=2`；
   - **必须不含** `fb_console_keep=1`（默认即不出现；等价写法一个也没有）；含 `fb_console_keep=0` 也可接受，但脚本默认不会写它；
   - `bt=2 bt_peri=1` 只在 `--fw-dir` 顶层存在 5 个 WCN7861 固件（或 `--bt`）时才自动出现（`:883-919`）——本轮触觉测试不依赖蓝牙，不要求；
   - 参考：`scripts/pack-darwin26-boot.sh --metal 1`（无 `--fw-dir`、无 `--extra-args`、`--fb-console-keep 0`）应产生的完整 cmdline（按 `:805-921` 推演）：
     ```
     -v console_screen=1 console_scale=2 crash_console=1 launchd_unsecure_cache=1 ignition_level=1 unentitled_ios_sim_launch=1 exec_env=backboardd,SpringBoard:CA_DISABLE_SECURE_INDICATOR=1 cpus=8 rd=md0 ufs_probe=4 root_apfs=ufs_darwin scmi_perf=2 scmi_perf_doorbell=2 backlight=2 thermal=2 buttons=1 touchscreen=1 metal=1 adreno8=14 adreno8_preempt=1 dpu_flip=1 dpu_scale=1 pandora_tu_debug=nocb th_trip=850 th_clear=780 th_critical=1020 th_period_ms=500 cs35l43=5
     ```
   - 若本行与你的 `cmdline` 不同，以实际记录为准并查明原因（例如是否误传 `--extra-args`/`--no-haptics`/`--fb-console-keep 1`/`--fw-dir`）。
   - 注意 `pack_record.py write` 的 `--cmdline` 是可选参数：不传/传空也会写成功并通过 `verify`。所以 **cmdline 必须人工看**，不能只看 `verify` PASS。
5. 来源身份：`build-manifest.json` 的 `git.branch/head` 与 artifact 名称 `haotian-kernel-faff106c…` 对应 `faff106`（A-12.1 最终代码/脚本修正提交），GPU2 artifact `haotian-gpu2-metal-arm64e-6c47f39c…` 对应 `6c47f39`。`boot.img` 本身不入库（`.gitignore` 排除 `work/`、`*.img`），指纹只靠 `*.sha256`/`*.build.json` 与 D 节模板在测试时落账。

### A.5 已替代的历史 artifact（仅留作溯源对照，不再用于新打包）

- Kernel run `49776335958`（HEAD `6c47f39`，artifact `16987868158`，manifest `c1e7b5bf…`，kernel `1cae9a4f…`）：已被 `faff106` 的 run `49946021651`（artifact `17067990808`）替代。
- Kernel run `49772375219`（HEAD `0953915`，artifact `16987053813`，manifest `30bde134…`，kernel `71aa5e6f…`）：更早历史版本，不再推荐使用。

---

## B. 安全 RAM 启动流程（零持久写入）

红线（每次上机前口头确认，写入测试记录）：

- **只允许** `fastboot boot <boot.img>`（由 fastboot 把镜像放进 RAM 引导）。**绝不**：`fastboot flash`（任何分区）、`fastboot erase`、`fastboot -w`、`fastboot set_active` 作为"修复"以外的目的、任何 `dd`/写 `/dev/block`、碰 EFS/persist/NV/UFS 分区、`adb` 写入。
- 本手册不涉及解 BL 锁、不涉及 `fastboot flashing unlock`。
- 设备须电量充足（建议 ≥ 50%；`fastboot boot` 后到回 Android 期间不要拔线/断电）。
- 任何异常（黑屏、花屏卡死、fastboot 不回、反复重启）：直接 **`fastboot reboot`**（或长按电源 10s+）回 Android；不要尝试刷任何东西。若停在 bootloader 且 Android 起不来（失败启动可能把 slot 标为 unbootable），`boot-now.sh:15-17` 给出恢复：`fastboot --set-active=a && fastboot continue`（应是唯一允许的 slot 操作，且仅在回不去 Android 时）；仍不行就 `fastboot reboot`。

### B.1 准备（打包机/主机）

1. `adb devices` 必须恰有一台 `device`（若显示 `unauthorized`，先在手机上点允许 USB 调试）。
2. 按 A.4 逐项通过后才继续。
3. 采集手段就绪（按 C 节的"证据采集"要求）：
   - **外部摄像头**对屏幕拍摄（HakiOS 启动后没有 adb，`watch-screen.py:10-14` 注释；实拍是唯一屏幕证据），建议同时开**外接麦克风**（马达 130 Hz 的嗡嗡声可听见，但**不能替代物理振动观察**）。
   - 可选自动化录屏：`scripts/watch-boot.sh` 会调用 `scripts/watch-screen.py`（需 python + opencv-python/numpy）并走 `Platform.OpenCore boot` 流程，**不是** `fastboot boot` 流程，且本轮未运行、未验证能与 `pack-darwin26-boot.sh` 的镜像配合 → **默认可选、不采用**；采用即手动录屏/拍照。
4. 推荐直接用 `fastboot` 两步（最透明）；脚本封装 `scripts/boot-now.sh` 仅在理解其门禁与默认路径后使用（B.3）。

### B.2 手动流程（推荐）

```sh
adb devices                       # 期望: <serial>  device（仅一台）
adb reboot bootloader             # 手机重启进 fastboot（或关机后 音量下+电源）
fastboot devices                  # 期望: <serial>  fastboot
fastboot boot /abs/path/boot.img  # 唯一的发送命令；约 2 s 后屏幕变化
# —— 从此刻开始录屏/录像 + 记录（C 节 1..10 步）——
# 测试结束：回到 fastboot/系统
fastboot reboot                   # 回 Android（若已进入 HakiOS 桌面且卡住，长按电源强制重启）
```

- 说明：`fastboot boot` 不改写任何分区；失败时设备通常回 fastboot 或重启回 Android。启动 HakiOS 后**没有 adb**，也无法从 HakiOS 侧导出日志；回到 Android 后 `adb` 会自动恢复。
- 记录开始时间（主机时钟）与视频文件名，便于把日志/视频对齐到步骤。

### B.3 可选封装：`scripts/boot-now.sh`（发送前会自动校验记录）

- 用法（`scripts/boot-now.sh:24-26`）：`boot-now.sh [--in-fastboot] [--img FILE] [--allow-unrecorded]`。
- **默认镜像路径**为 `upstream/bootloader/out/haotian/boot.img`（`:20`，即 `fetch-ci-and-pack.sh` 的输出），而 `pack-darwin26-boot.sh` 默认输出 `work/darwin26/boot-darwin26-metal1.img`（`:191,965`）→ **必须显式 `--img <你的镜像>`**，否则脚本会因文件不存在直接退出（`:41`）或校验到另一个旧镜像。
- 在接触 `adb`/`fastboot` 之前（`:44-62`）：
  - `<img>.sha256` 或 `<img>.build.json` 缺失 → `refusing to boot an unrecorded image`，exit 1；**只有 `--allow-unrecorded` 才放行并打印 WARNING（调试专用，任何验收测试都不得使用）**；
  - 两者齐全 → 运行 `python3 scripts/pack_record.py verify --img <img>`（**不带 `--repo`**，所以不校验 repo HEAD 新鲜度，也不打印 note），任一失败即中止（exit 1）；通过后打印 `record: producer=… recorded_at=…`、`record: manifest_head=… ci_run_id=… allow_different_head=…`（`:55-61`）；
  - 然后（除非 `--in-fastboot`）`adb reboot bootloader` 并轮询 `fastboot devices` 最多 20 s（`:64-68`），屏幕/终端倒计时 5→1，打印 `>>> SENDING <<<` 后 `fastboot boot "$IMG"`（`:71-74`），提示 "Android comes back in about 20 s"。
- 因此若用 `boot-now.sh`：先自行跑 A.4 的 `verify --repo` 与 `--pack`，再 `bash scripts/boot-now.sh --img "$IMG"`；**不要**用 `--allow-unrecorded`。

### B.4 可选：`scripts/boot-now.sh` 的拒绝行为（本轮在本机无设备下实测，均在调用 adb 之前退出）

- 镜像不存在 → `no image: run opencore pack first (…)`，rc=1。
- 存在但缺 sidecar → `boot-now.sh: refusing to boot an unrecorded image: missing …sha256 or …build.json`，rc=1。
- 镜像被改 1 字节但 sidecar 是旧的 → `pack_record.py verify` 输出 `FAIL …` → rc=1。

---

## C. 有序 10 步真机验收清单（对应 A-12 验收顺序）

通用判读口径：

- **PASS** 必须同时有：可观察现象（屏幕/物理/日志）+ 证据文件（视频/照片/麦克风录音/文本日志）+ 填好的 D 节记录。贴不出来的"我记得看到了"不算。
- **写 PASS ≠ 物理振动 PASS**：任何工具/日志（包括 `haptic_check: PASS`、内核 `tap N`）只说明软件写入路径通；物理振动必须由人眼/手或视频帧可见的马达位移/机身抖动 + 外接麦克风的 130 Hz 声音共同佐证（单凭麦克风也不能证明马达在振——扬声器/机身共振可能误判，须视频+手摸）。
- 每步填 D 节对应行：`PASS / FAIL / INCONCLUSIVE` + 证据。
- 日志捕获前提（**必须先读**）：默认 `fb_console_keep=0` 时，首帧用户态绘制/翻转前内核控制台在屏上滚动，首帧之后控制台被 `PE_initialize_console(NULL,kPEReleaseScreen)` 停止（`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §1.3），之后 `printf` 既不上屏也不再进 console；`hakios_say`/`hakios_tl`/`kmoutput` 仍进 loader 日志（环形 1 MiB + 头 256 KiB，随内核返回加载器交回，§1.6）。**仓库没有已验证的运行时取回通道**（无串口；`bench`/`BENCH_FOLLOW` 是否可用未验证）。因此本手册的日志捕获采用以下组合，并明确标注各自局限：
  1. **屏幕实拍（主证据，keep=0）**：录下控制台从滚动到"突然停止/被首帧替换"的全过程；0–首帧之间的内核文本可读（含 `cs40l26: LIVE Darwin haptics active`、`AHSFirmwareReadyNotifier registered` 等启动早期行）。
  2. **独立诊断启动 `--fb-console-keep 1`（仅用于看内核日志，不判 UI）**：`pack-darwin26-boot.sh --metal 1 --fb-console-keep 1 --out …-keep1.img`；此时 `show()` 不绘制任何用户态帧，屏上全程滚动内核文本（含运行时 `hakios_say` 行），可看到 `cs40l26: /dev/hakios-haptic opened by userland`、`first non-zero actuator waveform`、`tap N`、`vibration N`、失败行。**该组不能验证桌面/触控/级别 C 的 UI 前提**，只回答"内核侧日志怎么说"（`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §3 的 A 组）。
  3. **`--console-log "NAMES"`（未验证）**：注入 `libhakios-console.dylib`，把被注入进程 stderr 重定向到 `/dev/console`（`pack-darwin26-boot.sh:82,148,526-528`；`docs/FRAMEBUFFER_CONSOLE_BRINGUP.md` §1.6）。`/dev/console` 写入经 `kmoutput` 进 loader 日志；keep=0 释放后不上屏。**仍受 loader 日志取回问题限制**，未真机验证。
  4. **`boot_log=1`/`boot_log_dump=1`（未验证，谨慎）**：经 `--extra-args "boot_log=1 boot_log_dump=1"` 传给内核/`mkxpc`；`mkxpc.c:1966-2023` 中 `boot_log_dump=1` 在下次启动时把上次 `/private/var/log/hakios-boot.log` 打到 `/dev/console`（应在控制台尚在的早期可见），`boot_log=1` 把本进程 stdout/stderr 追加到 `/private/var/log/hakios-boot.log`。**注意**：`pack-darwin26-boot.sh:532` 注释与 `init.c:1187` 表明 `/private/var` 每次启动是全新内存文件系统（除非 `var_apfs`，而 `--var-apfs` 被只读 `ufs_probe=4` 阻断）→ 跨重启是否还留有上次日志**未知**；`FRAMEBUFFER_CONSOLE_BRINGUP.md` §6 也把此项列为"待真机确认"。不要把验收建立在它上面，最多作为额外尝试。
  5. `haptic_check` 自身 stdout：工具会输出到 fd 1，并尝试打开 `/dev/console` 切过去（`docs/HAPTICS_BRINGUP.md` §7.1）；因此在 `--fb-console-keep 1` 的 OpenLaunchd 诊断启动里，工具输出直接显示在屏上可拍（这是级别 B 的首选观察方式）。

### C.1 步骤 1 —— 桌面进入并保持稳定（metal=1，默认 keep=0）

- 动作：B.2 发送后持续观察/录像 ≥ 5 分钟，不触碰。
- 看什么（屏幕）：OpenDuet 四色条纹 → loader 打印 `PLATFORM HAOTIAN`/`DISPLAY 1440 X 3200 AT FC800000` → 内核 16×32 大字日志（可见 `metal=1`、`cs35l43=5`，**不含** `fb_console_keep`）→ 某时刻文本停止滚动/被用户态画面替换 → 出现可辨认的 SpringBoard 画面（锁屏图标/壁纸/主屏/通知/搜索条任一）并保持（不整屏静止撕裂、不重启、不黑屏后无恢复）。
- 判据：PASS = 文本停止后出现可辨认且 5 分钟内保持不变的 SpringBoard 画面（或稳定停留在锁屏/主屏不崩溃、不重启）；FAIL = 全程文本一直滚到结束（无用户态帧呈现，见 `FRAMEBUFFER_CONSOLE_BRINGUP.md` §3 判读 ③）、或黑屏/花屏静止且无画面、或重启循环；INCONCLUSIVE = 出现了画面但无法辨认/被遮挡/不稳定但未重启。
- 说明：这是默认 `keep=0` 下**首次**验证"控制台在首帧释放＋用户态帧上屏"（历史 A-01 视频用的是 `keep=1`，从未验证过 keep=0 的画面）。

### C.2 步骤 2 —— 帧缓冲控制台不再遮挡/默认 keep=0 显示 UI（与步骤 1 同时判读，单独记一行）

- 动作：不重打包，用同一 `--fb-console-keep 0` 镜像。
- 看什么：`build.json.cmdline` 不含 `fb_console_keep=1`（A.4）；屏幕上内核文本在首帧附近**停住**，此后不再有新内核行出现；屏幕上出现的内容不是内核文本。
- 判据：PASS = cmdline 无 `fb_console_keep=1` 且步骤 1 有用户态画面；FAIL = cmdline 含该参数（打包错误，作废重打）；或 cmdline 正确但文本仍在持续滚动（`show()` 未进入绘制分支，属代码/呈现问题）；INCONCLUSIVE = 无法判断文本是否停止（摄像头没拍全）。
- 对照（可选，单独编号记录，**不计入** 1/2 的 PASS）：`--fb-console-keep 1` 诊断启动应全程只有内核文本、无 UI（复现 A-01 现象），用于日志捕获（C.1 前提 2）。

### C.3 步骤 3 —— SpringBoard 无堆 OOM、桌面可交互

- 动作：在步骤 1 的桌面上依次：点/滑一下通知栏或主屏、按电源键亮/灭屏（若可用）、点设置图标（若存在）、返回主屏；观察 2–3 分钟。
- 看什么：屏幕对触控有可见响应（图标高亮/页面切换/下拉）；与 `gpu2-metal` 堆日志（`docs/GPU_HEAP_BRINGUP.md`）相关的期望文本——`patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch` 已由 gpu2-metal 工作流 run `49941828204`（macOS arm64）编译进 `HakiosMetal`（artifact id `17066535929`，`HakiosMetal` sha256 `5c9c2c14…`），但**尚未上机**；本次镜像是否出现 `heap created #N`/`optimized=`/`heap fallback ok` 新字段取决于打包时 `--gpu2-dir` 是否传入含 0003 的 gpu2 bundle（未传入时只能看到既有行如 `native-metal: heap texture refused: heap texture: OutOfMemory(Heap)`、`native-metal: heap texture made apart (…)`）。传入含 0003 的 bundle 后按 `docs/GPU_HEAP_BRINGUP.md` §9 判读表：`native-metal: heap created #N: size 131072 (heap 131072) …`、`native-metal: heap texture refused: 122x122 pf 80 usage 5 mips 1 (size 69632 align 4096) in a heap of 131072, 69632 used, 131072 allocated, 61440 available …; optimized=1 …`、`native-metal: heap fallback ok (N so far)` / `native-metal: heap fallback standalone failed (N so far)`。
- 判据：PASS = 触控有可见响应且前台应用可切换（≥3 次不同操作均响应），未出现白屏/灰屏/卡死；FAIL = 触控无任何响应/白屏死机/SpringBoard 重启；INCONCLUSIVE = 画面可见但只验证了 1 种操作，或无法区分卡顿与静止。
- 注：本步与 C.1 是触觉级别 C 的**前置**——若桌面不可交互，"系统触觉不工作"不能归因于触觉链路。

### C.4 步骤 4 —— 系统触觉事件已生成（日志观测点）

- 动作：在步骤 3 的操作中，优先做已知会触发触觉反馈的系统动作：键盘按键（若可弹出输入法）、长按主屏图标/文字、开关（设置里的 UISwitch，若可进设置）、滑动返回主屏、拨动静音/响铃开关（若可用）、长按电源/音量键。
- 逻辑（`docs/HAPTICS_BRINGUP.md` §1/§4）：iOS 侧 `com.apple.audio.hapticd`/`CoreHaptics` 产生事件 → VirtualAudio（AID8023）路由到 `HakiosAudio` 的 `Actuator` 对象 → `audio_plugin.c` 写 `/dev/hakios-haptic`。软件日志上"事件已生成并被 HAL 接住"的最早直接证据是 HAL 的 Actuator 打开行：
  - 期望（成功）：`hakios: audio: actuator opened /dev/hakios-haptic: haptics go to the motor driver`（仅日志；`patches/kernel-0073`，字符串已确认编入 `HakiosAudio ce2973f4…`）
  - 失败分支：`hakios: audio: actuator opened without /dev/hakios-haptic (errno N): haptics will not be felt`
  - 写入：每帧写成功/失败路径——`hakios: audio: the actuator plays: N frames, peak P of 32768`（首次非零峰值见 `docs/HAPTICS_BRINGUP.md` §7.6.2 L2）；写失败（新）：`hakios: audio: actuator write failed (errno %d)`（`kernel-0076`，已确认编入 `HakiosAudio`）。
- 捕获难点：这些是 `HakiosAudio` 用户态日志（平台 stdout/stderr，去向取决于 OpenLaunchd/init 把用户态日志导到哪里——仓库未记载在 keep=0 真机上如何取回；`--console-log "SpringBoard backboardd"` 只注入指定进程，`HakiosAudio` 在音频服务进程里，能否同样注入未验证）。所以本步在 keep=0 下大概率只能"未观察到（INCONCLUSIVE）"，需要在诊断启动（keep=1 或 `--console-log` 可用时）或 loader 日志取回后补判。
- 判据：PASS = 上述 `actuator opened …` 或 `the actuator plays:` 行被拍到/取回；FAIL = 出现 `actuator opened without /dev/hakios-haptic (errno …)`（说明 HAL 起 io 时节点不可用，转 C.6/C.7）；INCONCLUSIVE = 日志无法观察（**不得**据此判触觉失败；转 C.8 级别 B 独立验证内核侧）。

### C.5 步骤 5 —— HakiosAudio 接收到 Actuator I/O（`the actuator plays:`）

- 动作：同 C.4（持续操作 30 s 以上，覆盖多种动作）。
- 看什么：`hakios: audio: the actuator plays: …`（有帧数/峰值）；以及内核侧对应行（若日志可拍）`cs40l26: first non-zero actuator waveform (peak=%u, frames=%llu)`（`kernel-0069`）、`cs40l26: /dev/hakios-haptic opened by userland`（用户态首次成功打开）。
- 判据：PASS = 出现 `the actuator plays:` 且出现内核 `first non-zero actuator waveform`（或至少其一 + 物理振动证据）；FAIL = 有 `the actuator plays:` 但内核完全无 `first non-zero …`（写入未到达驱动实例，按 HAPTICS §7.6.2 L2 处理）；INCONCLUSIVE = 日志不可观察。
- 若 `first non-zero` 后紧跟 `cs40l26: actuator waveform below threshold (peak=%u), not played`（`kernel-0076`，仅打印一次）→ 说明系统输出峰值 1..64 被门限（`CS40_SILENT_BELOW=64`）丢弃，判 FAIL（软件层有事件但驱动按设计不发声），按 HAPTICS §7.6.2 L3 记录。

### C.6 步骤 6 —— `/dev/hakios-haptic` 被打开（节点 + open）

- 动作：同 C.4/C.5。
- 看什么：内核 `cs40l26: /dev/hakios-haptic opened by userland`（`patches/kernel-0069:95`）；若用 `haptic_check` 则工具侧 `haptic_check: open /dev/hakios-haptic fd=N` 或 `haptic_check: open /dev/hakios-haptic failed: errno=2`（ENOENT=节点不存在）/`errno=6`（ENXIO=驱动不 live，`kernel-0076`）。
- 判据：PASS = 看到 `opened by userland`（系统路径）或工具 `fd=N`（级别 B）；FAIL = 工具 `open failed: errno=2`（`cs35l43=5` 未传或驱动早退，回查启动早期 `cs40l26: LIVE Darwin haptics active (…)` / `cs40l26: armed (…)` / `holding CS40L26A in reset`）；INCONCLUSIVE = 无日志。

### C.7 步骤 7 —— CS40L26A 写入成功（`tap N` / `vibration N`，无失败行）+ 物理振动

- 动作：继续在桌面/键盘/开关/长按上操作；人眼/手感受机身振动，摄像头拍机身或至少录下声音。
- 看什么（内核，`docs/HAPTICS_BRINGUP.md` §7.6.2 L4/L5）：
  - 成功路径：`cs40l26: tap %u (peak %u)`（短 32 ms tap，`kernel-0068:727`）、`cs40l26: vibration %u (peak %u, max %u ms)`（持续 LOOP，`:741`）；硬件发声时人耳可听到 130 Hz 蜂鸣（短促"嗒/嗡"）。
  - 失败路径：`cs40l26: tap write failed (dur=%u mbox=%u)`（`kernel-0074`）、`cs40l26: vibration write failed (dur=%u mbox=%u)`（`kernel-0076`）、`cs40l26: mbox %s (%#x): I2C NACK`、`cs40l26: mbox %s (%#x) did not clear (rb=%#x)`、`cs40l26: %s: holding CS40L26A in reset`、`cs40l26: stopped (%u taps, %u vibrations, %u capped)`。
- 判据：PASS = 出现 `tap N`/`vibration M` 且无任何失败行，**且**视频/人眼确认机身实际振动（+ 麦克风 130 Hz 声为旁证）；FAIL = 出现失败行，或出现 `tap/vibration` 但物理上完全无振动（法/硬件层，按 L5）；INCONCLUSIVE = 只有日志无物理观察，或只有物理感觉而日志不可见（后者可暂记 INCONCLUSIVE，待 C.8 级别 B 交叉验证）。

### C.8 步骤 8 —— `haptic_check` 独立测试（级别 B，不依赖桌面/HAL）

- 工具：`tools/haptic_check.c`（`haptic_check [tap | hold [MS] | seq [N]]`，默认 `tap`；exit code：0 成功、2 open 失败、3 write 失败或短写/自检失败、4 用法、5 超时；每次运行 ≤3 s、≤5 脉冲、hold ≤500 ms，`docs/HAPTICS_BRINGUP.md` §7.1）。
- 期望工具输出（`tools/haptic_check.c` 源码实测字符串，全部前缀 `haptic_check: `）：
  - 开头：`/dev/hakios-haptic mode=<tap|hold|seq> [arg=N]`；
  - open 成功：`open /dev/hakios-haptic fd=N`；失败：`open /dev/hakios-haptic failed: errno=N (is the kernel running with cs35l43=5 and the driver live?)` + `FAIL open /dev/hakios-haptic`（exit 2）；
  - `tap`：`tap 130 Hz sine, frames=1536 bytes=3072 peak=8000 rate=48000Hz` → `tap sine write 1: wrote 3072/3072 bytes (1536 frames)` → `tap silence write 1: wrote 1920/1920 bytes (960 frames)` → `close /dev/hakios-haptic`；
  - `seq 3`：`seq taps=3 gap_ms=250 tap_frames=1536 tap_bytes=3072 peak=8000` → 三轮 `seq sine write i: wrote 3072/3072 bytes (1536 frames)` + `seq silence write i: wrote 1920/1920 bytes (960 frames)` → `seq summary: taps_ok=3 failed=0` → `close /dev/hakios-haptic`；
  - `hold 300`：`hold 130 Hz sine, ms=300 chunks=30 chunk_frames=480 chunk_bytes=960 peak=8000 pace_ms=10` → 30 行 `hold chunk i: wrote 960/960 bytes (480 frames)` + `hold silence chunk 31: wrote 960/960 bytes (480 frames)` → `hold summary: chunks_ok=31 bytes_ok=29760 failed=0` → `close /dev/hakios-haptic`；
  - 失败：`FAIL <what> write failed: errno=N`（如 `FAIL tap sine write write failed: errno=6`）或 `FAIL <what> short write: N of M bytes`（exit 3）、`FAIL sine table peak is N, not 8000`（exit 3）、`FAIL timeout: elapsed N` / `FAIL timeout: sleep failed, errno=N`（exit 5）、`FAIL usage`（exit 4）；
  - 末行：成功 `haptic_check: PASS`（exit 0）；失败分支无 PASS 行、直接以非零码退出。
- **推荐路径（仓库文档记载，未真机验证）**：用**原始 CI artifact 的 `root.img`**（`a77c94d6…`）经 `fetch-ci-and-pack.sh`（A.3 流程 2）打出的 OpenLaunchd 镜像启动到 `#` Shell（`docs/HAPTICS_BRINGUP.md` §7.2、§7.6.4 P2），然后：
  ```
  run /sbin/haptic_check tap
  run /sbin/haptic_check seq 3
  run /sbin/haptic_check hold 300
  ```
  （`run` 把后面的词作为 argv 传给程序；与 QEMU 冒烟 `run /sbin/pac_check` 同机制。也可把同样几行写进 OpenLaunchd 镜像的 `/etc/opencore/startup`，对应 `EFI/OC/Tools/startup.sh`，实现开机自动逐条执行。）
  **前置必须确认**：该 OpenLaunchd 镜像启动后，屏幕/日志出现 `cs40l26: LIVE Darwin haptics active`（即 boot-args 含 `cs35l43=5`）且能打开 `/dev/hakios-haptic`；该流程下 boot-args 是否含 `cs35l43=5` 仓库无记载，**未验证**；若 `open failed: errno=2`，先核对 boot-args/驱动启动日志，不要直接判工具失败。
- **备选路径**：`scripts/pack-darwin26-boot.sh` 把 `darwin26-arm64e/haptic_check` 装进 Darwin 26 启动树 `/hakios/bin/haptic_check`（`:429-430`）；但 Darwin 26 桌面启动后如何取得交互 shell/如何经 `--launchdaemons DIR` 的 LaunchDaemon 作业调用，仓库只在 `HAPTICS_BRINGUP.md` §7.2/§7.6.4 第 9 步 记为"已安装、整条路径未验证"。没有可信入口时不要把它当作可执行路径。
- 看什么（内核，按 `docs/HAPTICS_BRINGUP.md` §7.6.2 L1→L6）：
  - `tap`（1536 帧 3072 B 正弦 peak 8000 + 960 帧 1920 B 静音）：`cs40l26: first non-zero actuator waveform (peak=8000, frames=…)` → `cs40l26: tap N (peak 8000)`；**不应**出现 `below threshold`（8000 > 64）或 `vibration`；
  - `seq 3`：`tap` 逐个递增（`tap 1..3` 视基线计数）；
  - `hold 300`：应有 `tap N` 及 `cs40l26: vibration M (peak 8000, max 1000 ms)`（进入 LOOP），末了可有 `stopped (…)`（若 `K capped>0` 是 1000 ms 上限截断，属预期）；
  - 失败行：`tap write failed`/`vibration write failed`/`I2C NACK`/`did not clear`/`holding CS40L26A in reset`。
- 物理：马达应明显振动 3 次脉冲（tap/seq）或一次短持续（hold）；视频拍机身 + 外接麦克风录 130 Hz。
- 判据：PASS = 三次运行均 `haptic_check: PASS`（exit 0）+ 对应内核 `tap`/`vibration` 行 + 无失败行 + 物理振动可见/可感（视频+麦克风）；FAIL = 工具非 0 或内核失败/门限行或物理无振动；INCONCLUSIVE = 工具 PASS 但物理未观察/未录像，或日志不可见。
- 解读：级别 B PASS 只证明"内核 PCM→`cs40l26`→马达"这条链；若级别 B PASS 而桌面级别 C 仍不振动 → 断点在 HAL 路由/触觉事件（回 C.4/C.5）。

### C.9 步骤 9 —— 键盘 / 开关 / UI 长按触觉（级别 C）

- 动作（逐一做并分别记行）：① 键盘按键（若有输入框可弹键盘：点搜索框/密码框）；② 系统开关（设置 → 任一 UISwitch，若可进设置；或控制中心）；③ 主屏图标/文字长按（进入抖动/编辑态的长按）；④ 返回主屏的手势/Home 条上滑。
- 看什么：物理振动（短促 tap；长按进入编辑时可能有持续 buzz）；HAL 日志 `the actuator plays:`/`actuator opened …`（若可捕获）；内核 `tap N`/`vibration M`；无 `below threshold`、无写失败、无 `holding … in reset`。
- 判据：PASS = 键盘、开关、长按三类**均**有物理触觉反馈，且多次重复（每类 ≥3 次）无失效；FAIL = 任一类无反馈或重复后失效；INCONCLUSIVE = 桌面无法进入这些界面（如进不了设置 → 开关项无法测，记 INCONCLUSIVE 并注明原因，不替代验收）。
- 风险：iOS 触觉服务（`com.apple.audio.hapticd` / CoreHaptics）需要 `AHSFirmwareReadyNotifier` 已注册（内核视频已证）且 VirtualAudio 把 Actuator 选为触觉设备（未证）；若所有系统动作都无振动且 C.4 无 `actuator opened`，按 `HAPTICS_BRINGUP.md` §4 步骤 2 查路由（`/Library/Audio/Tunings/AID8023`、`/product/audio` 节点、HAL 属性缺失）。

### C.10 步骤 10 —— 冷启动复测

- 动作：测试后 `fastboot reboot` 回 Android（或长按电源），等 30 s，确认 Android 正常；**重新执行 B.2**（同镜像或重新打包但 boot-args 相同）第二次冷启动；重复 C.1–C.9 的关键项（至少：桌面稳定、键盘+长按+开关各 1 次物理振动、`haptic_check tap`/`hold 300` 各 1 次）。
- 判据：PASS = 二次冷启动后桌面稳定且触觉复现（无"一次通二次失效"）；FAIL = 二次不振动/不稳定；INCONCLUSIVE = 未做二次冷启。
- 同时记录是否有异常发热、持续震动、异常长振（热预算/软关断保护：`cs40l26: heat>…`/`stopped` 行）。

---

## D. 触觉记录模板（级别 B / C）

> 填写规则：
> - 每一行必须有证据文件（视频/照片/音频/日志文本）与判定；**没有证据 = INCONCLUSIVE，不得写 PASS**。
> - "写 PASS ≠ 物理振动 PASS"：`haptic_check: PASS` 或日志 `tap N` 只算"软件写入成功"；**物理振动**一列必须由视频/实拍/手摸确认（+ 麦克风 130 Hz 旁证）。
> - **H-147、H-148 为保留给真实设备运行的新编号，本轮（无设备）不得预填为已验收**；下表 H-147/H-148 的结果格保持 `待填（本轮未执行）`。每次真实运行由协调者分配编号（如 H-147、H-148…）后替换本表副本。

### D.1 会话头（每次上机填一份）

| 字段 | 值 |
|---|---|
| 测试编号（H-___） | 待填（本轮未执行） |
| 日期 / 操作者 | 待填 |
| 设备序列号 / Android 版本 / 电量% | 待填 |
| 镜像路径 | 待填 |
| `boot.img` sha256 / bytes（取自 `.sha256`，并填 `sha256sum -c` 结果） | 待填 |
| `boot.img.build.json`：`producer` / `recorded_at` | 待填 |
| `artifact.manifest_head` / `artifact.manifest_sha256` / `artifact.ci_run_id` / `artifact.patch_count` | 待填（预期 `faff106…` / `e972796b…` / `49946021651` / 75+7，以实测为准） |
| `inputs.kernel.sha256` / `inputs.loader.sha256` / `inputs.open_det.sha256` | 待填（预期 `1adb5b41…` / `fa280676…` / `f7c1d1f4…`，64 位全值取自 `build.json`） |
| GPU2 artifact id / run id / `HakiosMetal` sha256（独立于 Kernel，`--gpu2-dir` 传入时必填） | 待填（预期 `17066535929` / `49941828204` / `5c9c2c14…`） |
| `repo.head` / `worktree_clean` / `allow_different_head` | 待填（打包时当前分支 HEAD / `true` / `true` 或重编后 `false`） |
| `cmdline` 全文（含是否出现 `fb_console_keep`） | 待填 |
| `--pack` 门禁结果（PASS/FAIL）与时间 | 待填 |
| `adb devices` / `fastboot devices` 输出 | 待填 |
| 发送时刻（主机时间）/ 视频文件名 / 音频文件名 | 待填 |
| 是否使用 `boot-now.sh`（及 `--img`）/ 是否使用 `--allow-unrecorded`（必须为"否"） | 待填 |
| 日志捕获方式（屏幕实拍 / `--fb-console-keep 1` 诊断启动 / `--console-log` / `boot_log` / loader 日志取回） | 待填 |

### D.2 级别 B 记录表（`haptic_check`，OpenLaunchd 路径；H-147 保留，本轮未执行）

| 字段 | 用例 B-1：`run /sbin/haptic_check tap` | 用例 B-2：`run /sbin/haptic_check seq 3` | 用例 B-3：`run /sbin/haptic_check hold 300` |
|---|---|---|---|
| 测试编号 / 日期 / 操作者 | 待填（H-147 保留，本轮未执行） | 待填（本轮未执行） | 待填（本轮未执行） |
| 镜像路径 + boot.img sha256 + manifest head / ci_run_id | 待填 | 待填 | 待填 |
| 启动方式（原始 artifact `root.img` → OpenLaunchd `#`）与 boot-args 是否含 `cs35l43=5` | 待填 | 待填 | 待填 |
| 启动早期是否见 `cs40l26: LIVE Darwin haptics active` / `AHSFirmwareReadyNotifier registered` | 待填 | 待填 | 待填 |
| 工具 stdout 全文（`haptic_check: open … fd=`、`… write … wrote N/N bytes`、`… PASS/FAIL`） | 待填 | 待填 | 待填 |
| 工具退出码（0/2/3/4/5） | 待填 | 待填 | 待填 |
| 内核日志：`/dev/hakios-haptic opened by userland` / `first non-zero actuator waveform (peak=…, frames=…)` | 待填 | 待填 | 待填 |
| 内核日志：`tap N (peak …)` / `vibration M (peak …, max … ms)` / `stopped (…)` | 待填 | 待填 | 待填（预期有 `tap N` + `vibration M`） |
| 内核失败/门限行（`tap write failed`/`vibration write failed`/`below threshold`/`I2C NACK`/`holding … in reset`） | 待填（预期：无） | 待填（预期：无） | 待填（预期：无） |
| **物理振动**（视频文件名 + 帧/时间点；外接麦克风 130 Hz 音频文件名 + 时间点；手摸感受） | 待填 | 待填 | 待填 |
| 软件写入判定（PASS/FAIL） | 待填 | 待填 | 待填 |
| **物理振动判定**（PASS/FAIL/INCONCLUSIVE） | 待填 | 待填 | 待填 |
| 总判定（PASS/FAIL/INCONCLUSIVE）+ 备注 | 待填（本轮未执行） | 待填（本轮未执行） | 待填（本轮未执行） |

### D.3 级别 C 记录表（Darwin 26 桌面系统触觉；H-148 保留，本轮未执行）

| 字段 | 用例 C-1：键盘按键 | 用例 C-2：系统开关（设置/Switch） | 用例 C-3：主屏长按（图标/文字） | 用例 C-4：返回主屏/上滑手势 | 用例 C-5：冷启动后复测（键盘+长按+开关各 1 次） |
|---|---|---|---|---|---|
| 测试编号 / 日期 / 操作者 | 待填（H-148 保留，本轮未执行） | 待填（本轮未执行） | 待填（本轮未执行） | 待填（本轮未执行） | 待填（本轮未执行） |
| 镜像路径 + boot.img sha256 + manifest head / ci_run_id | 待填 | 待填 | 待填 | 待填 | 待填 |
| boot-args（cmdline 全文或摘要；确认无 `fb_console_keep=1`、有 `metal=1 cs35l43=5 dpu_flip=1 dpu_scale=1`） | 待填 | 待填 | 待填 | 待填 | 待填 |
| 桌面状态（步骤 1–3 结果摘要：是否稳定/可交互/无 OOM） | 待填 | 待填 | 待填 | 待填 | 待填 |
| 动作（命令/手势/界面路径）与重复次数 | 待填 | 待填 | 待填 | 待填 | 待填 |
| 屏幕观察（视频文件名 + 时间点：看到什么界面/响应） | 待填 | 待填 | 待填 | 待填 | 待填 |
| 物理振动观察（视频帧/时间点、手摸、麦克风 130 Hz 音频文件） | 待填 | 待填 | 待填 | 待填 | 待填 |
| HAL 日志（`hakios: audio: Actuator …` / `actuator opened /dev/hakios-haptic: haptics go to the motor driver` / `actuator opened without /dev/hakios-haptic (errno N)` / `the actuator plays: …` / `actuator write failed (errno N)`） | 待填 | 待填 | 待填 | 待填 | 待填 |
| 内核日志（`opened by userland` / `first non-zero actuator waveform` / `below threshold (peak=…)` / `tap N` / `vibration M` / `tap write failed` / `vibration write failed` / `holding … in reset` / `stopped (…)`） | 待填 | 待填 | 待填 | 待填 | 待填 |
| `haptic_check` 交叉验证（若可运行：stdout 末行 + 退出码） | 待填 | 待填 | 待填 | 待填 | 待填 |
| 判定（PASS/FAIL/INCONCLUSIVE） | 待填（本轮未执行） | 待填（本轮未执行） | 待填（本轮未执行） | 待填（本轮未执行） | 待填（本轮未执行） |
| 备注（界面不可达/日志不可见原因等） | 待填 | 待填 | 待填 | 待填 | 待填 |

### D.4 步骤级记录表（A-12 验收顺序 1..10，一次启动一行）

| 步骤 | 判定（PASS/FAIL/INCONCLUSIVE） | 关键观察（屏幕/物理/日志摘要） | 证据文件 | 备注 |
|---|---|---|---|---|
| 1 桌面进入并保持稳定 | 待填（本轮未执行） | | | |
| 2 控制台不遮挡 / 默认 keep=0 显示 UI | 待填（本轮未执行） | | | |
| 3 SpringBoard 无堆 OOM / 可交互 | 待填（本轮未执行） | | | |
| 4 系统触觉事件生成（`actuator opened …`） | 待填（本轮未执行） | | | |
| 5 HakiosAudio 接收（`the actuator plays:` / `first non-zero …`） | 待填（本轮未执行） | | | |
| 6 `/dev/hakios-haptic` 被打开 | 待填（本轮未执行） | | | |
| 7 CS40L26A 写入成功（`tap`/`vibration`，无失败行）+ 物理振动 | 待填（本轮未执行） | | | |
| 8 `haptic_check` 级别 B | 待填（本轮未执行） | | | |
| 9 键盘/开关/长按级别 C | 待填（本轮未执行） | | | |
| 10 冷启动复测 | 待填（本轮未执行） | | | |

---

## E. 清理 / 回滚

1. 测试结束或任何中止：`fastboot reboot`（在 fastboot 下）或长按电源键强制重启；设备应回到 Android（`adb devices` 重新可见）。**不要**执行任何 flash/erase。
2. 若停在 bootloader 且 `fastboot reboot` 后进不去 Android（失败的 `fastboot boot` 可能把当前 slot 标为 unbootable，`scripts/boot-now.sh:15-17`）：`fastboot --set-active=a && fastboot continue`；仍不行则 `fastboot reboot` 并等一次完整重启。
3. 数据：`fastboot boot` 不写分区，Android 数据/分区不受影响；若曾启动过 HakiOS（Darwin 26 树），其在 `/private/var` 的改动是内存盘（重启即失），不改写 UFS `sda35`/`sda36`；若打包时用了 `--var-apfs` 则被脚本默认阻断（只读 `ufs_probe=4`），不要绕过。
4. 测试主机侧：保留 artifact 目录与 `*.sha256`/`*.build.json` 与视频/日志文件，直到台账（`EVIDENCE_LEDGER.md`，由协调者写）登记完成；**不要**把 `boot.img` 或设备数据提交入库（`.gitignore` 已排除 `work/`、`*.img`）。
5. 黑屏/花屏/卡死：直接断电重启回 Android，记录现象与时间点后停止该镜像的后续步骤（记 FAIL/INCONCLUSIVE），不要在设备上尝试任何写入性修复。

---

## F. 本轮核对发现（供协调者）

- 脚本 bug：**无**（未修改 `scripts/boot-now.sh` / `scripts/pack_record.py` / 其他脚本）。以下为使用注意/文档层面发现：
  1. **默认路径不一致**：`boot-now.sh:20` 默认 `upstream/bootloader/out/haotian/boot.img`，`pack-darwin26-boot.sh:191,965` 默认 `work/darwin26/boot-darwin26-metal${METAL_MODE}.img` → 永远显式 `--img`/`--out`。
  2. `pack_record.py write` 的 `--cmdline` 可省略且写空也 PASS（本轮误操作实测）；`verify` 中缺失的输入文件、缺失的 manifest 只打印 note 不失败（`pack_record.py:378-379,397-398`，设计如此）→ 必须保留 artifact 目录并人工核对 `cmdline`。
  3. （已由 A-12.1 haptics 分支修复）`docs/HAPTICS_BRINGUP.md` 旧口径（kernel-0076/haptic_check 未编译等）已统一为"已由 CI 编译进 artifact（`49772375219` / `49776335958`），未真机运行"（见该文件 §7.7）。
  4. `boot_log=1`/`boot_log_dump=1` 的跨重启前提存疑：`pack-darwin26-boot.sh:532` 注释称 `/private/var` 每次启动是全新内存文件系统，而 `FRAMEBUFFER_CONSOLE_BRINGUP.md` §1.6 把它当作可跨启动 dump 的日志通道 → 本手册标"未验证、不可依赖"。
  5. 级别 B 的 OpenLaunchd 流程（原始 artifact `root.img`）下 boot-args 是否含 `cs35l43=5` 仓库无记载；需以启动日志 `cs40l26: LIVE Darwin haptics active` 为准。
  6. 内核在整个 `work/` 中**没有**任何真实 macOS 打包产物（仅 `work/tmp/` 下合成夹具）；`gpu2` 0003 已由 macOS CI 编译（run `49941828204`，artifact `17066535929`），但未上机；若本次打包未通过 `--gpu2-dir` 传入含 0003 的 bundle，`heap created`/`optimized=`/`heap fallback` 新日志仍不会出现。
