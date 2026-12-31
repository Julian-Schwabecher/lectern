using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> CalendarCases =>
    [
        new("missed-month", async s =>
        {
            await Week(s);
            s.Check(s.Says("Classes without a recording") && s.Says("October 2026"), "the month of the last missed class");
            s.Check(s.Fakes.Schedule.Missed.Count(m => m.Start.Month == 10) is var n && s.Says($"{n} missed"), "how many");
            ToText(s, "Classes without a recording");
            await s.Press("Previous month");
            s.Check(s.Says("September 2026") && !s.All<Button>().First(b => Stage.NameOf(b) == "Previous month").IsEnabled, "last month, and no further");
            await s.Press("Next month");
            var missed = s.Fakes.Schedule.Missed[^1];
            s.Check(s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b).StartsWith($"Add a recording of {missed.Class}", StringComparison.Ordinal)), "each class takes a recording");
            await s.Window.AddRecording(missed, @"C:\Users\Sam\Downloads\from a friend.m4a");
            await Stage.Settle();
            s.Check(s.Fakes.Library.Done.Contains($"import 1 {missed.Class}") && s.Says($"Added to {missed.Class}"), "a recording for that class");
        }),
        new("class-list", async s =>
        {
            await Week(s);
            ToText(s, "Class list");
            s.Check(s.Says("MATH101 · Mon, Tue, Thu 14:10 · Hall 1130"), "code, times and room of a class");
        }),
        new("clear-schedule", async s =>
        {
            await Week(s);
            await s.Press("Clear schedule…");
            s.Check(s.Says("Clear the class schedule?") && s.Says("“timetable.pdf”"), "it asks, and names the file");
            await s.Press("Cancel");
            s.Check(s.Fakes.Schedule.Times.Count > 0, "Cancel keeps it");
            await s.Press("Clear schedule…");
            await s.Press("Clear");
            s.Check(s.Fakes.Schedule.Times.Count == 0 && s.Says("No timetable yet"), "then there is none");
        }),
        new("schedule-google", async s =>
        {
            s.Fakes.Google.Status = new(true, true, false, Clock.Now.AddMinutes(-12), null);
            s.Fakes.Schedule.UseCalendar(replace: true);
            await Week(s);
            s.Check(s.Says("Class times from Google Calendar") && !s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Edit times…"), "times of the calendar are not edited here");
            ToText(s, "Where these times are from");
        }),
        new("google-keeps-typed", async s =>
        {
            s.Fakes.Google.UseClient("client.json");
            s.Fakes.Schedule.Source = null;   // class times that were typed
            var had = s.Fakes.Schedule.Times;
            await ToSettings(s);
            await s.Press("Connect Google Calendar");
            await s.Press("Connect");
            s.Check(s.Fakes.Google.Status.Connected && s.Fakes.Schedule.Times == had && !s.Fakes.Schedule.FollowsCalendar, "to connect replaces nothing");
            s.Check(s.Says("Your timetable stays in use"), "and it says so");
            await Week(s);
            await s.Press("Use Google Calendar…");
            s.Check(s.Says("The class times you typed will be replaced") && !s.Fakes.Schedule.FollowsCalendar, "it asks first");
            await s.Press("Cancel");
            s.Check(!s.Fakes.Schedule.FollowsCalendar, "Cancel keeps them");
            s.Fakes.Google.Status = s.Fakes.Google.Status with { Problem = "Google Calendar could not be reached." };
            await s.Press("Use Google Calendar…");
            await s.Press("Use Google Calendar");
            s.Check(!s.Fakes.Schedule.FollowsCalendar && s.Says("Your timetable stays"), "nor is it replaced by a calendar that can't be read");
        }),
        new("google-events", async s =>
        {
            s.Fakes.Google.Status = new(true, true, false, Clock.Now, null);
            await Week(s);
            await s.Press("Google Calendar…");
            s.Check(s.Says("Calc with the morning group") && s.Says("Wed 19:00 · Sports hall · Climbing club"), "the repeating events");
            var pick = s.All<ComboBox>().First(b => Stage.NameOf(b) == "Class of Calc with the morning group, Mon 14:10");
            pick.SelectedItem = "Calculus";
            await s.Press("Add Calc with the morning group, Mon 14:10 as a lecture");
            s.Check(s.Fakes.Google.Lectures is [{ ClassName: "Calculus", EventId: "e1" }], "one is a lecture of a class now");
            await s.Press("Add Physics, Fri 11:10 as a lecture");
            await s.Press("Remove Physics");
            s.Check(s.Fakes.Google.Lectures.Count == 1, "and off again");
        }),
        new("google-problem", async s =>
        {
            s.Fakes.Google.Status = new(true, true, false, null, "Google no longer lets Lectern read your calendar. Connect it again.");
            await Week(s);
            await s.Press("Google Calendar…");
            s.Check(s.Says("no longer lets Lectern read") && s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Connect again"), "why, and what to do");
        }),
        new("settings-class-times", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Class times");
            s.Check(s.Says("Lectern comes without one") && s.Says("6 classes, from timetable.pdf"), "without a client Google can't be connected");
            s.All<ComboBox>().Single(b => Stage.NameOf(b) == "When Lectern asks to record").SelectedIndex = 1;
            await Stage.Settle();
            s.Check(s.Fakes.Settings.Current.ReminderMinutes == 2, "the delay is saved");
            await s.Press("Show a sample");
            s.Check(s.Fakes.Samples == 1, "a sample is shown");
        }),
        new("settings-google", async s =>
        {
            s.Fakes.Google.UseClient("client.json");
            await ToSettings(s);
            Scroll(s, "Class times");
            await s.Press("Connect Google Calendar");
            s.Check(s.Says("Connect Google Calendar?") && s.Says("nothing about your recordings is sent"), "it says first what is asked");
            s.Check(!s.Fakes.Google.Status.Connected, "nothing before the answer");
            await s.Press("Connect");
            s.Check(s.Fakes.Google.Status.Connected && s.Says("Connected. Read today"), "connected");
        }),
        new("today-missed", async s =>
        {
            s.Window.Go(PageKey.Today);
            await Stage.Settle();
            s.Check(s.Says("earlier this month have no recording"), "Today counts what was missed");
            await s.Press("Show the classes without a recording");
            s.Check(s.Window.Current == PageKey.Schedule && s.All<ScrollViewer>().Any(v => v.IsVisible && v.VerticalOffset > 100), "and leads to them");
            s.Window.Go(PageKey.Today);
        }),
        new("schedule-pasted", async s =>
        {
            var page = await Week(s);
            await page.Add(new CopiedTimetable(null, null, "MATH 101 Mon 14:00"));
            await Stage.Settle();
            s.Check(s.Fakes.Schedule.Pasted == "MATH 101 Mon 14:00" && s.Says("Is this your week?"), "pasted text is checked before it counts");
            await s.Press("Cancel");
        }),
        new("setup-class-times", async s =>
        {
            s.Fakes.Schedule.Clear();
            await FirstRun(s);
            await ToStep(s, 5);
            s.Check(Radio(s, "Not yet").IsChecked == true && !s.All<RadioButton>().Any(r => r.IsVisible && Stage.NameOf(r) == "Google Calendar"), "not yet, and no calendar that can't be connected");
            Radio(s, "A timetable").IsChecked = true;
            await Stage.Settle();
            s.Check(s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Choose file…"), "a file can be chosen");
        }),
        new("setup-class-times-none", async s =>
        {
            s.Fakes.Schedule.Clear();
            await FirstRun(s);
            await ToStep(s, 5);
            Radio(s, "No classes").IsChecked = true;
            await s.Press("Continue");
            s.Check(s.Fakes.Settings.Current is { ClassTimes: "none", Reminders: false, SetUp: true }, "nothing asks to record classes");
        }),
    ];

    /// <summary>Scrolls the page until these words are at its top.</summary>
    private static void ToText(Stage s, string words)
    {
        var text = s.All<TextBlock>().First(t => t.IsVisible && t.Text == words);
        for (var up = System.Windows.Media.VisualTreeHelper.GetParent(text); up is not null; up = System.Windows.Media.VisualTreeHelper.GetParent(up))
            if (up is ScrollViewer { Content: System.Windows.Media.Visual content } scroll)
            {
                scroll.ScrollToVerticalOffset(text.TransformToAncestor(content).Transform(new()).Y);
                return;
            }
    }
}
