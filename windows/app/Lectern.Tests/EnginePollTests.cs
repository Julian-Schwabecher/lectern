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
}
