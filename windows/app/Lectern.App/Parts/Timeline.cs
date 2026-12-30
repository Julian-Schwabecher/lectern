// The whole lecture on one line, after TimelineView in app/library.swift: a gap at each chapter, the played part in the
// accent, the marks made in class above it and student questions as ticks below. Click or drag to move; the keys too.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace Lectern.App.Parts;

public sealed class Timeline : FrameworkElement
{
    private const double Knob = 7, Bar = 6, Gap = 3;

    public static readonly DependencyProperty TimeProperty = DependencyProperty.Register(nameof(Time), typeof(double), typeof(Timeline),
        new FrameworkPropertyMetadata(0.0, FrameworkPropertyMetadataOptions.AffectsRender, (d, e) => ((Timeline)d).Moved((double)e.OldValue)));
    // The theme's colours as properties, so a change of theme draws the line again.
    private static readonly DependencyProperty RestProperty = Colour("Rest"), PlayedProperty = Colour("Played"), AskedProperty = Colour("Asked"),
        KnobFillProperty = Colour("KnobFill"), KnobEdgeProperty = Colour("KnobEdge");
    private static DependencyProperty Colour(string name) =>
        DependencyProperty.Register(name, typeof(Brush), typeof(Timeline), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

    private double duration;
    private List<(double Time, string Name)> chapters = [];
    private List<(double Start, double End)> questions = [];
    private List<(double Time, string Label, string Brush)> marks = [];
    private readonly ToolTip tip = new() { Placement = PlacementMode.Relative };

    public event Action<double>? Seek;

    /// <summary>Seconds.</summary>
    public double Time { get => (double)GetValue(TimeProperty); set => SetValue(TimeProperty, double.IsFinite(value) ? Math.Max(0, value) : 0); }

    public Timeline()
    {
        Height = 28;
        Focusable = true;
        Cursor = Cursors.Hand;
        AutomationProperties.SetName(this, "Position in the lecture");
        SetResourceReference(FocusVisualStyleProperty, "DefaultControlFocusVisualStyle");
        Colours();
        tip.PlacementTarget = this;
        // A contrast theme can be turned on while the line is up.
        Loaded += (_, _) => { Theme.Changed -= Colours; Theme.Changed += Colours; Colours(); };
        Unloaded += (_, _) => { Theme.Changed -= Colours; tip.IsOpen = false; };
    }

    private void Colours()
    {
        var contrast = Theme.HighContrast;
        SetResourceReference(RestProperty, contrast ? SystemColors.GrayTextBrushKey : "ControlStrongFillColorDisabledBrush");
        SetResourceReference(PlayedProperty, contrast ? SystemColors.HighlightBrushKey : "AccentFillColorDefaultBrush");
        SetResourceReference(KnobFillProperty, contrast ? SystemColors.WindowBrushKey : "ControlSolidFillColorDefaultBrush");
        SetResourceReference(KnobEdgeProperty, contrast ? SystemColors.WindowTextBrushKey : "ControlStrongStrokeColorDefaultBrush");
        SetResourceReference(AskedProperty, "StudentBrush");
        InvalidateVisual();   // the marks' brushes are looked up while drawing
    }

    public void Set(double duration, IReadOnlyList<double> chapters, IReadOnlyList<string> chapterNames,
        IReadOnlyList<(double Start, double End)> questions, IReadOnlyList<(double Time, string Label, string Brush)> marks)
    {
        this.duration = double.IsFinite(duration) ? Math.Max(0, duration) : 0;
        this.chapters = [.. chapters.Select((t, i) => (t, i < chapterNames.Count ? chapterNames[i] : "")).OrderBy(c => c.t)];
        this.questions = [.. questions];
        this.marks = [.. marks];
        InvalidateVisual();
    }

    protected override Size MeasureOverride(Size room) => new(Math.Min(200, room.Width), double.IsNaN(Height) ? 28 : Height);

    private double X(double t) => duration > 0 ? Knob + Math.Clamp(t / duration, 0, 1) * Math.Max(0, ActualWidth - 2 * Knob) : Knob;
    private double At(double x) => Math.Clamp((x - Knob) / Math.Max(1, ActualWidth - 2 * Knob), 0, 1) * duration;

    protected override void OnRender(DrawingContext dc)
    {
        double width = ActualWidth, middle = Math.Round(ActualHeight / 2), top = middle - Bar / 2;
        dc.DrawRectangle(Brushes.Transparent, null, new(0, 0, width, ActualHeight));   // the whole height takes a click
        if (width <= 2 * Knob) return;
        Brush Paint(DependencyProperty which) => GetValue(which) as Brush ?? Brushes.Gray;
        var now = Math.Min(Time, duration);
        List<double> cuts = [0, .. chapters.Select(c => c.Time).Where(t => t > duration * 0.005 && t < duration), duration];
        for (var i = 0; i + 1 < cuts.Count; i++)
        {
            double a = cuts[i], b = cuts[i + 1];
            // The first and last part reach to the ends, under where the knob stops.
            var left = i == 0 ? 0 : X(a) + Gap / 2;
            var right = i == cuts.Count - 2 ? width : X(b) - Gap / 2;
            if (right - left < 0.5) continue;
            var shape = new RectangleGeometry(new(left, top, right - left, Bar), Bar / 2, Bar / 2);
            dc.DrawGeometry(Paint(RestProperty), null, shape);
            if (now <= a || duration <= 0) continue;
            dc.PushClip(shape);
            dc.DrawRectangle(Paint(PlayedProperty), null, new(left, top, Math.Max(0, (now >= b ? right : X(now)) - left), Bar));
            dc.Pop();
        }
        if (duration <= 0) return;
        foreach (var (start, end) in questions)
            dc.DrawRoundedRectangle(Paint(AskedProperty), null, new(X(start) - 1, middle + Bar / 2 + 2, Math.Max(2.5, X(end) - X(start)), 5), 1, 1);
        foreach (var mark in marks)
            dc.DrawEllipse(TryFindResource(mark.Brush) as Brush ?? Paint(KnobEdgeProperty), null, new(X(mark.Time), 3.5), 3, 3);
        // Windows' own slider knob: a ring with a dot of the accent in it.
        var centre = new Point(X(now), middle);
        dc.DrawEllipse(Paint(KnobFillProperty), new Pen(Paint(KnobEdgeProperty), 1), centre, Knob - 0.5, Knob - 0.5);
        dc.DrawEllipse(Paint(PlayedProperty), null, centre, 3.5, 3.5);
    }

    private void Go(double t)
    {
        if (duration <= 0) return;
        Time = Math.Clamp(t, 0, duration);
        Seek?.Invoke(Time);
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        Focus();
        if (duration <= 0) return;
        CaptureMouse();
        Go(At(e.GetPosition(this).X));
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (duration <= 0) return;
        var x = e.GetPosition(this).X;
        if (IsMouseCaptured) Go(At(x));
        Hover(x);
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (!IsMouseCaptured) return;
        ReleaseMouseCapture();
        if (!IsMouseOver) tip.IsOpen = false;
    }

    protected override void OnMouseLeave(MouseEventArgs e)
    {
        base.OnMouseLeave(e);
        if (!IsMouseCaptured) tip.IsOpen = false;
    }

    /// <summary>The time under the pointer, the chapter it is in, and a mark that is right there.</summary>
    internal string Told(double x)
    {
        var t = At(x);
        var chapter = chapters.LastOrDefault(c => c.Time <= t).Name;
        var mark = marks.FirstOrDefault(m => Math.Abs(X(m.Time) - x) <= 4).Label;
        return string.Join("\n", new[] { Format.Join(Format.Time(t), chapter), mark }.Where(s => !string.IsNullOrEmpty(s)));
    }

    private void Hover(double x)
    {
        tip.Content = new TextBlock { Text = Told(x), TextWrapping = TextWrapping.Wrap, MaxWidth = 320 };
        tip.IsOpen = true;
        tip.UpdateLayout();
        tip.HorizontalOffset = Math.Clamp(x - tip.ActualWidth / 2, 0, Math.Max(0, ActualWidth - tip.ActualWidth));
        tip.VerticalOffset = -tip.ActualHeight - 4;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        double? to = e.Key switch
        {
            Key.Left => Time - 5,
            Key.Right => Time + 5,
            Key.PageDown => Time - 60,
            Key.PageUp => Time + 60,
            Key.Home => 0,
            Key.End => duration,
            _ => null,
        };
        if (to is not { } t || Keyboard.Modifiers != ModifierKeys.None) { base.OnKeyDown(e); return; }
        Go(t);
        e.Handled = true;
    }

    private static string Value(double t, double of) => $"{Format.SpokenTime(t)} of {Format.SpokenTime(of)}";

    private void Moved(double was)
    {
        if (UIElementAutomationPeer.FromElement(this) is not Peer peer) return;
        peer.RaisePropertyChangedEvent(RangeValuePatternIdentifiers.ValueProperty, was, Time);
        peer.RaisePropertyChangedEvent(ValuePatternIdentifiers.ValueProperty, Value(was, duration), Value(Time, duration));
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    /// <summary>A slider to a screen reader, with the time in words.</summary>
    private sealed class Peer(Timeline line) : FrameworkElementAutomationPeer(line), IRangeValueProvider, IValueProvider
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Slider;
        protected override string GetClassNameCore() => nameof(Timeline);
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
        public override object? GetPattern(PatternInterface pattern) => pattern is PatternInterface.RangeValue or PatternInterface.Value ? this : base.GetPattern(pattern);

        bool IRangeValueProvider.IsReadOnly => line.duration <= 0;
        double IRangeValueProvider.Minimum => 0;
        double IRangeValueProvider.Maximum => line.duration;
        double IRangeValueProvider.SmallChange => 5;
        double IRangeValueProvider.LargeChange => 60;
        double IRangeValueProvider.Value => Math.Min(line.Time, line.duration);
        void IRangeValueProvider.SetValue(double value) => line.Go(value);

        bool IValueProvider.IsReadOnly => true;
        string IValueProvider.Value => Value(Math.Min(line.Time, line.duration), line.duration);
        void IValueProvider.SetValue(string value) => throw new InvalidOperationException();
    }
}
