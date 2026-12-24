// Surround Bridge: everything apps play (captured from a virtual audio device) becomes a
// Dolby Digital / DTS bitstream on an HDMI or optical output, with stereo upmixed to 5.1.
//
//   capture (virtual device, 48 kHz float) -> input ring -> worker thread:
//     resample (drift-steered) -> [stereo upmix] -> AC3/DTS encode -> IEC 61937 -> pc_output ring
//     -> exclusive device (keep-alive silence bursts whenever there's nothing to send)
//   or, with SB_CODEC_PCM: ... -> [stereo upmix] -> multichannel PCM, exclusive (HDMI receivers)
#ifndef SB_BRIDGE_H
#define SB_BRIDGE_H

#include "pc_types.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SBBridge SBBridge;

// ISO 226 loudness compensation (replaces the old bass/treble tone controls; core/pc_loudness.c).
// Quiet sound loses bass, and treble to a lesser extent, to the ear. Given roughly how loud you
// are listening and the level the material was balanced at, the filter puts back what the ear
// is missing. Applied to every output channel, whatever the path (upmix, pass-through, 2.0).
typedef struct {
    int enabled;        // 0 = off (bit-exact bypass)
    int listen_db;      // 10..120 dB SPL: how loud it is at your ears
    int ref_db;         // 10..120 dB SPL: the level at which no correction is needed (83 = cinema)
    int strength_pct;   // 0..100: scales the whole correction
    int limit_db;       // 3..30: largest boost or cut at any frequency
    int extrapolate;    // evaluate the formula outside the standard's 20..90 phon range
    int keep_level;     // 1: no headroom cut (peaks go through a limiter), 0: volume lowered by the largest boost
    // 2026-12-14, from the ISO 226 Loudness APO (v19-v25); appended, so older field offsets stay put:
    int treble_mode;      // above 12.5 kHz (no ISO 226 data): 0 fade to flat, 1 hold the 12.5 kHz gain,
                          // 2 continue the 10 -> 12.5 kHz slope, never past the bass boost (the 20 Hz gain)
    int follow_volume;    // 1: listen_db is the level at full volume, and volume_db is added to it
    float volume_db;      // the followed volume in dB (0 = full, negative below); the app reads it
    int vinyl;            // the Vinyl feel stage, before the loudness filters
    int vinyl_amount_pct; // 0..300: tone and narrower stereo (100 = subtle; the top-end cut and the mid dip
                          // reach their full -2.5 / -1 dB only at 300)
    int vinyl_mono_hz;    // bass below this is mono (< 40 = off), up to 300
    int vinyl_warmth_pct; // 0..300: 2nd (and a little 3rd) harmonic, more on loud passages
    int vinyl_noise_pct;  // 0..100: surface noise (hiss, ticks, pops), only while there's sound
    int vinyl_wow_pct;    // 0..100: wow and flutter (adds about 2.4 ms of delay while on)
} PCLoudness;

// SB_CODEC_PCM: no encoding; multichannel PCM with exclusive access (for HDMI receivers; optical
// can't carry it). Upmixed stereo goes out as 5.1(side) at 48 kHz, 6/8-channel input in its own
// layout, stereo with the upmix off as stereo. The audio is laid out in whatever the device opens
// (its channel count and speaker order); the device must run at 48 kHz.
// SB_CODEC_HEADPHONES (Win 1.7.0 / Mac 1.6.0): virtual surround for headphones: the speaker channels (5.1 from the upmix,
// or the input's 5.1 / 7.1, or stereo as two speakers in front) are made binaural by the Headphone Virtualiser's engine
// (hp/hp_virt.c) and played through the output's shared mode at 48 kHz (sb_bridge_set_headphones, sb_bridge_load_brir).
enum { SB_CODEC_AC3 = 0, SB_CODEC_DTS = 1, SB_CODEC_PCM = 2, SB_CODEC_HEADPHONES = 3 };

typedef struct {
    const char *input_uid;      // capture (virtual) device, from sb_list_inputs
    const char *input_file;     // testing: feed this media file instead of a device
    int input_realtime;         // testing: pace input_file at real time (else as fast as it goes)
    const char *output_uid;     // HDMI/optical output ("" or NULL = system default)
    const char *dump_path;      // testing: write the IEC 61937 stream to this file, no device
    int codec;                  // SB_CODEC_*
    int ac3_bitrate_kbps;       // 0 = 640
    int dts_bitrate_kbps;       // 0 = 1509 (or 754)
    double target_buffer_ms;    // output fill the drift control holds (0 = auto: what it settles at)
} SBConfig;

typedef struct {
    int running;
    int upmixing;               // stereo input, upmix on
    char input[256];            // capture description
    char output[512];           // output description
    double buffer_ms;           // output ring fill now (smoothed)
    double drift_ppm;           // resampler correction holding the buffer (input vs output clock)
    double latency_ms;          // estimated app -> HDMI delay (excluding the receiver's decode)
    long long overruns;         // input frames dropped (worker couldn't keep up)
    long long jumps;            // sudden buffer jumps (>40 ms) cut by dropping input; PCM: also
                                // refills with silence after an underrun
    double target_ms;           // the buffer level being held (0 until it locks, 2 s after audio starts)
    float peak_db[8];           // input peak level per channel over the last ~0.5 s (-120 = silence)
    int channels;
    long long gaps;             // output underruns: silence played in place of audio (audible)
    int out_channels;           // what goes out now (2 while a 5.1 cable plays stereo with the upmix off)
    float out_peak_db[8];       // output peak level per channel (out_mask's order), like peak_db
    // speaker positions (AV_CH_* == WAVE SPEAKER_* bits; channel i = the i-th set bit, lowest
    // first; 0 = unknown: the default order for the count)
    unsigned int in_mask;       // the input's layout (peak_db's order)
    unsigned int in_active;     // the input channels in use: FL|FR while a 5.1 cable plays stereo
    unsigned int out_mask;      // what goes out now (out_peak_db's order)
} SBStatus;

PC_API SBBridge *sb_bridge_create(void);
PC_API void sb_bridge_destroy(SBBridge *b);
PC_API int sb_bridge_start(SBBridge *b, const SBConfig *cfg, char *err, int errlen);
// With input_file: blocks until the file has gone through (and the dump is complete).
PC_API void sb_bridge_wait(SBBridge *b);
PC_API void sb_bridge_stop(SBBridge *b);
// Live: everything but enabled/include_video applies immediately; enabled takes effect at the
// next start (the encoder layout changes). include_video is ignored (no notion of video here).
PC_API void sb_bridge_set_upmix(SBBridge *b, const PCUpmix *u);
// Live, any time (also before start): ramped in, no dropout.
PC_API void sb_bridge_set_loudness(SBBridge *b, const PCLoudness *l);
// Pre-gain (headroom), -12..0 dB: the input turned down before everything (upmix, loudness, Vinyl, the encoder), so
// their boosts have room and the limiter rarely has to act. Live, any time; ramped over a chunk. The input meters
// show the level before it.
PC_API void sb_bridge_set_pregain(SBBridge *b, float db);
// Vocal enhancement, 0..200 % (100 = the original strength, 200 = twice its dB): voices lifted and the rest turned down
// under them, right after the pre-gain (pc_vocal.c).
// Works on the front centre and on what front left and right have in common. Live, ramped; 0 = untouched.
PC_API void sb_bridge_set_vocal(SBBridge *b, float percent);
// Vocal enhancement: also turn the rest down while there is a voice (1, the default), or only lift the voice (0). Live.
PC_API void sb_bridge_set_vocal_duck(SBBridge *b, int on);
// Mono to surround (Win 1.7.0 / Mac 1.6.0): while the upmix runs, give mono input a quiet room (reflections that differ
// left and right) that the upmix places in the surrounds. mode 0 off, 1 auto (mono found in the sound), 2 always;
// amount 0..100 %; small_room 0 a room, 1 a small room. Live. (pc_monosur.c, as Surround Player's)
PC_API void sb_bridge_set_mono(SBBridge *b, int mode, int amount_pct, int small_room);
// Headphones (SB_CODEC_HEADPHONES): the virtual room. Live.
typedef struct {
    int model;       // 0 the modelled room (head model + reflections + reverb), 1 the BRIR set (sb_bridge_load_brir)
    int room;        // modelled: 0 small, 1 medium, 2 large
    int room_pct;    // 0..100: the modelled room's level (0 = head model only)
    float bass_db;   // -12..+12: a low shelf at 100 Hz
    int brir_eq;     // BRIR: equalise so a centred sound is flat (off for sets already made for headphones)
    int bypass;      // 1: no virtual surround: a plain stereo mix (centre and surrounds at -3 dB), to compare (Win 1.7.2 / Mac 1.6.2)
    // Virtual surround speakers (Win 1.8.0 / Mac 1.7.0): the same binaural mix on two loudspeakers, with crosstalk
    // cancellation (pc_xtc.h, Surround Player's) so each ear hears mainly its own side. Always the modelled room. Live.
    int speakers;    // 1: loudspeakers instead of headphones
    int spk_span;    // 20..120: the angle between the speakers as seen from the seat (60 = an equilateral triangle)
    int spk_pct;     // 0..100: the cancellation's strength
} SBHeadphones;
PC_API void sb_bridge_set_headphones(SBBridge *b, const SBHeadphones *h);
// A BRIR set (HeSuVi 14-channel WAV, Impulcifer, a 4-channel stereo pair; any rate). NULL or "" clears it. 0 on success,
// else -1 and the reason in err. Kept for later starts; used when model is 1.
PC_API int sb_bridge_load_brir(SBBridge *b, const char *path, char *err, int errlen);
// The loudness filter's response in dB (preamp included) at `n` log-spaced frequencies from 20 Hz to
// 20 kHz, as it would run at `rate` (0 = 48 kHz) with these settings: for the curve in Settings.
// Off, or listen = ref: all 0. Returns n (0 on bad arguments). (pc_loudness.c)
PC_API int pc_loudness_curve(const PCLoudness *l, int rate, int n, double *freq_hz, double *gain_db);
// The vinyl stage's tone in dB at n log-spaced frequencies, 20 Hz - 20 kHz (0 when it's off).
PC_API int pc_vinyl_curve(const PCLoudness *l, int rate, int n, double *freq_hz, double *gain_db);
PC_API void sb_bridge_status(SBBridge *b, SBStatus *st);

PC_API int sb_list_inputs(PCDevice *out, int max);    // devices with an input (capture) side
PC_API int sb_list_outputs(PCDevice *out, int max);   // = pc_list_output_devices

#ifdef __cplusplus
}
#endif
#endif
