// PORTABLE: the live pipeline (see bridge.h). FFmpeg + the shared output/upmix/encode layers.
// Bitstream: the converted audio (b->fmt = the encoder's format, b->enc_layout) collects in the
// fifo and leaves as whole encoder frames -> IEC 61937 bursts. PCM (b->pcm): b->fmt is packed
// float in the device's layout, and the fifo is written to the output as it fills.
#include "bridge.h"
#include "pc_capture.h"
#include "pc_encode.h"
#include "pc_loudness.h"
#include "pc_vocal.h"
#include "pc_monosur.h"
#include "pc_xtc.h"
#include "hp/hp_virt.h"
#include "pc_output.h"
#include "pc_platform.h"
#include "pc_upmix.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>

#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#define RING_SECONDS 1.0
#define CHUNK 1024                       // frames the worker takes at a time
#define COMP_DISTANCE 24000              // drift correction applied over 0.5 s of output
#define MAX_PPM 1000.0                   // clocks are within ~±100 ppm; leave headroom
#define KP_PPM_PER_MS 40.0               // drift control: proportional, ppm per ms of buffer error
#define KI_PPM_PER_MS_S 0.8              // integral, ppm per ms of error per second
#define MAX_I_PPM 300.0                  // integral term limit (anti-windup)

struct SBBridge {
    SBConfig cfg;
    char *s_input, *s_file, *s_output, *s_dump;

    pc_mutex lock;                       // upmix settings, status strings
    PCUpmix upmix;
    _Atomic int upmix_gen;

    // input ring: interleaved float, single producer (capture / feeder), single consumer (worker)
    float *ring;
    int ring_frames, in_ch;
    double in_rate;
    _Atomic int64_t wpos, rpos;
    _Atomic long long overruns;

    PCCapture *cap;
    PCCaptureFormat capfmt;
    AVFormatContext *ifmt;               // input_file
    AVCodecContext *idec;
    int istream;

    pc_thread worker, feeder;
    int have_worker, have_feeder, running;
    _Atomic int quit, input_eof, out_serial, worker_done;

    // worker only
    PCOut *out;
    PCEncoder *enc;                      // NULL in PCM mode
    int pcm;                             // SB_CODEC_PCM: multichannel PCM, no encoder
    int pcm_shared;                      // ... through Windows' mixer (exclusive mode switched off for the device)
    long long pcm_gaps;                  // PCM underruns already refilled (worker only)
    enum AVSampleFormat fmt;             // what the converter / upmix graph / fifo hold
    SwrContext *swr;
    PCUpmixer *um;
    int um_gen;
    _Atomic int upmixing;                // now: the upmix's output is what goes out
    AVAudioFifo *um_out, *pass_out;      // where the upmix / the pass-through deliver (b->fifo, or auto's)
    // auto (more than 2 input channels with the upmix on): Windows mixes every app into the
    // cable's format, so the channel count can't tell stereo from 5.1; the audio does. Both paths
    // run all the time (the upmix on FL/FR, pass-through of everything) and the one
    // that goes out crossfades over FADE samples when the content changes.
    int autodetect, decided, fl, fr;
    // auto stream (more than 2 input channels, upmix off, Dolby Digital / DTS): what plays decides
    // the stream too, so stereo goes out as a real 2.0 stream (the amp's own upmix works on it).
    // A 2.0 encoder runs beside the 5.1 one on FL/FR, both always (warm, frames in step); each
    // frame goes out from the one that matches.
    int auto_enc, two_stage;             // two_stage: swr to the input layout, then b->remix
    PCEncoder *enc2;
    _Atomic int stereo_out;              // auto_enc: the 2.0 stream is going out
    // PCM has no flag in the stream: the amp reads the channel count from the HDMI format, so
    // auto_enc with PCM reopens the output at 2 channels while stereo plays, and back at the
    // multichannel layout (`pcm_multi`) when it doesn't
    AVChannelLayout pcm_multi, in_lay;
    int reset_steer;                     // the output was reopened: the worker restarts steering
    uint8_t **st2;                       // packed formats: one frame of FL/FR for enc2
    int64_t front_only;                  // samples of sound in FL/FR only, in a row
    int fade_pos;                        // samples into the crossfade (FADE: not fading)
    SwrContext *remix;                   // 48 kHz input layout (fltp) -> the output's layout
    AVAudioFifo *fifo_up, *fifo_pass;
    uint8_t **mix_a, **mix_b;            // MIX_MAX samples each, b->fmt, the output's layout
    // ISO 226 loudness compensation on the finished output (worker only, except the settings)
    PCLoud *loud;
    PCLoudness loudness;                 // the settings (under `lock`)
    _Atomic int pre_mdb;                 // pre-gain in milli-dB (-12000..0), sb_bridge_set_pregain
    float pre_now;                       // worker: the linear pre-gain reached
    // vocal enhancement on the input, after the pre-gain (worker only, except the amount)
    PCVocal *vocal;
    _Atomic int voc_amt;                 // 0..2000, sb_bridge_set_vocal (1000 = 100 %)
    _Atomic int voc_duck;                // turn the rest down under the voice (1, the default), sb_bridge_set_vocal_duck
    // mono to surround (Win 1.7.0 / Mac 1.6.0): a room for mono input, on the upmix's stereo input (worker; settings atomic)
    PCMonoSur *mono;
    _Atomic int mono_mode, mono_amt, mono_size;
    // headphones (SB_CODEC_HEADPHONES): the speaker channels made binaural (hp/hp_virt.c) for a shared stereo output.
    // Settings and the BRIR under `lock` (+ hp_gen, brir_gen); the chain: worker.
    SBHeadphones hp_cfg;
    int hp_gen, hp_seen, brir_gen, brir_seen, hp_brir_ok;
    PCXtc *xtc; int xtc_on;   // virtual surround speakers (worker thread)
    float *brir; int brir_ch, brir_frames, brir_rate;
    HPChain *hp;
    float *hp_out, *hp_dev; int hp_cap;
    int dev_ch;
    _Atomic int hp_lat;                  // the chain's delay in samples (for the latency estimate)
    _Atomic int loud_gen;
    int loud_gen_seen;
    AVAudioFifo *fifo;
    AVChannelLayout enc_layout;
    int64_t comp_next;                   // output sample count of the next drift update
    double target;                       // output ring fill held (s); auto: what it settles at
    long long gaps_seen;                 // output gaps already answered by raising the target
    int64_t skip_in;                     // input frames still to discard (worker only): latency trims
    int64_t settle_at, cooldown_until;   // produced-sample marks: auto-target lock, after a jump cut
    int target_locked;
    _Atomic long long jumps;             // big buffer jumps corrected by dropping input
    int64_t out_samples;
    double fill_ema, integ;

    // status (worker writes, sb_bridge_status reads; doubles are fine to tear-read for display)
    _Atomic double st_fill, st_ppm;
    float peaks[8], out_peaks[8];
    int peak_frames;
    char out_desc[512];
    uint8_t silence[PC_MAX_BURST_BYTES];   // one encoded-silence burst, for the start-up prefill
    int silence_len;
};

static void free_cfg_strings(SBBridge *b) {
    av_freep(&b->s_input); av_freep(&b->s_file); av_freep(&b->s_output); av_freep(&b->s_dump);
}

SBBridge *sb_bridge_create(void) {
    av_log_set_level(AV_LOG_ERROR);
    SBBridge *b = av_mallocz(sizeof(*b));
    if (!b) return NULL;
    pc_mutex_init(&b->lock);
    b->upmix = (PCUpmix){ .enabled = 1, .include_video = 1, .surround_db = -3, .center = 0.4f, .width = 0.55f,
                          .lfe_db = -6, .crossover_hz = 100, .lfe_move = 0, .bass_db = 0, .rear_delay_ms = 10,
                          .rear_highcut_hz = 7000 };
    b->pre_now = 1.0f;
    atomic_store(&b->voc_duck, 1);
    atomic_store(&b->mono_amt, 50);
    b->hp_cfg = (SBHeadphones){ .model = 0, .room = 1, .room_pct = 50, .bass_db = 0, .brir_eq = 1, .spk_span = 60, .spk_pct = 80 };
    b->loudness = (PCLoudness){ .enabled = 0, .listen_db = 60, .ref_db = 83, .strength_pct = 100, .limit_db = 15,
                                .extrapolate = 1, .keep_level = 1 };
    return b;
}

void sb_bridge_destroy(SBBridge *b) {
    if (!b) return;
    sb_bridge_stop(b);
    free(b->brir);
    free(b->hp_out);
    free(b->hp_dev);
    pc_mutex_destroy(&b->lock);
    av_free(b);
}

void sb_bridge_set_upmix(SBBridge *b, const PCUpmix *u) {
    PCUpmix v = *u;
    pc_upmix_sanitize(&v);
    pc_mutex_lock(&b->lock);
    b->upmix = v;
    pc_mutex_unlock(&b->lock);
    atomic_fetch_add(&b->upmix_gen, 1);
}

void sb_bridge_set_loudness(SBBridge *b, const PCLoudness *l) {
    PCLoudness v = *l;
    pc_loudness_sanitize(&v);
    pc_mutex_lock(&b->lock);
    b->loudness = v;
    pc_mutex_unlock(&b->lock);
    atomic_fetch_add(&b->loud_gen, 1);
}

void sb_bridge_set_pregain(SBBridge *b, float db) {
    if (!b) return;
    if (!(db == db)) db = 0;
    if (db < -12) db = -12;
    if (db > 0) db = 0;
    atomic_store(&b->pre_mdb, (int)lrintf(db * 1000.0f));
}

// The pre-gain on a chunk of interleaved input, ramped linearly from where it was.
static void apply_pregain(SBBridge *b, float *x, int frames, int ch) {
    float want = powf(10.0f, atomic_load(&b->pre_mdb) / 20000.0f), g0 = b->pre_now;
    if (want == 1.0f && g0 == 1.0f) return;
    float dg = (want - g0) / frames;
    for (int i = 0; i < frames; i++) {
        float g = g0 + dg * (i + 1);
        for (int c = 0; c < ch; c++) x[(size_t)i * ch + c] *= g;
    }
    b->pre_now = want;
}

void sb_bridge_set_vocal(SBBridge *b, float percent) {
    if (!b) return;
    if (!(percent > 0)) percent = 0;
    if (percent > 200) percent = 200;   // 100 % = the original strength, up to twice its dB (Surround Player 1.10.4)
    atomic_store(&b->voc_amt, (int)lrintf(percent * 10));
}

void sb_bridge_set_mono(SBBridge *b, int mode, int amount_pct, int small_room) {
    if (!b) return;
    atomic_store(&b->mono_mode, mode < 0 ? 0 : mode > 2 ? 2 : mode);
    atomic_store(&b->mono_amt, amount_pct < 0 ? 0 : amount_pct > 100 ? 100 : amount_pct);
    atomic_store(&b->mono_size, small_room ? 1 : 0);
}

void sb_bridge_set_headphones(SBBridge *b, const SBHeadphones *h) {
    if (!b || !h) return;
    pc_mutex_lock(&b->lock);
    b->hp_cfg = *h;
    b->hp_gen++;
    pc_mutex_unlock(&b->lock);
}

// A BRIR set from any audio file FFmpeg reads (HeSuVi 14-channel WAV, Impulcifer's 16, a 4-channel stereo pair), up to
// 4 s at its own rate (the virtualiser trims and resamples it). NULL / "" clears it.
int sb_bridge_load_brir(SBBridge *b, const char *path, char *err, int errlen) {
    if (!b) return -1;
    if (!path || !*path) {
        pc_mutex_lock(&b->lock);
        free(b->brir); b->brir = NULL; b->brir_ch = b->brir_frames = 0; b->brir_gen++;
        pc_mutex_unlock(&b->lock);
        return 0;
    }
    AVFormatContext *fc = NULL;
    AVCodecContext *dc = NULL;
    AVPacket *pk = av_packet_alloc();
    AVFrame *fr = av_frame_alloc();
    float *buf = NULL; int ch = 0, rate = 0, frames = 0, cap = 0, rc = -1;
    if (avformat_open_input(&fc, path, NULL, NULL) < 0 || avformat_find_stream_info(fc, NULL) < 0) {
        snprintf(err, errlen, "Couldn't open the file"); goto done;
    }
    int si = av_find_best_stream(fc, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    if (si < 0) { snprintf(err, errlen, "No audio in the file"); goto done; }
    const AVCodec *codec = avcodec_find_decoder(fc->streams[si]->codecpar->codec_id);
    if (!codec || !(dc = avcodec_alloc_context3(codec)) ||
        avcodec_parameters_to_context(dc, fc->streams[si]->codecpar) < 0 || avcodec_open2(dc, codec, NULL) < 0) {
        snprintf(err, errlen, "Can't decode this file's audio"); goto done;
    }
    ch = dc->ch_layout.nb_channels; rate = dc->sample_rate;
    if (ch < 2 || ch > 16 || rate < 8000) { snprintf(err, errlen, "%d channels at %d Hz: not a BRIR set", ch, rate); goto done; }
    const int max = rate * 4;
    for (int eof = 0; !eof && frames < max;) {
        int r = av_read_frame(fc, pk);
        if (r < 0) { eof = 1; avcodec_send_packet(dc, NULL); }
        else if (pk->stream_index == si) avcodec_send_packet(dc, pk);
        av_packet_unref(pk);
        while (avcodec_receive_frame(dc, fr) >= 0) {
            int n = fr->nb_samples;
            if (frames + n > max) n = max - frames;
            if (n > 0 && frames + n > cap) {
                int nc = (frames + n) * 2;
                float *nb = realloc(buf, sizeof(float) * (size_t)ch * nc);
                if (!nb) { snprintf(err, errlen, "Out of memory"); av_frame_unref(fr); goto done; }
                buf = nb; cap = nc;
            }
            const int pl = av_sample_fmt_is_planar(fr->format);
            for (int i = 0; i < n; i++)
                for (int c = 0; c < ch; c++) {
                    const uint8_t *src = pl ? fr->extended_data[c] : fr->extended_data[0];
                    const int idx = pl ? i : i * ch + c;
                    float v;
                    switch (av_get_packed_sample_fmt(fr->format)) {
                    case AV_SAMPLE_FMT_FLT: v = ((const float *)src)[idx]; break;
                    case AV_SAMPLE_FMT_DBL: v = (float)((const double *)src)[idx]; break;
                    case AV_SAMPLE_FMT_S16: v = ((const int16_t *)src)[idx] / 32768.0f; break;
                    case AV_SAMPLE_FMT_S32: v = (float)(((const int32_t *)src)[idx] / 2147483648.0); break;
                    case AV_SAMPLE_FMT_U8: v = (((const uint8_t *)src)[idx] - 128) / 128.0f; break;
                    default: v = 0;
                    }
                    buf[(size_t)(frames + i) * ch + c] = v;
                }
            frames += n > 0 ? n : 0;
            av_frame_unref(fr);
        }
    }
    if (frames < 64) { snprintf(err, errlen, "The file is too short"); goto done; }
    {   // the same parser the chain uses, so a wrong file is reported now
        HPChain *t = hp_create(48000);
        char e[160] = "";
        int ok = t && hp_set_brir(t, buf, ch, frames, rate, e, sizeof(e)) == 0;
        hp_free(t);
        if (!ok) { snprintf(err, errlen, "%s", e[0] ? e : "Not a BRIR set"); goto done; }
    }
    pc_mutex_lock(&b->lock);
    free(b->brir);
    b->brir = buf; buf = NULL;
    b->brir_ch = ch; b->brir_frames = frames; b->brir_rate = rate;
    b->brir_gen++;
    pc_mutex_unlock(&b->lock);
    rc = 0;
done:
    free(buf);
    av_frame_free(&fr);
    av_packet_free(&pk);
    avcodec_free_context(&dc);
    avformat_close_input(&fc);
    return rc;
}

void sb_bridge_set_vocal_duck(SBBridge *b, int on) {
    if (b) atomic_store(&b->voc_duck, on ? 1 : 0);
}

// Vocal enhancement on a chunk of interleaved input. pc_vocal finds the voice itself: the centre, or the middle of front
// left and right, which also covers a 5.1 cable carrying stereo.
static void apply_vocal(SBBridge *b, float *x, int frames) {
    if (!b->vocal) return;
    unsigned long long mask = b->in_lay.order == AV_CHANNEL_ORDER_NATIVE ? b->in_lay.u.mask : 0;
    void *d[1] = { x };
    pc_vocal_set_duck(b->vocal, atomic_load(&b->voc_duck));
    pc_vocal_process(b->vocal, d, frames, b->in_ch, PC_VOCAL_FLT, mask, atomic_load(&b->voc_amt) / 1000.0);
}

static PCUpmix upmix_settings(SBBridge *b) {
    pc_mutex_lock(&b->lock);
    PCUpmix u = b->upmix;
    pc_mutex_unlock(&b->lock);
    u.bass_db = u.treble_db = 0;   // the old tone shelves are gone (core/pc_upmix.* is the Player's, so the fields stay)
    return u;
}

// The loudness stage on `n` frames about to go to the encoder / device (b->fmt, the output layout).
static void loud_apply(SBBridge *b, uint8_t **d, int n) {
    if (!b->loud) return;
    int gen = atomic_load(&b->loud_gen);
    if (gen != b->loud_gen_seen) {
        b->loud_gen_seen = gen;
        pc_mutex_lock(&b->lock);
        PCLoudness l = b->loudness;
        pc_mutex_unlock(&b->lock);
        pc_loud_set(b->loud, &l);
    }
    int f = b->fmt == AV_SAMPLE_FMT_FLTP ? PC_LOUD_FLTP : b->fmt == AV_SAMPLE_FMT_FLT ? PC_LOUD_FLT
          : b->fmt == AV_SAMPLE_FMT_S32 ? PC_LOUD_S32 : -1;
    uint64_t mask = b->enc_layout.order == AV_CHANNEL_ORDER_NATIVE ? b->enc_layout.u.mask : 0;
    if (f >= 0) pc_loud_process(b->loud, (void **)d, n, b->enc_layout.nb_channels, f, mask);
}

int sb_list_inputs(PCDevice *out, int max) {
#if PC_HAVE_CAPTURE
    return pccap_list(out, max);
#else
    (void)out; (void)max;
    return 0;
#endif
}

int sb_list_outputs(PCDevice *out, int max) { return pc_list_output_devices(out, max); }

// ---------------------------------------------------------------------------
// input ring

static int ring_free(SBBridge *b) {
    return b->ring_frames - (int)(atomic_load(&b->wpos) - atomic_load(&b->rpos));
}

// Producer side. Returns frames written (the rest are dropped and counted).
static int ring_push(SBBridge *b, const float *data, int frames) {
    int64_t w = atomic_load_explicit(&b->wpos, memory_order_relaxed);
    int fit = ring_free(b);
    int n = frames < fit ? frames : fit;
    if (n < frames) atomic_fetch_add(&b->overruns, frames - n);
    int off = (int)(w % b->ring_frames);
    int first = n < b->ring_frames - off ? n : b->ring_frames - off;
    memcpy(b->ring + (size_t)off * b->in_ch, data, (size_t)first * b->in_ch * sizeof(float));
    if (n > first) memcpy(b->ring, data + (size_t)first * b->in_ch, (size_t)(n - first) * b->in_ch * sizeof(float));
    atomic_store_explicit(&b->wpos, w + n, memory_order_release);
    return n;
}

static int ring_pop(SBBridge *b, float *dst, int max) {
    int64_t r = atomic_load_explicit(&b->rpos, memory_order_relaxed);
    int avail = (int)(atomic_load_explicit(&b->wpos, memory_order_acquire) - r);
    int n = avail < max ? avail : max;
    int off = (int)(r % b->ring_frames);
    int first = n < b->ring_frames - off ? n : b->ring_frames - off;
    memcpy(dst, b->ring + (size_t)off * b->in_ch, (size_t)first * b->in_ch * sizeof(float));
    if (n > first) memcpy(dst + (size_t)first * b->in_ch, b->ring, (size_t)(n - first) * b->in_ch * sizeof(float));
    atomic_store_explicit(&b->rpos, r + n, memory_order_release);
    return n;
}

static void on_capture(void *ctx, const float *data, int frames, int64_t ns) {
    (void)ns;
    ring_push(ctx, data, frames);
}

// ---------------------------------------------------------------------------
// testing input: a media file decoded into the ring (paced at real time, or as fast as it goes)

// The input's speaker positions: the device's (or file's) mask when it matches the channel count,
// else FFmpeg's default for the count. E.g. VB-Cable set to 5.1 reports 5.1 with back surrounds,
// quad has a back pair, not FFmpeg's default 4.0.
static void input_layout(const SBBridge *b, AVChannelLayout *lay) {
    if (!b->capfmt.channel_mask || av_channel_layout_from_mask(lay, b->capfmt.channel_mask) < 0 ||
        lay->nb_channels != b->in_ch) {
        av_channel_layout_uninit(lay);
        av_channel_layout_default(lay, b->in_ch);
    }
}

static int open_input_file(SBBridge *b, const char *path, char *err, int errlen) {
    if (avformat_open_input(&b->ifmt, path, NULL, NULL) < 0 || avformat_find_stream_info(b->ifmt, NULL) < 0) {
        snprintf(err, errlen, "Could not open %s", path);
        return -1;
    }
    b->istream = av_find_best_stream(b->ifmt, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    if (b->istream < 0) { snprintf(err, errlen, "No audio in %s", path); return -1; }
    AVCodecParameters *par = b->ifmt->streams[b->istream]->codecpar;
    const AVCodec *c = avcodec_find_decoder(par->codec_id);
    b->idec = c ? avcodec_alloc_context3(c) : NULL;
    if (!b->idec || avcodec_parameters_to_context(b->idec, par) < 0 || avcodec_open2(b->idec, c, NULL) < 0) {
        snprintf(err, errlen, "No decoder for %s", path);
        return -1;
    }
    b->in_ch = par->ch_layout.nb_channels > 8 ? 8 : par->ch_layout.nb_channels;
    b->capfmt.channel_mask = par->ch_layout.order == AV_CHANNEL_ORDER_NATIVE && par->ch_layout.nb_channels <= 8
                                 ? (uint32_t)par->ch_layout.u.mask : 0;
    b->in_rate = 48000;   // the feeder resamples, like a virtual device running at 48 kHz
    snprintf(b->capfmt.description, sizeof(b->capfmt.description), "file %s (%d ch, %s)", path, b->in_ch,
             b->cfg.input_realtime ? "real time" : "as fast as possible");
    return 0;
}

static void *feeder_thread(void *arg) {
    SBBridge *b = arg;
    AVPacket *pkt = av_packet_alloc();
    AVFrame *f = av_frame_alloc();
    SwrContext *swr = NULL;
    float *buf = NULL;
    int buf_frames = 0;
    int64_t pushed = 0, t0 = pc_now_ns();
    AVChannelLayout lay = { 0 };
    input_layout(b, &lay);
    int done = 0;
    while (!done && !atomic_load(&b->quit)) {
        int r = av_read_frame(b->ifmt, pkt);
        if (r < 0) { avcodec_send_packet(b->idec, NULL); done = 1; }
        else if (pkt->stream_index != b->istream) { av_packet_unref(pkt); continue; }
        else { avcodec_send_packet(b->idec, pkt); av_packet_unref(pkt); }
        while (!atomic_load(&b->quit) && avcodec_receive_frame(b->idec, f) >= 0) {
            if (!swr) {
                AVChannelLayout in = { 0 };
                if (f->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(&in, f->ch_layout.nb_channels);
                else av_channel_layout_copy(&in, &f->ch_layout);
                if (swr_alloc_set_opts2(&swr, &lay, AV_SAMPLE_FMT_FLT, 48000, &in, f->format, f->sample_rate, 0, NULL) < 0 ||
                    swr_init(swr) < 0) { av_channel_layout_uninit(&in); done = 1; break; }
                av_channel_layout_uninit(&in);
            }
            int max = swr_get_out_samples(swr, f->nb_samples);
            if (max > buf_frames) { av_free(buf); buf_frames = max; buf = av_malloc((size_t)max * b->in_ch * sizeof(float)); }
            uint8_t *o[1] = { (uint8_t *)buf };
            int n = swr_convert(swr, o, max, (const uint8_t **)f->extended_data, f->nb_samples);
            av_frame_unref(f);
            int off = 0;
            while (n > 0 && off < n && !atomic_load(&b->quit)) {
                if (b->cfg.input_realtime) {
                    int64_t due = t0 + (int64_t)((double)pushed / 48000.0 * 1e9);   // like a device's clock
                    int64_t now = pc_now_ns();
                    if (due > now) pc_sleep_us((due - now) / 1000);
                    int chunk = n - off < 256 ? n - off : 256;
                    off += ring_push(b, buf + (size_t)off * b->in_ch, chunk);   // drops like a device would
                    pushed += chunk;
                    if (off < n && chunk == 0) break;
                } else {
                    int fit = ring_free(b);
                    if (fit <= 0) { pc_sleep_us(1000); continue; }
                    int chunk = n - off < fit ? n - off : fit;
                    off += ring_push(b, buf + (size_t)off * b->in_ch, chunk);
                }
            }
        }
    }
    atomic_store(&b->input_eof, 1);
    swr_free(&swr);
    av_free(buf);
    av_channel_layout_uninit(&lay);
    av_frame_free(&f);
    av_packet_free(&pkt);
    return NULL;
}

// ---------------------------------------------------------------------------
// worker: ring -> resample -> [upmix] -> encode -> IEC 61937 -> output

// Output level meters: `n` frames as they go out (b->fmt, the output layout).
static void update_out_peaks(SBBridge *b, uint8_t **d, int n) {
    int ch = b->enc_layout.nb_channels > 8 ? 8 : b->enc_layout.nb_channels;
    int all = b->enc_layout.nb_channels;
    for (int c = 0; c < ch; c++) {
        float pk = b->out_peaks[c];
        for (int i = 0; i < n; i++) {
            float v;
            switch (b->fmt) {
            case AV_SAMPLE_FMT_FLTP: v = ((const float *)d[c])[i]; break;
            case AV_SAMPLE_FMT_FLT: v = ((const float *)d[0])[i * all + c]; break;
            case AV_SAMPLE_FMT_S32: v = ((const int32_t *)d[0])[i * all + c] / 2147483648.f; break;
            default: v = 0; break;
            }
            v = fabsf(v);
            if (v > pk) pk = v;
        }
        b->out_peaks[c] = pk;
    }
}

// PCM: everything in the fifo, as packed float frames in the device's layout.
// Headphones: new settings or a new BRIR, at their generation changes (worker; a BRIR takes a moment to design).
static void hp_update(SBBridge *b) {
    pc_mutex_lock(&b->lock);
    int gen = b->hp_gen, bgen = b->brir_gen;
    SBHeadphones h = b->hp_cfg;
    float *brir = NULL; int bch = 0, bfr = 0, brate = 0;
    if (bgen != b->brir_seen && b->brir) {
        size_t sz = sizeof(float) * (size_t)b->brir_ch * b->brir_frames;
        if ((brir = malloc(sz))) { memcpy(brir, b->brir, sz); bch = b->brir_ch; bfr = b->brir_frames; brate = b->brir_rate; }
    }
    pc_mutex_unlock(&b->lock);
    if (gen == b->hp_seen && bgen == b->brir_seen) return;
    if (bgen != b->brir_seen) {
        char e[160] = "";
        b->hp_brir_ok = brir && hp_set_brir(b->hp, brir, bch, bfr, brate, e, sizeof(e)) == 0;
        free(brir);
        b->brir_seen = bgen;
    }
    HPSettings s = { 0 };
    s.virt = !h.bypass;
    s.room = h.room < 0 ? 0 : h.room > 2 ? 2 : h.room;
    s.room_pct = h.room_pct < 0 ? 0 : h.room_pct > 100 ? 100 : h.room_pct;
    s.bass_db = h.bass_db < -12 ? -12 : h.bass_db > 12 ? 12 : h.bass_db;
    s.model = h.model == 1 && b->hp_brir_ok && !h.speakers ? 1 : 0;
    s.brir_eq = h.brir_eq != 0;
    s.vocal_duck = 1;   // (the bridge's own pre-gain, vocal, upmix and loudness run before; the chain's are off)
    PCLoudness off = { 0 };
    hp_set(b->hp, &s, &off);
    b->hp_seen = gen;
    b->xtc_on = h.speakers != 0;
    if (b->xtc_on && !b->xtc) b->xtc = pc_xtc_create(48000);
    if (b->xtc) pc_xtc_set(b->xtc, h.spk_span > 0 ? h.spk_span : 60, h.speakers && !h.bypass ? h.spk_pct / 100.0 : 0.0);
}

// Headphones: n frames of speaker channels -> binaural in the device's front pair.
static int hp_write(SBBridge *b, const float *in, int n, int serial) {
    const int nch = b->enc_layout.nb_channels, dch = b->dev_ch < 1 ? 2 : b->dev_ch > 8 ? 8 : b->dev_ch;   // 1: a mono headset
    uint64_t mask = b->enc_layout.order == AV_CHANNEL_ORDER_NATIVE ? b->enc_layout.u.mask : 0;
    hp_update(b);
    for (int off = 0; off < n;) {
        int chunk = n - off > 4096 ? 4096 : n - off;
        if (b->hp_cap < 4096) {
            float *x = realloc(b->hp_out, sizeof(float) * 2 * 4096), *y = realloc(b->hp_dev, sizeof(float) * 8 * 4096);
            if (x) b->hp_out = x;
            if (y) b->hp_dev = y;
            if (!x || !y) return -1;
            b->hp_cap = 4096;
        }
        hp_process_mc(b->hp, in + (size_t)off * nch, nch, mask, b->hp_out, chunk);
        if (b->xtc && b->xtc_on) pc_xtc_process(b->xtc, b->hp_out, chunk);
        const float *w = b->hp_out;
        if (dch != 2) {
            memset(b->hp_dev, 0, sizeof(float) * dch * chunk);
            if (dch == 1) for (int i = 0; i < chunk; i++) b->hp_dev[i] = 0.5f * (b->hp_out[2 * i] + b->hp_out[2 * i + 1]);
            else for (int i = 0; i < chunk; i++) { b->hp_dev[dch * i] = b->hp_out[2 * i]; b->hp_dev[dch * i + 1] = b->hp_out[2 * i + 1]; }
            w = b->hp_dev;
        }
        if (pc_out_write(b->out, (const uint8_t *)w, chunk * dch * (int)sizeof(float), NAN, &b->out_serial, serial) < 0) return -1;
        off += chunk;
    }
    atomic_store(&b->hp_lat, hp_latency(b->hp));
    return 0;
}

static int send_pcm(SBBridge *b, int serial) {
    int n = av_audio_fifo_size(b->fifo);
    if (n <= 0) return 0;
    int ch = b->enc_layout.nb_channels;
    uint8_t **tmp = NULL;
    if (av_samples_alloc_array_and_samples(&tmp, NULL, ch, n, AV_SAMPLE_FMT_FLT, 0) < 0) return -1;
    av_audio_fifo_read(b->fifo, (void **)tmp, n);
    loud_apply(b, tmp, n);
    update_out_peaks(b, tmp, n);   // (headphones: the meters show the speaker channels)
    int r = b->hp ? hp_write(b, (const float *)tmp[0], n, serial)
                  : pc_out_write(b->out, tmp[0], n * ch * (int)sizeof(float), NAN, &b->out_serial, serial) < 0 ? -1 : 0;
    if (r == 0) b->out_samples += n;
    av_freep(&tmp[0]);
    av_freep(&tmp);
    return r;
}

static int send_bursts(SBBridge *b, int serial) {
    if (b->pcm) return send_pcm(b, serial);
    int fs = pc_enc_frame_size(b->enc);
    uint8_t *planes[8] = { 0 };
    int nplanes = av_sample_fmt_is_planar(pc_enc_sample_fmt(b->enc)) ? b->enc_layout.nb_channels : 1;
    uint8_t **tmp = NULL;
    if (av_samples_alloc_array_and_samples(&tmp, NULL, b->enc_layout.nb_channels, fs, pc_enc_sample_fmt(b->enc), 0) < 0)
        return -1;
    int r = 0, ch = b->enc_layout.nb_channels;
    while (av_audio_fifo_size(b->fifo) >= fs) {
        av_audio_fifo_read(b->fifo, (void **)tmp, fs);
        loud_apply(b, tmp, fs);
        update_out_peaks(b, tmp, fs);
        for (int c = 0; c < nplanes; c++) planes[c] = tmp[c];
        const uint8_t *burst = NULL;
        int n = pc_enc_encode(b->enc, planes, &burst);
        if (n < 0) { r = -1; break; }
        if (b->enc2) {   // the 2.0 stream from FL/FR (planes 0 and 1 of the 5.1 output layout)
            uint8_t *lr[2] = { tmp[0], nplanes > 1 ? tmp[1] : NULL };
            if (nplanes == 1) {   // packed: pick FL/FR out of each frame
                int bps = av_get_bytes_per_sample(pc_enc_sample_fmt(b->enc));
                for (int i = 0; i < fs; i++) memcpy(b->st2[0] + (size_t)i * 2 * bps, tmp[0] + (size_t)i * ch * bps, 2 * (size_t)bps);
                lr[0] = b->st2[0];
            }
            const uint8_t *burst2 = NULL;
            int n2 = pc_enc_encode(b->enc2, lr, &burst2);
            if (n2 < 0) { r = -1; break; }
            if (b->stereo_out) { n = n2; burst = burst2; }
        }
        if (n > 0 && pc_out_write(b->out, burst, n, NAN, &b->out_serial, serial) < 0) { r = -1; break; }
        b->out_samples += fs;
    }
    av_freep(&tmp[0]);
    av_freep(&tmp);
    return r;
}

#define AUTO_SILENT 3.2e-5f // auto: below this (-90 dBFS) a channel counts as silent (Windows
                            // fills the channels a stereo app doesn't have with exact zeros)
#define AUTO_HOLD (3 * 48000)   // auto: FL/FR only for this long -> stereo, upmix it
#define FADE 2048           // auto: crossfade between the paths (43 ms)
#define MIX_MAX 4096

// What isn't upmixed goes straight into the fifo.
static int pass_fifo(SBBridge *b, uint8_t **data, int n) {
    return av_audio_fifo_write(b->pass_out, (void **)data, n) < n ? -1 : 0;
}

// Stereo planar 48 kHz through the upmix graph, into b->um_out.
static int upmix_fifo(SBBridge *b, uint8_t **data, int n) {
    int gen = atomic_load(&b->upmix_gen);
    if (gen != b->um_gen) {
        PCUpmix u = upmix_settings(b);
        if (pc_upmix_update(b->um, &u) != 0) {      // the crossover: rebuild (a short dropout)
            pc_upmix_free(&b->um);
            char e[256] = "";
            b->um = pc_upmix_create(&u, 48000, &b->enc_layout, b->fmt, e, sizeof(e));
            if (!b->um) return -1;
        }
        b->um_gen = gen;
    }
    if (b->mono && n > 0) {   // mono to surround: a room the upmix places in the surrounds
        pc_monosur_set(b->mono, atomic_load(&b->mono_mode), atomic_load(&b->mono_amt) / 100.0, atomic_load(&b->mono_size));
        pc_monosur_process(b->mono, (float *)data[0], (float *)data[1], n);
    }
    if (n > 0 && pc_upmix_send(b->um, data, n) < 0) return -1;
    AVFrame *f = av_frame_alloc();
    while (pc_upmix_receive(b->um, f) >= 0) {
        av_audio_fifo_write(b->um_out, (void **)f->extended_data, f->nb_samples);
        av_frame_unref(f);
    }
    av_frame_free(&f);
    return 0;
}

// The upmix's end-of-stream tail: its window's worth of silence pushes the last audio out.
static void upmix_flush(SBBridge *b) {
    int z = pc_upmix_flush_samples(b->um);
    uint8_t **sil = NULL;
    if (z > 0 && av_samples_alloc_array_and_samples(&sil, NULL, 2, z, AV_SAMPLE_FMT_FLTP, 0) >= 0) {
        av_samples_set_silence(sil, 0, z, 2, AV_SAMPLE_FMT_FLTP);
        upmix_fifo(b, sil, z);
        av_freep(&sil[0]); av_freep(&sil);
    }
}

// Converted (48 kHz) samples into the encoder fifo, through the upmix when it's on, else as they are.
static int to_fifo(SBBridge *b, uint8_t **data, int n) {
    return b->upmixing ? upmix_fifo(b, data, n) : pass_fifo(b, data, n);
}

// --- auto: stereo or multichannel, from the audio

// The output path changes: crossfade from the other one, or (nothing heard yet) switch at once.
// A switch back mid-fade continues from where the fade had got to.
static void auto_set(SBBridge *b, int up, int fade) {
    if (up == b->upmixing) return;
    b->upmixing = up;
    b->fade_pos = !fade ? FADE : b->fade_pos < FADE ? FADE - b->fade_pos : 0;
}

// One converted chunk (input layout, planar float): 1 if it's stereo (`cur`: what it is now),
// 0 if multichannel, -1 silence (no change: a pause doesn't flip the mode). Sound outside FL/FR
// means multichannel at once; FL/FR alone for AUTO_HOLD means stereo; the first sound decides.
static int auto_want(SBBridge *b, uint8_t **p, int n, int cur) {
    int front = 0, extra = 0;
    for (int c = 0; c < b->in_ch; c++) {
        const float *x = (const float *)p[c];
        int loud = 0;
        for (int i = 0; i < n && !loud; i++) loud = fabsf(x[i]) > AUTO_SILENT;
        if (c == b->fl || c == b->fr) front |= loud; else extra |= loud;
    }
    if (!front && !extra) return -1;
    if (extra) { b->front_only = 0; return 0; }
    b->front_only += n;
    return cur || !b->decided || b->front_only >= AUTO_HOLD;
}

// a = (1 - g) * b + g * a over k samples of the fade (linear: no level bump when the two paths
// carry the same sound)
static void crossfade(SBBridge *b, uint8_t **to, uint8_t **from, int k) {
    int ch = b->enc_layout.nb_channels;
    for (int i = 0; i < k; i++) {
        float g = (float)(b->fade_pos + i + 1) / FADE, h = 1.f - g;
        switch (b->fmt) {
        case AV_SAMPLE_FMT_FLTP:
            for (int c = 0; c < ch; c++) { float *t = (float *)to[c], *f = (float *)from[c]; t[i] = g * t[i] + h * f[i]; }
            break;
        case AV_SAMPLE_FMT_FLT:
            for (int c = 0; c < ch; c++) { float *t = (float *)to[0], *f = (float *)from[0]; t[i * ch + c] = g * t[i * ch + c] + h * f[i * ch + c]; }
            break;
        case AV_SAMPLE_FMT_S32:
            for (int c = 0; c < ch; c++) {
                int32_t *t = (int32_t *)to[0], *f = (int32_t *)from[0];
                t[i * ch + c] = (int32_t)lrint(g * (double)t[i * ch + c] + h * (double)f[i * ch + c]);
            }
            break;
        default: break;   // (not used) the new path alone
        }
    }
}

// What goes out of the two paths: the current one, crossfading from the other while a fade
// runs (both must have samples, so it waits for the upmix's next hop), the other discarded.
static void auto_mix(SBBridge *b) {
    AVAudioFifo *to = b->upmixing ? b->fifo_up : b->fifo_pass, *from = b->upmixing ? b->fifo_pass : b->fifo_up;
    while (b->fade_pos < FADE) {
        int k = FFMIN(FFMIN(av_audio_fifo_size(to), av_audio_fifo_size(from)), FFMIN(FADE - b->fade_pos, MIX_MAX));
        if (k <= 0) {
            if (av_audio_fifo_size(to) < 48000 / 4 && av_audio_fifo_size(from) < 48000 / 4) return;
            b->fade_pos = FADE;   // one path stopped delivering (can't happen): just switch
            break;
        }
        av_audio_fifo_read(to, (void **)b->mix_a, k);
        av_audio_fifo_read(from, (void **)b->mix_b, k);
        crossfade(b, b->mix_a, b->mix_b, k);
        b->fade_pos += k;
        av_audio_fifo_write(b->fifo, (void **)b->mix_a, k);
    }
    int k;
    while ((k = FFMIN(av_audio_fifo_size(to), MIX_MAX)) > 0) {
        av_audio_fifo_read(to, (void **)b->mix_a, k);
        av_audio_fifo_write(b->fifo, (void **)b->mix_a, k);
    }
    av_audio_fifo_drain(from, av_audio_fifo_size(from));
}

static void pcm_pad(SBBridge *b, double seconds, int serial);

// Opens the PCM output (exclusive, 48 kHz) asking for `lay`; `got`: the layout it opened with
// (its channel count and speaker order; pc_output converts the samples). When the user has
// switched exclusive mode off for the device, it goes through Windows' mixer instead, in the
// speaker setup Windows has for the device (Sound > Configure), if that has the channels.
static PCOut *pcm_open(SBBridge *b, const AVChannelLayout *lay, AVChannelLayout *got, char *err, int errlen) {
    PCDeviceFormat req = { 0 };
    req.channels = lay->nb_channels;
    req.rate = 48000;
    req.channel_mask = (uint32_t)lay->u.mask;   // FFmpeg AV_CH_* bits == WAVE SPEAKER_* bits
    const char *uid = b->cfg.output_uid ? b->cfg.output_uid : "";
    PCOut *o = b->cfg.dump_path ? pc_out_open_file(b->cfg.dump_path, 0, req.channels, 48000, req.channel_mask, err, errlen)
                                : pc_out_open(uid, PC_STREAM_PCM_EXCLUSIVE, &req, err, errlen);
    b->pcm_shared = 0;
    if (!o && !b->cfg.dump_path && !pc_out_exclusive_allowed(uid)) {
        char e2[256] = "";
        PCDeviceFormat sreq = { 0 };
        sreq.rate = 48000;   // Windows' mixer converts to the device's rate
        o = pc_out_open(uid, PC_STREAM_PCM, &sreq, e2, sizeof(e2));
        if (o && pc_out_channels(o) < req.channels && req.channels > 2) {
            snprintf(err, errlen, "Exclusive mode is turned off for this output, and Windows has it set up with %d "
                     "speakers. Either tick \"Allow applications to take exclusive control of this device\" "
                     "(Sound settings > the device > Properties > Advanced), or set it up as 5.1 or 7.1 "
                     "(Sound settings > the device > Configure)", pc_out_channels(o));
            pc_out_close(o);
            return NULL;
        }
        if (!o) return NULL;   // keeps the exclusive-mode message
        b->pcm_shared = 1;
    }
    if (!o) return NULL;
    if (pc_out_rate(o) != 48000) {
        snprintf(err, errlen, "The output opened at %.0f Hz; multichannel PCM needs it at 48 kHz", pc_out_rate(o));
        pc_out_close(o);
        return NULL;
    }
    int ch = pc_out_channels(o) > 8 ? 8 : pc_out_channels(o);
    uint32_t mask = pc_out_channel_mask(o);
    av_channel_layout_uninit(got);
    if (!mask || av_channel_layout_from_mask(got, mask) < 0 || got->nb_channels != ch) av_channel_layout_default(got, ch);
    return o;
}

static void pcm_describe(SBBridge *b) {
    char lay[64] = "";
    av_channel_layout_describe(&b->enc_layout, lay, sizeof(lay));
    pc_mutex_lock(&b->lock);
    snprintf(b->out_desc, sizeof(b->out_desc), "PCM %s 48 kHz%s%s -> %s", lay,
             b->autodetect ? " (stereo upmixed, multichannel passed through)" : b->auto_enc ? " (2.0 while stereo plays)"
             : b->upmixing ? " (upmixed from stereo)" : "",
             b->pcm_shared ? ", through Windows' mixer (exclusive mode is off)" : ", exclusive",
             b->out ? pc_out_description(b->out) : "");
    pc_mutex_unlock(&b->lock);
}

// auto_enc with PCM: the HDMI output again at 2 channels (stereo) or the multichannel layout,
// so the amp sees what plays. A few hundred ms of silence while the device and the receiver
// switch; the input that piled up meanwhile is dropped and steering starts over. The file sink
// (tests) keeps going and logs where the format changes. -1: couldn't reopen (the worker stops,
// the app restarts the bridge).
static int pcm_reopen(SBBridge *b, int stereo) {
    AVChannelLayout want = stereo ? (AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO : b->pcm_multi, got = { 0 };
    av_audio_fifo_reset(b->fifo);
    if (b->cfg.dump_path) {
        if (av_channel_layout_copy(&got, &want) < 0) return -1;
        fprintf(stderr, "pcm format: %d ch from output frame %lld\n", got.nb_channels, (long long)b->out_samples);
    } else {
        pc_mutex_lock(&b->lock);   // sb_bridge_status reads b->out
        PCOut *old = b->out;
        b->out = NULL;
        pc_mutex_unlock(&b->lock);
        pc_out_close(old);
        char e[256] = "";
        PCOut *o = NULL;
        // the device can be busy for a moment after the close: a few tries; if 2 channels won't
        // open at all, stay multichannel (and stop switching) rather than stopping
        for (int i = 0; i < 3 && !o && !atomic_load(&b->quit); i++) {
            if (i) pc_sleep_us(200 * 1000);
            o = pcm_open(b, &want, &got, e, sizeof(e));
        }
        if (!o && stereo) {
            b->auto_enc = 0;
            b->stereo_out = 0;
            for (int i = 0; i < 3 && !o && !atomic_load(&b->quit); i++) {
                if (i) pc_sleep_us(200 * 1000);
                o = pcm_open(b, &b->pcm_multi, &got, e, sizeof(e));
            }
        }
        if (!o) return -1;
        pc_mutex_lock(&b->lock);
        b->out = o;
        pc_mutex_unlock(&b->lock);
    }
    av_channel_layout_uninit(&b->enc_layout);
    b->enc_layout = got;
    av_audio_fifo_free(b->fifo);
    b->fifo = av_audio_fifo_alloc(b->fmt, b->enc_layout.nb_channels, CHUNK * 2);
    b->um_out = b->pass_out = b->fifo;
    swr_free(&b->remix);
    if (!b->fifo || swr_alloc_set_opts2(&b->remix, &b->enc_layout, b->fmt, 48000, &b->in_lay, AV_SAMPLE_FMT_FLTP,
                                        48000, 0, NULL) < 0 || swr_init(b->remix) < 0) return -1;
    if (b->loud) pc_loud_reset(b->loud);   // the new layout starts the loudness filters afresh
    if (!b->cfg.dump_path) {
        b->skip_in += atomic_load(&b->wpos) - atomic_load(&b->rpos);   // what came in meanwhile
        pcm_pad(b, CHUNK / 48000.0 + 0.008, atomic_load(&b->out_serial));
        if (pc_out_start(b->out) != 0) return -1;
        b->target_locked = 0;
        b->fill_ema = b->integ = 0;
        b->pcm_gaps = pc_out_gaps(b->out);
        b->gaps_seen = 0;
        b->cooldown_until = 0;
        swr_set_compensation(b->swr, 0, COMP_DISTANCE);
        b->reset_steer = 1;
    }
    pcm_describe(b);
    return 0;
}

// auto_enc: one converted chunk (input layout, planar float): which stream, then remixed to
// the 5.1 output layout . The choice applies from the next encoder frame, so no 5.1
// sound is ever encoded as 2.0.
static int enc_fifo(SBBridge *b, uint8_t **data, int n, uint8_t **rbuf, int rmax) {
    if (n > 0) {
        int w = auto_want(b, data, n, b->stereo_out);
        if (w >= 0) {
            b->decided = 1;
            if (w != b->stereo_out) {
                b->stereo_out = w;
                if (b->pcm && pcm_reopen(b, w) < 0) return -1;
            }
        }
    }
    int k = swr_convert(b->remix, rbuf, rmax, n > 0 ? (const uint8_t **)data : NULL, n);
    return k < 0 || (k > 0 && pass_fifo(b, rbuf, k) < 0) ? -1 : 0;
}

// One converted chunk (input layout, planar float, 48 kHz) through both paths.
static int auto_fifo(SBBridge *b, uint8_t **data, int n, uint8_t **rbuf, int rmax) {
    if (n > 0) {
        int w = auto_want(b, data, n, b->upmixing);
        if (w >= 0) { auto_set(b, w, b->decided); b->decided = 1; }
        uint8_t *lr[2] = { data[b->fl], data[b->fr] };
        if (upmix_fifo(b, lr, n) < 0) return -1;
    }
    int k = swr_convert(b->remix, rbuf, rmax, n > 0 ? (const uint8_t **)data : NULL, n);
    if (k < 0 || (k > 0 && pass_fifo(b, rbuf, k) < 0)) return -1;
    auto_mix(b);
    return 0;
}

// PCM: `seconds` of silence into the output ring. PCM plays the moment it arrives (there's no
// burst gate building a cushion as with bitstreams), so the ring starts with one and is topped up
// at once when it runs low; the drift control alone (+-1000 ppm = 1 ms/s) would take far too long.
static void pcm_pad(SBBridge *b, double seconds, int serial) {
    int ch = b->enc_layout.nb_channels, frames = (int)(seconds * 48000);
    if (frames <= 0) return;
    float *z = av_calloc((size_t)frames * ch, sizeof(float));
    if (!z) return;
    pc_out_write(b->out, (const uint8_t *)z, frames * ch * (int)sizeof(float), NAN, &b->out_serial, serial);
    av_free(z);
}

// Holds the output ring at its target fill by trimming the resampler (input vs output clock).
//  - auto target (target_buffer_ms 0): 2 s after audio starts, lock onto the fill reached then
//    (the device's own buffer pulls ~30-40 ms ahead at start, so a fixed ring target only adds
//    delay), but never below one burst + 8 ms nor above one burst + 24 ms: on Windows the start-up
//    backlog (VB-Cable) left it at ~72 ms, and the excess is cut once at the lock. Each output gap
//    after that raises the target 8 ms (to one burst + 100 ms at most).
//  - PCM: after an underrun (pc_out_gaps went up) the ring is refilled to the target with silence.
//  - a jump of more than 40 ms over target (a virtual device delivering a backlog when its
//    clients start/stop) is cut at once by dropping that much input; following it at +-1000 ppm
//    would take a minute of wrong lip sync.
static void steer(SBBridge *b, int64_t produced, int serial) {
    if (b->cfg.dump_path) return;   // a file sink consumes instantly: nothing to steer against
    double fill = pc_out_buffered_seconds(b->out);
    b->fill_ema = b->fill_ema * 0.95 + fill * 0.05;
    atomic_store(&b->st_fill, b->fill_ema);
    // the output's write granularity: one burst, or (PCM) up to one worker chunk at a time
    double burst_s = b->pcm ? CHUNK / 48000.0 : pc_enc_burst_bytes(b->enc) / 4 / 48000.0;
    double want = b->target_locked ? b->target : burst_s + 0.008;
    long long pg = b->pcm ? pc_out_gaps(b->out) : 0;
    if (pg > b->pcm_gaps) {   // PCM underrun (the device played silence): refill the cushion at once
        b->pcm_gaps = pg;
        if (fill < want) pcm_pad(b, want - fill, serial);
        b->fill_ema = want;
        b->cooldown_until = produced + 48000 / 2;
        atomic_fetch_add(&b->jumps, 1);
    }
    if (!b->target_locked) {
        if (produced < b->settle_at) return;
        double min_safe = burst_s + 0.008, max_auto = burst_s + 0.024;
        b->target = b->cfg.target_buffer_ms > 0 ? b->cfg.target_buffer_ms / 1000.0
                  : b->fill_ema < min_safe ? min_safe : b->fill_ema > max_auto ? max_auto : b->fill_ema;
        b->gaps_seen = pc_out_gaps(b->out);
        b->target_locked = 1;
        b->integ = 0;
        b->comp_next = produced;
        double excess = b->fill_ema - b->target;   // start-up backlog above the target: cut it once
        if (excess > 0.004) {
            b->skip_in += (int64_t)(excess * b->in_rate);
            b->fill_ema = b->target;
            b->cooldown_until = produced + 2 * 48000;
        }
    }
    long long gaps = pc_out_gaps(b->out);   // an underrun after locking: the target was too low
    if (gaps > b->gaps_seen) {
        b->gaps_seen = gaps;
        if (b->cfg.target_buffer_ms <= 0 && b->target < burst_s + 0.100) b->target += 0.008;
    }
    if (produced < b->comp_next) return;
    double err = b->fill_ema - b->target;               // >0: too much buffered: input clock faster
    if (err > 0.040 && produced >= b->cooldown_until) {
        int64_t drop = (int64_t)(err * b->in_rate);
        b->skip_in += drop;                             // discarded as it arrives (the ring may hold less)
        atomic_fetch_add(&b->jumps, 1);
        b->cooldown_until = produced + 2 * 48000;       // let the ring and its average catch up
        b->fill_ema -= (double)drop / b->in_rate;
        return;
    }
    double dt = COMP_DISTANCE / 48000.0;
    // PI in ppm. Real clocks differ by tens of ppm, so: P 40 ppm per ms of error (an offset
    // closes with a ~25 s time constant); I slowly learns the steady drift, held to +-300 ppm
    // so it can't wind up (it used to, and pinned the correction at the limit).
    b->integ += -err * 1000.0 * KI_PPM_PER_MS_S * dt;
    if (b->integ > MAX_I_PPM) b->integ = MAX_I_PPM;
    if (b->integ < -MAX_I_PPM) b->integ = -MAX_I_PPM;
    double ppm = -err * 1000.0 * KP_PPM_PER_MS + b->integ;
    if (ppm > MAX_PPM) ppm = MAX_PPM;
    if (ppm < -MAX_PPM) ppm = -MAX_PPM;
    atomic_store(&b->st_ppm, ppm);
    swr_set_compensation(b->swr, (int)lrint(ppm * 1e-6 * COMP_DISTANCE), COMP_DISTANCE);
    b->comp_next = produced + COMP_DISTANCE;
}

static void update_peaks(SBBridge *b, const float *x, int n) {
    for (int i = 0; i < n; i++)
        for (int c = 0; c < b->in_ch && c < 8; c++) {
            float v = fabsf(x[i * b->in_ch + c]);
            if (v > b->peaks[c]) b->peaks[c] = v;
        }
    b->peak_frames += n;
}

static void *worker_thread(void *arg) {
    SBBridge *b = arg;
    int serial = atomic_load(&b->out_serial);
    float *chunk = av_malloc((size_t)CHUNK * b->in_ch * sizeof(float));
    int planes_ch = b->two_stage ? b->in_ch : b->upmixing ? 2 : b->enc_layout.nb_channels;
    enum AVSampleFormat pfmt = b->two_stage || b->upmixing ? AV_SAMPLE_FMT_FLTP : b->fmt;
    uint8_t **cvt = NULL, **rbuf = NULL;
    int cvt_max = swr_get_out_samples(b->swr, CHUNK) + 256;
    av_samples_alloc_array_and_samples(&cvt, NULL, planes_ch, cvt_max, pfmt, 0);
    if (b->two_stage) av_samples_alloc_array_and_samples(&rbuf, NULL, 8, cvt_max, b->fmt, 0);
    int64_t produced = 0;
    int primed = 0;
    for (;;) {
        if (atomic_load(&b->quit)) goto done;
        int n = ring_pop(b, chunk, CHUNK);
        if (n == 0) {
            if (atomic_load(&b->input_eof)) break;
            pc_sleep_us(1000);
            continue;
        }
        if (b->skip_in > 0) {   // a latency trim: discard input from the front
            int k = n < b->skip_in ? n : (int)b->skip_in;
            b->skip_in -= k;
            n -= k;
            if (n == 0) continue;
            memmove(chunk, chunk + (size_t)k * b->in_ch, (size_t)n * b->in_ch * sizeof(float));
        }
        if (!primed) {   // first real audio: the auto target locks 2 s from now
            primed = 1;
            b->settle_at = produced + 2 * 48000;
        }
        update_peaks(b, chunk, n);
        apply_pregain(b, chunk, n, b->in_ch);
        apply_vocal(b, chunk, n);
        const uint8_t *in[1] = { (const uint8_t *)chunk };
        int need = swr_get_out_samples(b->swr, n) + 256;
        if (need > cvt_max) {
            av_freep(&cvt[0]); av_freep(&cvt);
            cvt_max = need;
            av_samples_alloc_array_and_samples(&cvt, NULL, planes_ch, cvt_max, pfmt, 0);
            if (rbuf) {
                av_freep(&rbuf[0]); av_freep(&rbuf);
                av_samples_alloc_array_and_samples(&rbuf, NULL, 8, cvt_max, b->fmt, 0);
            }
        }
        int out = swr_convert(b->swr, cvt, cvt_max, in, n);
        if (out > 0) {
            produced += out;
            if ((b->autodetect ? auto_fifo(b, cvt, out, rbuf, cvt_max)
                 : b->auto_enc ? enc_fifo(b, cvt, out, rbuf, cvt_max) : to_fifo(b, cvt, out)) < 0 ||
                send_bursts(b, serial) < 0) goto done;
        }
        if (b->reset_steer) {   // the PCM output was reopened
            b->reset_steer = 0;
            b->settle_at = produced + 2 * 48000;
            b->comp_next = produced;
        }
        steer(b, produced, serial);
    }
    // end of a file input: drain the resampler and the upmix graph, pad the last frame
    {
        int out = swr_convert(b->swr, cvt, cvt_max, NULL, 0);
        if (b->autodetect) {   // both paths' tails, then whatever the current one holds
            if (out > 0) auto_fifo(b, cvt, out, rbuf, cvt_max);
            upmix_flush(b);
            int k = swr_convert(b->remix, rbuf, cvt_max, NULL, 0);
            if (k > 0) pass_fifo(b, rbuf, k);
            b->fade_pos = FADE;
            auto_mix(b);
        } else if (b->auto_enc) {
            if (out > 0) enc_fifo(b, cvt, out, rbuf, cvt_max);
            int k = swr_convert(b->remix, rbuf, cvt_max, NULL, 0);
            if (k > 0) pass_fifo(b, rbuf, k);
        } else {
            if (out > 0) to_fifo(b, cvt, out);
            if (b->upmixing) upmix_flush(b);
        }
        int left = b->pcm ? 0 : av_audio_fifo_size(b->fifo) % pc_enc_frame_size(b->enc);
        if (left) {
            int pad = pc_enc_frame_size(b->enc) - left;
            uint8_t **sil = NULL;
            if (av_samples_alloc_array_and_samples(&sil, NULL, b->enc_layout.nb_channels, pad, b->fmt, 0) >= 0) {
                av_samples_set_silence(sil, 0, pad, b->enc_layout.nb_channels, b->fmt);
                av_audio_fifo_write(b->fifo, (void **)sil, pad);
                av_freep(&sil[0]); av_freep(&sil);
            }
        }
        send_bursts(b, serial);
        // let a device play what's queued
        while (!b->cfg.dump_path && !atomic_load(&b->quit) && pc_out_buffered_seconds(b->out) > 0.005) pc_sleep_us(5000);
    }
done:
    if (cvt) { av_freep(&cvt[0]); av_freep(&cvt); }
    if (rbuf) { av_freep(&rbuf[0]); av_freep(&rbuf); }
    av_free(chunk);
    atomic_store(&b->worker_done, 1);
    return NULL;
}

// ---------------------------------------------------------------------------
// start / stop

int sb_bridge_start(SBBridge *b, const SBConfig *cfg, char *err, int errlen) {
    sb_bridge_stop(b);
    err[0] = 0;
    b->cfg = *cfg;
    b->s_input = cfg->input_uid ? av_strdup(cfg->input_uid) : NULL;
    b->s_file = cfg->input_file ? av_strdup(cfg->input_file) : NULL;
    b->s_output = cfg->output_uid ? av_strdup(cfg->output_uid) : NULL;
    b->s_dump = cfg->dump_path ? av_strdup(cfg->dump_path) : NULL;
    b->cfg.input_uid = b->s_input; b->cfg.input_file = b->s_file; b->cfg.output_uid = b->s_output; b->cfg.dump_path = b->s_dump;
    atomic_store(&b->quit, 0);
    atomic_store(&b->input_eof, 0);
    atomic_store(&b->worker_done, 0);
    atomic_store(&b->wpos, 0);
    atomic_store(&b->rpos, 0);
    atomic_store(&b->overruns, 0);
    b->fill_ema = b->integ = 0;
    b->out_samples = b->comp_next = 0;
    b->target = 0;
    b->target_locked = 0;
    b->skip_in = 0;
    b->pcm_gaps = 0;
    b->settle_at = INT64_MAX;
    b->cooldown_until = 0;
    atomic_store(&b->jumps, 0);
    memset(b->peaks, 0, sizeof(b->peaks));
    memset(b->out_peaks, 0, sizeof(b->out_peaks));

    // 1. input
    if (b->cfg.input_file) {
        if (open_input_file(b, b->cfg.input_file, err, errlen) < 0) goto fail;
    } else {
#if PC_HAVE_CAPTURE
        b->capfmt.channel_mask = 0;   // the Mac back-end doesn't report one
        b->cap = pccap_open(b->cfg.input_uid, &b->capfmt, err, errlen);
        if (!b->cap) goto fail;
        b->in_ch = b->capfmt.channels > 8 ? 8 : b->capfmt.channels;
        b->in_rate = b->capfmt.rate;
#else
        snprintf(err, errlen, "No capture back-end on this platform yet");
        goto fail;
#endif
    }
    b->ring_frames = (int)(RING_SECONDS * (b->in_rate > 0 ? b->in_rate : 48000));
    b->ring = av_calloc((size_t)b->ring_frames * b->in_ch, sizeof(float));
    if (!b->ring) { snprintf(err, errlen, "Out of memory"); goto fail; }

    // 2. what goes out, decided by the input's channel count: 1 or 2 channels are upmixed to 5.1
    //    (upmix on) or stay stereo; more than 2 pass through as they are (5.1, or 7.1 for PCM from
    //    7 or 8), loudness still applied
    PCUpmix up = upmix_settings(b);
    b->autodetect = up.enabled && b->in_ch > 2;   // stereo or not is decided from the audio
    b->upmixing = up.enabled && b->in_ch <= 2;
    // upmixed: the graph makes 5.1 with back surrounds, its aformat stage moves them to the side
    // pair, the layout both encoders take (FFmpeg's DTS encoder has no 5.1(back)) and the one
    // HDMI receivers expect for 5.1 PCM
    if (b->upmixing) b->enc_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_5POINT1;
    else if (b->in_ch > 2) b->enc_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_5POINT1;
    else b->enc_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO;
    const int hp_mode = b->cfg.codec == SB_CODEC_HEADPHONES;
    b->pcm = b->cfg.codec == SB_CODEC_PCM || hp_mode;
    int dts = b->cfg.codec == SB_CODEC_DTS;
    if (hp_mode) {
        // headphones: the speaker channels (5.1 from the upmix, or the input's own 5.1 / 7.1, or stereo) are made
        // binaural in send_pcm; the device is opened shared (Windows' mixer), stereo, 48 kHz
        if (!b->upmixing && b->in_ch >= 7) b->enc_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_7POINT1;
        b->pcm_multi = b->enc_layout;
        PCDeviceFormat sreq = { 0 };
        sreq.channels = 2;
        sreq.rate = 48000;
        sreq.channel_mask = 0x3;
        b->out = b->cfg.dump_path ? pc_out_open_file(b->cfg.dump_path, 0, 2, 48000, 0x3, err, errlen)
                                  : pc_out_open(b->cfg.output_uid ? b->cfg.output_uid : "", PC_STREAM_PCM, &sreq, err, errlen);
        if (!b->out) goto fail;
        if (pc_out_rate(b->out) != 48000) {
            snprintf(err, errlen, "The headphone output runs at %.0f Hz; headphones need it at 48 kHz (on a Mac: Audio MIDI "
                     "Setup, the device, Format 48,000 Hz)", pc_out_rate(b->out));
            goto fail;
        }
        b->dev_ch = pc_out_channels(b->out);
        b->pcm_shared = 1;
        b->fmt = AV_SAMPLE_FMT_FLT;
        b->auto_enc = 0;
        hp_free(b->hp);
        pc_xtc_free(&b->xtc);
        b->xtc_on = 0;
        b->hp = hp_create(48000);
        if (!b->hp) { snprintf(err, errlen, "Out of memory"); goto fail; }
        b->hp_seen = b->brir_seen = -1;   // settings and BRIR at the first write
        atomic_store(&b->hp_lat, 0);
    } else if (b->pcm) {
        // 3. multichannel PCM, exclusive: ask for the layout, then lay the audio out the way the
        //    device opened (its channel count and speaker order; pc_output converts the samples)
        if (!b->upmixing && b->in_ch >= 7) b->enc_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_7POINT1;
        b->pcm_multi = b->enc_layout;   // what auto_enc reopens at when multichannel comes back
        AVChannelLayout got = { 0 };
        b->out = pcm_open(b, &b->enc_layout, &got, err, errlen);
        if (!b->out) goto fail;
        b->enc_layout = got;
        b->fmt = AV_SAMPLE_FMT_FLT;
        // 2.0 while stereo plays means reopening at 2 channels; through the mixer the device
        // stays in Windows' speaker setup whatever we open, so there's nothing to switch
        b->auto_enc = !up.enabled && b->in_ch > 2 && !b->pcm_shared;
    } else {
        int64_t rate = dts ? (b->cfg.dts_bitrate_kbps > 0 && b->cfg.dts_bitrate_kbps < 1000 ? 754500 : 1509750)
                           : (int64_t)(b->cfg.ac3_bitrate_kbps > 0 ? FFMIN(b->cfg.ac3_bitrate_kbps, 640) : 640) * 1000;
        b->enc = pc_enc_open(dts ? AV_CODEC_ID_DTS : AV_CODEC_ID_AC3, &b->enc_layout, rate, err, errlen);
        if (!b->enc) goto fail;
        b->fmt = pc_enc_sample_fmt(b->enc);
        b->auto_enc = !up.enabled && b->in_ch > 2;
        if (b->auto_enc) {   // the 2.0 encoder beside it; without one (can't happen), 5.1 only
            AVChannelLayout st = AV_CHANNEL_LAYOUT_STEREO;
            char e2[256] = "";
            b->enc2 = pc_enc_open(dts ? AV_CODEC_ID_DTS : AV_CODEC_ID_AC3, &st, rate, e2, sizeof(e2));
            if (!b->enc2 || pc_enc_frame_size(b->enc2) != pc_enc_frame_size(b->enc) ||
                pc_enc_burst_bytes(b->enc2) != pc_enc_burst_bytes(b->enc) || pc_enc_sample_fmt(b->enc2) != b->fmt ||
                av_samples_alloc_array_and_samples(&b->st2, NULL, 2, pc_enc_frame_size(b->enc), b->fmt, 0) < 0) {
                pc_enc_close(&b->enc2);
                b->auto_enc = 0;
            }
        }

        // 3. output (exclusive IEC 61937), or a file
        if (b->cfg.dump_path) b->out = pc_out_open_file(b->cfg.dump_path, 1, 2, 48000, 0, err, errlen);
        else b->out = pc_out_open(b->cfg.output_uid ? b->cfg.output_uid : "", dts ? PC_STREAM_IEC61937_DTS : PC_STREAM_IEC61937_AC3,
                                  NULL, err, errlen);
        if (!b->out) goto fail;
        pc_out_set_burst_size(b->out, pc_enc_burst_bytes(b->enc));
        const uint8_t *sil = NULL;
        int sn = pc_enc_silence_burst(b->enc, &sil);
        if (sn > 0) {
            pc_out_set_silence_burst(b->out, sil, sn);
            memcpy(b->silence, sil, sn);
            b->silence_len = sn;
        }
    }

    // 4. converters: the input's channels/rate -> 48 kHz planar (stereo for the upmix)
    AVChannelLayout in_lay = { 0 }, stereo = AV_CHANNEL_LAYOUT_STEREO;
    input_layout(b, &in_lay);
    av_channel_layout_uninit(&b->in_lay);
    av_channel_layout_copy(&b->in_lay, &in_lay);
    //    auto: to the input's own layout (planar), then both paths: FL/FR into the upmix, and
    //    everything remixed to the output's layout (b->remix, no resampling) for pass-through.
    b->two_stage = b->autodetect || b->auto_enc;
    const AVChannelLayout *cvt_lay = b->two_stage ? &in_lay : b->upmixing ? &stereo : &b->enc_layout;
    enum AVSampleFormat cvt_fmt = b->two_stage || b->upmixing ? AV_SAMPLE_FMT_FLTP : b->fmt;
    if (swr_alloc_set_opts2(&b->swr, cvt_lay, cvt_fmt, 48000,
                            &in_lay, AV_SAMPLE_FMT_FLT, (int)lrint(b->in_rate), 0, NULL) < 0 || swr_init(b->swr) < 0 ||
        (b->two_stage && (swr_alloc_set_opts2(&b->remix, &b->enc_layout, b->fmt, 48000, &in_lay, AV_SAMPLE_FMT_FLTP,
                                               48000, 0, NULL) < 0 || swr_init(b->remix) < 0))) {
        snprintf(err, errlen, "Resampler setup failed");
        goto fail;
    }
    if (b->two_stage) {
        b->stereo_out = 0;
        b->fl = av_channel_layout_index_from_channel(&in_lay, AV_CHAN_FRONT_LEFT);
        b->fr = av_channel_layout_index_from_channel(&in_lay, AV_CHAN_FRONT_RIGHT);
        if (b->fl < 0 || b->fr < 0) { b->fl = 0; b->fr = 1; }
        b->decided = 0;
        b->front_only = 0;
        b->fade_pos = FADE;
    }
    if (b->upmixing || b->autodetect) {
        b->um = pc_upmix_create(&up, 48000, &b->enc_layout, b->fmt, err, errlen);
        if (!b->um) goto fail;
        b->um_gen = atomic_load(&b->upmix_gen);
    }
    b->loud = pc_loud_create(48000);
    b->vocal = pc_vocal_create((int)lrint(b->in_rate));
    pc_monosur_free(&b->mono);
    if (b->upmixing || b->autodetect) b->mono = pc_monosur_create(48000);
    if (!b->loud) { snprintf(err, errlen, "Out of memory"); goto fail; }
    b->loud_gen_seen = atomic_load(&b->loud_gen);
    {
        pc_mutex_lock(&b->lock);
        PCLoudness l = b->loudness;
        pc_mutex_unlock(&b->lock);
        pc_loud_set(b->loud, &l);
    }
    b->fifo = av_audio_fifo_alloc(b->fmt, b->enc_layout.nb_channels, b->pcm ? CHUNK * 2 : pc_enc_frame_size(b->enc) * 4);
    b->um_out = b->pass_out = b->fifo;
    if (b->autodetect) {
        b->fifo_up = av_audio_fifo_alloc(b->fmt, b->enc_layout.nb_channels, MIX_MAX);
        b->fifo_pass = av_audio_fifo_alloc(b->fmt, b->enc_layout.nb_channels, MIX_MAX);
        if (!b->fifo_up || !b->fifo_pass ||
            av_samples_alloc_array_and_samples(&b->mix_a, NULL, b->enc_layout.nb_channels, MIX_MAX, b->fmt, 0) < 0 ||
            av_samples_alloc_array_and_samples(&b->mix_b, NULL, b->enc_layout.nb_channels, MIX_MAX, b->fmt, 0) < 0) {
            snprintf(err, errlen, "Out of memory");
            goto fail;
        }
        b->um_out = b->fifo_up;
        b->pass_out = b->fifo_pass;
    }

    char lay[64] = "";
    av_channel_layout_describe(&b->enc_layout, lay, sizeof(lay));
    pc_mutex_lock(&b->lock);
    if (b->hp)
        snprintf(b->out_desc, sizeof(b->out_desc), "%s from %s 48 kHz%s -> %s",
                 b->hp_cfg.speakers ? "Virtual surround speakers: binaural with crosstalk cancellation" : "Headphones: binaural", lay,
                 b->autodetect ? " (stereo upmixed, multichannel as it is)" : b->upmixing ? " (upmixed from stereo)" : "",
                 pc_out_description(b->out));
    else if (b->pcm)
        snprintf(b->out_desc, sizeof(b->out_desc), "PCM %s 48 kHz%s%s -> %s", lay,
                 b->autodetect ? " (stereo upmixed, multichannel passed through)" : b->auto_enc ? " (2.0 while stereo plays)"
                 : b->upmixing ? " (upmixed from stereo)" : "",
                 b->pcm_shared ? ", through Windows' mixer (exclusive mode is off)" : ", exclusive",
                 pc_out_description(b->out));
    else
        snprintf(b->out_desc, sizeof(b->out_desc), "%s %s %lld kb/s%s, IEC 61937 -> %s", dts ? "DTS" : "Dolby Digital", lay,
                 (long long)(pc_enc_bit_rate(b->enc) / 1000),
                 b->autodetect ? " (stereo upmixed, multichannel passed through)" : b->auto_enc ? " (2.0 while stereo plays)"
                 : b->upmixing ? " (upmixed from stereo)" : "",
                 pc_out_description(b->out));
    pc_mutex_unlock(&b->lock);

    // 5. go: output first (it plays keep-alive silence until data arrives), then the input
    if (b->pcm && !b->cfg.dump_path) pcm_pad(b, CHUNK / 48000.0 + 0.008, atomic_load(&b->out_serial));   // the cushion
    if (!b->cfg.dump_path && pc_out_start(b->out) != 0) { snprintf(err, errlen, "Could not start the output"); goto fail; }
    if (pc_thread_create(&b->worker, worker_thread, b) != 0) { snprintf(err, errlen, "Thread start failed"); goto fail; }
    b->have_worker = 1;
    if (b->cfg.input_file) {
        if (pc_thread_create(&b->feeder, feeder_thread, b) != 0) { snprintf(err, errlen, "Thread start failed"); goto fail; }
        b->have_feeder = 1;
    } else {
#if PC_HAVE_CAPTURE
        if (pccap_start(b->cap, on_capture, b) != 0) { snprintf(err, errlen, "Could not start capturing"); goto fail; }
#endif
    }
    b->running = 1;
    return 0;
fail:
    sb_bridge_stop(b);
    return -1;
}

void sb_bridge_wait(SBBridge *b) {
    if (b->have_feeder) { pc_thread_join(b->feeder); b->have_feeder = 0; }
    if (b->have_worker) { pc_thread_join(b->worker); b->have_worker = 0; }
}

void sb_bridge_stop(SBBridge *b) {
    atomic_store(&b->quit, 1);
    atomic_fetch_add(&b->out_serial, 1);       // unblocks a pending pc_out_write
#if PC_HAVE_CAPTURE
    if (b->cap) { pccap_close(b->cap); b->cap = NULL; }
#endif
    sb_bridge_wait(b);
    if (b->out) { pc_out_close(b->out); b->out = NULL; }   // restores the device (hog, format)
    pc_enc_close(&b->enc);
    pc_enc_close(&b->enc2);
    if (b->st2) { av_freep(&b->st2[0]); av_freep(&b->st2); }
    pc_upmix_free(&b->um);
    pc_loud_free(&b->loud);
    pc_vocal_free(&b->vocal);
    pc_monosur_free(&b->mono);
    hp_free(b->hp);
    pc_xtc_free(&b->xtc);
    b->hp = NULL;
    swr_free(&b->swr);
    swr_free(&b->remix);
    if (b->fifo) { av_audio_fifo_free(b->fifo); b->fifo = NULL; }
    if (b->fifo_up) { av_audio_fifo_free(b->fifo_up); b->fifo_up = NULL; }
    if (b->fifo_pass) { av_audio_fifo_free(b->fifo_pass); b->fifo_pass = NULL; }
    if (b->mix_a) { av_freep(&b->mix_a[0]); av_freep(&b->mix_a); }
    if (b->mix_b) { av_freep(&b->mix_b[0]); av_freep(&b->mix_b); }
    avcodec_free_context(&b->idec);
    avformat_close_input(&b->ifmt);
    av_freep(&b->ring);
    free_cfg_strings(b);
    b->running = 0;
    b->upmixing = 0;
    b->autodetect = 0;
    b->auto_enc = b->two_stage = 0;
    b->stereo_out = 0;
    b->pcm = 0;
}

void sb_bridge_status(SBBridge *b, SBStatus *st) {
    memset(st, 0, sizeof(*st));
    st->running = b->running && !atomic_load(&b->worker_done);   // a file input finishes by itself
    st->upmixing = b->upmixing;
    st->channels = b->in_ch;
    st->out_channels = !b->running ? 0 : b->auto_enc && b->stereo_out ? 2 : b->enc_layout.nb_channels;
    pc_mutex_lock(&b->lock);
    snprintf(st->input, sizeof(st->input), "%s", b->capfmt.description);
    snprintf(st->output, sizeof(st->output), "%s", b->out_desc);
    pc_mutex_unlock(&b->lock);
    st->buffer_ms = atomic_load(&b->st_fill) * 1000;
    st->drift_ppm = atomic_load(&b->st_ppm);
    st->overruns = atomic_load(&b->overruns);
    st->jumps = atomic_load(&b->jumps);
    pc_mutex_lock(&b->lock);   // the worker swaps b->out when PCM changes format
    st->gaps = b->out ? pc_out_gaps(b->out) : 0;
    double out_lat = b->out && !b->cfg.dump_path ? pc_out_latency(b->out) : 0;
    pc_mutex_unlock(&b->lock);
    st->target_ms = b->target_locked ? b->target * 1000 : 0;
    double lat = b->capfmt.latency + (b->upmixing ? 2048 / 48000.0 : 0) + (CHUNK / 2) / (b->in_rate > 0 ? b->in_rate : 48000)
               + (b->enc ? pc_enc_frame_size(b->enc) / 48000.0 : 0) + atomic_load(&b->st_fill)
               + out_lat + atomic_load(&b->hp_lat) / 48000.0;
    st->latency_ms = lat * 1000;
    for (int c = 0; c < 8; c++) {
        st->peak_db[c] = b->peaks[c] > 1e-6f ? 20 * log10f(b->peaks[c]) : -120;
        st->out_peak_db[c] = b->out_peaks[c] > 1e-6f ? 20 * log10f(b->out_peaks[c]) : -120;
        if (b->peak_frames > 24000) { b->peaks[c] *= 0.5f; b->out_peaks[c] *= 0.5f; }   // decay so the meters follow the music
    }
    if (b->running) {
        // what's in use: a 5.1 cable carrying stereo is 2 channels in, whatever goes out
        st->in_mask = b->in_lay.order == AV_CHANNEL_ORDER_NATIVE ? (unsigned)b->in_lay.u.mask : 0;
        int stereo_in = (b->autodetect && b->upmixing) || (b->auto_enc && b->stereo_out);
        st->in_active = stereo_in && st->in_mask ? (unsigned)(AV_CH_FRONT_LEFT | AV_CH_FRONT_RIGHT) : st->in_mask;
        st->out_mask = b->auto_enc && b->stereo_out && !b->pcm ? (unsigned)AV_CH_LAYOUT_STEREO
                     : b->enc_layout.order == AV_CHANNEL_ORDER_NATIVE ? (unsigned)b->enc_layout.u.mask : 0;
    }
    if (b->peak_frames > 24000) b->peak_frames = 0;
}
