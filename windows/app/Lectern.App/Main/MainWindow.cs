// The window: navigation at the left, search and Record above every page, messages and questions over it, and files
// dropped anywhere.
using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Lectern.App.Pages;
using Lectern.App.Parts;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.App.Main;

public sealed partial class MainWindow : Window, IShell
{
    public Services S { get; }
    public Lectern.App.WindowState State { get; }
    public ClassLists Words { get; }

    private readonly Grid root = new(), body = new();
    private readonly NavigationPane navigation;
    private readonly ContentControl host = new() { Focusable = false };
    private readonly TextBlock title = Ui.Text("", "PageTitle"), subtitle = Ui.Text("", "Quiet");
    private readonly SearchBox search = new();
    private readonly RecordControl record;
    private readonly StackPanel messages = new() { VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Center, Margin = new(16), MaxWidth = 640 };
    private readonly Notice folder = new() { Visibility = Visibility.Collapsed, Margin = new(24, 0, 24, 12) };
    private readonly DialogHost dialogs = new();
    private readonly Border drop;
    private readonly DispatcherTimer tick = new() { Interval = TimeSpan.FromSeconds(20) };
    private readonly Dictionary<PageKey, FrameworkElement> pages = [];
    private SetupPage? setup;
    public PageKey Current { get; private set; } = PageKey.Today;
    /// <summary>The app ends: closing the window no longer means hiding it.</summary>
    public bool Ending { get; set; }

    public MainWindow(Services services, Lectern.App.WindowState? state = null)
    {
        S = services;
        State = state ?? Lectern.App.WindowState.Load(services.Paths.Support);
        ClassColours.State = State;
        foreach (var cls in S.Library.Classes) ClassColours.Index(cls);   // in list order, whatever page opens first
        Words = new(services.Paths);
        Title = "Lectern";
        FontFamily = (FontFamily)FindResource("TextFont");
        FontSize = 14;
        UseLayoutRounding = true;
        (MinWidth, MinHeight) = (520, 440);
        AppIcon.Follow(this, services);
        Place();

        navigation = new(this);
        record = new(this);
        root.SetResourceReference(Panel.BackgroundProperty, "WindowBackBrush");
        root.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        root.ColumnDefinitions.Add(new());
        root.Children.Add(navigation);

        var header = new Grid { Margin = new(24, 12, 16, 12), ColumnDefinitions = { new() { MinWidth = 90 }, new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } } };
        title.TextTrimming = subtitle.TextTrimming = TextTrimming.CharacterEllipsis;
        subtitle.TextWrapping = TextWrapping.NoWrap;
        header.Children.Add(new StackPanel { Children = { title, subtitle }, VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 12, 0) });
        header.Children.Add(search.At(1));
        header.Children.Add(record.With(new(12, 0, 0, 0)).At(2));
        body.RowDefinitions.Add(new() { Height = GridLength.Auto });
        body.RowDefinitions.Add(new() { Height = GridLength.Auto });
        body.RowDefinitions.Add(new());
        body.Children.Add(header);
        body.Children.Add(folder.At(0, 1));
        body.Children.Add(host.At(0, 2));
        var pane = new Border { Child = body, CornerRadius = new(8, 0, 0, 0), BorderThickness = new(1, 1, 0, 0) };
        pane.SetResourceReference(Border.BackgroundProperty, "PaneBrush");
        pane.SetResourceReference(Border.BorderBrushProperty, "CardStrokeColorDefaultBrush");
        root.Children.Add(pane.At(1));
        root.Children.Add(messages.At(1));

        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
        words.Children.Add(Ui.Icon(Icons.Import, 40, "AccentTextFillColorPrimaryBrush"));
        words.Children.Add(Ui.Text("Drop a recording or a timetable to add it", "PageTitle").With(new(0, 12, 0, 0)));
        drop = new Border { Child = words, BorderThickness = new(2), Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        drop.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        drop.SetResourceReference(Border.BorderBrushProperty, "AccentFillColorDefaultBrush");
        Grid.SetColumnSpan(drop, 2);
        root.Children.Add(drop);
        Grid.SetColumnSpan(sheet, 2);
        root.Children.Add(sheet);
        Grid.SetColumnSpan(dialogs, 2);
        root.Children.Add(dialogs);
        Content = root;

        AllowDrop = true;
        DragOver += (_, e) => { var files = Dropped(e); e.Effects = files.Count > 0 ? DragDropEffects.Copy : DragDropEffects.None; e.Handled = true; drop.Visibility = files.Count > 0 && !Covered ? Visibility.Visible : Visibility.Collapsed; };
        DragLeave += (_, _) => drop.Visibility = Visibility.Collapsed;
        Drop += (_, e) =>
        {
            drop.Visibility = Visibility.Collapsed;
            // The program the files come from waits until this returns.
            if (Dropped(e) is { Count: > 0 } files && !Covered) Dispatcher.BeginInvoke(() => _ = Import(files));
        };
        WatchDrops();
        search.Typed += Search;
        SizeChanged += (_, _) => Fit();
        PreviewKeyDown += OnKey;
        S.Library.Changed += OnLibrary;
        S.Settings.Changed += OnSettings;
        if (S.FolderMoves is { } moves) { moves.Changed += OnFolderMoves; OnFolderMoves(); }
        S.Recorder.Changed += OnRecorder;
        ClassColours.Changed += Again;
        Theme.Changed += Again;
        tick.Tick += (_, _) => { if (IsVisible && Current is PageKey.Today or PageKey.Schedule or PageKey.Activity) (host.Content as ITicks)?.Tick(); };
        tick.Start();
        Go(PageKey.Today);
        FolderBar();
        if (!S.Settings.Current.SetUp) ShowSetup();
    }

    /// <summary>The library and the schedule read the folder Lectern started with. Another one from Settings or setup needs
    /// a restart, and that waits for a recording.</summary>
    private void FolderBar()
    {
        var chosen = PathsOf.Resolve(S.Settings.Current.MeetingsFolder).Meetings;
        var other = S.Settings.Current.MeetingsFolder != "" && !string.Equals(Path.TrimEndingDirectorySeparator(chosen), Path.TrimEndingDirectorySeparator(S.Paths.Meetings), StringComparison.OrdinalIgnoreCase);
        if (!other) { folder.Visibility = Visibility.Collapsed; return; }
        var free = MayRestart;
        folder.Title = "Lectern has to restart to use the new folder";
        folder.Text = "New recordings already go there, and those that still wait come along. Your lectures are read from it after a restart." + (free ? "" : " That can wait until the recording is saved.");
        folder.Content = free ? Ui.Button("Restart Lectern", () => _ = RestartNow()) : null;
        folder.Visibility = Visibility.Visible;
    }

    private bool MayRestart => S.Recorder.Status.State is RecorderState.Idle or RecorderState.Failed && !S.Recorder.Unsaved.Any(u => u.Saving);

    private async Task RestartNow()
    {
        // A recording can have started since the button was drawn, or during the question, with the shortcut for example.
        if (MayRestart && await MayQuit() && MayRestart) Restart.Now(); else FolderBar();
    }

    public bool FolderWaits()
    {
        FolderBar();
        if (folder.Visibility != Visibility.Visible) return false;
        if (MayRestart) Say("Lectern has to restart first, to use the new folder.", Tone.Warning, "Restart Lectern", () => _ = RestartNow());
        else Say("Lectern has to restart first, to use the new folder. That can wait until the recording is saved.", Tone.Warning);
        return true;
    }

    /// <summary>Whether something typed on a page is not saved. For who asks from outside, such as an update.</summary>
    public bool Unsaved => pages.Values.Any(p => p is IKeepsChanges { Unsaved: true });

    // MARK: pages

    public void Go(PageKey page)
    {
        if (page == PageKey.Lectures) { ShowLectures(null); return; }
        if (search.Text != "") search.Clear();
        Current = page;
        navigation.Pick(page, null);
        Put(page, page switch
        {
            PageKey.Today => () => new TodayPage(this),
            PageKey.Schedule => () => new SchedulePage(this),
            PageKey.Activity => () => new ActivityPage(this),
            PageKey.Classes => () => new ClassesPage(this),
            PageKey.Models => () => new ModelsPage(this),
            _ => () => new SettingsPage(this),
        });
        Head(page switch { PageKey.Classes => "Classes and word lists", _ => page.ToString() }, "");
    }

    private void Put(PageKey page, Func<FrameworkElement> make)
    {
        if (!pages.TryGetValue(page, out var it)) pages[page] = it = make();
        if (host.Content != it) host.Content = it;
    }

    private void Head(string name, string about)
    {
        title.Text = name;
        title.ToolTip = name;
        subtitle.Text = about;
        subtitle.ToolTip = about == "" ? null : about;
        subtitle.Visibility = about == "" ? Visibility.Collapsed : Visibility.Visible;
    }

    private LibraryPage Library { get { Put(PageKey.Lectures, () => new LibraryPage(this)); return (LibraryPage)pages[PageKey.Lectures]; } }

    public void ShowLectures(string? cls)
    {
        Current = PageKey.Lectures;
        navigation.Pick(PageKey.Lectures, cls);
        search.Clear();
        Library.Show(cls);
        NameLectures();
    }

    private void NameLectures()
    {
        if (Current != PageKey.Lectures) return;
        var cls = Library.Class;
        var these = S.Library.Lectures.Where(l => cls is null || (l.Class ?? "") == cls).ToList();
        Head(cls is null ? "All Lectures" : cls == "" ? "Unsorted" : cls,
            $"{Format.Count(these.Count, "lecture")}, {Format.Length(TimeSpan.FromSeconds(these.Sum(l => l.Duration.TotalSeconds)))}");
    }

    public void OpenLecture(Lecture lecture, double? at = null)
    {
        if (Current != PageKey.Lectures || (Library.Class is { } cls && cls != (lecture.Class ?? ""))) ShowLectures(null);
        Library.Open(lecture, at);
    }

    private void Search(string query)
    {
        if (Current != PageKey.Lectures)
        {
            if (query == "") return;
            Current = PageKey.Lectures;
            navigation.Pick(PageKey.Lectures, null);
            Library.Show(null);
            NameLectures();
        }
        Library.Search(query);
    }

    public void ShowClass(string cls)
    {
        Go(PageKey.Classes);
        ((ClassesPage)pages[PageKey.Classes]).Choose(cls);
    }

    /// <summary>False: someone wants to go back to what they typed.</summary>
    public async Task<bool> MayQuit()
    {
        foreach (var (key, page) in pages.ToList())
        {
            if (page is not IKeepsChanges { Unsaved: true } typed) continue;
            Bring();
            Go(key);
            if (!await typed.MayLeave()) return false;
        }
        return true;
    }

    public void ShowSetup()
    {
        if (setup is not null) return;
        var first = !S.Settings.Current.SetUp;
        setup = new SetupPage(this, first);
        var before = S.Settings.Current.MeetingsFolder;
        setup.Done += () =>
        {
            root.Children.Remove(setup);
            setup = null;
            Fit();
            Focus();
            FolderBar();
            // Whoever just picked a folder expects it to be in use.
            if (S.Settings.Current.MeetingsFolder != before && folder.Visibility == Visibility.Visible) _ = RestartNow();
            // After the setup is off the screen, so that the tour finds the page as it was.
            else if (first && S.Settings.Current.SetUp) Dispatcher.BeginInvoke(ShowTour, DispatcherPriority.Background);
        };
        Grid.SetColumnSpan(setup, 2);
        root.Children.Insert(root.Children.IndexOf(messages), setup);
    }

    private void OnLibrary() => Dispatcher.BeginInvoke(NameLectures);
    private void OnFolderMoves() => Dispatcher.BeginInvoke(() => { if (S.FolderMoves?.Problem is { } problem) Say(problem, Tone.Warning); });
    private void OnSettings(Settings now) => Dispatcher.BeginInvoke(FolderBar);

    /// <summary>Colours changed: what was drawn with the old ones is made again. An open lecture stays open.</summary>
    private void Again()
    {
        navigation.Fill();
        foreach (var page in pages.Keys.Where(p => p is not (PageKey.Lectures or PageKey.Classes or PageKey.Settings)).ToList()) pages.Remove(page);
        if (Current is not (PageKey.Lectures or PageKey.Classes or PageKey.Settings)) Go(Current);
        (pages.GetValueOrDefault(PageKey.Lectures) as LibraryPage)?.Recolour();
    }

    /// <summary>In a narrow window the navigation is icons only.</summary>
    private void Fit()
    {
        navigation.Narrow = ActualWidth < 960;
        search.Width = ActualWidth < 700 ? 150 : ActualWidth < 960 ? 200 : 280;
        record.Narrow = ActualWidth < 760;
    }

    // MARK: messages and questions

    public void Say(string message, Tone tone = Tone.Info, string? action = null, Action? act = null)
    {
        messages.Children.Clear();   // the newest is what counts
        var notice = new Notice { Tone = tone, Text = message };
        var solid = new Border { Child = notice, CornerRadius = new(4) };
        void Leave() => messages.Children.Remove(solid);
        var close = Ui.IconButton(Icons.Close, "Close", Leave);
        close.FontSize = 12;
        notice.Content = action is null ? close : Ui.Across(4, Ui.Button(action, () => { Leave(); act?.Invoke(); }), close);
        // On top of a page, so it hides what is under it.
        solid.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        messages.Children.Add(solid);
        if (action is not null || tone is Tone.Bad or Tone.Warning) return;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(6) };
        timer.Tick += (_, _) => { if (solid.IsMouseOver || solid.IsKeyboardFocusWithin) return; timer.Stop(); Leave(); };
        timer.Start();
    }

    public Task<bool> Ask(string title, string text, string yes, bool danger = false) =>
        dialogs.Show(title, Ui.Text(text), yes, null, "Cancel", danger);

    public async Task<string?> AskText(string title, string label, string value, string yes, Func<string, string?>? problem = null)
    {
        var box = new TextBox { Text = value, MinWidth = 320 }.Named(label);
        var form = new StackPanel { Children = { Ui.Text(label, "Quiet").With(new(0, 0, 0, 4)), box } };
        box.Loaded += (_, _) => { box.Focus(); box.SelectAll(); };
        return await dialogs.Show(title, form, yes, () => problem?.Invoke(box.Text)) ? box.Text.Trim() : null;
    }

    public Task<bool> Show(string title, FrameworkElement form, string yes, Func<string?>? check = null, string no = "Cancel") =>
        dialogs.Show(title, form, yes, check, no);

    // MARK: recording

    private bool starting;
    public async Task Record(string? cls = null, AudioSource? source = null)
    {
        if (starting || S.Recorder.Status.State is not (RecorderState.Idle or RecorderState.Failed)) return;
        starting = true;
        try
        {
            source ??= S.Recorder.Microphones().FirstOrDefault(m => m.Id == S.Settings.Current.MicrophoneId);
            await S.Recorder.StartAsync(new(cls, source));   // without a class Core takes the one on now
        }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            if (MicrophoneAccess.State == Microphone.Denied && source is not { IsApp: true })
                Say("Windows doesn't let Lectern use the microphone.", Tone.Bad, "Open Settings", MicrophoneAccess.OpenSettings);
            else Say($"The recording did not start: {e.Message}", Tone.Bad);
        }
        finally { starting = false; }
    }

    public async Task Stop()
    {
        if (S.Recorder.Status.State != RecorderState.Recording) return;
        try
        {
            if (await S.Recorder.StopAsync() is not null) Say("Saved. The draft is ready in a few minutes.", Tone.Good, "Activity", () => Go(PageKey.Activity));
        }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            Say($"The recording could not be saved: {e.Message}", Tone.Bad);
        }
    }

    public void Mark(MarkKind kind)
    {
        if (S.Recorder.Status.State == RecorderState.Recording) S.Recorder.Mark(kind);
    }

    private RecorderState was;
    private void OnRecorder(RecorderStatus now) => Dispatcher.BeginInvoke(() =>
    {
        if (now.State == was) return;
        was = now.State;
        FolderBar();
        if (now.State == RecorderState.Failed) Say(now.Warning ?? "The recording stopped.", Tone.Bad);
    });

    // MARK: files

    // Not what Lectern itself is dragging out.
    private static IReadOnlyList<string> Dropped(DragEventArgs e) => e.Data.GetDataPresent("LecternOwn") ? [] : e.Data.GetData(DataFormats.FileDrop) as string[] ?? [];

    public IReadOnlyList<string> PickFiles(string title, bool timetable, bool several = true)
    {
        var dialog = new OpenFileDialog
        {
            Title = title, Multiselect = several,
            Filter = timetable ? TimetableFilter
                : ImportFilter,
        };
        return dialog.ShowDialog(this) == true ? dialog.FileNames : [];
    }

    public string? PickFolder(string title, string? start = null)
    {
        var dialog = new OpenFolderDialog { Title = title };
        if (Directory.Exists(start)) dialog.InitialDirectory = start;
        return dialog.ShowDialog(this) == true ? dialog.FolderName : null;
    }

    public async Task Import(IReadOnlyList<string> files, string? cls = null)
    {
        if (FolderWaits()) return;
        var plans = files.Where(IsTimetable).ToList();
        var others = files.Except(plans).ToList();   // before Schedule opens, where a text counts as a timetable
        if (plans.Count > 0) await AddTimetable(plans);
        var recordings = Recordings(others, cls);
        if (recordings.Count == 0) return;
        if (cls is null)
        {
            var pick = new ComboBox { MinWidth = 280, HorizontalAlignment = HorizontalAlignment.Left }.Named("Class");
            pick.Items.Add("Find out from the recording");
            foreach (var one in S.Library.Classes) pick.Items.Add(one);
            pick.SelectedIndex = Math.Max(0, OpenClass is { Length: > 0 } open ? pick.Items.IndexOf(open) : 0);
            var form = new StackPanel();
            var names = recordings.Take(4).Select(Path.GetFileName);
            form.Children.Add(Ui.Text(string.Join("\n", names) + (recordings.Count > 4 ? $"\nand {recordings.Count - 4} more" : "")));
            form.Children.Add(Ui.Text("Class", "Quiet").With(new(0, 16, 0, 4)));
            form.Children.Add(pick);
            form.Children.Add(Ui.Text("Lectern copies them, so your own files stay where they are.", "Quiet").With(new(0, 12, 0, 0)));
            if (!await Show(recordings.Count == 1 ? "Add this recording?" : $"Add {recordings.Count} recordings?", form, "Add")) return;
            cls = pick.SelectedIndex <= 0 ? null : (string)pick.SelectedItem;
        }
        try
        {
            await S.Library.ImportAsync(recordings, cls);
            SayAdded(recordings.Count);
        }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            Say($"Not everything was added: {e.Message}", Tone.Bad);
        }
    }
    private string? OpenClass => Current == PageKey.Lectures ? Library.Class : null;

    // MARK: keys

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (Covered || setup is not null || tour is not null) return;
        var ctrl = Keyboard.Modifiers == ModifierKeys.Control;
        var both = Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift);
        e.Handled = true;
        switch (e.Key)
        {
            case Key.R when ctrl: _ = S.Recorder.Status.State == RecorderState.Recording ? Stop() : Record(); break;
            case Key.O when ctrl: if (PickFiles("Add recordings", false) is { Count: > 0 } files) _ = Import(files); break;
            case Key.V when ctrl && MayPaste: _ = PasteTimetable(); break;
            case Key.E when ctrl: search.Take(); break;
            case Key.F when ctrl: if (Current == PageKey.Lectures && Library.Find()) break; search.Take(); break;
            case Key.OemComma when ctrl: Go(PageKey.Settings); break;
            case Key.W when ctrl: Close(); break;   // hides it, as its close button does
            case Key.T when both: Open.Folder(S.Paths.Transcripts); break;
            case Key.I when both: Open.Folder(S.Paths.Inbox); break;
            case Key.D1 when ctrl: Go(PageKey.Today); break;
            case Key.D2 when ctrl: Go(PageKey.Schedule); break;
            case Key.D3 when ctrl: Go(PageKey.Activity); break;
            case Key.D4 when ctrl: Go(PageKey.Lectures); break;
            case Key.D1 when both: Mark(MarkKind.DidntFollow); break;
            case Key.D2 when both: Mark(MarkKind.Matters); break;
            case Key.D3 when both: Mark(MarkKind.Deadline); break;
            case Key.B when ctrl: navigation.Toggle(); break;
            default: e.Handled = Current == PageKey.Lectures && Library.OnKey(e); break;
        }
    }

    // MARK: the window itself

    public void Bring()
    {
        Show();
        if (WindowState == System.Windows.WindowState.Minimized) WindowState = System.Windows.WindowState.Normal;
        Activate();
    }

    /// <summary>Where it was, unless that screen is gone.</summary>
    private void Place()
    {
        var area = SystemParameters.WorkArea;
        Width = Math.Min(State.Width, Math.Max(MinWidth, area.Width));
        Height = Math.Min(State.Height, Math.Max(MinHeight, area.Height));
        if (State is { Left: { } left, Top: { } top }
            && left + 100 < SystemParameters.VirtualScreenLeft + SystemParameters.VirtualScreenWidth && left + Width - 100 > SystemParameters.VirtualScreenLeft
            && top >= SystemParameters.VirtualScreenTop && top + 60 < SystemParameters.VirtualScreenTop + SystemParameters.VirtualScreenHeight)
        {
            WindowStartupLocation = WindowStartupLocation.Manual;
            (Left, Top) = (left, top);
        }
        else WindowStartupLocation = WindowStartupLocation.CenterScreen;
        if (State.Maximized) WindowState = System.Windows.WindowState.Maximized;
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        base.OnClosing(e);
        if (RestoreBounds is { IsEmpty: false } at) (State.Left, State.Top, State.Width, State.Height) = (at.Left, at.Top, at.Width, at.Height);
        State.Maximized = WindowState == System.Windows.WindowState.Maximized;
        State.Save();
        if (Ending) { tick.Stop(); return; }
        e.Cancel = true;
        Hide();
        if (State.SaidItStays) return;
        State.SaidItStays = true;
        State.Save();
        Stays?.Invoke();
    }

    /// <summary>The window was closed for the first time: the tray icon says that Lectern goes on.</summary>
    public event Action? Stays;

    /// <summary>A test's window leaves nothing behind that still listens.</summary>
    public void Leave()
    {
        ClassColours.Changed -= Again;
        Theme.Changed -= Again;
        S.Library.Changed -= OnLibrary;
        S.Settings.Changed -= OnSettings;
        if (S.FolderMoves is { } moves) moves.Changed -= OnFolderMoves;
        S.Recorder.Changed -= OnRecorder;
        Ending = true;
        Close();
    }
}

/// <summary>A page with times on it, brought up to date a few times a minute.</summary>
public interface ITicks { void Tick(); }
