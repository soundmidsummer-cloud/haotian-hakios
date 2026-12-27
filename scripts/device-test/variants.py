"""Derive single-variable RAM tests from the locally verified Full payload."""
from pathlib import Path
import hashlib
import runpy
import sys

from check import check_args, require
scripts = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(scripts))
from pack_boot_payload import xnup_pack, xnup_parse

validate = runpy.run_path(str(scripts / 'validate-session.py'))['validate']
variants = {
    'Mic': 'mic_pad_db=6',
    'Voice': 'voice_audio=1',
    'RouteB': 'bb=1',
    'GPU': 'gpu_reclaim=1',
    'Power': 'diag=1 diag_sec=1800 diag_period_ms=5000',
    'Scenes': 'diag=1 diag_sec=1800 diag_period_ms=5000 scmi_scene=1',
    'Ladder': 'diag=1 diag_sec=1800 diag_period_ms=5000 th_ladder=1',
}


def generate(dest):
    base = xnup_parse((dest / 'Full.xnup').read_bytes())
    key, raw = base.pop()
    require(key == 'cmdline' and raw.endswith(b'\0'), 'Full cmdline')
    for name, args in variants.items():
        cmd = raw[:-1].decode() + ' ' + args
        validate(cmd)
        check_args(cmd, 'cpus=7 wifi_sm8750=4 modem_sm8750=1 ' + args)
        data = xnup_pack(base, cmd)
        require(len(data) <= 0x3fff000 and xnup_parse(data) == base + [('cmdline', cmd.encode()+b'\0')], name)
        path = dest / (name + '.xnup')
        path.write_bytes(data)
        (dest / (name + '.cmdline.txt')).write_text(cmd + '\n')
        (dest / (name + '.xnup.sha256')).write_text(hashlib.sha256(data).hexdigest() + '  ' + path.name + '\n')
