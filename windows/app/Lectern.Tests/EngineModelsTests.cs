using System.Diagnostics;
using Lectern.Core;
using Xunit;

public sealed class EngineModelsTests : IDisposable
{
    readonly Folders _f = new();
    readonly FakeChildren _children = new();
    readonly SettingsStore _settings;
    Engine? _engine;

    public EngineModelsTests() => _settings = new(_f.Paths, new FakeTasks(), "Lectern.exe");

    public void Dispose()
    {
        _engine?.Dispose();
        _f.Dispose();
    }

    Engine Engine(string script = "exit 1")
    {
        Script.Put(_f.Paths.Python(), $"cd \"{_f.Paths.Support}\"\nshift\n{script}\n");
        return _engine = new Engine(_f.Paths, _settings, _children, "no-such-program") { FreeBytes = () => long.MaxValue };
    }

    bool Has(string name) => File.Exists(Path.Combine(_f.Paths.Support, name));

    static async Task Until(Func<bool> done)
    {
        var clock = Stopwatch.StartNew();
        while (!done())
        {
            Assert.True(clock.Elapsed < TimeSpan.FromSeconds(10), "it did not happen");
            await Task.Delay(10);
        }
    }

    [UnixFact]
    public async Task TheModelsSayWhatTheyTake()
    {
        var engine = Engine("""
            echo '{"gpu": {"name": "NVIDIA", "memory_gb": 12.0}, "fast": [{"id": "v2", "memory_gb": 1.5, "languages": 1}],'
            echo ' "accurate": [{"id": "cohere2", "memory_gb": 8, "on_card": true, "languages": 14, "recommended": true, "fits": true}]}'
            """);
        engine.PcFacts = () => new("A processor", 8, 31.9, "NVIDIA", null);
        await engine.RefreshModelsAsync();
        Assert.Equal((1, 1.5, false), (engine.DraftModels()[0].Languages, engine.DraftModels()[0].MemoryGb, engine.DraftModels()[0].OnCard));
        var accurate = engine.AccurateModels()[0];
        Assert.Equal((14, 8.0, true, true, ""), (accurate.Languages, accurate.MemoryGb, accurate.OnCard, accurate.Recommended, accurate.WhyNot));
        Assert.Equal(new("A processor", 8, 31.9, "NVIDIA", 12), engine.Pc);
    }

    [UnixFact]
    public async Task WhatIsOnTheDiskAndWhatCanGo()
    {
        var engine = Engine("""
            case "$1" in
              inventory) echo '{"total_bytes": 30, "unused_bytes": 20, "items": [{"id": "draft:v2", "name": "Parakeet v2", "role": "Draft", "status": "Unused", "bytes": 20, "can_remove": true, "complete": true}]}' ;;
              remove) [ "$2" = busy ] && { echo "PermissionError: [WinError 32] The process cannot access the file" >&2; exit 1; }
                [ "$2" = used ] && { echo "Parakeet v2 is in use" >&2; exit 1; }
                echo '{}' ;;
              prune) echo '{}' ;;
            esac
            """);
        var inventory = await engine.InventoryAsync();
        Assert.Equal((30, 20, null), (inventory.TotalBytes, inventory.UnusedBytes, inventory.Problem));
        Assert.Equal([new StoredModel("draft:v2", "Parakeet v2", "Draft", "Unused", 20, true, true)], inventory.Items);
        Assert.Null(await engine.RemoveModelAsync("draft:v2"));
        Assert.StartsWith("A file of it is in use.", await engine.RemoveModelAsync("busy"));
        Assert.Equal("Parakeet v2 is in use.", await engine.RemoveModelAsync("used"));
        Assert.Null(await engine.RemoveUnusedAsync());
    }

    [UnixFact]
    public async Task NothingIsRemovedWhileADownloadRunsAndNamingWaitsForIt()
    {
        Folders.Put(Path.Combine(_f.Paths.Engine, "models.json"), """{"windows": {"text": [{"id": "q", "disk_mb": 350}]}}""");
        var engine = Engine("""
            case "$*" in
              *--only-namer*) echo "$*" > namer
                echo '{"what": "q", "done": 1, "total": 4}'; while [ ! -e done ]; do sleep 0.02; done ;;
              *--draft*) echo '{"what": "m", "done": 1, "total": 2}'; while [ ! -e go ]; do sleep 0.02; done ;;
              prune*) touch pruned ;;
              *) exit 1 ;;
            esac
            """);
        Assert.Equal(350_000_000, engine.NamerBytes);
        var download = engine.DownloadAsync();
        await Until(() => engine.Download.What == "m");
        Assert.Equal("Wait until the download has finished.", await engine.RemoveUnusedAsync());
        var namer = engine.DownloadNamerAsync();
        await Task.Delay(100);
        Assert.False(Has("namer"));
        Folders.Put(Path.Combine(_f.Paths.Support, "go"));
        await download;
        await Until(() => engine.Download is { What: "Lecture naming", Progress: 0.25 });
        Folders.Put(Path.Combine(_f.Paths.Support, "done"));
        Assert.Null(await namer);
        Assert.Equal("download --namer --only-namer --progress\n", File.ReadAllText(Path.Combine(_f.Paths.Support, "namer")));
        Assert.Equal(new(false, null, 1, null), engine.Download);
        Assert.False(Has("pruned"));
    }

    [UnixFact]
    public void WithoutAnEntryThereIsNoNamingModel() => Assert.Equal(0, Engine().NamerBytes);

    [UnixFact]
    public void WhenTheAccuratePassLastRanAndWhatAPassDoes()
    {
        var engine = Engine();
        Assert.Null(engine.AccurateRan);
        var caches = _f.Paths.Caches();
        var ran = Folders.Put(Path.Combine(caches, "meeting-transcriber-nightly.ran"));
        Assert.Equal(File.GetLastWriteTime(ran), engine.AccurateRan);

        Folders.Put(Path.Combine(caches, "meeting-transcriber.job"),
            """{"kind": "draft", "name": "a.m4a", "started": 1800000000, "stage": "labeling", "stages": ["preparing", "labeling"]}""");
        using var gate = new FileStream(Path.Combine(caches, "meeting-transcriber.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        if (OperatingSystem.IsWindows()) return;   // locks differ there, and EngineTests covers them
        engine.Poll();
        var job = engine.Jobs.Single();
        Assert.Equal(["Preparing audio", "Labeling speakers"], job.Steps);
        Assert.Equal((1, DateTimeOffset.FromUnixTimeSeconds(1800000000).LocalDateTime), (job.Step, job.Since!.Value));
    }
}
