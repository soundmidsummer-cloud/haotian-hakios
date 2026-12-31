#!/usr/bin/env python3
"""Offline haotian O2 audit. Requires fdtget and fdtoverlay from dtc.

Compare the stock DTB + Android DTBO with the running Android FDT. Never
print bootargs, panel serial numbers or the complete initialization table.
"""
import argparse
import hashlib
import json
import re
import struct
import subprocess
import tempfile
from pathlib import Path


NAME = "qcom,mdss_dsi_o2_42_02_0a_dsc_cmd"
PANEL = "/soc/qcom,mdss_mdp@ae00000/" + NAME
DSI = "qcom,mdss-dsi-"
TABLES = ("on", "timing-switch", "nolp")


def check(ok, message):
    if not ok:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def overlay(image, index):
    check(len(image) >= 32, "short DTBO header")
    magic, total, header, size, count, start, _, version = struct.unpack_from(">8I", image)
    check(magic == 0xD7B7AB1E and version == 0 and 32 <= header <= start and
          size >= 32 and start + size * count <= total <= len(image), "invalid or unsupported DTBO")
    if index is None:
        check(count == 1, "select the device's DTBO entry with --index")
        index = 0
    check(0 <= index < count, "invalid DTBO index")
    length, offset = struct.unpack_from(">II", image, start + index * size)
    check(start + size * count <= offset and offset + length <= total and length >= 40,
          "invalid overlay bounds")
    check(image[offset:offset+4] == b"\xd0\x0d\xfe\xed", "invalid overlay magic")
    return image[offset:offset+length]


def properties(tree, node, keys):
    pairs = [item for key in keys for item in (node, key)]
    lines = subprocess.check_output(["fdtget", "-t", "bx", tree, *pairs]).splitlines()
    check(len(lines) == len(keys), "incomplete properties at " + node)
    return {k: bytes(int(x, 16) for x in row.split()) for k, row in zip(keys, lines)}


def cells(data):
    return list(struct.unpack(">%dI" % (len(data) // 4), data))


def packets(data):
    # dsi_panel_create_cmd_packets uses one delay byte and a big-endian u16.
    result = []
    pos = 0
    while pos < len(data):
        check(len(data) - pos >= 7, "short DSI header")
        length = int.from_bytes(data[pos+5:pos+7], "big")
        end = pos + 7 + length
        check(0 < length and end <= len(data), "invalid DSI payload length")
        result.append(data[pos:end])
        pos = end
    check(result and not (result[-1][3] & 0x40), "empty or unterminated DSI batch")
    return result


def differences(left, right):
    return [i + 1 for i in range(max(len(left), len(right))) if left[i:i+1] != right[i:i+1]]


def compare(a, b):
    return {
        "different_properties": sorted(k for k in a.keys() | b.keys() if a.get(k) != b.get(k)),
        "different_packets": {
            t: differences(packets(a[DSI+t+"-command"]), packets(b[DSI+t+"-command"]))
            for t in TABLES}}


def read_panel(tree):
    panel = properties(tree, PANEL, ["mi,panel-id", DSI+"panel-type", DSI+"bpp",
                       DSI+"reset-sequence", DSI+"te-pin-select", DSI+"te-check-enable",
                       DSI+"te-using-te-pin", *[DSI+"lane-%d-state" % i for i in range(4)]])
    check(cells(panel["mi,panel-id"]) == [0x4f32, 0x42020a] and
          panel[DSI+"panel-type"] == b"dsi_cmd_mode\0", "unexpected panel identity or mode")
    modes = {}
    for hz, suffix in [(60, "60hz_index_00"), (120, "120hz_index_01")]:
        node = PANEL + "/qcom,mdss-dsi-display-timings/timing@wqhd_normal_" + suffix
        keys = subprocess.check_output(["fdtget", "-p", tree, node], text=True).splitlines()
        mode = properties(tree, node, keys)
        check(cells(mode[DSI+"panel-framerate"]) == [hz], "timing name/rate mismatch")
        modes[hz] = mode
    return panel, modes


def summarize(mode):
    out = {"cell-index": cells(mode["cell-index"])[0],
           "phy": mode[DSI+"panel-phy-timings"].hex(" "),
           "roi_alignment": cells(mode.get("qcom,panel-roi-alignment", b"")),
           "partial_update": mode.get("qcom,partial-update-enabled", b"").rstrip(b"\0").decode("ascii"),
           "post_mode_switch_on": DSI+"post-mode-switch-on-command" in mode}
    for table in TABLES:
        key = DSI + table + "-command"
        data = mode[key]
        rows = packets(data)
        out[table] = {"state": mode[key+"-state"].rstrip(b"\0").decode("ascii"),
                      "bytes": len(data), "packets": len(rows), "sha256": digest(data)}
        if table == "timing-switch":
            out[table]["headers_and_payloads"] = [row.hex(" ") for row in rows]
    return out


def audit(base, image, live, index):
    dtbo = overlay(image.read_bytes(), index)
    with tempfile.TemporaryDirectory() as directory:
        entry, merged = (Path(directory) / name for name in ("entry.dtbo", "merged.dtb"))
        entry.write_bytes(dtbo)
        # Board identity belongs to the overlay root, not necessarily the merged root.
        board = properties(entry, "/", ["model", "qcom,board-id"])
        check(b"Haotian" in board["model"] and cells(board["qcom,board-id"]) == [0x40008, 0],
              "wrong overlay model or board-id")
        subprocess.run(["fdtoverlay", "-i", base, "-o", merged, entry], check=True)
        chosen = properties(live, "/chosen", ["bootargs"])["bootargs"]
        check(re.findall(rb"(?:^|\s)msm_drm\.dsi_display0=([^:\s\x00]+)", chosen)
              == [NAME.encode()], "live display0 does not uniquely select O2")
        panel, stock = read_panel(merged)
        actual_panel, actual = read_panel(live)
        check(panel == actual_panel, "different panel properties, inspect manually")
    result = {"sha256": {k: digest(path.read_bytes()) for k, path in
                         [("base", base), ("image", image), ("live", live)]},
              "entry_sha256": digest(dtbo), "panel": NAME, "modes": {}}
    for hz in (60, 120):
        a, b = stock[hz], actual[hz]
        result["modes"][hz] = {"stock": summarize(a), "live": summarize(b), **compare(a, b)}
    for label, modes in [("stock", stock), ("live", actual)]:
        a, b = modes[60], modes[120]
        result[label+"_60_to_120"] = compare(a, b)
        result[label+"_120_cells"] = {
            key: cells(value) for key, value in b.items()
            if key.startswith("qcom,mdss-dsc-") or key in ("qcom,display-topology",
                "qcom,mdss-mdp-transfer-time-us", DSI+"panel-clockrate", DSI+"panel-width",
                DSI+"panel-height") or key.endswith(("-porch", "-pulse-width"))}
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("image", type=Path)
    parser.add_argument("live", type=Path)
    parser.add_argument("--index", type=int)
    args = parser.parse_args()
    try:
        print(json.dumps(audit(**vars(args)), indent=2, sort_keys=True))
    except (ValueError, OSError, subprocess.CalledProcessError, struct.error) as error:
        parser.error(str(error))
