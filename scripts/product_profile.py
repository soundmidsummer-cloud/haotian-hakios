#!/usr/bin/env python3
"""Layered product profile for haotian-hakios (branch port/iphone17promax).

Six layers, never mixed:

  L1 Apple product   the iPhone Darwin is told it runs on  product/iphone17promax.json -> products.<id>.apple_product
  L2 board           the real Xiaomi 15 Pro                device.board  (checked against board.dts)
  L3 SoC             SM8750                                device.soc    (checked against soc.dtsi)
  L4 GPU             Adreno 830                            device.gpu
  L5 panel           the real 1440x3200 panel              device.panel  (checked against board.dts)
  L6 OS              Darwin 26 / iOS 26.6.2 / XNU 12377    device.os     (checked against the pack script and upstream.lock)

Commands:

  show                       print the active and target products and the device layers
  check [--identity FILE] [--product ID] [--upstream-kernel DIR]
                             consistency check; also run by scripts/verify-build-gates.sh --static and check.yml
  preflight-target           read-only target identity and local volume evidence check
  gen                        rewrite tools/hakios_product_profile.h from the active product
  loader-args                print the product_model_number / product_region / product_regulatory boot-args of
                             the active product's loader_strings (nothing when they are null)
  mem-window TIER            print the payload "memsize" value for a memory window tier (off/default -> nothing,
                             12gb / 16gb -> 0x..., or 0xHEX); used by the packers' --mem-window switch
  selftest                   pure-function tests, no repository state

Only L1 is an Apple product identity. The identity IDNT blob is Apple's data and is never committed:
--identity reads one made locally from the product's own IPSW and checks that it is the product selected
with --product (or the active product). Layers L2..L6 are this phone and never take Apple values.
"""
import argparse
import json
import pathlib
import re
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PROFILE = ROOT / "product" / "iphone17promax.json"
HEADER = ROOT / "tools" / "hakios_product_profile.h"
REPO = ROOT

SCHEMA = 1
TARGET_ID = "iphone17promax"

# The approved identity of the target product (指导文档.md sections 1 and 3). Pinned here so a drift in
# the JSON is caught instead of being trusted.
TARGET_EXPECT = {
    "name": "iPhone 17 Pro Max",
    "model": "iPhone18,2",
    "board_config": "V54AP",
    "hardware_target": "V54AP",
    "soc_platform": "t8150",
    "cpid": "0x8150",
    "bdid": "0x0E",
    "display": {"width": 1320, "height": 2868, "scale": 3},
}

# The IDNT blob the loader reads from the payload's "identity" entry (arch/arm64/boot/src/identity_given.c):
#   u32 magic "IDNT", u32 version 1, u32 size (whole blob); char platform[32]; u32 width, height, scale;
#   u32 count[4] (root, /product, /product/haptics, /product/camera); then per property: char name[32],
#   u32 length, value padded to 4 bytes. Four sections, 1..128 properties each, nothing after the last.
IDNT_MAGIC = b"IDNT"
IDNT_SECTIONS = ("root", "product", "haptics", "camera")
IDNT_MAX_PROPS = 128

TUNINGS_NAME_RE = re.compile(r"^[A-Za-z0-9_]{1,16}$")
LOADER_VALUE_RE = re.compile(r"^[A-Za-z0-9._/-]{1,31}$")
NAME_RE = re.compile(r"^.{1,32}$")


class ProfileError(Exception):
    """A profile problem that makes the check fail."""


# ---------------------------------------------------------------------------------------------------------
# small helpers

def u32(data, at):
    return struct.unpack_from("<I", data, at)[0]


def c_str(raw):
    """A NUL-terminated string in a fixed-size field, or None when it has no NUL or starts with one."""
    if b"\0" not in raw or raw[0:1] == b"\0":
        return None
    end = raw.index(b"\0")
    try:
        return raw[:end].decode("ascii")
    except UnicodeDecodeError:
        return None


def strip_c_comments(text):
    """Remove // and /* */ comments; string and character literals are kept as they are."""
    out = []
    i, n, state = 0, len(text), "code"
    while i < n:
        c = text[i]
        nx = text[i + 1] if i + 1 < n else ""
        if state == "code":
            if c == "/" and nx == "/":
                state, i = "line", i + 2
                continue
            if c == "/" and nx == "*":
                state, i = "block", i + 2
                continue
            if c == '"':
                state = "str"
            elif c == "'":
                state = "char"
            out.append(c)
            i += 1
            continue
        if state == "line":
            if c == "\n":
                state = "code"
                out.append(c)
            i += 1
            continue
        if state == "block":
            if c == "*" and nx == "/":
                state, i = "code", i + 2
                continue
            if c == "\n":
                out.append(c)
            i += 1
            continue
        # string / character literal
        out.append(c)
        i += 1
        if c == "\\" and i < n:
            out.append(text[i])
            i += 1
        elif (state == "str" and c == '"') or (state == "char" and c == "'"):
            state = "code"
    return "".join(out)


def strip_c_strings(text):
    """Blank out string and character literals (to search numbers in code only)."""
    return re.sub(r'"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'', '""', text)


def _dts_block(text, name):
    """The brace block of a top-level section `name { ... }` (balanced braces), or None."""
    m = re.search(r"(?m)^\s*" + re.escape(name) + r"\s*\{", text)
    if not m:
        return None
    start = m.end() - 1
    depth = 0
    for i in range(start, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return text[start:i + 1]
    return None


def _dts_cells(block, key):
    """The list of integers (decimal or 0x hex) of `key = <...>;` inside a block, or None."""
    if block is None:
        return None
    m = re.search(r"(?m)^\s*" + re.escape(key) + r"\s*=\s*<([^>]*)>\s*;", block)
    if not m:
        return None
    try:
        return [int(tok, 0) for tok in m.group(1).split()]
    except ValueError:
        return None


# ---------------------------------------------------------------------------------------------------------
# IDNT blob (identity_given.c)

def parse_idnt(data):
    """Parse and validate an identity IDNT blob the way the loader accepts it. Raises ProfileError."""
    n = len(data)
    if n > 0x8000:
        raise ProfileError("IDNT exceeds the loader IDENTITY_MOST limit (32768 bytes)")
    if n < 72:
        raise ProfileError("IDNT blob too short (%d bytes)" % n)
    if data[0:4] != IDNT_MAGIC:
        raise ProfileError("IDNT magic is %r, not 'IDNT'" % data[0:4])
    version, size = u32(data, 4), u32(data, 8)
    if version != 1:
        raise ProfileError("IDNT version %d, the loader takes 1" % version)
    if size != n:
        raise ProfileError("IDNT size field %d differs from the file size %d" % (size, n))
    platform = c_str(data[12:44])
    if platform is None:
        raise ProfileError("IDNT platform[32] is not a NUL-terminated string")
    width, height, scale = u32(data, 44), u32(data, 48), u32(data, 52)
    if width == 0 or height == 0 or scale == 0 or scale > 4:
        raise ProfileError("IDNT display %dx%d@%d is not a screen" % (width, height, scale))
    counts = [u32(data, 56 + 4 * i) for i in range(4)]
    for name, count in zip(IDNT_SECTIONS, counts):
        if count == 0 or count > IDNT_MAX_PROPS:
            raise ProfileError("IDNT %s section has %d properties (1..%d)" % (name, count, IDNT_MAX_PROPS))
    at = 72
    sections = {}
    for name, count in zip(IDNT_SECTIONS, counts):
        props = {}
        for _ in range(count):
            if n - at < 36:
                raise ProfileError("IDNT %s property header runs past the blob" % name)
            pname = c_str(data[at:at + 32])
            if pname is None:
                raise ProfileError("IDNT %s property name is not a NUL-terminated string" % name)
            length = u32(data, at + 32)
            if length > n - at - 36:
                raise ProfileError("IDNT property %s.%s length %d runs past the blob" % (name, pname, length))
            if pname in props:
                raise ProfileError("duplicate IDNT property %s.%s" % (name, pname))
            props[pname] = data[at + 36:at + 36 + length]
            at += 36 + ((length + 3) & ~3)
            if at > n:
                raise ProfileError("IDNT %s property %s runs past the blob" % (name, pname))
        sections[name] = props
    if at != n:
        raise ProfileError("IDNT blob has %d bytes after its last property" % (n - at))
    return {"platform": platform, "width": width, "height": height, "scale": scale, "sections": sections}


def idnt_string(props, name):
    raw = props.get(name)
    if raw is None:
        return None
    return c_str(raw + b"\0") if raw[-1:] != b"\0" else c_str(raw) or raw[:-1].decode("ascii", "replace")


def identity_matches(ident, product):
    """List of differences between a parsed IDNT blob and a product's apple_product ([] when it matches)."""
    ap = product["apple_product"]
    diffs = []
    if ident["platform"] != ap.get("soc_platform"):
        diffs.append("platform %r, product %r" % (ident["platform"], ap.get("soc_platform")))
    dis = ap.get("display") or {}
    got = (ident["width"], ident["height"], ident["scale"])
    want = (dis.get("width"), dis.get("height"), dis.get("scale"))
    if got != want:
        diffs.append("display %dx%d@%d, product %s" % (got[0], got[1], got[2], "x".join(str(v) for v in want)))
    model = idnt_string(ident["sections"]["root"], "model")
    if not model or model != ap.get("model"):
        diffs.append("model %r, product %r" % (model, ap["model"]))
    root = ident["sections"]["root"]
    board = (ap.get("board_config") or ap["hardware_target"]).upper()
    if idnt_string(root, "compatible") != board:
        diffs.append("root compatible board does not match %s" % board)
    if "target-type" in root and idnt_string(root, "target-type") != board.removesuffix("AP"):
        diffs.append("root target-type does not match %s" % board)
    return diffs


# ---------------------------------------------------------------------------------------------------------
# profile document

def load_profile(path):
    try:
        doc = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise ProfileError("cannot read %s: %s" % (path, exc))
    if not isinstance(doc, dict):
        raise ProfileError("profile must be an object")
    if doc.get("schema") != SCHEMA:
        raise ProfileError("schema %r, expected %d" % (doc.get("schema"), SCHEMA))
    for key in ("active", "target", "products", "device"):
        if key not in doc:
            raise ProfileError("profile has no %r" % key)
    if not isinstance(doc["products"], dict) or not isinstance(doc["device"], dict):
        raise ProfileError("products and device must be objects")
    for pid, item in doc["products"].items():
        if not re.fullmatch(r"[A-Za-z0-9_-]+", pid) or not isinstance(item, dict):
            raise ProfileError("invalid product entry %r" % pid)
        ap = item.get("apple_product")
        if not isinstance(ap, dict) or not isinstance(ap.get("display"), dict):
            raise ProfileError("%s lacks an apple_product or display object" % pid)
    if not all(isinstance(doc[k], str) for k in ("active", "target")):
        raise ProfileError("active and target must be product IDs")
    if doc["active"] not in doc["products"]:
        raise ProfileError("active product %r is not in products" % doc["active"])
    if doc["target"] not in doc["products"]:
        raise ProfileError("target product %r is not in products" % doc["target"])
    return doc


def product_problems(pid, product, *, require_tunings):
    """Missing or malformed fields of one product entry ([] when complete)."""
    probs = []
    ap = product.get("apple_product") or {}
    for key in ("name", "model", "soc_platform", "hardware_target"):
        if not ap.get(key):
            probs.append("%s.apple_product.%s is missing" % (pid, key))
        elif (not isinstance(ap[key], str) or not NAME_RE.fullmatch(ap[key])
              or not ap[key].isascii() or not ap[key].isprintable() or '"' in ap[key] or chr(92) in ap[key]):
            probs.append("%s.apple_product.%s is not a short printable string" % (pid, key))
    dis = ap.get("display") or {}
    for key in ("width", "height", "scale"):
        v = dis.get(key)
        if type(v) is not int or v <= 0 or (key == "scale" and v > 4):
            probs.append("%s.apple_product.display.%s is not a valid display value" % (pid, key))
    for key in ("board_config", "cpid", "bdid"):
        v = ap.get(key)
        if v is not None and not re.match(r"^[A-Za-z0-9]+$", str(v)):
            probs.append("%s.apple_product.%s is malformed" % (pid, key))
    ls = ap.get("loader_strings")
    if ls is not None:
        if not isinstance(ls, dict):
            probs.append("%s.apple_product.loader_strings is not an object" % pid)
        else:
            for key, v in ls.items():
                if key not in ("model_number", "region_info", "regulatory_model_number"):
                    probs.append("%s.apple_product.loader_strings has unknown key %r" % (pid, key))
                elif v is not None and (not isinstance(v, str) or not LOADER_VALUE_RE.fullmatch(v)):
                    probs.append("%s.apple_product.loader_strings.%s is not boot-arg safe" % (pid, key))
    if require_tunings:
        at = product.get("audio_tunings")
        if not isinstance(at, dict):
            probs.append("%s.audio_tunings is %s; the active product needs acoustic_dir, legacy_dir_upper, legacy_dir_lower"
                         % (pid, json.dumps(at)))
        else:
            for key in ("acoustic_dir", "legacy_dir_upper", "legacy_dir_lower"):
                v = at.get(key)
                if not isinstance(v, str) or not TUNINGS_NAME_RE.fullmatch(v):
                    probs.append("%s.audio_tunings.%s is not a directory name" % (pid, key))
            if not probs and at["legacy_dir_upper"].lower() != at["legacy_dir_lower"].lower():
                probs.append("%s.audio_tunings: legacy_dir_upper and legacy_dir_lower name different directories" % pid)
            etp = at.get("event_timing_profile")
            if not isinstance(etp, str) or not re.fullmatch(r"^[A-Za-z0-9_.-]{1,40}\.plist$", etp):
                probs.append("%s.audio_tunings.event_timing_profile is not a .plist file name" % pid)
    return probs


def expected_problems(product):
    """Differences between the target product's apple_product and the approved identity ([] when equal)."""
    ap = product.get("apple_product") or {}
    probs = []
    for key in ("name", "model", "board_config", "hardware_target", "soc_platform"):
        if ap.get(key) != TARGET_EXPECT[key]:
            probs.append("target %s is %r, approved identity is %r" % (key, ap.get(key), TARGET_EXPECT[key]))
    for key in ("cpid", "bdid"):
        want, got = TARGET_EXPECT[key], ap.get(key)
        try:
            same = got is not None and int(str(got), 16) == int(want, 16)
        except ValueError:
            same = False
        if not same:
            probs.append("target %s is %r, approved identity is %r" % (key, got, want))
    dis = ap.get("display") or {}
    for key, want in TARGET_EXPECT["display"].items():
        if dis.get(key) != want:
            probs.append("target display.%s is %r, approved identity is %r" % (key, dis.get(key), want))
    return probs


# ---------------------------------------------------------------------------------------------------------
# memory window (Phase 3): the loader's default window stays MAX_MEM_SIZE (7.75 GiB); a payload's "memsize"
# entry may raise it up to the 18 GiB the 40-page 4K bootstrap tables cover. Tiers are parameterised per
# RAM class (Xiaomi 15 Pro: 12 GB or 16 GB) until the physical SKU is independently confirmed.

def _as_int(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, int):
        return v
    if isinstance(v, str):
        try:
            return int(v, 0)
        except ValueError:
            return None
    return None


def memory_window(doc):
    """device.memory.window as ints: default, tiers {name: bytes}, hard_limit, align, pages."""
    win = (((doc.get("device") or {}).get("memory") or {}).get("window")) or {}
    return {
        "default": _as_int(win.get("default")),
        "tiers": {str(k): _as_int(v) for k, v in (win.get("tiers") or {}).items()},
        "hard_limit": _as_int(win.get("hard_limit")),
        "align": _as_int(win.get("align")),
        "pages": win.get("bootstrap_table_pages"),
    }


def bootstrap_pages_needed(window_bytes):
    """4K-page bootstrap table pages for a window: 2 L1 pages plus one L2 page per GiB in each of the two
    mappings start.s builds (V=P and KVA). 8 GiB -> 18 <= 20; 18 GiB -> 38 <= 40."""
    gib = 1 << 30
    return 2 + 2 * ((window_bytes + gib - 1) // gib)


def resolve_mem_window(doc, tier):
    """The payload 'memsize' value for TIER: None for off/default, bytes for a tier name or 0xHEX; ValueError."""
    problems = mem_window_problems(doc)
    if problems:
        raise ValueError("; ".join(problems))
    w = memory_window(doc)
    t = str(tier).strip().lower()
    if t in ("", "off", "none", "default"):
        return None
    if t in w["tiers"]:
        v = w["tiers"][t]
    elif t.startswith("0x"):
        v = _as_int(t)
    else:
        v = None
    if v is None:
        raise ValueError("unknown memory window tier %r (use off/default, %s, or 0xHEX)"
                         % (tier, ", ".join(sorted(w["tiers"]))))
    return v


def validate_mem_window_value(doc, value):
    """Problems of a resolved memsize value (None is off: no problem)."""
    if value is None:
        return []
    w = memory_window(doc)
    probs = []
    if type(value) is not int or value < 0x08000000:
        probs.append("is below 128 MiB (kernel link offset + mandatory free RAM)")
    elif value % w["align"] != 0:
        probs.append("is not a multiple of %#x" % w["align"])
    elif value > w["hard_limit"]:
        probs.append("is above the hard limit %#x" % w["hard_limit"])
    return probs


def mem_window_problems(doc):
    """Problems of device.memory.window ([] when consistent with the bootstrap budget and RAM classes)."""
    w = memory_window(doc)
    probs = []
    prog = "device.memory.window"
    for key in ("default", "hard_limit", "align"):
        if not isinstance(w[key], int) or w[key] <= 0:
            probs.append("%s.%s is not a positive number" % (prog, key))
    if not isinstance(w["pages"], int) or w["pages"] < 4:
        probs.append("%s.bootstrap_table_pages is not an integer >= 4" % prog)
    if probs:
        return probs
    if (w["default"], w["align"], w["hard_limit"], w["pages"]) != (0x1F0000000, 0x02000000, 0x480000000, 40):
        probs.append("%s constants differ from the pinned loader and kernel" % prog)
    if w["default"] % w["align"] != 0:
        probs.append("%s.default is not a multiple of align %#x" % (prog, w["align"]))
    if w["hard_limit"] % w["align"] != 0:
        probs.append("%s.hard_limit is not a multiple of align %#x" % (prog, w["align"]))
    if w["default"] > w["hard_limit"]:
        probs.append("%s.default %#x is above hard_limit %#x" % (prog, w["default"], w["hard_limit"]))
    need = bootstrap_pages_needed(w["hard_limit"])
    if need > w["pages"]:
        probs.append("%s.bootstrap_table_pages %d do not cover hard_limit %#x (needs %d)"
                     % (prog, w["pages"], w["hard_limit"], need))
    if not w["tiers"]:
        probs.append("%s.tiers is empty" % prog)
    for name, v in sorted(w["tiers"].items()):
        m = re.match(r"^(\d+)gb$", name)
        if not m:
            probs.append("%s.tiers.%s is not named <ram>gb" % (prog, name))
            continue
        if not isinstance(v, int) or v <= 0:
            probs.append("%s.tiers.%s is not a positive number" % (prog, name))
            continue
        if v % w["align"] != 0:
            probs.append("%s.tiers.%s %#x is not a multiple of align %#x" % (prog, name, v, w["align"]))
        if v > w["hard_limit"]:
            probs.append("%s.tiers.%s %#x is above hard_limit %#x" % (prog, name, v, w["hard_limit"]))
        ram = int(m.group(1)) << 30
        if v > ram:
            probs.append("%s.tiers.%s %#x asks for more than the %s GiB of that RAM class" % (prog, name, v, m.group(1)))
        if v <= w["default"]:
            probs.append("%s.tiers.%s %#x does not raise the default window %#x" % (prog, name, v, w["default"]))
    return probs


# ---------------------------------------------------------------------------------------------------------
# generated header

def render_header(doc):
    """The C header tools/mkxpc.c and tools/inject_calls.m compile against (the active product only)."""
    active = doc["products"][doc["active"]]
    ap = active["apple_product"]
    at = active["audio_tunings"]
    dis = ap["display"]
    lines = [
        "/* Generated by scripts/product_profile.py from product/iphone17promax.json. Do not edit by hand. */",
        "/* Active product: %s (%s, %s). Target: %s (%s); activating it is its own change. */"
        % (doc["active"], ap["name"], ap["model"], doc["target"],
           doc["products"][doc["target"]]["apple_product"].get("model")),
        "#ifndef HAKIOS_PRODUCT_PROFILE_H",
        "#define HAKIOS_PRODUCT_PROFILE_H",
        "",
        "/* L1: the Apple product the active profile names. Nothing here describes the physical phone. */",
        '#define HAKIOS_PRODUCT_ACTIVE_ID                 "%s"' % doc["active"],
        '#define HAKIOS_PRODUCT_ACTIVE_NAME               "%s"' % ap["name"],
        '#define HAKIOS_PRODUCT_ACTIVE_MODEL              "%s"' % ap["model"],
        '#define HAKIOS_PRODUCT_ACTIVE_PLATFORM           "%s"' % ap["soc_platform"],
        "",
        "/* The active product's logical screen (/product display-size and scale), for UI-side tools. */",
        "#define HAKIOS_PRODUCT_UI_WIDTH                  %d" % dis["width"],
        "#define HAKIOS_PRODUCT_UI_HEIGHT                 %d" % dis["height"],
        "#define HAKIOS_PRODUCT_UI_SCALE                  %d" % dis["scale"],
        "",
        "/* /Library/Audio/Tunings directory names on the active product's system volume (tools/mkxpc.c). */",
        '#define HAKIOS_PRODUCT_TUNINGS_ACOUSTIC_DIR      "%s"' % at["acoustic_dir"],
        '#define HAKIOS_PRODUCT_TUNINGS_LEGACY_UPPER      "%s"' % at["legacy_dir_upper"],
        '#define HAKIOS_PRODUCT_TUNINGS_LEGACY_LOWER      "%s"' % at["legacy_dir_lower"],
        "",
        "/* EventTimingProfiles/<name> the active product's UIKit expects (tools/mkxpc.c). */",
        '#define HAKIOS_PRODUCT_EVENT_TIMING_PROFILE      "%s"' % at["event_timing_profile"],
        "",
        "#endif /* HAKIOS_PRODUCT_PROFILE_H */",
    ]
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------------------------------------------------
# checks

class Report(object):
    def __init__(self):
        self.ok = 0
        self.failed = 0

    def good(self, msg):
        self.ok += 1
        print("ok   %s" % msg)

    def bad(self, msg):
        self.failed += 1
        print("fail %s" % msg)

    def check(self, cond, msg_ok, msg_bad=None):
        if cond:
            self.good(msg_ok)
        else:
            self.bad(msg_bad or msg_ok)

    def skip(self, msg):
        print("skip %s" % msg)


def repo_checks(rep, doc):
    dev = doc["device"]

    # L2 board + L5 panel against board.dts
    board_path = REPO / "board.dts"
    board = board_path.read_text(encoding="utf-8") if board_path.is_file() else ""
    m = re.search(r'(?m)^\s*name\s*=\s*"([^"]+)";', board)
    rep.check(m is not None and m.group(1) == dev["board"]["name"], "board.dts name = %r matches device.board.name" % dev["board"]["name"],
              "board.dts name does not match device.board.name %r" % dev["board"]["name"])
    m = re.search(r'(?m)^\s*description\s*=\s*"([^"]+)";', board)
    rep.check(m is not None and m.group(1) == dev["board"]["description"],
              "board.dts description matches device.board.description",
              "board.dts description does not match device.board.description %r" % dev["board"]["description"])
    m = re.search(r'(?m)^\s*soc\s*=\s*"([^"]+)";', board)
    rep.check(m is not None and m.group(1) == dev["board"]["soc"], "board.dts soc = %r matches device.board.soc" % dev["board"]["soc"],
              "board.dts soc does not match device.board.soc %r" % dev["board"]["soc"])
    touch = _dts_block(board, "touch")
    coords = _dts_cells(touch, "coordinates")
    rep.check(coords == [dev["panel"]["width"], dev["panel"]["height"]],
              "board.dts touch coordinates %s match device.panel %dx%d" % (coords, dev["panel"]["width"], dev["panel"]["height"]),
              "board.dts touch coordinates %s != device.panel %dx%d (the real panel is never an Apple size)"
              % (coords, dev["panel"]["width"], dev["panel"]["height"]))
    bl = _dts_block(board, "backlight")
    for key in ("min", "max", "restore"):
        got = _dts_cells(bl, key)
        want = [dev["panel"]["backlight"][key]]
        rep.check(got == want, "board.dts backlight.%s = %s matches device.panel.backlight.%s" % (key, got, key),
                  "board.dts backlight.%s = %s != device.panel.backlight.%s = %s" % (key, got, key, want[0]))
    loader = _dts_block(board, "loader")
    fb = _dts_cells(loader, "fb-base")
    rep.check(fb is not None and len(fb) == 1 and fb[0] == int(dev["board"]["fb_base"], 0),
              "board.dts loader fb-base matches device.board.fb_base %s" % dev["board"]["fb_base"],
              "board.dts loader fb-base %s != device.board.fb_base %s" % (fb, dev["board"]["fb_base"]))

    # L3 SoC against soc.dtsi
    soc_path = REPO / "soc.dtsi"
    soc = soc_path.read_text(encoding="utf-8") if soc_path.is_file() else ""
    m = re.search(r'(?m)^\s*name\s*=\s*"([^"]+)";', soc)
    rep.check(m is not None and m.group(1) == dev["soc"]["name"], "soc.dtsi name = %r matches device.soc.name" % dev["soc"]["name"],
              "soc.dtsi name does not match device.soc.name %r" % dev["soc"]["name"])

    # L6 OS against the pack script defaults and upstream.lock
    pack = (REPO / "scripts" / "pack-darwin26-boot.sh").read_text(encoding="utf-8") \
        if (REPO / "scripts" / "pack-darwin26-boot.sh").is_file() else ""
    os_layer = dev["os"]
    rep.check('IOS_VERSION="${IOS_VERSION:-%s}"' % os_layer["ios"] in pack,
              "pack script IOS_VERSION default %s matches device.os.ios" % os_layer["ios"],
              "pack script IOS_VERSION default is not %s" % os_layer["ios"])
    rep.check('IOS_BUILD="${IOS_BUILD:-%s}"' % os_layer["build"] in pack,
              "pack script IOS_BUILD default %s matches device.os.build" % os_layer["build"],
              "pack script IOS_BUILD default is not %s" % os_layer["build"])
    rep.check('ROOT_APFS="%s"' % os_layer["root_device"] in pack,
              "pack script ROOT_APFS default %s matches device.os.root_device" % os_layer["root_device"],
              "pack script ROOT_APFS default is not %s" % os_layer["root_device"])
    rep.check("--mem-window" in pack and "MEMSIZE_HEX" in pack,
              "pack-darwin26-boot.sh has the --mem-window switch (payload memsize entry, off by default)",
              "pack-darwin26-boot.sh lacks the --mem-window switch")
    pack_py_path = REPO / "scripts" / "pack_boot_payload.py"
    pack_py = pack_py_path.read_text(encoding="utf-8") if pack_py_path.is_file() else ""
    rep.check("--mem-window" in pack_py and '"memsize"' in pack_py,
              "pack_boot_payload.py has the --mem-window switch and writes the memsize XNUP entry",
              "pack_boot_payload.py lacks the --mem-window / memsize support")
    lock = (REPO / "upstream.lock").read_text(encoding="utf-8") if (REPO / "upstream.lock").is_file() else ""
    m = re.search(r"(?ms)^\[kernel\].*?^sha\s*=\s*([0-9a-f]{40})", lock)
    rep.check(m is not None and m.group(1) == os_layer["xnu_upstream_sha"],
              "upstream.lock [kernel] sha matches device.os.xnu_upstream_sha",
              "upstream.lock [kernel] sha does not match device.os.xnu_upstream_sha %s" % os_layer["xnu_upstream_sha"])


def header_checks(rep, doc):
    if not HEADER.is_file():
        rep.bad("missing generated header %s" % HEADER.relative_to(ROOT))
        return
    got = HEADER.read_text(encoding="utf-8")
    want = render_header(doc)
    rep.check(got == want, "tools/hakios_product_profile.h matches the active product (regenerate with gen)",
              "tools/hakios_product_profile.h is out of date: run scripts/product_profile.py gen")


def hardcode_checks(rep, doc, upstream_kernel=None):
    mkxpc = REPO / "tools" / "mkxpc.c"
    if mkxpc.is_file():
        text = mkxpc.read_text(encoding="utf-8")
        code = strip_c_comments(text)
        rep.check('#include "hakios_product_profile.h"' in code, "mkxpc.c includes the generated product profile header")
        leak = sorted(set(m.group(0) for m in re.finditer(r"(?<![A-Za-z0-9_])(AID[0-9]{4}|V57|v57|D93|d93)(?![A-Za-z0-9_])", code)))
        rep.check(not leak, "mkxpc.c has no raw product directory / plist names (uses the profile macros)",
                  "mkxpc.c still has raw product names in code: %s" % ", ".join(leak))
        rep.check("HAKIOS_PRODUCT_TUNINGS_ACOUSTIC_DIR" in code and "HAKIOS_PRODUCT_TUNINGS_LEGACY_UPPER" in code
                  and "HAKIOS_PRODUCT_EVENT_TIMING_PROFILE" in code,
                  "mkxpc.c takes the audio-tunings and EventTimingProfiles names from HAKIOS_PRODUCT_* macros")
    else:
        rep.skip("tools/mkxpc.c not here")

    calls = REPO / "tools" / "inject_calls.m"
    if calls.is_file():
        text = calls.read_text(encoding="utf-8")
        stripped = strip_c_comments(text)
        code = strip_c_strings(stripped)
        rep.check('#include "hakios_product_profile.h"' in stripped or '#import "hakios_product_profile.h"' in stripped,
                  "inject_calls.m includes the generated product profile header")
        leak = [n for n in ("1206", "2622") if re.search(r"\b%s\b" % n, code)]
        rep.check(not leak, "inject_calls.m has no hardcoded UI display size (uses HAKIOS_PRODUCT_UI_*)",
                  "inject_calls.m still hardcodes %s" % ", ".join(leak))
        rep.check("HAKIOS_PRODUCT_UI_WIDTH" in code and "HAKIOS_PRODUCT_UI_HEIGHT" in code,
                  "inject_calls.m takes the UI display size from HAKIOS_PRODUCT_UI_* macros")
    else:
        rep.skip("tools/inject_calls.m not here")

    run_c = pathlib.Path(upstream_kernel) / "arch/arm64/boot/src/run.c" if upstream_kernel else None
    if run_c is None or not run_c.is_file():
        rep.skip("upstream kernel run.c not present (pass --upstream-kernel DIR to check the loader patch)")
    else:
        text = run_c.read_text(encoding="utf-8")
        have = all(k in text for k in ("product_model_number", "product_region", "product_regulatory"))
        rep.check(have, "loader run.c reads product_model_number / product_region / product_regulatory from boot-args",
                  "loader run.c lacks the product boot-arg overrides (kernel-0149 patch not applied?)")
        kept = [lit for lit in ('"MQAC2"', '"LL/A"', '"A1865"') if text.count(lit) > 1]
        rep.check(not kept, "loader product strings appear at most once each (defaults only)",
                  "loader run.c still repeats product string literals: %s" % ", ".join(kept))

    # Memory window: the profile's default / hard limit / alignment / bootstrap pages against the loader
    # (kernel-0151) and the kernel's bootstrap table (kernel-0150).
    up = pathlib.Path(upstream_kernel) if upstream_kernel else None
    conv_c = up / "arch/arm64/boot/src/conventions.h" if up else None
    if conv_c is None or not conv_c.is_file():
        rep.skip("upstream kernel loader sources not present (pass --upstream-kernel DIR to check the memory window)")
    else:
        w = memory_window(doc)
        conv = conv_c.read_text(encoding="utf-8")
        win_c = (up / "arch/arm64/boot/src/window.c").read_text(encoding="utf-8")
        pay_c = (up / "arch/arm64/boot/src/payload.c").read_text(encoding="utf-8")
        m = re.search(r"(?m)^#define\s+MAX_MEM_SIZE\s+(0x[0-9A-Fa-f]+)ULL", conv)
        rep.check(m is not None and int(m.group(1), 16) == w["default"],
                  "loader MAX_MEM_SIZE %s equals the profile window default %#x (off keeps it)"
                  % (m.group(1) if m else "?", w["default"]),
                  "loader MAX_MEM_SIZE %s != profile window default %#x" % (m.group(1) if m else "?", w["default"]))
        m = re.search(r"(?m)^#define\s+MAX_MEM_SIZE_LIMIT\s+(0x[0-9A-Fa-f]+)ULL", conv)
        rep.check(m is not None and int(m.group(1), 16) == w["hard_limit"],
                  "loader MAX_MEM_SIZE_LIMIT %s equals the profile hard limit %#x"
                  % (m.group(1) if m else "?", w["hard_limit"]),
                  "loader MAX_MEM_SIZE_LIMIT %s != profile hard limit %#x" % (m.group(1) if m else "?", w["hard_limit"]))
        m = re.search(r"(?m)^#define\s+BASE_ALIGN\s+(0x[0-9A-Fa-f]+)ULL", conv)
        rep.check(m is not None and int(m.group(1), 16) == w["align"],
                  "loader BASE_ALIGN %s equals the profile window alignment %#x"
                  % (m.group(1) if m else "?", w["align"]),
                  "loader BASE_ALIGN %s != profile window alignment %#x" % (m.group(1) if m else "?", w["align"]))
        rep.check('str_eq(name, "memsize")' in pay_c and "MAX_MEM_SIZE_LIMIT" in pay_c and "BASE_ALIGN" in pay_c,
                  "loader payload.c parses the memsize entry (32 MiB aligned, clamped to MAX_MEM_SIZE_LIMIT)",
                  "loader payload.c lacks the memsize entry parsing (kernel-0151 patch not applied?)")
        rep.check("pi->max_mem != 0 ? pi->max_mem : MAX_MEM_SIZE" in win_c and "best_size > max_mem" in win_c,
                  "loader window.c takes min(largest free block, memsize cap) with MAX_MEM_SIZE as the default",
                  "loader window.c lacks the memsize window cap (kernel-0151 patch not applied?)")
        kp_path = up / "kernel/patches/0002-platform-arm64.patch"
        if kp_path.is_file():
            kp = kp_path.read_text(encoding="utf-8")
            m = re.search(r"(?m)^\+#define BOOTSTRAP_TABLE_SIZE \(ARM_PGBYTES \* (\d+)\)", kp)
            pages = int(m.group(1)) if m else 0
            need = bootstrap_pages_needed(w["hard_limit"])
            rep.check(pages == w["pages"] and pages >= need,
                      "bootstrap tables: %d pages of 4K (kernel-0150) cover the %#x hard limit (needs %d)"
                      % (pages, w["hard_limit"], need),
                      "bootstrap tables: patch says %d pages, profile says %s, hard limit %#x needs %d"
                      % (pages, w["pages"], w["hard_limit"], need))
            rep.check("ARM_PGBYTES * 20" not in kp,
                      "the old 20-page (8 GiB) bootstrap table is gone",
                      "the 20-page bootstrap table is still in 0002-platform-arm64.patch (kernel-0150 not applied?)")
        else:
            rep.skip("upstream kernel/patches/0002-platform-arm64.patch not present")


def identity_check(rep, doc, identity_path, product_id):
    pid = product_id or doc["active"]
    if pid not in doc["products"]:
        rep.bad("no product %r in the profile" % pid)
        return
    product = doc["products"][pid]
    try:
        data = pathlib.Path(identity_path).read_bytes()
        ident = parse_idnt(data)
    except (OSError, ProfileError) as exc:
        rep.bad("identity %s: %s" % (identity_path, exc))
        return
    model = idnt_string(ident["sections"]["root"], "model")
    rep.good("identity blob %s: platform %s, %dx%d@%d, root model %s (%d bytes)"
             % (identity_path, ident["platform"], ident["width"], ident["height"], ident["scale"],
                model if model else "?", len(data)))
    diffs = identity_matches(ident, product)
    if not diffs:
        rep.good("identity blob matches product %s (%s)" % (pid, product["apple_product"]["name"]))
        return
    rep.bad("identity blob does not match product %s (%s): %s" % (pid, product["apple_product"]["name"], "; ".join(diffs)))
    for other_id, other in doc["products"].items():
        if other_id != pid and not identity_matches(ident, other):
            rep.good("note: the blob matches product %s instead; select it with --product %s" % (other_id, other_id))


def run_check(args):
    rep = Report()
    try:
        doc = load_profile(args.profile)
    except ProfileError as exc:
        rep.bad(str(exc))
        print("product profile: 0 ok, %d failed" % rep.failed)
        return 1
    products = doc["products"]
    rep.good("profile %s: schema %d, active %s, target %s" % (pathlib.Path(args.profile).name, doc["schema"], doc["active"], doc["target"]))
    rep.check(doc["target"] == TARGET_ID, "target product is %s" % TARGET_ID, "target product is %r, expected %s" % (doc["target"], TARGET_ID))

    for pid, product in products.items():
        require_tunings = pid == doc["active"]
        probs = product_problems(pid, product, require_tunings=require_tunings)
        if require_tunings:
            rep.check(not probs, "active product %s is complete (identity, display, audio_tunings)" % pid,
                      "active product %s: %s" % (pid, "; ".join(probs)))
        else:
            # a product that is not active may still be waiting for fields; report them, do not fail
            if probs:
                rep.skip("product %s not complete yet: %s" % (pid, "; ".join(probs)))
            elif not product.get("audio_tunings"):
                rep.skip("product %s waits for audio_tunings (pending: %s)" % (pid, "; ".join(product.get("pending") or [])))
            else:
                rep.good("product %s is complete" % pid)
    probs = expected_problems(products[doc["target"]])
    rep.check(not probs, "target product %s matches the approved iPhone 17 Pro Max identity" % doc["target"],
              "target product identity drift: %s" % "; ".join(probs))

    dev = doc["device"]
    missing = []
    for layer, keys in (("board", ("name", "model_number", "description", "soc", "fb_base")),
                        ("soc", ("name", "platform", "description")),
                        ("gpu", ("marketing", "gen", "chip_id")),
                        ("panel", ("node", "width", "height", "fps")),
                        ("os", ("darwin", "ios", "build", "xnu", "arch", "root_device", "xnu_upstream_sha"))):
        for key in keys:
            if not dev.get(layer, {}).get(key):
                missing.append("device.%s.%s" % (layer, key))
    rep.check(not missing, "device layers board/SoC/GPU/panel/OS are filled in", "device layers missing: %s" % ", ".join(missing))

    mem = dev.get("memory") or {}
    w = memory_window(doc)
    mprobs = mem_window_problems(doc)
    if mprobs:
        rep.bad("device.memory window: %s" % "; ".join(mprobs))
    else:
        tiers_txt = ", ".join("%s=%#x (%d GiB)" % (k, v, v >> 30) for k, v in sorted(w["tiers"].items()))
        rep.good("device.memory window: default %#x (cap %d MiB, memSize %d MiB after the 1 MiB panic log; switch off) stays; tiers %s; hard limit %#x; %d bootstrap pages of 4K cover it"
                 % (w["default"], w["default"] >> 20, (w["default"] >> 20) - 1, tiers_txt, w["hard_limit"], w["pages"]))
    ram = mem.get("ram_gb")
    if ram is None:
        rep.skip("device.memory.ram_gb is PENDING_DEVICE_TEST (12 or 16 GB): default window stays %d MiB until D-01 physical SKU confirmation"
                 % ((w["default"] or 0) >> 20))
    elif type(ram) is not int:
        rep.bad("device.memory.ram_gb must be 12, 16 or null")
    else:
        rep.check(("%dgb" % ram) in w["tiers"], "device.memory.ram_gb %s has a window tier" % ram,
                  "device.memory.ram_gb %r has no %dgb window tier" % (ram, ram))

    for pid in (doc["active"], doc["target"]):
        dis = products[pid].get("apple_product", {}).get("display") or {}
        differ = (dis.get("width"), dis.get("height")) != (dev["panel"]["width"], dev["panel"]["height"])
        rep.check(differ, "L1 %s screen %sx%s is kept apart from the real L5 panel %dx%d"
                  % (pid, dis.get("width"), dis.get("height"), dev["panel"]["width"], dev["panel"]["height"]),
                  "L1 %s display %sx%s equals the L5 panel size; the logical identity and the real panel are separate layers"
                  % (pid, dis.get("width"), dis.get("height")))

    if not args.no_repo and not rep.failed:
        repo_checks(rep, doc)
        header_checks(rep, doc)
        hardcode_checks(rep, doc, args.upstream_kernel)
    if args.identity:
        identity_check(rep, doc, args.identity, args.product)
    elif args.product and args.product not in doc["products"]:
        rep.bad("no product %r in the profile" % args.product)

    print("product profile: %d ok, %d failed" % (rep.ok, rep.failed))
    return 0 if rep.failed == 0 else 1


# ---------------------------------------------------------------------------------------------------------
# other commands

def run_show(doc):
    for pid in (doc["active"], doc["target"]):
        p = doc["products"][pid]
        ap = p["apple_product"]
        dis = ap["display"]
        print("product %s%s: %s (%s), platform %s, hardware target %s, board config %s, CPID %s, BDID %s, screen %dx%d@%d, tunings %s"
              % (pid, " [active]" if pid == doc["active"] else "", ap["name"], ap["model"], ap["soc_platform"],
                 ap["hardware_target"], ap["board_config"], ap["cpid"], ap["bdid"], dis["width"], dis["height"],
                 dis["scale"], json.dumps(p["audio_tunings"]) if p["audio_tunings"] else "pending"))
    dev = doc["device"]
    print("device: board %s (%s, %s) soc %s/%s gpu %s (%s) panel %dx%d@%d os Darwin %d / iOS %s (%s) XNU %s %s root %s"
          % (dev["board"]["name"], dev["board"]["model_number"], dev["board"]["description"], dev["soc"]["name"],
             dev["soc"]["platform"], dev["gpu"]["marketing"], dev["gpu"]["gen"], dev["panel"]["width"], dev["panel"]["height"],
             dev["panel"]["fps"], dev["os"]["darwin"], dev["os"]["ios"], dev["os"]["build"], dev["os"]["xnu"],
             dev["os"]["arch"], dev["os"]["root_device"]))
    w = memory_window(doc)
    tiers = ", ".join("%s=%#x (%d GiB)" % (k, v, v >> 30) for k, v in sorted(w["tiers"].items()))
    print("memory: ram_gb %s, window default %#x (cap %d MiB = memSize %d MiB, off), tiers %s, hard limit %#x (%d GiB), align %#x, bootstrap %s pages of 4K"
          % ((dev.get("memory") or {}).get("ram_gb") or "pending", w["default"], w["default"] >> 20, (w["default"] >> 20) - 1,
             tiers, w["hard_limit"], w["hard_limit"] >> 30, w["align"], w["pages"]))
    return 0


def run_mem_window(doc, tier):
    """Print the payload memsize value for TIER, or nothing for off/default; 1 with the reason when rejected."""
    try:
        v = resolve_mem_window(doc, tier)
    except ValueError as exc:
        print("mem-window: %s" % exc, file=sys.stderr)
        return 1
    probs = validate_mem_window_value(doc, v)
    if probs:
        print("mem-window: %s: %s" % (tier, "; ".join(probs)), file=sys.stderr)
        return 1
    if v is not None:
        print("0x%X" % v)
    return 0


def run_gen(doc):
    pid = doc["active"]
    probs = product_problems(pid, doc["products"][pid], require_tunings=True)
    if probs:
        print("cannot generate the header: active product %s is incomplete: %s" % (pid, "; ".join(probs)), file=sys.stderr)
        return 1
    text = render_header(doc)
    old = HEADER.read_text(encoding="utf-8") if HEADER.is_file() else None
    if old != text:
        HEADER.write_text(text, encoding="utf-8", newline="\n")
        print("wrote %s (active product %s)" % (HEADER, pid))
    else:
        print("%s already matches the active product %s" % (HEADER, pid))
    return 0


def run_loader_args(doc):
    pid = doc["active"]
    ls = (doc["products"][pid].get("apple_product") or {}).get("loader_strings") or {}
    pairs = (("product_model_number", ls.get("model_number")),
             ("product_region", ls.get("region_info")),
             ("product_regulatory", ls.get("regulatory_model_number")))
    out = []
    for key, value in pairs:
        if value is None:
            continue
        if not isinstance(value, str) or not LOADER_VALUE_RE.fullmatch(value):
            print("loader_strings value for %s is not boot-arg safe: %r" % (key, value), file=sys.stderr)
            return 1
        out.append("%s=%s" % (key, value))
    if out:
        print(" ".join(out))
    return 0


# ---------------------------------------------------------------------------------------------------------
# selftest

def make_idnt(platform, width, height, scale, root_model="iPhone18,2", product_name="iPhone 17 Pro Max", board="V54AP"):
    def prop(name, value):
        nb = name.encode("ascii")
        vb = value.encode("ascii") + b"\0"
        pad = (-len(vb)) % 4
        return nb.ljust(32, b"\0") + struct.pack("<I", len(vb)) + vb + b"\0" * pad
    sections = [[prop("model", root_model), prop("compatible", board)], [prop("product-name", product_name)], [prop("x", "y")], [prop("a", "b")]]
    counts = [len(s) for s in sections]
    body = b"".join(p for s in sections for p in s)
    size = 72 + len(body)
    head = (IDNT_MAGIC + struct.pack("<III", 1, size, 0))[:12]
    return head + platform.encode("ascii").ljust(32, b"\0") + struct.pack("<III", width, height, scale) \
        + b"".join(struct.pack("<I", c) for c in counts) + body


def run_selftest():
    rep = Report()
    doc = load_profile(PROFILE)

    blob = make_idnt("t8150", 1320, 2868, 3)
    ident = parse_idnt(blob)
    rep.check((ident["platform"], ident["width"], ident["height"], ident["scale"]) == ("t8150", 1320, 2868, 3),
              "selftest: IDNT header fields parse")
    rep.check(not identity_matches(ident, doc["products"]["iphone17promax"]),
              "selftest: an iPhone 17 Pro Max shaped blob matches the target product")
    rep.check(bool(identity_matches(ident, doc["products"]["iphone16pro"])),
              "selftest: the same blob does not match the historical product")
    base_blob = make_idnt("t8140", 1206, 2622, 3, root_model="iPhone17,1", product_name="iPhone 16 Pro", board="D93AP")
    rep.check(not identity_matches(parse_idnt(base_blob), doc["products"]["iphone16pro"]),
              "selftest: an iPhone 16 Pro shaped blob matches the historical product")
    v57 = make_idnt("t8150", 1206, 2622, 3, "iPhone18,3", "iPhone 17", "V57AP")
    rep.check(not identity_matches(parse_idnt(v57), doc["products"]["iphone17"]),
              "selftest: V57 matches H-172 even though D93 has the same screen dimensions")
    for label, data in (("missing model", blob.replace(b"model", b"other")),
                        ("wrong board", blob.replace(b"V54AP", b"V57AP"))):
        rep.check(bool(identity_matches(parse_idnt(data), doc["products"][TARGET_ID])),
                  "selftest: rejected " + label)
    for label, bad in (("duplicate", blob.replace(b"compatible", b"model".ljust(10, b"\0"))),
                       ("oversize", make_idnt("t8150", 1320, 2868, 3, product_name="a" * 32768)),
                       ("magic", b"XNT" + blob[3:]), ("version", blob[:4] + struct.pack("<I", 2) + blob[8:]),
                       ("size", blob[:8] + struct.pack("<I", len(blob) + 4) + blob[12:]),
                       ("trailing", blob + b"\0\0\0\0"), ("short", blob[:60])):
        try:
            parse_idnt(bad)
            rep.bad("selftest: malformed IDNT (%s) was accepted" % label)
        except ProfileError:
            rep.good("selftest: malformed IDNT (%s) is rejected" % label)

    rep.check(strip_c_comments('a "AID8023"; // "V57"\n/* "v57" */ b') == 'a "AID8023"; \n b',
              "selftest: comment stripper keeps string literals and drops comments")
    rep.check('"1206"' not in strip_c_strings(strip_c_comments('int w = 1206; char *s = "1206x2622"; // 1206')),
              "selftest: number search ignores strings and comments")

    h1, h2 = render_header(doc), render_header(load_profile(PROFILE))
    rep.check(h1 == h2 and h1.startswith("/* Generated by scripts/product_profile.py") and h1.endswith("#endif /* HAKIOS_PRODUCT_PROFILE_H */\n"),
              "selftest: header rendering is deterministic")
    rep.check(not product_problems(doc["active"], doc["products"][doc["active"]], require_tunings=True),
              "selftest: the active product is complete")
    rep.check(bool(product_problems("x", {"apple_product": {"name": "n", "model": "m", "soc_platform": "p",
                                                              "hardware_target": "h", "display": {"width": 1, "height": 1, "scale": 3}},
                                    "audio_tunings": None}, require_tunings=True)),
              "selftest: an active product without audio_tunings is refused")

    w = memory_window(doc)
    rep.check(not mem_window_problems(doc) and w["default"] == 0x1F0000000 and w["hard_limit"] == 0x480000000
              and w["tiers"] == {"12gb": 0x2C0000000, "16gb": 0x3C0000000} and w["pages"] == 40,
              "selftest: memory window default 7.75 GiB (0x1F0000000), tiers 12gb 11 GiB / 16gb 15 GiB, hard limit 18 GiB, 40 pages")
    rep.check(resolve_mem_window(doc, "off") is None and resolve_mem_window(doc, "default") is None
              and resolve_mem_window(doc, "12gb") == 0x2C0000000 and resolve_mem_window(doc, "16gb") == 0x3C0000000
              and resolve_mem_window(doc, "0x200000000") == 0x200000000,
              "selftest: mem-window resolves off/default (nothing), 12gb, 16gb and 0xHEX")
    rep.check(bootstrap_pages_needed(0x1F0000000) == 18 and bootstrap_pages_needed(0x3C0000000) == 32
              and bootstrap_pages_needed(0x480000000) == 38,
              "selftest: bootstrap pages 18 (7.75 GiB), 32 (15 GiB), 38 (18 GiB) fit the 20-page default and 40-page switch")
    for label, bad in (("unaligned 0x2C0000001", 0x2C0000001), ("above the hard limit", 0x500000000), ("zero", 0)):
        rep.check(bool(validate_mem_window_value(doc, bad)), "selftest: memory window rejects a value that is %s" % label)
    try:
        resolve_mem_window(doc, "bogus")
        rep.bad("selftest: an unknown memory window tier was accepted")
    except ValueError:
        rep.good("selftest: an unknown memory window tier is rejected")
    for label, key, bad in (("a tier above its RAM class", "12gb", "0x340000000"),
                            ("a tier above the hard limit", "16gb", "0x500000000"),
                            ("an unaligned tier", "12gb", "0x2C0000001")):
        d2 = json.loads(json.dumps(doc))
        d2["device"]["memory"]["window"]["tiers"][key] = bad
        rep.check(bool(mem_window_problems(d2)), "selftest: memory window rejects %s" % label)
    d2 = json.loads(json.dumps(doc))
    d2["device"]["memory"]["window"]["tiers"]["16gb"] = "0x400000000"
    rep.check(not mem_window_problems(d2), "selftest: a tier of exactly the RAM class (16 GiB on 16 GB) is allowed")
    print("product profile selftest: %d ok, %d failed" % (rep.ok, rep.failed))
    return 0 if rep.failed == 0 else 1


def target_preflight(doc, identity, volume, acoustic, legacy, timing):
    """Check local evidence only. Names must be supplied, never inferred from another product."""
    product = doc["products"][TARGET_ID]
    tunings = dict(acoustic_dir=acoustic, legacy_dir_upper=legacy, legacy_dir_lower=legacy.lower(),
                   event_timing_profile=timing)
    problems = expected_problems(product) + product_problems(
        TARGET_ID, dict(product, audio_tunings=tunings), require_tunings=True)
    if problems or legacy != legacy.upper() or not TUNINGS_NAME_RE.fullmatch(acoustic) or not TUNINGS_NAME_RE.fullmatch(legacy):
        raise ProfileError("invalid target profile or tuning names")
    ident = parse_idnt(identity.read_bytes())
    if identity_matches(ident, product) or idnt_string(ident["sections"]["root"], "model") != TARGET_EXPECT["model"]:
        raise ProfileError("target IDNT must match platform, screen and root model")
    root = volume.resolve(strict=True)

    def entry(parent, name):
        path = parent / name
        if name not in {p.name for p in parent.iterdir()} or not path.resolve(strict=True).is_relative_to(root):
            raise ProfileError("missing, wrong case or outside volume: " + name)
        return path

    for name in (acoustic, legacy):
        folder = entry(root / "Library/Audio/Tunings", name)
        if not folder.is_dir() or not any(folder.iterdir()):
            raise ProfileError("empty or invalid tuning directory: " + name)
    timing_path = entry(root / "System/Library/EventTimingProfiles", timing)
    if not timing_path.is_file() or not timing_path.stat().st_size:
        raise ProfileError("empty or invalid timing profile")
    return tunings


def main(argv=None):
    ap = argparse.ArgumentParser(description="Layered product profile for haotian-hakios (six layers).")
    sub = ap.add_subparsers(dest="cmd", required=True)

    sub.add_parser("show", help="print the active/target products and the device layers")
    pack = sub.add_parser("verify-pack", help="validate the local active or pinned historical kit identity")
    pack.add_argument("identity", type=pathlib.Path)
    sub.add_parser("gen", help="rewrite tools/hakios_product_profile.h from the active product")
    sub.add_parser("loader-args", help="print the active product's loader product boot-args (empty when unset)")
    mw = sub.add_parser("mem-window", help="print the payload memsize value for a memory window tier (off/default prints nothing)")
    mw.add_argument("tier", help="off|default, a tier name from device.memory.window.tiers, or 0xHEX")
    sub.add_parser("selftest", help="pure-function tests")

    target = sub.add_parser("preflight-target", help="check IDNT and exact tuning names without activation")
    target.add_argument("--identity", type=pathlib.Path, required=True)
    target.add_argument("--volume", type=pathlib.Path, required=True, help="mounted target volume root")
    target.add_argument("--acoustic", required=True)
    target.add_argument("--legacy", required=True, help="uppercase directory name")
    target.add_argument("--timing", required=True, help="EventTimingProfiles plist filename")

    c = sub.add_parser("check", help="consistency check")
    c.add_argument("--profile", default=str(PROFILE))
    c.add_argument("--identity", default=None, help="local IDNT blob made from the product's own IPSW")
    c.add_argument("--product", default=None, help="product id the identity blob must match (default: active)")
    c.add_argument("--upstream-kernel", default=None, help="pinned upstream kernel checkout (checks the loader patch)")
    c.add_argument("--no-repo", action="store_true", help="skip the checks against repository files")

    args = ap.parse_args(argv)
    if args.cmd == "selftest":
        return run_selftest()
    if args.cmd == "check":
        return run_check(args)
    try:
        doc = load_profile(PROFILE)
    except ProfileError as exc:
        print("product profile: %s" % exc, file=sys.stderr)
        return 1
    if args.cmd == "verify-pack":
        try:
            data = args.identity.read_bytes()
            ident = parse_idnt(data)
            active = doc["products"][doc["active"]]
            errors = identity_matches(ident, active)
            if errors and doc["active"] == "iphone17":
                # The historical P8 kit already pins this exact D93 IDNT in assemble.py.
                import hashlib
                old = doc["products"]["iphone16pro"]
                if (hashlib.sha256(data).hexdigest() == "52b8a19b5910b7f5632eb6cdf4adc294a5baba57e196288c5506cf4e93c920e4"
                        and old["audio_tunings"] == active["audio_tunings"]
                        and all(old["apple_product"][k] == active["apple_product"][k] for k in ("display", "loader_strings"))):
                    errors = identity_matches(ident, old)
            if errors:
                raise ProfileError("; ".join(errors))
        except (OSError, ProfileError) as exc:
            print("pack identity: %s" % exc, file=sys.stderr)
            return 1
        return 0
    if args.cmd == "preflight-target":
        try:
            result = target_preflight(doc, args.identity, args.volume, args.acoustic, args.legacy, args.timing)
        except (ProfileError, OSError, RuntimeError) as exc:
            print("target preflight failed: %s" % exc, file=sys.stderr)
            return 1
        print("IDNT fields and local paths matched. Provenance and device operation unverified. No changes made.")
        print(json.dumps(result, sort_keys=True))
        return 0
    if args.cmd == "show":
        return run_show(doc)
    if args.cmd == "gen":
        return run_gen(doc)
    if args.cmd == "loader-args":
        return run_loader_args(doc)
    if args.cmd == "mem-window":
        return run_mem_window(doc, args.tier)
    return 2


if __name__ == "__main__":
    sys.exit(main())
