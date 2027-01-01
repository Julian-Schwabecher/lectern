// The icon in the notification area: a click opens the small recording window, a right click the menu. It shows whether
// Lectern records, and says once that the app goes on when its window is closed.
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Lectern.App.Parts;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.App.Main;

public sealed partial class Tray : IDisposable
{
    private const int Callback = 0x8001;   // WM_APP + 1
    private readonly MainWindow window;
    private readonly HwndSource source;
    private readonly int created = Native.RegisterWindowMessageW("TaskbarCreated");
    private nint idle, recording, badge;   // badge: the app icon on what it says
    private string drawn = "";
    private readonly DispatcherTimer tick = new() { Interval = TimeSpan.FromSeconds(1) };
    private RecordingFlyout? flyout;
    private DateTime closed;
    private bool shown;

    public Tray(MainWindow window)
    {
        this.window = window;
        Redraw();
        // A window nobody sees gets the clicks, and hears when Explorer starts again and needs the icon again.
        source = new(new HwndSourceParameters("Lectern notification area") { Width = 0, Height = 0, WindowStyle = 0, ExtendedWindowStyle = 0x80 });
        source.AddHook(Hook);
        Put(add: true);
        window.S.Recorder.Changed += OnRecorder;
        window.Stays += () => Tell("Lectern keeps running here", "Click the icon to record, also when the window is closed.");
        // The time in its tooltip, only while it runs.
        tick.Tick += (_, _) => Put(add: false);
        window.S.Settings.Changed += OnSettings;
        AppIcon.Changed += Redraw;
        SystemEvents.UserPreferenceChanged += OnWindows;
        SystemEvents.DisplaySettingsChanged += OnScreen;
    }

    private Settings Chosen => window.S.Settings.Current;
    // From any thread. The new picture, and the tooltip with or without the time.
    private void Again() => window.Dispatcher.BeginInvoke(() => { if (!disposed) { Redraw(); Put(add: false); } });
    private void OnSettings(Settings _) => Again();
    private void OnWindows(object sender, UserPreferenceChangedEventArgs e) => Again();
    private void OnScreen(object? sender, EventArgs e) => Again();

    private RecorderState state;
    private string? warned;
    private readonly Lock heard = new();
    private (RecorderState State, string? Warning) last;
    internal (RecorderState State, string? Warned) Shows => (state, warned);

    /// <summary>On the recorder's threads, ten times a second. The window's thread hears only what is new.</summary>
    private void OnRecorder(RecorderStatus now)
    {
        lock (heard)
        {
            if ((now.State, now.Warning) == last) return;
            last = (now.State, now.Warning);
            window.Dispatcher.BeginInvoke(() => Show(now));
        }
    }

    private void Show(RecorderStatus now)
    {
        if (now.Warning != warned)
        {
            warned = now.Warning;
            // The window can be behind the notes someone takes.
            if (warned is not null && !window.IsActive) Tell("Check your recording", warned);
        }
        if (now.State == state) return;
        state = now.State;
        if (state == RecorderState.Recording) tick.Start(); else tick.Stop();
        Put(add: false);
    }

    private bool Recording => state is RecorderState.Recording or RecorderState.Starting or RecorderState.Saving;

    private Native.NotifyIconData Data()
    {
        var status = window.S.Recorder.Status;
        var tip = !Recording ? "Lectern" : "Lectern: recording" + (status.Title is { } t ? " " + t : "") + (Chosen.TrayTime ? ", " + Format.Time(status.Elapsed.TotalSeconds) : "");
        return new()
        {
            Size = Marshal.SizeOf<Native.NotifyIconData>(), Window = source.Handle, Id = 1, Flags = 0x1 | 0x2 | 0x4 | 0x80,   // message, icon, tip, show the tip
            Message = Callback, Icon = Recording ? recording : idle, Tip = tip.Length > 127 ? tip[..127] : tip, Info = "", InfoTitle = "", Version = 4,
        };
    }

    private void Put(bool add)
    {
        var data = Data();
        if (add || !shown)
        {
            shown = Native.Shell_NotifyIconW(0, ref data);
            Native.Shell_NotifyIconW(4, ref data);   // version 4: also keyboard and touch
        }
        else if (!Native.Shell_NotifyIconW(1, ref data)) shown = false;
    }

    private void Tell(string title, string text)
    {
        var data = Data();
        (data.Flags, data.InfoTitle, data.Info, data.InfoFlags) = (data.Flags | 0x10, title, text.Length > 255 ? text[..255] : text, 0x4 | 0x10);   // our icon, no sound: it can be in class
        data.BalloonIcon = badge;
        Native.Shell_NotifyIconW(1, ref data);
    }

    private nint Hook(nint hwnd, int message, nint w, nint l, ref bool handled)
    {
        if (message == created) { shown = false; Redraw(); Put(add: true); }
        if (message != Callback) return 0;
        handled = true;
        switch ((int)l & 0xFFFF)
        {
            case 0x400 or 0x401: ToggleFlyout(); break;         // click, or Enter on the icon
            case 0x7B: OpenMenu(); break;                       // right click, or the menu key
            case 0x405: window.Bring(); break;                  // a click on what it said
        }
        return 0;
    }

    private void ToggleFlyout()
    {
        // The click that closes it comes in after it has closed.
        if (flyout is not null || DateTime.UtcNow - closed < TimeSpan.FromMilliseconds(300)) { flyout?.Close(); return; }
        flyout = new(window);
        flyout.Closed += (_, _) => { flyout = null; closed = DateTime.UtcNow; };
        flyout.Show();
        flyout.Activate();
    }

    private void OpenMenu()
    {
        flyout?.Close();
        var menu = new ContextMenu { Placement = PlacementMode.MousePoint };
        foreach (var item in Items(window, Recording)) menu.Items.Add(item);
        // Without this the menu stays open when someone clicks elsewhere.
        Native.SetForegroundWindow(source.Handle);
        menu.IsOpen = true;
    }

    public static IEnumerable<object> Items(MainWindow window, bool recording)
    {
        var settings = window.S.Settings.Current;
        List<object> items = [];
        // A line before the next item, never two and none at the ends.
        var line = false;
        void Add(object item)
        {
            if (line && items.Count > 0) items.Add(new Separator());
            line = false;
            items.Add(item);
        }
        if (recording && settings.TrayTime)
        {
            var status = window.S.Recorder.Status;
            var first = RecordControl.Item($"Recording{(status.Title is { } t ? " " + t : "")}, {Format.Time(status.Elapsed.TotalSeconds)}", null, () => { });
            first.IsEnabled = false;
            Add(first);
            line = true;
        }
        if (!settings.SetUp && !recording)
        {
            Add(RecordControl.Item("Finish setting up Lectern…", Icons.Settings, () => { window.Bring(); window.ShowSetup(); }));
            line = true;
        }
        if (window.S.Updates?.Status is { Phase: UpdatePhase.Offered or UpdatePhase.Waiting } update)
        {
            Add(RecordControl.Item($"Update to Lectern {update.Version}…", Icons.Download, () => { window.Bring(); window.Go(PageKey.Settings); }));
            line = true;
        }
        // The same choices as beside the window's Record button, found by their words.
        var choices = recording ? [] : RecordControl.Items(window).OfType<MenuItem>().ToDictionary(m => (string)m.Header);
        TrayMenu.Group? group = null;
        foreach (var id in TrayMenu.Shown(settings.TrayItems, recording))
        {
            var command = TrayMenu.Find(id)!;
            IEnumerable<MenuItem> these = id switch
            {
                TrayMenu.Stop => [RecordControl.Item(command.Title, Icons.Stop, () => _ = window.Stop())],
                TrayMenu.MarkFollow => [Mark(window, MarkKind.DidntFollow)],
                TrayMenu.MarkMatters => [Mark(window, MarkKind.Matters)],
                TrayMenu.MarkDeadline => [Mark(window, MarkKind.Deadline)],
                TrayMenu.Problem => Problems(window).Take(4).Select(p => RecordControl.Item("⚠  " + p.Text, null, () => { window.Bring(); window.Go(p.Page); })),
                TrayMenu.Open => [RecordControl.Item(command.Title, Icons.Open, window.Bring)],
                TrayMenu.Settings => [RecordControl.Item(command.Title, Icons.Settings, () => { window.Bring(); window.Go(PageKey.Settings); })],
                TrayMenu.Guide => [RecordControl.Item(command.Title, Icons.Words, () => Open.Link("https://lecternrecord.app/guide/"))],
                TrayMenu.Quit => [RecordControl.Item(command.Title, Icons.Power, () => _ = Quit(window))],
                // Without a class there is none to record for.
                _ => choices.TryGetValue(command.Title, out var choice) ? [choice] : [],
            };
            foreach (var item in these.ToList())
            {
                item.InputGestureText = "";
                if (group is { } before && before != command.Group) line = true;
                group = command.Group;
                Add(item);
            }
        }
        return items;
    }

    private static MenuItem Mark(MainWindow window, MarkKind kind)
    {
        var (_, title, icon, _) = Marks.All.First(m => m.Kind == kind);
        return RecordControl.Item(title, icon, () => window.Mark(kind));
    }

    /// <summary>A recording is saved first, or Lectern stays.</summary>
    public static async Task Quit(MainWindow window)
    {
        if (window.S.Recorder.Status.State is RecorderState.Recording or RecorderState.Starting or RecorderState.Saving)
        {
            window.Bring();
            if (!await window.Ask("Stop and save the recording?", "Lectern is recording. It saves what it has before it quits.", "Save and quit")) return;
            await window.Stop();
            if (window.S.Recorder.Status.State is not (RecorderState.Idle or RecorderState.Failed)) return;
        }
        if (!await window.MayQuit()) return;
        window.Ending = true;
        window.Close();
        Application.Current.Shutdown();
    }

    /// <summary>Draws the icons again, when the choice, Windows' colours or the screen changed. The old ones are freed only
    /// after the area has the new ones.</summary>
    private void Redraw()
    {
        try
        {
            var size = Size();
            var (icon, dot) = (TrayMenu.Icon(Chosen.TrayIcon), Chosen.TrayDot || !Chosen.TrayTime);   // never without any sign that it records
            var (colour, dark) = (AppIcon.Colour(Chosen.IconColour), AppIcon.Dark(Chosen.IconLook));
            var ink = Ink();
            var key = $"{size} {icon} {dot} {colour} {dark} {ink}";
            if (key == drawn) return;
            var old = new[] { idle, recording, badge };
            (idle, recording, badge) = (Draw(size, icon, ink, false), Draw(size, icon, ink, dot), Draw(size, "app", ink, false));
            drawn = key;
            if (shown) Put(add: false);
            foreach (var gone in old) if (gone != 0) Native.DestroyIcon(gone);
        }
        // Only a picture: a recording goes on with the old one.
        catch (Exception e)
        {
            Log.Write($"notification area: {e.Message}");
            if (idle == 0) idle = recording = badge = Native.LoadIconW(0, 32512);   // Windows' plain one, rather than none
        }
    }

    /// <summary>In real pixels, for the screen the taskbar is on.</summary>
    private static int Size()
    {
        var dpi = Native.GetDpiForWindow(Native.FindWindowW("Shell_TrayWnd", null));
        return Math.Max(16, dpi > 0 ? Native.GetSystemMetricsForDpi(49, dpi) : Native.GetSystemMetrics(49));   // small icon
    }

    /// <summary>The colour of the drawn icons: what can be read on the taskbar.</summary>
    private static Color Ink()
    {
        if (Theme.HighContrast) return SystemColors.WindowTextColor;
        var light = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "SystemUsesLightTheme", 0) is 1;
        return Theme.Rgb(light ? 0xFF1B1B1B : 0xFFFFFFFF);
    }

    /// <summary>The app icon or one of the plain ones, with a red dot while it records.</summary>
    private nint Draw(int size, string icon, Color ink, bool dot)
    {
        var visual = new DrawingVisual();
        using (var draw = visual.RenderOpen())
        {
            if (icon == "app") draw.DrawImage(AppIcon.Picture(Chosen.IconColour, AppIcon.Dark(Chosen.IconLook), size), new(0, 0, size, size));
            else Glyph(draw, size, icon, Theme.Brush(ink));
            if (dot) draw.DrawEllipse(new SolidColorBrush(Theme.Rgb(0xFFE5484D)), new(Brushes.White, size / 16.0), new(size * 0.72, size * 0.72), size * 0.25, size * 0.25);
        }
        var bitmap = new RenderTargetBitmap(size, size, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        var png = AppIcon.Png(new FormatConvertedBitmap(bitmap, PixelFormats.Bgra32, null, 0));
        return Native.CreateIconFromResourceEx(png, png.Length, true, 0x00030000, size, size, 0);
    }

    private static void Glyph(DrawingContext draw, int size, string icon, Brush ink)
    {
        var font = icon switch { "mic" => "\uE720", "graduationcap" => "\uE7BE", "book.closed" => "\uE82D", _ => null };
        if (font is not null)
        {
            var text = new FormattedText(font, System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                new Typeface("Segoe Fluent Icons, Segoe MDL2 Assets"), size, ink, 1);
            var shape = text.BuildGeometry(new());
            var bounds = shape.Bounds;
            if (bounds.IsEmpty) return;
            // As large as the icon, whatever space the font leaves around it.
            var scale = size / Math.Max(bounds.Width, bounds.Height);
            draw.PushTransform(new MatrixTransform(scale, 0, 0, scale, size / 2.0 - (bounds.X + bounds.Width / 2) * scale, size / 2.0 - (bounds.Y + bounds.Height / 2) * scale));
            draw.DrawGeometry(ink, null, shape);
            draw.Pop();
            return;
        }
        // Drawn on a grid of 16.
        draw.PushTransform(new ScaleTransform(size / 16.0, size / 16.0));
        var pen = new Pen(ink, 1.5) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
        if (icon == "mic.fill")
        {
            draw.DrawRoundedRectangle(ink, null, new(5, 0.5, 6, 10), 3, 3);
            draw.DrawGeometry(null, pen, Geometry.Parse("M 3,7.5 A 5,5 0 0 0 13,7.5 M 8,12.5 L 8,15 M 5,15 L 11,15"));
        }
        else if (icon == "waveform")
        {
            double[] tall = [4, 9, 15, 7, 11, 5];
            for (var i = 0; i < tall.Length; i++) draw.DrawRoundedRectangle(ink, null, new(0.5 + i * 2.7, 8 - tall[i] / 2, 1.5, tall[i]), 0.75, 0.75);
        }
        else   // record circle
        {
            draw.DrawEllipse(null, pen, new(8, 8), 6.75, 6.75);
            draw.DrawEllipse(ink, null, new(8, 8), 3.5, 3.5);
        }
        draw.Pop();
    }

    private bool disposed;
    public void Dispose()
    {
        disposed = true;
        tick.Stop();
        window.S.Recorder.Changed -= OnRecorder;
        window.S.Settings.Changed -= OnSettings;
        AppIcon.Changed -= Redraw;
        SystemEvents.UserPreferenceChanged -= OnWindows;
        SystemEvents.DisplaySettingsChanged -= OnScreen;
        var data = Data();
        Native.Shell_NotifyIconW(2, ref data);
        source.Dispose();
        Native.DestroyIcon(idle);
        Native.DestroyIcon(recording);
        Native.DestroyIcon(badge);
    }
}

/// <summary>Record without the big window: it opens above the notification area and closes when something else is clicked.</summary>
public sealed class RecordingFlyout : Window
{
    private readonly MainWindow window;

    public RecordingFlyout(MainWindow window)
    {
        this.window = window;
        Title = "Lectern, recording";
        FontFamily = window.FontFamily;
        FontSize = 14;
        UseLayoutRounding = true;
        (WindowStyle, ResizeMode, ShowInTaskbar, Topmost) = (WindowStyle.None, ResizeMode.NoResize, false, true);
        (Width, SizeToContent) = (360, SizeToContent.Height);
        SetResourceReference(BackgroundProperty, "PaneSolidBrush");
        Content = Body(window, () => { Close(); window.Bring(); });
        // Not on screen until its height is known, or it would jump.
        Left = -10_000;
        SizeChanged += (_, _) => Place();
        Deactivated += (_, _) => { if (IsLoaded && !closing) Close(); };
        KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Escape) Close(); };
    }

    public static FrameworkElement Body(IShell shell, Action open)
    {
        var body = new StackPanel { Margin = new(20, 16, 20, 12) };
        body.Children.Add(new RecordingCard(shell, compact: true));
        var button = Ui.Button("Open Lectern", open, "LinkButton");
        button.HorizontalAlignment = HorizontalAlignment.Left;
        body.Children.Add(button.With(new(-10, 8, 0, 0)));
        return body;
    }

    private bool closing;
    protected override void OnClosing(CancelEventArgs e) { closing = true; base.OnClosing(e); }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var round = 2;
        Native.DwmSetWindowAttribute(new WindowInteropHelper(this).Handle, 33, ref round, 4);   // round corners, Windows 11
    }

    /// <summary>Beside the taskbar, on the side where that is.</summary>
    private void Place()
    {
        var area = SystemParameters.WorkArea;
        Left = area.Left > 0 ? area.Left + 12 : area.Right - ActualWidth - 12;
        Top = area.Top > 0 ? area.Top + 12 : area.Bottom - ActualHeight - 12;
    }
}

internal static partial class Native
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct NotifyIconData
    {
        public int Size;
        public nint Window;
        public int Id;
        public int Flags;
        public int Message;
        public nint Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Tip;
        public int State;
        public int StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Info;
        public int Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string InfoTitle;
        public int InfoFlags;
        public Guid Item;
        public nint BalloonIcon;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool Shell_NotifyIconW(int message, ref NotifyIconData data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int RegisterWindowMessageW(string name);
    [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] public static extern bool SetForegroundWindow(nint window);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] public static extern nint LoadIconW(nint instance, nint name);
    [DllImport("user32.dll")] public static extern int GetSystemMetricsForDpi(int index, uint dpi);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(nint window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern nint FindWindowW(string name, string? title);
    [DllImport("user32.dll")] public static extern nint CreateIconFromResourceEx(byte[] bits, int size, [MarshalAs(UnmanagedType.Bool)] bool icon, int version, int width, int height, int flags);
    [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] public static extern bool DestroyIcon(nint icon);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(nint window, int attribute, ref int value, int size);
}
