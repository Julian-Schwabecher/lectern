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
    private sealed class Line { public required FrameworkElement Row; public required WordEntry Entry; public int At; public bool Open; }
    private sealed record Group(TermSource Source, TextBlock? Head, Border Card, List<Line> Lines) { public UIElementCollection Parts => ((StackPanel)Card.Child).Children; }
    private readonly List<Group> groups = [];
    /// <summary>So many rows are made already. The first are more than fit below the fields above them. The rest of a long list
    /// follows a moment later, a few at a time, so that the class is there at once.</summary>
    private int made = 15;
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
        filter.TextChanged += (_, _) => { if (filter.Text.Trim() != "") Whole(); Filter(); };
        Rows();
        Loaded += (_, _) => More();
    }

    private void More()
    {
        if (made >= list.Words.Count) return;
        Dispatcher.BeginInvoke(() =>
        {
            if (!IsLoaded || made >= list.Words.Count) return;
            made += 30;
            Rows();
            More();
        }, System.Windows.Threading.DispatcherPriority.Background);
    }

    private void Whole()
    {
        if (made >= list.Words.Count) return;
        made = int.MaxValue;
        Rows();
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
        made = int.MaxValue;
        Rows();
        if (focus < 0) return;
        Dispatcher.BeginInvoke(() =>
        {
            var name = button + list.Words.ElementAtOrDefault(focus)?.Word;
            var at = Buttons(rows).FirstOrDefault(b => System.Windows.Automation.AutomationProperties.GetName(b) == name);
            if (at is not null) at.Focus(); else word.Focus();
        }, System.Windows.Threading.DispatcherPriority.Input);
    }

    /// <summary>Brings the rows in line with the list. Those that say the same stay: a long list takes a while to make.</summary>
    private void Rows()
    {
        var words = list.Words;
        find.Visibility = words.Count > Many ? Visibility.Visible : Visibility.Collapsed;
        var sources = words.Select((entry, at) => (Entry: entry, At: at)).GroupBy(w => w.Entry.Source).OrderBy(g => g.Key != TermSource.Hand).ThenBy(g => g.Key).ToList();
        // A list that is all typed by hand needs no heading.
        var headed = sources.Count != 1 || sources[0].Key != TermSource.Hand;
        if (groups.Count == 0 || groups.Count > sources.Count || groups.Where((g, i) => g.Source != sources[i].Key || (g.Head is not null) != headed).Any())
        {
            rows.Children.Clear();
            groups.Clear();
        }
        var left = made;
        for (var i = 0; i < sources.Count && left > 0; i++)
        {
            if (i == groups.Count)
            {
                var head = !headed ? null
                    : Ui.Text(sources[i].Key switch { TermSource.Syllabus => "From the syllabus and course files", TermSource.Canvas => "From Canvas documents", _ => "Typed by hand" }, "Quiet").With(new(0, i == 0 ? 0 : 16, 0, 6));
                groups.Add(new(sources[i].Key, head, Ui.Card(), []));
                if (head is not null) rows.Children.Add(head);
            }
            var these = sources[i].Take(left).ToList();
            left -= these.Count;
            Bring(groups[i], these);
            if (groups[i].Card.Parent is null) rows.Children.Add(groups[i].Card);   // with its rows: one look through the tree, not one for each
        }
        if (groups.Count == 0) rows.Children.Add(Ui.Text("No words yet. Add the names it gets wrong.", "Quiet"));
        Filter();
    }

    /// <summary>Only what lies between the rows that stay at the top and those at the bottom is made anew.</summary>
    private void Bring(Group group, List<(WordEntry Entry, int At)> now)
    {
        var (lines, parts) = (group.Lines, group.Parts);   // a divider lies between two rows, so the row i is the part 2i
        bool Same(Line had, (WordEntry Entry, int At) w) => !had.Open && w.At != editing && had.Entry.Word == w.Entry.Word && had.Entry.Heard.SequenceEqual(w.Entry.Heard);
        int top = 0, end = 0;
        while (top < lines.Count && top < now.Count && Same(lines[top], now[top])) top++;
        while (end < lines.Count - top && end < now.Count - top && Same(lines[^(end + 1)], now[^(end + 1)])) end++;
        for (var i = lines.Count - end - 1; i >= top; i--)
        {
            parts.RemoveAt(i * 2);
            if (parts.Count > 0) parts.RemoveAt(Math.Max(0, i * 2 - 1));
            lines.RemoveAt(i);
        }
        for (var i = top; i < now.Count - end; i++)
        {
            var line = Row(now[i].Entry, now[i].At);
            if (i > 0) parts.Insert(i * 2 - 1, Ui.Line());
            parts.Insert(i * 2, line.Row);
            if (i == 0 && parts.Count > 1) parts.Insert(1, Ui.Line());
            lines.Insert(i, line);
        }
        for (var i = 0; i < lines.Count; i++) lines[i].At = now[i].At;
    }

    /// <summary>The buttons below an element, also before it is drawn.</summary>
    internal static IEnumerable<Button> Buttons(DependencyObject top) =>
        LogicalTreeHelper.GetChildren(top).OfType<DependencyObject>().SelectMany(child => child is Button b ? [b] : Buttons(child));

    private Line Row(WordEntry entry, int at)
    {
        var made = new Line { Row = null!, Entry = entry, At = at, Open = at == editing };   // a row above it can go, so it is asked where it is
        if (made.Open)
        {
            editWord = new TextBox { Text = entry.Word }.Named($"Right word of {entry.Word}");
            editHeard = new TextBox { Text = string.Join(", ", entry.Heard) }.Named($"How {entry.Word} was misheard");
            var buttons = Ui.Across(8, Ui.Button("Done", () => Done(), "AccentButtonStyle"), Ui.Button("Cancel", () => Close(made.At)));
            buttons.HorizontalAlignment = HorizontalAlignment.Right;
            var open = new StackPanel { Margin = new(16, 12, 16, 12), Children = { Fields(Field("Right word", editWord), Field("Misheard as (comma separated)", editHeard), new Border()), buttons.With(new(0, 8, 0, 0)) } };
            foreach (var box in new[] { editWord, editHeard })
            {
                box.TextChanged += (_, _) => changed();
                box.KeyDown += (_, e) =>
                {
                    if (e.Key == Key.Enter) { e.Handled = true; Done(); }
                    if (e.Key == Key.Escape) { e.Handled = true; Close(made.At); }
                };
            }
            var first = editWord;
            first.Loaded += (_, _) => { first.Focus(); first.SelectAll(); };
            made.Row = open;
            return made;
        }
        var line = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } }, Margin = new(16, 8, 8, 8) };
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 12, 0) };
        text.Children.Add(Ui.Text(entry.Word));
        if (entry.Heard.Count > 0) text.Children.Add(Ui.Text("Misheard as " + string.Join(", ", entry.Heard), "Quiet"));
        line.Children.Add(text);
        line.Children.Add(Ui.IconButton(Icons.Edit, $"Edit {entry.Word}", () => Edit(made.At)).At(1));
        line.Children.Add(Ui.IconButton(Icons.Delete, $"Remove {entry.Word}", () => Remove(made.At)).At(2));
        made.Row = line;
        return made;
    }

    /// <summary>Rows are hidden, not made again, so typing stays quick.</summary>
    private void Filter()
    {
        var query = filter.Text.Trim();
        var all = 0;
        foreach (var group in groups)
        {
            var (_, head, card, made) = group;
            var shown = 0;
            var lines = group.Parts;   // a line lies between two rows
            for (var i = 0; i < made.Count; i++)
            {
                var entry = made[i].Entry;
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
