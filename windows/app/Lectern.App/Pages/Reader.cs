// The open lecture: its title and what can be done with it, the player with the whole lecture on one line, the
// transcript or the study notes, and beside them the chapters, marks and questions to jump to.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class Reader : Grid, IReaderState
{
    /// <summary>A test puts a silent one here.</summary>
    public static Func<IPlayer> NewPlayer { get; set; } = () => new Player();
    /// <summary>Whether a recording can be played: a test's has no file.</summary>
    public static Func<string, bool> Exists { get; set; } = File.Exists;
    private static readonly double[] speeds = [0.75, 1, 1.25, 1.5, 1.75, 2];

    private readonly IShell shell;
    private readonly TextBlock title = Ui.Text("", "LargeTitle"), about = Ui.Text("", "Quiet"), clock = Ui.Text("00:00", "Quiet"), length = Ui.Text("", "Quiet"), noSound = Ui.Text("", "Quiet"), more = Ui.Text("", "Quiet");
    private readonly StackPanel line = new() { Orientation = Orientation.Horizontal };
    private readonly Grid bar = new();
    private readonly Timeline timeline = new();
    private readonly Button play, speed, contentsButton, copy;
    private readonly ListBox list = new() { SelectionMode = SelectionMode.Extended };
    private readonly ListBox contents = new();
    private readonly Border side = new();
    private readonly ContentControl notes = new() { Focusable = false, Visibility = Visibility.Collapsed };
    private readonly StackPanel tabs = new() { Orientation = Orientation.Horizontal, Visibility = Visibility.Collapsed };
    private readonly RadioButton transcriptTab, notesTab;
    private readonly Border findBar = new() { Visibility = Visibility.Collapsed };
    private readonly TextBox findBox = new() { MinWidth = 120, MaxWidth = 280 };
    private readonly TextBlock findCount = Ui.Text("", "Quiet");
    private readonly DispatcherTimer tick = new(DispatcherPriority.Render) { Interval = TimeSpan.FromMilliseconds(50) };
    private readonly Popup popup = new() { StaysOpen = false, Placement = PlacementMode.Bottom, AllowsTransparency = true };
    private IPlayer? player;
    private int turn;
    private (int Row, int Word) said = (-1, -1);
    private IReadOnlyList<(int Row, int At, int Length)> found = [];
    private int current = -1;
    /// <summary>The list goes along with the voice until someone scrolls away from it.</summary>
    private bool follow = true;

    public Lecture? Lecture { get; private set; }
    public ReaderText? Text { get; private set; }
    public IPlayer? Player => player;
    /// <summary>In a narrow window the reader covers the list, and this goes back to it.</summary>
    public Button Back { get; }
    public event Action? BackAsked;

    public Reader(IShell shell)
    {
        this.shell = shell;
        ColumnDefinitions.Add(new());
        ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        RowDefinitions.Add(new() { Height = GridLength.Auto });
        RowDefinitions.Add(new() { Height = GridLength.Auto });
        RowDefinitions.Add(new() { Height = GridLength.Auto });
        RowDefinitions.Add(new());
        RowDefinitions.Add(new() { Height = GridLength.Auto });

        Back = Ui.IconButton(Icons.Back, "Back to the list", () => BackAsked?.Invoke());
        Back.VerticalAlignment = VerticalAlignment.Top;
        title.FontSize = 22;
        var head = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new() }, Margin = new(24, 8, 16, 0) };
        head.Children.Add(Back.With(new(-10, 0, 6, 0)));
        var names = new StackPanel { Children = { title } };
        line.Margin = new(0, 6, 0, 0);
        about.VerticalAlignment = VerticalAlignment.Center;
        head.Children.Add(names.At(1));
        names.Children.Add(line);
        more.Margin = new(0, 4, 0, 0);
        (more.MaxHeight, more.TextTrimming, more.Visibility) = (36, TextTrimming.CharacterEllipsis, Visibility.Collapsed);
        names.Children.Add(more);

        var tools = new WrapPanel { Margin = new(-8, 6, 0, 0) };
        transcriptTab = Tab("Transcript", true);
        notesTab = Tab("Notes", false);
        tabs.Children.Add(transcriptTab);
        tabs.Children.Add(notesTab);
        tabs.Margin = new(0, 0, 12, 0);
        tools.Children.Add(tabs);
        tools.Children.Add(Ui.IconButton(Icons.Search, "Find in this lecture (Ctrl+F)", () => Find()));
        tools.Children.Add(Ui.IconButton(Icons.Edit, "Correct paragraph (Ctrl+Shift+E)", CorrectParagraph));
        BuildSlides(tools);
        tools.Children.Add(copy = Ui.IconButton(Icons.Copy, "Copy transcript (Ctrl+Shift+C)", CopyAll));
        tools.Children.Add(Ui.IconButton(Icons.Share, "Share", ShareShown));
        var show = Ui.IconButton(Icons.Folder, "Show file", () => { });
        show.Click += (_, _) => { if (Lecture is { } l) RecordControl.Menu(show, LectureMenu.Files(shell, l)); };
        tools.Children.Add(show);
        var menuButton = Ui.IconButton(Icons.More, "More", () => { });
        menuButton.Click += (_, _) => { if (Lecture is { } l) RecordControl.Menu(menuButton, LectureMenu.Items(shell, l, LetGo)); };
        tools.Children.Add(menuButton);
        contentsButton = Ui.IconButton(Icons.Contents, "Contents (Ctrl+Shift+O)", ToggleContents);
        tools.Children.Add(contentsButton);
        names.Children.Add(tools);
        Children.Add(head);

        play = Ui.IconButton(Icons.Play, "Play (Space)", Toggle);
        (play.Width, play.Height) = (40, 40);
        play.SetResourceReference(Control.ForegroundProperty, "AccentTextFillColorPrimaryBrush");
        play.FontSize = 20;
        Button Skip(string text, string name, double by)
        {
            var button = Ui.IconButton("", name, () => Seek(Now + by));
            button.Content = new TextBlock { Text = text, FontSize = 13, FontFamily = (FontFamily)Application.Current.FindResource("TextFont") };
            button.Width = 42;
            return button;
        }
        speed = Ui.Button("1×", () => { }, "SubtleButton").Named("Speed, 1×");
        speed.ToolTip = "Speed";
        speed.Click += (_, _) => RecordControl.Menu(speed, [.. speeds.Select(s =>
        {
            var item = RecordControl.Item($"{s:0.##}×", null, () => SetSpeed(s));
            item.IsChecked = s == shell.State.Speed;
            return item;
        }), .. Softening()]);
        bar.Margin = new(16, 6, 16, 8);
        bar.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(new());
        bar.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        foreach (var t in new[] { clock, length }) { t.VerticalAlignment = VerticalAlignment.Center; t.TextWrapping = TextWrapping.NoWrap; System.Windows.Documents.Typography.SetNumeralAlignment(t, FontNumeralAlignment.Tabular); }
        clock.MinWidth = 44;
        clock.TextAlignment = TextAlignment.Right;
        bar.Children.Add(Ui.Across(2, Skip("−15", "Back 15 seconds (Ctrl+Left)", -15), play, Skip("+15", "Forward 15 seconds (Ctrl+Right)", 15), clock));
        timeline.VerticalAlignment = VerticalAlignment.Center;
        bar.Children.Add(timeline.With(new(10, 0, 10, 0)).At(1));
        bar.Children.Add(Ui.Across(4, length, speed).At(2));
        noSound.Margin = new(24, 8, 24, 12);
        noSound.Visibility = Visibility.Collapsed;
        SetRow(bar, 1); SetRow(noSound, 1);
        Children.Add(bar);
        Children.Add(noSound);
        timeline.Seek += Seek;
        BuildFindBar();

        list.SetResourceReference(StyleProperty, "PlainList");
        list.ItemContainerStyle = (Style)Application.Current.FindResource("ReaderItem");
        list.SetValue(ReaderRowView.ReaderProperty, this);
        list.ItemTemplate = new DataTemplate { VisualTree = new(typeof(ReaderRowView)) };
        list.Padding = new(12, 6, 12, 0);
        VirtualizingPanel.SetCacheLength(list, new(1));
        VirtualizingPanel.SetCacheLengthUnit(list, VirtualizationCacheLengthUnit.Page);
        list.Named("Transcript");
        list.PreviewMouseWheel += (_, _) => follow = false;
        list.AddHandler(ScrollBar.ScrollEvent, new ScrollEventHandler((_, _) => follow = false));
        list.KeyDown += OnListKey;
        var menu = new ContextMenu();
        list.ContextMenuOpening += (_, e) =>
        {
            // With the menu key there is no pointer to go by.
            clicked = e.CursorLeft < 0 ? -1 : WordUnderPointer();
            FillMenu(menu);
            if (menu.Items.Count == 0) e.Handled = true;
        };
        list.ContextMenu = menu;
        list.CommandBindings.Add(new(ApplicationCommands.Copy, (_, _) => CopyPicked()));
        var under = new Grid { Children = { list, notes } };
        var edge = Ui.Line();
        edge.VerticalAlignment = VerticalAlignment.Top;
        SetRow(under, 3); SetRow(edge, 3);
        Children.Add(under);
        Children.Add(edge);

        contents.SetResourceReference(StyleProperty, "PlainList");
        contents.Padding = new(8, 8, 8, 0);
        contents.Named("Contents");
        contents.SelectionChanged += (_, _) => Jump();
        contents.PreviewMouseLeftButtonUp += (_, _) => { if (contents.SelectedItem is not null) Jump(); };
        side.BorderThickness = new(1, 0, 0, 0);
        side.SetResourceReference(Border.BorderBrushProperty, "DividerStrokeColorDefaultBrush");
        side.Width = 220;
        SetColumn(side, 1);
        SetRowSpan(side, 5);
        Children.Add(side);
        SetRow(foot, 4);
        Children.Add(foot);
        Children.Add(deckDrop);
        var floating = new Border { Width = 300, MaxHeight = 420, CornerRadius = new(8), BorderThickness = new(1), Margin = new(8) };
        floating.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        floating.SetResourceReference(Border.BorderBrushProperty, "SurfaceStrokeColorDefaultBrush");
        popup.Child = floating;
        popup.PlacementTarget = contentsButton;
        popup.Closed += (_, _) => PlaceContents();

        SizeChanged += (_, _) => PlaceContents();
        tick.Tick += (_, _) => Follow();
        Loaded += (_, _) => { if (player is { Playing: true }) tick.Start(); };
        Unloaded += (_, _) => popup.IsOpen = false;   // it plays on while another page is up
    }

    private RadioButton Tab(string name, bool on)
    {
        var tab = new RadioButton { Content = name, IsChecked = on, GroupName = "reader", Margin = new(0, 0, 4, 0) };
        tab.SetResourceReference(StyleProperty, "TabButton");
        tab.Checked += (_, _) => ShowTab();
        return tab;
    }

    private void ShowTab()
    {
        if (notesTab is null || list is null) return;
        var on = notesTab.IsChecked == true && Text?.Transcript.NotesMarkdown is not null;
        list.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        notes.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        var what = on ? "Copy notes (Ctrl+Shift+C)" : "Copy transcript (Ctrl+Shift+C)";
        copy.ToolTip = what;
        AutomationProperties.SetName(copy, what);
        if (on && notes.Content is null && Text?.Transcript.NotesMarkdown is { } markdown)
        {
            var page = Markdown.Build(markdown);
            page.MaxWidth = 720;
            page.Margin = new(24, 12, 24, 24);
            notes.Content = new ScrollViewer { Content = page, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        }
    }

    // MARK: a lecture

    /// <summary>`at`: go to this moment. `find`: what was searched for, marked in the text.</summary>
    public async Task Open(Lecture lecture, double? at = null, string? find = null)
    {
        var again = Lecture?.Id == lecture.Id;
        if (again && editor is not null && at is null && find is null)
        {
            // Written again while somebody types: the page waits until that is saved or cancelled.
            Lecture = lecture;
            Head(lecture);
            waiting = true;
            return;
        }
        LeaveEditor();
        waiting = false;
        if (!again) { foot.Content = null; undo.Clear(); redo.Clear(); }
        var mine = ++turn;
        var (place, was) = (again ? Now : 0, player is { Playing: true } && again);
        if (!again) { LetGo(); ShowFind(false); transcriptTab.IsChecked = true; }
        Lecture = lecture;
        Head(lecture);
        ReaderText text;
        try { text = await Task.Run(() => new ReaderText(shell.S.Library.Open(lecture))); }
        catch (Exception e)
        {
            if (mine != turn) return;
            Text = null;
            list.ItemsSource = null;
            notices.Children.Clear();
            Sound(null);
            noSound.Visibility = Visibility.Visible;
            noSound.Text = e is InvalidOperationException or IOException ? e.Message : "This lecture can't be read just now. Try again in a moment.";
            Log.Write($"window: {e}");
            return;
        }
        if (mine != turn) return;
        var top = again ? Top() : null;
        Text = text;
        settling?.Invoke(text);
        Head(lecture);
        FillNotices(text.Transcript);
        said = (-1, -1);
        found = [];
        notes.Content = null;
        tabs.Visibility = text.Transcript.NotesMarkdown is null ? Visibility.Collapsed : Visibility.Visible;
        if (text.Transcript.NotesMarkdown is null) transcriptTab.IsChecked = true;
        list.ItemsSource = text.Rows;
        ShowTab();
        FillContents();
        var t = text.Transcript;
        var seconds = lecture.Duration.TotalSeconds > 0 ? lecture.Duration.TotalSeconds : text.Rows.Count > 0 ? text.Rows.Max(r => r.End) : 0;
        length.Text = Format.Time(seconds);
        timeline.Set(seconds, [.. t.Chapters.Select(c => c.Time)], [.. t.Chapters.Select(c => c.Label)], [.. text.Questions.Select(q => (q.Start, q.End))],
            [.. t.Marks.Select(m => (m.Time, Marks.Of(m.Label).Title, Marks.Of(m.Label).Brush))]);
        if (!again || player is null || audio != lecture.AudioPath) Sound(lecture.AudioPath);
        if (find is not null)
        {
            if (at is { } found) GoTo(found, play: false, scroll: false);
            FindTerms(ReaderText.Terms(find), at);
        }
        else if (at is { } time) GoTo(time, play: false);
        else if (again) { GoTo(place, play: was, scroll: false); if (top is not null) Scroll(text.RowAt(top.Time)); }
        else { timeline.Time = 0; clock.Text = Format.Time(0); if (text.Rows.Count > 0) list.ScrollIntoView(text.Rows[0]); }
        Again();
    }

    private void Head(Lecture lecture)
    {
        title.Text = lecture.Title;
        line.Children.Clear();
        about.Text = Format.Join(lecture.Class ?? "Unsorted", Format.When(lecture.StartedAt), Format.Length(lecture.Duration));
        line.Children.Add(Ui.Dot(lecture.Class));
        line.Children.Add(about.With(new(8, 0, 10, 0)));
        line.Children.Add(LectureRow.Badge(lecture.State));
        var decks = Text?.Transcript is { } t && t.Lecture.Id == lecture.Id && t.Decks.Count > 0 ? "Slides: " + string.Join(", ", t.Decks) : null;
        more.Text = Format.Join(lecture.Second ? "Second recording" : lecture.Quality is { } q ? $"Audio {q}" : lecture.Imported ? "Imported text" : null, decks);
        more.ToolTip = more.Text;
        more.Visibility = more.Text == "" ? Visibility.Collapsed : Visibility.Visible;
        var badge = (Border)line.Children[2];
        badge.ToolTip = lecture.State switch
        {
            LectureState.Draft => "The quick version. The accurate pass replaces it when it runs.",
            LectureState.Failed => "The accurate pass did not finish. This is what there is.",
            _ => "The accurate pass wrote this, so it will not change.",
        };
    }

    /// <summary>The first row on screen, to be there again when the draft becomes the final text.</summary>
    private ReaderRow? Top()
    {
        if (Text is null) return null;
        foreach (var row in Text.Rows)
            if (list.ItemContainerGenerator.ContainerFromItem(row) is ListBoxItem { IsVisible: true } item && item.TranslatePoint(new(0, item.ActualHeight), list).Y > 8) return row;
        return null;
    }

    public void Clear() { LeaveEditor(); turn++; LetGo(); (Lecture, Text) = (null, null); list.ItemsSource = null; foot.Content = null; notices.Children.Clear(); undo.Clear(); redo.Clear(); }

    /// <summary>Its colours are made again.</summary>
    public void Recolour()
    {
        if (Lecture is null) return;
        Head(Lecture);
        foreach (var view in Views()) view.Build();
    }

    // MARK: sound

    /// <summary>Windows moves and deletes no file that is being played.</summary>
    public void LetGo()
    {
        tick.Stop();
        player?.Dispose();
        player = null;
        ShowPlaying();
    }

    private void Sound(string? file)
    {
        LetGo();
        var there = file is not null && Exists(file);
        bar.Visibility = there ? Visibility.Visible : Visibility.Collapsed;
        noSound.Visibility = there ? Visibility.Collapsed : Visibility.Visible;
        if (!there) { noSound.Text = file is null ? "There is no recording of this lecture to play." : "Its recording is not on this PC, so there is nothing to play."; return; }
        audio = file;
    }

    private string? audio;
    private bool Ready()
    {
        if (player is not null) return true;
        if (bar.Visibility != Visibility.Visible || audio is null) return false;
        var one = player = NewPlayer();
        one.Changed += () => { if (one == player) ShowPlaying(); };
        one.Failed += why =>
        {
            if (one != player) return;
            LetGo();
            shell.Say(why, Tone.Bad);
        };
        var place = timeline.Time;   // loading says that something changed, and the timeline then goes to the start
        one.Load(ToPlay(audio));
        one.Rate = shell.State.Speed;
        one.Position = place;
        return true;
    }

    private double Now => player?.Position ?? timeline.Time;

    public void Toggle()
    {
        if (player is { Playing: true }) { player.Pause(); return; }
        if (!Ready()) return;
        follow = true;
        player!.Play();
    }

    /// <summary>A click on a word: play it.</summary>
    public void Hear(double time) => GoTo(time, play: true, scroll: false);

    public void Seek(double time)
    {
        follow = true;
        GoTo(Math.Clamp(time, 0, Math.Max(0, Lecture?.Duration.TotalSeconds ?? time)), play: player is { Playing: true });
    }

    private void GoTo(double time, bool play, bool scroll = true)
    {
        timeline.Time = time;
        clock.Text = Format.Time(time);
        if (player is not null) player.Position = time;
        if (play && Ready()) { player!.Position = time; player.Play(); follow = true; }
        Light(time);
        if (scroll && Text is { Rows.Count: > 0 } text) Scroll(text.RowAt(time));
    }

    private void SetSpeed(double to)
    {
        shell.State.Speed = to;
        shell.State.Save();
        if (player is not null) player.Rate = to;
        ShowSpeed();
    }
    private void ShowSpeed()
    {
        speed.Content = $"{shell.State.Speed:0.##}×";
        AutomationProperties.SetName(speed, $"Speed, {speed.Content}");
    }

    private void ShowPlaying()
    {
        var on = player is { Playing: true };
        play.Content = on ? Icons.Pause : Icons.Play;
        play.ToolTip = on ? "Pause (Space)" : "Play (Space)";
        AutomationProperties.SetName(play, on ? "Pause" : "Play");
        ShowSpeed();
        if (on) tick.Start(); else tick.Stop();
        Follow();
    }

    private void Follow()
    {
        if (player is null || !IsLoaded) return;
        var now = player.Position;
        if (!timeline.IsMouseCaptured) timeline.Time = now;
        if (Format.Time(now) is var text && text != clock.Text) clock.Text = text;
        var before = said.Row;
        Light(now);
        if (player.Playing && follow && said.Row >= 0 && said.Row != before) Scroll(said.Row);
    }

    private void Light(double time)
    {
        if (Text is null) return;
        var now = Text.At(time);
        if (now == said) return;
        var before = said;
        said = now;
        View(before.Row)?.Redraw();
        if (now.Row != before.Row) View(now.Row)?.Redraw();
    }

    // MARK: rows

    public double TextSize => shell.State.TextSize;
    public int SaidIn(ReaderRow row) => said.Row >= 0 && Text is { } t && said.Row < t.Rows.Count && ReferenceEquals(t.Rows[said.Row], row) && (player is not null || timeline.Time > 0) ? said.Word : -1;
    public IEnumerable<(int At, int Length, bool Current)> FoundIn(ReaderRow row)
    {
        for (var i = 0; i < found.Count; i++) if (ReferenceEquals(Text!.Rows[found[i].Row], row)) yield return (found[i].At, found[i].Length, i == current);
    }

    private ReaderRowView? View(int row) => row < 0 || list.ItemContainerGenerator.ContainerFromIndex(row) is not ListBoxItem item ? null : Find<ReaderRowView>(item);
    private IEnumerable<ReaderRowView> Views()
    {
        for (var i = 0; i < list.Items.Count; i++) if (View(i) is { } view) yield return view;
    }
    private static T? Find<T>(DependencyObject top) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(top); i++)
        {
            var child = VisualTreeHelper.GetChild(top, i);
            if (child is T t || (t = Find<T>(child)!) is not null) return t;
        }
        return null;
    }

    /// <summary>Into view, a third from the top unless it is already well in sight.</summary>
    private void Scroll(int row)
    {
        if (Text is null || row < 0 || row >= Text.Rows.Count) return;
        var item = Text.Rows[row];
        if (Find<ScrollViewer>(list) is not { } scroll) { list.ScrollIntoView(item); return; }
        for (var tries = 0; tries < 3; tries++)
        {
            if (list.ItemContainerGenerator.ContainerFromIndex(row) is not ListBoxItem box || !box.IsArrangeValid)
            {
                list.ScrollIntoView(item);
                list.UpdateLayout();
                continue;
            }
            var y = box.TranslatePoint(new(0, 0), scroll).Y;
            if (tries == 0 && y >= 0 && y + Math.Min(box.ActualHeight, 80) <= scroll.ViewportHeight) return;
            // Rows above that were never drawn have a guessed height, so the second look puts it right.
            scroll.ScrollToVerticalOffset(scroll.VerticalOffset + y - scroll.ViewportHeight / 3);
            list.UpdateLayout();
        }
    }

    public void Resize(double by)
    {
        shell.State.TextSize = by == 0 ? 15 : Math.Clamp(shell.State.TextSize + by, 12, 28);
        shell.State.Save();
        var top = Top();
        foreach (var view in Views()) view.Build();
        if (top is not null) list.ScrollIntoView(top);
    }

    private void OnListKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && list.SelectedItem is ReaderRow row) { Hear(row.Time); e.Handled = true; }
    }

    /// <summary>Keys that work wherever the focus is on this page.</summary>
    public bool OnKey(KeyEventArgs e)
    {
        if (Lecture is null) return false;
        var typing = Keyboard.FocusedElement is TextBoxBase;
        var ctrl = Keyboard.Modifiers == ModifierKeys.Control;
        var both = Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift);
        if (editor?.IsKeyboardFocusWithin == true && e.Key is Key.Escape or Key.Enter) return false;   // its own
        switch (e.Key)
        {
            case Key.Space when !typing && Keyboard.Modifiers == ModifierKeys.None && Keyboard.FocusedElement is not (ButtonBase or ComboBox): Toggle(); return true;
            case Key.Left when ctrl && !typing: Seek(Now - 15); return true;
            case Key.Right when ctrl && !typing: Seek(Now + 15); return true;
            case Key.Down when ctrl && !typing: StepMark(1); return true;
            case Key.Up when ctrl && !typing: StepMark(-1); return true;
            case Key.E when both: CorrectParagraph(); return true;
            case Key.C when both: CopyAll(); return true;
            case Key.O when both: ToggleContents(); return true;
            case Key.Z when ctrl && !typing: _ = Step(undo, Way.Undo); return true;
            case Key.Y when ctrl && !typing: _ = Step(redo, Way.Redo); return true;
            case Key.OemPlus or Key.Add when ctrl: Resize(1); return true;
            case Key.OemMinus or Key.Subtract when ctrl: Resize(-1); return true;
            case Key.D0 or Key.NumPad0 when ctrl: Resize(0); return true;
            case Key.F3: Step(Keyboard.Modifiers == ModifierKeys.Shift ? -1 : 1); return true;
            case Key.Escape when findBar.Visibility == Visibility.Visible: ShowFind(false); return true;
            default: return false;
        }
    }

    private bool ShowsNotes => notes.Visibility == Visibility.Visible;

    /// <summary>The Markdown file behind what is shown: the notes while they are open, else the transcript.</summary>
    private string? ShownFile() => Lecture is { } l ? LectureMenu.File(shell, l, ShowsNotes ? "Notes" : "Transcript") : null;

    /// <summary>As the file has it. What is on the page only where there is no file.</summary>
    private void CopyAll()
    {
        if (Text is null) return;
        Put(LectureMenu.Words(ShownFile()) ?? (ShowsNotes ? Text.Transcript.NotesMarkdown! : ReaderText.Copy(Text.Rows)), ShowsNotes ? "Copied the notes." : "Copied the transcript.");
    }

    private void ShareShown()
    {
        if (Lecture is not { } l || Window.GetWindow(this) is not { } window) return;
        if (ShownFile() is { } file) Share.Files(window, [file], l.Title); else shell.Say("There is no file of this lecture to share.", Tone.Warning);
    }

    private void CopyPicked()
    {
        var rows = list.SelectedItems.Cast<ReaderRow>().OrderBy(r => r.Time).ToList();
        if (rows.Count > 0) Put(ReaderText.Copy(rows), null);
    }

    private void Put(string text, string? message) => LectureMenu.Copy(shell, text, message);

    // MARK: find in this lecture

    private void BuildFindBar()
    {
        findBox.Named("Find in this lecture");
        findBox.TextChanged += (_, _) => { if (findBox.IsKeyboardFocusWithin) FindTerms(findBox.Text.Trim() is { Length: > 0 } t ? [t] : [], timeline.Time, typed: true); };
        findBox.KeyDown += (_, e) => { if (e.Key == Key.Enter) { Step(Keyboard.Modifiers == ModifierKeys.Shift ? -1 : 1); e.Handled = true; } };
        findCount.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetLiveSetting(findCount, AutomationLiveSetting.Polite);
        var row = Ui.Across(8, findBox, findCount, Ui.IconButton(Icons.Up, "Previous (Shift+F3)", () => Step(-1)), Ui.IconButton(Icons.Down, "Next (F3)", () => Step(1)), Ui.IconButton(Icons.Close, "Close", () => ShowFind(false)));
        findBar.Child = row;
        findBar.Padding = new(24, 0, 16, 8);
        var over = new StackPanel { Children = { findBar, notices } };
        SetRow(over, 2);
        Children.Add(over);
    }

    public bool Find()
    {
        if (Text is null) return false;
        transcriptTab.IsChecked = true;
        ShowFind(true);
        findBox.Focus();
        findBox.SelectAll();
        return true;
    }

    private void ShowFind(bool on)
    {
        findBar.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        if (on) return;
        FindTerms([], null);
        findBox.Text = "";
    }

    private void FindTerms(IReadOnlyList<string> terms, double? near, bool typed = false)
    {
        found = Text is null || terms.Count == 0 ? [] : Text.Find(terms);
        current = found.Count == 0 ? -1 : 0;
        if (near is { } time && found.Count > 0)
        {
            double When((int Row, int At, int Length) m) => Text!.Rows[m.Row].Words.LastOrDefault(w => w.At <= m.At).Start;
            current = Enumerable.Range(0, found.Count).FirstOrDefault(i => When(found[i]) >= time - 0.3, 0);
        }
        if (!typed && terms.Count > 0) { findBox.Text = string.Join(" ", terms); ShowFind(true); }
        ShowFound(terms.Count > 0);
    }

    private void Step(int by)
    {
        if (found.Count == 0) return;
        current = (current + by + found.Count) % found.Count;
        ShowFound(true);
    }

    private void ShowFound(bool asked)
    {
        findCount.Text = !asked ? "" : found.Count == 0 ? "No matches" : $"{current + 1} of {found.Count}";
        foreach (var view in Views()) view.Redraw();
        if (current >= 0) { follow = false; Scroll(found[current].Row); }
    }

    // MARK: contents

    private sealed record Entry(double Time, string Text, string? Brush) { public override string ToString() => $"{Text}, {Format.SpokenTime(Time)}"; }

    private void FillContents()
    {
        contents.Items.Clear();
        if (Text is null) return;
        void Group(string name, IEnumerable<Entry> entries, int lines)
        {
            var all = entries.ToList();
            if (all.Count == 0) return;
            contents.Items.Add(new ListBoxItem { Content = Ui.Text(name, "Quiet"), IsEnabled = false, Focusable = false, Padding = new(12, contents.Items.Count == 0 ? 4 : 16, 8, 2) });
            foreach (var one in all)
            {
                var row = new Grid { ColumnDefinitions = { new() { Width = new(52) }, new() } };
                var time = Ui.Text(Format.Time(one.Time), "Quiet");
                time.Margin = new(0, 1, 0, 0);
                row.Children.Add(time);
                var words = Ui.Text(one.Text, "Body", one.Brush).At(1);
                (words.FontSize, words.LineHeight, words.MaxHeight, words.TextTrimming) = (13, 18, 18 * lines, TextTrimming.CharacterEllipsis);
                row.Children.Add(words);
                contents.Items.Add(new ListBoxItem { Content = row, Tag = one, ToolTip = one.Text, Padding = new(12, 5, 8, 5) }.Named(one.ToString()));
            }
        }
        var t = Text.Transcript;
        Group("Chapters", t.Chapters.Select(c => new Entry(c.Time, c.Label, null)), 3);
        Group("Your marks", t.Marks.Select(m => new Entry(m.Time, Marks.Of(m.Label).Title, Marks.Of(m.Label).Brush)), 1);
        Group("Questions", Text.Questions.Select(q => new Entry(q.Start, q.Text, null)), 2);
        PlaceContents();
    }

    private void Jump()
    {
        if (contents.SelectedItem is not ListBoxItem { Tag: Entry to }) return;
        contents.SelectedItem = null;   // so that the same one can be picked again
        popup.IsOpen = false;
        transcriptTab.IsChecked = true;
        Seek(to.Time);
    }

    private bool Wide => ActualWidth >= 680;

    private void ToggleContents()
    {
        if (Wide)
        {
            shell.State.ContentsClosed = !shell.State.ContentsClosed;
            shell.State.Save();
            PlaceContents();
            return;
        }
        side.Child = null;
        ((Border)popup.Child).Child = contents;
        popup.IsOpen = true;
    }

    /// <summary>Beside the transcript when there is room, in a small window under its button otherwise.</summary>
    private void PlaceContents()
    {
        var any = contents.Items.Count > 0;
        contentsButton.Visibility = any ? Visibility.Visible : Visibility.Collapsed;
        if (popup.IsOpen && !Wide) return;
        popup.IsOpen = false;
        var beside = any && Wide && !shell.State.ContentsClosed;
        ((Border)popup.Child).Child = null;
        side.Child = beside ? contents : null;
        side.Visibility = beside ? Visibility.Visible : Visibility.Collapsed;
    }
}
