"""Shared checks for the device payload and the macOS pack record."""
import json
import sys
from pathlib import Path

FW = ('gen80000_zap.mbn', 'gen80000_gmu.bin', 'gen80000_sqe.fw', 'gen80000_aqe.fw')
GPU = ('AnnibaleMetal.bundle/AnnibaleMetal', 'AnnibaleMetal.bundle/Info.plist', 'libannibaleair.dylib')
BASE = 'root_apfs=ufs_darwin2 ufs_probe=4 metal=2 adreno8=14 gpu_coherent=1 adreno8_dcvs_drain=0 dpu_flip=1 dpu_scale=1 cs35l43=5 adsp_sm8750=1 audio_sm8750=1 thermal=2 th_boot_grace=0 th_critical=950 th_period_ms=500'


def require(ok, why):
    if not ok:
        raise SystemExit('STOP: ' + why)


def check_args(cmd, extra):
    tokens = cmd.split()
    for item in (BASE + ' ' + extra).split():
        prefix = item.split('=')[0] + '='
        require([s for s in tokens if s.startswith(prefix)] == [item], item)
    require('fb_console_keep=1' not in tokens, 'framebuffer console')
    require(len(cmd.encode()) < 880, 'loader command line too long')


if __name__ == '__main__':
    record = json.loads(Path(sys.argv[1]).read_text())
    require(record['artifact']['manifest_head'] == sys.argv[2], 'kernel SHA')
    check_args(record['cmdline'], 'wifi_sm8750=4 modem_sm8750=1')
    for section, names in [('gpu2', GPU), ('firmware', FW)]:
        for name in names:
            require(record[section]['files'][name]['bytes'] > 0, name)
    print('Metal 2, ADSP, haptics and radio pack checks passed')
