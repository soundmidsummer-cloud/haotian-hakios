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
for line in ('', 'bb=1 voice_audio=0', 'bb=0 voice_audio=1 mic_pad_db=18'):
    validate(line)
for line in ('bb=2', 'bb=01', 'bb=1 bb=0', 'voice_audio=-1', 'bb=1 voice_audio=1',
             'mic_pad_db=19', 'voice_audio', 'mic_pad_db=-5'):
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
status = cell.split('make_cell_entry(BOOL')[1].split('BOOL lone_second')[0]
assert 'cellular_bars1"' in status and 'cellular_bars2"' in status
assert 'bars = 1;' not in status and 'cellular_bars"' not in status
assert 'strcmp(name, "getActiveContexts:") &&' in cell
assert 'bootarg_has(ba, "bb=1")' in Path('tools/mkxpc.c').read_text()
assert 'test-session.py' in Path('.github/workflows/check.yml').read_text()
patches = list(Path('patches').glob('kernel-*.patch'))
assert len({p.name.split('-')[1] for p in patches}) == len(patches)
if '--static' in sys.argv:
    sys.exit(0)

k = root / 'upstream/kernel'
board = k / 'drivers/board'
audio = (board / 'audio_sm8750.c').read_text()
modem = (board / 'modem_sm8750.c').read_text()
mic = (board / 'mic_sm8750.c').read_text()
nas = (board / 'nas.c').read_text()
loc = (k / 'components/location/inject_locationd_gnss.c').read_text()
assert 'vm_read_overwrite(' in loc and 'got == size' in loc
assert 'memcmp((const void *)(uintptr_t)at' not in loc
assert 'voice_audio_enable, CTLFLAG_RD' in audio and 'ven == 1u' in audio
assert 'en == 1U' in (k / 'drivers/iokit/HakiosBaseband.cpp').read_text()
assert modem.count('voice_sync_audio();') == 4


def extract(source, start, stop):
    i = source.index(start)
    return source[i:source.index(stop, i)]


program = r'''
#include <assert.h>
#include <string.h>
#include <stdio.h>
#include "board/nas.h"
#define hakios_say(...) ((void)0)
#define thread_wakeup(x) ((void)0)
#define vsay(...) ((void)0)
static uint64_t g_voice_request;
static bool voice_sub_audio[2];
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
    voice_sync_audio(); assert(first==g_voice_request);
    voice_sub_audio[0]=true; voice_sync_audio();
    assert((uint32_t)g_voice_request==0x11c05000);
    voice_sub_audio[0]=false; voice_sync_audio();
    assert((uint32_t)g_voice_request==0x11dc5000 && first!=g_voice_request);
    voice_sub_audio[1]=false; voice_sync_audio();
    assert(!(uint32_t)g_voice_request);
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
