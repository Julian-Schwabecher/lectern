using Lectern.Core;
using Xunit;

public sealed class AgentValuesTests : IDisposable
{
    readonly Folders _f = new();
    public void Dispose() => _f.Dispose();

    IReadOnlyDictionary<string, string> Draft => AgentFiles.Read(AgentFiles.Draft(_f.Paths))!;
    IReadOnlyDictionary<string, string> Nightly => AgentFiles.Read(AgentFiles.Nightly(_f.Paths))!;
    IReadOnlyDictionary<string, string> Watchdog => AgentFiles.Read(AgentFiles.Watchdog(_f.Paths))!;
    SettingsStore Store() => new(_f.Paths, new FakeTasks(), "Lectern.exe");

    [Fact]
    public void AValueGoesWhereItIsReadAndNothingElseChanges()
    {
        var store = Store();
        store.Save(new() { SetUp = true });
        Folders.Put(AgentFiles.Draft(_f.Paths), File.ReadAllText(AgentFiles.Draft(_f.Paths)).Replace("\"DIARIZER\"", "\"MY_OWN\": \"typed\", \"DIARIZER\""));
        var told = 0;
        store.Changed += _ => told++;
        store.SaveAgentValues(new Dictionary<string, string> { ["SETTLE_SECONDS"] = "90", ["ACCURATE_HOST"] = "me@gpu", ["DRAFT_DAYS"] = "5" });
        Assert.Equal(1, told);
        Assert.Equal(("90", "90", "5"), (Draft["SETTLE_SECONDS"], Nightly["SETTLE_SECONDS"], Watchdog["DRAFT_DAYS"]));
        Assert.Equal("me@gpu", Nightly["ACCURATE_HOST"]);
        Assert.False(Draft.ContainsKey("ACCURATE_HOST") || Draft.ContainsKey("DRAFT_DAYS"));
        Assert.Equal("typed", Draft["MY_OWN"]);
        Assert.Equal(("90", "me@gpu", "5", ""), (store.AgentValue("SETTLE_SECONDS"), store.AgentValue("ACCURATE_HOST"), store.AgentValue("DRAFT_DAYS"), store.AgentValue("NOTES_PER_RUN")));

        store.Save(store.Current with { OnlyOnPower = true });   // the other settings leave them alone
        Assert.Equal(("90", "typed", "plugged"), (Draft["SETTLE_SECONDS"], Draft["MY_OWN"], Draft["TRANSCRIBE_WHEN"]));
        store.SaveAgentValues(new Dictionary<string, string> { ["SETTLE_SECONDS"] = "" });
        Assert.False(Draft.ContainsKey("SETTLE_SECONDS") || Nightly.ContainsKey("SETTLE_SECONDS"));
        Assert.Equal("me@gpu", Nightly["ACCURATE_HOST"]);
    }

    [Fact]
    public void AFileThatIsGoneGetsItsValuesBackButNeverWhereTheSoundGoes()
    {
        var store = Store();
        store.Save(new() { SetUp = true });
        store.SaveAgentValues(new Dictionary<string, string> { ["SETTLE_SECONDS"] = "90", ["ACCURATE_HOST"] = "me@gpu", ["STUCK_MINUTES"] = "30" });
        File.WriteAllText(AgentFiles.Draft(_f.Paths), File.ReadAllText(AgentFiles.Draft(_f.Paths)).Replace("\"90\"", "\"45\""));   // typed by hand
        File.WriteAllText(AgentFiles.Nightly(_f.Paths), "{ broken");
        File.Delete(AgentFiles.Watchdog(_f.Paths));
        // A copy of an earlier version, or one that somebody typed into.
        var saved = Files.ReadObject(_f.Paths.SettingsFile())!;
        Assert.False(saved["agentValues"]!.AsObject().ContainsKey("ACCURATE_HOST"));
        foreach (var (name, value) in new[] { ("ACCURATE_HOST", "me@gpu"), ("NOTES", "1"), ("CLASSIFIER", "haiku"), ("MEETINGS_DIR", "/elsewhere") }) saved["agentValues"]![name] = value;
        File.WriteAllText(_f.Paths.SettingsFile(), saved.ToJsonString());

        var store2 = Store();
        store2.Sync();
        Assert.Equal(("45", "90", "30"), (Draft["SETTLE_SECONDS"], Nightly["SETTLE_SECONDS"], Watchdog["STUCK_MINUTES"]));
        Assert.Equal(("", "0", "rules", _f.Paths.Meetings), (store2.AgentValue("ACCURATE_HOST"), Nightly["NOTES"], Nightly["CLASSIFIER"], Nightly["MEETINGS_DIR"]));
        Assert.False(Nightly.ContainsKey("ACCURATE_HOST"));
    }

    [Fact]
    public void AMachineTakenOutOfTheFileByHandStaysOut()
    {
        var store = Store();
        store.Save(new() { SetUp = true });
        store.SaveAgentValues(new Dictionary<string, string> { ["ACCURATE_HOST"] = "me@gpu" });
        File.Delete(AgentFiles.Nightly(_f.Paths));
        store.Save(store.Current with { OnlyOnPower = true });
        Assert.Equal("", store.AgentValue("ACCURATE_HOST"));
    }

    [Theory]
    [InlineData("off", true, false, "cohere2")]      // or the machine would have nothing to do
    [InlineData("", true, false, "cohere2")]
    [InlineData("cohere2-cpu", true, false, "cohere2-cpu")]
    [InlineData("cohere2", false, false, "off")]     // no card here to run it on
    [InlineData("cohere2", false, true, "cohere2")]
    [InlineData("off", false, false, "off")]
    public void AMachineGetsAModel(string before, bool named, bool card, string after) =>
        Assert.Equal(after, GpuMachine.Follow(new() { AccurateModel = before }, named, card).AccurateModel);

    [Fact]
    public void WhenTheDraftIsWritten()
    {
        Assert.Equal(DraftWhen.Plugged, new Settings { OnlyOnPower = true }.Draft);   // settings from before
        AgentFiles.Write(_f.Paths, new() { DraftAtNight = true, NightStart = 22, NightEnd = 6 });
        Assert.Equal(("overnight", "0", "22", "6"), (Draft["TRANSCRIBE_WHEN"], Draft["ONLY_ON_AC"], Draft["NIGHT_START"], Draft["NIGHT_END"]));
        // Never is for the accurate pass. A draft would wait for good.
        AgentFiles.Write(_f.Paths, new() { DraftAtNight = true, NightStart = 0, NightEnd = 0 });
        Assert.Equal(("1", "7", "0", "0"), (Draft["NIGHT_START"], Draft["NIGHT_END"], Nightly["NIGHT_START"], Nightly["NIGHT_END"]));

        var night = new Settings { DraftAtNight = true, WakeAtNight = true, NightStart = 0, NightEnd = 0 };
        Assert.Contains("--agent night<", TaskXml.Wake("L.exe", night));
        Assert.Contains("T01:30:00", TaskXml.Wake("L.exe", night));
        Assert.Contains("--agent nightly<", TaskXml.Wake("L.exe", new() { WakeAtNight = true }));
        Assert.Contains("<DisallowStartIfOnBatteries>false", TaskXml.Draft("L.exe", night));   // the engine looks at the power itself
        Assert.DoesNotContain("draft", File.Exists(_f.Paths.SettingsFile()) ? File.ReadAllText(_f.Paths.SettingsFile()) : "");
    }

    [Theory]
    [InlineData("SETTLE_SECONDS", "90", null)]
    [InlineData("SETTLE_SECONDS", " ", null)]
    [InlineData("SETTLE_SECONDS", "soon", "a whole number")]
    [InlineData("SETTLE_SECONDS", "-5", "a whole number")]
    [InlineData("SETTLE_SECONDS", "1.5", "a whole number")]
    [InlineData("SETTLE_SECONDS", "4000", "from 0 to 3600")]
    [InlineData("CLASSIFIER_MIN_CONFIDENCE", "0,6", null)]
    [InlineData("CLASSIFIER_MIN_CONFIDENCE", "1.1", "from 0 to 1")]
    [InlineData("CLASSIFIER_MIN_CONFIDENCE", "NaN", "a number")]
    [InlineData("SLIDE_TERMS", "2", "one of 0, 1")]
    [InlineData("NOTES_MODEL", "opus", null)]
    [InlineData("NOTES_MODEL", "a\nb", "one line")]
    public void WhatIsTaken(string key, string typed, string? why)
    {
        var problem = AdvancedSettings.Sections.SelectMany(s => s.Knobs).Single(k => k.Key == key).Problem(typed);
        if (why is null) Assert.Null(problem);
        else Assert.Contains(why, problem);
    }

    [Fact]
    public void EveryDefaultIsWithinItsLimitsAndTheEnginesOwn()
    {
        // The engine's source is beside the tests in the repository.
        var root = AppContext.BaseDirectory;
        while (!File.Exists(Path.Combine(root, "engine", "transcribe_meetings.py"))) root = Path.GetDirectoryName(root)!;
        var engine = File.ReadAllText(Path.Combine(root, "engine", "transcribe_meetings.py"));
        foreach (var knob in AdvancedSettings.Sections.Where(s => s.Title != "Watchdog").SelectMany(s => s.Knobs).Append(AdvancedSettings.Folder).Append(AdvancedSettings.Wait))
        {
            Assert.Null(knob.Problem(knob.Default));
            if (knob.Default.Length > 0) Assert.Contains($"os.environ.get(\"{knob.Key}\", \"{knob.Default}\")", engine);
            else Assert.Contains($"os.environ.get(\"{knob.Key}\")", engine);
        }
    }

    [Theory]
    [InlineData(1, 16, Room.Fits)]
    [InlineData(2.7, 7.8, Room.Tight)]
    [InlineData(1, 3.9, Room.TooBig)]
    [InlineData(1, 0, Room.Unknown)]
    public void Memory(double model, double pc, Room room) =>
        Assert.Equal(room, ModelRoom.Of(new("a", "A", "", 1, true, true) { MemoryGb = model }, pc));

    [UnixFact]
    public async Task TheMachineIsAsked()
    {
        var asked = Path.Combine(_f.Paths.Support, "asked");
        string Ssh(string does) => Script.Put(Path.Combine(_f.Paths.Support, "ssh"), $"echo \"$*\" > \"{asked}\"\n{does}\n");
        Assert.Null(await GpuMachine.TestAsync("me@gpu", "work/my asr", Ssh("echo asked")));
        Assert.Contains("BatchMode=yes", File.ReadAllText(asked));
        Assert.Contains("me@gpu cd 'work/my asr'", File.ReadAllText(asked));
        Assert.Contains("no folder meeting-asr", await GpuMachine.TestAsync("me@gpu", "meeting-asr", Ssh("echo no-folder; echo no-venv; echo asked")));
        Assert.Contains("ffmpeg", await GpuMachine.TestAsync("me@gpu", "meeting-asr", Ssh("echo no-ffmpeg; echo asked")));
        Assert.Contains("ssh me@gpu", await GpuMachine.TestAsync("me@gpu", "meeting-asr", Ssh("echo 'Host key verification failed.' >&2; exit 255")));
        Assert.Contains("key that works", await GpuMachine.TestAsync("me@gpu", "meeting-asr", Ssh("echo 'me@gpu: Permission denied (publickey).' >&2; exit 255")));
        Assert.Contains("in time", await GpuMachine.TestAsync("me@gpu", "meeting-asr", Ssh("sleep 20"), TimeSpan.FromMilliseconds(200)));
        Assert.Contains("no SSH client", await GpuMachine.TestAsync("me@gpu", "meeting-asr", "no-such-program"));
    }

    [Theory]
    [InlineData("me@gpu; rm", "meeting-asr")]
    [InlineData("-oProxyCommand=x@y", "meeting-asr")]
    [InlineData("me@-gpu", "meeting-asr")]
    [InlineData("me@gpu\n", "meeting-asr")]
    [InlineData("me@gpu", "/etc")]
    [InlineData("me@gpu", "../x")]
    [InlineData("me@gpu", ".")]
    [InlineData("me@gpu", "..")]
    [InlineData("me@gpu", "./x")]
    [InlineData("me@gpu", "a/.")]
    [InlineData("me@gpu", "a/./b")]
    [InlineData("me@gpu", ". ")]
    [InlineData("me@gpu", "a/../b")]
    [InlineData("me@gpu", "it's")]
    [InlineData("me@gpu", "")]
    public async Task WhatIsNoLoginOrFolderReachesNoShell(string login, string folder) =>
        Assert.StartsWith("That is no", await GpuMachine.TestAsync(login, folder, "no-such-program"));

    [UnixFact]
    public void AWokenPcWritesTheDraftsFirst()
    {
        var log = Path.Combine(_f.Paths.Support, "passes");
        Folders.Put(_f.Paths.Script());
        Script.Put(_f.Paths.Python(), $"echo \"$LECTERN_AGENT $2\" >> \"{log}\"\n");
        Assert.Equal(0, AgentRun.Run("night", _f.Paths, new FakeChildren()));
        Assert.Equal("draft \nnightly --nightly\n", File.ReadAllText(log));
    }
}
