using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>The window's side of the Python engine: reads the files a pass leaves, asks it about models, and starts
/// passes and downloads. windows/engine/README.md says what the files and commands are.</summary>
public sealed partial class Engine : IEngine, IDisposable
{
    internal const string DraftLock = "meeting-transcriber.lock", NightLock = "meeting-transcriber-nightly.lock";
    const string ImportJob = ".lectern-import.json";   // an import of a transcript without sound, in Failed
    static readonly HashSet<string> Recordings = new(StringComparer.OrdinalIgnoreCase)
    {
        ".m4a", ".mp3", ".wav", ".caf", ".aac", ".aiff", ".aif", ".flac", ".ogg",
        ".opus", ".webm", ".mp4", ".mov", ".3gp", ".amr", ".wma", ".mka", ".qta",
    };

    internal static bool IsRecording(string file) => Recordings.Contains(Path.GetExtension(file));

    readonly LecternPaths _paths;
    readonly ISettingsStore _settings;
    readonly IChildProcesses _children;
    readonly string _lecternExe;
    readonly Lock _gate = new();
    readonly CancellationTokenSource _closing = new();
    readonly Timer _timer;
    FileSystemWatcher? _told;
    long _polled;
    int _polling, _soon;

    IReadOnlyList<Job> _jobs = [];
    readonly Dictionary<string, string> _retryProblems = [];
    Process? _agent, _night;
    bool _again;
    Task? _retry;

    bool Closing => _closing.IsCancellationRequested;

    public IReadOnlyList<Job> Jobs => _jobs;
    public string? LiveDraft { get; private set; }
    public DownloadStatus Download { get; private set; } = new(false, null, 0, null);
    public event Action? Changed;

    public Engine(LecternPaths paths, ISettingsStore settings, IChildProcesses children, string lecternExe)
    {
        (_paths, _settings, _children, _lecternExe) = (paths, settings, children, lecternExe);
        _settings.Changed += OnSettings;
        Poll();
        _timer = new Timer(_ => { Volatile.Write(ref _soon, 0); Listen(); Poll(); }, null, TimeSpan.FromSeconds(2), TimeSpan.FromSeconds(2));
        Listen();
    }

    /// <summary>Hears of what a pass writes as it happens: the lecture at hand, and its end. The timer finds the rest, and all of
    /// it where Windows tells nothing.</summary>
    void Listen()
    {
        if (Closing || _told is not null) return;
        FileSystemWatcher? watcher = null;
        try
        {
            if (!Directory.Exists(_paths.Caches())) return;   // the first pass makes it
            watcher = new(_paths.Caches()) { NotifyFilter = NotifyFilters.FileName };   // each file is put in place under its name
            foreach (var name in new[] { "*.job", "*.status", "agent-*.json" }) watcher.Filters.Add(name);
            watcher.Created += (_, _) => Soon();
            watcher.Deleted += (_, _) => Soon();
            watcher.Renamed += (_, _) => Soon();
            watcher.Error += (_, _) => Interlocked.Exchange(ref _told, null)?.Dispose();   // the timer makes another
            watcher.EnableRaisingEvents = true;
            if (Interlocked.CompareExchange(ref _told, watcher, null) is not null) watcher.Dispose();
            if (Closing) Interlocked.Exchange(ref _told, null)?.Dispose();
        }
        catch (Exception e) when (e is ArgumentException || Files.IsBusy(e)) { watcher?.Dispose(); }
    }

    /// <summary>A look in a moment, for some steps write several files at once, and at most two looks a second.</summary>
    void Soon()
    {
        if (Interlocked.Exchange(ref _soon, 1) == 1) return;
        var wait = Math.Clamp(500 - (Environment.TickCount64 - Interlocked.Read(ref _polled)), 30, 500);
        try { _timer.Change(TimeSpan.FromMilliseconds(wait), TimeSpan.FromSeconds(2)); }
        catch (ObjectDisposedException) { }
    }

    /// <summary>Ends a running download or command and waits a few seconds for it. A draft pass goes on: it is a
    /// program of its own, and closing Lectern must not cut a transcript off.</summary>
    public void Dispose()
    {
        _settings.Changed -= OnSettings;
        Cloud = null;
        Conditions = new NoConditions();
        _timer.Dispose();
        Task[] running;
        lock (_gate)
        {
            if (Closing) return;
            _closing.Cancel();   // ends the processes, through what each command registered
            Interlocked.Exchange(ref _told, null)?.Dispose();
            _later?.Dispose();
            _awake?.Dispose();
            _awake = null;
            running = [.. new[] { _download, _namer, _removal, _asking, _retry }.OfType<Task>()];
        }
        try { Task.WaitAll(running, TimeSpan.FromSeconds(5)); }
        catch (AggregateException) { }
    }

    /// <summary>The paths with the meetings folder that Settings has now.</summary>
    LecternPaths Now => _paths with { Meetings = AgentFiles.MeetingsFolder(_paths, _settings.Current) };

    // MARK: what the passes are doing

    /// <summary>Reads the files again. A timer does this every 2 seconds, and sooner when a pass has written something.</summary>
    public void Poll()
    {
        if (Closing || Interlocked.Exchange(ref _polling, 1) == 1) return;
        Interlocked.Exchange(ref _polled, Environment.TickCount64);
        try
        {
            var paths = Now;
            var jobs = ReadJobs(paths);
            var live = ReadLiveDraft(paths);
            var changed = false;
            lock (_gate)
            {
                if (!jobs.SequenceEqual(_jobs)) (_jobs, changed) = (jobs, true);
                if (live != LiveDraft) (LiveDraft, changed) = (live, true);
                if (_again && !DraftRunning())
                {
                    _again = false;
                    if (InboxHasReady(paths)) StartDraft();
                }
            }
            if (changed) Tell();
        }
        catch (Exception e)
        {
            Log.Write($"reading what the transcriber does failed: {e.Message}");   // a timer's exception would end the app
        }
        finally { Volatile.Write(ref _polling, 0); }
    }

    /// <summary>Not once the window is closing: a handler of it may wait for the thread that is in Dispose.</summary>
    void Tell()
    {
        if (!Closing) Changed?.Invoke();
    }

    List<Job> ReadJobs(LecternPaths paths)
    {
        var jobs = new List<Job>();
        var busy = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var caches = paths.Caches();
        foreach (var (file, gate) in new[] { ("meeting-transcriber.job", DraftLock), ("meeting-transcriber-nightly.job", NightLock) })
        {
            // A run that was killed leaves its file, so it counts only while its pass runs. The lock comes second: to ask for it is to
            // have it for a moment, and a pass that starts in that moment would take it for another one at work.
            if (!File.Exists(Path.Combine(caches, file)) || Files.ReadObject(Path.Combine(caches, file)) is not { } job || !Held(Path.Combine(caches, gate))) continue;
            if (Text(job, "name") is not { Length: > 0 } name) continue;
            name = DisplayName(name);
            busy.Add(name);
            var detail = Text(job, "detail") ?? "";
            double? progress = null;
            if (detail.EndsWith('%') && double.TryParse(detail[..^1], NumberStyles.Float, CultureInfo.InvariantCulture, out var percent))
                (progress, detail) = (Math.Clamp(percent / 100, 0, 1), "");
            var stage = Text(job, "stage") ?? "";
            var what = string.Join(", ", new[] { StageTitle(stage), detail }.Where(s => s.Length > 0));
            var stages = (job["stages"] as JsonArray ?? []).Select(s => s?.ToString() ?? "").ToList();
            jobs.Add(new(name, Text(job, "kind") == "accurate" ? JobStage.Accurate : JobStage.Draft, progress, what.Length > 0 ? what : null)
            {
                StepNames = string.Join('\n', stages.Select(StageTitle)),
                Step = Math.Max(0, stages.IndexOf(stage)),
                Since = job["started"] is JsonValue began && began.TryGetValue<double>(out var at) ? Epoch(at) : null,
            });
        }

        var status = ReadLines(Path.Combine(caches, "meeting-transcriber.status"));
        var blocked = status.FirstOrDefault(l => l.StartsWith("blocked "))?[8..];
        var waits = blocked ?? (status.Contains("overnight") ? "Waits for the night" : null);
        var arrived = new Dictionary<string, DateTime?>(StringComparer.OrdinalIgnoreCase);
        foreach (var line in status.Where(l => l.StartsWith("inbox ")))
            if (line.Split(' ', 3) is [_, var at, var path]) arrived[path] = Epoch(at);
        foreach (var file in Inbox(paths))
            if (DisplayName(file) is var name && !busy.Contains(name))
                jobs.Add(new(name, JobStage.Waiting, null, waits) { Since = arrived.GetValueOrDefault(Path.GetRelativePath(paths.Inbox, file).Replace('\\', '/')) });

        if (!status.Contains("accurate off"))   // then a draft is the finished transcript
            foreach (var line in status.Where(l => l.StartsWith("draft ")))
            {
                var parts = line.Split(' ', 4);
                if (parts.Length < 4 || !File.Exists(Path.Combine(paths.Transcripts, parts[3]))) continue;
                if (DisplayName(parts[3]) is var name && !busy.Contains(name))
                    jobs.Add(new(name, JobStage.Accurate, null, "Waits for the accurate pass") { Since = Epoch(parts[1]) });
            }

        var notes = Files.ReadObject(Path.Combine(caches, "meeting-transcriber-failed.json"));
        foreach (var file in List(paths.Failed).Select(f => Path.GetFileName(f)).Order(StringComparer.OrdinalIgnoreCase))
        {
            var import = file.EndsWith(ImportJob, StringComparison.OrdinalIgnoreCase);
            if (file.StartsWith('.') || !import && !Recordings.Contains(Path.GetExtension(file))) continue;
            var name = import ? file[..^ImportJob.Length] : file;
            string? reason;
            lock (_gate) reason = _retryProblems.GetValueOrDefault(name);
            reason ??= Text(notes?[file] as JsonObject, "reason");
            jobs.Add(new(name, JobStage.Failed, null, reason is { Length: > 0 } ? reason : null));
        }
        return jobs;
    }

    /// <summary>A time as the engine writes it, in seconds since 1970, or null.</summary>
    static DateTime? Epoch(string text) => double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var at) ? Epoch(at) : null;
    static DateTime? Epoch(double at) => at is > 0 and < 1e11 ? DateTimeOffset.FromUnixTimeMilliseconds((long)(at * 1000)).LocalDateTime : null;

    static string StageTitle(string stage) => stage switch
    {
        "preparing" => "Preparing audio",
        "transcribing" => "Transcribing",
        "sorting" => "Sorting the class",
        "naming" => "Naming the lecture",
        "labeling" => "Labeling speakers",
        "slides" => "Matching slides",
        "writing" => "Writing the transcript",
        "rereading" => "Rereading the draft",
        "checking" => "Checking against the draft",
        "reading" => "Reading the import",
        _ => stage,
    };

    /// <summary>A lecture's name has a dot in its time ("14.10 Limits"), so only a real file ending is dropped.</summary>
    static string DisplayName(string path)
    {
        var name = Path.GetFileName(path);
        var ending = Path.GetExtension(name).ToLowerInvariant();
        return Recordings.Contains(ending) || ending is ".json" or ".txt" or ".md" or ".srt" or ".vtt" or ".pdf" or ".docx"
            ? Path.GetFileNameWithoutExtension(name) : name;
    }

    static string? Text(JsonObject? of, string name) =>
        of?[name] is JsonValue value && value.TryGetValue<string>(out var text) ? text : null;

    static string[] ReadLines(string file)
    {
        try { return Files.ReadText(file).Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries); }
        catch (Exception e) when (Files.IsBusy(e)) { return []; }
    }

    static IEnumerable<string> List(string folder)
    {
        try { return Directory.Exists(folder) ? Directory.GetFiles(folder) : []; }
        catch (Exception e) when (Files.IsBusy(e)) { return []; }
    }

    /// <summary>The recordings in the Inbox and in its class folders.</summary>
    static IEnumerable<string> Inbox(LecternPaths paths)
    {
        string[] folders;
        try { folders = Directory.Exists(paths.Inbox) ? Directory.GetDirectories(paths.Inbox) : []; }
        catch (Exception e) when (Files.IsBusy(e)) { folders = []; }
        return folders.Prepend(paths.Inbox).SelectMany(List)
            .Where(f => Path.GetFileName(f) is var n && !n.StartsWith('.') && Recordings.Contains(Path.GetExtension(n)))
            .Order(StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>What a pass would take now: marked as whole by Lectern, or still for a minute.</summary>
    static bool InboxHasReady(LecternPaths paths) =>
        Inbox(paths).Any(f => File.Exists(f + ".ready") || DateTime.UtcNow - File.GetLastWriteTimeUtc(f) >= TimeSpan.FromSeconds(60));

    /// <summary>Whether a pass holds its lock. On Windows the engine locks one byte far behind the end of the file.</summary>
    internal static bool Held(string file)
    {
        try
        {
            if (OperatingSystem.IsWindows())
            {
                using var open = new FileStream(file, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite | FileShare.Delete);
                open.Lock(0x4000_0000_0000_0000, 1);
                open.Unlock(0x4000_0000_0000_0000, 1);
            }
            else
            {
                // Elsewhere, as in the tests, .NET takes the same kind of lock for a file that is not shared.
                using var open = new FileStream(file, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
            }
            return false;
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return false; }
        catch (IOException) { return true; }
        catch (UnauthorizedAccessException) { return false; }
    }

    (string File, DateTime Written, long Length, string? Words)? _liveRead;

    string? ReadLiveDraft(LecternPaths paths)
    {
        var file = new FileInfo(Path.Combine(paths.Meetings, "live-draft.json"));
        // One that has not moved for minutes is left from a recording that is over. It gets a new stretch every 90 s.
        if (!file.Exists) return null;
        var age = DateTime.UtcNow - file.LastWriteTimeUtc;
        if (age > TimeSpan.FromMinutes(5)) return null;
        // Hours of words take long to read, and between two stretches they are the same.
        if (_liveRead is { } had && had.File == file.FullName && had.Written == file.LastWriteTimeUtc && had.Length == file.Length) return had.Words;
        _liveRead = null;
        if (Files.ReadObject(file.FullName) is not { } live) return null;
        var words = live["complete"]?.GetValueKind() == JsonValueKind.True ? ""
            : string.Join(" ", (live["words"] as JsonArray ?? []).Select(w => Text(w as JsonObject, "text")).OfType<string>());
        var read = words.Length > 0 ? words : null;
        // Another version can have the same time on a disk that counts in steps of two seconds, so a new file is read again.
        if (age > TimeSpan.FromSeconds(3)) _liveRead = (file.FullName, file.LastWriteTimeUtc, file.Length, read);
        return read;
    }

    // MARK: starting passes

    public void RunNow()
    {
        lock (_gate)
        {
            if (Closing) return;
            // A second pass would end at once, and the one at work may have looked at the Inbox already.
            if (DraftRunning()) _again = true;
            else StartDraft();
        }
    }

    public void RunAccurateNow()
    {
        // One that already runs has its hours, and a second one ends at once.
        lock (_gate) if (!Closing && _night is not { HasExited: false }) StartAgent("nightly-now", ref _night);
    }

    bool DraftRunning() => _agent is { HasExited: false } || Held(Path.Combine(_paths.Caches(), DraftLock));

    /// <summary>Not adopted: the pass has a job of its own for Python, and goes on when the window is closed.</summary>
    void StartDraft()
    {
        if (!Closing) StartAgent("draft", ref _agent);
    }

    void StartAgent(string which, ref Process? agent)
    {
        var start = new ProcessStartInfo(_lecternExe) { UseShellExecute = false, CreateNoWindow = true };
        start.ArgumentList.Add("--agent");
        start.ArgumentList.Add(which);
        try
        {
            agent?.Dispose();
            agent = Process.Start(start);
        }
        catch (System.ComponentModel.Win32Exception e)
        {
            agent = null;
            Log.Write($"the transcriber could not be started: {e.Message}");   // the task tries again within 10 minutes
        }
    }

    public void Retry(Job job) => _ = RetryAsync(job);

    /// <summary>The engine takes the recording and what lies beside it from Failed back to where it was in the Inbox.</summary>
    public Task RetryAsync(Job job)
    {
        lock (_gate) return Closing ? Task.CompletedTask : _retry = Task.Run(() => TryAgain(job));
    }

    async Task TryAgain(Job job)
    {
        if (job.Stage != JobStage.Failed) return;
        var file = File.Exists(Path.Combine(Now.Failed, job.Name)) ? job.Name : job.Name + ImportJob;
        if (!File.Exists(Path.Combine(Now.Failed, file))) return;   // clicked twice

        string? why = null;
        try
        {
            var (code, output) = await RunPython("transcribe_meetings.py", ["--retry", file]);
            var answer = Answer(output);
            var failed = (answer?["failed"] as JsonArray)?.OfType<JsonObject>().FirstOrDefault();
            if (failed is not null) why = Text(failed, "why");
            if (why is null && (code != 0 || answer is null)) why = "It could not be tried again. The log says why.";
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception || Files.IsBusy(e))
        {
            why = e.Message;
        }
        catch (OperationCanceledException) { return; }

        lock (_gate)
        {
            if (why is null) _retryProblems.Remove(job.Name);
            else _retryProblems[job.Name] = why;
        }
        Poll();
        if (why is null) RunNow();
    }

    static JsonObject? Answer(string output)
    {
        try { return JsonNode.Parse(output) as JsonObject; }
        catch (JsonException) { return null; }
    }

    /// <summary>Runs one command of the engine. Its standard output comes back, or goes to `line` by line; the rest is
    /// log. Stopping it is ending its process, which is safe for all of them.</summary>
    async Task<(int Code, string Output)> RunPython(string script, string[] arguments, CancellationToken stop = default,
        Action<string>? line = null, Action<string>? errors = null)
    {
        using var either = CancellationTokenSource.CreateLinkedTokenSource(stop, _closing.Token);
        either.Token.ThrowIfCancellationRequested();
        var paths = Now;
        var start = AgentRun.Python(paths, Path.Combine(paths.Engine, script), arguments);
        AgentRun.Prepare(start, "nightly", paths);   // the nightly agent's has the GPU host
        start.Environment["MEETINGS_DIR"] = paths.Meetings;

        using var python = new Process { StartInfo = start };
        python.ErrorDataReceived += (_, e) =>
        {
            if (e.Data is not { } text) return;
            errors?.Invoke(text);
            AgentRun.AppendLine(paths.LogFile(), text);
        };
        python.Start();
        _children.Adopt(python);
        python.BeginErrorReadLine();
        using var stopping = either.Token.Register(() => AgentRun.End(python));

        var output = new System.Text.StringBuilder();
        while (await python.StandardOutput.ReadLineAsync(CancellationToken.None) is { } text)
        {
            if (line is null) output.AppendLine(text);
            else line(text);
        }
        await python.WaitForExitAsync(CancellationToken.None);
        either.Token.ThrowIfCancellationRequested();
        return (python.ExitCode, output.ToString());
    }
}
