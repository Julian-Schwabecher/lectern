// Below the week: classes without a recording as a month, this one or the last; the list of classes; where the times are from.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

internal static class MissedClasses
{
    private static DateTime First(DateTime day) => new(day.Year, day.Month, 1);

    /// <summary>The month, with the classes of the chosen day under it. Null when nothing is missed.</summary>
    public static StackPanel? Month(IShell shell, ScheduleState state, Action again)
    {
        var all = shell.S.Schedule.Missed;
        if (all.Count == 0) return null;
        var now = First(Clock.Today);
        var month = state.MissedMonth ?? First(all[^1].Start);
        if (month < now.AddMonths(-1)) month = now.AddMonths(-1);
        if (month > now) month = now;
        var here = all.Where(s => First(s.Start) == month).ToList();
        var day = state.MissedDay is { } chosen && First(chosen) == month ? chosen : here.Count > 0 ? here[^1].Start.Date : month == now ? Clock.Today : month;

        var title = Ui.Text(Format.Stamp(month, "MMMM yyyy"), "Strong");
        title.VerticalAlignment = VerticalAlignment.Center;
        var count = Ui.Text(here.Count == 0 ? "None missed" : $"{here.Count} missed", "Quiet");
        count.VerticalAlignment = VerticalAlignment.Center;
        void Move(int by) { (state.MissedMonth, state.MissedDay) = (month.AddMonths(by), null); again(); }
        var back = Ui.IconButton(Icons.Left, "Previous month", () => Move(-1));
        var on = Ui.IconButton(Icons.Right, "Next month", () => Move(1));
        (back.IsEnabled, on.IsEnabled) = (month > now.AddMonths(-1), month < now);
        var head = new Grid { Margin = new(16, 10, 10, 4), ColumnDefinitions = { new(), new() { Width = GridLength.Auto } } };
        head.Children.Add(title);
        head.Children.Add(Ui.Across(8, count, back, on).At(1));

        var grid = new Grid { Margin = new(10, 0, 10, 10), Width = 420, HorizontalAlignment = HorizontalAlignment.Left };
        for (var i = 0; i < 7; i++)
        {
            grid.ColumnDefinitions.Add(new());
            var name = Ui.Text(Format.Stamp(ScheduleWeek.Monday(month).AddDays(i), "ddd"), "Quiet");
            name.HorizontalAlignment = HorizontalAlignment.Center;
            grid.Children.Add(name.With(new(0, 0, 0, 4)).At(i));
        }
        var lead = ((int)month.DayOfWeek + 6) % 7;
        var days = DateTime.DaysInMonth(month.Year, month.Month);
        for (var row = 0; row <= (lead + days - 1) / 7 + 1; row++) grid.RowDefinitions.Add(new() { Height = GridLength.Auto });
        for (var n = 0; n < days; n++)
        {
            var date = month.AddDays(n);
            grid.Children.Add(Day(date, here.Count(s => s.Start.Date == date), date == day, () => { (state.MissedMonth, state.MissedDay) = (month, date); again(); })
                .At((lead + n) % 7, (lead + n) / 7 + 1));
        }

        var rows = new List<UIElement> { new StackPanel { Children = { head, grid } } };
        var classes = here.Where(s => s.Start.Date == day).ToList();
        if (classes.Count == 0) rows.Add(new Row(Icons.Schedule, Format.Stamp(day, "ddd, MMM d"), "No missed classes on this day"));
        else rows.AddRange(classes.Select(s => Row(shell, s)));
        return new StackPanel
        {
            Children =
            {
                Ui.Text("Classes without a recording", "SectionTitle"), Ui.Card([.. rows]),
                Ui.Text("If a classmate has one, drop it on the class. This month and last month are kept.", "Quiet").With(new(0, 8, 0, 0)),
            },
        };
    }

    private static Button Day(DateTime date, int missed, bool chosen, Action pick)
    {
        var ahead = date > Clock.Today;
        var number = Ui.Text($"{date.Day}", missed > 0 ? "Strong" : "Body", ahead || missed == 0 ? "TextFillColorSecondaryBrush" : null);
        number.HorizontalAlignment = HorizontalAlignment.Center;
        var dot = new Ellipse { Width = 5, Height = 5, Margin = new(0, 1, 0, 0), HorizontalAlignment = HorizontalAlignment.Center, Visibility = missed > 0 ? Visibility.Visible : Visibility.Hidden };
        dot.SetResourceReference(Shape.FillProperty, "SystemFillColorCautionBrush");
        var button = new Button
        {
            Content = new StackPanel { Children = { number, dot } }, IsEnabled = !ahead, Margin = new(2), Padding = new(0, 4, 0, 4), MinHeight = 38,
            HorizontalAlignment = HorizontalAlignment.Stretch, BorderThickness = new(chosen ? 1.5 : 0),
        };
        button.SetResourceReference(FrameworkElement.StyleProperty, "SubtleButton");
        if (chosen)
        {
            button.BorderThickness = new(1.5);
            button.SetResourceReference(Control.BorderBrushProperty, "AccentFillColorDefaultBrush");
        }
        button.Click += (_, _) => pick();
        AutomationProperties.SetName(button, Format.Stamp(date, "dddd, MMM d") + (missed > 0 ? $", {missed} missed" : "") + (chosen ? ", chosen" : ""));
        return button;
    }

    private static Border Row(IShell shell, Session session)
    {
        var add = Ui.Button("Add recording…", () => _ = shell.AddRecording(session)).Named($"Add a recording of {session.Class}, {Format.Stamp(session.Start, "MMM d, HH:mm")}");
        add.VerticalAlignment = VerticalAlignment.Center;
        var line = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto } }, Margin = new(16, 10, 16, 10) };
        line.Children.Add(Ui.Dot(session.Class).With(new(0, 0, 14, 0)));
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        words.Children.Add(Ui.Text(session.Class));
        words.Children.Add(Ui.Text(Format.Join(Format.Stamp(session.Start, "ddd, MMM d"), Format.Hours(session.Start, session.End), session.Room), "Quiet"));
        line.Children.Add(words.At(1));
        line.Children.Add(add.With(new(12, 0, 0, 0)).At(2));
        return ClassDrop.On(line, session, shell);
    }

    /// <summary>Each class with its code, its times in a week and its rooms.</summary>
    public static StackPanel? List(IShell shell)
    {
        var all = shell.S.Schedule.Classes;
        if (all.Count == 0) return null;
        return new StackPanel
        {
            Children =
            {
                Ui.Text("Class list", "SectionTitle"),
                Ui.Card([.. all.Select(c =>
                {
                    var line = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new() }, Margin = new(16, 10, 16, 10) };
                    line.Children.Add(Ui.Dot(c.Class).With(new(0, 0, 14, 0)));
                    var words = new StackPanel { Children = { Ui.Text(c.Class) } };
                    if (Format.Join(c.Code, c.Times, c.Rooms) is { Length: > 0 } about) words.Children.Add(Ui.Text(about, "Quiet"));
                    line.Children.Add(words.At(1));
                    return line;
                })]),
            },
        };
    }

    /// <summary>Where the class times are from, and how to have others.</summary>
    public static StackPanel Origin(IShell shell)
    {
        var schedule = shell.S.Schedule;
        var follows = schedule.FollowsCalendar;
        var google = shell.S.Google;
        var status = google?.Status;
        var about = follows
            ? status?.Problem ?? (status?.Read is { } read ? $"Read {Format.Inline(Format.When(read))}. Moved and cancelled classes follow by themselves." : "Moved and cancelled classes follow by themselves.")
            : "Lectern names recordings after these classes, and asks to record them.";
        var row = new Row(follows ? Icons.Cloud : Icons.Schedule, schedule.Source is { } from ? $"Class times from {from}" : "Class times that were typed", about);
        if (follows && status?.Problem is not null) row.SetResourceReference(Parts.Row.IconBrushProperty, "SystemFillColorCautionBrush");
        var buttons = new WrapPanel { Margin = new(52, 0, 16, 8) };
        void Add(Button button) => buttons.Children.Add(button.With(new(0, 0, 8, 6)));
        Add(Ui.Button("Paste timetable", () => _ = shell.PasteTimetable()));
        if (status is { HasClient: true } or { Connected: true }) Add(Ui.Button("Google Calendar…", () => _ = shell.ShowGoogle()));
        if (!follows && status is { Connected: true }) Add(Ui.Button("Use Google Calendar…", () => _ = Use(shell)));
        Add(Ui.Button("Clear schedule…", () => _ = Clear(shell)));
        return new StackPanel { Children = { Ui.Text("Where these times are from", "SectionTitle"), Ui.Card(new StackPanel { Children = { row, buttons } }) } };
    }

    private static async Task Use(IShell shell)
    {
        if (shell.S.Google is not { } google) return;
        var had = shell.S.Schedule.Source is { } file ? $"“{file}”" : "The class times you typed";
        if (!await shell.Ask("Use Google Calendar?", $"{had} will be replaced by the class times of your calendar, and moved to the Recycle Bin.", "Use Google Calendar", true)) return;
        await google.RefreshAsync();
        if (google.Status is not { Connected: true, Problem: null, Read: not null }) { shell.Say($"Your timetable stays: {google.Status.Problem ?? "Google Calendar could not be read."}", Tone.Bad); return; }
        try { shell.S.Schedule.UseCalendar(replace: true); }
        catch (Exception e) { shell.Say($"Your timetable stays: {e.Message}", Tone.Bad); }
    }

    private static async Task Clear(IShell shell)
    {
        var from = shell.S.Schedule.FollowsCalendar || shell.S.Schedule.Source is null ? "" : $"“{shell.S.Schedule.Source}” and ";
        if (!await shell.Ask("Clear the class schedule?", $"Lectern forgets {from}the class times it has, and won't ask to record until you add a timetable"
            + (shell.S.Google?.Status.Connected == true ? ", or choose Google Calendar again." : ".") + " Recordings and word lists stay.", "Clear", true)) return;
        try { shell.S.Schedule.Clear(); }
        catch (Exception e) { shell.Say($"The class times could not be cleared: {e.Message}", Tone.Bad); }
    }
}
