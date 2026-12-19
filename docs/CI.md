# macOS 构建与 Windows 校验

入口沿用 [kernel-macos.yml](../.github/workflows/kernel-macos.yml)。在 Actions 选择当前研发分支和 `arm64e`，或向 `haotian/**` 推送命中 paths 的提交。手动触发也可选 `arm64`。同一颗内核包含 `adreno8=13` 与 `adreno8=14` 两个运行时分支，产物名中的架构表示 XNU 架构。真机启动参数由单独打包步骤决定。

## 构建边界

* `scripts/ci-verify.py sources` 比较当前提交、两个 checkout 的实际 HEAD、工作流仓库名和 `upstream.lock`。保留 `verify-build-gates.sh --static` 对两个工作流 SHA 的交叉检查及原有顺序补丁门禁。
* 工具使用 Xcode 16.4 (16F6)、iPhoneOS SDK 18.5 和 Homebrew LLVM/LLD 23.1.7。前次 [run 50265933096](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/50265933096) 的安装日志可核对版本。该次使用 QEMU 11.1.4，2026-12-19 [Homebrew 公式](https://github.com/Homebrew/homebrew-core/blob/b3f19ef9060d002060dd8904be9d30950f456342/Formula/q/qemu.rb) 已到 11.2.0，新工作流校验 11.2.0。完整校验表见 [ci-verify.py](../scripts/ci-verify.py)。遇到工具漂移会报错，先审查 `logs/tools.log` 再更新版本。Homebrew 依赖和托管镜像仍可变化，未证明每次构建二进制逐字节一致。
* 编译并发按实际内存和逻辑 CPU 数取小值。缓存只含 Homebrew 下载，键包含架构和工作流、工具检查脚本的哈希。构建记录包含 runner 镜像、实际工具、补丁 SHA256、命令及输出文件校验值。
* 打补丁后运行 Adreno 路径回归、下载器离线测试与 Phase 8 自测。检查链接后 XNU 同时含两个启动分支及 HWSCHED 故障处理标记。生成 root.img 后检查 APFS 容器头，结果见 `logs/apfs.log`。QEMU 只验 OpenDuet → loader.efi → XNU → OpenLaunchd 冒烟与 arm64e PAC。Adreno 830、USB 枚举、原生 launchd、SpringBoard 仍需各自的真机证据。
* 成功包 `haotian-kernel-<arch>-<SHA>` 保留 14 天。顶层维持原有 Kernel、OpenDuet、loader、OpenLaunchd、测试程序、root.img、Darwin 辅助程序目录与清单，增加 `logs/`。失败时只保存已产生的诊断日志 7 天。CI 不接触本地手机、UEFI 工程或用户镜像。工作流构建的 OpenDuet 和内核仓库产出的 loader.efi 各自有独立哈希。

## Windows 下载与离线复核

仓库根目录使用 Python 3.11+，GitHub 下载需已经登录的 `gh` 或当前进程可用的 `GH_TOKEN` / `GITHUB_TOKEN`，权限为 Actions 只读。命令只接受该主仓库成功的 push 或手动 kernel 工作流。使用已审阅的完整提交 SHA 和对应 run ID，避免选择到其它分支的最新包。

```powershell
$sha = git rev-parse HEAD
$runId = Read-Host "输入该提交的 kernel run ID"
python -B scripts/fetch-artifact.py --run $runId --sha $sha --arch arm64e
```

下载器先校验 GitHub 的 ZIP 摘要，再检查构建清单的 SHA、run、架构和状态、完整文件列表及每份 SHA256。验证通过后才将包放到独立的 `work/verified-artifacts/<run>-<arch>-<sha>/`，已有目录拒绝覆盖。它不打包、不执行二进制、也不调用 ADB 或 fastboot。若已用浏览器下载 ZIP，可加 `--zip <路径>` 对照 GitHub 在线摘要。历史无架构后缀的包需显式加 `--legacy`。

以下命令只复核旧 run 的已知 ZIP。加 `--digest` 后摘要的信任来源为调用者，须使用从可信渠道取得的值，离线模式不会复查 GitHub 的 run 状态。`--verify-only` 不保留解压目录。

```powershell
python -B scripts/fetch-artifact.py --legacy --verify-only --zip build/old-kernel.zip --run 50265933096 --arch arm64e --sha 915cbebce540ea567f109476fe4c2591922b525b --digest 5427afce69b5e1a17e81dc64e5a3b06847d89702766815d406e2d8b643f8792b
python -B scripts/ci-test-artifact.py -v
```

2026-12-19 已对上述历史 ZIP 完成在线元数据和离线摘要两次核对。包内 34 个文件均与构建清单相符。历史 Mach-O 各含一处 `step 13: starting HakiosGPU` 和 `step 14: HWSCHED START ACKed!`，不含新故障标记。历史包不能用于证明本轮代码编译或真机通过。
