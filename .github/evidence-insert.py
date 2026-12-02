# Insert docs/.evidence-h83-h85.md before the first "## V-01" of docs/EVIDENCE.md.
#
# One-shot, run by .github/workflows/evidence-insert.yml on the push that adds both; removed in
# the commit after.  The ledger is 47 kB, and it is edited here rather than through the contents
# API so that the insertion is computed by the runner from the file itself.
import io
import sys

LEDGER = "docs/EVIDENCE.md"
BLOCK = "docs/.evidence-h83-h85.md"
ANCHOR = "\n## V-01"

text = io.open(LEDGER, encoding="utf-8").read()
if "## H-83" in text:
    print("H-83 is already in the ledger; nothing to do")
    sys.exit(0)

block = io.open(BLOCK, encoding="utf-8").read().strip("\n")
if text.count(ANCHOR) != 1:
    print("anchor %r occurs %d times, expected 1" % (ANCHOR, text.count(ANCHOR)))
    sys.exit(1)

text = text.replace(ANCHOR, "\n" + block + "\n" + ANCHOR, 1)
io.open(LEDGER, "w", encoding="utf-8", newline="\n").write(text)
print("inserted %d bytes before %s" % (len(block), ANCHOR.strip()))
