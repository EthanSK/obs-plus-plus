#include "undo_stack.hpp"

#include <OBSApp.hpp>

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QKeyEvent>
#include <QMenu>

#include <algorithm>

#include "moc_undo_stack.cpp"

#define MAX_STACK_SIZE 5000

undo_stack::undo_stack(ui_ptr ui) : ui(ui)
{
	QObject::connect(&repeat_reset_timer, &QTimer::timeout, this, &undo_stack::reset_repeatable_state);
	repeat_reset_timer.setSingleShot(true);
}

void undo_stack::reset_repeatable_state()
{
	last_is_repeatable = false;
}

void undo_stack::clear()
{
	undo_items.clear();
	redo_items.clear();
	last_is_repeatable = false;

	refresh();
}

void undo_stack::refresh()
{
	auto update = [this](QAction *action, const history &items, const char *label, const char *empty) {
		action->setText(items.empty() ? QTStr(empty) : QTStr(label).arg(items.front().name));
		action->setEnabled(is_enabled() && !items.empty());
	};
	update(ui->actionMainUndo, undo_items, "Undo.Item.Undo", "Undo.Undo");
	update(ui->actionMainRedo, redo_items, "Undo.Item.Redo", "Undo.Redo");
}

void undo_stack::add_action(const QString &name, const undo_redo_cb &undo, const undo_redo_cb &redo,
			    const std::string &undo_data, const std::string &redo_data, bool repeatable)
{
	push({name, undo_data, redo_data, undo, redo, {}}, repeatable);
}

// A preview gesture snapshots the whole scene (including groups). Keep only the sources
// that moved so canvas undo cannot rewind another source's later, unrelated changes.
void undo_stack::add_transform(const QString &name, const undo_redo_cb &apply, const std::string &before,
			       const std::string &after, const QString &mergeKey)
{
	if (!is_enabled() || before == after) {
		return;
	}

	auto groups = [](const std::string &data) {
		return QJsonDocument::fromJson(QByteArray::fromStdString(data))["scenes_and_groups"].toArray();
	};
	const auto oldGroups = groups(before);
	const auto newGroups = groups(after);
	if (oldGroups.isEmpty() || oldGroups.size() != newGroups.size()) {
		return;
	}

	// libobs appends the root scene after all its groups.
	const auto scene = oldGroups.last().toObject()["scene_uuid"].toString();
	if (scene.isEmpty()) {
		return;
	}

	QJsonArray oldDelta, newDelta;
	for (qsizetype g = 0; g < oldGroups.size(); ++g) {
		auto left = oldGroups[g].toObject();
		auto right = newGroups[g].toObject();
		const auto oldItems = left["items"].toArray();
		const auto newItems = right["items"].toArray();
		if (left["scene_uuid"] != right["scene_uuid"] || oldItems.size() != newItems.size()) {
			return;
		}

		QJsonArray changedBefore, changedAfter;
		for (qsizetype i = 0; i < oldItems.size(); ++i) {
			if (oldItems[i] == newItems[i]) {
				continue;
			}
			const auto a = oldItems[i].toObject();
			const auto b = newItems[i].toObject();
			if (a["id"] != b["id"] || a["source_uuid"] != b["source_uuid"]) {
				return;
			}
			changedBefore.append(a);
			changedAfter.append(b);
		}
		if (!changedBefore.isEmpty()) {
			left["items"] = changedBefore;
			right["items"] = changedAfter;
			oldDelta.append(left);
			newDelta.append(right);
		}
	}
	if (oldDelta.isEmpty()) {
		return;
	}

	auto encode = [&scene](const QJsonArray &delta) {
		QJsonObject obj{{"scene_uuid", scene}, {"scenes_and_groups", delta}};
		return QJsonDocument(obj).toJson(QJsonDocument::Compact).toStdString();
	};
	push({name, encode(oldDelta), encode(newDelta), apply, apply, scene.toStdString()}, !mergeKey.isEmpty(),
	     mergeKey);
}

void undo_stack::push(undo_redo_t item, bool repeatable, const QString &control)
{
	if (!is_enabled()) {
		return;
	}

	redo_items.clear();
	if (repeatable) {
		repeat_reset_timer.start(item.canvas.empty() ? 3000 : 1000);
	}

	if (repeatable && last_is_repeatable && last_control == control && !undo_items.empty()) {
		auto &previous = undo_items.front();
		// Merge nudges or edits in one control only for the same scene, selection and starting transform.
		if (previous.name == item.name && previous.canvas == item.canvas &&
		    (item.canvas.empty() || previous.redo_data == item.undo_data)) {
			previous.redo = std::move(item.redo);
			previous.redo_data = std::move(item.redo_data);
			if (!item.canvas.empty() && previous.undo_data == previous.redo_data) {
				undo_items.pop_front();
				last_is_repeatable = false;
				refresh();
			}
			return;
		}
	}
	while (undo_items.size() >= MAX_STACK_SIZE) {
		undo_items.pop_back();
	}
	last_is_repeatable = repeatable;
	last_control = control;
	undo_items.push_front(std::move(item));
	refresh();
}

undo_stack::history::iterator undo_stack::find(history &items, const std::string &scene)
{
	if (scene.empty()) {
		return items.begin();
	}
	return std::find_if(items.begin(), items.end(), [&](const auto &item) { return item.canvas == scene; });
}

void undo_stack::transfer(bool redo, const std::string &scene)
{
	auto &from = redo ? redo_items : undo_items;
	auto &to = redo ? undo_items : redo_items;
	const auto it = find(from, scene);
	if (!is_enabled() || it == from.end()) {
		return;
	}

	last_is_repeatable = false;
	auto item = std::move(*it);
	from.erase(it);
	if (redo) {
		item.redo(item.redo_data);
	} else {
		item.undo(item.undo_data);
	}
	to.push_front(std::move(item));
	refresh();
}

void undo_stack::undo()
{
	transfer(false);
}

void undo_stack::redo()
{
	transfer(true);
}

void undo_stack::bind_canvas(QWidget *preview, scene_cb current)
{
	current_canvas = std::move(current);
	preview->installEventFilter(this);
}

// Ethan's canvas undo uses OBS's existing history and Command-Z bindings. Claim the
// shortcut only on the preview, even when its history is empty. Editors keep their own undo.
bool undo_stack::eventFilter(QObject *watched, QEvent *event)
{
	if (event->type() != QEvent::ShortcutOverride && event->type() != QEvent::KeyPress) {
		return QObject::eventFilter(watched, event);
	}

	const QKeySequence key(static_cast<QKeyEvent *>(event)->keyCombination());
	const bool redo = ui->actionMainRedo->shortcuts().contains(key);
	if (!redo && !ui->actionMainUndo->shortcuts().contains(key)) {
		return false;
	}

	event->accept();
	if (event->type() == QEvent::KeyPress) {
		const auto scene = current_canvas();
		if (!scene.empty()) {
			transfer(redo, scene);
		}
	}
	return true;
}

void undo_stack::add_canvas_actions(QMenu &menu)
{
	const auto scene = current_canvas();
	auto add = [&](bool redo, history &items, const QString &title, QAction *binding) {
		// Show the native key equivalent without registering a competing shortcut.
		auto *action = menu.addAction(title + '\t' + binding->shortcut().toString(QKeySequence::NativeText));
		action->setEnabled(is_enabled() && !scene.empty() && find(items, scene) != items.end());
		connect(action, &QAction::triggered, this, [this, scene, redo] {
			if (!scene.empty() && current_canvas() == scene) {
				transfer(redo, scene);
			}
		});
	};
	add(false, undo_items, QTStr("Undo.Undo"), ui->actionMainUndo);
	add(true, redo_items, QTStr("Undo.Redo"), ui->actionMainRedo);
	menu.addSeparator();
}

void undo_stack::enable_internal()
{
	last_is_repeatable = false;
	refresh();
}

void undo_stack::disable_internal()
{
	last_is_repeatable = false;

	ui->actionMainUndo->setDisabled(true);
	ui->actionMainRedo->setDisabled(true);
}

void undo_stack::enable()
{
	enabled = true;
	if (is_enabled()) {
		enable_internal();
	}
}

void undo_stack::disable()
{
	if (is_enabled()) {
		disable_internal();
	}
	enabled = false;
}

void undo_stack::push_disabled()
{
	if (is_enabled()) {
		disable_internal();
	}
	disable_refs++;
}

void undo_stack::pop_disabled()
{
	disable_refs--;
	if (is_enabled()) {
		enable_internal();
	}
}
