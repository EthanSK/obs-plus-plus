# Verified project lessons

## Keep blank property choices safe for obs-websocket

The first macOS Screen Capture display and application entries deliberately
leave the capture target unset. Removing them could select a real target.
The WebSocket list serializer treats each in-range name and string value as
text. Passing a null pointer to it crashed the process in `strlen` while a
stream was active. Both append and insert now store empty text for such
fields. An invalid index or a lookup with the wrong format still returns NULL.

Use `test/osx/run-resource-lifetime-tests.sh` with a configured build and
temporary output directory to exercise the real property API in isolation.
Do not replay the failing display query against a live session.

## ScreenCaptureKit recovery must preserve ownership and failure state

A failed asynchronous inventory refresh must clear the pointer immediately
after releasing the previous `SCShareableContent`. The callback posts the
inventory semaphore on success and failure; destruction must wait on that
semaphore even when the inventory pointer is nil, otherwise the pending callback
can write into freed source state. Stream startup no longer owns a start-event
handle: it uses the asynchronous completion and the delegate lifetime gate below.

Keep capture marked failed while configuring outputs, clear it immediately
before requesting start, and set it on start failure. Do not clear it again in
the success completion: a delegate stop can arrive before that completion.
`NSError` out-parameters are not caller-owned; do not release them on
failure. Audio-only capture needs the same fresh inventory and current main
display identity on retry. A missing display must leave a retryable source, not
construct a filter with nil. Native property callbacks return whether the UI
should refresh, not whether capture resumed; the toolbar must check the updated
failure state rather than call every returned `true` a success.

Retain that context on an initial add-output/start failure too: OBS rejects
properties and updates when the source's context is null. Failed streams can be
cleaned up on the next retry or destruction. Failure logs must use the actual
completion error, with domain/code and `localizedDescription`; optional
`localizedFailureReason` is often nil and hid the reason in controlled tests.

The isolated `test-sck-content-lifetime.m` harness exercises the actual video and
audio implementations with controlled async inventories and real semaphores.
It reproduces failed-refresh ownership and pending-callback teardown without
capturing a display, plus initial add-output/start failure and a subsequent
successful retry and an immediate delegate stop using isolated stream substitutes. This is not proof that
every physical hotplug succeeds.

Live collection switches on 19 October 2026 proved both audio-only and video
ScreenCaptureKit creation blocked the UI in `os_event_wait` while native audio
startup took 43-54 seconds. Keep stream start asynchronous for both variants;
neither a timeout followed by freeing its callback data nor nested UI event
processing is an ownership-safe fix. The common helper retains only the stream
and delegate in the native completion. The delegate's synchronized gate checks
the current stream, ignores replaced-stream callbacks, and is detached before
source destruction. A successful obsolete start is explicitly stopped. Never
hold the delegate gate while calling native start/stop or entering graphics.
Failure is atomic because native callbacks write it while Properties reads it.
Start-request and actual completion logs include elapsed time and native errors;
an accepted async request is not proof capture already started.

The isolated lifetime harness additionally defers native startup indefinitely,
requires creation/destruction to return, then delivers success after source
destruction and stale/current failures after replacement. Late success must stop
the obsolete stream without touching freed source state; stale errors must not
overwrite the replacement's state. These tests use controlled native substitutes,
not real hotplug or proof that Apple's audio services cannot stall again.

Queue Properties and Filters reloads even when the source emits its update on
the UI thread. A direct reload can free the clicked property's controls before
its handler finishes. The Qt harness tests both actual update callbacks and a
closed receiver. Aitum's source enumeration must only retain matching sources;
run inventory queries/restarts afterward, because enumeration holds the source
list mutex also needed by rendering. Retained sources use OBS's existing RAII
ownership, and the isolated Aitum harness checks work happens outside that lock.

## Missing CoreAudio devices are not successful device lookups

CoreAudio's UID lookup returns `noErr` plus `kAudioObjectUnknown` for an absent
UID, as verified with the native HAL. Clear the output ID first and require both
success and a known ID; do not repeatedly query name properties on object zero.
Do not silently substitute a different microphone for a missing saved device.
Balance the copied CFString even when UTF-8 conversion fails, and set `active`
after a successful AudioUnit start so normal teardown actually stops that unit.
The native/stubbed regression harness tests absent UID/default input, repeated
retries, successful reconnection, name ownership, and start/stop state.

The original CoreAudio creation and update initialized the device synchronously
on their caller; scene-collection loading calls creation on the UI thread. A live
process sample showed the entire interface waiting in `AudioOutputUnitStart` and
CoreAudio's `StartAndWaitForState` while Metal rendering continues normally.
Confirm that boundary with a process sample and the gap before the device's
initialized log; stable memory and continuing rendering do not establish a
responsive interface. The health timer also runs on the UI thread, so its silence
during this wait does not mean the process exited. Diagnose the audio-service
delay separately from the inherited OBS blocking-start behavior; neither a
nearby Bluetooth event nor the selected renderer establishes its cause.

Keep all AudioUnit setup/start/stop/retries on one persistent joinable worker per
source. Create/update submit independent copied settings and the caller's speaker
layout; materialize `device_id` and `enable_downmix` because `obs_data_apply`
copies only user values, not registered defaults. Keep configured IDs separate
from resolved default IDs so channel-map settings and monitoring dedup stay
consistent. Coalesce newer queued settings, signal the event inside the state
lock, and never hold that lock over Apple calls or waits.

Destroy closes a source gate and requests stop without joining a blocked worker.
Audio callbacks use the gated raw source pointer, not source references that can
trigger destruction on the realtime thread. Retain the worker context until
AudioUnit teardown completes; property listener blocks use a private serial
queue that teardown drains after removal. Only publish ready channel metadata
when no newer update/restart is pending, and refresh Properties on a queued UI
task whose pending count prevents its context from being freed early. That UI
task must acquire a checked weak-source reference: last-reference release can
precede deferred source destruction, so the gate alone cannot prove the source
is still alive. Never acquire or release source references on the audio thread.

Reap only finished workers during normal source changes. Final `free_type_data`
shutdown must close gates and stop live workers too: libobs destroys leftover
sources only after that hook, so simply joining live retry workers deadlocks.
Join before core audio and module locale teardown, retaining a closed context
for queued UI work or a leftover source's later destroy. This final barrier still
cannot safely cancel an indefinitely blocked Apple call. Properties device
enumeration and ScreenCaptureKit audio initialization remain separate synchronous
paths; the microphone worker does not fix those or diagnose the macOS HAL delay.

The CoreAudio harness runs actual worker code with controlled AudioUnit stubs:
blocked create/update/destroy, late audio suppression, queued-notification drain,
rapid channel-map Properties changes, defaults, configured output IDs, automatic
retry, live-context shutdown, expired-source UI refreshes, 25 blocked-source
removals and 100 create/destroy cycles. AddressSanitizer and ThreadSanitizer coverage is isolated from the live
app; it does not establish physical-device recovery or installed-runtime safety.

## CPU accounting must use one cumulative whole-task query

Separate Mach reads of live-thread and terminated-thread CPU totals can count
an exiting thread twice in one sample and then return a negative next delta.
A negative diagnostic sample was observed in a long OBS session; the exact
historical interleaving was not captured. Use one `getrusage(RUSAGE_SELF)` query
of cumulative task CPU time instead, preserving OBS's existing core normalization
and measurement interval. The deterministic `test-cpu-usage.py` harness reproduces
the old accounting transition and checks query-failure baseline handling. This
changes reporting, not encoder scheduling or an actual stream's CPU allocation.

Apple's current XNU `calcru` obtains CPU time from `recount_task_times`, whose
counters accumulate task lifetime usage rather than separately summing live and
terminated threads. See Apple's `bsd/kern/kern_resource.c`, `osfmk/kern/recount.c`
and `doc/observability/recount.md`. The isolated test verifies OBS's sampling
arithmetic, not kernel-wide atomicity; do not claim all platforms or historical
XNU versions provide the same implementation.

## Check capture-card USB speed before changing the renderer or source

The Live Gamer Ultra 2.1 can reconnect as a USB 2.0 device: IORegistry reports
`UsbLinkSpeed = 480000000`, OBS sees `Live Gamer Ultra 2.1-Video` with an
`0x110...` device ID, and its available capture format is limited to 1280x720
at about 30 FPS. This combination recurred while OpenGL was selected; it is
not evidence of a Metal rendering failure.

The earlier physical recovery reseated only the Mac-to-card USB-C data cable,
restoring a 5 Gbps link, an `0x200...` identity and 3440x1440 at 60 FPS NV12.
Recheck the live USB speed and advertised formats after reconnection before
reselecting the existing OBS source's device. Do not recreate the source,
save the degraded format as a fix, disturb HDMI or reset unrelated USB devices
and mounted recording drives. The cable/port problem still needs physical
verification; a restart or a different renderer cannot establish that recovery.

The empty first Device entry in the modern macOS video-capture source is the
deliberate no-device option (`device = ""`), not an unnamed capture card.
`properties_update_device` adds that option before named AVFoundation devices;
a missing saved nonempty ID is a separate disabled entry. Check the actual
source setting and macOS device inventory before treating a blank selection
as a stale camera registry. Cached `device_name` can remain populated even
when no device is selected. Reopening Properties refreshes discovery, but
cannot supply high-resolution formats that the USB 2.0 endpoint does not
advertise. Preserve the existing source and only rebind its device and format
after verifying the intended endpoint has returned.

On this Live Gamer Ultra 2.1 the video ID combines the USB location with
vendor/product 07ca:2553. Changing ports changed the location even with a
healthy 5 Gbps link. The USB serial stayed the same. The fast capture source
learns a fingerprint on a successful exact selection, then requires that
unique fingerprint and the saved mode to follow the card to a different port.
A legacy scene with a missing device and no fingerprint needs a confirmed
selection first. Check the active input, program picture and recording status
independently. A running muxer does not prove the screen is visible.
Run `test/osx/run-resource-lifetime-tests.sh` with the build and a disposable
output directory for simulated moves, delayed formats and conflicting choices.

The card's internal RGB/HID hub can also appear as `USB 2.0 Hub@00100000`
(Terminus `1a40:0101`) while video is working over a separate SuperSpeed
endpoint. Do not identify that hub as Ethan's external dock or HDMI splitter
from its name alone; inspect the video device's actual `UsbLinkSpeed` and
compare the full topology. Both modern and legacy video-capture sources read
`AVCaptureDevice.formats`; if independent AVFoundation discovery also lacks
the high-resolution modes, switching OBS source implementations cannot add
them. A degraded USB link establishes the negotiated state, not which cable,
connector, firmware or host-controller condition caused it.

A targeted software USB reconnection is possible, but API success does not
prove high-speed recovery. On this Mac, an ordinary `IOUSBHostDevice` client
with `IOUSBHostObjectInitOptionsNone` could call `resetWithError:` for the
uniquely identified video device without administrator authorization, device
capture or device seize. OBS logged its disconnect and reconnect and IORegistry
created a new device object, yet the link remained 480 Mbps and independent
AVFoundation discovery still advertised at most 1280x720. Audit every output
before this interruption, preserve source settings, and verify both USB speed
and formats afterward; do not equate a logical reset with removing device power
or repairing the physical SuperSpeed connection.

The successful 4 October 2026 recovery required physical USB-C reconnection
first, then an OBS source rebind. IORegistry returned to 5 Gbps and independent
AVFoundation discovery again advertised 3440x1440 at 60 FPS and 4K modes, while
the existing source still held the old device ID and degraded 720p format.
Resolve the current video endpoint's actual unique ID instead of hardcoding
the historical `0x110...` or `0x200...` prefixes. Update only that existing
source's device and format; keep its transforms, filters and scene references.

For `macos-avcapture-fast`, select the enabled `supported_format` value returned
by OBS's live properties list after rebinding the device, plus that native
format's actual frame-rate rational. Do not invent the encoded format string,
leave a previously degraded format selected, or change the canvas frame rate
to match the capture input. This recovery used 3440x1440 NV12 at approximately
60 FPS while preserving the 3440x1440 canvas at 30 FPS. Allow the first frame to
arrive before checking: an immediate source screenshot returned render error
702, but later source and program-scene screenshots verified the desktop
picture and existing webcam overlay. Active/showing flags and a configured
capture log alone are not proof of captured frames. This fixes the recovered
session, not the underlying reason the USB link negotiated down to 480 Mbps.

## A connected USB card can still be missing from macOS video

On 14 December 2026 the saved Live Gamer Ultra 2.1 fingerprint, port, 5 Gbps
link and 3440×1440 mode all matched. Before OBS launched, UVCAssistant logged
`Exclusive open of usb object failed` on the card's streaming interface.
AVFoundation then had no camera for that ID. A saved device name alongside
empty format and frame-rate lists can therefore survive an OBS restart.

Compare the USB inventory, macOS camera list and live OBS source dimensions.
If USB sees the card but macOS video does not, coordinate a brief display
interruption and reseat only the card's USB data cable in the same port,
leaving HDMI and the dock alone. Wait for macOS to list the camera. If the
selection was cleared, reselect the card in the existing source. Confirm the
saved mode, picture in program and new recorded frames. This restored video
without restarting OBS or interrupting the recording. The log did not identify
the competing client. G Hub was attached both before and after recovery.
Connection timing remains unproven. An August recovery also succeeded after
reseating the card's data cable. The October case above additionally required
a new port ID and format.

## Verify canvas history without changing a live scene

Run `bash test/osx/run-canvas-undo-tests.sh BUILD_DIR TEMP_OUTPUT_DIR [APP]`
with the configured build and, optionally, the staged app. The offscreen
Qt test uses the production history with real libobs scenes. Compare group
positions with their captured coordinates. A group's starting position can
be a fraction of a pixel away from zero. Detach test scenes from the main
canvas before shutdown and drain the destruction queue with both clocks
running. Otherwise the test can race parent and child destruction on exit.

## Keep the Metal drawable pool around the full preview frame

OBS upstream merged PR #13664 into its 33.0 development line on 17 September
2026, but this OBS++ checkout based on 32.2.2 did not contain it. The
`CVDisplayLink` callback in `MetalDevice.blitSwapChains()` acquires
`CAMetalDrawable` objects through `nextDrawable()`; an autorelease pool starting
after that call cannot drain those drawables. Keep the upstream change together:
the pool encloses drawable acquisition, blit, presentation and command-buffer
commit. Present each collected drawable after ending the encoder and before
committing the buffer.

The August 2026 Metal incident grew to tens of gigabytes of IOSurfaces even
after recording stopped; OpenGL avoided that observed growth at a preview cost.
This focused backport addresses that path, not the separate September
WindowServer IOSurface exhaustion or capture-card USB/device-ID failures.
Build success does not establish installed-runtime safety: switch from OpenGL
only after live outputs are idle, then verify rendering and bounded
`IOSurfaceSharedEventReference`/drawable growth over a representative session.

## Verify the installed executable separately from capture plug-ins

The combined stream-status change (`3022d4b9d`) lives in the OBS++ executable,
not Aitum++ or the macOS capture plug-ins. Updating those plug-ins does not
install the bottom-bar change. An app version, a source commit, or a successful
restart does not prove that the running executable contains the patch.

For the 10 September 2026 Twitch-only report, the built executable contained
`GetActiveStreamOutputs`, but the installed executable did not; the two SHA-256
hashes also differed. Read-only OBS WebSocket and Accessibility checks confirmed
an active Aitum Twitch output and built-in recording, while the bottom bar
showed no bitrate or dropped frames. The earlier source fix was already built
and pushed; installation was still outstanding.

Before replacing the app, compare the candidate and installed bundle, verify
the external plug-ins and recheck both built-in and Aitum outputs. Built-in
stream status alone cannot establish that OBS is idle.

After an authorized restart, test Twitch-only, built-in plus Aitum, and no
streaming output: active bitrates and dropped-frame values use ` + ` separators,
tooltips identify each output, and recording is not counted as a stream.
These installed-runtime acceptance checks remain distinct from source review,
symbol/hash comparison, and signature verification.

## Reveal saved recordings without parsing the displayed message

Pass the actual saved path from both recording-stop and file-split callbacks to
`OBSBasicStatusBar::showRecordingSaved`. The label can be clipped and translated,
so its visible text is not a reliable path source. Encode the file URL and escape
both link text and tooltip HTML; filenames can contain quotes, ampersands, angle
brackets, percent signs and non-ASCII characters. Use Finder's native file
selection API rather than opening the recording in its default player.

Ordinary messages and timeout clearing must remove the previous link interaction
and tooltip. The release build and isolated Qt/Finder check on 14 September 2026
verified exact-file selection and the existing ten-second timeout without
interrupting OBS. This is not installed-runtime acceptance; installation was
deferred while the existing OBS recording was active.

An earlier executable-only update invalidated the Info.plist signature.
Copying the matching Info.plist still broke the resource seal. OBS 33 loads
core modules by a generated list and a missing binary can stop that scan early.
Use the complete signed app and the installation checks in [SETUP.md](SETUP.md).
Check the actual user plug-ins against the new libraries. OBS 33 removed
several older image functions, so testing only the plug-in file names is insufficient.

The 33 browser submodule owns its helper plist and entitlements. Xcode supplies
the helper names and IDs. Check all four against the shipped executable.
Resolve cached Qt and dependency directories from CMakePresets.json because
an older checkout can retain several different versions in the same folder.

## Balance macOS capture and encoder ownership on failure and teardown

VideoToolbox retains submitted input buffers for as long as encoding needs them.
Release OBS's input ownership after submission, including rejected submissions;
do not depend on a successful asynchronous callback to release it. Save a newly
created compression session before configuring it so normal teardown can clean
up after a configuration failure. Return a creation error before using the
session, and return false (not a nonzero OSStatus) from a failed boolean helper.

CMSimpleQueue stores pointers without managing their lifetimes. Release a
retained sample if enqueue fails, and drain/release remaining samples and the
queue after compression-session invalidation has ended callbacks.

Both screen-capture paths separately retain the incoming and previously displayed
IOSurface. When those references point to the same surface, skipping the texture
rebind must still release the replaced ownership and decrement its use count.
Pointer equality does not make independently acquired references interchangeable.

Run the isolated regression suite against an existing RelWithDebInfo build:

```sh
test_output_dir=$(mktemp -d)
bash test/osx/run-resource-lifetime-tests.sh build_macos.noindex "$test_output_dir"
```

The suite calls the actual encoder/capture implementation with controlled failure
paths and real CoreMedia/IOSurface objects. It also runs six tiny software H.264
sessions, including teardown with pending frames. It does not launch OBS, capture
the display, use a hardware encoder, or touch live outputs. Passing it is not
installed-runtime acceptance or proof of the cause of a system-wide leak.

## Distinguish WindowServer loss from the earlier Metal preview leak

The September 2026 crash sequence showed WindowServer exhausting the system
IOSurface limit, followed by an OBS OpenGL/AppKit surface-binding exception.
Compare incident timestamps inside reports rather than their filenames, which
can reflect later report generation. Verify the renderer in the actual crashed
process: the earlier Metal drawable leak cannot explain an OpenGL-only stack.
An app reporting allocation failures can be a victim; establish the owner of
the growing surface group before attributing the system-wide leak to that app.

## Keep failure diagnostics bounded and distinguish their scope

`[OBS++ health]` snapshots use the existing CPU timer, which runs independently
of the built-in stream and also covers Aitum-only streaming. Snapshots continue
while all outputs are idle because the August Metal drawable leak persisted after
recording stopped. Limit them to every 30 seconds: process CPU/resident memory,
macOS physical footprint, rendering and main-canvas encoding counters, plus each
stream's cumulative bytes, network drops, frame count, congestion and reconnect
flag. Compare successive timestamped snapshots for rates, respecting counter
resets at reconnects. Aitum recordings are not counted as network streams. Process
footprint can expose retained OBS drawables that resident memory misses, but
these metrics do not identify the owner of system-wide IOSurface allocations.

Reuse the CPU timer's existing sample: `GetCPUUsage()` changes its measurement
baseline, so a second immediate query produces a misleading diagnostic value.
Never log stream settings, URLs, keys, tokens or frame contents for this feature.
Existing OBS log retention remains authoritative; no extra telemetry files or
background process are needed.

The CPU timer can run during startup error dialogs before graphics/video setup
succeeds. Do not enumerate outputs before `obs_initialized()`, or call
`obs_get_video()` before `obs_get_video_info()` confirms the main mix exists.
Mark absent video counters explicitly with `main_video_available=0`; zero
counters in that state are unavailable data, not successful encoding.

VideoToolbox callback failures and ScreenCaptureKit texture failures log the
first event and at most one further report per 30 seconds per instance, retaining
cumulative counters for teardown. Distinguish encoder-dropped frames, callback
errors and full sample queues from RTMP network drops. Capture texture failures
include source/display/surface identity and dimensions, not image contents.

Run `python3 test/osx/test-output-health-logging.py` for deterministic coverage of
the actual health logger/enumerator with read-only OBS stubs; the native ownership
suite additionally tests callback/texture failure throttling. Neither substitutes
for verification of the installed build after a safe restart.

## Keep RTMP connection-worker ownership separate from running state

Stopping during reconnection can call `pthread_join(connect_thread)` while that
worker is still connecting. The old worker detached itself before returning
because Stop had not yet set the stop event. On macOS, that detach can strand the
waiting join indefinitely: a live hang sample showed the UI inside this join,
while network sending and recording continued. A native join/self-detach probe
reproduced the hang without running OBS or changing network settings.

Keep connection workers joinable. Reap the previous attempt before replacing its
handle on reconnect, and reap it on Stop and destruction, including early
connection errors. The joinable flag records owned thread resources, not whether
the worker is still running. Always clear the separate connecting flag on every
exit and after thread-creation failure. Event logs before and after the Stop wait
identify this boundary without adding per-frame logs or a watchdog.

Run `python3 test/osx/test-rtmp-connect-stop.py` for native thread coverage of the
Stop/finish overlap, repeated attempts, early errors and creation failure. This
fix does not remove the existing wait for an in-flight network connection or
prove that Wi-Fi is stable. Correlate RTMP timestamps with macOS Wi-Fi roam events
and bounded gateway latency checks before attributing disconnects to an encoder
or memory leak; a reconnect alone is not evidence of either.

## Show the local release date, not upstream or launch time

The title suffix uses the local source commit's full timestamp, embedded by CMake
in `ui-config.h`; it does not query Git, GitHub or the clock while OBS is running.
The Git HEAD reflog is a configure dependency so a later local commit updates the
metadata during an incremental build, including plug-in-only changes. Build and
install a committed release; a source archive without Git must explicitly supply
`OBS_PLUS_PLUS_RELEASE_TIMESTAMP` in ISO 8601 form with a timezone. Display it in
the Mac's local time, including hours, minutes and timezone so same-day releases
can be distinguished. Do not replace it with the app's
launch time, installation file timestamp or an upstream OBS tag date.

`test/osx/test-release-title.py` checks the actual title method with Qt, preserving
Studio/safe/portable/profile/scene text and appending the date and time once,
including timezone conversion and date rollover, plus CMake metadata refresh
after a new same-day source commit. The installed title still requires
an authorized restart and native UI readback; do not interrupt live outputs just
to check the label.

When reconfiguration reports imported library include paths inside a removed
Xcode SDK, refresh only the affected CMake cache entries (CURL, Iconv, OpenGL and
ZLIB here) against the SDK reported by `xcrun --sdk macosx --show-sdk-path`.
Also set `CMAKE_OSX_SYSROOT` to that SDK and check CMake's generated compiler
metadata. If its implicit include directories still name the removed SDK, move
only the stale `CMakeCCompiler.cmake` and `CMakeCXXCompiler.cmake` files into a
recoverable backup and reconfigure to rediscover them. Otherwise CMake can put
the new SDK's C headers before libc++ and break `<cstddef>` or `<cfenv>`. Preserve
the build cache and its existing feature, dependency and signing choices.
Do not change source include paths or recreate the removed SDK directory.

## Keep new macOS app output out of Spotlight

The macOS CMake preset and CI consumers use `build_macos.noindex` for newly
generated apps. Preserve existing `build_macos` caches and artifacts; changing
the future output path does not migrate them or require an installed-app restart.
Retained release `.xcarchive` and `.dSYM` output belongs in `release-symbols/`,
outside `.noindex`, so Spotlight can still locate symbols for crash reports.

## Scene-collection crashes can originate in Qt's cursor conversion

Two 19 October 2026 crash reports entered `OBSBasic::ClearSceneData()` and
crashed in `setCursor(Qt::WaitCursor)`, before source cleanup. The stack ended
in `QImage::toCGImage`, `CGImageCreate`, `CGColorSpaceGetType`, and a CoreFoundation
pointer-authentication trap. This is not evidence of an SCK callback, Metal,
or another application's interference.

Bundled Qt 6.11.1 contains QTBUG-147602: `qt_mac_cgImageFormatForImage` returns a
raw color-space pointer after its local owning `QCFType` has released it.
Qt upstream commit `08e464f8559719662c5b2207d1d4c84c251eca07` fixes the returned
format's ownership. Keep the normal busy cursor and source-cleanup sequence;
backport the library fix instead of skipping scene cleanup or hiding the cursor.

`cmake/macos/build-qt-colorspace-fix.sh QT_PREFIX WORK_DIR.noindex` downloads
checksum-pinned Qt 6.11.1 source and upstream patches, builds QtGui and Cocoa,
and produces `WORK_DIR.noindex/patched-qt.noindex`. It leaves the original Qt
dependency and all other Qt libraries unchanged. Configure OBS with that prefix
first in `CMAKE_PREFIX_PATH`. `qt-colorspace-safety.cmake` checks the actual QtGui
selected during configuration, preventing a future build from silently shipping
the old library again.

Run `test/osx/run-qt-colorspace-test.sh QT_PREFIX OUTPUT_DIR [RUNTIME_FRAMEWORK_DIR]`
against both the candidate and installed frameworks. The isolated test interposes
CoreGraphics creation and CoreFoundation release only in its own process. Ordinary
image conversion can appear successful because macOS caches color spaces; this
test checks ownership before `CGImageCreate` and requires instrumentation to be
active. The original installed Qt failed that deterministic check.

A separate live scene-switch sample blocked the main thread in `AudioOutputUnitStart`
from `coreaudio_create`. The installed September capture plug-in lacked the
already committed `a43fb55a3` worker fix, while the October build contained it.
Audit the capture plug-ins in the matched bundle as well as the executable and
QtGui. Fixing the cursor crash alone cannot resolve synchronous CoreAudio startup.

## RTMP Stop must expire without another encoded packet

A paused or stalled encoder can leave an active RTMP sender waiting on an empty
packet semaphore. Graceful Stop originally did not wake that wait, and its
existing shutdown deadline was checked only after dequeuing a packet. The native
actual-source regression hangs beyond a one-second configured deadline on that
implementation; forced Stop and ordinary packet draining alone did not expose it.

Wake the sender on graceful Stop as well as forced Stop. Use the existing
shutdown deadline with a timed semaphore wait only while stopping, including
when no packet is available. Normal streaming retains its blocking semaphore
wait. This does not bound a native socket write, DNS lookup, connection attempt,
or encoder teardown that is already executing. Do not claim it fixes every
post-suspension delay or every remaining thread-ownership race.

`test-rtmp-starved-stop.py` exercises the actual send/Stop code with controlled
packet delivery. `test-semaphore-timedwait.py` separately tests real Mach
semaphore timeouts, zero-duration waits, retained permits and delayed posting.
The Windows and other POSIX implementations use their native timeout APIs but
are not runtime-tested by the macOS harness. Ship libobs and obs-outputs together:
the plug-in now needs the exported `os_sem_timedwait` symbol.

## Invalidate a closed RTMP socket immediately

On a failed write, librtmp calls `RTMPSockBuf_Close` before `RTMP_Close`. Leaving
the socket number valid lets the second cleanup write to or close it again. A
native regression proves that another file reusing that descriptor gets closed.
Clear ownership to `INVALID_SOCKET` before closing the saved socket, preserving
the close result and existing TLS cleanup. `test-rtmp-socket-close.py` verifies
reused-descriptor survival and exactly-once TLS cleanup with actual file handles.
The incident's errors 32 then 9 match this path, but descriptor reuse in that
particular incident was not captured.

Health snapshots include `sample_gap_ms` using the existing 30-second logger.
A large gap can reflect process suspension, a blocked interface or another delay;
it is not by itself proof of memory-pressure suspension or a memory leak.
Do not simply cap the frame count in `video_sleep` after a long pause: video
timestamps advance by encoded-frame count and audio by sample count, so dropping
only one side's catch-up would desynchronize recordings. Joint audio/video
discontinuity recovery remains separate from these verified Stop/socket fixes.

## Wake the recording muxer when its file writer fails

The recording helper's file writer can exit while the muxer waits on a full
queue. OBS then blocks writing to the helper's pipe, which can hold up encoder
teardown and keep Stop or Quit from completing. In the 10 November 2026 hang,
the live samples showed that wait chain, the helper had no recording file open,
and the recording stopped growing hours before the UI stopped showing it as
active. The recording volume was nearly full. The original write errno was
unavailable, so low space is the likely trigger for that incident.

Publish the file error and signal the buffer-space event under the same mutex
the muxer uses to check the error and arm its wait. A wake without a repeated
error check can send the muxer straight back to sleep. An error check outside
that mutex can let the muxer erase the writer's final wake-up. The existing
output failure path handles the failed pipe when the helper exits.

`test/osx/test-ffmpeg-mux-file-error.py` drives the real worker and queue with
an injected `ENOSPC`. It checks an already waiting muxer, a muxer about to wait,
and successful disk writes. The old code hangs with the producer already
waiting. This fix covers writer errors that return, rather than a kernel disk
write that never returns.

## ScreenCaptureKit connection loss needs source-level audio recovery

The 13 November 2026 replayd crash was followed three milliseconds later by
SCStreamErrorFailedApplicationConnectionInterrupted (-3805). The audio source
marked capture_failed and recording continued with silent system audio.
The canonical private investigation is
~/.codex/repair-notes/obs-plus-plus/2026-11-14-system-audio-capture/report.md.
Its installed Apple-binary evidence identifies a notification-registration
limit trap and a replayd thermal-monitor token-overwrite pattern. It does not
identify which client created most capture sessions.

Audio capture now handles ScreenCaptureKit connection-invalid/interrupted errors
with at most three native source reconnect attempts, after 1, 3 and 10 seconds.
A minute of resumed audio sample delivery rearms that budget. Starting a stream
alone is not evidence that samples resumed, and zero-valued samples are valid
silence. Explicit manual restart/settings updates cancel older queued work and
reset the budget. Permission, user-stop and unrelated-domain errors cancel
automatic recovery.

Fetch replacement shareable content asynchronously and construct the existing
audio filter with that retained inventory. Never wait for replayd inventory on
the UI/recording thread in automatic recovery. The normal synchronous wrapper
takes its own retained content snapshot and releases the inventory semaphore
before start/properties callbacks. The delegate lifetime gate, expected stream
identity and recovery generation prevent delayed work from accessing a destroyed
source or replacing newer manual/settings work. This changes only
sck_audio_capture; video, microphone capture and output state retain their owners.

test/osx/test-sck-content-lifetime.m injects real native-domain error codes into
the actual delegate, controls inventory/start/dispatch completions, and checks
coalescing, 1/3/10 timing, exhausted/manual recovery, silent audio delivery,
budget rearming, settings changes, user stop, permission refusal and destruction.
Run it through test/osx/run-resource-lifetime-tests.sh with an existing build.
Its native ABI load check and simulated callbacks do not prove that Apple's
daemon will never crash again; a live daemon crash must not be induced during
Ethan's recording.

## Menu-bar identity must use the running app's bundle version

The tray's first action reads the macOS app's
`CFBundleShortVersionString` through Core Foundation. `GetVersionString(false)`
is the fallback for other platforms or missing metadata. The library version can
differ from the installed package version. Keep the existing actions and signal
connections after the identity row, and use the localized `Quit OBS++` action.
A Qt fixture with different bundle and library versions verifies that distinction.
The name/version row always shows the main window through `SetShowing(true)`,
restores a minimized window, and raises/activates it. Keep the separate Show/Hide
action as a toggle; clicking the identity row again must not hide OBS or touch outputs.

## Eight recording tracks and six-track compatibility

A six-track scene can store a mask like 197 for a source assigned to tracks
1 and 3. Bits 6 and 7 were unused and often set. Restrict unmarked sources to
the low six bits on load. Save the supported mixer count per source so a
round trip preserves deliberate assignments to 7 and 8. Check the marker on
each source because one collection can include imported sources.

The old exported audio mix getter writes into a caller-owned six-row buffer
in existing plug-ins. Keep that symbol bounded and direct newly compiled
callers to the eight-row getter. External plug-ins built for six tracks can
still be limited to six in their own mixers. Rebuild the bundled modules
together with libobs.

Run `python3 test/osx/test-eight-tracks.py BUILD_DIR NEW_TEST_DIR` with a
RelWithDebInfo build, Xcode, NumPy, ffmpeg and ffprobe. The fixture loads the
built libraries and selected modules with synthetic inputs, checks the legacy
buffer and scene round trips, and decodes five MKVs to verify stereo, names
and slot order. It removes the test scene from the main canvas before releasing
its final references, just as the frontend does during collection cleanup.

## A macOS 27 status menu can open without a mouse click

If an OBS++ crash report shows `-[NSEvent clickCount]` under the Cocoa platform
plugin and an NSStatusItem menu tracking notification, inspect the exception
backtrace. AppKit may have advanced to a different event before opening the
menu. Qt 6.11.1 assumed a mouse event and raised an exception. Backport Qt's
[mouse-event helper](https://github.com/qt/qtbase/commit/23289c1be0cb1d5c371e5cdbff282f6c3185223d)
and [activation fix](https://github.com/qt/qtbase/commit/6192d9edd00caa14ed6b67c32c0cd8cfe95cf815).
The patched QtGui alone is insufficient because packaging resolves the Cocoa
plugin relative to QtCore. See SETUP.md. Verify the shipped plugin with
`bash test/osx/run-qt-tray-test.sh QT_PREFIX OUTPUT_DIR APP_CONTENTS_DIR`.
This drives both real delegate callbacks in a separate process with no menu
or input on the desktop.

Measure the crash prompt and the following startup separately. The Stats dock
is constructed even when hidden. A recording volume's capacity lookup can
block, so keep the display probe off the UI thread and separate from recording
safety checks. Run `bash test/osx/run-stats-disk-space-test.sh QT_PREFIX OUTPUT_DIR`
for delayed, stale and cancelled delivery. A matching time gap in a log is
insufficient to attribute an entire launch stall without a stack sample.
