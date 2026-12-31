// Which calendar titles are classes. A title is a class when it has a course code or a name from a class's word list, and is
// no lab, office hour or exam. The rules are those for timetables that are written as text (Timetables/).
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>Sure is false when only its place in the title says that the code is a class: "UA 1234" is a flight.</summary>
internal sealed record Meeting(string Course, string Kind, string ClassName, string Room, bool Sure);

/// <summary>The titles of one calendar: a code of another shape, such as "MATH 1A" or "18.06", counts when the titles
/// around it say that it is one.</summary>
internal sealed class ScheduleTitles
{
    readonly IReadOnlyList<Nickname> _nicknames;
    readonly IReadOnlyDictionary<string, string> _classes;
    readonly IReadOnlyList<EventName> _events;
    readonly TimetableText.LentCodes? _lent;
    readonly Dictionary<(string, bool), Meeting?> _read = [];

    public ScheduleTitles(IEnumerable<(string Title, bool Repeats)> titles, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes, IReadOnlyList<EventName> events)
    {
        (_nicknames, _classes, _events) = (nicknames, classes, events);
        var calendar = titles.Where(t => IsTitle(t.Title)).Select(t => new CalendarEvent { Summary = t.Title, Rrule = t.Repeats ? "yes" : "" }).ToList();
        try
        {
            var codes = TimetableText.WrittenCodes([], calendar, nicknames);
            if (codes.Count == 0) return;
            _lent = TimetableText.LentCodes.For(codes, new(string.Join("\n", calendar.Select(e => e.Summary)), null), null, nicknames, classes, events);
            (_nicknames, _classes) = (_lent.Lent(nicknames), _lent.Lent(classes));
        }
        catch (RegexMatchTimeoutException) { (_lent, _nicknames, _classes) = (null, nicknames, classes); }
    }

    // A title this long is a description, and to try every pattern on it takes long.
    static bool IsTitle(string title) => title.Length is > 0 and <= 300;

    /// <summary>The class an event is, or null. `placed`: the calendar gives the room in a field of its own.</summary>
    public Meeting? Read(string title, bool placed)
    {
        if (_read.TryGetValue((title, placed), out var known)) return known;
        return _read[(title, placed)] = Find(title, placed);
    }

    Meeting? Find(string title, bool placed)
    {
        if (!IsTitle(title)) return null;
        try
        {
            var own = _lent is null || TimetableText.EventMeeting(title, _events) is not null || TimetableText.HasUsualCode(title) ? title : _lent.Lent(title);
            if (TimetableText.Meeting(own, placed ? own : null, _nicknames, _classes) is not { } m) return null;
            return _lent is null ? new(m.Course, m.Kind, m.ClassName, m.Room, m.Sure)
                : new(_lent.Returned(m.Course), m.Kind, _lent.Returned(m.ClassName), _lent.Returned(m.Room), m.Sure);
        }
        catch (RegexMatchTimeoutException) { return null; }
    }

    public static bool IsSubject(string letters) => TimetableText.Subjects.Contains(letters);

    /// <summary>"COMPSCI1026A" and "MATH1ZA3".</summary>
    internal static bool IsLongCourseCode(string code) => TimetableText.IsLongCourseCode(code);
}
