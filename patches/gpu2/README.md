# gpu2 fixes (haotian)

Patches on top of dada's `gpu2/patches/` for the gpu2 Metal stack that `scripts/build-gpu2-metal.sh`
builds (`superboyyy/hakios-arm64e-dada`, `steelbrain/metal2vulkan`, `UniXNU/AdrenoMetal`).
`build-gpu2-metal.sh` applies them right after dada's patches; they are pinned to those versions
and are not part of the kernel patch series in `patches/kernel-*.patch`.

| # | Repo (pinned) | Fix | Log it removes (15 Dec on-device video) |
|---|---|---|---|
| 0001 | metal2vulkan `720ef1c` | `gpu_core_count()` reads 6 cores from the Adreno 830 (mesa `num_ccu`, 85fda3b); `maxVertexAmplificationCount` answers 1; `maxComputeThreadgroupMemory` answers `max_threadgroup_memory_length` | `native-metal: no device answer` for those three |
| 0002 *(disabled)* | AdrenoMetal `c6d29ca` | **Retired from `scripts/build-gpu2-metal.sh`**: returning an empty archive instead of `nil` caused CoreAnimation in `backboardd` to accept the archive and hit a 12-second `BinaryArchiveMiss` storm across QuartzCore render pipelines (`IMG_3315.MOV`, `00:39.5`–`00:52.4`), pushing SoC boot temperature from `74.9 C` to `89.6 C` (`thermal: held back 2 of 13`). Kept in-tree for reference only. | — (reverted) |
| 0003 | AdrenoMetal `c6d29ca` (after dada `nativemetal-dada.patch`) | diagnostics only, no behaviour change: the heap-texture-refused console line adds `optimized=`/`textureType=`/`samples=`/`storageMode=`/`resourceOptions=`/`cpuCacheMode=`/`hazardTrackingMode=`/`arrayLength=`/`depth=`; the first 8 `newHeapWithDescriptor:` calls print `native-metal: heap created #N: size %llu (heap %llu), type %lu, storageMode %lu, resourceOptions %lu, cpuCacheMode %lu, hazardTrackingMode %lu`; the automatic heap's fallback prints `native-metal: heap fallback ok (N so far)` / `native-metal: heap fallback standalone failed (N so far)` (first and every 50th) | no line removed (diagnostic): characterises the `heap texture refused: 122x122 … in a heap of 131072` from the 15 Dec video (`docs/GPU_HEAP_BRINGUP.md`) |
| 0004 | AdrenoMetal `c6d29ca` (after `0003`) | Give `MTLHeapTypeAutomatic` heaps (`<= 64 MiB`) 2× backing headroom (with fallback to exact `d.size`) so uncompressed Turnip render targets (`1206x2622 pf 115`, `1350x852 pf 63`, `122x122 pf 80`) fit without per-frame standalone `gemNew`/SMMU TLB churn; rate-limit `NBLOG("native-metal: heap texture refused")` to first 8 when fallback succeeds | Eliminates `backboardd` 25 MiB heap `OutOfMemory(Heap)` churn (252 buffers/5s in `IMG_3320`) and `/dev/console` refusal spam |

Active patches (`0001`, `0003`, `0004`) apply cleanly in `scripts/build-gpu2-metal.sh`.
