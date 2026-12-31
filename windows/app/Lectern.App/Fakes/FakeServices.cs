// Sample lectures and services that do nothing outside this process, for building, drawing and testing every page.
using System.IO;
using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeServices  
{
    public Services Services { get; private set; }
    public FakeRecorder Recorder { get; } = new();
    public FakeLibrary Library { get; } = new();
    public FakeSchedule Schedule { get; }
    public FakeEngine Engine { get; } = new();
    public FakeSettings Settings { get; } = new();

    public FakeServices(bool empty = false)
    {
        // A short path, because Settings shows it.
        var root = Path.Combine(Path.GetPathRoot(Environment.SystemDirectory)!, "Sample");
        if (Directory.Exists(root)) Directory.Delete(root, true);
        var paths = new LecternPaths(Path.Combine(root, "Support"), Path.Combine(root, "Lectern"), Path.Combine(root, "engine"));
        Schedule = new(Library);
        Services = new(paths, Recorder, Library, Schedule, Engine, Settings) { Spelling = new FakeSpelling() };
        AddCalendars(empty);
        AddClasses(empty);
        AddStudy(empty);
        AddModels(empty);
        AddApp(empty);
        AddAccount(empty);
        Settings.Set(s => s with { MeetingsFolder = paths.Meetings, DraftModel = "cohere-nano", AccurateModel = "cohere2", SetUp = !empty });
        if (empty) { Library.Clear(); Schedule.Clear(); return; }
        Directory.CreateDirectory(paths.Vocab);
        foreach (var cls in Library.Classes) File.WriteAllText(Path.Combine(paths.Vocab, cls + ".txt"), Sample.WordList(cls));
        Engine.Jobs = Sample.Jobs;
    }

    // Parts with a file of their own, Fakes/Fake<name>.cs.
    partial void AddCalendars(bool empty);
    partial void AddClasses(bool empty);
    partial void AddStudy(bool empty);
    partial void AddModels(bool empty);
    partial void AddApp(bool empty);
    partial void AddAccount(bool empty);
}

public sealed partial class FakeRecorder : IRecorder
{
    private DateTime began;
    private double before;
    public List<TimedNote> Marks { get; } = [];
    IReadOnlyList<TimedNote> IRecorder.Marks => Marks;
    private IReadOnlyList<UnsavedRecording> unsaved = [];
    public IReadOnlyList<UnsavedRecording> Unsaved { get => unsaved; set { unsaved = value; Changed?.Invoke(Status); } }
    public Task SaveUnsavedAsync(string id) { Unsaved = [.. unsaved.Where(u => u.Id != id)]; return Task.CompletedTask; }
    public RecordingRequest? Asked { get; private set; }
    public RecorderStatus Status { get; private set; } = new(RecorderState.Idle, null, TimeSpan.Zero, 0, null);
    public event Action<RecorderStatus>? Changed;

    public void Set(RecorderStatus status) { Status = status; Changed?.Invoke(status); }

    public IReadOnlyList<AudioSource> Microphones() => [new("mic-1", "Microphone Array", false), new("mic-2", "USB microphone", false)];
    public IReadOnlyList<AudioSource> Apps() => [new("app-1", "Microsoft Edge", true), new("app-2", "Zoom", true)];

    public async Task StartAsync(RecordingRequest request)
    {
        Asked = request;
        Marks.Clear();
        (began, before) = (Clock.Now, 0);
        Set(new(RecorderState.Recording, request.Class, TimeSpan.Zero, 0.3, null));
        var random = new Random(1);
        while (Status.State == RecorderState.Recording && Clock.Fixed is null)
        {
            await Task.Delay(100);
            if (Status.State == RecorderState.Recording)
                Set(Status with { Elapsed = Clock.Now - began + TimeSpan.FromSeconds(before), Level = 0.2 + random.NextDouble() * 0.5 });
        }
    }

    public void Mark(MarkKind kind)
    {
        Marks.Add(new(Status.Elapsed.TotalSeconds, Lectern.App.Marks.All.First(m => m.Kind == kind).Title));
        Changed?.Invoke(Status);
    }

    public Task<string?> StopAsync()
    {
        Set(new(RecorderState.Idle, null, TimeSpan.Zero, 0, null));
        return Task.FromResult<string?>("lecture.m4a");
    }
}

public sealed partial class FakeLibrary : ILibrary
{
    private List<Lecture> lectures = [.. Sample.Lectures()];
    public IReadOnlyList<Lecture> Lectures => lectures;
    public IReadOnlyList<string> Classes { get; private set; } = Sample.Classes;
    public event Action? Changed;
    public List<string> Done { get; } = [];

    public void Clear() { lectures = []; Classes = []; Changed?.Invoke(); }
    public void Add(Lecture lecture) { lectures.Insert(0, lecture); Changed?.Invoke(); }

    public Transcript Open(Lecture lecture) => Edited(lecture);

    public IReadOnlyList<SearchHit> Search(string query, string? inClass = null, CancellationToken stop = default)
    {
        if (query.Trim() is not { Length: > 0 } q) return [];
        List<SearchHit> hits = [];
        foreach (var lecture in lectures.Where(l => inClass is null || (l.Class ?? "") == inClass))
        {
            stop.ThrowIfCancellationRequested();
            if (lecture.Title.Contains(q, StringComparison.OrdinalIgnoreCase)) hits.Add(new(lecture, null, lecture.Title));
            foreach (var turn in Open(lecture).Turns.Where(t => t.Text.Contains(q, StringComparison.OrdinalIgnoreCase)))
            {
                var at = turn.Text.IndexOf(q, StringComparison.OrdinalIgnoreCase);
                var from = Math.Max(0, turn.Text.LastIndexOf(' ', Math.Max(0, at - 30)));
                hits.Add(new(lecture, turn.Words.FirstOrDefault(w => w.Text.Contains(q.Split(' ')[0], StringComparison.OrdinalIgnoreCase))?.Start ?? turn.Start,
                    (from > 0 ? "…" : "") + turn.Text[from..Math.Min(turn.Text.Length, at + 60)].Trim() + "…"));
            }
        }
        return hits;
    }

    private void Swap(Lecture lecture, Func<Lecture, Lecture> change)
    {
        var i = lectures.FindIndex(l => l.Id == lecture.Id);
        if (i >= 0) lectures[i] = change(lectures[i]);
        Changed?.Invoke();
    }
    public void Rename(Lecture lecture, string title) { Done.Add($"rename {title}"); Swap(lecture, l => l with { Title = title }); }
    public void Move(Lecture lecture, string? toClass) { Done.Add($"move {toClass}"); Swap(lecture, l => l with { Class = toClass }); }
    public void Delete(Lecture lecture) { Done.Add($"delete {lecture.Title}"); lectures.RemoveAll(l => l.Id == lecture.Id); Changed?.Invoke(); }
    public Task ImportAsync(IReadOnlyList<string> files, string? toClass) { Done.Add($"import {files.Count} {toClass}"); return Task.CompletedTask; }
}

public sealed partial class FakeSchedule(FakeLibrary library) : ISchedule
{
    public IReadOnlyList<ClassTime> Times { get; private set; } = Sample.Times;
    public event Action? Changed;
    public void Clear() { Times = []; Changed?.Invoke(); }
    /// <summary>A test sets this to keep a reading going.</summary>
    public TaskCompletionSource? Gate { get; set; }
    public async Task<IReadOnlyList<ClassTime>> ReadAsync(string file)
    {
        await Task.Delay(Clock.Fixed is null ? 800 : 1);
        if (Gate is { } gate) await gate.Task;
        if (Path.GetFileName(file).StartsWith("empty")) return [];
        if (file.EndsWith(".txt")) throw new InvalidDataException("No class times were found in this file.");
        return Sample.Times;
    }
    public void Save(IReadOnlyList<ClassTime> times) { Times = [.. times]; Changed?.Invoke(); }

    public IReadOnlyList<Session> Between(DateTime from, DateTime to)
    {
        List<Session> all = [];
        for (var day = from.Date; day < to; day = day.AddDays(1))
            foreach (var t in Times.Where(t => t.Day == day.DayOfWeek && (t.From is not { } f || f <= DateOnly.FromDateTime(day)) && (t.Until is not { } u || u >= DateOnly.FromDateTime(day))))
            {
                DateTime start = day + t.Start.ToTimeSpan(), end = day + t.End.ToTimeSpan();
                if (start < to && end > from)
                    all.Add(new(t.Class, start, end, t.Room, library.Lectures.Any(l => l.Class == t.Class && l.StartedAt >= start.AddMinutes(-15) && l.StartedAt < end)));
            }
        return [.. all.OrderBy(s => s.Start)];
    }
    public Session? Now => Between(Clock.Today, Clock.Today.AddDays(1)).FirstOrDefault(s => s.Start <= Clock.Now && s.End > Clock.Now);
}

public sealed partial class FakeEngine : IEngine
{
    private IReadOnlyList<Job> jobs = [];
    public IReadOnlyList<Job> Jobs { get => jobs; set { jobs = value; Changed?.Invoke(); } }
    private string? liveDraft;
    public string? LiveDraft { get => liveDraft; set { liveDraft = value; Changed?.Invoke(); } }
    private DownloadStatus download = new(false, null, 1, null);
    public DownloadStatus Download { get => download; set { download = value; Changed?.Invoke(); } }
    public event Action? Changed;
    public bool ModelsReady { get; set; } = true;
    public bool HasGpu { get; set; } = true;
    /// <summary>The accurate model that needs no card is offered too.</summary>
    public bool OnProcessor { get; set; }
    public List<string> Done { get; } = [];

    public IReadOnlyList<ModelChoice> DraftModels() =>
    [
        new("cohere-nano", "Cohere Nano", "The best draft on any PC.", 528_000_000, ModelsReady, true) { Languages = 14, MemoryGb = 1, Recommended = true },
        new("v2", "Parakeet v2", "English only, with more mistakes.", 730_000_000, false, true) { MemoryGb = 1.5 },
    ];
    public IReadOnlyList<ModelChoice> AccurateModels() =>
    [
        new("cohere2", "Cohere Transcribe 2.0", "A slower second pass on your graphics card, overnight.", 4_800_000_000, ModelsReady, HasGpu) { Languages = 14, MemoryGb = 8, OnCard = true, Recommended = HasGpu, WhyNot = HasGpu ? "" : "This PC has no NVIDIA graphics card that Lectern can use." },
        .. OnProcessor ? [new ModelChoice("cohere2-cpu", "Cohere Transcribe 2.0 on the processor", "As exact, and slower.", 2_352_000_000, false, true) { Languages = 14, MemoryGb = 11, Recommended = !HasGpu }] : (ModelChoice[])[],
        new("qwen3", "Qwen3-ASR", "An alternative for lectures the first one gets wrong.", 3_900_000_000, false, false),
    ];
    public async Task DownloadAsync(CancellationToken stop = default)
    {
        Done.Add("download");
        for (var i = 0; i <= 100 && Clock.Fixed is null; i++)
        {
            Download = new(i < 100, i < 100 ? "Downloading what transcripts need" : null, i / 100.0, null);
            await Task.Delay(80, stop);
        }
    }
    public void RunNow() => Done.Add("run");
    public void RunAccurateNow() => Done.Add("run accurate");
    public void Retry(Job job) { Done.Add($"retry {job.Name}"); Jobs = [.. jobs.Select(j => j == job ? j with { Stage = JobStage.Waiting, Detail = null } : j)]; }
}

public sealed partial class FakeSettings : ISettingsStore
{
    public Settings Current { get; private set; } = new();
    public event Action<Settings>? Changed;
    public int Saves { get; private set; }
    /// <summary>Saving fails with these words.</summary>
    public string? Refuse { get; set; }
    public string? ShortcutProblem { get; set; }
    public void Save(Settings settings)
    {
        if (Refuse is { } why) throw new IOException(why);
        Saves++;
        Current = settings;
        Changed?.Invoke(settings);
    }
    public void Set(Func<Settings, Settings> change) => Save(change(Current));
}
