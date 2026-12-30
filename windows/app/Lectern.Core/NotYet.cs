// Stand-ins that keep the window usable until each piece lands. They go away one by one.
namespace Lectern.Core;

public sealed class NoRecorder : IRecorder
{
    public RecorderStatus Status { get; } = new(RecorderState.Idle, null, TimeSpan.Zero, 0, null);
    public event Action<RecorderStatus>? Changed { add { } remove { } }
    public IReadOnlyList<AudioSource> Microphones() => [];
    public IReadOnlyList<AudioSource> Apps() => [];
    public Task StartAsync(RecordingRequest request) => Task.CompletedTask;
    public void Mark(MarkKind kind) { }
    public Task<string?> StopAsync() => Task.FromResult<string?>(null);
}

public sealed class NoLibrary : ILibrary
{
    public IReadOnlyList<Lecture> Lectures => [];
    public IReadOnlyList<string> Classes => [];
    public event Action? Changed { add { } remove { } }
    public Transcript Open(Lecture lecture) => new(lecture, [], [], [], [], null);
    public IReadOnlyList<SearchHit> Search(string query, string? inClass = null, CancellationToken stop = default) => [];
    public void Rename(Lecture lecture, string title) { }
    public void Move(Lecture lecture, string? toClass) { }
    public void Delete(Lecture lecture) { }
    public Task ImportAsync(IReadOnlyList<string> files, string? toClass) => Task.CompletedTask;
}

public sealed class NoSchedule : ISchedule
{
    public IReadOnlyList<ClassTime> Times => [];
    public event Action? Changed { add { } remove { } }
    public Task<IReadOnlyList<ClassTime>> ReadAsync(string file) => Task.FromResult<IReadOnlyList<ClassTime>>([]);
    public void Save(IReadOnlyList<ClassTime> times) { }
    public IReadOnlyList<Session> Between(DateTime from, DateTime to) => [];
    public Session? Now => null;
}

public sealed class NoEngine : IEngine
{
    public IReadOnlyList<Job> Jobs => [];
    public string? LiveDraft => null;
    public DownloadStatus Download { get; } = new(false, null, 0, null);
    public event Action? Changed { add { } remove { } }
    public IReadOnlyList<ModelChoice> DraftModels() => [];
    public IReadOnlyList<ModelChoice> AccurateModels() => [];
    public Task DownloadAsync(CancellationToken stop = default) => Task.CompletedTask;
    public void RunNow() { }
    public void Retry(Job job) { }
}

public sealed class NoSettings : ISettingsStore
{
    public Settings Current { get; private set; } = new();
    public event Action<Settings>? Changed;
    public void Save(Settings settings) => Changed?.Invoke(Current = settings);
}
