// Activity: what is being transcribed now, what waits, what failed, and the accurate pass. The page to open when
// something seems stuck.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Lectern.App.Parts;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class ActivityPage : ContentControl
{
    private const string Issues = "https://github.com/Julian-Schwabecher/lectern/issues";
    private readonly IShell shell;
    private readonly StackPanel column = new() { MaxWidth = 860, Margin = new(24, 4, 24, 24) };
    /// <summary>What changes while the same things are on the page: progress and what is being done.</summary>
    private readonly List<Action> updates = [];
    private string shown = "";

    public ActivityPage(IShell shell)
    {
        this.shell = shell;
        Focusable = false;
        Content = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        var s = shell.S;
        this.Live(a => s.Engine.Changed += a, a => s.Engine.Changed -= a, Fill);
        void Soon() => Dispatcher.BeginInvoke(() => { if (IsLoaded) Fill(); });
        void Recorded(RecorderStatus _) => Soon();
        void Chosen(Settings _) => Soon();
        Loaded += (_, _) => { s.Recorder.Changed += Recorded; s.Settings.Changed += Chosen; };
        Unloaded += (_, _) => { s.Recorder.Changed -= Recorded; s.Settings.Changed -= Chosen; };
    }

    private void Fill()
    {
        var s = shell.S;
        var jobs = s.Engine.Jobs;
        var download = s.Engine.Download;
        var set = s.Settings.Current;
        var now = string.Join("\n", [.. jobs.Select(j => $"{j.Stage} {j.Progress is null} {j.Name}"),
            $"{download.Running} {download.Error is null} {s.Recorder.Status.State == RecorderState.Recording} {set.AccurateModel} {set.NightStart} {set.NightEnd} {set.OnlyOnPower}"]);
        if (now != shown)
        {
            shown = now;
            // The button that had the focus keeps it.
            var focused = Keyboard.FocusedElement is UIElement e && column.IsKeyboardFocusWithin ? AutomationProperties.GetName(e) : "";
            Build();
            if (focused != "")
                _ = Dispatcher.BeginInvoke(() => WordListView.Buttons(column).FirstOrDefault(b => AutomationProperties.GetName(b) == focused)?.Focus(), DispatcherPriority.Input);
        }
        foreach (var update in updates) update();
    }

    private void Build()
    {
        var s = shell.S;
        var jobs = s.Engine.Jobs.Select((Job, At) => (Job, At)).ToList();
        var recording = s.Recorder.Status.State == RecorderState.Recording;
        var download = s.Engine.Download;
        column.Children.Clear();
        updates.Clear();

        if (download.Running || download.Error is not null)
        {
            Head("Download");
            column.Children.Add(Ui.Card(download.Error is null ? Downloading() : Broken()));
        }

        List<UIElement> running = [];
        if (recording) running.Add(Live());
        running.AddRange(jobs.Where(j => j.Job.Stage is JobStage.Draft or JobStage.Accurate).Select(j => Running(j.At, j.Job)));
        if (running.Count == 0 && !download.Running)
            running.Add(new Row(Icons.Done, "Nothing is processing", "A recording shows up here while its transcript is being written."));
        if (running.Count > 0)
        {
            Head("Now");
            column.Children.Add(Ui.Card([.. running]));
        }

        var waiting = jobs.Where(j => j.Job.Stage == JobStage.Waiting).ToList();
        if (waiting.Count > 0)
        {
            Head("Waiting");
            column.Children.Add(Ui.Card([.. waiting.Select(j =>
            {
                var row = new Row(Icons.Deadline, j.Job.Name);
                updates.Add(() => row.About = Current(j.At)?.Detail ?? "");
                return row;
            })]));
        }

        var failed = jobs.Where(j => j.Job.Stage == JobStage.Failed).ToList();
        if (failed.Count > 0)
        {
            Head("Failed");
            column.Children.Add(Ui.Card([.. failed.Select(j => Failed(j.At, j.Job))]));
        }

        Head("Accurate pass");
        column.Children.Add(Ui.Card(Pass()));
        column.Children.Add(Ui.Text("A second look at each draft. It also writes the final names and the notes.", "Quiet").With(new(0, 8, 0, 0)));

        var links = new WrapPanel { Margin = new(0, 24, 0, 0) };
        foreach (var button in new[]
        {
            Ui.Button("Transcripts folder", () => OpenFolder(s.Paths.Transcripts), icon: Icons.Folder),
            Ui.Button("Inbox", () => OpenFolder(s.Paths.Inbox), icon: Icons.Inbox),
            Ui.Button("Log", OpenLog, icon: Icons.Document),
            Ui.Button("Report a problem…", () => Open.Link(Issues), icon: Icons.Open),
        }) links.Children.Add(button.With(new(0, 0, 8, 8)));
        column.Children.Add(links);
    }

    private void Head(string title)
    {
        var text = Ui.Text(title, "SectionTitle");
        if (column.Children.Count == 0) text.Margin = new(0, 8, 0, 8);
        column.Children.Add(text);
    }

    private Job? Current(int at) => shell.S.Engine.Jobs.ElementAtOrDefault(at);

    /// <summary>Icon, name, what is being done, and how far it is below them.</summary>
    private static Grid Progress(string icon, out TextBlock name, out TextBlock detail, out TextBlock percent, out ProgressBar bar)
    {
        var grid = new Grid
        {
            ColumnDefinitions = { new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto } },
            RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } },
            Margin = new(16, 12, 16, 12),
        };
        grid.Children.Add(Ui.Icon(icon, 20).With(new(2, 0, 16, 0)));
        Grid.SetRowSpan(grid.Children[0], 2);
        grid.Children.Add((name = Ui.Text("")).At(1));
        grid.Children.Add((detail = Ui.Text("", "Quiet")).With(new(0, 2, 0, 0)).At(1, 1));
        percent = Ui.Text("", "Quiet");
        percent.VerticalAlignment = VerticalAlignment.Center;
        grid.Children.Add(percent.With(new(16, 0, 0, 0)).At(2));
        bar = new ProgressBar { Maximum = 1, Height = 4, IsTabStop = false, Margin = new(0, 10, 0, 2) };
        Grid.SetColumnSpan(bar, 2);
        grid.Children.Add(bar.At(1, 2));
        return grid;
    }

    private static void Set(ProgressBar bar, TextBlock percent, string what, double? progress)
    {
        bar.Visibility = percent.Visibility = progress is null ? Visibility.Collapsed : Visibility.Visible;
        if (progress is not { } p) return;
        bar.Value = p;
        percent.Text = $"{Math.Floor(Math.Clamp(p, 0, 1) * 100):0}%";
        bar.Named($"{what}, {percent.Text}");
    }

    private FrameworkElement Running(int at, Job job)
    {
        var accurate = job.Stage == JobStage.Accurate;
        var grid = Progress(accurate ? Icons.Night : Icons.Document, out var name, out var detail, out var percent, out var bar);
        name.Text = job.Name;
        updates.Add(() =>
        {
            if (Current(at) is not { } j) return;
            detail.Text = Format.Join(accurate ? "Accurate pass" : "Draft", j.Detail);
            Set(bar, percent, j.Name, j.Progress);
        });
        return grid;
    }

    private FrameworkElement Downloading()
    {
        var grid = Progress(Icons.Download, out var name, out var detail, out var percent, out var bar);
        detail.Text = "You can record now. Transcripts are written when this is done.";
        updates.Add(() =>
        {
            var d = shell.S.Engine.Download;
            name.Text = d.What ?? "Downloading what transcripts need";
            Set(bar, percent, name.Text, d.Progress);
        });
        return grid;
    }

    private FrameworkElement Broken()
    {
        var retry = Ui.Button("Try again", () => _ = Download()).Named("Try the download again");
        var row = new Row(Icons.Warning, "The download did not finish", null, retry);
        row.SetResourceReference(Row.IconBrushProperty, "SystemFillColorCriticalBrush");
        updates.Add(() => row.About = shell.S.Engine.Download.Error ?? "");
        return row;
    }

    private async Task Download()
    {
        try { await shell.S.Engine.DownloadAsync(); }
        catch (OperationCanceledException) { }
        catch (Exception e) { shell.Say($"The download did not finish: {e.Message}", Tone.Bad); }
    }

    private FrameworkElement Live()
    {
        var elapsed = Ui.Text("", "Body", "RecordTextBrush");
        var row = new Row(Icons.Microphone, "Live draft", null, elapsed);
        updates.Add(() =>
        {
            elapsed.Text = Format.Time(shell.S.Recorder.Status.Elapsed.TotalSeconds);
            // The last words are the news.
            var words = shell.S.Engine.LiveDraft?.Trim() ?? "";
            if (words.Length > 120) words = "…" + words[(words.IndexOf(' ', words.Length - 120) + 1)..];
            row.About = words == "" ? "The words show up here while you record." : words;
        });
        return row;
    }

    private FrameworkElement Failed(int at, Job job)
    {
        var show = Ui.Button("Show file", () => OpenFolder(shell.S.Paths.Failed)).Named($"Show file: {job.Name}");
        var retry = Ui.Button("Try again", () => Retry(job.Name)).Named($"Try again: {job.Name}");
        var row = new Row(Icons.Warning, job.Name, null, Ui.Across(8, show, retry));
        row.SetResourceReference(Row.IconBrushProperty, "SystemFillColorCriticalBrush");
        updates.Add(() => row.About = Current(at)?.Detail is { Length: > 0 } why ? $"Moved to Failed: {why}" : "Moved to Failed");
        return row;
    }

    private void Retry(string name)
    {
        try
        {
            // As the engine has it now: its detail may be newer than the page.
            if (shell.S.Engine.Jobs.FirstOrDefault(j => j.Name == name && j.Stage == JobStage.Failed) is { } job) shell.S.Engine.Retry(job);
        }
        catch (Exception e) { shell.Say($"It could not be tried again: {e.Message}", Tone.Bad); }
    }

    private Row Pass()
    {
        var set = shell.S.Settings.Current;
        if (set.AccurateModel is "off" or "")
            return new Row(Icons.Model, "Off: the draft is the transcript", "A model for the second pass is chosen in Settings.",
                Ui.Button("Settings", () => shell.Go(PageKey.Settings)));
        var model = shell.S.Engine.AccurateModels().FirstOrDefault(m => m.Id == set.AccurateModel);
        var when = set.NightStart == 0 && set.NightEnd == 0 ? "Only when you press Run now."
            : $"On this PC, between {set.NightStart}:00 and {set.NightEnd}:00{(set.OnlyOnPower ? ", on power" : "")}.";
        if (model is { Ready: false }) when += " Its model is not downloaded yet.";
        var busy = shell.S.Engine.Jobs.Any(j => j.Stage == JobStage.Accurate);
        var run = Ui.Button(busy ? "Running…" : "Run now", RunNow);
        run.IsEnabled = !busy;
        return new Row(Icons.Model, model?.Name ?? set.AccurateModel, when, run);
    }

    private void RunNow()
    {
        try
        {
            shell.S.Engine.RunAccurateNow();
            shell.Say("The accurate pass started.", Tone.Good);
        }
        catch (Exception e) { shell.Say($"The accurate pass did not start: {e.Message}", Tone.Bad); }
    }

    private void OpenFolder(string folder)
    {
        try { Open.Folder(folder); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { shell.Say($"The folder could not be opened: {e.Message}", Tone.Bad); }
    }

    private void OpenLog()
    {
        var log = Path.Combine(shell.S.Paths.Support, "Logs", "meeting-transcriber.log");
        if (File.Exists(log)) Open.Link(log);
        else shell.Say("There is no log yet. It starts with the first transcript.");
    }
}
