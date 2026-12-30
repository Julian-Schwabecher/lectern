// Classes and their word lists: the classes at the left, the picked one at the right. In a narrow window the list
// comes first, and the class has a way back to it.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Parts;
using Lectern.App.Main;

namespace Lectern.App.Pages;

public sealed class ClassesPage : ContentControl, IKeepsChanges
{
    private const double TwoColumns = 700;
    private readonly IShell shell;
    private readonly ListBox list = new();
    private readonly ContentControl detail = new() { Focusable = false };
    private readonly Grid columns = new() { ColumnDefinitions = { new() { Width = new(220) }, new() { Width = new(24) }, new() } };
    private readonly DockPanel side = new();
    private readonly TextBlock intro = Ui.Text("Add the names it gets wrong and how it misheard them, and it corrects them from then on.", "Quiet");
    private readonly Grid page = new() { RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Margin = new(24, 4, 12, 16), MaxWidth = 1100 };
    private readonly FrameworkElement empty;
    private ClassesEditor? editor;
    private bool narrow, picking;
    private string shown = "";

    public ClassesPage(IShell shell)
    {
        this.shell = shell;
        Focusable = false;

        list.SetResourceReference(StyleProperty, "PlainList");
        list.Named("Classes");
        KeyboardNavigation.SetTabNavigation(list, KeyboardNavigationMode.Once);
        // With one column the arrows only move: a click or Enter opens.
        list.SelectionChanged += (_, _) => { if (!narrow && !picking && Chosen is { } cls) _ = Pick(cls); };
        string? Under(object source) => ItemsControl.ContainerFromElement(list, source as DependencyObject) is ListBoxItem { Tag: string cls } ? cls : null;
        list.MouseLeftButtonUp += (_, e) => { if (narrow && Under(e.OriginalSource) is { } cls) _ = Pick(cls); };
        list.KeyDown += (_, e) => { if (e.Key == Key.Enter && Under(e.OriginalSource) is { } cls) { e.Handled = true; _ = Pick(cls); } };

        var add = Ui.Button("Add class…", () => _ = Add(), icon: Icons.Add);
        add.HorizontalAlignment = HorizontalAlignment.Stretch;
        var folder = Ui.Button("Open the word lists’ folder", OpenFolder, "LinkButton");
        folder.HorizontalAlignment = HorizontalAlignment.Left;
        var foot = new StackPanel { Children = { add.With(new(0, 8, 0, 4)), folder.With(new(-10, 0, 0, 0)) } };
        DockPanel.SetDock(foot, Dock.Bottom);
        side.Children.Add(foot);
        side.Children.Add(list);

        columns.Children.Add(side);
        columns.Children.Add(detail.At(2));
        page.Children.Add(intro.With(new(0, 0, 12, 12)));
        page.Children.Add(columns.At(0, 1));
        empty = Nothing();
        Content = page;

        SizeChanged += (_, _) => Fit();
        // Also from the list of classes, not only from a field of the class.
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.S || Keyboard.Modifiers != ModifierKeys.Control || editor is null) return;
            e.Handled = true;
            _ = editor.Save();
        };
        var s = shell.S;
        this.Live(a => s.Library.Changed += a, a => s.Library.Changed -= a, () => { Fill(); _ = editor?.Reload(); });
        Window? window = null;
        void Back(object? sender, EventArgs e) { Fill(); _ = editor?.Reload(); }   // the files may have been edited meanwhile
        void Recolour() { shown = ""; Fill(); editor?.Paint(); }
        Loaded += (_, _) =>
        {
            ClassColours.Changed += Recolour;
            Theme.Changed += Recolour;
            window = Window.GetWindow(this);
            if (window is not null) window.Activated += Back;
        };
        Unloaded += (_, _) =>
        {
            ClassColours.Changed -= Recolour;
            Theme.Changed -= Recolour;
            if (window is not null) window.Activated -= Back;
        };
    }

    private string? Chosen => (list.SelectedItem as ListBoxItem)?.Tag as string;

    private IReadOnlyList<string> Names()
    {
        try { return shell.Words.Names; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            shell.Say($"The word lists could not be read: {e.Message}", Tone.Bad);
            return [];
        }
    }

    private void Fill()
    {
        var names = Names();
        var lectures = shell.S.Library.Lectures;
        var all = names.Select(n => (Name: n, Lectures: lectures.Count(l => l.Class == n))).ToList();
        var now = string.Join("\n", all.Select(c => $"{c} {ClassColours.Index(c.Name)}"));
        if (now != shown || list.Items.Count != all.Count)
        {
            shown = now;
            var focus = list.IsKeyboardFocusWithin;
            picking = true;
            list.Items.Clear();
            foreach (var (name, count) in all) list.Items.Add(Item(name, Format.Count(count, "lecture")));
            picking = false;
            Select(editor?.Class);
            if (focus) (list.SelectedItem as ListBoxItem)?.Focus();
        }
        // Removed outside, with nothing here to lose.
        if (editor is { Dirty: false } && !names.Contains(editor.Class)) Close();
        Fit();
    }

    private static ListBoxItem Item(string name, string about)
    {
        var line = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new() } };
        line.Children.Add(Ui.Dot(name).With(new(0, 0, 14, 0)));
        var title = Ui.Text(name, "OneLine");
        title.ClearValue(TextBlock.ForegroundProperty);
        title.ToolTip = name;
        line.Children.Add(new StackPanel { Children = { title, Ui.Text(about, "Quiet") } }.At(1));
        var item = new ListBoxItem { Content = line, Tag = name };
        AutomationProperties.SetName(item, $"{name}, {about}");
        return item;
    }

    private void Select(string? cls)
    {
        picking = true;
        list.SelectedItem = list.Items.OfType<ListBoxItem>().FirstOrDefault(i => (string)i.Tag == cls);
        picking = false;
    }

    /// <summary>One or two columns, and what is in them.</summary>
    private void Fit()
    {
        if (list.Items.Count == 0 && editor is null)
        {
            if (Content != empty) Content = empty;
            return;
        }
        if (Content != page) Content = page;
        narrow = ActualWidth > 0 && ActualWidth < TwoColumns;
        if (!narrow && ActualWidth > 0 && editor is null && list.Items.Count > 0) _ = Pick((string)((ListBoxItem)list.Items[0]).Tag);
        var one = narrow && editor is not null;
        side.Visibility = one ? Visibility.Collapsed : Visibility.Visible;
        detail.Visibility = narrow && !one ? Visibility.Collapsed : Visibility.Visible;
        intro.Visibility = one ? Visibility.Collapsed : Visibility.Visible;
        Grid.SetColumn(detail, narrow ? 0 : 2);
        Grid.SetColumnSpan(detail, narrow ? 3 : 1);
        Grid.SetColumnSpan(side, narrow ? 3 : 1);
        if (editor is not null) editor.Back.Visibility = narrow ? Visibility.Visible : Visibility.Collapsed;
    }

    public bool Unsaved => editor is { Dirty: true };
    public void Choose(string cls) => _ = Pick(cls);

    public async Task<bool> MayLeave() => editor is not { Dirty: true }
        || await shell.Ask("Discard your changes?", $"The changes to the words of {editor.Class} are not saved.", "Discard", danger: true);

    private bool asking;
    private async Task Pick(string cls)
    {
        if (asking || cls == editor?.Class) return;
        asking = true;
        var go = await MayLeave();
        asking = false;
        if (!go) { Select(editor?.Class); return; }
        editor = new ClassesEditor(shell, cls, () => _ = GoBack());
        detail.Content = editor;
        Select(cls);
        Fit();
    }

    private async Task GoBack()
    {
        if (!await MayLeave()) return;
        var was = editor?.Class;
        Close();
        Fit();
        Select(was);
        _ = Dispatcher.BeginInvoke(() => (list.SelectedItem as ListBoxItem)?.Focus(), System.Windows.Threading.DispatcherPriority.Input);
    }

    private void Close()
    {
        editor = null;
        detail.Content = null;
        Select(null);
    }

    private async Task Add()
    {
        if (shell.FolderWaits()) return;
        if (await shell.AskText("Add class", "Class name, such as Calculus or MATH101", "", "Add", shell.Words.Problem) is not { } name) return;
        try
        {
            await Task.Run(() => shell.Words.Save(name, "# One word per line. After a colon, how it was misheard. For example:\n# Toulmin: Toolman, Tolman\n"));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException)
        {
            shell.Say($"The class was not added: {e.Message}", Tone.Bad);
            return;
        }
        ClassColours.Index(name);
        Fill();
        await Pick(name);
    }

    private void OpenFolder()
    {
        try { Open.Folder(shell.S.Paths.Vocab); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { shell.Say($"The folder could not be opened: {e.Message}", Tone.Bad); }
    }

    private FrameworkElement Nothing()
    {
        var add = Ui.Button("Add class…", () => _ = Add(), "AccentButtonStyle");
        var folder = Ui.Button("Open the word lists’ folder", OpenFolder, "LinkButton");
        var text = new StackPanel { Margin = new(16) };
        text.Children.Add(Ui.Text("No classes yet", "Strong"));
        text.Children.Add(Ui.Text("A class is a word list: the names Lectern gets wrong and how it misheard them, which it corrects from then on. Add one here. A class on your timetable gets its list the first time you record it.", "Body").With(new(0, 4, 0, 12)));
        text.Children.Add(Ui.Across(8, add, folder));
        var card = Ui.Card(text);
        card.VerticalAlignment = VerticalAlignment.Top;
        return new Grid { Children = { card }, Margin = new(24, 8, 24, 24), MaxWidth = 860 };
    }
}
