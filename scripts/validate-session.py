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
    if flags.get("bb") and flags.get("voice_audio"):
        raise ValueError("select only one voice owner")


if __name__ == "__main__":
    try:
        validate(sys.argv[1])
    except ValueError as exc:
        sys.exit(str(exc))
