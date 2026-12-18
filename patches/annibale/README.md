# annibale patches (haotian, a12.8 / A-13)

Patches on top of the pinned K90 AnnibaleMetal stack that `scripts/build-annibale-metal.sh`
builds (`iola1999/hackios-xnu-kernel@c8102945` + `iola1999/hackios-xnu-userland@3b33f375` +
Mesa 26.2.5 with the K90 rebase-26 series). Applied by `build-annibale-metal.sh` in step 2b,
**after** all K90 patches, with `--fuzz=0`; the script greps `QOS_CLASS_BACKGROUND` and
fails on any `.rej`. They are out-of-series for `build_manifest.py`
(`OUT_OF_SERIES_PREFIXES` has `annibale/`).

| # | Target (pinned) | Change | Why |
|---|---|---|---|
| 0001 | `k90-kernel/tools/userland-driver/annibalemetal_prewarm.inc` (`c8102945`) | `rw_prewarm_thread`: `pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0)` → `QOS_CLASS_BACKGROUND` | During a cold-cache boot the prewarm replay otherwise competes with SpringBoard and the system daemons for CPU; background QoS lets foreground threads run first. A draw that needs a pipeline before the replay reaches it builds its own copy at its own priority (K90 `annibalemetal_pipecache.inc` request path). |
| 0002 | Mesa 26.2.5 `src/gallium/drivers/freedreno/ir3/ir3_gallium.c` (after K90 `ir3-compile-steal.patch`) | `ir3_queue_thread_qos`: `pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0)` → `QOS_CLASS_BACKGROUND` | Same reason for the ir3 compile-queue threads; K90's `ir3_get_shader()` still steals and runs the initial-variant job on the waiting render thread at that thread's own QoS, so a draw does not wait behind the background queue. |

Background: `docs/A12_8_SHADER_CACHE_BOOT_DIAG.md` §3.2. To revert the QoS behaviour, drop the
matching patch from this directory (the build fails loudly if the `QOS_CLASS_BACKGROUND` marker
is missing).
