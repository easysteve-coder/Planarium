#ifndef PLANARIUM_FADE_DSP_H
#define PLANARIUM_FADE_DSP_H
#include <stdint.h>
#include <AudioToolbox/AudioToolbox.h>

typedef struct PlanariumFadeState PlanariumFadeState;
PlanariumFadeState *planarium_fade_create(void);
void planarium_fade_destroy(PlanariumFadeState *state);
// Control thread only. Reset requires that no render call can run: engine
// stopped or node not yet attached (AVAudioGraph.settleFade decides).
void planarium_fade_reset(PlanariumFadeState *state, double sample_rate, int silent);
uint32_t planarium_fade_request(PlanariumFadeState *state, int silent);
int planarium_fade_reached(PlanariumFadeState *state, uint32_t token);
int planarium_fade_lock_free(PlanariumFadeState *state);
// Cumulative render calls in which a NaN/Inf sample reached this strip's
// fade (after the strip's inserts, before pan, fader and every send tap; not repaired, only counted).
// Diagnostics only: one relaxed add per call at most, never reset.
uint64_t planarium_fade_invalid_blocks(PlanariumFadeState *state);
// Render thread only: no allocation, lock, object, logging or Swift storage.
void planarium_fade_render(PlanariumFadeState *state, AudioBufferList *buffers, uint32_t frames);
#endif
