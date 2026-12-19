#!/bin/bash
set -u
{
echo '== date =='; date -u
echo '== python tests =='
cd /mnt/e/uefi/repo/boot/opencore && python3 -m unittest discover -s Utilities/tests 2>&1 | tail -4
echo '== host harness normal =='
cd Utilities/tests/sm8750 && gcc -std=c11 -O2 -Wall -Wextra -Werror -I../../.. test_sm8750_usb.c -o /tmp/h_norm && /tmp/h_norm
echo '== host harness diag (-DSM8750_USB_DIAG=1) =='
gcc -std=c11 -O2 -Wall -Wextra -Werror -DSM8750_USB_DIAG=1 -I../../.. test_sm8750_usb.c -o /tmp/h_diag && /tmp/h_diag
echo '== kits =='
cd /mnt/e/uefi/build && sha256sum Darwin-OpenCore-TWRP-sm8750-install-boot.zip Darwin-OpenCore-TWRP-sm8750-install-diag.zip
stat -c '%s %n' Darwin-OpenCore-TWRP-sm8750-install-boot.zip Darwin-OpenCore-TWRP-sm8750-install-diag.zip
} > /mnt/e/uefi/logs/build_tests_install.txt 2>&1
cat /mnt/e/uefi/logs/build_tests_install.txt
