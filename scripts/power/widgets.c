#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
/* MATCH */
int main(void) {
	assert(!rw_maps_quiet("xmaps_quiet=1 maps_quiet=11 maps_quiet=0"));
	assert(!rw_chrono_match_blocked_widget_bundle_id_v57("GeneralMapsWidget", false, false));
	g_quiet_maps_widget = rw_maps_quiet("-v maps_quiet=1 cpus=7");
	assert(rw_chrono_match_blocked_widget_bundle_id_v57("GeneralMapsWidget", false, false));
	assert(rw_chrono_match_blocked_widget_bundle_id_v57("GeneralMapsWidget.appex", false, false));
	assert(!rw_chrono_match_blocked_widget_bundle_id_v57("GeneralMapsWidget", false, true));
	assert(!rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.Maps", false, false));
	assert(!rw_chrono_match_blocked_widget_bundle_id_v57("OtherGeneralMapsWidget", false, false));
	puts("PASS opt-in GeneralMapsWidget filter and app isolation");
}
