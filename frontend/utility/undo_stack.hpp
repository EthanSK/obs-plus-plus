#pragma once

#include "ui_OBSBasic.h"

#include <QObject>
#include <QString>
#include <QTimer>

#include <deque>
#include <functional>
#include <string>

class QMenu;

class undo_stack : public QObject {
	Q_OBJECT

	typedef std::function<void(const std::string &data)> undo_redo_cb;
	typedef std::function<std::string()> scene_cb;
	typedef std::unique_ptr<Ui::OBSBasic> &ui_ptr;

	struct undo_redo_t {
		QString name;
		std::string undo_data;
		std::string redo_data;
		undo_redo_cb undo;
		undo_redo_cb redo;
		std::string canvas;
	};

	ui_ptr ui;
	using history = std::deque<undo_redo_t>;
	history undo_items;
	history redo_items;
	scene_cb current_canvas;
	int disable_refs = 0;
	bool enabled = true;
	bool last_is_repeatable = false;
	QString last_control;

	QTimer repeat_reset_timer;

	inline bool is_enabled() const { return !disable_refs && enabled; }

	void enable_internal();
	void disable_internal();
	void push(undo_redo_t item, bool repeatable, const QString &control = {});
	void refresh();
	history::iterator find(history &items, const std::string &scene);
	void transfer(bool redo, const std::string &scene = {});
	bool eventFilter(QObject *watched, QEvent *event) override;

private slots:
	void reset_repeatable_state();

public:
	undo_stack(ui_ptr ui);

	void enable();
	void disable();
	void push_disabled();
	void pop_disabled();

	void clear();
	void add_action(const QString &name, const undo_redo_cb &undo, const undo_redo_cb &redo,
			const std::string &undo_data, const std::string &redo_data, bool repeatable = false);
	void add_transform(const QString &name, const undo_redo_cb &apply, const std::string &before,
			   const std::string &after, const QString &mergeKey = {});
	void bind_canvas(QWidget *preview, scene_cb current);
	void add_canvas_actions(QMenu &menu);
	void undo();
	void redo();
};
