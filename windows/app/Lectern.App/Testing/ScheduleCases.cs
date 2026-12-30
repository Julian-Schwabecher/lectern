using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Pages;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static readonly UiCase[] ScheduleCases =
    [
        new("schedule", async s =>
        {
            await Week(s);
            var calculus = Block(s, "Calculus, Monday 14:10–15:00, Hall 1130, No recording");
            calculus.RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(s.Window)!, 0, Key.Right) { RoutedEvent = Keyboard.PreviewKeyDownEvent });
            s.Check(FocusManager.GetFocusedElement(s.Window) is Button b && AutomationProperties.GetName(b).Contains("Tuesday"), "the right arrow goes to the next day");
            FocusManager.SetFocusedElement(s.Window, null);
        }),
        new("schedule-missed", async s =>
        {
            await Week(s);
            await s.Press("Previous week");
            s.Check(s.Says("Oct 5 – 11"), "the week before");
            await s.Press("Calculus, Thursday 14:10–15:00, Hall 1130, Recorded");
            s.Check(s.Window.Current == PageKey.Lectures, "a recorded class opens its transcript");
            s.Window.Go(PageKey.Schedule);
            await Stage.Settle();
            await s.Press("Linear Algebra, Tuesday 09:10–10:00, Hall 1050, No recording");
            s.Check(s.Says("Tuesday, Oct 6, 09:10–10:00"), "a missed class offers a recording");
        }),
        new("schedule-empty", async s =>
        {
            s.Fakes.Settings.Set(x => x with { SetUp = true });
            await Week(s);
            s.Check(s.Says("No timetable yet"), "the empty page");
        }, Empty: true),
        new("schedule-reading", async s =>
        {
            var page = await Week(s);
            s.Fakes.Schedule.Gate = new();
            _ = page.Add(@"C:\Users\Sam\Downloads\timetable.pdf");
            await Stage.Settle();
            s.Check(s.Says("Reading timetable.pdf…"), "it says that it reads");
        }),
        new("schedule-failed", async s =>
        {
            var page = await Week(s);
            await page.Add(@"C:\Users\Sam\Downloads\empty.png");
            await Stage.Settle();
            s.Check(s.Says("No class times were found in empty.png"), "an empty answer is said");
            await page.Add(@"C:\Users\Sam\Downloads\timetable.txt");
            await Stage.Settle();
            s.Check(s.Says("Lectern could not read timetable.txt"), "a failure is said");
        }),
        new("schedule-review", async s =>
        {
            var page = await Week(s);
            var had = s.Fakes.Schedule.Times;
            await page.Add(@"C:\Users\Sam\Downloads\timetable.pdf");
            await Stage.Settle();
            s.Check(s.Says("Is this your week?") && s.Says("2 lectures, 1 lab") && s.Says("3 lectures"), "the classes that were found");
            await s.Press("Remove Calculus, Monday 14:10");
            s.Check(s.Fakes.Schedule.Times == had, "nothing is saved before Save");
            s.All<ScheduleEditor>().Single().UpdateLayout();
            foreach (var scroll in s.All<ScrollViewer>()) scroll.ScrollToTop();
        }),
        new("schedule-edit", async s =>
        {
            await Week(s);
            var had = s.Fakes.Schedule.Times;
            await s.Press("Edit times…");
            await s.Press("Remove Physics, Monday 11:10");
            await s.Press("Cancel");
            s.Check(s.Says("Discard your changes?"), "leaving asks first");
            await s.Press("Discard");
            s.Check(s.Fakes.Schedule.Times == had, "Cancel saves nothing");
            await s.Press("Edit times…");
        }),
        new("schedule-form", async s =>
        {
            var page = await Week(s);
            var whole = s.Fakes.Schedule.Times.Count;
            await page.Add(@"C:\Users\Sam\Downloads\timetable.pdf");
            await Stage.Settle();
            await s.Press("Remove Calculus, Monday 14:10");
            await s.Press("Save");
            s.Check(s.Fakes.Schedule.Times.Count == whole - 1, "Save replaces the times with what was checked");
            var added = new ScheduleDraft(Fakes.Sample.Times, review: true) { Replace = false };
            s.Check(added.Result(s.Fakes.Schedule.Times).Count == whole, "Add to them keeps no time twice");
            s.Fakes.Schedule.Save(Fakes.Sample.Times);
            await Stage.Settle();
            var count = s.Fakes.Schedule.Times.Count;
            await s.Press("Edit times…");
            await s.Press("Change Calculus, Monday 14:10");
            Field(s, "Starts").Text = "2 pm";
            Field(s, "Ends").Text = "1530";
            await s.Press("Change");
            await s.Press("Save");
            var times = s.Fakes.Schedule.Times;
            s.Check(times.Count == count && times.Any(t => t is { Class: "Calculus", Day: DayOfWeek.Monday } && t.Start == new TimeOnly(14, 0) && t.End == new TimeOnly(15, 30)), "the change is saved");
            await s.Press("Edit times…");
            await s.Press("Add a class time…");
        }),
        new("schedule-form-error", async s =>
        {
            foreach (var (typed, hour, minute) in new[] { ("14:00", 14, 0), ("2 pm", 14, 0), ("2:30pm", 14, 30), ("1400", 14, 0), ("930", 9, 30), ("9.05", 9, 5), ("2", 14, 0), ("06:00", 6, 0), ("12 am", 0, 0), ("12:15 p.m.", 12, 15) })
                s.Check(ScheduleTime.Read(typed) == new TimeOnly(hour, minute), $"“{typed}” is {hour}:{minute:00}");
            foreach (var typed in new[] { "", "noon", "25:00", "14:60", "13 pm", "1:2:3" })
                s.Check(ScheduleTime.Read(typed) is null, $"“{typed}” is no time");
            await Week(s);
            await s.Press("Edit times…");
            await s.Press("Change Calculus, Monday 14:10");
            Field(s, "Ends").Text = "13:00";
            await s.Press("Change");
            s.Check(s.Says("The class has to end after it starts."), "an end before the start keeps the form");
            Field(s, "Starts").Text = "after lunch";
            await s.Press("Change");
            s.Check(s.Says("can't read the start time “after lunch”"), "an unreadable time keeps the form");
        }),
        new("schedule-overlap", async s =>
        {
            s.Fakes.Schedule.Save([.. s.Fakes.Schedule.Times,
                new("Economics", DayOfWeek.Monday, new(14, 40), new(16, 0), "West 120", "Tutorial", null, null),
                new("Philosophy", DayOfWeek.Tuesday, new(9, 10), new(10, 0), "Library Annex", "Seminar", null, null),
                new("Programming", DayOfWeek.Saturday, new(10, 0), new(12, 0), "Lab 2", "Lab", null, null)]);
            await Week(s);
            if (s.Small) return;
            s.Window.Width = 640;
            await Stage.Settle();
            s.Check(s.Says("Monday, Oct 12"), "a narrower window turns the week into a list");
            s.Window.Width = 1180;
            await Stage.Settle();
            s.Check(s.Says("Mon 12") && !s.Says("Monday, Oct 12"), "and back into a grid");
        }),
    ];

    private static async Task<SchedulePage> Week(Stage s)
    {
        s.Window.Go(PageKey.Schedule);
        await Stage.Settle();
        return s.All<SchedulePage>().Single();
    }

    private static Button Block(Stage s, string name) => s.All<Button>().First(b => AutomationProperties.GetName(b) == name);
    private static TextBox Field(Stage s, string name) => s.All<TextBox>().First(b => b.IsVisible && AutomationProperties.GetName(b) == name);
}
