# 移植计划

原则：**每一期只有一个验收判据，判据必须是真机上的可观测输出。** 拿不到就停在上一期，不改状态。

数据来源优先级：真机设备树 / 真机 dmesg ＞ 厂商内核源码 ＞ 同 SoC 第三方移植 ＞ 上游文档 ＞ 猜测（禁用）。

---

## 第 0 期 · 事实基础　✅ 已完成

| 产出 | 验收判据 | 结果 |
|---|---|---|
| 真机硬件档案 | 每项有可复现命令 | ✅ H-01..H-17 |
| 设备树 | magic + totalsize 双校验 | ✅ 949,118 B |
| 设备包 | `boards.py check` 通过 | ✅ `2 boards, 2 SoCs: ok` |
| 设备包 vs 真机树 | `boards.py compare` 0 项错误 | ✅ 29 一致 / 0 错误 / 1 有意差异 |
| 上游锁定 | `sync-upstream.sh --check` 退出 0 | ✅ 4 个仓库 |

**不做的事**：不在这一期写任何驱动代码。设备包里的 `features = <>` 保持为空。

---

## 第 1 期 · loader 点屏

前置：解除 B1（WSL 装 clang/lld）。

| 步骤 | 判据 |
|---|---|
| 编译 `loader.efi` | 产物存在，`file` 报 PE32+ aarch64 |
| `opencore` 生成 EFI | `boot.img` 产出 |
| `fastboot boot` | 手机从 RAM 起 UEFI，不写存储 |
| loader 打印 `display W x H at ADDRESS` | **拿到真实 fb 地址** |
| 修正 `board.dts` 的 `loader { fb-base }` | 与上面地址一致；`compare` 重跑 |
| 再次启动 | 打印 `platform haotian` |

风险：`fb-base` 猜错 → loader 不认机器。兜底：先用 `-DDIRECT_PHONE_PLAT` 类强制选项（上游 `LOADER_CFLAGS`）。

---

## 第 2 期 · 内核第一行日志

前置：解除 B2（macOS/Darwin 工具链）。

| 步骤 | 判据 |
|---|---|
| 编译内核 | `BUILD/obj/mach.development.bcm2837` 存在 |
| `cpus=1` 启动 | 日志出现 `board: haotian (Xiaomi 15 Pro, sm8750): no features listed` |
| 显示 | `MiniIOMobileFramebuffer: display ... on a panel of ...`，1440×3200 |

若卡在第二个核：PSCI / `core-shift`。这是 H-20 的已知限制，不算新问题。

---

## 第 3 期 · SMP 8 核

前置：扩展 loader 的单移位核心模型以寻址 `Aff2=1` 的两个超大核。

| 判据 |
|---|
| `cpus=8` 启动，日志列出 8 个核全部 online |
| 无 SMP 死锁；`timeout-scale` 无需异常放大 |

参考：`superboyyy/hakios-arm64e-dada` 记录了同一约束与其解法。

---

## 第 4 期 · 显示与输入

| 子项 | 判据 |
|---|---|
| 背光 DCS | 解除 B3：三处时钟偏移经真机读回验证 → `type="dcs"` → 屏幕亮度可调 |
| 触摸 | 确认控制器型号与总线 → `touch { }` 补全 → 坐标能读到 |
| 按键 | `buttons-pmic` 开启，电源/音量上可读 |

**B3 的解除方式**：取小米开源的 SM8750 内核（`gcc-sm8750.c` / `dispcc-sm8750.c`），
读出 `gcc_disp_ahb_clk` 的 `.halt_reg`、`mdss_core_gdsc` 的 `.gdscr`、`disp_cc_mdss_ahb_clk`，
逐项在真机上读回比对。三方数值冲突时（H-18），以真机读回为准。

---

## 第 5 期 · 存储与 USB

| 子项 | 判据 |
|---|---|
| UFS | `ufs=0x1d84000` 已被 loader 使用；内核侧读写不报错 |
| USB | 设备能被主机枚举 |

---

## 第 6 期 · GPU（Adreno 830）

前置：B4，`adreno { }` 的 `gmu`/`pdc` 从 `gpucc`/GMU 节点与厂商源码补齐。

| 判据 |
|---|
| GPU 上电，GMU 固件加载成功 |
| 一条 Metal 命令在 Adreno 上执行完成 |

上游的 Metal 路径是 Metal → metal2vulkan → Turnip → 内核驱动；这是整条链里最长的一段。

---

## 第 7 期 · 网络 / 音频 / 基带

需要先补 `ipc { }`（`smem`/`smem-size`）与 `lpass { }`。
WCN7850 走 ath12k；音频从 `adsp` 起。逐项按上游 `Documentation/drivers.md` 的方式记录「看到了什么」。

---

## 关于 Darwin 用户态（B5）

上游 `Documentation/darwin26-boot.md` 明写：`darwin/` 下的脚本需要团队**未公开**的工作树
（`darwin-renoir`）与解包的 IPSW。因此「启动到 SpringBoard」在只有公开仓库的条件下**不可复现**。
本计划不把这一项列为可交付，也不假装它能做到。
