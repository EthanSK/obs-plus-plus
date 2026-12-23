#!/bin/bash
# Compile the production undo stack with the two designer actions and isolated Qt/libobs scenes.
set -euo pipefail
ulimit -c 0
test_dir="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$test_dir/../.." && pwd)"
build="${1:?Usage: run-canvas-undo-tests.sh BUILD_DIR TEMP_OUTPUT_DIR [APP]}"
out="${2:?Provide a disposable output directory}"
frameworks="${3:-$build/frontend/RelWithDebInfo/OBS++.app}/Contents/Frameworks"
qt=$(python3 "$test_dir/obs_dependencies.py" qt6)
deps=$(python3 "$test_dir/obs_dependencies.py" prebuilt)
src="$root/frontend/utility"
mkdir -p "$out"
cat > "$out/ui_OBSBasic.h" <<'EOF'
#pragma once
#include <QAction>
#include <memory>
namespace Ui {
struct OBSBasic {
	QAction *actionMainUndo;
	QAction *actionMainRedo;
};
}
EOF
cat > "$out/OBSApp.hpp" <<'EOF'
inline QString QTStr(const char *key) { return QString::fromUtf8(key) + " %1"; }
EOF
"$qt/libexec/moc" "$src/undo_stack.hpp" -o "$out/moc_undo_stack.cpp"
xcrun clang++ -std=c++20 -mmacosx-version-min=13.0 -I"$out" -I"$src" -I"$root/libobs" \
    -I"$build/config" -isystem "$deps/include" -F"$qt/lib" -F"$frameworks" \
    -I"$qt/lib/QtWidgets.framework/Headers" -I"$qt/lib/QtGui.framework/Headers" -I"$qt/lib/QtCore.framework/Headers" \
    -framework QtWidgets -framework QtGui -framework QtCore -framework libobs \
    -Wl,-rpath,"$frameworks" -Wl,-rpath,"$qt/lib" "$src/undo_stack.cpp" "$test_dir/test-canvas-undo.cpp" -o "$out/check"
QT_QPA_PLATFORM=offscreen QT_QPA_PLATFORM_PLUGIN_PATH="$qt/plugins/platforms" "$out/check" "$frameworks"
