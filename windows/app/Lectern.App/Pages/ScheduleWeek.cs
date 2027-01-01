// The week on Schedule: every class as a block in its own colour, at its time. A recorded class opens its transcript. A
// missed one is an outline and takes a recording. The red line is now. Where the days get too narrow, a list by day.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Shapes;
using Lectern.App.Parts;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Pages;

internal enum SlotState { Upcoming, OnNow, Recording, Recorded, Failed, Missed, Past }

/// <summary>One class of the week, with what there is of it.</summary>
internal sealed record Slot(Session Session, string Kind, SlotState State, Lecture? Lecture)
{
    public string Words => State switch
    {
        SlotState.OnNow => "On now",
        SlotState.Recording => "Recording",
        SlotState.Recorded => Lecture is null ? "Recorded, not transcribed yet" : "Recorded",
        SlotState.Failed => "Recorded, but not transcribed: it failed",
        SlotState.Missed => "No recording",
        SlotState.Past => "Over",
        _ => "",
    };
    public string Hours => Format.Hours(Session.Start, Session.End);
    private string Other => Kind.Equals("Lecture", StringComparison.OrdinalIgnoreCase) ? "" : Kind;
    public string Spoken => Comma(Session.Class, $"{Format.Stamp(Session.Start, "dddd")} {Hours}", Session.Room, Other, Words);
    public string Tip => string.Join("\n", new[] { Session.Class, $"{Format.Stamp(Session.Start, "dddd, MMM d")}, {Hours}", Format.Join(Kind, Session.Room), Words }.Where(x => x != ""));
    private static string Comma(params string?[] parts) => string.Join(", ", parts.Where(p => !string.IsNullOrEmpty(p)));
}

internal sealed class ScheduleWeek : Grid
{
    private const double Hour = 56, Gutter = 44, Narrowest = 86, Lane = 84;

    private readonly IShell shell;
    private readonly ScheduleState state;
    private readonly Action add, edit;
    private readonly ContentControl banner = new() { Focusable = false };
    private readonly Grid bar = new() { ColumnDefinitions = { new(), new() { Width = GridLength.Auto } }, RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } } };
    private readonly TextBlock title = Ui.Text("", "Strong");
    private readonly StackPanel actions;
    private readonly Button editing;
    private readonly Grid heads = new();
    private readonly ContentControl body = new() { Focusable = false, MaxWidth = 860, Margin = new(24, 0, 24, 24) };
    private readonly ScrollViewer scroll;
    private readonly List<(Button Button, DateTime Day, Slot Slot)> blocks = [];
    private Grid? now;
    private FrameworkElement? week, missedPart;
    private int first = 9, last = 17;
    /// <summary>What is under each other in the body, and what each part was made from. A part is made again only when that changed.</summary>
    private enum Part { NoClasses, Week, Missed, Classes, Origin }
    private readonly StackPanel parts = new();
    private readonly FrameworkElement?[] made = new FrameworkElement?[5];
    private readonly string?[] madeFrom = new string?[5];
    private string? message, nothing;

    public static DateTime Monday(DateTime day) => day.Date.AddDays(-(((int)day.DayOfWeek + 6) % 7));

    public ScheduleWeek(IShell shell, ScheduleState state, Action add, Action edit)
    {
        (this.shell, this.state, this.add, this.edit) = (shell, state, add, edit);
        foreach (var height in new[] { GridLength.Auto, GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star) })
            RowDefinitions.Add(new() { Height = height });

        title.FontSize = 16;
        title.VerticalAlignment = VerticalAlignment.Center;
        title.MinWidth = 112;   // the arrows stay where they are from week to week
        var moves = Ui.Across(4, title,
            Ui.IconButton(Icons.Left, "Previous week", () => Move(-7)),
            Ui.Button("Today", () => { state.Week = null; Fill(); }, "SubtleButton"),
            Ui.IconButton(Icons.Right, "Next week", () => Move(7)));
        foreach (FrameworkElement part in moves.Children) part.VerticalAlignment = VerticalAlignment.Center;
        actions = Ui.Across(8, Ui.Button("Add timetable…", add), editing = Ui.Button("Edit times…", edit));
        bar.Children.Add(moves);
        bar.Children.Add(actions.At(1));
        bar.SizeChanged += (_, _) => FitBar();

        banner.MaxWidth = heads.MaxWidth = bar.MaxWidth = 860;
        scroll = new() { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        // What stands above the scrolling part lines up with it, with or without a scroll bar.
        // The weekdays go when the week they belong to is scrolled away.
        scroll.ScrollChanged += (_, _) => { Margins(); heads.Opacity = week is { ActualHeight: > 0 } && scroll.VerticalOffset > week.ActualHeight ? 0 : 1; };
        Margins();
        Children.Add(banner.At(0, 0));
        Children.Add(bar.At(0, 1));
        Children.Add(heads.At(0, 2));
        Children.Add(scroll.At(0, 3));
        scroll.SizeChanged += (_, e) => { if (e.WidthChanged) Fill(); };
        PreviewKeyDown += Arrows;
    }

    private void Margins()
    {
        var right = 24 + Math.Max(0, scroll.ActualWidth - scroll.ViewportWidth);
        if (scroll.ViewportWidth <= 0) right = 24;
        banner.Margin = new(24, 4, right, 0);
        bar.Margin = new(24, 4, right, 8);
        heads.Margin = new(24, 0, right, 0);
    }

    /// <summary>The buttons go under the week's name when both do not fit on one line.</summary>
    private void FitBar()
    {
        var narrow = bar.ActualWidth < 480;
        Grid.SetRow(actions, narrow ? 1 : 0);
        Grid.SetColumn(actions, narrow ? 0 : 1);
        actions.Margin = new(0, narrow ? 8 : 0, 0, 0);
    }

    public void ShowMissed()
    {
        if (missedPart is not { IsLoaded: true }) return;
        UpdateLayout();
        scroll.ScrollToVerticalOffset(missedPart.TranslatePoint(new(), body).Y);
    }

    private void Move(int days)
    {
        var to = (state.Week ?? Monday(Clock.Today)).AddDays(days);
        state.Week = to == Monday(Clock.Today) ? null : to;
        Fill();
    }

    public void Fill()
    {
        var s = shell.S;
        var empty = s.Schedule.Times.Count == 0;
        var monday = state.Week ?? Monday(Clock.Today);
        var slots = empty ? [] : Slots(monday);
        var days = Enumerable.Range(0, 7).Select(i => monday.AddDays(i))
            .Where((d, i) => i < 5 || slots.Any(x => x.Session.Start.Date == d)).ToList();
        var widths = days.Select(d => Math.Max(Narrowest, Lay(slots, d).Select(g => g.Lanes).DefaultIfEmpty(1).Max() * Lane)).ToList();
        // From the outside: days that are too wide would widen the body, and a scroll bar that comes and goes must not
        // switch between grid and list for ever.
        var width = Math.Min(body.MaxWidth, scroll.ActualWidth - 48 - 14);
        var list = scroll.ActualWidth > 0 && width < Gutter + widths.Sum();

        Banner(empty);
        // Google Calendar's own times are changed there.
        editing.Visibility = s.Schedule.FollowsCalendar ? Visibility.Collapsed : Visibility.Visible;
        bar.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
        heads.Visibility = empty || list ? Visibility.Collapsed : Visibility.Visible;
        if (empty)
        {
            if (nothing is not null && nothing == $"{s.Google?.Status}") return;
            nothing = $"{s.Google?.Status}";
            NoWeek();
            parts.Children.Clear();
            Array.Clear(made);
            Array.Clear(madeFrom);
            missedPart = null;
            body.Content = Nothing();
            return;
        }
        if (nothing is not null || body.Content is null) (nothing, body.Content) = (null, parts);

        // Nothing new in a part: leave its focus alone, and the scroll position.
        Show(Part.NoClasses, $"{slots.Count == 0}", () => slots.Count > 0 ? null : Ui.Text("No classes this week.", "Quiet").With(new(0, 4, 0, 4)));
        if (!Show(Part.Week, string.Join("\n", [$"{monday} {Clock.Today} {list}", .. slots.Select(x => $"{x}")]), () =>
            {
                var focused = blocks.FirstOrDefault(b => b.Button.IsKeyboardFocused).Slot?.Session;
                NoWeek();
                var end = monday.AddDays(6);
                title.Text = $"{Format.Stamp(monday, "MMM d")} – {Format.Stamp(end, end.Month == monday.Month ? "%d" : "MMM d")}"
                    + (end.Year == Clock.Today.Year ? "" : $", {end.Year}");
                refocus = focused;
                return week = list ? List(days, slots) : Week(days, slots, widths);
            })) PlaceNow();
        // The days of this month that are ahead can't be chosen, so a new day counts too.
        if (Show(Part.Missed, string.Join("\n", [$"{Clock.Today} {state.MissedMonth} {state.MissedDay}", .. s.Schedule.Missed.Select(x => $"{x}")]), () => MissedClasses.Month(shell, state, Fill)))
            missedPart = made[(int)Part.Missed];
        Show(Part.Classes, string.Join("\n", s.Schedule.Classes.Select(x => $"{x}")), () => MissedClasses.List(shell));
        Show(Part.Origin, $"{Clock.Today} {s.Schedule.FollowsCalendar} {s.Schedule.Source} {s.Google?.Status}", () => MissedClasses.Origin(shell));
        if (refocus is { } f && blocks.FirstOrDefault(b => b.Slot.Session.Class == f.Class && b.Slot.Session.Start == f.Start).Button is { } again)
        {
            // Nobody pressed a key: the page stays where it is scrolled to.
            static void Stay(object sender, RequestBringIntoViewEventArgs e) => e.Handled = true;
            again.RequestBringIntoView += Stay;
            again.Focus();
            again.RequestBringIntoView -= Stay;
        }
        refocus = null;
    }

    /// <summary>The class that had the focus when the week was made again.</summary>
    private Session? refocus;

    /// <summary>Makes a part again when what it is made from changed. True: it did.</summary>
    private bool Show(Part part, string now, Func<FrameworkElement?> make)
    {
        var i = (int)part;
        if (madeFrom[i] == now) return false;
        madeFrom[i] = now;
        var had = made[i];
        made[i] = make();
        if (had is not null) parts.Children.Remove(had);
        if (made[i] is { } it) parts.Children.Insert(made.Take(i).Count(p => p is not null), it);
        return true;
    }

    private void NoWeek()
    {
        blocks.Clear();
        heads.Children.Clear();
        heads.ColumnDefinitions.Clear();
        (now, week) = (null, null);
    }

    // MARK: what is in the week

    private List<Slot> Slots(DateTime monday)
    {
        var s = shell.S;
        var lectures = s.Library.Lectures;
        var began = lectures.Min(l => l.StartedAt);   // before the first recording ever, nothing is missed
        var recording = s.Recorder.Status.State == RecorderState.Recording;
        var time = Clock.Now;
        return [.. s.Schedule.Between(monday, monday.AddDays(7)).Select(x =>
        {
            var kind = s.Schedule.Times.FirstOrDefault(t => t.Class == x.Class && t.Day == x.Start.DayOfWeek && t.Start == TimeOnly.FromDateTime(x.Start))?.Kind;
            var lecture = lectures.FirstOrDefault(l => l.Class == x.Class && l.StartedAt >= x.Start.AddMinutes(-15) && l.StartedAt < x.End);
            var on = x.Start <= time && x.End > time;
            var stands = on && recording && s.Recorder.Status.Title == x.Class ? SlotState.Recording
                : x.Start > time ? SlotState.Upcoming
                : lecture is { State: LectureState.Failed } ? SlotState.Failed
                : lecture is not null || x.Recorded ? SlotState.Recorded
                : on ? SlotState.OnNow
                : began is { } b && x.End > b ? SlotState.Missed
                : SlotState.Past;
            return new Slot(x, string.IsNullOrEmpty(kind) ? "Lecture" : char.ToUpper(kind[0]) + kind[1..], stands, lecture);
        })];
    }

    /// <summary>The classes of a day in groups that overlap; in a group, each gets the first free lane.</summary>
    private static List<(DateTime Start, int Lanes, List<(Slot Slot, int Lane)> Classes)> Lay(List<Slot> slots, DateTime day)
    {
        List<(DateTime Start, int Lanes, List<(Slot, int)> Classes)> groups = [];
        List<DateTime> ends = [];
        foreach (var slot in slots.Where(x => x.Session.Start.Date == day).OrderBy(x => x.Session.Start))
        {
            if (groups.Count == 0 || ends.All(e => e <= slot.Session.Start)) { groups.Add((slot.Session.Start, 0, [])); ends.Clear(); }
            var lane = ends.FindIndex(e => e <= slot.Session.Start);
            if (lane < 0) { lane = ends.Count; ends.Add(slot.Session.End); }
            else ends[lane] = slot.Session.End;
            var g = groups[^1];
            g.Classes.Add((slot, lane));
            groups[^1] = (g.Start, ends.Count, g.Classes);
        }
        return groups;
    }

    // MARK: the grid

    private double Y(DateTime at, DateTime day) => 8 + Math.Clamp((at - day).TotalHours - first, 0, last - first) * Hour;

    private Grid Week(List<DateTime> days, List<Slot> slots, List<double> widths)
    {
        first = Math.Max(0, slots.Select(x => x.Session.Start.Hour).Append(9).Min());
        last = Math.Min(24, slots.Select(x => (int)Math.Ceiling((x.Session.End - x.Session.Start.Date).TotalHours)).Append(17).Max());
        var grid = new Grid { Height = 16 + (last - first) * Hour };
        foreach (var into in new[] { grid, heads })
        {
            into.ColumnDefinitions.Add(new() { Width = new(Gutter) });
            foreach (var width in widths) into.ColumnDefinitions.Add(new() { MinWidth = width });
        }
        for (var i = 0; i < days.Count; i++)
        {
            var today = days[i] == Clock.Today;
            if (today)
            {
                heads.Children.Add(Tint(new(8, 8, 0, 0)).At(i + 1));
                grid.Children.Add(Tint(new(0, 0, 8, 8)).At(i + 1));
            }
            var head = Ui.Text(Format.Stamp(days[i], "ddd d"), "Body", today ? "AccentTextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush");
            (head.HorizontalAlignment, head.Margin) = (HorizontalAlignment.Center, new(0, 6, 0, 4));
            if (today) head.FontWeight = FontWeights.SemiBold;
            heads.Children.Add(head.At(i + 1));
        }
        for (var hour = first; hour <= last; hour++)
        {
            var at = 8 + (hour - first) * Hour;
            var line = Ui.Line();
            (line.VerticalAlignment, line.Margin) = (VerticalAlignment.Top, new(0, at, 0, 0));
            Grid.SetColumnSpan(line, days.Count);
            grid.Children.Add(line.At(1));
            if (hour == 24) continue;
            var label = Ui.Text($"{hour:00}:00", "Quiet");
            (label.HorizontalAlignment, label.VerticalAlignment, label.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new(0, at - 8, 6, 0));
            grid.Children.Add(label);
        }
        for (var i = 0; i < days.Count; i++)
        {
            foreach (var group in Lay(slots, days[i]))
            {
                var box = new Grid { VerticalAlignment = VerticalAlignment.Top, Margin = new(2, Y(group.Start, days[i]), 2, 0) };
                for (var n = 0; n < group.Lanes; n++) box.ColumnDefinitions.Add(new());
                foreach (var (slot, lane) in group.Classes)
                {
                    var top = Y(slot.Session.Start, days[i]) - Y(group.Start, days[i]);
                    var button = Block(slot);
                    button.Height = Math.Max(22, Y(slot.Session.End, days[i]) - Y(slot.Session.Start, days[i]) - 1);
                    (button.VerticalAlignment, button.Margin) = (VerticalAlignment.Top, new(0, top + 1, lane < group.Lanes - 1 ? 2 : 0, 0));
                    box.Children.Add(button.At(lane));
                    blocks.Add((button, days[i], slot));
                }
                grid.Children.Add(box.At(i + 1));
            }
            if (days[i] != Clock.Today) continue;
            // The dot is over the class that is on, the line only beside it: across, it would strike out the name.
            var dot = new Ellipse { Width = 7, Height = 7, HorizontalAlignment = HorizontalAlignment.Left };
            var red = new Rectangle { Height = 1.5, VerticalAlignment = VerticalAlignment.Center };
            dot.SetResourceReference(Shape.FillProperty, "RecordBrush");
            red.SetResourceReference(Shape.FillProperty, "RecordBrush");
            var busy = blocks.Any(b => b.Day == Clock.Today && b.Slot.State is SlotState.OnNow or SlotState.Recording);
            if (busy) (red.Width, red.HorizontalAlignment) = (0, HorizontalAlignment.Left);
            now = new() { Height = 7, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false, Children = { red, dot } };
            Panel.SetZIndex(now, 1);
            grid.Children.Add(now.At(i + 1));
        }
        PlaceNow();
        return grid;
    }

    private static Border Tint(CornerRadius corners)
    {
        var tint = new Border { CornerRadius = corners, Opacity = 0.07 };
        tint.SetResourceReference(Border.BackgroundProperty, "AccentFillColorDefaultBrush");
        return tint;
    }

    private void PlaceNow()
    {
        if (now is null) return;
        var hours = (Clock.Now - Clock.Today).TotalHours;
        now.Visibility = hours >= first && hours <= last ? Visibility.Visible : Visibility.Collapsed;
        now.Margin = new(0, Y(Clock.Now, Clock.Today) - 3.5, 0, 0);
    }

    private static readonly ControlTemplate face = (ControlTemplate)XamlReader.Parse("""
        <ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="Button">
            <Grid Background="Transparent">
                <ContentPresenter />
                <Border x:Name="Over" CornerRadius="6" Background="{DynamicResource SubtleFillColorSecondaryBrush}" Visibility="Collapsed" IsHitTestVisible="False" />
            </Grid>
            <ControlTemplate.Triggers>
                <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Over" Property="Visibility" Value="Visible" /></Trigger>
            </ControlTemplate.Triggers>
        </ControlTemplate>
        """);

    private Button Block(Slot slot)
    {
        var cls = slot.Session.Class;
        var faded = slot.State == SlotState.Past;
        var missed = slot.State == SlotState.Missed;
        var content = new Grid();
        // The hour lines stop at a class instead of running through its name.
        var back = new Border { CornerRadius = new(6) };
        back.SetResourceReference(Border.BackgroundProperty, "PaneBrush");
        content.Children.Add(back);
        var fill = slot.State switch { SlotState.OnNow or SlotState.Recording => 0.32, SlotState.Missed => 0, SlotState.Past => 0.07, _ => 0.17 };
        content.Children.Add(new Border
        {
            CornerRadius = new(6), Background = ClassColours.Of(cls, fill),
            BorderThickness = new(missed ? 0 : 3.5, 0, 0, 0), BorderBrush = ClassColours.Of(cls, faded ? 0.4 : 1),
        });
        if (missed)
            content.Children.Add(new Rectangle { RadiusX = 6, RadiusY = 6, Stroke = ClassColours.Of(cls), StrokeThickness = 1, StrokeDashArray = [3, 2.5] });

        var sign = slot.State switch { SlotState.Recorded when slot.Lecture is not null => Icons.Document, SlotState.Failed => Icons.Warning, SlotState.Recording => Icons.Record, _ => "" };
        var lines = new ScheduleLines { Margin = new(8, 3, 4, 1) };
        var name = Ui.Text(cls, "Quiet", faded ? "TextFillColorSecondaryBrush" : "TextFillColorPrimaryBrush");
        (name.FontWeight, name.TextWrapping, name.TextTrimming, name.MaxHeight) = (FontWeights.SemiBold, TextWrapping.WrapWithOverflow, TextTrimming.CharacterEllipsis, 34);
        name.Margin = new(0, 0, sign == "" ? 0 : 13, 0);
        lines.Children.Add(name);
        foreach (var words in missed ? new[] { "No recording", slot.Hours } : [slot.Hours, slot.Session.Room ?? ""])
        {
            if (words == "") continue;
            var line = Ui.Text(words, "Quiet");
            (line.TextWrapping, line.TextTrimming) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis);
            lines.Children.Add(line);
        }
        content.Children.Add(lines);
        if (sign != "")
        {
            var icon = Ui.Icon(sign, 11, slot.State == SlotState.Recording ? "RecordTextBrush" : null);
            (icon.HorizontalAlignment, icon.VerticalAlignment, icon.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new(0, 6, 5, 0));
            content.Children.Add(icon);
        }
        var button = new Button { Template = face, Content = content, HorizontalContentAlignment = HorizontalAlignment.Stretch, HorizontalAlignment = HorizontalAlignment.Stretch };
        return Wire(button, slot);
    }

    private Button Wire(Button button, Slot slot)
    {
        button.ToolTip = slot.Tip;
        button.Cursor = Cursors.Hand;
        button.SetResourceReference(FocusVisualStyleProperty, "DefaultControlFocusVisualStyle");
        AutomationProperties.SetName(button, slot.Spoken);
        button.Click += (_, _) => _ = Open(slot);
        return button;
    }

    // MARK: the list by day, for a narrow window

    private StackPanel List(List<DateTime> days, List<Slot> slots)
    {
        var all = new StackPanel();
        foreach (var day in days)
        {
            var here = slots.Where(x => x.Session.Start.Date == day).OrderBy(x => x.Session.Start).ToList();
            if (here.Count == 0) continue;
            var head = Ui.Text(Format.Stamp(day, "dddd, MMM d") + (day == Clock.Today ? " · Today" : ""), "SectionTitle",
                day == Clock.Today ? "AccentTextFillColorPrimaryBrush" : null);
            if (all.Children.Count == 0) head.Margin = new(0, 8, 0, 8);
            all.Children.Add(head);
            all.Children.Add(Ui.Card([.. here.Select(slot =>
            {
                var button = Line(slot);
                blocks.Add((button, day, slot));
                return button;
            })]));
        }
        return all;
    }

    private Button Line(Slot slot)
    {
        var faded = slot.State is SlotState.Past;
        var line = new Grid { ColumnDefinitions = { new() { Width = new(52) }, new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto } } };
        var time = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        time.Children.Add(Ui.Text(Format.Stamp(slot.Session.Start, "HH:mm"), "Body", faded ? "TextFillColorSecondaryBrush" : null));
        time.Children.Add(Ui.Text(Format.Stamp(slot.Session.End, "HH:mm"), "Quiet"));
        line.Children.Add(time);
        var dot = Ui.Dot(slot.Session.Class).With(new(0, 0, 14, 0));
        if (slot.State == SlotState.Missed)
        {
            if (dot is Ellipse ring)
            {
                (ring.Stroke, ring.StrokeThickness, ring.Fill) = (ClassColours.Of(slot.Session.Class), 1.2, Brushes.Transparent);
                ring.StrokeDashArray = [2, 1.6];
            }
            else dot.Opacity = 0.45;   // an icon, or a dot with the room of one
        }
        line.Children.Add(dot.At(1));
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        words.Children.Add(Ui.Text(slot.Session.Class, "Body", faded ? "TextFillColorSecondaryBrush" : null));
        words.Children.Add(Ui.Text(Format.Join(slot.Kind, slot.Session.Room), "Quiet"));
        line.Children.Add(words.At(2));
        var state = slot.State == SlotState.Failed ? "Failed" : slot.State == SlotState.Recorded && slot.Lecture is null ? "Recorded" : slot.Words;
        var end = Ui.Text(state, "Quiet", slot.State is SlotState.OnNow or SlotState.Recording ? "AccentTextFillColorPrimaryBrush" : null).With(new(12, 0, 0, 0));
        end.VerticalAlignment = VerticalAlignment.Center;
        line.Children.Add(end.At(3));
        var button = new Button { Content = line, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        button.SetResourceReference(StyleProperty, "WideButton");
        return Wire(button, slot);
    }

    private void Arrows(object sender, KeyEventArgs e)
    {
        var at = blocks.FindIndex(b => ReferenceEquals(b.Button, e.OriginalSource));
        if (at < 0 || e.Key is not (Key.Up or Key.Down or Key.Left or Key.Right)) return;
        e.Handled = true;
        var (_, day, slot) = blocks[at];
        Button? to = null;
        if (e.Key is Key.Up or Key.Down)
        {
            var next = at + (e.Key == Key.Up ? -1 : 1);
            if (next >= 0 && next < blocks.Count && blocks[next].Day == day) to = blocks[next].Button;
        }
        else
        {
            var right = e.Key == Key.Right;
            var days = blocks.Select(b => b.Day).Distinct().Where(d => right ? d > day : d < day).Order().ToList();
            if (days.Count > 0)
            {
                var other = right ? days[0] : days[^1];
                to = blocks.Where(b => b.Day == other).MinBy(b => Math.Abs((b.Slot.Session.Start.TimeOfDay - slot.Session.Start.TimeOfDay).Ticks)).Button;
            }
        }
        to?.Focus();
    }

    // MARK: a click

    private async Task Open(Slot slot)
    {
        if (slot is { State: SlotState.Recorded, Lecture: { } lecture }) { shell.OpenLecture(lecture); return; }
        var cls = slot.Session.Class;
        var form = new StackPanel { MinWidth = 300 };
        form.Children.Add(Ui.Text($"{Format.Stamp(slot.Session.Start, "dddd, MMM d")}, {slot.Hours}"));
        form.Children.Add(Ui.Text(Format.Join(slot.Kind, slot.Session.Room), "Quiet").With(new(0, 2, 0, 0)));
        if (slot.Words != "") form.Children.Add(Ui.Text(slot.Words).With(new(0, 12, 0, 0)));
        switch (slot.State)
        {
            case SlotState.Missed or SlotState.Past:
                if (await shell.Show(cls, form, "Add recording…", no: "Close")) await shell.AddRecording(slot.Session);
                break;
            case SlotState.OnNow when shell.S.Recorder.Status.State is RecorderState.Idle or RecorderState.Failed:
                if (await shell.Show(cls, form, "Record", no: "Close")) await shell.Record(cls);
                break;
            case SlotState.Failed or SlotState.Recorded:
                if (await shell.Show(cls, form, "Open Activity", no: "Close")) shell.Go(PageKey.Activity);
                break;
            default:
                if (shell.S.Schedule.FollowsCalendar) { if (await shell.Show(cls, form, "Google Calendar…", no: "Close")) await shell.ShowGoogle(); }
                else if (await shell.Show(cls, form, "Edit times…", no: "Close")) edit();
                break;
        }
    }

    // MARK: around the week

    private void Banner(bool empty)
    {
        var next = $"{empty} {state.Reading} {state.Failed}";
        if (next == message) return;
        message = next;
        if (state.Reading is { } file)
            banner.Content = new Notice(Tone.Info, $"Reading {file}…", "This can take a few seconds. Nothing is saved until you have checked it.",
                Ui.Button("Cancel", () => { state.Run++; state.Reading = null; Fill(); }).Named("Stop reading"));
        else if (state.Failed is { } failed)
        {
            var close = Ui.IconButton(Icons.Close, "Close", () => { state.Failed = null; Fill(); });
            close.FontSize = 12;
            // The empty page has this button right under the message.
            banner.Content = new Notice(Tone.Bad, failed.Title, failed.Text,
                empty ? close : Ui.Across(4, Ui.Button("Enter times by hand…", edit), close));
        }
        else banner.Content = null;
        banner.Visibility = banner.Content is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private FrameworkElement Nothing()
    {
        var main = Ui.Button("Add timetable…", add, "AccentButtonStyle");
        var buttons = new WrapPanel { Margin = new(52, 0, 16, 10) };
        buttons.Children.Add(main.With(new(0, 0, 8, 6)));
        buttons.Children.Add(Ui.Button("Paste timetable", () => _ = shell.PasteTimetable()).With(new(0, 0, 8, 6)));
        if (shell.S.Google?.Status is { HasClient: true } or { Connected: true }) buttons.Children.Add(Ui.Button("Google Calendar…", () => _ = shell.ShowGoogle()).With(new(0, 0, 8, 6)));
        buttons.Children.Add(Ui.Button("Enter times by hand…", edit).With(new(0, 0, 0, 6)));
        var card = Ui.Card(new StackPanel
        {
            Children =
            {
                new Row(Icons.Schedule, "No timetable yet",
                    "With a timetable, recordings are named after your classes, and Lectern asks to record a class you forgot."),
                buttons,
            },
        });
        card.Margin = new(0, 8, 0, 0);
        return new StackPanel { Children = { card, Ui.Text("Or drop it on this window: a photo or screenshot, a PDF, your school's .ics file, or a table. Pictures are read on this PC.", "Quiet").With(new(4, 8, 0, 0)) } };
    }
}

/// <summary>Lines under each other. One that does not fit whole is left out; the tooltip has it all.</summary>
internal sealed class ScheduleLines : Panel
{
    protected override Size MeasureOverride(Size room)
    {
        double width = 0, height = 0;
        foreach (UIElement line in InternalChildren)
        {
            line.Measure(new(room.Width, double.PositiveInfinity));
            (width, height) = (Math.Max(width, line.DesiredSize.Width), height + line.DesiredSize.Height);
        }
        return new(Math.Min(width, room.Width), Math.Min(height, room.Height));
    }

    protected override Size ArrangeOverride(Size size)
    {
        double y = 0;
        var fits = true;
        foreach (UIElement line in InternalChildren)
        {
            fits = fits && (y == 0 || y + line.DesiredSize.Height <= size.Height + 1);
            line.Visibility = fits ? Visibility.Visible : Visibility.Hidden;
            line.Arrange(new(0, y, size.Width, line.DesiredSize.Height));
            y += line.DesiredSize.Height;
        }
        return size;
    }
}
