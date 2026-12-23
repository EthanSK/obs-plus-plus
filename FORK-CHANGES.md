# Changes from OBS Studio

The fork is based on [OBS Studio 33.0.3](https://github.com/obsproject/obs-studio/releases/tag/33.0.3)
(`f2aa9ce69`). The local changes were replayed on that tag. The previously published
history remains reachable as a merge parent so the original links below still work.

The 33 upgrade keeps the eight-track mixer and translates older Monitor Only
sources to monitoring with no output tracks. Older controllers can restore the
suspended assignments through the three-state switch. Editing the tracks in
OBS 33 supersedes that saved selection. Preview navigation and transform undo
share the new snapping behaviour, with a complete copy of each drag's guides
passed to the renderer. The Metal autorelease fix is now part of upstream.

| Change | What it fixes | Commit |
| --- | --- | --- |
| Missing capture targets | Marks missing displays/windows as failed, refreshes the source properties and target list, and keeps restart available when another attempt is needed. | [e5e78f1e8](https://github.com/EthanSK/obs-plus-plus/commit/e5e78f1e8) |
| Reconnected displays | Resolves the saved display UUID again before retrying because macOS can assign a different display ID. | [b9ca46b5b](https://github.com/EthanSK/obs-plus-plus/commit/b9ca46b5b) |
| Camera reconnect error reporting | Initializes the error value and logs through a literal format string, including when the camera fails without returning an NSError. | [8af6c7785](https://github.com/EthanSK/obs-plus-plus/commit/8af6c7785) |
| Multiple stream status | Includes active/reconnecting Aitum network outputs alongside the built-in stream, with per-output tooltip values and the highest congestion for the status indicator. Aitum recordings are excluded. | [3022d4b9d](https://github.com/EthanSK/obs-plus-plus/commit/3022d4b9d) |
| OBS++ macOS naming | Names the app, executable and CEF helpers consistently so Chromium can find its helper processes. | [efb932ee7](https://github.com/EthanSK/obs-plus-plus/commit/efb932ee7), [ed271cd4d](https://github.com/EthanSK/obs-plus-plus/commit/ed271cd4d) |

## Boundaries

Capture recovery uses OBS's native restart action after a source is marked failed;
it does not reset every source or guarantee a frozen device will recover. Aitum++
provides a convenient button for that action. Camera-service restart and the
OBScene restart shortcut belong to Aitum++, not this OBS core fork.

The multistream status is display-only: it does not start outputs, change
bitrate settings or route audio. CPU remains a whole-process measurement.

This documentation was checked against the source and installed setup on
8 September 2026. It is not a new crash reproduction, native rebuild or fresh
hardware recovery test; those actions would interrupt the active recording.

The 10 September audit found that the installed executable did **not** contain
the multiple-stream status patch, although the local build and fork did.
Treat the table as source history, not proof that every patch is installed;
compare the exact built and installed executables before claiming runtime fixes.

## Saved-recording Finder link

On macOS, clicking the bottom-bar recording-saved message reveals that exact
file selected in Finder. The tooltip is `Show in Finder` followed by the full
path. This covers successful recording stops and file splits, retains the
ten-second message lifetime, and does not change recording destinations or
open a video player. The release build and isolated Finder interaction passed
on 14 September 2026; installation in the live OBS++ app remains deferred while
recording is active.
