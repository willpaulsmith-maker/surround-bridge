// The loudness filter's frequency response, drawn under the sliders in Settings ▸ Upmix ▸ Loudness.
// The curve comes from the engine itself (pc_loudness_curve: the fitted biquads plus the preamp),
// so it shows exactly what the filter does with the current settings. Redrawn on every change.
// DataContext: BridgeModel.
using System;
using System.ComponentModel;
using System.Globalization;
using System.Windows;
using System.Windows.Media;

namespace SurroundBridge;

public sealed class LoudnessCurve : FrameworkElement
{
    private const int N = 160;
    private static readonly double[] Ticks = { 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000 };
    private readonly double[] _f = new double[N], _g = new double[N];
    private BridgeModel? _model;
    private bool _have;
    private string? _error;   // why there's no curve (shown on the graph instead of a silent flat line)

    public LoudnessCurve()
    {
        Height = 150;
        DataContextChanged += (_, _) => Attach(DataContext as BridgeModel);
    }

    private void Attach(BridgeModel? m)
    {
        if (_model != null) _model.PropertyChanged -= OnModel;
        _model = m;
        if (_model != null) _model.PropertyChanged += OnModel;
        Recompute();
    }

    private void OnModel(object? sender, PropertyChangedEventArgs e)
    {
        if (string.IsNullOrEmpty(e.PropertyName) || e.PropertyName == nameof(BridgeModel.Loudness)) Recompute();
    }

    private void Recompute()
    {
        _have = false;
        _error = null;
        if (_model != null)
        {
            try
            {
                // computed as if switched on, so the sliders' effect shows even while it's off (drawn as a preview)
                var l = _model.Loudness.Engine;
                l.enabled = 1;
                _have = Native.pc_loudness_curve(ref l, 48000, N, _f, _g) == N;
                if (!_have) _error = "Curve unavailable (the engine returned nothing)";
            }
            catch (DllNotFoundException) { _error = "Curve unavailable: bridgecore.dll not found"; }
            catch (EntryPointNotFoundException) { _error = "Curve unavailable: this bridgecore.dll has no pc_loudness_curve"; }
        }
        InvalidateVisual();
    }

    private Brush Res(string key, Color fallback) => TryFindResource(key) as Brush ?? new SolidColorBrush(fallback);

    protected override void OnRender(DrawingContext dc)
    {
        double w = ActualWidth, h = ActualHeight;
        if (w < 80 || h < 60) return;
        var text = Res("SubText", Colors.Gray);
        var grid = Res("Track", Colors.LightGray);
        var accent = Res("Accent", Colors.SlateBlue);
        double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        FormattedText Label(string s) => new(s, CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                                             new Typeface("Segoe UI"), 10.5, text, dip);

        // range: at least -6..+6 dB, widened to whole 5 dB steps around the curve
        double lo = -6, hi = 6;
        if (_have) foreach (var g in _g) { lo = Math.Min(lo, g); hi = Math.Max(hi, g); }
        lo = Math.Floor(lo / 5) * 5; hi = Math.Ceiling(hi / 5) * 5;
        const double left = 34, right = 6, top = 6, bottom = 18;
        double pw = w - left - right, ph = h - top - bottom;
        double X(double f) => left + pw * Math.Log(f / 20.0) / Math.Log(1000.0);
        double Y(double db) => top + ph * (hi - db) / (hi - lo);

        var gridPen = new Pen(grid, 1);
        double step = hi - lo > 30 ? 10 : 5;
        for (double db = lo; db <= hi + 0.01; db += step)
        {
            dc.DrawLine(gridPen, new Point(left, Y(db)), new Point(left + pw, Y(db)));
            var t = Label(db > 0 ? $"+{db:0}" : $"{db:0}");
            dc.DrawText(t, new Point(left - 4 - t.Width, Y(db) - t.Height / 2));
        }
        foreach (var f in Ticks)
        {
            dc.DrawLine(gridPen, new Point(X(f), top), new Point(X(f), top + ph));
            if (f is 20 or 100 or 1000 or 10000 or 20000)
            {
                var t = Label(f >= 1000 ? $"{f / 1000:0}k" : $"{f:0}");
                double x = Math.Min(Math.Max(X(f) - t.Width / 2, left), left + pw - t.Width);
                dc.DrawText(t, new Point(x, top + ph + 3));
            }
        }
        var zero = new Pen(text, 1) { DashStyle = new DashStyle(new double[] { 3, 3 }, 0) };
        dc.DrawLine(zero, new Point(left, Y(0)), new Point(left + pw, Y(0)));
        if (!_have)
        {
            if (_error != null) { var e = Label(_error); dc.DrawText(e, new Point(left + (pw - e.Width) / 2, Y(0) - e.Height - 4)); }
            return;
        }

        var geo = new StreamGeometry();
        using (var ctx = geo.Open())
        {
            ctx.BeginFigure(new Point(X(_f[0]), Y(_g[0])), false, false);
            for (int i = 1; i < N; i++) ctx.LineTo(new Point(X(_f[i]), Y(_g[i])), true, true);
        }
        geo.Freeze();
        var on = _model?.LoudEnabled == true;
        var pen = new Pen(on ? accent : text, 2) { LineJoin = PenLineJoin.Round };
        if (!on) pen.DashStyle = new DashStyle(new double[] { 2, 2 }, 0);
        dc.DrawGeometry(null, pen, geo);
        var caption = Label(on ? "dB, as the filter runs now" : "Off: a preview. Tick Loudness compensation to apply it");
        dc.DrawText(caption, new Point(left + pw - caption.Width - 2, top + 1));
    }
}
