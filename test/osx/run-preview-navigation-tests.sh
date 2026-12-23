#!/bin/bash
set -euo pipefail
ulimit -c 0
root="$(cd "$(dirname "$0")/../.." && pwd)"
qt=$(python3 "$root/test/osx/obs_dependencies.py" qt6)
out="${1:?Usage: run-preview-navigation-tests.sh TEMP_OUTPUT_DIR [APP]}"
frameworks="${2:-}/Contents/Frameworks"
if [[ -z "${2:-}" ]]; then frameworks="$qt/lib"; fi
mkdir -p "$out"
xcrun clang++ -std=c++20 -mmacosx-version-min=13.0 -I"$root/frontend/widgets" -F"$qt/lib" \
    -I"$qt/lib/QtWidgets.framework/Headers" -I"$qt/lib/QtGui.framework/Headers" -I"$qt/lib/QtCore.framework/Headers" \
    -framework QtWidgets -framework QtGui -framework QtCore -Wl,-rpath,"$frameworks" \
    "$root/test/osx/test-preview-navigation.cpp" -o "$out/check"
for scale in 1 2; do
    QT_QPA_PLATFORM=offscreen QT_QPA_PLATFORM_PLUGIN_PATH="$qt/plugins/platforms" QT_SCALE_FACTOR="$scale" \
        "$out/check" "$scale"
done
