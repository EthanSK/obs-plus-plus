#!/bin/bash
set -euo pipefail
qt="${1:?Supply a Qt prefix}"
out="${2:?Supply a task-owned output directory}"
xcrun clang++ -std=c++17 -mmacosx-version-min=13.0 -F"$qt/lib" -I"$qt/lib/QtCore.framework/Headers" -framework QtCore \
	"$(dirname "$0")/test-stats-disk-space.cpp" -Wl,-rpath,"${3:-$qt/lib}" -o "$out/test-stats-disk-space"
"$out/test-stats-disk-space"
