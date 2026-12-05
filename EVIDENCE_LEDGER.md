# EVIDENCE_LEDGER — 技术证据总台账索引

> 本文件是项目级证据入口，所有原始采集命令、终端输出、寄存器读数、照片逐行转写与校验日志全文保存在 [`docs/EVIDENCE.md`](docs/EVIDENCE.md)。任何未在此登记的结论一律视为「未验证」。

## 证据分段索引

| 编号区间 | 主题 | 核心结论摘要 | 位置 |
|---|---|---|---|
| **H-01 .. H-17** | 真机基础硬件取证 | 机型 `haotian` (`2410DPN6CC`)、`SM8750` (`sun`)、`bootconfig=orange` 已解锁、KSU root、949KB FDT、GICv3、Timer 19.2MHz、Oryon 6+2 MPIDR、面板 `1440×3200@120` (`qcom,mdss_dsi_o2_42_02_0a_dsc_cmd`) | [`docs/EVIDENCE.md`](docs/EVIDENCE.md) |
| **H-18 .. H-24, H-65..H-68** | 派生参数与权威裁决 | I/O 窗口 `0x100000..0x80000000`；`PayloadBase=0xB9000000`（避开 `trust_ui_vm_region`）；Linux 主线裁决三时钟偏移 (`0x27004`/`0x9000`/`0x80b0`)；本机 GMU 基址 `0x3d37000` | [`docs/EVIDENCE.md`](docs/EVIDENCE.md) |
| **H-25 .. H-41** | macOS CI 与早期 QEMU 验证 | GitHub Actions `macos-15` 产出可复现 XNU 12377 内核与 `loader.efi`；ABL header v2/v4 实测；槽位恢复命令 `fastboot --set-active=a` | [`docs/EVIDENCE.md`](docs/EVIDENCE.md) |
| **H-42 .. H-64** | OpenDuet 显示与裸机 USB 探测 | 证伪 24bpp；四色条纹全通 (H-47)；DWC3 控制器存活但 USB2 被 PMIH010x SPMI `eusb2-repeater@fd00` 阻断 (H-64) | [`docs/EVIDENCE.md`](docs/EVIDENCE.md) |
| **H-77 .. H-82** | **首次真机可读启动链至 XNU 内核** | 修复 `con_output_string` 与 `Aff2=1` 后，真机实拍 `PLATFORM HAOTIAN`、`DISPLAY 1440 X 3200 AT FC800000`、8 核全枚举 (`0..500, 10000, 10100`)，XNU 启动进入 `IOPlatformExpert` 后触发确定性 panic | [`docs/EVIDENCE.md`](docs/EVIDENCE.md) |
| **H-83 .. H-85** | 旧血缘同机桌面实证 | 同一台 `haotian` 在旧血缘分支跑通桌面；确认数据卷满导致 `tzinit` panic、`gen80000_zap.mbn` (`sha256: e8890669…`) 与 `libannibaleair.dylib` 为硬前置输入 | [`docs/EVIDENCE.md`](docs/EVIDENCE.md)、[`docs/FINDINGS-2026-11-28.md`](docs/FINDINGS-2026-11-28.md) |
| **H-86 .. H-90** | **2026-12-03 离线审计与 QEMU PID 1 通关** | 抓出并修复 `soc.dtsi` `tlmm=0x07760000->0x0f100000`；隔离默认自启的 `rtc` SPMI；从 `haotian` `0x40008` DTBO 锁定 **Synaptics S3910P** (`qup1_se0` `gpio32..35` + `gpio114`)、SCMI `cpucp-v2`、双 `CS35L43`；破解 Windows NTFS `0100666` 导致的 `errno 13` 并在 QEMU 跑进 `OpenLaunchd` `#` Shell | [`docs/EVIDENCE.md`](docs/EVIDENCE.md) |
| **H-91** | **2026-12-04 真机视频定位 `recount` UAF 与 Panic 重影** | 真机实证 `console_scale=2` 生效；符号化定位 `IOPlatformExpert` 后 Panic 实为 `cpus=1` + Oryon-L 小核引导下 `recount_track_cpu_kind` 仅分配 1 槽却写下标 `1` 导致越界踩空闲块（回移上游 `e10c46ac` 为 `kernel-0005`），并修复无串口 `PE_kputc` 导致的 Panic 双字重影（`kernel-0006`） | [`docs/EVIDENCE.md`](docs/EVIDENCE.md) |
| **V-01 .. V-03** | 自动校验与未验证边界 | `boards.py check` + `compare` (`29 as in tree, 0 errors`)；严格列出尚未在真机取证的项目 | [`docs/EVIDENCE.md`](docs/EVIDENCE.md) |
