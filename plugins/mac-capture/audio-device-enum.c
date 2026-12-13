#include <CoreFoundation/CFString.h>
#include <CoreAudio/CoreAudio.h>

#include <util/apple/cfstring-utils.h>

#include "audio-device-enum.h"

/* ugh, because mac has no means of capturing output, we have to basically
 * mark soundflower, wavtap and sound siphon as output devices. */
static inline bool device_is_input(char *device)
{
	return astrstri(device, "soundflower") == NULL && astrstri(device, "wavtap") == NULL &&
	       astrstri(device, "soundsiphon") == NULL && astrstri(device, "ishowu") == NULL &&
	       astrstri(device, "blackhole") == NULL && astrstri(device, "loopback") == NULL &&
	       astrstri(device, "groundcontrol") == NULL && astrstri(device, "vbcable") == NULL;
}

static inline bool enum_success(OSStatus stat, const char *msg)
{
	if (stat != noErr) {
		blog(LOG_WARNING, "[coreaudio_enum_devices] %s failed: %d", msg, (int)stat);
		return false;
	}

	return true;
}

typedef bool (*enum_device_proc_t)(void *param, CFStringRef cf_name, CFStringRef cf_uid, AudioDeviceID id);

static bool coreaudio_enum_device(enum_device_proc_t proc, void *param, AudioDeviceID id)
{
	UInt32 size = 0;
	CFStringRef cf_name = NULL;
	CFStringRef cf_uid = NULL;
	bool enum_next = true;
	OSStatus stat;

	AudioObjectPropertyAddress addr = {kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput,
					   kAudioObjectPropertyElementMain};

	/* check to see if it's a mac input device */
	AudioObjectGetPropertyDataSize(id, &addr, 0, NULL, &size);
	if (!size)
		return true;

	size = sizeof(CFStringRef);

	addr.mSelector = kAudioDevicePropertyDeviceUID;
	stat = AudioObjectGetPropertyData(id, &addr, 0, NULL, &size, &cf_uid);
	if (!enum_success(stat, "get audio device UID"))
		return true;

	addr.mSelector = kAudioDevicePropertyDeviceNameCFString;
	stat = AudioObjectGetPropertyData(id, &addr, 0, NULL, &size, &cf_name);
	if (!enum_success(stat, "get audio device name"))
		goto fail;

	enum_next = proc(param, cf_name, cf_uid, id);

fail:
	if (cf_name)
		CFRelease(cf_name);
	if (cf_uid)
		CFRelease(cf_uid);
	return enum_next;
}

static AudioDeviceID *copy_device_ids(UInt32 *count)
{
	AudioObjectPropertyAddress addr = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal,
					   kAudioObjectPropertyElementMain};

	UInt32 size = 0;
	OSStatus stat;
	AudioDeviceID *ids;

	stat = AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &addr, 0, NULL, &size);
	if (!enum_success(stat, "get kAudioObjectSystemObject data size") || !size)
		return NULL;

	ids = bmalloc(size);
	stat = AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, ids);
	if (!enum_success(stat, "get kAudioObjectSystemObject data")) {
		bfree(ids);
		return NULL;
	}

	// Devices can disappear between these calls. Only inspect the IDs actually returned.
	*count = size / sizeof(AudioDeviceID);
	return ids;
}

static void enum_devices(enum_device_proc_t proc, void *param)
{
	UInt32 count = 0;
	AudioDeviceID *ids = copy_device_ids(&count);
	for (UInt32 i = 0; i < count; i++)
		if (!coreaudio_enum_device(proc, param, ids[i]))
			break;

	bfree(ids);
}

struct add_data {
	struct device_list *list;
	bool input;
};

static bool coreaudio_enum_add_device(void *param, CFStringRef cf_name, CFStringRef cf_uid, AudioDeviceID id)
{
	struct add_data *data = param;
	struct device_item item;

	memset(&item, 0, sizeof(item));

	if (!cfstr_copy_dstr(cf_name, kCFStringEncodingUTF8, &item.name))
		goto fail;
	if (!cfstr_copy_dstr(cf_uid, kCFStringEncodingUTF8, &item.value))
		goto fail;

	if (data->input || !device_is_input(item.value.array))
		device_list_add(data->list, &item);

fail:
	device_item_free(&item);

	UNUSED_PARAMETER(id);
	return true;
}

void coreaudio_enum_devices(struct device_list *list, bool input)
{
	struct add_data data = {list, input};
	enum_devices(coreaudio_enum_add_device, &data);
}

// ModMic Wireless receivers without a serial number use the USB location in engine 1's UID.
// Only recognize this known format. Other CoreAudio UIDs are opaque, including serial-based ones.
bool coreaudio_is_modmic_uid(const char *uid)
{
	static const char prefix[] = "AppleUSBAudioEngine:Antlion Audio:Antlion Wireless Microphone:";
	if (!uid || strncmp(uid, prefix, sizeof(prefix) - 1) != 0)
		return false;

	const char *location = uid + sizeof(prefix) - 1;
	size_t digits = strspn(location, "0123456789abcdefABCDEF");
	return digits && digits <= 8 && location[0] != '0' && strcmp(location + digits, ":1") == 0;
}

static bool is_modmic_input(AudioDeviceID id)
{
	AudioObjectPropertyAddress addr = {kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal,
					   kAudioObjectPropertyElementMain};
	UInt32 transport = 0;
	UInt32 size = sizeof(transport);
	if (AudioObjectGetPropertyData(id, &addr, 0, NULL, &size, &transport) != noErr ||
	    transport != kAudioDeviceTransportTypeUSB)
		return false;

	CFStringRef model = NULL;
	addr.mSelector = kAudioDevicePropertyModelUID;
	size = sizeof(model);
	if (AudioObjectGetPropertyData(id, &addr, 0, NULL, &size, &model) != noErr || !model)
		return false;
	bool matches = CFEqual(model, CFSTR("Antlion Wireless Microphone:2F96:0100"));
	CFRelease(model);
	if (!matches)
		return false;

	// A serial-bearing device can be distinguished from this receiver. Never substitute it.
	CFStringRef serial = NULL;
	addr.mSelector = kAudioObjectPropertySerialNumber;
	size = sizeof(serial);
	OSStatus status = AudioObjectGetPropertyData(id, &addr, 0, NULL, &size, &serial);
	if (status == noErr && serial) {
		bool has_serial = CFStringGetLength(serial) > 0;
		CFRelease(serial);
		if (has_serial)
			return false;
	} else if (status != kAudioHardwareUnknownPropertyError) {
		return false;
	}

	addr.mSelector = kAudioDevicePropertyStreams;
	addr.mScope = kAudioDevicePropertyScopeInput;
	return AudioObjectGetPropertyDataSize(id, &addr, 0, NULL, &size) == noErr && size >= sizeof(AudioStreamID);
}

static bool find_moved_modmic(AudioDeviceID *id, char **moved_uid)
{
	UInt32 count = 0;
	AudioDeviceID *ids = copy_device_ids(&count);
	AudioDeviceID match = kAudioObjectUnknown;
	char *candidate = NULL;
	AudioObjectPropertyAddress addr = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal,
					   kAudioObjectPropertyElementMain};
	for (UInt32 i = 0; i < count; i++) {
		CFStringRef uid = NULL;
		UInt32 size = sizeof(uid);
		if (AudioObjectGetPropertyData(ids[i], &addr, 0, NULL, &size, &uid) != noErr || !uid)
			goto fail; // An incomplete list cannot establish uniqueness.
		char *value = cfstr_copy_cstr(uid, kCFStringEncodingUTF8);
		CFRelease(uid);
		if (!value)
			goto fail;
		if (!coreaudio_is_modmic_uid(value)) {
			bfree(value);
			continue;
		}
		if (candidate || !is_modmic_input(ids[i])) {
			bfree(value);
			goto fail;
		}
		candidate = value;
		match = ids[i];
	}

	bfree(ids);
	if (!candidate)
		return false;

	*id = match;
	*moved_uid = candidate;
	return true;

fail:
	bfree(candidate);
	bfree(ids);
	return false;
}

bool coreaudio_get_device_id(const char *uid, AudioDeviceID *id, char **moved_uid)
{
	*id = kAudioObjectUnknown; // A missing UID can return noErr with no device; never reuse a previous ID.
	AudioObjectPropertyAddress propertyAddress = {kAudioHardwarePropertyDeviceForUID,
						      kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};

	CFStringRef cf_uid = CFStringCreateWithCString(NULL, uid, kCFStringEncodingUTF8);
	if (!cf_uid)
		return false;
	AudioValueTranslation translation = {&cf_uid, sizeof(CFStringRef), id, sizeof(AudioDeviceID)};
	UInt32 size = sizeof(translation);

	OSStatus result =
		AudioObjectGetPropertyData(kAudioObjectSystemObject, &propertyAddress, 0, NULL, &size, &translation);
	CFRelease(cf_uid);
	if (result != noErr)
		return false;
	if (*id != kAudioObjectUnknown)
		return true;
	return moved_uid && coreaudio_is_modmic_uid(uid) && find_moved_modmic(id, moved_uid);
}
