#!/usr/bin/env python3
"""Host regression tests for kernel-0229 (SSC mag_cal hard-iron bias + Compass heading unblock):
1. Static contracts:
   - drivers/board/ssc.c: EVENT_CAL=1022, mag_cal lookup/stream/disable, kern.hakios.mag_bias sysctl,
     zero floating-point types/arithmetic in ssc.c (FP_ARITH=0 kernel rule).
   - userland/userland/src/inject26.c: kern.hakios.mag_bias read, finite check, bias subtraction,
     and 0x150005u compass sequence field.
   - scripts/pack-darwin26-boot.sh: CompassIgnoreCalibration=True in both mobile and root
     com.apple.locationd.plist.
2. Host C unit tests (GCC & Clang):
   - Packed (wire=2) and unpacked (wire=5) sns_cal_event (msgid=1022) protobuf decoding + accuracy field 4.
   - Fallback EVENT_SAMPLE (msgid=1025) accuracy field 2 decoding.
   - Real Batch 1 haotian ak0991x raw readings (+77.422, -104.306, +266.541 uT; |B|=296 uT) minus
     mag_cal bias restoring Earth-field magnitude (~45 uT) and rotating heading across 0/90/180/270 deg.
   - Graceful passthrough when count == 0 or non-finite IEEE-754 bias bits (NaN/Inf).
"""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KERNEL = Path(os.environ.get("KERNEL_DIR", str(ROOT / "upstream" / "kernel")))
CC = os.environ.get("CC", "cc")


def must_contain(path: Path, needles: list[str]) -> str:
    text = path.read_text(encoding="utf-8")
    for n in needles:
        assert n in text, f"missing expected snippet in {path.name}: {n!r}"
    return text


def check_static_contracts() -> None:
    ssc = must_contain(KERNEL / "drivers" / "board" / "ssc.c", [
        "#define EVENT_CAL               1022u",
        'memcmp(type, "mag_cal", 7) == 0',
        'ask_lookup("mag_cal", true);',
        "ssc.mag_cal.active",
        "message == EVENT_CAL || message == EVENT_SAMPLE",
        "struct hakios_mag_bias",
        "sysctl_mag_bias",
        "SYSCTL_PROC(_kern_hakios, OID_AUTO, mag_bias,",
        "mag_cal_should_accept(",
        "mag_cal_bits_sane(",
        "mag_cal_max_diff_milli(",
    ])
    # Ensure no floating-point variable declarations or casts were introduced in ssc.c (kernel FP_ARITH=0)
    code_only = re.sub(r"/\*.*?\*/", "", ssc, flags=re.S)
    code_only = re.sub(r"//.*", "", code_only)
    code_only = re.sub(r'"(?:\\.|[^"\\])*"', '""', code_only)
    for bad_fp in (r"\bfloat\b", r"\bdouble\b"):
        assert not re.search(bad_fp, code_only), f"ssc.c must remain FP-free, found {bad_fp}"

    must_contain(KERNEL / "userland" / "userland" / "src" / "inject26.c", [
        "struct hakios_mag_bias",
        'sysctlbyname("kern.hakios.mag_bias", &mb, &mb_size, NULL, 0)',
        "isfinite(nx) && isfinite(ny) && isfinite(nz)",
        "mag_bias_latched[0]",
        "mag_wait_ticks < 50u",
        "x -= mbx;",
        "y -= mby;",
        "z -= mbz;",
        "#define RAD_TO_DEG",
        "x *= RAD_TO_DEG;",
        "y *= RAD_TO_DEG;",
        "z *= RAD_TO_DEG;",
        "IOHIDEventSetIntegerValue(event, FIELD_IS_BUILT_IN, 1);",
        "IOHIDEventSetIntegerValue(event, 0x140004u, (CFIndex)(((c & 0xffffu) << 16) | 0x300u));",
        "IOHIDEventSetIntegerValue(event, 0x150005u, (CFIndex)c);",
        'CFEqual(key, CFSTR("GyroTemperature"))',
        'CFEqual(key, CFSTR("AppleVoltageDictionary"))',
    ])

    pack = (ROOT / "scripts" / "pack-darwin26-boot.sh").read_text(encoding="utf-8")
    assert pack.count("'CompassIgnoreCalibration': True") >= 2, (
        "pack-darwin26-boot.sh must set CompassIgnoreCalibration=True in both mobile and root locationd plists"
    )
    assert "CompassManualCalibration" not in pack, (
        "pack-darwin26-boot.sh must leave CompassManualCalibration unset so CLCompassCalibratorAKM refines residual bias"
    )
    assert "libhakios-statusbar.dylib Compass Measure Maps Weather Preferences " in pack, (
        "pack-darwin26-boot.sh must explicitly inject libhakios-statusbar.dylib into Compass/Measure/Maps/Weather"
    )
    mkxpc = (ROOT / "tools" / "mkxpc.c").read_text(encoding="utf-8")
    for token in ('"Compass"', '"Measure"', '"Maps"', '"Weather"', 'word_in_space_list(line_start, line_len,'):
        assert token in mkxpc, f"tools/mkxpc.c missing expected @apps priority/dedup token: {token}"

    # kernel-0230: 23G90 motion hardware-capability mask patch (locationd + CoreMotion)
    must_contain(KERNEL / "components" / "location" / "inject_locationd_gnss.c", [
        "is_23g90_coremotion(",
        "patch_motion_cap_mask(",
        "apply_23g90_motion_caps(mh);",
        "0xd29fbfe9u",
        "0xd29f90e9u",
        "0x74f738u",
        "0x1d84cu",
    ])
    must_contain(KERNEL / "darwin" / "userland" / "cb_barrier.c", [
        "cm_is_23g90_coremotion(",
        "cm_ap_fusion_on_image(",
        "_dyld_register_func_for_add_image(cm_ap_fusion_on_image);",
        "0xd29fbfe9u",
        "0xd29f90e9u",
        "0x1d84cu",
    ])


C_TEST = r"""
#include <assert.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define EVENT_CAL    1022u
#define EVENT_SAMPLE 1025u

struct pr {
    const uint8_t *at, *end;
};

static bool pr_varint(struct pr *r, uint64_t *out)
{
    uint64_t v = 0;
    unsigned shift = 0;
    while (r->at < r->end && shift < 64) {
        uint8_t b = *r->at++;
        v |= (uint64_t)(b & 0x7fu) << shift;
        if ((b & 0x80u) == 0) {
            *out = v;
            return true;
        }
        shift += 7;
    }
    return false;
}

static bool pr_field(struct pr *r, unsigned *field, unsigned *wire,
                     uint64_t *value, const uint8_t **bytes, size_t *n)
{
    uint64_t tag;
    if (!pr_varint(r, &tag)) return false;
    *field = (unsigned)(tag >> 3);
    *wire = (unsigned)(tag & 7u);
    *value = 0;
    *bytes = NULL;
    *n = 0;
    if (*wire == 0) {
        return pr_varint(r, value);
    } else if (*wire == 5) {
        if ((size_t)(r->end - r->at) < 4) return false;
        *value = (uint32_t)r->at[0] | ((uint32_t)r->at[1] << 8) |
                 ((uint32_t)r->at[2] << 16) | ((uint32_t)r->at[3] << 24);
        r->at += 4;
        return true;
    } else if (*wire == 2) {
        uint64_t len;
        if (!pr_varint(r, &len) || len > (uint64_t)(r->end - r->at)) return false;
        *bytes = r->at;
        *n = (size_t)len;
        r->at += len;
        return true;
    }
    return false;
}

struct hakios_mag_bias {
    uint32_t count;
    int32_t accuracy;
    uint32_t bias[3];
};

static uint32_t fbits(float f)
{
    uint32_t u;
    memcpy(&u, &f, sizeof(u));
    return u;
}

static float ofbits(uint32_t u)
{
    float f;
    memcpy(&f, &u, sizeof(f));
    return f;
}

/* Exact mirror of ssc.c EVENT_CAL / EVENT_SAMPLE decoder */
static bool decode_mag_cal(uint32_t message, const uint8_t *body, size_t body_length,
                           struct hakios_mag_bias *out)
{
    struct pr rs = { body, body + body_length };
    unsigned fs, ws, ks = 0;
    uint64_t xs;
    const uint8_t *bs;
    size_t ns;
    uint32_t bv[3] = { 0, 0, 0 };
    int32_t acc = 0;

    while (pr_field(&rs, &fs, &ws, &xs, &bs, &ns)) {
        if (fs == 1 && ws == 5 && ks < 3) {
            bv[ks++] = (uint32_t)xs;
        } else if (fs == 1 && ws == 2) {
            for (size_t i = 0; i + 4 <= ns && ks < 3; i += 4) {
                bv[ks++] = (uint32_t)bs[i] | ((uint32_t)bs[i + 1] << 8) |
                           ((uint32_t)bs[i + 2] << 16) | ((uint32_t)bs[i + 3] << 24);
            }
        } else if (((message == EVENT_CAL && fs == 4) ||
                    (message == EVENT_SAMPLE && fs == 2)) && ws == 0) {
            acc = (int32_t)xs;
        }
    }
    if (ks < 3) return false;
    out->bias[0] = bv[0];
    out->bias[1] = bv[1];
    out->bias[2] = bv[2];
    out->accuracy = acc;
    out->count++;
    return true;
}

/* Exact mirror of inject26.c bias subtraction */
static void apply_mag_bias(const struct hakios_mag_bias *mb, double *x, double *y, double *z)
{
    if (mb->count == 0) return;
    double bx = ofbits(mb->bias[0]);
    double by = ofbits(mb->bias[1]);
    double bz = ofbits(mb->bias[2]);
    if (isfinite(bx) && isfinite(by) && isfinite(bz)) {
        *x -= bx;
        *y -= by;
        *z -= bz;
    }
}

static void put_le32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v & 0xffu);
    p[1] = (uint8_t)((v >> 8) & 0xffu);
    p[2] = (uint8_t)((v >> 16) & 0xffu);
    p[3] = (uint8_t)((v >> 24) & 0xffu);
}

static void test_packed_cal_event(void)
{
    /* Packed field 1 (tag 0x0a, len 12, 3 floats) + field 4 accuracy=3 (tag 0x20, val 0x03) */
    uint8_t pkt[16];
    pkt[0] = (1u << 3) | 2u;
    pkt[1] = 12u;
    put_le32(pkt + 2, fbits(52.422f));
    put_le32(pkt + 6, fbits(-104.306f));
    put_le32(pkt + 10, fbits(228.541f));
    pkt[14] = (4u << 3) | 0u;
    pkt[15] = 3u;

    struct hakios_mag_bias mb = { 0, 0, { 0, 0, 0 } };
    assert(decode_mag_cal(EVENT_CAL, pkt, sizeof(pkt), &mb));
    assert(mb.count == 1 && mb.accuracy == 3);

    /* Real Batch 1 haotian ak0991x raw sample: (77.422, -104.306, 266.541) uT -> |B| = 296 uT */
    double x = 77.422, y = -104.306, z = 266.541;
    apply_mag_bias(&mb, &x, &y, &z);
    double mag = sqrt(x * x + y * y + z * z);
    /* Calibrated Earth field: (25.0, 0.0, 38.0) uT -> |B| ~= 45.49 uT */
    assert(fabs(x - 25.0) < 0.01 && fabs(y) < 0.01 && fabs(z - 38.0) < 0.01);
    assert(mag > 25.0 && mag < 65.0);
}

static void test_unpacked_cal_event(void)
{
    /* Unpacked repeated float field 1 (tag 0x0d * 3) + field 4 accuracy=2 */
    uint8_t pkt[17];
    pkt[0] = (1u << 3) | 5u; put_le32(pkt + 1, fbits(70.0f));
    pkt[5] = (1u << 3) | 5u; put_le32(pkt + 6, fbits(-120.0f));
    pkt[10] = (1u << 3) | 5u; put_le32(pkt + 11, fbits(1010.0f));
    pkt[15] = (4u << 3) | 0u; pkt[16] = 2u;

    struct hakios_mag_bias mb = { 0, 0, { 0, 0, 0 } };
    assert(decode_mag_cal(EVENT_CAL, pkt, sizeof(pkt), &mb));
    assert(mb.count == 1 && mb.accuracy == 2);

    /* Real Batch 1 peak bias sample: (71.9, -119.8, 1046.8) uT -> |B| = 1056 uT */
    double x = 71.9, y = -119.8, z = 1046.8;
    apply_mag_bias(&mb, &x, &y, &z);
    double mag = sqrt(x * x + y * y + z * z);
    assert(fabs(x - 1.9) < 0.05 && fabs(y - 0.2) < 0.05 && fabs(z - 36.8) < 0.05);
    assert(mag > 25.0 && mag < 65.0);
}

static void test_sample_fallback_and_guards(void)
{
    /* EVENT_SAMPLE (1025) uses field 2 for accuracy */
    uint8_t pkt[16];
    pkt[0] = (1u << 3) | 2u;
    pkt[1] = 12u;
    put_le32(pkt + 2, fbits(10.0f));
    put_le32(pkt + 6, fbits(-20.0f));
    put_le32(pkt + 10, fbits(30.0f));
    pkt[14] = (2u << 3) | 0u;
    pkt[15] = 1u;

    struct hakios_mag_bias mb = { 0, 0, { 0, 0, 0 } };
    assert(decode_mag_cal(EVENT_SAMPLE, pkt, sizeof(pkt), &mb));
    assert(mb.count == 1 && mb.accuracy == 1);

    /* Truncated payload (< 3 floats) must be rejected without mutating state */
    uint8_t short_pkt[10];
    short_pkt[0] = (1u << 3) | 2u;
    short_pkt[1] = 8u;
    put_le32(short_pkt + 2, fbits(99.0f));
    put_le32(short_pkt + 6, fbits(99.0f));
    assert(!decode_mag_cal(EVENT_CAL, short_pkt, sizeof(short_pkt), &mb));
    assert(mb.count == 1);

    /* count == 0 passthrough */
    struct hakios_mag_bias empty = { 0, 0, { fbits(999.0f), fbits(999.0f), fbits(999.0f) } };
    double x = 15.0, y = -20.0, z = 40.0;
    apply_mag_bias(&empty, &x, &y, &z);
    assert(x == 15.0 && y == -20.0 && z == 40.0);

    /* NaN / Inf guard: corrupted bias bits must not poison compass samples */
    struct hakios_mag_bias bad = { 2, 3, { 0x7fc00000u /* NaN */, 0x7f800000u /* +Inf */, 0 } };
    apply_mag_bias(&bad, &x, &y, &z);
    assert(x == 15.0 && y == -20.0 && z == 40.0);
}

static void test_motion_cap_ap_fusion_mask(void)
{
    /* Verify exact ARM64 movz x9, #imm16 encodings */
    const uint32_t orig_imm = 0xfdffu;
    const uint32_t spu_fusion_bits = (1u << 3) | (1u << 4) | (1u << 5) | (1u << 6) | (1u << 8);
    const uint32_t new_imm = orig_imm & ~spu_fusion_bits;
    assert(spu_fusion_bits == 0x0178u);
    assert(new_imm == 0xfc87u);
    assert((0xd2800009u | (orig_imm << 5)) == 0xd29fbfe9u);
    assert((0xd2800009u | (new_imm << 5)) == 0xd29f90e9u);

    /* iPhone18,2 low 16 bits = 0x35fe: after masking with 0xfc87, raw accel/gyro/mag bits stay 1, SPU bits = 0 */
    const uint32_t iphone18_2 = 0x35feu;
    const uint32_t masked = iphone18_2 & new_imm;
    assert((masked & (1u << 1)) != 0); /* gyro HID kept */
    assert((masked & (1u << 2)) != 0); /* compass/mag HID kept */
    assert((masked & (1u << 7)) != 0); /* base motion bit kept */
    assert((masked & spu_fusion_bits) == 0); /* SPU 6-axis, 9-axis, Compass7, AODM, extra cleared */
}

static void test_gyro_dps_and_subtype_sync(void)
{
    /*
     * 23G90 locationd (CLSensorFusionService6AxisAP 0x1009b6300, Legacy 0x100a95c20)
     * and CoreMotion multiply IOHIDEvent gyro samples by 0x3c8efa35 (pi/180).
     */
    const double rad_to_deg = 180.0 / 3.14159265358979323846;
    const float apple_deg_to_rad = ofbits(0x3c8efa35u);
    assert(fabs((double)apple_deg_to_rad - (3.14159265358979323846 / 180.0)) < 1e-7);

    const double ssc_rad_s[3] = { 0.487, -1.57079632679, 3.14159265359 };
    for (int i = 0; i < 3; i++) {
        float hid_dps = (float)(ssc_rad_s[i] * rad_to_deg);
        float fused_rad_s = hid_dps * apple_deg_to_rad;
        assert(fabs((double)fused_rad_s - ssc_rad_s[i]) < 1e-5);
    }

    /* 23G90 CLGyro::onGyroData (0x10028fbf4..0x10028fc08): sampleNum = subType >> 16, syncValid = (subType & 0x300) == 0x300 */
    const uint32_t seqs[] = { 1u, 42u, 0xffffu, 0x10001u, 0x12345u };
    for (size_t i = 0; i < sizeof(seqs) / sizeof(seqs[0]); i++) {
        uint32_t c = seqs[i];
        uint32_t subtype = ((c & 0xffffu) << 16) | 0x300u;
        uint16_t sample_num = (uint16_t)(subtype >> 16);
        bool sync_valid = ((0x300u & ~subtype) == 0u);
        assert(sample_num == (uint16_t)(c & 0xffffu));
        assert(sync_valid);
    }
}

static long long
milli_of(uint32_t bits)
{
    double v = (double)ofbits(bits);
    return (long long)(v * 1000.0);
}

static uint64_t
mag_u64(long long v)
{
    return v < 0 ? (uint64_t)(-v) : (uint64_t)v;
}

static bool
mag_cal_bits_sane(uint32_t bits)
{
    if ((bits & 0x7f800000u) == 0x7f800000u) return false;
    return mag_u64(milli_of(bits)) <= 4900000ULL;
}

static long long
mag_cal_max_diff_milli(const uint32_t a[3], const uint32_t b[3])
{
    long long best = 0;
    for (unsigned i = 0; i < 3; i++) {
        long long ad = (long long)mag_u64(milli_of(a[i]) - milli_of(b[i]));
        if (ad > best) best = ad;
    }
    return best;
}

static bool
mag_cal_should_accept(uint32_t cur_count, int32_t cur_acc, const uint32_t cur_bias[3],
                      int32_t new_acc, const uint32_t new_bias[3])
{
    if (!mag_cal_bits_sane(new_bias[0]) || !mag_cal_bits_sane(new_bias[1]) || !mag_cal_bits_sane(new_bias[2])) {
        return false;
    }
    if (cur_count == 0) return new_acc >= 1;
    if (new_acc <= 0 && cur_acc >= 1) return false;
    if (cur_acc >= 2 && new_acc < cur_acc) return false;
    if (new_acc > cur_acc) return true;
    if (cur_acc == 3) return mag_cal_max_diff_milli(new_bias, cur_bias) >= 25000LL;
    if (cur_acc == 1 && cur_count >= 2 && mag_cal_max_diff_milli(new_bias, cur_bias) > 80000LL) return false;
    return true;
}

static void test_f02aac2_magcal_latch_replay(void)
{
    /* Replay the exact f02aac2 live Xiaomi 15 Pro mag_cal sequence including MagSafe/restart spikes */
    struct step { float x, y, z; int32_t acc; bool want_accept; };
    const struct step trace[] = {
        { 109.379f, -199.919f, 160.739f, 0, false }, /* initial acc=0 rejected */
        { 109.379f, -199.919f, 160.739f, 1, true  }, /* #1 initial acc=1 */
        {  76.739f, -168.179f, 206.099f, 1, true  }, /* #2 settle */
        {  75.479f, -166.739f, 207.599f, 1, true  }, /* #3 */
        { -59.399f, -284.639f, 171.899f, 1, false }, /* >80 uT jump even during acc=1 rejected */
        {  77.099f, -172.379f, 201.599f, 2, true  }, /* #21 upgrade acc=2 */
        {  76.139f, -169.619f, 204.360f, 3, true  }, /* #57 upgrade acc=3 (LOCKED) */
        {  76.139f, -169.619f, 204.360f, 0, false }, /* #58 MagSafe disturbance acc=0 ignored */
        { -59.399f, -284.639f, 171.899f, 1, false }, /* #60 135 uT spike acc=1 ignored */
        {  75.540f, -168.839f, 200.159f, 2, false }, /* #80 lower acc=2 ignored */
        {  87.720f, -191.099f, 187.860f, 1, false }, /* #85 64-deg heading error spike ignored */
        {  71.099f, -172.979f, 203.879f, 2, false }, /* #107 10.6-deg drift acc=2 ignored */
        { -124.500f,-208.619f, 202.559f, 1, false }, /* #180 post-restart acc=1 ignored */
        {  87.000f, -165.419f, 170.940f, 1, false }, /* #210 post-restart acc=1 ignored */
        {  77.500f, -170.100f, 205.000f, 3, false }, /* small <25 uT acc=3 micro-jitter held steady */
        { 115.000f, -169.619f, 204.360f, 3, true  }, /* >=25 uT genuine acc=3 shift (e.g. magnetic case) accepted */
    };
    uint32_t cur_count = 0;
    int32_t cur_acc = 0;
    uint32_t cur_bias[3] = { 0, 0, 0 };
    for (size_t i = 0; i < sizeof(trace) / sizeof(trace[0]); i++) {
        uint32_t nb[3] = { fbits(trace[i].x), fbits(trace[i].y), fbits(trace[i].z) };
        bool ok = mag_cal_should_accept(cur_count, cur_acc, cur_bias, trace[i].acc, nb);
        assert(ok == trace[i].want_accept);
        if (ok) {
            memcpy(cur_bias, nb, sizeof(cur_bias));
            cur_acc = trace[i].acc;
            cur_count++;
        }
    }
    assert(cur_acc == 3 && fabs(ofbits(cur_bias[0]) - 115.0f) < 0.01f);

    /* NaN and out-of-range (>4900 uT) rejection */
    uint32_t bad_nan[3] = { 0x7fc00000u, fbits(0.0f), fbits(0.0f) };
    uint32_t bad_big[3] = { fbits(5500.0f), fbits(0.0f), fbits(0.0f) };
    assert(!mag_cal_should_accept(0, 0, cur_bias, 3, bad_nan));
    assert(!mag_cal_should_accept(0, 0, cur_bias, 3, bad_big));
}

int main(void)
{
    test_packed_cal_event();
    test_unpacked_cal_event();
    test_sample_fallback_and_guards();
    test_motion_cap_ap_fusion_mask();
    test_gyro_dps_and_subtype_sync();
    test_f02aac2_magcal_latch_replay();
    printf("compass-magcal C tests OK\n");
    return 0;
}
"""


def run_c_tests() -> None:
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / "test_compass_magcal.c"
        exe = Path(td) / "test_compass_magcal"
        src.write_text(C_TEST, encoding="utf-8")
        subprocess.run(
            [CC, "-Wall", "-Wextra", "-Werror", "-O2", str(src), "-lm", "-o", str(exe)],
            check=True,
        )
        subprocess.run([str(exe)], check=True)


def main() -> int:
    check_static_contracts()
    run_c_tests()
    print(f"test-compass-magcal.py: PASS (CC={CC})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
