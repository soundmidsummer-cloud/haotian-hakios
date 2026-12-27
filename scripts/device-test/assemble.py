"""Run locally in a private staging directory. Never upload the device image."""
import hashlib
import json
import runpy
import subprocess
import sys
from pathlib import Path

from check import FW, GPU, check_args, require

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pack_boot_payload import xnup_pack, xnup_parse, USB_RECIPE_SHA256

root = Path(__file__).resolve().parents[2]
dest = Path(sys.argv[1]).resolve()
sha = (dest/'revision.txt').read_text().strip()
inputs = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else root
validate = runpy.run_path(str(root/'scripts/validate-session.py'))['validate']
require(not (dest/'READY').exists(), 'use a new output directory')
ci, metal, fw = [inputs/d for d in ('kernel', 'metal', 'fw')]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def sums(folder, filename, names):
    pairs = [s.split() for s in (folder/filename).read_text().splitlines() if s and not s.startswith('#')]
    expected = {k: v for v, k in pairs}
    for name in names:
        require(digest(folder/name) == expected[name], name)


def save(path, data):
    path.write_bytes(data)
    path.with_suffix(path.suffix+'.sha256').write_text(digest(path)+'  '+path.name+'\n')


manifest = json.loads((ci/'build-manifest.json').read_text())
require(manifest['git']['head'] == sha and manifest['build']['ok'] is True, 'wrong or incomplete build')
art = manifest['build']['artifact_file_sha256']
for f in list((ci/'darwin26-arm64e').rglob('*')) + [ci/'mach.development.bcm2837']:
    if f.is_file():
        require(digest(f) == art[f.relative_to(ci).as_posix()]['sha256'], f.name)
sums(metal, 'SHA256SUMS.txt', GPU)
sums(fw, 'SHA256SUMS', FW)
require(digest(inputs/'usb.bin') == USB_RECIPE_SHA256, 'USB recipe')
require(digest(inputs/'loader.efi') == '4471bb6e3c058e9a96633ce048c72351ebd9a6a1dd0cc05ef9ea6289ff78e8b2', 'resident loader')
require(digest(inputs/'identity.bin') == '52b8a19b5910b7f5632eb6cdf4adc294a5baba57e196288c5506cf4e93c920e4', 'identity')
require(digest(dest/'boot-p8-adb.img') == '0dc314300135be085d6840743332164c658d12b5cf33f9dca4eae3066976d52b', 'ADB image')
kernel = (ci/'mach.development.bcm2837').read_bytes()
for token in (b'audio_sm8750', b'adsp_sm8750', b'cs35l43', b'wifi_sm8750', b'modem_sm8750', b'gpu_coherent'):
    require(token in kernel, token.decode())
rd = dest/'full.apfs'
pack = ['bash', 'scripts/pack-darwin26-boot.sh']
out = subprocess.check_output(pack + ['--no-sync', '--ramdisk-only', '--artifact-dir', str(ci),
    '--metal', '2', '--annibale-dir', str(metal), '--fw-dir', str(fw), '--identity', str(inputs/'identity.bin'),
    '--fb-console-keep', '0', '--extra-args', 'th_boot_grace=0 mic_sm8750=1 mic_swr=1 mic_adc=3', '--out', str(rd)], cwd=root, text=True)
print(out)
base = out.split('boot-args: ')[-1].strip().replace('cpus=8', 'cpus=7')
disk = rd.read_bytes()
require(disk[32:36] == b'NXSB', 'APFS')
for name in (*GPU, 'HakiosAudio', 'haptic_check', 'libhakios-cellular.dylib', 'libhakios26.dylib', 'mkxpc'):
    require(Path(name).name.encode() in disk, name)
for name in FW:
    require((fw/name).read_bytes() in disk, name)
entries = [('loader.efi', (inputs/'loader.efi').read_bytes()), ('kernel', kernel), ('ramdisk', disk),
           ('usb-driver', (inputs/'usb.bin').read_bytes()), ('identity', (inputs/'identity.bin').read_bytes())]
profiles = [('Desktop', 0, 'off'), ('WiFi', 4, 'off'), ('Register', 0, 'register'),
            ('Data', 0, 'data'), ('Full', 4, 'data')]
for name, wifi, cell in profiles:
    radio = subprocess.check_output(pack + ['--print-radio-args', '--wifi-stage', str(wifi),
        '--cellular', cell], cwd=root, text=True).strip()
    cmd = base+' '+radio
    if wifi:
        cmd += ' wifi_coex=0 wifi_credits=2 wifi_settle=250'
    check_args(cmd, f'cpus=7 mic_sm8750=1 mic_swr=1 mic_adc=3 wifi_sm8750={wifi} modem_sm8750={int(cell != "off")}')
    require(('modem_sm8750_noipa=1' in cmd) == (cell == 'register'), 'registration mode')
    validate(cmd)
    data = xnup_pack(entries, cmd)
    require(len(data) <= 0x3fff000 and xnup_parse(data) == entries+[('cmdline', cmd.encode()+b'\0')], 'XNUP')
    save(dest/(name+'.xnup'), data)
    (dest/(name+'.cmdline.txt')).write_text(cmd+'\n')
    print(name, len(data), 'bytes')
if inputs != root:
    from variants import generate
    generate(dest)
(dest/'READY').write_text(sha+'\n')
