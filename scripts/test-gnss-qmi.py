"""Run the patched LOC client and diagnostic budget against a fake QRTR peer."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]/"upstream/kernel"
loc = (root/"drivers/board/loc.c").read_text()
modem = (root/"drivers/board/mpss.c").read_text()
assert "if (probe == 1 && live == 0 && diag == 1) loc.diagnostic = gnss_qmi_note;" in modem
source = """
#include <board/loc.h>
#include <board/qrtr.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>
static unsigned calls, txn, msg;
static int rc, err;
#define tell(fmt,t,m,r,e) do {calls++;txn=t;msg=m;rc=r;err=e;} while (0)
""" + modem[modem.index("static void\ngnss_qmi_note"):modem.index("bool\nhakios_gnss_open")] + loc[loc.index("#define QMI_LOC"):] + """
static int send_fake(struct hakios_qrtr_port *p,uint32_t n,uint32_t to,const void *buf,size_t len){
    assert(!p && n==3 && to==4 && len==7 && le16((const uint8_t*)buf+3)==LOC_START);
    return -5;
}
static unsigned sent;
static int send_probe(struct hakios_qrtr_port *p,uint32_t n,uint32_t to,const void *buf,size_t len){
    const unsigned expected[]={59,33,74,34,33,74,34};
    assert(p && n==3 && to==4 && sent<7);
    if (!sent) assert(len==7);
    assert(le16((const uint8_t*)buf+3)==expected[sent++]);
    return 0;
}
int main(void){
    struct hakios_qrtr_ops ops={.send=send_fake};
    struct hakios_loc_client c={.connected=true,.peer_node=3,.peer_port=4,.transport=&ops};
    uint8_t b[]={2,1,1,34,0,7,0,2,4,0,1,0,94,0,2,4,0,0,0,0,0};
    loc_receive(&c,3,4,b,14);
    assert(c.state.last_error==94 && !calls);
    c.diagnostic=gnss_qmi_note;
    loc_receive(&c,3,5,b,14);
    loc_receive(&c,3,4,b,13);
    b[5]=14;
    loc_receive(&c,3,4,b,21);
    assert(!calls);
    b[5]=7;
    loc_receive(&c,3,4,b,14);
    assert(calls==1 && txn==257 && msg==34 && rc==1 && err==94);
    b[3]=35;
    loc_receive(&c,3,4,b,14);
    assert(calls==2 && msg==35 && err==94);
    c.transaction=65535;
    assert(loc_send(&c,34,NULL,0)==-5 && txn==1 && msg==34 && rc==-1 && err==-5);
    b[10]=b[12]=0;
    for(int i=0;i<60;i++) loc_receive(&c,3,4,b,14);
    assert(calls==32 && !rc && !err);
    ops.send=send_probe;
    c.port=(struct hakios_qrtr_port *)&c;
    c.probe_lock_read=true;
    assert(!hakios_loc_client_start(&c) && sent==4 && c.probe_lock_sent);
    uint8_t lock[]={4,0,0,59,0,14,0,1,4,0,0,0,0,0,16,4,0,2,0,0,0};
    loc_receive(&c,3,4,lock,20);
    lock[14]=1;
    loc_receive(&c,3,4,lock,21);
    assert(c.probe_lock_sent);
    lock[14]=16;
    loc_receive(&c,3,4,lock,21);
    assert(!c.probe_lock_sent);
    assert(!hakios_loc_client_start(&c) && sent==7);

}
"""
with tempfile.TemporaryDirectory() as tmp:
    exe = Path(tmp)/"test"
    for cc in ("gcc", "clang"):
        subprocess.run([cc, "-std=c11", "-Wall", "-Werror", "-I", root/"include", "-x", "c", "-", "-o", exe],
                       input=source, text=True, check=True)
        assert subprocess.check_output([exe]) == b"loc: lock query status=0 type=2\n"
        print(cc, "LOC QMI PASS")
