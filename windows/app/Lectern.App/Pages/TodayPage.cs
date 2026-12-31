// Today: the recording card, what the engine is doing, today's classes and the newest lectures.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Lectern.App.Parts;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class TodayPage : ContentControl, ITicks
{
    private readonly IShell shell;
    private readonly StackPanel below = new();
    private readonly StackPanel above = new();

    public TodayPage(IShell shell)
    {
        this.shell = shell;
        Focusable = false;
        var column = new StackPanel { MaxWidth = 860, Margin = new(24, 4, 24, 24) };
        column.Children.Add(above);
        column.Children.Add(new RecordingCard(shell));
        column.Children.Add(below);
        Content = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        var s = shell.S;
        // The level changes ten times a second; only what is left unsaved matters here.
        void OnRecorder(RecorderStatus _) => Dispatcher.BeginInvoke(() => { if (IsLoaded && left != string.Join("\n", s.Recorder.Unsaved)) { left = string.Join("\n", s.Recorder.Unsaved); Fill(); } });
        Loaded += (_, _) => s.Recorder.Changed += OnRecorder;
        Unloaded += (_, _) => s.Recorder.Changed -= OnRecorder;
        this.Live(a => { s.Library.Changed += a; s.Schedule.Changed += a; s.Engine.Changed += a; if (s.Health is { } h) h.Changed += a; },
            a => { s.Library.Changed -= a; s.Schedule.Changed -= a; s.Engine.Changed -= a; if (s.Health is { } h) h.Changed -= a; }, Fill);
    }

    public void Tick() => Fill();

    private string shown = "", left = "";
    private void Fill()
    {
        var s = shell.S;
        var sessions = s.Schedule.Between(Clock.Today, Clock.Today.AddDays(1));
        var jobs = s.Engine.Jobs.Where(j => j.Stage is JobStage.Draft or JobStage.Accurate or JobStage.Failed).ToList();
        // Nothing new: leave the focus and the scroll position alone.
        var now = string.Join("\n", [.. sessions.Select(x => $"{x} {x.Start <= Clock.Now} {x.End <= Clock.Now}"), .. jobs.Select(j => $"{j}"), .. s.Library.Lectures.Take(4).Select(l => $"{l}"), .. s.Recorder.Unsaved.Select(u => $"{u}"), $"{s.Schedule.Times.Count} {s.Engine.Download} {Clock.Today} {Earlier(s).Count}", .. s.Health?.Problems ?? []]);
        if (now == shown) return;
        shown = now;
        below.Children.Clear();
        above.Children.Clear();
        if (Attention(s.Health, Ui.Button("Activity", () => shell.Go(PageKey.Activity))) is { } card) above.Children.Add(card.With(new(0, 0, 0, 14)));

        if (s.Engine.Download is { Running: true } or { Error: not null })
        {
            var d = s.Engine.Download;
            below.Children.Add(Ui.Text("Getting ready", "SectionTitle"));
            var row = new Row(Icons.Download, d.Error ?? Format.Join($"{d.What ?? "Downloading what transcripts need"}: {d.Progress:P0}", d.Left), "You can record now. Transcripts are written when this is done.");
            if (d.Error is not null) row.Content = Ui.Button(d.Trouble == DownloadTrouble.Metered ? "Download now" : "Try again", () => _ = s.Engine.DownloadAsync());
            below.Children.Add(Ui.Card(row));
        }

        if (s.Recorder.Unsaved is { Count: > 0 } unsaved)
        {
            below.Children.Add(Ui.Text(unsaved.Count == 1 ? "A recording that is not saved yet" : "Recordings that are not saved yet", "SectionTitle"));
            below.Children.Add(Ui.Card([.. unsaved.Select(Unsaved)]));
        }

        if (jobs.Count > 0)
        {
            Head("In progress", "Activity", () => shell.Go(PageKey.Activity));
            below.Children.Add(Ui.Card([.. jobs.Take(3).Select(j => j.Stage == JobStage.Failed
                ? new Row(Icons.Warning, j.Name, "Failed: " + j.Detail, Ui.Button("Try again", () => s.Engine.Retry(j))) { MinHeight = 56 }
                : new Row(j.Stage == JobStage.Draft ? Icons.Document : Icons.Night, j.Name, j.Detail,
                    j.Progress is { } p ? new ProgressBar { Value = p * 100, Width = 120, Height = 4 }.Named($"{j.Name}, {p:P0}") : null) { MinHeight = 56 })]));
        }

        Head("Classes today", "Schedule", () => shell.Go(PageKey.Schedule));
        if (s.Schedule.Times.Count == 0)
            below.Children.Add(Ui.Card(new Row(Icons.Schedule, "No timetable yet", "With one, recordings are named after your classes, and Lectern asks to record a class you forgot.",
                Ui.Button("Add timetable…", () => _ = shell.PickTimetable()))));
        else if (sessions.Count == 0)
        {
            var next = s.Schedule.Between(Clock.Now, Clock.Now.AddDays(14)).FirstOrDefault();
            below.Children.Add(Ui.Card(new Row(Icons.Schedule, "No classes today", next is null ? "None in the next 14 days" : $"Next: {next.Class}, {Format.Inline(Format.When(next.Start))}")));
        }
        else below.Children.Add(Ui.Card([.. sessions.Select(Class)]));
        if (Earlier(s).Count is var missed and > 0)
        {
            var words = Ui.Text(missed == 1 ? "1 class earlier this month has no recording." : $"{missed} classes earlier this month have no recording.", "Quiet");
            words.VerticalAlignment = VerticalAlignment.Center;
            below.Children.Add(new WrapPanel { Margin = new(0, 4, 0, 0), Children = { words, Ui.Button("Show", shell.ShowMissed, "LinkButton").Named("Show the classes without a recording") } });
        }

        if (s.Library.Lectures.Count > 0)
        {
            Head("Latest lectures", "All lectures", () => shell.ShowLectures(null));
            below.Children.Add(Ui.Card([.. s.Library.Lectures.Take(4).Select(Latest)]));
        }
        else
            below.Children.Add(Ui.Text("Record a class, or drop a recording on this window. Its transcript shows up here a few minutes later.", "Quiet").With(new(0, 24, 0, 0)));
    }

    /// <summary>What the watchdog finds, or null while all is well. On Activity as well.</summary>
    internal static Border? Attention(IHealth? health, Button go)
    {
        if (health?.Problems is not { Count: > 0 } problems) return null;
        var row = new Row(Icons.Warning, "Needs attention", string.Join("\n", problems), go);
        row.SetResourceReference(Row.IconBrushProperty, "SystemFillColorCautionBrush");
        return Ui.Card(row);
    }

    /// <summary>What a crash or a failed save left behind. Its sound is still there.</summary>
    private Row Unsaved(UnsavedRecording one)
    {
        var length = one.Seconds > 0 ? Format.Length(TimeSpan.FromSeconds(one.Seconds)) : null;
        var row = new Row(Icons.Warning, one.Title == "" ? "New recording" : one.Title, Format.Join(Format.When(one.StartedAt), length, one.Saving ? "Saving…" : one.Problem));
        row.SetResourceReference(Row.IconBrushProperty, "SystemFillColorCautionBrush");
        if (one.Saving) return row;
        var save = Ui.Button("Save", () => { }, "AccentButtonStyle").Named($"Save {row.Title}");
        save.Click += async (_, _) =>
        {
            save.IsEnabled = false;
            try { await shell.S.Recorder.SaveUnsavedAsync(one.Id); }
            catch (Exception e) { shell.Say($"The recording could not be saved: {e.Message}", Tone.Bad); }
            Fill();
            save.IsEnabled = true;
        };
        row.Content = save;
        return row;
    }

    private void Head(string title, string link, Action go)
    {
        var line = new Grid();
        line.Children.Add(Ui.Text(title, "SectionTitle"));
        var button = Ui.Button(link, go, "LinkButton");
        button.HorizontalAlignment = HorizontalAlignment.Right;
        button.VerticalAlignment = VerticalAlignment.Bottom;
        line.Children.Add(button.With(new(0, 0, -10, 2)));
        below.Children.Add(line);
    }

    private static IReadOnlyList<Session> Earlier(Services s) => [.. s.Schedule.Missed.Where(x => x.Start < Clock.Today && x.Start >= new DateTime(Clock.Today.Year, Clock.Today.Month, 1))];

    private FrameworkElement Class(Session session)
    {
        var now = Clock.Now;
        var over = session.End <= now;
        var on = session.Start <= now && !over;
        var line = new Grid { ColumnDefinitions = { new() { Width = new(58) }, new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto } }, Margin = new(16, 10, 16, 10), MinHeight = 36 };
        var time = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        time.Children.Add(Ui.Text(Format.Stamp(session.Start, "HH:mm"), "Body", over ? "TextFillColorSecondaryBrush" : null));
        time.Children.Add(Ui.Text(Format.Stamp(session.End, "HH:mm"), "Quiet"));
        line.Children.Add(time);
        line.Children.Add(Ui.Dot(session.Class).With(new(0, 0, 14, 0)).At(1));
        var kind = shell.S.Schedule.Times.FirstOrDefault(t => t.Class == session.Class && t.Day == session.Start.DayOfWeek && t.Start == TimeOnly.FromDateTime(session.Start))?.Kind;
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        words.Children.Add(Ui.Text(session.Class, "Body", over ? "TextFillColorSecondaryBrush" : null));
        words.Children.Add(Ui.Text(Format.Join(kind, session.Room), "Quiet"));
        line.Children.Add(words.At(2));
        FrameworkElement end = over && session.Recorded ? Ui.Button("Read", () => { if (Find(session) is { } l) shell.OpenLecture(l); else shell.ShowLectures(session.Class); })
            : over ? Ui.Button("Add recording…", () => _ = shell.AddRecording(session))
            : on ? Ui.Text("On now", "Strong", "AccentTextFillColorPrimaryBrush")
            : Ui.Text("", "Quiet");
        if (end is Button b) AutomationProperties.SetName(b, $"{b.Content} {session.Class}, {Format.Stamp(session.Start, "HH:mm")}");
        end.VerticalAlignment = VerticalAlignment.Center;
        line.Children.Add(end.At(3));
        return over && !session.Recorded ? ClassDrop.On(line, session, shell) : line;
    }

    private Lecture? Find(Session session) => shell.S.Library.Lectures.FirstOrDefault(l => l.Class == session.Class && l.StartedAt >= session.Start.AddMinutes(-15) && l.StartedAt < session.End);

    private Button Latest(Lecture lecture)
    {
        var line = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto } } };
        line.Children.Add(Ui.Dot(lecture.Class).With(new(3, 0, 17, 0)));
        var title = Ui.Text(lecture.Title, "OneLine");
        title.ToolTip = lecture.Title;
        var about = Ui.Text(Format.Join(lecture.Class ?? "Unsorted", Format.When(lecture.StartedAt), Format.Length(lecture.Duration)), "Quiet");
        line.Children.Add(new StackPanel { Children = { title, about } }.At(1));
        if (lecture.State != LectureState.Final) line.Children.Add(LectureRow.Badge(lecture.State).With(new(12, 0, 0, 0)).At(2));
        var button = new Button { Content = line, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        button.SetResourceReference(StyleProperty, "WideButton");
        button.Click += (_, _) => shell.OpenLecture(lecture);
        AutomationProperties.SetName(button, $"{lecture.Title}, {about.Text}{(lecture.State == LectureState.Draft ? ", draft" : "")}");
        return button;
    }
}
