// One class: its colour, the @ lines and the words, as a form or as the file's text. Both change the same text, and
// nothing is written before Save.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using Lectern.App.Parts;
using Lectern.App.Shell;

namespace Lectern.App.Pages;

public sealed class ClassesEditor : DockPanel
{
    private readonly IShell shell;
    private readonly Button save, undo, colour;
    private readonly ToggleButton asText = new() { Content = "As text", MinHeight = 32 };
    private readonly TextBlock unsaved = Ui.Text("Not saved", "Quiet");
    private readonly ContentControl body = new() { Focusable = false };
    private WordListText list = new("");
    private WordListView? words;
    /// <summary>The file as it was read or written last. Null while there is none to work on.</summary>
    private string? saved;
    private bool saving;
    private int turn;

    public string Class { get; }
    public Button Back { get; }
    public bool Dirty => saved is not null && (Differs(list.ToString(), saved) || words is { Pending: true });
    private static bool Differs(string a, string b) => a.ReplaceLineEndings("\n") != b.ReplaceLineEndings("\n");
    private string FilePath => shell.Words.PathOf(Class);

    public ClassesEditor(IShell shell, string cls, Action back)
    {
        (this.shell, Class) = (shell, cls);

        Back = Ui.Button("All classes", back, "SubtleButton", Icons.Back);
        Back.HorizontalAlignment = HorizontalAlignment.Left;
        SetDock(Back.With(new(-10, 0, 0, 4)), Dock.Top);
        Children.Add(Back);

        var head = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } } };
        var name = Ui.Text(cls, "PageTitle");
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        name.ToolTip = cls;
        name.VerticalAlignment = VerticalAlignment.Center;
        head.Children.Add(name.With(new(0, 0, 12, 0)));
        undo = Ui.Button("Undo changes", () => _ = Load());
        head.Children.Add(undo.With(new(0, 0, 8, 0)).At(1));
        save = Ui.Button("Save", () => _ = Save(), "AccentButtonStyle");
        save.ToolTip = "Save (Ctrl+S)";
        save.MinWidth = 80;
        head.Children.Add(save.At(2));
        SetDock(head, Dock.Top);
        Children.Add(head);

        colour = Ui.Button("", PickColour);
        Paint();
        AutomationProperties.SetName(asText, "As text");
        asText.ToolTip = "Show the whole file as text";
        asText.Click += (_, _) => Switch(asText.Tag is null);
        unsaved.VerticalAlignment = VerticalAlignment.Center;
        var tools = Ui.Across(8, colour, asText, unsaved);
        SetDock(tools.With(new(0, 12, 0, 12)), Dock.Top);
        Children.Add(tools);
        Children.Add(body);

        PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.S || Keyboard.Modifiers != ModifierKeys.Control) return;
            e.Handled = true;
            _ = Save();
        };
        State();
        _ = Load();
    }

    /// <summary>The dot on the colour button. Again after the colour or the theme changed.</summary>
    public void Paint()
    {
        var label = new TextBlock { Text = "Colour", Margin = new(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        colour.Content = new StackPanel { Orientation = Orientation.Horizontal, Children = { Ui.Dot(Class, 12), label } };
        var current = ClassColours.Palette[ClassColours.Index(Class)].Name;
        AutomationProperties.SetName(colour, $"Colour of {Class}: {current}");
        colour.ToolTip = $"Colour: {current}";
    }

    private void PickColour() => RecordControl.Menu(colour, ClassColours.Palette.Select((c, n) =>
    {
        var dot = Ui.Dot(null, 12);
        dot.Fill = Theme.Brush(Theme.Rgb(Theme.Dark ? c.Dark : c.Light));
        var item = new MenuItem { Header = c.Name, Icon = dot, IsChecked = n == ClassColours.Index(Class) };
        item.Click += (_, _) => ClassColours.Set(Class, n);
        return (object)item;
    }));

    /// <summary>From the file. What was not saved is gone.</summary>
    public async Task Load()
    {
        var mine = ++turn;
        var file = FilePath;
        var (text, error) = await Task.Run(() => WordListText.Read(file));
        if (mine != turn) return;
        if (text is null) Broken(error ?? "It is not there any more.");
        else Fill(text);
    }

    /// <summary>The file again, if something else changed it and nothing here would be lost.</summary>
    public async Task Reload()
    {
        if (Dirty || saving) return;
        if (saved is null) { await Load(); return; }
        var mine = turn;   // a Load that starts meanwhile wins
        var file = FilePath;
        var (text, _) = await Task.Run(() => WordListText.Read(file));
        if (mine == turn && !Dirty && text is not null && Differs(text, saved!)) Fill(text);
    }

    private void Fill(string text)
    {
        saved = text;
        list = new(text);
        Show();
    }

    private void Broken(string why)
    {
        (saved, words) = (null, null);
        var again = Ui.Button("Try again", () => _ = Load());
        var notice = new Notice(Tone.Bad, "This word list could not be read", why, again) { VerticalAlignment = VerticalAlignment.Top };
        body.Content = notice;
        State();
    }

    private void Switch(bool text)
    {
        // What is half typed goes on the list first, so the text has it too.
        if (words?.Commit() == false) { asText.IsChecked = false; return; }
        asText.Tag = text ? true : null;
        if (saved is not null) Show();
        asText.IsChecked = text;
    }

    private void Show()
    {
        if (asText.Tag is null) Form(); else Source();
        State();
    }

    private void Source()
    {
        words = null;
        var box = new TextBox
        {
            Text = list.ToString(), AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalContentAlignment = VerticalAlignment.Top, FontFamily = new("Cascadia Mono, Consolas"), FontSize = 13, MinHeight = 80,
        }.Named($"Word list of {Class} as text");
        box.TextChanged += (_, _) => { list = new(box.Text); State(); };
        var hint = Ui.Text("One word per line, and after a colon how it was misheard. Lines that start with # are comments.", "Quiet");
        SetDock(hint.With(new(0, 0, 0, 8)), Dock.Top);
        body.Content = new DockPanel { Children = { hint, box } };
    }

    private void Form()
    {
        var page = new StackPanel { Margin = new(0, 0, 12, 8) };
        var names = new TextBox { Text = list.Match }.Named("Other names");
        names.TextChanged += (_, _) => { list.SetMatch(names.Text); State(); };
        var about = new TextBox { Text = list.About }.Named("About this course");
        about.TextChanged += (_, _) => { list.SetAbout(about.Text); State(); };
        var folder = new TextBox { Text = list.Folder }.Named("Course folder");
        folder.TextChanged += (_, _) => { list.SetFolder(folder.Text); State(); };
        var choose = Ui.Button("Choose…", () =>
        {
            var start = folder.Text.StartsWith('~') ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) + folder.Text[1..] : folder.Text;
            if (shell.PickFolder($"Course folder of {Class}", start.Replace('/', '\\')) is { } picked) folder.Text = picked;
        }).Named("Choose the course folder");
        var line = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto } } };
        line.Children.Add(folder.With(new(0, 0, 8, 0)));
        line.Children.Add(choose.At(1));

        var fields = new StackPanel { Margin = new(16) };
        fields.Children.Add(Field("Other names", names, "Comma separated, such as a course code. File names and calendar events with one of these belong to this class."));
        fields.Children.Add(Field("About this course", about, "One line, used to tell classes apart.").With(new(0, 16, 0, 0)));
        fields.Children.Add(Field("Course folder", line, "Optional. With one, this class gets Instructor and Student labels, copies of its transcripts in that folder, and study notes when they are turned on.").With(new(0, 16, 0, 0)));
        page.Children.Add(Ui.Card(fields));

        page.Children.Add(Ui.Text("Words", "SectionTitle"));
        page.Children.Add(Ui.Text("What follows “Misheard as” is always replaced, so list only what is never right in this class. A word on its own helps Lectern tell which class a recording is from.", "Quiet").With(new(0, 0, 0, 12)));
        words = new WordListView(list, State);
        page.Children.Add(words);
        body.Content = new ScrollViewer { Content = page, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
    }

    private static StackPanel Field(string label, FrameworkElement control, string hint) => new()
    {
        Children = { Ui.Text(label).With(new(0, 0, 0, 4)), control, Ui.Text(hint, "Quiet").With(new(0, 4, 0, 0)) },
    };

    private void State()
    {
        var dirty = Dirty;
        save.IsEnabled = dirty && !saving;
        undo.Visibility = dirty ? Visibility.Visible : Visibility.Collapsed;
        unsaved.Visibility = dirty ? Visibility.Visible : Visibility.Collapsed;
        asText.IsEnabled = saved is not null;
    }

    public async Task Save()
    {
        if (saving || saved is null || words?.Commit() == false || !Dirty) return;
        saving = true;
        State();
        try
        {
            var file = FilePath;
            var (disk, error) = await Task.Run(() => WordListText.Read(file));
            if (error is not null) { shell.Say($"The word list was not saved: {error}", Tone.Bad); return; }
            var text = list.ToString();
            if ((disk is null || (Differs(disk, saved) && Differs(disk, text)))
                && !await shell.Ask($"{Class} changed outside Lectern", disk is null ? "Its word list was removed. Saving writes it again."
                    : "Something else changed this word list since you opened it. Saving replaces it with what you see here.", "Replace", danger: true)) return;
            var cls = Class;
            await Task.Run(() => shell.Words.Save(cls, text));
            saved = text.ReplaceLineEndings("\n");
            shell.Say("Saved.", Tone.Good);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            shell.Say($"The word list was not saved: {e.Message}", Tone.Bad);
        }
        finally
        {
            saving = false;
            State();
        }
    }
}
