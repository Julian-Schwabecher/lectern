// The big card on Today: what to record, and while it runs the time, the level, marks and the words so far.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Main;

/// <summary>The last seconds of sound as bars. Without animation effects it is one bar that only changes its length.</summary>
public sealed class LevelMeter : FrameworkElement
{
    public const int Bars = 48;
    private readonly double[] levels = new double[Bars];
    private int next;

    public LevelMeter()
    {
        Height = 28;
        MinWidth = 60;
        AutomationProperties.SetName(this, "Sound level");
        SnapsToDevicePixels = true;
    }

    /// <summary>The oldest first.</summary>
    internal IReadOnlyList<double> Levels => [.. levels.Select((_, i) => levels[(next + i) % Bars])];

    public void Add(double level)
    {
        levels[next++ % levels.Length] = Math.Clamp(level, 0, 1);
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext draw)
    {
        var brush = Theme.Get("RecordBrush");
        if (!Theme.Motion)
        {
            var back = Theme.Get("ControlStrongStrokeColorDefaultBrush");
            draw.DrawRectangle(back, null, new(0, ActualHeight / 2 - 2, ActualWidth, 4));
            draw.DrawRectangle(brush, null, new(0, ActualHeight / 2 - 2, ActualWidth * levels[(next + levels.Length - 1) % levels.Length], 4));
            return;
        }
        var step = ActualWidth / levels.Length;
        for (var i = 0; i < levels.Length; i++)
        {
            var height = Math.Max(2, levels[(next + i) % levels.Length] * ActualHeight);
            draw.DrawRoundedRectangle(brush, null, new(i * step, (ActualHeight - height) / 2, Math.Max(1, step - 2), height), 1, 1);
        }
    }

    protected override System.Windows.Automation.Peers.AutomationPeer OnCreateAutomationPeer() => new System.Windows.Automation.Peers.FrameworkElementAutomationPeer(this);
}

public sealed class RecordingCard : ContentControl
{
    private const string Automatic = "New recording", OneOff = "One-off recording";
    private readonly IShell shell;
    private readonly bool compact;
    private readonly StackPanel idle = new(), running = new();
    private readonly ComboBox classes = new() { MinWidth = 180 }, source = new() { MinWidth = 180 };
    private readonly TextBlock lead = Ui.Text("", "Quiet"), detail = Ui.Text("", "Quiet");
    private readonly TextBlock name = Ui.Text("", "PageTitle"), clock = Ui.Text("", "PageTitle"), from = Ui.Text("", "Quiet");
    private readonly TextBlock draftHead = Ui.Text("Live transcript", "Quiet"), draft = Ui.Text("");
    private readonly LevelMeter level = new();
    private readonly Notice warning = new() { Tone = Tone.Warning, Visibility = Visibility.Collapsed, Margin = new(0, 12, 0, 0) };
    private readonly WrapPanel marks = new(), made = new() { Margin = new(0, 8, 0, 0) };
    private readonly Button record, stop;
    private readonly TextBlock decks = Ui.Text("", "Quiet");
    private bool filling;

    /// <param name="compact">The small window at the notification area: no live words, everything narrower.</param>
    public RecordingCard(IShell shell, bool compact = false)
    {
        (this.shell, this.compact) = (shell, compact);
        Focusable = false;
        record = Ui.Button("Record", () => _ = shell.Record(PickedClass, source.SelectedItem is ComboBoxItem { Tag: AudioSource s } ? s : null), "RecordButton", Icons.Record);
        stop = Ui.Button("Stop & save", () => _ = shell.Stop(), "RecordButton", Icons.Stop);
        AutomationProperties.SetName(classes, "What to record");
        AutomationProperties.SetName(source, "Where the sound comes from");
        AutomationProperties.SetName(clock, "Recorded so far");
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        clock.FontFamily = (FontFamily)Application.Current.FindResource("TextFont");
        System.Windows.Documents.Typography.SetNumeralAlignment(clock, FontNumeralAlignment.Tabular);

        idle.Children.Add(lead);
        if (compact)
        {
            classes.HorizontalAlignment = source.HorizontalAlignment = HorizontalAlignment.Stretch;
            idle.Children.Add(classes.With(new(0, 8, 0, 0)));
            idle.Children.Add(source.With(new(0, 8, 0, 0)));
            record.HorizontalAlignment = HorizontalAlignment.Stretch;
            idle.Children.Add(record.With(new(0, 12, 0, 0)));
        }
        else
        {
            var line = new WrapPanel { Margin = new(0, 8, 0, 0) };
            classes.Margin = source.Margin = new(0, 4, 12, 4);
            classes.VerticalAlignment = source.VerticalAlignment = VerticalAlignment.Center;
            line.Children.Add(classes);
            line.Children.Add(source);
            line.Children.Add(record.With(new(0, 4, 0, 4)));
            idle.Children.Add(line);
        }
        idle.Children.Add(detail.With(new(0, 8, 0, 0)));

        var top = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto } } };
        top.Children.Add(name);
        top.Children.Add(clock.At(1));
        running.Children.Add(from);
        running.Children.Add(top.With(new(0, 4, 0, 0)));
        running.Children.Add(level.With(new(0, 8, 0, 8)));
        foreach (var (kind, title, icon, brush) in Marks.All)
        {
            var button = Ui.Button(title, () => shell.Mark(kind));
            var words = Ui.Across(8, Ui.Icon(icon, 14, brush), new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center });
            button.Content = words;
            button.ToolTip = $"Mark this moment (Ctrl+Shift+{(int)kind + 1}). The mark shows up in the transcript.";
            AutomationProperties.SetName(button, title);
            marks.Children.Add(button.With(new(0, 4, 8, 4)));
        }
        stop.HorizontalAlignment = compact ? HorizontalAlignment.Stretch : HorizontalAlignment.Left;
        if (compact)
        {
            running.Children.Add(marks);
            running.Children.Add(stop.With(new(0, 8, 0, 0)));
        }
        else
        {
            marks.Children.Insert(0, stop.With(new(0, 4, 16, 4)));
            running.Children.Add(marks);
        }
        running.Children.Add(made);
        if (!compact)
        {
            var add = Ui.Button("Add slides…", () => _ = AddSlides(), "LinkButton");
            running.Children.Add(new WrapPanel { Margin = new(0, 8, 0, 0), Children = { decks.With(new(0, 0, 8, 0)), add } });
            decks.VerticalAlignment = add.VerticalAlignment = VerticalAlignment.Center;
        }
        running.Children.Add(warning);
        if (!compact)
        {
            running.Children.Add(draftHead.With(new(0, 16, 0, 4)));
            running.Children.Add(draft);
        }
        var all = new StackPanel { Children = { idle, running } };
        if (compact) Content = all;
        else
        {
            var card = new Border { Child = all, Padding = new(20, 16, 20, 16) };
            card.SetResourceReference(StyleProperty, "Card");
            Content = card;
        }

        classes.SelectionChanged += (_, _) => { if (!filling) Describe(); };
        source.DropDownOpened += (_, _) => FillSources();
        source.SelectionChanged += (_, _) =>
        {
            if (filling) return;
            // The microphone is remembered; an app is for this recording only.
            if ((source.SelectedItem as ComboBoxItem)?.Tag is not AudioSource { IsApp: true })
                shell.S.Settings.Save(shell.S.Settings.Current with { MicrophoneId = ((source.SelectedItem as ComboBoxItem)?.Tag as AudioSource)?.Id });
        };
        var s = shell.S;
        this.Live(a => { s.Library.Changed += a; s.Schedule.Changed += a; s.Engine.Changed += a; }, a => { s.Library.Changed -= a; s.Schedule.Changed -= a; s.Engine.Changed -= a; }, Fill);
        Window? window = null;
        void Look(object? sender, EventArgs e)
        {
            var now = IsVisible && window is not { WindowState: System.Windows.WindowState.Minimized };
            if (now == seen) return;
            seen = now;
            if (now && IsLoaded) Show(s.Recorder.Status);   // right at once, before it is drawn
        }
        IsVisibleChanged += (_, _) => Look(null, EventArgs.Empty);
        Loaded += (_, _) =>
        {
            window = Window.GetWindow(this);
            if (window is not null) window.StateChanged += Look;
            Look(null, EventArgs.Empty);
            s.Recorder.Changed += OnStatus;
            var status = s.Recorder.Status;
            Hear(status);
            Show(status);
        };
        Unloaded += (_, _) =>
        {
            s.Recorder.Changed -= OnStatus;
            if (window is not null) window.StateChanged -= Look;
        };
    }

    /// <summary>null: the class on now, or named after what is said.</summary>
    private string? PickedClass => (classes.SelectedItem as ComboBoxItem)?.Tag as string;

    private void Fill()
    {
        var picked = PickedClass;
        filling = true;
        classes.Items.Clear();
        var on = shell.S.Schedule.Now;
        classes.Items.Add(new ComboBoxItem { Content = on is null ? Automatic : on.Class });
        if (on is not null) classes.Items.Add(new ComboBoxItem { Content = Automatic, Tag = "" });
        foreach (var cls in shell.S.Library.Classes) if (cls != on?.Class) classes.Items.Add(new ComboBoxItem { Content = cls, Tag = cls });
        classes.Items.Add(new ComboBoxItem { Content = OneOff, Tag = "One-off" });
        classes.SelectedIndex = 0;
        if (picked is not null) foreach (ComboBoxItem item in classes.Items) if ((string?)item.Tag == picked) classes.SelectedItem = item;
        filling = false;
        if (source.Items.Count == 0) FillSources();
        Describe();
        ShowDraft();
    }

    private void FillSources()
    {
        filling = true;
        var picked = (source.SelectedItem as ComboBoxItem)?.Tag as AudioSource;
        var id = picked?.Id ?? shell.S.Settings.Current.MicrophoneId;
        source.Items.Clear();
        source.Items.Add(new ComboBoxItem { Content = "Automatic microphone" });
        foreach (var one in shell.S.Recorder.Microphones()) source.Items.Add(new ComboBoxItem { Content = one.Name, Tag = one });
        var apps = shell.S.Recorder.Apps();
        if (apps.Count > 0) source.Items.Add(new Separator());
        foreach (var one in apps) source.Items.Add(new ComboBoxItem { Content = $"Sound from {one.Name}", Tag = one, ToolTip = "A browser or a call. Not the microphone." });
        source.SelectedIndex = 0;
        foreach (var item in source.Items.OfType<ComboBoxItem>()) if ((item.Tag as AudioSource)?.Id == id) source.SelectedItem = item;
        filling = false;
    }

    private void Describe()
    {
        var on = shell.S.Schedule.Now;
        var next = shell.S.Schedule.Between(Clock.Now, Clock.Now.AddDays(14)).FirstOrDefault(x => x.Start > Clock.Now);
        lead.Text = on is not null && classes.SelectedIndex == 0 ? Format.Join($"On now, since {Format.Stamp(on.Start, "HH:mm")}", on.Room)
            : next is not null ? $"Next: {next.Class}, {Format.Inline(Format.When(next.Start))}" : "Ready";
        var about = PickedClass is "One-off" ? "Kept in a folder of its own, away from your classes." : PickedClass is { Length: > 0 } cls ? $"Saved as {cls}." : on is not null && PickedClass is null ? "" : "Named after what is said in it.";
        if (MicrophoneAccess.State == Microphone.Denied) about = "Windows doesn't let Lectern use the microphone. Turn it on in Windows Settings, Privacy & security, Microphone.";
        detail.Text = about;
        detail.Visibility = about == "" ? Visibility.Collapsed : Visibility.Visible;
    }

    private static bool On(RecorderStatus status) => status.State is RecorderState.Recording or RecorderState.Starting or RecorderState.Saving;

    // A window that is closed, minimized or behind another page stays loaded. Ten times a second nobody would see what changes.
    private volatile bool seen;
    private readonly Queue<double> heard = new();   // levels the meter does not have yet; also the lock for `last`
    private RecorderStatus? last;

    /// <summary>Whether it says something new, beside the time and the level.</summary>
    private bool Hear(RecorderStatus status)
    {
        lock (heard)
        {
            if (On(status)) heard.Enqueue(status.Level);
            if (heard.Count > LevelMeter.Bars) heard.Dequeue();
            var before = last;
            last = status;
            return before is null || before.State != status.State || before.Title != status.Title || before.Warning != status.Warning;
        }
    }

    /// <summary>On the recorder's threads. A warning is announced at once, also when the window is not seen.</summary>
    private void OnStatus(RecorderStatus status)
    {
        if (Hear(status) || seen) Dispatcher.BeginInvoke(() => { if (IsLoaded) Show(status); });
    }

    private async Task AddSlides()
    {
        if (Decks.Pick(Window.GetWindow(this)) is not { Count: > 0 } files) return;
        try { await shell.S.Recorder.AddSlidesAsync(files); }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            shell.Say(e is InvalidOperationException ? e.Message : "The slides could not be added. The log says why.", Tone.Bad);
        }
    }

    private int shownMarks = -1;
    private RecorderState? shown;
    private void Show(RecorderStatus status)
    {
        var on = On(status);
        idle.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        running.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        if (!on) { shownMarks = -1; return; }
        if (status.State != shown)
        {
            shown = status.State;
            from.Text = status.State switch { RecorderState.Starting => "Starting…", RecorderState.Saving => "Saving…", _ => "● Recording" };
            from.SetResourceReference(TextBlock.ForegroundProperty, status.State == RecorderState.Recording ? "RecordTextBrush" : "TextFillColorSecondaryBrush");
            stop.IsEnabled = marks.IsEnabled = status.State == RecorderState.Recording;
        }
        name.Text = string.IsNullOrEmpty(status.Title) ? Automatic : status.Title;
        name.ToolTip = name.Text;
        clock.Text = Format.Time(status.Elapsed.TotalSeconds);
        lock (heard) while (heard.TryDequeue(out var one)) level.Add(one);
        if ((status.Warning ?? "") != warning.Text)
        {
            warning.Text = status.Warning ?? "";
            warning.Visibility = warning.Text == "" ? Visibility.Collapsed : Visibility.Visible;
            if (warning.Text != "") warning.Announce();
        }
        var slides = shell.S.Recorder.Slides;
        decks.Text = slides.Count == 0 ? "No slides added. A PDF or PowerPoint helps with names and formulas." : "Slides: " + string.Join(", ", slides);
        var all = shell.S.Recorder.Marks;
        if (all.Count == shownMarks) return;
        shownMarks = all.Count;
        made.Children.Clear();
        foreach (var mark in all.TakeLast(compact ? 3 : 8))
        {
            var (_, title, _, brush) = Marks.Of(mark.Label);
            var chip = new Border { Child = Ui.Text($"{Format.Time(mark.Time)}  {title}", "Quiet", brush), Margin = new(0, 0, 6, 4) };
            chip.SetResourceReference(StyleProperty, "Badge");
            made.Children.Add(chip);
        }
    }

    private void ShowDraft()
    {
        if (compact) return;
        var words = shell.S.Engine.LiveDraft;
        // The end of it: what was said just now.
        if (words is { Length: > 600 }) words = "…" + words[words.IndexOf(' ', words.Length - 600)..];
        draft.Text = words ?? "The first words show up here after about two minutes.";
        draft.SetResourceReference(TextBlock.ForegroundProperty, words is null ? "TextFillColorSecondaryBrush" : "TextFillColorPrimaryBrush");
    }
}
