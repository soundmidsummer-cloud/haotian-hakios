#!/usr/bin/env bash
# Build the SM8750 / Adreno 830 arm64e Metal GPU stack for haotian (Xiaomi 15 Pro):
#   1. Mesa 85fda3b Turnip Gen8 Vulkan driver (libvulkan_freedreno.dylib, -Dfreedreno-kmds=darwin)
#      adapted to haotian's HakiosGPU IOKit service (BoardGPU.cpp + adreno_gen8.c)
#   2. steelbrain/metal2vulkan 720ef1c + UniXNU/AdrenoMetal c6d29ca Rust bridge (libnative_metal_bridge.a)
#      compiled with arm64e pointer authentication (-Zpointer-authentication=+calls,+return-addresses,+auth-traps,+intrinsics)
#   3. HakiosMetal.bundle (NSPrincipalClass=NativeAdrenoMetalDevice, bundling libvulkan_freedreno.dylib)
#
# Reference: superboyyy/hakios-arm64e-dada gpu2/ (pinned to f1ae906fcc43ba8f763663257724ba938fb820ab).
# Runs on macOS 15 with Xcode (iPhoneOS SDK), Homebrew (meson, ninja, bison, flex, glslang, spirv-tools, llvm),
# Python 3 (mako, pyyaml), and Rust nightly (with rust-src component).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${GPU2_WORK:-$ROOT/work/gpu2-build}"
OUT="${GPU2_OUT:-$ROOT/work/gpu2-out}"
SRC="$WORK/src"
BUILD="$WORK/build"

DADA_REPO="https://github.com/superboyyy/hakios-arm64e-dada.git"
DADA_SHA="f1ae906fcc43ba8f763663257724ba938fb820ab"
MESA_REPO="https://gitlab.freedesktop.org/mesa/mesa.git"
MESA_SHA="85fda3b36405bcaea8bffc64aa4f2651dc90770d"
M2V_REPO="https://github.com/steelbrain/metal2vulkan.git"
M2V_SHA="720ef1ce9ae2a2068999a8675717418b9416283e"
ADRENOMETAL_REPO="https://github.com/UniXNU/AdrenoMetal.git"
ADRENOMETAL_SHA="c6d29caad6d880cc8204ebe3bc34d77479a3255d"
ADRENO740_REPO="https://github.com/UniXNU/Adreno740.git"
ADRENO740_SHA="61eb7d3f5b840ca7fbb26e699cd4309b1e518977"
ADRENOPM4_REPO="https://github.com/UniXNU/AdrenoPM4.git"
ADRENOPM4_SHA="282606b528b2595bc4274ea7490b62b323f35a5f"
GOPFB_REPO="https://github.com/UniXNU/GopFramebuffer.git"
GOPFB_SHA="f39d82b40cab5a77c9f54c78585e58a6b46dc28e"

# Refuse stale outputs (also ignored or untracked files). Never force a checkout
# over an earlier build. Use *_WORK and *_OUT to choose a fresh pair.
for path in "$WORK" "$OUT"; do
	if [ -e "$path" ] && [ -n "$(ls -A "$path")" ]; then
		echo "refusing nonempty build directory: $path" >&2
		exit 1
	fi
done
export PYTHONHASHSEED=0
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
	git -C "$dir" checkout -q --detach "$sha"
	test "$(git -C "$dir" rev-parse HEAD)" = "$sha"
}

echo "== 1. Fetching pinned upstream sources =="
clone_pin "$SRC/dada" "$DADA_REPO" "$DADA_SHA"
clone_pin "$SRC/mesa" "$MESA_REPO" "$MESA_SHA"
clone_pin "$SRC/metal2vulkan" "$M2V_REPO" "$M2V_SHA"
clone_pin "$SRC/nativemetal" "$ADRENOMETAL_REPO" "$ADRENOMETAL_SHA"
clone_pin "$SRC/nativeadreno" "$ADRENO740_REPO" "$ADRENO740_SHA"
clone_pin "$SRC/adrenopm4" "$ADRENOPM4_REPO" "$ADRENOPM4_SHA"
clone_pin "$SRC/NativeMobileDisplay" "$GOPFB_REPO" "$GOPFB_SHA"

PATCHES="$SRC/dada/gpu2/patches"

echo "== 2. Applying SM8750/Adreno 830 patches & haotian HakiosGPU/HakiosMetal adaptation =="
git -C "$SRC/mesa" apply "$PATCHES/mesa-85fda3b-dada.patch"
python3 - "$SRC/mesa/src/freedreno/vulkan/tu_knl_darwin_redwood.h" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
assert '#define RW_SERVICE "RedwoodGPU"' in s
s = s.replace('#define RW_SERVICE "RedwoodGPU"', '#define RW_SERVICE "HakiosGPU"', 1)
p.write_text(s)
PY

git -C "$SRC/metal2vulkan" apply "$PATCHES/metal2vulkan-720ef1c-dada.patch"

git -C "$SRC/nativemetal" apply "$PATCHES/nativemetal-dada.patch"
python3 - "$SRC/nativemetal" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])

p = root / "CacheExport.h"
s = p.read_text()
assert 'matching("RedwoodGPU")' in s
p.write_text(s.replace('matching("RedwoodGPU")', 'matching("HakiosGPU")'))

p = root / "NativeAdrenoMetalPlugin.mm"
s = p.read_text()
assert '"/redwood/lib/%s"' in s
s = s.replace('"/redwood/lib/%s"', '"/hakios/lib/%s"')
s = s.replace('"/redwood/LaunchDaemons/com.redwood.stateexport.plist"', '"/hakios/LaunchDaemons/com.hakios.stateexport.plist"')
s = s.replace('"/private/var/mobile/Library/Caches/com.redwood.m2v-shared/"', '"/private/var/mobile/Library/Caches/com.hakios.m2v-shared/"')
p.write_text(s)

p = root / "NativeBridgeMetalFrontend.mm"
s = p.read_text()
assert '"RedwoodMetal"' in s
p.write_text(s.replace('"RedwoodMetal"', '"HakiosMetal"'))
PY

# haotian: fixes on top of dada's adaptation, from on-device logs (patches/gpu2/README.md).
# Note: 0002-adrenometal-binary-archive-opens-empty.patch is intentionally NOT applied:
# on-device video IMG_3315.MOV proved an empty archive triggers a 12s BinaryArchiveMiss storm
# in backboardd across QuartzCore render pipelines and drives SoC temp from 74.9 C to 89.6 C.
git -C "$SRC/metal2vulkan" apply "$ROOT/patches/gpu2/0001-metal2vulkan-answer-gpuCoreCount-amplification-and-threadgroup-memory.patch"
# 0003: diagnostics only (heap refusal fields, first heaps, fallback ok/failed); applies independently of 0002.
git -C "$SRC/nativemetal" apply "$ROOT/patches/gpu2/0003-nativemetal-heap-refusal-diagnostics.patch"
# 0004: 2x backing headroom for MTLHeapTypeAutomatic (<= 64 MiB) + rate-limited NBLOG on successful fallback.
git -C "$SRC/nativemetal" apply "$ROOT/patches/gpu2/0004-nativemetal-automatic-heap-headroom-and-quiet-fallback.patch"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SDK_VER="$(xcrun --sdk iphoneos --show-sdk-version)"
# Keep the arm64e ABI and minimum OS of the reviewed toolchain.
IOS_VER="18.5"  # as built in run 50050409016, independent of newer SDK defaults
CC="$(xcrun --sdk iphoneos --find clang)"
CXX="$(xcrun --sdk iphoneos --find clang++)"
AR="$(xcrun --sdk iphoneos --find ar)"
STRIP="$(xcrun --sdk iphoneos --find strip)"

echo "   iPhoneOS SDK: $SDK (version $SDK_VER, target arm64e-apple-ios$IOS_VER)"

export PATH="/opt/homebrew/opt/bison/bin:/opt/homebrew/opt/flex/bin:/opt/homebrew/opt/llvm/bin:/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"

echo "== 3. Building Mesa 85fda3b Turnip Gen8 (libvulkan_freedreno.dylib, arm64e) =="
B_TU="$BUILD/turnip-ios"
mkdir -p "$B_TU" "$OUT/turnip"
FLAGS="['-target', 'arm64e-apple-ios${IOS_VER}', '-isysroot', '$SDK', '-fstack-protector-strong']"
cat > "$B_TU/ios.cross" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
objc = '$CC'
ar = '$AR'
strip = '$STRIP'
pkg-config = '/usr/bin/false'
[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64e'
endian = 'little'
[properties]
needs_exe_wrapper = true
[built-in options]
c_args = $FLAGS
cpp_args = $FLAGS
objc_args = $FLAGS
c_link_args = $FLAGS
cpp_link_args = $FLAGS
objc_link_args = $FLAGS
EOF

MESON_OPTS=(
	-Dgallium-drivers=
	-Dvulkan-drivers=freedreno
	-Dfreedreno-kmds=darwin
	"-Dtu-darwin-abi-dir=$SRC/nativeadreno"
	-Dplatforms=macos
	-Dglx=disabled
	-Degl=disabled
	-Dgbm=disabled
	-Dopengl=false
	-Dgles1=disabled
	-Dgles2=disabled
	-Dllvm=disabled
	-Dshared-glapi=disabled
	-Dxmlconfig=disabled
	-Dshader-cache=enabled
	-Dtools=
	-Dbuild-tests=false
	-Dvideo-codecs=
	-Dvulkan-layers=
	-Dlibunwind=disabled
	-Dlmsensors=disabled
	-Dvalgrind=disabled
	-Dexpat=disabled
	-Dzstd=disabled
	-Dbuildtype=release
	-Db_ndebug=true
	-Dtu-builtin-source-id=haotian
	-Dtu-builtin-pack-header=
)
env CC="$CC" CXX="$CXX" CFLAGS= CXXFLAGS= CPPFLAGS= LDFLAGS= \
	meson setup "$B_TU/tu" "$SRC/mesa" --cross-file "$B_TU/ios.cross" --wrap-mode=nodownload "${MESON_OPTS[@]}"

BUILD_ID="$( (cd "$SRC/mesa" && git rev-parse HEAD && git -c core.abbrev=9 diff --no-color) | shasum -a 256 | cut -c1-40 )"
meson configure "$B_TU/tu" -Dtu-build-id="$BUILD_ID" >/dev/null
echo "   turnip build id: $BUILD_ID"
ninja -C "$B_TU/tu" src/freedreno/vulkan/libvulkan_freedreno.dylib

TURNIP="$OUT/turnip/libvulkan_freedreno.dylib"
cp "$B_TU/tu/src/freedreno/vulkan/libvulkan_freedreno.dylib" "$TURNIP"
install_name_tool -id /usr/lib/libvulkan_freedreno.dylib "$TURNIP"
"$STRIP" -x "$TURNIP"
nm -gU "$TURNIP" | grep -q ' T _vk_icdGetInstanceProcAddr' || { echo "FAIL: missing _vk_icdGetInstanceProcAddr"; exit 1; }
codesign -s - -f "$TURNIP"
lipo -info "$TURNIP"

echo "== 4. Building metal2vulkan Rust bridge (libnative_metal_bridge.a, arm64e PAC) =="
B_BR="$BUILD/bridge"
mkdir -p "$B_BR" "$OUT/bridge"
LLVM_AS="$(command -v llvm-as)"
"$LLVM_AS" -o "$B_BR/runtime_examples.air" "$SRC/metal2vulkan/crates/metal2vulkan-validation/fixtures/public/examples/runtime_examples.ll"
"$LLVM_AS" -o "$B_BR/function_constant.air" "$SRC/metal2vulkan/crates/metal2vulkan-validation/fixtures/public/kernel_function_constant_gate_fold.ll"

cat > "$B_BR/Cargo.toml" <<EOF
[package]
name = "native-metal-bridge"
version = "0.1.0"
edition = "2024"
[workspace]
[lib]
crate-type = ["staticlib"]
path = "$SRC/nativemetal/bridge/NativeMetalBridge.rs"
[dependencies]
metal2vulkan = { path = "$SRC/metal2vulkan/crates/metal2vulkan", features = ["ash"] }
metal2vulkan-runtime = { path = "$SRC/metal2vulkan/crates/metal2vulkan-runtime" }
libc = "0.2"
sha2 = { version = "0.10" }
[profile.release]
panic = "unwind"
debug = 0
lto = "thin"
EOF

RID="$( (git -C "$SRC/metal2vulkan" rev-parse HEAD; git -C "$SRC/metal2vulkan" -c core.abbrev=9 diff --no-color HEAD) | shasum -a 256 | cut -c1-32 )"
export NMB_RUNTIME_ID="$RID"
export NMB_FIXTURE_AIR="$B_BR/runtime_examples.air"
export NMB_FC_AIR="$B_BR/function_constant.air"
export IPHONEOS_DEPLOYMENT_TARGET="$IOS_VER"
export MACOSX_DEPLOYMENT_TARGET="14.0"

RUST_TARGET_RAW="$B_BR/arm64e-apple-ios.raw.json"
RUST_TARGET="$B_BR/arm64e-apple-ios-pauth.json"
rustc +nightly-2026-12-17 -Z unstable-options --print target-spec-json --target arm64e-apple-ios > "$RUST_TARGET_RAW"
python3 - "$RUST_TARGET_RAW" "$RUST_TARGET" <<'PY'
import json, pathlib, sys
d = json.loads(pathlib.Path(sys.argv[1]).read_text())
d["abi"] = "pauthtest"
d["llvm-abiname"] = "pauthtest"
d.pop("is-builtin", None)
pathlib.Path(sys.argv[2]).write_text(json.dumps(d, indent=1) + "\n")
PY

PAUTHTEST_SYSROOT="$SDK" \
CC_arm64e_apple_ios_pauth="$CC" \
CFLAGS_arm64e_apple_ios_pauth="-target arm64e-apple-ios${IOS_VER} -isysroot $SDK" \
RUSTFLAGS="-Zpointer-authentication=+calls,+return-addresses,+auth-traps,+intrinsics" \
cargo +nightly-2026-12-17 build --release \
	--manifest-path "$B_BR/Cargo.toml" \
	--target "$RUST_TARGET" \
	-Zjson-target-spec \
	-Zbuild-std=std,panic_unwind \
	--target-dir "$BUILD/m2v-target"

BRIDGE="$OUT/bridge/libnative_metal_bridge.a"
cp "$BUILD/m2v-target/arm64e-apple-ios-pauth/release/libnative_metal_bridge.a" "$BRIDGE"
ls -lh "$BRIDGE"

echo "== 5. Building HakiosMetal.bundle (NativeAdrenoMetalDevice, arm64e) =="
B_PL="$BUILD/plugin"
mkdir -p "$B_PL/gen"
{
	echo '// Generated from NativeMetal/shaders by build-gpu2-metal.sh; do not edit.'
	echo '#pragma once'
	echo '#include <stdint.h>'
	for s in "$SRC/nativemetal"/shaders/smoke_*; do
		n="$(basename "$s")"
		glslangValidator -V --target-env vulkan1.1 -o "$B_PL/$n.spv" "$s" >/dev/null
		spirv-val --target-env vulkan1.1 "$B_PL/$n.spv"
		python3 -c 'import struct,sys; d=open(sys.argv[1],"rb").read(); w=struct.unpack("<%dI" % (len(d)//4), d)
print("static const uint32_t kSpv_%s[] = {" % sys.argv[2].replace(".", "_"))
for i in range(0, len(w), 8): print("    " + ", ".join("0x%08x" % x for x in w[i:i+8]) + ",")
print("};")' "$B_PL/$n.spv" "$n"
	done
} > "$B_PL/gen/NativeTurnipShaders.h"

BUNDLE="$OUT/HakiosMetal.bundle"
test ! -e "$BUNDLE"
mkdir -p "$BUNDLE"

BASE=(-target "arm64e-apple-ios${IOS_VER}" -isysroot "$SDK" -O2 -fstack-protector-strong)
xcrun clang "${BASE[@]}" -std=c11 -c "$SRC/adrenopm4/AdrenoPM4.c" -o "$B_PL/AdrenoPM4.o"
xcrun clang++ "${BASE[@]}" -std=c++17 -fobjc-arc -Wno-deprecated-declarations -bundle \
	-I "$SRC/nativeadreno" -I "$SRC/adrenopm4" -I "$SRC/mesa/include" -I "$B_PL/gen" \
	-x objective-c++ "$SRC/nativemetal/NativeAdrenoMetalPlugin.mm" "$SRC/nativemetal/NativeBridgeMetalFrontend.mm" -x none \
	"$B_PL/AdrenoPM4.o" "$BRIDGE" -Wl,-dead_strip \
	-lobjc -framework Foundation -framework Metal -framework IOSurface -framework CoreFoundation \
	-o "$BUNDLE/HakiosMetal"

xcrun strip -x "$BUNDLE/HakiosMetal"
cp "$TURNIP" "$BUNDLE/libvulkan_freedreno.dylib"

plutil -create xml1 "$BUNDLE/Info.plist"
for kv in \
	CFBundleIdentifier=com.apple.HakiosMetal \
	CFBundleExecutable=HakiosMetal \
	CFBundlePackageType=BNDL \
	CFBundleVersion=1 \
	CFBundleShortVersionString=1 \
	NSPrincipalClass=NativeAdrenoMetalDevice \
	MinimumOSVersion="${IOS_VER}"; do
	plutil -insert "${kv%%=*}" -string "${kv#*=}" "$BUNDLE/Info.plist"
done

printf '*\n' > "$OUT/NativeAdrenoMetal.clients"
codesign -s - -f --identifier com.apple.HakiosMetal "$BUNDLE/HakiosMetal"
codesign -s - -f "$BUNDLE/libvulkan_freedreno.dylib"

echo "== 6. Verification =="
lipo -info "$BUNDLE/HakiosMetal" "$BUNDLE/libvulkan_freedreno.dylib"
otool -L "$BUNDLE/HakiosMetal"
otool -L "$BUNDLE/libvulkan_freedreno.dylib"
ls -lh "$BUNDLE" "$OUT/NativeAdrenoMetal.clients"
echo "READY: $BUNDLE"
