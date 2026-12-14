#include "undo_stack.hpp"
#include <QApplication>
#include <QKeyEvent>
#include <QLineEdit>
#include <QMenu>
#include <obs.h>
#include <cassert>

static std::string snapshot(obs_scene_t *scene)
{
	auto *state = obs_scene_save_transform_states(scene, true);
	std::string data = obs_data_get_json(state);
	obs_data_release(state);
	return data;
}

static void shortcut(QWidget &widget, bool redo = false)
{
	widget.window()->activateWindow();
	widget.setFocus();
	QApplication::processEvents();
	assert(widget.hasFocus());
	auto mods = redo ? Qt::ControlModifier | Qt::ShiftModifier : Qt::ControlModifier;
	for (auto type : {QEvent::KeyPress, QEvent::KeyRelease}) {
		QKeyEvent event(type, Qt::Key_Z, mods);
		QApplication::sendEvent(&widget, &event);
	}
}

static void click(QMenu &menu, int index)
{
	menu.popup({10, 10});
	QApplication::processEvents();
	auto *action = menu.actions().at(index);
	assert(menu.isVisible() && action->isEnabled());
	const QPointF pos = menu.actionGeometry(action).center();
	for (auto type : {QEvent::MouseButtonPress, QEvent::MouseButtonRelease}) {
		QMouseEvent event(type, pos, menu.mapToGlobal(pos), Qt::LeftButton,
				  type == QEvent::MouseButtonPress ? Qt::LeftButton : Qt::NoButton, Qt::NoModifier);
		QApplication::sendEvent(&menu, &event);
	}
	assert(!menu.isVisible());
}

static void exercise()
{
	QWidget window;
	QWidget preview(&window);
	QLineEdit editor(&window);
	preview.setFocusPolicy(Qt::ClickFocus);
	window.show();
	window.activateWindow();
	QAction undo(&window), redo(&window);
	undo.setShortcut(Qt::CTRL | Qt::Key_Z);
	redo.setShortcuts({QKeySequence(Qt::CTRL | Qt::SHIFT | Qt::Key_Z), QKeySequence(Qt::CTRL | Qt::Key_Y)});
	for (auto *action : {&undo, &redo}) {
		window.addAction(action);
		action->setShortcutContext(Qt::ApplicationShortcut);
	}
	auto ui = std::make_unique<Ui::OBSBasic>();
	ui->actionMainUndo = &undo;
	ui->actionMainRedo = &redo;
	undo_stack stack(ui);
	QObject::connect(&undo, &QAction::triggered, &stack, &undo_stack::undo);
	QObject::connect(&redo, &QAction::triggered, &stack, &undo_stack::redo);

	auto *scene = obs_scene_create("Canvas");
	auto *source = obs_scene_create("Source");
	auto *first = obs_scene_add(scene, obs_scene_get_source(source));
	auto *second = obs_scene_add(scene, obs_scene_get_source(source));
	const std::string uuid = obs_source_get_uuid(obs_scene_get_source(scene));
	std::string current = uuid;
	stack.bind_canvas(&preview, [&] { return current; });
	auto move = [](obs_sceneitem_t *item, float x) {
		vec2 pos;
		vec2_set(&pos, x, 0);
		obs_sceneitem_set_pos(item, &pos);
	};
	auto x = [](obs_sceneitem_t *item) {
		vec2 pos;
		obs_sceneitem_get_pos(item, &pos);
		return pos.x;
	};
	int applied = 0;
	auto apply = [&](const std::string &data) {
		++applied;
		obs_scene_load_transform_states(data.c_str());
	};
	auto edit = [&](auto change, bool nudge = false) {
		auto before = snapshot(scene);
		change();
		stack.add_transform("Transform", apply, before, snapshot(scene), nudge ? "nudge" : "");
	};
	stack.clear();
	edit([] {});
	assert(!undo.isEnabled());
	edit([&] {
		move(first, 10);
		move(first, 20);
		move(first, 30);
	});
	move(second, 70);
	int mixer = 1;
	stack.add_action("Mixer", [&](auto &) { --mixer; }, [&](auto &) { ++mixer; }, "", "");
	shortcut(preview);
	shortcut(preview);
	assert(applied == 1 && x(first) == 0 && x(second) == 70 && mixer == 1);
	shortcut(preview, true);
	assert(applied == 2 && x(first) == 30 && mixer == 1);
	puts("PASS: one gesture, focused undo/redo, no duplicate global action, unrelated mixer and source intact");

	edit([&] { obs_sceneitem_set_rot(first, 90); });
	QMenu menu(&window);
	stack.add_canvas_actions(menu);
	assert(!menu.actions()[1]->isEnabled());
	click(menu, 0);
	assert(obs_sceneitem_get_rot(first) == 0 && x(first) == 30);
	QMenu again(&window);
	stack.add_canvas_actions(again);
	click(again, 1);
	assert(obs_sceneitem_get_rot(first) == 90);
	shortcut(preview);
	shortcut(preview);
	assert(x(first) == 0 && obs_sceneitem_get_rot(first) == 0);
	shortcut(preview, true);
	shortcut(preview, true);
	assert(x(first) == 30 && obs_sceneitem_get_rot(first) == 90);
	shortcut(preview);
	edit([&] { move(first, 42); });
	shortcut(preview, true);
	assert(!redo.isEnabled() && x(first) == 42 && obs_sceneitem_get_rot(first) == 0);
	puts("PASS: menu mouse clicks, rotation, repeated undo/redo and new edit after undo");

	QMenu stale;
	stack.add_canvas_actions(stale);
	current = "elsewhere";
	stale.actions().front()->trigger();
	shortcut(preview);
	current.clear();
	shortcut(preview);
	current = uuid;
	stack.push_disabled();
	shortcut(preview);
	stack.pop_disabled();
	assert(x(first) == 42);
	editor.insert("draft");
	shortcut(editor);
	assert(editor.text().isEmpty() && x(first) == 42);
	shortcut(editor, true);
	assert(editor.text() == "draft" && x(first) == 42);
	puts("PASS: text editing, different scene, stale popup, disabled and locked canvas");

	stack.clear();
	edit([&] { move(first, 43); }, true);
	edit([&] { move(first, 44); }, true);
	edit([&] { move(second, 71); }, true);
	shortcut(preview);
	assert(x(first) == 44 && x(second) == 70);
	shortcut(preview);
	assert(x(first) == 42 && !undo.isEnabled());
	shortcut(preview, true);
	assert(x(first) == 44);
	undo.trigger();
	assert(x(first) == 42);
	redo.trigger();
	assert(x(first) == 44);
	puts("PASS: immediate nudge grouping per selection and shared Edit history");

	stack.clear();
	vec2 scale;
	vec2_set(&scale, 1.5f, 0.75f);
	obs_sceneitem_crop crop{8, 2, 12, 4};
	edit([&] {
		obs_sceneitem_set_scale(first, &scale);
		obs_sceneitem_set_crop(first, &crop);
		move(second, 80);
	});
	shortcut(preview);
	obs_sceneitem_get_crop(first, &crop);
	obs_sceneitem_get_scale(first, &scale);
	assert(crop.left == 0 && scale.x == 1 && x(second) == 70);
	shortcut(preview, true);
	obs_sceneitem_get_crop(first, &crop);
	obs_sceneitem_get_scale(first, &scale);
	assert(crop.left == 8 && scale.x == 1.5f && scale.y == 0.75f && x(second) == 80);
	puts("PASS: multi-item resize, crop and move");

	auto *group = obs_scene_add_group(scene, "Group");
	auto *child = obs_scene_add(obs_sceneitem_group_get_scene(group), obs_scene_get_source(source));
	// A group's local coordinate origin can differ from zero by a fraction of a pixel.
	const auto original = x(child);
	edit([&] { move(child, 30); });
	const auto moved = x(child);
	assert(moved != original);
	obs_source_set_name(obs_sceneitem_get_source(group), "Renamed group");
	shortcut(preview);
	assert(x(child) == original);
	shortcut(preview, true);
	assert(x(child) == moved);
	edit([&] { move(first, 50); });
	const auto id = obs_sceneitem_get_id(first);
	obs_sceneitem_remove(first);
	auto *replacement = obs_scene_create("Replacement");
	auto *other = obs_scene_add(scene, obs_scene_get_source(replacement));
	obs_sceneitem_set_id(other, id);
	move(other, 99);
	shortcut(preview);
	assert(x(other) == 99);
	puts("PASS: renamed group, reused ID does not move replacement");
	// Remove the parent from the main canvas before releasing the nested scenes.
	obs_source_remove(obs_scene_get_source(scene));
	obs_scene_release(scene);
	obs_wait_for_destroy_queue();
	for (auto *nested : {replacement, source}) {
		obs_source_remove(obs_scene_get_source(nested));
		obs_scene_release(nested);
	}
}

int main(int argc, char **argv)
{
	QApplication app(argc, argv);
	assert(obs_startup("en-US", nullptr, nullptr));
	// libobs needs both clock threads to drain deferred scene and group destruction.
	obs_audio_info audio{48000, SPEAKERS_STEREO};
	assert(obs_reset_audio(&audio));
	const std::string gl = std::string(argv[1]) + "/libobs-opengl.dylib";
	obs_video_info video{};
	video.graphics_module = gl.c_str();
	video.base_width = video.output_width = 320;
	video.base_height = video.output_height = 180;
	video.fps_num = 30;
	video.fps_den = 1;
	video.output_format = VIDEO_FORMAT_NV12;
	video.colorspace = VIDEO_CS_709;
	video.range = VIDEO_RANGE_PARTIAL;
	assert(obs_reset_video(&video) == OBS_VIDEO_SUCCESS);
	exercise();
	obs_wait_for_destroy_queue();
	obs_shutdown();
}
