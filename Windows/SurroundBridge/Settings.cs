// Persisted settings: %APPDATA%\Surround Bridge\settings.json (same keys as the Mac app's
// UserDefaults where they mean the same). SURROUND_BRIDGE_SETTINGS=<file> points somewhere else:
// always use that in tests, never the user's own file.
using System;
using System.IO;
using System.Text.Json;

namespace SurroundBridge;

public sealed class Settings
{
    public bool enabled { get; set; }
    public string outputUID { get; set; } = "";
    public string outputName { get; set; } = "";
    public int codec { get; set; }                  // 0 AC3, 1 DTS, 2 multichannel PCM, 3 headphones (1.7.0)
    public int ac3Bitrate { get; set; } = 640;
    public int dtsBitrate { get; set; } = 1509;
    public bool autoSwitchOutput { get; set; } = true;
    public UpmixSettings upmix { get; set; } = new();
    public LoudnessSettings loudness { get; set; } = new();
    // mono to surround (1.7.0, as Surround Player's): 0 off, 1 auto, 2 always; the room's level; 0 room, 1 small room
    public int monoMode { get; set; } = 1;
    public int monoAmountPct { get; set; } = 50;
    public int monoSize { get; set; } = 0;
    // headphones (codec 3, 1.7.0): the virtual room
    public int hpModel { get; set; } = 0;           // 0 modelled room, 1 BRIR file
    public int hpRoom { get; set; } = 1;            // 0 small, 1 medium, 2 large
    public int hpRoomPct { get; set; } = 50;
    public double hpBassDb { get; set; } = 0;
    public string hpBrirPath { get; set; } = "";
    public bool hpBrirEq { get; set; } = true;
    public bool hpVirtual { get; set; } = true;     // 1.7.2: off = a plain stereo mix (to compare)
    // virtual surround speakers (codec 4, 1.8.0)
    public int spkSpan { get; set; } = 60;          // degrees between the speakers, seen from the seat (20..120)
    public int spkStrength { get; set; } = 80;      // crosstalk cancellation 0..100
    public int spkRoomPct { get; set; } = 20;       // the modelled room's level (the real room adds its own)
    // the default outputs before the bridge switched them to the cable (restored when it's off,
    // or at the next launch after a crash)
    public string? restoreOutputUID { get; set; }
    public string? restoreCommsOutputUID { get; set; }

    public static string FilePath =>
        Environment.GetEnvironmentVariable("SURROUND_BRIDGE_SETTINGS") is { Length: > 0 } p ? p
        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Surround Bridge", "settings.json");

    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true };

    public static Settings Load()
    {
        try
        {
            if (File.Exists(FilePath))
                return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath), Json) ?? new Settings();
        }
        catch { /* unreadable: start from defaults (the file is rewritten on the next change) */ }
        return new Settings();
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            var tmp = FilePath + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(this, Json));
            File.Move(tmp, FilePath, true);
        }
        catch { /* best effort */ }
    }
}
