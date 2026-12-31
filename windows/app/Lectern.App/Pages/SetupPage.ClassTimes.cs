// The last question of the setup: where class times come from. A timetable is read and checked right here.
using System.IO;
using System.Windows;
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SetupPage
{
    /// <summary>"" a timetable or a calendar, "later" or "none".</summary>
    private string classTimes = "";
    private bool timesAsked;
    private int reads;

    private bool Has => shell.S.Schedule.Times.Count > 0;

    /// <summary>Someone without classes is not asked to record them. A switch that was set by hand stays, unless the answer changed.</summary>
    private bool Asks(Settings now) => classTimes == "none" ? false : now.ClassTimes == "none" || !now.SetUp || now.Reminders;

    private FrameworkElement ClassTimes()
    {
        if (!timesAsked)
        {
            classTimes = Has ? "" : shell.S.Settings.Current.ClassTimes is "none" ? "none" : "later";
            timesAsked = true;
        }
        var google = shell.S.Google;
        var plan = Choice("setup-times", "A timetable", "A photo or screenshot, a PDF, a calendar file from your school, or its text. It is read on this PC.");
        var calendar = Choice("setup-times", "Google Calendar", "Class times that move and cancel by themselves.");
        var later = Choice("setup-times", "Not yet", "Add your class times later, on Schedule.");
        var none = Choice("setup-times", "No classes", "For talks and meetings. Lectern doesn't ask to record them.");
        var state = new StackPanel { Margin = new(0, 12, 0, 0) };
        var follows = shell.S.Schedule.FollowsCalendar;
        (classTimes == "none" ? none : classTimes == "later" ? later : follows ? calendar : plan).IsChecked = true;

        Button choose = null!, paste = null!, connect = null!;
        // A button that is used again must leave the line it was in.
        void Free() { foreach (var button in new[] { choose, paste, connect }) (button.Parent as Panel)?.Children.Remove(button); }
        choose = Ui.Button("Choose file…", () => { if (shell.PickFiles("Add timetable", true, false) is [var file, ..]) _ = Read(Path.GetFileName(file), new(file, null, null)); });
        paste = Ui.Button("Paste", () =>
        {
            if (MainWindow.Copied() is { } copied) _ = Read(copied.File is { } file ? Path.GetFileName(file) : "what you copied", copied);
            else Tell(new Notice(Tone.Warning, "Nothing to paste", "Copy a picture of your timetable, or its text, first."));
        }).Named("Paste a timetable");
        connect = Ui.Button("Connect…", () => _ = Connect()).Named("Connect Google Calendar");

        void Tell(UIElement? what)
        {
            Free();
            state.Children.Clear();
            if (what is not null) state.Children.Add(what);
        }
        void Fill()
        {
            Tell(null);
            if (classTimes != "") return;
            var classes = shell.S.Schedule.Classes;
            if (classes.Count > 0)
                state.Children.Add(Ui.Card(new Row(Icons.Done, $"{Format.Count(classes.Count, "class", "classes")} from {shell.S.Schedule.Source ?? "what was typed"}", string.Join(", ", classes.Select(c => c.Class)))).With(new(0, 0, 0, 8)));
            state.Children.Add(calendar.IsChecked == true ? connect : Ui.Across(8, choose, paste));
            foreach (var button in new[] { choose, paste, connect }) button.HorizontalAlignment = HorizontalAlignment.Left;
        }
        void Pick(string what)
        {
            classTimes = what;
            Fill();
        }
        plan.Checked += (_, _) => Pick("");
        calendar.Checked += (_, _) => Pick("");
        later.Checked += (_, _) => Pick("later");
        none.Checked += (_, _) => Pick("none");
        start = new[] { plan, calendar, later, none }.First(r => r.IsChecked == true);

        async Task Read(string name, CopiedTimetable from)
        {
            var mine = ++reads;
            next.IsEnabled = false;
            Tell(Ui.Text($"Reading {name}…", "Quiet"));
            IReadOnlyList<ClassTime> found = [];
            Notice? problem = null;
            try
            {
                found = await Task.Run(() => SchedulePage.Read(shell, from));
                if (found.Count == 0) problem = new(Tone.Bad, $"No class times were found in {name}", "Try another file, or add the times by hand on Schedule.");
            }
            catch (Exception e) { problem = new(Tone.Bad, $"Lectern could not read {name}", e.Message); }
            if (mine != reads || step != Closing - 1) return;
            next.IsEnabled = true;
            if (problem is null) { Check(new ScheduleDraft(found, review: true)); return; }
            Fill();
            state.Children.Insert(0, problem.With(new(0, 0, 0, 8)));
        }

        async Task Connect()
        {
            if (google is null) return;
            Tell(Ui.Text("Waiting for the sign-in in your browser…", "Quiet"));
            Notice? problem = null;
            try { if (await GoogleCalendarForm.Connect(shell, google, default)) problem = new(Tone.Info, "Google Calendar is connected", GoogleCalendarForm.Stays); }
            catch (Exception e) { problem = new(Tone.Bad, "Google Calendar is not connected", e.Message); }
            if (step != Closing - 1 || classTimes != "") return;
            Fill();
            if (problem is not null) state.Children.Insert(0, problem.With(new(0, 0, 0, 8)));
        }

        failure.Visibility = Visibility.Collapsed;
        failure.Margin = new(0, 12, 0, 0);
        // The same box is used each time this step opens.
        if (failure.Parent is Panel old) old.Children.Remove(failure);
        Fill();
        // Without a Google client nobody can connect, and there is no place here to explain one.
        var about = google?.Status.HasClient == true ? Ui.Text(GoogleCalendarForm.Asks, "Quiet").With(new(0, 12, 0, 0)) : new TextBlock { Visibility = Visibility.Collapsed };
        return Column(Heading("When are your classes?"), Lead("Then recordings are named after your classes, and Lectern can ask to record a class you forgot."),
            google?.Status.HasClient == true ? Ui.Card(plan, calendar, later, none) : Ui.Card(plan, later, none), state, about, failure);
    }

    /// <summary>The same check as on Schedule, in place of the question. Save and Cancel lead back to it.</summary>
    private void Check(ScheduleDraft draft)
    {
        var foot = new UIElement[] { notNow, back, next };
        foreach (var button in foot) button.Visibility = Visibility.Collapsed;
        scroll.Content = new ScheduleEditor(shell, draft, saved =>
        {
            if (saved) classTimes = "";
            Go(Closing - 1);
        });
        scroll.ScrollToTop();
    }
}
