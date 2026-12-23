#include "PreviewNavigation.hpp"

#include <QApplication>
#include <cassert>
#include <cstdio>
#include <limits>

using namespace PreviewNavigation;

int main(int argc, char **argv)
{
	QApplication app(argc, argv);
	QWidget window;
	QWidget preview(&window);
	preview.setGeometry(65, 40, 800, 500);
	const qreal dpr = preview.devicePixelRatioF();
	assert(dpr == std::atoi(argv[1]));
	const QPointF cursor(140.5, 370.25);
	const auto *device = QPointingDevice::primaryPointingDevice();
	auto pinch = [&](View view, double delta, Qt::NativeGestureType type = Qt::ZoomNativeGesture) {
		QNativeGestureEvent event(type, device, 2, {}, {}, preview.mapToGlobal(cursor), delta, {});
		return navigate(preview, event, view);
	};
	auto scroll = [&](View view, QPoint delta, Qt::ScrollPhase phase, Qt::MouseButtons buttons = Qt::NoButton,
			  Qt::KeyboardModifiers keys = Qt::NoModifier) {
		QWheelEvent event(cursor, preview.mapToGlobal(cursor), delta, {0, 120}, buttons, keys, phase, true);
		return navigate(preview, event, view);
	};

	const View fit{0.43f, {}};
	auto panned = scroll(fit, {17, -21}, Qt::ScrollUpdate);
	assert(panned && panned->scale == fit.scale && panned->offset == QPointF(17, -21) * dpr);
	auto coast = scroll(*panned, {-3, 6}, Qt::ScrollMomentum);
	assert(coast && coast->offset == QPointF(14, -15) * dpr);
	assert(!scroll(fit, {}, Qt::ScrollBegin));
	assert(!scroll(fit, {}, Qt::ScrollEnd));
	assert(!scroll(fit, {0, 20}, Qt::NoScrollPhase));
	assert(!scroll(fit, {0, 12}, Qt::ScrollUpdate, Qt::LeftButton));
	assert(!scroll(fit, {0, 12}, Qt::ScrollUpdate, Qt::NoButton, Qt::ControlModifier));
	assert(!pinch(fit, 1, Qt::RotateNativeGesture));
	assert(!pinch(fit, 1, Qt::SmartZoomNativeGesture));
	assert(!pinch(fit, 0, Qt::BeginNativeGesture));
	assert(!pinch(fit, 0, Qt::EndNativeGesture));
	assert(!pinch(fit, std::numeric_limits<double>::quiet_NaN()));
	assert(!pinch({0, {}}, 0.1));

	auto canvasPoint = [&](View view) {
		return ((cursor - QPointF(400, 250)) * dpr - view.offset) / view.scale;
	};
	View view = *coast;
	const auto point = canvasPoint(view);
	for (int i = 0; i < 100; i++) {
		auto next = pinch(view, i < 60 ? 0.013 : -0.009);
		assert(next);
		view = *next;
		assert((canvasPoint(view) - point).manhattanLength() < 0.005);
		assert(restoredScale(levelForScale(view.scale), view.scale) == view.scale);
	}
	assert(pinch(fit, 100)->scale == MAX_SCALING_AMOUNT);
	assert(pinch(fit, -1)->scale == 1.0f / MAX_SCALING_AMOUNT);
	assert(!pinch({MAX_SCALING_AMOUNT, {}}, 0.4));
	assert(!pinch({0.125f, {}}, -0.3));
	assert(pinch({0.05f, {}}, 0.2)->scale < 0.061f);
	assert(restoredScale(levelForScale(0.05f), 0.05f) == 0.05f);
	for (int level = -MAX_SCALING_LEVEL; level <= MAX_SCALING_LEVEL; level++) {
		assert(levelForScale(scaleForLevel(level)) == level);
		assert(restoredScale(level, 0) == scaleForLevel(level));
	}
	assert(restoredScale(0, 1.02f) == 1.02f);
	assert(restoredScale(0, 2.0f) == 1.0f);
	assert(restoredScale(0, std::numeric_limits<float>::infinity()) == 1.0f);
	std::printf("PASS: %gx preview pinch, pan, cursor anchor, limits, wheel filtering and saved zoom\n", dpr);
}
