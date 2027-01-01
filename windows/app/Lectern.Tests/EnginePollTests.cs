using Lectern.Core;
using Xunit;

/// <summary>What is kept between two looks of the engine at its files must never be older than the files.</summary>
public sealed class EnginePollTests : IDisposable
{
    readonly Folders _f = new();
    readonly Engine _engine;

    public EnginePollTests() => _engine = new(_f.Paths, new SettingsStore(_f.Paths, new FakeTasks(), "Lectern.exe"), new FakeChildren(), "no-such-program");

    public void Dispose() { _engine.Dispose(); _f.Dispose(); }

    string Live(string word, int secondsAgo, bool complete = false)
    {
        var file = Folders.Put(Path.Combine(_f.Paths.Meetings, "live-draft.json"), $$"""{"complete": {{(complete ? "true" : "false")}}, "words": [{"text": "{{word}}"}]}""");
        File.SetLastWriteTimeUtc(file, DateTime.UtcNow.AddSeconds(-secondsAgo));
        _engine.Poll();
        return file;
    }

    [Fact]
    public void ANewStretchOfTheLiveDraftShowsUp()
    {
        Live("first", 60);
        _engine.Poll();
        Assert.Equal("first", _engine.LiveDraft);
        Live("other", 30);   // as long as the one before
        Assert.Equal("other", _engine.LiveDraft);
        Live("other", 20, complete: true);
        Assert.Null(_engine.LiveDraft);
        var file = Live("again", 10);
        Assert.Equal("again", _engine.LiveDraft);
        File.Delete(file);
        _engine.Poll();
        Assert.Null(_engine.LiveDraft);
    }

    [Fact]
    public void AFreshLiveDraftIsReadAgainEvenWithTheSameTime()
    {
        var file = Live("first", 0);
        Assert.Equal("first", _engine.LiveDraft);
        var at = File.GetLastWriteTimeUtc(file);
        File.WriteAllText(file, File.ReadAllText(file).Replace("first", "other"));
        File.SetLastWriteTimeUtc(file, at);
        _engine.Poll();
        Assert.Equal("other", _engine.LiveDraft);
    }

    [Fact]
    public void AnOldOneIsStillLeftOut()
    {
        var file = Live("first", 60);
        Assert.Equal("first", _engine.LiveDraft);
        File.SetLastWriteTimeUtc(file, DateTime.UtcNow.AddMinutes(-6));
        _engine.Poll();
        Assert.Null(_engine.LiveDraft);
    }

    string Cache(string name, string text) => Folders.Put(Path.Combine(_f.Paths.Caches(), name), text);

    FileStream Lock()
    {
        Directory.CreateDirectory(_f.Paths.Caches());
        var file = new FileStream(Path.Combine(_f.Paths.Caches(), "meeting-transcriber.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite,
            OperatingSystem.IsWindows() ? FileShare.ReadWrite | FileShare.Delete : FileShare.None);
        if (OperatingSystem.IsWindows()) file.Lock(0x4000_0000_0000_0000, 1);
        return file;
    }

    /// <summary>As the engine writes: under another name, then in one step to its own.</summary>
    void Put(string name, string text) => File.Move(Cache($".{name}.1", text), Path.Combine(_f.Paths.Caches(), name), overwrite: true);

    [Fact]
    public async Task WhatAPassWritesIsHeardBeforeTheNextLook()
    {
        // An engine whose timer has just looked, so that the next look is two seconds away.
        Directory.CreateDirectory(_f.Paths.Caches());
        using var pass = Lock();
        using var engine = new Engine(_f.Paths, new SettingsStore(_f.Paths, new FakeTasks(), "Lectern.exe"), new FakeChildren(), "no-such-program");
        var clock = System.Diagnostics.Stopwatch.StartNew();
        Put("meeting-transcriber.job", """{"kind": "draft", "name": "Limits.m4a", "stage": "transcribing"}""");
        while (engine.Jobs.Count == 0 && clock.ElapsedMilliseconds < 5000) await Task.Delay(10);
        Assert.Equal("Transcribing", engine.Jobs.Single().Detail);
        Assert.InRange(clock.ElapsedMilliseconds, 0, 1700);

        await Task.Delay(700);
        clock.Restart();
        File.Delete(Path.Combine(_f.Paths.Caches(), "meeting-transcriber.job"));
        while (engine.Jobs.Count > 0 && clock.ElapsedMilliseconds < 5000) await Task.Delay(10);
        Assert.Empty(engine.Jobs);
        Assert.InRange(clock.ElapsedMilliseconds, 0, 1700);
    }

    [Fact]
    public void AJobCountsOnlyWhileItsPassHasTheLock()
    {
        using (Lock())
        {
            _engine.Poll();
            Assert.Empty(_engine.Jobs);
            Cache("meeting-transcriber.job", """{"kind": "draft", "name": "Limits.m4a", "stage": "naming"}""");
            _engine.Poll();
            Assert.Equal(JobStage.Draft, _engine.Jobs.Single().Stage);
        }
        _engine.Poll();   // the pass was killed and left its file
        Assert.Empty(_engine.Jobs);
    }
}
