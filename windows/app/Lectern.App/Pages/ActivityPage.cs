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

public sealed class ActivityPage : ContentControl, ITicks
{
    private const string Issues = "https://github.com/Julian-Schwabecher/lectern/issues";
    private readonly IShell shell;
    private readonly StackPanel column = new() { MaxWidth = 860, Margin = new(24, 4, 24, 24) };
    /// <summary>What changes while the same things are on the page: progress and what is being done.</summary>
    private readonly List<Action> updates = [];
    private readonly List<UIElement> page = [];
    private readonly Dictionary<string, (string Says, UIElement Card, List<Action> Updates)> cards = [];
    private string shown = "";

    public ActivityPage(IShell shell)
    {
        this.shell = shell;
        Focusable = false;
        Content = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        var s = shell.S;
        this.Live(a => { s.Engine.Changed += a; if (s.Health is { } h) h.Changed += a; if (s.Cloud is { } c) c.Changed += a; },
            a => { s.Engine.Changed -= a; if (s.Health is { } h) h.Changed -= a; if (s.Cloud is { } c) c.Changed -= a; }, Fill);
        void Soon() => Dispatcher.BeginInvoke(() => { if (IsLoaded) Fill(); });
        // Ten times a second it tells a new level, which is not on this page. The time is, in seconds.
        (RecorderState, double)? heard = null;
        void Recorded(RecorderStatus now)
        {
            var said = (now.State, Math.Floor(now.Elapsed.TotalSeconds));
            if (said == heard) return;
            heard = said;
            Soon();
        }
        void Chosen(Settings _) => Soon();
        Loaded += (_, _) => { s.Recorder.Changed += Recorded; s.Settings.Changed += Chosen; };
        Unloaded += (_, _) => { s.Recorder.Changed -= Recorded; s.Settings.Changed -= Chosen; };
    }

    /// <summary>"3 min ago" moves on by itself.</summary>
    public void Tick() => Fill();

    private void Fill()
    {
        var s = shell.S;
        var jobs = s.Engine.Jobs;
        var download = s.Engine.Download;
        var set = s.Settings.Current;
        var now = string.Join("\n", [.. jobs.Select(j => $"{j.Stage} {j.Progress is null} {j.Name} {j.StepNames} {j.Step}"),
            $"{download.Running} {download.Error is null} {download.Trouble} {s.Recorder.Status.State == RecorderState.Recording} {set.AccurateModel} {set.NightStart} {set.NightEnd} {set.OnlyOnPower}",
            $"{Passes.AccurateAway(s)}", .. s.Health?.Problems ?? []]);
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
        page.Clear();
        updates.Clear();

        if (TodayPage.Attention(s.Health, Ui.Button("Open log", OpenLog)) is { } attention) page.Add(attention);

        if (download.Running || download.Error is not null)
        {
            Head("Download");
            page.Add(Ui.Card(download.Error is null ? Downloading() : Broken()));
        }

        List<UIElement> running = [];
        if (recording) running.Add(Live());
        running.AddRange(jobs.Where(j => j.Job.Stage is JobStage.Draft or JobStage.Accurate).Select(j => Running(j.At, j.Job)));
        if (running.Count == 0 && !download.Running)
            running.Add(new Row(Icons.Done, "Nothing is processing", "A recording shows up here while its transcript is being written."));
        if (running.Count > 0)
        {
            Head("Now");
            page.Add(Ui.Card([.. running]));
        }

        var waiting = jobs.Where(j => j.Job.Stage == JobStage.Waiting).ToList();
        if (waiting.Count > 0)
        {
            Head("Waiting");
            page.Add(Rows("Waiting", waiting, j =>
            {
                var row = new Row(Icons.Deadline, j.Job.Name);
                updates.Add(() => row.About = Current(j.At) is { } job ? Format.Join(job.Since is { } at ? "Arrived " + Ago(at) : null, job.Detail) : "");
                return row;
            }));
        }

        var failed = jobs.Where(j => j.Job.Stage == JobStage.Failed).ToList();
        if (failed.Count > 0)
        {
            Head("Failed");
            page.Add(Rows("Failed", failed, j => Failed(j.At, j.Job)));
        }

        Head("Accurate pass");
        var ran = Ui.Text("", "Quiet");
        updates.Add(() => ran.Text = shell.S.Engine.AccurateRan is { } last ? Ago(last) : "Never");
        var lastRun = new Row(Icons.Deadline, "Last run", null, ran);
        page.Add(Ui.Card(Pass(), lastRun));
        page.Add(Ui.Text("A second look at each draft. It also writes the final names and the notes.", "Quiet").With(new(0, 8, 0, 0)));

        var links = new WrapPanel { Margin = new(0, 24, 0, 0) };
        foreach (var button in new[]
        {
            Ui.Button("Transcripts folder", () => OpenFolder(s.Paths.Transcripts), icon: Icons.Folder),
            Ui.Button("Inbox", () => OpenFolder(s.Paths.Inbox), icon: Icons.Inbox),
            Ui.Button("Log", OpenLog, icon: Icons.Document),
            Ui.Button("Report a problem…", () => Open.Link(Issues), icon: Icons.Open),
        }) links.Children.Add(button.With(new(0, 0, 8, 8)));
        page.Add(links);

        // What is still right stays where it is.
        foreach (var gone in column.Children.Cast<UIElement>().Except(page).ToList()) column.Children.Remove(gone);
        for (var i = 0; i < page.Count; i++)
            if (i == column.Children.Count || column.Children[i] != page[i]) column.Children.Insert(i, page[i]);
    }

    /// <summary>A card with a row for each of these. Hundreds can wait, and a step of the lecture at work changes none of them:
    /// then it is the same card as before.</summary>
    private UIElement Rows(string head, List<(Job Job, int At)> jobs, Func<(Job Job, int At), UIElement> row)
    {
        var says = string.Join("\n", jobs.Select(j => $"{j.At} {j.Job.Name}"));
        if (!cards.TryGetValue(head, out var card) || card.Says != says)
        {
            var before = updates.Count;
            cards[head] = card = (says, Ui.Card([.. jobs.Select(row)]), updates[before..]);
        }
        else updates.AddRange(card.Updates);
        return card.Card;
    }

    private void Head(string title)
    {
        var text = Ui.Text(title, "SectionTitle");
        if (page.Count == 0) text.Margin = new(0, 8, 0, 8);
        page.Add(text);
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
        var steps = job.Steps.Count > 0 ? Steps(at, job) : null;
        updates.Add(() =>
        {
            if (Current(at) is not { } j) return;
            // With steps below it is at work, and they say what it does. A draft that waits says when it was written.
            var when = j.Since is not { } since ? null : steps is not null ? "Started " + Ago(since)
                : j.Detail == "Waits for the accurate pass" ? "Draft written " + Ago(since) : null;
            detail.Text = Format.Join(accurate ? "Accurate pass" : "Draft", steps is null ? j.Detail : null, when);
            Set(bar, percent, j.Name, j.Progress);
        });
        if (steps is null) return grid;
        return new StackPanel { Children = { grid, steps } };
    }

    private const string Now = "\uEA3B", ToCome = "\uEA3A";   // a full dot and a ring

    /// <summary>What this pass does, one after the other: done, on now with its detail, and to come.</summary>
    private FrameworkElement Steps(int at, Job job)
    {
        var steps = job.Steps;
        var list = new StackPanel { Margin = new(54, 0, 16, 12) };
        list.Children.Add(Ui.Text($"{job.Step + 1} of {steps.Count}", "Quiet").Named($"Step {job.Step + 1} of {steps.Count}"));
        for (var i = 0; i < steps.Count; i++)
        {
            var (title, on) = (steps[i], i == job.Step);
            var line = new StackPanel { Orientation = Orientation.Horizontal, Margin = new(0, 5, 0, 0) };
            var icon = Ui.Icon(i < job.Step ? Icons.Done : on ? Now : ToCome, 10, on ? "AccentTextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush");
            icon.Width = 14;
            line.Children.Add(icon);
            var words = Ui.Text(title, on ? "Strong" : "Body", i > job.Step ? "TextFillColorSecondaryBrush" : null).With(new(6, 0, 0, 0));
            // The icon alone would not tell a screen reader.
            words.Named($"{title}, {(i < job.Step ? "done" : on ? "current step" : "to come")}");
            line.Children.Add(words);
            if (on)
            {
                var about = Ui.Text("", "Quiet").With(new(8, 0, 0, 0));
                about.VerticalAlignment = VerticalAlignment.Center;
                line.Children.Add(about);
                // The job's detail begins with the step's own name.
                updates.Add(() => about.Text = Current(at)?.Detail is { } all && all.StartsWith(title + ", ") ? all[(title.Length + 2)..] : "");
            }
            list.Children.Add(line);
        }
        return list;
    }

    private static string Ago(DateTime at)
    {
        var passed = Clock.Now - at;
        return passed.TotalMinutes < 1 ? "just now" : passed.TotalHours < 1 ? $"{(int)passed.TotalMinutes} min ago"
            : passed.TotalDays < 1 ? $"{(int)passed.TotalHours} h ago" : Format.Count((int)passed.TotalDays, "day") + " ago";
    }

    private FrameworkElement Downloading()
    {
        var grid = Progress(Icons.Download, out var name, out var detail, out var percent, out var bar);
        updates.Add(() =>
        {
            var d = shell.S.Engine.Download;
            detail.Text = Format.Join(d.Left, "You can record now. Transcripts are written when this is done.");
            name.Text = d.What ?? "Downloading what transcripts need";
            Set(bar, percent, name.Text, d.Progress);
        });
        return grid;
    }

    private FrameworkElement Broken()
    {
        var metered = shell.S.Engine.Download.Trouble == DownloadTrouble.Metered;
        var retry = metered ? Ui.Button("Download now", () => _ = Download()) : Ui.Button("Try again", () => _ = Download()).Named("Try the download again");
        var row = new Row(Icons.Warning, metered ? "The download waits" : "The download did not finish", null, retry);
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
        // A cloud client goes first, then a GPU machine. Neither waits for the night or needs the model here.
        var away = Passes.AccurateAway(shell.S);
        if (away is null && set.AccurateModel is "off" or "")
            return new Row(Icons.Model, "Off: the draft is the transcript", "A model for the second pass is chosen under Models.",
                Ui.Button("Models", () => shell.Go(PageKey.Models)));
        // A draft that only waits is not the pass at work.
        var busy = shell.S.Engine.Jobs.Any(j => j.Stage == JobStage.Accurate && j.Detail != "Waits for the accurate pass");
        var run = Ui.Button(busy ? "Running…" : "Run now", RunNow);
        run.IsEnabled = !busy;
        if (away is not null) return new Row(Icons.Cloud, $"On {away}, as soon as a draft is ready", null, run);
        var model = shell.S.Engine.AccurateModels().FirstOrDefault(m => m.Id == set.AccurateModel);
        var when = set.NightStart == set.NightEnd ? "Only when you press Run now."
            : $"On this PC, between {set.NightStart}:00 and {set.NightEnd}:00{(set.OnlyOnPower ? ", on power" : "")}.";
        if (model is { Ready: false }) when += " Its model is not downloaded yet.";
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
