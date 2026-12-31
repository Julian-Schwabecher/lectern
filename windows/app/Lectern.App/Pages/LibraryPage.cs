// The lectures at the left, newest first or what a search found, and the open one at the right.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class LibraryPage : Grid, IKeepsChanges
{
    private readonly IShell shell;
    private readonly LectureList list = new();
    private readonly Reader reader;
    private readonly Border left = new();
    private readonly StackPanel empty = new() { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, Margin = new(24), MaxWidth = 360 };
    private string query = "";
    private CancellationTokenSource? searching;
    private bool filling, reading;

    /// <summary>null: all. "": the unsorted ones.</summary>
    public string? Class { get; private set; }
    public Reader Reader => reader;

    public LibraryPage(IShell shell)
    {
        this.shell = shell;
        reader = new(shell) { Visibility = Visibility.Collapsed };
        ColumnDefinitions.Add(new());
        ColumnDefinitions.Add(new());
        list.Padding = new(12, 0, 12, 0);
        list.Named("Lectures");
        list.FileOf = l => LectureMenu.File(shell, l, "Transcript") ?? l.JsonPath;
        list.SelectionChanged += (_, _) => { if (!filling) Picked(); };
        // A click on the row that is picked already opens it again: the way back into the reader in a narrow window.
        list.PreviewMouseLeftButtonUp += (_, e) => { if (Narrow && ItemsControl.ContainerFromElement(list, (DependencyObject)e.OriginalSource) is ListBoxItem { IsSelected: true }) Picked(); };
        list.KeyDown += OnListKey;
        list.ContextMenuOpening += (_, e) =>
        {
            if (Picked(list.SelectedItem) is not { } lecture) { e.Handled = true; return; }
            list.ContextMenu!.Items.Clear();
            foreach (var item in LectureMenu.Items(shell, lecture, () => { if (reader.Lecture?.Id == lecture.Id) reader.LetGo(); })) list.ContextMenu.Items.Add(item);
        };
        list.ContextMenu = new();
        hand = Ui.Button("Hand over lectures…", () => shell.HandOver(Class ?? reader.Lecture?.Class), "LinkButton", Icons.Export);
        hand.ToolTip = "The transcripts of a class in one file, for Gemini Notebook, ChatGPT or Claude";
        hand.HorizontalAlignment = HorizontalAlignment.Left;
        DockPanel.SetDock(hand, Dock.Bottom);
        left.Child = new DockPanel { Children = { hand.With(new(12, 4, 12, 8)), list } };
        left.BorderThickness = new(0, 0, 1, 0);
        left.SetResourceReference(Border.BorderBrushProperty, "DividerStrokeColorDefaultBrush");
        Children.Add(left);
        Children.Add(reader.At(1));
        Children.Add(empty.At(1));
        reader.BackAsked += () => { reading = false; Fit(); (list.ItemContainerGenerator.ContainerFromItem(list.SelectedItem) as ListBoxItem)?.Focus(); };
        SizeChanged += (_, _) => Fit();
        this.Live(a => shell.S.Library.Changed += a, a => shell.S.Library.Changed -= a, Fill);
    }

    private readonly Button hand;
    public bool Unsaved => reader.Unsaved;
    public Task<bool> MayLeave() => reader.MayLeave();

    private bool Narrow => ActualWidth < 700;

    /// <summary>Side by side, or in a narrow window one of the two.</summary>
    private void Fit()
    {
        var open = reader.Lecture is not null;
        reader.Visibility = open && (!Narrow || reading) ? Visibility.Visible : Visibility.Collapsed;
        left.Visibility = Narrow && open && reading ? Visibility.Collapsed : Visibility.Visible;
        reader.Back.Visibility = Narrow ? Visibility.Visible : Visibility.Collapsed;
        ColumnDefinitions[0].Width = Narrow ? new(reading && open ? 0 : 1, GridUnitType.Star) : new(ActualWidth < 1000 ? 270 : 310);
        ColumnDefinitions[1].Width = Narrow && !(reading && open) ? new(0) : new(1, GridUnitType.Star);
        var none = list.Items.Count == 0;
        hand.Visibility = none ? Visibility.Collapsed : Visibility.Visible;
        SetColumn(empty, Narrow || none ? 0 : 1);
        SetColumnSpan(empty, none ? 2 : 1);
        empty.Visibility = none || (!open && !Narrow) ? Visibility.Visible : Visibility.Collapsed;
        left.BorderThickness = new(0, 0, Narrow || none ? 0 : 1, 0);
    }

    // MARK: the list

    public void Show(string? cls)
    {
        Class = cls;
        query = "";
        searching?.Cancel();
        if (reader.Lecture is { } open && cls is not null && (open.Class ?? "") != cls) reader.Clear();
        reading = false;
        Fill();
        if (reader.Lecture is null && !Narrow && ActualWidth > 0 && list.Items.OfType<Lecture>().FirstOrDefault() is { } first) Open(first, null);
    }

    private bool started;
    private void Fill()
    {
        if (query != "") { _ = Look(); return; }
        // Headings, and the lectures under them.
        List<object> rows = [];
        foreach (var lecture in shell.S.Library.Lectures.Where(l => Class is null || (l.Class ?? "") == Class))
        {
            if (Format.Group(lecture.StartedAt) is var group && group != rows.OfType<string>().LastOrDefault()) rows.Add(group);
            rows.Add(lecture);
        }
        Put(rows);
        if (reader.Lecture is { } open)
        {
            var now = shell.S.Library.Lectures.FirstOrDefault(l => l.Id == open.Id);
            if (now is null) reader.Clear();
            else if (now != open) _ = reader.Open(now);   // renamed, moved, or its final text is there
        }
        if (!started && IsLoaded && !Narrow && ActualWidth > 0)
        {
            started = true;
            if (reader.Lecture is null && rows.OfType<Lecture>().FirstOrDefault() is { } first) Open(first, null);
        }
        if (rows.Count == 0) Empty(Icons.Lectures, "No lectures yet", $"Record {(string.IsNullOrEmpty(Class) ? "a class" : Class)}, or drop a recording on this window. Its transcript shows up here a few minutes later.");
        else Empty(Icons.Lectures, "Pick a lecture", "");
        Fit();
    }

    private void Put(List<object> rows)
    {
        filling = true;
        var top = list.Items.Count > 0 && query == "" ? list.Offset : 0;
        list.WithClass = Class is null;
        list.ItemsSource = rows;
        list.SelectedItem = rows.OfType<Lecture>().FirstOrDefault(l => l.Id == reader.Lecture?.Id);
        list.Offset = top;
        filling = false;
    }

    private void Empty(string icon, string title, string text)
    {
        empty.Children.Clear();
        var sign = Ui.Icon(icon, 32, "TextFillColorTertiaryBrush");
        sign.HorizontalAlignment = HorizontalAlignment.Center;
        empty.Children.Add(sign);
        var head = Ui.Text(title, "PageTitle").With(new(0, 12, 0, 4));
        head.TextAlignment = TextAlignment.Center;
        empty.Children.Add(head);
        if (text == "") return;
        var words = Ui.Text(text, "Quiet");
        words.TextAlignment = TextAlignment.Center;
        empty.Children.Add(words);
    }

    public void Search(string text)
    {
        if (text == query) return;
        query = text;
        searching?.Cancel();
        reading = false;
        if (text == "") Fill(); else _ = Look();
    }

    private async Task Look()
    {
        searching?.Cancel();
        var mine = searching = new();
        var (text, cls) = (query, Class);
        IReadOnlyList<SearchHit> hits;
        try { hits = await Task.Run(() => shell.S.Library.Search(text, cls, mine.Token), mine.Token); }
        catch (OperationCanceledException) { return; }
        catch (Exception e) { Log.Write($"window: {e}"); shell.Say("The search did not work. Try again.", Tone.Bad); return; }
        if (mine != searching || mine.IsCancellationRequested) return;
        var lectures = hits.GroupBy(h => h.Lecture.Id).ToList();
        List<object> rows = lectures.Count == 0 ? [] : [Format.Count(lectures.Count, "lecture")];
        foreach (var group in lectures)
        {
            rows.Add(group.First().Lecture);
            rows.AddRange(group.Where(h => h.Time is not null).Take(3));
        }
        Put(rows);
        Empty(Icons.Search, "No matches", $"Nothing in {(cls is null ? "your lectures" : cls == "" ? "the unsorted lectures" : cls)} says “{text}”.");
        if (lectures.Count == 0) reader.Clear();
        Fit();
    }

    private static Lecture? Picked(object? row) => row as Lecture ?? (row as SearchHit)?.Lecture;

    private void Picked()
    {
        if (Picked(list.SelectedItem) is not { } lecture) return;
        reading = true;
        var hit = list.SelectedItem as SearchHit;
        if (reader.Lecture?.Id != lecture.Id || query != "") _ = reader.Open(lecture, hit?.Time, query == "" ? null : query);
        Fit();
    }

    public void Open(Lecture lecture, double? at)
    {
        reading = at is not null || !Narrow || ActualWidth == 0 || IsLoaded;
        _ = reader.Open(lecture, at);
        filling = true;
        list.SelectedItem = list.Items.OfType<Lecture>().FirstOrDefault(l => l.Id == lecture.Id);
        if (list.SelectedItem is { } row) list.ScrollIntoView(row);
        filling = false;
        Fit();
    }

    private void OnListKey(object sender, KeyEventArgs e)
    {
        if (Picked(list.SelectedItem) is not { } lecture) return;
        switch (e.Key)
        {
            case Key.F2: _ = LectureMenu.Rename(shell, lecture, Close); break;
            case Key.Delete: _ = LectureMenu.Delete(shell, lecture, Close); break;
            case Key.Enter: Picked(); break;
            default: return;
        }
        e.Handled = true;
        void Close() { if (reader.Lecture?.Id == lecture.Id) reader.LetGo(); }
    }

    public bool Find() => reader.Visibility == Visibility.Visible && reader.Find();
    public bool OnKey(KeyEventArgs e)
    {
        if (reader.Visibility != Visibility.Visible) return false;
        // Space on the list plays as well, but arrows and letters stay its own.
        if (e.Key == Key.F2 && reader.Lecture is { } l && !list.IsKeyboardFocusWithin) { _ = LectureMenu.Rename(shell, l, reader.LetGo); return true; }
        if (reader.OnKey(e)) return true;
        if (Narrow && reading && (e.Key == Key.Escape || (e.Key == Key.System && e.SystemKey == Key.Left))) { reading = false; Fit(); list.Focus(); return true; }
        return false;
    }

    public void Recolour() { Fill(); reader.Recolour(); }
}

/// <summary>What can be done with a lecture, in the list's menu and the reader's. `close` lets go of its recording first.</summary>
public static class LectureMenu
{
    public static IEnumerable<object> Items(IShell shell, Lecture lecture, Action close)
    {
        yield return RecordControl.Item("Rename…", Icons.Rename, () => _ = Rename(shell, lecture, close), "F2");
        var move = new MenuItem { Header = "Move to", Icon = Ui.Icon(Icons.Move) };
        foreach (var cls in shell.S.Library.Classes)
        {
            var item = RecordControl.Item(cls, null, () => Do(shell, lecture, close, () => shell.S.Library.Move(lecture, cls), $"Moved to {cls}."));
            item.Icon = Ui.Dot(cls);
            item.IsEnabled = cls != lecture.Class;
            move.Items.Add(item);
        }
        if (move.Items.Count > 0) move.Items.Add(new Separator());
        var none = RecordControl.Item("Unsorted", null, () => Do(shell, lecture, close, () => shell.S.Library.Move(lecture, null), "Moved to the unsorted lectures."));
        none.IsEnabled = !string.IsNullOrEmpty(lecture.Class);
        move.Items.Add(none);
        yield return move;
        yield return new Separator();
        yield return RecordControl.Item("Copy transcript", Icons.Copy, () =>
        {
            if (Words(File(shell, lecture, "Transcript")) is { } text) Copy(shell, text, "Copied the transcript."); else shell.Say("Its transcript can't be read just now. Try again in a moment.", Tone.Warning);
        });
        yield return RecordControl.Item("Hand over lectures…", Icons.Export, () => shell.HandOver(lecture.Class, lecture));
        var show = new MenuItem { Header = "Show file", Icon = Ui.Icon(Icons.Folder) };
        foreach (var file in Files(shell, lecture)) show.Items.Add(file);
        yield return show;
        yield return new Separator();
        yield return RecordControl.Item("Delete…", Icons.Delete, () => _ = Delete(shell, lecture, close), "Del");
        if (shell.S.Account is { View.InUse: true } account) yield return RecordControl.Item("Delete everywhere…", Icons.Delete, () => _ = AccountSection.DeleteEverywhere(shell, account, lecture, close));
    }

    /// <summary>Each of its files, to be shown in its folder.</summary>
    public static IEnumerable<object> Files(IShell shell, Lecture lecture)
    {
        var files = shell.S.Library.FilesOf(lecture);
        if (files.Count == 0) files = [new("JSON", lecture.JsonPath)];
        foreach (var file in files)
        {
            var item = RecordControl.Item(file.Title, null, () => { if (System.IO.Directory.Exists(file.Path)) Lectern.App.Open.Folder(file.Path); else Lectern.App.Open.Reveal(file.Path); });
            item.ToolTip = file.Path;
            yield return item;
        }
    }

    public static string? File(IShell shell, Lecture lecture, string title) => shell.S.Library.FilesOf(lecture).FirstOrDefault(f => f.Title == title)?.Path;

    /// <summary>What a file says, or null when it can't be read or is empty.</summary>
    public static string? Words(string? file)
    {
        try { return file is not null && Core.Files.ReadText(file) is { Length: > 0 } text ? text : null; }
        catch (Exception e) when (Core.Files.IsBusy(e)) { return null; }
    }

    public static void Copy(IShell shell, string text, string? message)
    {
        try { Clipboard.SetText(text); if (message is not null) shell.Say(message, Tone.Good); }
        catch (System.Runtime.InteropServices.COMException) { shell.Say("Another program is using the clipboard. Try again.", Tone.Warning); }
    }

    public static async Task Rename(IShell shell, Lecture lecture, Action close)
    {
        var name = await shell.AskText("Rename lecture", "Title", lecture.Title, "Rename", t => t.Trim() == "" ? "Type a title." : null);
        if (name is not null && name != lecture.Title) Do(shell, lecture, close, () => shell.S.Library.Rename(lecture, name), null);
    }

    public static async Task Delete(IShell shell, Lecture lecture, Action close)
    {
        if (await shell.Ask("Delete this lecture?", $"“{lecture.Title}”, its recording and its notes go to the Recycle Bin. You can put them back from there.", "Delete", danger: true))
            Do(shell, lecture, close, () => shell.S.Library.Delete(lecture), "Moved to the Recycle Bin.");
    }

    /// <summary>Files of an hour's lecture move in a moment, but a slow disk must not hold up the window.</summary>
    private static async void Do(IShell shell, Lecture lecture, Action close, Action act, string? done)
    {
        close();
        try
        {
            await Task.Run(act);
            if (done is not null) shell.Say(done, Tone.Good);
        }
        catch (Exception e)
        {
            Log.Write($"window: {lecture.JsonPath}: {e}");
            shell.Say(e.Message, Tone.Bad);
        }
    }
}

/// <summary>Headings (strings), lectures and hits of a search in one list. Only the rows on screen are drawn.</summary>
public sealed class LectureList : ListBox
{
    /// <summary>Each row says its class too, unless the list has only one.</summary>
    public bool WithClass { get; set; } = true;

    public LectureList()
    {
        SetResourceReference(StyleProperty, "PlainList");
        SetValue(LectureRow.ListProperty, this);
        ItemTemplate = new DataTemplate { VisualTree = new(typeof(LectureRow)) };
    }

    public double Offset
    {
        get => Scroll?.VerticalOffset ?? 0;
        set => Scroll?.ScrollToVerticalOffset(value);
    }
    private ScrollViewer? Scroll => GetTemplateChild("Scroll") as ScrollViewer;

    private Point? pressed;
    /// <summary>The file a dragged row hands over: its transcript.</summary>
    public Func<Lecture, string?> FileOf { get; set; } = l => l.JsonPath;

    protected override void OnPreviewMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        pressed = ItemsControl.ContainerFromElement(this, (DependencyObject)e.OriginalSource) is ListBoxItem { Content: Lecture } ? e.GetPosition(this) : null;
        base.OnPreviewMouseLeftButtonDown(e);
    }

    protected override void OnPreviewMouseMove(MouseEventArgs e)
    {
        base.OnPreviewMouseMove(e);
        if (e.LeftButton != MouseButtonState.Pressed || pressed is not { } from) return;
        var by = e.GetPosition(this) - from;
        if (Math.Abs(by.X) < SystemParameters.MinimumHorizontalDragDistance * 2 && Math.Abs(by.Y) < SystemParameters.MinimumVerticalDragDistance * 2) return;
        pressed = null;
        if (SelectedItem is not Lecture lecture || FileOf(lecture) is not { } file || !System.IO.File.Exists(file)) return;
        // Copy only, or File Explorer would move the lecture away. The mark tells Lectern's own window to ignore it.
        var data = new DataObject(DataFormats.FileDrop, new[] { file });
        data.SetData("LecternOwn", true);
        DragDrop.DoDragDrop(this, data, DragDropEffects.Copy);
    }

    protected override void PrepareContainerForItemOverride(DependencyObject element, object item)
    {
        base.PrepareContainerForItemOverride(element, item);
        var box = (ListBoxItem)element;
        var head = item is string;
        (box.IsEnabled, box.Focusable) = (!head, !head);
        box.Padding = head ? new(12, 12, 8, 2) : item is SearchHit ? new(28, 5, 8, 5) : new(12, 8, 10, 8);
        AutomationProperties.SetName(box, item switch
        {
            Lecture l => string.Join(", ", new[] { l.Title, l.Class ?? "Unsorted", Format.When(l.StartedAt), Format.Length(l.Duration), l.Second ? "Second recording" : "", l.State == LectureState.Final ? "" : l.State.ToString() }.Where(p => p != "")),
            SearchHit h => $"{h.Snippet}, {Format.SpokenTime(h.Time ?? 0)}",
            _ => item.ToString() ?? "",
        });
    }
}

public sealed class LectureRow : ContentControl
{
    public static readonly DependencyProperty ListProperty = DependencyProperty.RegisterAttached("List", typeof(LectureList), typeof(LectureRow),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.Inherits, (d, _) => (d as LectureRow)?.Build()));

    public LectureRow()
    {
        Focusable = false;
        DataContextChanged += (_, _) => Build();
    }

    private void Build()
    {
        switch (DataContext)
        {
            case string head: Content = Ui.Text(head, "Quiet"); break;
            case SearchHit hit:
                var found = Ui.Text(hit.Snippet, "Quiet");
                (found.LineHeight, found.MaxHeight, found.TextTrimming, found.ToolTip) = (17, 34, TextTrimming.CharacterEllipsis, hit.Snippet);
                var line = new Grid { ColumnDefinitions = { new() { Width = new(50) }, new() } };
                line.Children.Add(Ui.Text(Format.Time(hit.Time ?? 0), "Quiet", "AccentTextFillColorPrimaryBrush"));
                line.Children.Add(found.At(1));
                Content = line;
                break;
            case Lecture lecture:
                var grid = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto } }, RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } } };
                var title = Ui.Text(lecture.Title);
                title.ClearValue(TextBlock.ForegroundProperty);
                (title.LineHeight, title.MaxHeight, title.TextTrimming, title.ToolTip) = (20, 40, TextTrimming.CharacterEllipsis, lecture.Title);
                grid.Children.Add(title);
                if (lecture.State != LectureState.Final)
                {
                    var badge = Badge(lecture.State).With(new(8, 0, 0, 0));
                    badge.VerticalAlignment = VerticalAlignment.Top;
                    grid.Children.Add(badge.At(1));
                }
                var with = ((LectureList?)GetValue(ListProperty))?.WithClass != false;
                var about = Ui.Text(Format.Join(with ? lecture.Class ?? "Unsorted" : null, Format.RowTime(lecture.StartedAt), Format.Length(lecture.Duration)), "Quiet");
                var under = Ui.Across(8, Ui.Dot(lecture.Class, 8), about).With(new(0, 2, 0, 0)).At(0, 1);
                Grid.SetColumnSpan(under, 2);
                grid.Children.Add(under);
                if (lecture.Second) grid.Children.Add(Ui.Text("Second recording", "Quiet").At(0, 2));
                Content = grid;
                break;
            default: Content = null; break;
        }
    }

    public static Border Badge(LectureState state)
    {
        var (text, back, front) = state switch
        {
            LectureState.Draft => ("Draft", "SystemFillColorCautionBackgroundBrush", "SystemFillColorCautionBrush"),
            LectureState.Failed => ("Failed", "SystemFillColorCriticalBackgroundBrush", "SystemFillColorCriticalBrush"),
            _ => ("Final", "SystemFillColorSuccessBackgroundBrush", "SystemFillColorSuccessBrush"),
        };
        var badge = new Border { Child = Ui.Text(text, "Quiet", front) };
        badge.SetResourceReference(StyleProperty, "Badge");
        badge.SetResourceReference(Border.BackgroundProperty, back);
        return badge;
    }
}
