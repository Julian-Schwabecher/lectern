// What Schedule keeps when something changes, and what it has to make again.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static UiCase[] SchedulePartsCases =>
    [
        new("schedule-parts", async s =>
        {
            var page = await Week(s);
            Button? A(Func<string, bool> name) => s.All<Button>().FirstOrDefault(b => b.ToolTip is string tip && tip.Contains('\n') && name(AutomationProperties.GetName(b)));
            var calculus = A(n => n.StartsWith("Calculus, Monday"));
            s.Check(calculus is not null, "the week is there");
            bool Kept() => ReferenceEquals(calculus, A(n => n.StartsWith("Calculus, Monday")));

            // The week stays when only something around it changes.
            var day = s.All<Button>().First(b => b.IsVisible && Stage.NameOf(b).EndsWith(" missed"));
            var name = Stage.NameOf(day);
            await s.Press(name);
            s.Check(s.All<Button>().Any(b => Stage.NameOf(b) == name + ", chosen"), "another day of the month is chosen");
            s.Check(Kept(), "the week is not made again for it");
            s.Fakes.Schedule.Gate = new();
            _ = page.Add(@"C:\Users\Sam\Downloads\timetable.pdf");
            await Stage.Settle();
            s.Check(s.Says("Reading timetable.pdf…") && Kept(), "nor for the line that says it reads");
            await s.Press("Stop reading");
            s.Check(!s.Says("Reading timetable.pdf…") && Kept(), "nor when that goes");
            s.Fakes.Schedule.Gate = null;
            s.Fakes.Google.Status = s.Fakes.Google.Status with { HasClient = true };
            await Refilled(page);
            s.Check(s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Google Calendar…") && Kept(), "a client for Google brings its button");

            // A lecture that is gone: its class is missed now, in the week and in the month.
            var recorded = A(n => n.EndsWith(", Recorded"))!;
            var start = AutomationProperties.GetName(recorded)[..^", Recorded".Length];
            var count = s.Fakes.Schedule.Missed.Count;
            foreach (var lecture in s.Fakes.Library.Lectures.Where(l => l.StartedAt >= Clock.Today.AddDays(-2)).ToList()) s.Fakes.Library.Delete(lecture);
            await Stage.Settle();
            s.Check(A(n => n == start + ", No recording") is not null, "a class whose lecture is gone has no recording");
            s.Check(s.Fakes.Schedule.Missed.Count > count && s.Says($"{s.Fakes.Schedule.Missed.Count(m => m.Start.Month == Clock.Today.Month)} missed"), "and the month counts it");

            // Another room: in the week and in the class list. The class that has the focus keeps it, and the page does not move.
            A(n => n.StartsWith("Calculus, Monday"))!.Focus();
            var scroll = s.All<ScrollViewer>().First(v => v.IsVisible && v.ScrollableHeight > 0 && v.Content is ContentControl);
            scroll.ScrollToEnd();
            await Stage.Settle();
            var at = scroll.VerticalOffset;
            s.Fakes.Schedule.Save([.. s.Fakes.Schedule.Times.Select(t => t.Class == "Calculus" ? t with { Room = "Barn 9" } : t)]);
            await Stage.Settle();
            s.Check(A(n => n.StartsWith("Calculus, Monday") && n.Contains("Barn 9")) is not null, "another room is in the week");
            s.Check(FocusManager.GetFocusedElement(s.Window) is Button kept && AutomationProperties.GetName(kept).Contains("Barn 9"), "the focus stays on the class");
            s.Check(Math.Abs(scroll.VerticalOffset - at) < 1, "and the page where it is");
            s.Check(s.All<TextBlock>().Any(t => t.Text.Contains("MATH101") && t.Text.Contains("Barn 9")), "and in the class list");
            s.Fakes.Schedule.Source = "winter.ics";
            s.Fakes.Schedule.Save(s.Fakes.Schedule.Times);
            await Stage.Settle();
            s.Check(s.Says("Class times from winter.ics"), "another file is named");

            // While another page is shown, and while the window is hidden.
            s.Window.Go(PageKey.Today);
            s.Fakes.Schedule.Save([.. s.Fakes.Schedule.Times.Select(t => t.Class == "Calculus" ? t with { Room = "Barn 10" } : t)]);
            await Stage.Settle();
            s.Window.Go(PageKey.Schedule);
            await Stage.Settle();
            s.Check(A(n => n.StartsWith("Calculus, Monday") && n.Contains("Barn 10")) is not null, "what changed meanwhile is there");

            // Midnight: the next day is today.
            s.Check(A(n => n.StartsWith("Programming, Wednesday") && n.EndsWith("On now")) is not null, "a class is on");
            var now = Clock.Fixed;
            try
            {
                Clock.Fixed = now!.Value.AddDays(1);
                page.Tick();
                await Stage.Settle();
                var tomorrow = Format.Stamp(Clock.Today, "dddd, MMM d");
                s.Check(s.All<Button>().Any(b => b.IsEnabled && Stage.NameOf(b).StartsWith(tomorrow)), "the month lets the new day be chosen");
                s.Check(A(n => n.StartsWith("Programming, Wednesday") && n.EndsWith("No recording")) is not null, "and the class that was on is over");
            }
            finally { Clock.Fixed = now; }
            page.Tick();

            s.Fakes.Schedule.Clear();
            await Stage.Settle();
            s.Check(s.Says("No timetable yet") && !s.Says("Class list"), "cleared times are gone");
            s.Fakes.Schedule.Save(Fakes.Sample.Times);
            await Stage.Settle();
            s.Check(s.Says("Class list") && !s.Says("No timetable yet") && A(n => n.StartsWith("Calculus, Monday")) is not null, "and come back");
        }),
        new("schedule-rows", async s =>
        {
            // Whatever is changed, the rows are those of an editor that is made new from the same times.
            await Week(s);
            var random = new Random(4);
            string[] classes = ["Calculus", "Physics", "Economics", "Philosophy"];
            ClassTime Any() => new(classes[random.Next(4)], (DayOfWeek)random.Next(7), new(8 + random.Next(4), 10), new(13 + random.Next(3), 0), random.Next(3) == 0 ? null : $"Hall {random.Next(3)}",
                random.Next(3) switch { 0 => "lecture", 1 => "Tutorial", _ => "Lab" }, null, null);
            foreach (var review in new[] { true, false })
            {
                var editor = new ScheduleEditor(s.Window, new([.. Enumerable.Range(0, 12).Select(_ => Any())], review), _ => { });
                var times = editor.Draft.Times;
                for (var step = 0; step < 120; step++)
                {
                    var what = step > 100 ? 0 : random.Next(4);   // and at the end down to none
                    if (what == 0 && times.Count > 0) times.RemoveAt(random.Next(times.Count));
                    else if (what == 1 && times.Count > 0) times[random.Next(times.Count)] = Any();
                    else if (what == 2 && times.Count > 0) times.Add(times[random.Next(times.Count)]);   // the same twice
                    else if (times.Count < 20) times.Add(Any());
                    editor.Fill();
                    s.Check(Rows(editor.List) == Rows(new ScheduleEditor(s.Window, new([.. times], review), _ => { }).List), $"the rows after change {step}, with {times.Count} times");
                }
            }
            await s.Press("Edit times…");
            var before = s.All<Button>().First(b => Stage.NameOf(b) == "Change Calculus, Thursday 14:10");
            await s.Press("Remove Calculus, Monday 14:10");
            s.Check(ReferenceEquals(before, s.All<Button>().First(b => Stage.NameOf(b) == "Change Calculus, Thursday 14:10")), "the other rows stay");
            await s.Press("Change Calculus, Thursday 14:10");
            s.Check(s.All<ComboBox>().First(b => b.IsVisible && AutomationProperties.GetName(b) == "Weekday").SelectedItem as string == "Thursday", "and still change their own class");
            await s.Press("Cancel");
        }),
    ];

    /// <summary>After what the page does not hear of by itself: its timer comes.</summary>
    private static async Task Refilled(SchedulePage page) { page.Tick(); await Stage.Settle(); }

    private static string Rows(DependencyObject top) => string.Join("\n", LogicalTreeHelper.GetChildren(top).OfType<DependencyObject>().Select(child =>
        $"{child.GetType().Name} {(child as TextBlock)?.Text} {AutomationProperties.GetName(child)} {(child as FrameworkElement)?.Tag} {(child as FrameworkElement)?.Margin}\n{Rows(child)}"));
}
