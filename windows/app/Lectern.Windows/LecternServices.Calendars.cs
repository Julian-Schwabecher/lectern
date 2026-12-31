using System.Diagnostics;
using Lectern.Core;

namespace Lectern.Windows;

public sealed partial class LecternServices
{
    /// <summary>How old the events may get. A class that moves this morning has to move here too.</summary>
    static readonly TimeSpan CalendarFresh = TimeSpan.FromHours(1);

    GoogleCalendar? _google;
    Timer? _calendarTimer;
    DateTime _calendarAsked;

    TimeSpan RemindAfter => TimeSpan.FromMinutes(Math.Clamp(_settings.Current.ReminderMinutes, 0, 60));

    partial void StartCalendars()
    {
        _google = new GoogleCalendar(Services.Paths, new UserSecrets(), _schedule, Browse);
        Services = Services with { Google = _google, SampleReminder = SampleReminder };
        if (_options.Test) return;
        // Every few minutes it looks at the clock: a PC that slept is behind.
        _calendarTimer = new Timer(_ => ReadCalendar(), null, TimeSpan.FromSeconds(5), TimeSpan.FromMinutes(5));
    }

    partial void StopCalendars()
    {
        _calendarTimer?.Dispose();
        _google?.Dispose();
        _notifications.Hide("sample");
    }

    void ReadCalendar()
    {
        if (_google is null || !_google.Status.Connected || DateTime.UtcNow - _calendarAsked is var since && since < CalendarFresh && since > TimeSpan.Zero) return;
        _calendarAsked = DateTime.UtcNow;
        _ = _google.RefreshAsync();   // never throws
    }

    static void Browse(string address)
    {
        try { using var _ = Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception e) { throw new CalendarException($"Windows could not open the browser: {e.Message}"); }
    }

    bool SampleReminder() => _notifications.Show("sample", "Record the Calculus lecture?", $"This is a sample. It started at {DateTime.Now - RemindAfter:t}, Hall 1130.",
        RecordReminder.Stays, () => ShowWindow?.Invoke(), ("Record", () => { }), ("Not now", () => { }));
}
