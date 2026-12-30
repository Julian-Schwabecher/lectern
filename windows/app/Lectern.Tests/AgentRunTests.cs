using Lectern.Core;
using Xunit;

/// <summary>A shell script stands in for python.exe, so this runs where there is a shell.</summary>
public sealed class UnixFactAttribute : FactAttribute
{
    public UnixFactAttribute()
    {
        if (OperatingSystem.IsWindows()) Skip = "a shell script stands in for Python";
    }
}

public static class Script
{
    public static string Put(string path, string body)
    {
        Folders.Put(path, "#!/bin/sh\n" + body);
        if (!OperatingSystem.IsWindows())
            File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        return path;
    }
}

public sealed class FakeChildren : IChildProcesses
{
    public int Adopted;
    public void Adopt(System.Diagnostics.Process child) => Interlocked.Increment(ref Adopted);
}

public sealed class AgentRunTests : IDisposable
{
    readonly Folders _f = new();
    readonly FakeChildren _children = new();
    public void Dispose() => _f.Dispose();

    string Log => File.Exists(_f.Paths.LogFile()) ? File.ReadAllText(_f.Paths.LogFile()) : "";

    [Fact]
    public void WithoutTheRuntimeItSaysSoOnceADay()
    {
        var was = Lectern.Core.Log.File;
        Lectern.Core.Log.File = _f.Paths.LogFile();
        try
        {
            Assert.Equal(0, AgentRun.Run("draft", _f.Paths, _children));
            Assert.Equal(0, AgentRun.Run("draft", _f.Paths, _children));
            Assert.Single(Log.Split('\n', StringSplitOptions.RemoveEmptyEntries));
            Assert.Equal(0, _children.Adopted);
        }
        finally { Lectern.Core.Log.File = was; }
    }

    [UnixFact]
    public void RunsTheEngineWithTheAgentsSettings()
    {
        Script.Put(_f.Paths.Python(), """
            echo "args $*"
            echo "cwd $(pwd)"
            echo "$CLASSIFIER $NOTES $ACCURATE_HOST $LECTERN_AGENT $PYTHONUTF8 $PYTHONUNBUFFERED"
            echo "$LECTERN_SUPPORT|$MEETINGS_DIR|$FFMPEG"
            echo "key=${ANTHROPIC_API_KEY:-none}"
            echo "path ${PATH%%:*}"
            echo "umlaut ü" >&2
            exit 3
            """);
        Folders.Put(_f.Paths.Script());
        AgentFiles.Write(_f.Paths, new() { ClaudeSorts = true });
        Folders.Put(AgentFiles.Nightly(_f.Paths), """{"EnvironmentVariables": {"ACCURATE_HOST": "me@gpu-box", "CLASSIFIER": "haiku"}}""");
        Environment.SetEnvironmentVariable("ANTHROPIC_API_KEY", "not-a-key");
        try
        {
            Assert.Equal(3, AgentRun.Run("nightly", _f.Paths, _children));
        }
        finally { Environment.SetEnvironmentVariable("ANTHROPIC_API_KEY", null); }

        Assert.Equal(1, _children.Adopted);
        var lines = Log.Split('\n');
        Assert.Contains($"args {_f.Paths.Script()} --nightly", lines);
        Assert.Contains($"cwd {_f.Paths.Engine}", lines);
        Assert.Contains("haiku 0 me@gpu-box nightly 1 1", lines);
        Assert.Contains($"{_f.Paths.Support}|{_f.Paths.Meetings}|{_f.Paths.Tool("ffmpeg")}", lines);
        Assert.Contains("key=none", lines);
        Assert.Contains($"path {Path.Combine(_f.Paths.Runtime(), "bin")}", lines);
        Assert.Contains("umlaut ü", lines);
    }

    [UnixFact]
    public void CancelledItEndsTheEngineAndWhatItStarted()
    {
        var started = Path.Combine(_f.Paths.Support, "started");
        Script.Put(_f.Paths.Python(), $"echo > \"{started}\"\nsleep 30\necho went on\n");
        Folders.Put(_f.Paths.Script());
        using var stop = new CancellationTokenSource();

        stop.Cancel();
        Assert.Equal(0, AgentRun.Run("draft", _f.Paths, _children, stop.Token));
        Assert.False(File.Exists(started));

        using var later = new CancellationTokenSource();
        var run = Task.Run(() => AgentRun.Run("draft", _f.Paths, _children, later.Token));
        Assert.True(SpinWait.SpinUntil(() => File.Exists(started), 10_000));
        later.Cancel();
        // The sleep holds the output open, so this also shows that it is gone.
        Assert.True(run.Wait(10_000));
        Assert.NotEqual(0, run.Result);
        Assert.DoesNotContain("went on", Log);
    }

    [UnixFact]
    public void AFileThatCannotBeReadSaysNoToClaude()
    {
        Script.Put(_f.Paths.Python(), "echo \"$CLASSIFIER $NOTES\"\n");
        Folders.Put(_f.Paths.Script());
        Folders.Put(AgentFiles.Draft(_f.Paths), "{ \"CLASSIFIER\": \"haiku\"");
        Environment.SetEnvironmentVariable("NOTES", "1");
        try { Assert.Equal(0, AgentRun.Run("draft", _f.Paths, _children)); }
        finally { Environment.SetEnvironmentVariable("NOTES", null); }
        Assert.Contains("rules 0", Log);
    }
}
