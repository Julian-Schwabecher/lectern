// What the window may ask of the rest of Lectern. Lectern.Core and Lectern.Windows implement it; Lectern.App only
// uses it. Events can come from any thread.
namespace Lectern.Core;

/// <summary>Where Lectern keeps things. LECTERN_SUPPORT and MEETINGS_DIR replace the defaults, as in the engine.</summary>
public sealed record LecternPaths(string Support, string Meetings, string Engine)
{
    public string Inbox => Path.Combine(Meetings, "Inbox");
    public string Transcripts => Path.Combine(Meetings, "Transcripts");
    public string Processed => Path.Combine(Meetings, "Processed");
    public string Failed => Path.Combine(Meetings, "Failed");
    public string Vocab => Path.Combine(Meetings, "Vocab");
}

public enum RecorderState { Idle, Starting, Recording, Saving, Failed }

public enum MarkKind { DidntFollow, Matters, Deadline }

public sealed record AudioSource(string Id, string Name, bool IsApp);

/// <summary>Class null: the class or event that is on now, and without one the transcript names it. Class "": New recording,
/// chosen by hand while a class can be on. "One-off": a one-off. Anything else is a class or an event by name.
/// Source null: the microphone of Settings.</summary>
public sealed record RecordingRequest(string? Class, AudioSource? Source)
{
    /// <summary>A name of its own, that is no class. It wins over Class.</summary>
    public string? Title { get; init; }
}

public sealed record RecorderStatus(RecorderState State, string? Title, TimeSpan Elapsed, double Level, string? Warning);

public partial interface IRecorder
{
    RecorderStatus Status { get; }
    event Action<RecorderStatus>? Changed;
    IReadOnlyList<AudioSource> Microphones();
    IReadOnlyList<AudioSource> Apps();
    Task StartAsync(RecordingRequest request);
    void Mark(MarkKind kind);
    /// <summary>Saves into the Inbox and returns the file. Null when it could not be saved: it is then in Unsaved.</summary>
    Task<string?> StopAsync();
    /// <summary>The marks of the recording that is running.</summary>
    IReadOnlyList<TimedNote> Marks => [];
    /// <summary>Recordings that a crash or a failed save left behind. They are saved at the start; these need a click.</summary>
    IReadOnlyList<UnsavedRecording> Unsaved => [];
    Task SaveUnsavedAsync(string id) => Task.CompletedTask;
}

/// <summary>Seconds is 0 when its sound cannot be read. Problem says why it is not saved.</summary>
public sealed record UnsavedRecording(string Id, string Title, DateTime StartedAt, double Seconds, bool Saving, string? Problem);

public enum LectureState { Draft, Final, Failed }

public sealed partial record Lecture(string Id, string Title, string? Class, DateTime? StartedAt, TimeSpan Duration,
    LectureState State, string JsonPath, string? AudioPath);

public sealed record Word(string Text, double Start, double End, bool Uncertain);

public sealed partial record Turn(string Speaker, double Start, double End, string Text, IReadOnlyList<Word> Words);

public sealed record TimedNote(double Time, string Label);

public sealed partial record Transcript(Lecture Lecture, IReadOnlyList<Turn> Turns, IReadOnlyList<TimedNote> Marks,
    IReadOnlyList<TimedNote> Chapters, IReadOnlyList<TimedNote> Slides, string? NotesMarkdown);

public sealed record SearchHit(Lecture Lecture, double? Time, string Snippet);

public partial interface ILibrary
{
    IReadOnlyList<Lecture> Lectures { get; }
    IReadOnlyList<string> Classes { get; }
    event Action? Changed;
    Transcript Open(Lecture lecture);
    IReadOnlyList<SearchHit> Search(string query, string? inClass = null, CancellationToken stop = default);
    void Rename(Lecture lecture, string title);
    void Move(Lecture lecture, string? toClass);
    /// <summary>Into the Recycle Bin, never deleted for good.</summary>
    void Delete(Lecture lecture);
    /// <summary>Copies recordings or other apps' exports into the Inbox.</summary>
    Task ImportAsync(IReadOnlyList<string> files, string? toClass);
}

public sealed record ClassTime(string Class, DayOfWeek Day, TimeOnly Start, TimeOnly End, string? Room, string? Kind,
    DateOnly? From, DateOnly? Until);

public sealed record Session(string Class, DateTime Start, DateTime End, string? Room, bool Recorded);

public partial interface ISchedule
{
    IReadOnlyList<ClassTime> Times { get; }
    event Action? Changed;
    /// <summary>Reads .ics, a PDF or a picture. Nothing is saved until Save.</summary>
    Task<IReadOnlyList<ClassTime>> ReadAsync(string file);
    void Save(IReadOnlyList<ClassTime> times);
    IReadOnlyList<Session> Between(DateTime from, DateTime to);
    Session? Now { get; }
}

public enum JobStage { Waiting, Draft, Accurate, Failed }

public sealed partial record Job(string Name, JobStage Stage, double? Progress, string? Detail);

public sealed partial record ModelChoice(string Id, string Name, string Description, long DownloadBytes, bool Ready, bool FitsThisPc);

public sealed partial record DownloadStatus(bool Running, string? What, double Progress, string? Error);

public partial interface IEngine
{
    IReadOnlyList<Job> Jobs { get; }
    /// <summary>The words so far of the recording that is running, or null.</summary>
    string? LiveDraft { get; }
    DownloadStatus Download { get; }
    event Action? Changed;
    IReadOnlyList<ModelChoice> DraftModels();
    /// <summary>Without "off", which every PC can choose.</summary>
    IReadOnlyList<ModelChoice> AccurateModels();
    Task DownloadAsync(CancellationToken stop = default);
    void RunNow();
    /// <summary>The accurate pass now, whatever the hour.</summary>
    void RunAccurateNow();
    void Retry(Job job);
}

/// <summary>What Settings shows. The engine gets it through the agents' files. Everything that sends a lecture off this
/// PC is off until it is turned on.</summary>
public sealed partial record Settings
{
    public string MeetingsFolder { get; init; } = "";
    public string DraftModel { get; init; } = "";
    public string AccurateModel { get; init; } = "off";
    public bool RunAtSignIn { get; init; } = true;
    public bool Reminders { get; init; } = true;
    public bool OnlyOnPower { get; init; }
    public int NightStart { get; init; } = 1;
    public int NightEnd { get; init; } = 7;
    public bool WakeAtNight { get; init; }
    public string? RecordShortcut { get; init; }
    public string? MicrophoneId { get; init; }
    public bool ClaudeSorts { get; init; }
    public bool ClaudeNotes { get; init; }
    public bool SetUp { get; init; }
}

public partial interface ISettingsStore
{
    Settings Current { get; }
    event Action<Settings>? Changed;
    /// <summary>Why the shortcut that is set does not work, such as another app holding it, or null.</summary>
    string? ShortcutProblem => null;
    /// <summary>Saves, and brings the agents' files and the scheduled tasks in line.</summary>
    void Save(Settings settings);
}

/// <summary>A part that came later is a property with `init` in a file of its own, null in a test that has none.</summary>
public sealed partial record Services(LecternPaths Paths, IRecorder Recorder, ILibrary Library, ISchedule Schedule,
    IEngine Engine, ISettingsStore Settings)
{
}
