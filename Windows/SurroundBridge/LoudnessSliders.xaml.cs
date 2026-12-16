using System.Windows;
using System.Windows.Controls;

namespace SurroundBridge;

public partial class LoudnessSliders : UserControl
{
    public static readonly DependencyProperty CompactProperty =
        DependencyProperty.Register(nameof(Compact), typeof(bool), typeof(LoudnessSliders),
                                    new PropertyMetadata(false, (d, _) => ((LoudnessSliders)d).Layout()));

    /// Compact: the menu's layout (the tick-box and the Listening slider); otherwise Settings' (everything).
    public bool Compact { get => (bool)GetValue(CompactProperty); set => SetValue(CompactProperty, value); }

    public LoudnessSliders()
    {
        InitializeComponent();
        Layout();
    }

    private void Layout()
    {
        var more = Compact ? Visibility.Collapsed : Visibility.Visible;
        foreach (UIElement e in new UIElement[] { RefTitle, RefSlider, RefValue, StrengthTitle, StrengthSlider, StrengthValue,
                                                  LimitTitle, LimitSlider, LimitValue, PreTitle, PreSlider, PreValue, Options, Curve })
            e.Visibility = more;
        var h = Compact ? new GridLength(0) : new GridLength(30);
        RefRow.Height = StrengthRow.Height = LimitRow.Height = PreRow.Height = h;
        OptionsRow.Height = CurveRow.Height = Compact ? new GridLength(0) : GridLength.Auto;
        ListenTitle.SetBinding(System.Windows.Controls.TextBlock.TextProperty, new System.Windows.Data.Binding(
            Compact ? nameof(BridgeModel.ListenTitleShort) : nameof(BridgeModel.ListenTitleText)) { Mode = System.Windows.Data.BindingMode.OneWay });
        LabelCol.Width = new GridLength(Compact ? 88 : 140);
        ValueCol.Width = new GridLength(Compact ? 84 : 92);
    }
}
