// From the table in the window to the rows that are kept. A row that was read has more to it than the table shows: the events
// of its calendar file, or the days it is on. It keeps that also when somebody changes its hours or its last day.
using System.Collections.ObjectModel;
using System.Text.Json;

namespace Lectern.Core;

public sealed partial class Schedule
{
    /// <summary>What a reading gives to the window. The window hands it back with Save, so that the days of one timetable never
    /// get to the classes of another, whatever was read or cancelled in between.</summary>
    sealed class ReadTimes(Reading from) : ReadOnlyCollection<ClassTime>([.. from.Rows.Select(r => r.Time)])
    {
        public Reading From => from;
    }

    /// <summary>What a row of the table can come from. Of: its events in the calendar file that is kept. Dates: the days it is
    /// on, null for every week. Kept: the row as it is stored.</summary>
    sealed record Origin(ClassTime Time, string Course, List<string>? Of, List<DateOnly>? Dates, bool Endless, Row? Kept = null);

    static List<DateOnly> DaysOf(IEnumerable<FileSlot> slots) => [.. slots.Select(s => DateOnly.FromDateTime(s.Slot.Start)).Distinct().Order()];

    static List<Origin> Origins(IEnumerable<Listed> rows, bool isCalendar) =>
    [
        .. rows.Select(r => new Origin(r.Time, r.Course, isCalendar ? [.. r.Slots.Select(f => f.Source).Distinct()] : null,
            r.Slots[0].Source == EachWeek ? null : DaysOf(r.Slots), r.Slots.Any(f => f.Endless))),
    ];

    List<FileSlot> FileOf(Upload upload) => IsCalendar(upload.Text) ? FromCalendar(upload.Text) : upload.Rows is null && upload.Text.Length > 0 ? FromText(upload.Text) : [];

    /// <summary>The rows of the timetable in use, as the table shows them.</summary>
    List<Origin> InUse(Upload upload, List<FileSlot> file)
    {
        if (upload.Rows is null)
        {
            var (first, last) = (Parse(upload.StartDate), Parse(upload.EndDate));
            return Origins(RowsOf([.. file.Where(f => f.Slot.IsEvent || Within(f.Slot.Start, first, last))]), IsCalendar(upload.Text));
        }
        List<Origin> rows = [];
        foreach (var row in upload.Rows)
        {
            var of = row.Of?.ToHashSet(StringComparer.Ordinal);
            var theirs = of is null ? [] : file.Where(f => of.Contains(f.Source)).ToList();
            rows.Add(new(Expand(row, file, LocalNow.Date).Time, row.Course, row.Of, theirs.Count > 0 ? DaysOf(theirs) : row.Dates?.Select(Parse).OfType<DateOnly>().ToList(), theirs.Any(f => f.Endless), row));
        }
        var seen = (upload.Seen ?? []).ToHashSet(StringComparer.Ordinal);
        rows.AddRange(Origins(RowsOf([.. file.Where(f => !seen.Contains(f.Source))]), true));
        return rows;
    }

    public void Save(IReadOnlyList<ClassTime> times) => Save(times, times as ReadTimes);

    public void Save(IReadOnlyList<ClassTime> times, IReadOnlyList<ClassTime>? read)
    {
        lock (_gate)
        {
            Look(force: true);
            if (times.Count == 0) Forget();
            else if ((read as ReadTimes)?.From is { } reading)
            {
                var isCalendar = IsCalendar(reading.Text);
                var (rows, known) = RowsFor(times, Origins(reading.Rows, isCalendar));
                Keep(known ? new(reading.Name, reading.Text, Rows: rows, Seen: isCalendar ? Sources(reading.Rows.SelectMany(r => r.Slots)) : null) : new(Typed, "", Rows: rows));
            }
            else
            {
                var file = _upload is null ? [] : FileOf(_upload);
                var (rows, known) = RowsFor(times, _upload is null ? [] : InUse(_upload, file));
                Keep(known && _upload is not null ? new(_upload.FileName, _upload.Text, Rows: rows, Seen: IsCalendar(_upload.Text) ? Sources(file) : null) : new(Typed, "", Rows: rows));
            }
        }
        Tell();
    }

    public void Add(IReadOnlyList<ClassTime> times, IReadOnlyList<ClassTime>? read)
    {
        lock (_gate)
        {
            Look(force: true);
            if (_upload is { } upload)
            {
                // The rows that are there stay as they are stored, with the file they are from. The new ones have their days with them.
                var file = upload.Rows is null ? FileOf(upload) : [];
                var had = upload.Rows ?? RowsFor([.. InUse(upload, file).Select(o => o.Time)], InUse(upload, file)).Rows;
                var origins = (read as ReadTimes)?.From is { } reading ? Origins(reading.Rows, false) : [];
                Keep(upload with { Rows = [.. had, .. RowsFor(times, origins).Rows], Seen = upload.Rows is null ? Sources(file) : upload.Seen });
                times = [];
            }
        }
        if (times.Count > 0) Save(times, read); else Tell();
    }

    static List<string> Sources(IEnumerable<FileSlot> slots) => [.. slots.Select(f => f.Source).Distinct()];

    void Keep(Upload upload)
    {
        Files.WriteJson(UploadFile, JsonSerializer.SerializeToNode(upload, Compact));
        (_upload, _uploadStamp, _built, _recorded) = (upload, Stamp(UploadFile), null, null);
        (_signature, _matched) = (null, null);   // Save tells once
        Current();
        _changed = true;
    }

    void Forget()
    {
        if (File.Exists(UploadFile)) Throw(UploadFile);
        foreach (var file in (string[])[Cache("classes.json"), Cache("past-classes.json"), Cache("class-list.json")])
            if (File.Exists(file)) Files.Retry(() => File.Delete(file));
        StopCalendar();
        (_upload, _uploadStamp, _built, _recorded) = (null, "", null, null);
        (_signature, _matched) = ("", null);
        _changed = true;
    }

    /// <summary>A timetable that somebody typed is nowhere else, so it goes to the Recycle Bin.</summary>
    void Throw(string file)
    {
        if (_bin is { } bin) bin.Recycle([file]); else Files.Retry(() => File.Delete(file));
    }

    /// <summary>The rows to keep for the table, and whether any of them comes from these.</summary>
    (List<Row> Rows, bool Known) RowsFor(IReadOnlyList<ClassTime> times, List<Origin> origins)
    {
        // A row that was not touched takes its own first. What is left over are the rows that were changed, or taken out.
        var left = origins.ToList();
        var found = new Origin?[times.Count];
        void Match(Func<ClassTime, Origin, bool> fits)
        {
            for (var i = 0; i < found.Length; i++)
                if (found[i] is null && left.FirstOrDefault(o => fits(times[i], o)) is { } one) left.Remove(found[i] = one);
        }
        static bool SameClass(ClassTime t, Origin o) => WordLists.Fold(o.Time.Class) == WordLists.Fold(t.Class);
        static bool SameHours(ClassTime t, Origin o) => Clock(o.Time.Start) == Clock(t.Start) && Clock(o.Time.End) == Clock(t.End);
        Match((t, o) => o.Time == t);
        Match((t, o) => IsSame(t, o.Time) && o.Time.From == t.From);
        Match((t, o) => IsSame(t, o.Time));
        Match((t, o) => o.Time.Day == t.Day && SameClass(t, o) && Clock(o.Time.Start) == Clock(t.Start));
        Match((t, o) => o.Time.Day == t.Day && (SameClass(t, o) || SameHours(t, o)));
        return ([.. times.Select((t, i) => RowFor(t, found[i]))], found.Any(f => f is not null));
    }

    /// <summary>The same class at the same time and place, whatever its first and last day.</summary>
    static bool IsSame(ClassTime a, ClassTime b) => WordLists.Fold(a.Class) == WordLists.Fold(b.Class) && a.Day == b.Day && Clock(a.Start) == Clock(b.Start) && Clock(a.End) == Clock(b.End)
        && Blank(a.Room) == Blank(b.Room) && string.Equals(a.Kind ?? "", b.Kind ?? "", StringComparison.OrdinalIgnoreCase);

    Row RowFor(ClassTime t, Origin? of)
    {
        if (of is { Kept: { } stored } && of.Time == t) return stored;
        var (cls, course) = of is not null && WordLists.Fold(of.Time.Class) == WordLists.Fold(t.Class) ? (t.Class, of.Course) : Resolve(t.Class);
        // A typed row without a first day starts today, and stays there when the table is saved again.
        var row = new Row(cls, course, t.Day, Clock(t.Start), Clock(t.End), Blank(t.Room), t.Kind?.ToLowerInvariant() ?? "lecture",
            Day(t.From ?? (of is null ? DateOnly.FromDateTime(LocalNow) : of.Time.From ?? LookBack)), Day(t.Until));
        if (of is not { Dates: { Count: > 0 } days }) return row;
        // Within the file's own dates the file says when it is on. Only dates that were narrowed are kept: its own move with the time zone.
        if (of.Of is not null && IsSame(t, of.Time) && (t.From is null || t.From >= days[0]) && (of.Endless || t.Until <= days[^1]))
            return row with { From = t.From is null || t.From == days[0] ? null : Day(t.From), Until = !of.Endless && t.Until == days[^1] ? null : Day(t.Until), Of = of.Of };
        // All of its days, also those outside of the first and the last: when these move back, a holiday is one again.
        return days.SequenceEqual(EveryWeek(t.Day, days[0], days[^1])) ? row : row with { Dates = [.. days.Select(d => Day(d)!)] };
    }

    /// <summary>The days of a row from its first to its last: those it was read with, and before and after them as often as it was.</summary>
    static IEnumerable<DateOnly> DaysBetween(Row row, DateOnly first, DateOnly last)
    {
        List<DateOnly> days = [.. (row.Dates ?? []).Select(Parse).OfType<DateOnly>().Order()];
        if (days.Count == 0) return EveryWeek(row.Day, first, last);
        // Every second week stays that.
        var step = Math.Max(7, days.Zip(days.Skip(1), (a, b) => b.DayNumber - a.DayNumber).DefaultIfEmpty(7).Min());
        List<DateOnly> all = [.. days];
        for (var day = days[0]; day.AddDays(-step) >= first && all.Count < 400; ) all.Insert(0, day = day.AddDays(-step));
        for (var day = days[^1]; day.AddDays(step) <= last && all.Count < 400; ) all.Add(day = day.AddDays(step));
        return all.Where(d => d >= first && d <= last);
    }
}
