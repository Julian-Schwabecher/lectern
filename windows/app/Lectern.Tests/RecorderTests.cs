using System.Buffers.Binary;
using System.Diagnostics;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

/// <summary>A folder of its own, taken away at the end.</summary>
public sealed class Place : IDisposable
{
    public string Root { get; } = Directory.CreateTempSubdirectory("lectern-").FullName;
    public LecternPaths Paths => new(Path.Combine(Root, "support"), Path.Combine(Root, "Meetings"), Path.Combine(Root, "engine"));
    public string[] Inbox => Directory.Exists(Paths.Inbox) ? [.. Directory.EnumerateFiles(Paths.Inbox, "*", SearchOption.AllDirectories).Select(f => Path.GetRelativePath(Paths.Inbox, f).Replace('\\', '/')).Order()] : [];
    public string[] Work => Directory.Exists(Paths.Work()) ? Directory.GetFiles(Paths.Work()) : [];
    public void Dispose() { try { Directory.Delete(Root, true); } catch (IOException) { } }
}

sealed class FakeCapture(string name, bool canPause = false) : ICapture
{
    SoundHandler? _heard;
    Action<Exception?>? _ended;
    public string Name => name;
    public bool CanPause => canPause;
    public bool Refuses, Disposed;
    public void Start(SoundHandler heard, Action<Exception?> ended)
    {
        if (Refuses) throw new InvalidOperationException($"{name} is taken");
        (_heard, _ended) = (heard, ended);
    }
    /// <summary>Says `seconds` of a tone, or of silence.</summary>
    public void Say(double seconds, short loud = 8000) { var s = new short[(int)(seconds * Wav.Rate)]; Array.Fill(s, loud); _heard!(s); }
    public void Hear(short[] sound) => _heard!(sound);
    public void Unplug() => _ended!(new IOException("gone"));
    public void Dispose() => Disposed = true;
}

sealed class FakeDevices : ISoundDevices
{
    public List<Microphone> Mics = [new("desk", "Desk", "USB"), new("own", "Own", "HDAUDIO")];
    public List<FakeCapture> Opened = [];
    public HashSet<string> Refusing = [];
    public FakeCapture Last => Opened[^1];
    public IReadOnlyList<Microphone> Microphones() => [.. Mics];
    public IReadOnlyList<AudioSource> Apps() => [new("app:1:player", "Player", true)];
    public ICapture OpenMicrophone(string id)
    {
        var mic = Mics.FirstOrDefault(m => m.Id == id) ?? throw new IOException("not there");
        Opened.Add(new(mic.Name) { Refuses = Refusing.Contains(id) });
        return Last;
    }
    public ICapture OpenApp(string id) { Opened.Add(new("Player", canPause: true)); return Last; }
}

sealed class FakePower : IPower
{
    public int Awake;
    public event Action<PowerChange>? Changed;
    public void Now(PowerChange change) => Changed?.Invoke(change);
    sealed class Hold(FakePower p) : IDisposable { public void Dispose() => p.Awake--; }
    public IDisposable KeepAwake(string why) { Awake++; return new Hold(this); }
}

/// <summary>An m4a that is only its header, with the right length.</summary>
sealed class FakeEncoder : ISoundEncoder
{
    public bool Works = true;
    public double Cut;
    public ManualResetEventSlim Go = new(true);
    public bool ToM4a(string wav, string m4a, CancellationToken stop)
    {
        try { Go.Wait(stop); } catch (OperationCanceledException) { return false; }
        if (!Works) { File.WriteAllText(m4a, "half"); return false; }
        File.WriteAllBytes(m4a, Mp4(Wav.Seconds(wav) - Cut));
        return true;
    }
    public static byte[] Mp4(double seconds)
    {
        var b = new byte[16 + 8 + 108];
        BinaryPrimitives.WriteInt32BigEndian(b, 16); "ftypM4A "u8.CopyTo(b.AsSpan(4));
        BinaryPrimitives.WriteInt32BigEndian(b.AsSpan(16), 116); "moov"u8.CopyTo(b.AsSpan(20));
        BinaryPrimitives.WriteInt32BigEndian(b.AsSpan(24), 108); "mvhd"u8.CopyTo(b.AsSpan(28));
        BinaryPrimitives.WriteInt32BigEndian(b.AsSpan(32 + 12), 1000);
        BinaryPrimitives.WriteInt32BigEndian(b.AsSpan(32 + 16), (int)(seconds * 1000));
        return b;
    }
}

sealed class FakeTimetable : ITimetable
{
    public ClassSlot? On;
    public bool Elsewhere;
    public List<string> Lists = [];
    public ClassSlot? OnNow(DateTime now) => On;
    public ClassSlot? ForRecording(string name, DateTime now) => On?.ClassName == name ? On : null;
    public bool LinesUp(DateTime start, ClassSlot slot) => true;
    public bool IsEvent(string name) => name == "Career fair";
    public void EnsureEvent(string name) => Lists.Add("event " + name);
    public bool EnsureClass(string name, string? course) { Lists.Add($"class {name} {course}"); return Elsewhere; }
    public void RecordingIs(DateTime? startedAt, string? name, ClassSlot? slot) { }
}

// xunit runs classes side by side: the tests that have to wait are in classes of their own.
public abstract class RecorderTestBase : IDisposable
{
    private protected readonly Place _place = new();
    private protected readonly FakeDevices _devices = new();
    private protected readonly FakePower _power = new();
    private protected readonly FakeEncoder _encoder = new();
    private protected readonly FakeTimetable _timetable = new();
    private protected readonly List<Recorder> _made = [];

    private protected Recorder New()
    {
        var r = new Recorder(_place.Paths, _devices, _power, _encoder, _timetable);
        _made.Add(r);
        return r;
    }

    public void Dispose() { _encoder.Go.Set(); foreach (var r in _made) r.Dispose(); _place.Dispose(); }

    private protected static async Task Until(Func<bool> done, string what)
    {
        for (var i = 0; i < 200; i++) { if (done()) return; await Task.Delay(50); }
        Assert.Fail("never: " + what);
    }

    private protected JsonObject Json(string end) => Files.ReadObject(Path.Combine(_place.Paths.Inbox, _place.Inbox.Single(f => f.EndsWith(end))))!;
}

public class RecorderTests : RecorderTestBase
{
    [Fact]
    public async Task ARecordingLandsInTheInboxWithAllThatBelongsToIt()
    {
        var start = DateTime.Today.AddHours(10);
        _timetable.On = new(start, "MATH101", "lecture", "Hall 1130", "Calculus", start.AddHours(1));
        var r = New();
        await r.StartAsync(new(null, null));
        Assert.Equal(RecorderState.Recording, r.Status.State);
        Assert.Equal("Calculus", r.Status.Title);
        Assert.Equal(1, _power.Awake);
        _devices.Last.Say(2);
        r.Mark(MarkKind.DidntFollow);
        _devices.Last.Say(1);
        r.Mark(MarkKind.Deadline);
        var file = await r.StopAsync();

        Assert.NotNull(file);
        Assert.Matches(@"^\d{4}-\d\d-\d\d \d\d\.\d\d Calculus\.m4a$", Path.GetFileName(file));
        Assert.Equal(5, _place.Inbox.Length);   // the sound, .ready and three sidecars
        Assert.Contains(Path.GetFileName(file) + ".ready", _place.Inbox);
        Assert.Equal(3, RecordingFiles.Mp4Seconds(file!), 2);
        var marks = Json(".marks.json")["marks"]!.AsArray();
        Assert.Equal(["didn't follow", "deadline"], marks.Select(m => (string)m!["label"]!));
        Assert.Equal([2.0, 3.0], marks.Select(m => (double)m!["t"]!));
        Assert.Equal("MATH101", (string)Json(".slot.json")["course"]!);
        Assert.StartsWith($"{start:yyyy-MM-ddTHH:mm:ss}", (string)Json(".slot.json")["scheduled_start"]!);
        Assert.Null(Json(".slot.json")["filed"]);
        Assert.Equal("Desk", (string)Json(".capture.json")["input"]!["name"]!);
        Assert.Equal("mic", (string)Json(".capture.json")["mode"]!);
        Assert.Empty(_place.Work);
        Assert.Equal(0, _power.Awake);
        Assert.True(_devices.Last.Disposed);
        Assert.Equal(RecorderState.Idle, r.Status.State);
        Assert.Contains("class Calculus MATH101", _timetable.Lists);
    }

    [Fact]
    public async Task WithoutFfmpegTheSoundItselfIsSaved()
    {
        _encoder.Works = false;
        var r = New();
        await r.StartAsync(new(null, null));
        _devices.Last.Say(3);
        var file = await r.StopAsync();
        Assert.EndsWith(" Meeting.wav", file);
        Assert.Equal(3, Wav.Seconds(file!), 3);
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task AnM4aThatIsTooShortIsNotTrusted()
    {
        _encoder.Cut = 5;
        var r = New();
        await r.StartAsync(new(null, null));
        _devices.Last.Say(8);
        Assert.EndsWith(".wav", await r.StopAsync());
    }

    [Fact]
    public async Task AFileIsReadableWhileItIsWrittenAndAfterACrash()
    {
        var r = New();
        await r.StartAsync(new("Physics", null));
        _devices.Last.Say(4);
        r.Mark(MarkKind.Matters);
        var wav = _place.Work.Single(f => f.EndsWith(".wav"));
        await Until(() => Wav.Seconds(wav) >= 4, "the sound is on the disk");

        // What is on the disk now is what a killed process leaves behind, with a header from before the last piece.
        using var after = new Place();
        Directory.CreateDirectory(after.Paths.Work());
        foreach (var f in _place.Work)
        {
            using var from = new FileStream(f, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using var to = File.Create(Path.Combine(after.Paths.Work(), Path.GetFileName(f)));
            from.CopyTo(to);
        }
        var left = Directory.GetFiles(after.Paths.Work(), "*.wav").Single();
        using (var f = new FileStream(left, FileMode.Open)) { f.Write(Wav.Header(96_000)); f.Position = f.Length; f.WriteByte(1); }

        _encoder.Works = false;
        using var next = new Recorder(after.Paths, _devices, _power, _encoder, _timetable);
        await next.SaveLeftoversAsync();
        var saved = after.Inbox.Single(f => f.EndsWith(".wav"));
        Assert.EndsWith("Physics.wav", saved);
        Assert.Contains(after.Inbox, f => f.EndsWith(".marks.json"));
        Assert.Contains(after.Inbox, f => f.EndsWith(".capture.json"));
        Assert.Equal(4, FileCapture.Read(Path.Combine(after.Paths.Inbox, saved)).Length / (double)Wav.Rate, 3);   // the header is right again
        Assert.Empty(after.Work);
        Assert.Empty(next.Unsaved);
    }

    [Fact]
    public async Task WhatIsBeingRecordedIsNoLeftover()
    {
        var r = New();
        await r.StartAsync(new(null, null));
        _devices.Last.Say(1);
        await r.SaveLeftoversAsync();
        using var second = new Recorder(_place.Paths, _devices, _power, _encoder, _timetable);
        await second.SaveLeftoversAsync();
        Assert.Empty(_place.Inbox);
        Assert.Equal(RecorderState.Recording, r.Status.State);
        Assert.NotNull(await r.StopAsync());
    }

    [Fact]
    public async Task ARecordingSavedJustBeforeACrashIsNotSavedTwice()
    {
        var files = new RecordingFiles(_place.Paths, _encoder);
        var wav = files.NewRecording();
        using (var w = new SoundWriter(wav)) w.Add(new short[Wav.Rate * 5]);
        Directory.CreateDirectory(Path.Combine(_place.Paths.Processed, "Calculus"));
        var name = "2026-01-05 10.00 Calculus.m4a";
        File.WriteAllBytes(Path.Combine(_place.Paths.Processed, "Calculus", name), FakeEncoder.Mp4(5));
        RecordingFiles.WriteTicket(wav, new() { Name = "Calculus", StartedAt = DateTimeOffset.Now, SavedAs = Path.Combine(_place.Paths.Inbox, name) });
        await New().SaveLeftoversAsync();
        Assert.Empty(_place.Inbox);
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task AFailedSaveKeepsTheRecordingAndCanBeTriedAgain()
    {
        Directory.CreateDirectory(_place.Paths.Meetings);
        File.WriteAllText(_place.Paths.Inbox, "a file where the folder should be");
        var r = New();
        await r.StartAsync(new("Physics", null));
        _devices.Last.Say(2);
        Assert.Null(await r.StopAsync());
        Assert.Contains("Could not save", r.Status.Warning);
        var left = Assert.Single(r.Unsaved);
        Assert.NotNull(left.Problem);
        Assert.Equal(2, left.Seconds, 3);
        File.Delete(_place.Paths.Inbox);
        await r.SaveUnsavedAsync(left.Id);
        Assert.Empty(r.Unsaved);
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.m4a"));
    }

    [Fact]
    public async Task AnotherMeetingsFolderCountsForTheRecordingThatRuns()
    {
        var folder = _place.Paths.Meetings;
        using var r = new Recorder(_place.Paths, _devices, _power, _encoder, _timetable, where: () => _place.Paths with { Meetings = folder });
        await r.StartAsync(new("Physics", null));
        _devices.Last.Say(2);
        folder = Path.Combine(_place.Root, "Other");
        Assert.StartsWith(Path.Combine(folder, "Inbox"), await r.StopAsync());
        Assert.Empty(_place.Inbox);
    }

    [Fact]
    public async Task NothingIsEverWrittenOverAnotherRecording()
    {
        var r = New();
        for (var i = 0; i < 3; i++)
        {
            await r.StartAsync(new("Physics", null));
            _devices.Last.Say(3 + i);
            await r.StopAsync();
        }
        var sounds = _place.Inbox.Where(f => f.EndsWith(".m4a")).ToArray();
        Assert.Equal(3, sounds.Length);
        Assert.Equal([3.0, 4.0, 5.0], sounds.Select(s => RecordingFiles.Mp4Seconds(Path.Combine(_place.Paths.Inbox, s))).Order());
    }

    [Theory, InlineData(".m4a"), InlineData(".wav"), InlineData(".caf"), InlineData(".origin.json")]
    public void ANameThatAMacOrAnIPhoneHasTakenIsLeftToIt(string end)
    {
        var files = new RecordingFiles(_place.Paths, _encoder);
        var ticket = new RecordingTicket { Name = "Physics", StartedAt = new(new DateTime(2026, 11, 4, 14, 10, 0)) };
        Directory.CreateDirectory(_place.Paths.Inbox);
        var theirs = Path.Combine(_place.Paths.Inbox, ticket.FileName + end);
        File.WriteAllText(theirs, "theirs");
        var wav = files.NewRecording();
        using (var w = new SoundWriter(wav)) w.Add(new short[Wav.Rate * 5]);
        Assert.Equal(ticket.FileName + " (2).m4a", Path.GetFileName(files.Save(wav, ticket, convert: true)));
        Assert.Equal("theirs", File.ReadAllText(theirs));
    }

    [Fact]
    public async Task AMicrophoneThatDoesNotStartGivesWayToTheNext()
    {
        _devices.Refusing.Add("desk");
        var r = New();
        await r.StartAsync(new(null, null));
        Assert.Equal(RecorderState.Recording, r.Status.State);
        Assert.Equal("Own", _devices.Last.Name);
    }

    [Fact]
    public async Task AStartThatFailsSaysWhyAndLeavesNothing()
    {
        _devices.Mics.Clear();
        var r = New();
        await r.StartAsync(new(null, null));
        Assert.Equal(RecorderState.Failed, r.Status.State);
        Assert.Equal("No microphone found", r.Status.Warning);
        Assert.Empty(_place.Work);
        Assert.Equal(0, _power.Awake);
        _devices.Mics.Add(new("own", "Own", "HDAUDIO"));
        await r.StartAsync(new(null, null));
        Assert.Equal(RecorderState.Recording, r.Status.State);
    }

    [Fact]
    public async Task SleepStopsAndSaves()
    {
        CutShort? cut = null;
        var r = New();
        r.WasCutShort += c => cut = c;
        await r.StartAsync(new(null, null));
        _devices.Last.Say(3);
        _encoder.Go.Reset();   // the PC sleeps before the m4a is there
        _power.Now(PowerChange.Sleep);
        var wav = _place.Work.Single(f => f.EndsWith(".wav"));
        Assert.Equal(3, Wav.Seconds(wav), 3);   // all of it is on the disk when Windows gets its answer
        Assert.True(RecordingFiles.ReadTicket(wav)!.Stopped);
        _encoder.Go.Set();
        await Until(() => cut is not null, "it was saved");
        Assert.Contains(_place.Inbox, f => f.EndsWith("Meeting.m4a"));
    }

    [Fact]
    public async Task ASignOutSavesAtOnceWithoutConverting()
    {
        var r = New();
        await r.StartAsync(new("Physics", null));
        _devices.Last.Say(3);
        _encoder.Go.Reset();
        _power.Now(PowerChange.SessionEnd);
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.wav"));
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.capture.json"));
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task TheNextClassCanStartWhileTheLastOneIsSaved()
    {
        var r = New();
        await r.StartAsync(new("Physics", null));
        _devices.Last.Say(3);
        _encoder.Go.Reset();
        var first = r.StopAsync();
        await Until(() => r.Status.State == RecorderState.Saving, "saving");
        await r.StartAsync(new("Calculus", null));
        Assert.Equal(RecorderState.Recording, r.Status.State);
        _devices.Last.Say(4);
        _encoder.Go.Set();
        Assert.EndsWith("Physics.m4a", await first);
        Assert.Equal("Calculus", r.Status.Title);
        Assert.EndsWith("Calculus.m4a", await r.StopAsync());
    }

    [Fact]
    public async Task QuittingWaitsAndThenTakesTheSoundAsItIs()
    {
        var r = New();
        await r.StartAsync(new("Physics", null));
        _devices.Last.Say(3);
        _encoder.Go.Reset();   // an m4a that takes too long
        var clock = Stopwatch.StartNew();
        r.Finish(TimeSpan.FromMilliseconds(300));
        Assert.InRange(clock.ElapsedMilliseconds, 200, 5000);
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.wav"));
    }

    [Theory]
    [InlineData("", "Meeting", "none")]
    [InlineData("Calculus", "Calculus", "lecture")]
    [InlineData("Physics", "Physics", null)]
    public async Task TheClassIsTheOneThatWasChosen(string picked, string name, string? kind)
    {
        _timetable.On = new(DateTime.Now, "MATH101", "lecture", "", "Calculus");
        _timetable.Elsewhere = true;
        var r = New();
        await r.StartAsync(new(picked, null));
        _devices.Last.Say(1);
        Assert.EndsWith($" {name}.m4a", await r.StopAsync());
        if (kind is null) Assert.DoesNotContain(_place.Inbox, f => f.EndsWith(".slot.json"));
        else Assert.Equal(kind, (string)Json(".slot.json")["kind"]!);
        if (kind == "lecture") Assert.Equal("elsewhere", (string)Json(".slot.json")["filed"]!);
    }

    [Theory]
    [InlineData("One-off", "One-off")]
    [InlineData("Career fair", "Career fair")]
    public async Task AOneOffHasAFolderOfItsOwn(string picked, string folder)
    {
        var r = New();
        await r.StartAsync(new(picked, null));
        _devices.Last.Say(1);
        await r.StopAsync();
        Assert.All(_place.Inbox, f => Assert.StartsWith(folder + "/", f));
        Assert.Contains("event " + folder, _timetable.Lists);
    }

    [Fact]
    public void TheMicrophoneThatHearsTheRoomComesFirst()
    {
        Microphone[] all =
        [
            new("a", "Headset (Buds Pro)", "BTHENUM"), new("b", "Stereo Mix (Realtek)", "HDAUDIO"), new("c", "Microphone Array", "INTELAUDIO", IsDefault: false),
            new("d", "Microphone (USB Audio)", "USB"), new("e", "Microphone (Gaming)", "USB", IsDefault: true, IsHeadset: true),
        ];
        Assert.Equal(["d", "c", "e", "a", "b"], Microphone.Ranked(all, null).Select(m => m.Id));
        Assert.Equal("a", Microphone.Ranked(all, "a")[0].Id);
        Assert.Equal("d", Microphone.Ranked(all, "gone")[0].Id);
    }

    [Theory]
    [InlineData("Microphone (Nreal Air)", "USB")]
    [InlineData("Microphone (XREAL One)", "USB")]
    [InlineData("Headset (Ray-Ban Meta)", "BTHENUM")]
    public void GlassesAreNotADeskMicrophone(string name, string bus)
    {
        Microphone glasses = new("g", name, bus, IsDefault: true), inside = new("c", "Microphone Array", "INTELAUDIO"), desk = new("d", "Microphone (USB Audio)", "USB");
        Assert.Equal(["d", "c", "g"], Microphone.Ranked([glasses, inside, desk], null).Select(m => m.Id));
        Assert.Equal("g", Microphone.Ranked([glasses, inside], "g")[0].Id);
    }

    [Theory]
    [InlineData(30.0, 0.0, "This disk is full")]
    [InlineData(600.0, 0.0, "almost full: 10 min")]
    [InlineData(4000.0, 8000.0, "Only 1 h 6 min")]
    [InlineData(9000.0, 8000.0, null)]
    public void ItSaysWhenTheDiskGetsFull(double fits, double needed, string? said)
    {
        var warning = RecordingFiles.RoomWarning(fits, needed);
        if (said is null) Assert.Null(warning); else Assert.Contains(said, warning);
    }

    [Theory]
    [InlineData("ctrl + alt+r", "Ctrl+Alt+R", 'R')]
    [InlineData("Win+F9", "Win+F9", 0x78)]
    [InlineData("Shift+R", null, 0)]
    [InlineData("R", null, 0)]
    [InlineData("Ctrl+Alt", null, 0)]
    [InlineData("", null, 0)]
    public void ShortcutsNeedMoreThanALetter(string text, string? means, int key)
    {
        var shortcut = Shortcut.Parse(text);
        Assert.Equal(means, shortcut?.ToString());
        if (means is not null) Assert.Equal(key, shortcut!.Key);
    }

    [Fact]
    public void FfmpegMakesAnM4aFromARecordingThatWasCutOff()
    {
        if (!OperatingSystem.IsLinux() || !File.Exists("/usr/bin/ffmpeg")) return;   // on Windows --selftest does this
        var wav = Path.Combine(_place.Root, "a.wav");
        using (var w = new SoundWriter(wav)) w.Add(new short[Wav.Rate * 7]);
        using (var f = new FileStream(wav, FileMode.Open)) f.Write(Wav.Header(96_000));
        var m4a = Path.Combine(_place.Root, "a.m4a");
        Assert.True(new FfmpegEncoder(() => "/usr/bin/ffmpeg").ToM4a(wav, m4a, default));
        Assert.Equal(7, RecordingFiles.Mp4Seconds(m4a), 1);
        Assert.False(new FfmpegEncoder(() => "/no/ffmpeg").ToM4a(wav, m4a, default));
    }

}

public class RecorderSilenceTests : RecorderTestBase
{
    [Fact]
    public async Task SilenceIsSaidAndWritten()
    {
        var r = New();
        await r.StartAsync(new(null, null));
        _devices.Last.Say(1);
        for (var i = 0; i < 24; i++) { _devices.Last.Say(0.5, loud: 0); await Task.Delay(30); }
        await Until(() => r.Status.Warning?.Contains("is it muted") == true, "the warning");
        _devices.Last.Say(1);
        await Until(() => r.Status.Warning?.Contains("muted") != true, "the warning goes");
        await r.StopAsync();
        var span = Assert.Single(Json(".capture.json")["silent_spans"]!.AsArray())!;
        Assert.InRange((double)span["end"]! - (double)span["start"]!, 10, 14.01);   // the fake says seconds at once, between two looks
    }

    [Fact]
    public async Task AnAppThatPlaysNothingLeavesSilenceNotAGap()
    {
        var r = New();
        await r.StartAsync(new(null, new("app:1:player", "Player", true)));
        var clock = Stopwatch.StartNew();
        _devices.Last.Say(0.2);
        await Task.Delay(2500);
        var recorded = r.Status.Elapsed.TotalSeconds;
        Assert.InRange(recorded, 1.8, clock.Elapsed.TotalSeconds + 0.3);   // a busy PC waits longer than it was told, and the silence is as long
        await r.StopAsync();
        Assert.Equal("system_audio", (string)Json(".capture.json")["mode"]!);
        Assert.Null(Json(".capture.json")["input"]);
    }
}

public class RecorderUnpluggedTests : RecorderTestBase
{
    [Fact]
    public async Task AnotherMicrophoneGoesOnWhenOneIsUnplugged()
    {
        var r = New();
        await r.StartAsync(new(null, null));
        _devices.Last.Say(1);
        _devices.Mics.RemoveAt(0);
        _devices.Opened[0].Unplug();
        await Until(() => _devices.Last.Name == "Own", "the second microphone");
        await Until(() => r.Status.Warning?.Contains("goes on from Own") == true, "the warning");
        _devices.Opened[0].Say(5);   // what still comes from the old one does not count
        _devices.Last.Say(1);
        var file = await r.StopAsync();
        Assert.Equal(2, RecordingFiles.Mp4Seconds(file!), 2);
    }

    [Fact]
    public async Task WithNoMicrophoneLeftItIsSaved()
    {
        CutShort? cut = null;
        var r = New();
        r.WasCutShort += c => cut = c;
        await r.StartAsync(new("Physics", null));
        _devices.Last.Say(3);
        _devices.Mics.Clear();
        _devices.Last.Unplug();
        await Until(() => cut is not null, "it was cut short");
        Assert.Contains("disconnected", r.Status.Warning);
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.m4a"));
        Assert.Equal("Physics", cut!.Again.Class);
    }

    [Fact]
    public async Task AnAppThatIsClosedEndsTheRecording()
    {
        var r = New();
        await r.StartAsync(new("Physics", new("app:1:player", "Player", true)));
        _devices.Last.Say(3);
        _devices.Last.Unplug();
        await Until(() => r.Status is { State: RecorderState.Idle, Warning: not null }, "saved");
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.m4a"));
    }
}

public class RecorderFullDiskTests : RecorderTestBase
{
    /// <summary>A disk that is full for a while: /dev/full would never take anything, so a small file system stands in.</summary>
    [Fact]
    public async Task ADiskThatTakesNothingForAWhileCostsNothing()
    {
        var path = Path.Combine(_place.Root, "slow.wav");
        var file = new Balky(path);
        var w = new SoundWriter(path, file);
        w.Add(new short[Wav.Rate]);
        await Until(() => Wav.Seconds(path) >= 1, "the first second");
        file.Full = true;
        w.Add(new short[Wav.Rate * 2]);
        await Until(() => w.Fault is not null, "the fault is said");
        file.Full = false;
        await Until(() => w.Fault is null, "it goes on");
        Assert.True(w.Close());
        Assert.Equal(3, Wav.Seconds(path), 3);
        Assert.Equal(0, w.SecondsLost);
    }

    sealed class Balky(string path) : FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.ReadWrite, 0)
    {
        public volatile bool Full;
        public override void Write(byte[] buffer, int offset, int count) { if (Full) throw new IOException("There is not enough space on the disk."); base.Write(buffer, offset, count); }
        public override void Write(ReadOnlySpan<byte> buffer) { if (Full) throw new IOException("There is not enough space on the disk."); base.Write(buffer); }
    }
}
