// One class: its colour, the @ lines and the words, as a form or as the file's text. Both change the same text, and
// nothing is written before Save.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using Lectern.App.Parts;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class ClassesEditor : DockPanel
{
    private readonly IShell shell;
    private readonly Button save, undo, colour, icon;
    private readonly ToggleButton asText = new() { Content = "As text", MinHeight = 32 };
    private readonly TextBlock unsaved = Ui.Text("Not saved", "Quiet");
    private readonly ContentControl body = new() { Focusable = false };
    private WordListText list = new("");
    private WordListView? words;
    private Row? documents;
    /// <summary>The file as it was read or written last. Null while there is none to work on.</summary>
    private string? saved;
    private bool saving, refreshing;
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

        colour = Ui.Button("", () => RecordControl.Menu(colour!, ClassMenu.Colours(Class)));
        icon = Ui.Button("Icon", () => RecordControl.Menu(icon!, ClassMenu.IconsOf(Class)));
        Paint();
        AutomationProperties.SetName(asText, "As text");
        asText.ToolTip = "Show the whole file as text";
        asText.Click += (_, _) => Switch(asText.Tag is null);
        unsaved.VerticalAlignment = VerticalAlignment.Center;
        var tools = Ui.Across(8, colour, icon, asText, unsaved);
        SetDock(tools.With(new(0, 12, 0, 12)), Dock.Top);
        Children.Add(tools);
        Children.Add(body);

        State();
        _ = Load();
    }

    /// <summary>The dot or icon on the colour button. Again after the colour, the icon or the theme changed.</summary>
    public void Paint()
    {
        var label = new TextBlock { Text = "Colour", Margin = new(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        colour.Content = new StackPanel { Orientation = Orientation.Horizontal, Children = { Ui.Dot(Class, 12), label } };
        var current = ClassColours.Palette[ClassColours.Index(Class)].Name;
        AutomationProperties.SetName(colour, $"Colour of {Class}: {current}");
        colour.ToolTip = $"Colour: {current}";
        var sign = ClassIcons.Of(Class)?.Name ?? "Dot";
        AutomationProperties.SetName(icon, $"Icon of {Class}: {sign}");
        icon.ToolTip = $"Icon: {sign}";
    }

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
        var sources = new TextBox { Text = list.Sources }.Named("Course files");
        sources.TextChanged += (_, _) => { list.SetSources(sources.Text); State(); };

        var fields = new StackPanel { Margin = new(16) };
        fields.Children.Add(Field("Other names", names, "Comma separated, such as a course code. File names and calendar events with one of these belong to this class."));
        fields.Children.Add(Field("About this course", about, "One line, used to tell classes apart.").With(new(0, 16, 0, 0)));
        fields.Children.Add(Field("Course folder", Picker(folder, "Course folder", "Choose the course folder"), "Optional. With one, this class gets Instructor and Student labels, copies of its transcripts in that folder, and study notes when they are turned on.").With(new(0, 16, 0, 0)));
        fields.Children.Add(Field("Course files", Picker(sources, "Course files", "Choose the folder with course files"), "Optional. A folder with the syllabus, slides or notes. Refresh from documents looks for new words in it, and changes nothing there.").With(new(0, 16, 0, 0)));
        fields.Children.Add(LanguageField().With(new(0, 16, 0, 0)));
        page.Children.Add(Ui.Card(fields));

        var tutorials = Ui.Switch(list.Tutorials, on => { list.SetTutorials(on); State(); });
        tutorials.IsEnabled = !list.NoClass;
        var event_ = Ui.Switch(list.NoClass, on => { list.SetNoClass(on); tutorials.IsEnabled = !on; State(); });
        page.Children.Add(Ui.Card(
            new Row(Icons.Bell, "Remind me of tutorials too", "The timetable has the lectures of this class. With this on, also its tutorials.", tutorials),
            new Row(Icons.Schedule, "This is not a class", "For recordings of an event, such as a career fair. Nothing is sorted into it by what was said, and it is not offered under Record for class.", event_)).With(new(0, 12, 0, 0)));
        if (Documents() is { } row) page.Children.Add(Ui.Card(row).With(new(0, 12, 0, 0)));

        page.Children.Add(Ui.Text("Words", "SectionTitle"));
        page.Children.Add(Ui.Text("What follows “Misheard as” is always replaced, so list only what is never right in this class. A word on its own helps Lectern tell which class a recording is from.", "Quiet").With(new(0, 0, 0, 12)));
        words = new WordListView(list, State);
        page.Children.Add(words);
        body.Content = new ScrollViewer { Content = page, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
    }

    private Grid Picker(TextBox box, string what, string name)
    {
        var choose = Ui.Button("Choose…", () =>
        {
            var start = box.Text.StartsWith('~') ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) + box.Text[1..] : box.Text;
            if (shell.PickFolder($"{what} of {Class}", start.Replace('/', '\\')) is { } picked) box.Text = picked;
        }).Named(name);
        var line = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto } } };
        line.Children.Add(box.With(new(0, 0, 8, 0)));
        line.Children.Add(choose.At(1));
        return line;
    }

    private StackPanel LanguageField()
    {
        var models = ModelLanguages.Of(shell.S.Paths, shell.S.Settings.Current);
        var box = new ComboBox { Width = 220, HorizontalAlignment = HorizontalAlignment.Left }.Named("Language");
        // Also one the models don't know, when the list names it.
        foreach (var code in models.Offered.Append(list.Language).Distinct())
        {
            var item = new ComboBoxItem { Content = ClassLanguage.Name(code), Tag = code };
            box.Items.Add(item);
            if (code == list.Language) box.SelectedItem = item;
        }
        var field = Field("Language", box, models.About(list.Language));
        var hint = (TextBlock)field.Children[^1];
        void Warn() => hint.SetResourceReference(TextBlock.ForegroundProperty, models.Warning(list.Language) == "" ? "TextFillColorSecondaryBrush" : "SystemFillColorCautionBrush");
        Warn();
        box.SelectionChanged += (_, _) =>
        {
            if (box.SelectedItem is not ComboBoxItem { Tag: string code }) return;
            list.SetLanguage(code);
            hint.Text = models.About(code);
            Warn();
            State();
        };
        return field;
    }

    // MARK: words from documents

    private Row? Documents()
    {
        if (shell.S.Courses is not { } courses) return null;
        var row = new Row(Icons.Document, "Words from documents", "");
        documents = row;
        var refresh = Ui.Button("Refresh from documents", () => _ = Refresh(courses));
        refresh.IsEnabled = !refreshing;
        row.Content = refresh;
        _ = About();
        return row;

        async Task About()
        {
            var text = await Task.Run(() => courses.AboutDocuments(Class));
            if (!refreshing) row.About = text;
        }
    }

    private async Task Refresh(ICourses courses)
    {
        if (refreshing || shell.FolderWaits()) return;
        if (Dirty) { shell.Say("Save your changes first, or undo them. Then the new words can be added.", Tone.Warning); return; }
        refreshing = true;
        void Tell(string about) { if (documents is { } row) (row.About, ((Button)row.Content).IsEnabled) = (about, !refreshing); }
        Tell("Reading its documents…");
        var (said, tone) = ("", Tone.Good);
        try { said = await courses.RefreshAsync(Class, progress => Dispatcher.BeginInvoke(() => { if (refreshing) Tell(progress); })); }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            if (e is not CanvasException) Log.Write($"window: {e}");
            (said, tone) = (e.Message, Tone.Warning);
        }
        refreshing = false;
        if (said != "") shell.Say(said, tone);
        // What was typed meanwhile stays. Saving it asks before it replaces the new words.
        if (Dirty) Tell(said);
        else await Load();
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
        if (saving || saved is null || words?.Commit() == false || !Dirty || shell.FolderWaits()) return;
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
            var before = ClassLanguage.Code(ListText.Directive(saved, "@language"));
            saved = text.ReplaceLineEndings("\n");
            shell.Say(list.Language == before ? "Saved."
                : $"Saved. New recordings of {Class} are transcribed in {ClassLanguage.Name(list.Language)}. Drafts that still wait for the accurate version are made again. Finished transcripts stay as they are.", Tone.Good);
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
