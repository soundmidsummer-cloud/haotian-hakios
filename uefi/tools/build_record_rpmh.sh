#!/bin/bash
set -u
cd /mnt/e/uefi/repo || exit 1
{
echo '== uname =='; uname -a
echo '== python =='; python3 --version; clang --version | head -1
echo '== compileall =='; cd boot/opencore && python3 -m compileall -q Library Platform Utilities && echo compileall-ok
echo '== OpenCore tests =='; python3 -m unittest discover -s Utilities/tests 2>&1 | tail -4
echo '== SM8750 host harness =='
cd Utilities/tests/sm8750 && gcc -std=c11 -O2 -Wall -Wextra -Werror -I../../.. test_sm8750_usb.c -o /tmp/sm8750_t && /tmp/sm8750_t
echo '== OpenDuet build (RPMh) =='
cd /mnt/e/uefi/repo/boot/opencore && python3 - <<'EOF'
import sys
from pathlib import Path
sys.path.insert(0,'.')
from Library import OcDuetLib
out=Path('/mnt/e/uefi/logs/OpenDuet_rpmh.fd'); OcDuetLib.build(out)
print('OpenDuet bytes:', out.stat().st_size, 'warnings:', len(OcDuetLib.warnings))
for w in OcDuetLib.warnings: print('WARNING', w)
EOF
echo '== sha256 =='
sha256sum /mnt/e/uefi/logs/OpenDuet_rpmh.fd /mnt/e/uefi/logs/install_run/EFI/OC/UEFI/OpenDuet.bin /mnt/e/uefi/build/Darwin-OpenPick-haotian-boot-test.img
} > /mnt/e/uefi/logs/build_tests_rpmh.txt 2>&1
cat /mnt/e/uefi/logs/build_tests_rpmh.txt
