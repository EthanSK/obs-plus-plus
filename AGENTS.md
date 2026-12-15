# Publishing

- After each completed OBS++ repository change, commit it and push it to Ethan's GitHub fork before finishing unless Ethan explicitly says not to publish it.
- Push only to the `origin` remote (`EthanSK/obs-plus-plus`). Never push directly to the upstream OBS repository.
- Treat a completed change as unfinished until the working tree is clean and the pushed branch contains the local commit.
- If committing or publishing is blocked, preserve the local change and report the exact blocker instead of silently leaving it only on this Mac.

# Local app replacement on Ethan's Mac

- Before replacing the installed OBS++ bundle, follow the canonical [local installation workflow](/Users/ethansarif-kattan/.codex/skills/development-workflow/references/local-installation.md) and [temporary staging rule](/Users/ethansarif-kattan/.codex/skills/development-workflow/references/macos-app-artifacts.md#temporary-staging-for-installed-apps), including for one-off installation commands. Keep build and signing details in [SETUP.md](SETUP.md).
- Preserve profiles, scenes, audio routing and window placement. Leave the standard Sparkle updater unchanged.

## Recording-only restarts when docked

- When Ethan is docking or docked and OBS++ is only recording, you can end the recording, restart OBS++ for a needed update or repair and resume recording without asking him. Docking alone is not a reason to restart. User-requested — 2026-12-15.
- Check all outputs immediately before stopping the recording. Never interrupt a stream (including separate plugin outputs), replay buffer or virtual camera. If output state is uncertain or the Mac is undocked, leave the recording running.
- Have the update or repair ready first. Stop recording normally, wait for the file to finish saving and confirm all outputs are idle before quitting or replacing OBS++. Preserve the finished file.
- Only resume a recording you stopped for this restart. Respect any later stop from Ethan. After reopening, promptly resume in a new file, preserving any pause. Verify the recording state and, when running, that the new file is growing. If the update fails, restore recording on the working build. Report any gap or failure to resume.
