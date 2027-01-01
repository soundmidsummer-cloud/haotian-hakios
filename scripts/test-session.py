"""Exercise the actual board functions. --static also works without upstream."""
from pathlib import Path
import os
import runpy
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
os.chdir(root)
validate = runpy.run_path('scripts/validate-session.py')['validate']
for line in ('', 'bb=1 voice_audio=0', 'bb=0 voice_audio=1 mic_pad_db=18',
             'gpsd_compat=0', 'gpsd_compat=1', 'bb=1 modem_sm8750=1 gnss_probe=1 gpsd_compat=1'):
    validate(line)
for line in ('bb=2', 'bb=01', 'bb=1 bb=0', 'voice_audio=-1', 'bb=1 voice_audio=1',
             'ufs_write=1', 'ufs_write=0x1', 'var_apfs=1', 'scmi_gov=1 xuanyuan_schedd=1',
             'mic_pad_db=19', 'voice_audio', 'mic_pad_db=-5',
             'gpsd_compat=2', 'gpsd_compat=1 gpsd_compat=0',
             'gpsd_compat=1 gnss_live=1 modem_sm8750=1',
             'gpsd_compat=1 mkxpc_native=1',
             'gpsd_compat=1 display_nognss=1 root_apfs=ufs_darwin2'):
    try:
        validate(line)
    except ValueError:
        continue
    raise AssertionError(line)

pack = Path('scripts/pack-darwin26-boot.sh').read_text()
assert 'validate-session.py" "$CMDLINE"' in pack
for lib, proc in [('locationd-silo', 'locationd'), ('hakios-locationd', 'locationd'),
                  ('hakios-gnss', 'gpsd'), ('hakios-bb26', 'CommCenter abm-helper')]:
    assert pack.splitlines().count(f'/hakios/lib/lib{lib}.dylib {proc}') == 2
cell = Path('tools/inject_cellular.m').read_text()
ui = Path('tools/line_ui.m').read_text()
layout = ui.split('my_stbar_layout(id self, SEL _cmd)')[1].split('\n}')[0]
assert 'scheduleRefresh' not in layout and 'restore_hidden_views(container)' in layout
assert 'UIView *host = anchorLbl.superview;' in ui and 'host = bar;' not in ui
assert 'is_status_query(name)' in cell and 'answer_status(inv, make_data_status(), sync)' in cell
assert 'strncmp(arg, "^@", 2)' in cell and '[inv setReturnValue:&status]' in cell
status = cell.split('make_cell_entry(BOOL')[1].split('BOOL lone_second')[0]
assert 'cellular_bars1"' in status and 'cellular_bars2"' in status
assert 'bars = 1;' not in status and 'cellular_bars"' not in status
assert 'strcmp(name, "getActiveContexts:") &&' in cell
assert 'bootarg_has(ba, "bb=1")' in Path('tools/mkxpc.c').read_text()
assert 'test-session.py' in Path('.github/workflows/check.yml').read_text()
patches = list(Path('patches').glob('kernel-*.patch'))
assert len({p.name.split('-')[1] for p in patches}) == len(patches)
import plistlib
import re

def check_sink(config):
    services = set(config['MachServices'])
    immediate = set(config['ImmediateRejectServices'])
    protected = ('airplayd', 'endpointmanager.xpc', 'fairplayd', 'locationd', 'wifid', 'wifip2pd',
                 'audioanalyticsd', 'remindd', 'maps', 'commcenter', 'chronod', 'cloudd')
    assert not any(token in name.lower() for token in protected for name in services)
    assert immediate <= services
    expected = """BTAudioHALPlugin.xpc BTServer.le BluetoothDOServer StatusKit.local
        StatusKit.presence StatusKit.publish StatusKit.subscribe backupd bluetooth.classic.xpc
        bluetooth.xpc server.bluetooth server.bluetooth.classic.xpc server.bluetooth.general.xpc
        server.bluetooth.le.att.xpc usbaudiod wifianalyticsd wifianalyticsd.devicestore"""
    assert services - immediate == {'com.apple.' + item for item in expected.split()}


sink = plistlib.loads(pack.split("<<'XPCSINK'\n")[1].split('\nXPCSINK')[0].encode())
check_sink(sink)
for broken in (dict(sink, MachServices={**sink['MachServices'], 'com.apple.locationd': True}),
               dict(sink, ImmediateRejectServices=sink['ImmediateRejectServices'] + ['com.apple.backupd'])):
    try:
        check_sink(broken)
    except AssertionError:
        continue
    raise AssertionError('unsafe XPC sink')
select = runpy.run_path('scripts/collect-location.py')['select']
assert list(select('locationd pid=44 PC=0xabc private\nlocationd pos=1.23')) == ['locationd pid=44 PC=0xabc']
assert list(select('#hklocd,patch,image slide=123,0')) == ['#hklocd,patch,image slide=123,0']
assert list(select('#hklocd,accuracy,23G90,pid,48,ready,1\n#hklocd,accuracy,directory,pid,48,1\n#hklocd,accuracy,no-bundle,pid,48,0')) == [
    '#hklocd,accuracy,23G90,pid,48,ready,1',
    '#hklocd,accuracy,directory,pid,48,1',
    '#hklocd,accuracy,no-bundle,pid,48,0',
]
sys.path.insert(0, str(root / 'scripts/device-test'))
from variants import generate, variants, xnup_pack, xnup_parse
from check import BASE
with tempfile.TemporaryDirectory() as tmp:
    dest = Path(tmp)
    args = BASE + ' cpus=7 wifi_sm8750=4 modem_sm8750=1'
    entries = [('kernel', b'kernel'), ('ramdisk', b'ramdisk')]
    (dest / 'Full.xnup').write_bytes(xnup_pack(entries, args))
    generate(dest)
    for name, suffix in variants.items():
        payload = xnup_parse((dest / (name + '.xnup')).read_bytes())
        assert payload == entries + [('cmdline', (args + ' ' + suffix).encode() + b'\0')]
    (dest / 'Full.xnup').write_bytes(xnup_pack(entries, args + ' bb=1'))
    try:
        generate(dest)
    except ValueError:
        pass
    else:
        raise AssertionError('accepted two voice owners')

if '--static' in sys.argv:
    sys.exit(0)

k = root / 'upstream/kernel'
board = k / 'drivers/board'
pins = re.findall(r'^#define RWNFC_PIN_(\w+)\s+(\d+)u', (board / 'nfc_sm8750.h').read_text(), re.M)
assert dict(pins) == dict(SDA='40', SCL='41', VEN='42', CLKREQ='99', ESE_NRESET='46', IRQ='75')
touch = Path('board.dts').read_text().split('touch {', 1)[1].split('};', 1)[0]
bus = re.search(r'bus-pins\s*=\s*<([0-9 ]+)>', touch)
assert bus and list(map(int, bus[1].split())) == [32, 33, 34, 35]
assert not set(bus[1].split()).intersection(value for _, value in pins)
assert 'ST21NFC@0x08' in (board / 'nfc_sm8750.c').read_text()
assert 'xuanyuan-schedd' not in (board / 'scmi_perf.c').read_text()
audio = (board / 'audio_sm8750.c').read_text()
modem = (board / 'modem_sm8750.c').read_text()
mic = (board / 'mic_sm8750.c').read_text()
nas = (board / 'nas.c').read_text()
loc = (k / 'components/location/inject_locationd_gnss.c').read_text()
assert 'vm_read_overwrite(' in loc and 'got == size' in loc
assert 'hk_strlen' in loc and 'hk_strcmp' in loc
assert 'memcmp((const void *)(uintptr_t)at' not in loc
assert 'voice_audio_enable, CTLFLAG_RD' in audio and 'ven == 1u' in audio
assert 'en == 1U' in (k / 'drivers/iokit/HakiosBaseband.cpp').read_text()
assert modem.count('voice_sync_audio();') == 4
assert "running == failed" in audio and "failed = running;" in audio
assert "voice_refill_reads(rx_failures)" in audio


def extract(source, start, stop):
    i = source.index(start)
    return source[i:source.index(stop, i)]


program = r'''
#include <assert.h>
#include <string.h>
#include <stdio.h>
#include "board/nas.h"
#define hakios_say(...) ((void)0)
#define say(...) ((void)0)
#define thread_wakeup(x) ((void)0)
#define vsay(...) ((void)0)
static uint64_t g_voice_request;
static bool voice_sub_audio[2];
static bool g_route_earpiece;
static unsigned g_route_calls;
void hakios_audio_sm8750_set_route(bool earpiece) { g_route_earpiece = earpiece; g_route_calls++; }
void hakios_voice_audio_sm8750_set_call(bool, uint32_t) __attribute__((weak));
'''
program += extract(audio, 'void\nhakios_voice_audio_sm8750_set_call', 'static void\nvoice_audio_thread')
program += extract(modem, 'static uint32_t voice_audio_vsid;', 'static uint64_t imsa_next_us')
program += 'static uint32_t g_mic_pad_db;\n'
program += extract(mic, 'static uint32_t\nmic_attenuation', '\n}')
program += '\n}\n'
program += extract(nas, 'static uint16_t\nle16', 'static void\nnas_receive')
program += r'''
int main(void) {
    voice_sub_audio[1]=true; voice_sync_audio();
    uint64_t first=g_voice_request;
    assert((uint32_t)first==0x11dc5000);
    assert(g_route_earpiece && g_route_calls==1);
    voice_sync_audio(); assert(first==g_voice_request && g_route_calls==1);
    voice_sub_audio[0]=true; voice_sync_audio();
    assert((uint32_t)g_voice_request==0x11c05000 && g_route_calls==1);
    voice_sub_audio[0]=false; voice_sync_audio();
    assert((uint32_t)g_voice_request==0x11dc5000 && first!=g_voice_request);
    voice_sub_audio[1]=false; voice_sync_audio();
    assert(!(uint32_t)g_voice_request);
    /* Respect explicit user speaker choice before call connect */
    g_route_earpiece=false; voice_route_user_set=true;
    voice_sub_audio[0]=true; voice_sync_audio();
    assert(!g_route_earpiece && g_route_calls==1);
    voice_sub_audio[0]=false; voice_sync_audio(); voice_route_user_set=false;
    assert(mic_attenuation(false,false)==0 && mic_attenuation(true,true)==12);
    g_mic_pad_db=18; assert(mic_attenuation(true,true)==30);
    g_mic_pad_db=19; assert(mic_attenuation(true,false)==6);
    struct hakios_nas_client c={0};
    uint8_t ack[]={2,1,0,0x45,0,7,0,2,4,0,0,0,0,0};
    uint8_t sig[]={2,2,0,0x4f,0,11,0,2,4,0,0,0,0,0,0x12,1,0,186};
    c.state.registered=true;
    for(int slot=1;slot<=2;slot++) {
        nas_slot_reset(&c);
        c.requested_slot=slot; c.bind_tx=1; c.signal_tx=2;
        nas_slot_response(&c,sig,sizeof sig);
        assert(!c.slot_bars[0] && !c.slot_bars[1]);
        ack[10]=1; nas_slot_response(&c,ack,sizeof ack);
        assert(!c.confirmed_slot);
        ack[10]=0; c.bind_tx=1; nas_slot_response(&c,ack,sizeof ack);
        assert(c.confirmed_slot==slot);
        sig[1]=3; nas_slot_response(&c,sig,sizeof sig);
        assert(!c.slot_bars[slot-1]);
        sig[1]=2; nas_slot_response(&c,sig,sizeof sig);
        assert(c.slot_bars[slot-1]>0 && !c.slot_bars[2-slot]);
    }
    puts("PASS session generation, SIM handover, mic gain, NAS binding and stale responses");
}
'''
cc = os.environ.get('CC', 'cc')
with tempfile.TemporaryDirectory() as directory:
    binary = Path(directory) / 'test'
    subprocess.run([cc, '-std=c11', '-I', k / 'include', '-x', 'c', '-', '-o', binary],
                   input=program, text=True, check=True)
    subprocess.run([binary], check=True)
    subprocess.run([cc, '-DRW_BB26_HOST_TEST', 'tools/inject_bb26.c', '-o', binary], check=True)
    subprocess.run([binary], check=True, stdout=subprocess.DEVNULL)
