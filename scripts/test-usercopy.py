"""Compile the actual assembled XNU bcopy_phys_internal with pageable-user doubles."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
source = (root / "osfmk/arm64/loose_ends.c").read_text()
body = source[source.index("#define BCOPY_PHYS_SRC_IS_PHYS"):source.index("\nvoid\nbcopy_phys(")]
pre = r"""
#include <assert.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#define TUNABLE(t,n,k,v) t n = v
#define cppvPsrc 1
#define cppvPsnk 2
#define cppvKmap 4
#define TRUE 1
#define FALSE 0
#define __ARM_COHERENT_IO__ 1
#define PAGE_SHIFT 14u
#define PAGE_SIZE (1u << PAGE_SHIFT)
#define PAGE_MASK (PAGE_SIZE-1u)
#define __assert_only
#define KERN_SUCCESS 0
#define VM_PROT_READ 1
#define VM_PROT_WRITE 2
#define __improbable(x) (x)
#define os_add_overflow(a,b,out) __builtin_add_overflow(a,b,out)
#define MIN(a,b) ((a)<(b)?(a):(b))
typedef uintptr_t addr64_t, user_addr_t, vm_size_t, vm_offset_t, ppnum_t, pmap_paddr_t;
typedef int boolean_t, kern_return_t;
static unsigned pinned, active, maps, unmaps, direct, fault, calls;
static _Alignas(PAGE_SIZE) char phys[4*PAGE_SIZE], user[2*PAGE_SIZE];
static int pmap_valid_address(addr64_t a) { (void)a; return direct; }
static int mmu_kvtop_wpreflight(addr64_t a) { (void)a; return 1; }
static addr64_t phystokv(addr64_t a) { return a; }
static addr64_t phystokv_range(addr64_t a, vm_size_t *n) { (void)n; return a; }
static unsigned pmap_cache_attributes(ppnum_t p) { (void)p; return 7; }
static void mp_disable_preemption(void) { assert(!pinned); pinned = 1; }
static void mp_enable_preemption(void) { assert(pinned && !active); pinned = 0; }
static unsigned cpu_number(void) { assert(pinned); return 2; }
static uintptr_t pages[2];
static unsigned pmap_map_cpu_windows_copy(ppnum_t p, int prot, unsigned attrs) {
    assert(pinned && attrs==7 && (prot==1 || prot==3) && active<2);
    pages[active]=p << PAGE_SHIFT;
    maps++; return active++;
}
static uintptr_t pmap_cpu_windows_copy_addr(unsigned cpu, unsigned i) {
    assert(cpu==2 && pinned && i<2); return pages[i];
}
static void pmap_unmap_cpu_windows_copy(unsigned i) {
    assert(i<2 && pinned && active); active--; unmaps++;
}
static int faultable(void *d,const void *s,size_t n) {
    calls++;
    if (pinned || active || calls==fault) return 14;
    memcpy(d,s,n); return 0;
}
static int copyin(user_addr_t a,void *p,size_t n) { return faultable(p,(void*)a,n); }
static int copyout(void *p,user_addr_t a,size_t n) { return faultable((void*)a,p,n); }
"""
post = r"""
static int run(char *a, char *b, size_t n, int flags) {
    int rc=bcopy_phys_internal((uintptr_t)a,(uintptr_t)b,n,flags);
    assert(!active && !pinned && maps==unmaps);
    return rc;
}
int main(void) {
    char *u=user+PAGE_SIZE-3, *p=phys+PAGE_SIZE-7;
    assert(run(u,p,60,cppvPsnk)==14 && run(p,u,60,cppvPsrc)==14);
    haotian_usercopy=1;
    for(int dir=0;dir<2;dir++) {
        int flags=dir ? cppvPsrc : cppvPsnk;
        char *a=dir?p:u, *b=dir?u:p;
        for(unsigned n=0;n<=4096;n++) {
            memset(a,0x43,n); memset(b,0,n+1);
            assert(!run(a,b,n,flags) && !memcmp(a,b,n) && b[n]==0);
        }
        for(unsigned i=1;i<=4;i++) {
            fault=i; calls=0;
            assert(run(a,b,8192,flags)==14 && calls==i);
        }
        fault=0; direct=1;
        unsigned old=maps;
        assert(!run(a,b,60,flags) && old==maps);
        direct=0;
    }
    assert(!run(phys,phys+PAGE_SIZE*2,4096,cppvPsrc|cppvPsnk));
    assert(!run(user,phys,4096,cppvPsnk|cppvKmap));
    puts("PASS assembled XNU usercopy: cold fault, 0..4096, both boundaries, errors, direct, kernel, phys/phys");
}
"""
with tempfile.TemporaryDirectory() as d:
    path = Path(d) / "usercopy.c"
    path.write_text(pre + body + post)
    subprocess.run([os.environ.get("CC", "cc"), "-std=gnu11", "-O1", "-Wall", "-Werror",
                    "-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-no-pie",
                    str(path), "-o", path.with_suffix("")], check=True)
    subprocess.run([path.with_suffix("")], check=True)
