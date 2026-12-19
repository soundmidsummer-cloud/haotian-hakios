"""Fail closed on checkout or macOS toolchain drift. Run from the device repository."""
import argparse
import configparser
import os
import re
import subprocess
from pathlib import Path


def output(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def require(label, actual, expected):
    print(f"{label}: {actual}", flush=True)
    if actual != expected:
        raise SystemExit(f"{label} mismatch: expected {expected}, found {actual}")


def check_sources():
    lock = configparser.ConfigParser(interpolation=None)
    lock.read("upstream.lock", encoding="utf-8")
    require("device HEAD", output("git", "rev-parse", "HEAD"), os.environ["GITHUB_SHA"])
    for section in ("kernel", "bootloader"):
        repo = os.environ[section.upper() + "_REPOSITORY"]
        sha = os.environ[section.upper() + "_SHA"]
        require(section + " repo", "https://github.com/" + repo + ".git", lock[section]["repo"])
        require(section + " pin", sha, lock[section]["sha"])
        require(section + " HEAD", output("git", "-C", "upstream/" + section, "rev-parse", "HEAD"), sha)


# Xcode / SDK / LLVM match the previous build recorded in docs/BUILD_INTEGRITY.md.
# Check resolved binaries, not just formula names. Bump only after reviewing a new image.
TOOLS = {
    "clang": "23.1.7", "ld.lld": "23.1.7", "llvm-objdump": "23.1.7",
    "python3": "3.12.16", "qemu-system-aarch64": "11.2.0",
    "gawk": "5.4.2", "autoconf": "2.73", "automake": "1.20", "xz": "5.8.5",
}


def check_tools():
    require("Xcode", output("xcodebuild", "-version"), "Xcode 16.4\nBuild version 16F6")
    require("iPhoneOS", output("xcrun", "--sdk", "iphoneos", "--show-sdk-version"), "18.5")
    print(output("xcrun", "--sdk", "iphoneos", "clang", "--version"))
    for tool, expected in TOOLS.items():
        banner = output(tool, "--version")
        first = re.search(r"\b\d+(?:\.\d+)+\b", banner)
        require(tool, first.group() if first else banner, expected)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("check", choices=("sources", "tools"))
    if parser.parse_args().check == "sources":
        check_sources()
    else:
        check_tools()
