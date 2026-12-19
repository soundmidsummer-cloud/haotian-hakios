# Phase 8　iOS 26.6.2（23G90）离线检查

从 `a852109` 继续。H-146 已有 RB0/RB1 真机证据。A-01 的日志出现 SpringBoard 和 backboardd，也出现反复线程采样、堆拒绝和服务异常。那次启动的 `fb_console_keep=1` 让显示路径跳过用户帧，录像无法证明桌面可见或可交互。H-152 的失败发生在驻留 loader 的 USB 枚举，阻塞该路径的缓存回收。它没有给出新的 SpringBoard 运行结果。详见[诊断录像记录](DIAGNOSTIC_VIDEO_ANALYSIS.md)、[显示路径](FRAMEBUFFER_CONSOLE_BRINGUP.md)和[UEFI 核对](UEFI_HANDOFF.md)。

## 用法

从仓库根目录运行 [audit.py](../tools/phase8/audit.py)，需要 Python 3.9+。参数可单用或联用。工具只读本地普通文件和目录，不提取或解密固件，不挂载磁盘，不连接设备。请将样本留在本地，勿把 IPSW、系统镜像或用户数据上传 CI。

```powershell
python -B -m unittest discover -s tools/phase8 -p 'test_*.py' -v
python -B tools/phase8/audit.py --ipsw .\inputs\23G90.ipsw
python -B tools/phase8/audit.py --apfs .\build\old-kernel\root.img
python -B tools/phase8/audit.py --gpu2 .\build\old-metal
python -B tools/phase8/audit.py --system .\inputs\sda35-tree --gpu2 .\inputs\gpu2
python -B scripts/pack_record.py verify --img .\inputs\boot.img
python -B tools/phase8/audit.py --record .\inputs\boot.img.build.json --gpu2 .\inputs\gpu2
```

JSON 的 `errors` 为空且退出码为 0 表示所选检查通过。不同输入的源码版本、启动方式和硬件验证仍须分别登记。输入不符合支持的格式也会报错，需要人工核对。

| 输入 | 实际检查与范围 |
| --- | --- |
| `--ipsw` | 校验 BuildManifest 版本。逐个枚举拥有 OS、Cryptex1,SystemOS、Cryptex1,AppOS 三部分的同一 BuildIdentity，检查对应成员存在、非空、无重名，报告索引、设备类别、路径和清单 SHA256。不选择第一个身份，也不校验镜像内容或签名。 |
| `--apfs` | 原始容器从偏移 0 开始。检查首块 NXSB、块长、容器边界、Fletcher 校验和、卷对象 ID。没有遍历最新 checkpoint、对象映射、快照、系统卷封印（SSV）或数据卷角色。DMG、加密封装、整个 UFS 备份不适用。 |
| `--system` | 仅适用于已有的 sda35 合并目录。检查 `SystemVersion.plist`、`sbin/launchd.ios`、`usr/lib/dyld`、现代 arm64e dyld 缓存及各子文件 UUID、libSystem、libobjc、IOKit、UIKit、QuartzCore、IOSurface、Metal，检查 runningboardd、backboardd 和 SpringBoard 的独立 LaunchDaemons plist 及程序。只含编译后 job cache、fat Mach-O、映射到目录外的链接等布局需要另外复核。 |
| `--gpu2` | 以 `gpu2-metal` 解包目录为输入，核对 SHA256SUMS.txt 中四项、Info.plist、插件和 Turnip 的 Mach-O 类型、arm64e 子类型、iOS 最低部署版本和 Turnip 安装名。检查 Adreno 830、HakiosGPU 和插件引用字符串。字符串只能用来发现拿错产物的情况。此检查只覆盖 `metal=1`。 |
| `--system --gpu2` | 对两个 Mach-O 的直接加载、重导出和向上依赖逐项核对缓存及系统树中的完整路径。只检查必需依赖。若遇路径别名、动态加载或 `@rpath`，需结合真实 dyld 日志核对。系统进程额外依赖见 `imports_outside_cache`，参考着色器资源差异见 `missing_shader_candidates`，两者仅供诊断。 |
| `--record` | 桌面验收专用。核对同目录 boot.img 的长度和 SHA256，检查记录的启动参数，拒绝重复关键参数、保留控制台、暂停 launchd、打开可写 var、非默认只读根卷等配置。与 `--gpu2` 联用时再对齐 `metal=1` 和包内三个文件的 SHA256。它读取记录，未解析镜像内实际命令行，仍需执行上面的 `pack_record.py verify`。 |

## 本地复核的历史构建

下表记录 2026-12-19 对历史构建的离线复核，不能将两次不同提交的构建组合登记为一次真机测试。

| 构建 | 复核结果 |
| --- | --- |
| [kernel 50265933096](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/50265933096)，`915cbeb` | OpenLaunchd 的 `root.img` SHA256 为 `a77c94d60ecff73e61f7dd36aa64d2c64e41bbc913d1902e486282c3d1e8d0f1`。首块通过校验，4096 × 1024 字节，卷对象 ID 1028。这一 4 MiB 镜像用于 Shell。 |
| [gpu2-metal 50050409016](https://github.com/soundmidsummer-cloud/haotian-hakios/actions/runs/50050409016/artifacts/17114564025)，`bbdc39c` | ZIP SHA256 `868b58da9f4a32c101be92e009dce31f4b03942f2ab2b06277134daa95cda753` 与运行日志一致。四个文件哈希均匹配。HakiosMetal `523db0594b41f55c302ab9e97ceb65bdfc91ce20d170d74321e88bb51fd485c0`、Turnip `ca7d3f676148146511914f8e56ff1279b7ec203d59f43a94b16b5d685c4dbfa7` 均为 arm64e，最低版本 18.5.0。Turnip 的安装名为 `/usr/lib/libvulkan_freedreno.dylib`，直接依赖中含 `/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit`，待对真实 23G90 缓存复核。 |

8 项本地测试通过。其中一项调用锁定内核 `f6255b62` 的 `tools/apfs/mkapfs.py`，使用两个临时目录生成 System、Data 双卷并检查两个对象 ID。缺少该上游检出时，此项明确跳过。其余测试用合成元数据覆盖损坏、缺失和版本混用。本轮没有真实 23G90 IPSW、合并系统树和匹配的完整桌面启动记录用于验证上述三个入口。

## 与参考源码逐项核对

比对 [ios-hyper 430835ca](https://github.com/melvincarroz/ios-hyper/tree/430835ca06ce63ed6086f1711a0b765ec960a405)，仅移植适用于 23G90 的检查逻辑和构建方法。

* [uefi/build.sh](https://github.com/melvincarroz/ios-hyper/blob/430835ca06ce63ed6086f1711a0b765ec960a405/uefi/build.sh) 读取 `uefi/BASE.txt` 的 Mu-Silicium `7a2ada19`，需要 popsiclePkg、设备二进制和 DTB。主线保留自己的 OpenDuet、loader 和本地 ADB 工程。
* [unpack.sh](https://github.com/melvincarroz/ios-hyper/blob/430835ca06ce63ed6086f1711a0b765ec960a405/darwin/tools/unpack.sh) 的三部分映射、[cache_images.py](https://github.com/melvincarroz/ios-hyper/blob/430835ca06ce63ed6086f1711a0b765ec960a405/darwin/tools/ram-budget/cache_images.py) 的分片索引和 job 程序解析用于离线检查。增加同一身份约束、文件范围和 UUID 校验。参考的 [mkimage26.py](https://github.com/melvincarroz/ios-hyper/blob/430835ca06ce63ed6086f1711a0b765ec960a405/darwin/tools/mkimage26.py) 同时处理 26/27，其 RenderBox、MPS、QuartzCore 资源列表仅用于比对。保留原生 arm64e/PAC，不套用参考工程的二进制改写。
* [root26-darwin.sh](https://github.com/melvincarroz/ios-hyper/blob/430835ca06ce63ed6086f1711a0b765ec960a405/darwin/userland/root26-darwin.sh) 区分启动小盘、主系统、job 和可丢弃的数据目录。haotian 的 [打包脚本](../scripts/pack-darwin26-boot.sh)、kernel-0043/0044/0048/0065 和 [mkxpc](../tools/mkxpc.c) 已有自己的路径。md0 上的 init 切换到只读系统卷，mkxpc 建立 Cryptex 别名与 XPC job 表后尝试执行 `/sbin/launchd.ios`。OpenLaunchd Shell 不执行这套完整用户态交接。UFS 当前只读，继续用 RAM 数据目录。
* [Turnip 构建](https://github.com/melvincarroz/ios-hyper/blob/430835ca06ce63ed6086f1711a0b765ec960a405/external/turnip/build.sh) 同用 Mesa `85fda3b`，其 popsicle 补丁既添加 840 设备项，又通过 Darwin IOKit 转发 GEM_SUBMIT、WAIT_FENCE，提交队列默认 0。主线保留 830 和 `HakiosGPU`，不能从 H-146 的双环测试推定 Vulkan 已暴露双优先级队列。需另测服务匹配、IOSurface 映射、跨进程 Fence、超时回收与 DPU 呈现。
* [metal2vulkan 构建](https://github.com/melvincarroz/ios-hyper/blob/430835ca06ce63ed6086f1711a0b765ec960a405/external/metal2vulkan/build.sh) 使用 `13d88d6e`、AdrenoMetal `bfb49d4`、Cargo.lock 和 Rust 1.99.1。其补丁涉及 Vulkan barrier 与 pipeline cache。haotian [GPU2](../scripts/build-gpu2-metal.sh) 延续 `720ef1c`、`c6d29ca` 和原生 arm64e 工具链。不可共用两者的 Cargo.lock、着色器缓存、ABI 或设备参数。后续应对本机依赖单独生成锁文件，复核冷启动编译对 XPC 和主线程的影响。

格式依据见 Apple [APFS 参考](https://developer.apple.com/support/downloads/Apple-File-System-Reference.pdf)、[dyld_cache_format.h](https://github.com/apple-oss-distributions/dyld/blob/main/include/mach-o/dyld_cache_format.h) 和 [Mach-O loader.h](https://github.com/apple-oss-distributions/xnu/blob/main/EXTERNAL_HEADERS/mach-o/loader.h)。

## 下一次验收

先核对同一包的资源和记录，再按[真机运行手册](A12_1_DEVICE_TEST_RUNBOOK.md)收集用户执行的证据。桌面观察需 `fb_console_keep=0`，保存时间连续的真机画面、解锁与触控响应，并关联启动包 SHA256、服务退出码、SpringBoard 采样、GPU fence、swap 和热状态。单有进程启动或 swap 计数不能验收桌面。工具回退只需停用检查，输入文件和既有启动方式均保持原样。
