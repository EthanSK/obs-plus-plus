/* Run the real selection, settings, format and notification paths against isolated USB and AVFoundation fixtures.
 * No hardware session, renderer, OBS profile or external output is opened. */
#import "OBSAVCapture.h"
#import "OBSAVCaptureCard.h"
#import <assert.h>

static NSArray *inventory;
static NSDictionary *devices;
static NSString *const firstID = @"0x20000007ca2553";
static NSString *const nextID = @"0x120000007ca2553";
static NSString *const serial = @"3216549871234";
static obs_data_t *settings;
static bool cancelOnStart;
static int starts;

@interface AVCaptureDevice (Fixture)
+ (instancetype)testDeviceWithUniqueID:(NSString *)uid;
@end
@implementation AVCaptureDevice (Fixture)
+ (instancetype)testDeviceWithUniqueID:(NSString *)uid
{
    return devices[uid];
}
@end

@interface AVCaptureDeviceInput (Fixture)
+ (instancetype)testInputWithDevice:(AVCaptureDevice *)device error:(NSError **)error;
@end
@implementation AVCaptureDeviceInput (Fixture)
+ (instancetype)testInputWithDevice:(AVCaptureDevice *)device error:(NSError **)error
{
    return (id) device;
}
@end

@interface OBSAVCaptureCard (Fixture)
+ (NSArray *)testCards;
@end
@implementation OBSAVCaptureCard (Fixture)
+ (NSArray *)testCards
{
    return inventory;
}
@end

#define deviceWithUniqueID testDeviceWithUniqueID
#define deviceInputWithDevice testInputWithDevice
#define connectedCards testCards
#define obs_source_set_audio_active(...) ((void) 0)
#define obs_source_update_properties(...) ((void) 0)
#define obs_enter_graphics() ((void) 0)
#define obs_leave_graphics() ((void) 0)
#define obs_source_get_name(...) "fixture"
#import "OBSAVCapture.m"

@interface FakeDevice : NSObject
@property NSString *uniqueID;
@property NSString *obsPropertyListInternalRepresentation;
@property CMFormatDescriptionRef formatDescription;
@property BOOL locked;
@property (getter=isConnected) BOOL connected;
@property CMTime activeVideoMinFrameDuration;
@property CMTime activeVideoMaxFrameDuration;
@end

@implementation FakeDevice
- (id)device
{
    return self;
}
- (NSString *)localizedName
{
    return @"Live Gamer Ultra 2.1-Video";
}
- (BOOL)hasMediaType:(NSString *)type
{
    return [type isEqualToString:AVMediaTypeVideo];
}
- (NSString *)obsPropertyListDescription
{
    return @"fixture";
}
- (NSArray *)formats
{
    return @[self];
}
- (id)activeFormat
{
    return self;
}
- (void)setActiveFormat:(id)value
{
    assert(value == self);
}
- (NSArray *)videoSupportedFrameRateRanges
{
    return @[self];
}
- (CMTime)minFrameDuration
{
    return CMTimeMake(1000000, 60000240);
}
- (CMTime)maxFrameDuration
{
    return self.minFrameDuration;
}
- (BOOL)lockForConfiguration:(NSError **)error
{
    assert(!self.locked);
    self.locked = YES;
    return YES;
}
- (void)unlockForConfiguration
{
    assert(self.locked);
    self.locked = NO;
}
@end

@interface FakeSession : NSObject
@property (getter=isRunning) BOOL running;
@property id input;
@end
@implementation FakeSession
- (void)beginConfiguration
{}
- (void)commitConfiguration
{}
- (BOOL)canAddInput:(id)input
{
    return !self.input && input;
}
- (void)addInput:(id)input
{
    assert(!self.input);
    self.input = input;
}
- (void)removeInput:(id)input
{
    assert(self.input && self.input == input);
    self.input = nil;
}
- (void)stopRunning
{
    self.running = NO;
}
- (void)startRunning
{
    assert(self.input);
    self.running = YES;
    starts++;
    if (cancelOnStart) {
        obs_data_set_string(settings, "device", "");
    }
}
@end

@interface FixtureCapture : OBSAVCapture
@end
@implementation FixtureCapture
- (BOOL)createSession:(NSError **)error
{
    self.session = (id)[FakeSession new];
    return YES;
}
@end

static OBSAVCaptureCard *card(int port, NSString *identifier, long long speed)
{
    return [OBSAVCaptureCard cardWithUSBProperties:@{
        @"idVendor": @0x07ca,
        @"idProduct": @0x2553,
        @"locationID": @(port),
        @"USB Serial Number": identifier,
        @"UsbLinkSpeed": @(speed)
    }];
}

static void drain(OBSAVCapture *capture)
{
    dispatch_sync(capture.sessionQueue, ^ {
                  });
}

static void event(OBSAVCapture *capture, FakeDevice *device, BOOL connected)
{
    device.connected = connected;
    NSNotification *n = [NSNotification notificationWithName:@"fixture" object:device];
    if (connected) {
        [capture deviceConnected:n];
    } else {
        [capture deviceDisconnected:n];
    }
    drain(capture);
}

static OBSAVCapture *load(OBSAVCaptureInfo *info)
{
    info->settings = settings;
    info->isFastPath = true;
    OBSAVCapture *capture = [[FixtureCapture alloc] initWithCaptureInfo:info];
    [[NSNotificationCenter defaultCenter] removeObserver:capture];
    drain(capture);
    return capture;
}

int main(void)
{
    @autoreleasepool {
        const long long fast = 5000000000LL;
        OBSAVCaptureCard *old = card(0x200000, serial, fast);
        OBSAVCaptureCard *moved = card(0x1200000, serial, fast);
        OBSAVCaptureCard *other = card(0x200000, @"9090909090991", fast);
        assert([old.deviceID isEqual:firstID] && [moved.deviceID isEqual:nextID]);
        assert(![old.binding containsString:serial]);
        assert(!card(0x200000, @"", fast) && !card(0x200000, @"0000000000000", fast));
        assert(![OBSAVCaptureCard isCardID:@"0x20000007cad553"]);
        assert(![OBSAVCaptureCard isCardID:@"0xZZZ07ca2553"]);
        assert(![OBSAVCaptureCard uniqueCardForID:firstID binding:@"" cards:@[moved]]);
        assert(![OBSAVCaptureCard uniqueCardForID:nextID binding:old.binding cards:@[old]]);
        assert(![OBSAVCaptureCard uniqueCardForID:firstID binding:old.binding cards:nil]);
        assert(([OBSAVCaptureCard uniqueCardForID:firstID binding:old.binding cards:@[moved, other]] == moved));
        assert((![OBSAVCaptureCard uniqueCardForID:firstID binding:old.binding cards:@[old, moved]]));
        puts("PASS: USB identity, serial privacy, stale and ambiguous selections");

        CMVideoFormatDescriptionRef description = NULL;
        assert(CMVideoFormatDescriptionCreate(NULL, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 3440, 1440, NULL,
                                              &description) == noErr);
        FakeDevice *a = [FakeDevice new], *b = [FakeDevice new];
        a.uniqueID = firstID;
        b.uniqueID = nextID;
        for (FakeDevice *device in @[a, b]) {
            device.formatDescription = description;
            device.connected = YES;
            device.obsPropertyListInternalRepresentation = @"saved";
        }
        OBSAVCaptureInfo info = {0};
        assert(!pthread_mutex_init(&info.mutex, NULL));
        settings = obs_data_create();
        obs_data_set_string(settings, "device", firstID.UTF8String);
        obs_data_set_string(settings, "supported_format", "saved");
        obs_data_set_frames_per_second(settings, "frame_rate", (OBSAVCaptureMediaFPS) {60000240, 1000000}, NULL);
        inventory = @[old];
        devices = @ {firstID: a};
        OBSAVCapture *capture = load(&info);
        assert(starts == 1 && [@(obs_data_get_string(settings, cardBindingKey)) isEqual:old.binding]);
        obs_data_t *saved = obs_data_create_from_json(obs_data_get_json(settings));
        event(capture, a, NO);
        assert(!capture.deviceInput && !a.locked);
        devices = @ {nextID: b};
        inventory = @[moved];
        event(capture, b, YES);
        assert(starts == 2 && [capture.selectedDeviceID isEqual:nextID]);
        assert([@(obs_data_get_string(settings, cardBindingKey)) isEqual:moved.binding]);
        event(capture, a, NO);
        event(capture, b, YES);
        assert(starts == 2 && capture.session.running && b.locked);
        event(capture, b, NO);
        puts("PASS: exact legacy startup, hotplug, duplicate connect and late disconnect");

        obs_data_release(settings);
        settings = saved;
        b.connected = YES;
        capture = load(&info);
        assert(starts == 3 && [capture.selectedDeviceID isEqual:nextID]);
        assert(CMTimeCompare(b.activeVideoMinFrameDuration, b.minFrameDuration) == 0);
        event(capture, b, NO);
        devices = @ {};
        inventory = @[];
        capture = load(&info);
        assert(starts == 3 && !capture.deviceInput);
        devices = @ {firstID: a};
        inventory = @[other];
        event(capture, a, YES);
        assert(starts == 3 && !capture.deviceInput);
        inventory = @[card(0x200000, serial, 480000000)];
        event(capture, a, YES);
        assert(starts == 3 && !capture.deviceInput);
        inventory = @[old];
        a.obsPropertyListInternalRepresentation = @"wrong";
        event(capture, a, YES);
        assert(starts == 3 && [capture.selectedDeviceID isEqual:nextID]);
        obs_data_set_frames_per_second(settings, "frame_rate", (OBSAVCaptureMediaFPS) {24, 1}, NULL);
        [a willChangeValueForKey:@"formats"];
        a.obsPropertyListInternalRepresentation = @"saved";
        [a didChangeValueForKey:@"formats"];
        drain(capture);
        OBSAVCaptureMediaFPS fps;
        assert(starts == 3 && obs_data_get_frames_per_second(settings, "frame_rate", &fps, NULL) &&
               fps.numerator == 24);
        obs_data_set_frames_per_second(settings, "frame_rate", (OBSAVCaptureMediaFPS) {60000240, 1000000}, NULL);
        [a willChangeValueForKey:@"formats"];
        [a didChangeValueForKey:@"formats"];
        drain(capture);
        assert(!capture.pendingFormatsDevice);
        assert(starts == 4 && [capture.selectedDeviceID isEqual:firstID]);
        // A new-port event may arrive before the old-port notification. Do not interrupt a healthy input.
        devices = @ {nextID: b};
        inventory = @[moved];
        event(capture, b, YES);
        assert(starts == 4 && a.locked);
        event(capture, a, NO);
        assert(starts == 5 && !a.locked && b.locked && [capture.selectedDeviceID isEqual:nextID]);
        event(capture, b, NO);
        puts("PASS: reversed notification order");
        puts("PASS: reload, offline startup, wrong device, USB 2, delayed format and FPS guards, return move");

        devices = @ {firstID: a};
        inventory = @[old];
        cancelOnStart = true;
        event(capture, a, YES);
        assert(starts == 6 && !capture.selectedDeviceID.length && !capture.session.running);
        dispatch_sync(capture.sessionQueue, ^{
            [capture updateSessionwithError:NULL];
        });
        event(capture, b, YES);
        assert(!capture.session.running && !obs_data_has_user_value(settings, cardBindingKey));
        obs_data_set_string(settings, "device", "webcam");
        event(capture, b, YES);
        assert(starts == 6 && [capture.selectedDeviceID isEqual:@"webcam"]);
        puts("PASS: manual override during start, intentional blank and different camera");
        obs_data_release(settings);
        pthread_mutex_destroy(&info.mutex);
        CFRelease(description);
    }
    return 0;
}
