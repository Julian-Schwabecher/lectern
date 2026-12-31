using Lectern.Core;
using Xunit;

public sealed class WatchdogTests : IDisposable
{
    readonly Folders _f = new();
    readonly Tasks _tasks = new();
    readonly List<IDisposable> _open = [];
    Settings _settings = new() { SetUp = true, NightStart = 1, NightEnd = 7 };
    DateTimeOffset _now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
    DateTimeOffset _awake = DateTimeOffset.FromUnixTimeSeconds(1_700_000_000);
    bool _battery;

    public WatchdogTests()
    {
        Folders.Put(_f.Paths.Python());
        Folders.Put(_f.Paths.Script());
    }

    public void Dispose()
    {
        foreach (var open in _open) open.Dispose();
        _f.Dispose();
    }

    sealed class Tasks : IScheduledTasks
    {
        public readonly Dictionary<string, bool?> Are = [];
        public int Asked;
        public void Register(string name, string xml) { }
        public void Remove(string name) { }
        public bool? Works(string name) { Asked++; return Are.GetValueOrDefault(name, true); }
    }

    Watchdog Dog() => new(_f.Paths, () => _settings, _tasks, () => _now, () => _awake, () => _battery);

    long Ago(double minutes) => _now.ToUnixTimeSeconds() - (long)(minutes * 60);
    static string Date(long seconds) => DateTimeOffset.FromUnixTimeSeconds(seconds).ToLocalTime().ToString("MMM dd HH:mm", System.Globalization.CultureInfo.InvariantCulture);

    string Cache(string name, string text, double minutesAgo = 0)
    {
        var file = Folders.Put(Path.Combine(_f.Paths.Caches(), name), text);
        File.SetLastWriteTimeUtc(file, DateTimeOffset.FromUnixTimeSeconds(Ago(minutesAgo)).UtcDateTime);
        return file;
    }

    void Status(string lines, double minutesAgo = 0) => Cache("meeting-transcriber.status", "# x\n" + lines, minutesAgo);

    void Hold(string name)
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
    }

    IReadOnlyList<string> Look()
    {
        var dog = Dog();
        dog.Look();
        return dog.Problems;
    }

    [Fact]
    public void NothingWrong()
    {
        Status("draft " + Ago(10) + " 3000 a.json\n");
        Assert.Empty(Look());
    }

    [Fact]
    public void NothingBeforeTheSetup()
    {
        _settings = _settings with { SetUp = false };
        _tasks.Are["Draft"] = false;
        var dog = Dog();
        Assert.Empty(dog.Check());
        Assert.Empty(dog.Check());
        Assert.Empty(dog.Problems);
    }

    [Fact]
    public void AnEngineThatIsNotInstalledIsSaidOnce()
    {
        File.Delete(_f.Paths.Python());
        _tasks.Are["Draft"] = false;
        var dog = Dog();
        Assert.Empty(dog.Check());
        Assert.Contains("not installed", Assert.Single(dog.Check()));
        _now = _now.AddDays(3);
        Assert.Empty(dog.Check());
        Assert.Single(dog.Problems);
    }

    [Fact]
    public void TasksThatAreMissingOrFailed()
    {
        _tasks.Are["Draft"] = false;
        _tasks.Are["Nightly"] = false;
        var found = Look();
        Assert.Equal(2, found.Count);
        Assert.Contains("Quit Lectern", found[0]);
        Assert.DoesNotContain("Quit Lectern", found[1]);

        _tasks.Are.Clear();
        _tasks.Are["Draft"] = null;   // can't tell
        Cache("agent-draft.json", """{"started": 1, "ended": 2, "code": 1}""");
        Cache("agent-nightly.json", """{"started": 3, "ended": null, "code": null}""");
        Assert.Equal("The draft pass failed (exit 1). The log says why.", Assert.Single(Look()));
    }

    [Fact]
    public void TasksAreNotAskedAtEveryLook()
    {
        var dog = Dog();
        dog.Look();
        _now = _now.AddMinutes(1);
        dog.Look();
        Assert.Equal(2, _tasks.Asked);
        dog.Check();
        Assert.Equal(4, _tasks.Asked);
    }

    [Fact]
    public void AStaleStatusFile()
    {
        Status("", minutesAgo: 90);
        Assert.Equal($"The transcriber hasn't finished a run since {Date(Ago(90))}.", Assert.Single(Look()));
        _awake = _now.AddMinutes(-30);   // only just woken
        Assert.Empty(Look());
        _awake = _now.AddDays(-1);
        Hold("meeting-transcriber.lock");   // a pass at work
        Assert.Empty(Look());
    }

    [Fact]
    public void NotStaleWhileTheBatteryHoldsDraftsBack()
    {
        _settings = _settings with { OnlyOnPower = true };
        Status("", minutesAgo: 90);
        _battery = true;
        var dog = Dog();
        dog.Look();
        _battery = false;
        _now = _now.AddMinutes(30);
        dog.Look();
        Assert.Empty(dog.Problems);
        _now = _now.AddMinutes(45);
        dog.Look();
        Assert.Single(dog.Problems);
    }

    [Fact]
    public void AFirstRunThatIsStillToCome()
    {
        var agent = Folders.Put(AgentFiles.Draft(_f.Paths), "{}");
        File.SetLastWriteTimeUtc(agent, _now.AddMinutes(-10).UtcDateTime);
        Assert.Empty(Look());
        File.SetLastWriteTimeUtc(agent, _now.AddMinutes(-70).UtcDateTime);
        Assert.Equal("The transcriber has never finished a run.", Assert.Single(Look()));
    }

    [Fact]
    public void BlockedAndStuckWithCausesFirst()
    {
        Status($"blocked The disk is full.\ninbox {Ago(200)} a.m4a\ninbox {Ago(180)} Physics/b c.m4a\ninbox {Ago(5)} new.m4a\n");
        Assert.Equal(["The disk is full.", $"2 recordings have waited in the Inbox since {Date(Ago(200))}."], Look());
    }

    [Fact]
    public void OvernightGivesADayMore()
    {
        Status($"overnight\ninbox {Ago(200)} a.m4a\n");
        Assert.Empty(Look());
        Status($"overnight\ninbox {Ago(1600)} a.m4a\n");
        Assert.StartsWith("1 recording has waited", Assert.Single(Look()));
    }

    [Fact]
    public void ThresholdsFromTheFileAndDefaultsForWrongOnes()
    {
        var file = AgentFiles.Watchdog(_f.Paths);
        Folders.Put(file, """{"EnvironmentVariables": {"STUCK_MINUTES": "10", "DRAFT_DAYS": "soon"}}""");
        Status($"inbox {Ago(20)} a.m4a\ndraft {Ago(4 * 1440)} 3000 a.json\n");
        Assert.Equal(2, Look().Count);
        Folders.Put(file, "not json");
        Assert.Single(Look());
    }

    [Theory]
    [InlineData("", "awake between 1:00 and 7:00")]
    [InlineData("accurate on My client\n", "My client has not done the accurate pass")]
    [InlineData("accurate waits\n", "not on this PC yet")]
    public void OldDrafts(string line, string says)
    {
        Status($"{line}draft {Ago(4 * 1440)} 3000 Physics/a b.json\ndraft {Ago(4 * 1440)} 60 short.json\ndraft {Ago(1440)} 3000 new.json\n");
        var text = Assert.Single(Look());
        Assert.StartsWith("1 lecture is still a fast draft after 3 days: ", text);
        Assert.Contains(says, text);
    }

    [Fact]
    public void OldDraftsWithAGpuHostNoHoursOrThePassOff()
    {
        var draft = $"draft {Ago(4 * 1440)} 3000 a.json\n";
        _settings = _settings with { NightStart = 0, NightEnd = 0 };
        Status(draft);
        Assert.Contains("Run now", Assert.Single(Look()));
        Folders.Put(AgentFiles.Nightly(_f.Paths), """{"EnvironmentVariables": {"ACCURATE_HOST": "me@gpu-box"}}""");
        Status("accurate waits\n" + draft);
        Assert.Contains("me@gpu-box has not done", Assert.Single(Look()));
        Status("accurate off\n" + draft);
        Assert.Empty(Look());
    }

    [Fact]
    public void TwoChecksThenEveryRepeatHoursAndADayForDrafts()
    {
        var dog = Dog();
        var changes = 0;
        dog.Changed += () => changes++;
        void Write() => Status($"blocked No model.\ndraft {Ago(4 * 1440)} 3000 a.json\n");
        Write();
        Assert.Empty(dog.Check());
        Assert.Equal(2, dog.Problems.Count);
        _now = _now.AddMinutes(30);
        Write();
        Assert.Equal(2, dog.Check().Count);
        _now = _now.AddHours(5);
        Write();
        Assert.Empty(dog.Check());
        _now = _now.AddHours(2);
        Write();
        Assert.Equal("No model.", Assert.Single(Dog().Check()));   // what was said is kept in the file
        _now = _now.AddHours(20);
        Write();
        Assert.Equal(2, dog.Check().Count);

        var state = File.ReadAllLines(Path.Combine(_f.Paths.Caches(), "meeting-transcriber-watchdog.state"));
        Assert.All(state, line => Assert.Equal(3, line.Split('\t').Length));
        Assert.Contains(state, line => line.StartsWith("blocked\t1800000000\t"));

        Status("");
        Assert.Empty(dog.Check());
        Assert.Empty(dog.Problems);
        Write();
        Assert.Empty(dog.Check());   // it starts over
    }

    [Fact]
    public void ChangedOnlyWhenTheProblemsDiffer()
    {
        var dog = Dog();
        var changes = 0;
        dog.Changed += () => changes++;
        dog.Look();
        Status("blocked No model.\n");
        dog.Look();
        dog.Look();
        Assert.Equal(1, changes);
    }

    [Fact]
    public void AHungDraftPassIsCountedInChecksWhileAwake()
    {
        Hold("meeting-transcriber.lock");
        var dog = Dog();
        _awake = _now;
        Status("", minutesAgo: 1);
        var written = Ago(1);
        for (var i = 0; i < 5; i++) dog.Check();   // just woken: none of these count
        _awake = _now.AddDays(-1);
        for (var i = 0; i < 12; i++) dog.Check();
        Assert.Empty(dog.Problems);
        dog.Check();
        Assert.Equal($"The transcriber is stuck: it has done nothing since {Date(written)}. Restart this PC to end that run.", Assert.Single(dog.Problems));
        dog.Look();
        Assert.Single(dog.Problems);
        // It gets somewhere again.
        Cache("meeting-transcriber.job", "{}");
        dog.Check();
        Assert.Empty(dog.Problems);
    }

    [Fact]
    public void AHungAccuratePass()
    {
        Status("");
        Cache("meeting-transcriber-nightly.job", "{}", minutesAgo: 400);
        var dog = Dog();
        for (var i = 0; i < 14; i++) dog.Check();
        Assert.Empty(dog.Problems);   // a job file without the lock is a killed run's
        Hold("meeting-transcriber-nightly.lock");
        for (var i = 0; i < 13; i++) dog.Check();
        Assert.StartsWith("The accurate pass is stuck", Assert.Single(dog.Problems));
    }

    [Fact]
    public void AnAccuratePassBetweenTwoLecturesForADay()
    {
        Status("");
        Hold("meeting-transcriber-nightly.lock");
        Cache("agent-nightly.json", $$"""{"started": {{Ago(0)}}}""");   // another one found the lock taken
        Cache("meeting-transcriber-nightly.began", $"{Ago(25 * 60)}");
        Assert.Contains("more than a day", Assert.Single(Look()));
    }

    [Fact]
    public void ADraftPassIsStuckAlsoWhenOthersAreStarted()
    {
        Status("", minutesAgo: 400);
        Hold("meeting-transcriber.lock");
        Cache("meeting-transcriber.began", $"{Ago(400)}");
        var dog = Dog();
        for (var i = 0; i < 13; i++)
        {
            Cache("agent-draft.json", $$"""{"started": {{i}}, "ended": 1, "code": 0}""");   // the task starts one every 10 minutes
            dog.Check();
        }
        Assert.StartsWith("The transcriber is stuck", Assert.Single(dog.Problems));
        Cache("meeting-transcriber.began", $"{Ago(1)}");   // a new pass has its hours
        dog.Check();
        Assert.Empty(dog.Problems);
    }

    [UnixFact]
    public void ARunThatFindsAnotherAtWorkNotesNothing()
    {
        Script.Put(_f.Paths.Python(), "exit 0");
        const string before = """{"started": 1, "ended": 2, "code": 1}""";
        Cache("agent-draft.json", before);
        Hold("meeting-transcriber.lock");
        var log = Log.File;
        try { AgentRun.Run("draft", _f.Paths, new FakeChildren()); }
        finally { Log.File = log; }
        Assert.Equal(before, File.ReadAllText(Path.Combine(_f.Paths.Caches(), "agent-draft.json")));
    }

    [UnixFact]
    public void ARunIsNotedAndOneThatQuitEndedIsNoFailure()
    {
        Script.Put(_f.Paths.Python(), "exit 3");
        var note = Path.Combine(_f.Paths.Caches(), "agent-draft.json");
        var log = Log.File;
        try
        {
            Assert.Equal(3, AgentRun.Run("draft", _f.Paths, new FakeChildren()));
            var run = Files.ReadObject(note)!;
            Assert.Equal(3, (int)run["code"]!);
            Assert.True((long)run["ended"]! > 0);

            Script.Put(_f.Paths.Python(), "sleep 30");
            using var quit = new CancellationTokenSource(TimeSpan.FromMilliseconds(300));
            AgentRun.Run("draft", _f.Paths, new FakeChildren(), quit.Token);
            Assert.Equal(3, (int)Files.ReadObject(note)!["code"]!);   // still the run before
        }
        finally { Log.File = log; }
    }
}
