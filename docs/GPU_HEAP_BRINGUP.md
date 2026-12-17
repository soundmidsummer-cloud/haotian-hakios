# GPU_HEAP_BRINGUP — gpu2-metal 堆纹理拒绝（122×122 BGRA8，69,632 B 放进 131,072 B 堆）

> 证据：**A-01 视频**（`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md`、截图 `docs/assets/video-2026-12-16/04_gpu2_heap_oom_90s.jpg`）+ 对 `refs/nativemetal`（UniXNU/AdrenoMetal `c6d29caa`）、`refs/m2v`（steelbrain/metal2vulkan `720ef1ce`）、`refs/dada/gpu2/patches/` 的只读代码审计 + 本轮新增补丁 `patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch`。
> **本轮（A-12 诊断设计阶段）本地没有编译任何代码（C++/ObjC++/Rust 均未编译），没有上机、没有运行任何测试。** 所有运行期数字来自视频日志；由代码推导的数字均标“推导”。**A-12.1 补充**：0003 已由 `gpu2-metal` 工作流 run `49941828204` 在 GitHub `macos-15`（arm64）runner 上真实编译进 `HakiosMetal` 产物，并在产物二进制中核对到 0003 的诊断格式串（§11“A-12 CI 状态”）；**仍无上机运行**。

## 0. 结论摘要

1. 日志里的 `OutOfMemory(Heap)` 是**确定性**的放不下：该自动堆容量 131,072 B，已放入一个 69,632 B 的纹理（69,632 used），第二块 69,632 B 需要从剩余 61,440 B 里放，失败。
2. **客户端可见的 `heapTextureSizeAndAlignWithDescriptor:` 与分配器实际索取的 (size, align) 是同一个函数算出的同一个值**：`69,632 B @ 4,096`。日志里打印的 `(size 69632 align 4096)` 就是这个查询的返回值。**不存在“客户端看到 65,536@128、分配器要 69,632@4096”的代码层不一致**；`65,536 B @ 128` 只是 Metal 压缩模型的裸数据（再 +512 B 元数据 = 66,048 B @ 128，仍是模型值，不是运行时答案）。
3. 因此本轮**不新增 0004**（不臆造 Rust 改动）。131,072 = 2 × 65,536 是**客户端自己给的 `MTLHeapDescriptor.size`**（原样进 `nmb_heap_new`，运行时只按 16 KiB 向上取整，131,072 不变）。这个堆只够放**一个**运行时规格的纹理：2×69,632 = 139,264 > 131,072；即便按 Metal 模型 2×66,048 = 132,096 也 > 131,072。
4. dada 的 nativemetal 补丁在拒绝日志之后**已有兜底**：自动堆放不下时改用独立纹理（`newTextureWithDescriptor:own`），成功则返回给客户端。所以**拒绝日志本身不证明 SpringBoard 拿到了 nil**；是否拿到 nil 取决于兜底是否成功，视频日志不能判定。
5. 本轮只加**纯诊断**（0003，不改行为）：拒绝行补充 `optimized=`/`textureType=`/`samples=`/`storageMode=`/`resourceOptions=` 等；每进程前 8 次建堆打印 `heap created #N`；兜底成功/失败分别打印 `native-metal: heap fallback ok (N so far)` / `native-metal: heap fallback standalone failed (N so far)`。

## 1. 视频证据（原文、时间、截图）

截图 `docs/assets/video-2026-12-16/04_gpu2_heap_oom_90s.jpg`（视频 T+90.0 s，见 `docs/DIAGNOSTIC_VIDEO_ANALYSIS.md:93`；该现象所在时段为 T+00:56–01:10，见同文件 `:34`）逐字读数：

```
gpu2-metal(SpringBoard 30): heap texture refused: 122x122 pf 80 usage 5 mips 1 (size 69632 align 4096) in a heap of 131072,
69632 used, 131072 allocated, 61440 available at its alignment; type 0, at any offset: heap texture: OutOfMemory(Heap)
```

同屏还可见 NSLOG 行（带屏幕墙钟，UTC）：

```
2026-12-16 01:49:38.159 SpringBoard[30:2153] native-metal: heap texture refused: heap texture: OutOfMemory(Heap)
2026-12-16 01:49:39.559 SpringBoard[30:2153] native-metal: heap texture refused: heap texture: OutOfMemory(Heap)
```

（`docs/DIAGNOSTIC_VIDEO_ANALYSIS.md:34` 的转述作 “size 69632 alignment 4096”；以截图的 `align 4096` 为准，与 dada 补丁 `nativemetal-dada.patch:2155` 的格式串一致。）

字段解读：

| 字段 | 值 | 含义 | 依据 |
|---|---|---|---|
| 122x122 | — | 纹理宽高（texel） | 日志 `d.width/d.height` |
| pf 80 | `MTLPixelFormatBGRA8Unorm` = 80 | 4 B/texel 彩色格式；同屏 backboardd 的 surface 行也是 `pf 80`，并标 `'BGRA'` | Metal 枚举；截图 |
| usage 5 | `ShaderRead(1) \| RenderTarget(4)` | 采样 + 渲染目标（彩色） | Metal 枚举 |
| mips 1 | `mipmapLevelCount = 1` | 单级 | 日志 |
| size 69632 align 4096 | 运行时答案 | `nmb_device_heap_texture_size_and_align(gDevice,&descriptor,sa)` 的 `sa[0..1]` | `nativemetal-dada.patch:2154` |
| heap of 131072 | `nmb_heap_size(_handle)` | 堆缓冲长度（= 客户端请求的 `d.size` 按 16 KiB 取整） | `heap.rs:758-763`、`heap.rs:693-701` |
| 69632 used / 131072 allocated | `usedSize` / `currentAllocatedSize` | 自动堆已放一个 69,632 B 资源；堆总长 131,072 | `heap.rs:768`、`777-780` |
| 61440 available at its alignment | `nmb_heap_max_available_size(_handle, 4096)` | 剩余可取的最大连续块（按 4,096 对齐）= 131,072 − 69,632 | `heap.rs:786-799`、`range.rs:126-137` |
| type 0 | `self.heapType = MTLHeapTypeAutomatic` | **堆的类型**（0=Automatic，1=Placement），不是纹理类型 | `nativemetal-dada.patch:2158`；`NBHeap.type` |
| at any offset | `offset == UINT64_MAX` | 走 `newTextureWithDescriptor:`（自动放置）而非 `offset:` | `frontend:1980` |
| OutOfMemory(Heap) | `Error::OutOfMemory(MemoryKind::Heap)` | `heap.allocate(size, align)` 返回 `None` | `texture/heap.rs:973-977` |

注意：日志格式里 `type %lu` 用的是 `self.heapType`，所以 `type 0` 与新的 `textureType=` 诊断字段不是一回事；视频没有记录纹理类型（`MTLTextureType2D` 为 2，但本日志未证明）。

## 2. 两条调用链（同一份代码回答查询与分配）

行号约定（本文件其余各处同）：
- “nativemetal 补丁后” = `refs/nativemetal` @ `c6d29caa` + dada `nativemetal-dada.patch` + `patches/gpu2/0002`，**未含 0003** 时的行号（0003 之后：`heapTextureSizeAndAlignWithDescriptor:` 2188→2198，`newHeapWithDescriptor:` 2199→2209）。
- “m2v 补丁后” = `refs/m2v` @ `720ef1ce` + dada `metal2vulkan-720ef1c-dada.patch` + `patches/gpu2/0001`。`texture/heap.rs`、`heap.rs`、`texture/heap_tiled.rs` 以及辅助文件 `range.rs`、`address.rs`、`texture_descriptor.rs` 未被 dada/0001 改动，行号与 `refs/m2v` 原始树相同；`texture.rs` 被 dada 改动，行号按补丁后（原树为 1411 / 3856 / 3882）。
- `frontend` = nativemetal 补丁后的 `NativeBridgeMetalFrontend.mm`。

### 2.1 客户端查询 `heapTextureSizeAndAlignWithDescriptor:`（与 `maxAvailableSizeWithAlignment:`）

```
MTLDevice -heapTextureSizeAndAlignWithDescriptor:        frontend:2188-2193
  → textureDescriptor(d,&descriptor)                     frontend:405-416   (MTLTextureDescriptor → NmbTextureDescriptor)
  → nmb_device_heap_texture_size_and_align               NativeMetalObjects.rs:637-655
      → device.heap_texture_size_and_align(&descriptor)  texture/heap.rs:1020-1041
          → heap_layout(CALL, descriptor, SizeQuery)     texture/heap.rs:1110-1131（调用处 1025）
          → heap_plan(CALL, descriptor, layout)          texture/heap.rs:1136-1309
          → Ok(heap_plan(...)?.size_and_align)           texture/heap.rs:1040
      → *out = answer.size / answer.align                NativeMetalObjects.rs:647-650
  → answer.size = out[0]; answer.align = out[1]         frontend:2190
```

`MTLHeap -maxAvailableSizeWithAlignment:`（frontend:1927）→ `nmb_heap_max_available_size`（NativeMetalObjects.rs:708-711）→ `Heap::max_available_size`（heap.rs:786-799）→ `RangeAllocator::longest(alignment)`（range.rs:126-137）。

### 2.2 实际分配 `newTextureWithDescriptor:` / `offset:`

```
NBHeap -textureWithDescriptor:offset:                    frontend:1949-1979
  → textureDescriptor(d,&descriptor)                     frontend:405-416
  → nmb_heap_new_texture(_handle,&descriptor,offset)     NativeMetalObjects.rs:733-742
      → heap.new_texture(&descriptor)   (offset==u64::MAX)  texture.rs:3893-3905（Automatic 分支 3899）
      → Heap::new_texture_at_offset     (offset 指定)       texture.rs:3919-3927
          → Device::new_heap_texture(heap, descriptor, offset)   texture/heap.rs:1598-1690
              → heap_layout(call, descriptor, Creator::Device)     texture/heap.rs:1616
              → let p = self.heap_plan(call, descriptor, layout)  texture/heap.rs:1656
              → heap_offset(heap, call, p.size_and_align, offset) texture/heap.rs:1684
                  → heap.allocate(size, align)                    texture/heap.rs:975 → heap.rs:1068-1070 → range.rs:29
                  → 失败 → Err(Error::OutOfMemory(MemoryKind::Heap))  texture/heap.rs:976-977
              → HeapPlace::new(heap, offset, p.size_and_align.size) texture/heap.rs:1688
```

### 2.3 建堆

```
MTLDevice -newHeapWithDescriptor:                        frontend:2199-2204
  → nmb_heap_new(gDevice, d.type, d.size, d.resourceOptions)  NativeMetalObjects.rs:675-685
      → HeapDescriptor::new(heap_type, size, options)    NativeMetalObjects.rs:682
      → device.new_heap(&descriptor)                     heap.rs:442-444
          → heap_with_token                              heap.rs:462-495
              → heap_size(descriptor.size, …)            heap.rs:486；实现 heap.rs:693-701（向上取整到 PAGE）
              → zeroed_buffer(…, size, …)                heap.rs:487
              → heap_over(bytes, heap_type, size)        heap.rs:492
```

`PAGE = 16 << 10`（`address.rs:91`），所以 `heap_size(131072) = 131072`（已是 16,384 的倍数：131072 = 8×16384）。运行时没有把 131,072 改成别的值，也没有“硬编码 128 KiB”：`heap.rs`/`texture/heap.rs` 中不存在 131,072 常量（`HEAP_BASE_ALIGNMENT = 256 KiB` 是内存里堆起点的对齐，不是大小；日志里的 131,072 只来自 `nmb_heap_size` = 堆缓冲长度 = 客户端 `d.size` 取整）。

### 2.4 两个答案相同的直接证据

- 查询与分配都调用 `Device::heap_plan`（`texture/heap.rs:1136`），返回值字段就是 `HeapPlan::size_and_align`（`texture/heap.rs:1040` 与 `:1656`/`:1684`）。
- 两者用同一个 `textureDescriptor()`（`frontend:405`）把 `MTLTextureDescriptor` 转成 `NmbTextureDescriptor`，再用同一个 `texture_descriptor()`（`NativeMetalObjects.rs:778-795`）生成 `TextureDescriptor`。
- 视频日志 `(size 69632 align 4096)` 正是 `nmb_device_heap_texture_size_and_align(gDevice,&descriptor,sa)` 在**被拒绝的那次创建所用的同一个 `descriptor`** 上的输出（`nativemetal-dada.patch:2154`）。
- 由此：**客户端如果查询同一条描述符，得到的也是 69,632 @ 4,096**；分配器索取的正是 69,632 @ 4,096。不存在 size/align 不一致。

## 3. 算术（为什么 131,072 放不下第二个）

| 量 | 值 | 推导/依据 |
|---|---|---|
| 裸像素 | 122×122×4 = 59,536 B | BGRA8 4 B/texel（推导） |
| Metal 压缩模型的裸 tile 链 | 65,536 B | `heap_tiled.rs:454-527` `TiledLayout::of`：unit=4 → 最大 tile 64×64（`heap_tiled.rs:165-176`）；122→2×2 整 tile × 16,384 B（`TILE_BYTES`，`:147`）= 4×16,384 = 65,536；非数组、链长 65,536 ≥ 16 KiB 但 `layered(Type2D)=false`（`:780`）→ size 65,536、align 128（`LINE`，`:152`）（**推导**） |
| 压缩判定 | 压缩（lossless） | `heap_tiled.rs:541-548` `metal_compresses`：`allow_gpu_optimized_contents && min(w,h)≥16 && !metal_keeps_uncompressed(colour,usage)`；usage 5 无 ShaderWrite/PixelFormatView/ShaderAtomic → 压缩（`heap_tiled.rs:998,1027-1028`） |
| Metal 模型答案 | (65,536 + 512) @ 128 = **66,048 @ 128** | `lossless_answer`（`:719`）+ `with_metadata`（`:741`）+ `chain_metadata`（`:754-766`）：122→补齐 128，tile 数 `pot(128/16)=8` 每边 → 8×8×8 B = 512，已是 128 的倍数（**推导**） |
| 设备图像需求 | **69,632 B @ 4,096** | 视频日志打印值（`nmb_device_heap_texture_size_and_align`）；69,632 = 17×4,096；`ImagePlacement::place`（`texture.rs:315-322`）把 Vulkan `VkImage` 需求对齐到 `bufferImageGranularity` 并把 size 向上取整到 `size_unit`；Turnip/Adreno 的 `bufferImageGranularity` 与图像尺寸决定 69,632、4,096。运行时 `heap_extent`（`texture/heap.rs:933-950`） |
| `heap_plan` 最终答案 | **max(69,632@4096, 66,048@128) = 69,632 @ 4,096** | `texture/heap.rs:1217-1221`（设备图像 `heap_extent`）与 `:1248-1264`（`metal_heap_layout` 模型，`:1260-1261` 取 size/align 各自最大）；另有 `compressed` 分支 `:1222-1231`（本格式 `copy_exact_usage` 无额外项，推导） |
| 堆实际大小 | 131,072 B | `heap_size(131072)=131072`（`heap.rs:693-701`、`address.rs:91`） |
| 第一块之后剩余 | 131,072 − 69,632 = **61,440** | 首块放在 offset 0（`RangeAllocator::allocate` 首次适配，`range.rs:29-40`） |
| `maxAvailableSizeWithAlignment:4096` | **61,440** | `longest(4096)`：自由区间 `[69,632, 131,072)`，起点已是 4,096 倍数 → 61,440（`range.rs:126-137`）；与日志 `61440 available` 一致 |
| 第二块 | 69,632 > 61,440 → 拒绝 | `texture/heap.rs:973-977` → `OutOfMemory(Heap)`；即使按 128 对齐也仍是 61,440 |
| 对比 | 2×69,632 = 139,264 > 131,072；2×66,048 = 132,096 > 131,072；2×65,536 = 131,072 | 131,072 = 2×65,536 只装得下两个“无元数据的裸 tile 链”；运行时规格和 Metal 模型都装不下两个 |

## 4. 根因分类

| 候选 | 判定 | 依据 |
|---|---|---|
| 我们代码里硬编码 128 KiB | **否** | 131,072 由客户端 `MTLHeapDescriptor.size` 传入 `nmb_heap_new`（`frontend:2201`）；运行时 `heap_size` 只按 16 KiB 取整（`heap.rs:693-701`）；`heap.rs`/`texture/heap.rs` 没有 131,072 常量 |
| 碎片 / 泄漏 / 并发竞争 | **否** | 堆内只有 1 个资源（69632 used = 恰好一个纹理），总长 131,072，剩余 61,440；单线程首次适配（`range.rs:29`、`heap.rs:1068`）；失败是容量不足而非碎片（连续空闲区就是 61,440） |
| 客户端可见 size/align ≠ 分配器要求 | **否** | 两条路径都走 `Device::heap_plan`（§2.4）；日志打印的查询值 69,632@4096 与分配器要求同值 |
| 客户端给的堆太小（131,072 = 2×65,536，低于运行时的 2×69,632，甚至低于 Metal 模型的 2×66,048） | **是（已证）** | 日志 `heap of 131072` + §3 算术 |
| 客户端为何选 131,072（自己的启发式？按未压缩/未取整的 65,536 估算？查询了另一条描述符或缓存了旧值？） | **未证（客户端闭源行为）** | 只有下一次上机的 `heap created #N: size …` 与 `optimized=` 字段能进一步说明 |
| SpringBoard 是否真的拿到 nil | **未证** | 拒绝后 dada 有独立纹理兜底（`nativemetal-dada.patch:2164-2172`）；兜底若成功客户端拿到的是可用纹理；兜底若失败才 `return nil`（`:2172`） |
| 拒绝是否导致 SpringBoard 卡顿/被采样 | **未证（仅时间相关）** | 视频 T+00:56–01:10 反复拒绝，T+01:10–01:59.8 SpringBoard 被反复采样（`DIAGNOSTIC_VIDEO_ANALYSIS.md:34,67`）；同时段还有 wallpaper/poster setup 循环、mobileactivationd signal 5、控制台占屏（`fb_console_keep=1`），无法建立因果 |

附带发现（未改，仅记录）：`allowGPUOptimizedContents` 没有从 ObjC 描述符传进运行时——`textureDescriptor()`（`frontend:405-416`）不复制它，`NmbTextureDescriptor` 无该字段（`NativeMetalObjects.rs:744-761`），`texture_descriptor()`（`NativeMetalObjects.rs:778-795`）从 `TextureDescriptor::default()` 出发，默认 `allow_gpu_optimized_contents: true`（`texture_descriptor.rs:236-249`）。因此**查询与分配两边都恒为 optimized=true**（仍然一致，不是本次拒绝的原因）；0003 打印的 `optimized=` 显示的是**客户端描述符**里的值，下次上机可确认 SpringBoard 是否请求了 `NO`。

## 5. 已证 vs 未证

**已证（代码/日志）**
- 视频日志原文、时间（屏幕 2026-12-16 01:49:38.159 / 01:49:39.559 UTC，视频 T+90 s 截图）与字段值（§1）。
- 查询与分配是同一函数同一值：69,632 @ 4,096（§2、§3）。
- 131,072 堆由客户端 `d.size` 决定，运行时只按 16 KiB 取整；131,072 只能放一个 69,632 纹理；第二块必然 `OutOfMemory(Heap)`（§3）。
- 拒绝之后存在独立纹理兜底（`nativemetal-dada.patch:2161-2172`；补丁后 `frontend:1967-1974`）。视频日志的格式串与固定版 dada 补丁逐字一致（§1），说明视频 bundle 含 dada 这段补丁（因此也含兜底）；但兜底成功/失败都不会被原补丁打印，视频里无法看到它是否生效。
- 0003 只加日志、不改行为，按 `dada → 0002 → 0003` 顺序 `git apply` 通过（§8）。

**未证（需要下一次上机或客户端源码）**
- SpringBoard 在拒绝后是否拿到独立纹理（→ `heap fallback ok`）还是 nil（→ `heap fallback standalone failed`）。
- 客户端建这个 131,072 堆时用的 `size/type/options`（→ `heap created #N`），以及客户端描述符的 `optimized`/`storageMode` 等（→ `optimized=` 行）。
- 客户端是否查询过 `heapTextureSizeAndAlignWithDescriptor:`、用哪条描述符查询。
- 拒绝/卡顿/采样之间的因果关系，以及去掉拒绝后桌面是否可交互。
- 视频包里到底有没有 0001/0002：视频的内核构建是 `6ee9ace`（run `49694649749`，2026-12-16 01:39:29–01:47:30Z，`DIAGNOSTIC_VIDEO_ANALYSIS.md:15,103`），但 gpu2 产物**不在内核工作流里**（§7），视频镜像的 `HakiosMetal.bundle` 是 `pack --gpu2-dir` 另外带入的，日志不记录其版本。`0001/0002` 的提交 `e945cb9` 时间为 2026-12-15 17:28:36 +0800（09:28 UTC），**早于**视频内核构建约 16 小时，因此不能从时间上断言视频 bundle 不含 0001/0002。能确定的只有：**0003 不在视频包里**（本轮才创建），视频包内的拒绝行/兜底来自 dada 的固定补丁。

## 6. 0003 诊断补丁（`patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch`）

作用对象：`refs/nativemetal`（AdrenoMetal `c6d29caa`），在 dada `nativemetal-dada.patch` 与 `patches/gpu2/0002` 之后；只改 `NativeBridgeMetalFrontend.mm`（+20/−2）。构建脚本 `scripts/build-gpu2-metal.sh:103-104` 在 0001/0002 之后应用它。

1) 拒绝行（仅前 40 次，`told<40` 计数保持原样；`consoleLine` 与 `NBLOG` 原样保留）：在原格式串的 `lastError()` 之后追加：

```
; optimized=%d textureType=%lu samples=%lu storageMode=%lu resourceOptions=%lu cpuCacheMode=%lu hazardTrackingMode=%lu arrayLength=%lu depth=%lu
```

取自同一作用域里已有的 `d`（`MTLTextureDescriptor *`）：`d.allowGPUOptimizedContents`、`d.textureType`、`d.sampleCount`、`d.storageMode`、`d.resourceOptions`、`d.cpuCacheMode`、`d.hazardTrackingMode`、`d.arrayLength`、`d.depth`。原有字段与顺序（`122x122 pf 80 usage 5 mips 1 (size … align …) in a heap of …`）一个字未改，原日志解析不受影响；`pf` 代码已在原行（`pf 80`）。`type 0` 仍是堆类型。

2) `-newHeapWithDescriptor:`（补丁后 `frontend:2209-2222`）：建堆成功后、每进程前 8 次（`static std::atomic<int> heapsMade`，`heapsMadeNth<8`）：

```
native-metal: heap created #%d: size %llu (heap %llu), type %lu, storageMode %lu, resourceOptions %lu, cpuCacheMode %lu, hazardTrackingMode %lu
```

`size` 是客户端请求的 `d.size`，`heap` 是 `nmb_heap_size(handle)`（16 KiB 取整后的实际堆长）；`type` = `d.type`；`storageMode`/`cpuCacheMode`/`hazardTrackingMode` 由 `d.resourceOptions` 的位段提取（`MTLResourceStorageModeMask/Shift` 等，与 `NBHeap.storageMode` 的同款写法，`frontend:1929-1931`）；建堆失败仍走原 `NBLOG(@"native-metal: heap refused: %@")`。

3) 自动堆兜底（补丁前 `frontend:1967-1974`，0003 后 `:1967-1984` 的 `if(offset==UINT64_MAX && self.heapType!=MTLHeapTypePlacement)` 块）：原有 `heap texture made apart (%llu so far)`（每 50 次）保留；新增成功计数 `static std::atomic<uint64_t> fallbacks`，第 1 次和每第 50 次：

```
native-metal: heap fallback ok (%llu so far)
```

独立纹理创建失败（客户端将得到 nil，`return nil`）新增失败计数 `static std::atomic<uint64_t> fallbacksFailed`，第 1 次和每第 50 次：

```
native-metal: heap fallback standalone failed (%llu so far)
```

失败路径用 `consoleLine` 而非 `NBLOG`，不触发 `noteProblem()`（不改变 “first problem” 与问题计数）；原有 `NBLOG(@"native-metal: heap texture refused: %@", lastError())` 保持不变。

**无行为变化**：没有改动任何返回值、分配顺序、兜底条件、堆大小或描述符映射；只增加 `if` 内的格式化输出与静态计数器。

## 7. 0004：未创建（及原因）

任务条件为“仅当 task 1 证明客户端可见 size/align 与分配器要求不一致时才创建 0004”。审计结果相反：

- `heapTextureSizeAndAlignWithDescriptor:` → `nmb_device_heap_texture_size_and_align` → `Device::heap_texture_size_and_align` → `heap_plan(...).size_and_align`（`frontend:2188-2193`、`NativeMetalObjects.rs:637-655`、`texture/heap.rs:1040`）。
- `newTextureWithDescriptor:offset:` → `nmb_heap_new_texture` → `Device::new_heap_texture` → 同一 `heap_plan(...).size_and_align` → `heap_offset` → `heap.allocate(size, align)`（`texture/heap.rs:1656,1684,967-977`）。
- 视频日志自己就打印了查询返回值 `(size 69632 align 4096)`，与分配器要求同值。

因此**不发明 Rust 修复**；`0004-metal2vulkan-heap-size-align-consistency.patch` 不存在，构建脚本也不引用它。Rust 侧未做任何改动、本地未编译（本机虽有 `~/.cargo/bin/{cargo,rustc}`，但无 Rust diff，未运行编译；A-12.1 的 gpu2-metal CI run `49941828204` 已在 macOS 上把 metal2vulkan Rust 桥随整包编译通过，见 §11）。

## 8. 本轮本地验证（精确命令与结果）

在 `work/tmp/a12-gpu-r2/` 下用 `refs/` 的只读拷贝做顺序应用验证（未触碰 `refs/` 本身）：

```
# 全新拷贝 refs/nativemetal（无 .git）→ git init → commit 基线
git apply ../../../../refs/dada/gpu2/patches/nativemetal-dada.patch     # exit 0
git apply <wt>/patches/gpu2/0002-adrenometal-binary-archive-opens-empty.patch   # exit 0
git apply --check -v <wt>/patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch   # exit 0
git apply          <wt>/patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch     # exit 0
git apply -R --check <wt>/patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch   # exit 0
# 行号核对：补丁前拒绝/兜底/查询/建堆位于 frontend 1949/1958/1963/1967-1974/2188-2193/2199-2204
```

其他检查：

```
bash -n scripts/build-gpu2-metal.sh                       # OK
python yaml.safe_load(.github/workflows/gpu2-metal-macos.yml)   # OK; push.paths 含 'patches/gpu2/*.patch'
git apply --stat patches/gpu2/0003-…patch                 # NativeBridgeMetalFrontend.mm | 22 ++++++++++++++++++++--
```

0003 的 diff 用 `diff -u --label a/NativeBridgeMetalFrontend.mm --label b/NativeBridgeMetalFrontend.mm` 对“打补丁前拷贝 → 改后拷贝”生成（LF 行尾，6,280 B，无 CRLF）。本地当时**未做**：任何编译（ObjC++/Rust/Mesa）、任何真机运行。**A-12.1 已补上真实编译**：CI run `49941828204` 在 macOS arm64 上实际编译了 Mesa/Turnip、metal2vulkan Rust 桥、nativemetal ObjC++（含 0003）并生成 arm64e 产物，详见 §11；真机运行仍未做。

## 9. 下次上机验证计划

前置：用含 0003 的 gpu2-metal 工作流产物（artifact `haotian-gpu2-metal-arm64e-<sha>`，含 `HakiosMetal.bundle`、`NativeAdrenoMetal.clients`、`SHA256SUMS.txt`）经 `scripts/pack-darwin26-boot.sh --gpu2-dir DIR` 打包（`pack-darwin26-boot.sh:59` 选项、`:134` 解析、`:439-441` 复制到 `$TREE/lib/HakiosMetal.bundle`）。记录产物 `SHA256SUMS.txt` 以便和日志对应。

在串口/内核控制台日志里按顺序查：

| 观察到的行 | 判读 |
|---|---|
| `native-metal: heap created #1: size 131072 (heap 131072), type 0, storageMode …, resourceOptions …, cpuCacheMode …, hazardTrackingMode …` | 确认 131,072 是 SpringBoard（或 backboardd）自己请求的堆大小；`heap` 与 `size` 相同说明未被取整改变；`storageMode` 0=Shared / 2=Private |
| `heap texture refused: 122x122 pf 80 usage 5 mips 1 (size 69632 align 4096) …; optimized=1 … textureType=2 … samples=1 storageMode=… resourceOptions=…` | `optimized=1` 表示客户端开了 allowGPUOptimizedContents；`storageMode`/`resourceOptions` 说明堆与纹理的模式是否匹配（同一 `resourceOptions` 说明模式不是原因）；`textureType=2` 即 2D |
| `native-metal: heap fallback ok (N so far)`（第 1 次与每 50 次） | **兜底把独立纹理交给了客户端**：拒绝不是致命的，SpringBoard 未因这次拒绝拿到 nil（是否仍卡顿需看桌面） |
| `native-metal: heap fallback standalone failed (N so far)`（第 1 次与每 50 次） | 兜底也失败 → 客户端确实拿到 nil；这才会把“拒绝”与 SpringBoard 的异常/卡顿直接联系起来 |
| `native-metal: heap created #N` 中 `size` 远大于 `heap` 的行，或 `available` 明显小于 `heap − used` | 才可能是取整/碎片问题（当前代码推导不会发生） |

验收标准：
1. `heap fallback standalone failed` 计数为 0，或根本不再出现 `heap texture refused`；且
2. 出现 `heap fallback ok`（若仍有拒绝）说明客户端每次都拿到了纹理；且
3. 系统进入可交互 SpringBoard（不靠 `fb_console_keep=1` 时可见桌面、不再出现 `sample SpringBoard`）。

若 `heap created` 显示客户端确实按 131,072 建堆且 `optimized=1`：现状下运行时无法让两个 69,632 纹理塞进 131,072（容量硬约束），可接受的结果就是“拒绝 + 兜底成功”（`heap fallback ok`）。若确认客户端确实按查询结果建堆却仍建 131,072，需要客户端侧证据（不在本仓库），届时再评估是否值得改运行时（例如另立补丁让独立纹理兜底也计入统计，或放宽/调整——本轮不做、不臆造）。

## 10. CI 与产物说明

- `.github/workflows/gpu2-metal-macos.yml`（`gpu2-metal`）：只在 `macos-15` 上跑 `scripts/build-gpu2-metal.sh`（`GPU2_OUT=$PWD/out-gpu2`），把 `HakiosMetal.bundle/`、`NativeAdrenoMetal.clients` 与 `SHA256SUMS.txt` 上传为 artifact `haotian-gpu2-metal-arm64e-${{ github.sha }}`（保留 30 天）。本轮把 `'patches/gpu2/*.patch'` 加入其 `push.paths`（`:12`），因此改 0003 会触发 gpu2 构建（此前只由脚本/workflow 自身变更触发）。
- `.github/workflows/kernel-macos.yml` 虽在 `paths` 里列了 `patches/gpu2/*.patch` 与 `scripts/build-gpu2-metal.sh`（`:23,29,42,48`），但**从不构建 gpu2**；内核 artifact 不含 `HakiosMetal.bundle`。
- 因此镜像里的 bundle 只能通过 `scripts/pack-darwin26-boot.sh --gpu2-dir DIR` 放入（`:59` 选项说明、`:134` 解析、`:439-441` 复制到 `$TREE/lib/HakiosMetal.bundle`；clients 列表 `:442-450`），`DIR` 由打包者从 gpu2 artifact 解出或本机 macOS 构建得到。
- **内核/控制台日志无法显示 bundle 版本**：`Info.plist` 由脚本写死 `CFBundleVersion=1`、`CFBundleShortVersionString=1`（构建脚本 `:286-296`），bundle 内没有提交哈希/构建号；只有 Turnip 侧带 `-Dtu-build-id=$BUILD_ID`（mesa HEAD+diff 的 sha256 前 40 位，`:178-180`），metal2vulkan/nativemetal 的 `NMB_RUNTIME_ID` 在构建脚本里导出但未被 nativemetal/bridge 源码引用（grep 无命中），也不打印。因此下一次上机请以打包时的 `SHA256SUMS.txt` 对日志做关联；是否给 bundle 加可打印版本号留作后续可选改进（本轮未做，避免越界）。

## 11. 风险与未知

- 0003 编译器验证（A-12.1 已完成）：设计阶段曾标注“未经编译”；现已由 `gpu2-metal` run `49941828204` 在 macOS arm64 上与 dada `nativemetal-dada.patch`、0002 一起应用并编译进 `HakiosMetal`（arm64e），作业日志中无来自 `NativeBridgeMetalFrontend.mm` 的 warning/error，产物二进制中核对到 0003 的全部格式串（见下“A-12 CI 状态”）。其新增代码只用到该文件已用过的属性/常量（`d.allowGPUOptimizedContents`、`d.textureType`、`d.sampleCount`、`d.storageMode`、`d.resourceOptions`、`d.cpuCacheMode`、`d.hazardTrackingMode`、`d.arrayLength`、`d.depth`；`MTLResource*Mask/Shift`；`nmb_heap_size`；`consoleLine`；`std::atomic`）。格式串 `%lu/%llu/%d` 与参数个数（拒绝行 23 个、建堆行 8 个、兜底行 1 个）此前已逐项人工核对；`sa[0]/sa[1]` 等 `uint64_t` 沿用 dada 原行的 `%llu` 写法（LP64 下与 `unsigned long long` 同宽同 ABI 习惯）。
- 拒绝行变长（追加约 110 字符）后，控制台一行可能折行（截图里已有折行）；按关键字 `optimized=` 检索即可。前 40 次限制未变，若日志早期被 40 次拒绝占满，后续拒绝只走 `NBLOG`（`os_log`，不落内核控制台）。
- `native-metal: heap created #N` 是全进程共享的静态计数：一个进程先建的 8 个堆会占满名额（可能大多是无关的小堆），若 SpringBoard 的 131,072 堆排在第 9 个之后就不会被打印——这是“前 8 次”限流的已知取舍；若下次没看到 131,072 的 `heap created`，可考虑把限额提到更多或按大小过滤（本轮严格按任务要求取 8）。
- 兜底成功时 `own.resourceOptions` 只是把堆的 storage/cpuCache 位赋给独立纹理（dada 原逻辑）；`own` 的 `hazardTrackingMode` 等仍为描述符原值——诊断只打印不修改。
- `allowGPUOptimizedContents` 未透传（§4）：若客户端用 `optimized=NO` 的描述符查询/创建，两边都按 `true` 处理，仍一致，但与系统 Metal 的未压缩行为可能不同；属于另一条潜在差异，本轮未改。
- 文档同步：`docs/BUILD_INTEGRITY.md` 已同步记录 `gpu2-metal-macos.yml` 的 `patches/gpu2/*.patch` 触发路径（A-12 合并后）。

### A-12 CI 状态（补充）

- 早期两次 `gpu2-metal` 运行均因 macOS runner 容量被 GitHub 系统取消，**非代码失败**，未执行任何构建步骤、无 artifact：
  - run `49772375184`（push，HEAD `0953915`）：job `153334135769`，2026-12-16T10:13:05Z–10:28:07Z，`cancelled`；annotation：`The job was not acquired by Runner of type hosted even after multiple attempts`。
  - run `49776048019`（workflow_dispatch，HEAD `0953915`）：job `153346822769`，2026-12-16T10:33:00Z–10:48:02Z，`cancelled`；同一 annotation。
- **A-12.1 成功构建**：workflow_dispatch run `49941828204`（`haotian/phase1-shell-bringup`，HEAD `6c47f39c0f15616b8f1472f4cda181fcfce15c02`，2026-12-17T00:29:49Z 创建、00:38:32Z 完成，`status=completed, conclusion=success`）。job `153931596503` 于 00:29:59Z 在 `macos-15`（macOS 15.8.3，Xcode 16.4，iPhoneOS SDK 18.5，rustc 1.102.0-nightly 2026-12-15）启动；checkout、Xcode、工具安装、Rust nightly、`Build HakiosMetal.bundle and libvulkan_freedreno.dylib`、upload-artifact 各步骤全部 success。日志显示 `build-gpu2-metal.sh` 完成 `== 2. Applying … patches ==`（`:76` dada `nativemetal-dada.patch`、`:102` 0002、`:104` 0003，脚本 `set -euo pipefail`），随后 Mesa/Turnip、metal2vulkan Rust 桥、`HakiosMetal.bundle` 构建并进入 `== 6. Verification ==`（`HakiosMetal` 与 `libvulkan_freedreno.dylib` 均为 non-fat `arm64e`）。日志中的 warning 只有 Mesa `timespec.h` 的 `NSEC_PER_SEC` 重定义、Rust manifest `package.homepage` 冗余、linker `-undefined dynamic_lookup is deprecated on iOS` / `ignoring duplicate libraries`，**无来自 `NativeBridgeMetalFrontend.mm`（0003）的 warning 或 error**。
- Artifact `haotian-gpu2-metal-arm64e-6c47f39c0f15616b8f1472f4cda181fcfce15c02`（artifact id `17066535929`，zip 11,823,933 B，sha256 `b5407cfd4734e6909605c9ee29897bda85b79fc47f311dbd2cce6f1ed573c1ab`，与作业日志 “SHA256 digest of uploaded artifact zip” 一致；保留 30 天）。zip 内 6 个文件，解压后哈希与 `SHA256SUMS.txt`（sha256 `c18dbe37e97a243f338d77434dd891afc486b5db2324c0f48df258b628058d9e`）逐一相符：
  - `HakiosMetal.bundle/HakiosMetal` 19,437,968 B，sha256 `5c9c2c143e2fe054648f3e62598ecb721187b4ab799ee8c5cb8d78413b99a6b0`，Mach-O arm64e；
  - `HakiosMetal.bundle/libvulkan_freedreno.dylib` 17,444,096 B，sha256 `8d46c2846f992c27977bd3910a7e770e2feb5e65ee11d76d212204c702a2ccc0`，Mach-O arm64e；
  - `HakiosMetal.bundle/Info.plist` 605 B，sha256 `097b8dbf2b67f03c6f67a16146ce2a1d38a6722ab8fc3153acf85fd0320c0be5`；
  - `HakiosMetal.bundle/_CodeSignature/CodeResources` 2,042 B，sha256 `db50631ad71535b6ee18c5e3e3f0b9294568de65082cf9c0e0d0d91ddcef4680`；
  - `NativeAdrenoMetal.clients` 2 B（内容 `*\n`），sha256 `cdbcae15105d6b781e620813c79c7e868740d4e9cc53ce6f5fcbbc12387adf4b`（客户端通配列表，非代码）。
- **0003 已编译进产物（实测）**：对解压后的 `HakiosMetal.bundle/HakiosMetal` 用 `grep -a -F -c` 逐一命中 0003 的全部格式串（各 1 次）：`heap fallback ok (%llu so far)`、`heap fallback standalone failed (%llu so far)`、`heap created #%d: size %llu (heap %llu)`、`optimized=%d textureType=%lu samples=%lu storageMode=%lu`、`cpuCacheMode=%lu hazardTrackingMode=%lu arrayLength=%lu depth=%lu`（dada 原有 `heap texture made apart (%llu so far)` 亦在）。`NativeAdrenoMetal.clients` 中无这些串。由此确认 0003 与 0001/0002 一起在真实 macOS arm64 编译器上编译、链接进最终 bundle；**仍无上机运行**，诊断输出与兜底行为待下次真机日志确认。
- 证据存档（本机）：`work/tmp/a121-gpu/`（`artifact.zip`、解压目录 `artifact/`、作业日志 `log/job.log` 195,366 B sha256 `a56f17966986e58ddbd283f1810f735460a07ca402d0be274f47c0a1548f6089`、API 元数据 `run_49941828204.txt`、汇总 `EVIDENCE.md`）。
