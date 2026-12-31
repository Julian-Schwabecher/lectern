// What the window may ask about class times beyond the timetable itself: Google Calendar, classes without a recording, and
// the class list.
namespace Lectern.Core;

public sealed partial record Services
{
    public IGoogleCalendar? Google { get; init; }
    /// <summary>Shows a sample of the record reminder. False: Windows shows no notifications of Lectern's.</summary>
    public Func<bool>? SampleReminder { get; init; }
}

public sealed partial record Settings
{
    /// <summary>How many minutes into a class Lectern asks: one of RecordReminder.Delays.</summary>
    public int ReminderMinutes { get; init; } = 10;
    /// <summary>What the setup was told about class times: "" when it never asked, "later" or "none".</summary>
    public string ClassTimes { get; init; } = "";
}

/// <summary>A class as the class list shows it. Times: "Mon, Wed 10:00; Fri 14:00".</summary>
public sealed record ClassSummary(string Class, string Code, string Times, string Rooms);

/// <summary>A picture that was copied: 32-bit pixels, blue first, from the top.</summary>
public sealed record CopiedPicture(int Width, int Height, byte[] Bgra);

public partial interface ISchedule
{
    /// <summary>A timetable that was copied. Nothing is saved until Save. Throws with words for the user, as ReadAsync does.</summary>
    Task<IReadOnlyList<ClassTime>> ReadTextAsync(string text) => throw new NotSupportedException();
    Task<IReadOnlyList<ClassTime>> ReadPictureAsync(CopiedPicture picture) => throw new NotSupportedException();
    /// <summary>The file the class times are from, "Google Calendar", or null when there are none or they were typed.</summary>
    string? Source => null;
    /// <summary>The class times come from Google Calendar and change with it, so they can't be edited here.</summary>
    bool FollowsCalendar => false;
    /// <summary>Forgets the timetable and every class time. Google Calendar is not asked again until UseCalendar.</summary>
    void Clear() => Save([]);
    /// <summary>Takes the class times from Google Calendar. `replace`: the user said yes to that instead of the timetable, which
    /// goes to the Recycle Bin. Throws, and changes nothing, when there is a timetable without that yes, or the calendar was never read.</summary>
    void UseCalendar(bool replace = false) { }
    /// <summary>`read`: what ReadAsync gave for this table, or null when it is the one in use with changes. The days a class was
    /// read with are taken from there and from nowhere else.</summary>
    void Save(IReadOnlyList<ClassTime> times, IReadOnlyList<ClassTime>? read) => Save(times);
    /// <summary>Puts these beside the class times there are, none of which changes.</summary>
    void Add(IReadOnlyList<ClassTime> times, IReadOnlyList<ClassTime>? read) => Save([.. Times, .. times]);
    /// <summary>Classes of this and last month that are over and have no recording, oldest first. Nothing before the first recording.</summary>
    IReadOnlyList<Session> Missed => [];
    /// <summary>What a recording that is added for this class has to say, and gives the class its word list if it has none.</summary>
    (ClassSlot Slot, bool Elsewhere) Prepare(Session session) => (new(session.Start, session.Class, "lecture", session.Room ?? "", session.Class, session.End), false);
    /// <summary>Each class of the timetable with its code, its times in a week and its rooms.</summary>
    IReadOnlyList<ClassSummary> Classes => [];
}

public partial interface ILibrary
{
    /// <summary>Copies a recording into the Inbox as the one of this class, on its day. Its name and slot.json say so.
    /// `elsewhere`: the class's lectures are filed under another one.</summary>
    Task ImportForAsync(string file, ClassSlot slot, bool elsewhere) => ImportAsync([file], slot.ClassName);
}

/// <summary>An event that repeats, in one of the calendars. When: "Mon 14:00".</summary>
public sealed record RepeatingEvent(string EventId, string CalendarId, string CalendarName, string Title, string When, string Room);

/// <summary>An event that somebody chose as the lecture of a class. The fields are those of the Mac's google-lectures.json.</summary>
public sealed record LecturePick(string EventId, string CalendarId, string Title, string ClassName, string Kind = "lecture", string Source = "google");

/// <summary>Read: when the events were last read. Problem: why the last reading failed, or null.</summary>
public sealed record CalendarStatus(bool HasClient, bool Connected, bool Busy, DateTime? Read, string? Problem);

public interface IGoogleCalendar
{
    CalendarStatus Status { get; }
    event Action? Changed;
    /// <summary>Keeps the client file that Google gave for the user's own project. Throws with words when it is none.</summary>
    void UseClient(string file);
    /// <summary>Opens the browser, and waits until the sign-in is done there. Throws with words for the user.</summary>
    Task ConnectAsync(CancellationToken stop = default);
    /// <summary>Forgets the sign-in here and at Google. The client file and the chosen events stay.</summary>
    Task DisconnectAsync();
    /// <summary>The repeating events of the next 8 weeks. Throws with words for the user.</summary>
    Task<IReadOnlyList<RepeatingEvent>> EventsAsync(CancellationToken stop = default);
    IReadOnlyList<LecturePick> Lectures { get; }
    void Add(RepeatingEvent one, string cls);
    void Remove(LecturePick one);
    /// <summary>Reads the class times again. Never throws: Status says how it went.</summary>
    Task RefreshAsync(CancellationToken stop = default);
}
