using System.Diagnostics;
using Lectern.Core;
using Xunit;

public sealed class EngineTests : IDisposable
{
    readonly Folders _f = new();
    readonly FakeChildren _children = new();
    readonly SettingsStore _settings;
    readonly List<IDisposable> _open = [];

    public EngineTests() => _settings = new(_f.Paths, new FakeTasks(), "Lectern.exe");

    public void Dispose()
    {
        foreach (var open in _open) open.Dispose();
        _f.Dispose();
    }

    Engine Engine(string lecternExe = "no-such-program")
    {
        var engine = new Engine(_f.Paths, _settings, _children, lecternExe) { FreeBytes = () => long.MaxValue };
        _open.Add(engine);
        return engine;
    }

    string Cache(string name, string text = "") => Folders.Put(Path.Combine(_f.Paths.Caches(), name), text);
    string Meeting(string name, string text = "") => Folders.Put(Path.Combine(_f.Paths.Meetings, name), text);

    /// <summary>Holds a lock as a running pass does.</summary>
    IDisposable Hold(string name)
    {
        var path = Path.Combine(_f.Paths.Caches(), name);
        Directory.CreateDirectory(_f.Paths.Caches());
        FileStream file;
        if (OperatingSystem.IsWindows())
        {
            file = new(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.ReadWrite | FileShare.Delete);
            file.Lock(0x4000_0000_0000_0000, 1);
        }
        else file = new(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        _open.Add(file);
        return file;
    }

    [Fact]
    public void Jobs()
    {
        Cache("meeting-transcriber.job", """{"kind": "draft", "name": "2026-11-04 14.10 Limits.m4a", "stage": "transcribing", "detail": "42%"}""");
        Cache("meeting-transcriber.status", "blocked The disk is full.\ndraft 1 60 Physics/a.json\ndraft 1 60 gone.json\n");
        Meeting("Inbox/2026-11-04 14.10 Limits.m4a");
        Meeting("Inbox/Physics/Waves.m4a");
        Meeting("Inbox/.half.m4a");
        Meeting("Inbox/notes.txt");
        Meeting("Transcripts/Physics/a.json");
        Meeting("Failed/broken.mp3");
        Meeting("Failed/Talk.lectern-import.json");
        Cache("meeting-transcriber-failed.json", """{"broken.mp3": {"reason": "No sound in it."}}""");

        var engine = Engine();
        // Without the lock the job file is a killed run's: that recording still waits.
        Assert.Equal(
            [
                new("2026-11-04 14.10 Limits", JobStage.Waiting, null, "The disk is full."),
                new("Waves", JobStage.Waiting, null, "The disk is full."),
                new("a", JobStage.Accurate, null, "Waits for the accurate pass") { Since = DateTimeOffset.FromUnixTimeSeconds(1).LocalDateTime },
                new("broken.mp3", JobStage.Failed, null, "No sound in it."),
                new("Talk", JobStage.Failed, null, null),
            ], engine.Jobs);

        var changes = 0;
        engine.Changed += () => changes++;
        engine.Poll();
        Assert.Equal(0, changes);

        Hold("meeting-transcriber.lock");
        engine.Poll();
        Assert.Equal(1, changes);
        Assert.Equal(new("2026-11-04 14.10 Limits", JobStage.Draft, 0.42, "Transcribing"), engine.Jobs[0]);
        Assert.Single(engine.Jobs, j => j.Name.EndsWith("Limits"));

        Cache("meeting-transcriber.status", "accurate off\ndraft 1 60 Physics/a.json\n");
        engine.Poll();
        Assert.DoesNotContain(engine.Jobs, j => j.Stage == JobStage.Accurate);
    }

    [Fact]
    public void StepsAndSinceWhen()
    {
        Cache("meeting-transcriber.job", """{"kind": "draft", "name": "a.m4a", "started": 1800000000.5, "stage": "transcribing", "stages": ["preparing", "transcribing"]}""");
        Cache("meeting-transcriber.status", "inbox 1800000100 Physics/Waves.m4a\ndraft 1800000200 3000 b.json\n");
        Meeting("Inbox/Physics/Waves.m4a");
        Meeting("Transcripts/b.json");
        Hold("meeting-transcriber.lock");
        var engine = Engine();
        static DateTime At(long seconds) => DateTimeOffset.FromUnixTimeSeconds(seconds).LocalDateTime;
        var running = engine.Jobs[0];
        Assert.Equal(["Preparing audio", "Transcribing"], running.Steps);
        Assert.Equal(1, running.Step);
        Assert.Equal(At(1800000000).AddSeconds(0.5), running.Since);
        Assert.Equal(At(1800000100), engine.Jobs[1].Since);
        Assert.Equal(At(1800000200), engine.Jobs[2].Since);

        Assert.Null(engine.AccurateRan);
        Cache("meeting-transcriber-nightly.ran");
        Assert.NotNull(engine.AccurateRan);
    }

    [Fact]
    public void TheLiveDraftWhileItIsFresh()
    {
        var engine = Engine();
        Assert.Null(engine.LiveDraft);
        var file = Meeting("live-draft.json", """{"complete": false, "words": [{"text": "So"}, {"text": "limits."}]}""");
        engine.Poll();
        Assert.Equal("So limits.", engine.LiveDraft);
        File.SetLastWriteTimeUtc(file, DateTime.UtcNow.AddMinutes(-10));
        engine.Poll();
        Assert.Null(engine.LiveDraft);
    }

    [UnixFact]
    public async Task RunNowStartsAnotherPassAfterTheOneAtWork()
    {
        var marker = Path.Combine(_f.Paths.Support, "started");
        var engine = Engine(Script.Put(Path.Combine(_f.Paths.Support, "lectern"), $"echo \"$*\" >> \"{marker}\"\n"));
        var pass = Hold("meeting-transcriber.lock");
        engine.RunNow();
        engine.Poll();
        Assert.False(File.Exists(marker));

        Meeting("Inbox/new.m4a");
        Meeting("Inbox/new.m4a.ready");
        pass.Dispose();
        engine.Poll();
        await Until(() => File.Exists(marker) && File.ReadAllText(marker).EndsWith('\n'));
        Assert.Equal("--agent draft\n", File.ReadAllText(marker));
        Assert.Equal(0, _children.Adopted);   // the pass must go on when the window is closed
    }

    [UnixFact]
    public async Task RetryAsksTheEngineAndSaysWhyNot()
    {
        var failed = Meeting("Failed/a.m4a");
        Script.Put(_f.Paths.Python(), """
            echo '{"moved": [], "failed": [{"name": "a.m4a", "why": "The Inbox already has a recording with this name."}]}'
            exit 1
            """);
        var engine = Engine();
        await engine.RetryAsync(engine.Jobs.Single());
        Assert.Equal("The Inbox already has a recording with this name.", engine.Jobs.Single().Detail);

        Script.Put(_f.Paths.Python(),
            $"[ \"$2 $3\" = \"--retry a.m4a\" ] && mv \"{failed}\" \"{Path.Combine(_f.Paths.Meetings, "a.moved")}\"\n"
            + """echo '{"moved": ["a.m4a"], "failed": []}'""" + "\n");
        await engine.RetryAsync(engine.Jobs.Single());
        Assert.Empty(engine.Jobs);
    }

    [UnixFact]
    public async Task ModelsAsTheEngineSaysThem()
    {
        Folders.Put(Path.Combine(_f.Paths.Engine, "models.json"), """
            {"fast": [{"id": "cohere-nano", "name": "The Mac's", "disk_mb": 510}], "accurate": [],
             "windows": {"fast": [{"id": "v2", "name": "Parakeet v2", "disk_mb": 450}],
             "accurate": [{"id": "off", "menu": "Off, keep the draft", "name": "off"}, {"id": "cohere2", "name": "Cohere", "disk_mb": 4316}]}}
            """);
        var engine = Engine();
        Assert.Equal([new("v2", "Parakeet v2", "", 450_000_000, false, true)], engine.DraftModels());
        Assert.Equal([("cohere2", false)], engine.AccurateModels().Select(m => (m.Id, m.FitsThisPc)));

        Script.Put(_f.Paths.Python(), """
            echo '{"gpu": null, "fast": [{"id": "v2", "name": "Parakeet v2", "description": "English.", "download_bytes": 5, "ready": true, "fits": true}],'
            echo ' "accurate": [{"id": "cohere2", "name": "Cohere", "download_bytes": 7, "ready": false, "fits": false, "why_not": "No graphics card."}]}'
            """);
        _settings.Save(new());   // a change of settings asks again
        await Until(() => engine.DraftModels()[0].Ready);
        Assert.Equal([new("v2", "Parakeet v2", "English.", 5, true, true)], engine.DraftModels());
        Assert.Equal([new("cohere2", "Cohere", "", 7, false, false) { WhyNot = "No graphics card." }], engine.AccurateModels());
    }

    [UnixFact]
    public async Task ADownloadTellsItsProgressAndItsError()
    {
        Script.Put(_f.Paths.Python(), """
            [ "$2" = download ] || exit 1
            echo '{"what": "Parakeet v2", "done": 25, "total": 100}'
            echo '{"error": "it broke", "code": 1}'
            exit 1
            """);
        var engine = Engine();
        var seen = new List<DownloadStatus>();
        engine.Changed += () => seen.Add(engine.Download);
        await engine.DownloadAsync();
        Assert.Contains(seen, s => s is { Running: true, What: "Parakeet v2", Progress: 0.25 });
        Assert.Equal(new(false, null, 0.25, "Lectern could not download what transcripts need, and tries again by itself. Details are in the log.")
            { Trouble = DownloadTrouble.Other }, engine.Download);
    }

    [UnixFact]
    public async Task TheAccuratePassGetsItsToolsToo()
    {
        Folders.Put(Path.Combine(_f.Paths.Engine, "install_accurate.py"));
        Script.Put(_f.Paths.Python(), $$"""
            case "$1 $2" in
              *"models.py choices") echo '{"fast": [], "accurate": [{"id": "off", "fits": true, "ready": true}, {"id": "cohere2", "download_bytes": 0, "ready": true, "fits": true}]}' ;;
              *"models.py download") echo '{"finished": true}' ;;
              *install_accurate.py*) echo 'install-accurate: progress 50 100 torch'
                mkdir -p "{{Path.GetDirectoryName(_f.Paths.VenvPython())}}" && touch "{{_f.Paths.VenvPython()}}" ;;
            esac
            """);
        _settings.Save(new() { AccurateModel = "cohere2", SetUp = true });
        var engine = Engine();
        await engine.RefreshModelsAsync();
        // The model is here, its tools are not: that is not ready.
        Assert.Equal([("cohere2", false, 2_100_000_000)], engine.AccurateModels().Select(m => (m.Id, m.Ready, m.DownloadBytes)));

        var seen = new List<DownloadStatus>();
        engine.Changed += () => seen.Add(engine.Download);
        await engine.ResumeAsync();
        Assert.Contains(seen, s => s is { Running: true, What: "Tools for the accurate pass", Progress: 0.5 });
        Assert.Equal(new(false, null, 1, null), engine.Download);
        await Until(() => engine.AccurateModels()[0].Ready);
    }

    [UnixFact]
    public async Task AModelForTheProcessorNeedsNoTools()
    {
        Folders.Put(Path.Combine(_f.Paths.Engine, "install_accurate.py"));
        File.WriteAllText(Path.Combine(_f.Paths.Engine, "models.json"), """{"windows": {"fast": [], "accurate": [{"id": "cohere2-cpu", "name": "Cohere", "disk_mb": 2352, "cpu": "a/b"}]}}""");
        var marker = Path.Combine(_f.Paths.Support, "tools");
        Script.Put(_f.Paths.Python(), $$"""
            case "$1 $2" in
              *"models.py choices") echo '{"fast": [], "accurate": [{"id": "cohere2-cpu", "download_bytes": 0, "ready": true, "fits": true}]}' ;;
              *"models.py download") echo '{"finished": true}' ;;
              *install_accurate.py*) touch "{{marker}}" ;;
            esac
            """);
        _settings.Save(new() { AccurateModel = "cohere2-cpu", SetUp = true });
        var engine = Engine();
        await engine.RefreshModelsAsync();
        Assert.Equal([("cohere2-cpu", true, 0)], engine.AccurateModels().Select(m => (m.Id, m.Ready, m.DownloadBytes)));
        await engine.DownloadAsync();
        Assert.False(File.Exists(marker));
    }

    [UnixFact]
    public async Task RunNowOnActivityIsTheAccuratePass()
    {
        var marker = Path.Combine(_f.Paths.Support, "started");
        Engine(Script.Put(Path.Combine(_f.Paths.Support, "lectern"), $"echo \"$*\" >> \"{marker}\"\n")).RunAccurateNow();
        await Until(() => File.Exists(marker) && File.ReadAllText(marker).EndsWith('\n'));
        Assert.Equal("--agent nightly-now\n", File.ReadAllText(marker));
    }

    [UnixFact]
    public async Task ACancelledDownloadStops()
    {
        Script.Put(_f.Paths.Python(), """
            [ "$2" = download ] || exit 1
            echo '{"what": "Parakeet v2", "done": 50, "total": 100}'
            sleep 30
            """);
        var engine = Engine();
        using var stop = new CancellationTokenSource();
        var first = engine.DownloadAsync(stop.Token);
        Assert.Same(first, engine.DownloadAsync());   // one at a time
        await Until(() => engine.Download.Progress == 0.5);
        stop.Cancel();
        await first.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(new(false, null, 0.5, null), engine.Download);
    }

    [UnixFact]
    public async Task DisposeStopsADownloadAndStartsNothingMore()
    {
        var starts = Path.Combine(_f.Paths.Support, "starts");
        Script.Put(_f.Paths.Python(), $"[ \"$2\" = download ] || exit 1\necho \"$2\" >> \"{starts}\"\n"
            + """
            echo '{"what": "Parakeet v2", "done": 50, "total": 100}'
            sleep 30
            """);
        var lectern = Script.Put(Path.Combine(_f.Paths.Support, "lectern"), $"echo draft >> \"{starts}\"\n");
        var engine = Engine(lectern);
        var download = engine.DownloadAsync();
        await Until(() => engine.Download.Progress == 0.5);

        var clock = Stopwatch.StartNew();
        engine.Dispose();
        Assert.True(download.IsCompleted);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(5));

        engine.RunNow();
        await engine.DownloadAsync();
        await engine.RefreshModelsAsync();
        engine.Poll();
        await Task.Delay(200);
        Assert.Equal("download\n", File.ReadAllText(starts));
    }

    static async Task Until(Func<bool> done)
    {
        var clock = Stopwatch.StartNew();
        while (!done())
        {
            Assert.True(clock.Elapsed < TimeSpan.FromSeconds(10), "it did not happen");
            await Task.Delay(20);
        }
    }
}
