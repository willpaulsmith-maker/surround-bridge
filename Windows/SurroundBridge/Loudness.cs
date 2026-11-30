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

    [JsonIgnore] internal Native.PCLoudness Engine => new()
    {
        enabled = Enabled ? 1 : 0,
        listen_db = ListenDb,
        ref_db = RefDb,
        strength_pct = StrengthPct,
        limit_db = LimitDb,
        extrapolate = Extrapolate ? 1 : 0,
        keep_level = KeepLevel ? 1 : 0,
    };
}
