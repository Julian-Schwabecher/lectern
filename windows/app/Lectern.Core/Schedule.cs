// The timetable: what the last calendar file and the Schedule page's table say, expanded to dated classes, and which of
// them have a recording. It keeps the Mac's files in the support folder: schedule-upload.json (the file that was read,
// and here also the table), classes.json, past-classes.json and class-list.json. Without a timetable the classes are those
// of Google Calendar (Schedule.Calendar.cs); Schedule.Reading.cs reads the timetables that are no calendar file.
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public sealed partial class Schedule : ISchedule, ITimetable
{
    static readonly TimeSpan FilesFresh = TimeSpan.FromSeconds(5);
    /// <summary>A term of transcripts is not looked through more often than this.</summary>
    static readonly TimeSpan RecordingsFresh = TimeSpan.FromSeconds(15);
    /// <summary>How far back and ahead a calendar is expanded: a year's courses, and one that has no last day.</summary>
    const int DaysBack = 400, DaysAhead = 500;

    readonly Lock _gate = new();
    readonly LecternPaths _paths;
    readonly TimeProvider _clock;
    readonly ScheduleRecordings _scanner;

    Upload? _upload;
    string _uploadStamp = "?";
    DateTimeOffset _uploadLooked, _scanned;
    Built? _built;
    List<Recording> _recordings = [];
    HashSet<string> _folders = [];
    HashSet<string>? _recorded, _matched;
    (DateTime? Start, string? Name, ClassSlot? Slot) _active;
    Reading? _pending;
    bool _changed;
    string? _signature;

    public Schedule(LecternPaths paths, TimeProvider? clock = null, IPageReader? pages = null)
    {
        _pages = pages;
        _paths = paths;
        _clock = clock ?? TimeProvider.System;
        _scanner = new(paths);
        Lists = new(paths, _clock);
    }

    public WordLists Lists { get; }

    public event Action? Changed;

    string UploadFile => Path.Combine(_paths.Support, "schedule-upload.json");
    DateTime LocalNow => _clock.GetLocalNow().DateTime;

    // MARK: what is stored

    /// <summary>As the Mac's StoredUpload, which takes no notice of the rows.</summary>
    sealed record Upload(string FileName, string Text, string? StartDate = null, string? EndDate = null, List<Row>? Rows = null, List<string>? Seen = null);

    /// <summary>A row of the table. Of: it is as the calendar file has it, so the file's own dates count and not every week;
    /// these are its events there. Dates: the days it is on, where that is not every week from the first day to the last.</summary>
    sealed record Row(string Class, string Course, DayOfWeek Day, string Start, string End, string? Room, string Kind, string? From, string? Until,
        List<string>? Of = null, List<string>? Dates = null);

    /// <summary>A class of the file. Source names its event by what the file says of it, which stays when a word list
    /// changes or the PC is in another time zone.</summary>
    sealed record FileSlot(ClassSlot Slot, string Source, bool Endless);

    /// <summary>A row with the classes it stands for.</summary>
    sealed record Listed(ClassTime Time, string Course, List<FileSlot> Slots);

    sealed record Reading(string Name, string Text, List<Listed> Rows);

    sealed record Built(DateTime Day, string Lists, string Upload, int Calendar, List<ClassSlot> Slots, List<ClassTime> Times);

    // MARK: the window

    public IReadOnlyList<ClassTime> Times => With(b => b.Times);

    /// <summary>Every class and event of the timetable with its date, oldest first.</summary>
    public IReadOnlyList<ClassSlot> Slots => With(b => b.Slots);

    public void Save(IReadOnlyList<ClassTime> times)
    {
        lock (_gate)
        {
            Look(force: true);
            if (times.Count == 0)
            {
                foreach (var file in (string[])[UploadFile, Cache("classes.json"), Cache("past-classes.json"), Cache("class-list.json")])
                    if (File.Exists(file)) Files.Retry(() => File.Delete(file));
                StopCalendar();
                (_upload, _uploadStamp, _pending, _built, _recorded) = (null, "", null, null, null);
                (_signature, _matched) = ("", null);
                _changed = true;
            }
            else
            {
                // The table comes from the file that was just read, or is the one in use with changes made to it.
                // Only a calendar file is read again later. Of the others the rows say everything.
                var current = _upload is { Text.Length: > 0 } old && IsCalendar(old.Text) ? new Reading(old.FileName, old.Text, RowsOf(FromCalendar(old.Text))) : null;
                var pending = _pending is { } p && IsCalendar(p.Text) ? p : null;
                var from = pending is not null && (current is null || Matching(times, pending) >= Matching(times, current)) ? pending : current;
                if (from is not null && Matching(times, from) == 0) from = null;
                List<Listed> others = [.. new[] { _pending, current }.OfType<Reading>().Where(x => x != from).SelectMany(x => x.Rows)];
                var rows = times.Select(t =>
                {
                    var read = from is null ? null : Original(t, from.Rows);
                    var other = read is null ? Original(t, others) : null;
                    var (cls, course) = (read ?? other) is { } known ? (t.Class, known.Course) : Resolve(t.Class);
                    var row = new Row(cls, course, t.Day, Clock(t.Start), Clock(t.End), Blank(t.Room), t.Kind?.ToLowerInvariant() ?? "lecture",
                        // Of a file's row only dates that were narrowed are kept: the file's own move with the time zone.
                        // A typed row without a first day starts today, and stays there when the table is saved again.
                        Day(read is null ? t.From ?? (other is null ? DateOnly.FromDateTime(LocalNow) : LookBack) : t.From != read.Time.From ? t.From : null), Day(read is null || t.Until != read.Time.Until ? t.Until : null),
                        read?.Slots.Select(f => f.Source).Distinct().ToList());
                    return read is null ? row with { Dates = Days(row, others) } : row;
                }).ToList();
                var named = from ?? (_pending is not null && Matching(times, _pending) > 0 ? _pending : null);
                var upload = new Upload(named?.Name ?? (_pending is null && _upload is not null ? _upload.FileName : Typed), named?.Text ?? "", Rows: rows,
                    Seen: from?.Rows.SelectMany(r => r.Slots).Select(f => f.Source).Distinct().ToList());
                Files.WriteJson(UploadFile, JsonSerializer.SerializeToNode(upload, Compact));
                (_upload, _uploadStamp, _pending, _built, _recorded) = (upload, Stamp(UploadFile), null, null, null);
                (_signature, _matched) = (null, null);   // Save tells once
                Current();
                _changed = true;
            }
        }
        Tell();
    }

    public IReadOnlyList<Session> Between(DateTime from, DateTime to) =>
        With(b => (IReadOnlyList<Session>)[.. b.Slots.Where(s => s.Start >= from && s.Start < to).Select(s => AsSession(s, b))]);

    public Session? Now => With(b => OnNow(b.Slots, LocalNow) is { } slot ? AsSession(slot, b) : null);

    /// <summary>Whether a recording covers the class, or one that runs now.</summary>
    public bool IsRecorded(ClassSlot slot) => With(b => Covered(slot, b));

    /// <summary>The class the record reminder asks about now, or null.</summary>
    public ClassSlot? Due(RecordReminder reminder, bool recording, bool inUse, TimeSpan? after = null) =>
        reminder.Due(LocalNow, Slots, recording, inUse, IsRecorded, after);

    /// <summary>Looks at the files again: something was recorded, moved or edited.</summary>
    public void Refresh()
    {
        lock (_gate)
        {
            _uploadLooked = _scanned = default;
            _built = null;
        }
        Lists.Forget();
    }

    Session AsSession(ClassSlot s, Built built) => new(s.ClassName, s.Start, s.Close, Blank(s.Room), Covered(s, built));

    // MARK: ITimetable

    public ClassSlot? OnNow(DateTime now) => With(b => OnNow(b.Slots, now));

    static ClassSlot? OnNow(IEnumerable<ClassSlot> slots, DateTime now) =>
        slots.Where(s => s.Start <= now && now < s.Close).MaxBy(s => s.Start);

    public ClassSlot? ForRecording(string className, DateTime now) => With(b =>
    {
        var name = WordLists.Fold(className);
        var own = b.Slots.Where(s => WordLists.Fold(s.ClassName) == name || WordLists.Fold(s.Course) == name).ToList();
        return OnNow(own, now)
            ?? own.Where(s => now - s.Start >= -ScheduleRecordings.Lead && now - s.Start < ClassSlot.DefaultLength).MaxBy(s => s.Start)
            ?? own.Where(s => s.Start.Date == now.Date).MinBy(s => (s.Start - now).Duration());
    });

    public bool LinesUp(DateTime start, ClassSlot slot) => ScheduleRecordings.LinesUp(start, slot);

    public bool IsEvent(string name) => With(b =>
    {
        var wanted = WordLists.Fold(name);
        // Its folder of transcripts does not make a class of the timetable an event.
        if (b.Slots.Any(s => !s.IsEvent && WordLists.Fold(s.ClassName) == wanted)) return false;
        return Lists.Events().Any(e => WordLists.Fold(e.Name) == wanted)
            || (_folders.Contains(wanted) && !Lists.IsClassFolderName(name))
            || (b.Slots.Any(s => s.IsEvent && WordLists.Fold(s.ClassName) == wanted) && !Lists.IsClassFolderName(Files.SafeName(name)));
    });

    public void EnsureEvent(string name)
    {
        Lists.EnsureEvent(name);
        Refresh();
    }

    public bool EnsureClass(string name, string? course)
    {
        var classes = With(b => b.Slots.Where(s => !s.IsEvent && WordLists.IsRecordableClassName(s.ClassName)).Select(s => s.ClassName).Distinct().ToList());
        var elsewhere = Lists.EnsureClass(name, course, classes);
        Refresh();
        return elsewhere;
    }

    public void RecordingIs(DateTime? startedAt, string? name, ClassSlot? slot)
    {
        lock (_gate)
        {
            if (_active == (startedAt, name, slot)) return;
            _active = (startedAt, name, slot);
            // What just stopped is a file by now.
            if (startedAt is null) _scanned = default;
            _changed = true;
        }
        Tell();
    }

    // MARK: building

    T With<T>(Func<Built, T> ask)
    {
        T answer;
        lock (_gate)
        {
            Look(force: false);
            answer = ask(Current());
        }
        Tell();
        return answer;
    }

    void Tell()
    {
        bool tell;
        lock (_gate) (tell, _changed) = (_changed, false);
        if (tell) Changed?.Invoke();
    }

    /// <summary>Reads the upload and the recordings again when they are old.</summary>
    void Look(bool force)
    {
        var now = _clock.GetUtcNow();
        if (force || now - _uploadLooked >= FilesFresh || now < _uploadLooked)
        {
            _uploadLooked = now;
            var stamp = Stamp(UploadFile);
            if (stamp != _uploadStamp)
            {
                var upload = stamp.Length == 0 ? null : Files.ReadJson<Upload>(UploadFile);
                // Held by another program for a moment: what was read before still counts.
                if (upload is not null || stamp.Length == 0)
                    (_upload, _uploadStamp, _built) = (upload is { Text: null } ? upload with { Text = "" } : upload, stamp, null);
            }
        }
        if (now - _scanned >= RecordingsFresh || now < _scanned)
        {
            _scanned = now;
            _recordings = _scanner.Scan(_clock.LocalTimeZone);
            _folders = [.. new[] { _paths.Transcripts, _paths.Inbox }.SelectMany(Folders)];
            _recorded = null;
        }
    }

    static IEnumerable<string> Folders(string folder)
    {
        try
        {
            return Directory.Exists(folder)
                ? [.. Directory.GetDirectories(folder).Select(d => Path.GetFileName(d)!).Where(n => !n.StartsWith('.')).Select(WordLists.Fold)]
                : [];
        }
        catch (Exception e) when (Files.IsBusy(e)) { return []; }
    }

    static string Stamp(string file)
    {
        var info = new FileInfo(file);
        return info.Exists ? $"{info.LastWriteTimeUtc.Ticks}:{info.Length}" : "";
    }

    Built Current()
    {
        var today = LocalNow.Date;
        var lists = Lists.Stamp;
        if (_built is { } kept && kept.Day == today && kept.Lists == lists && kept.Upload == _uploadStamp && kept.Calendar == _calendarRead)
        {
            if (_recorded is null) Match(kept);
            return kept;
        }
        var slots = new List<ClassSlot>();
        var times = new List<ClassTime>();
        if (_upload is { } upload)
        {
            var file = IsCalendar(upload.Text) ? FromCalendar(upload.Text) : upload.Rows is null && upload.Text.Length > 0 ? FromText(upload.Text) : [];
            if (upload.Rows is null)
            {
                // A timetable that the Mac saved: the classes within its term, and every event.
                var first = Parse(upload.StartDate);
                var last = Parse(upload.EndDate);
                slots = [.. file.Select(f => f.Slot).Where(s => s.IsEvent || Within(s.Start, first, last))];
                times = [.. RowsOf(file).Select(r => r.Time)];
            }
            else
            {
                foreach (var row in upload.Rows)
                {
                    var (found, time) = Expand(row, file, today);
                    slots.AddRange(found);
                    times.Add(time);
                }
                // What the file has and the table never saw: an event or a class that got its word list since.
                var seen = (upload.Seen ?? []).ToHashSet(StringComparer.Ordinal);
                var unseen = file.Where(f => !seen.Contains(f.Source)).ToList();
                slots.AddRange(unseen.Select(f => f.Slot));
                times.AddRange(RowsOf(unseen).Select(r => r.Time));
            }
        }
        else if (FromGoogle() is { } events)
        {
            slots = [.. events.Select(f => f.Slot)];
            times = [.. RowsOf(events).Select(r => r.Time)];
        }
        slots = Merge(slots);
        var signature = string.Join("\n", slots.Select(s => $"{s.Key}|{s.ClassName}|{s.Room}|{s.End:s}"));
        if (_signature is not null && _signature != signature) _changed = true;
        _signature = signature;
        _built = new(today, lists, _uploadStamp, _calendarRead, slots, times);
        _recorded = null;
        Match(_built);
        if (_upload is not null || UsesCalendar) WriteCaches(slots);
        return _built;
    }

    static bool Within(DateTime start, DateOnly? from, DateOnly? until)
    {
        var day = DateOnly.FromDateTime(start);
        return (from is null || day >= from) && (until is null || day <= until);
    }

    /// <summary>The classes of a row, and the row as the window shows it: the file's own dates and hours while the row is
    /// as the file has it, else every week.</summary>
    (List<ClassSlot> Slots, ClassTime Time) Expand(Row row, List<FileSlot> file, DateTime today)
    {
        // A word list that names the code since then gives the class its name.
        if (row.Class == row.Course && row.Kind != "event" && Lists.Classes().TryGetValue(row.Course, out var called)) row = row with { Class = called };
        var from = Parse(row.From);
        var until = Parse(row.Until);
        var start = Time(row.Start);
        var end = Time(row.End);
        var stored = new ClassTime(row.Class, row.Day, start, end, row.Room, row.Kind, from, until);
        if (row.Of is not null)
        {
            var of = row.Of.ToHashSet(StringComparer.Ordinal);
            var theirs = file.Where(f => of.Contains(f.Source)).ToList();
            if (theirs.Count == 0) return ([], stored);
            var mine = theirs.Select(f => f.Slot).Where(m => Within(m.Start, from, until)).ToList();
            // In another time zone the hours of a calendar are others.
            var s = theirs[0].Slot;
            return (mine, stored with
            {
                Class = s.ClassName, Day = s.Start.DayOfWeek, Start = TimeOnly.FromDateTime(s.Start), End = TimeOnly.FromDateTime(s.Close),
                From = from ?? DateOnly.FromDateTime(theirs.Min(f => f.Slot.Start)),
                Until = until ?? (theirs.Any(f => f.Endless) ? null : DateOnly.FromDateTime(theirs.Max(f => f.Slot.Start))),
            });
        }
        var found = new List<ClassSlot>();
        var first = from ?? DateOnly.FromDateTime(today);
        var last = until ?? DateOnly.FromDateTime(today.AddDays(DaysAhead));
        foreach (var day in row.Dates is { Count: > 0 } dates ? dates.Select(Parse).OfType<DateOnly>().Where(d => d >= first && d <= last) : EveryWeek(row.Day, first, last))
        {
            var begins = day.ToDateTime(start);
            var ends = day.ToDateTime(end);
            if (ends < begins) ends = ends.AddDays(1);
            found.Add(new(begins, row.Course, row.Kind, row.Room ?? "", row.Class, ends > begins ? ends : null));
        }
        return (found, stored);
    }

    static IEnumerable<DateOnly> EveryWeek(DayOfWeek weekday, DateOnly first, DateOnly last)
    {
        var day = first.AddDays(((int)weekday - (int)first.DayOfWeek + 7) % 7);
        for (var n = 0; day <= last && n < 200; day = day.AddDays(7), n++) yield return day;
    }

    static List<ClassSlot> Merge(IEnumerable<ClassSlot> slots)
    {
        var seen = new Dictionary<string, ClassSlot>(StringComparer.Ordinal);
        foreach (var s in slots)
            if (!seen.TryGetValue(s.Key, out var old) || (old.Room.Length == 0 && s.Room.Length > 0) || (old.End is null && s.End is not null))
                seen[s.Key] = s;
        return [.. seen.Values.OrderBy(s => s.Start).ThenBy(s => s.ClassName, StringComparer.Ordinal)];
    }

    /// <summary>The classes and events of a calendar.</summary>
    List<FileSlot> FromCalendar(string text)
    {
        var today = LocalNow.Date;
        var nicknames = Lists.Nicknames();
        var classes = Lists.Classes();
        var events = Lists.Events();
        var occurrences = IcsCalendar.Parse(text).Occurrences(today.AddDays(-DaysBack), today.AddDays(DaysAhead), _clock.LocalTimeZone).OrderBy(o => o.Start).ToList();
        var titles = new ScheduleTitles(occurrences.DistinctBy(o => (o.Uid, o.Summary)).Select(o => (o.Summary, o.Repeats)), nicknames, classes, events);
        var found = new List<FileSlot>();
        // What could be a flight or a year: by course, the events it is in and their slots.
        var unsure = new Dictionary<string, Dictionary<(string, string), (IcsOccurrence First, List<ClassSlot> Slots)>>();
        foreach (var o in occurrences)
        {
            // A deadline in a Canvas feed ends when it starts.
            if (o.Status == "CANCELLED" || o.AllDay || o.Uid.StartsWith("event-assignment", StringComparison.Ordinal)) continue;
            var room = o.Location.Replace("\\", "").Trim();
            var end = o.End > o.Start ? o.End : null;
            var m = o.End == o.Start ? null : titles.Read(o.Summary, room.Length > 0);
            ClassSlot slot;
            if (m is not null) slot = new(o.Start, m.Course, m.Kind, room.Length == 0 ? m.Room : room, m.ClassName, end);
            else if (EventOf(o.Summary, events) is { } name) slot = new(o.Start, name, "event", room, name, end);
            else continue;
            var length = o.End is { } till ? (till - o.Start).TotalMinutes : 0;
            found.Add(new(slot, string.Create(CultureInfo.InvariantCulture, $"{o.Written:ddd HH:mm} {length:0} {o.Location}|{o.Summary}"), o.Endless));
            if (m is not { Sure: false }) continue;
            if (!unsure.TryGetValue(m.Course, out var of)) unsure[m.Course] = of = [];
            var one = o.Repeats ? (o.Uid, o.Summary) : (o.Uid, $"{o.Summary} {o.Start:s}");
            if (!of.TryGetValue(one, out var e)) of[one] = e = (o, []);
            e.Slots.Add(slot);
        }
        // Without "UA 1234", a flight, and "FIFA 2026": a class comes every week or many times, and the number of an
        // unknown one is not the hour, nor the year.
        foreach (var (course, of) in unsure)
        {
            var number = string.Concat(course.SkipWhile(char.IsLetter));
            var odd = !ScheduleTitles.IsSubject(string.Concat(course.TakeWhile(char.IsLetter))) && of.Values.Any(e =>
                number == e.First.Start.ToString("HHmm", CultureInfo.InvariantCulture)
                || (!e.First.Repeats && int.TryParse(number, out var year) && Math.Abs(year - e.First.Start.Year) < 2));
            if (!odd && !(of.Count == 1 && !of.Values.First().First.Repeats)) continue;
            var strangers = of.Values.SelectMany(e => e.Slots).ToHashSet(ReferenceEqualityComparer.Instance);
            found.RemoveAll(f => strangers.Contains(f.Slot));
        }
        var kept = Merge(found.Select(f => f.Slot)).ToHashSet(ReferenceEqualityComparer.Instance);
        return [.. found.Where(f => kept.Contains(f.Slot)).OrderBy(f => f.Slot.Start)];
    }

    /// <summary>A calendar title that is a known event, or that event's name followed by more words.</summary>
    static string? EventOf(string title, IReadOnlyList<EventName> events)
    {
        var folded = WordLists.Fold(System.Text.RegularExpressions.Regex.Replace(title, @"\s+", " ").Trim());
        if (folded.Length == 0) return null;
        return events.FirstOrDefault(e =>
        {
            var w = WordLists.Fold(e.Word);
            return folded == w || folded.StartsWith(w + " ", StringComparison.Ordinal) || folded.StartsWith(w + ",", StringComparison.Ordinal)
                || folded.StartsWith(w + ":", StringComparison.Ordinal);
        })?.Name;
    }

    static List<Listed> RowsOf(List<FileSlot> slots) =>
    [
        .. slots.GroupBy(f => (f.Slot.ClassName, f.Slot.Course, f.Slot.Kind, f.Slot.Start.DayOfWeek, Start: TimeOnly.FromDateTime(f.Slot.Start), End: TimeOnly.FromDateTime(f.Slot.Close), f.Slot.Room))
            .Select(g => new Listed(new(g.Key.ClassName, g.Key.DayOfWeek, g.Key.Start, g.Key.End, Blank(g.Key.Room), g.Key.Kind,
                DateOnly.FromDateTime(g.Min(f => f.Slot.Start)), g.Any(f => f.Endless) ? null : DateOnly.FromDateTime(g.Max(f => f.Slot.Start))), g.Key.Course, [.. g]))
            // Monday first.
            .OrderBy(r => ((int)r.Time.Day + 6) % 7).ThenBy(r => r.Time.Start).ThenBy(r => r.Time.Class, StringComparer.CurrentCultureIgnoreCase).ThenBy(r => r.Time.From),
    ];

    /// <summary>The row of the file that this one still is: the same class at the same time, within its dates.</summary>
    static Listed? Original(ClassTime t, List<Listed> rows) => rows.FirstOrDefault(r =>
        WordLists.Fold(r.Time.Class) == WordLists.Fold(t.Class) && r.Time.Day == t.Day && Clock(r.Time.Start) == Clock(t.Start) && Clock(r.Time.End) == Clock(t.End)
        && Blank(r.Time.Room) == Blank(t.Room) && string.Equals(r.Time.Kind ?? "", t.Kind ?? "", StringComparison.OrdinalIgnoreCase)
        && (r.Time.From is null || t.From >= r.Time.From) && (r.Time.Until is null || t.Until <= r.Time.Until));

    static int Matching(IReadOnlyList<ClassTime> times, Reading reading) => times.Count(t => Original(t, reading.Rows) is not null);

    /// <summary>What was typed as a class: a word list's code or nickname stands for its class.</summary>
    (string Class, string Course) Resolve(string typed)
    {
        var name = typed.Trim();
        var fold = WordLists.Fold(name);
        var nickname = Lists.Nicknames().FirstOrDefault(n => WordLists.Fold(n.ClassName) == fold)
            ?? Lists.Nicknames().FirstOrDefault(n => WordLists.Fold(n.Word) == fold);
        if (nickname is not null) return (nickname.ClassName, nickname.Code.Length > 0 ? nickname.Code : nickname.ClassName);
        return (name, name);
    }

    // MARK: recordings

    bool Covered(ClassSlot slot, Built built)
    {
        if (_recorded is null) Match(built);
        if (_recorded!.Contains(slot.Key)) return true;
        if (_active.Start is not { } started) return false;
        if (_active.Slot is { } own && (own.Key == slot.Key || ScheduleRecordings.SidecarMatches(
                new() { ["class"] = own.ClassName, ["course"] = own.Course, ["kind"] = own.Kind }, own.Start, slot))) return true;
        var name = _active.Name is { Length: > 0 } n ? n : "Meeting";
        return ScheduleRecordings.Matches(ScheduleRecordings.Make(name, started, [name], [], _clock.LocalTimeZone), slot, Wanted(slot));
    }

    /// <summary>Each recording is of one class: the one its slot.json names, so a tutorial does not clear the lecture before
    /// it, else the nearest that fits.</summary>
    void Match(Built built)
    {
        var found = new HashSet<string>(StringComparer.Ordinal);
        var slots = built.Slots;
        var wanted = new Dictionary<(string, string, string), List<string>>();
        foreach (var recording in _recordings)
        {
            // Only classes near its times can be the one.
            var near = new List<ClassSlot>();
            foreach (var at in recording.Scheduled is { } s ? recording.Starts.Append(s) : recording.Starts)
                for (var i = From(slots, at.AddDays(-2)); i < slots.Count && slots[i].Start <= at.AddDays(1); i++) near.Add(slots[i]);
            var best = near.FirstOrDefault(s => ScheduleRecordings.SidecarMatches(recording.Sidecar, recording.Scheduled, s))
                ?? near.Where(s =>
                {
                    var key = (s.ClassName, s.Course, s.Kind);
                    if (!wanted.TryGetValue(key, out var names)) wanted[key] = names = Wanted(s);
                    return ScheduleRecordings.Matches(recording, s, names);
                }).MinBy(s => recording.Starts.Min(at => (at - s.Start).Duration()));
            if (best is not null) found.Add(best.Key);
        }
        if (_matched is not null && !_matched.SetEquals(found)) _changed = true;
        _recorded = _matched = found;
    }

    /// <summary>The first slot that starts at or after the time.</summary>
    static int From(List<ClassSlot> slots, DateTime at)
    {
        int low = 0, high = slots.Count;
        while (low < high)
        {
            var middle = (low + high) / 2;
            if (slots[middle].Start < at) low = middle + 1; else high = middle;
        }
        return low;
    }

    /// <summary>Names that mean this class: its own, its course code and the words of its list.</summary>
    List<string> Wanted(ClassSlot slot)
    {
        List<string> names = [slot.ClassName, slot.Course];
        var cls = WordLists.Fold(slot.ClassName);
        if (slot.IsEvent) names.AddRange(Lists.Events().Where(e => WordLists.Fold(e.Name) == cls).Select(e => e.Word));
        else
            foreach (var n in Lists.Nicknames())
                if (WordLists.Fold(n.ClassName) == cls || (n.Code.Length > 0 && WordLists.Fold(n.Code) == WordLists.Fold(slot.Course)))
                    names.AddRange([n.Word, n.ClassName, n.Code]);
        return [.. names.Select(n => n.Trim()).Where(n => n.Length > 0).Distinct(StringComparer.OrdinalIgnoreCase).OrderByDescending(n => n.Length)];
    }

    // MARK: the Mac's files

    string Cache(string name) => Path.Combine(_paths.Support, name);

    static readonly JsonSerializerOptions Compact = new(Files.Json)
    {
        WriteIndented = false,
        DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
    };

    /// <summary>classes.json has the classes to come, past-classes.json those of this month and last month, and
    /// class-list.json one name per class.</summary>
    void WriteCaches(List<ClassSlot> slots)
    {
        var now = LocalNow;
        var asked = RecordReminder.DefaultAfter + RecordReminder.Stays;
        var coming = slots.Where(s => s.Close > now || s.Start >= now - asked).ToList();
        // Two weeks, or the first two of a term that is still ahead.
        var horizon = now.Date.AddDays(14);
        if (coming.Count > 0 && coming[0].Start >= horizon) horizon = coming[0].Start.Date.AddDays(14);
        var lastMonth = new DateTime(now.Year, now.Month, 1).AddMonths(-1);
        Write("classes.json", AsMac(coming.Where(s => s.Start < horizon)));
        Write("past-classes.json", AsMac(slots.Where(s => now >= s.Close && s.Start >= lastMonth && s.Start <= now)));
        Write("class-list.json", new JsonArray([.. slots.Where(s => !s.IsEvent && s.ClassName.Length > 0).Select(s => s.ClassName)
            .Distinct().Order(StringComparer.Ordinal).Select(n => (JsonNode?)JsonValue.Create(n))]));

        void Write(string name, JsonNode node)
        {
            var text = node.ToJsonString(Compact);
            var file = Cache(name);
            try
            {
                if (!File.Exists(file) || Files.ReadText(file) != text) Files.WriteWhole(file, text);
            }
            catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"record-reminder: {name} could not be written: {e.Message}"); }
        }
    }

    /// <summary>Swift writes a date as the seconds since 2001 began in UTC.</summary>
    JsonArray AsMac(IEnumerable<ClassSlot> slots)
    {
        var epoch = new DateTime(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        double Seconds(DateTime local)
        {
            var zone = _clock.LocalTimeZone;
            local = DateTime.SpecifyKind(local, DateTimeKind.Unspecified);
            if (zone.IsInvalidTime(local)) local = local.AddHours(1);
            return (TimeZoneInfo.ConvertTimeToUtc(local, zone) - epoch).TotalSeconds;
        }
        return new JsonArray([.. slots.Select(s =>
        {
            var node = new JsonObject { ["start"] = Seconds(s.Start), ["course"] = s.Course, ["kind"] = s.Kind, ["room"] = s.Room, ["className"] = s.ClassName };
            if (s.End is { } end) node["end"] = Seconds(end);
            return (JsonNode?)node;
        })]);
    }

    static string? Blank(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();
    static string Clock(TimeOnly t) => t.ToString("HH:mm", CultureInfo.InvariantCulture);
    static TimeOnly Time(string s) => TimeOnly.TryParseExact(s, "HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out var t) ? t : default;
    static string? Day(DateOnly? d) => d?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
    static DateOnly? Parse(string? s) => DateOnly.TryParseExact(s, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d) ? d : null;
}
