// ISO 226 loudness compensation settings (core/pc_loudness.c): the replacement for the old
// bass/treble tone controls. Quiet sound loses bass, and treble to a lesser extent, to the ear;
// given how loud you are listening and the level the material was balanced at, the filter puts
// back what is missing. Kept out of the upmix presets so it survives mode changes.
using System.Text.Json.Serialization;

namespace SurroundBridge;

public sealed record LoudnessSettings
{
    public bool Enabled { get; init; }
    public int ListenDb { get; init; } = 60;          // 10..120 dB SPL: how loud it is at your ears
    public int RefDb { get; init; } = 83;             // 10..120 dB SPL: no correction at this level (cinema reference)
    public int StrengthPct { get; init; } = 100;      // 0..100
    public int LimitDb { get; init; } = 15;           // 3..30: the largest boost or cut anywhere
    public bool Extrapolate { get; init; } = true;    // go beyond the standard's 20..90 phon range
    public bool KeepLevel { get; init; } = true;      // no headroom cut: peaks go through a limiter instead
    // 2026-12-14, from the ISO 226 Loudness APO
    public int TrebleMode { get; init; }              // above 12.5 kHz: 0 fade to flat, 1 hold, 2 continue the slope
    public bool FollowVolume { get; init; }           // ListenDb is the level at full volume; the cable's volume moves it
    public bool Vinyl { get; init; }                  // the Vinyl feel stage
    public int VinylAmountPct { get; init; } = 100;   // 0..300
    public int VinylMonoHz { get; init; } = 150;      // < 40 = off
    public int VinylWarmthPct { get; init; } = 30;    // 0..300
    public int VinylNoisePct { get; init; }           // 0..100
    public int VinylWowPct { get; init; }             // 0..100
    // 2026-12-15: pre-gain (headroom), -12..0 dB, before everything (sb_bridge_set_pregain; not part of PCLoudness)
    public int PreGainDb { get; init; }
    // 2026-12-17: vocal enhancement, after the pre-gain (sb_bridge_set_vocal; not part of PCLoudness either)
    public bool Vocal { get; init; }
    public int VocalAmountPct { get; init; } = 50;    // 0..200 (100 = the strength before Win 1.6.2 / Mac 1.5.2)
    public bool VocalDuck { get; init; } = true;      // also turn the rest down under the voice

    /// The engine's settings, with the followed volume (dB, 0 = full).
    internal Native.PCLoudness EngineAt(float volumeDb) => new()
    {
        enabled = Enabled ? 1 : 0,
        listen_db = ListenDb,
        ref_db = RefDb,
        strength_pct = StrengthPct,
        limit_db = LimitDb,
        extrapolate = Extrapolate ? 1 : 0,
        keep_level = KeepLevel ? 1 : 0,
        treble_mode = TrebleMode,
        follow_volume = FollowVolume ? 1 : 0,
        volume_db = volumeDb,
        vinyl = Vinyl ? 1 : 0,
        vinyl_amount_pct = VinylAmountPct,
        vinyl_mono_hz = VinylMonoHz,
        vinyl_warmth_pct = VinylWarmthPct,
        vinyl_noise_pct = VinylNoisePct,
        vinyl_wow_pct = VinylWowPct,
    };
    [JsonIgnore] internal Native.PCLoudness Engine => EngineAt(0);
}
