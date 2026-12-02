# legacy-haotian/ — 旧血缘的补丁归档

这里的补丁**不**针对 `upstream.lock` 锁定的上游，`scripts/apply-patches.sh` 也不会读这个子目录（它只 glob `patches/*.patch`）。归档原因：两处修复都是在 `hackios-xnu-kernel@haotian-port`（K90 旧血缘的 haotian 分支）上做的，新主线的 `common` 里要么已有等价实现，要么对应文件不存在。

| 文件 | 打在 | 内容 |
|---|---|---|
| `kernel-0001-apfs-write-reserve-4mb.patch` | `hackios-xnu-kernel@haotian-port`（`7be58d3`） | 写门槛 16384 块（64 MB）→ 1024 块（4 MB）、`resid` 向上取整、statfs 扣同一预留、`apfs_wtx_free_blocks` 空守卫、挂载时 spaceman/CIB 交叉校验 |
| `kernel-0002-build-inputs-zap-air.patch` | `hackios-xnu-userland`（`4d4656a`） | `build.sh` 缺 GPU zap 固件或 AIR 库时硬报错；`apfs-tool` 加 `free` 与 `load` |

两个补丁与归档时的 `git format-patch` 输出逐字节一致，可用 `git hash-object` 复核：

| 文件 | blob | 字节 |
|---|---|---|
| `kernel-0001-apfs-write-reserve-4mb.patch` | `df9e90686ccc9b7cdb4a5d937232f687825501ee` | 7,521 |
| `kernel-0002-build-inputs-zap-air.patch` | `58d051b3d192aa80a73102ade87c3c8b91de602d` | 5,336 |

背景与实测见 [`../../docs/FINDINGS-2026-11-28.md`](../../docs/FINDINGS-2026-11-28.md)。简单说：

- 旧血缘的 `APFS_WSPARE_BLOCKS` 是 16384 块（64 MB），数据卷剩 61 MB 时连 5 字节写都返回 ENOSPC；降到 1024 块后恢复，且 statfs 跟着扣同一预留，避免“报得出、写不进”。
- zap 固件与 AIR 库都是构建输入，构建脚本原来“有就拷、没有就跳过”，缺了内核照常启动、桌面永远不出现，日志只给一句 `no AnnibaleGPU service` / `no compiler library`。

验证：`kernel-0001` 在真机上验证过（清理数据卷后 `df` 报 3.37 GB、`tzinit` 不再 panic）；`kernel-0002` 验证过根盘 4 MB→6.63 MB、主屏完整显示、SpringBoard 崩溃 0 条。两者都需要旧血缘的树才能编译。
