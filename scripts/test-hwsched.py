#!/usr/bin/env python3
"""Compile the patched driver functions with host substitutes for IO and time."""
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
drivers = ROOT / 'upstream/kernel/drivers'
gpu = (drivers / 'board/adreno_gen8.c').read_text()
board = (drivers / 'iokit/BoardGPU.cpp').read_text()


def function(name, src=gpu):
    # Top-level closing brace, not an indented branch. No emulation of ARM ordering.
    begin = src.index('\n' + name + '(')
    end = src.index('\n}', begin)
    return src[src.rindex('\n', 0, begin) + 1:end+2].replace(
        '__asm__ volatile ("dsb sy" : : : "memory");', '(void)0;') + '\n'


def record(name):
    start = gpu.index('struct adreno8_' + name + ' {')
    return gpu[start:gpu.index('\n};', start)+3] + '\n'


def ordered(src, parts):
    at = 0
    for part in parts:
        at = src.index(part, at) + len(part)


ordered(function("adreno8_step8_hfi_and_gx"), [
    "if (steps >= 14u)", "adreno8_step14_hwsched(", "goto out;",
    '"disable IFPC"', '"HFI START"', '"DCVS 160MHz"'])
ordered(function('adreno8_step14_hwsched'), [
    '10u, NULL, 0u, "HWSCHED START"', '131u, cp_init, 10u',
    '131u, unsec, 2u', '131u, raw_wr, 6u', '128u, reg, 6u',
    '134u, ptrs, 9u', 's->registered = true', 'no smoke IB, refusing service'])
ordered(board, ['&published);', '!published && prioCount < 2 && !gGPUReported', 'published != 0',
                'b->fence[prioCount >= 2', 'if (request->fence && b->surface'])
if not re.search(r'#define SCM_MP_ASSIGN_FN\s+0x42000c16ULL', gpu):
    raise ValueError('unexpected SCM call ID')

unit = r'''
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <assert.h>
typedef uintptr_t vm_offset_t;
'''
unit += '\n'.join(re.findall(
    r'^#define ADRENO8_(?:MEM_|HFI_MEM_|HWCTX_|CTX_|FENCE_).*$', gpu, re.M)) + '\n'
unit += ''.join(record(x) for x in ['hwctx', 'hfi_ctx', 'hwsched_mem_rec', 'hwsched_mem_ctx'])
unit += r'''
static struct {
    bool ready, preempt, hwsched, hfi_failed, dcvs_drain, close_on_stop, ifpc;
    uint32_t fence, hwctx_count, cb0_off, cb3_off;
    vm_offset_t scratch_va, gpu, gmu, smmu;
    struct adreno8_hwctx hwctx[2];
    struct adreno8_hfi_ctx hfi;
} g_a8;
static uint32_t q[2][1024], ts[2][4], bell, legacy, sent, fail, allocs;
static bool healthy=true;
#define GMU_HOST2GMU_SET 0
#define NSEC_PER_USEC 1000
#define adreno8_inv_mem(p,n) ((void)0)
#define delay_for_interval(a,b) ((void)0)
#define adreno8_gpu_dcvs_tick() ((void)0)
#define adreno8_hfi_poll(c) (healthy)
#define adreno8_gx_is_on() (true)
#define adreno8_hwsched_wait_idle(...) (true)
#define hakios_gpu_done adreno8_gpu_done
static uint32_t rd(uintptr_t p){return *(uint32_t*)p;}
static void wr(uintptr_t p, uint32_t x){*(uint32_t*)p=x;}
static uint64_t mach_absolute_time(void){ static uint64_t now; return now+=1000000001; }
static void absolutetime_to_nanoseconds(uint64_t t, uint64_t *n){*n=t;}
static bool adreno8_hfi_send(struct adreno8_hfi_ctx *ctx, uint32_t id,
    const uint32_t *p, uint32_t n, const char *label){
    assert(ctx==&g_a8.hfi && label && id==129 && n==2 && p[0]==sent+1 && p[1]==g_a8.hwctx[sent].last);
    return ++sent != fail;
}
static uint32_t adreno8_gpu_submit(const uint64_t *a, const uint32_t *w, uint32_t n){
    assert(a && w && n); return ++legacy;
}
static bool mapped(uint32_t *addr){++allocs; *addr=0x11000000; return true;}
#define adreno8_hwsched_alloc_buf(mc,n,align,g,m,c,v,ga,ma) mapped(ga)
#define adreno8_hwsched_alloc_secure_cb3(mc,n,align,g,ga) mapped(ga)
'''
for f in ('hwctx_encode hwctx_decode hwctx_ts_before hwctx_poll gpu_fence_valid gpu_done '
          'hwctx_oldest hwctx_block hwctx_submit_slot gpu_submit_prio hwctx_close '
          'hwsched_handle_mem_alloc').split():
    if f == 'hwctx_submit_slot':
        unit += '#define adreno8_gpu_times_add() ((void)adreno8_hwctx_poll())\n'
    unit += function('adreno8_' + f)
unit += function('gpuBufferBusy', board)
unit += r'''
static void setup(void){
    memset(&g_a8,0,sizeof(g_a8));
    memset(q,0,sizeof(q)); memset(ts,0,sizeof(ts));
    sent=fail=bell=0; healthy=true;
    g_a8.gmu=(uintptr_t)&bell;
    g_a8.ready=g_a8.hwsched=g_a8.preempt=true;
    g_a8.hwctx_count=2;
    for(int i=0;i<2;i++){
        struct adreno8_hwctx *s=&g_a8.hwctx[i];
        s->registered=true; s->id=i+1; s->doorbell=i?ADRENO8_CTX_DOORBELL_RB1:ADRENO8_CTX_DOORBELL_RB0;
        s->queue_view=(uintptr_t)q[i]; s->ts_view=(uintptr_t)ts[i];
        q[i][1]=ADRENO8_HWCTX_HDR_WORDS*4; q[i][2]=ADRENO8_HWCTX_Q_WORDS;
    }
}
int main(void){
    uint64_t a[65]; uint32_t w[65], prefix=0, scratch[64]={0};
    for(int i=0;i<65;i++){ a[i]=0x1000; w[i]=4; }
    g_a8.ready=true; g_a8.fence=7; g_a8.scratch_va=(uintptr_t)scratch;
    scratch[ADRENO8_FENCE_AT/4]=6;
    assert(adreno8_gpu_done(6) && !adreno8_gpu_done(7) && !adreno8_gpu_fence_valid(8));
    assert(adreno8_gpu_submit_prio(1,a,w,1,&prefix)==1 && !bell);
    puts("PASS adreno8=13 legacy dispatch and scratch fence");
    setup();
    uint32_t f[2]={0};
    f[1]=adreno8_gpu_submit_prio(1,a,w,1,&prefix);
    assert(bell==8 && f[1]==0x08000001 && q[1][6]==12 && q[1][12]==0x100b82);
    assert(q[1][13]==2 && q[1][15]==1 && q[1][18]==1 && q[1][20]==4096 && q[1][22]==16);
    f[0]=adreno8_gpu_submit_prio(0,a,w,1,&prefix);
    assert(bell==4 && f[0]==1 && gpuBufferBusy(f));
    assert(!adreno8_gpu_fence_valid(0x10000001) && !adreno8_gpu_fence_valid(0x08000000));
    assert(!adreno8_gpu_fence_valid(0x07ffffff) && !adreno8_gpu_done(2));
    ts[0][2]=1; assert(gpuBufferBusy(f)); ts[1][2]=1; assert(!gpuBufferBusy(f));
    ts[0][2]=0; assert(gpuBufferBusy(f)); ts[0][2]=1;
    assert(!adreno8_hwctx_close() && !sent);
    g_a8.close_on_stop=true; g_a8.ifpc=true; assert(!adreno8_hwctx_close() && !sent);
    g_a8.ifpc=false; ts[1][2]=0; assert(!adreno8_hwctx_close() && !sent);
    ts[1][2]=1; assert(adreno8_hwctx_close() && sent==2 && !adreno8_gpu_fence_valid(f[1]));
    setup(); fail=1; g_a8.close_on_stop=true;
    assert(!adreno8_hwctx_close() && sent==1 && g_a8.hwctx[0].registered);
    setup(); q[1][5]=3; assert(!adreno8_gpu_submit_prio(1,a,w,1,&prefix) && !bell);
    q[1][5]=0; assert(!adreno8_gpu_submit_prio(1,a,w,1,&prefix));
    assert(adreno8_gpu_submit_prio(0,a,w,1,&prefix)==1);
    healthy=false; ts[0][2]=1; assert(!adreno8_gpu_done(1) && g_a8.hfi_failed);
    healthy=true; assert(!adreno8_gpu_submit_prio(0,a,w,1,&prefix));
    setup(); assert(adreno8_gpu_submit_prio(1,a,w,1,&prefix));
    ts[1][2]=2; assert(!adreno8_gpu_done(f[1]) && g_a8.hwctx[1].blocked);
    assert(adreno8_gpu_submit_prio(0,a,w,1,&prefix)==1);
    setup(); w[64]=0; assert(!adreno8_gpu_submit_prio(1,a,w,65,&prefix) && prefix==0x08000001);
    w[64]=4; assert(adreno8_gpu_submit_prio(1,a,w,65,&prefix)==0x08000003);
    setup(); struct adreno8_hwctx *s=&g_a8.hwctx[0];
    s->last=ts[0][2]=ADRENO8_FENCE_TS_MASK;
    assert(adreno8_gpu_submit_prio(0,a,w,1,&prefix)==1 && s->wrapped);
    assert(adreno8_hwctx_oldest(s)==ADRENO8_FENCE_TS_MASK-6);
    assert(adreno8_gpu_done(ADRENO8_FENCE_TS_MASK) && !adreno8_gpu_done(1));
    g_a8.preempt=false; assert(adreno8_hwctx_oldest(s)==0xffffffffu-6);
    puts("PASS adreno8=14 RB0/RB1 HFI130, BO lifetime, split, wrap, fault isolation and HFI129");
    struct adreno8_hwsched_mem_ctx mc={0};
    struct adreno8_hfi_ctx c={.mem_ctx=&mc};
    uint32_t msg[11]={20,1,0,0,0x1007,5,0,17,0,4097,0x0c0c}, rep[10], n;
#define ALLOC(len) adreno8_hwsched_handle_mem_alloc(&c,msg,len,rep,&n)
    assert(!ALLOC(10) && ALLOC(11) && n==10 && rep[8]==4097 && mc.recs[0].mapped_size==8192);
    assert(ALLOC(11) && allocs==1); msg[9]++; assert(!ALLOC(11)); msg[9]--;
    msg[10]++; assert(!ALLOC(11)); msg[10]--; msg[4]=7; assert(!ALLOC(11));
    msg[5]=1; msg[9]=0xffffffffu; assert(!ALLOC(11));
    msg[9]=4096; msg[6]=1; assert(!ALLOC(11)); msg[6]=0;
    msg[1]=0; assert(ALLOC(10) && rep[9]==0 && allocs==2);
    puts("PASS HFI20 v0/v1 replay, secure ownership and extent validation (mock allocator)");
}
'''
with tempfile.TemporaryDirectory() as d:
    exe = Path(d) / 'hwsched'
    subprocess.run(shlex.split(os.environ.get('CC', 'cc')) +
                   ['-std=c11', '-O2', '-x', 'c', '-', '-o', str(exe)],
                   input=unit, text=True, check=True)
    subprocess.run([str(exe)], check=True)
