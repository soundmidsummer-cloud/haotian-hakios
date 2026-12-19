# XNULoader (boot/xnuloader)

XNULoader is the XNU loader: a freestanding UEFI application (PE32+ AArch64) that finds the
`XNUP` payload in RAM, chooses XNU's memory window from the firmware memory map, loads the
Mach-O kernel, builds the Apple-format device tree and `boot_args`, applies arm64e PAC setup and
jumps to XNU. It is not a new implementation in this repository.

## Provenance

| | |
| --- | --- |
| Upstream | `oosexgang/hakios-xnu-kernel` @ `common` `f6255b626910bede2f147b91f763af359119fd9f` |
| Path in upstream | `arch/arm64/boot/` (former HakiOS `base/xnuloader/`) |
| Lock | `upstream.lock [kernel]`, aliased by `upstream.lock [xnuloader]` (same SHA, path `arch/arm64/boot`) |
| Version | `XNULOADER v3  |  UEFI recovery` (printed by `loader.c:efi_main`) |
| Licence | APSL-2.0 (`upstream/kernel/LICENSES/other/APSL-2.0`, `NOTICE.md`) |
| Build flow | `arch/arm64/boot/build.sh`: `tools/gen_headers.py` → `clang -target aarch64-unknown-windows …` → `lld-link /subsystem:efi_application … /Brepro` (no EDK2) |
| Linux patches touching it | `patches/kernel-0003` (`dts/_template/board.dts`), `kernel-0070` (`src/run.c` acoustic-id), `kernel-0077` (`src/othercore_start.c`) — applied before building |

The source is assembled from the pinned checkout by `boot/xnuloader/build.sh`; no copy of
upstream loader code is kept here. The module owns only the manifest and the build adapter.

## Build (haotian / SM8750)

```sh
bash scripts/sync-upstream.sh                 # check out the pinned upstreams
bash scripts/apply-patches.sh                 # kernel + opencore patch series
bash boot/xnuloader/build.sh --out out-xnuloader
# or, on Windows Git Bash with LLVM for Windows:
bash scripts/build-loader.sh                  # delegates to this adapter
```

The adapter:

1. checks `upstream.lock [kernel].sha == [xnuloader].sha` and that the checkout HEAD is that pin;
2. requires the haotian payload flags (`-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL`)
   — haotian's OpenDuet config writes the payload at `0xB9000000`, unlike QEMU default
   `0xF0000000` and K90's `0xF0000000`/`0x03700000`;
3. stages `board.dts` / `soc.dtsi` into `arch/arm64/boot/dts/haotian/` via `tools/device.py`
   when absent, then runs `tools/boards.py check`;
4. runs the upstream `arch/arm64/boot/build.sh`;
5. verifies the generated `build/boards/platforms.h` carries `platform_haotian` with the
   SM8750 values (`io_base=0x100000`, `io_size=0x7ff00000`, `fb_base=0xfc800000`,
   `cores=8`, `core_shift=8`, `small_cores=0x3f`) and no K90/annibale table, and that the
   linked PE is AArch64 PE32+ subsystem 10 with a DIR64 relocation table, the
   `XNULOADER v3` banner, `haotian` and `darwin-board`;
6. writes `loader.efi`, `loader.sha256` and `loader.build.json` (source pin, flags, platform,
   hashes, toolchain) into the output directory.

Local (non-CI) note: the loader prints a placeholder identity unless `$IOS/DeviceTree.bin`
exists (`IDENTITY=`), as documented in `BUILDING.md`; CI runs without Apple IPSW data on
purpose. That affects Darwin identity data, not the loader/kernel interface or QEMU gate.
