// Settings, as Windows' own Settings app has them. Every change is saved at once; one that can't be saved goes back.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Lectern.App.Parts;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SettingsPage : ContentControl
{
    private const string Website = "https://lecternrecord.app/";
    private const string Guide = "https://lecternrecord.app/guide/";

    private readonly IShell shell;
    private readonly StackPanel column = new() { MaxWidth = 860, Margin = new(24, 4, 24, 24) };
    // What follows Settings, and what follows the engine too: that one says a lot while it downloads.
    private readonly List<Action> fills = [], engineFills = [];
    private bool filling;
    private Window? window;

    public SettingsPage(IShell shell)
    {
        this.shell = shell;
        Focusable = false;
        Recording();
        Sound();
        Folder();
        Transcription();
        Models();
        Calendars();
        Canvas();
        Naming();
        Starting();
        Look();
        Privacy();
        Advanced();
        Account();
        Updates();
        About();
        Reset();
        Content = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };

        var s = shell.S;
        Action<Settings>? saved = null;
        this.Live(a => { saved = _ => a(); s.Settings.Changed += saved; }, _ => s.Settings.Changed -= saved, Fill);
        this.Live(a => s.Engine.Changed += a, a => s.Engine.Changed -= a, () => Run(engineFills));
        if (s.Cloud is { } cloud) this.Live(a => cloud.Changed += a, a => cloud.Changed -= a, Fill);
        // The microphone can be allowed, or another plugged in, while Lectern is in the background.
        EventHandler back = (_, _) => Fill();
        Loaded += (_, _) => { window = Window.GetWindow(this); if (window is not null) window.Activated += back; };
        Unloaded += (_, _) => { if (window is not null) window.Activated -= back; };
    }

    // Sections with a file of their own, SettingsPage.<name>.cs. One without a file is not there.
    partial void Sound();
    partial void Models();
    partial void Calendars();
    partial void Canvas();
    partial void Naming();
    partial void Look();
    partial void Advanced();
    partial void Account();
    partial void Updates();
    partial void Reset();

    private Settings Now => shell.S.Settings.Current;

    private void Fill() => Run(fills.Concat(engineFills));

    private void Run(IEnumerable<Action> these)
    {
        filling = true;
        foreach (var fill in these) fill();
        filling = false;
    }

    private void Save(Func<Settings, Settings> change)
    {
        try { shell.S.Settings.Save(change(Now)); }
        catch (Exception e) { shell.Say($"Lectern can't save this: {e.Message}", Tone.Bad); }
        // Later: a list can't be set back while it is still saying that it changed.
        _ = Dispatcher.BeginInvoke(Fill);
    }

    private void Section(string title, params UIElement[] rows)
    {
        var head = Ui.Text(title, "SectionTitle");
        if (column.Children.Count == 0) head.Margin = new(0, 8, 0, 8);
        column.Children.Add(head);
        column.Children.Add(Ui.Card(rows));
    }

    private void Under(string text) => column.Children.Add(Ui.Text(text, "Quiet").With(new(0, 8, 0, 0)));

    /// <summary>A switch that follows Settings. Also a screen reader's toggle counts, which is no click.</summary>
    private CheckBox Switch(Func<Settings, bool> read, Action<bool> flip)
    {
        var box = Ui.Switch(read(Now), _ => { });
        void Flipped(object sender, RoutedEventArgs e) { if (!filling) flip(box.IsChecked == true); }
        box.Checked += Flipped;
        box.Unchecked += Flipped;
        fills.Add(() => box.IsChecked = read(Now));
        return box;
    }

    // MARK: recording

    private void Recording()
    {
        var mic = new ComboBox { Width = 220 };
        var micRow = new Row(Icons.Microphone, "Microphone", "What Record listens to", mic);
        var listed = "";
        mic.SelectionChanged += (_, _) =>
        {
            if (!filling && mic.SelectedItem is ComboBoxItem item) Save(x => x with { MicrophoneId = item.Tag as string });
        };
        fills.Add(() =>
        {
            var all = shell.S.Recorder.Microphones();
            var now = string.Join("\n", all.Select(m => $"{m.Id} {m.Name}"));
            var id = Now.MicrophoneId;
            var gone = id is not null && all.All(m => m.Id != id);
            if (now + gone != listed)
            {
                listed = now + gone;
                mic.Items.Clear();
                mic.Items.Add(new ComboBoxItem { Content = "Default microphone" });
                foreach (var m in all) mic.Items.Add(new ComboBoxItem { Content = m.Name, Tag = m.Id });
                if (gone) mic.Items.Add(new ComboBoxItem { Content = "Not connected", Tag = id });
            }
            mic.SelectedItem = mic.Items.OfType<ComboBoxItem>().FirstOrDefault(i => i.Tag as string == id);
            mic.ToolTip = (mic.SelectedItem as ComboBoxItem)?.Content;
        });

        var denied = new Notice(Tone.Warning, "Windows doesn't let Lectern use the microphone", "",
            Ui.Button("Open Windows Settings", MicrophoneAccess.OpenSettings)) { Margin = new(0, 8, 0, 0) };
        fills.Add(() => denied.Visibility = MicrophoneAccess.State == Microphone.Denied ? Visibility.Visible : Visibility.Collapsed);

        const string what = "Starts a recording while another app is in front. Press it again to stop and save.";
        var shortcut = new ShortcutField();
        var clear = Ui.IconButton(Icons.Close, "Remove the shortcut", () => Save(x => x with { RecordShortcut = null }));
        clear.FontSize = 12;
        var keys = new Row(Icons.Keyboard, "Shortcut to record from anywhere", what, Ui.Across(4, shortcut, clear));
        shortcut.Picked += picked => Save(x => x with { RecordShortcut = picked });
        shortcut.Hint += hint => keys.About = hint != "" ? hint : shortcut.Listening ? "Ctrl, Alt or Windows with another key. Esc cancels, Delete removes it." : shell.S.Settings.ShortcutProblem ?? what;
        shortcut.Click += (_, _) => keys.About = "Ctrl, Alt or Windows with another key. Esc cancels, Delete removes it.";
        fills.Add(() =>
        {
            shortcut.Value = Now.RecordShortcut;
            if (!shortcut.Listening) keys.About = shell.S.Settings.ShortcutProblem ?? what;
            clear.Visibility = Now.RecordShortcut is null ? Visibility.Collapsed : Visibility.Visible;
        });

        Section("Recording", micRow, keys, new Row(Icons.Bell, "Remind me to record",
            "A while into a class on your timetable that isn't being recorded, Lectern asks.", Switch(x => x.Reminders, on => Save(x => x with { Reminders = on }))));
        column.Children.Add(denied);
    }

    // MARK: the folder

    private string FolderNow => Now.MeetingsFolder is { Length: > 0 } chosen ? chosen : shell.S.Paths.Meetings;

    private void Folder()
    {
        var open = Ui.Button("Open", () => Try(() => Open.Folder(FolderNow), "The folder can't be opened"));
        AutomationProperties.SetName(open, "Open folder");
        var change = Ui.Button("Change…", () => _ = ChangeFolder());
        AutomationProperties.SetName(change, "Change folder…");
        var row = new Row(Icons.Folder, "Recordings and transcripts", "", Ui.Across(8, open, change));
        fills.Add(() => row.About = FolderNow);
        Section("Folder", row);
        Under("After a change, new recordings go in the new folder, and those that still wait for their transcript come along. Finished lectures stay where they are. Lectern has to restart to show what is in the new folder. OneDrive copies a folder in Documents too if it syncs Documents.");
    }

    private async Task ChangeFolder()
    {
        if (shell.PickFolder("Where should recordings go?", FolderNow) is not { } picked || SetupFolder.Same(picked, FolderNow)) return;
        var found = await Task.Run(() => SetupFolder.Check(picked));
        if (found.Problem is { } problem) shell.Say(problem, Tone.Bad);
        else Save(x => x with { MeetingsFolder = picked });
    }

    private void Try(Action act, string failed)
    {
        try { act(); }
        catch (Exception e) { shell.Say($"{failed}: {e.Message}", Tone.Bad); }
    }

    // MARK: transcription

    private const string NoSecondPass = "No second pass at night: the quick draft is the transcript.";

    private void Transcription()
    {
        var engine = shell.S.Engine;
        var draft = new ComboBox { Width = 220 };
        var draftRow = new Row(Icons.Document, "Quick draft", "", draft);
        var accurate = new ComboBox { Width = 220 };
        var accurateRow = new Row(Icons.Model, "Accurate version", "", accurate);
        draft.SelectionChanged += (_, _) => { if (!filling && draft.SelectedItem is ComboBoxItem { Tag: string id }) { Save(x => x with { DraftModel = id }); _ = engine.DownloadSoonAsync(); } };
        accurate.SelectionChanged += (_, _) =>
        {
            if (filling || accurate.SelectedItem is not ComboBoxItem { Tag: string id }) return;
            Save(x => Passes.WithAccurate(x, id));
            _ = engine.DownloadAsync();   // picked just now, so also over a metered network
        };
        engineFills.Add(() =>
        {
            Models(draft, draftRow, engine.DraftModels(), Now.DraftModel, false);
            Models(accurate, accurateRow, engine.AccurateModels(), Now.AccurateModel, true);
        });

        var download = new Row(Icons.Download, "Download");
        var bar = new ProgressBar { Width = 120, Height = 4, Maximum = 1 };
        AutomationProperties.SetName(bar, "Download");
        var fetch = Ui.Button("Download", () => _ = Download());
        engineFills.Add(() =>
        {
            var now = engine.Download;
            var missing = engine.Needed.Where(m => !m.Ready && m.FitsThisPc).Sum(m => m.DownloadBytes);
            download.About = now.Running && now.Error is null ? Format.Join($"{now.What ?? "Downloading what transcripts need"}: {Math.Round(now.Progress * 100)}%", now.Left)
                : now.Error ?? (missing > 0 ? $"{Format.Bytes(missing)} still to download." : "What this choice needs is on this PC.");
            bar.Value = now.Progress;
            var words = now.Trouble == DownloadTrouble.Metered ? "Download now" : now.Error is null ? "Download" : "Try again";
            fetch.Content = words;
            object? control = now.Running ? bar : now.Error is not null || missing > 0 ? fetch : null;
            if (download.Content != control) download.Content = control;
            download.SetResourceReference(Row.IconBrushProperty, now is { Running: false, Error: not null } ? "SystemFillColorCriticalBrush" : "TextFillColorPrimaryBrush");
        });

        var from = Hours("Night hours, from", h => Save(x => x with { NightStart = h }));
        var to = Hours("Night hours, to", h => Save(x => x with { NightEnd = h }));
        var word = Ui.Text("to");
        word.VerticalAlignment = VerticalAlignment.Center;
        var hours = new Row(Icons.Night, "Night hours", "", Ui.Across(8, from, word, to));
        var wake = Switch(x => x.WakeAtNight, on => Save(x => x with { WakeAtNight = on }));
        var waking = new Row(Icons.Deadline, "Wake this PC at 1:30 am", "", wake);
        string[] whens = ["Soon after a recording", "Only when plugged in", "Overnight"];
        var when = new ComboBox { Width = 220, ItemsSource = whens };
        var whenRow = new Row("\uE945", "When the draft is written", "", when);
        when.SelectionChanged += (_, _) =>
        {
            if (filling || when.SelectedIndex < 0) return;
            var picked = (DraftWhen)when.SelectedIndex;
            Save(x => Passes.WithAccurate(x with { OnlyOnPower = picked == DraftWhen.Plugged, DraftAtNight = picked == DraftWhen.Overnight }, x.AccurateModel));
        };
        fills.Add(() =>
        {
            when.SelectedIndex = (int)Now.Draft;
            var hoursNow = AgentFiles.DraftNight(Now);
            whenRow.About = Now.Draft switch
            {
                DraftWhen.Overnight => $"Between {hoursNow.From}:00 and {hoursNow.To}:00, and only on power.",
                DraftWhen.Plugged => "The draft waits until this PC is on power.",
                _ => "Within a few minutes of a recording, whenever this PC is awake.",
            };
            var away = Passes.AccurateAway(shell.S);
            var local = Now.AccurateModel != "off" && away is null;   // the accurate version is made here, at night
            var night = local || Now.DraftAtNight;
            waking.About = night ? $"{(!local ? "The draft is" : Now.DraftAtNight ? "Both are" : "The accurate version is")} made only while this PC is awake and plugged in."
                : away is not null ? $"{away} makes the accurate version by day too, so nothing has to run at night." : "Nothing has to run at night.";
            from.SelectedIndex = Math.Clamp(Now.NightStart, 0, 23);
            to.SelectedIndex = Math.Clamp(Now.NightEnd, 0, 23);
            from.IsEnabled = to.IsEnabled = night;
            hours.About = !night ? away is not null ? $"{away} makes the accurate version as soon as a draft is ready." : "Nothing runs at night with Draft only."
                : !local ? "The draft is written between these hours."
                : Now.NightStart == Now.NightEnd ? "The same hour twice: no accurate version until you press Run now on Activity."
                : "The accurate version is written between these hours.";
            wake.IsEnabled = night || Now.WakeAtNight;
        });

        Section("Transcription", draftRow, accurateRow, download,
            whenRow, hours, waking);
    }

    private ComboBox Hours(string name, Action<int> pick)
    {
        var box = new ComboBox { Width = 90 }.Named(name);
        for (var h = 0; h < 24; h++) box.Items.Add($"{h:00}:00");
        box.SelectionChanged += (_, _) => { if (!filling && box.SelectedIndex >= 0) pick(box.SelectedIndex); };
        return box;
    }

    /// <summary>The list is made again only when the models in it changed, so an open list stays open.</summary>
    private void Models(ComboBox box, Row row, IReadOnlyList<ModelChoice> models, string chosen, bool orNone)
    {
        var now = string.Join("\n", models.Select(m => $"{m.Id} {m.Name} {m.FitsThisPc}"));
        if (box.Tag as string != now)
        {
            box.Tag = now;
            box.Items.Clear();
            foreach (var m in models)
                box.Items.Add(new ComboBoxItem { Content = m.FitsThisPc ? m.Name : $"{m.Name} (this PC can't run it)", Tag = m.Id, IsEnabled = m.FitsThisPc });
            if (orNone) box.Items.Add(new ComboBoxItem { Content = "Draft only", Tag = "off" });
        }
        box.SelectedItem = box.Items.OfType<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == chosen);
        box.ToolTip = (box.SelectedItem as ComboBoxItem)?.Content;
        row.About = orNone && chosen == "off" ? NoSecondPass : models.FirstOrDefault(m => m.Id == chosen)?.Description ?? "";
    }

    private async Task Download()
    {
        try { await shell.S.Engine.DownloadAsync(); }
        catch (OperationCanceledException) { }
        catch (Exception e) { shell.Say($"The download did not finish: {e.Message}", Tone.Bad); }
    }

    // MARK: starting

    private void Starting() => Section("Start", new Row(Icons.Power, "Start Lectern when you sign in",
        "It waits in the notification area, ready to record and to remind you.", Switch(x => x.RunAtSignIn, on => Save(x => x with { RunAtSignIn = on }))));

    // MARK: privacy

    // The words of the README's Privacy table: what is said here is exactly what is sent.
    private const string Sorting = "About 1,000 words of each lecture whose name doesn't already give its class, with its name, time and length, "
        + "which classes you recorded at that hour before, and each class's name, description and terms";
    private const string Notes = "The transcript's text, never the audio";

    private void Privacy()
    {
        var sort = Switch(x => x.ClaudeSorts, on => _ = Claude(on, "Turn on sorting with Claude?", Sorting, (x, yes) => x with { ClaudeSorts = yes }));
        var notes = Switch(x => x.ClaudeNotes, on => _ = Claude(on, "Turn on study notes from Claude?", Notes, (x, yes) => x with { ClaudeNotes = yes }));
        var here = new Row(Icons.Lock, "On this PC");
        fills.Add(() =>
        {
            // Not so any more once a pass was given to somebody else.
            var draft = Passes.Client(shell.S, CloudRole.Draft)?.Name;
            var accurate = Now.AccurateModel == "off" && Passes.Client(shell.S, CloudRole.Accurate) is null ? null : Passes.AccurateAway(shell.S);
            here.About = draft is null && accurate is null ? "Recording, transcription, speaker labels and sorting happen on this PC."
                : "Recording, speaker labels and sorting happen on this PC. The sound of your lectures goes to "
                + (draft == accurate ? $"{draft} for both passes." : string.Join(" and to ", new[] { draft is null ? null : $"{draft} for the draft", accurate is null ? null : $"{accurate} for the accurate version" }.OfType<string>()) + ".");
        });
        Section("Privacy",
            here,
            new Row(Icons.Cloud, "Sort recordings with Claude", $"Sends to Claude: {Lower(Sorting)}.", sort),
            new Row(Icons.Notes, "Study notes from Claude", $"Sends to Claude: {Lower(Notes)}.", notes));
        Under("Both are off until you turn them on, and both need Claude Code on this PC.");
    }

    private static string Lower(string words) => char.ToLowerInvariant(words[0]) + words[1..];

    private bool asking;
    private async Task Claude(bool on, string title, string sent, Func<Settings, bool, Settings> set)
    {
        if (!on) { Save(x => set(x, false)); return; }
        // Off until the question is answered.
        _ = Dispatcher.BeginInvoke(Fill);
        if (asking) return;
        asking = true;
        // Said before the switch is on, or nothing would come of it and nobody would know why.
        var here = shell.S.ClaudeCode() is not null;
        var yes = await shell.Ask(title,
            (here ? "" : "Claude Code isn't on this PC yet. Get it from claude.com/claude-code and sign in. Until then sorting uses the timetable and word lists, and no notes are written.\n\n")
            + $"What will be sent to Claude: {Lower(sent)}.\n\nSome courses forbid uploading course material to AI services. Check your course's rules first."
            + (here ? "\n\nThis needs Claude Code on this PC." : ""),
            here ? "Turn on" : "Turn on anyway");
        asking = false;
        if (yes) Save(x => set(x, true));
    }

    // MARK: about

    private void About()
    {
        var logs = Path.Combine(shell.S.Paths.Support, "Logs");
        Section("About",
            new Row(Icons.Info, "Lectern", $"Version {typeof(SettingsPage).Assembly.GetName().Version?.ToString(3)}"),
            new Row(Icons.Play, "How Lectern works", "Five short scenes that follow one lecture.", Ui.Button("Show me", shell.ShowTour)),
            new Row(Icons.Retry, "Setup", "Where recordings go, which model, and the microphone.", Ui.Button("Set up again…", shell.ShowSetup)),
            new Row(Icons.Document, "Logs", "What Lectern did, for when something goes wrong.",
                Ui.Button("Open log folder", () => Try(() => Open.Folder(logs), "The log folder can't be opened"))),
            new Row(Icons.Document, "Speech models", "By Cohere, NVIDIA, Moondream, WeSpeaker and pyannote. Who made what, and under which licence.",
                Ui.Button("Show credits", () => Open.Link(Path.Combine(AppContext.BaseDirectory, "licences", "README.txt")))),
            new Row(Icons.Link, "Website", "lecternrecord.app", Ui.Button("Open website", () => Open.Link(Website))),
            new Row(Icons.Words, "Guide", "How to record a class and use the transcripts.", Ui.Button("Open the guide", () => Open.Link(Guide))),
            new Row("\uED15", "Something not working?", "Opens a form on GitHub in your browser, with Lectern's version, your Windows version, processor and memory filled in. You read it before you send it, and it is public.",
                Ui.Button("Report a problem", () => Open.Link(FeedbackLinks.Problem(ReportFacts.Facts())))),
            new Row(Icons.Edit, "An idea?", "The same, for something Lectern could do. Only its version is filled in.", Ui.Button("Suggest something", () => Open.Link(FeedbackLinks.Idea(ReportFacts.Facts())))));
    }
}
