"""Reject ambiguous kernel/userland ownership before packing a payload."""
import sys


def validate(line):
    flags = {}
    tokens = line.split()
    for token in tokens:
        key, _, value = token.partition("=")
        # Reject xuanyuan_schedd unconditionally; ufs_write and var_apfs are
        # strictly opt-in and only valid when paired canonically together.
        if key in ("xuanyuan_schedd", "xuanyuan-schedd") and value != "0":
            raise ValueError("unsupported on the RAM-only haotian profile: " + key)
        if key not in ("bb", "voice_audio", "voice_echo", "mic_pad_db"):
            continue
        maximum = 18 if key == "mic_pad_db" else 1
        if key in flags or value not in map(str, range(maximum + 1)):
            raise ValueError("duplicate or invalid " + key)
        flags[key] = int(value)
    def one(key, expected):
        values = [s for s in tokens if s.partition("=")[0] == key]
        return values == [f"{key}={expected}"]

    ufs_write_vals = [s.partition("=")[2] for s in tokens if s.partition("=")[0] == "ufs_write"]
    var_apfs_vals = [s.partition("=")[2] for s in tokens if s.partition("=")[0] == "var_apfs"]
    if ufs_write_vals:
        if len(ufs_write_vals) != 1 or ufs_write_vals[0] not in ("0", "1"):
            raise ValueError("duplicate or invalid ufs_write")
    if var_apfs_vals:
        if len(var_apfs_vals) != 1 or var_apfs_vals[0] not in ("0", "1", "format"):
            raise ValueError("duplicate or invalid var_apfs")
    ufs_w = ufs_write_vals == ["1"]
    var_a = bool(var_apfs_vals and var_apfs_vals[0] in ("1", "format"))
    if ufs_w != var_a:
        raise ValueError("ufs_write=1 and var_apfs=1|format must be paired together")

    for key in ("vm_usercopy", "gnss_live", "gnss_probe", "gpsd_compat", "cache_seed", "fb_step", "dpu_sync", "fb_latch", "fb_cadence", "fb_fence_wait", "display_nognss", "dualboot_menu", "dualboot_keep_tries"):
        if any(s.partition("=")[0] == key for s in tokens) and not (one(key, 0) or one(key, 1)):
            raise ValueError("duplicate or invalid " + key)
    sw_vals = [s.partition("=")[2] for s in tokens if s.partition("=")[0] == "dualboot_switch_slot"]
    if sw_vals and (len(sw_vals) != 1 or sw_vals[0] not in ("a", "b", "other")):
        raise ValueError("duplicate or invalid dualboot_switch_slot")
    if (one("gnss_live", 1) or one("gnss_probe", 1)) and not one("modem_sm8750", 1):
        raise ValueError("GNSS needs modem_sm8750=1")
    if one("gpsd_compat", 1) and any(one(k, 1) for k in ("gnss_live", "mkxpc_native", "display_nognss")):
        raise ValueError("gpsd_compat conflicts with gnss_live, mkxpc_native or display_nognss")
    if one("fb_step", 1) and not one("fb_match", 1):
        raise ValueError("fb_step needs measured timing")
    sync, latch = one("dpu_sync", 1), one("fb_latch", 1)
    if (one("fb_cadence", 1) or one("fb_fence_wait", 1)) and not latch:
        raise ValueError("cadence or fence wait needs fb_latch=1")
    if one("display_nognss", 1) and (not one("root_apfs", "ufs_darwin2") or
            any(one(k, 1) for k in ("bb", "gnss_live", "gnss_probe", "mkxpc_native"))):
        raise ValueError("display_nognss conflicts with native services")
    if sync or latch:
        # Panel-only holds CA at 60. Present-only must not run the legacy DCS probe.
        required = {"fb_match": 1, "fb_hz": 120 if sync and latch else 60,
                    "dpu_flip": 1, "dpu_scale": 1, "thermal": 2}
        if sync:
            required["dpu_hz"] = 120
            required["backlight"] = 2
        for key, value in required.items():
            if not one(key, value):
                raise ValueError("invalid display trial: " + key)
        optional = {"fb_scan": 1, "dpu_wide": 0, "dpu_async": 1, "dpu_clean": 1,
                    "fb_console_keep": 0, "fb_beat": 0}
        if sync and any(t.partition("=")[0] in ("bl_dsi", "bl_backend") for t in line.split()):
            raise ValueError("O2 timing switch uses the board's DSI profile")
        if not sync:
            optional["dpu_hz"] = 0
        for key, value in optional.items():
            if any(t.partition("=")[0] == key for t in line.split()) and not one(key, value):
                raise ValueError("display trial incompatible with " + key)
    if flags.get("bb") and flags.get("voice_audio"):
        raise ValueError("select only one voice owner")


if __name__ == "__main__":
    try:
        validate(sys.argv[1])
    except ValueError as exc:
        sys.exit(str(exc))
