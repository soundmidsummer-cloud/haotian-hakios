"""Reject ambiguous kernel/userland ownership before packing a payload."""
import sys


def validate(line):
    flags = {}
    for token in line.split():
        key, _, value = token.partition("=")
        # A private /var belongs on the RAM disk. Reject non-canonical
        # encodings too, since the loader and XNU parse numbers separately.
        if key in ("ufs_write", "var_apfs", "xuanyuan_schedd", "xuanyuan-schedd") and value != "0":
            raise ValueError("unsupported on the RAM-only haotian profile: " + key)
        if key not in ("bb", "voice_audio", "voice_echo", "mic_pad_db"):
            continue
        maximum = 18 if key == "mic_pad_db" else 1
        if key in flags or value not in map(str, range(maximum + 1)):
            raise ValueError("duplicate or invalid " + key)
        flags[key] = int(value)
    def one(key, expected):
        values = [s for s in line.split() if s.partition("=")[0] == key]
        return values == [f"{key}={expected}"]

    for key in ("vm_usercopy", "gnss_live", "gnss_probe", "cache_seed", "fb_step", "dpu_sync"):
        if any(s.partition("=")[0] == key for s in line.split()) and not (one(key, 0) or one(key, 1)):
            raise ValueError("duplicate or invalid " + key)
    if (one("gnss_live", 1) or one("gnss_probe", 1)) and not one("modem_sm8750", 1):
        raise ValueError("GNSS needs modem_sm8750=1")
    if one("fb_step", 1) and not one("fb_match", 1):
        raise ValueError("fb_step needs measured timing")
    if one("dpu_sync", 1):
        for key, value in (("fb_match", 1), ("fb_hz", 120), ("dpu_hz", 120), ("dpu_flip", 1), ("dpu_scale", 1)):
            if not one(key, value):
                raise ValueError("dpu_sync requires a calibrated 120 Hz trial: " + key)
        for key, value in (("fb_scan", 1), ("dpu_wide", 0)):
            if any(t.partition("=")[0] == key for t in line.split()) and not one(key, value):
                raise ValueError("dpu_sync incompatible with " + key)
    if flags.get("bb") and flags.get("voice_audio"):
        raise ValueError("select only one voice owner")


if __name__ == "__main__":
    try:
        validate(sys.argv[1])
    except ValueError as exc:
        sys.exit(str(exc))
