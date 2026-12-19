#!/bin/bash
set -euo pipefail
source_dir="$(cd "$(dirname "$0")/../.." && pwd)"

# Backport Qt's color-space and macOS status-menu fixes to the version shipped with OBS++.
qt_prefix="${1:?Usage: bash cmake/macos/build-qt-colorspace-fix.sh QT_6_11_1_PREFIX WORK_DIR.noindex}"
work_dir="${2:?Supply a task-owned .noindex scratch directory}"
[[ "$work_dir" = /* && "$work_dir" == *'.noindex'* ]]
test -f "$qt_prefix/lib/cmake/Qt6/Qt6Config.cmake"
grep -q 'QT_VERSION_STR "6.11.1"' "$qt_prefix/lib/QtCore.framework/Headers/qconfig.h"
mkdir -p "$work_dir"
qt_prefix="$(cd "$qt_prefix" && pwd)"
work_dir="$(cd "$work_dir" && pwd)"
cd "$work_dir"

download() {
	local url="$1" filename="$2" checksum="$3"
	if [[ ! -f "$filename" ]]; then curl --fail --location --retry 2 "$url" -o "$filename"; fi
	printf '%s  %s\n' "$checksum" "$filename" | shasum -a 256 --check
}

download 'https://github.com/qt/qtbase/archive/refs/tags/v6.11.1.tar.gz' qtbase-6.11.1.tar.gz \
	e20852bd45cdef5da5175f3634e285e03e2be7ca437f3d2b7e1a2af7321bca7a
download 'https://github.com/qt/qtbase/commit/08e464f8559719662c5b2207d1d4c84c251eca07.patch' QTBUG-147602.patch \
	9d9a71b733f9105feb2c710c3c8cf73de96cf5ea685de15a2a125006e5c576b8
download 'https://github.com/qt/qtbase/commit/23289c1be0cb1d5c371e5cdbff282f6c3185223d.patch' cocoa-mouse-event.patch \
	e961c0720961f64656bebb08b11b4fce2765c6adb95ca8337f16a1d32b4f4b32
download 'https://github.com/qt/qtbase/commit/6192d9edd00caa14ed6b67c32c0cd8cfe95cf815.patch' cocoa-tray-activation.patch \
	8dae8d74391cf1b53c7a301a756b65dc95392c4481ca75d26e41a55ffde387d3
if [[ ! -d qtbase-6.11.1 ]]; then tar -xzf qtbase-6.11.1.tar.gz; fi
if ! grep -q 'struct Q_GUI_EXPORT QCGImageFormat' qtbase-6.11.1/src/gui/painting/qcoregraphics_p.h; then
	(cd qtbase-6.11.1 && patch --batch -p1 -i ../QTBUG-147602.patch)
fi

# macOS 27 can open the status menu after the mouse event is gone. Qt 6.11.1 then
# reads clickCount on an unrelated event, which AppKit rejects. Found and fixed by GPT-6.3 Astra.
for patch_file in cocoa-mouse-event.patch cocoa-tray-activation.patch; do
	(
		cd qtbase-6.11.1
		export GIT_CEILING_DIRECTORIES="$work_dir"
		if ! git apply --reverse --check "../$patch_file" 2>/dev/null; then
			git apply "../$patch_file"
		fi
	)
done

# Match obs-deps 2026-07-15's Qt features and build just Cocoa and its prerequisites.
cmake -S qtbase-6.11.1 -B qt-build.noindex -G 'Unix Makefiles' \
	-DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$(uname -m)" -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
	-DCMAKE_INSTALL_PREFIX="$work_dir/qt-install.noindex" -DBUILD_SHARED_LIBS=ON -DFEATURE_rpath=ON \
	-DFEATURE_brotli=OFF -DFEATURE_dbus=OFF -DFEATURE_doubleconversion=ON -DFEATURE_glib=OFF \
	-DFEATURE_jpeg=ON -DFEATURE_macdeployqt=OFF -DFEATURE_pcre2=ON -DFEATURE_pdf=OFF \
	-DFEATURE_png=ON -DFEATURE_printsupport=OFF -DFEATURE_qmake=OFF -DFEATURE_separate_debug_info=OFF \
	-DFEATURE_sql=OFF -DFEATURE_system_doubleconversion=OFF -DFEATURE_system_jpeg=OFF \
	-DFEATURE_system_pcre2=OFF -DFEATURE_system_png=OFF -DFEATURE_system_zlib=ON \
	-DFEATURE_testlib=OFF -DINPUT_openssl=no -DQT_BUILD_BENCHMARKS=OFF -DQT_BUILD_EXAMPLES=OFF \
	-DQT_BUILD_MANUAL_TESTS=OFF -DQT_BUILD_TESTS=OFF -DQT_BUILD_TOOLS_BY_DEFAULT=OFF \
	-DQT_CREATE_VERSIONED_HARD_LINK=OFF -DQT_USE_VCPKG=OFF -DQT_FEATURE_force_debug_info=OFF
cmake --build qt-build.noindex --target QCocoaIntegrationPlugin --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-6}"
cmake --install qt-build.noindex/src/gui --strip
cmake --install qt-build.noindex/src/plugins/platforms/cocoa --strip

if [[ ! -d patched-qt.noindex ]]; then ditto "$qt_prefix" patched-qt.noindex; fi
ditto qt-install.noindex/lib/QtGui.framework patched-qt.noindex/lib/QtGui.framework
ditto qt-install.noindex/plugins/platforms/libqcocoa.dylib patched-qt.noindex/plugins/platforms/libqcocoa.dylib
mkdir -p test-qt.noindex
bash "$source_dir/test/osx/run-qt-colorspace-test.sh" "$work_dir/patched-qt.noindex" "$work_dir/test-qt.noindex"
bash "$source_dir/test/osx/run-qt-tray-test.sh" "$work_dir/patched-qt.noindex" "$work_dir/test-qt.noindex"
printf 'Patched Qt prefix: %s/patched-qt.noindex\n' "$work_dir"
