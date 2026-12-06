// C <-> Swift boundary for the SuperCast U6T OBS source.
// Plain C types only; Swift imports this via -import-objc-header.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---- implemented in C (plugin-main.c), called from Swift -------------------
/// Push one YUY2 frame (linesize = width*2). Copied by OBS before return.
void sc_obs_output_video(void *ctx, const uint8_t *yuy2, uint32_t width, uint32_t height);
/// Push interleaved S16LE stereo.
void sc_obs_output_audio(void *ctx, const uint8_t *pcm, uint32_t frames, uint32_t rate, uint64_t timestamp_ns);
/// libobs clock (os_gettime_ns) — same clock OBS uses for source timestamps.
uint64_t sc_obs_now_ns(void);
/// blog(LOG_INFO / LOG_WARNING) with a "[supercast-u6t]" prefix. level: 0=info 1=warning 2=error
void sc_obs_log(int level, const char *message);

// ---- implemented in Swift (SuperCastOBS.swift), called from C --------------
/// Start capturing for one OBS source. Returns an opaque engine handle.
void *sc_engine_create(void *ctx, int32_t audio_input, int32_t resolution);
/// Restart with new settings (no-op if unchanged).
void sc_engine_update(void *engine, int32_t audio_input, int32_t resolution);
/// Stop streams, close USB, join thread (blocks up to ~10 s). Handle invalid after.
void sc_engine_destroy(void *engine);
/// Set log file path once at module load.
void sc_engine_module_init(const char *log_path);

#ifdef __cplusplus
}
#endif
