using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

public class AppPartsTests : IDisposable
{
    readonly Place _place = new();
    public void Dispose() => _place.Dispose();

    // MARK: factory reset

    [Fact]
    public void AResetTakesTheChoicesAndNothingElse()
    {
        var p = _place.Paths;
        string[] goes = ["window.json", "naming.json", "cloud-keys.json", "classes.json", "google-classes.json", Path.Combine("agents", "meeting-transcriber.json"), "settings.json",
            Path.Combine("Caches", "meeting-transcriber-speakers", "0123abcd.json")];
        string[] stays = [Path.Combine("Recording", "meeting-1.wav"), Path.Combine("Models", "a.onnx"), Path.Combine("Softened", "a.m4a"), Path.Combine("Logs", "a.log"),
            Path.Combine("Caches", "meeting-transcriber-tries.json")];
        foreach (var name in goes.Concat(stays)) { var file = Path.Combine(p.Support, name); Directory.CreateDirectory(Path.GetDirectoryName(file)!); File.WriteAllText(file, "{}"); }
        Directory.CreateDirectory(p.Vocab);
        File.WriteAllText(Path.Combine(p.Vocab, "Calculus.txt"), "limit\n");

        Assert.False(FactoryReset.Run(p.Support));
        Assert.True(File.Exists(Path.Combine(p.Support, "naming.json")));

        var before = new Settings { MeetingsFolder = p.Meetings, SetUp = true, SoftenTyping = true, ClaudeNotes = true, AudioQuality = "high", DraftModel = "old", AccurateModel = "off" };
        var after = FactoryReset.After(before, [new("big", "", "", 0, false, false), new("small", "", "", 0, true, true)], [new("gpu", "", "", 0, false, false)]);
        FactoryReset.Order(p.Support, after);
        Assert.True(FactoryReset.Run(p.Support));
        Assert.All(goes.Where(g => g != "settings.json"), g => Assert.False(File.Exists(Path.Combine(p.Support, g)), g));
        Assert.All(stays, g => Assert.True(File.Exists(Path.Combine(p.Support, g)), g));
        Assert.True(File.Exists(Path.Combine(p.Vocab, "Calculus.txt")));
        var now = Files.ReadJson<Settings>(p.SettingsFile());
        Assert.Equal(new Settings { MeetingsFolder = p.Meetings, SetUp = true, DraftModel = "small" }, now);
        Assert.False(FactoryReset.Run(p.Support));   // once
    }

    [Fact]
    public void ABrokenOrderResetsNothing()
    {
        var p = _place.Paths;
        Directory.CreateDirectory(p.Support);
        File.WriteAllText(p.SettingsFile(), "{\"meetingsFolder\": \"D:/Lectures\"}");
        File.WriteAllText(Path.Combine(p.Support, "factory-reset.json"), "{ half");
        Assert.False(FactoryReset.Run(p.Support));
        Assert.Contains("D:/Lectures", File.ReadAllText(p.SettingsFile()));
    }

    /// <summary>A file that can't be deleted while `on`. Read-only does it on Windows, a folder without the right to write elsewhere.</summary>
    static void Hold(string file, bool on)
    {
        if (OperatingSystem.IsWindows()) File.SetAttributes(file, on ? FileAttributes.ReadOnly : FileAttributes.Normal);
        else File.SetUnixFileMode(Path.GetDirectoryName(file)!, UnixFileMode.UserRead | UnixFileMode.UserExecute | (on ? 0 : UnixFileMode.UserWrite));
    }

    [Fact]
    public void AFileThatStaysDoesNotMakeItResetAgain()
    {
        var p = _place.Paths;
        Directory.CreateDirectory(p.Agents());
        var held = Path.Combine(p.Agents(), "meeting-transcriber.json");
        var classes = Path.Combine(p.Support, "classes.json");
        File.WriteAllText(held, "{}");
        File.WriteAllText(classes, "[\"old\"]");
        FactoryReset.Order(p.Support, new Settings { MeetingsFolder = "D:/Old", SetUp = true });
        Hold(held, true);
        try
        {
            Assert.True(FactoryReset.Run(p.Support));
            Assert.False(File.Exists(classes));
            Assert.True(File.Exists(held));

            // The user goes on, and Lectern starts again, twice.
            File.WriteAllText(classes, "[\"new\"]");
            Files.WriteJson(p.SettingsFile(), new Settings { MeetingsFolder = "D:/New", SetUp = true });
            for (var i = 0; i < 2; i++)
            {
                Assert.False(FactoryReset.Run(p.Support));
                Assert.Equal("[\"new\"]", File.ReadAllText(classes));
                Assert.Equal("D:/New", Files.ReadJson<Settings>(p.SettingsFile())!.MeetingsFolder);
            }
        }
        finally { Hold(held, false); }

        FactoryReset.Run(p.Support);   // now it can go
        Assert.False(File.Exists(held));
        Assert.True(File.Exists(classes));
        Assert.False(File.Exists(Path.Combine(p.Support, "factory-reset.json")));
    }

    [Fact]
    public void ALeftoverThatWasMadeAnewStays()
    {
        var p = _place.Paths;
        Directory.CreateDirectory(p.Agents());
        var held = Path.Combine(p.Agents(), "meeting-transcriber.json");
        File.WriteAllText(held, "{}");
        FactoryReset.Order(p.Support, new Settings());
        Hold(held, true);
        try { FactoryReset.Run(p.Support); } finally { Hold(held, false); }
        File.WriteAllText(held, "{\"mine\": 1}");
        FactoryReset.Run(p.Support);
        Assert.Contains("mine", File.ReadAllText(held));
        Assert.False(File.Exists(Path.Combine(p.Support, "factory-reset.json")));
    }

    static void Command(string program, params string[] arguments)
    {
        using var run = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(program, arguments) { CreateNoWindow = true })!;
        run.WaitForExit();
        Assert.Equal(0, run.ExitCode);
    }

    /// <summary>A folder whose files can't be listed while `on`.</summary>
    static void Shut(string folder, bool on)
    {
        if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(folder, on ? UnixFileMode.None : UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        else if (on) Command("icacls", folder, "/deny", "*S-1-1-0:(RD)");   // everyone
        else Command("icacls", folder, "/remove:d", "*S-1-1-0");
    }

    [Fact]
    public void ASpeakersFolderThatCannotBeReadDoesNotStopTheReset()
    {
        var p = _place.Paths;
        var folder = Directory.CreateDirectory(Path.Combine(p.Support, "Caches", "meeting-transcriber-speakers")).FullName;
        File.WriteAllText(Path.Combine(folder, "0123abcd.json"), "[]");
        File.WriteAllText(Path.Combine(p.Support, "naming.json"), "{}");
        FactoryReset.Order(p.Support, new Settings { MeetingsFolder = "D:/Lectures", SetUp = true });
        Shut(folder, true);
        try
        {
            Assert.ThrowsAny<UnauthorizedAccessException>(() => Directory.GetFiles(folder));
            Assert.True(FactoryReset.Run(p.Support));
        }
        finally { Shut(folder, false); }
        Assert.False(File.Exists(Path.Combine(p.Support, "naming.json")));
        Assert.Equal("D:/Lectures", Files.ReadJson<Settings>(p.SettingsFile())!.MeetingsFolder);
        Assert.False(File.Exists(Path.Combine(p.Support, "factory-reset.json")));
    }

    [Theory]
    [InlineData(false)]   // the folder is a link from the start
    [InlineData(true)]    // it becomes one after a reset that could not delete its file
    public void WhatALinkedSpeakersFolderLeadsToStays(bool later)
    {
        var p = _place.Paths;
        var folder = Path.Combine(p.Support, "Caches", "meeting-transcriber-speakers");
        var elsewhere = Path.Combine(p.Support, "elsewhere");
        var (file, held) = (Path.Combine(elsewhere, "mine.json"), Path.Combine(folder, "mine.json"));
        Directory.CreateDirectory(Path.GetDirectoryName(folder)!);
        Directory.CreateDirectory(later ? folder : elsewhere);
        File.WriteAllText(later ? held : file, "[]");
        FactoryReset.Order(p.Support, new Settings());
        if (later)
        {
            Hold(held, true);
            try { FactoryReset.Run(p.Support); } finally { Hold(held, false); }
            Assert.True(File.Exists(Path.Combine(p.Support, "factory-reset.json")));
            Directory.Move(folder, elsewhere);
        }
        if (OperatingSystem.IsWindows()) Command("cmd", "/c", "mklink", "/J", folder, elsewhere);
        else Directory.CreateSymbolicLink(folder, elsewhere);
        Assert.Equal(!later, FactoryReset.Run(p.Support));
        Assert.True(File.Exists(file));
        Assert.True(Directory.Exists(folder));
        Assert.False(File.Exists(Path.Combine(p.Support, "factory-reset.json")));
    }

    // MARK: forms

    [Fact]
    public void FormsGetOnlyWhatTheyAskFor()
    {
        var odd = new FeedbackFacts("1.0+2 (3)", "11 & 3=4", "Puce é #1?/%20, 8 GB");
        Assert.Equal("https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem-windows.yml&version=1.0%2B2%20%283%29&windows=11%20%26%203%3D4&pc=Puce%20%C3%A9%20%231%3F%2F%2520%2C%208%20GB",
            FeedbackLinks.Problem(odd));
        Assert.Equal("https://github.com/Julian-Schwabecher/lectern/issues/new?template=idea.yml&version=1.0%2B2%20%283%29", FeedbackLinks.Idea(odd));
        Assert.EndsWith("?template=problem-windows.yml", FeedbackLinks.Problem(new()));
    }

    // MARK: the terminal

    [Fact]
    public void WhatWasTypedIsUnderstood()
    {
        static TerminalCommand P(params string[] a) => TerminalCommand.Parse(a);
        Assert.Equal(new(TerminalVerb.Record), P());
        Assert.Equal(new(TerminalVerb.Record, "Game night", "desk"), P("Game night", "--mic", "desk"));
        Assert.Equal(new(TerminalVerb.Start, "Calculus"), P("--start", "Calculus"));
        Assert.Equal(TerminalVerb.Help, P("--stop", "--help").Verb);
        foreach (var wrong in new string[][] { ["a", "b"], ["--mic"], ["--start", "--stop"], ["--stop", "a"], ["--what"], [new string('a', 101)] })
            Assert.Throws<ArgumentException>(() => P(wrong));
    }

    [Fact]
    public void AMicrophoneIsChosenByItsName()
    {
        AudioSource[] all = [new("1", "Desk mic", false), new("2", "Desk mic Pro", false), new("3", "Array", false)];
        Assert.Equal("1", TerminalCommand.Choose(all, "desk mic").Id);
        Assert.Equal("2", TerminalCommand.Choose(all, "pro").Id);
        Assert.Equal("3", TerminalCommand.Choose(all, "3").Id);
        Assert.Contains("2 microphones", Assert.Throws<ArgumentException>(() => TerminalCommand.Choose(all, "desk")).Message);
        Assert.Throws<ArgumentException>(() => TerminalCommand.Choose(all, "9"));
    }
}

public class RecorderAppTests : RecorderTestBase
{
    sealed class Keys(Func<double> now) : IKeyTimes
    {
        public List<double> Times = [];
        public bool On;
        public void Press() => Times.Add(now());
        public void Start() => On = true;
        public IReadOnlyList<double> Stop() { On = false; return Times; }
    }

    static bool Until(Func<bool> done) { for (var i = 0; i < 200 && !done(); i++) Thread.Sleep(50); return done(); }
    static double Now() => (double)TimeProvider.System.GetTimestamp() / TimeProvider.System.TimestampFrequency;

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task TypingIsSoftenedInACopyAndTheRecordingStays(bool on)
    {
        var keys = new Keys(Now);
        var softened = new SoftenedCopies(() => _place.Paths, _encoder);
        var recorder = new Recorder(_place.Paths, _devices, _power, _encoder, _timetable)
        { Keys = () => on ? keys : null, Softened = softened, BitRate = () => 160_000 };
        _made.Add(recorder);
        await recorder.StartAsync(new("Physics", null));
        Assert.Equal(on, keys.On);
        var random = new Random(1);
        // Quiet, with a click like a key's in the middle.
        for (var i = 0; i < 10; i++)
        {
            var sound = new short[Wav.Rate / 5];
            for (var n = 0; n < sound.Length; n++) sound[n] = (short)random.Next(-60, 60);
            if (i == 5) for (var n = 0; n < 700; n++) sound[4000 + n] = (short)(random.Next(-9000, 9000) * Math.Exp(-n / 180.0));
            _devices.Last.Hear(sound);
            if (i == 5) keys.Press();
        }
        var saved = (await recorder.StopAsync())!;
        Assert.False(keys.On);
        Assert.True(Until(() => softened.Working == 0));
        var capture = JsonNode.Parse(File.ReadAllText(RecordingFiles.Beside(saved, ".capture.json")))!;
        Assert.Equal(160_000, (int)capture["bitrate"]!);
        Assert.Equal(on, capture["softened"] is not null);
        Assert.Equal(on, Directory.Exists(softened.Folder));
        Assert.Empty(_place.Work);
        Assert.True(File.Exists(saved));
    }

    [Fact]
    public void ANameOfItsOwnIsNoClass()
    {
        var recorder = New();
        var terminal = new TerminalHost(recorder, name => name == "Physics");
        TerminalReply Ask(TerminalCommand c) => TerminalHost.Read<TerminalReply>(terminal.Answer(TerminalHost.Write(c)))!;
        Assert.Equal(["Desk", "Own"], Ask(new(TerminalVerb.List)).Microphones);
        Assert.Equal("Nothing is being recorded.", Ask(new(TerminalVerb.Stop)).Error);
        Assert.Contains("No microphone", Ask(new(TerminalVerb.Start, null, "nope")).Error);
        Ask(new(TerminalVerb.Start, "Game: night", "own"));
        Assert.True(Until(() => Ask(new(TerminalVerb.Status)).State == "Recording"));
        Assert.Equal("Own", _devices.Last.Name);
        _devices.Last.Say(1);
        Assert.Equal("Lectern is recording already.", Ask(new(TerminalVerb.Start)).Error);
        Ask(new(TerminalVerb.Stop));
        Assert.True(Until(() => Ask(new(TerminalVerb.Status)).Saved is not null));
        Assert.EndsWith("Game. night.m4a", Ask(new(TerminalVerb.Status)).Saved);
        Assert.Empty(_timetable.Lists);
        Assert.DoesNotContain(_place.Inbox, f => f.EndsWith(".slot.json"));

        Ask(new(TerminalVerb.Start, "Physics"));
        Assert.True(Until(() => Ask(new(TerminalVerb.Status)).State == "Recording"));
        _devices.Last.Say(1);
        Ask(new(TerminalVerb.Stop));
        Assert.True(Until(() => Ask(new(TerminalVerb.Status)).Saved is not null));
        Assert.Contains("class Physics ", _timetable.Lists);
        Assert.Contains("did not understand", TerminalHost.Read<TerminalReply>(terminal.Answer("{"))!.Error);
    }
}
