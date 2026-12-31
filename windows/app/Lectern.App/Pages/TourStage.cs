// The pictures of the walkthrough, port of TourStage in app/tour.swift: drawn, in a space of 560 by 252 that scales to
// the width. Their colours are the icon's, not the system's, so they look the same in light and dark. They show Windows.
using System.Diagnostics;
using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class TourStage : FrameworkElement
{
    private const double W = 560, H = 252, Bar = 30;
    private TourFacts facts = new();
    private double progress;
    private double clock;        // seconds, also after the end
    private bool playing;
    private long ticked;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(16) };
    private Window? window;
    private DrawingContext dc = null!;   // only while drawing
    private double pixels = 1;

    public int Scene { get; private set; }
    public TourFacts Facts { get => facts; set { facts = value; InvalidateVisual(); } }

    public TourStage()
    {
        timer.Tick += (_, _) => Tick();
        Loaded += (_, _) =>
        {
            window = Window.GetWindow(this);
            if (window is not null) window.StateChanged += OnState;
            Run();
        };
        Unloaded += (_, _) =>
        {
            timer.Stop();
            if (window is not null) window.StateChanged -= OnState;
            window = null;
        };
        IsVisibleChanged += (_, _) => Run();
    }

    private void OnState(object? sender, EventArgs e) => Run();

    // MARK: time

    public void Play(int scene)
    {
        if (!Theme.Motion) { Seek(scene, Tour.Still[scene]); return; }
        Scene = scene;
        (progress, clock, playing) = (0, 0, true);
        InvalidateVisual();
        Run();
    }

    /// <summary>A still. `clock` 0.15 is a moment at which the waveform looks busy.</summary>
    public void Seek(int scene, double to)
    {
        playing = false;
        timer.Stop();
        (Scene, progress, clock) = (scene, Math.Clamp(to, 0, 1), 0.15);
        InvalidateVisual();
    }

    /// <summary>Time runs only while someone can see it.</summary>
    private void Run()
    {
        if (!playing || !IsLoaded || !IsVisible || window?.WindowState == System.Windows.WindowState.Minimized) { timer.Stop(); return; }
        if (timer.IsEnabled) return;
        ticked = Stopwatch.GetTimestamp();
        timer.Start();
    }

    private void Tick()
    {
        var now = Stopwatch.GetTimestamp();
        clock += Math.Min(0.1, Stopwatch.GetElapsedTime(ticked, now).TotalSeconds);
        ticked = now;
        InvalidateVisual();
        progress = Math.Min(1, clock / Tour.Seconds[Scene]);
        // Recording goes on while its text is read. The other scenes end and hold.
        if (progress >= 1 && Scene != Tour.Record) { playing = false; Run(); }
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        Play(Scene);
    }

    // MARK: size and screen readers

    protected override Size MeasureOverride(Size room)
    {
        var width = Math.Min(double.IsInfinity(room.Width) ? W : room.Width, room.Height * W / H);
        return new(width, width * H / W);
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed class Peer(TourStage stage) : FrameworkElementAutomationPeer(stage)
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Image;
    }

    // MARK: drawing

    protected override void OnRender(DrawingContext context)
    {
        if (ActualWidth < 2) return;
        (dc, pixels) = (context, VisualTreeHelper.GetDpi(this).PixelsPerDip);
        dc.PushTransform(new ScaleTransform(ActualWidth / W, ActualWidth / W));
        var t = progress;
        var night = Scene == Tour.Overnight ? EaseOut(Span(t, 0, 0.30)) : 0;
        var frame = new Rect(0, 0, W, H);
        var back = new LinearGradientBrush(Palette.Top.Mix(Palette.TopNight, night).Color, Palette.Bot.Mix(Palette.BotNight, night).Color, 90);
        // The whole area takes a click.
        dc.PushClip(new RectangleGeometry(frame, 16, 16));
        dc.DrawRectangle(back, null, frame);
        switch (Scene)
        {
            case Tour.Schedule: DrawSchedule(t); break;
            case Tour.Record: DrawRecord(t); break;
            case Tour.Draft: DrawDraft(t); break;
            case Tour.Filed: DrawFiled(t); break;
            default: DrawOvernight(t); break;
        }
        dc.Pop();
        dc.DrawRoundedRectangle(null, new Pen(Palette.White.Alpha(0.10).Brush, 1), frame, 16, 16);
        dc.Pop();
    }

    // MARK: schedule

    private void DrawSchedule(double t)
    {
        var zone = new Rect(16, 14, W - 32, H - 28);
        var files = 1 - EaseInOut(Span(t, 0.36, 0.44));
        // The label makes room for the notification.
        DrawZone(zone, EaseOut(Span(t, 0.22, 0.30)) * files, facts.Reminders ? 1 - Span(t, 0.72, 0.78) : 1);
        if (files > 0.02)
        {
            var shot = EaseOut(Span(t, 0.03, 0.17));
            var ics = EaseOut(Span(t, 0.10, 0.24));
            WithAlpha(files, () =>
            {
                if (facts.Pictures)
                {
                    var a = new Point(Lerp(-90, 200, shot), Lerp(-60, 112, shot));
                    WithRotation(a, Lerp(-26, -3, shot), () => DrawTimetableShot(new(a.X - 80, a.Y - 60, 160, 120)));
                }
                var b = new Point(Lerp(W + 60, facts.Pictures ? 352 : 280, ics), Lerp(-60, 114, ics));
                WithRotation(b, Lerp(24, 4, ics), () => DrawIcs(new(b.X - 38, b.Y - 49, 76, 98)));
            });
        }
        var week = EaseOut(Span(t, 0.42, 0.50));
        if (week > 0.02) WithAlpha(week, () => DrawWeek(zone, t));
        var ask = EaseOut(Span(t, 0.74, 0.86));
        if (ask > 0.01 && facts.Reminders) DrawNotice(new(Lerp(W + 20, W - 300 - 10, ask), 160, 300, 84));
    }

    private void DrawZone(Rect zone, double hot, double label)
    {
        var pen = new Pen(Palette.Cream.Alpha(0.38).Mix(Palette.Amber, hot).Brush, 1.5) { DashStyle = new([4, 10.0 / 3], 0) };
        dc.DrawRoundedRectangle(Palette.Amber.Alpha(0.08 * hot).Brush, pen, zone, 14, 14);
        Centered(facts.HasClasses ? "Your timetable" : facts.Pictures ? "A screenshot, PDF or .ics file" : "Your timetable's .ics file",
            12, FontWeights.Medium, Palette.Cream, new(zone.Left, zone.Bottom - 27, zone.Width, 20), 0.75 * label);
    }

    private void DrawTimetableShot(Rect r)
    {
        DrawCard(r, Palette.Cream, 9);
        double left = r.Left + 10, col = (r.Width - 20) / 5;
        string[] days = ["M", "T", "W", "T", "F"];
        for (var i = 0; i < 5; i++) Centered(days[i], 9, FontWeights.SemiBold, Palette.Muted, new(left + i * col, r.Top + 9, col, 12));
        for (var row = 0; row < 4; row++) Fill(Palette.Ink.Alpha(0.10), new(left, r.Top + 26 + row * 27, r.Width - 20, 1));
        foreach (var (day, row, _, _) in week)
            Round(Palette.Amber.Alpha(0.9), new(left + day * col + 2, r.Top + 31 + row * 27, col - 4, 18), 3);
    }

    private void DrawIcs(Rect r)
    {
        DrawDoc(r);
        Centered(".ics", 16, FontWeights.SemiBold, Palette.Ink, new(r.Left, r.Top + r.Height / 2 + 4, r.Width, 22));
    }

    private static readonly (int Day, int Row, string Code, string Room)[] week =
        [(0, 1, "CS110", "Bell 114"), (1, 0, "PHYS110", "Sci 102"), (2, 1, "CS110", "Bell 114"), (3, 2, "MATH101", "Hall 1130"), (4, 1, "CS110", "Bell 114")];

    // Rows of 40, so that the notification fits under the class it asks about.
    private void DrawWeek(Rect zone, double t)
    {
        double left = zone.Left + 52, top = zone.Top + 6, col = (zone.Right - 10 - left) / 5, rowH = 40;
        // Once Lectern asks, only the class it asks about stays bright.
        var rest = facts.Reminders ? 1 - 0.62 * EaseOut(Span(t, 0.74, 0.84)) : 1;
        string[] days = ["Mon", "Tue", "Wed", "Thu", "Fri"], times = ["10:00", "12:00", "14:00"];
        for (var i = 0; i < 5; i++) Centered(days[i], 11, FontWeights.SemiBold, Palette.Cream, new(left + i * col, top, col, 16), 0.8 * rest);
        for (var r = 0; r < 3; r++)
        {
            var y = top + 20 + r * rowH;
            Fill(Palette.Cream.Alpha(0.10), new(left, y, col * 5, 1));
            Write(times[r], 10, FontWeights.Medium, Palette.Cream, zone.Left + 12, y + 13, alpha: 0.6 * rest);
        }
        for (var i = 0; i < week.Length; i++)
        {
            var (day, row, code, room) = week[i];
            var start = 0.46 + i * 0.04;
            var a = EaseOutBack(Span(t, start, start + 0.08));
            if (a < 0.02) continue;
            var asked = code == "MATH101";
            var rect = new Rect(left + day * col + 4, top + 20 + row * rowH + 4, col - 8, 33);
            WithAlpha(Math.Clamp(a, 0, 1) * (asked ? 1 : rest), () => WithScale(Middle(rect), Math.Clamp(a, 0.7, 1.06), () =>
            {
                var ring = asked ? EaseOut(Span(t, 0.68, 0.76)) : 0;
                dc.DrawRoundedRectangle(Palette.Amber.Alpha(0.94).Brush, ring > 0.01 ? new Pen(Palette.Cream.Alpha(ring).Brush, 2.5) : null, rect, 7, 7);
                Write(code, 11.5, FontWeights.SemiBold, Palette.NightInk, rect.Left + 8, rect.Top + 2);
                Write(room, 10, FontWeights.Medium, Palette.NightInk, rect.Left + 8, rect.Top + 17, alpha: 0.75);
            }));
        }
    }

    /// <summary>The reminder, with the app's own words, as Windows shows it.</summary>
    private void DrawNotice(Rect r)
    {
        DrawCard(r, Palette.Notice, 8);
        DrawIcon(new(r.Left + 12, r.Top + 7, 12, 12));
        Write("Lectern", 10.5, FontWeights.Normal, Palette.Muted, r.Left + 30, r.Top + 5);
        Write("Record the MATH101 lecture?", 12.5, FontWeights.SemiBold, Palette.Ink, r.Left + 12, r.Top + 21);
        Write("It started at 14:00, Hall 1130.", 11.5, FontWeights.Normal, Palette.Muted, r.Left + 12, r.Top + 38);
        var half = (r.Width - 30) / 2;
        DrawButton("Record", new(r.Left + 12, r.Bottom - 27, half, 21), Palette.Ink.Alpha(0.09), Palette.Ink);
        DrawButton("Not now", new(r.Left + 18 + half, r.Bottom - 27, half, 21), Palette.Ink.Alpha(0.09), Palette.Ink);
    }

    private void DrawButton(string title, Rect r, Rgb fill, Rgb ink)
    {
        Round(fill, r, 5);
        Centered(title, 11.5, FontWeights.Medium, ink, r);
    }

    // MARK: record

    /// <summary>The icon in the notification area, the small window that opens on a click, then the recording itself.</summary>
    private void DrawRecord(double t)
    {
        var tray = new Point(446, H - Bar / 2);
        var panel = new Rect(W - 8 - 216, H - Bar - 8 - 148, 216, 148);
        var record = new Rect(panel.Left + 12, panel.Top + 90, panel.Width - 24, 28);
        var open = EaseOut(Span(t, 0.16, 0.19));
        var going = EaseOut(Span(t, 0.48, 0.54));

        var wave = EaseOut(Span(t, 0.50, 0.62));
        if (wave > 0.01) DrawWave(168, 100, wave, Span(t, 0.50, 0.80));
        var name = EaseOut(Span(t, 0.72, 0.84));
        if (name > 0.01) Centered("MATH101", 15, FontWeights.Medium, Palette.Cream, new(0, 156, 336, 20), name);
        DrawTaskbar(tray, open, going);
        if (open > 0.01) WithAlpha(open, () => DrawPanel(panel, record, going, t));

        // The pointer rests on what it clicked, then goes on to the next thing.
        Point[] stops = [new(220, 190), new(tray.X + 1, tray.Y + 1), new(record.Left + record.Width / 2 + 14, record.Top + record.Height / 2 + 3)];
        var at = LerpPoint(stops[0], stops[1], EaseInOut(Span(t, 0.02, 0.14)));
        at = LerpPoint(at, stops[2], EaseInOut(Span(t, 0.22, 0.31)));
        var shown = EaseOut(Span(t, 0, 0.03)) * (1 - Span(t, 0.56, 0.62));
        if (shown <= 0.01) return;
        double press = 0;
        foreach (var (moment, spot) in new[] { (0.15, stops[1]), (0.46, stops[2]) })
        {
            var u = Span(t, moment, moment + 0.07);
            if (u is > 0 and < 1) DrawClick(spot, u);
            press = Math.Max(press, Math.Sin(Span(t, moment - 0.012, moment + 0.02) * Math.PI));
        }
        WithAlpha(shown, () => DrawPointer(at, press));
    }

    /// <summary>The taskbar with the notification area at its right end.</summary>
    private void DrawTaskbar(Point tray, double open, double going)
    {
        Fill(Palette.Taskbar, new(0, H - Bar, W, Bar));
        Fill(Palette.White.Alpha(0.08), new(0, H - Bar, W, 1));
        // Start and two windows, so that it reads as a taskbar.
        for (var i = 0; i < 4; i++) Fill(Palette.Blue, new(150 + i % 2 * 8, H - 22 + i / 2 * 8, 7, 7));
        Round(Palette.Cream.Alpha(0.25), new(178, H - 22, 15, 15), 3);
        Round(Palette.Cream.Alpha(0.25), new(204, H - 22, 15, 15), 3);
        Glyph("\uE70E", 9, Palette.Cream, new(tray.X - 24, tray.Y), 0.6);    // the ^ arrow
        if (open > 0.01) Round(Palette.White.Alpha(0.20 * open), new(tray.X - 12, tray.Y - 12, 24, 24), 4);
        DrawIcon(new(tray.X - 8, tray.Y - 8, 16, 16));
        if (going > 0.01)
        {
            var dot = new Point(tray.X + 4, tray.Y + 4);
            WithAlpha(going, () => dc.DrawEllipse(Palette.Live.Brush, new Pen(Palette.White.Brush, 1), dot, 4.5, 4.5));
            if (going > 0.9) DrawPulse(dot, 4.5);
        }
        Glyph("\uE701", 12, Palette.Cream, new(tray.X + 28, tray.Y), 0.55);   // Wi-Fi
        Glyph("\uE767", 12, Palette.Cream, new(tray.X + 46, tray.Y), 0.55);   // sound
        Glyph("\uE83F", 12, Palette.Cream, new(tray.X + 64, tray.Y), 0.55);   // battery
        Centered("14:00", 10, FontWeights.Normal, Palette.Cream, new(W - 46, H - Bar + 2, 40, 13), 0.7);
        Centered("Thu", 10, FontWeights.Normal, Palette.Cream, new(W - 46, H - Bar + 15, 40, 13), 0.7);
    }

    /// <summary>The small recording window, before and after Record.</summary>
    private void DrawPanel(Rect p, Rect record, double going, double t)
    {
        DrawCard(p, Palette.Notice, 8);
        double x = p.Left + 12, width = p.Width - 24;
        if (going < 0.99) WithAlpha(1 - going, () =>
        {
            Write("On now, since 14:00", 11, FontWeights.Normal, Palette.Muted, x, p.Top + 9);
            DrawCombo("MATH101", new(x, p.Top + 28, width, 24));
            DrawCombo("Automatic microphone", new(x, p.Top + 58, width, 24));
            Round(Palette.Red, record, 5);
            dc.DrawEllipse(Palette.White.Brush, null, new(record.Left + record.Width / 2 - 29, record.Top + record.Height / 2), 4.5, 4.5);
            Write("Record", 12.5, FontWeights.SemiBold, Palette.White, record.Left + record.Width / 2 - 19, record.Top + 5);
            Write("Open Lectern", 11, FontWeights.Normal, Palette.Blue, x, p.Top + 125);
        });
        if (going <= 0.01) return;
        WithAlpha(going, () =>
        {
            var seconds = (int)Math.Max(0, Math.Max(progress * Tour.Seconds[Tour.Record], clock) - 0.48 * Tour.Seconds[Tour.Record]);
            var time = $"{seconds / 60:00}:{seconds % 60:00}";
            Write("● Recording", 11, FontWeights.SemiBold, Palette.Red, x, p.Top + 10);
            Write("MATH101", 16, FontWeights.SemiBold, Palette.Ink, x, p.Top + 30);
            Write(time, 16, FontWeights.SemiBold, Palette.Ink, p.Right - 12 - Measure(time, 16, FontWeights.SemiBold), p.Top + 30);
            for (var i = 0; i < 32; i++)
            {
                var half = Math.Max(1, 13 * LectureLevel(i * 0.92 + clock * 2.6));
                Round(Palette.Red, new(x + i * 6, p.Top + 74 - half, 4, half * 2), 1);
            }
            var stop = new Rect(x, p.Top + 108, width, 28);
            Round(Palette.Red, stop, 5);
            Fill(Palette.White, new(stop.Left + stop.Width / 2 - 46, stop.Top + 10, 8, 8));
            Write("Stop & save", 12.5, FontWeights.SemiBold, Palette.White, stop.Left + stop.Width / 2 - 32, stop.Top + 5);
        });
    }

    private void DrawCombo(string text, Rect r)
    {
        dc.DrawRoundedRectangle(Palette.White.Brush, new Pen(Palette.Ink.Alpha(0.15).Brush, 1), r, 4, 4);
        Write(text, 11.5, FontWeights.Normal, Palette.Ink, r.Left + 9, r.Top + 4);
        Glyph("\uE70D", 8, Palette.Muted, new(r.Right - 12, r.Top + r.Height / 2));
    }

    private void DrawPointer(Point tip, double press) => WithScale(tip, 1.2 - 0.12 * press, () =>
    {
        var shape = new StreamGeometry();
        using (var g = shape.Open())
        {
            g.BeginFigure(tip, true, true);
            foreach (var (x, y) in new[] { (0.0, 16.2), (3.7, 12.7), (6.1, 18.4), (8.6, 17.3), (6.2, 11.8), (11.3, 11.8) })
                g.LineTo(new(tip.X + x, tip.Y + y), true, false);
        }
        dc.DrawGeometry(Brushes.White, new Pen(Brushes.Black, 1.2) { LineJoin = PenLineJoin.Round }, shape);
    });

    private void DrawClick(Point spot, double u)
    {
        var r = 5 + 15 * EaseOut(u);
        dc.DrawEllipse(null, new Pen(Palette.Amber.Alpha(1 - u).Brush, 2.5), spot, r, r);
    }

    private void DrawPulse(Point around, double radius)
    {
        var frac = clock - Math.Floor(clock);
        var r = radius + 3 + frac * 9;
        dc.DrawEllipse(null, new Pen(Palette.Red.Alpha((1 - frac) * 0.40).Brush, 1.2), around, r, r);
    }

    private void DrawWave(double centre, double mid, double alpha, double grow)
    {
        const int n = 47;
        const double barW = 3.1, gap = 2.3, maxH = 78;
        var x0 = centre - (n * barW + (n - 1) * gap) / 2;
        var scroll = clock * 2.6;
        for (var i = 0; i < n; i++)
        {
            var shown = Math.Max(0, EaseOut(Span(grow, (double)i / n * 0.28, 0.42 + (double)i / n * 0.40)));
            var sample = i * 0.92 + scroll;
            var level = LectureLevel(sample);
            var up = Math.Max(1.6, maxH * 0.52 * level * (0.78 + 0.28 * Noise(sample + 2.4)) * shown);
            var down = Math.Max(1.6, maxH * 0.48 * level * (0.76 + 0.30 * Noise(sample + 8.1)) * shown);
            Round(Palette.Amber.Alpha(alpha * (0.72 + 0.28 * level)), new(x0 + i * (barW + gap), mid - up, barW, up + down), 1.2);
        }
    }

    /// <summary>A looping trace that reads as someone talking.</summary>
    private static double LectureLevel(double sample)
    {
        var n = trace.Length;
        var x = sample % n;
        if (x < 0) x += n;
        var i = (int)x;
        var f = x - i;
        var level = trace[i] + (trace[(i + 1) % n] - trace[i]) * f * f * (3 - 2 * f);
        return Math.Clamp(level * (0.78 + 0.22 * Noise(sample * 1.6)), 0.06, 1);
    }

    private static readonly double[] trace =
    [
        0.18, 0.74, 0.41, 0.93, 0.28, 0.62, 0.15, 0.08, 0.11, 0.49,
        0.86, 0.33, 0.71, 0.97, 0.38, 0.14, 0.25, 0.58, 0.19, 0.07,
        0.12, 0.44, 0.81, 0.29, 0.66, 0.91, 0.35, 0.17, 0.09, 0.53,
        0.78, 0.24, 0.88, 0.46, 0.13, 0.31, 0.69, 0.22, 0.10, 0.57,
        0.84, 0.39, 0.95, 0.27, 0.16, 0.48, 0.73, 0.21, 0.08, 0.36,
        0.64, 0.90, 0.32, 0.18, 0.55, 0.76, 0.26, 0.11, 0.43, 0.68,
    ];

    private static double Noise(double x)
    {
        var s = Math.Sin(x * 12.9898 + 78.233) * 43758.5453;
        return s - Math.Floor(s);
    }

    // MARK: draft

    private void DrawDraft(double t)
    {
        const string place = "On this PC";
        var width = Math.Ceiling(Measure(place, 12, FontWeights.Medium)) + 32;
        var pill = new Rect((W - width) / 2, 14, width, 28);
        Round(Palette.Cream.Alpha(0.12), pill, 14);
        Centered(place, 12, FontWeights.Medium, Palette.Cream, pill, 0.9);

        // The recording lands where its transcript will be, and opens into it.
        var page = new Rect((W - 440) / 2, 54, 440, 176);
        var drop = EaseOutBack(Span(t, 0, 0.26));
        var appear = EaseOut(Span(t, 0.34, 0.50));
        var file = new Rect(page.Left + 220 - 31, Lerp(H + 10, page.Top + 88 - 40, drop), 62, 80);
        if (appear < 0.99) WithAlpha(1 - appear, () => DrawRecording(file));
        if (appear < 0.01) return;
        var card = new Rect(Lerp(file.Left, page.Left, appear), Lerp(file.Top, page.Top, appear), Lerp(file.Width, page.Width, appear), Lerp(file.Height, page.Height, appear));
        WithAlpha(appear, () =>
        {
            DrawCard(card, Palette.Cream, 12);
            double x = card.Left + 18, w = Math.Max(1, card.Width - 36);
            var next = DrawTurn(x, card.Top + 16, w, "Speaker 1", "0:00", "Okay, last time we finished the epsilon-delta definition.", EaseOut(Span(t, 0.48, 0.66)));
            DrawTurn(x, next + 14, w, "Speaker 2", "4:12", "Does the squeeze theorem need both bounds?", EaseOut(Span(t, 0.66, 0.84)));
            DrawPill("Draft", card, Palette.Amber, EaseOut(Span(t, 0.84, 0.98)));
        });
    }

    /// <summary>Who spoke, when, and what. Returns the bottom of it.</summary>
    private double DrawTurn(double x, double y, double width, string speaker, string time, string line, double spoken)
    {
        var lineY = y + 19;
        if (spoken <= 0) return lineY + 20;
        WithAlpha(Math.Min(1, spoken * 2.2), () =>
        {
            Write(speaker, 12, FontWeights.SemiBold, Palette.Ink, x, y);
            Write(time, 11, FontWeights.Medium, Palette.Muted, x + width - Measure(time, 11, FontWeights.Medium), y + 1);
        });
        if (line != "")
        {
            // Typed out from the left.
            var shown = Math.Max(1, Math.Min(width, Measure(line, 14, FontWeights.Normal)) * Math.Clamp(spoken, 0, 1) + 1);
            dc.PushClip(new RectangleGeometry(new(x, lineY - 2, shown, 24)));
            Write(line, 14, FontWeights.Normal, Palette.Ink, x, lineY, width);
            dc.Pop();
        }
        return lineY + 20;
    }

    // MARK: filed

    /// <summary>The timetable's class at that time lights up, and the draft goes into the folder with the same name.</summary>
    private void DrawFiled(double t)
    {
        (string Code, string When)[] classes = [("PHYS110", "Tue 10:00"), ("MATH101", "Thu 14:00"), ("CS110", "Fri 12:00")];
        const double width = 124, gap = 18, folderH = 84;
        double x0 = (W - width * 3 - gap * 2) / 2, folderY = H - 18 - folderH;
        var match = EaseOut(Span(t, 0.26, 0.40));
        for (var i = 0; i < 3; i++)
        {
            var (code, when) = classes[i];
            var x = x0 + i * (width + gap);
            var a = EaseOut(Span(t, 0.02 + i * 0.04, 0.18 + i * 0.04));
            var cell = new Rect(x, 14, width, 38);
            var lit = i == 1 ? match : 0;
            WithAlpha(a, () =>
            {
                Round(Palette.Cream.Alpha(0.12).Mix(Palette.Amber, lit), cell, 8);
                var ink = Palette.Cream.Alpha(i == 1 ? 1 : 0.6).Mix(Palette.NightInk, lit);
                Write(when, 11, FontWeights.Medium, ink, cell.Left + 11, cell.Top + 3, alpha: 0.85);
                Write(code, 12, FontWeights.SemiBold, ink, cell.Left + 11, cell.Top + 18);
            });
            var rise = EaseOutBack(Span(t, 0.08 + i * 0.05, 0.36 + i * 0.05));
            var folder = new Rect(x, Lerp(folderY + 20, folderY, Math.Clamp(rise, 0, 1.15)), width, folderH);
            var hot = i == 1 ? EaseOut(Span(t, 0.58, 0.82)) : 0;
            var seen = Math.Clamp(rise, 0, 1);
            DrawFolder(folder, Palette.Folder.Mix(Palette.FolderOn, hot), hot > 0.05 ? Palette.Amber.Alpha(hot) : null, seen);
            Centered(code, 12, FontWeights.SemiBold, Palette.Cream.Alpha(i == 1 ? 1 : 0.6), new(folder.Left, folder.Bottom - 25, width, 18), seen);
        }

        var target = new Rect(x0 + width + gap, folderY, width, folderH);
        var flight = EaseInOut(Span(t, 0.42, 0.78));
        var shown = (1 - Span(t, 0.64, 0.80)) * EaseOut(Span(t, 0.14, 0.26));
        if (shown > 0.02)
        {
            var centre = LerpPoint(new(W / 2, 108), new(target.Left + target.Width / 2, target.Top + 38), flight);
            WithAlpha(shown, () => WithScale(centre, Lerp(1, 0.34, flight), () =>
            {
                var card = new Rect(centre.X - 140, centre.Y - 44, 280, 88);
                DrawCard(card, Palette.Cream, 10);
                Write("Speaker 1", 12, FontWeights.SemiBold, Palette.Ink, card.Left + 14, card.Top + 11);
                Write("Thu 14:00", 11, FontWeights.Medium, Palette.Muted, card.Right - 14 - Measure("Thu 14:00", 11, FontWeights.Medium), card.Top + 12);
                Write("…the epsilon-delta definition.", 13, FontWeights.Normal, Palette.Ink, card.Left + 14, card.Top + 29);
                Write("Speaker 2", 12, FontWeights.SemiBold, Palette.Ink, card.Left + 14, card.Top + 58);
            }));
        }
        var doc = EaseOut(Span(t, 0.70, 0.88));
        if (doc > 0.01) WithAlpha(doc, () => DrawDoc(new(target.Left + target.Width / 2 - 14, target.Top + 18, 28, 37)));
        var check = EaseOutBack(Span(t, 0.80, 1));
        if (check > 0.02) DrawCheck(new(target.Right - 16, target.Top + 2, 26, 26), check);
    }

    // MARK: overnight

    private void DrawOvernight(double t)
    {
        var chrome = EaseOut(Span(t, 0.06, 0.26));
        if (chrome > 0.01)
        {
            Glyph("\uE708", 12, Palette.Cream, new(44, 25), 0.8 * chrome);   // moon
            Write("Overnight", 12, FontWeights.Medium, Palette.Cream, 56, 17, alpha: 0.8 * chrome);
            var state = facts.Overnight ? "Plugged in" : "Off for now";
            var right = W - 36;
            if (facts.Overnight)
            {
                var plug = new Rect(W - 50, 16, 14, 17);
                WithAlpha(chrome, () => DrawPlug(plug, Palette.Amber));
                right = plug.Left - 8;
            }
            Write(state, 12, FontWeights.Medium, Palette.Cream, right - Measure(state, 12, FontWeights.Medium), 17, alpha: 0.8 * chrome);
        }
        var cardIn = EaseOut(Span(t, 0, 0.18));
        if (cardIn < 0.01) return;
        var card = new Rect((W - 440) / 2, Lerp(56, 48, cardIn), 440, 176);
        WithAlpha(cardIn, () =>
        {
            DrawCard(card, Palette.Cream, 12);
            double x = card.Left + 18, width = card.Width - 36;
            var next = DrawTurn(x, card.Top + 16, width, "Speaker 1", "9:41", "", 1);
            DrawCorrection(x, next - 20, t);
            var second = DrawTurn(x, next + 14, width, "Speaker 2", "9:58", "", 1);
            // Kept from the draft, and marked.
            var kept = EaseInOut(Span(t, 0.58, 0.76));
            const string mark = "[unclear] ";
            Write(mark, 14, FontWeights.Normal, Palette.Muted, x, second - 20, alpha: Span(kept, 0.5, 1));
            Write("Does this hold for both sides?", 14, FontWeights.Normal, Palette.Ink.Mix(Palette.Muted, kept), x + Measure(mark, 14, FontWeights.Normal) * kept, second - 20);
            if (facts.Overnight) DrawPill("Final", card, Palette.Green, EaseOut(Span(t, 0.80, 0.96)));
        });
    }

    /// <summary>The draft misheard one word.</summary>
    private void DrawCorrection(double x, double y, double t)
    {
        const string before = "The limit ", heard = "dozen", said = "doesn't";
        double swap = EaseInOut(Span(t, 0.40, 0.58)), strike = EaseOut(Span(t, 0.28, 0.42));
        Write(before, 14, FontWeights.Normal, Palette.Ink, x, y);
        var wordX = x + Measure(before, 14, FontWeights.Normal);
        double heardW = Measure(heard, 14, FontWeights.Normal), saidW = Measure(said, 14, FontWeights.Normal);
        var height = Format(heard, 14, FontWeights.Normal, Brushes.Black).Height;
        if (swap < 0.98)
        {
            var wordY = y - 3 * swap;
            Write(heard, 14, FontWeights.Normal, Palette.Ink, wordX, wordY, alpha: 1 - swap);
            if (strike > 0.01)
                dc.DrawLine(new Pen(Palette.Red.Alpha(1 - swap).Brush, 1.6), new(wordX - 1, wordY + height * 0.56), new(wordX - 1 + (heardW + 2) * strike, wordY + height * 0.56));
        }
        if (swap > 0.02)
        {
            var wordY = y + Lerp(4, 0, swap);
            Round(Palette.Amber.Alpha(0.42 * swap), new(wordX - 3, wordY - 1, saidW + 6, height + 2), 4);
            Write(said, 14, FontWeights.Normal, Palette.Ink, wordX, wordY, alpha: swap);
        }
        Write(" exist at zero.", 14, FontWeights.Normal, Palette.Ink, wordX + Lerp(heardW, saidW, swap), y);
    }

    // MARK: pieces

    private void DrawPill(string title, Rect card, Rgb color, double alpha)
    {
        if (alpha <= 0.01) return;
        var width = Math.Ceiling(Measure(title, 12, FontWeights.SemiBold)) + 20;
        var rect = new Rect(card.Right - 14 - width, card.Bottom - 12 - 22, width, 22);
        WithAlpha(alpha, () =>
        {
            Round(color, rect, 11);
            Centered(title, 12, FontWeights.SemiBold, Palette.NightInk, rect);
        });
    }

    /// <summary>A card with a soft shadow under it.</summary>
    private void DrawCard(Rect r, Rgb fill, double radius)
    {
        for (var i = 1; i <= 4; i++)
        {
            var shade = r;
            shade.Inflate(i * 1.5, i * 1.5);
            shade.Offset(0, 4);
            Round(Palette.Black.Alpha(0.06), shade, radius + i * 1.5);
        }
        dc.DrawRoundedRectangle(fill.Brush, new Pen(Palette.Ink.Alpha(0.06).Brush, 1), r, radius, radius);
    }

    /// <summary>A sound file: the page of `DrawDoc` with a piece of the lecture's trace on it.</summary>
    private void DrawRecording(Rect r)
    {
        DrawDoc(r, lines: false);
        for (var i = 0; i < 7; i++)
        {
            var half = Math.Max(2, r.Height * 0.27 * LectureLevel(i * 0.92 + 11 + clock * 1.3));
            Round(Palette.Amber, new(r.Left + r.Width / 2 - 20 + i * 6, r.Top + r.Height / 2 + 3 - half, 4, half * 2), 2);
        }
    }

    private void DrawDoc(Rect r, bool lines = true)
    {
        var fold = Math.Min(8, r.Width * 0.32);
        var page = new StreamGeometry();
        using (var g = page.Open())
        {
            g.BeginFigure(r.TopLeft, true, true);
            g.PolyLineTo([new(r.Right - fold, r.Top), new(r.Right, r.Top + fold), r.BottomRight, r.BottomLeft], true, false);
        }
        dc.DrawGeometry(Palette.Cream.Brush, null, page);
        Fill(Palette.Amber.Alpha(0.9), new(r.Right - fold, r.Top, fold, fold));
        if (!lines || r.Height <= 24) return;
        for (var i = 0; i < 3; i++)
        {
            var y = r.Top + fold + 6 + i * 6;
            if (y > r.Bottom - 4) break;
            Fill(Palette.Ink.Alpha(0.35), new(r.Left + 4, y, r.Width - 8 - (i == 2 ? 6 : 0), 1.5));
        }
    }

    private void DrawFolder(Rect r, Rgb fill, Rgb? stroke, double alpha) => WithAlpha(alpha, () =>
    {
        const double tab = 8;
        Round(fill, new(r.Left, r.Top, r.Width * 0.48, tab + 8), 4);
        var body = new Rect(r.Left, r.Top + tab, r.Width, r.Height - tab);
        dc.DrawRoundedRectangle(fill.Brush, stroke is { } line ? new Pen(line.Brush, 1.5) : null, body, 8, 8);
    });

    private void DrawCheck(Rect r, double amount) => WithAlpha(Math.Min(1, amount * 1.3), () => WithScale(Middle(r), Lerp(0.55, 1, Math.Clamp(amount, 0, 1.08)), () =>
    {
        dc.DrawEllipse(Palette.Amber.Brush, null, Middle(r), r.Width / 2, r.Height / 2);
        var pen = new Pen(Palette.NightInk.Brush, 2) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
        var low = new Point(r.Left + r.Width * 0.42, r.Top + r.Height * 0.70);
        dc.DrawLine(pen, new(r.Left + r.Width * 0.24, r.Top + r.Height * 0.50), low);
        dc.DrawLine(pen, low, new(r.Left + r.Width * 0.76, r.Top + r.Height * 0.32));
    }));

    /// <summary>Two prongs, a body and a short cord, so it doesn't read as a battery.</summary>
    private void DrawPlug(Rect r, Rgb color)
    {
        var prong = r.Height * 0.28;
        Round(color, new(r.Left + 2.5, r.Top, 2, prong), 1);
        Round(color, new(r.Right - 4.5, r.Top, 2, prong), 1);
        var body = new Rect(r.Left, r.Top + prong - 1, r.Width, r.Height * 0.46);
        Round(color, body, 2.5);
        dc.DrawLine(new Pen(color.Brush, 1.6) { EndLineCap = PenLineCap.Round }, new(r.Left + r.Width / 2, body.Bottom), new(r.Left + r.Width / 2, r.Bottom));
    }

    private static ImageSource? icon;

    /// <summary>Lectern's own icon, as the notification area shows it.</summary>
    private void DrawIcon(Rect r)
    {
        icon ??= new IconBitmapDecoder(new Uri("pack://application:,,,/Lectern;component/Lectern.ico"), BitmapCreateOptions.None, BitmapCacheOption.OnLoad)
            .Frames.OrderBy(f => f.PixelWidth).FirstOrDefault(f => f.PixelWidth >= 32) ?? BitmapFrame.Create(new Uri("pack://application:,,,/Lectern;component/Lectern.ico"));
        dc.DrawImage(icon, r);
    }

    private void Fill(Rgb color, Rect r) => dc.DrawRectangle(color.Brush, null, r);
    private void Round(Rgb color, Rect r, double radius) => dc.DrawRoundedRectangle(color.Brush, null, r, radius, radius);

    private FormattedText Format(string text, double size, FontWeight weight, Brush brush, string font = "Segoe UI Variable Text, Segoe UI") =>
        new(text, CultureInfo.InvariantCulture, System.Windows.FlowDirection.LeftToRight,
            new Typeface(new FontFamily(font), FontStyles.Normal, weight, FontStretches.Normal), size, brush, pixels);

    private double Measure(string text, double size, FontWeight weight) => Format(text, size, weight, Brushes.Black).WidthIncludingTrailingWhitespace;

    private void Write(string text, double size, FontWeight weight, Rgb color, double x, double y, double width = 800, double alpha = 1)
    {
        var words = Format(text, size, weight, color.Alpha(alpha).Brush);
        (words.MaxTextWidth, words.MaxLineCount, words.Trimming) = (Math.Max(1, width), 1, TextTrimming.CharacterEllipsis);
        dc.DrawText(words, new(x, y));
    }

    private void Centered(string text, double size, FontWeight weight, Rgb color, Rect r, double alpha = 1)
    {
        var words = Format(text, size, weight, color.Alpha(alpha).Brush);
        dc.DrawText(words, new(r.Left + (r.Width - words.Width) / 2, r.Top + (r.Height - words.Height) / 2));
    }

    /// <summary>A symbol that Windows 10 and 11 both have, around a point.</summary>
    private void Glyph(string glyph, double size, Rgb color, Point centre, double alpha = 1)
    {
        var words = Format(glyph, size, FontWeights.Normal, color.Alpha(alpha).Brush, "Segoe Fluent Icons, Segoe MDL2 Assets");
        dc.DrawText(words, new(centre.X - words.Width / 2, centre.Y - words.Height / 2));
    }

    private void WithAlpha(double alpha, Action draw)
    {
        dc.PushOpacity(Math.Clamp(alpha, 0, 1));
        draw();
        dc.Pop();
    }

    private void WithRotation(Point centre, double degrees, Action draw)
    {
        dc.PushTransform(new RotateTransform(degrees, centre.X, centre.Y));
        draw();
        dc.Pop();
    }

    private void WithScale(Point centre, double scale, Action draw)
    {
        dc.PushTransform(new ScaleTransform(scale, scale, centre.X, centre.Y));
        draw();
        dc.Pop();
    }

    private static Point Middle(Rect r) => new(r.Left + r.Width / 2, r.Top + r.Height / 2);

    // MARK: easing and palette

    private static double Span(double t, double a, double b) => b - a <= 0 ? t >= b ? 1 : 0 : Math.Clamp((t - a) / (b - a), 0, 1);
    private static double EaseOut(double t) { var u = 1 - Math.Clamp(t, 0, 1); return 1 - u * u * u; }
    private static double EaseInOut(double t) { var x = Math.Clamp(t, 0, 1); return x < 0.5 ? 4 * x * x * x : 1 - Math.Pow(-2 * x + 2, 3) / 2; }
    private static double EaseOutBack(double t)
    {
        const double c = 1.70158;
        var u = Math.Clamp(t, 0, 1) - 1;
        return 1 + u * u * ((c + 1) * u + c);
    }
    private static double Lerp(double a, double b, double t) => a + (b - a) * t;
    private static Point LerpPoint(Point a, Point b, double t) => new(Lerp(a.X, b.X, t), Lerp(a.Y, b.Y, t));

    private readonly record struct Rgb(double R, double G, double B, double A = 1)
    {
        private static byte Part(double v) => (byte)Math.Round(Math.Clamp(v, 0, 1) * 255);
        public Color Color => Color.FromArgb(Part(A), Part(R), Part(G), Part(B));
        public Brush Brush => Theme.Brush(Color);
        public Rgb Alpha(double value) => this with { A = A * value };
        public Rgb Mix(Rgb other, double t)
        {
            t = Math.Clamp(t, 0, 1);
            return new(R + (other.R - R) * t, G + (other.G - G) * t, B + (other.B - B) * t, A + (other.A - A) * t);
        }
    }

    private static class Palette
    {
        public static readonly Rgb Top = new(0.149, 0.196, 0.290), Bot = new(0.078, 0.102, 0.153),
            TopNight = new(0.055, 0.070, 0.100), BotNight = new(0.030, 0.038, 0.055),
            Amber = new(0.949, 0.639, 0.227), Cream = new(0.984, 0.965, 0.925), Notice = new(0.965, 0.966, 0.972),
            Ink = new(0.145, 0.145, 0.165), NightInk = new(0.110, 0.125, 0.165), Muted = new(0.42, 0.40, 0.38),
            White = new(1, 1, 1), Black = new(0, 0, 0), Red = new(0.855, 0.220, 0.200), Green = new(0.420, 0.780, 0.490),
            Live = new(0.90, 0.28, 0.30), Blue = new(0.0, 0.40, 0.75), Folder = new(0.20, 0.26, 0.36),
            FolderOn = new(0.29, 0.37, 0.52), Taskbar = new(0, 0, 0, 0.32);
    }
}
