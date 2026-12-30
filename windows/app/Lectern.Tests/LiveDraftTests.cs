using System.Diagnostics;
using Lectern.Core;
using Xunit;

public class LiveDraftTests : IDisposable
{
    readonly Place _place = new();
    public void Dispose() => _place.Dispose();

    sealed class NoJob : IChildProcesses { public void Adopt(Process child) { } }

    /// <summary>A shell script as the engine: it waits for the stop file, writes the cache and ends with `code`.</summary>
    string Engine(int code)
    {
        var p = _place.Paths;
        Directory.CreateDirectory(Path.GetDirectoryName(p.Python())!);
        Directory.CreateDirectory(Path.Combine(p.Support, "runtime"));
        Directory.CreateDirectory(p.Engine);
        Directory.CreateDirectory(p.Inbox);
        Directory.CreateDirectory(p.Work());
        File.WriteAllText(p.Script(), "");
        var python = Path.Combine(p.Support, "runtime", "python", "python.exe");
        Directory.CreateDirectory(Path.GetDirectoryName(python)!);
        File.WriteAllText(python, $"#!/bin/sh\nwhile [ ! -e \"$7\" ]; do sleep 0.05; done\necho words > \"$5\"\nexit {code}\n");
        if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(python, (UnixFileMode)0b111_101_101);
        return Path.Combine(p.Work(), "meeting-1.wav");
    }

    [Theory]
    [InlineData(0, true)]
    [InlineData(3, false)]
    public void TheDraftFollowsTheRecordingIntoTheInbox(int code, bool there)
    {
        if (OperatingSystem.IsWindows()) return;   // a shell script is no program there
        var wav = Engine(code);
        var dest = Path.Combine(_place.Paths.Inbox, "2026-01-05 10.00 Physics.m4a");
        File.WriteAllText(dest, "");
        var live = new LiveDraft(_place.Paths, new NoJob());
        using var done = new ManualResetEventSlim();
        live.Start(wav, new() { Name = "Physics" });
        live.Ending(wav);
        Assert.True(live.Hand(wav, dest, done.Set));
        Assert.True(done.Wait(10_000));
        Assert.Equal(there, File.Exists(RecordingFiles.Beside(dest, ".draft.json")));
        Assert.False(File.Exists(RecordingFiles.Beside(dest, ".draft-pending")));
        Assert.Empty(_place.Work);
    }

    [Fact]
    public void WithoutAnEngineNothingIsWaitedFor()
    {
        var live = new LiveDraft(_place.Paths, new NoJob());
        live.Start("a.wav", new());
        Assert.False(live.Hand(Path.Combine(_place.Root, "a.wav"), "b.m4a", () => Assert.Fail("nobody waits")));
        live.Drop();
    }

    [Fact]
    public void TheEngineIsToldTheClassOnlyWhenThereIsOne()
    {
        var with = LiveDraft.Arguments(_place.Paths, "w.wav", new() { Name = "Physics" }).ToList();
        Assert.Equal("Physics", with[with.IndexOf("--class") + 1]);
        Assert.DoesNotContain("--class", LiveDraft.Arguments(_place.Paths, "w.wav", new()));
        Assert.DoesNotContain("--class", LiveDraft.Arguments(_place.Paths, "w.wav", new() { Name = "Fair", Event = "Fair" }));
    }
}
