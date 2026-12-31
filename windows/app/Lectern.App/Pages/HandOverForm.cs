// Hand over lectures: which of a class, and the file to drag, share or save. What goes into it is HandOver in Core.
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Shapes;
using System.Windows.Threading;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.App.Pages;

public sealed class HandOverForm : ContentControl
{
    /// <summary>What a lecture says. Sample lectures have no files.</summary>
    public static Func<Lecture, HandOverText> Read { get; set; } = HandOver.Text;
    /// <summary>Asks where to save: the window, the name to start with, how many files. Null after Cancel.</summary>
    public static Func<Window?, string, int, string?> Pick { get; set; } = Ask;

    private const string Cloud = "These tools run in the cloud";

    private readonly IShell shell;
    private Lecture? only;          // only for what is shown first
    private string cls;
    private IReadOnlyList<string> classes = [];
    private IReadOnlyList<HandOverRow> rows = [];    // of the class
    private IReadOnlyList<HandOverRow> shown = [];   // those in the range of dates
    private readonly HashSet<string> picked = [], known = [];
    private readonly Dictionary<string, HandOverText> texts = [];
    private readonly Dictionary<string, (FileStamp?, FileStamp?)> stamps = [];
    private bool fresh = true;       // nothing of this class is ticked yet
    private bool rangeSet;           // the person chose dates; until then the range follows the lectures
    private int reading;             // the number of the last reading; an older one no longer counts
    private bool setting;            // the window changes its own controls
    private bool busy;
    private string saved = "";

    private sealed record FileStamp(DateTime Written, DateTime Made, long Size);

    private readonly ComboBox classBox = new() { MinWidth = 200, HorizontalAlignment = HorizontalAlignment.Left };
    private readonly ComboBox makeBox = new() { MinWidth = 200, HorizontalAlignment = HorizontalAlignment.Left };
    private readonly DatePicker from = new() { Width = 150 }, to = new() { Width = 150 };
    private readonly CheckBox all = new() { Content = "Select all", IsThreeState = true };
    private readonly TextBlock count = Ui.Text("", "Quiet");
    private readonly ListBox list = new HandOverList();
    private List<HandOverLine> lines = [];
    private readonly TextBlock notes = Ui.Text("", "Quiet");
    private readonly TextBlock name = Ui.Text("", "OneLine"), about = Ui.Text("", "Quiet");
    private readonly Grid tile = new() { Background = System.Windows.Media.Brushes.Transparent };
    private readonly Button share, save;
    private Point? pressed;

    public HandOverForm(IShell shell, string? wanted, Lecture? only)
    {
        this.shell = shell;
        this.only = only;
        Focusable = false;
        HandOver.Tidy();
        var lectures = shell.S.Library.Lectures;
        cls = only is not null ? only.Class ?? ""
            : wanted is not null && HandOver.Classes(lectures).Contains(wanted) ? wanted
            : lectures.Count > 0 ? lectures[0].Class ?? "" : "";
        share = Ui.Button("Share…", () => _ = ShareIt());
        save = Ui.Button("Save…", () => _ = SaveIt(), "AccentButtonStyle");
        save.IsDefault = true;
        Build();
        this.Live(h => shell.S.Library.Changed += h, h => shell.S.Library.Changed -= h, Refresh);
        Unloaded += (_, _) => reading++;
    }

    private void Build()
    {
        classBox.Named("Class");
        classBox.SelectionChanged += (_, _) =>
        {
            if (setting || classBox.SelectedIndex < 0 || classBox.SelectedIndex >= classes.Count) return;
            cls = classes[classBox.SelectedIndex];
            (fresh, rangeSet, saved, rows, shown) = (true, false, "", [], []);
            Draw();
            Refresh();
        };
        makeBox.Items.Add("One file for all lectures");
        makeBox.Items.Add("One file per lecture");
        makeBox.SelectedIndex = 0;
        makeBox.Named("Make");
        makeBox.SelectionChanged += (_, _) => { saved = ""; Summarise(); };
        from.Named("From");
        to.Named("To");
        from.SelectedDateChanged += (_, _) => PickedDate(from, to);
        to.SelectedDateChanged += (_, _) => PickedDate(to, from);
        all.Named("Select all");
        // Not Click: a screen reader toggles without one.
        all.Checked += (_, _) => PickAll();
        all.Unchecked += (_, _) => PickAll();
        all.Indeterminate += (_, _) => PickAll();
        list.Named("Lectures");

        var head = Ui.Across(8, Label("Class"), classBox);
        var dates = Ui.Across(8, Label("From"), from, Label("to"), to);
        var picks = new DockPanel();
        DockPanel.SetDock(count, Dock.Right);
        count.VerticalAlignment = VerticalAlignment.Center;
        picks.Children.Add(count);
        picks.Children.Add(all);

        var frame = new Border { Child = list, BorderThickness = new(1), CornerRadius = new(8), Padding = new(4) };
        frame.SetResourceReference(Border.BorderBrushProperty, "DividerStrokeColorDefaultBrush");

        var dashes = new Rectangle { RadiusX = 8, RadiusY = 8, StrokeThickness = 1, StrokeDashArray = [5, 4] };
        dashes.SetResourceReference(Shape.StrokeProperty, "AccentFillColorDefaultBrush");
        dashes.SetResourceReference(Shape.FillProperty, "SubtleFillColorSecondaryBrush");
        var words = new StackPanel { Children = { name, about.With(new(0, 2, 0, 0)) } };
        var inside = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new() }, Margin = new(12, 10, 12, 10) };
        inside.Children.Add(Ui.Icon("\uE8A5", 28).With(new(0, 0, 12, 0)));
        inside.Children.Add(words.At(1));
        tile.Children.Add(dashes);
        tile.Children.Add(inside);
        tile.Named("File to drag");
        tile.PreviewMouseLeftButtonDown += (_, e) => pressed = e.GetPosition(tile);
        tile.PreviewMouseLeftButtonUp += (_, _) => pressed = null;
        tile.MouseMove += Drag;

        var make = Ui.Across(8, Label("Make"), makeBox);
        var cloud = Ui.Text("These tools run in the cloud, and some courses forbid uploading. Lectern itself sends nothing.", "Quiet");
        var help = Ui.Button("How to use the file in each tool", () => Open.Link(HandOver.Guide), "LinkButton");
        var foot = new DockPanel();
        var buttons = Ui.Across(8, share, save);
        DockPanel.SetDock(buttons, Dock.Right);
        foot.Children.Add(buttons);
        help.HorizontalAlignment = HorizontalAlignment.Left;
        foot.Children.Add(help);

        var page = new HandOverPage(frame);
        foreach (var (part, gap) in new (FrameworkElement, double)[] { (head, 0), (dates, 8), (picks, 8), (frame, 4), (notes, 8), (make, 8), (tile, 8), (cloud, 8), (foot, 8) })
        {
            part.Margin = new(0, gap, 0, 0);
            page.Children.Add(part);
        }
        Content = new HandOverScroll(page);
    }

    private static TextBlock Label(string text)
    {
        var label = Ui.Text(text);
        label.VerticalAlignment = VerticalAlignment.Center;
        return label;
    }

    // MARK: reading

    private static (FileStamp?, FileStamp?) Stamps(Lecture lecture)
    {
        static FileStamp? Of(string path)
        {
            var file = new FileInfo(path);
            return file.Exists ? new(file.LastWriteTimeUtc, file.CreationTimeUtc, file.Length) : null;
        }
        return (Of(HandOver.Markdown(lecture)), Of(lecture.JsonPath));
    }

    /// <summary>The lectures of the class and what is new or changed in them, read off the window's thread.</summary>
    private void Refresh()
    {
        var turn = ++reading;
        var (lectures, paths, of) = (shell.S.Library.Lectures, shell.S.Paths, cls);
        var had = new Dictionary<string, (FileStamp?, FileStamp?)>(stamps);
        Task.Run(() =>
        {
            var found = HandOver.Rows(lectures, paths, of);
            var said = new List<(string Id, (FileStamp?, FileStamp?) Stamps, HandOverText Text)>();
            foreach (var row in found)
                if (row.Lecture is { } lecture && Stamps(lecture) is var now && !(had.TryGetValue(row.Id, out var then) && then == now))
                    said.Add((row.Id, now, Read(lecture)));
            Dispatcher.BeginInvoke(() =>
            {
                if (turn != reading) return;
                foreach (var (id, stamp, text) in said) (stamps[id], texts[id]) = (stamp, text);
                Apply(found, HandOver.Classes(lectures));
            });
        }).ContinueWith(t => Log.Write($"hand over: {t.Exception}"), TaskContinuationOptions.OnlyOnFaulted);
    }

    private void Apply(IReadOnlyList<HandOverRow> found, IReadOnlyList<string> names)
    {
        var lone = only is not null && (only.Class ?? "") == cls ? only.JsonPath : null;
        if (fresh)
        {
            fresh = false;
            picked.Clear();
            known.Clear();
            foreach (var row in found)
            {
                known.Add(row.Id);
                if (lone is not null ? row.File == lone : !row.Second) picked.Add(row.Id);
            }
        }
        else
        {
            // What is new is ticked only where everything was: somebody who picked a few wants those.
            var whole = rows.All(r => r.Second || picked.Contains(r.Id));
            foreach (var row in found)
                if (known.Add(row.Id) && whole && !row.Second) picked.Add(row.Id);
        }
        rows = found;

        setting = true;
        if (!names.SequenceEqual(classes) || classBox.Items.Count != names.Count)
        {
            classes = names;
            classBox.Items.Clear();
            foreach (var one in classes) classBox.Items.Add(new ComboBoxItem { Content = HandOver.ClassName(one) });
        }
        classBox.SelectedIndex = classes.ToList().IndexOf(cls);
        setting = false;

        Filter();
        only = null;
        if (lone is not null && lines.FirstOrDefault(l => l.Row.File == lone) is { } line)
            Dispatcher.BeginInvoke(() => list.ScrollIntoView(line), DispatcherPriority.Loaded);
    }

    private void Filter()
    {
        var days = rows.Select(r => r.Day?.Date).OfType<DateTime>().ToList();
        setting = true;
        if (!rangeSet && days.Count > 0) (from.SelectedDate, to.SelectedDate) = (days.Min(), days.Max());
        (from.IsEnabled, to.IsEnabled) = (days.Count > 0, days.Count > 0);
        setting = false;
        var (start, end) = (from.SelectedDate?.Date ?? DateTime.MinValue, to.SelectedDate?.Date ?? DateTime.MaxValue);
        if (end < start) end = start;
        shown = [.. rows.Where(r => r.Day is not { } d || d.Date >= start && d.Date <= end)];   // without a date it may belong here
        Draw();
    }

    private void PickedDate(DatePicker changed, DatePicker other)
    {
        if (setting || changed.SelectedDate is not { } date) return;
        rangeSet = true;
        if (other.SelectedDate is { } o && (changed == from ? date > o : date < o))
        {
            setting = true;
            other.SelectedDate = date;
            setting = false;
        }
        saved = "";
        Filter();
    }

    // MARK: what it shows

    private HandOverText? Said(HandOverRow row) => texts.GetValueOrDefault(row.Id);
    private bool CanTick(HandOverRow row) => row.Lecture is not null && Said(row) is not { Body: null };
    private bool IsIn(HandOverRow row) => picked.Contains(row.Id) && row.Lecture is not null && Said(row)?.Body is not null;

    private static string Number(int n) => n.ToString("N0", CultureInfo.GetCultureInfo("en-US"));

    private string About(HandOverRow row)
    {
        var problem = HandOver.Problem(row, Said(row));
        string[] parts = problem.Length > 0 ? [row.When, "No transcript. " + problem]
            : [row.When, row.Lecture is { } l ? HandOver.Length(l.Duration) : "", Said(row) is { } said ? Number(said.Words) + " words" : "Reading…",
                row.Imported ? "Imported" : "", row.Second ? "Second recording" : ""];
        return string.Join(" · ", parts.Where(p => p.Length > 0));
    }

    private void Draw()
    {
        // The same rows stay the same controls, so a tick keeps the keyboard where it is.
        if (!lines.Select(l => l.Row.Id).SequenceEqual(shown.Select(r => r.Id)))
        {
            var had = lines.ToDictionary(l => l.Row.Id);
            lines = [.. shown.Select(r => had.GetValueOrDefault(r.Id) ?? new HandOverLine(Tick) { Row = r })];
            list.ItemsSource = lines;
        }
        foreach (var (line, row) in lines.Zip(shown)) line.Set(row, About(row), CanTick(row), CanTick(row) && picked.Contains(row.Id));
        Summarise();
    }

    /// <summary>Everything under the list, and the line over it.</summary>
    private void Summarise()
    {
        var can = shown.Count(CanTick);
        var inside = shown.Where(IsIn).ToList();
        var without = shown.Count(r => HandOver.Problem(r, Said(r)).Length > 0);
        setting = true;
        all.IsEnabled = can > 0;
        all.IsChecked = can == 0 || inside.Count == 0 ? false : inside.Count == can ? true : null;
        setting = false;
        count.Text = $"{inside.Count} of {shown.Count} picked";
        List<string> said = [];
        if (without > 0) said.Add(without == 1 ? "1 recording has no transcript and is left out." : $"{without} recordings have no transcript and are left out.");
        var drafts = inside.Count(r => r.IsDraft);
        if (drafts > 0) said.Add(drafts == 1 ? "1 picked lecture is a draft, which has more mistakes than a final transcript." : $"{drafts} picked lectures are drafts, which have more mistakes than final transcripts.");
        var unread = fresh || shown.Any(r => r.Lecture is not null && Said(r) is null);
        var ready = inside.Count > 0 && !unread;
        tile.Opacity = ready ? 1 : 0.5;
        tile.Cursor = ready ? Cursors.Hand : null;
        share.IsEnabled = save.IsEnabled = ready && !busy;
        if (ready)
        {
            var files = Make();
            var words = files.Sum(f => f.Words);
            var size = $"about {Number(words < 1000 ? words : (words + 500) / 1000 * 1000)} words";
            name.Text = files.Count == 1 ? files[0].Name : $"{files.Count} text files";
            about.Text = $"Drag {(files.Count == 1 ? "it" : "them")} into Gemini Notebook, ChatGPT or Claude · {size}";
            if (makeBox.SelectedIndex == 0 && files.Count > 1) said.Add($"They make {files.Count} files, because Gemini Notebook takes at most 500,000 words in one.");
        }
        else
        {
            name.Text = unread ? "Reading the transcripts…" : "Nothing to hand over";
            about.Text = unread ? "" : "Pick at least one lecture that has a transcript.";
        }
        name.ToolTip = name.Text;
        if (saved.Length > 0) said.Add(saved);
        notes.Text = string.Join("\n", said);
        notes.Visibility = said.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private IReadOnlyList<HandOverFile> Make() => HandOver.Make(cls, shown, picked, texts, makeBox.SelectedIndex == 1);

    // MARK: choices

    private void PickAll()
    {
        if (setting) return;
        var can = shown.Where(CanTick).ToList();
        var on = !can.All(r => picked.Contains(r.Id));
        foreach (var row in can) if (on) picked.Add(row.Id); else picked.Remove(row.Id);
        saved = "";
        Draw();
    }

    private void Tick(HandOverRow row, bool on)
    {
        if (on) picked.Add(row.Id); else picked.Remove(row.Id);
        saved = "";
        Draw();
    }

    // MARK: handing over

    /// <summary>The ticked lectures whose files changed since they were read.</summary>
    private List<(HandOverRow Row, (FileStamp?, FileStamp?) Stamps)> Stale() =>
        [.. shown.Where(IsIn).Select(r => (Row: r, Stamps: Stamps(r.Lecture!))).Where(x => !stamps.TryGetValue(x.Row.Id, out var had) || had != x.Stamps)];

    private void Take(List<(HandOverRow Row, (FileStamp?, FileStamp?) Stamps)> stale, List<HandOverText> read)
    {
        for (var i = 0; i < stale.Count; i++) (stamps[stale[i].Row.Id], texts[stale[i].Row.Id]) = (stale[i].Stamps, read[i]);
    }

    /// <summary>The files as the transcripts are at this moment. Null when a lecture that is ticked can no longer be read: the
    /// person hears about it first, so that nobody studies from a file with a hole in it.</summary>
    private IReadOnlyList<HandOverFile>? Ready(List<HandOverRow> before)
    {
        if (before.Count == 0) return null;
        var lost = before.Where(r => !IsIn(r)).ToList();
        Draw();
        if (lost.Count == 0) return Make();
        Tell(lost.Count == 1 ? $"“{lost[0].Title}” has no transcript any more" : $"{lost.Count} lectures have no transcript any more",
            "Lectern may be writing it again right now. Nothing was made. Try again in a moment, or go on without it.");
        return null;
    }

    private void Tell(string title, string text) => _ = shell.Ask(title, text, "OK");

    /// <summary>Asked once, before the first file leaves this window.</summary>
    private async Task<bool> Noted()
    {
        if (shell.State.HandOverNoted) return true;
        if (!await shell.Ask(Cloud, "What you upload to Gemini Notebook, ChatGPT or Claude leaves this PC. The file holds the words of your lecturer and of students who spoke, with any names you gave them. Some courses forbid uploading, so check the rules of yours first.\n\nLectern itself sends nothing. It only makes the file.", "Continue")) return false;
        shell.State.HandOverNoted = true;
        shell.State.Save();
        return true;
    }

    /// <summary>One at a time: the buttons wait until the files are made.</summary>
    private async Task Handing(string failed, Func<IReadOnlyList<HandOverFile>, Task> with)
    {
        if (busy || !await Noted()) return;
        busy = true;
        Summarise();
        try
        {
            var before = shown.Where(IsIn).ToList();
            var stale = Stale();
            Take(stale, await Task.Run(() => stale.Select(x => Read(x.Row.Lecture!)).ToList()));
            if (IsLoaded && Ready(before) is { } files) await with(files);
        }
        catch (Exception e) when (Files.IsBusy(e) || e is ArgumentException or NotSupportedException) { Tell(failed, e.Message); }
        finally
        {
            busy = false;
            Summarise();
        }
    }

    private Task ShareIt() => Handing("The file could not be made", async files =>
    {
        var made = await Task.Run(() => HandOver.Temporary(files));
        if (Window.GetWindow(this) is { } owner) Parts.Share.Files(owner, made, "Hand over lectures");
    });

    private Task SaveIt() => Handing("The file could not be saved", async files =>
    {
        var start = files.Count == 1 ? files[0].Name : HandOver.FileName($"{HandOver.ClassName(cls)} lectures");
        if (Pick(Window.GetWindow(this), start, files.Count) is not { } to) return;
        if (HandOver.BelongsToLectern(to, shell.S.Paths))
        {
            Tell("Pick another folder", "Lectern works in this one, and could take the file for a transcript. Downloads or the desktop is a good place.");
            return;
        }
        var made = await Task.Run(() => HandOver.Save(files, to));
        saved = "Saved: " + made;
    });

    /// <summary>For several files, the name is that of a new folder.</summary>
    private static string? Ask(Window? owner, string start, int files)
    {
        var dialog = files == 1
            ? new SaveFileDialog { FileName = start, DefaultExt = ".txt", Filter = "Text file (*.txt)|*.txt" }
            : new SaveFileDialog { FileName = start, Title = $"{files} files go into a new folder with this name.", Filter = "New folder|*.*", AddExtension = false, OverwritePrompt = false };
        return dialog.ShowDialog(owner) == true ? dialog.FileName : null;
    }

    // MARK: dragging

    /// <summary>Real files: the upload field of a web page takes no promise of one.</summary>
    private void Drag(object sender, MouseEventArgs e)
    {
        if (pressed is not { } start || e.LeftButton != MouseButtonState.Pressed) return;
        var moved = e.GetPosition(tile) - start;
        if (Math.Abs(moved.X) < SystemParameters.MinimumHorizontalDragDistance && Math.Abs(moved.Y) < SystemParameters.MinimumVerticalDragDistance) return;
        pressed = null;
        if (!save.IsEnabled) return;
        // The mouse button is still down. After the note the file is dragged again.
        if (!shell.State.HandOverNoted) { Dispatcher.BeginInvoke(() => _ = Noted()); return; }
        IReadOnlyList<string> made;
        try
        {
            // The drag has to start now, so what changed is read here.
            var before = shown.Where(IsIn).ToList();
            var stale = Stale();
            Take(stale, [.. stale.Select(x => Read(x.Row.Lecture!))]);
            if (Ready(before) is not { } files) return;
            made = HandOver.Temporary(files);
        }
        catch (Exception problem) when (Files.IsBusy(problem)) { Tell("The file could not be made", problem.Message); return; }
        var data = new DataObject();
        data.SetData(DataFormats.FileDrop, made.ToArray());
        data.SetData("LecternOwn", true);   // Lectern's own window must not import it
        // Copy only: File Explorer would otherwise move the file away from under a page that still uploads it.
        DragDrop.DoDragDrop(tile, data, DragDropEffects.Copy);
    }
}

/// <summary>A lecture or a recording in the list.</summary>
public sealed class HandOverLine(Action<HandOverRow, bool> tick)
{
    public required HandOverRow Row { get; set; }
    public string About { get; private set; } = "";
    public bool Can { get; private set; }
    public bool On { get; private set; }
    public event Action? Changed;

    public void Set(HandOverRow row, string about, bool can, bool on)
    {
        if (Row == row && About == about && Can == can && On == on) return;
        (Row, About, Can, On) = (row, about, can, on);
        Changed?.Invoke();
    }

    public void Tick(bool on) => tick(Row, on);
}

public sealed class HandOverRowView : ContentControl
{
    private readonly CheckBox box = new() { HorizontalAlignment = HorizontalAlignment.Left };
    private readonly TextBlock title = Ui.Text("", "OneLine"), about = Ui.Text("", "Quiet");
    private readonly Border badge = LectureRow.Badge(LectureState.Draft);
    private HandOverLine? line;
    private bool setting;

    public HandOverRowView()
    {
        Focusable = false;
        title.ClearValue(TextBlock.ForegroundProperty);
        (about.TextWrapping, about.TextTrimming) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis);
        box.Content = title;
        box.Checked += (_, _) => { if (!setting) line?.Tick(true); };
        box.Unchecked += (_, _) => { if (!setting) line?.Tick(false); };
        var grid = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto } }, RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } } };
        grid.Children.Add(box);
        grid.Children.Add(about.With(new(28, 0, 0, 0)).At(0, 1));
        badge.Margin = new(8, 0, 4, 0);
        Grid.SetRowSpan(badge, 2);
        grid.Children.Add(badge.At(1));
        Content = grid;
        DataContextChanged += (_, _) => Follow(DataContext as HandOverLine);
        Loaded += (_, _) => Follow(DataContext as HandOverLine);
        Unloaded += (_, _) => Follow(null);
    }

    private void Follow(HandOverLine? now)
    {
        if (line is not null) line.Changed -= Show;
        line = now;
        if (line is null) return;
        line.Changed += Show;
        Show();
    }

    private void Show()
    {
        if (line is null) return;
        setting = true;
        (title.Text, title.ToolTip) = (line.Row.Title, line.Row.Title);
        (about.Text, about.ToolTip) = (line.About, line.About);
        (box.IsEnabled, box.IsChecked) = (line.Can, line.On);
        box.Opacity = line.Can ? 1 : 0.6;
        AutomationProperties.SetName(box, line.Row.Title);
        AutomationProperties.SetHelpText(box, line.About);
        badge.Visibility = line.Row.IsDraft ? Visibility.Visible : Visibility.Collapsed;
        setting = false;
    }
}

/// <summary>Rows that are ticked, not picked. Only those on screen are made.</summary>
public sealed class HandOverList : ListBox
{
    public HandOverList()
    {
        SetResourceReference(StyleProperty, "PlainList");
        ItemTemplate = new DataTemplate { VisualTree = new(typeof(HandOverRowView)) };
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Continue);
        SelectionChanged += (_, _) => { if (SelectedIndex >= 0) SelectedIndex = -1; };
    }

    protected override void PrepareContainerForItemOverride(DependencyObject element, object item)
    {
        base.PrepareContainerForItemOverride(element, item);
        var box = (ListBoxItem)element;
        box.Focusable = false;   // its check box is
        box.Padding = new(8, 4, 4, 4);
        if (item is HandOverLine line) AutomationProperties.SetName(box, line.Row.Title);
    }
}

/// <summary>Parts below each other. The list takes what is left of the room, and at least a few rows.</summary>
public sealed class HandOverPage(FrameworkElement list) : Panel
{
    private const double Least = 96;
    public double Room { get; set; } = double.PositiveInfinity;

    protected override Size MeasureOverride(Size available)
    {
        double used = 0, wide = 0;
        foreach (UIElement child in Children)
        {
            if (child == list) continue;
            child.Measure(new(available.Width, double.PositiveInfinity));
            (used, wide) = (used + child.DesiredSize.Height, Math.Max(wide, child.DesiredSize.Width));
        }
        var rest = double.IsPositiveInfinity(Room) ? 320 : Math.Max(Least, Room - used);
        list.Measure(new(available.Width, rest));
        height = rest;
        return new(double.IsPositiveInfinity(available.Width) ? Math.Max(wide, list.DesiredSize.Width) : available.Width, used + rest);
    }

    private double height;

    protected override Size ArrangeOverride(Size size)
    {
        var top = 0.0;
        foreach (UIElement child in Children)
        {
            var tall = child == list ? height : child.DesiredSize.Height;
            child.Arrange(new(0, top, size.Width, tall));
            top += tall;
        }
        return size;
    }
}

/// <summary>Scrolls only when the window is too low for the parts and a few rows.</summary>
public sealed class HandOverScroll : ScrollViewer
{
    private readonly HandOverPage page;

    public HandOverScroll(HandOverPage page)
    {
        this.page = page;
        Content = page;
        Focusable = false;
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
    }

    protected override Size MeasureOverride(Size constraint)
    {
        if (page.Room != constraint.Height)
        {
            page.Room = constraint.Height;
            page.InvalidateMeasure();
        }
        return base.MeasureOverride(constraint);
    }
}
