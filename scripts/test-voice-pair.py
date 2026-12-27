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
static unsigned step, reject, fail_mask, posted, dereg_mask;
static uint32_t g_token;
"""
h+=chunk('#define GPR_DOMAIN_ADSP','#define PERIOD_BYTES')
h+=chunk('struct gpr_pkt {','static bool\ngpr_cmd')
h+=chunk('#define VOICE_DMA_OFFSET','static int g_voice_audio_enable')
h+=chunk('static volatile uint8_t *g_vbuf;', 'static void\nvp_begin')
h+="""
static bool hakios_adsp_sm8750_gpr_send(const void *buf,uint32_t n,uint32_t wait,uint32_t *op,uint32_t *res,uint32_t nw) {
 uint32_t w[32]={0}; assert(n<=128 && n>=24); memcpy(w,buf,n); assert(w[0]>>8==n && w[2]==OUR_VOICE_PORT);
 if (w[5]==OP_READ_BUF) {
   unsigned bit=1u<<(w[4]&15);
   assert(!wait && bit<(1u<<VOICE_SLOTS) && !(posted & bit));
   if (fail_mask & bit) return false;
   posted |= bit;
   return true;
 }
 if (w[5]==OP_GET_CFG) {
   assert(wait==500 && nw==16 && n==104);
   assert(w[10]==VCPM_IID && w[11]==VCPM_PARAM_ACTIVE_KEYS && w[12]==44);
   *op=OP_GET_CFG_RSP;
   res[0]=0; res[4]=0; res[7]=3;
   res[8]=VCPM_KEY_VOCODER_CLASS; res[9]=VCPM_VOC_EVS;
   res[10]=VCPM_KEY_SAMPLING_RATE; res[11]=32000u;
   res[12]=0x080011b5u; res[13]=0x080011bau;
   return true;
 }
 step++; if (reject==step) return false;
 if (w[5]==OP_MEM_MAP) {*op=OP_MEM_MAP_DONE;res[0]=1;return true;}
 if (w[5]==OP_GRAPH_OPEN && step==7) {
   assert(w[9]==2176 && n==40 && w[6]==VOICE_CMD_OFFSET && w[8]==1);
   const volatile uint32_t *graph=(const volatile uint32_t *)(g_vbuf+VOICE_CMD_OFFSET);
   const uint32_t ids[]={0x8001001,0x8001000,0x8001002,0x8001003,0x8001004,0x8001061,0x8001162};
   const unsigned counts[]={2,3,3,24,27,5,2};
   unsigned at=0;
   for(unsigned i=0;i<7;i++) {
     assert(at+5<=w[9]/4);
     assert(graph[at]==(i==6 ? VCPM_IID : APM_IID));
     assert(graph[at+1]==ids[i] && graph[at+4]==counts[i]);
     if(i==0){
       unsigned p=at+5;
       for(unsigned j=0;j<2;j++){
         assert(graph[p]==(j ? SG_VOICE_TX : SG_VOICE_RX) && graph[p+1]==5);
         p+=2;
         unsigned saw_vsid=0, saw_1531=0;
         for(unsigned k=0;k<5;k++){
           uint32_t pid=graph[p], psz=graph[p+1], pval=graph[p+2];
           assert(psz==4);
           if(pid==0x080010ccu){assert(pval==0xffffffffu); saw_vsid++;}
           if(pid==0x08001531u){assert(pval==0x10u); saw_1531++;}
           p+=3;
         }
         assert(saw_vsid==1 && saw_1531==1);
       }
     }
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
 if (w[5]==OP_REGISTER_CFG) {
   assert(n==40 && w[8]==1 && w[9]>0 && (w[9]&7u)==0);
   uint32_t off=w[6];
   assert(off==VOICE_CAL_RX_OFFSET || off==VOICE_CAL_TX_OFFSET);
   const volatile uint32_t *cal=(const volatile uint32_t *)(g_vbuf+off);
   assert(cal[0]==VCPM_IID && cal[1]==VCPM_PARAM_CAL_TABLE && cal[3]==0);
   assert(cal[4]==1 && cal[5]==(off==VOICE_CAL_RX_OFFSET ? SG_VOICE_RX : SG_VOICE_TX));
   if (off==VOICE_CAL_RX_OFFSET) assert(step==8 && w[9]==1048);
   if (off==VOICE_CAL_TX_OFFSET) assert(step==9 && w[9]==3824);
 }
 if (w[5]==OP_DEREGISTER_CFG) {
   assert(n==40 && w[8]==1 && w[9]>0 && (w[9]&7u)==0);
   if (w[6]==VOICE_CAL_RX_OFFSET) {assert(w[9]==1048); dereg_mask |= 1u;}
   if (w[6]==VOICE_CAL_TX_OFFSET) {assert(w[9]==3824); dereg_mask |= 2u;}
 }
 if (w[5]==OP_SET_CFG && step==10) {
   assert(n==120 && w[10]==VCPM_IID && w[11]==VCPM_PARAM_VSID && w[12]==4 && w[14]==0x11dc5000u);
   assert(w[16]==VCPM_IID && w[17]==VCPM_PARAM_TX_DEV_CH && w[18]==8 && w[20]==0x11dc5000u && w[21]==1u);
   assert(w[22]==VCPM_IID && w[23]==VCPM_PARAM_CAL_KEYS && w[24]==16 && w[26]==0x11dc5000u && w[27]==1u);
   assert(w[28]==VCPM_KEY_VOLUME_LEVEL && w[29]==5u);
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
 assert(SG_VOICE_RX==0xb0000040u && SG_VOICE_TX==0xb000003fu);
 for (unsigned j=0;j<=16;j++){
   g_voice_map_handle=0;step=0;reject=j;dereg_mask=0;
   bool ok=voice_setup_graphs(0x11dc5000);
   assert(ok==(j==0));
   if(ok){assert(step==16);voice_log_active_keys(SG_VOICE_RX,"RX");voice_teardown_graphs();assert(dereg_mask==3u);}
   assert(!(g_sg_cap_open||g_sg_rx_open||g_sg_play_open||g_sg_tx_open||g_vcpm_rx_cal_reg||g_vcpm_tx_cal_reg));
 }
 g_voice_request=0;step=0;reject=0;assert(!voice_setup_graphs(0x11dc5000));
 assert(!(g_sg_cap_open||g_sg_rx_open||g_sg_play_open||g_sg_tx_open||g_vcpm_rx_cal_reg||g_vcpm_tx_cal_reg));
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
 puts("PASS: paired setup, VCPM cal/bind/keys, teardown, cancellation, 16 injected failures and bounded RX retries");
}
"""
with tempfile.TemporaryDirectory() as d:
    path = Path(d) / "session.c"
    path.write_text(h)
    binary = path.with_suffix("")
    subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-O1", str(path), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
