// What the main window is put together from: navigation, search field, the Record button, questions.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Threading;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Main;

/// <summary>Today, Schedule, Activity; the lectures by class; Classes and Settings at the bottom.</summary>
public sealed class NavigationPane : ContentControl
{
    private readonly IShell shell;
    private readonly ListBox top = new(), bottom = new();
    private readonly Button menu;
    private bool narrow, picking;
    private (PageKey PageKey, string? Class) picked = (PageKey.Today, null);

    /// <summary>The window has no room for the names.</summary>
    public bool Narrow { get => narrow; set { if (narrow != value) { narrow = value; Fill(); } } }
    private bool Closed => narrow || shell.State.NavigationClosed;

    public NavigationPane(IShell shell)
    {
        this.shell = shell;
        Focusable = false;
        menu = Ui.IconButton(Icons.Menu, "Show or hide names (Ctrl+B)", Toggle);
        var grid = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto } } };
        grid.Children.Add(menu.With(new(8, 8, 8, 4)));
        menu.HorizontalAlignment = HorizontalAlignment.Left;
        foreach (var list in new[] { top, bottom })
        {
            list.SetResourceReference(StyleProperty, "PlainList");
            list.Padding = new(6, 0, 6, 0);
            KeyboardNavigation.SetTabNavigation(list, KeyboardNavigationMode.Once);
            list.SelectionChanged += (_, _) => Picked(list);
        }
        AutomationProperties.SetName(top, "Pages and classes");
        AutomationProperties.SetName(bottom, "More pages");
        grid.Children.Add(top.At(0, 1));
        grid.Children.Add(bottom.With(new(0, 4, 0, 8)).At(0, 2));
        Content = grid;
        this.Live(a => { shell.S.Library.Changed += a; shell.S.Engine.Changed += a; }, a => { shell.S.Library.Changed -= a; shell.S.Engine.Changed -= a; }, Fill);
        Fill();
    }

    public void Toggle()
    {
        if (narrow) { shell.Say("Make the window wider to see the names beside the icons."); return; }
        shell.State.NavigationClosed = !shell.State.NavigationClosed;
        shell.State.Save();
        Fill();
    }

    public void Pick(PageKey page, string? cls)
    {
        picked = (page, cls);
        picking = true;
        foreach (var list in new[] { top, bottom })
            list.SelectedItem = list.Items.OfType<ListBoxItem>().FirstOrDefault(i => i.Tag is ValueTuple<PageKey, string?> t && t == picked);
        picking = false;
    }

    private void Picked(ListBox list)
    {
        if (picking || list.SelectedItem is not ListBoxItem { Tag: ValueTuple<PageKey, string?> to }) return;
        if (to.Item1 == PageKey.Lectures) shell.ShowLectures(to.Item2); else shell.Go(to.Item1);
    }

    public void Fill()
    {
        var focus = top.IsKeyboardFocusWithin;
        picking = true;
        Width = Closed ? 52 : 232;
        top.Items.Clear();
        bottom.Items.Clear();
        var library = shell.S.Library;
        var jobs = shell.S.Engine.Jobs;
        var failed = jobs.Count(j => j.Stage == JobStage.Failed);
        var busy = jobs.Count(j => j.Stage is JobStage.Draft or JobStage.Accurate);
        Item(top, PageKey.Today, null, Ui.Icon(Icons.Today), "Today");
        Item(top, PageKey.Schedule, null, Ui.Icon(Icons.Schedule), "Schedule");
        Item(top, PageKey.Activity, null, Ui.Icon(Icons.Activity), "Activity", failed > 0 ? $"{failed} failed" : busy > 0 ? $"{busy} running" : "", failed > 0 ? "SystemFillColorCriticalBrush" : null);
        if (Closed) top.Items.Add(new ListBoxItem { IsEnabled = false, Focusable = false, Padding = new(8, 6, 8, 6), Content = Ui.Line() });
        else top.Items.Add(new ListBoxItem { IsEnabled = false, Focusable = false, Padding = new(12, 14, 12, 4), Content = Ui.Text("Lectures", "Quiet") });
        Item(top, PageKey.Lectures, null, Ui.Icon(Icons.Lectures), "All Lectures", $"{library.Lectures.Count}");
        foreach (var cls in library.Classes)
        {
            var item = Item(top, PageKey.Lectures, cls, Ui.Dot(cls), cls, $"{library.Lectures.Count(l => l.Class == cls)}");
            item.ContextMenu = ColourMenu(cls);
        }
        var unsorted = library.Lectures.Count(l => string.IsNullOrEmpty(l.Class));
        if (unsorted > 0) Item(top, PageKey.Lectures, "", Ui.Dot(null), "Unsorted", $"{unsorted}");
        Item(bottom, PageKey.Classes, null, Ui.Icon(Icons.Words), "Classes and words");
        Item(bottom, PageKey.Settings, null, Ui.Icon(Icons.Settings), "Settings");
        picking = false;
        Pick(picked.PageKey, picked.Class);
        if (focus) (top.SelectedItem as ListBoxItem)?.Focus();
    }

    private ListBoxItem Item(ListBox list, PageKey page, string? cls, FrameworkElement sign, string name, string count = "", string? countBrush = null)
    {
        var line = new Grid { ColumnDefinitions = { new() { Width = new(16) }, new(), new() { Width = GridLength.Auto } }, MinHeight = 20 };
        sign.HorizontalAlignment = HorizontalAlignment.Center;
        line.Children.Add(sign);
        if (!Closed)
        {
            var words = Ui.Text(name, "OneLine").With(new(14, 0, 8, 0)).At(1);
            words.ClearValue(TextBlock.ForegroundProperty);
            words.ToolTip = name;
            words.VerticalAlignment = VerticalAlignment.Center;
            line.Children.Add(words);
            if (count != "")
            {
                var number = Ui.Text(count, "Quiet", countBrush).At(2);
                number.TextWrapping = TextWrapping.NoWrap;
                number.VerticalAlignment = VerticalAlignment.Center;
                line.Children.Add(number);
            }
        }
        var item = new ListBoxItem { Content = line, Tag = (page, cls), Padding = new(12, 8, 10, 8), ToolTip = Closed ? name : null };
        AutomationProperties.SetName(item, count == "" ? name : cls is null && page != PageKey.Lectures ? $"{name}, {count}" : $"{name}, {count} lectures");
        list.Items.Add(item);
        return item;
    }

    private ContextMenu ColourMenu(string cls)
    {
        var menu = new ContextMenu();
        for (var i = 0; i < ClassColours.Palette.Length; i++)
        {
            var (name, light, dark) = ClassColours.Palette[i];
            var n = i;
            var dot = Ui.Dot(null, 12);
            dot.Fill = Theme.Brush(Theme.Rgb(Theme.Dark ? dark : light));
            var item = new MenuItem { Header = name, Icon = dot, IsCheckable = false };
            item.Click += (_, _) => ClassColours.Set(cls, n);
            menu.Items.Add(item);
        }
        menu.Items.Add(new Separator());
        if (shell.S.Library.Lectures.Any(l => l.Class == cls))
        {
            var hand = new MenuItem { Header = "Hand over lectures…" };
            hand.Click += (_, _) => shell.HandOver(cls);
            menu.Items.Add(hand);
        }
        var words = new MenuItem { Header = "Word list…" };
        words.Click += (_, _) => { shell.ShowClass(cls); };
        menu.Items.Add(words);
        return menu;
    }
}

/// <summary>Search across all lectures. It waits for a pause in typing.</summary>
public sealed class SearchBox : Grid
{
    private readonly TextBox box = new() { Padding = new(32, 6, 30, 6), Height = 36, VerticalContentAlignment = VerticalAlignment.Center };
    private readonly TextBlock hint = Ui.Text("Search lectures", "OneLine", "TextFillColorSecondaryBrush");
    private readonly Button clear;
    private readonly DispatcherTimer pause = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private bool quiet;
    public event Action<string>? Typed;
    public string Text => box.Text.Trim();

    public SearchBox()
    {
        VerticalAlignment = VerticalAlignment.Center;
        box.Named("Search lectures");
        box.ToolTip = "Search by title, class, date, or what was said (Ctrl+E)";
        hint.Margin = new(33, 0, 8, 0);
        hint.ToolTip = "Search lectures";
        hint.VerticalAlignment = VerticalAlignment.Center;
        hint.IsHitTestVisible = false;
        var icon = Ui.Icon(Icons.Search, 14, "TextFillColorSecondaryBrush").With(new(11, 0, 0, 0));
        icon.IsHitTestVisible = false;
        icon.HorizontalAlignment = HorizontalAlignment.Left;
        clear = Ui.IconButton(Icons.Close, "Clear the search", () => { Set(""); box.Focus(); });
        (clear.Width, clear.Height, clear.FontSize, clear.HorizontalAlignment, clear.Visibility) = (28, 28, 11, HorizontalAlignment.Right, Visibility.Collapsed);
        Children.Add(box); Children.Add(icon); Children.Add(hint); Children.Add(clear.With(new(0, 0, 4, 0)));
        box.TextChanged += (_, _) =>
        {
            hint.Visibility = box.Text == "" ? Visibility.Visible : Visibility.Collapsed;
            clear.Visibility = box.Text == "" ? Visibility.Collapsed : Visibility.Visible;
            if (quiet) return;
            pause.Stop();
            if (box.Text == "") Typed?.Invoke(""); else pause.Start();
        };
        pause.Tick += (_, _) => { pause.Stop(); Typed?.Invoke(Text); };
        box.KeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter) { pause.Stop(); Typed?.Invoke(Text); e.Handled = true; }
            if (e.Key == Key.Escape && box.Text != "") { Set(""); e.Handled = true; }
        };
    }

    public void Set(string text) { box.Text = text; if (text != "") { pause.Stop(); Typed?.Invoke(text); } }
    /// <summary>Empty again without telling anyone: another page was opened.</summary>
    public void Clear() { quiet = true; box.Text = ""; pause.Stop(); quiet = false; }
    public void Take() { box.Focus(); box.SelectAll(); }
}

/// <summary>Record with a menu of classes and sources beside it. While it runs: the time, marks and Stop &amp; save.</summary>
public sealed class RecordControl : ContentControl
{
    private readonly IShell shell;
    private readonly StackPanel idle, running;
    private readonly TextBlock time = Ui.Text("00:00", "Strong", "RecordTextBrush"), word;
    private readonly Button start, stop, more;
    private bool narrow;
    public bool Narrow
    {
        get => narrow;
        set
        {
            narrow = value;
            word.Visibility = ((TextBlock)((StackPanel)stop.Content).Children[1]).Visibility = value ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    public RecordControl(IShell shell)
    {
        this.shell = shell;
        Focusable = false;
        start = Ui.Button("Record", () => _ = shell.Record(), "RecordButton", Icons.Record);
        word = (TextBlock)((StackPanel)start.Content).Children[1];
        start.ToolTip = "Record (Ctrl+R)";
        Corners.SetRadius(start, new(4, 0, 0, 4));
        more = Ui.Button("", OpenMenu, "RecordButton").Named("Choose what to record");
        more.ToolTip = "Choose what to record";
        more.Content = Ui.Icon(Icons.Down, 12);
        more.Padding = new(10, 0, 10, 0);
        Corners.SetRadius(more, new(0, 4, 4, 0));
        idle = Ui.Across(1, start, more);
        stop = Ui.Button("Stop & save", () => _ = shell.Stop(), "RecordButton", Icons.Stop);
        stop.ToolTip = "Stop & save (Ctrl+R)";
        System.Windows.Documents.Typography.SetNumeralAlignment(time, FontNumeralAlignment.Tabular);
        time.VerticalAlignment = VerticalAlignment.Center;
        time.TextWrapping = TextWrapping.NoWrap;
        var mark = Ui.IconButton(Icons.Star, "Mark this moment", () => { });
        mark.Click += (_, _) => Menu(mark, Marks.All.Select(m => Item(m.Title, m.Icon, () => shell.Mark(m.Kind), $"Ctrl+Shift+{(int)m.Kind + 1}")));
        running = Ui.Across(8, time, mark, stop);
        Content = new Grid { Children = { idle, running } };
        Loaded += (_, _) => { shell.S.Recorder.Changed += On; Show(shell.S.Recorder.Status); };
        Unloaded += (_, _) => shell.S.Recorder.Changed -= On;
    }

    private void On(RecorderStatus status) => Dispatcher.BeginInvoke(() => Show(status));

    private void Show(RecorderStatus status)
    {
        var on = status.State is RecorderState.Starting or RecorderState.Recording or RecorderState.Saving;
        idle.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        running.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        stop.IsEnabled = status.State == RecorderState.Recording;
        time.Text = "● " + Format.Time(status.Elapsed.TotalSeconds);
        AutomationProperties.SetName(time, "Recording, " + Format.SpokenTime(status.Elapsed.TotalSeconds));
        time.ToolTip = status.Title ?? "New recording";
    }

    private void OpenMenu() => Menu(more, Items(shell));

    /// <summary>The same choices as in the notification area.</summary>
    public static IEnumerable<object> Items(IShell shell)
    {
        var on = shell.S.Schedule.Now?.Class;
        yield return Item("Record", Icons.Record, () => _ = shell.Record(), "Ctrl+R");
        if (shell.S.Library.Classes.Count > 0)
        {
            var classes = new MenuItem { Header = "Record for class" };
            foreach (var cls in shell.S.Library.Classes.OrderByDescending(c => c == on))
            {
                var item = Item(cls == on ? $"{cls} (on now)" : cls, null, () => _ = shell.Record(cls));
                item.Icon = Ui.Dot(cls);
                classes.Items.Add(item);
            }
            yield return classes;
        }
        yield return Item("One-off recording", null, () => _ = shell.Record("One-off"));
        var apps = shell.S.Recorder.Apps();
        var sound = new MenuItem { Header = "Record sound from an app", Icon = Ui.Icon(Icons.Sound), IsEnabled = apps.Count > 0 };
        foreach (var app in apps) sound.Items.Add(Item(app.Name, null, () => _ = shell.Record(null, app)));
        yield return sound;
    }

    public static MenuItem Item(string text, string? icon, Action click, string? keys = null)
    {
        var item = new MenuItem { Header = text.Replace("_", "__"), InputGestureText = keys ?? "" };
        if (icon is not null) item.Icon = Ui.Icon(icon);
        item.Click += (_, _) => click();
        return item;
    }

    public static void Menu(FrameworkElement at, IEnumerable<object> items)
    {
        var menu = new ContextMenu { PlacementTarget = at, Placement = PlacementMode.Bottom };
        foreach (var item in items) menu.Items.Add(item);
        menu.IsOpen = true;
    }
}

/// <summary>A question over the window, one at a time. Enter is the first button, or Cancel where that one loses
/// something. Esc is Cancel, Tab stays inside.</summary>
public sealed class DialogHost : Grid
{
    private TaskCompletionSource<bool>? open;
    private Action? cancel;
    private IInputElement? before;
    public bool IsOpen => open is not null;

    public DialogHost()
    {
        Visibility = Visibility.Collapsed;
        Background = Theme.Brush(Theme.Rgb(0x66000000));
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetControlTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetDirectionalNavigation(this, KeyboardNavigationMode.Contained);
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape && IsOpen && e.OriginalSource is not ComboBoxItem) { e.Handled = true; cancel?.Invoke(); } };
    }

    public Task<bool> Show(string title, FrameworkElement form, string yes, Func<string?>? check = null, string no = "Cancel", bool danger = false)
    {
        if (open is not null) return Task.FromResult(false);
        var done = open = new();
        before = Keyboard.FocusedElement;
        var wrong = Ui.Text("", "Body", "SystemFillColorCriticalBrush").With(new(0, 12, 0, 0));
        wrong.Visibility = Visibility.Collapsed;
        AutomationProperties.SetLiveSetting(wrong, AutomationLiveSetting.Assertive);
        void End(bool answer)
        {
            if (open != done) return;
            open = null;
            Children.Clear();
            Visibility = Visibility.Collapsed;
            if (before is UIElement { IsVisible: true } back) back.Focus();
            done.SetResult(answer);
        }
        cancel = () => End(false);
        var ok = Ui.Button(yes, () =>
        {
            if (check?.Invoke() is { } problem) { wrong.Text = problem; wrong.Visibility = Visibility.Visible; return; }
            End(true);
        }, danger ? "RecordButton" : "AccentButtonStyle");
        // Enter must not be what loses something: there it is Cancel.
        ok.IsDefault = !danger;
        var buttons = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, HorizontalAlignment = HorizontalAlignment.Stretch };
        ok.HorizontalAlignment = HorizontalAlignment.Stretch;
        ok.Height = 32;
        buttons.Children.Add(ok.With(new(0, 0, 4, 0)));
        var not = Ui.Button(no, () => End(false));
        not.IsDefault = danger;
        not.HorizontalAlignment = HorizontalAlignment.Stretch;
        buttons.Children.Add(not.With(new(4, 0, 0, 0)));

        var top = new StackPanel { Margin = new(24, 24, 24, 24) };
        top.Children.Add(Ui.Text(title, "LargeTitle").With(new(0, 0, 0, 12)));
        ((TextBlock)top.Children[0]).FontSize = 20;
        top.Children.Add(form);
        top.Children.Add(wrong);
        var foot = new Border { Child = buttons, Padding = new(24, 16, 24, 16), BorderThickness = new(0, 1, 0, 0), CornerRadius = new(0, 0, 8, 8) };
        foot.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        foot.SetResourceReference(Border.BorderBrushProperty, "CardStrokeColorDefaultBrush");
        var grid = new Grid { RowDefinitions = { new(), new() { Height = GridLength.Auto } } };
        grid.Children.Add(new ScrollViewer { Content = top, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false });
        grid.Children.Add(foot.At(0, 1));
        var box = new Border
        {
            Child = grid, CornerRadius = new(8), BorderThickness = new(1), MinWidth = 360, MaxWidth = 560, Margin = new(24),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        box.SetResourceReference(Border.BackgroundProperty, "PaneBrush");
        box.SetResourceReference(Border.BorderBrushProperty, "SurfaceStrokeColorDefaultBrush");
        AutomationProperties.SetName(box, title);
        if (form is { MaxWidth: < double.PositiveInfinity and > 560 }) box.MaxWidth = form.MaxWidth + 50;
        Children.Add(box);
        Visibility = Visibility.Visible;
        Dispatcher.BeginInvoke(() => { if (open == done && !IsKeyboardFocusWithin && !form.MoveFocus(new(FocusNavigationDirection.First))) (danger ? not : ok).Focus(); }, DispatcherPriority.Input);
        return done.Task;
    }
}
