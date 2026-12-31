// Class times from Google Calendar, for who has no timetable here. What was read last is kept in google-classes.json, so
// that they are there without the internet too. The titles are kept as they are: a word list can name a class later.
using System.Globalization;

namespace Lectern.Core;

/// <summary>One event of the calendar in local time. ClassName: somebody chose it as a lecture of this class.</summary>
internal sealed record CalendarTime(DateTime Start, DateTime? End, string Title, string Room, string? ClassName = null, string? Kind = null);

public sealed partial class Schedule
{
    const string GoogleName = "Google Calendar", Typed = "Typed";

    /// <summary>Cleared: the class times were cleared, and the calendar does not count until somebody says so.</summary>
    sealed record CalendarFile(bool Cleared, List<CalendarTime>? Times);

    CalendarFile? _calendar;
    bool _calendarLooked;
    int _calendarRead;

    string CalendarPath => Cache("google-classes.json");

    CalendarFile? CalendarNow
    {
        get
        {
            if (!_calendarLooked) (_calendar, _calendarLooked) = (Files.ReadJson<CalendarFile>(CalendarPath), true);
            return _calendar;
        }
    }

    bool UsesCalendar => _upload is null && CalendarNow is { Cleared: false, Times: not null };

    public bool FollowsCalendar => With(_ => UsesCalendar);

    public string? Source => With(_ => _upload is { } up ? up.FileName is Typed or "" ? null : up.FileName : UsesCalendar ? GoogleName : null);

    /// <summary>What the calendar has now, or null when it is no longer connected.</summary>
    internal void SetCalendar(IReadOnlyList<CalendarTime>? times)
    {
        lock (_gate)
        {
            var cleared = CalendarNow?.Cleared == true;
            if (times is null && CalendarNow?.Times is null) return;
            var next = new CalendarFile(cleared, times is null ? null : [.. times]);
            if (times is not null && CalendarNow?.Times is { } had && had.SequenceEqual(times)) return;
            Files.WriteJson(CalendarPath, next);
            var used = UsesCalendar;
            _calendar = next;
            if (used || UsesCalendar) CalendarChanged();
        }
        Tell();
    }

    public void UseCalendar(bool replace = false)
    {
        lock (_gate)
        {
            Look(force: true);
            if (CalendarNow?.Times is not { } times) throw new InvalidOperationException("Google Calendar has not been read yet, so the timetable stays.");
            var isThere = File.Exists(UploadFile);
            if (isThere && !replace) throw new InvalidOperationException("There is a timetable, and nobody said that the calendar replaces it.");
            // This first: as long as the timetable is there it counts, so nothing is lost when the bin does not take it.
            var next = new CalendarFile(false, times);
            Files.WriteJson(CalendarPath, next);
            _calendar = next;
            if (isThere) Throw(UploadFile);
            (_upload, _uploadStamp) = (null, "");
            CalendarChanged();
        }
        Tell();
    }

    void CalendarChanged()
    {
        _calendarRead++;
        (_built, _recorded, _changed) = (null, null, true);
        (_signature, _matched) = (null, null);   // it tells once
    }

    public void Clear() => Save([]);

    void StopCalendar()
    {
        if (CalendarNow?.Times is null) return;
        _calendar = new(true, _calendar!.Times);
        Files.WriteJson(CalendarPath, _calendar);
        _calendarRead++;
    }

    List<FileSlot>? FromGoogle()
    {
        if (!UsesCalendar) return null;
        var nicknames = Lists.Nicknames();
        var events = Lists.Events();
        // The shortest code, as on the Mac: a list can have "MATH 101" and "MATH101".
        var codes = Lists.Classes().Where(c => WordLists.IsCourseCode(c.Key) && !c.Key.Contains(' ')).GroupBy(c => c.Value).ToDictionary(g => g.Key, g => g.Select(c => c.Key).Min(StringComparer.Ordinal)!);
        List<(FileSlot Slot, bool Chosen)> found = [];
        foreach (var t in CalendarNow!.Times!)
        {
            ClassSlot slot;
            if (t.ClassName is { Length: > 0 } cls) slot = new(t.Start, codes.GetValueOrDefault(cls, cls), t.Kind ?? "lecture", t.Room, cls, t.End);
            else if (TimetableText.ClassMeeting(t.Title, nicknames) is { } m) slot = new(t.Start, m.Course, m.Kind, t.Room, m.ClassName, t.End);
            else if (EventOf(t.Title, events) is { } name) slot = new(t.Start, name, "event", t.Room, name, t.End);
            else continue;
            found.Add((new(slot, string.Create(CultureInfo.InvariantCulture, $"{t.Start:s}|{t.Title}"), Endless: true), t.ClassName is not null));
        }
        // An event that is known by its name and was chosen too is one class.
        return [.. found.GroupBy(f => (f.Slot.Slot.Start, f.Slot.Slot.ClassName, f.Slot.Slot.Kind)).Select(g => g.OrderBy(f => f.Chosen).First().Slot).OrderBy(f => f.Slot.Start)];
    }

    // MARK: classes without a recording, and the list of classes

    public IReadOnlyList<Session> Missed => With(b =>
    {
        var now = LocalNow;
        if (_recordings.Where(r => r.Start is not null).Min(r => r.Start) is not { } first) return (IReadOnlyList<Session>)[];
        var from = LookBack.ToDateTime(default);
        if (first.Date > from) from = first.Date;
        return [.. b.Slots.Skip(From(b.Slots, from)).TakeWhile(s => s.Start <= now).Where(s => now >= s.Close && !Covered(s, b)).Select(s => AsSession(s, b))];
    });

    public (ClassSlot Slot, bool Elsewhere) Prepare(Session session)
    {
        var slot = With(b => b.Slots.FirstOrDefault(s => s.ClassName == session.Class && s.Start == session.Start))
            ?? new(session.Start, session.Class, "lecture", session.Room ?? "", session.Class, session.End);
        if (!slot.IsEvent) return (slot, EnsureClass(slot.ClassName, slot.Course));
        EnsureEvent(slot.ClassName);
        return (slot, false);
    }

    /// <summary>The first day of last month: how far back classes are looked after.</summary>
    DateOnly LookBack => DateOnly.FromDateTime(new DateTime(LocalNow.Year, LocalNow.Month, 1).AddMonths(-1));

    public IReadOnlyList<ClassSummary> Classes => With(b =>
    {
        // Two weeks, so that a class of every second week is there; else what the timetable has at all.
        var today = LocalNow.Date;
        var next = b.Slots.FirstOrDefault(s => s.Start >= today)?.Start.Date ?? today;
        var near = b.Slots.Where(s => s.Start >= next && s.Start < next.AddDays(14)).ToList();
        return (IReadOnlyList<ClassSummary>)[.. b.Slots.Where(s => !s.IsEvent && s.ClassName.Length > 0).GroupBy(s => s.ClassName)
            .OrderBy(g => g.Key, StringComparer.CurrentCultureIgnoreCase).Select(g =>
            {
                var own = near.Where(s => s.ClassName == g.Key && !s.IsEvent).ToList();
                var times = own.OrderBy(s => ((int)s.Start.DayOfWeek + 6) % 7).ThenBy(s => s.Start.TimeOfDay).ToList();
                var weekly = times.Select(s => Hour(s.Start)).Distinct()
                    .Select(at => string.Join(", ", times.Where(s => Hour(s.Start) == at).Select(s => s.Start.ToString("ddd", CultureInfo.InvariantCulture)).Distinct()) + " " + at);
                return new ClassSummary(g.Key, g.First().Course is var code && code != g.Key ? code : "", string.Join("; ", weekly),
                    string.Join(", ", own.Select(s => s.Room.Trim()).Where(r => r.Length > 0).Distinct()));
            })];
        static string Hour(DateTime at) => at.ToString("HH:mm", CultureInfo.InvariantCulture);
    });
}
