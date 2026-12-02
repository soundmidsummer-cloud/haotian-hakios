# 构建

上游 `Documentation/building.md` 是权威；这里只补本机（Windows 11 + WSL Ubuntu 24.04）的实际情况。

## 本机能力实测（2026-12-02）

| 工具 | Windows | WSL Ubuntu 24.04 | 用途 |
|---|---|---|---|
| `adb` 37.0.1 | ✅ `C:\dev\android-sdk\platform-tools` | — | 采集、`fastboot boot` |
| `fastboot` | ✅ 同上 | — | 启动 |
| `clang` / `lld` | ✅ `C:\Program Files\LLVM`（Windows 版，loader 用它编成） | ❌ **缺** | 编译 loader |
| `autoconf` / `automake` | — | ✅ `~/local/bin`（源码装，无 root） | 内核 `stage1` |
| `tcsh` | — | ✅ 解包 deb 放进 `-deps/stage1/host/bin` | 内核 `stage1`（XNU 的 doconf 是 csh） |
| `dtc` | ❌ | ✅ `/usr/bin/dtc` | 设备树 dtb↔dts |
| `python3` | ✅ 3.13.12 | ✅ 3.12.3 | 上游工具链（要求 ≥3.12） |
| `git` / `make` / `gcc` | ✅ | ✅ | 校验、`make check` |
| `shellcheck` | ❌ | ❌ | `make lint` |
| Docker | ❌ | ❌ | 上游的 UEFI 构建镜像 |
| iPhoneOS SDK / Darwin 工具链 | ❌ | ❌ | **编译内核** |

`sudo` 在 WSL 需要密码，因此 `apt install` 无法由脚本自动完成——这是 B2 里「在 WSL 装 clang/lld」这一步需要你来做的原因。
loader 已经不需要它了（Windows 的 LLVM 够用，`scripts/build-loader.sh`）；内核仍然需要，因为还差 iPhoneOS SDK。

## 1. 校验设备包（不需要编译任何东西）

```sh
bash scripts/sync-upstream.sh
cd upstream/kernel
python3 tools/device.py add --from "$OLDPWD/../.."     # 本仓根目录即设备包
python3 tools/boards.py check                          # 期望: 2 boards, 2 SoCs: ok
python3 tools/boards.py status haotian
```

## 2. 应用补丁

```sh
bash scripts/sync-upstream.sh        # 先按 upstream.lock 取到锁定版本
bash scripts/apply-patches.sh        # patches/*.patch；--check 只验证，--revert 撤回
```

补丁名 `<检出>-NNNN-<slug>.patch` 决定它打到哪个目录（`opencore-*` → `upstream/bootloader`）。
上游是锁定到提交的，补丁打不上说明上游语义变了，应重新读代码而不是强行打。

## 3. Loader（解除 B1 后）

```sh
wsl -d Ubuntu-24.04 -- bash -lc 'sudo apt install -y clang lld shellcheck'
cd upstream/kernel
arch/arm64/boot/build.sh          # -> arch/arm64/boot/loader.efi
```

产物是 PE 格式的 EFI 应用；构建脚本会自己从现有设备包生成 `build/boards/platforms.h`，
所以 `haotian` 必须在 `arch/arm64/boot/dts/` 里（第 1 步已经放进去了）。

## 4. 内核（解除 B2 后）

需要 **macOS + Xcode + iPhoneOS SDK**，或一台自带该 SDK 的构建机。
Linux 上可以跑 `BUILD_CONFIG=build.config.arm64.llvm make kernel-check`（只做编译与链接检查，
产物不是能上机的镜像）。

**推荐走 CI**：`.github/workflows/kernel-macos.yml` 在 `macos-14`（Apple silicon）上跑，Xcode 自带
iPhoneOS SDK，产物直接上传为 artifact。

```sh
# 本地 macOS
bash scripts/setup-macos.sh --check     # 查 Xcode 的 iPhoneOS SDK、gawk llvm python@3.12 xz
bash kernel/build.sh -j$(sysctl -n hw.logicalcpu)
# 产物: ../xnu-12377-hakios/BUILD/obj/mach.development.bcm2837
bash arch/arm64/boot/build.sh          # 同一个 job 里顺手把 loader 也建出来
```

CI 里这两个产物都会上传，并打印 SHA256 到 job summary。**别把产物当"能启动"的证据**：
loader 仍是占位 identity（B5），内核能起来也不等于 Darwin 能起来。

## 5. 启动镜像

```sh
# 需要 loader.efi + 内核 + 设备树；opencore 负责把 EFI 目录做出来
cd upstream/opencore
./opencore doctor
./opencore --hakios ../kernel
```

## 6. 上机（不写存储）

```sh
fastboot boot <image>
# 手机重启进 fastboot，boot 进 OpenDuet → loader.efi → 内核
# 恢复: fastboot reboot 或长按电源键
```

首次运行的判据，按顺序：

1. loader 打印 `display W x H at ADDRESS` → 把 `ADDRESS` 与 `board.dts` 的 `fb-base` 对照（H-13）
2. loader 打印 `platform haotian` → 说明按 `fb-base` 认出了这台机器
3. 内核打印 `board: haotian (Xiaomi 15 Pro, sm8750): no features listed`
4. 之后才轮到逐项开 `features`

**第 1 步没出现之前，`fb-base` 一律视为未验证。**

## 7. 关于 `work/` 与固件

`scripts/capture-device.sh` 写 `work/device/`，其中含厂商设备树，**不进版本库**（`.gitignore` 已排除）。
厂商固件同理：需要时从手机 `/vendor/firmware*` 拉取，只在本机使用，不提交、不发布。

## 8. 两个必须自备的构建输入

GPU 服务与 Metal 各自要一个文件才能工作。两个都不在仓库里，也都不属于设备树：少了它们，内核照常启动、
桌面永远不出现，构建日志一句提示都没有（H-84/H-85）。

| 文件 | 从哪来 | 放哪 | 缺了会怎样 |
|---|---|---|---|
| `gen80000_zap.mbn` | 手机 `/odm/firmware/`，12,088 字节，sha256 `e8890669…` | 启动卷 `fw/`（主线 `fw-gpu/`） | `adreno8: 18: FAILED`，不注册 `AnnibaleGPU`，只报 `no AnnibaleGPU service` |
| `libannibaleair.dylib` | `tools/mk-mesa.sh` 的 arm64e 产物，安装名 `/annibale/lib/libannibaleair.dylib` | 启动卷 `lib/`（主线 `/annibale/lib/`） | Metal 无编译器，只报 `no compiler library` |

自检：

```sh
# zap：ELF32、字节数与哈希
file gen80000_zap.mbn && sha256sum gen80000_zap.mbn

# AIR：arm64e 与安装名
lipo -archs libannibaleair.dylib          # 期望: arm64e
otool -D  libannibaleair.dylib            # 期望: /annibale/lib/libannibaleair.dylib
```

旧血缘的 `userland/build.sh` 已把这两条检查写成硬失败（`patches/legacy-haotian/kernel-0002`）；
新主线请把同样的检查放在打包之前，不要依赖“有就拷、没有就跳过”。
