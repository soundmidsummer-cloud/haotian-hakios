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
#define lck_spin_lock(x) ((void)0)
#define lck_spin_unlock(x) ((void)0)
static bool g_voice_active_atomic;
#define hakios_say(...) ((void)0)
static unsigned step, reject, fail_mask, posted, dereg_mask;
static uint32_t g_token;
"""
h+=chunk('#define GPR_DOMAIN_ADSP','#define PERIOD_BYTES')
h+=chunk('struct gpr_pkt {','static bool\ngpr_cmd')
h+=chunk('#define VOICE_DMA_OFFSET','static int g_voice_audio_enable')
h+='static uint32_t db_to_q15(uint32_t below_eighths){static const uint16_t tbl[65]={32768,29205,26029,23198,20675,18427,16423,14637,13045,11627,10362,9235,8231,7336,6538,5827,5193,4628,4125,3677,3277,2920,2603,2320,2068,1843,1642,1464,1305,1163,1036,924,823,734,654,583,519,463,413,368,328,292,260,232,207,184,164,146,130,116,104,92,82,73,65,58,52,46,41,37,33,29,26,23,21};uint32_t db=below_eighths/8u;return db>=64u?0u:tbl[db];}\n'
h+=chunk('static uint32_t\nvoice_vol_to_q15','static int\nsysctl_voice_tx_gain_db')
h+=chunk('static inline int16_t\nvoice_soft_limit_i16','static int\nsysctl_voice_volume')
h+='static const int g_voice_default_en = ' + ('1' if 'static int g_voice_audio_enable = 1;' in s else '0') + ';\n'
cs35 = (Path(__file__).resolve().parents[1] / "upstream/kernel/drivers/board/cs35l43.c").read_text()
btn = (Path(__file__).resolve().parents[1] / "upstream/kernel/drivers/board/buttons.c").read_text()
assert "uint32_t gain = receiver ? 12u : cs35_spk_gain_db;" in cs35
assert "hakios_buttons_voice_vol_cb(b == &volume_up ? 10 : -10);" in btn
assert btn.count("10 : -10") >= 2
assert "g_voice_mute" in s and "sysctl_voice_mute" in s and "voice_mute" in s
fp_idx = s.index("fill_period(")
fp_end = s.index("hakios_guard_process", fp_idx)
fp_src = s[fp_idx:fp_end]
assert "/ 2);" in fp_src and "/ 8);" not in fp_src
vpw_idx = s.index("voice_post_write(uint32_t slot)")
vpw_end = s.index("g_voice_tx_sent++", vpw_idx)
vpw_src = s[vpw_idx:vpw_end]
assert vpw_src.index("echo_filter(") < vpw_src.index("voice_boost_db_to_q15(") < vpw_src.index("voice_soft_limit_i16(")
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
   assert(w[11]==VCPM_PARAM_ACTIVE_KEYS && w[12]==44);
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
   assert(w[9]==3312 && n==40 && w[6]==VOICE_CMD_OFFSET && w[8]==1);
   const volatile uint32_t *graph=(const volatile uint32_t *)(g_vbuf+VOICE_CMD_OFFSET);
   const uint32_t ids[]={0x8001001,0x8001000,0x8001002,0x8001003,0x8001004,0x8001061,0x8001162};
   const unsigned counts[]={6,7,7,29,32,9,3};
   unsigned at=0;
   for(unsigned i=0;i<7;i++) {
     assert(at+5<=w[9]/4);
     assert(graph[at]==(i==6 ? VCPM_IID : APM_IID));
     assert(graph[at+1]==ids[i] && graph[at+4]==counts[i]);
     if(i==0){
       unsigned p=at+5;
       const uint32_t vsgs[]={SG_VOICE_RX,SG_VOICE_TX,SG_VOICE_SYNC_TX,SG_VOICE_MFC_RX};
       for(unsigned j=0;j<4;j++){
         assert(graph[p]==vsgs[j] && graph[p+1]==5);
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
       for(unsigned j=0;j<2;j++){
         assert(graph[p]==(j ? SG_VOICE_RAT_TX : SG_VOICE_RAT_RX) && graph[p+1]==4);
         p+=2;
         unsigned saw_perf=0, saw_dir=0, saw_sc=0, saw_1531=0;
         for(unsigned k=0;k<4;k++){
           uint32_t pid=graph[p], psz=graph[p+1], pval=graph[p+2];
           assert(psz==4);
           if(pid==0x0800100eu){assert(pval==2u); saw_perf++;}
           if(pid==0x0800100fu){assert(pval==(j ? 1u : 2u)); saw_dir++;}
           if(pid==0x08001010u){assert(pval==0xffffffffu); saw_sc++;}
           if(pid==0x08001531u){assert(pval==0x10u); saw_1531++;}
           p+=3;
         }
         assert(saw_perf==1 && saw_dir==1 && saw_sc==1 && saw_1531==1);
       }
     }
     if(i==4){
       unsigned source=0, output=0, ref=0, rx_mfc_in=0, rx_rat_in=0, rx_rat_out=0;
       unsigned tx_rat_in=0, tx_sync_mfc=0, tx_sync=0, tx_sync_out=0;
       for(unsigned j=0;j<counts[i];j++){
         const volatile uint32_t *l=graph+at+5+j*4;
         if(l[2]==0x6096){assert(l[0]==0x41b6 && l[1]==1 && l[3]==2);source++;}
         if(l[2]==IID_VRX_POST_MFC){assert(l[0]==0x6096 && l[1]==1 && l[3]==2);output++;}
         if(l[2]==0x458b){assert(l[0]==0x6096 && l[1]==3 && l[3]==2);ref++;}
         if(l[0]==IID_VRX_POST_MFC && l[2]==IID_VRX_RAT){assert(l[1]==1 && l[3]==2);rx_rat_in++;}
         if(l[0]==IID_VRX_RAT && l[2]==IID_VRX_ENC){assert(l[1]==1 && l[3]==2);rx_rat_out++;}
         if(l[0]==IID_VTX_MFC && l[2]==IID_VTX_RAT){assert(l[1]==1 && l[3]==2);tx_rat_in++;}
         if(l[0]==IID_VTX_RAT && l[2]==IID_VTX_SYNC_MFC){assert(l[1]==1 && l[3]==2);tx_sync_mfc++;}
         if(l[0]==IID_VTX_SYNC_MFC && l[2]==IID_VTX_SYNC){assert(l[1]==1 && l[3]==2);tx_sync++;}
         if(l[0]==IID_VTX_SYNC && l[2]==0x47b8){assert(l[1]==1 && l[3]==2);tx_sync_out++;}
         if(l[0]==0x41b6 && l[2]==0x6096){rx_mfc_in++;}
       }
       assert(source==1 && output==1 && ref==1 && rx_mfc_in==1 && rx_rat_in==1 && rx_rat_out==1);
       assert(tx_rat_in==1 && tx_sync_mfc==1 && tx_sync==1 && tx_sync_out==1);
     }
     if(i==5){
       unsigned imcl=0;
       for(unsigned j=0;j<counts[i];j++){
         const volatile uint32_t *c=graph+at+5+j*12;
         if(c[0]==0x41b1 && c[1]==0x80000007u && c[2]==IID_VRX_RAT && c[3]==0x80000000u && c[8]==0x08001089u) imcl|=1u;
         if(c[0]==0x41b1 && c[1]==0x80000004u && c[2]==IID_VRX_RAT && c[3]==0xc0000001u && c[8]==0x080010c2u) imcl|=2u;
         if(c[0]==IID_VTX_RAT && c[1]==0x80000005u && c[2]==0x41b0 && c[3]==0x80000001u && c[8]==0x08001089u) imcl|=4u;
         if(c[0]==IID_VTX_RAT && c[1]==0x80000004u && c[2]==0x41b0 && c[3]==0x80000000u && c[8]==0x080010c2u) imcl|=8u;
       }
       assert(imcl==15u);
     }
     if(i==6){
       unsigned p=at+5, saw_sync=0;
       for(unsigned j=0;j<counts[i];j++){
         uint32_t sg=graph[p], np=graph[p+1], pid=graph[p+2], psz=graph[p+3], nt=graph[p+4];
         assert(np==1 && pid==VCPM_PROP_TAG_INFO && psz==4+nt*8);
         if(sg==SG_VOICE_SYNC_TX){
           assert(nt==1 && graph[p+5]==VCPM_TAG_TX_SMART_SYNC && graph[p+6]==IID_VTX_SYNC);
           saw_sync++;
         }
         p+=5+nt*2;
       }
       assert(saw_sync==1);
     }
     at+=4+((graph[at+2]+7)/8)*2;
   }
   assert(at*4==w[9]);
 }
 if (w[5]==OP_SET_CFG && step==8) {
   assert(n==40 && w[6]==VOICE_CMD_OFFSET && w[8]==1 && w[9]==112);
   const volatile uint32_t *cfg=(const volatile uint32_t *)(g_vbuf+VOICE_CMD_OFFSET);
   assert(cfg[0]==IID_VRX_POST_MFC && cfg[1]==0x08001024u && cfg[2]==12u && cfg[4]==48000u);
   assert(cfg[8]==IID_VRX_RAT && cfg[9]==PARAM_ID_RAT_MEDIA_FORMAT && cfg[10]==20u);
   assert(cfg[12]==48000u && cfg[13]==0x000f0010u && cfg[14]==1u && cfg[15]==1u && cfg[16]==1u);
   assert(cfg[18]==IID_VTX_RAT && cfg[19]==PARAM_ID_RAT_MEDIA_FORMAT && cfg[20]==20u);
   assert(cfg[22]==48000u && cfg[23]==0x000f0010u && cfg[24]==1u && cfg[25]==1u && cfg[26]==1u);
 }
 if (w[5]==OP_REGISTER_CFG) {
   assert(n==40 && w[8]==1 && w[9]>0 && (w[9]&7u)==0);
   uint32_t off=w[6];
   assert(off==VOICE_CAL_RX_OFFSET || off==VOICE_CAL_TX_OFFSET || off==VOICE_CAL_SYNC_TX_OFFSET || off==VOICE_CAL_MFC_RX_OFFSET);
   const volatile uint32_t *cal=(const volatile uint32_t *)(g_vbuf+off);
   assert(cal[0]==VCPM_IID && cal[1]==VCPM_PARAM_CAL_TABLE && cal[3]==0);
   if (off==VOICE_CAL_RX_OFFSET) {assert(step==9 && w[9]==1048 && cal[4]==1 && cal[5]==SG_VOICE_RX);}
   if (off==VOICE_CAL_TX_OFFSET) {assert(step==10 && w[9]==3824 && cal[4]==1 && cal[5]==SG_VOICE_TX);}
   if (off==VOICE_CAL_SYNC_TX_OFFSET) {assert(step==11 && w[9]==672 && cal[4]==1 && cal[5]==SG_VOICE_SYNC_TX);}
   if (off==VOICE_CAL_MFC_RX_OFFSET) {assert(step==12 && w[9]==200 && cal[4]==1 && cal[5]==SG_VOICE_MFC_RX);}
 }
 if (w[5]==OP_DEREGISTER_CFG) {
   assert(n==40 && w[8]==1 && w[9]>0 && (w[9]&7u)==0);
   if (w[6]==VOICE_CAL_RX_OFFSET) {assert(w[9]==1048); dereg_mask |= 1u;}
   if (w[6]==VOICE_CAL_TX_OFFSET) {assert(w[9]==3824); dereg_mask |= 2u;}
   if (w[6]==VOICE_CAL_SYNC_TX_OFFSET) {assert(w[9]==672); dereg_mask |= 4u;}
   if (w[6]==VOICE_CAL_MFC_RX_OFFSET) {assert(w[9]==200); dereg_mask |= 8u;}
 }
 if (w[5]==OP_SET_CFG && step==13) {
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
mic = (Path(__file__).resolve().parents[1] / "upstream/kernel/drivers/board/mic_sm8750.c").read_text()
h += "#define MIC_PERIOD_FRAMES PERIOD_FRAMES\n#define MIC_PERIOD_BYTES (MIC_PERIOD_FRAMES * 2u)\n"
h += mic[mic.index('static uint32_t\nmic_done_samples'):mic.index('static void\non_mic_gpr_event',mic.index('mic_done_samples'))]
h+="""
static void check_capture(void) {
 uint32_t done[5]={0,0,0,0,960};
 assert(mic_done_samples(done,20)==480);
 assert(!mic_done_samples(done,16));
 done[4]=961; assert(!mic_done_samples(done,20));
 done[4]=1922; assert(!mic_done_samples(done,20));
 done[4]=1920; assert(mic_done_samples(done,20)==960);
 done[0]=1; assert(!mic_done_samples(done,20));
 assert(mic_voice_excess(2880,0)==0);
 assert(mic_voice_excess(4800,0)==2880);
 assert(mic_voice_excess(3840,UINT32_MAX-959)==2880);
}
static void check_echo(void) {
 static int16_t reference[2*PERIOD_FRAMES], mic[PERIOD_FRAMES], near[PERIOD_FRAMES];
 for (unsigned i=0; i<PERIOD_FRAMES; i++) {
   int16_t s=(int16_t)(((i*397u)%8192u)-4096);
   reference[2*i]=reference[2*i+1]=s;
   near[i]=(int16_t)(((i*1789u)%1024u)-512);
 }
 g_voice_active_atomic=true;
 for (int route=0; route<2; route++) {
   echo_reset();
   for (unsigned i=0;i<PERIOD_FRAMES;i++) {
     if (route) reference[2*i]=0;
     mic[i]=near[i]+reference[2*i+1]/(route ? 4 : 2);
   }
   echo_reference(reference);
   memset(reference,0,sizeof(reference));
   for(int i=0;i<4;i++) echo_reference(reference);
   echo_filter(mic,PERIOD_FRAMES);
   assert(echo_matches==1 && echo_last_lag==4*PERIOD_FRAMES);
   for(unsigned i=0;i<PERIOD_FRAMES;i++){
     assert(mic[i]-near[i]<80 && near[i]-mic[i]<80);
     reference[2*i]=reference[2*i+1]=(int16_t)(((i*397u)%8192u)-4096);
   }
   memcpy(mic,near,sizeof(mic));
   echo_filter(mic,PERIOD_FRAMES);
   assert(memcmp(mic,near,sizeof(mic))==0);
   for(int i=0;i<18;i++) echo_reference(reference);
   echo_reset();
   assert(!echo_valid && !echo_matches && !echo_ring[0]);
 }
 g_voice_active_atomic=false;
 puts("PASS: 80ms delayed echo, stereo and earpiece, near-end speech and session reset");
}
int main(void){
 check_capture();
 check_echo();
 static uint8_t mem[VOICE_BUFFER_BYTES];g_vbuf=mem;g_voice_request=0x11dc5000;
 assert(SG_VOICE_RX==0xb0000040u && SG_VOICE_TX==0xb000003fu);
 assert(SG_VOICE_SYNC_TX==0xb00000e6u && SG_VOICE_MFC_RX==0xb00000e9u);
 assert(SG_VOICE_RAT_RX==0xb00000e8u && SG_VOICE_RAT_TX==0xb00000e7u);
 for (unsigned j=0;j<=19;j++){
   g_voice_map_handle=0;step=0;reject=j;dereg_mask=0;
   bool ok=voice_setup_graphs(0x11dc5000);
   assert(ok==(j==0));
   if(ok){assert(step==19);voice_log_active_keys(SG_VOICE_RX,"RX");voice_teardown_graphs();assert(dereg_mask==15u);}
   assert(!(g_sg_cap_open||g_sg_rx_open||g_sg_play_open||g_sg_tx_open||g_vcpm_rx_cal_reg||g_vcpm_tx_cal_reg||g_vcpm_sync_tx_cal_reg||g_vcpm_mfc_rx_cal_reg));
 }
 g_voice_request=0;step=0;reject=0;assert(!voice_setup_graphs(0x11dc5000));
 assert(!(g_sg_cap_open||g_sg_rx_open||g_sg_play_open||g_sg_tx_open||g_vcpm_rx_cal_reg||g_vcpm_tx_cal_reg||g_vcpm_sync_tx_cal_reg||g_vcpm_mfc_rx_cal_reg));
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
 assert(g_voice_default_en==1);
 assert(voice_vol_to_q15(0)==0u && voice_vol_to_q15(50)==32768u && voice_vol_to_q15(75)>=65000u && voice_vol_to_q15(100)>=130000u);
 for (int p=0; p<100; p++) assert(voice_vol_to_q15(p)<=voice_vol_to_q15(p+1));
 for (int p=10; p<100; p+=10) assert(voice_vol_to_q15(p+10)*100ULL >= voice_vol_to_q15(p)*130ULL);
 assert(voice_boost_db_to_q15(0)==32768u && voice_boost_db_to_q15(12)>=130000u && voice_boost_db_to_q15(24)>=518000u);
 for (unsigned d=0; d<24; d++) assert(voice_boost_db_to_q15(d)<voice_boost_db_to_q15(d+1));
 assert(voice_soft_limit_i16(20000)==20000 && voice_soft_limit_i16(-26000)==-26000);
 assert(voice_soft_limit_i16(500000)<=32767 && voice_soft_limit_i16(-500000)>=-32767);
 assert(voice_soft_limit_i16(40000)<=voice_soft_limit_i16(500000));
 puts("PASS: paired setup, SMART_SYNC/MFC_RX/RAT cfg/IMCL, 4 VCPM cals, bind/keys, default-on, wide volume curve/TX boost/limiter, echo, capture, teardown, cancellation, 19 injected failures and bounded RX retries");
}
"""
with tempfile.TemporaryDirectory() as d:
    path = Path(d) / "session.c"
    path.write_text(h)
    binary = path.with_suffix("")
    subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-O1", str(path), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
