"""Read a RAM log or local log. Output only GNSS milestones and numeric frame data."""
import argparse
from pathlib import Path
import re
import subprocess


def select(data):
    images = {}
    active = None
    for line in data.splitlines():
        if "cmdline: " in line:
            images.clear()
            active = None
        match = re.search(r'hklocd: pid=(\d+) text=([a-f0-9]+) bytes=([a-f0-9]+) image=([a-f0-9]+)', line)
        if match:
            images[match[1]] = tuple(int(n, 16) for n in match.groups()[1:])
            yield "locationd image pid=" + match[1]
            continue
        crash = re.search(r'hakios: crash (\w+)\[(\d+)\] signal (\d+) pc ([a-f0-9]+) lr ([a-f0-9]+)', line)
        if "hakios: crash " in line:
            active = None
            if crash and crash[1] in ("locationd", "gpsd"):
                active = crash[2]
                yield f"{crash[1]} pid={active} signal={crash[3]} pc={crash[4]} lr={crash[5]}"
            continue
        if active:
            frame = re.search(r'hakios: +frame (\d+): ([a-f0-9]+)\b', line)
            if frame:
                addr = int(frame[2], 16)
                text, size, base = images.get(active, (0, 0, 0))
                if base <= text <= addr < text + size:
                    yield f"pid={active} frame={frame[1]} image_offset={addr-base:#x}"
                else:
                    yield f"pid={active} frame={frame[1]} pc={addr:#x}"
                continue
            if not re.search(r'hakios: +x0 ', line):
                active = None
        event = re.search(r'hkgnss: (?:device|start|stop|waiting|pvtm-submit-gps) \d+|'
                          r'loc: (?:probe begin 120s|probe end reports=\d+ fixes=\d+|the GNSS engine is (?:ON|off)|'
                          r'a session is asked for: started|stop request (?:sent|failed)|'
                          r'position report \d+: session status \d+, (?:A POSITION|no position), \d+ satellites, technology (?:0x)?[0-9a-f]+)', line)
        if event:
            yield event[0]
            continue
        match = re.search(r'#hklocd,(?:(?:patch|steps),(?:image slide=|not this build,|applied,|vm_protect failed,|locationd image not found,)[0-9a-fA-Fx, -]*(?:word0,|words,)?[0-9a-fA-Fx, -]*|accuracy,(?:23G90|directory|no-bundle),pid,\d+(?:,ready)?,\d+)', line)
        if match:
            yield match[0]
        elif 'locationd' in line:
            fields = re.findall(r'\b(?:PC|LR|pc|lr|slide|signal|pid)\s*[=: ]\s*(?:0x[0-9a-fA-F]+|[0-9]+)\b', line)
            if fields:
                yield 'locationd ' + ' '.join(fields)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("serial", nargs="?", default="UEFI000001")
    parser.add_argument("--log", type=Path)
    args = parser.parse_args()
    data = args.log.read_bytes() if args.log else subprocess.run(
        ['adb', '-s', args.serial, 'shell', 'log'], capture_output=True, check=True, timeout=30).stdout
    rows = list(select(data.decode(errors='replace')))
    if not rows:
        raise SystemExit('PENDING_DEVICE_TEST: no location markers')
    print(*rows, sep='\n')
