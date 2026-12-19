#!/bin/bash
set -euo pipefail
qt="${1:?Usage: bash run-qt-tray-test.sh QT_PREFIX OUTPUT_DIR [CONTENTS_DIR]}"
out="${2:?Supply a task-owned output directory}"
frameworks="${3:+$3/Frameworks}"
plugins="${3:+$3/PlugIns}"
frameworks="${frameworks:-$qt/lib}"
plugins="${plugins:-$qt/plugins}"
cocoa="$plugins/platforms/libqcocoa.dylib"
test -f "$cocoa"
includes=()
for module in QtCore QtGui; do
	headers="$qt/lib/$module.framework/Headers/6.11.1"
	includes+=("-I$headers/.." "-I$headers" "-I$headers/$module")
done
xcrun clang++ -std=c++17 -fobjc-arc -mmacosx-version-min=13.0 -F"$qt/lib" "${includes[@]}" \
	"$(dirname "$0")/test-qt-tray-event.mm" -framework QtCore -framework QtGui -framework AppKit \
	-Wl,-rpath,"$frameworks" -o "$out/test-qt-tray-event"
QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM=1 QT_QPA_PLATFORM=cocoa QT_PLUGIN_PATH="$plugins" QT_QPA_PLATFORM_PLUGIN_PATH="$plugins/platforms" \
	"$out/test-qt-tray-event" "$cocoa"
