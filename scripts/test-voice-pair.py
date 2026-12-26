"""Host test for the guarded SM8750 voice graph. Requires a patched kernel tree."""
from pathlib import Path
import os
import subprocess
import tempfile

s = (Path(__file__).resolve().parents[1] / "upstream/kernel/drivers/board/audio_sm8750.c").read_text()
def chunk(x,y):return s[s.index(x):s.index(y,s.index(x))]
h="""#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <assert.h>
#include <string.h>
#define __builtin_arm_dsb(x) ((void)0)
#define hakios_say(...) ((void)0)
static unsigned step, reject, fail_mask, posted;
static uint32_t g_token;
"""
h+=chunk('#define GPR_DOMAIN_ADSP','#define PERIOD_BYTES')
h+=chunk('struct gpr_pkt {','static bool\ngpr_cmd')
h+=chunk('#define VOICE_DMA_OFFSET','static int g_voice_audio_enable')
h+=chunk('static volatile uint8_t *g_vbuf;', 'static void\nvp_begin')
h+="""
static bool hakios_adsp_sm8750_gpr_send(void *buf,uint32_t n,uint32_t wait,uint32_t *op,uint32_t *res,uint32_t nw) {
 uint32_t w[32]={0}; assert(n<=128 && n>=24); memcpy(w,buf,n); assert(w[0]>>8==n && w[2]==OUR_VOICE_PORT);
 if (w[5]==OP_READ_BUF) {
   unsigned bit=1u<<(w[4]&15);
   assert(!wait && bit<(1u<<VOICE_SLOTS) && !(posted & bit));
   if (fail_mask & bit) return false;
   posted |= bit;
   return true;
 }
 step++; if (reject==step) return false;
 if (w[5]==OP_MEM_MAP) {*op=OP_MEM_MAP_DONE;res[0]=1;return true;}
 if (w[5]==OP_GRAPH_OPEN && step==7) {
   assert(w[9]==2152 && n==40 && w[6]==VOICE_CMD_OFFSET && w[8]==1);
   const volatile uint32_t *graph=(const volatile uint32_t *)(g_vbuf+VOICE_CMD_OFFSET);
   const uint32_t ids[]={0x8001001,0x8001000,0x8001002,0x8001003,0x8001004,0x8001061,0x8001162};
   const unsigned counts[]={2,3,3,24,27,5,2};
   unsigned at=0;
   for(unsigned i=0;i<7;i++) {
     assert(at+5<=w[9]/4);
     assert(graph[at]==(i==6 ? VCPM_IID : APM_IID));
     assert(graph[at+1]==ids[i] && graph[at+4]==counts[i]);
     if(i==4){
       unsigned source=0, output=0, ref=0;
       for(unsigned j=0;j<counts[i];j++){
         const volatile uint32_t *l=graph+at+5+j*4;
         if(l[2]==0x6096){assert(l[0]==0x41b6 && l[1]==1 && l[3]==2);source++;}
         if(l[2]==IID_VRX_MFC){assert(l[0]==0x6096 && l[1]==1 && l[3]==2);output++;}
         if(l[2]==0x458b){assert(l[0]==0x6096 && l[1]==3 && l[3]==2);ref++;}
       }
       assert(source==1 && output==1 && ref==1);
     }
     at+=4+((graph[at+2]+7)/8)*2;
   }
   assert(at*4==w[9]);
 }
 *op=GPR_BASIC_RSP_RESULT;res[0]=w[5];res[1]=0;return true;
}
"""
h+=chunk('static void\nvp_begin','static void\non_voice_gpr_event')
h+=chunk('static bool\nvoice_post_read','static bool\nvoice_post_write')
h+=chunk('static void voice_teardown_graphs(void);','void\nhakios_voice_audio_sm8750_set_call')
h+="""
int main(void){
 static uint8_t mem[VOICE_BUFFER_BYTES];g_vbuf=mem;g_voice_request=0x11dc5000;
 for (unsigned j=0;j<=13;j++){
   g_voice_map_handle=0;step=0;reject=j;
   bool ok=voice_setup_graphs(0x11dc5000);
   assert(ok==(j==0));
   if(ok){assert(step==13);voice_teardown_graphs();}
   assert(!(g_sg_cap_open||g_sg_rx_open||g_sg_play_open||g_sg_tx_open));
 }
 g_voice_request=0;step=0;reject=0;assert(!voice_setup_graphs(0x11dc5000));
 assert(!(g_sg_cap_open||g_sg_rx_open||g_sg_play_open||g_sg_tx_open));
 uint8_t failures[VOICE_SLOTS]={0};
 g_voice_rx_done_mask=fail_mask=15;
 assert(voice_refill_reads(failures) && !posted && g_voice_rx_done_mask==15);
 fail_mask=2;
 assert(voice_refill_reads(failures) && posted==13 && g_voice_rx_done_mask==2);
 fail_mask=0;
 assert(voice_refill_reads(failures) && posted==15 && !g_voice_rx_done_mask);
 assert(!failures[1] && voice_refill_reads(failures));
 posted &= ~2u; g_voice_rx_done_mask=fail_mask=2;
 for(unsigned i=0;i<3;i++) assert(voice_refill_reads(failures));
 assert(!voice_refill_reads(failures) && failures[1]==4 && posted==13);
 puts("PASS: paired setup, teardown, cancellation, 13 injected failures and bounded RX retries");
}
"""
with tempfile.TemporaryDirectory() as d:
    path = Path(d) / "session.c"
    path.write_text(h)
    binary = path.with_suffix("")
    subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-O1", str(path), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
