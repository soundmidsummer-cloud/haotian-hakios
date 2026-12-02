# 构建

上游 `Documentation/building.md` 是权威；这里只补本机（Windows 11 + WSL Ubuntu 24.04）的实际情况。

## 本机能力实测（2026-12-02）

| 工具 | Windows | WSL Ubuntu 24.04 | 用途 |
|---|---|---|---|
| `adb` 37.0.1 | ✅ `C:\dev\android-sdk\platform-tools` | — | 采集、`fastboot boot` |
| `fastboot` | ✅ 同上 | — | 启动 |
| `clang` / `lld` | ✅ `C:\Program Files\LLVM`（Windows 版） | ❌ **缺** | 编译 loader |
| `dtc` | ❌ | ✅ `/usr/bin/dtc` | 设备树 dtb↔dts |
| `python3` | ✅ 3.13.12 | ✅ 3.12.3 | 上游工具链（要求 ≥3.12） |
| `git` / `make` / `gcc` | ✅ | ✅ | 校验、`make check` |
| `shellcheck` | ❌ | ❌ | `make lint` |
| Docker | ❌ | ❌ | 上游的 UEFI 构建镜像 |
| iPhoneOS SDK / Darwin 工具链 | ❌ | ❌ | **编译内核** |

`sudo` 在 WSL 需要密码，因此 `apt install` 无法由脚本自动完成——这是 `PORT_STATUS.md` 的 B1。

## 1. 校验设备包（不需要编译任何东西）

```sh
bash scripts/sync-upstream.sh
cd upstream/kernel
python3 tools/device.py add --from "$OLDPWD/../.."     # 本仓根目录即设备包
python3 tools/boards.py check                          # 期望: 2 boards, 2 SoCs: ok
python3 tools/boards.py status haotian
```

## 2. Loader（解除 B1 后）

```sh
wsl -d Ubuntu-24.04 -- bash -lc 'sudo apt install -y clang lld shellcheck'
cd upstream/kernel
arch/arm64/boot/build.sh          # -> arch/arm64/boot/loader.efi
```

产物是 PE 格式的 EFI 应用；构建脚本会自己从现有设备包生成 `build/boards/platforms.h`，
所以 `haotian` 必须在 `arch/arm64/boot/dts/` 里（第 1 步已经放进去了）。

## 3. 内核（解除 B2 后）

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

## 4. 启动镜像

```sh
# 需要 loader.efi + 内核 + 设备树；opencore 负责把 EFI 目录做出来
cd upstream/opencore
./opencore doctor
./opencore --hakios ../kernel
```

## 5. 上机（不写存储）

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

## 6. 关于 `work/` 与固件

`scripts/capture-device.sh` 写 `work/device/`，其中含厂商设备树，**不进版本库**（`.gitignore` 已排除）。
厂商固件同理：需要时从手机 `/vendor/firmware*` 拉取，只在本机使用，不提交、不发布。
