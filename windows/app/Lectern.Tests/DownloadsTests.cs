using System.Diagnostics;
using Lectern.Core;
using Xunit;

sealed class FakeConditions : IDownloadConditions
{
    public bool Online { get; set; } = true;
    public bool Metered { get; set; }
    public bool OnPower { get; set; } = true;
    public event Action? Changed;
    public event Action? Woke;
    public int Awake;
    public void Change() => Changed?.Invoke();
    public void Wake() => Woke?.Invoke();
    public IDisposable KeepAwake(string why)
    {
        Interlocked.Increment(ref Awake);
        return new Held(this);
    }
    sealed class Held(FakeConditions of) : IDisposable
    {
        public void Dispose() => Interlocked.Decrement(ref of.Awake);
    }
}

sealed class FakeCloud : ICloudClients
{
    public CloudClient? Draft, Accurate;
    public IReadOnlyList<CloudClient> Clients => [];
    public event Action? Changed;
    public CloudClient? Of(CloudRole role) => role == CloudRole.Draft ? Draft : Accurate;
    public void Assign(CloudRole role, string? id) { }
    public void Change() => Changed?.Invoke();
    public bool HasKey(string id) => true;
    public Task<(string Status, string Detail)> CheckAsync(CloudClient client, string? key) => Task.FromResult(("ok", ""));
    public void Save(CloudClient client, string? key) { }
    public void Remove(string id) { }
}

/// <summary>A shell script stands in for Python. Each step notes its command in a file, then does what the test says:
/// `draft`, `tools` and `night` are the shell lines of the three steps.</summary>
public sealed class DownloadsTests : IDisposable
{
    const string Plain = """echo '{"finished": true}'""";
    readonly Folders _f = new();
    readonly FakeChildren _children = new();
    readonly FakeConditions _pc = new();
    readonly FakeCloud _cloud = new();
    readonly SettingsStore _settings;
    Engine? _engine;
    long _free = long.MaxValue;

    public DownloadsTests()
    {
        _settings = new(_f.Paths, new FakeTasks(), "Lectern.exe");
        Folders.Put(Path.Combine(_f.Paths.Engine, "models.json"), """
            {"windows": {"fast": [{"id": "cohere-nano", "disk_mb": 528}, {"id": "v2", "disk_mb": 730}],
             "accurate": [{"id": "cohere2", "disk_mb": 4300, "cuda": "a/large"}, {"id": "cohere-nano", "disk_mb": 916, "cuda": "a/small"}]}}
            """);
        Folders.Put(Path.Combine(_f.Paths.Engine, "install_accurate.py"));
    }

    public void Dispose()
    {
        _engine?.Dispose();
        _f.Dispose();
    }

    string Box(string name) => Path.Combine(_f.Paths.Support, name);
    bool Has(string name) => File.Exists(Box(name));
    string[] Ran => Has("ran") ? File.ReadAllLines(Box("ran")) : [];
    string[] Steps => [.. Ran.Select(l => l.Contains("install") ? "tools" : l.Contains("--draft") ? "draft" : "night")];

    Engine Engine(string draft = Plain, string tools = "", string night = Plain, string chosen = "cohere2", bool ready = false, bool here = false)
    {
        var venv = _f.Paths.VenvPython();
        if (here) Folders.Put(venv);
        var done = ready ? "true" : "false";
        Script.Put(_f.Paths.Python(), $$"""
            cd "{{_f.Paths.Support}}"
            case "$1 $2 $3" in
              *models.py\ choices*) echo '{"speakers_ready": {{done}}, "fast": [{"id": "cohere-nano", "download_bytes": 528000000, "ready": {{done}}, "fits": true, "recommended": true},'
                echo ' {"id": "v2", "download_bytes": 730000000, "ready": {{done}}, "fits": true}],'
                echo ' "accurate": [{"id": "cohere2", "download_bytes": 4300000000, "ready": {{done}}, "fits": true},'
                echo ' {"id": "cohere-nano", "download_bytes": 916000000, "ready": {{done}}, "fits": true}]}' ;;
              *install_accurate.py*) echo "install" >> ran
                {{tools}}
                mkdir -p "{{Path.GetDirectoryName(venv)}}" && touch "{{venv}}" ;;
              *--draft*) shift; echo "$*" >> ran
                {{draft}} ;;
              *--overnight*) shift; echo "$*" >> ran
                {{night}} ;;
            esac
            """);
        _settings.Save(new() { AccurateModel = chosen, DraftModel = "cohere-nano", SetUp = true });
        return _engine = new Engine(_f.Paths, _settings, _children, "no-such-program")
        {
            Conditions = _pc, Cloud = _cloud, FreeBytes = () => Interlocked.Read(ref _free),
            RetryAfter = [TimeSpan.FromMilliseconds(100), TimeSpan.FromMilliseconds(100), TimeSpan.FromSeconds(30)],
            LookAgain = TimeSpan.FromSeconds(30), OnlineAgain = TimeSpan.FromMilliseconds(20), WokeAgain = TimeSpan.FromMilliseconds(20),
        };
    }

    static async Task Until(Func<bool> done)
    {
        var clock = Stopwatch.StartNew();
        while (!done())
        {
            Assert.True(clock.Elapsed < TimeSpan.FromSeconds(10), "it did not happen");
            await Task.Delay(10);
        }
    }

    bool Finished => _engine!.Download is { Running: false, Error: null, Progress: 1 };

    [UnixFact]
    public async Task TheStepsRunInOrderAndKeepThePcAwake()
    {
        var engine = Engine();
        await engine.DownloadAsync();
        Assert.Equal(["draft", "tools", "night"], Steps);
        Assert.Equal(new(false, null, 1, null), engine.Download);
        Assert.Equal(0, _pc.Awake);
    }

    [UnixFact]
    public async Task OnBatteryOnlyTheDraftsPartKeepsThePcAwake()
    {
        _pc.OnPower = false;
        var engine = Engine(draft: "sleep 30", here: true);
        using var stop = new CancellationTokenSource();
        var first = engine.DownloadAsync(stop.Token);
        await Until(() => Ran.Length == 1);
        Assert.Equal(1, _pc.Awake);
        stop.Cancel();
        await first;
        Assert.Equal(0, _pc.Awake);

        engine.Dispose();
        engine = Engine(night: "sleep 30", here: true);
        _ = engine.DownloadAsync();
        await Until(() => Ran.Any(l => l.Contains("--overnight")));
        Assert.Equal(0, _pc.Awake);
        _pc.OnPower = true;
        _pc.Change();
        Assert.Equal(1, _pc.Awake);
    }

    [UnixFact]
    public async Task NoAnswerIsCalledTheNetworkAndIsTriedAgain()
    {
        var engine = Engine(draft: """[ -e once ] && exit 0; touch once; exit 75""");
        var seen = new List<DownloadStatus>();
        engine.Changed += () => seen.Add(engine.Download);
        await engine.DownloadAsync();
        Assert.Equal(DownloadTrouble.Network, engine.Download.Trouble);
        Assert.Equal("Waiting for the network to download what transcripts need.", engine.Download.Error);
        await Until(() => Finished);
        Assert.Equal(["draft", "draft", "tools", "night"], Steps);
    }

    [UnixFact]
    public async Task AnotherFailureLeavesDraftsWorkingAndGoneIsSaid()
    {
        var engine = Engine(night: "exit 1", here: true);
        await engine.DownloadAsync();
        Assert.Equal(DownloadTrouble.Other, engine.Download.Trouble);
        Assert.StartsWith("Lectern could not download the accurate model", engine.Download.Error);
        _settings.Save(_settings.Current with { AccurateModel = "off" });
        await Until(() => Finished);
        Assert.Equal(DownloadTrouble.None, engine.Download.Trouble);

        engine.Dispose();
        engine = Engine(night: "exit 69", here: true);
        await engine.DownloadAsync();
        Assert.Equal(DownloadTrouble.Gone, engine.Download.Trouble);
    }

    [UnixFact]
    public async Task AModelThatWasUnchosenStopsAndTheOtherIsFetched()
    {
        var engine = Engine(night: """grep -q '"accurate": "cohere-nano"' models.json || sleep 30""", here: true);
        var download = engine.DownloadAsync();
        await Until(() => Steps.Contains("night"));
        _settings.Save(_settings.Current with { AccurateModel = "cohere-nano" });
        await download.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(["draft", "night", "night"], Steps);
        Assert.True(Finished);
    }

    [UnixFact]
    public async Task ANewDraftModelGoesBeforeTheAccurateOne()
    {
        var engine = Engine(night: """[ -e began ] || { touch began; sleep 30; }""", here: true);
        var download = engine.DownloadAsync();
        await Until(() => Has("began"));
        _settings.Save(_settings.Current with { DraftModel = "v2" });
        await download.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(["draft", "night", "draft", "night"], Steps);
    }

    [UnixFact]
    public async Task ATryThatBroughtSomethingDoesNotMakeTheNextWaitLonger()
    {
        // Each try brings 40 bytes and is cut off. The third wait would be 30 seconds.
        var engine = Engine(draft: """
            n=$(cat n 2>/dev/null || echo 0); n=$((n + 1)); echo $n > n
            echo "{\"what\": \"m\", \"done\": $((n * 40)), \"total\": 1000}"; echo "{\"what\": \"m\", \"done\": $((n * 40 + 20)), \"total\": 1000}"
            if [ $n -lt 5 ]; then exit 75; fi
            """);
        await engine.DownloadAsync();
        await Until(() => Finished);
        Assert.Equal(5, Steps.Count(s => s == "draft"));
    }

    [UnixFact]
    public async Task WhatStoppedATryStandsUntilSomethingArrives()
    {
        var engine = Engine(draft: """
            [ -e once ] || { touch once; exit 75; }
            echo '{"what": "Parakeet", "done": 10, "total": 100}'
            while [ ! -e go ]; do sleep 0.02; done
            echo '{"what": "Parakeet", "done": 20, "total": 100}'
            sleep 30
            """);
        await engine.DownloadAsync();
        await Until(() => engine.Download is { Running: true, Progress: 0.1 });
        Assert.Equal(DownloadTrouble.Network, engine.Download.Trouble);
        Folders.Put(Box("go"));
        await Until(() => engine.Download.Progress == 0.2);
        Assert.Equal((DownloadTrouble.None, (string?)null), (engine.Download.Trouble, engine.Download.Error));
    }

    [UnixFact]
    public async Task OnAMeteredNetworkTheAccuratePartWaitsUntilSomebodyWantsIt()
    {
        _pc.Metered = true;
        var engine = Engine();
        await engine.DownloadSoonAsync();
        Assert.Equal(["draft"], Steps);
        Assert.Equal(DownloadTrouble.Metered, engine.Download.Trouble);
        Assert.Equal("The accurate model waits, because this PC is on a metered network.", engine.Download.Error);
        await engine.DownloadAsync();
        Assert.Equal(["draft", "draft", "tools", "night"], Steps);
        Assert.True(Finished);
    }

    [UnixFact]
    public async Task MovingToAMeteredNetworkStopsItAndAnotherNetworkGoesOn()
    {
        var engine = Engine(night: """[ -e began ] || { touch began; sleep 30; }""", here: true);
        _pc.Metered = true;
        var download = engine.DownloadAsync();   // said yes for this one
        await Until(() => Has("began"));
        _pc.Metered = false;
        _pc.Change();
        _pc.Metered = true;                      // and this is another one
        _pc.Change();
        await download.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(DownloadTrouble.Metered, engine.Download.Trouble);
        _pc.Metered = false;
        _pc.Change();
        await Until(() => Finished);
        Assert.Equal(["draft", "night", "night"], Steps);
    }

    [UnixTheory]
    [InlineData("cohere2", true)]
    [InlineData("off", false)]
    public async Task AMeteredNetworkIsNoReasonToWaitForWhatIsNotMissing(string chosen, bool ready)
    {
        _pc.Metered = true;
        var engine = Engine(chosen: chosen, ready: ready, here: true);
        Interlocked.Exchange(ref _free, ready ? 0 : long.MaxValue);
        await engine.DownloadSoonAsync();
        Assert.Equal(new(false, null, 1, null), engine.Download);
    }

    [UnixFact]
    public async Task TooLittleRoomIsNoticedBeforeItStartsAndItGoesOnWhenThereIsRoom()
    {
        var engine = Engine(here: true);
        Interlocked.Exchange(ref _free, 3_500_000_000);
        await engine.DownloadAsync();
        Assert.Equal(["draft"], Steps);
        Assert.Equal(DownloadTrouble.Disk, engine.Download.Trouble);
        Assert.Equal("The accurate model needs 6.3 GB of free space, and this PC has 3.5 GB.", engine.Download.Error);

        // A smaller model takes the place of what the larger one left.
        var left = Folders.Put(Path.Combine(_f.Paths.Models(), "hub", "models--a--large", "snapshots", "x", "model.part"));
        using (var file = File.OpenWrite(left)) file.SetLength(2_000_000_000);
        Interlocked.Exchange(ref _free, 1_000_000_000);
        _settings.Save(_settings.Current with { AccurateModel = "cohere-nano" });
        await Until(() => Finished);
        Assert.Equal(["draft", "night"], Steps);
    }

    [UnixFact]
    public async Task AFullDiskIsSaidWithBothNumbers()
    {
        Interlocked.Exchange(ref _free, 1_020_000_000);
        var engine = Engine(here: true);
        await engine.DownloadAsync();
        Assert.Empty(Steps);
        Assert.Equal("Transcripts need 2.6 GB of free space, and this PC has 1.0 GB.", engine.Download.Error);
        Assert.Equal(("1.1 GB", "800 MB"), (Lectern.Core.Engine.Room(1_046_000_000, up: true), Lectern.Core.Engine.Room(800_000_000, up: false)));
    }

    [UnixTheory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task TheNetworkBackOrAWakeUpDoesNotWaitForTheTimer(bool woke)
    {
        _pc.Online = false;
        var engine = Engine(draft: """[ -e once ] && exit 0; touch once; exit 1""", here: true);
        engine.RetryAfter = [TimeSpan.FromSeconds(30)];
        _pc.Change();
        await engine.DownloadAsync();
        Assert.Equal(DownloadTrouble.Network, engine.Download.Trouble);   // no network, whatever the step said
        _pc.Online = true;
        if (woke) _pc.Wake();
        else _pc.Change();
        await Until(() => Finished);
    }

    [UnixFact]
    public async Task ACancelledOneIsNotTriedAgain()
    {
        var engine = Engine(draft: "sleep 30");
        using var stop = new CancellationTokenSource();
        var first = engine.DownloadAsync(stop.Token);
        await Until(() => Ran.Length == 1);
        stop.Cancel();
        await first.WaitAsync(TimeSpan.FromSeconds(10));
        _pc.Wake();
        _settings.Save(_settings.Current with { NightStart = 2 });
        await Task.Delay(200);
        Assert.Single(Ran);
        Assert.Equal((false, (string?)null, DownloadTrouble.None), (engine.Download.Running, engine.Download.Error, engine.Download.Trouble));
    }

    [UnixFact]
    public async Task WhatAClientOrAnotherMachineDoesIsNotDownloaded()
    {
        _cloud.Draft = new("d", "D", "openai", "", "whisper-1");
        _cloud.Accurate = new("a", "A", "deepgram", "", "nova-3");
        var engine = Engine();
        await engine.DownloadAsync();
        Assert.Equal(["download --draft --progress --no-fast --accurate off"], Ran);
        Assert.Empty(engine.Needed);

        _cloud.Draft = new("d", "D", "openai", "", "openai/gpt-4o-transcribe");   // no times: this PC makes them
        _cloud.Accurate = null;
        _cloud.Change();
        Folders.Put(AgentFiles.Nightly(_f.Paths), """{"EnvironmentVariables": {"ACCURATE_HOST": "me@gpu"}}""");
        File.Delete(Box("ran"));
        await engine.DownloadAsync();
        Assert.Equal(["download --draft --progress --accurate off"], Ran);
        Assert.Equal(["cohere-nano"], engine.Needed.Select(m => m.Id));
    }

    [Fact]
    public void TheTimeLeftFollowsThePace()
    {
        var steady = Enumerable.Range(0, 13).Select(i => ((long)i * 1000, i * 4_000_000L)).ToList();
        Assert.Equal(120, Lectern.Core.Engine.SecondsLeft(steady, 480_000_000));
        Assert.Null(Lectern.Core.Engine.SecondsLeft([.. steady.Take(5)], 1));
        Assert.Equal(["less than a minute left", "about 3 minutes left", "about 50 minutes left", "about 3 hours left"],
            new double[] { 40, 121, 3000, 9000 }.Select(Lectern.Core.Engine.TimeText));
    }

    [UnixFact]
    public async Task ADownloadSaysHowLongItStillTakes()
    {
        var engine = Engine(draft: """
            echo '{"what": "m", "done": 0, "total": 1000}'
            while [ ! -e go ]; do sleep 0.02; done
            echo '{"what": "m", "done": 100, "total": 1000}'
            sleep 30
            """);
        long now = 0;
        engine.Ticks = () => Interlocked.Add(ref now, 20_000);
        _ = engine.DownloadAsync();
        await Until(() => engine.Download.What == "m");
        Folders.Put(Box("go"));
        await Until(() => engine.Download.Left is not null);
        Assert.Equal("about 3 minutes left", engine.Download.Left);
    }
}
