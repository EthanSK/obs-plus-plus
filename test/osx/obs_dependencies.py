"""Resolve the current macOS preset even when a checkout caches several OBS releases."""

import json
from pathlib import Path
import sys


def dependency(name: str) -> Path:
    root = Path(__file__).resolve().parents[2]
    presets = json.loads((root / "CMakePresets.json").read_text())["configurePresets"]
    preset = next(p for p in presets if p["name"] == "dependencies")
    pins = preset["vendor"]["obsproject.com/obs-studio"]["dependencies"]
    stem = {"qt6": "obs-deps-qt6", "prebuilt": "obs-deps"}[name]
    path = root / ".deps" / f"{stem}-{pins[name]['version']}-universal"
    if not path.is_dir():
        raise FileNotFoundError(path)
    return path


if __name__ == "__main__":
    print(dependency(sys.argv[1]))
