// P/Invoke bindings for bridgecore.dll (core/include/bridge.h, bridge_win.h, pc_types.h).
// Struct layouts must match the C headers exactly (default x64 packing).
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace SurroundBridge;

internal static unsafe class Native
{
    private const string Dll = "bridgecore.dll";

    public const int SB_CODEC_AC3 = 0, SB_CODEC_DTS = 1, SB_CODEC_PCM = 2, SB_CODEC_HEADPHONES = 3;   // PCM: multichannel, exclusive (Mac 1.2.0)

    [StructLayout(LayoutKind.Sequential)]
    public struct PCDevice
    {
        public fixed byte uid[256];
        public fixed byte name[256];
        public int output_channels;
        public int is_hdmi;
        public int is_digital;
        public int has_compressed_formats;
        public int is_default;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PCUpmix
    {
        public int enabled;
        public int include_video;
        public float surround_db;
        public float center;
        public float width;
        public float lfe_db;
        public int crossover_hz;
        public int lfe_move;
        public float bass_db;           // the old tone shelves: kept for the layout, the bridge ignores them
        public float rear_delay_ms;
        public int rear_highcut_hz;
        public float treble_db;         // (the loudness filter replaced them)
    }

    /// ISO 226 loudness compensation (core/include/bridge.h PCLoudness): seven ints.
    [StructLayout(LayoutKind.Sequential)]
    public struct PCLoudness
    {
        public int enabled;
        public int listen_db;
        public int ref_db;
        public int strength_pct;
        public int limit_db;
        public int extrapolate;
        public int keep_level;
        // appended 2026-12-14 (bridge.h): from the ISO 226 Loudness APO
        public int treble_mode;        // above 12.5 kHz: 0 fade, 1 hold, 2 continue the slope (up to the bass boost)
        public int follow_volume;      // 1: listen_db is the level at full volume, volume_db is added
        public float volume_db;        // the followed volume (0 = full)
        public int vinyl;
        public int vinyl_amount_pct;   // 0..300
        public int vinyl_mono_hz;      // < 40 = off, up to 300
        public int vinyl_warmth_pct;   // 0..300
        public int vinyl_noise_pct;    // 0..100
        public int vinyl_wow_pct;      // 0..100
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct SBConfig
    {
        public IntPtr input_uid;        // UTF-8 (the bridge copies the strings)
        public IntPtr input_file;
        public int input_realtime;
        public IntPtr output_uid;
        public IntPtr dump_path;
        public int codec;
        public int ac3_bitrate_kbps;
        public int dts_bitrate_kbps;
        public double target_buffer_ms;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct SBStatus
    {
        public int running;
        public int upmixing;
        public fixed byte input[256];
        public fixed byte output[512];
        public double buffer_ms;
        public double drift_ppm;
        public double latency_ms;
        public long overruns;
        public long jumps;
        public double target_ms;
        public fixed float peak_db[8];
        public int channels;
        public long gaps;
        public int out_channels;
        public fixed float out_peak_db[8];
        public uint in_mask;
        public uint in_active;
        public uint out_mask;
    }

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate void DeviceChangeCallback(IntPtr ctx);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern IntPtr sb_bridge_create();
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_destroy(IntPtr b);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern int sb_bridge_start(IntPtr b, ref SBConfig cfg, byte* err, int errlen);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_stop(IntPtr b);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_set_upmix(IntPtr b, ref PCUpmix u);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_set_loudness(IntPtr b, ref PCLoudness l);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_set_pregain(IntPtr b, float db);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_set_vocal(IntPtr b, float percent);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_set_vocal_duck(IntPtr b, int on);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_set_mono(IntPtr b, int mode, int amountPct, int smallRoom);
    [StructLayout(LayoutKind.Sequential)]
    public struct SBHeadphones { public int model, room, room_pct; public float bass_db; public int brir_eq, bypass, speakers, spk_span, spk_pct; }
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_set_headphones(IntPtr b, ref SBHeadphones h);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] private static extern int sb_bridge_load_brir(IntPtr b, byte[]? path, byte[] err, int errlen);
    /// Loads a BRIR set (null or "" clears it). Null on success, else the reason.
    public static string? LoadBrir(IntPtr b, string? path)
    {
        var err = new byte[256];
        byte[]? utf8 = string.IsNullOrEmpty(path) ? null : System.Text.Encoding.UTF8.GetBytes(path + "\0");
        if (sb_bridge_load_brir(b, utf8, err, err.Length) == 0) return null;
        int n = Array.IndexOf(err, (byte)0);
        return System.Text.Encoding.UTF8.GetString(err, 0, n < 0 ? err.Length : n);
    }
    /// The loudness filter's response for these settings (core/pc_loudness.h), for the curve in Settings.
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    public static extern int pc_loudness_curve(ref PCLoudness l, int rate, int n, [Out] double[] freqHz, [Out] double[] gainDb);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    public static extern int pc_vinyl_curve(ref PCLoudness l, int rate, int n, [Out] double[] freqHz, [Out] double[] gainDb);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern int sb_win_endpoint_volume_db(byte[] uid, out float db);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void sb_bridge_status(IntPtr b, out SBStatus st);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern int sb_list_inputs([Out] PCDevice[] o, int max);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern int sb_list_outputs([Out] PCDevice[] o, int max);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern void pc_set_device_change_callback(DeviceChangeCallback? cb, IntPtr ctx);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern int sb_win_default_output(int role, byte* uid, int len);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] public static extern int sb_win_set_default_output(int role, byte[] uid);

    public static string Str(byte* p, int max)
    {
        int n = 0;
        while (n < max && p[n] != 0) n++;
        return Encoding.UTF8.GetString(p, n);
    }

    public static byte[] Utf8z(string s) => Encoding.UTF8.GetBytes(s + "\0");

    public static IntPtr AllocUtf8(string? s) => s == null ? IntPtr.Zero : Marshal.StringToCoTaskMemUTF8(s);

    public record Device(string Uid, string Name, int Channels, bool IsHdmi, bool HasBitstream, bool IsDefault);

    private static Device[] Convert(PCDevice[] raw, int n)
    {
        var list = new Device[Math.Max(0, n)];
        for (int i = 0; i < list.Length; i++)
        {
            fixed (PCDevice* d = &raw[i])
                list[i] = new Device(Str(d->uid, 256), Str(d->name, 256), d->output_channels, d->is_hdmi != 0,
                                     d->has_compressed_formats != 0, d->is_default != 0);
        }
        return list;
    }

    public static Device[] Inputs() { var r = new PCDevice[64]; return Convert(r, sb_list_inputs(r, 64)); }
    public static Device[] Outputs() { var r = new PCDevice[64]; return Convert(r, sb_list_outputs(r, 64)); }

    /// role 0: what apps play to (console + multimedia); 1: communications.
    public static string? DefaultOutput(int role)
    {
        byte* buf = stackalloc byte[512];
        return sb_win_default_output(role, buf, 512) == 0 ? Str(buf, 512) : null;
    }

    public static bool SetDefaultOutput(int role, string uid) => sb_win_set_default_output(role, Utf8z(uid)) == 0;
    /// A render endpoint's master volume in dB (0 = full), or null if it can't be read.
    public static float? EndpointVolumeDb(string uid)
    {
        try { return sb_win_endpoint_volume_db(Utf8z(uid), out var db) == 0 ? Math.Min(0f, db) : null; }
        catch (EntryPointNotFoundException) { return null; }
    }
}
