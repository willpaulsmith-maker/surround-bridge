// Choices for the combo boxes (value + label), the same as the Mac app's pickers.
using System.Linq;

namespace SurroundBridge;

public sealed record Choice(object Value, string Label)
{
    public override string ToString() => Label;
}

public static class Options
{
    public static Choice[] UpmixModes { get; } = UpmixSettings.Modes.Select(m => new Choice(m, UpmixSettings.Title(m))).ToArray();
    public static Choice[] TrebleModes { get; } = { new(0, "Fade the boost to flat (ISO 226 has no data there)"),
                                                    new(1, "Hold the 12.5 kHz boost up to 20 kHz"),
                                                    new(2, "Continue the slope, up to the bass boost") };
    public static Choice[] Codecs { get; } = { new(0, "Dolby Digital (AC3)"), new(1, "DTS"), new(2, "Multichannel PCM"), new(3, "Headphones (virtual surround)"), new(4, "Virtual surround speakers (two speakers)") };
    public static Choice[] MonoModes { get; } = { new(0, "Off"), new(1, "Automatic (when the sound is mono)"), new(2, "Always (also for stereo)") };
    public static Choice[] MonoSizes { get; } = { new(0, "Room"), new(1, "Small room") };
    public static Choice[] HpModels { get; } = { new(0, "Modelled room (built in)"), new(1, "BRIR file (HeSuVi / Impulcifer)") };
    public static Choice[] HpRooms { get; } = { new(0, "Small"), new(1, "Medium"), new(2, "Large") };
    public static Choice[] Ac3Bitrates { get; } = { new(384, "384 kb/s"), new(448, "448 kb/s (DVD)"), new(640, "640 kb/s (best)") };
    public static Choice[] DtsBitrates { get; } = { new(1509, "1509 kb/s (full rate, best)"), new(754, "754 kb/s (half rate)") };
    public static Choice[] Crossovers { get; } = new[] { 60, 80, 100, 120, 150, 200, 250 }.Select(v => new Choice(v, $"{v} Hz")).ToArray();
    public static Choice[] LfeMoves { get; } = { new(false, "Copy (main speakers keep it)"), new(true, "Move (small main speakers)") };
    public static Choice[] HighCuts { get; } =
        new[] { new Choice(0, "Off") }.Concat(new[] { 4000, 6000, 7000, 8000, 10000, 12000, 16000 }.Select(v => new Choice(v, $"{v / 1000} kHz"))).ToArray();
}
