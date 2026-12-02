# Publishing

- After each completed OBS++ repository change, commit it and push it to Ethan's GitHub fork before finishing unless Ethan explicitly says not to publish it.
- Push only to the `origin` remote (`EthanSK/obs-plus-plus`). Never push directly to the upstream OBS repository.
- Treat a completed change as unfinished until the working tree is clean and the pushed branch contains the local commit.
- If committing or publishing is blocked, preserve the local change and report the exact blocker instead of silently leaving it only on this Mac.

# Local app replacement on Ethan's Mac

- Before replacing the installed OBS++ bundle, follow the canonical [local installation workflow](/Users/ethansarif-kattan/.codex/skills/development-workflow/references/local-installation.md) and [temporary staging rule](/Users/ethansarif-kattan/.codex/skills/development-workflow/references/macos-app-artifacts.md#temporary-staging-for-installed-apps), including for one-off installation commands. Keep build and signing details in [SETUP.md](SETUP.md).
- Preserve profiles, scenes, window placement and live outputs. Do not quit or replace OBS++ while recording, streaming, the replay buffer or the virtual camera is active. Leave the standard Sparkle updater unchanged.
