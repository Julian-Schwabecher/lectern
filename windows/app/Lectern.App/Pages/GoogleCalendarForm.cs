// Google Calendar in the window: which of its repeating events are lectures, and of which class.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

internal sealed class GoogleCalendarForm : StackPanel
{
    private readonly IShell shell;
    private readonly IGoogleCalendar google;
    private readonly Row account;
    private readonly StackPanel rows = new();
    private readonly CancellationTokenSource closed = new();
    private IReadOnlyList<RepeatingEvent>? events;
    private string? wrong;
    private bool stays;
    private string shown = "";

    public GoogleCalendarForm(IShell shell, IGoogleCalendar google)
    {
        (this.shell, this.google) = (shell, google);
        MaxWidth = 620;
        MinWidth = 340;
        account = new Row(Icons.Cloud, "Google Calendar");
        Children.Add(Ui.Card(account));
        Children.Add(rows);
        this.Live(a => google.Changed += a, a => google.Changed -= a, Fill);
        Unloaded += (_, _) => closed.Cancel();
        if (google.Status.Connected) _ = Read();
    }

    public const string Stays = "Your timetable stays in use. To take the class times from the calendar instead, choose Use Google Calendar on Schedule.";

    /// <summary>Opens the browser for the sign-in. True: connected, and a timetable that is there stays in use. It is never replaced
    /// here: that is a question of its own, on Schedule.</summary>
    public static async Task<bool> Connect(IShell shell, IGoogleCalendar google, CancellationToken stop)
    {
        try
        {
            await google.ConnectAsync(stop);
            if (google.Status is not { Connected: true, Problem: null }) return false;   // the status says why
            if (shell.S.Schedule is { Times.Count: > 0, FollowsCalendar: false }) return true;
            if (!shell.S.Schedule.FollowsCalendar) shell.S.Schedule.UseCalendar();   // after Clear schedule
        }
        catch (OperationCanceledException) { }
        return false;
    }

    public const string Asks = "Lectern asks Google for the events in your calendars: their titles, times and places. It can't change them, and nothing about your recordings is sent. The sign-in is kept on this PC, encrypted for your Windows account.";

    private async Task Read()
    {
        wrong = null;
        Fill();
        try { events = await google.EventsAsync(closed.Token); }
        catch (OperationCanceledException) { return; }
        catch (Exception e) { wrong = e.Message; }
        Fill();
    }

    private async Task Connect()
    {
        wrong = null;
        try { stays = await Connect(shell, google, closed.Token); }
        catch (Exception e) { wrong = e.Message; Fill(); return; }
        if (google.Status.Connected) await Read();
    }

    private void Fill()
    {
        var now = google.Status;
        var picks = google.Lectures;
        var classes = shell.S.Library.Classes.Concat(shell.S.Schedule.Classes.Select(c => c.Class)).Distinct(StringComparer.CurrentCultureIgnoreCase).Order(StringComparer.CurrentCultureIgnoreCase).ToList();
        var next = $"{now} {wrong} {events?.Count} {string.Join('|', picks)} {string.Join('|', classes)}";
        if (next == shown) return;
        shown = next;

        account.Title = now.Connected ? "Connected" : "Not connected";
        account.About = wrong ?? now.Problem ?? (now.Busy ? now.Connected ? "Reading your repeating events…" : "Waiting for the sign-in in your browser…"
            : !now.Connected ? now.HasClient ? Asks : "Choose your Google client file in Settings, Calendars, first."
            : events is null ? "" : events.Count == 0 ? "No repeating events in the next 8 weeks." : "Choose a repeating event and the class it belongs to." + (stays ? " " + Stays : ""));
        account.SetResourceReference(Row.IconBrushProperty, wrong is null && now.Problem is null ? "TextFillColorPrimaryBrush" : "SystemFillColorCriticalBrush");
        var again = now.Connected && now.Problem is null && wrong is null;
        var button = again ? Ui.Button("Read again", () => _ = Read()) : Ui.Button(now.Connected ? "Connect again" : "Connect", () => _ = Connect(), "AccentButtonStyle");
        button.IsEnabled = !now.Busy && (now.HasClient || now.Connected);
        account.Content = button;

        rows.Children.Clear();
        if (events is { Count: > 0 })
        {
            rows.Children.Add(Ui.Text("Repeating events", "SectionTitle"));
            rows.Children.Add(Ui.Card([.. events.Select(e => Event(e, classes, picks))]));
            rows.Children.Add(Ui.Text(classes.Count == 0 ? "There is no class yet. Add one on Classes, then come back."
                : "An event's title does not have to match the class's name. An event that is called like a class counts by itself.", "Quiet").With(new(0, 8, 0, 0)));
        }
        if (picks.Count == 0) return;
        rows.Children.Add(Ui.Text("Lectures", "SectionTitle"));
        rows.Children.Add(Ui.Card([.. picks.Select(p =>
        {
            var remove = Ui.Button("Remove", () => Try(() => google.Remove(p))).Named($"Remove {p.Title}");
            return new Row(Icons.Schedule, p.ClassName, p.Title, remove);
        })]));
    }

    private StackPanel Event(RepeatingEvent one, List<string> classes, IReadOnlyList<LecturePick> picks)
    {
        var pick = new ComboBox { Width = 170 }.Named($"Class of {one.Title}, {one.When}");
        foreach (var cls in classes) pick.Items.Add(cls);
        var chosen = picks.FirstOrDefault(p => p.EventId == one.EventId)?.ClassName;
        pick.SelectedItem = chosen ?? classes.FirstOrDefault(c => one.Title.Contains(c, StringComparison.CurrentCultureIgnoreCase)) ?? classes.FirstOrDefault();
        pick.IsEnabled = classes.Count > 0;
        var add = Ui.Button("Add as lecture", () => { if (pick.SelectedItem is string cls) Try(() => google.Add(one, cls)); }).Named($"Add {one.Title}, {one.When} as a lecture");
        add.IsEnabled = classes.Count > 0;
        var controls = Ui.Across(8, pick, add);
        controls.Margin = new(16, 0, 16, 10);
        controls.HorizontalAlignment = HorizontalAlignment.Right;
        return new StackPanel { Children = { new Row(Icons.Retry, one.Title, Format.Join(one.When, one.Room, one.CalendarName)) { MinHeight = 48 }, controls } };
    }

    private void Try(Action act)
    {
        try { act(); }
        catch (Exception e) { wrong = $"This could not be saved: {e.Message}"; }
        Fill();
    }
}
