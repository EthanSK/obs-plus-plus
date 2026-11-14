#include "mac-sck-common.h"

const char *sck_audio_capture_getname(void *unused __unused)
{
    return obs_module_text("SCK.Audio.Name");
}

API_AVAILABLE(macos(13.0)) static void destroy_audio_screen_stream(struct screen_capture *sc)
{
    SCStream *stream;
    @synchronized(sc->capture_delegate) {
        stream = sc->disp;
        sc->disp = nil; // Reject late start/output/stop callbacks before releasing the old stream.
    }
    if (stream) {
        [stream stopCaptureWithCompletionHandler:^(NSError *_Nullable error) {
            if (error && error.code != SCStreamErrorAttemptToStopStreamState) {
                MACCAP_ERR("destroy_audio_screen_stream: Failed to stop stream with error %s\n",
                           [[error localizedFailureReason] cStringUsingEncoding:NSUTF8StringEncoding]);
            }
        }];
    }

    if (sc->stream_properties) {
        [sc->stream_properties release];
        sc->stream_properties = NULL;
    }

    [stream release];
}

API_AVAILABLE(macos(13.0)) static void sck_audio_capture_destroy(void *data)
{
    struct screen_capture *sc = data;

    if (!sc)
        return;

    @synchronized(sc->capture_delegate) {
        sc->capture_delegate.sc = NULL; // Pending native callbacks must not read the source after teardown frees it.
    }
    destroy_audio_screen_stream(sc);

    if (sc->shareable_content_available) { // Failed or pending inventory requests still own the semaphore and callback context.
        os_sem_wait(sc->shareable_content_available);
        [sc->shareable_content release];
        os_sem_destroy(sc->shareable_content_available);
        sc->shareable_content_available = NULL;
    }

    if (sc->capture_delegate) {
        [sc->capture_delegate release];
    }
    [sc->application_id release];

    pthread_mutex_destroy(&sc->mutex);
    bfree(sc);
}

API_AVAILABLE(macos(13.0))
static bool init_audio_screen_stream_with_content(struct screen_capture *sc, SCShareableContent *content)
{
    SCContentFilter *content_filter;
    sc->capture_failed = true; // Failed replacement streams must remain retryable, like video capture.

    sc->stream_properties = [[SCStreamConfiguration alloc] init];

    SCDisplayRef (^get_target_display)(void) = ^SCDisplayRef {
        for (SCDisplay *display in content.displays) {
            if (display.displayID == sc->display) {
                return display;
            }
        }
        return nil;
    };

    SCDisplay *target_display = get_target_display();
    if (!target_display) { // A disconnected display or failed inventory refresh cannot construct a valid audio filter.
        MACCAP_ERR("init_audio_screen_stream: Invalid target display ID: %u", sc->display);
        sc->disp = NULL;
        obs_source_update_properties(sc->source);
        return true;
    }

    switch (sc->audio_capture_type) {
        case ScreenCaptureAudioDesktopStream: {
            NSArray *empty = [[NSArray alloc] init];
            content_filter = [[SCContentFilter alloc] initWithDisplay:target_display excludingWindows:empty];
            [empty release];
        } break;
        case ScreenCaptureAudioApplicationStream: {
            SCRunningApplication *target_application = nil;
            for (SCRunningApplication *application in content.applications) {
                if ([application.bundleIdentifier isEqualToString:sc->application_id]) {
                    target_application = application;
                    break;
                }
            }
            NSArray *target_application_array = [[NSArray alloc] initWithObjects:target_application, nil];

            NSArray *empty = [[NSArray alloc] init];
            content_filter = [[SCContentFilter alloc] initWithDisplay:target_display
                                                includingApplications:target_application_array
                                                     exceptingWindows:empty];
            [target_application_array release];
            [empty release];
        } break;
    }
    [sc->stream_properties setQueueDepth:8];

    [sc->stream_properties setCapturesAudio:TRUE];
    [sc->stream_properties setExcludesCurrentProcessAudio:TRUE];
    [sc->stream_properties setShowsCursor:FALSE];

    struct obs_audio_info audio_info;
    BOOL did_get_audio_info = obs_get_audio_info(&audio_info);
    if (!did_get_audio_info) {
        MACCAP_ERR("init_audio_screen_stream: No audio configured, returning %d\n", did_get_audio_info);
        [content_filter release];
        obs_source_update_properties(sc->source);
        return did_get_audio_info;
    }
    int channel_count = get_audio_channels(audio_info.speakers);
    if (channel_count > 1) {
        [sc->stream_properties setChannelCount:2];
    } else {
        [sc->stream_properties setChannelCount:channel_count];
    }

    SCStream *stream = [[SCStream alloc] initWithFilter:content_filter configuration:sc->stream_properties
                                             delegate:sc->capture_delegate];
    @synchronized(sc->capture_delegate) {
        sc->disp = stream;
    }
    [content_filter release];

    //add a dummy video stream output to silence errors from SCK. frames are dropped by the delegate
    NSError *error = nil;
    BOOL did_add_output = [sc->disp addStreamOutput:sc->capture_delegate type:SCStreamOutputTypeScreen
                                 sampleHandlerQueue:nil
                                              error:&error];
    if (!did_add_output) {
        MACCAP_ERR("init_audio_screen_stream: Failed to add video stream output domain=%s code=%ld: %s",
                   error.domain.UTF8String, (long) error.code, error.localizedDescription.UTF8String);
        [sc->disp release];
        sc->disp = NULL;
        obs_source_update_properties(sc->source);
        return false;
    }

    did_add_output = [sc->disp addStreamOutput:sc->capture_delegate type:SCStreamOutputTypeAudio sampleHandlerQueue:nil
                                         error:&error];
    if (!did_add_output) {
        MACCAP_ERR("init_audio_screen_stream: Failed to add audio stream output domain=%s code=%ld: %s",
                   error.domain.UTF8String, (long) error.code, error.localizedDescription.UTF8String);
        [sc->disp release];
        sc->disp = NULL;
        obs_source_update_properties(sc->source);
        return false;
    }
    screen_capture_start_stream(sc);

    obs_source_update_properties(sc->source);
    return !sc->capture_failed;
}

API_AVAILABLE(macos(13.0)) static bool init_audio_screen_stream(struct screen_capture *sc)
{
    os_sem_wait(sc->shareable_content_available);
    SCShareableContent *content = [sc->shareable_content retain];
    os_sem_post(sc->shareable_content_available);
    // Properties refresh can request inventory again; keep a snapshot without holding its semaphore through callbacks.
    bool started = init_audio_screen_stream_with_content(sc, content);
    [content release];
    return started;
}

API_AVAILABLE(macos(13.0)) static void recover_audio_capture(struct screen_capture *sc, NSError *error)
{
    // replayd's connection loss is a failure signal. A quiet meter is valid audio and must never trigger a restart.
    bool connection_lost = [error.domain isEqualToString:SCStreamErrorDomain] &&
                           (error.code == SCStreamErrorFailedApplicationConnectionInterrupted ||
                            error.code == SCStreamErrorFailedApplicationConnectionInvalid);
    sc->audio_recovery_waiting_for_samples = false;
    sc->audio_recovery_samples_since_ns = 0;
    if (!connection_lost) {
        sc->audio_recovery_generation++;
        sc->audio_recovery_pending = false;
        return;  // User stop, permission refusal and unrelated errors must not resurrect capture.
    }
    if (sc->audio_recovery_pending)
        return;
    const unsigned int retry_seconds[] = {1, 3, 10};
    if (sc->audio_recovery_attempts >= sizeof(retry_seconds) / sizeof(retry_seconds[0])) {
        MACCAP_ERR("source='%s': automatic audio reconnect exhausted after %u attempts; use Restart Capture",
                   obs_source_get_name(sc->source), sc->audio_recovery_attempts);
        return;
    }

    unsigned int delay = retry_seconds[sc->audio_recovery_attempts++];
    uint64_t generation = sc->audio_recovery_generation;
    ScreenCaptureDelegate *delegate = sc->capture_delegate;
    SCStream *failed_stream = sc->disp;
    sc->audio_recovery_pending = true;
    MACCAP_LOG(LOG_WARNING, "source='%s': scheduling automatic audio reconnect %u/3 in %u seconds",
               obs_source_get_name(sc->source), sc->audio_recovery_attempts, delay);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) delay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        @synchronized(delegate) {
            struct screen_capture *current = delegate.sc;
            if (!current || current->disp != failed_stream || current->audio_recovery_generation != generation ||
                !current->audio_recovery_pending)
                return;
        }
        // Fetch on the native async API. Waiting for replayd's inventory on the UI or recording thread can freeze OBS.
        [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:NO
                                                   completionHandler:^(SCShareableContent *content, NSError *refresh_error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                @synchronized(delegate) {
                    struct screen_capture *current = delegate.sc;
                    if (!current || current->disp != failed_stream ||
                        current->audio_recovery_generation != generation || !current->audio_recovery_pending)
                        return;  // Manual restart, settings changes and destruction invalidate the queued work.
                    current->audio_recovery_pending = false;
                    if (current->source &&
                        (obs_source_removed(current->source) || !obs_source_enabled(current->source)))
                        return;
                    if (refresh_error || !content) {
                        MACCAP_ERR("source='%s': automatic audio reconnect inventory failed, domain=%s code=%ld",
                                   obs_source_get_name(current->source), refresh_error.domain.UTF8String,
                                   (long) refresh_error.code);
                        recover_audio_capture(current, refresh_error);
                        return;
                    }
                    current->display = CGMainDisplayID();
                    destroy_audio_screen_stream(current);
                    current->audio_recovery_waiting_for_samples = true;
                    init_audio_screen_stream_with_content(current, content);
                    obs_source_update_properties(current->source);
                }
            });
        }];
    });
}

static void sck_audio_capture_defaults(obs_data_t *settings)
{
    obs_data_set_default_string(settings, "application", NULL);
    obs_data_set_default_int(settings, "type", ScreenCaptureAudioDesktopStream);
}

API_AVAILABLE(macos(13.0)) static void *sck_audio_capture_create(obs_data_t *settings, obs_source_t *source)
{
    struct screen_capture *sc = bzalloc(sizeof(struct screen_capture));

    sc->source = source;
    sc->audio_only = true;
    sc->capture_error = recover_audio_capture;
    sc->audio_capture_type = (unsigned int) obs_data_get_int(settings, "type");

    os_sem_init(&sc->shareable_content_available, 1);
    screen_capture_build_content_list(sc, sc->audio_capture_type == ScreenCaptureAudioDesktopStream);

    sc->capture_delegate = [[ScreenCaptureDelegate alloc] init];
    sc->capture_delegate.sc = sc;

    sc->display = CGMainDisplayID();

    sc->application_id = [[NSString alloc] initWithUTF8String:obs_data_get_string(settings, "application")];
    pthread_mutex_init(&sc->mutex, NULL);

    init_audio_screen_stream(sc); // Keep native restart available after a transient add-output or start failure.

    return sc;
}

#pragma mark - obs_properties

API_AVAILABLE(macos(13.0))
static bool audio_capture_method_changed(void *data, obs_properties_t *props, obs_property_t *list __unused,
                                         obs_data_t *settings)
{
    struct screen_capture *sc = data;

    unsigned int capture_type_id = (unsigned int) obs_data_get_int(settings, "type");
    obs_property_t *app_list = obs_properties_get(props, "application");

    switch (capture_type_id) {
        case ScreenCaptureAudioDesktopStream: {
            obs_property_set_visible(app_list, false);
            break;
        }
        case ScreenCaptureAudioApplicationStream: {
            obs_property_set_visible(app_list, true);
            screen_capture_build_content_list(sc, capture_type_id == ScreenCaptureAudioDesktopStream);
            build_application_list(sc, props);
            break;
        }
    }

    return true;
}

API_AVAILABLE(macos(13.0))
static bool reactivate_capture(obs_properties_t *props __unused, obs_property_t *property, void *data)
{
    struct screen_capture *sc = data;
    if (!sc->capture_failed) {
        MACCAP_LOG(LOG_WARNING, "Tried to reactivate capture that hadn't failed.");
        return false;
    }

    @synchronized(sc->capture_delegate) {
        sc->audio_recovery_generation++;
        sc->audio_recovery_pending = false;
        sc->audio_recovery_attempts = 0;  // Explicit user recovery starts a new bounded budget.
        sc->audio_recovery_waiting_for_samples = false;
        sc->audio_recovery_samples_since_ns = 0;
        sc->display = CGMainDisplayID();  // The main display ID can change after disconnect/reconnect.
        screen_capture_build_content_list(sc, sc->audio_capture_type == ScreenCaptureAudioDesktopStream);
        destroy_audio_screen_stream(sc);
        init_audio_screen_stream(sc);
        obs_property_set_enabled(property, sc->capture_failed);
    }
    return true;
}

API_AVAILABLE(macos(13.0)) static obs_properties_t *sck_audio_capture_properties(void *data)
{
    struct screen_capture *sc = data;

    obs_properties_t *props = obs_properties_create();

    obs_property_t *capture_type = obs_properties_add_list(props, "type", obs_module_text("SCK.Method"),
                                                           OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);

    obs_property_list_add_int(capture_type, obs_module_text("DesktopAudioCapture"), 0);
    obs_property_list_add_int(capture_type, obs_module_text("ApplicationAudioCapture"), 1);

    obs_property_set_modified_callback2(capture_type, audio_capture_method_changed, data);

    obs_property_t *app_list = obs_properties_add_list(props, "application", obs_module_text("Application"),
                                                       OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_STRING);
    obs_property_t *reactivate =
        obs_properties_add_button2(props, "reactivate_capture", obs_module_text("SCK.Restart"), reactivate_capture, sc);
    obs_property_set_enabled(reactivate, sc->capture_failed);

    if (sc) {
        switch (sc->audio_capture_type) {
            case 0: {
                obs_property_set_visible(app_list, false);
                break;
            }
            case 1: {
                obs_property_set_visible(app_list, true);
                break;
            }
        }
    }

    return props;
}

API_AVAILABLE(macos(13.0)) static void sck_audio_capture_update(void *data, obs_data_t *settings)
{
    struct screen_capture *sc = data;

    ScreenCaptureAudioStreamType capture_type = (ScreenCaptureAudioStreamType) obs_data_get_int(settings, "type");
    NSString *application_id = [[NSString alloc] initWithUTF8String:obs_data_get_string(settings, "application")];

    @synchronized(sc->capture_delegate) {
        sc->audio_recovery_generation++;
        sc->audio_recovery_pending = false;
        sc->audio_recovery_attempts = 0;
        sc->audio_recovery_waiting_for_samples = false;
        sc->audio_recovery_samples_since_ns = 0;
        destroy_audio_screen_stream(sc);
        sc->audio_capture_type = capture_type;
        [sc->application_id release];
        sc->application_id = application_id;
        init_audio_screen_stream(sc);
    }
}

#pragma mark - obs_source_info

API_AVAILABLE(macos(13.0))
struct obs_source_info sck_audio_capture_info = {
    .id = "sck_audio_capture",
    .type = OBS_SOURCE_TYPE_INPUT,
    .get_name = sck_audio_capture_getname,

    .create = sck_audio_capture_create,
    .destroy = sck_audio_capture_destroy,

    .output_flags = OBS_SOURCE_DO_NOT_DUPLICATE | OBS_SOURCE_AUDIO,

    .get_defaults = sck_audio_capture_defaults,
    .get_properties = sck_audio_capture_properties,
    .update = sck_audio_capture_update,
    .icon_type = OBS_ICON_TYPE_AUDIO_OUTPUT,
};
