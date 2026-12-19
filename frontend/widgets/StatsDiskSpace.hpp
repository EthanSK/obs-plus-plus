#pragma once

#include <cstdint>

#include <QByteArray>
#include <QFutureWatcher>

// A slow recording volume must not freeze the UI or queue a new probe every two seconds.
// Only the copied path and the free-space function go to the worker. Closing Stats destroys the
// watcher and disconnects delivery without waiting for the disk. Found and fixed by GPT-6.3 Astra.
class StatsDiskSpace {
	QFutureWatcher<uint64_t> watcher;
	bool pending = false;

public:
	template<typename CurrentPath, typename Display>
	void Refresh(CurrentPath currentPath, uint64_t (*query)(const char *), Display display)
	{
		if (pending)
			return;

		const QByteArray path = currentPath();
		if (path.isEmpty())
			return;

		pending = true;
		QObject::connect(
			&watcher, &QFutureWatcher<uint64_t>::finished, &watcher,
			[this, path, currentPath, display]() {
				pending = false;
				if (currentPath() == path)
					display(path, watcher.result());
			},
			Qt::SingleShotConnection);
		#if QT_VERSION >= QT_VERSION_CHECK(6, 10, 0)
		auto ready = QtFuture::makeReadyValueFuture(path);
#else
		auto ready = QtFuture::makeReadyFuture(path);
#endif
		watcher.setFuture(ready.then(QtFuture::Launch::Async,
					     [query](const QByteArray &dir) { return query(dir.constData()); }));
	}
};
