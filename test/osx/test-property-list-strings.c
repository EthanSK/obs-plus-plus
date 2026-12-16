/* Run with run-resource-lifetime-tests.sh to check the strings passed to obs-websocket without opening OBS. */
#include <obs-properties.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void)
{
	obs_properties_t *props = obs_properties_create();
	obs_property_t *displays =
		obs_properties_add_list(props, "display_uuid", "Display", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_STRING);
	obs_property_list_add_string(displays, " ", NULL);
	obs_property_list_add_string(displays, "Monitor", "display-id");
	obs_property_list_item_disable(displays, 1, true);
	obs_property_list_insert_string(displays, 1, NULL, NULL);

	assert(obs_property_list_item_count(displays) == 3);
	assert(strcmp(obs_property_list_item_name(displays, 0), " ") == 0);
	for (size_t i = 0; i < 2; i++) {
		const char *value = obs_property_list_item_string(displays, i);
		assert(value && !*value);
	}
	const char *name = obs_property_list_item_name(displays, 1);
	assert(name && !*name);
	assert(strcmp(obs_property_list_item_name(displays, 2), "Monitor") == 0);
	assert(strcmp(obs_property_list_item_string(displays, 2), "display-id") == 0);
	assert(obs_property_list_item_disabled(displays, 2));
	assert(!obs_property_list_item_string(displays, 3));
	assert(!obs_property_list_item_name(displays, 3));
	obs_property_list_clear(displays);
	assert(!obs_property_list_item_string(displays, 0));

	obs_property_t *windows =
		obs_properties_add_list(props, "window", "Window", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
	obs_property_list_add_int(windows, NULL, 42);
	assert(obs_property_list_item_int(windows, 0) == 42);
	assert(!obs_property_list_item_string(windows, 0));
	name = obs_property_list_item_name(windows, 0);
	assert(name && !*name);

	obs_property_t *rates =
		obs_properties_add_list(props, "rate", "Rate", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_FLOAT);
	obs_property_list_insert_float(rates, 0, "Half", 0.5);
	assert(obs_property_list_item_float(rates, 0) == 0.5);
	obs_properties_destroy(props);
	puts("PASS: valid list entries have safe text, blank choices stay blank and invalid lookups return NULL");
	return 0;
}
