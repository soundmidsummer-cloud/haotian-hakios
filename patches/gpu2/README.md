# gpu2 fixes (haotian)

Patches on top of dada's `gpu2/patches/` for the gpu2 Metal stack that `scripts/build-gpu2-metal.sh`
builds (`superboyyy/hakios-arm64e-dada`, `steelbrain/metal2vulkan`, `UniXNU/AdrenoMetal`).
`build-gpu2-metal.sh` applies them right after dada's patches; they are pinned to those versions
and are not part of the kernel patch series in `patches/kernel-*.patch`.

| # | Repo (pinned) | Fix | Log it removes (15 Dec on-device video) |
|---|---|---|---|
| 0001 | metal2vulkan `720ef1c` | `gpu_core_count()` reads 6 cores from the Adreno 830 (mesa `num_ccu`, 85fda3b); `maxVertexAmplificationCount` answers 1; `maxComputeThreadgroupMemory` answers `max_threadgroup_memory_length` | `native-metal: no device answer` for those three |
| 0002 | AdrenoMetal `c6d29ca` | `nmb_binary_archive_new()` opens an empty archive when the file cannot be read | `BinaryArchive(InvalidFile …SiriUICore / IconRenderer / ReplayKit…)`, SpringBoard `first problem` |
| 0003 | AdrenoMetal `c6d29ca` (after dada `nativemetal-dada.patch` + 0002) | diagnostics only, no behaviour change: the heap-texture-refused console line adds `optimized=`/`textureType=`/`samples=`/`storageMode=`/`resourceOptions=`/`cpuCacheMode=`/`hazardTrackingMode=`/`arrayLength=`/`depth=`; the first 8 `newHeapWithDescriptor:` calls print `native-metal: heap created #N: size %llu (heap %llu), type %lu, storageMode %lu, resourceOptions %lu, cpuCacheMode %lu, hazardTrackingMode %lu`; the automatic heap's fallback prints `native-metal: heap fallback ok (N so far)` / `native-metal: heap fallback standalone failed (N so far)` (first and every 50th) | no line removed (diagnostic): characterises the `heap texture refused: 122x122 … in a heap of 131072` from the 15 Dec video (`docs/GPU_HEAP_BRINGUP.md`) |

All three apply cleanly in `scripts/build-gpu2-metal.sh` (`:76` dada `nativemetal-dada.patch`, `:101` 0001, `:102` 0002, `:104` 0003).
`gpu2-metal` workflow run `49941828204` (HEAD `6c47f39`, 2026-12-17) built them on `macos-15` (arm64e, Xcode 16.4) with
`conclusion=success`; artifact `haotian-gpu2-metal-arm64e-6c47f39c0f15616b8f1472f4cda181fcfce15c02`
(`HakiosMetal` sha256 `5c9c2c14…6b0`) contains the 0003 format strings. Not yet run on device.
