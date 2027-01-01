// `Lectern.exe --uitest <folder>`: draws every page with sample data, light and dark, in a large and a small window, and
// fails on an exception, a binding error or text that is cut off. Its windows stay far away from every screen.
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Lectern.App.Fakes;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

/// <summary>One picture: what the window shows. The cases of a page are in the partial class beside it.</summary>
public sealed record UiCase(string Name, Func<Stage, Task> Do, bool Empty = false);

/// <summary>A window with sample data that a case works on.</summary>
public sealed class Stage(MainWindow window, FakeServices fakes, bool small)
{
    public MainWindow Window => window;
    public FakeServices Fakes => fakes;
    public bool Small => small;

    /// <summary>Until everything that was asked for is laid out and drawn.</summary>
    public static async Task Settle()
    {
        for (var i = 0; i < 3; i++) await Dispatcher.Yield(DispatcherPriority.ContextIdle);
        await Task.Delay(30);
        await Dispatcher.Yield(DispatcherPriority.ContextIdle);
    }

    public IEnumerable<T> All<T>() where T : DependencyObject => UiTest.Tree(window).OfType<T>();

    /// <summary>Presses the button with this name, as a screen reader would.</summary>
    public async Task Press(string name)
    {
        var button = All<ButtonBase>().FirstOrDefault(b => b.IsVisible && b.IsEnabled && NameOf(b) == name) ?? throw new InvalidOperationException($"no button “{name}”");
        button.RaiseEvent(new(ButtonBase.ClickEvent));
        await Settle();
    }

    public static string NameOf(UIElement e) => AutomationProperties.GetName(e) is { Length: > 0 } n ? n : (e as ContentControl)?.Content as string ?? "";
    /// <summary>Whether the window says this somewhere.</summary>
    public bool Says(string text) => All<TextBlock>().Any(t => t.IsVisible && (t.Text.Contains(text) || new System.Windows.Documents.TextRange(t.ContentStart, t.ContentEnd).Text.Contains(text)));
    public void Check(bool good, string what) { if (!good) throw new InvalidOperationException("not so: " + what); }
}

public static partial class UiTest
{
    private static readonly List<string> problems = [];
    private static string at = "";
    private static void Problem(string what) { var line = $"{at}: {what}"; if (!problems.Contains(line)) problems.Add(line); }

    private sealed class Listener : TraceListener
    {
        public override void Write(string? message) { }
        public override void WriteLine(string? message) { if (message is not null) Problem(message.Length > 300 ? message[..300] : message); }
    }

    public static int Run(string folder)
    {
        Restart.Instead = () => { };   // a case that picks another folder must not end the tests
        Directory.CreateDirectory(folder);
        foreach (var source in new[] { PresentationTraceSources.DataBindingSource, PresentationTraceSources.ResourceDictionarySource, PresentationTraceSources.MarkupSource })
        {
            source.Listeners.Add(new Listener());
            source.Switch.Level = SourceLevels.Warning;
        }
        PresentationTraceSources.Refresh();
        Clock.Fixed = new(2026, 10, 14, 14, 24, 0);
        MicrophoneAccess.Pretend = Microphone.Allowed;
        Open.Instead = _ => { };
        Notation.Pretend = Sample.Notation;
        (Reader.NewPlayer, Reader.Exists) = (() => new FakePlayer(), _ => true);
        (Theme.NoMica, Theme.PretendMotion) = (true, true);
        var app = new App();
        app.InitializeComponent();
        app.DispatcherUnhandledException += (_, e) => { Problem(e.Exception.ToString()); e.Handled = true; };
        TaskScheduler.UnobservedTaskException += (_, e) => Problem(e.Exception.ToString());
        app.Startup += async (_, _) =>
        {
            try { await All(app, folder); }
            catch (Exception e) { Problem(e.ToString()); }
            app.Shutdown();
        };
        app.Run();
        File.WriteAllLines(Path.Combine(folder, $"problems{Environment.GetEnvironmentVariable("UITEST_LOOK")}{Environment.GetEnvironmentVariable("UITEST_PART")?[..1]}.txt"), problems);
        Console.Error.WriteLine(problems.Count == 0 ? "Every page is fine." : string.Join("\n", problems));
        return problems.Count == 0 ? 0 : 1;
    }

    private static async Task All(App app, string folder)
    {
        var only = Environment.GetEnvironmentVariable("UITEST_ONLY");
        // "1/2": every second case, so that two machines share them.
        var part = (Environment.GetEnvironmentVariable("UITEST_PART") ?? "1/1").Split('/').Select(int.Parse).ToArray();
        var cases = Cases().Where(c => only is null or "" || c.Name.StartsWith(only)).Where((_, i) => i % part[1] == part[0] - 1).ToList();
        // GitHub draws the light, the dark and the high contrast pictures at the same time, on machines of their own.
        var look = Environment.GetEnvironmentVariable("UITEST_LOOK");
        foreach (var dark in new[] { false, true }.Where(d => look is null or "" || (look == "dark") == d))
        {
            Theme.Set(app, dark);
            foreach (var (width, height, small) in new[] { (1180.0, 760.0, false), (640.0, 520.0, true) })
                foreach (var one in cases)
                {
                    at = $"{one.Name}-{(small ? "small" : "large")}-{(Theme.HighContrast ? "contrast" : dark ? "dark" : "light")}";
                    var fakes = new FakeServices(one.Empty);
                    fakes.Settings.Set(x => x with { SetUp = true });   // the setup has cases of its own
                    var window = new MainWindow(fakes.Services, new() { Width = width, Height = height, Left = -20_000, Top = -20_000 })
                    {
                        WindowStartupLocation = WindowStartupLocation.Manual, Left = -20_000, Top = -20_000, ShowInTaskbar = false, ShowActivated = false, Width = width, Height = height,
                    };
                    window.Show();
                    await Stage.Settle();
                    try
                    {
                        await one.Do(new(window, fakes, small));
                        await Stage.Settle();
                        Inspect(window);
                        Picture((FrameworkElement)window.Content, Path.Combine(folder, at + ".png"));
                    }
                    catch (Exception e) { Problem(e is InvalidOperationException ? e.Message : e.ToString()); Picture((FrameworkElement)window.Content, Path.Combine(folder, at + "-problem.png")); }
                    window.Leave();
                }
        }
    }

    private static IEnumerable<UiCase> Cases() => [.. ShellCases, .. LibraryCases, .. ReaderCases, .. HandOverCases, .. ImportCases, .. ScheduleCases, .. SetupCases, .. ClassesCases, .. PartsCases, .. CalendarCases, .. CanvasCases, .. StudyCases, .. ModelCases, .. AppCases, .. AccountCases, .. LookCases, .. TourCases, .. QuickCases];

    public static void Picture(FrameworkElement what, string file)
    {
        const double scale = 1.5;   // 150%, the usual size on a laptop
        var bitmap = new RenderTargetBitmap((int)Math.Ceiling(what.ActualWidth * scale), (int)Math.Ceiling(what.ActualHeight * scale), 96 * scale, 96 * scale, PixelFormats.Pbgra32);
        bitmap.Render(what);
        var encoder = new PngBitmapEncoder { Frames = { BitmapFrame.Create(bitmap) } };
        using var stream = File.Create(file);
        encoder.Save(stream);
    }

    public static IEnumerable<DependencyObject> Tree(DependencyObject top)
    {
        yield return top;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(top); i++)
            foreach (var one in Tree(VisualTreeHelper.GetChild(top, i))) yield return one;
    }

    /// <summary>Text that is cut off, runs out of the window or lies over its neighbour, and controls without a name.</summary>
    private static void Inspect(Window window)
    {
        var root = (FrameworkElement)window.Content;
        var frame = new Rect(0, 0, root.ActualWidth, root.ActualHeight);
        foreach (var element in Tree(root).OfType<FrameworkElement>().Where(e => e.IsVisible && e.ActualWidth > 0))
        {
            if (element is ButtonBase or ComboBox or TextBox or ListBoxItem { Focusable: true } or Slider && element.TemplatedParent is null && element.IsEnabled
                && Stage.NameOf(element) == "" && element is not TextBox { Name: "PART_EditableTextBox" })
                Problem($"a {element.GetType().Name} has no name for screen readers");
            if (element is not TextBlock { Text.Length: > 0 } text) continue;
            var words = text.Text.Length > 60 ? text.Text[..60] + "…" : text.Text;
            var scroll = Above<ScrollViewer>(text);
            var tip = Above<FrameworkElement>(text, e => e.ToolTip is not null) is not null || text.ToolTip is not null;
            var clip = LayoutInformation.GetLayoutClip(text)?.Bounds;
            if (clip is { } c && (c.Width < text.ActualWidth - 1 || c.Height < text.ActualHeight - 1) && !tip) Problem($"“{words}” is cut off");
            if (text.TextWrapping == TextWrapping.NoWrap && !tip && Wide(text) > text.ActualWidth + 1) Problem($"“{words}” does not fit and has no tooltip");
            var box = text.TransformToAncestor(root).TransformBounds(new(0, 0, text.ActualWidth, text.ActualHeight));
            if (box.Left < -1 || box.Right > frame.Right + 1) Problem($"“{words}” is outside the window");
            if (scroll is null && box.Bottom > frame.Bottom + 1) Problem($"“{words}” is below the window");
            // Inside a parent that is too small for it.
            for (var up = VisualTreeHelper.GetParent(text) as FrameworkElement; up is not null && up != root && up is not ScrollContentPresenter; up = VisualTreeHelper.GetParent(up) as FrameworkElement)
                if (LayoutInformation.GetLayoutClip(up)?.Bounds is { } b && text.TransformToAncestor(up).TransformBounds(new(0, 0, text.ActualWidth, text.ActualHeight)) is var inner
                    && (inner.Right > b.Right + 1 || inner.Bottom > b.Bottom + 1) && !tip) { Problem($"“{words}” is cut off by its {up.GetType().Name}"); break; }
        }
    }

    private static double Wide(TextBlock t) => new FormattedText(t.Text, System.Globalization.CultureInfo.InvariantCulture, t.FlowDirection,
        new(t.FontFamily, t.FontStyle, t.FontWeight, t.FontStretch), t.FontSize, Brushes.Black, 1.5).WidthIncludingTrailingWhitespace;

    private static T? Above<T>(DependencyObject from, Func<T, bool>? good = null) where T : DependencyObject
    {
        for (var up = VisualTreeHelper.GetParent(from); up is not null; up = VisualTreeHelper.GetParent(up)) if (up is T t && (good is null || good(t))) return t;
        return null;
    }
}
