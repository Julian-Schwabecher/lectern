// Settings, Class times: where they are from, the user's own Google Calendar, and when Lectern asks to record.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Lectern.App.Parts;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.App.Pages;

public sealed partial class SettingsPage
{
    partial void Calendars()
    {
        var open = Ui.Button("Open Schedule", () => shell.Go(Main.PageKey.Schedule));
        var times = new Row(Icons.Schedule, "Class times", "", open);

        var delay = new ComboBox { Width = 170 };
        foreach (var minutes in RecordReminder.Delays) delay.Items.Add(minutes == 0 ? "At the start" : $"{minutes} minutes in");
        delay.SelectionChanged += (_, _) => { if (!filling && delay.SelectedIndex >= 0) Save(x => x with { ReminderMinutes = RecordReminder.Delays[delay.SelectedIndex] }); };
        var sample = Ui.Button("Show a sample", () =>
        {
            if (shell.S.SampleReminder?.Invoke() == false) shell.Say("Windows shows no notifications of Lectern's. Turn them on in Windows Settings, System, Notifications.", Tone.Warning, "Open Settings", () => Open.Link("ms-settings:notifications"));
        });
        fills.Add(() =>
        {
            delay.SelectedIndex = Array.IndexOf(RecordReminder.Delays, Now.ReminderMinutes) is >= 0 and var at ? at : Array.IndexOf(RecordReminder.Delays, 10);
            delay.IsEnabled = Now.Reminders;
        });
        var ask = new Row(Icons.Deadline, "When Lectern asks to record", "Once for each class. It makes no sound.", Ui.Across(8, delay, sample));
        AutomationProperties.SetName(delay, ask.Title);

        void Times()
        {
            var s = shell.S.Schedule;
            var n = s.Classes.Count;
            times.About = n == 0 ? "None yet. Add a timetable on Schedule: a photo, a screenshot, a PDF, a calendar file, or its text."
                : $"{Format.Count(n, "class", "classes")}, from {s.Source ?? "what was typed"}.";
        }
        this.Live(a => shell.S.Schedule.Changed += a, a => shell.S.Schedule.Changed -= a, Times);
        if (shell.S.Google is not { } google)
        {
            Section("Class times", times, ask);
            return;
        }

        var account = new Row(Icons.Cloud, "Google Calendar");
        var client = new Row(Icons.Lock, "Google client file", "");
        var choose = Ui.Button("Choose file…", () => ChooseClient(google));
        client.Content = choose;
        void Fill()
        {
            var now = google.Status;
            account.About = now.Problem ?? (now.Busy ? now.Connected ? "Reading your calendar…" : "Waiting for the sign-in in your browser…"
                : !now.Connected ? now.HasClient ? "Class times that move and cancel by themselves." : "Needs a Google client of your own, below. Lectern comes without one."
                : now.Read is { } read ? $"Connected. Read {Format.Inline(Format.When(read))}." : "Connected.");
            account.SetResourceReference(Row.IconBrushProperty, now.Problem is null ? "TextFillColorPrimaryBrush" : "SystemFillColorCriticalBrush");
            var connect = Ui.Button(now.Connected ? "Connect again" : "Connect…", () => _ = Connect(google), "AccentButtonStyle").Named(now.Connected ? "Connect Google Calendar again" : "Connect Google Calendar");
            connect.IsEnabled = now.HasClient && !now.Busy;
            var lectures = Ui.Button("Lectures…", () => _ = shell.ShowGoogle()).Named("Choose lectures from Google Calendar");
            var leave = Ui.Button("Disconnect…", () => _ = Disconnect(google)).Named("Disconnect Google Calendar…");
            account.Content = !now.Connected ? connect : now.Problem is null ? Ui.Across(8, lectures, leave) : Ui.Across(8, connect, leave);
            client.About = now.HasClient ? "In use." : "The .json file that Google Cloud offers for an OAuth client of the type Desktop app.";
            choose.Content = now.HasClient ? "Replace…" : "Choose file…";
            AutomationProperties.SetName(choose, now.HasClient ? "Replace the Google client file…" : "Choose the Google client file…");
        }
        this.Live(a => google.Changed += a, a => google.Changed -= a, Fill);
        Fill();
        Section("Class times", times, ask, account, client);
        Under(GoogleCalendarForm.Asks);
    }

    private void ChooseClient(IGoogleCalendar google)
    {
        var dialog = new OpenFileDialog { Title = "Google client file", Filter = "Google client|*.json" };
        if (dialog.ShowDialog(window) == true) Try(() => google.UseClient(dialog.FileName), "The file can't be used");
    }

    private async Task Connect(IGoogleCalendar google)
    {
        if (!await shell.Ask("Connect Google Calendar?", GoogleCalendarForm.Asks + "\n\nYour browser opens for the sign-in.", "Connect")) return;
        try { if (await GoogleCalendarForm.Connect(shell, google, default)) shell.Say("Google Calendar is connected. " + GoogleCalendarForm.Stays, Tone.Good, "Open Schedule", () => shell.Go(Main.PageKey.Schedule)); }
        catch (Exception e) { shell.Say(e.Message, Tone.Bad); }
    }

    private async Task Disconnect(IGoogleCalendar google)
    {
        if (await shell.Ask("Disconnect Google Calendar?", "The sign-in is forgotten here and at Google, and class times from the calendar are gone. A timetable stays, and so do the lectures you chose.", "Disconnect", danger: true))
            await google.DisconnectAsync();
    }
}
