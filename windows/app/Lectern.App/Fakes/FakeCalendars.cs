// A Google Calendar with made-up events, and what the timetable says beyond its times.
using System.IO;
using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeServices
{
    public FakeGoogle Google { get; } = new();
    public int Samples { get; private set; }

    partial void AddCalendars(bool empty) => Services = Services with { Google = Google, SampleReminder = () => { Samples++; return true; } };
}

public sealed class FakeGoogle : IGoogleCalendar
{
    private List<LecturePick> picks = [];
    private CalendarStatus status = new(false, false, false, null, null);
    public CalendarStatus Status { get => status; set { status = value; Changed?.Invoke(); } }
    public event Action? Changed;
    public string? Refuse { get; set; }

    public void UseClient(string file) => Status = status with { HasClient = true };
    public Task ConnectAsync(CancellationToken stop = default)
    {
        if (Refuse is { } why) throw new InvalidDataException(why);
        Status = status with { Connected = true, Read = Clock.Now, Problem = null };
        return Task.CompletedTask;
    }
    public Task DisconnectAsync() { Status = status with { Connected = false, Read = null, Problem = null }; return Task.CompletedTask; }
    public Task<IReadOnlyList<RepeatingEvent>> EventsAsync(CancellationToken stop = default) => Task.FromResult<IReadOnlyList<RepeatingEvent>>(
    [
        new("e1", "main", "Sam", "Calc with the morning group", "Mon 14:10", "Hall 1130"),
        new("e2", "club", "Climbing club", "Climbing", "Wed 19:00", "Sports hall"),
        new("e3", "main", "Sam", "Physics", "Fri 11:10", ""),
    ]);
    public IReadOnlyList<LecturePick> Lectures => picks;
    public void Add(RepeatingEvent one, string cls) { picks = [.. picks.Where(p => p.EventId != one.EventId), new(one.EventId, one.CalendarId, one.Title, cls)]; Changed?.Invoke(); }
    public void Remove(LecturePick one) { picks = [.. picks.Where(p => p != one)]; Changed?.Invoke(); }
    public Task RefreshAsync(CancellationToken stop = default) => Task.CompletedTask;
}

public sealed partial class FakeSchedule
{
    public string? Source { get; set; } = "timetable.pdf";
    public bool FollowsCalendar { get; set; }
    public string? Pasted { get; private set; }
    public Task<IReadOnlyList<ClassTime>> ReadTextAsync(string text) { Pasted = text; return ReadAsync("text"); }
    public void UseCalendar(bool replace = false) { if (Times.Count > 0 && !replace) throw new InvalidOperationException("nobody said yes"); (FollowsCalendar, Source) = (true, "Google Calendar"); Changed?.Invoke(); }

    public IReadOnlyList<Session> Missed
    {
        get
        {
            var first = library.Lectures.Min(l => l.StartedAt)?.Date ?? DateTime.MaxValue;
            var month = new DateTime(Clock.Today.Year, Clock.Today.Month, 1).AddMonths(-1);
            return first == DateTime.MaxValue ? [] : [.. Between(first > month ? first : month, Clock.Now).Where(s => s.End <= Clock.Now && !s.Recorded)];
        }
    }

    public IReadOnlyList<ClassSummary> Classes =>
    [
        .. Times.GroupBy(t => t.Class).OrderBy(g => g.Key).Select(g => new ClassSummary(g.Key, g.Key == "Calculus" ? "MATH101" : "",
            string.Join("; ", g.GroupBy(t => t.Start).OrderBy(t => t.Key).Select(t => $"{string.Join(", ", t.OrderBy(x => ((int)x.Day + 6) % 7).Select(x => $"{x.Day}"[..3]))} {Format.Stamp(t.Key)}")),
            string.Join(", ", g.Select(t => t.Room).Distinct()))),
    ];
}
