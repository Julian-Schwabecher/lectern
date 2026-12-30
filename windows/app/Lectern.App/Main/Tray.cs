// The icon in the notification area: a click opens the small recording window, a right click the menu. It shows whether
// Lectern records, and says once that the app goes on when its window is closed.
using System.ComponentModel;
using System.IO;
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

namespace Lectern.App.Main;

public sealed class Tray : IDisposable
{
    private const int Callback = 0x8001;   // WM_APP + 1
    private readonly MainWindow window;
    private readonly HwndSource source;
    private readonly int created = Native.RegisterWindowMessageW("TaskbarCreated");
    private readonly nint idle, recording;
    private readonly DispatcherTimer tick = new() { Interval = TimeSpan.FromSeconds(1) };
    private RecordingFlyout? flyout;
    private DateTime closed;
    private bool shown;

    public Tray(MainWindow window)
    {
        this.window = window;
        idle = Draw(false);
        recording = Draw(true);
        // A window nobody sees gets the clicks, and hears when Explorer starts again and needs the icon again.
        source = new(new HwndSourceParameters("Lectern notification area") { Width = 0, Height = 0, WindowStyle = 0, ExtendedWindowStyle = 0x80 });
        source.AddHook(Hook);
        Put(add: true);
        window.S.Recorder.Changed += OnRecorder;
        window.Stays += () => Tell("Lectern keeps running here", "Click the icon to record, also when the window is closed.");
        // The time in its tooltip, only while it runs.
        tick.Tick += (_, _) => Put(add: false);
    }

    private RecorderState state;
    private string? warned;
    private void OnRecorder(RecorderStatus now) => window.Dispatcher.BeginInvoke(() =>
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
    });

    private bool Recording => state is RecorderState.Recording or RecorderState.Starting or RecorderState.Saving;

    private Native.NotifyIconData Data()
    {
        var status = window.S.Recorder.Status;
        var tip = Recording ? $"Lectern: recording{(status.Title is { } t ? " " + t : "")}, {Format.Time(status.Elapsed.TotalSeconds)}" : "Lectern";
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
        data.BalloonIcon = idle;
        Native.Shell_NotifyIconW(1, ref data);
    }

    private nint Hook(nint hwnd, int message, nint w, nint l, ref bool handled)
    {
        if (message == created) { shown = false; Put(add: true); }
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
        if (recording)
        {
            yield return RecordControl.Item("Stop & save", Icons.Stop, () => _ = window.Stop());
            foreach (var (kind, title, icon, _) in Marks.All) yield return RecordControl.Item(title, icon, () => window.Mark(kind));
        }
        else foreach (var item in RecordControl.Items(window)) { if (item is MenuItem m) m.InputGestureText = ""; yield return item; }
        yield return new Separator();
        var failed = window.S.Engine.Jobs.Count(j => j.Stage == JobStage.Failed);
        if (failed > 0) yield return RecordControl.Item(failed == 1 ? "1 recording failed…" : $"{failed} recordings failed…", Icons.Warning, () => { window.Bring(); window.Go(PageKey.Activity); });
        yield return RecordControl.Item("Open Lectern", Icons.Open, window.Bring);
        yield return RecordControl.Item("Settings…", Icons.Settings, () => { window.Bring(); window.Go(PageKey.Settings); });
        yield return new Separator();
        yield return RecordControl.Item("Quit", Icons.Power, () => _ = Quit(window));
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

    /// <summary>The app's icon at the size of the notification area, with a red dot while it records.</summary>
    private static nint Draw(bool dot)
    {
        var size = Math.Max(16, Native.GetSystemMetrics(49));   // small icon
        var decoder = new IconBitmapDecoder(new Uri("pack://application:,,,/Lectern;component/Lectern.ico"), BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        var frame = decoder.Frames.OrderBy(f => f.PixelWidth).FirstOrDefault(f => f.PixelWidth >= size) ?? decoder.Frames[^1];
        var visual = new DrawingVisual();
        using (var draw = visual.RenderOpen())
        {
            draw.DrawImage(frame, new(0, 0, size, size));
            if (dot) draw.DrawEllipse(new SolidColorBrush(Theme.Rgb(0xFFE5484D)), new(Brushes.White, size / 16.0), new(size * 0.72, size * 0.72), size * 0.25, size * 0.25);
        }
        var bitmap = new RenderTargetBitmap(size, size, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        var straight = new FormatConvertedBitmap(bitmap, PixelFormats.Bgra32, null, 0);
        var encoder = new PngBitmapEncoder { Frames = { BitmapFrame.Create(straight) } };
        using var png = new MemoryStream();
        encoder.Save(png);
        return Native.CreateIconFromResourceEx(png.ToArray(), (int)png.Length, true, 0x00030000, size, size, 0);
    }

    public void Dispose()
    {
        tick.Stop();
        window.S.Recorder.Changed -= OnRecorder;
        var data = Data();
        Native.Shell_NotifyIconW(2, ref data);
        source.Dispose();
        Native.DestroyIcon(idle);
        Native.DestroyIcon(recording);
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
    [DllImport("user32.dll")] public static extern nint CreateIconFromResourceEx(byte[] bits, int size, [MarshalAs(UnmanagedType.Bool)] bool icon, int version, int width, int height, int flags);
    [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] public static extern bool DestroyIcon(nint icon);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(nint window, int attribute, ref int value, int size);
}
