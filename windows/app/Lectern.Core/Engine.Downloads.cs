using System.Globalization;

namespace Lectern.Core;

// What Lectern downloads for itself, in this order: what a draft needs, the accurate pass's tools, and its model. One
// process runs at a time. One that stops is tried again by itself: after a while, when the network is back, and when
// the PC wakes. As app/downloads.swift does on the Mac.
public sealed partial class Engine
{
    enum Step { Draft, Tools, Accurate }

    /// <summary>What the choice needs on this PC. Fast "" is the engine's own default.</summary>
    sealed record Plan(string Fast, bool FastHere, string Accurate, bool AccurateElsewhere, bool Host)
    {
        public bool AccurateHere => Accurate is not ("" or "off") && !AccurateElsewhere && !Host;
    }

    // The tools: what is downloaded, and what they are on the disk when they are unpacked.
    const long ToolsBytes = 2_100_000_000, ToolsInstalled = 4_500_000_000;
    const long SpeakerBytes = 33_000_000;
    /// <summary>What a download leaves free: hours of recording.</summary>
    const long Spare = 2_000_000_000;

    /// <summary>Seconds before each new try. The last one repeats.</summary>
    internal TimeSpan[] RetryAfter = [TimeSpan.FromSeconds(15), TimeSpan.FromSeconds(60), TimeSpan.FromSeconds(300), TimeSpan.FromSeconds(1800)];
    /// <summary>Room is made by hand and a metered network is left by hand. Looking is free.</summary>
    internal TimeSpan LookAgain = TimeSpan.FromSeconds(60);
    internal TimeSpan OnlineAgain = TimeSpan.FromSeconds(2), WokeAgain = TimeSpan.FromSeconds(5);
    internal Func<long>? FreeBytes;
    internal Func<long> Ticks = () => Environment.TickCount64;

    readonly SemaphoreSlim _oneAtATime = new(1, 1);   // a download, or a removal
    Task? _download;
    Task<string?>? _namer;
    CancellationTokenSource? _attempt, _stepStop;
    (Step Step, Plan Plan, bool Missing)? _running;
    readonly HashSet<Step> _done = [];
    Plan? _donePlan;
    Timer? _later;
    int _tries;
    bool _anyNetwork;   // someone said to go on over this metered network
    bool _wasOnline = true, _wasMetered;
    IDisposable? _awake;
    IDownloadConditions _conditions = new NoConditions();

    public IDownloadConditions Conditions
    {
        get => _conditions;
        set
        {
            _conditions.Changed -= OnConditions;
            _conditions.Woke -= OnWoke;
            _conditions = value;
            (_wasOnline, _wasMetered) = (value.Online, value.Metered);
            value.Changed += OnConditions;
            value.Woke += OnWoke;
        }
    }

    ICloudClients? _cloud;
    public ICloudClients? Cloud
    {
        get => _cloud;
        set
        {
            if (_cloud is not null) _cloud.Changed -= OnCloud;
            _cloud = value;
            if (value is not null) value.Changed += OnCloud;
        }
    }

    void OnCloud() => OnSettings(_settings.Current);

    bool HasHost() => AgentFiles.Read(AgentFiles.Nightly(_paths))?.GetValueOrDefault("ACCURATE_HOST") is { Length: > 0 };

    /// <summary>The client that really does this pass: without a key the engine does it here (cloud_clients.active).</summary>
    CloudClient? Client(CloudRole role) => Cloud?.Of(role) is { } client && Cloud.HasKey(client.Id) ? client : null;

    Plan Wanted()
    {
        var chosen = _settings.Current;
        var draft = Client(CloudRole.Draft);
        return new(chosen.DraftModel, draft is null || !CloudClients.HasTimes(draft), chosen.AccurateModel,
            Client(CloudRole.Accurate) is not null, HasHost());
    }

    // MARK: asking for it

    /// <summary>Fetches what the current choice needs, also over this metered network: somebody pressed a button. One
    /// runs at a time: a second call joins it. The task ends when the attempt does, and does not throw: Download says what
    /// stopped it, and it is tried again by itself. A cancelled one is not.</summary>
    public Task DownloadAsync(CancellationToken stop = default) => Start(stop, pressed: true);

    public Task DownloadSoonAsync() => Start(default, pressed: false);

    Task Start(CancellationToken stop, bool pressed)
    {
        CancellationTokenSource attempt;
        Task task;
        lock (_gate)
        {
            if (Closing) return Task.CompletedTask;
            if (pressed && Conditions.Metered) _anyNetwork = true;   // for this network, not for one later on
            _tries = 0;
            if (_download is null)
            {
                _done.Clear();   // the files may have been removed since they were last looked at
                Begin(again: false);
            }
            (task, attempt) = (_download!, _attempt!);
        }
        if (stop.CanBeCanceled)
        {
            var registration = stop.Register(() => { try { attempt.Cancel(); } catch (ObjectDisposedException) { } });
            task.ContinueWith(_ => registration.Dispose(), TaskScheduler.Default);
        }
        return task;
    }

    /// <summary>Under the lock.</summary>
    void Begin(bool again)
    {
        _later?.Change(Timeout.Infinite, Timeout.Infinite);
        var attempt = _attempt = CancellationTokenSource.CreateLinkedTokenSource(_closing.Token);
        _download = Task.Run(() => Attempt(attempt, again));
    }

    /// <summary>At the start of Lectern: goes on with what was chosen and is not here yet, such as after the restart that
    /// ends the setup. The passes fetch a missing model themselves, but not the tools.</summary>
    public async Task ResumeAsync()
    {
        await RefreshModelsAsync();
        if (_draftModels is null) return;
        if (!_speakersReady || Needed.Any(m => m is { Ready: false, FitsThisPc: true })) await DownloadSoonAsync();
    }

    // MARK: one step after the other

    Step? Next(Plan plan)
    {
        if (!_done.Contains(Step.Draft)) return Step.Draft;
        // A model this PC cannot run is left out, once the engine has said so.
        if (!plan.AccurateHere || _accurateModels?.FirstOrDefault(m => m.Id == plan.Accurate) is { FitsThisPc: false }) return null;
        if (!_done.Contains(Step.Tools) && LacksTools(plan.Accurate)) return Step.Tools;
        return _done.Contains(Step.Accurate) ? null : Step.Accurate;
    }

    /// <summary>Whether a step still brings something, and how much room that takes. One that only checks what is here
    /// needs neither room nor a network.</summary>
    (bool Missing, long Bytes) MissingFor(Step step, Plan plan)
    {
        if (step == Step.Tools) return (true, Math.Max(0, ToolsInstalled - Size(Path.Combine(_paths.Caches(), "accurate-wheels"))));
        if (step == Step.Draft)
        {
            var draft = plan.FastHere ? Chosen(_draftModels ?? Catalogue("fast"), plan.Fast) : null;
            var model = draft is { Ready: false };
            return (model || !_speakersReady, (model ? draft!.DownloadBytes : 0) + (_speakersReady ? 0 : SpeakerBytes));
        }
        var accurate = (_accurateFiles ?? Catalogue("accurate")).FirstOrDefault(m => m.Id == plan.Accurate);
        return accurate is { Ready: true } ? (false, 0)
            : (true, Math.Max(0, (accurate?.DownloadBytes ?? 0) - Size(HubFolder(plan.Accurate))));
    }

    static ModelChoice? Chosen(IReadOnlyList<ModelChoice> models, string id) =>
        models.FirstOrDefault(m => m.Id == id) ?? (id == "" ? models.FirstOrDefault(m => m.Recommended) ?? models.FirstOrDefault() : null);

    async Task Attempt(CancellationTokenSource attempt, bool again)
    {
        var (held, ran) = (false, false);
        try
        {
            await _oneAtATime.WaitAsync(attempt.Token);
            held = true;
            // A try of its own says nothing until a process runs: looking again must not flicker.
            if (!again) Report(Download with { Running = true, What = null, Progress = 0, Left = null });
            if (!File.Exists(_paths.Python()))
            {
                Failed(DownloadTrouble.Other, "Lectern's Python is missing. Install Lectern again.");
                return;
            }
            if (!again || _draftModels is null) await RefreshModelsAsync().WaitAsync(attempt.Token);
            while (true)
            {
                Step step;
                Plan plan;
                bool missing;
                long bytes;
                CancellationTokenSource stop;
                lock (_gate)
                {
                    attempt.Token.ThrowIfCancellationRequested();
                    plan = Wanted();
                    Forget(plan);
                    if (Next(plan) is not { } next)
                    {
                        _tries = 0;
                        Finish(new(false, null, 1, null));
                        break;
                    }
                    step = next;
                    (missing, bytes) = MissingFor(step, plan);
                    stop = _stepStop = CancellationTokenSource.CreateLinkedTokenSource(attempt.Token);
                    _running = (step, plan, missing);
                }
                using (stop)
                {
                    try
                    {
                        if (step != Step.Draft && missing && Conditions.Metered && !_anyNetwork)
                        {
                            Failed(DownloadTrouble.Metered, "The accurate model waits, because this PC is on a metered network.");
                            break;
                        }
                        if (ShortOfRoom(step, plan, missing ? bytes : 0) is { } needed)
                        {
                            NoRoom(step, needed);
                            break;
                        }
                        ran = true;
                        lock (_gate) HoldAwake();
                        var (code, brought) = await RunStep(step, plan, stop.Token);
                        stop.Token.ThrowIfCancellationRequested();
                        if (code == 0 && (step != Step.Tools || !LacksTools(plan.Accurate)))
                        {
                            lock (_gate) { _done.Add(step); _tries = 0; }
                            Report(Download with { Trouble = DownloadTrouble.None, Error = null, Left = null });
                            continue;
                        }
                        // Something arrived before it was cut off, so the next try doesn't have to wait longer.
                        if (brought) lock (_gate) _tries = 0;
                        Why(step, plan, code);
                        break;
                    }
                    catch (OperationCanceledException) when (!attempt.IsCancellationRequested) { }   // the choice or the network changed
                    finally
                    {
                        lock (_gate) { (_running, _stepStop) = (null, null); HoldAwake(); }
                    }
                }
            }
        }
        catch (OperationCanceledException)
        {
            lock (_gate) Finish(new(false, null, Download.Progress, null));
            Tell();
        }
        catch (Exception e)
        {
            Log.Write($"downloading failed: {e.Message}");
            Failed(DownloadTrouble.Other, Sentence(_done.Contains(Step.Draft), DownloadTrouble.Other));
        }
        finally
        {
            lock (_gate)
            {
                if (_attempt == attempt) (_download, _attempt) = (null, null);   // cancelled or failed before Finish
                if (ran) _choiceVersion++;
            }
            attempt.Dispose();
            if (held) _oneAtATime.Release();
            if (ran) _ = RefreshModelsAsync();
        }
        Tell();
    }

    /// <summary>Under the lock: what is done counts for the choice it was done for.</summary>
    void Forget(Plan plan)
    {
        if (_donePlan is { } was)
        {
            if (was.Fast != plan.Fast || was.FastHere != plan.FastHere) _done.Remove(Step.Draft);
            if (was.Accurate != plan.Accurate || was.AccurateHere != plan.AccurateHere) { _done.Remove(Step.Tools); _done.Remove(Step.Accurate); }
        }
        _donePlan = plan;
    }

    async Task<(int Code, bool Brought)> RunStep(Step step, Plan plan, CancellationToken stop)
    {
        // A new try leaves standing what stopped the last one, until something arrives. pip shows nothing before it is
        // done, so for the tools that is over at once.
        Report(Download with
        {
            Running = true, What = step == Step.Tools ? "Tools for the accurate pass" : null, Progress = 0, Left = null,
            Trouble = step == Step.Tools ? DownloadTrouble.None : Download.Trouble, Error = step == Step.Tools ? null : Download.Error,
        });
        var pace = new List<(long At, long Done)>();
        long? first = null;
        var brought = false;
        using var stalled = new Timer(_ => { if (!stop.IsCancellationRequested && Download.Left is not null) Report(Download with { Left = null }); });
        void Arrived(string? what, double done, double total)
        {
            var (now, had) = (Ticks(), (long)done);
            first ??= had;
            var grew = pace.Count > 0 && had > pace[^1].Done;
            brought |= had > first;
            pace.RemoveAll(p => now - p.At > 40_000);
            pace.Add((now, had));
            if (grew) stalled.Change(15_000, Timeout.Infinite);
            var status = Download with
            {
                Running = true, What = what, Progress = Math.Clamp(done / total, 0, 1),
                Left = SecondsLeft(pace, (long)total - had) is { } seconds ? TimeText(seconds) : null,
            };
            Report(brought ? status with { Trouble = DownloadTrouble.None, Error = null } : status);
        }

        if (step == Step.Tools)
        {
            var (tools, _) = await RunPython("install_accurate.py", [], stop, line =>
            {
                AgentRun.AppendLine(_paths.LogFile(), line);
                var parts = line.Split(' ', 5);
                if (parts is ["install-accurate:", "progress", var done, var of, ..] && double.TryParse(done, CultureInfo.InvariantCulture, out var some)
                    && double.TryParse(of, CultureInfo.InvariantCulture, out var all) && all > 0)
                    Arrived("Tools for the accurate pass", some, all);
            });
            return (tools, brought);
        }
        List<string> arguments = ["download", step == Step.Draft ? "--draft" : "--overnight", "--progress"];
        if (step == Step.Draft)
        {
            if (!plan.FastHere) arguments.Add("--no-fast");
            if (plan.AccurateElsewhere || plan.Host) arguments.AddRange(["--accurate", "off"]);
        }
        var (code, _) = await RunPython("models.py", [.. arguments], stop, line =>
        {
            if (Answer(line) is { } said && Number(said, "total") is > 0 and var total)
                Arrived(Text(said, "what"), Number(said, "done"), total);
        });
        return (code, brought);
    }

    // MARK: trouble

    /// <summary>The room a step needs, with some to spare, when this PC does not have it.</summary>
    long? ShortOfRoom(Step step, Plan plan, long bytes)
    {
        if (bytes <= 0) return null;
        var needed = bytes + Spare;
        return Free() + (step == Step.Accurate ? Leftovers(plan.Accurate) : 0) < needed ? needed : null;
    }

    long Free()
    {
        if (FreeBytes is { } asked) return asked();
        try { return new DriveInfo(Path.GetFullPath(_paths.Support)).AvailableFreeSpace; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { return long.MaxValue; }
    }

    string HubFolder(string accurate)
    {
        var spec = (Files.ReadObject(Path.Combine(_paths.Engine, "models.json"))?["windows"]?["accurate"] as System.Text.Json.Nodes.JsonArray ?? [])
            .OfType<System.Text.Json.Nodes.JsonObject>().FirstOrDefault(m => Text(m, "id") == accurate);
        var repo = Text(spec, "cuda") ?? Text(spec, "cpu");
        return repo is null ? "" : Path.Combine(_paths.Models(), "hub", "models--" + repo.Replace("/", "--"));
    }

    static long Size(string folder, string pattern = "*")
    {
        if (!Directory.Exists(folder)) return 0;
        try { return new DirectoryInfo(folder).EnumerateFiles(pattern, SearchOption.AllDirectories).Sum(f => f.LinkTarget is null ? f.Length : 0); }
        catch (Exception e) when (Files.IsBusy(e)) { return 0; }
    }

    /// <summary>What stopped downloads of the other accurate models left. models.py deletes it before it fetches this one,
    /// so it counts as free.</summary>
    long Leftovers(string accurate)
    {
        var mine = HubFolder(accurate);
        var hub = Path.Combine(_paths.Models(), "hub");
        if (!Directory.Exists(hub)) return 0;
        return Directory.GetDirectories(hub, "models--*").Where(d => d != mine).Sum(d => Size(d, "*.part"));
    }

    /// <summary>models.py and the installer end with 75 when nothing answers and 28 when the disk is full, and models.py
    /// with 69 when the version of a model that it wants is gone.</summary>
    void Why(Step step, Plan plan, int code)
    {
        var night = step != Step.Draft;
        var (missing, bytes) = MissingFor(step, plan);
        if (missing && ShortOfRoom(step, plan, bytes) is { } needed) NoRoom(step, needed);
        else if (code == 28) NoRoom(step, bytes + Spare);
        else if (step == Step.Tools && code == 4)
            Failed(DownloadTrouble.Other, "The tools for the accurate pass are here, but they find no NVIDIA card they can use. "
                + "Update its driver, or choose the model that runs on the processor.");
        else
        {
            var trouble = code == 75 ? DownloadTrouble.Network : code == 69 ? DownloadTrouble.Gone
                : Conditions.Online ? DownloadTrouble.Other : DownloadTrouble.Network;
            Failed(trouble, Sentence(night, trouble));
        }
    }

    void NoRoom(Step step, long needed) => Failed(DownloadTrouble.Disk,
        $"{(step == Step.Draft ? "Transcripts need" : "The accurate model needs")} {Room(needed, up: true)} of free space, "
        + $"and this PC has {Room(Free(), up: false)}.");

    static string Sentence(bool night, DownloadTrouble trouble)
    {
        var what = night ? "the accurate model" : "what transcripts need";
        return trouble switch
        {
            DownloadTrouble.Network => $"Waiting for the network to download {what}.",
            DownloadTrouble.Gone => $"Lectern could not download {what}, because Hugging Face no longer has the version that this Lectern uses. "
                + "An update of Lectern can bring another one.",
            _ => $"Lectern could not download {what}, and tries again by itself. Details are in the log.",
        };
    }

    /// <summary>Needed room is rounded up and room there is down, or a PC could read that it needs 1.0 GB and has 1.0 GB.</summary>
    internal static string Room(long bytes, bool up)
    {
        var unit = bytes < 1_000_000_000 ? 1e6 : 1e8;
        var count = up ? Math.Ceiling(bytes / unit) : Math.Floor(bytes / unit);
        return unit == 1e6 ? $"{count.ToString("0", CultureInfo.InvariantCulture)} MB" : $"{(count / 10).ToString("0.0", CultureInfo.InvariantCulture)} GB";
    }

    void Failed(DownloadTrouble trouble, string error)
    {
        lock (_gate)
        {
            var wait = RetryAfter[Math.Min(_tries, RetryAfter.Length - 1)];
            if (trouble is DownloadTrouble.Disk or DownloadTrouble.Metered) wait = LookAgain;
            _tries++;
            Finish(new(false, null, Download.Progress, error) { Trouble = trouble });
            Later(wait);
        }
        Tell();
    }

    /// <summary>Under the lock: the attempt is over. From here on a new call starts another one.</summary>
    void Finish(DownloadStatus status)
    {
        (_download, _attempt) = (null, null);
        Download = status;
    }

    /// <summary>Under the lock.</summary>
    void Later(TimeSpan wait)
    {
        if (Closing) return;
        _later ??= new Timer(_ =>
        {
            lock (_gate) if (!Closing && _download is null) Begin(again: true);
        });
        _later.Change(wait, Timeout.InfiniteTimeSpan);
    }

    /// <summary>Under the lock: somebody changed the choice. A step that is no longer wanted stops; what has arrived stays.</summary>
    void Replan()
    {
        if (_running is var (step, was, _) && _stepStop is { } stop)
        {
            var now = Wanted();
            var nightChanged = was.Accurate != now.Accurate || was.AccurateHere != now.AccurateHere;
            // A new draft model goes first.
            var fastChanged = was.Fast != now.Fast || was.FastHere != now.FastHere;
            if (step switch
                {
                    Step.Draft => fastChanged,
                    Step.Tools => !now.AccurateHere || !LacksTools(now.Accurate),
                    _ => nightChanged || fastChanged,
                }) stop.Cancel();
        }
        else if (_download is null && Download.Trouble != DownloadTrouble.None)
        {
            _tries = 0;
            Later(TimeSpan.Zero);
        }
    }

    void OnConditions()
    {
        lock (_gate)
        {
            if (Closing) return;
            var (online, metered) = (Conditions.Online, Conditions.Metered);
            if (!online || !metered) _anyNetwork = false;   // the yes was for that network
            var back = online && (!_wasOnline || _wasMetered && !metered);
            (_wasOnline, _wasMetered) = (online, metered);
            if (metered && !_anyNetwork && _running is { Step: not Step.Draft, Missing: true }) _stepStop?.Cancel();
            if (back && _download is null && Download.Trouble != DownloadTrouble.None)
            {
                _tries = 0;
                Later(OnlineAgain);
            }
            HoldAwake();
        }
    }

    void OnWoke()
    {
        lock (_gate)
        {
            if (_download is not null || Download.Trouble == DownloadTrouble.None) return;
            _tries = 0;
            Later(WokeAgain);
        }
    }

    /// <summary>Under the lock. A sleeping PC downloads nothing. The accurate model is large, so on battery it does not
    /// keep the PC awake.</summary>
    void HoldAwake()
    {
        var hold = !Closing && _running is { } now && (now.Step == Step.Draft || Conditions.OnPower);
        if (hold) _awake ??= Conditions.KeepAwake("Downloading what Lectern needs");
        else
        {
            _awake?.Dispose();
            _awake = null;
        }
    }

    /// <summary>Seconds left at the pace of these counts (time in ms, bytes). Null until there are ten seconds of them,
    /// or when nothing arrives.</summary>
    internal static double? SecondsLeft(IReadOnlyList<(long At, long Done)> pace, long left)
    {
        if (pace.Count < 2) return null;
        var (first, last) = (pace[0], pace[^1]);
        return last.At - first.At >= 10_000 && last.Done > first.Done ? left / ((last.Done - first.Done) / ((last.At - first.At) / 1000.0)) : null;
    }

    internal static string TimeText(double seconds)
    {
        var minutes = (int)Math.Ceiling(seconds / 60);
        if (minutes <= 1) return "less than a minute left";
        if (minutes < 55) return $"about {minutes} minutes left";
        var hours = (int)Math.Round(seconds / 3600, MidpointRounding.AwayFromZero);
        return hours <= 1 ? "about an hour left" : $"about {hours} hours left";
    }

    void Report(DownloadStatus status)
    {
        if (status == Download) return;
        Download = status;
        Tell();
    }
}
