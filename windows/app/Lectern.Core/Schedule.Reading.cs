// Timetables in every other form: pasted text, tables, JSON, web pages, pictures and PDFs. What they say becomes rows of
// the table, checked in the window before anything is saved.
using System.Globalization;

namespace Lectern.Core;

public sealed partial class Schedule
{
    static readonly HashSet<string> Pictures = new(StringComparer.OrdinalIgnoreCase) { ".png", ".jpg", ".jpeg", ".heic", ".heif", ".tif", ".tiff", ".gif", ".webp", ".bmp" };
    const long Largest = 10_000_000;

    /// <summary>The Source of a class that is simply on every week. Its slots are those of one week.</summary>
    const string EachWeek = "week";

    readonly IPageReader? _pages;

    /// <summary>Whether a file with this name is taken for a timetable rather than a recording or a document.</summary>
    public static bool CanRead(string file) => Path.GetExtension(file).ToLowerInvariant() is var kind
        && (Pictures.Contains(kind) || kind is ".ics" or ".ical" or ".ifb" or ".vcs" or ".pdf" or ".csv" or ".tsv" or ".json" or ".txt" or ".html" or ".htm" or ".md");

    static bool IsCalendar(string text) => text.Contains("BEGIN:VCALENDAR", StringComparison.OrdinalIgnoreCase);

    public Task<IReadOnlyList<ClassTime>> ReadAsync(string file) => Task.Run(async () =>
    {
        var name = Path.GetFileName(file);
        var kind = Path.GetExtension(file).ToLowerInvariant();
        if (Pictures.Contains(kind)) return Read(name, [await Pages.PictureAsync(file).ConfigureAwait(false)]);
        if (kind == ".pdf") return Read(name, await Pages.PdfAsync(file).ConfigureAwait(false));
        if (new FileInfo(file).Length > Largest) throw new NotSupportedException($"{name} is too large to be a timetable.");
        var text = Files.ReadText(file);
        if (IsCalendar(text)) return ReadCalendar(name, text);
        if (kind is ".ics" or ".ical" or ".ifb" or ".vcs") throw new NotSupportedException($"{name} is not a calendar file.");
        if (text.Contains('\0')) throw new NotSupportedException("Lectern can't read that file. Use a photo, PDF, .ics, .csv, .json or text.");
        return Read(name, [new([], null, kind is ".html" or ".htm" ? TimetableText.StripHTML(text) : text)]);
    });

    public Task<IReadOnlyList<ClassTime>> ReadTextAsync(string text) => Task.Run(() =>
        text.Length > Largest ? throw new NotSupportedException("The copied text is too long to be a timetable.")
        : IsCalendar(text) ? ReadCalendar("Pasted text", text) : Read("Pasted text", [new([], null, text)]));

    public Task<IReadOnlyList<ClassTime>> ReadPictureAsync(CopiedPicture picture) => Task.Run(async () =>
        Read("Pasted image", [await Pages.PictureAsync(picture).ConfigureAwait(false)]));

    IPageReader Pages => _pages ?? throw new NotSupportedException("Lectern can't read pictures here.");

    IReadOnlyList<ClassTime> ReadCalendar(string name, string text)
    {
        var slots = FromCalendar(text);
        var lectures = slots.Select(f => f.Slot).Where(s => !s.IsEvent).ToList();
        if (lectures.Count > 0 && !slots.Any(f => f.Endless) && lectures.Max(s => s.Start) is var last && last < LocalNow.Date) throw Over(name, last);
        return Found(new(name, text, RowsOf(slots)));
    }

    static NotSupportedException Over(string name, DateTime last) => new(string.Create(CultureInfo.InvariantCulture,
        $"The classes in {name} are over. The last one was on {last:MMMM d, yyyy}. Import the timetable of your next term."));

    IReadOnlyList<ClassTime> Found(Reading reading)
    {
        lock (_gate) _pending = reading;
        return [.. reading.Rows.Select(r => r.Time)];
    }

    IReadOnlyList<ClassTime> Read(string name, IReadOnlyList<ReadPage> pages)
    {
        var (nicknames, classes, events, now) = (Lists.Nicknames(), Lists.Classes(), Lists.Events(), LocalNow);
        TimetableText.zone = _clock.LocalTimeZone;
        try
        {
            var text = string.Join("\n", pages.Select(p => p.Text));
            var kept = TimetableText.TextToKeep(text, [], null, now, nicknames, classes, events);
            // A grid is one page. In a picture it counts before the words in their order; a PDF has its words exactly, so
            // there the grid has to find more classes than they do.
            if (pages.Any(p => p.Boxes.Count > 0 && TimetableText.GridText(p.Boxes, p.Picture, classes) is not null))
            {
                var each = pages.Select(p => TimetableText.TextToKeep(p.Text, p.Boxes, p.Picture, now, nicknames, classes, events)).OfType<string>().ToList();
                var grid = each.Count > 0 ? string.Join("\n", each) : null;
                if (pages.All(p => p.Picture is not null) ? grid is not null : Count(grid) > Count(kept)) kept = grid;
            }
            if (kept is null)
            {
                Log.Write($"record-reminder: {name} had no classes in {text.Length} characters");
                if (TimetableText.LastLecture(text, now, nicknames, classes) is { } last) throw Over(name, last);
                throw new NotSupportedException("Lectern looks for a course code, such as MATH 101 or Math 101, or a name from a class's word list, next to a start time. "
                    + "Labs, practicals, studios, tutorials, seminars and workshops are left out.");
            }
            return Found(new(name, kept, [.. RowsOf(FromText(kept)).Select(r => r.Slots[0].Source == EachWeek ? r with { Time = r.Time with { From = null, Until = null } } : r)]));
        }
        catch (System.Text.RegularExpressions.RegexMatchTimeoutException) { throw new NotSupportedException($"{name} is too long for a timetable."); }
    }

    /// <summary>How many classes a week has in it.</summary>
    int Count(string? text) => text is null ? 0
        : TimetableText.UploadedScheduleSlots(new(text), LocalNow, Lists.Nicknames(), Lists.Classes()).Select(s => (s.Start.DayOfWeek, s.Start.TimeOfDay, s.Course)).Distinct().Count();

    /// <summary>Every time a class is on, from last month to a year ahead. The parser reads two weeks at a time, so a
    /// timetable without dates is asked once, and one with dates again and again.</summary>
    List<FileSlot> FromText(string kept)
    {
        var (nicknames, classes, events, now) = (Lists.Nicknames(), Lists.Classes(), Lists.Events(), LocalNow.Date);
        var zone = TimetableText.zone = _clock.LocalTimeZone;
        var text = new TimetableText.UploadedText(kept);
        List<ClassSlot> Read(DateTime day)
        {
            TimetableText.zone = zone;   // each thread has its own
            return TimetableText.ParseUpload(text, null, day, nicknames, classes, events: events);
        }
        static string Weekly(ClassSlot s) => string.Create(CultureInfo.InvariantCulture, $"{s.Start:ddd HH:mm} {s.End:HH:mm} {s.Course} {s.Kind} {s.Room} {s.ClassName}");
        static HashSet<string> Week(IEnumerable<ClassSlot> slots, DateTime from) => [.. slots.Where(s => s.Start >= from && s.Start < from.AddDays(7)).Select(Weekly)];

        // Half a year and a year on, on the same weekday. A term without the year in its dates comes again after a year.
        var near = Read(now);
        var half = Read(now.AddDays(182));
        var far = Read(now.AddDays(364));
        var first = Week(near, now);
        if (first.Count > 0 && first.SetEquals(Week(near, now.AddDays(7))) && first.SetEquals(Week(half, now.AddDays(182))) && first.SetEquals(Week(far, now.AddDays(364))) && first.SetEquals(Week(far, now.AddDays(371))))
            return [.. near.Where(s => s.Start >= now && s.Start < now.AddDays(7)).Select(s => new FileSlot(s, EachWeek, Endless: true))];

        // A catalogue of courses takes a tenth of a second for each two weeks, so they are read side by side.
        var from = LookBack.ToDateTime(default);
        var weeks = Enumerable.Range(0, 30).Select(n => from.AddDays(14 * n)).Where(day => day < now.AddDays(364)).AsParallel().AsOrdered()
            .Select(day => Read(day).Where(s => s.Start >= day && s.Start < day.AddDays(14)).ToList()).ToList();
        List<ClassSlot> found = [];
        var empty = 0;
        foreach (var here in weeks)
        {
            // Half a year without a class: what comes then is the same term again, a year later.
            if (empty >= 13) break;
            found.AddRange(here);
            empty = here.Count > 0 ? 0 : empty + 1;
        }
        var endless = far.Any(s => !s.IsEvent) && half.Any(s => !s.IsEvent);
        return [.. Merge(found).Select(s => new FileSlot(s, "", endless))];
    }

    /// <summary>The days a row was read with, when they are not simply every week. Also after its time or its room was
    /// changed: a break stays a break.</summary>
    List<string>? Days(Row row, List<Listed> read)
    {
        var from = Parse(row.From);
        var until = Parse(row.Until);
        bool Within(DateOnly d) => (from is null || d >= from) && (until is null || d <= until);
        List<DateOnly>? days = read.Where(r => r.Slots.Count > 0 && r.Slots[0].Source != EachWeek && WordLists.Fold(r.Time.Class) == WordLists.Fold(row.Class) && r.Time.Day == row.Day)
            .OrderByDescending(r => Clock(r.Time.Start) == row.Start).ThenByDescending(r => (r.Time.Room ?? "") == (row.Room ?? ""))
            .FirstOrDefault()?.Slots.Select(s => DateOnly.FromDateTime(s.Slot.Start)).Distinct().Order().ToList()
            ?? _upload?.Rows?.Where(r => r.Dates is not null && WordLists.Fold(r.Class) == WordLists.Fold(row.Class) && r.Day == row.Day)
                .OrderByDescending(r => r.Start == row.Start).FirstOrDefault()?.Dates!.Select(Parse).OfType<DateOnly>().ToList();
        if (days is null) return null;
        days = [.. days.Where(Within)];
        if (days.Count == 0) return null;
        return days.SequenceEqual(EveryWeek(row.Day, from ?? days[0], until ?? days[^1])) ? null : [.. days.Select(d => Day(d)!)];
    }
}
