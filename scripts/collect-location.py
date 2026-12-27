"""Read the resident console once. Emit only signature diagnostics and numeric crash fields."""
import re
import subprocess
import sys


def select(data):
    for line in data.splitlines():
        match = re.search(r'#hklocd,(?:patch|steps),(?:image slide=|not this build,|applied,|vm_protect failed,|locationd image not found,)[0-9a-fA-Fx, -]*(?:word0,|words,)?[0-9a-fA-Fx, -]*', line)
        if match:
            yield match[0]
        elif 'locationd' in line:
            fields = re.findall(r'\b(?:PC|LR|pc|lr|slide|signal|pid)\s*[=: ]\s*(?:0x[0-9a-fA-F]+|[0-9]+)\b', line)
            if fields:
                yield 'locationd ' + ' '.join(fields)


if __name__ == '__main__':
    result = subprocess.run(['adb', '-s', sys.argv[1] if len(sys.argv) > 1 else 'UEFI000001',
                             'shell', 'log'], capture_output=True, check=True, timeout=30)
    rows = list(select(result.stdout.decode(errors='replace')))
    if not rows:
        sys.exit('PENDING_DEVICE_TEST: no locationd markers')
    print(*rows, sep='\n')
