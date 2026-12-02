# Insert a block into a Markdown file at an anchor, or leave it alone if the marker is already
# there. One-shot, run by .github/workflows/md-insert.yml; the workflow and this script are deleted
# in the commit after. Written for a ledger too large to send through the contents API whole.
import io
import os
import sys

ledger = os.environ["LEDGER"]
block_path = os.environ["BLOCK"]
anchor = os.environ["ANCHOR"]
marker = os.environ.get("MARKER", "")
replace_from = os.environ.get("REPLACE_FROM", "")
replace_to = os.environ.get("REPLACE_TO", "")

sys.stdout.reconfigure(encoding="utf-8")
text = io.open(ledger, encoding="utf-8").read()
if marker and marker in text:
    print("marker already present; nothing to do")
    sys.exit(0)

block = io.open(block_path, encoding="utf-8").read().strip("\n")
if text.count(anchor) != 1:
    print("anchor %r occurs %d times, expected 1" % (anchor, text.count(anchor)))
    sys.exit(1)
print("inserting %d characters before %r" % (len(block), anchor.strip()))
text = text.replace(anchor, "\n" + block + "\n" + anchor, 1)

if replace_from:
    if text.count(replace_from) != 1:
        print("replace target %r occurs %d times" % (replace_from, text.count(replace_from)))
        sys.exit(1)
    text = text.replace(replace_from, replace_to, 1)

io.open(ledger, "w", encoding="utf-8", newline="\n").write(text)
print("done")
