// Exercise the built OBS++ audio engine and MKV writer with synthetic stereo inputs.
// Run via test/osx/test-eight-tracks.py. Never load user modules, devices, scenes or profiles.
#import <Foundation/Foundation.h>

#include <obs.h>
#include <util/platform.h>
#include <array>
#include <cassert>
#include <chrono>
#include <cmath>
#include <dlfcn.h>
#include <future>
#include <string>

static_assert(MAX_AUDIO_MIXES == 8 && MAX_OUTPUT_AUDIO_ENCODERS == 8);
static constexpr int rate = 48000;
static constexpr int block = 960;
static constexpr char tone_id[] = "test_stereo_tone";

// Load both generations of routing through the same JSON path as a real scene collection. — GPT-6.3 Astra
static obs_source_t *load_legacy_audio(int type, bool eight)
{
    auto *data = obs_data_create();
    obs_data_set_string(data, "id", tone_id);
    obs_data_set_string(data, "name", "legacy audio");
    obs_data_set_int(data, "prev_ver", MAKE_SEMANTIC_VERSION(32, 2, 2));
    obs_data_set_int(data, "monitoring_type", type);
    obs_data_set_int(data, "mixers", 197);
    if (eight)
        obs_data_set_int(data, "mixer_count", 8);
    auto *source = obs_load_source(data);
    obs_data_release(data);
    assert(source);
    return source;
}

static void check_monitoring()
{
    // Exercise the same compatibility API as obs-websocket, without sending audio to hardware.
    assert(obs_set_audio_monitoring_device("fixture", "obs-test-no-such-output"));
    auto set = reinterpret_cast<void (*)(obs_source_t *, obs_monitoring_type)>(
        dlsym(RTLD_DEFAULT, "obs_source_set_monitoring_type"));
    auto get = reinterpret_cast<obs_monitoring_type (*)(const obs_source_t *)>(
        dlsym(RTLD_DEFAULT, "obs_source_get_monitoring_type"));
    assert(set && get);
    for (bool eight : {false, true}) {
        for (int type : {0, 1, 2}) {
            const uint32_t routes = eight ? 197 : 5;
            auto *source = load_legacy_audio(type, eight);
            for (int round = 0; round < 2; ++round) {
                assert(obs_source_get_audio_mixers(source) == (type == 1 ? 0 : routes));
                assert(obs_source_get_monitoring_enabled(source) == (type != 0));
                assert(get(source) == type);
                if (round == 0) {
                    auto *saved = obs_save_source(source);
                    auto *parsed = obs_data_create_from_json(obs_data_get_json(saved));
                    obs_data_release(saved);
                    obs_source_release(source);
                    obs_wait_for_destroy_queue();
                    source = obs_load_source(parsed);
                    obs_data_release(parsed);
                    assert(source);
                }
            }
            int reported = -1;
            auto changed = [](void *data, calldata_t *event) {
                *static_cast<int *>(data) = (int) calldata_int(event, "type");
            };
            auto *signals = obs_source_get_signal_handler(source);
            signal_handler_connect(signals, "audio_monitoring", changed, &reported);
            set(source, OBS_MONITORING_TYPE_MONITOR_ONLY);
            assert(!obs_source_get_audio_mixers(source));
            if (type != OBS_MONITORING_TYPE_MONITOR_ONLY)
                assert(reported == OBS_MONITORING_TYPE_MONITOR_ONLY);
            set(source, OBS_MONITORING_TYPE_MONITOR_AND_OUTPUT);
            assert(reported == OBS_MONITORING_TYPE_MONITOR_AND_OUTPUT);
            assert(obs_source_get_audio_mixers(source) == routes);
            set(source, OBS_MONITORING_TYPE_MONITOR_ONLY);
            set(source, OBS_MONITORING_TYPE_NONE);
            assert(reported == OBS_MONITORING_TYPE_NONE && obs_source_get_audio_mixers(source) == routes);
            set(source, OBS_MONITORING_TYPE_MONITOR_ONLY);
            obs_source_set_audio_mixers(source, 64);
            assert(reported == OBS_MONITORING_TYPE_MONITOR_AND_OUTPUT);
            set(source, OBS_MONITORING_TYPE_NONE);
            assert(obs_source_get_audio_mixers(source) == 64);
            set(source, OBS_MONITORING_TYPE_MONITOR_ONLY);
            obs_source_set_monitoring_enabled(source, false);
            set(source, OBS_MONITORING_TYPE_NONE);
            assert(!obs_source_get_audio_mixers(source));
            signal_handler_disconnect(signals, "audio_monitoring", changed, &reported);
            obs_source_release(source);
            obs_wait_for_destroy_queue();
        }
    }
    puts("PASS: monitor modes, legacy switch, native route edits and JSON reload");
}

static void check_saved_routes()
{
    for (int mask : {-1, 0, 1, 63, 64, 128, 195, 197, 200, 208, 209, 224, 255}) {
        obs_data_t *old = obs_data_create();
        obs_data_set_string(old, "id", tone_id);
        obs_data_set_string(old, "name", "legacy");
        if (mask >= 0)
            obs_data_set_int(old, "mixers", mask);
        obs_source_t *source = obs_load_source(old);
        obs_data_release(old);
        assert(source && obs_source_get_audio_mixers(source) == (mask & 63u));

        uint32_t explicit_mask = mask & 255u;
        obs_source_set_audio_mixers(source, explicit_mask);
        obs_data_t *saved = obs_save_source(source);
        obs_data_t *parsed = obs_data_create_from_json(obs_data_get_json(saved));
        obs_data_release(saved);
        obs_source_release(source);
        obs_wait_for_destroy_queue();
        source = obs_load_source(parsed);
        obs_data_release(parsed);
        assert(source && obs_source_get_audio_mixers(source) == explicit_mask);
        obs_source_release(source);
        obs_wait_for_destroy_queue();
    }
    puts("PASS: old default and masks, explicit eight-track JSON round trips");
}

static void check_plugin_buffer(obs_source_t *source)
{
    struct {
        audio_output_data rows[6];
        unsigned char guard[sizeof(audio_output_data) * 2];
    } old = {};
    memset(old.guard, 0x5a, sizeof(old.guard));
    auto legacy = reinterpret_cast<void (*)(obs_source_t *, void *)>(dlsym(RTLD_DEFAULT, "obs_source_get_audio_mix"));
    assert(legacy);
    legacy(source, &old);
    for (auto byte : old.guard)
        assert(byte == 0x5a);
    obs_source_audio_mix current = {};
    obs_source_get_audio_mix(source, &current);
    for (int i = 0; i < MAX_AUDIO_MIXES; ++i) {
        assert(current.output[i].data[0] && current.output[i].data[1]);
        if (i < 6)
            assert(old.rows[i].data[0] == current.output[i].data[0]);
    }
    puts("PASS: six-row plugin buffer guard and eight-row getter");
}

static void record(const std::string &path, unsigned mask)
{
    obs_scene_t *scene = obs_scene_create("tones");
    assert(scene);
    std::array<obs_source_t *, MAX_AUDIO_MIXES> sources = {};
    obs_data_t *settings = obs_data_create();
    obs_data_set_string(settings, "path", path.c_str());
    obs_output_t *output = obs_output_create("ffmpeg_muxer", "mkv", settings, nullptr);
    obs_data_release(settings);
    assert(output);

    settings = obs_data_create();
    obs_data_set_int(settings, "bitrate", 500);
    obs_data_set_int(settings, "keyint_sec", 1);
    obs_data_set_string(settings, "preset", "ultrafast");
    obs_encoder_t *video = obs_video_encoder_create("obs_x264", "video", settings, nullptr);
    obs_data_release(settings);
    assert(video);
    obs_encoder_set_video(video, obs_get_video());
    obs_output_set_video_encoder(output, video);
    obs_encoder_release(video);

    unsigned index = 0;
    for (int i = 0; i < MAX_AUDIO_MIXES; ++i) {
        const auto name = "Stereo " + std::to_string(i + 1);
        auto *source = obs_source_create(tone_id, name.c_str(), nullptr, nullptr);
        assert(source && obs_source_get_audio_mixers(source) == 255);
        sources[i] = source;
        obs_source_set_audio_mixers(source, 1u << i);
        assert(obs_scene_add(scene, source));
        if (!(mask & (1u << i)))
            continue;

        settings = obs_data_create();
        obs_data_set_int(settings, "bitrate", 160);
        auto *encoder = obs_audio_encoder_create("CoreAudio_AAC", name.c_str(), settings, i, nullptr);
        obs_data_release(settings);
        assert(encoder);
        obs_encoder_set_audio(encoder, obs_get_audio());
        obs_output_set_audio_encoder(output, encoder, index);
        assert(obs_output_get_audio_encoder(output, index) == encoder);
        obs_encoder_release(encoder);
        ++index;
    }
    assert(!obs_output_get_audio_encoder(output, index));
    check_plugin_buffer(sources.front());
    obs_set_output_source(0, obs_scene_get_source(scene));

    std::promise<int> stoppedSignal;
    auto result = stoppedSignal.get_future();
    auto stopped = [](void *data, calldata_t *event) {
        static_cast<std::promise<int> *>(data)->set_value((int) calldata_int(event, "code"));
    };
    auto *signals = obs_output_get_signal_handler(output);
    signal_handler_connect(signals, "stop", stopped, &stoppedSignal);
    assert(obs_output_start(output));

    // Aitum++ needs a second canvas while the main encoder stays live. — GPT-6.3 Astra
    assert(obs_video_active());
    auto *mainVideo = obs_get_video();
    auto *secondary = obs_canvas_create("secondary", nullptr, PROGRAM);
    obs_video_info portrait = {};
    assert(secondary && !obs_canvas_get_video(secondary) && obs_get_video_info(&portrait));
    portrait.base_width = portrait.output_width = 180;
    portrait.base_height = portrait.output_height = 320;
    assert(obs_canvas_reset_video(secondary, &portrait));
    auto *vertical = obs_canvas_get_video(secondary);
    assert(vertical && vertical != mainVideo);
    assert(video_output_get_width(vertical) == 180 && video_output_get_height(vertical) == 320);
    assert(obs_get_video() == mainVideo && obs_output_active(output));
    puts("PASS: second portrait canvas initialized during main recording");

    const uint64_t start = os_gettime_ns();
    // Keep the generated tones 200 ms ahead of the mixer. Scheduling jitter must
    // not insert gaps or starve the muxer of packets past the stop timestamp.
    constexpr int lead = 10;
    constexpr uint64_t period = uint64_t(block) * 1000000000ULL / rate;
    for (int frame = 0; frame < 165 + lead; ++frame) {
        const uint64_t timestamp = start + frame * period;
        if (frame >= lead)
            os_sleepto_ns(timestamp - lead * period);
        for (int i = 0; i < MAX_AUDIO_MIXES; ++i) {
            float samples[2][block];
            obs_source_audio audio = {};
            audio.frames = block;
            audio.speakers = SPEAKERS_STEREO;
            audio.samples_per_sec = rate;
            audio.format = AUDIO_FORMAT_FLOAT_PLANAR;
            audio.timestamp = timestamp;
            for (int ch = 0; ch < 2; ++ch) {
                const int hz = 300 + 200 * i + 75 * ch;
                for (int j = 0; j < block; ++j)
                    samples[ch][j] = 0.18 * sin(2 * M_PI * hz * (frame * block + j) / rate);
                audio.data[ch] = reinterpret_cast<uint8_t *>(samples[ch]);
            }
            obs_source_output_audio(sources[i], &audio);
        }
    }
    obs_canvas_remove(secondary);
    obs_canvas_release(secondary);
    assert(obs_get_video() == mainVideo && obs_output_active(output));
    obs_output_stop(output);
    // The helper must close the MKV and exit before the stop signal arrives.
    assert(result.wait_for(std::chrono::seconds(45)) == std::future_status::ready);
    assert(result.get() == OBS_OUTPUT_SUCCESS);
    signal_handler_disconnect(signals, "stop", stopped, &stoppedSignal);
    obs_output_release(output);
    obs_set_output_source(0, nullptr);
    // The main canvas retains public scenes until the frontend removes them.
    obs_source_remove(obs_scene_get_source(scene));
    for (auto *source : sources) {
        obs_source_remove(source);
        obs_source_release(source);
    }
    obs_scene_release(scene);
    obs_wait_for_destroy_queue();
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        assert(argc == 4);
        const std::string contents = argv[1];
        assert(obs_startup("en-US", nullptr, nullptr));
        obs_audio_info audio = {rate, SPEAKERS_STEREO};
        assert(obs_reset_audio(&audio));
        obs_video_info video = {};
        const auto gl = contents + "/Frameworks/libobs-opengl.dylib";
        video.graphics_module = gl.c_str();
        video.fps_num = 30;
        video.fps_den = 1;
        video.base_width = video.output_width = 320;
        video.base_height = video.output_height = 180;
        video.output_format = VIDEO_FORMAT_NV12;
        video.colorspace = VIDEO_CS_709;
        video.range = VIDEO_RANGE_PARTIAL;
        video.gpu_conversion = true;
        assert(obs_reset_video(&video) == OBS_VIDEO_SUCCESS);
        for (const char *name : {"obs-x264", "coreaudio-encoder", "obs-ffmpeg"}) {
            const auto plugin = contents + "/PlugIns/" + name + ".plugin/Contents/";
            obs_module_t *module = nullptr;
            assert(obs_open_module(&module, (plugin + "MacOS/" + name).c_str(), (plugin + "Resources").c_str()) ==
                   MODULE_SUCCESS);
            assert(obs_init_module(module));
        }

        obs_source_info info = {};
        info.id = tone_id;
        info.type = OBS_SOURCE_TYPE_INPUT;
        info.output_flags = OBS_SOURCE_AUDIO;
        info.get_name = [](void *) {
            return tone_id;
        };
        info.create = [](obs_data_t *, obs_source_t *source) -> void * {
            return source;
        };
        info.destroy = [](void *) {
        };
        obs_register_source(&info);
        check_saved_routes();
        if (std::stoul(argv[3]) == 255)
            check_monitoring();
        record(argv[2], std::stoul(argv[3]));
        obs_shutdown();
    }
    return 0;
}
