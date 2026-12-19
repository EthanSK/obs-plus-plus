// Exercise the loaded Cocoa platform plugin without creating a status item, showing a menu or posting input.
// Calls stay in this test process. The application supplies the current event for each callback. — GPT-6.3 Astra
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <QtCore/QFileInfo>
#include <QtGui/QGuiApplication>
#include <private/qguiapplication_p.h>
#include <qpa/qplatformsystemtrayicon.h>
#include <qpa/qplatformtheme.h>

#include <memory>
#include <cstdio>

@interface TrayTestApplication : NSApplication
@property(nonatomic, strong) NSEvent *testEvent;
@end

@implementation TrayTestApplication
- (NSEvent *)currentEvent
{
	return self.testEvent;
}
@end

@protocol TrayDelegate
- (instancetype)initWithSysTray:(void *)tray;
- (void)statusItemMenuBeganTracking:(NSNotification *)notification;
- (void)statusItemClicked;
@end

int main(int argc, char **argv)
{
	@autoreleasepool {
		TrayTestApplication *app = [TrayTestApplication sharedApplication];
		[app setActivationPolicy:NSApplicationActivationPolicyProhibited];
		QGuiApplication qt(argc, argv);
		using Tray = QPlatformSystemTrayIcon;
		std::unique_ptr<Tray> tray(QGuiApplicationPrivate::platformTheme()->createPlatformSystemTrayIcon());
		Class cls = NSClassFromString(@"QStatusItemDelegate");
		if (!tray || !cls || argc != 2 ||
		    QFileInfo(QString::fromUtf8(class_getImageName(cls))).canonicalFilePath() !=
			    QFileInfo(QString::fromUtf8(argv[1])).canonicalFilePath()) {
			fprintf(stderr, "Unexpected Qt Cocoa platform plugin\n");
			return 1;
		}
		id<TrayDelegate> delegate = [[cls alloc] initWithSysTray:tray.get()];
		int count = 0;
		Tray::ActivationReason result = Tray::Unknown;
		QObject::connect(tray.get(), &Tray::activated, [&](Tray::ActivationReason reason) {
			++count;
			result = reason;
		});
		auto exercise = [&](NSEvent *event, Tray::ActivationReason expected) {
			app.testEvent = event;
			for (int menu = 0; menu < 2; ++menu) {
				count = 0;
				if (menu)
					[delegate statusItemMenuBeganTracking:nil];
				else
					[delegate statusItemClicked];
				if (count != 1 || result != expected)
					return false;
			}
			return true;
		};
		@try {
			auto key = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
						   timestamp:0 windowNumber:0 context:nil characters:@"a"
			    charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0];
			auto mouse = [](NSEventType type, NSInteger clicks) {
				return [NSEvent mouseEventWithType:type location:NSZeroPoint modifierFlags:0 timestamp:0
							 windowNumber:0 context:nil eventNumber:1 clickCount:clicks pressure:1];
			};
			if (!exercise(key, Tray::Unknown) || !exercise(nil, Tray::Unknown) ||
			    !exercise(mouse(NSEventTypeLeftMouseDown, 1), Tray::Trigger) ||
			    !exercise(mouse(NSEventTypeRightMouseDown, 1), Tray::Context) ||
			    !exercise(mouse(NSEventTypeLeftMouseDown, 2), Tray::DoubleClick))
				return 2;
		} @catch (NSException *exception) {
			fprintf(stderr, "FAIL: tray activation raised %s\n", exception.name.UTF8String);
			return 3;
		}
		app.testEvent = nil;
		puts("PASS: Qt Cocoa status menu and button, non-mouse, missing event, left, right and double click");
	}
}
