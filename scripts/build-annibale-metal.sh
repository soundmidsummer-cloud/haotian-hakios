#!/usr/bin/env bash
# Build K90's SM8750 / Adreno 830 arm64e AnnibaleMetal stack for haotian (Xiaomi 15 Pro):
#   1. libannibaleair.dylib (Mesa 26.2.5 Gallium Freedreno + K90 AIR->NIR->ir3 frontend,
#      install name /annibale/lib/libannibaleair.dylib, adhoc-signed arm64e)
#   2. AnnibaleMetal.bundle (NSPrincipalClass=AnnibaleMetalDevice, compiled from K90's
#      annibalemetal.m + annibaledrawable.m + metal_plugin.plist, adhoc-signed arm64e)
#
# Reference: iola1999/hackios-redmi-k90-annibale (top 00fd5d0a3611b1cc0f88e84501ff008f518aa9a0),
#   - hackios-xnu-kernel   @ c8102945b3dde58a0210a275eac86b1642b3060b
#   - hackios-xnu-userland @ 3b33f37545ece83102a58a774d26643a8dde10ba
#   - Mesa 26.2.5          @ sha256 794b3d1729075dae7ebd47c7283b7ca0cdb5dec668f7f11cc0a5d82f6138a0a5
#
# Runs on macOS 15 with Xcode (iPhoneOS SDK), Homebrew (gpatch, ninja, bison, flex),
# and Python 3 venv (meson==1.12.1, mako, pyyaml, packaging).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${ANNIBALE_WORK:-$ROOT/work/annibale-metal-build}"
OUT="${ANNIBALE_OUT:-$ROOT/work/annibale-metal-out}"
SRC="$WORK/src"
BUILD="$WORK/build"
STUBS="$WORK/ios-stubs"

K90_KERNEL_REPO="https://github.com/iola1999/hackios-xnu-kernel.git"
K90_KERNEL_SHA="c8102945b3dde58a0210a275eac86b1642b3060b"
K90_USERLAND_REPO="https://github.com/iola1999/hackios-xnu-userland.git"
K90_USERLAND_SHA="3b33f37545ece83102a58a774d26643a8dde10ba"
MESA_VERSION="26.2.5"
MESA_URL="https://archive.mesa3d.org/mesa-${MESA_VERSION}.tar.xz"
MESA_SHA256="794b3d1729075dae7ebd47c7283b7ca0cdb5dec668f7f11cc0a5d82f6138a0a5"

mkdir -p "$SRC" "$BUILD" "$OUT"

clone_pin() {
	local dir="$1" url="$2" sha="$3"
	if [ ! -d "$dir/.git" ]; then
		git init -q "$dir"
		git -C "$dir" remote add origin "$url"
	fi
	if ! git -C "$dir" rev-parse --verify "${sha}^{commit}" >/dev/null 2>&1; then
		git -C "$dir" fetch --depth 1 origin "$sha" || {
			git -C "$dir" fetch --filter=blob:none origin
		}
	fi
	git -C "$dir" checkout -qf "$sha"
	git -C "$dir" clean -fdx
}

echo "== 1. Fetching pinned K90 kernel/userland sources and Mesa ${MESA_VERSION} =="
clone_pin "$SRC/k90-kernel" "$K90_KERNEL_REPO" "$K90_KERNEL_SHA"
clone_pin "$SRC/k90-userland" "$K90_USERLAND_REPO" "$K90_USERLAND_SHA"

TARBALL="$SRC/mesa-${MESA_VERSION}.tar.xz"
if [ ! -f "$TARBALL" ]; then
	curl -sL --fail -o "$TARBALL" "$MESA_URL"
fi
echo "${MESA_SHA256}  ${TARBALL}" | shasum -a 256 -c -

PATCH_BIN="gpatch"
if ! command -v "$PATCH_BIN" >/dev/null 2>&1; then
	PATCH_BIN="patch"
fi
echo "   using patch binary: $(command -v "$PATCH_BIN")"

echo "== 2. Patching Mesa ${MESA_VERSION} with K90 rebase-26 series (--fuzz=0) =="
MESA_SRC="$BUILD/mesa-${MESA_VERSION}"
rm -rf "$MESA_SRC" "$BUILD/mesa-build"
tar xJf "$TARBALL" -C "$BUILD"
find "$MESA_SRC" \( -name '*.rej' -o -name '*.orig' \) -delete

PATCHLOG="$BUILD/patch.log"
: > "$PATCHLOG"
export LC_ALL=C
for p in "$SRC/k90-userland"/tools/mesa/*.patch "$SRC/k90-userland"/tools/mesa/rebase-26/*.patch; do
	# Replaced by patches/annibale/0005 (K90 0038+0039+0040 per-draw DontCare / Memoryless GMEM).
	if [ "$(basename "$p")" = "0009-fd-resource-contents-undefined.patch" ]; then
		continue
	fi
	"$PATCH_BIN" -s --fuzz=0 --batch --no-backup-if-mismatch -d "$MESA_SRC" -p1 < "$p" >> "$PATCHLOG" 2>&1
done
REJECTS="$(find "$MESA_SRC" -name '*.rej' | LC_ALL=C sort || true)"
DROPPED="$(grep -cE 'File to patch:|malformed patch|fuzz' "$PATCHLOG" || true)"
if [ -n "$REJECTS" ] || [ "$DROPPED" != 0 ]; then
	echo "FAIL: Mesa patch rejects or fuzz detected" >&2
	cat "$PATCHLOG" >&2
	exit 1
fi

echo "== 2a. Verifying Mesa shader-cache cross-UID permissions, ABI namespace and key inputs (K90 0015) =="
grep -q 'ANNIBALE_IR3_CACHE_DIR' "$MESA_SRC/src/freedreno/ir3/ir3_disk_cache.c" || {
	echo "FAIL: Mesa ir3 disk cache namespace missing (0015-ir3-disk-cache-darwin-uuid)" >&2
	exit 1
}
grep -q 'get_darwin_macho_uuid' "$MESA_SRC/src/freedreno/ir3/ir3_disk_cache.c" || {
	echo "FAIL: ir3 disk cache key lacks the libannibaleair build UUID (compiler/IR ABI)" >&2
	exit 1
}
grep -q 'renderer = fd_dev_name(compiler->dev_id)' "$MESA_SRC/src/freedreno/ir3/ir3_disk_cache.c" || {
	echo "FAIL: ir3 disk cache key lacks the GPU renderer (chip identity)" >&2
	exit 1
}
grep -q 'fchmod(fd, 0666)' "$MESA_SRC/src/util/disk_cache_os.c" || {
	echo "FAIL: Mesa shader cache files are not 0666 (cross-UID shared)" >&2
	exit 1
}
grep -q 'chmod(path, 0777)' "$MESA_SRC/src/util/disk_cache_os.c" || {
	echo "FAIL: Mesa shader cache directories are not 0777 (cross-UID shared)" >&2
	exit 1
}

echo "== 2b. Applying haotian AnnibaleMetal patches (patches/annibale: boot QoS, AIR cache key, Memoryless; --fuzz=0) =="
for p in "$ROOT"/patches/annibale/*.patch; do
	case "$(basename "$p")" in
		0001-*) "$PATCH_BIN" -s --fuzz=0 --batch --no-backup-if-mismatch -d "$SRC/k90-kernel" -p1 < "$p" ;;
		0002-*) "$PATCH_BIN" -s --fuzz=0 --batch --no-backup-if-mismatch -d "$MESA_SRC" -p1 < "$p" ;;
		0003-*|0004-*) "$PATCH_BIN" -s --fuzz=0 --batch --no-backup-if-mismatch -d "$SRC/k90-kernel" -p1 < "$p" ;;
		0005-*) "$PATCH_BIN" -s --fuzz=0 --batch --no-backup-if-mismatch -d "$MESA_SRC" -p1 < "$p" ;;
		0006-*) "$PATCH_BIN" -s --fuzz=0 --batch --no-backup-if-mismatch -d "$SRC/k90-userland" -p1 < "$p" ;;
		0007-*) "$PATCH_BIN" -s --fuzz=0 --batch --no-backup-if-mismatch -d "$SRC/k90-kernel" -p1 < "$p" ;;
		*) echo "FAIL: unknown annibale patch $p" >&2; exit 1 ;;
	esac
done
grep -q 'QOS_CLASS_BACKGROUND' "$SRC/k90-kernel/tools/userland-driver/annibalemetal_prewarm.inc" || {
	echo "FAIL: annibale/0001 prewarm QoS patch did not apply" >&2
	exit 1
}
grep -q 'QOS_CLASS_BACKGROUND' "$MESA_SRC/src/gallium/drivers/freedreno/ir3/ir3_gallium.c" || {
	echo "FAIL: annibale/0002 ir3 compile-queue QoS patch did not apply" >&2
	exit 1
}
grep -q 'annibale-air-v3-chip-abi-features' "$SRC/k90-kernel/tools/userland-driver/annibalemetal_stitch.inc" || {
	echo "FAIL: annibale/0003 AIR cache key patch did not apply" >&2
	exit 1
}
grep -q 'annibaleChipId' "$SRC/k90-kernel/tools/userland-driver/annibalemetal_device_caps.inc" || {
	echo "FAIL: annibale/0003 chip-id accessor did not apply" >&2
	exit 1
}
grep -Fq 'chip == 0 || strcmp(driver_uuid, "none") == 0' "$SRC/k90-kernel/tools/userland-driver/annibalemetal_stitch.inc" &&
grep -Fq '"metal_quiet=1"' "$SRC/k90-kernel/tools/userland-driver/annibalemetal_commandbuffer.inc" &&
grep -Fq 'hb_due_us += interval' "$SRC/k90-kernel/tools/userland-driver/annibalemetal_commandbuffer.inc" || {
	echo "FAIL: annibale/0004 AIR identity guard or heartbeat interval missing" >&2
	exit 1
}
grep -Fq 'fd_cbufs_undefined' "$MESA_SRC/src/gallium/drivers/freedreno/freedreno_draw.c" &&
grep -Fq 'batch->in_gmem' "$MESA_SRC/src/gallium/drivers/freedreno/freedreno_gmem.c" &&
grep -Fq 'fd_cbufs_discard' "$SRC/k90-userland/tools/mesa/air/air_metal_render_draw.inc" &&
grep -Fq 'supportsMemorylessRenderTargets' "$SRC/k90-kernel/tools/userland-driver/annibalemetal_device_caps.inc" &&
grep -Fq 'MTLStorageModeMemoryless' "$SRC/k90-kernel/tools/userland-driver/annibalemetal_texture.inc" || {
	echo "FAIL: annibale/0005..0007 Memoryless / A830 32-wave patches did not apply" >&2
	exit 1
}
REJECTS="$(find "$SRC/k90-kernel" "$SRC/k90-userland" "$MESA_SRC" -name '*.rej' 2>/dev/null | LC_ALL=C sort || true)"
if [ -n "$REJECTS" ]; then
	echo "FAIL: annibale patch rejects: $REJECTS" >&2
	exit 1
fi

rm -rf "$MESA_SRC/src/annibale-drm" "$MESA_SRC/src/compiler/air"
cp -R "$SRC/k90-userland/tools/mesa/annibale-drm" "$MESA_SRC/src/annibale-drm"
cp -R "$SRC/k90-userland/tools/mesa/air" "$MESA_SRC/src/compiler/air"

# Verify cross-repo reflection header ABI match (K90 build-air.py contract)
cmp -s "$SRC/k90-kernel/tools/userland-driver/air_metal_reflection.h" "$MESA_SRC/src/compiler/air/air_metal_reflection.h" || {
	echo "FAIL: air_metal_reflection.h differs between k90-kernel and k90-userland" >&2
	exit 1
}

echo "== 3. Preparing Xcode iPhoneOS SDK and IOKit stub =="
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SDK_VER="$(xcrun --sdk iphoneos --show-sdk-version)"
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
IOS_VER="$SDK_VER"
CC="$(xcrun --sdk iphoneos --find clang)"
CXX="$(xcrun --sdk iphoneos --find clang++)"
AR="$(xcrun --sdk iphoneos --find ar)"
RANLIB="$(xcrun --sdk iphoneos --find ranlib)"
STRIP="$(xcrun --sdk iphoneos --find strip)"
# Homebrew prefixes differ between Intel and Apple Silicon hosts.
if command -v brew >/dev/null; then
    BISON_PREFIX="$(brew --prefix bison)"
    FLEX_PREFIX="$(brew --prefix flex)"
    export PATH="$BISON_PREFIX/bin:$FLEX_PREFIX/bin:$PATH"
fi
BISON="$(command -v bison)"

echo "   iPhoneOS SDK: $SDK (version $SDK_VER, target arm64e-apple-ios$IOS_VER)"
echo "   bison: $BISON ($("$BISON" --version | head -n 1))"

rm -rf "$STUBS"
mkdir -p "$STUBS/include/IOKit" "$STUBS/Frameworks/IOKit.framework"

# Pull authoritative Apple IOReturn.h from macOS SDK so every kIOReturn* value is exact.
cp "$MACOS_SDK/System/Library/Frameworks/IOKit.framework/Headers/IOReturn.h" "$STUBS/include/IOKit/IOReturn.h"

cat > "$STUBS/include/IOKit/IOKitLib.h" <<'HDR'
#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOReturn.h>
#include <mach/mach.h>
#include <mach/vm_types.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef mach_port_t io_object_t;
typedef io_object_t io_registry_entry_t;
typedef io_object_t io_service_t;
typedef io_object_t io_connect_t;
typedef uint32_t IOOptionBits;

#ifndef IO_OBJECT_NULL
#define IO_OBJECT_NULL ((io_object_t)0)
#endif
#ifndef kIOMapAnywhere
#define kIOMapAnywhere 0x00000001U
#endif
#ifndef kIOMasterPortDefault
#define kIOMasterPortDefault ((mach_port_t)0)
#endif

extern CFMutableDictionaryRef IOServiceMatching(const char *name);
extern io_service_t IOServiceGetMatchingService(mach_port_t mainPort, CFDictionaryRef matching);
extern kern_return_t IOServiceOpen(io_service_t service, task_port_t owningTask, uint32_t type, io_connect_t *connect);
extern kern_return_t IOServiceClose(io_connect_t connect);
extern kern_return_t IOConnectCallStructMethod(mach_port_t connection, uint32_t selector,
    const void *inputStruct, size_t inputStructCnt, void *outputStruct, size_t *outputStructCnt);
extern kern_return_t IOConnectMapMemory64(io_connect_t connect, uint32_t memoryType, task_port_t intoTask,
    mach_vm_address_t *atAddress, mach_vm_size_t *ofSize, IOOptionBits options);
extern kern_return_t IOConnectUnmapMemory64(io_connect_t connect, uint32_t memoryType, task_port_t fromTask,
    mach_vm_address_t atAddress);
extern kern_return_t IOObjectRelease(io_object_t object);
extern kern_return_t IOObjectRetain(io_object_t object);
extern kern_return_t IORegistryEntryGetRegistryEntryID(io_registry_entry_t entry, uint64_t *entryID);

#ifdef __cplusplus
}
#endif
HDR

cat > "$STUBS/Frameworks/IOKit.framework/IOKit.tbd" <<'TBD'
--- !tapi-tbd
tbd-version:     4
targets:         [ arm64-ios, arm64e-ios ]
install-name:    '/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit'
exports:
  - targets:     [ arm64-ios, arm64e-ios ]
    symbols:
      - _IOConnectCallStructMethod
      - _IOConnectMapMemory64
      - _IOConnectUnmapMemory64
      - _IOObjectRelease
      - _IOObjectRetain
      - _IORegistryEntryGetRegistryEntryID
      - _IOServiceClose
      - _IOServiceGetMatchingService
      - _IOServiceMatching
      - _IOServiceOpen
...
TBD

echo "== 4. Building Mesa 26.2.5 Freedreno + AIR (libannibaleair.dylib, arm64e) =="
CROSS="$BUILD/cross.ini"
COMMON_ARGS="['-arch', 'arm64e', '-isysroot', '$SDK', '-miphoneos-version-min=${IOS_VER}', '-I$STUBS/include', '-F$STUBS/Frameworks']"
CPP_ARGS="['-arch', 'arm64e', '-isysroot', '$SDK', '-miphoneos-version-min=${IOS_VER}', '-fuse-cxa-atexit', '-I$STUBS/include', '-F$STUBS/Frameworks']"
LINK_ARGS="['-arch', 'arm64e', '-isysroot', '$SDK', '-miphoneos-version-min=${IOS_VER}', '-F$STUBS/Frameworks']"

cat > "$CROSS" <<EOF
[binaries]
bison = '$BISON'
c = '$CC'
cpp = '$CXX'
objc = '$CC'
ar = '$AR'
ranlib = '$RANLIB'
strip = '$STRIP'
pkg-config = '/usr/bin/false'

[host_machine]
system = 'darwin'
subsystem = 'ios'
cpu_family = 'aarch64'
cpu = 'arm64e'
endian = 'little'

[properties]
needs_exe_wrapper = true

[built-in options]
c_args = $COMMON_ARGS
cpp_args = $CPP_ARGS
objc_args = $COMMON_ARGS
c_link_args = $LINK_ARGS
cpp_link_args = $LINK_ARGS
objc_link_args = $LINK_ARGS
EOF

MESON_OPTS=(
	--wrap-mode=nofallback
	--prefix=/annibale
	--libdir=lib
	--buildtype=release
	-Db_ndebug=true
	-Dplatforms=
	"-Dgallium-drivers=softpipe,freedreno"
	-Dfreedreno-kmds=msm
	-Dvulkan-drivers=
	-Dglx=disabled
	-Degl=disabled
	-Dgbm=disabled
	-Dosmesa=true
	-Dllvm=disabled
	-Dshared-glapi=enabled
	-Dgles1=disabled
	-Dgles2=enabled
	-Dopengl=true
	-Dzstd=disabled
	-Dxmlconfig=disabled
	-Dexpat=disabled
	-Dshader-cache=enabled
	-Dvalgrind=disabled
	-Dlibunwind=disabled
	-Dglvnd=disabled
	-Dvideo-codecs=
	-Dtools=
	-Dgallium-va=disabled
	-Dlmsensors=disabled
	-Dbuild-tests=false
)

PYTHONHASHSEED=0 env CC="$CC" CXX="$CXX" CFLAGS= CXXFLAGS= CPPFLAGS= LDFLAGS= \
	meson setup "$BUILD/mesa-build" "$MESA_SRC" --cross-file "$CROSS" "${MESON_OPTS[@]}"

PYTHONHASHSEED=0 ninja -C "$BUILD/mesa-build" src/gallium/drivers/freedreno/libannibaleair.dylib

AIR_OUT="$OUT/libannibaleair.dylib"
cp "$BUILD/mesa-build/src/gallium/drivers/freedreno/libannibaleair.dylib" "$AIR_OUT"
"$STRIP" -x "$AIR_OUT"
install_name_tool -id /annibale/lib/libannibaleair.dylib "$AIR_OUT"
codesign --force --sign - "$AIR_OUT"
chmod 755 "$AIR_OUT"

# Hard H-85 / K90 ABI verification on libannibaleair.dylib
GOT_ID="$(otool -D "$AIR_OUT" | sed -n 2p)"
[ "$GOT_ID" = "/annibale/lib/libannibaleair.dylib" ] || {
	echo "FAIL: libannibaleair.dylib LC_ID_DYLIB is '$GOT_ID', expected /annibale/lib/libannibaleair.dylib" >&2
	exit 1
}
nm -gU "$AIR_OUT" | grep -q ' _rwa_compute_get_reflection$' || {
	echo "FAIL: _rwa_compute_get_reflection missing from libannibaleair.dylib" >&2
	exit 1
}

echo "== 5. Building AnnibaleMetal.bundle (AnnibaleMetalDevice, arm64e) =="
BUNDLE="$OUT/AnnibaleMetal.bundle"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE"

xcrun --sdk iphoneos clang \
	-arch arm64e \
	-isysroot "$SDK" \
	-miphoneos-version-min="$IOS_VER" \
	-O1 \
	-fno-objc-arc \
	-bundle \
	-I"$STUBS/include" \
	-F"$STUBS/Frameworks" \
	-I"$SRC/k90-kernel/tools/userland-driver" \
	-framework Foundation \
	-framework IOKit \
	-framework Metal \
	-lobjc \
	"$SRC/k90-kernel/tools/userland-driver/annibalemetal.m" \
	"$SRC/k90-kernel/tools/userland-driver/annibaledrawable.m" \
	-o "$BUNDLE/AnnibaleMetal"

cp "$SRC/k90-userland/userland/src/gfx/metal_plugin.plist" "$BUNDLE/Info.plist"
codesign --force --sign - "$BUNDLE/AnnibaleMetal"
chmod 755 "$BUNDLE/AnnibaleMetal"

echo "== 6. Verification =="
lipo -info "$AIR_OUT" "$BUNDLE/AnnibaleMetal"
otool -hv "$AIR_OUT" "$BUNDLE/AnnibaleMetal"
otool -L "$AIR_OUT" "$BUNDLE/AnnibaleMetal"
if ! strings "$BUNDLE/AnnibaleMetal" | grep "AnnibaleMetalDevice" >/dev/null; then
	echo "FAIL: AnnibaleMetalDevice class marker missing from AnnibaleMetal" >&2
	exit 1
fi
if ! strings "$BUNDLE/AnnibaleMetal" | grep -F "metal_quiet=1" >/dev/null; then
	echo "FAIL: AnnibaleMetal lacks the 0004 boot-arg marker" >&2
	exit 1
fi
codesign -dv "$AIR_OUT" 2>&1 | grep -q "Signature=adhoc" || {
	echo "FAIL: libannibaleair.dylib is not adhoc-signed" >&2
	exit 1
}
codesign -dv "$BUNDLE/AnnibaleMetal" 2>&1 | grep -q "Signature=adhoc" || {
	echo "FAIL: AnnibaleMetal is not adhoc-signed" >&2
	exit 1
}
(cd "$OUT" && shasum -a 256 libannibaleair.dylib AnnibaleMetal.bundle/AnnibaleMetal AnnibaleMetal.bundle/Info.plist > SHA256SUMS.txt)
cat "$OUT/SHA256SUMS.txt"
