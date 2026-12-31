// The words of one list as rows, by where they are from: add at the top, change and remove in place, a filter when
// there are many.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class WordListView : StackPanel
{
    private const int Many = 8;
    private readonly WordListText list;
    private readonly Action changed;
    private readonly TextBox word = new TextBox().Named("Right word"), heard = new TextBox().Named("Misheard as"), filter = new TextBox().Named("Find a word");
    private readonly TextBlock wrong = Ui.Text("", "Quiet", "SystemFillColorCriticalBrush"), none = Ui.Text("No word matches.", "Quiet");
    private readonly StackPanel find = new() { Margin = new(0, 12, 0, 0) };
    private readonly StackPanel rows = new() { Margin = new(0, 12, 0, 0) };
    private readonly List<(TextBlock? Head, Border Card, List<(FrameworkElement Row, int At)> Rows)> groups = [];
    private int editing = -1;
    private TextBox? editWord, editHeard;

    public WordListView(WordListText list, Action changed)
    {
        (this.list, this.changed) = (list, changed);
        var add = Ui.Button("Add", () => Add(), icon: Icons.Add).Named("Add word");
        add.VerticalAlignment = VerticalAlignment.Bottom;
        Children.Add(Fields(Field("Right word", word), Field("Misheard as (comma separated)", heard), add));
        wrong.Visibility = Visibility.Collapsed;
        System.Windows.Automation.AutomationProperties.SetLiveSetting(wrong, System.Windows.Automation.AutomationLiveSetting.Assertive);
        Children.Add(wrong.With(new(0, 4, 0, 0)));
        find.Children.Add(Ui.Text("Find a word", "Quiet").With(new(0, 0, 0, 4)));
        find.Children.Add(filter);
        Children.Add(find);
        Children.Add(rows);
        Children.Add(none.With(new(0, 8, 0, 0)));
        foreach (var box in new[] { word, heard })
        {
            box.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Add(); } };
            box.TextChanged += (_, _) => changed();
        }
        filter.TextChanged += (_, _) => Filter();
        Fill();
    }

    /// <summary>Something is typed that is not on the list yet.</summary>
    public bool Pending => word.Text.Trim() != "" || heard.Text.Trim() != ""
        || (editing >= 0 && list.Words[editing] is var e && (editWord!.Text.Trim() != e.Word || string.Join(", ", WordListText.Heard(editHeard!.Text)) != string.Join(", ", e.Heard)));

    /// <summary>Puts what is typed on the list. False: something is wrong with it, and the view says what.</summary>
    public bool Commit()
    {
        if (editing >= 0 && !Done()) return false;
        return (word.Text.Trim() == "" && heard.Text.Trim() == "") || Add();
    }

    private static Grid Fields(FrameworkElement first, FrameworkElement second, FrameworkElement end)
    {
        var grid = new Grid { ColumnDefinitions = { new() { Width = new(2, GridUnitType.Star) }, new() { Width = new(3, GridUnitType.Star) }, new() { Width = GridLength.Auto } } };
        grid.Children.Add(first.With(new(0, 0, 8, 0)));
        grid.Children.Add(second.With(new(0, 0, 8, 0)).At(1));
        grid.Children.Add(end.At(2));
        return grid;
    }

    private static StackPanel Field(string label, TextBox box)
    {
        var text = Ui.Text(label, "Quiet").With(new(0, 0, 0, 4));
        text.VerticalAlignment = VerticalAlignment.Bottom;
        return new StackPanel { Children = { text, box }, VerticalAlignment = VerticalAlignment.Bottom };
    }

    private void Wrong(string? problem)
    {
        wrong.Text = problem ?? "";
        wrong.Visibility = problem is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private bool Add()
    {
        var problem = list.Problem(word.Text);
        Wrong(problem);
        if (problem is not null) { word.Focus(); return false; }
        list.Add(word.Text, heard.Text);
        word.Clear();
        heard.Clear();
        filter.Clear();
        Fill();
        changed();
        word.Focus();
        return true;
    }

    private bool Done()
    {
        var problem = list.Problem(editWord!.Text, editing);
        Wrong(problem);
        if (problem is not null) { editWord.Focus(); return false; }
        var was = list.Words[editing];
        // An entry that was only looked at keeps its line as it is written.
        if (editWord.Text.Trim() != was.Word || !WordListText.Heard(editHeard!.Text).SequenceEqual(was.Heard)) list.Change(editing, editWord.Text, editHeard!.Text);
        Close(editing);
        return true;
    }

    private void Close(int focus)
    {
        editing = -1;
        Wrong(null);
        Fill(focus, "Edit ");
        changed();
    }

    private void Edit(int at)
    {
        if (editing >= 0 && !Done()) return;
        editing = at;
        Fill();
    }

    private void Remove(int at)
    {
        if (editing >= 0 && editing != at && !Done()) return;
        editing = -1;
        list.Remove(at);
        Fill(Math.Min(at, list.Words.Count - 1), "Remove ");
        changed();
    }

    private void Fill(int focus = -1, string button = "")
    {
        var words = list.Words;
        find.Visibility = words.Count > Many ? Visibility.Visible : Visibility.Collapsed;
        rows.Children.Clear();
        groups.Clear();
        var sources = words.Select((entry, at) => (Entry: entry, At: at)).GroupBy(w => w.Entry.Source).OrderBy(g => g.Key != TermSource.Hand).ThenBy(g => g.Key).ToList();
        foreach (var source in sources)
        {
            // A list that is all typed by hand needs no heading.
            var head = sources.Count == 1 && source.Key == TermSource.Hand ? null
                : Ui.Text(source.Key switch { TermSource.Syllabus => "From the syllabus and course files", TermSource.Canvas => "From Canvas documents", _ => "Typed by hand" }, "Quiet").With(new(0, groups.Count == 0 ? 0 : 16, 0, 6));
            var made = source.Select(w => (Row: Row(w.Entry, w.At), w.At)).ToList();
            var card = Ui.Card([.. made.Select(m => m.Row)]);
            if (head is not null) rows.Children.Add(head);
            rows.Children.Add(card);
            groups.Add((head, card, made));
        }
        if (groups.Count == 0) rows.Children.Add(Ui.Text("No words yet. Add the names it gets wrong.", "Quiet"));
        Filter();
        if (focus < 0) return;
        Dispatcher.BeginInvoke(() =>
        {
            var name = button + list.Words.ElementAtOrDefault(focus)?.Word;
            var at = Buttons(rows).FirstOrDefault(b => System.Windows.Automation.AutomationProperties.GetName(b) == name);
            if (at is not null) at.Focus(); else word.Focus();
        }, System.Windows.Threading.DispatcherPriority.Input);
    }

    /// <summary>The buttons below an element, also before it is drawn.</summary>
    internal static IEnumerable<Button> Buttons(DependencyObject top) =>
        LogicalTreeHelper.GetChildren(top).OfType<DependencyObject>().SelectMany(child => child is Button b ? [b] : Buttons(child));

    private FrameworkElement Row(WordEntry entry, int at)
    {
        if (at == editing)
        {
            editWord = new TextBox { Text = entry.Word }.Named($"Right word of {entry.Word}");
            editHeard = new TextBox { Text = string.Join(", ", entry.Heard) }.Named($"How {entry.Word} was misheard");
            var buttons = Ui.Across(8, Ui.Button("Done", () => Done(), "AccentButtonStyle"), Ui.Button("Cancel", () => Close(at)));
            buttons.HorizontalAlignment = HorizontalAlignment.Right;
            var open = new StackPanel { Margin = new(16, 12, 16, 12), Children = { Fields(Field("Right word", editWord), Field("Misheard as (comma separated)", editHeard), new Border()), buttons.With(new(0, 8, 0, 0)) } };
            foreach (var box in new[] { editWord, editHeard })
            {
                box.TextChanged += (_, _) => changed();
                box.KeyDown += (_, e) =>
                {
                    if (e.Key == Key.Enter) { e.Handled = true; Done(); }
                    if (e.Key == Key.Escape) { e.Handled = true; Close(at); }
                };
            }
            var first = editWord;
            first.Loaded += (_, _) => { first.Focus(); first.SelectAll(); };
            open.Tag = entry;
            return open;
        }
        var line = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } }, Margin = new(16, 8, 8, 8), Tag = entry };
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 12, 0) };
        text.Children.Add(Ui.Text(entry.Word));
        if (entry.Heard.Count > 0) text.Children.Add(Ui.Text("Misheard as " + string.Join(", ", entry.Heard), "Quiet"));
        line.Children.Add(text);
        line.Children.Add(Ui.IconButton(Icons.Edit, $"Edit {entry.Word}", () => Edit(at)).At(1));
        line.Children.Add(Ui.IconButton(Icons.Delete, $"Remove {entry.Word}", () => Remove(at)).At(2));
        return line;
    }

    /// <summary>Rows are hidden, not made again, so typing stays quick.</summary>
    private void Filter()
    {
        var query = filter.Text.Trim();
        var all = 0;
        foreach (var (head, card, made) in groups)
        {
            var shown = 0;
            var lines = ((StackPanel)card.Child).Children;   // a line lies between two rows
            for (var i = 0; i < made.Count; i++)
            {
                var entry = (WordEntry)made[i].Row.Tag;
                var fits = made[i].At == editing || query == "" || find.Visibility != Visibility.Visible
                    || entry.Heard.Append(entry.Word).Any(w => w.Contains(query, StringComparison.CurrentCultureIgnoreCase));
                made[i].Row.Visibility = fits ? Visibility.Visible : Visibility.Collapsed;
                if (i > 0) lines[i * 2 - 1].Visibility = fits && shown > 0 ? Visibility.Visible : Visibility.Collapsed;
                if (fits) shown++;
            }
            card.Visibility = shown > 0 ? Visibility.Visible : Visibility.Collapsed;
            if (head is not null) head.Visibility = card.Visibility;
            all += shown;
        }
        none.Visibility = groups.Count > 0 && all == 0 ? Visibility.Visible : Visibility.Collapsed;
    }
}
