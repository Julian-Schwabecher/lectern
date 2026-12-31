// Several classes at once: a name, other names and a folder of course files for each, and a word list for all of them.
// Settings has it, and the end of the first-run setup.
using System.Windows;
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class ClassDrafts : StackPanel
{
    private const int Most = 8;

    private sealed class Draft
    {
        public required TextBox Name, Others;
        public required TextBlock Place;
        public required FrameworkElement Row;
        public string Folder = "";
        public bool Blank => Name.Text.Trim() == "" && Others.Text.Trim() == "" && Folder == "";
    }

    private readonly IShell shell;
    private readonly Func<string>? meetings;
    private readonly List<Draft> drafts = [];
    private readonly StackPanel rows = new();
    private readonly TextBlock wrong = Ui.Text("", "Body", "SystemFillColorCriticalBrush"), said = Ui.Text("", "Body");
    private readonly Button add, make;
    private bool busy;

    /// <summary>`meetings`: the folder the setup has just chosen. Without it, the one in use.</summary>
    public ClassDrafts(IShell shell, Func<string>? meetings = null)
    {
        (this.shell, this.meetings) = (shell, meetings);
        add = Ui.Button("Add a class", () => Add(), icon: Icons.Add);
        make = Ui.Button("Make word lists", () => _ = MakeAsync(), "AccentButtonStyle").Named("Make the word lists of these classes");
        System.Windows.Automation.AutomationProperties.SetLiveSetting(wrong, System.Windows.Automation.AutomationLiveSetting.Assertive);
        System.Windows.Automation.AutomationProperties.SetLiveSetting(said, System.Windows.Automation.AutomationLiveSetting.Polite);
        Children.Add(rows);
        Children.Add(wrong.With(new(16, 0, 16, 12)));
        Children.Add(said.With(new(16, 12, 16, 0)));
        Children.Add(Ui.Across(8, add, make).With(new(16, 12, 16, 12)));
        State();
    }

    private void State()
    {
        wrong.Visibility = wrong.Text == "" ? Visibility.Collapsed : Visibility.Visible;
        said.Visibility = said.Text == "" ? Visibility.Collapsed : Visibility.Visible;
        make.Visibility = drafts.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        add.IsEnabled = !busy && drafts.Count < Most;
        make.IsEnabled = rows.IsEnabled = !busy;
    }

    private void Add()
    {
        var n = drafts.Count + 1;
        TextBox name = new TextBox().Named($"Name of class {n}"), others = new TextBox().Named($"Other names of class {n}");
        var place = Ui.Text("No course files", "Quiet");
        (place.TextWrapping, place.TextTrimming, place.ToolTip, place.VerticalAlignment) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, "No course files", VerticalAlignment.Center);
        var fields = new Grid { ColumnDefinitions = { new(), new(), new() { Width = GridLength.Auto } } };
        static StackPanel Field(string label, TextBox box) => new() { Children = { Ui.Text(label, "Quiet").With(new(0, 0, 0, 4)), box } };
        fields.Children.Add(Field("Class name", name).With(new(0, 0, 8, 0)));
        fields.Children.Add(Field("Other names, such as MATH101", others).With(new(0, 0, 8, 0)).At(1));
        var files = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new() }, Margin = new(0, 8, 0, 0) };
        var row = new StackPanel { Margin = new(16, 12, 16, 12), Children = { fields, files } };
        var draft = new Draft { Name = name, Others = others, Place = place, Row = row };
        var remove = Ui.IconButton(Icons.Delete, $"Remove class {n}", () => Remove(draft));
        remove.VerticalAlignment = VerticalAlignment.Bottom;
        fields.Children.Add(remove.At(2));
        files.Children.Add(Ui.Button("Course files…", () =>
        {
            if (shell.PickFolder("A folder with the syllabus, slides or notes", draft.Folder) is not { } picked) return;
            draft.Folder = picked;
            place.Text = picked;
            place.ToolTip = picked;
        }).Named($"Course files of class {n}"));
        files.Children.Add(place.With(new(8, 0, 0, 0)).At(1));
        drafts.Add(draft);
        rows.Children.Add(row);
        (wrong.Text, said.Text) = ("", "");
        State();
        name.Loaded += (_, _) => name.Focus();
    }

    private void Remove(Draft draft)
    {
        drafts.Remove(draft);
        rows.Children.Remove(draft.Row);
        wrong.Text = "";
        State();
        add.Focus();
    }

    /// <summary>Nothing is typed, or its lists are made. False: something is wrong, and it says what.</summary>
    public Task<bool> Finish() => drafts.All(d => d.Blank) ? Task.FromResult(true) : MakeAsync();

    private async Task<bool> MakeAsync()
    {
        if (busy || shell.S.Courses is not { } courses || meetings is null && shell.FolderWaits()) return false;
        var typed = drafts.Where(d => !d.Blank).ToList();
        wrong.Text = typed.Count == 0 ? "Type the name of a class first." : typed.Select(d => Problem(d.Name.Text, typed)).FirstOrDefault(p => p is not null) ?? "";
        if (wrong.Text != "") { State(); return false; }
        (busy, said.Text) = (true, "Making word lists…");
        State();
        var good = false;
        try
        {
            var notes = await courses.StartListsAsync([.. typed.Select(d => new NewClass(d.Name.Text.Trim(), d.Others.Text.ReplaceLineEndings(" ").Trim(), d.Folder))], meetings?.Invoke());
            said.Text = string.Join("\n", notes.Where(n => n.Saved).Select(n => n.Note));
            wrong.Text = string.Join("\n", notes.Where(n => !n.Saved).Select(n => n.Note));
            // What is not on the disk stays here, to try again or to change.
            var left = typed.Zip(notes).Where(t => !t.Second.Saved).Select(t => t.First).ToList();
            foreach (var done in drafts.Except(left).ToList())
            {
                drafts.Remove(done);
                rows.Children.Remove(done.Row);
            }
            good = left.Count == 0;
        }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            (wrong.Text, said.Text) = ($"The word lists were not made: {e.Message}", "");
        }
        busy = false;
        State();
        return good;
    }

    private static string? Problem(string name, List<Draft> all)
    {
        name = name.Trim();
        return name == "" ? "Each class needs a name."
            : !WordLists.IsSafe(name) || name.StartsWith('_') ? $"“{name}” can't be a class name. It can't start with _, end with a dot, or have any of these: \\ / : * ? \" < > |"
            : all.Count(d => WordLists.Fold(d.Name.Text.Trim()) == WordLists.Fold(name)) > 1 ? $"“{name}” is there twice." : null;
    }

    /// <summary>What came of it, for who closes this right away.</summary>
    public string Said => said.Text.Replace('\n', ' ');
}
