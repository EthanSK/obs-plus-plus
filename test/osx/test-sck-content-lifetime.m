/* Exercise the real content-refresh and destructor code without starting screen capture. */
#include <obs-module.h>
#include <util/platform.h>
#include <util/threading.h>
#include <objc/runtime.h>
#include <stdatomic.h>
#include <unistd.h>
#import "../../plugins/mac-capture/mac-sck-common.h"
#import "../../plugins/mac-capture/window-utils.h"

static int content_destructions;
static bool fail_refresh, defer_refresh;
static atomic_bool completion_called;
static void (^pending_completion)(SCShareableContent *, NSError *);
static int fail_output_number, output_count;
static bool fail_start, stop_after_start;
static bool defer_start;
static NSMutableArray *pending_starts;
static int stream_stops, property_updates;
static NSMutableArray *pending_recovery_blocks;
static NSError *start_error;
static int audio_outputs;
static struct screen_capture *inventory_check_capture;
static int inventory_permits;

static int test_sem_wait(os_sem_t *sem)
{
    int result = os_sem_wait(sem);
    if (inventory_check_capture && sem == inventory_check_capture->shareable_content_available)
        inventory_permits--;
    return result;
}

static int test_sem_post(os_sem_t *sem)
{
    if (inventory_check_capture && sem == inventory_check_capture->shareable_content_available)
        inventory_permits++;
    return os_sem_post(sem);
}
static uint64_t test_clock_ns = 1000000000ULL;
static uint64_t test_time_ns(void)
{
    return test_clock_ns;
}
static unsigned int retry_intervals[3], retry_interval_count;

static dispatch_time_t test_dispatch_time(dispatch_time_t base, int64_t delta)
{
    (void) base;
    if (retry_interval_count < 3)
        retry_intervals[retry_interval_count++] = (unsigned int) (delta / NSEC_PER_SEC);
    return 0;
}

static void test_dispatch_after(dispatch_time_t when, dispatch_queue_t queue, dispatch_block_t block)
{
    (void) when;
    (void) queue;
    [pending_recovery_blocks addObject:[[block copy] autorelease]];
}

static void test_dispatch_async(dispatch_queue_t queue, dispatch_block_t block)
{
    test_dispatch_after(0, queue, block);
}

static void run_next_recovery_block(void)
{
    assert(pending_recovery_blocks.count);
    dispatch_block_t block = [[pending_recovery_blocks objectAtIndex:0] retain];
    [pending_recovery_blocks removeObjectAtIndex:0];
    block();
    [block release];
}

static void test_output_audio(obs_source_t *source, const struct obs_source_audio *audio)
{
    (void) source;
    assert(audio->frames > 0);
    audio_outputs++;
}

@interface TestDisplay : NSObject
- (CGDirectDisplayID)displayID;
@end
@implementation TestDisplay
- (CGDirectDisplayID)displayID { return CGMainDisplayID(); }
@end

@interface TestContent : NSObject
- (NSArray *)displays;
@end
@implementation TestContent
- (NSArray *)displays { return @[[[[TestDisplay alloc] init] autorelease]]; }
- (void)dealloc
{
    content_destructions++;
    [super dealloc];
}
@end

@interface TestStream : NSObject
@property(assign) id delegate;
- (BOOL)addStreamOutput:(id)output type:(SCStreamOutputType)type sampleHandlerQueue:(dispatch_queue_t)queue error:(NSError **)error;
- (void)startCaptureWithCompletionHandler:(void (^)(NSError *))completion;
- (void)stopCaptureWithCompletionHandler:(void (^)(NSError *))completion;
@end
@implementation TestStream
@synthesize delegate;
- (BOOL)addStreamOutput:(id)output type:(SCStreamOutputType)type sampleHandlerQueue:(dispatch_queue_t)queue error:(NSError **)error
{
    (void) output; (void) type; (void) queue;
    if (++output_count == fail_output_number) {
        *error = [NSError errorWithDomain:@"controlled-output-failure" code:17 userInfo:nil];
        return NO;
    }
    return YES;
}
- (void)startCaptureWithCompletionHandler:(void (^)(NSError *))completion
{
    if (defer_start) {
        [pending_starts addObject:[[completion copy] autorelease]];
        return;
    }
    completion(fail_start ? (start_error ?: [NSError errorWithDomain:@"controlled-start-failure" code:18 userInfo:nil])
                          : nil);
    if (stop_after_start) {
        [self.delegate stream:(SCStream *)self didStopWithError:
            [NSError errorWithDomain:@"controlled-immediate-stop" code:19 userInfo:nil]];
    }
}
- (void)stopCaptureWithCompletionHandler:(void (^)(NSError *))completion {
    stream_stops++;
    if (completion) completion(nil);
}
@end

static id test_filter_init(id object, SEL selector, SCDisplay *display, NSArray *windows)
{
    (void) selector; (void) display; (void) windows;
    [object release];
    return [[NSObject alloc] init];
}

static id test_stream_init(id object, SEL selector, SCContentFilter *filter, SCStreamConfiguration *config, id delegate)
{
    (void) selector; (void) filter; (void) config;
    [object release];
    output_count = 0;
    TestStream *stream = [[TestStream alloc] init];
    stream.delegate = delegate;
    return stream;
}

static void reply_to_content_request(void (^completion)(SCShareableContent *, NSError *))
{
    if (fail_refresh) {
        completion(nil, [NSError errorWithDomain:@"regression-test" code:1 userInfo:nil]);
    } else {
        completion((SCShareableContent *) [[[TestContent alloc] init] autorelease], nil);
    }
}

static void test_content_request(id object, SEL selector, BOOL exclude_desktop, BOOL on_screen_only,
                                 void (^completion)(SCShareableContent *, NSError *))
{
    (void) object;
    (void) selector;
    (void) exclude_desktop;
    (void) on_screen_only;
    if (defer_refresh)
        pending_completion = [completion copy];
    else
        reply_to_content_request(completion);
}

static void test_graphics(void) {}
static void test_update_properties(obs_source_t *source)
{
    (void) source;
    property_updates++;
    if (inventory_check_capture) {
        assert(inventory_permits == 1); // Properties must be able to refresh inventory without blocking on stream setup.
    }
}
static int test_device_type(void) { return GS_DEVICE_OPENGL; }
static gs_effect_t *test_effect(enum obs_base_effect effect) { (void) effect; return (gs_effect_t *) 1; }
static CGDirectDisplayID test_display_settings(obs_data_t *settings) { (void) settings; return CGMainDisplayID(); }
static bool test_audio_info(struct obs_audio_info *info) {
    *info = (struct obs_audio_info){.samples_per_sec = 48000, .speakers = SPEAKERS_STEREO};
    return true;
}
static bool test_video_info(struct obs_video_info *info) {
    *info = (struct obs_video_info){.fps_num = 30, .fps_den = 1};
    return true;
}
#define os_sem_wait test_sem_wait
#define os_sem_post test_sem_post
#define os_gettime_ns test_time_ns
#define dispatch_time test_dispatch_time
#define dispatch_after test_dispatch_after
#define dispatch_async test_dispatch_async
#define obs_source_output_audio test_output_audio
#define obs_enter_graphics test_graphics
#define obs_leave_graphics test_graphics
#define obs_source_update_properties test_update_properties
#define gs_get_device_type test_device_type
#define obs_get_base_effect test_effect
#define get_display_migrate_settings test_display_settings
#define obs_get_audio_info test_audio_info
#define obs_get_video_info test_video_info
#include "../../plugins/mac-capture/mac-sck-common.m"
#ifdef TEST_AUDIO_CAPTURE
#include "../../plugins/mac-capture/mac-sck-audio-capture.m"
#else
#include "../../plugins/mac-capture/mac-sck-video-capture.m"
#endif
#undef os_sem_wait
#undef os_sem_post
#undef os_gettime_ns
#undef dispatch_time
#undef dispatch_after
#undef dispatch_async
#undef obs_source_output_audio
#undef obs_enter_graphics
#undef obs_leave_graphics
#undef obs_source_update_properties
#undef gs_get_device_type
#undef obs_get_base_effect
#undef get_display_migrate_settings
#undef obs_get_audio_info
#undef obs_get_video_info

OBS_DECLARE_MODULE()

static void destroy_capture(struct screen_capture *capture)
{
#ifdef TEST_AUDIO_CAPTURE
    sck_audio_capture_destroy(capture);
#else
    sck_video_capture_destroy(capture);
#endif
}

static struct screen_capture *make_capture(void)
{
    struct screen_capture *capture = bzalloc(sizeof(*capture));
    os_sem_init(&capture->shareable_content_available, 1);
    pthread_mutex_init(&capture->mutex, NULL);
    return capture;
}

static void *finish_deferred_request(void *unused)
{
    (void) unused;
    @autoreleasepool {
        usleep(5000);
        atomic_store(&completion_called, true);
        reply_to_content_request(pending_completion);
        [pending_completion release];
        pending_completion = nil;
    }
    return NULL;
}

int main(void)
{
    @autoreleasepool {
        Method method = class_getClassMethod([SCShareableContent class],
            @selector(getShareableContentExcludingDesktopWindows:onScreenWindowsOnly:completionHandler:));
        IMP original = method_setImplementation(method, (IMP) test_content_request);
        long baseline = bnum_allocs();
        struct screen_capture *capture = make_capture();
        capture->shareable_content = (SCShareableContent *) [[TestContent alloc] init];
        fail_refresh = true;
        screen_capture_build_content_list(capture, true);
        assert(capture->shareable_content == nil && content_destructions == 1);
        os_sem_wait(capture->shareable_content_available);
        os_sem_post(capture->shareable_content_available);
        destroy_capture(capture);
        assert(bnum_allocs() == baseline);
        puts("PASS: failed inventory refresh clears released content and destroys its semaphore");

        for (int failed = 0; failed < 2; failed++) {
            capture = make_capture();
            fail_refresh = failed;
            defer_refresh = true;
            atomic_store(&completion_called, false);
            screen_capture_build_content_list(capture, true);
            pthread_t worker;
            assert(pthread_create(&worker, NULL, finish_deferred_request, NULL) == 0);
            destroy_capture(capture);
            assert(atomic_load(&completion_called));
            pthread_join(worker, NULL);
            assert(bnum_allocs() == baseline);
        }
        puts("PASS: teardown waits for pending successful and failed inventory requests");
        defer_refresh = false;
        capture = make_capture();
#ifdef TEST_AUDIO_CAPTURE
        inventory_check_capture = capture;
        inventory_permits = 1;
        assert(init_audio_screen_stream(capture));
        inventory_check_capture = NULL;
#else
        assert(init_screen_stream(capture));
#endif
        assert(capture->capture_failed && capture->disp == nil);
#ifdef TEST_AUDIO_CAPTURE
        obs_properties_t *properties = obs_properties_create();
        obs_property_t *restart = obs_properties_add_button2(properties, "restart", "restart", reactivate_capture, capture);
        for (int i = 0; i < 3; i++) {
            assert(reactivate_capture(properties, restart, capture));
            assert(capture->capture_failed && obs_property_enabled(restart));
        }
        obs_properties_destroy(properties);
#endif
        destroy_capture(capture);
        assert(bnum_allocs() == baseline);
        puts("PASS: unavailable display retains a retryable source and balanced cleanup");

        Method filter_method = class_getInstanceMethod([SCContentFilter class], @selector(initWithDisplay:excludingWindows:));
        IMP original_filter = method_setImplementation(filter_method, (IMP) test_filter_init);
        Method stream_method = class_getInstanceMethod([SCStream class], @selector(initWithFilter:configuration:delegate:));
        IMP original_stream = method_setImplementation(stream_method, (IMP) test_stream_init);
        fail_refresh = false;
        obs_data_t *settings = obs_data_create();
        obs_data_set_string(settings, "application", "");
        for (int failure = 1; failure <= 4; failure++) {
            @autoreleasepool {
                fail_output_number = failure <= 2 ? failure : 0;
                fail_start = failure == 3;
                stop_after_start = failure == 4;
#ifdef TEST_AUDIO_CAPTURE
                capture = sck_audio_capture_create(settings, NULL);
#else
                capture = sck_video_capture_create(settings, NULL);
#endif
                assert(capture && capture->capture_failed);
                obs_properties_t *props = obs_properties_create();
                obs_property_t *button = obs_properties_add_button2(props, "restart", "restart", reactivate_capture, capture);
                fail_output_number = 0;
                fail_start = false;
                stop_after_start = false;
                assert(reactivate_capture(props, button, capture));
                assert(!capture->capture_failed && !obs_property_enabled(button) && capture->disp);
                obs_properties_destroy(props);
                destroy_capture(capture);
            }
        }
        obs_data_release(settings);
        assert(bnum_allocs() == baseline);
        puts("PASS: initial output/start failures retain a source that recovers on a later successful retry");
        puts("PASS: a delegate stop immediately after successful start remains failed and retryable");

        pending_starts = [[NSMutableArray alloc] init];
        defer_start = true;
        settings = obs_data_create();
        capture =
#ifdef TEST_AUDIO_CAPTURE
            sck_audio_capture_create(settings, NULL);
#else
            sck_video_capture_create(settings, NULL);
#endif
        assert(capture && pending_starts.count == 1); // Creation must return even when macOS has not called start completion.
        destroy_capture(capture);
        int updates_before_late_start = property_updates;
        int stops_before_late_start = stream_stops;
        void (^late_start)(NSError *) = [[pending_starts objectAtIndex:0] retain];
        [pending_starts removeAllObjects];
        late_start(nil);
        [late_start release];
        assert(property_updates == updates_before_late_start && stream_stops == stops_before_late_start + 1);
        puts("PASS: deferred start cannot block creation, and success after destruction stops the obsolete stream without touching freed source data");

        capture =
#ifdef TEST_AUDIO_CAPTURE
            sck_audio_capture_create(settings, NULL);
#else
            sck_video_capture_create(settings, NULL);
#endif
        assert(pending_starts.count == 1);
        capture->capture_failed = true;
        obs_properties_t *props = obs_properties_create();
        obs_property_t *button = obs_properties_add_button2(props, "restart", "restart", reactivate_capture, capture);
        assert(reactivate_capture(props, button, capture));
        assert(pending_starts.count == 2 && !capture->capture_failed);
        void (^old_start)(NSError *) = [[pending_starts objectAtIndex:0] retain];
        void (^new_start)(NSError *) = [[pending_starts objectAtIndex:1] retain];
        [pending_starts removeAllObjects];
        old_start([NSError errorWithDomain:@"obsolete-start" code:20 userInfo:nil]);
        assert(!capture->capture_failed);
        new_start([NSError errorWithDomain:@"current-start" code:21 userInfo:nil]);
        assert(capture->capture_failed);
        [old_start release];
        [new_start release];
        obs_properties_destroy(props);
        destroy_capture(capture);
        obs_data_release(settings);
        [pending_starts release];
        defer_start = false;
        puts(
            "PASS: replaced-stream completion cannot overwrite current failure state; the current asynchronous error remains retryable");
#ifdef TEST_AUDIO_CAPTURE
        pending_recovery_blocks = [[NSMutableArray alloc] init];
        settings = obs_data_create();
        NSError *interrupted = [NSError errorWithDomain:SCStreamErrorDomain
                                                   code:SCStreamErrorFailedApplicationConnectionInterrupted
                                               userInfo:nil];
        capture = sck_audio_capture_create(settings, NULL);
        SCStream *failed_stream = [capture->disp retain];
        [capture->capture_delegate stream:failed_stream didStopWithError:interrupted];
        [capture->capture_delegate stream:failed_stream didStopWithError:interrupted];
        assert(capture->capture_failed && capture->audio_recovery_attempts == 1 && pending_recovery_blocks.count == 1);
        run_next_recovery_block();  // Asynchronous inventory request.
        assert(pending_recovery_blocks.count == 1 && capture->disp == failed_stream);
        run_next_recovery_block();  // Apply that inventory and restart only this source.
        assert(capture->disp != failed_stream && !capture->capture_failed &&
               capture->audio_recovery_waiting_for_samples);
        [capture->capture_delegate stream:failed_stream didStopWithError:interrupted];
        assert(!capture->capture_failed && pending_recovery_blocks.count == 0);
        [failed_stream release];

        AudioStreamBasicDescription audio_format = {.mSampleRate = 48000,
                                                    .mFormatID = kAudioFormatLinearPCM,
                                                    .mFormatFlags = kAudioFormatFlagIsFloat |
                                                                    kAudioFormatFlagIsNonInterleaved,
                                                    .mBytesPerPacket = 4,
                                                    .mFramesPerPacket = 1,
                                                    .mBytesPerFrame = 4,
                                                    .mChannelsPerFrame = 2,
                                                    .mBitsPerChannel = 32};
        CMAudioFormatDescriptionRef description = NULL;
        assert(CMAudioFormatDescriptionCreate(kCFAllocatorDefault, &audio_format, 0, NULL, 0, NULL, NULL,
                                              &description) == noErr);
        CMBlockBufferRef data = NULL;
        assert(CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, 64, kCFAllocatorDefault, NULL, 0, 64, 0,
                                                  &data) == noErr);
        assert(CMBlockBufferFillDataBytes(0, data, 0, 64) == noErr);
        CMSampleBufferRef sample = NULL;
        assert(CMAudioSampleBufferCreateReadyWithPacketDescriptions(kCFAllocatorDefault, data, description, 8,
                                                                    CMTimeMake(1, 1), NULL, &sample) == noErr);
        [capture->capture_delegate stream:capture->disp didOutputSampleBuffer:sample ofType:SCStreamOutputTypeAudio];
        assert(audio_outputs == 1 && !capture->audio_recovery_waiting_for_samples &&
               pending_recovery_blocks.count == 0);
        assert(capture->audio_recovery_attempts == 1);
        test_clock_ns += 61 * NSEC_PER_SEC;
        [capture->capture_delegate stream:capture->disp didOutputSampleBuffer:sample ofType:SCStreamOutputTypeAudio];
        assert(capture->audio_recovery_attempts == 0);
        CFRelease(sample);
        CFRelease(data);
        CFRelease(description);
        puts(
            "PASS: a real connection-interrupted callback coalesces retries, replaces the failed stream, ignores stale errors and confirms resumed silent audio buffers");

        fail_start = true;
        start_error = interrupted;
        retry_interval_count = 0;
        [capture->capture_delegate stream:capture->disp didStopWithError:interrupted];
        while (pending_recovery_blocks.count)
            run_next_recovery_block();
        assert(capture->capture_failed && capture->audio_recovery_attempts == 3 && !capture->audio_recovery_pending);
        assert(retry_interval_count == 3 && retry_intervals[0] == 1 && retry_intervals[1] == 3 &&
               retry_intervals[2] == 10);
        [capture->capture_delegate stream:capture->disp didStopWithError:interrupted];
        assert(pending_recovery_blocks.count == 0);
        fail_start = false;
        start_error = nil;
        props = obs_properties_create();
        button = obs_properties_add_button2(props, "restart", "restart", reactivate_capture, capture);
        assert(reactivate_capture(props, button, capture) && !capture->capture_failed);
        assert(capture->audio_recovery_attempts == 0);
        obs_properties_destroy(props);
        puts(
            "PASS: sustained sample delivery rearms the budget; repeated connection/start failures use 1/3/10 seconds and exhaust three attempts; manual recovery resets it");

        [capture->capture_delegate stream:capture->disp didStopWithError:interrupted];
        [capture->capture_delegate stream:capture->disp
                         didStopWithError:[NSError errorWithDomain:SCStreamErrorDomain code:SCStreamErrorUserStopped
                                                          userInfo:nil]];
        failed_stream = capture->disp;
        run_next_recovery_block();
        assert(capture->disp == failed_stream && pending_recovery_blocks.count == 0);
        destroy_capture(capture);
        puts("PASS: explicit user stop invalidates queued recovery");

        capture = sck_audio_capture_create(settings, NULL);
        [capture->capture_delegate stream:capture->disp
                         didStopWithError:[NSError errorWithDomain:@"unrelated" code:-3805 userInfo:nil]];
        assert(pending_recovery_blocks.count == 0);
        [capture->capture_delegate stream:capture->disp
                         didStopWithError:[NSError errorWithDomain:SCStreamErrorDomain code:SCStreamErrorUserDeclined
                                                          userInfo:nil]];
        assert(pending_recovery_blocks.count == 0);
        [capture->capture_delegate stream:capture->disp didStopWithError:interrupted];
        run_next_recovery_block();
        sck_audio_capture_update(capture, settings);
        failed_stream = capture->disp;
        run_next_recovery_block();
        assert(capture->disp == failed_stream && !capture->capture_failed);
        destroy_capture(capture);
        puts(
            "PASS: permission and unrelated errors stay stopped, and changed source settings invalidate in-flight inventory");

        capture = sck_audio_capture_create(settings, NULL);
        [capture->capture_delegate stream:capture->disp didStopWithError:interrupted];
        destroy_capture(capture);
        run_next_recovery_block();
        assert(pending_recovery_blocks.count == 0);
        capture = sck_audio_capture_create(settings, NULL);
        [capture->capture_delegate stream:capture->disp didStopWithError:interrupted];
        run_next_recovery_block();
        destroy_capture(capture);
        run_next_recovery_block();
        assert(pending_recovery_blocks.count == 0);
        obs_data_release(settings);
        [pending_recovery_blocks release];
        assert(bnum_allocs() == baseline);
        puts("PASS: source destruction cancels both scheduled and in-flight recovery without a freed-context callback");
#endif
        method_setImplementation(filter_method, original_filter);
        method_setImplementation(stream_method, original_stream);
        method_setImplementation(method, original);
        return 0;
    }
}
