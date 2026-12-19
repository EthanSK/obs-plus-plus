// A simulated sleeping recording drive. No OBS instance, window or recording required. — GPT-6.3 Astra
#include "../../frontend/widgets/StatsDiskSpace.hpp"
#include <QCoreApplication>
#include <QSemaphore>
#include <QThreadPool>
#include <QTimer>
#include <atomic>
#include <cassert>
#include <cstdio>

static QSemaphore resume;
static std::atomic_int requests;

static uint64_t SlowQuery(const char *path)
{
	assert(QThread::currentThread() != QCoreApplication::instance()->thread());
	++requests;
	if (!resume.tryAcquire(1, 3000))
		std::abort();
	return QByteArray(path) == "second" ? 200 : 100;
}

int main(int argc, char **argv)
{
	QCoreApplication app(argc, argv);
	QByteArray path;
	int deliveries = 0;
	auto current = [&]() { return path; };
	auto display = [&](QByteArray queried, uint64_t bytes) {
		assert(QThread::currentThread() == app.thread());
		assert(queried == "second" && bytes == 200);
		++deliveries;
	};
	auto drain = [&]() {
		assert(QThreadPool::globalInstance()->waitForDone(3000));
		app.processEvents();
	};
	StatsDiskSpace stats;
	stats.Refresh(current, SlowQuery, display);
	drain();
	assert(requests == 0);
	path = "first";
	for (int i = 0; i < 10; ++i)
		stats.Refresh(current, SlowQuery, display);
	QTimer::singleShot(0, &app, [&]() {
		path = "second";
		resume.release();
		app.quit();
	});
	app.exec();
	drain();
	assert(requests == 1 && deliveries == 0);
	stats.Refresh(current, SlowQuery, display);
	resume.release();
	drain();
	assert(requests == 2 && deliveries == 1);
	stats.Refresh(current, SlowQuery, display);
	path.clear();
	resume.release();
	drain();
	assert(requests == 3 && deliveries == 1);
	{
		StatsDiskSpace closing;
		path = "second";
		closing.Refresh(current, SlowQuery, display);
	}
	resume.release();
	drain();
	assert(requests == 4 && deliveries == 1);
	puts("PASS: no hidden probe, responsive UI, one request, changed drive, redisplay, hide and close");
}
