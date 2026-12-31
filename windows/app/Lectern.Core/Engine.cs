using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>The window's side of the Python engine: reads the files a pass leaves, asks it about models, and starts
/// passes and downloads. windows/engine/README.md says what the files and commands are.</summary>
public sealed partial class Engine : IEngine, IDisposable
{
    const string DraftLock = "meeting-transcriber.lock", NightLock = "meeting-transcriber-nightly.lock";
    const string ImportJob = ".lectern-import.json";   // an import of a transcript without sound, in Failed
    static readonly HashSet<string> Recordings = new(StringComparer.OrdinalIgnoreCase)
    {
        ".m4a", ".mp3", ".wav", ".caf", ".aac", ".aiff", ".aif", ".flac", ".ogg",
        ".opus", ".webm", ".mp4", ".mov", ".3gp", ".amr", ".wma", ".mka", ".qta",
    };

    readonly LecternPaths _paths;
    readonly ISettingsStore _settings;
    readonly IChildProcesses _children;
    readonly string _lecternExe;
    readonly Lock _gate = new();
    readonly CancellationTokenSource _closing = new();
    readonly Timer _timer;
    int _polling;

    IReadOnlyList<Job> _jobs = [];
    readonly Dictionary<string, string> _retryProblems = [];
    Process? _agent, _night;
    bool _again;

    IReadOnlyList<ModelChoice>? _draftModels, _accurateModels;
    DateTime _asked = DateTime.MinValue;
    Task? _asking;
    int _choiceVersion;
    Task? _download, _retry;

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
        _timer = new Timer(_ => Poll(), null, TimeSpan.FromSeconds(2), TimeSpan.FromSeconds(2));
    }

    /// <summary>Ends a running download or command and waits a few seconds for it. A draft pass goes on: it is a
    /// program of its own, and closing Lectern must not cut a transcript off.</summary>
    public void Dispose()
    {
        _settings.Changed -= OnSettings;
        _timer.Dispose();
        Task[] running;
        lock (_gate)
        {
            if (Closing) return;
            _closing.Cancel();   // ends the processes, through what each command registered
            running = [.. new[] { _download, _asking, _retry }.OfType<Task>()];
        }
        try { Task.WaitAll(running, TimeSpan.FromSeconds(5)); }
        catch (AggregateException) { }
    }

    /// <summary>The paths with the meetings folder that Settings has now.</summary>
    LecternPaths Now => _paths with { Meetings = AgentFiles.MeetingsFolder(_paths, _settings.Current) };

    // MARK: what the passes are doing

    /// <summary>Reads the files again. A timer does this every 2 seconds.</summary>
    public void Poll()
    {
        if (Closing || Interlocked.Exchange(ref _polling, 1) == 1) return;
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
            // A run that was killed leaves its file, so it counts only while its pass runs.
            if (!Held(Path.Combine(caches, gate)) || Files.ReadObject(Path.Combine(caches, file)) is not { } job) continue;
            if (Text(job, "name") is not { Length: > 0 } name) continue;
            name = DisplayName(name);
            busy.Add(name);
            var detail = Text(job, "detail") ?? "";
            double? progress = null;
            if (detail.EndsWith('%') && double.TryParse(detail[..^1], NumberStyles.Float, CultureInfo.InvariantCulture, out var percent))
                (progress, detail) = (Math.Clamp(percent / 100, 0, 1), "");
            var what = string.Join(", ", new[] { StageTitle(Text(job, "stage") ?? ""), detail }.Where(s => s.Length > 0));
            jobs.Add(new(name, Text(job, "kind") == "accurate" ? JobStage.Accurate : JobStage.Draft, progress, what.Length > 0 ? what : null));
        }

        var status = ReadLines(Path.Combine(caches, "meeting-transcriber.status"));
        var blocked = status.FirstOrDefault(l => l.StartsWith("blocked "))?[8..];
        var waits = blocked ?? (status.Contains("overnight") ? "Waits for the night" : null);
        foreach (var file in Inbox(paths))
            if (DisplayName(file) is var name && !busy.Contains(name))
                jobs.Add(new(name, JobStage.Waiting, null, waits));

        if (!status.Contains("accurate off"))   // then a draft is the finished transcript
            foreach (var line in status.Where(l => l.StartsWith("draft ")))
            {
                var parts = line.Split(' ', 4);
                if (parts.Length < 4 || !File.Exists(Path.Combine(paths.Transcripts, parts[3]))) continue;
                if (DisplayName(parts[3]) is var name && !busy.Contains(name))
                    jobs.Add(new(name, JobStage.Accurate, null, "Waits for the accurate pass"));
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
    static bool Held(string file)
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

    static string? ReadLiveDraft(LecternPaths paths)
    {
        var file = Path.Combine(paths.Meetings, "live-draft.json");
        // One that has not moved for minutes is left from a recording that is over. It gets a new stretch every 90 s.
        if (!File.Exists(file) || DateTime.UtcNow - File.GetLastWriteTimeUtc(file) > TimeSpan.FromMinutes(5)) return null;
        if (Files.ReadObject(file) is not { } live || live["complete"]?.GetValueKind() == JsonValueKind.True) return null;
        var words = string.Join(" ", (live["words"] as JsonArray ?? []).Select(w => Text(w as JsonObject, "text")).OfType<string>());
        return words.Length > 0 ? words : null;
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

    // MARK: models

    public IReadOnlyList<ModelChoice> DraftModels()
    {
        if (DateTime.UtcNow - _asked > TimeSpan.FromMinutes(1)) _ = RefreshModelsAsync();
        return _draftModels ?? Catalogue("fast");
    }

    public IReadOnlyList<ModelChoice> AccurateModels()
    {
        if (DateTime.UtcNow - _asked > TimeSpan.FromMinutes(1)) _ = RefreshModelsAsync();
        return _accurateModels ?? Catalogue("accurate").FindAll(m => m.Id != "off");
    }

    void OnSettings(Settings settings)
    {
        lock (_gate) (_choiceVersion, _asked) = (_choiceVersion + 1, DateTime.MinValue);
        _ = RefreshModelsAsync();
    }

    /// <summary>Asks the engine what this PC can run and what is on the disk. It looks at the graphics card and the
    /// files, which takes a moment, so the answer is kept and Changed says when there is another one.</summary>
    public Task RefreshModelsAsync()
    {
        lock (_gate)
        {
            if (Closing) return Task.CompletedTask;
            if (_asking is { IsCompleted: false }) return _asking;
            _asked = DateTime.UtcNow;
            return _asking = Task.Run(AskModels);
        }
    }

    async Task AskModels()
    {
        try
        {
            int version;
            do
            {
                lock (_gate) version = _choiceVersion;
                if (!File.Exists(_paths.Python())) return;
                var (code, output) = await RunPython("models.py", ["choices", "--json"]);
                if (code != 0 || Answer(output) is not { } answer) return;
                var (draft, accurate) = (Choices(answer["fast"]), Choices(answer["accurate"]).Where(m => m.Id != "off").Select(WithTools).ToList());
                var changed = _draftModels is null || !draft.SequenceEqual(_draftModels) || !accurate.SequenceEqual(_accurateModels!);
                (_draftModels, _accurateModels) = (draft, accurate);
                if (changed) Tell();
            }
            while (version != _choiceVersion);   // Settings changed while it looked
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            Log.Write($"the models could not be listed: {e.Message}");
        }
    }

    static List<ModelChoice> Choices(JsonNode? list) =>
    [.. from model in (list as JsonArray ?? []).OfType<JsonObject>()
        let fits = model["fits"]?.GetValueKind() != JsonValueKind.False
        let why = fits ? null : Text(model, "why_not")
        select new ModelChoice(Text(model, "id") ?? "", Text(model, "name") ?? "",
            string.Join(" ", new[] { Text(model, "description"), why }.Where(s => !string.IsNullOrEmpty(s))),
            Number(model, "download_bytes"), model["ready"]?.GetValueKind() == JsonValueKind.True, fits)];

    // MARK: the tools of the accurate pass

    const long ToolsBytes = 2_100_000_000;

    /// <summary>Whether this choice still needs the tools that run its model on this PC. A GPU host has its own.</summary>
    bool LacksTools(string accurate) => accurate is not ("off" or "") && !OnProcessor(accurate) && !File.Exists(_paths.VenvPython()) && File.Exists(ToolsScript)
        && AgentFiles.Read(AgentFiles.Nightly(_paths))?.GetValueOrDefault("ACCURATE_HOST") is not { Length: > 0 };

    /// <summary>A model that runs on the processor, in Lectern's own Python, and needs no more than its file.</summary>
    bool OnProcessor(string accurate) =>
        (Files.ReadObject(Path.Combine(_paths.Engine, "models.json"))?["windows"]?["accurate"] as JsonArray ?? [])
            .OfType<JsonObject>().Any(model => Text(model, "id") == accurate && Text(model, "cpu") is not null);

    string ToolsScript => Path.Combine(_paths.Engine, "install_accurate.py");

    ModelChoice WithTools(ModelChoice model) =>
        model.FitsThisPc && LacksTools(model.Id) ? model with { Ready = false, DownloadBytes = model.DownloadBytes + ToolsBytes } : model;

    /// <summary>At the start of Lectern: goes on with what was chosen and is not here yet, such as after the restart that
    /// ends the setup. The passes fetch a missing model themselves, but not the tools.</summary>
    public async Task ResumeAsync()
    {
        await RefreshModelsAsync();
        var chosen = _settings.Current;
        if ((_draftModels ?? []).Where(m => m.Id == chosen.DraftModel).Concat((_accurateModels ?? []).Where(m => m.Id == chosen.AccurateModel))
            .Any(m => m is { Ready: false, FitsThisPc: true })) await DownloadAsync();
    }

    static long Number(JsonObject of, string name) =>
        of[name] is JsonValue value && value.TryGetValue<double>(out var number) ? (long)number : 0;

    /// <summary>models.json of the engine, until it has answered: names and sizes, nothing known to be there.</summary>
    List<ModelChoice> Catalogue(string kind) =>
    [.. from model in (Files.ReadObject(Path.Combine(_paths.Engine, "models.json"))?["windows"]?[kind] as JsonArray ?? []).OfType<JsonObject>()
        let id = Text(model, "id") ?? ""
        select new ModelChoice(id, Text(model, id == "off" ? "menu" : "name") ?? id, "",
            Number(model, "disk_mb") * 1_000_000, Ready: id == "off", FitsThisPc: kind == "fast" || id == "off")];

    // MARK: downloads

    /// <summary>Fetches the models of the current choice. One runs at a time: a second call joins it. It does not
    /// throw: Download.Error says what went wrong. Cancelled, it goes on from there the next time.</summary>
    public Task DownloadAsync(CancellationToken stop = default)
    {
        lock (_gate)
        {
            if (Closing) return Task.CompletedTask;
            if (_download is { IsCompleted: false }) return _download;
            return _download = Task.Run(() => Fetch(stop));
        }
    }

    async Task Fetch(CancellationToken stop)
    {
        using var either = CancellationTokenSource.CreateLinkedTokenSource(stop, _closing.Token);
        Report(new(true, null, 0, null));
        string? error = null;
        try
        {
            if (!File.Exists(_paths.Python())) error = "Lectern's Python is missing. Install Lectern again.";
            else
            {
                var (code, _) = await RunPython("models.py", ["download", "--progress"], either.Token, line =>
                {
                    if (Answer(line) is not { } said) return;
                    if (Text(said, "error") is { } why) error = why;
                    else if (Number(said, "total") is > 0 and var total)
                        Report(new(true, Text(said, "what"), Math.Clamp((double)Number(said, "done") / total, 0, 1), null));
                });
                error = code switch
                {
                    0 => null,
                    28 => "The disk is too full to download the models.",
                    75 => "Nothing answers. Check the network, then try again.",
                    _ => error ?? "The download stopped. The log says why.",
                };
                if (code == 0 && LacksTools(_settings.Current.AccurateModel)) error = await FetchTools(either.Token);
            }
        }
        catch (OperationCanceledException) { error = null; }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception || Files.IsBusy(e)) { error = e.Message; }

        var done = error is null && !either.IsCancellationRequested;
        Report(new(false, null, done ? 1 : Download.Progress, either.IsCancellationRequested ? null : error));
        lock (_gate) _choiceVersion++;
        _ = RefreshModelsAsync();
    }

    /// <summary>What went wrong, or null.</summary>
    async Task<string?> FetchTools(CancellationToken stop)
    {
        const string what = "Tools for the accurate pass";
        Report(new(true, what, 0, null));
        var (code, _) = await RunPython("install_accurate.py", [], stop, line =>
        {
            AgentRun.AppendLine(_paths.LogFile(), line);
            var parts = line.Split(' ', 5);
            if (parts is ["install-accurate:", "progress", var done, var of, ..] && double.TryParse(done, CultureInfo.InvariantCulture, out var some)
                && double.TryParse(of, CultureInfo.InvariantCulture, out var all) && all > 0)
                Report(new(true, what, Math.Clamp(some / all, 0, 1), null));
        });
        return code switch
        {
            0 => null,
            4 => "The tools for the accurate pass are here, but they find no NVIDIA card they can use. Update its driver, or choose the model that runs on the processor.",
            28 => "The disk is too full for the tools of the accurate pass.",
            75 => "Nothing answers. Check the network, then try again.",
            _ => "The tools for the accurate pass could not be installed. The log says why.",
        };
    }

    void Report(DownloadStatus status)
    {
        if (status == Download) return;
        Download = status;
        Tell();
    }

    /// <summary>Runs one command of the engine. Its standard output comes back, or goes to `line` by line; the rest is
    /// log. Stopping it is ending its process, which is safe for all of them.</summary>
    async Task<(int Code, string Output)> RunPython(string script, string[] arguments, CancellationToken stop = default,
        Action<string>? line = null)
    {
        using var either = CancellationTokenSource.CreateLinkedTokenSource(stop, _closing.Token);
        either.Token.ThrowIfCancellationRequested();
        var paths = Now;
        var start = AgentRun.Python(paths, Path.Combine(paths.Engine, script), arguments);
        AgentRun.Prepare(start, "nightly", paths);   // the nightly agent's has the GPU host
        start.Environment["MEETINGS_DIR"] = paths.Meetings;

        using var python = new Process { StartInfo = start };
        python.ErrorDataReceived += (_, e) => { if (e.Data is { } text) AgentRun.AppendLine(paths.LogFile(), text); };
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
