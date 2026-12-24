#!/bin/bash
set -e
build_kit() {
  dst="$1"; diag="$2"; out="$3"
  rm -rf "$dst"
  cp -a /mnt/e/uefi/repo "$dst"
  cd "$dst"
  git config core.autocrlf false
  git ls-files -z | xargs -0 -r sed -i 's/\r$//'
  for f in boot/opencore/Platform/OpenDuet/Sm8750Usb.h boot/opencore/Utilities/tests/test_sm8750.py boot/opencore/Utilities/tests/sm8750/test_sm8750_usb.c; do
    sed -i 's/\r$//' "$f"
  done
  if [ "$diag" = "1" ]; then
    sed -i 's/^#define SM8750_USB_DIAG 0$/#define SM8750_USB_DIAG 1/' boot/opencore/Platform/OpenDuet/Sm8750Usb.h
    grep -n '^#define SM8750_USB_DIAG' boot/opencore/Platform/OpenDuet/Sm8750Usb.h
  fi
  # (mark the new files intent-to-add AFTER line-ending fixes, as the kit lists tracked files)
  git add -N boot/opencore/Platform/OpenDuet/Sm8750Usb.h boot/opencore/Utilities/tests/test_sm8750.py boot/opencore/Utilities/tests/sm8750/test_sm8750_usb.c 2>/dev/null || true
  echo "=== building $out (diag=$diag) ==="
  python3 tools/opencore-kit.py --twrp --install --python /tmp/cpython-3.12.16-aarch64.tar.zst -o "$out" 2>&1 | tail -6
}
build_kit /tmp/kitrepo_boot 0 /mnt/e/uefi/build/Darwin-OpenCore-TWRP-sm8750-install-boot.zip
build_kit /tmp/kitrepo_diag 1 /mnt/e/uefi/build/Darwin-OpenCore-TWRP-sm8750-install-diag.zip
echo ALL_DONE
