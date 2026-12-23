#!/usr/bin/env python3
"""Check OBS 33's exact core module manifest and signed CEF helper identities before replacement."""

import argparse
import plistlib
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def check_modules(manifest, plugins):
    expected = set(re.findall(r'^\s*"([^"]+)",?$', manifest, re.MULTILINE))
    count = int(re.search(r'obs_core_modules_count = (\d+);', manifest)[1])
    assert count and len(expected) == count, "unexpected core module manifest"
    present = {path.stem for path in plugins.glob("*.plugin")}
    assert expected == present, (expected - present, present - expected)
    for name in expected:
        contents = plugins / f"{name}.plugin/Contents"
        assert (contents / "MacOS" / name).is_file(), name
        assert read_plist(contents / "Info.plist")["CFBundleExecutable"] == name
    print(f"PASS: all {count} core modules match the generated build manifest")


def check_helpers(contents):
    info = read_plist(contents / "Info.plist")
    helpers = contents / "Frameworks"
    name = info["CFBundleExecutable"]
    assert name == "OBS++"
    suffixes = ("", "GPU", "Plugin", "Renderer")
    assert len(list(helpers.glob("* Helper*.app"))) == len(suffixes)
    for role in suffixes:
        exe = f"{name} Helper" + (f" ({role})" if role else "")
        suffix = f".{role.lower()}" if role else ""
        app = helpers / f"{exe}.app"
        helper = read_plist(app / "Contents/Info.plist")
        assert (app / "Contents/MacOS" / exe).is_file()
        assert helper["CFBundleExecutable"] == helper["CFBundleDisplayName"] == exe
        assert helper["CFBundleIdentifier"] == info["CFBundleIdentifier"] + ".helper" + suffix
        for key in ("CFBundleShortVersionString", "CFBundleVersion"):
            assert helper[key] == info[key]
        assert helper["LSUIElement"] and helper["LSEnvironment"]["MallocNanoZone"] == "0"
        expected = ROOT / f"plugins/obs-browser/cmake/macos/entitlements-helper{suffix}.plist"
        signed = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app],
                                         stderr=subprocess.DEVNULL)
        assert plistlib.loads(signed) == read_plist(expected), exe
    print("PASS: four Chromium executables, names, IDs, versions, background flags and entitlements")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    contents = args.app / "Contents"
    check_modules((args.build / "libobs/obs-core-modules.c").read_text(), contents / "PlugIns")
    check_helpers(contents)
