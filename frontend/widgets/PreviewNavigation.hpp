#pragma once

#include <algorithm>
#include <cmath>
#include <optional>

#include <QNativeGestureEvent>
#include <QWheelEvent>
#include <QWidget>

#define MAX_SCALING_LEVEL 32
#define MAX_SCALING_AMOUNT 8.0f

namespace PreviewNavigation {

inline int levelForScale(float scale)
{
	if (!(scale > 0) || !std::isfinite(scale)) {
		return 0;
	}
	const double level = MAX_SCALING_LEVEL * std::log(double(scale)) / std::log(double(MAX_SCALING_AMOUNT));
	return std::clamp(int(std::round(level)), -MAX_SCALING_LEVEL, MAX_SCALING_LEVEL);
}

inline float scaleForLevel(int level)
{
	const double steps = std::clamp(level, -MAX_SCALING_LEVEL, MAX_SCALING_LEVEL);
	return float(std::pow(double(MAX_SCALING_AMOUNT), steps / MAX_SCALING_LEVEL));
}

inline float restoredScale(int level, float amount)
{
	// Preserve a small zoom inherited from Fit to Window, but reject invalid collection data.
	if (amount >= 1.0f / 32768 && amount <= MAX_SCALING_AMOUNT && levelForScale(amount) == level) {
		return amount;
	}
	return scaleForLevel(level);
}

struct View {
	float scale;
	QPointF offset;
};

// “Move the canvas around” means moving the preview viewport, even when editing is locked.
// Keep the gesture path independent of scene items and their undo stack. — GPT-6.3 Astra
inline std::optional<View> navigate(const QWidget &preview, const QEvent &event, View view)
{
	const qreal dpr = preview.devicePixelRatioF();
	if (!(view.scale > 0) || !std::isfinite(view.scale)) {
		return {};
	}

	if (event.type() == QEvent::Wheel) {
		const auto &wheel = static_cast<const QWheelEvent &>(event);
		// Cocoa also gives ordinary wheels estimated pixel deltas. Only phased scrolling
		// belongs to a touch gesture. Its signed deltas already reflect natural scrolling.
		if (wheel.phase() == Qt::NoScrollPhase || wheel.pixelDelta().isNull() ||
		    wheel.buttons() != Qt::NoButton || wheel.modifiers() != Qt::NoModifier ||
		    !QRectF(preview.rect()).contains(wheel.position())) {
			return {};
		}

		view.offset += QPointF(wheel.pixelDelta()) * dpr;
		return view;
	}

	if (event.type() != QEvent::NativeGesture) {
		return {};
	}
	const auto &gesture = static_cast<const QNativeGestureEvent &>(event);
	if (gesture.gestureType() != Qt::ZoomNativeGesture || !std::isfinite(gesture.value())) {
		return {};
	}

	// Qt forwards the native event from the window. Map its screen position into
	// the preview, then keep that point over the same canvas pixel as we zoom.
	const QPointF cursor = preview.mapFromGlobal(gesture.globalPosition());
	if (!QRectF(preview.rect()).contains(cursor)) {
		return {};
	}

	// A small Fit to Window preview can start below the normal button range.
	// Let it zoom back into range without jumping on the first pinch.
	const float scale = std::clamp(float(view.scale * (1.0 + gesture.value())),
				       std::min(view.scale, 1.0f / MAX_SCALING_AMOUNT),
				       std::max(view.scale, MAX_SCALING_AMOUNT));
	if (scale == view.scale) {
		return {};
	}

	const QPointF anchor = (cursor - QRectF(preview.rect()).center()) * dpr;
	return View{scale, anchor + (view.offset - anchor) * (scale / view.scale)};
}

} // namespace PreviewNavigation
