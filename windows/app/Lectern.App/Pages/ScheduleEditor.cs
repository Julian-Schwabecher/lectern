// "Is this your week?" after a timetable was read, and the same for the times there are. Nothing is saved before Save.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Parts;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Pages;

/// <summary>The class times as they are being checked or changed.</summary>
internal sealed class ScheduleDraft
{
    public ScheduleDraft(IReadOnlyList<ClassTime> times, bool review)
    {
        (Times, Review, read) = ([.. times], review, times);
        // A day for all, only where every class has one.
        From = times.Count > 0 && times.All(t => t.From is not null) ? times.Min(t => t.From) : null;
        Until = times.Count > 0 && times.All(t => t.Until is not null) ? times.Max(t => t.Until) : null;
    }

    // As the reader gave them: the schedule knows its own reading by it.
    private readonly IReadOnlyList<ClassTime> read;
    public List<ClassTime> Times { get; }
    /// <summary>Read from a file, not the times there are.</summary>
    public bool Review { get; }
    public bool Replace { get; set; } = true;
    public bool Dirty { get; set; }
    public DateOnly? From { get; private set; }
    public DateOnly? Until { get; private set; }
    private bool fromSet, untilSet;
    public void SetFrom(DateOnly? day) { if (day != From) (From, fromSet, Dirty) = (day, true, true); }
    public void SetUntil(DateOnly? day) { if (day != Until) (Until, untilSet, Dirty) = (day, true, true); }

    /// <summary>What Save keeps. A day that was not touched stays each class's own.</summary>
    public IReadOnlyList<ClassTime> Result(IReadOnlyList<ClassTime> had) => Review && !Replace ? [.. had, .. New(had)] : Mine();

    private List<ClassTime> Mine() => [.. Times.Select(t => t with { From = fromSet ? From : t.From, Until = untilSet ? Until : t.Until })];

    /// <summary>The times to add: without those that are there already, for all of their days.</summary>
    private List<ClassTime> New(IReadOnlyList<ClassTime> had) => [.. Mine().Where(t => !had.Any(o => t.Class == o.Class && t.Day == o.Day && t.Start == o.Start && t.End == o.End
        && (o.From is null || t.From is null || o.From <= t.From) && (o.Until is null || t.Until <= o.Until)))];

    public void Save(ISchedule schedule)
    {
        if (!Review) schedule.Save(Mine());
        else if (Replace) schedule.Save(Mine(), read);
        else if (New(schedule.Times) is { Count: > 0 } added) schedule.Add(added, read);
    }
}

internal sealed class ScheduleEditor : ContentControl
{
    private static readonly DayOfWeek[] week = [DayOfWeek.Monday, DayOfWeek.Tuesday, DayOfWeek.Wednesday, DayOfWeek.Thursday, DayOfWeek.Friday, DayOfWeek.Saturday, DayOfWeek.Sunday];
    private static readonly string[] kinds = ["Lecture", "Tutorial", "Lab", "Seminar", "Other"];

    private readonly IShell shell;
    private readonly Action<bool> leave;
    private readonly StackPanel list = new();
    private readonly Button add;
    public ScheduleDraft Draft { get; }
    /// <summary>The rows, for the tests.</summary>
    internal StackPanel List => list;

    public ScheduleEditor(IShell shell, ScheduleDraft draft, Action<bool> leave)
    {
        (this.shell, Draft, this.leave) = (shell, draft, leave);
        Focusable = false;
        var column = new StackPanel { MaxWidth = 860, Margin = new(24, 4, 24, 24) };
        var title = Ui.Text(draft.Review ? "Is this your week?" : "Class times", "LargeTitle");
        title.FontSize = 20;
        column.Children.Add(title);
        column.Children.Add(Ui.Text(draft.Review ? "Check what was read and correct what is wrong. Nothing is saved until you press Save."
            : "Changes are kept when you press Save.", "Quiet").With(new(0, 4, 0, 0)));

        if (draft.Review && shell.S.Schedule.FollowsCalendar)
            column.Children.Add(Ui.Text("These take the place of the class times from Google Calendar.", "Quiet").With(new(0, 4, 0, 0)));
        else if (draft.Review && shell.S.Schedule.Times.Count > 0)
        {
            var replace = new RadioButton { Content = "Replace the times I have", IsChecked = draft.Replace, GroupName = "had" };
            var more = new RadioButton { Content = "Add to them", IsChecked = !draft.Replace, GroupName = "had" };
            replace.Checked += (_, _) => (draft.Replace, draft.Dirty) = (true, true);
            more.Checked += (_, _) => (draft.Replace, draft.Dirty) = (false, true);
            column.Children.Add(Ui.Text("You have class times already", "SectionTitle"));
            column.Children.Add(new WrapPanel { Children = { replace.With(new(0, 0, 24, 0)), more } });
        }

        column.Children.Add(list);
        add = Ui.Button("Add a class time…", () => _ = Change(-1), icon: Icons.Add);
        column.Children.Add(add.With(new(0, 12, 0, 0)));

        column.Children.Add(Ui.Text("First and last day of classes", "SectionTitle"));
        var days = new WrapPanel();
        days.Children.Add(Day("First day", draft.From, draft.SetFrom));
        days.Children.Add(Day("Last day", draft.Until, draft.SetUntil));
        column.Children.Add(days);
        column.Children.Add(Ui.Text("For all classes. Leave a day empty when there is none.", "Quiet").With(new(0, 4, 0, 0)));

        var save = Ui.Button("Save", () => _ = Save(), "AccentButtonStyle");
        var cancel = Ui.Button("Cancel", () => _ = Cancel());
        save.MinWidth = cancel.MinWidth = 120;
        var foot = new Border
        {
            Child = new Border { Child = Ui.Across(8, save, cancel), MaxWidth = 860, Padding = new(24, 12, 24, 12) },
            BorderThickness = new(0, 1, 0, 0),
        };
        foot.SetResourceReference(Border.BorderBrushProperty, "DividerStrokeColorDefaultBrush");
        // The buttons stay in sight however long the week is.
        var grid = new Grid { RowDefinitions = { new(), new() { Height = GridLength.Auto } } };
        grid.Children.Add(new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false });
        grid.Children.Add(foot.At(0, 1));
        Content = grid;
        void Repaint() => repaint = true;
        Loaded += (_, _) => { ClassColours.Changed += Repaint; Theme.Changed += Repaint; };
        Unloaded += (_, _) => { ClassColours.Changed -= Repaint; Theme.Changed -= Repaint; };
        KeyDown += (_, e) => { if (e.Key == Key.Escape) { e.Handled = true; _ = Cancel(); } };
        Fill();
    }

    private StackPanel Day(string label, DateOnly? day, Action<DateOnly?> set)
    {
        var pick = new DatePicker { SelectedDate = day?.ToDateTime(default), Width = 180, HorizontalAlignment = HorizontalAlignment.Left }.Named(label);
        pick.SelectedDateChanged += (_, _) => set(pick.SelectedDate is { } d ? DateOnly.FromDateTime(d) : null);
        pick.DateValidationError += (_, _) => shell.Say($"Lectern can't read that as the {label.ToLowerInvariant()}. Pick it from the calendar.", Tone.Bad);
        return new StackPanel { Margin = new(0, 0, 16, 8), Children = { Ui.Text(label, "Quiet").With(new(0, 0, 0, 4)), pick } };
    }

    // MARK: the list

    private sealed class Lines<T>(string title)
    {
        public readonly TextBlock Title = Ui.Text(title, "SectionTitle");
        public readonly Border Card = Ui.Card();
        public readonly List<(T Of, Grid Row)> Rows = [];
        private UIElementCollection Under => ((StackPanel)Card.Child).Children;   // a line lies between two rows

        /// <summary>Makes only the rows that are not there yet, and takes out those that are gone.</summary>
        public void Show(IReadOnlyList<T> all, Func<T, Grid> make)
        {
            for (var i = 0; i < all.Count || i < Rows.Count; )
            {
                if (i < all.Count && i < Rows.Count && Equals(Rows[i].Of, all[i])) i++;
                else if (i >= all.Count || Rows.FindIndex(i, r => Equals(r.Of, all[i])) >= 0)
                {
                    Rows.RemoveAt(i);
                    Under.RemoveRange(Math.Max(0, i * 2 - 1), Math.Min(2, Under.Count));
                }
                else
                {
                    var row = make(all[i]);
                    Rows.Insert(i, (all[i], row));
                    if (i > 0) Under.Insert(i * 2 - 1, Ui.Line());
                    Under.Insert(i * 2, row);
                    if (i == 0 && Rows.Count > 1) Under.Insert(1, Ui.Line());
                }
            }
        }
    }

    private Lines<(string Class, string Counts)>? classes;
    private readonly Dictionary<DayOfWeek, Lines<ClassTime>> days = [];
    /// <summary>A colour, an icon or the theme changed: the rows have the old one.</summary>
    private bool repaint;

    internal void Fill()
    {
        if (repaint)
        {
            (classes, repaint) = (null, false);
            days.Clear();
        }
        var times = Draft.Times;
        List<UIElement> shown = [];
        if (times.Count == 0)
            shown.Add(Ui.Card(new Row(Icons.Schedule, "No class times yet", "Add each class once for every day of the week it is on.")).With(new(0, 16, 0, 0)));
        else if (Draft.Review)
        {
            classes ??= new("Classes");
            classes.Show([.. times.GroupBy(t => t.Class).OrderBy(g => g.Key, StringComparer.CurrentCultureIgnoreCase).Select(g => (g.Key, Counts(g)))], c => Found(c.Class, c.Counts));
            shown.AddRange([classes.Title, classes.Card]);
        }
        foreach (var day in week)
        {
            var here = times.Select((t, i) => (Time: t, At: i)).Where(x => x.Time.Day == day).OrderBy(x => x.Time.Start).ToList();
            if (here.Count == 0) { days.Remove(day); continue; }
            if (!days.TryGetValue(day, out var lines)) days[day] = lines = new($"{day}");
            lines.Show([.. here.Select(x => x.Time)], Meeting);
            for (var i = 0; i < here.Count; i++) lines.Rows[i].Row.Tag = here[i].At;   // those after one that is gone moved up
            shown.AddRange([lines.Title, lines.Card]);
        }
        foreach (var gone in list.Children.Cast<UIElement>().Except(shown).ToList()) list.Children.Remove(gone);
        for (var i = 0; i < shown.Count; i++) if (i >= list.Children.Count || list.Children[i] != shown[i]) list.Children.Insert(i, shown[i]);
    }

    /// <summary>"2 lectures, 1 tutorial" a week.</summary>
    private static string Counts(IEnumerable<ClassTime> cls) => string.Join(", ", cls.GroupBy(t => Kind(t.Kind)).OrderBy(g => Array.IndexOf(kinds, g.Key) is var i && i < 0 ? kinds.Length : i)
        .Select(g => g.Key == "Other" ? $"{g.Count()} other" : Format.Count(g.Count(), g.Key.ToLowerInvariant())));

    private static Grid Found(string cls, string counts)
    {
        var line = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto } }, Margin = new(16, 10, 16, 10) };
        line.Children.Add(Ui.Dot(cls).With(new(0, 0, 14, 0)));
        line.Children.Add(Ui.Text(cls).At(1));
        line.Children.Add(Ui.Text(counts, "Quiet").With(new(12, 0, 0, 0)).At(2));
        return line;
    }

    private static string Kind(string? kind) => string.IsNullOrWhiteSpace(kind) ? "Lecture"
        : kinds.FirstOrDefault(k => k.Equals(kind.Trim(), StringComparison.OrdinalIgnoreCase)) ?? char.ToUpper(kind.Trim()[0]) + kind.Trim()[1..];

    private static string Called(ClassTime t) => $"{t.Class}, {t.Day} {Format.Stamp(t.Start)}";

    /// <summary>A row. Its Tag is where its time is in the draft.</summary>
    private Grid Meeting(ClassTime t)
    {
        var line = new Grid
        {
            ColumnDefinitions = { new() { Width = new(52) }, new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } },
            Margin = new(16, 6, 8, 6),
        };
        var time = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        time.Children.Add(Ui.Text(Format.Stamp(t.Start)));
        time.Children.Add(Ui.Text(Format.Stamp(t.End), "Quiet"));
        line.Children.Add(time);
        line.Children.Add(Ui.Dot(t.Class).With(new(0, 0, 14, 0)).At(1));
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        words.Children.Add(Ui.Text(t.Class));
        words.Children.Add(Ui.Text(Format.Join(Kind(t.Kind), t.Room), "Quiet"));
        line.Children.Add(words.At(2));
        line.Children.Add(Ui.IconButton(Icons.Edit, $"Change {Called(t)}", () => _ = Change((int)line.Tag)).At(3));
        line.Children.Add(Ui.IconButton(Icons.Delete, $"Remove {Called(t)}", () => Remove((int)line.Tag)).At(4));
        return line;
    }

    /// <summary>The rows with a meeting each, as they are seen.</summary>
    private IEnumerable<Grid> Rows() => list.Children.OfType<Border>().SelectMany(card => ((StackPanel)card.Child).Children.OfType<Grid>()).Where(g => g.Tag is int);

    /// <summary>After the list was made again, the focus goes back to where the work was.</summary>
    private void Focus(int at, string what)
    {
        UpdateLayout();
        var line = Rows().FirstOrDefault(g => (int)g.Tag == at);
        var button = line?.Children.OfType<Button>().FirstOrDefault(b => AutomationProperties.GetName(b).StartsWith(what));
        (button ?? add).Focus();
    }

    private void Remove(int at)
    {
        var place = Rows().TakeWhile(g => (int)g.Tag != at).Count();
        Draft.Times.RemoveAt(at);
        Draft.Dirty = true;
        Fill();
        var rows = Rows().ToList();
        Focus(rows.Count == 0 ? -1 : (int)rows[Math.Min(place, rows.Count - 1)].Tag, "Remove");
    }

    // MARK: the form

    private async Task Change(int at)
    {
        var was = at < 0 ? null : Draft.Times[at];
        var cls = new ComboBox { IsEditable = true, Text = was?.Class ?? "" };
        foreach (var one in shell.S.Library.Classes.Concat(shell.S.Schedule.Times.Select(t => t.Class)).Concat(Draft.Times.Select(t => t.Class))
                     .Distinct(StringComparer.CurrentCultureIgnoreCase).Order(StringComparer.CurrentCultureIgnoreCase))
            cls.Items.Add(one);
        cls.Text = was?.Class ?? "";
        var day = new ComboBox();
        foreach (var d in week) day.Items.Add($"{d}");
        day.SelectedIndex = Array.IndexOf(week, was?.Day ?? DayOfWeek.Monday);
        var kind = new ComboBox();
        foreach (var k in kinds) kind.Items.Add(k);
        if (!kind.Items.Contains(Kind(was?.Kind))) kind.Items.Add(Kind(was?.Kind));
        kind.SelectedItem = Kind(was?.Kind);
        var start = new TextBox { Text = was is null ? "" : Format.Stamp(was.Start) };
        var end = new TextBox { Text = was is null ? "" : Format.Stamp(was.End) };
        var room = new TextBox { Text = was?.Room ?? "" };

        static StackPanel Field(string label, Control control) =>
            new() { Margin = new(0, 0, 0, 12), Children = { Ui.Text(label, "Quiet").With(new(0, 0, 0, 4)), control.Named(label) } };
        static Grid Pair(StackPanel left, StackPanel right) =>
            new() { ColumnDefinitions = { new(), new() { Width = new(12) }, new() }, Children = { left, right.At(2) } };
        // Three lines, so that what is wrong still shows under them in a small window.
        var form = new StackPanel
        {
            MinWidth = 360,
            Children =
            {
                Pair(Field("Class", cls), Field("Room", room)), Pair(Field("Weekday", day), Field("Kind", kind)),
                Pair(Field("Starts", start), Field("Ends", end)), Ui.Text("A time like 14:00 or 2 pm.", "Quiet").With(new(0, -6, 0, 0)),
            },
        };

        ClassTime? made = null;
        string? Check()
        {
            var name = cls.Text.Trim();
            if (name == "") return "Type the class, like Calculus or MATH101.";
            if (name.IndexOfAny(System.IO.Path.GetInvalidFileNameChars()) >= 0) return "A class name can't have any of these: \\ / : * ? \" < > |";
            if (Time(start, "start", out var from) is { } wrong) return wrong;
            if (Time(end, "end", out var to) is { } also) return also;
            if (to <= from) return "The class has to end after it starts.";
            var place = room.Text.Trim();
            made = new(name, week[day.SelectedIndex], from, to, place == "" ? null : place, (string)kind.SelectedItem,
                was is null ? Draft.From : was.From, was is null ? Draft.Until : was.Until);
            return null;
        }
        if (!await shell.Show(was is null ? "Add a class time" : "Change a class time", form, was is null ? "Add" : "Change", Check) || made is null) return;
        if (at < 0) { Draft.Times.Add(made); at = Draft.Times.Count - 1; }
        else if (made == was) return;
        else Draft.Times[at] = made;
        Draft.Dirty = true;
        Fill();
        Focus(at, "Change");
    }

    private static string? Time(TextBox box, string which, out TimeOnly time)
    {
        var read = ScheduleTime.Read(box.Text);
        time = read ?? default;
        return read is not null ? null
            : box.Text.Trim() == "" ? $"Write the {which} time, like 14:00 or 2 pm."
            : $"Lectern can't read the {which} time “{box.Text.Trim()}”. Write it like 14:00 or 2 pm.";
    }

    // MARK: leaving

    private async Task Save()
    {
        if (Draft.From > Draft.Until) { shell.Say("The last day of classes is before the first.", Tone.Bad); return; }
        if (shell.FolderWaits()) return;
        var times = Draft.Result(shell.S.Schedule.Times);
        if (times.Count == 0 && shell.S.Schedule.Times.Count > 0
            && !await shell.Ask("Remove every class time?", "Recordings are no longer named after your classes, and Lectern stops asking to record.", "Remove", true)) return;
        try { Draft.Save(shell.S.Schedule); }
        catch (Exception e) { shell.Say($"The class times could not be saved: {e.Message}", Tone.Bad); return; }
        shell.Say("Timetable saved.", Tone.Good);
        leave(true);
    }

    private async Task Cancel()
    {
        if (Draft.Dirty && !await shell.Ask("Discard your changes?", "The class times you changed are not saved.", "Discard", true)) return;
        leave(false);
    }
}
