# gpu2 fixes (haotian)

Patches on top of dada's `gpu2/patches/` for the gpu2 Metal stack that `scripts/build-gpu2-metal.sh`
builds (`superboyyy/hakios-arm64e-dada`, `steelbrain/metal2vulkan`, `UniXNU/AdrenoMetal`).
`build-gpu2-metal.sh` applies them right after dada's patches; they are pinned to those versions
and are not part of the kernel patch series in `patches/kernel-*.patch`.

| # | Repo (pinned) | Fix | Log it removes (15 Dec on-device video) |
|---|---|---|---|
| 0001 | metal2vulkan `720ef1c` | `gpu_core_count()` reads 6 cores from the Adreno 830 (mesa `num_ccu`, 85fda3b); `maxVertexAmplificationCount` answers 1; `maxComputeThreadgroupMemory` answers `max_threadgroup_memory_length` | `native-metal: no device answer` for those three |
| 0002 | AdrenoMetal `c6d29ca` | `nmb_binary_archive_new()` opens an empty archive when the file cannot be read | `BinaryArchive(InvalidFile …SiriUICore / IconRenderer / ReplayKit…)`, SpringBoard `first problem` |
