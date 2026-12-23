#!/usr/bin/env python3
"""Record and decode synthetic stereo through a built OBS++ app, without starting its UI.

Run with Python 3, NumPy, FFmpeg and Xcode: test-eight-tracks.py BUILD_DIR EMPTY_OUTPUT_DIR.
Use a disposable output folder. The test never opens the user's OBS profile or microphones.
"""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess

import numpy as np

from obs_dependencies import dependency

ROOT = Path(__file__).resolve().parents[2]


def verify_audio(path: Path, mask: int) -> None:
    streams = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_streams", "-of", "json", path,
    ]))["streams"]
    assert len([stream for stream in streams if stream["codec_type"] == "video"]) == 1
    tracks = [stream for stream in streams if stream["codec_type"] == "audio"]
    selected = [index for index in range(8) if mask & (1 << index)]
    assert len(tracks) == len(selected), tracks
    frequencies = np.array([300 + 200 * i + 75 * ch for i in range(8) for ch in range(2)])
    for stream, index in zip(tracks, selected):
        assert stream["codec_name"] == "aac" and stream["sample_rate"] == "48000"
        assert stream["channels"] == 2 and stream["channel_layout"] == "stereo"
        assert stream["tags"]["title"] == f"Stereo {index + 1}", stream["tags"]
        raw = subprocess.check_output([
            "ffmpeg", "-v", "error", "-xerror", "-i", path, "-map", f"0:{stream['index']}",
            "-f", "f32le", "-",
        ])
        samples = np.frombuffer(raw, dtype="<f4").reshape(-1, 2)
        assert len(samples) >= 96000 and np.isfinite(samples).all()
        # One whole second, excluding the AAC priming and the stop boundary.
        start = (len(samples) - 48000) // 2
        spectrum = np.abs(np.fft.rfft(samples[start:start + 48000] * np.hanning(48000)[:, None], axis=0))
        peaks = spectrum.argmax(axis=0)
        for ch in range(2):
            expected = index * 2 + ch
            peak = spectrum[frequencies[expected], ch]
            assert peaks[ch] == frequencies[expected] and peak > 500, (index, ch, peaks, peak)
            other = np.delete(spectrum[frequencies, ch], expected)
            assert max(other) < peak * 0.01, (index, ch, other, peak)
        print(f"PASS: {path.name}, track {index + 1}, stereo AAC, L/R {peaks.tolist()} Hz, other tones below -40 dB")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--app", type=Path, help="Use a staged bundle from the same build.")
    args = parser.parse_args()
    build = args.build.resolve()
    contents = (args.app or build / "frontend/RelWithDebInfo/OBS++.app").resolve() / "Contents"
    frameworks = contents / "Frameworks"
    deps = dependency("prebuilt")
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=False)
    (out / "MacOS").mkdir()
    (out / "Frameworks").symlink_to(frameworks, target_is_directory=True)
    binary = out / "MacOS/record"
    shutil.copy2(contents / "MacOS/obs-ffmpeg-mux", binary.parent / "obs-ffmpeg-mux")
    subprocess.run([
        "xcrun", "clang++", "-std=c++17", "-I", ROOT / "libobs", "-I", build / "config",
        "-I", deps / "include", Path(__file__).with_name("eight-track-recording.mm"),
        "-F", frameworks, "-framework", "libobs", "-framework", "Foundation",
        f"-Wl,-rpath,{frameworks}", "-o", binary,
    ], check=True)
    for mask in (255, 63, 127, 192, 128):
        path = out / f"mix-{mask}.mkv"
        subprocess.run([binary, contents, path, str(mask)], cwd=out, check=True, timeout=180,
                       env={**os.environ, "HOME": str(out)})
        verify_audio(path, mask)


if __name__ == "__main__":
    main()
