// OBS source "SuperCast U6T" — thin libobs glue; capture lives in Swift (CaptureEngine).
#include <obs-module.h>
#include <media-io/video-io.h>
#include <util/platform.h>
#include <util/bmem.h>
#include "sc_bridge.h"

OBS_DECLARE_MODULE()

MODULE_EXPORT const char *obs_module_name(void) { return "SuperCast U6T"; }
MODULE_EXPORT const char *obs_module_description(void)
{
	return "Skydigital SuperCast U6T (04B4:00F6) native capture over libusb";
}

enum { SC_CS_AUTO = 0, SC_CS_709 = 1, SC_CS_601 = 2 };

struct sc_source {
	obs_source_t *source;
	void *engine;
	int audio_input;
	int resolution;
	int colorspace;     // SC_CS_*
	bool full_range;
	bool buffering;
};

// ---------------------------------------------------------------- C → OBS
void sc_obs_output_video(void *ctx, const uint8_t *yuy2, uint32_t width, uint32_t height)
{
	struct sc_source *s = ctx;
	struct obs_source_frame f = {0};
	f.data[0] = (uint8_t *)yuy2;
	f.linesize[0] = width * 2;
	f.width = width;
	f.height = height;
	f.format = VIDEO_FORMAT_YUY2;
	f.timestamp = os_gettime_ns();
	f.full_range = s->full_range;

	enum video_colorspace cs;
	if (s->colorspace == SC_CS_709)
		cs = VIDEO_CS_709;
	else if (s->colorspace == SC_CS_601)
		cs = VIDEO_CS_601;
	else
		cs = height >= 720 ? VIDEO_CS_709 : VIDEO_CS_601;
	video_format_get_parameters_for_format(cs, s->full_range ? VIDEO_RANGE_FULL : VIDEO_RANGE_PARTIAL,
					       VIDEO_FORMAT_YUY2, f.color_matrix, f.color_range_min,
					       f.color_range_max);
	obs_source_output_video(s->source, &f);
}

void sc_obs_output_audio(void *ctx, const uint8_t *pcm, uint32_t frames, uint32_t rate, uint64_t ts)
{
	struct sc_source *s = ctx;
	struct obs_source_audio a = {0};
	a.data[0] = pcm;
	a.frames = frames;
	a.speakers = SPEAKERS_STEREO;
	a.format = AUDIO_FORMAT_16BIT;
	a.samples_per_sec = rate;
	a.timestamp = ts;
	obs_source_output_audio(s->source, &a);
}

uint64_t sc_obs_now_ns(void) { return os_gettime_ns(); }

void sc_obs_log(int level, const char *message)
{
	int l = level >= 2 ? LOG_ERROR : (level == 1 ? LOG_WARNING : LOG_INFO);
	blog(l, "[supercast-u6t] %s", message);
}

// ---------------------------------------------------------------- source
static const char *sc_get_name(void *unused)
{
	UNUSED_PARAMETER(unused);
	return "SuperCast U6T";
}

static void sc_apply_settings(struct sc_source *s, obs_data_t *settings)
{
	s->audio_input = (int)obs_data_get_int(settings, "audio_input");
	s->resolution = (int)obs_data_get_int(settings, "resolution");
	s->colorspace = (int)obs_data_get_int(settings, "colorspace");
	s->full_range = obs_data_get_int(settings, "range") == 1;
	s->buffering = obs_data_get_bool(settings, "buffering");
	obs_source_set_async_unbuffered(s->source, !s->buffering);
}

static void *sc_create(obs_data_t *settings, obs_source_t *source)
{
	struct sc_source *s = bzalloc(sizeof(*s));
	s->source = source;
	sc_apply_settings(s, settings);
	s->engine = sc_engine_create(s, s->audio_input, s->resolution);
	return s;
}

static void sc_destroy(void *data)
{
	struct sc_source *s = data;
	if (s->engine)
		sc_engine_destroy(s->engine); // blocks until USB is closed
	bfree(s);
}

static void sc_update(void *data, obs_data_t *settings)
{
	struct sc_source *s = data;
	sc_apply_settings(s, settings);
	if (s->engine)
		sc_engine_update(s->engine, s->audio_input, s->resolution);
}

static void sc_get_defaults(obs_data_t *settings)
{
	obs_data_set_default_int(settings, "audio_input", 0);
	obs_data_set_default_int(settings, "resolution", 0);
	obs_data_set_default_int(settings, "colorspace", SC_CS_AUTO);
	obs_data_set_default_int(settings, "range", 0);
	obs_data_set_default_bool(settings, "buffering", false);
}

static obs_properties_t *sc_get_properties(void *data)
{
	UNUSED_PARAMETER(data);
	obs_properties_t *props = obs_properties_create();
	obs_property_t *p;

	p = obs_properties_add_list(props, "audio_input", "Audio Input", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
	obs_property_list_add_int(p, "HDMI", 0);
	obs_property_list_add_int(p, "Analog LINE (RCA/component)", 1);

	p = obs_properties_add_list(props, "resolution", "Resolution", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
	obs_property_list_add_int(p, "Auto Detect", 0);
	obs_property_list_add_int(p, "1920x1080", 1);
	obs_property_list_add_int(p, "1280x720", 2);
	obs_property_list_add_int(p, "720x480", 3);
	obs_property_list_add_int(p, "720x576", 4);
	obs_property_list_add_int(p, "640x480", 5);

	p = obs_properties_add_list(props, "colorspace", "Color Space", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
	obs_property_list_add_int(p, "Auto (709 for HD, 601 for SD)", SC_CS_AUTO);
	obs_property_list_add_int(p, "Rec. 709", SC_CS_709);
	obs_property_list_add_int(p, "Rec. 601", SC_CS_601);

	p = obs_properties_add_list(props, "range", "Color Range", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
	obs_property_list_add_int(p, "Limited (16-235)", 0);
	obs_property_list_add_int(p, "Full (0-255)", 1);

	p = obs_properties_add_bool(props, "buffering", "Use Buffering (smoother, adds latency)");
	obs_property_set_long_description(p, "Off = each frame is shown as soon as it arrives (lowest latency).");
	return props;
}

static struct obs_source_info sc_source_info = {
	.id = "supercast_u6t_source",
	.type = OBS_SOURCE_TYPE_INPUT,
	.output_flags = OBS_SOURCE_ASYNC_VIDEO | OBS_SOURCE_AUDIO | OBS_SOURCE_DO_NOT_DUPLICATE,
	.get_name = sc_get_name,
	.create = sc_create,
	.destroy = sc_destroy,
	.update = sc_update,
	.get_defaults = sc_get_defaults,
	.get_properties = sc_get_properties,
	.icon_type = OBS_ICON_TYPE_CAMERA,
};

bool obs_module_load(void)
{
	sc_engine_module_init("/tmp/supercast-obs-debug.log");
	obs_register_source(&sc_source_info);
	blog(LOG_INFO, "[supercast-u6t] loaded (log: /tmp/supercast-obs-debug.log)");
	return true;
}
