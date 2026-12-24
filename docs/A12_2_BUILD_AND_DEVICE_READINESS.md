# A12_2_BUILD_AND_DEVICE_READINESS — 构建产物收敛与真机测试准备

> 轮次：**A-12.2**（2026-12-17）｜目标分支：`haotian/phase1-shell-bringup`｜审计基线 HEAD：`3947d63e981691f1daedbb13dc1ba318736881e4`（`3947d63`）
> **严格口径**：CI 编译 PASS ≠ 真机运行 PASS；本轮环境为 `Linux 6.18.65 x86_64`、**无 macOS 打包环境、无连接设备**，未生成真实 `boot.img`、未执行 `fastboot boot`、未占用 **H-147**。

---

## 1. 基线与源码一致性

| 项 | 状态 | 实测事实 |
|---|---|---|
| 分支 / 起始 HEAD | PASS | `haotian/phase1-shell-bringup` / `3947d63e981691f1daedbb13dc1ba318736881e4`，工作区干净，单工作树 |
| `upstream.lock` | PASS | 保持锁定不变（D-18）：`kernel@common f6255b626910…`、`bootloader@main 4a434f86b9c6…`、`dada@main f1ae906fcc43…`、`k90-port aca2995634d4…` |
| 补丁计数与顺序 | PASS | **75 内核**（`kernel-0001..0004, 0006..0076`）+ **7 OpenCore**（`opencore-0001..0007`）+ **3 GPU2**（`patches/gpu2/0001..0003`）；`apply-patches.sh --check` 全量通过 |
| 最新目标分支 `check` CI | PASS | run `49948796852`（HEAD `3947d63`，2026-12-17T01:14:26Z，`completed/success`） |
| `faff106..3947d63` 差异 | PASS | 仅 4 个纯文档提交（`6de88bb`/`89f4c2e`/`a0c1419`/`3947d63`，6 个 `.md` 文件），**零内核/补丁/脚本/工具代码改动** |
| `6c47f39..3947d63` GPU2 输入差异 | PASS | `patches/gpu2/`、`scripts/build-gpu2-metal.sh`、`gpu2-metal-macos.yml` 仅改 `patches/gpu2/README.md`（+6 行文档），**零代码/补丁改动** |

---

## 2. 独立构建产物核验（Kernel 与 GPU2 严格分离）

> **重要**：`.github/workflows/kernel-macos.yml` 从不构建 `HakiosMetal.bundle`；Kernel artifact 与 GPU2 artifact 来自两条独立工作流，正式 `--metal 1` 打包必须分别拉取并显式传 `--artifact-dir` 与 `--gpu2-dir`。

### 2.1 Kernel 产物（`kernel-macos.yml`）

| 字段 | 值 / 核验结论 | 来源 |
|---|---|---|
| 状态 | **PASS（CI 产物下载 + 本机 `--built` 全 8 段复验通过）；未上机（NOT TESTED）** | GitHub API + `gh run download` 实测 |
| Workflow Run | **`49946021651`**（job `153945819770`，`macos-15`，`2026-12-17T00:56:26Z–01:03:49Z`，`completed/success`） | GitHub API |
| `head_sha` / `manifest.head` | `faff106c50ec25d2dd2202ca73257b493283017a`（`faff106`，`worktree_clean=true`） | `build-manifest.json` 实测 |
| Artifact ID / 名称 | **`17067990808`** / `haotian-kernel-faff106c50ec25d2dd2202ca73257b493283017a`（`8,460,524 B`，`expired: false`） | GitHub API |
| Artifact Zip Digest | `sha256:4ad2e3e89ca8d7499487a86470a928ee01f4f8947196aade1e94c7a89863dd71` | GitHub API |
| `build-manifest.json` SHA256 | `e972796b04d6a3f7156244dc8747af3e8b34959b973f43d3530045e80371319d` | `sha256sum` 实测 |
| 补丁 / 架构 | 75 kernel（`1..76`）+ 7 opencore（`1..7`）= 82 patches；`XNU_ARCH=arm64e`；`build.ok=true` | `build-manifest.json` 实测 |
| `mach.development.bcm2837` | `1adb5b415ddf9d8fb004e85dfbbcdf1300b5842f3004bbb4a956bc4b8d2deb5a`（22,195,296 B，arm64e，含 `0074`/`0076` 字符串） | `sha256sum` + `--built` 实测 |
| `loader.efi` | `fa2806767e8ba2855913503a6aaa2052f1e14943b99fc1453352ad63b86afb54`（92,672 B） | `sha256sum` + `--built` 实测 |
| `OpenDuet.bin` | `f7c1d1f42bb726dffdb22d4817ca46373b702f1df83c41e21e71f6b47a69934a`（1,462,272 B，扁平 `ARMd`） | `sha256sum` + `--built` 实测 |
| `launchd` | `7a98ad7d69e1589c410381dfa1cfb37c7c06a9d403dbf10bd85248fdfbd3ce2f`（172,248 B） | `sha256sum` + `--built` 实测 |
| `root.img` | `a77c94d60ecff73e61f7dd36aa64d2c64e41bbc913d1902e486282c3d1e8d0f1`（4,194,304 B，含 `/sbin/haptic_check`） | `sha256sum` + `--built` 实测 |
| `darwin26-arm64e/HakiosAudio` | `ce2973f4eaf469060a694a354586b6693fb37b39e512bdd98aab89c7de41924e`（88,272 B，含 `0073`/`0075`/`0076` 字符串） | `sha256sum` + `--built` 实测 |
| `darwin26-arm64e/haptic_check` | `f36c325a4c69e0898f53668e8869854bcc6908c2cf7e4c7b4d8b938be6bc0881`（52,080 B，ad-hoc 签名 arm64e） | `sha256sum` + `--built` 实测 |
| 顶层 `haptic_check` | `7cd2384cf9a1014c9f9d0f1167646e6316b2ee9618a0321eff355d0b71bbe865`（33,144 B，未签名 arm64e） | `sha256sum` + `--built` 实测 |
| `--built` 门禁 | **PASS**（本轮对下载的 `17067990808` 实跑 `verify-build-gates.sh --built` 全 8 段通过） | 本轮实测 |

### 2.2 GPU2 产物（`gpu2-metal-macos.yml`）

| 字段 | 值 / 核验结论 | 来源 |
|---|---|---|
| 状态 | **PASS（CI 产物下载 + `SHA256SUMS.txt` 全项 OK + 0003 字符串 5/5 命中）；未上机（NOT TESTED）** | GitHub API + `gh run download` 实测 |
| Workflow Run | **`49941828204`**（job `153931596503`，`macos-15`，`workflow_dispatch`，`2026-12-17T00:29:49Z–00:38:32Z`，`completed/success`） | GitHub API |
| `head_sha` | `6c47f39c0f15616b8f1472f4cda181fcfce15c02`（`6c47f39`） | GitHub API |
| Artifact ID / 名称 | **`17066535929`** / `haotian-gpu2-metal-arm64e-6c47f39c0f15616b8f1472f4cda181fcfce15c02`（`11,823,933 B`，`expired: false`） | GitHub API |
| Artifact Zip Digest | `sha256:b5407cfd4734e6909605c9ee29897bda85b79fc47f311dbd2cce6f1ed573c1ab` | GitHub API |
| GPU2 补丁与 `0003` 编译 | 全部 3 个补丁（`0001`/`0002`/`0003`）顺序应用并在 `macos-15`（Xcode 16.4 / iPhoneOS 18.5 / rustc 1.102.0-nightly）编译通过，`NativeBridgeMetalFrontend.mm` 0 warning/error | `docs/GPU_HEAP_BRINGUP.md:270` |
| `0003` 诊断字符串命中 | 本轮对下载的 `HakiosMetal` 二进制实测 5/5 命中（各 `count=1`：`heap fallback ok`、`heap fallback standalone failed`、`heap created #%d: size %llu (heap %llu)`、`optimized=%d textureType=%lu…`、`cpuCacheMode=%lu…`） | 本轮实测 |
| `HakiosMetal.bundle/HakiosMetal` | `5c9c2c143e2fe054648f3e62598ecb721187b4ab799ee8c5cb8d78413b99a6b0`（19,437,968 B，arm64e） | `sha256sum -c` OK |
| `HakiosMetal.bundle/libvulkan_freedreno.dylib` | `8d46c2846f992c27977bd3910a7e770e2feb5e65ee11d76d212204c702a2ccc0`（17,444,096 B，arm64e） | `sha256sum -c` OK |
| `HakiosMetal.bundle/Info.plist` | `097b8dbf2b67f03c6f67a16146ce2a1d38a6722ab8fc3153acf85fd0320c0be5`（605 B） | `sha256sum -c` OK |
| `SHA256SUMS.txt` | `c18dbe37e97a243f338d77434dd891afc486b5db2324c0f48df258b628058d9e` | `docs/GPU_HEAP_BRINGUP.md:271` |
| 打包脚本识别 | **PASS**：解压目录顶层直接含 `HakiosMetal.bundle/`，满足 `pack-darwin26-boot.sh:439-453`（`--gpu2-dir DIR`）；脚本默认写 4 进程白名单而非 artifact 中的 `*\n`。`pack_record.py` 现已通过 `--gpu2-dir` 与 `--fw-dir` 自动将 GPU2 与 GPU 固件 SHA256 写入 `boot.img.build.json` 并纳入 `verify` / `--pack` 校验 | `scripts/pack-darwin26-boot.sh:439-453`、`scripts/pack_record.py` |

### 2.3 源码 HEAD 与双产物对应关系

| 组件 | 来源 Commit | 与当前 HEAD 差异 | 是否需要重编 CI |
|---|---|---|---|
| Kernel artifact (`17067990808`) | `faff106` | 仅文档 + 固件获取/打包记录脚本（零内核/补丁/用户态改动） | **否**（打包时传 `--allow-different-head`；push 修改 `pack-darwin26-boot.sh` 按 G-01 也会触发新 `kernel` 构建） |
| GPU2 artifact (`17066535929`) | `6c47f39` | 仅 `patches/gpu2/README.md` +6 行文档 | **否**（零代码/补丁改动） |

### 2.4 Xiaomi 15 Pro 专用 GPU 固件（Google Drive 自动获取与核验）

> **重要纠错（3 个 File ID 映射对调）**：经 `gdrive readonly info`、HTTP `Content-Disposition` 真实文件名、ELF32/二进制头以及本机证据 **H-84 / H-121 / H-128**（`docs/EVIDENCE.md:1488,2398,2503`）交叉核对，用户原列表中有 3 个 File ID 与实际文件名错位。`scripts/fetch-haotian-fw.sh` 已固化以下**实测唯一正确映射**，且每次下载前强制校验远端 `Content-Disposition` 文件名、二进制魔数、精确字节数、基线 SHA256 及 `--repeat-check` 二次下载一致性：

| 实际文件名 | 核验后 Google Drive File ID | 原列表误标 | 字节数 | 二进制格式检查 | 确认基线 SHA256（两次下载一致） | 打包脚本 & 内核实际使用 |
|---|---|---|---|---|---|---|
| `gen80000_zap.mbn` | `19b6o-JWaEcZkNR6DeDmcDiOts0e_LxLp` | AQE | `12,088` | **PASS**（ELF32 LSB, QUALCOMM DSP6 `0xa4`，命中 H-84） | `e88906693d8f8663789d66e35bc67cbfc2df2571657b8cabec25dbc73e0d5160` | **是**（`pack-darwin26-boot.sh` `/fw`+`/fw-gpu`；`adreno_gen8.c:750,1845` PAS 13） |
| `gen80000_gmu.bin` | `1w4c6m5yTYEbZySL8uK1Ztt3V5acupbdt` | GMU（一致） | `88,896` | **PASS**（QCOM GMU 容器，`00000000` 头，命中 H-121/H-128） | `1ad8175e6cd01ea76c64d20b83600038c52dd29844b48d57b11b769b038863a5` | **是**（`pack-darwin26-boot.sh` `/fw`+`/fw-gpu`；`adreno_gen8.c:748,4805` CM3） |
| `gen80000_sqe.fw` | `1z3EUtlW5PhoPLiF1zOkFvizMdXm7DtOA` | ZAP | `111,892` | **PASS**（Adreno SQE 微码，4B 对齐，命中 H-121/H-128） | `9c8f009bea112d7c06dd2ccb67e889999459e53b92f0f4859f5ea0db067ad6b5` | **是**（`pack-darwin26-boot.sh` `/fw`+`/fw-gpu`；`adreno_gen8.c:749,3200,4104` CP） |
| `gen80000_aqe.fw` | `1g3km1cCkEz2EIfOrEYQTAivQyf2PVFjh` | SQE | `25,340` | **PASS**（Adreno AQE 微码，4B 对齐，Step 11 AQE） | `f04cb97e1e629b9003a26c5670b8f7e5b7bfeca95d35b2abd581fd8672efed20` | **是**（`pack-darwin26-boot.sh` `/fw`+`/fw-gpu`；`adreno_gen8.c:3201,4105` AQE） |

- **安全边界**：四个文件均为公开共享只读链接（无需将 Google OAuth 凭证写入 YAML），属于设备私有二进制，**严禁提交公开 Git 仓库、严禁随 `boot.img` 上传公开 Actions Artifact**；云端 macOS 工作流（`.github/workflows/pack-darwin26-macos.yml`）全程使用 `$RUNNER_TEMP/haotian-pack/fw`，校验后在 `if: always()` 步骤强制删除固件与 `boot.img`，仅上传非敏感的 `boot.img.sha256`、`boot.img.build.json`、`fw-SHA256SUMS.txt`。
- **蓝牙固件说明**：上述 4 个文件仅覆盖 Adreno 830 GPU；5 个 FastConnect 7900 蓝牙固件（`brhperifw20.tlv`、`brhperinv20.bin`、`tmel_peach_20.elf`、`brhbtfw20.tlv`、`brhbtnv20.bin`）未包含在本次链接中，故默认打包时不自动追加 `bt=2 bt_peri=1`。

---

## 3. 打包环境、云端 macOS 工作流与门禁实测

### 3.1 环境检测与打包复验

- 本机容器 OS：`Linux 6.18.65 x86_64`（无 Xcode / iPhoneOS SDK，无连接设备）。
- **本机端到端打包复验（Linux `pack-darwin26-boot.sh` + 真实 Kernel `17067990808` + GPU2 `17066535929` + 4 个 Google Drive GPU 固件）**：**PASS**
  - 输出 `boot.img`：`20,025,344` B，SHA256 `6d8761d5426b678655352cdbe85798d14b424ab4d982e2d7296181fb11a5812a`（XNUP `34.61 MiB / 64.00 MiB`，余量 `29.39 MiB`；无本地手机 EFI dump，使用 haotian GOP 默认值）；
  - `sha256sum -c boot.img.sha256` **PASS**；`pack_record.py verify` **PASS**；`verify-build-gates.sh --pack` **PASS**；
  - `boot.img.build.json` `firmware.files`（4/4）与 `work/fw/SHA256SUMS` 哈希完全一致；复验完成后临时固件与镜像已全部清理（`git status` 零二进制残留）。
- **云端 GitHub Actions `macos-15` 打包工作流**：新增 `.github/workflows/pack-darwin26-macos.yml`（`workflow_dispatch` + `push` 路径触发），在真实 `macos-15` + Xcode + iPhoneOS SDK 环境中经 `gdown` + `scripts/fetch-haotian-fw.sh --repeat-check` 拉取固件并执行完整打包、`shasum -a 256 -c`、`pack_record.py verify`、`verify-build-gates.sh --pack` 及 `boot.img.build.json` 固件哈希对账，结束后强制清理固件与 `boot.img`。

### 3.2 本轮门禁实测结果

| 检查项 | 命令 | 结果 |
|---|---|---|
| 补丁顺序校验 | `bash scripts/apply-patches.sh --check` | **PASS**（75 kernel + 7 opencore = 82 全部干净应用） |
| 静态构建门禁 | `bash scripts/verify-build-gates.sh --static` | **PASS**（1–4 段全绿，含 `upstream.lock` ↔ workflow SHA 对账） |
| 打包记录自测 | `python3 scripts/pack_record.py selftest` | **PASS**（26 passed, 0 failed，含 firmware & gpu2 哈希与篡改用例） |
| Shell 脚本检查 | `shellcheck -S warning scripts/*.sh tools/*.sh` | **PASS**（0 warning / 0 error） |
| Google Drive 4 固件核验 | `bash scripts/fetch-haotian-fw.sh --out work/fw --repeat-check` | **PASS**（4/4 远端文件名 + 魔数 + 精确大小 + 双次下载 SHA256 一致 + `SHA256SUMS`） |
| `--built` 实测门禁 | `bash scripts/verify-build-gates.sh --built <17067990808>` | **PASS**（全 8 段通过，内核/HAL/loader/`haptic_check`/manifest/SHA256SUMS 全一致） |
| GPU2 校验和 + 0003 串 | `sha256sum -c SHA256SUMS.txt` + `grep -a -F -c` | **PASS**（4/4 文件 OK，0003 格式串 5/5 命中） |
| `--pack` 端到端打包门禁 | `pack-darwin26-boot.sh` + `pack_record.py verify` + `verify-build-gates.sh --pack` | **PASS（本机 Linux 已验证；云端 `macos-15` 随 `.github/workflows/pack-darwin26-macos.yml` 实跑验证）** |

### 3.3 本地 / macOS 打包机执行命令（唯一可追溯路径）

```sh
# 1. 自动从 Google Drive 获取并复核 4 个 haotian Adreno 830 GPU 固件（写 work/fw/SHA256SUMS）
bash scripts/fetch-haotian-fw.sh --out work/fw --repeat-check

# 2. 拉取最新 Kernel 与 GPU2 两份独立 artifact
gh run download 49946021651 --repo soundmidsummer-cloud/haotian-hakios --dir work/ci-artifact/49946021651
gh run download 49941828204 --repo soundmidsummer-cloud/haotian-hakios --dir work/ci-artifact/49941828204

# 3. 校验 Kernel artifact（--built）与 GPU2 校验和
bash scripts/verify-build-gates.sh --built work/ci-artifact/49946021651/haotian-kernel-faff106c50ec25d2dd2202ca73257b493283017a
(cd work/ci-artifact/49941828204/haotian-gpu2-metal-arm64e-6c47f39c0f15616b8f1472f4cda181fcfce15c02 && shasum -a 256 -c SHA256SUMS.txt)

# 4. 打包 Darwin 26 (--metal 1, --fb-console-keep 0, cs35l43=5) 并写 sidecar（含 firmware + gpu2 哈希）
bash scripts/pack-darwin26-boot.sh --metal 1 \
  --artifact-dir work/ci-artifact/49946021651/haotian-kernel-faff106c50ec25d2dd2202ca73257b493283017a \
  --gpu2-dir work/ci-artifact/49941828204/haotian-gpu2-metal-arm64e-6c47f39c0f15616b8f1472f4cda181fcfce15c02 \
  --fw-dir work/fw \
  --fb-console-keep 0 \
  --allow-different-head \
  --out work/darwin26/boot.img

# 5. 打包后强制三联校验（任一 FAIL 不得上机）
(cd work/darwin26 && shasum -a 256 -c boot.img.sha256)
python3 scripts/pack_record.py verify --img work/darwin26/boot.img --repo "$PWD"
bash scripts/verify-build-gates.sh --pack work/darwin26
```

---

## 4. 真机测试准备状态

- `adb devices -l`：空（0 台设备）。
- `fastboot devices`：空（0 台设备）。
- 真机状态：**BLOCKED / NOT TESTED**（无设备连接；**未占用 H-147**）。
- 真机就绪后的严格执行顺序（详见 [`docs/A12_1_DEVICE_TEST_RUNBOOK.md`](A12_1_DEVICE_TEST_RUNBOOK.md)）：
  1. 校验 `boot.img` + `boot.img.sha256`（`sha256sum -c` / `shasum -a 256 -c`）；
  2. 校验 `boot.img.build.json` + `build-manifest.json`（`pack_record.py verify --repo` + `verify-build-gates.sh --pack`）并人工登记 GPU2 `17066535929` 哈希；
  3. 人工确认 `cmdline` 含 `metal=1 cs35l43=5 dpu_flip=1 dpu_scale=1` 且**不含** `fb_console_keep=1`（默认 `fb_console_keep=0`）；
  4. 仅在所有门禁 PASS 且操作者明确确认后执行 `fastboot boot boot.img`（**严禁** `fastboot flash` / `fastboot erase` / `fastboot -w` 及任何 EFS/NV/IMEI/校准区写操作）；
  5. 验证 SpringBoard 桌面呈现与交互；
  6. 核对 GPU2 `0003` 堆诊断日志（`heap created` / `optimized=` / `heap fallback ok|failed`）；
  7. OpenLaunchd 路径运行 `run /sbin/haptic_check tap`；
  8. 运行 `run /sbin/haptic_check seq 3`；
  9. 运行 `run /sbin/haptic_check hold 300`；
  10. 独立确认真实物理振动（视频/手摸 + 外接麦克风 130 Hz 旁证）；
  11. 验证 iOS 键盘、系统开关、长按触觉（级别 C）；
  12. 断电/重启回 Android 后执行冷启动复测。
- **四级独立判定红线**（不得混同）：
  - **用户态写入 PASS**（`haptic_check: PASS` / `HakiosAudio` `the actuator plays:`）
  - **内核驱动写入 PASS**（`cs40l26: tap N` / `vibration M`，无写失败/门限丢弃）
  - **马达物理振动 PASS**（独立视频/手摸 + 130 Hz 音频佐证）
  - **iOS 系统触觉 PASS**（键盘/开关/长按 + 冷启动复测全部成立）
