using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Lectern.Core;
using Xunit;

/// <summary>An m4a that says which sound it was made of, so that both ways can be compared.</summary>
sealed class EarlyEncoder : ISoundEncoder
{
    public readonly List<Made> Early = [];
    public int AtStop, Quality = 96;
    public bool EndsBadly;
    public double Cut;
    public ThreadPriority Priority;
    /// <summary>After this many bytes it is as if ffmpeg had died, or takes nothing any more.</summary>
    public long DiesAt = long.MaxValue, HangsAt = long.MaxValue;

    public bool ToM4a(string wav, string m4a, CancellationToken stop)
    {
        if (stop.IsCancellationRequested) return false;
        AtStop++;
        File.WriteAllBytes(m4a, M4a(File.ReadAllBytes(wav)[Wav.HeaderBytes..], Quality));
        return true;
    }

    public static byte[] M4a(byte[] sound, int quality) => [.. FakeEncoder.Mp4(sound.Length / (double)Wav.BytesPerSecond), .. SHA256.HashData(sound), (byte)quality];

    public IEarlyEncoding? Begin(string m4a)
    {
        File.WriteAllText(m4a, "half");
        Priority = Thread.CurrentThread.Priority;
        var made = new Made(this, m4a, Quality);
        lock (Early) Early.Add(made);
        return made;
    }

    public sealed class Made(EarlyEncoder all, string m4a, int quality) : IEarlyEncoding
    {
        readonly MemoryStream _sound = new();
        readonly ManualResetEventSlim _killed = new();
        long _fed;
        public long Fed => Interlocked.Read(ref _fed);
        public bool Killed => _killed.IsSet;
        public bool Hurried, Ended, Disposed;
        public bool Same => all.Quality == quality;
        public void Add(byte[] sound, int count)
        {
            if (Fed + count > all.DiesAt) throw new IOException("The pipe has been ended.");
            if (Fed + count > all.HangsAt) { _killed.Wait(); throw new IOException("It was killed."); }
            _sound.Write(sound, 0, count);
            Interlocked.Add(ref _fed, count);
        }
        public void Hurry() => Hurried = true;
        public bool End()
        {
            Ended = true;
            if (all.EndsBadly) return false;
            File.WriteAllBytes(m4a, M4a(_sound.ToArray()[..^(int)(all.Cut * Wav.BytesPerSecond)], quality));
            return true;
        }
        public void Kill() => _killed.Set();
        public void Dispose() => Disposed = true;
    }
}

public class EarlyM4aTests : RecorderTestBase
{
    readonly EarlyEncoder _ffmpeg = new();
    volatile bool _plugged = true;
    string? _meetings;

    Recorder Plugged(double from = 1, string? support = null)
    {
        var paths = support is null ? _place.Paths : _place.Paths with { Support = support };
        var r = new Recorder(paths, _devices, _power, _ffmpeg, _timetable, where: () => _meetings is { } other ? paths with { Meetings = other } : paths)
            { PluggedIn = () => _plugged, EarlyEvery = TimeSpan.FromMilliseconds(20), EarlyFrom = from };
        _made.Add(r);
        return r;
    }

    EarlyEncoder.Made Early => Assert.Single(_ffmpeg.Early);
    string Wave => _place.Work.Single(f => f.EndsWith(".wav"));

    void Say(double seconds)
    {
        var sound = new short[(int)(seconds * Wav.Rate)];
        Random.Shared.NextBytes(MemoryMarshal.AsBytes(sound.AsSpan()));
        _devices.Last.Hear(sound);
    }

    async Task Reads(double seconds) =>
        await Until(() => { lock (_ffmpeg.Early) return _ffmpeg.Early.Count > 0 && _ffmpeg.Early[^1].Fed >= (long)(seconds * Wav.BytesPerSecond); }, $"{seconds} s are read");

    /// <summary>The sound as it is on the disk before Stop, to compare with.</summary>
    async Task<byte[]> Sound(double seconds)
    {
        await Until(() => Wav.Seconds(Wave) >= seconds - 0.0001, "the sound is on the disk");
        using var from = new FileStream(Wave, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        var all = new MemoryStream();
        from.CopyTo(all);
        return all.ToArray()[Wav.HeaderBytes..];
    }

    [Fact]
    public async Task ItIsMadeWhileItRecordsAndIsWhatStopWouldMake()
    {
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(3);
        await Reads(3);
        Say(0.5);
        await Reads(3.5);
        Say(1.25);
        var sound = await Sound(4.75);
        var file = await r.StopAsync();
        Assert.EndsWith("Physics.m4a", file);
        Assert.Equal(EarlyEncoder.M4a(sound, 96), File.ReadAllBytes(file!));
        Assert.Equal(0, _ffmpeg.AtStop);
        Assert.True(Early.Hurried && Early.Disposed);
        Assert.Empty(_place.Work);
    }

    /// <summary>On a busy PC a thread below normal gets no time for seconds, and the sound thread waited for it: 1.2 s of a lecture were lost.</summary>
    [Fact]
    public async Task TheSoundNeverWaitsForAThreadThatGetsNoTime()
    {
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(3);
        await Reads(3);
        Assert.True(_ffmpeg.Priority >= ThreadPriority.Normal, $"it runs at {_ffmpeg.Priority}");
    }

    [Fact]
    public async Task OnBatteryItDoesNotBegin()
    {
        _plugged = false;
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(3);
        await Task.Delay(300);
        Assert.Empty(_ffmpeg.Early);
        Assert.EndsWith(".m4a", await r.StopAsync());
        Assert.Equal(1, _ffmpeg.AtStop);
    }

    [Theory, InlineData(true), InlineData(false)]
    public async Task UnpluggedItRestsAndGoesOn(bool pluggedInAgain)
    {
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(2);
        await Reads(2);
        _plugged = false;
        await Task.Delay(100);
        Say(2);
        await Task.Delay(300);
        Assert.Equal(2 * Wav.BytesPerSecond, Early.Fed);
        if (pluggedInAgain) { _plugged = true; await Reads(4); }
        Say(1);
        var sound = await Sound(5);
        var file = await r.StopAsync();   // on battery the rest is less work than all of it
        Assert.Equal(EarlyEncoder.M4a(sound, 96), File.ReadAllBytes(file!));
        Assert.Equal(0, _ffmpeg.AtStop);
        Assert.True(Early.Ended);
    }

    [Fact]
    public async Task PluggedInLaterItCatchesUp()
    {
        _plugged = false;
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(4);
        await Task.Delay(100);
        _plugged = true;
        await Reads(4);
        Assert.EndsWith(".m4a", await r.StopAsync());
        Assert.Equal(0, _ffmpeg.AtStop);
    }

    public enum Wrong { Died, DiedAtStop, EndedBadly, TooShort, OtherQuality, OtherQualityAtStop }

    [Theory, InlineData(Wrong.Died), InlineData(Wrong.DiedAtStop), InlineData(Wrong.EndedBadly), InlineData(Wrong.TooShort),
     InlineData(Wrong.OtherQuality), InlineData(Wrong.OtherQualityAtStop)]
    public async Task WhateverIsWrongWithItStopMakesOneAsBefore(Wrong wrong)
    {
        if (wrong == Wrong.Died) _ffmpeg.DiesAt = 2 * Wav.BytesPerSecond;
        _ffmpeg.EndsBadly = wrong == Wrong.EndedBadly;
        _ffmpeg.Cut = wrong == Wrong.TooShort ? 0.5 : 0;
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(1.5);
        await Reads(1.5);
        if (wrong == Wrong.OtherQuality) _ffmpeg.Quality = 160;
        Say(2);
        if (wrong is Wrong.Died or Wrong.OtherQuality)
        {
            await Until(() => Early.Disposed && !_place.Work.Any(f => f.EndsWith(EarlyM4a.Ending)), "it is thrown away");
            Assert.Equal(RecorderState.Recording, r.Status.State);
            Assert.Null(r.Status.Warning);
        }
        else await Reads(3.5);
        if (wrong == Wrong.DiedAtStop) _ffmpeg.DiesAt = 0;
        if (wrong == Wrong.OtherQualityAtStop) _ffmpeg.Quality = 160;
        Say(0.5);
        var sound = await Sound(4);
        var file = await r.StopAsync();
        Assert.Equal(EarlyEncoder.M4a(sound, _ffmpeg.Quality), File.ReadAllBytes(file!));
        Assert.Equal(1, _ffmpeg.AtStop);
        Assert.Single(_ffmpeg.Early);   // not tried again
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task AVeryShortRecordingIsMadeAtStop()
    {
        var r = Plugged(from: 30);
        await r.StartAsync(new("Physics", null));
        Say(3);
        await Task.Delay(200);
        Assert.EndsWith(".m4a", await r.StopAsync());
        Assert.Empty(_ffmpeg.Early);
        Assert.Equal(1, _ffmpeg.AtStop);
    }

    [Fact]
    public async Task ItHangsAndTheRecordingGoesOnAndQuittingTakesTheSoundAsItIs()
    {
        _ffmpeg.HangsAt = 2 * Wav.BytesPerSecond;
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(1);
        await Reads(1);
        Say(4);
        await Until(() => Wav.Seconds(Wave) >= 5, "the sound is written all the same");
        Assert.Equal(RecorderState.Recording, r.Status.State);
        r.Finish(TimeSpan.FromSeconds(0.5));
        Assert.Equal(5, Wav.Seconds(Path.Combine(_place.Paths.Inbox, _place.Inbox.Single(f => f.EndsWith("Physics.wav")))), 3);
        Assert.True(Early.Killed);
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task QuittingWhileItRecordsSavesTheM4a()
    {
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(3);
        await Reads(3);
        r.Finish(TimeSpan.FromSeconds(30));
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.m4a"));
        Assert.Equal(0, _ffmpeg.AtStop);
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task ASignOutDoesNotWaitForIt()
    {
        _ffmpeg.HangsAt = 2 * Wav.BytesPerSecond;
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(1);
        await Reads(1);
        Say(4);
        var clock = Stopwatch.StartNew();
        _power.Now(PowerChange.SessionEnd);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(3), $"{clock.Elapsed}");
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.wav"));
        Assert.True(Early.Killed);
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task SleepSavesTheM4a()
    {
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(3);
        await Reads(3);
        _power.Now(PowerChange.Sleep);
        await Until(() => _place.Inbox.Any(f => f.EndsWith("Physics.m4a")) && _place.Work.Length == 0, "it is saved");
        Assert.Equal(0, _ffmpeg.AtStop);
    }

    [Fact]
    public async Task AfterACrashTheHalfOneIsThrownAwayAndTheRecordingSaved()
    {
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(4);
        await Reads(4);
        var sound = await Sound(4);
        // What is on the disk now is what a killed process leaves behind. ffmpeg can even have ended the m4a well.
        var support = Path.Combine(_place.Root, "after");
        var work = Directory.CreateDirectory((_place.Paths with { Support = support }).Work()).FullName;
        foreach (var f in _place.Work)
        {
            using var from = new FileStream(f, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using var to = File.Create(Path.Combine(work, Path.GetFileName(f)));
            from.CopyTo(to);
        }
        var half = Assert.Single(Directory.GetFiles(work, "*" + EarlyM4a.Ending));
        File.WriteAllBytes(half, FakeEncoder.Mp4(4));
        File.WriteAllBytes(Path.Combine(work, "meeting-gone" + EarlyM4a.Ending), FakeEncoder.Mp4(4));   // and one without its recording

        _meetings = Path.Combine(_place.Root, "Other");
        await Plugged(support: support).SaveLeftoversAsync();
        var saved = Assert.Single(Directory.GetFiles(Path.Combine(_meetings, "Inbox"), "*.m4a"));
        Assert.Equal(EarlyEncoder.M4a(sound, 96), File.ReadAllBytes(saved));
        Assert.Equal(1, _ffmpeg.AtStop);
        Assert.Empty(Directory.GetFiles(work));
    }

    [Fact]
    public async Task AnotherMicrophoneIsTheSameRecording()
    {
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(2);
        await Reads(2);
        _devices.Mics.RemoveAt(0);
        _devices.Opened[0].Unplug();
        await Until(() => _devices.Last.Name == "Own", "the second microphone");
        Say(2);
        var sound = await Sound(4);
        Assert.Equal(EarlyEncoder.M4a(sound, 96), File.ReadAllBytes((await r.StopAsync())!));
        Assert.Equal(0, _ffmpeg.AtStop);
    }

    [Fact]
    public async Task AnotherMeetingsFolderWhileItRecordsChangesNothing()
    {
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(2);
        await Reads(2);
        _meetings = Path.Combine(_place.Root, "Other");
        Say(1);
        Assert.StartsWith(Path.Combine(_meetings, "Inbox"), await r.StopAsync());
        Assert.Equal(0, _ffmpeg.AtStop);
        Assert.Empty(_place.Inbox);
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task WhenItCannotBeSavedTheSoundStaysAndTheM4aGoes()
    {
        Directory.CreateDirectory(_place.Paths.Meetings);
        File.WriteAllText(_place.Paths.Inbox, "a file where the folder should be");
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(3);
        await Reads(3);
        Assert.Null(await r.StopAsync());
        Assert.DoesNotContain(_place.Work, f => f.EndsWith(".m4a"));
        var left = Assert.Single(r.Unsaved);
        File.Delete(_place.Paths.Inbox);
        await r.SaveUnsavedAsync(left.Id);
        Assert.Contains(_place.Inbox, f => f.EndsWith("Physics.m4a"));
        Assert.Empty(_place.Work);
    }

    [Fact]
    public async Task TheMeetingsFolderGoneWhileItRecordsIsMadeAgain()
    {
        Directory.CreateDirectory(_place.Paths.Inbox);
        var r = Plugged();
        await r.StartAsync(new("Physics", null));
        Say(2);
        await Reads(2);
        Directory.Delete(_place.Paths.Meetings, true);
        Say(1);
        await Reads(3);
        Assert.Contains("Physics.m4a", await r.StopAsync());
        Assert.Equal(0, _ffmpeg.AtStop);
        Assert.Empty(_place.Work);
    }

    /// <summary>FolderMoves waits for that: until then marks and class are not beside the sound.</summary>
    [Fact]
    public async Task ItSaysThatItSavesUntilAllIsThere()
    {
        var r = Plugged();
        var wrong = new List<string>();
        r.Changed += s =>
        {
            if (s.State == RecorderState.Idle && _place.Work.Length > 0) lock (wrong) wrong.Add(string.Join(" ", _place.Work));
        };
        await r.StartAsync(new("Physics", null));
        Say(3);
        r.Mark(MarkKind.Matters);
        await Reads(3);
        await r.StopAsync();
        Assert.Empty(wrong);
        Assert.Contains(_place.Inbox, f => f.EndsWith(".marks.json"));
    }

    [Fact]
    public async Task TheNextRecordingHasAnEncodingOfItsOwn()
    {
        var r = Plugged();
        foreach (var name in new[] { "Physics", "Calculus" })
        {
            await r.StartAsync(new(name, null));
            Say(name == "Physics" ? 2 : 3);
            await Reads(name == "Physics" ? 2 : 3);
            Assert.EndsWith($"{name}.m4a", await r.StopAsync());
        }
        Assert.Equal(2, _ffmpeg.Early.Count);
        Assert.Equal(0, _ffmpeg.AtStop);
        Assert.Equal([2.0, 3.0], _place.Inbox.Where(f => f.EndsWith(".m4a")).Select(f => RecordingFiles.Mp4Seconds(Path.Combine(_place.Paths.Inbox, f))).Order());
    }

    // MARK: the disk

    string NewWav() { Directory.CreateDirectory(_place.Paths.Work()); return Path.Combine(_place.Paths.Work(), "meeting-1.wav"); }

    /// <summary>A full disk takes a part of a piece, and the piece is written again later.</summary>
    sealed class Broken(string path) : FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.ReadWrite, 0)
    {
        public volatile bool Full;
        public override void Write(byte[] buffer, int offset, int count)
        {
            if (!Full) { base.Write(buffer, offset, count); return; }
            base.Write(new byte[count / 2], 0, count / 2);   // not even the right bytes
            throw new IOException("There is not enough space on the disk.");
        }
    }

    [Fact]
    public async Task AFullDiskForTheSoundGivesItNothingWrong()
    {
        var wav = NewWav();
        var file = new Broken(wav);
        using var writer = new SoundWriter(wav, file);
        using var early = new EarlyM4a(wav, () => writer.Written, _ffmpeg, () => true, () => 1e6, TimeSpan.FromMilliseconds(5), 0.5);
        var all = new List<short>();
        void Add(double seconds)
        {
            var sound = new short[(int)(seconds * Wav.Rate)];
            Random.Shared.NextBytes(MemoryMarshal.AsBytes(sound.AsSpan()));
            all.AddRange(sound);
            writer.Add(sound);
        }
        Add(1);
        await Reads(1);
        file.Full = true;
        Add(2);
        await Until(() => writer.Fault is not null && Wav.Seconds(wav) > 1.5, "half a piece");
        await Task.Delay(100);
        Assert.Equal(Wav.BytesPerSecond, Early.Fed);
        file.Full = false;
        await Reads(3);
        Add(0.3);
        Assert.True(writer.Close());
        Assert.True(early.Finish(default));
        Assert.Equal(EarlyEncoder.M4a(MemoryMarshal.AsBytes(CollectionsMarshal.AsSpan(all)).ToArray(), 96), File.ReadAllBytes(EarlyM4a.FileOf(wav)));
    }

    [Theory, InlineData(false), InlineData(true)]
    public async Task WithLittleRoomAllOfItIsForTheSound(bool later)
    {
        var wav = NewWav();
        var room = later ? 1e6 : 15 * 60;
        using var writer = new SoundWriter(wav);
        using var early = new EarlyM4a(wav, () => writer.Written, _ffmpeg, () => true, () => Volatile.Read(ref room), TimeSpan.FromMilliseconds(5), 0.5);
        writer.Add(new short[Wav.Rate]);
        if (later)
        {
            await Reads(1);
            Volatile.Write(ref room, 15 * 60);
            await Until(() => !File.Exists(EarlyM4a.FileOf(wav)), "it makes room");
            Assert.True(Early.Killed);
        }
        else { await Task.Delay(200); Assert.Empty(_ffmpeg.Early); }
        writer.Close();
        Assert.False(early.Finish(default));
    }
}

/// <summary>With the real ffmpeg: the one of Linux, or the one of Lectern for Windows where LECTERN_TEST_FFMPEG says it is.</summary>
public class EarlyM4aFfmpegTests : RecorderTestBase
{
    static readonly string? Tool = Environment.GetEnvironmentVariable("LECTERN_TEST_FFMPEG") is { Length: > 0 } said ? said
        : OperatingSystem.IsLinux() && File.Exists("/usr/bin/ffmpeg") ? "/usr/bin/ffmpeg" : null;

    sealed class Children : IChildProcesses
    {
        public readonly List<int> Started = [];
        public void Adopt(Process child) { lock (Started) Started.Add(child.Id); }
    }
    readonly Children _children = new();
    int _rate = 96_000;
    double _said;

    /// <summary>A voice would do as well: something the encoder has to work for.</summary>
    short[] Tone(double seconds)
    {
        var random = new Random(7);
        var sound = new short[(int)(seconds * Wav.Rate)];
        for (var i = 0; i < sound.Length; i++) sound[i] = (short)(7000 * Math.Sin((_said * Wav.Rate + i) * 0.03) * Math.Sin(i * 0.0001) + random.Next(-900, 900));
        _said += seconds;
        return sound;
    }

    (string Wav, SoundWriter Writer, EarlyM4a Early, FfmpegEncoder Encoder) Begin()
    {
        Directory.CreateDirectory(_place.Paths.Work());
        var wav = Path.Combine(_place.Paths.Work(), "meeting-1.wav");
        var writer = new SoundWriter(wav);
        var encoder = new FfmpegEncoder(() => Tool!, _children, () => _rate);
        return (wav, writer, new(wav, () => writer.Written, encoder, () => true, () => 1e6, TimeSpan.FromMilliseconds(20), 1), encoder);
    }

    [Theory, InlineData(64_000, 1.5), InlineData(96_000, 41.337), InlineData(160_000, 20.01)]
    public async Task ItIsByteForByteWhatStopMakes(int rate, double seconds)
    {
        if (Tool is null) return;
        _rate = rate;
        var (wav, writer, early, encoder) = Begin();
        writer.Add(Tone(seconds * 0.7));
        await Until(() => _children.Started.Count == 1, "it has begun");
        foreach (var part in new[] { 0.01, 0.001, seconds / 4, 0.0137 }) { writer.Add(Tone(part)); await Task.Delay(50); }
        writer.Add(Tone(seconds / 4));
        Assert.True(writer.Close());
        Assert.True(early.Finish(default));
        Wav.Repair(wav);
        var atStop = Path.Combine(_place.Root, "stop.m4a");
        Assert.True(encoder.ToM4a(wav, atStop, default));
        Assert.Equal(File.ReadAllBytes(atStop), File.ReadAllBytes(EarlyM4a.FileOf(wav)));
        early.Dispose();
        Assert.Equal(2, _children.Started.Count);
    }

    [Fact]
    public async Task FfmpegIsKilled()
    {
        if (Tool is null) return;
        var (wav, writer, early, _) = Begin();
        writer.Add(Tone(5));
        await Until(() => _children.Started.Count == 1, "it has begun");
        using (var ffmpeg = Process.GetProcessById(_children.Started[0])) { ffmpeg.Kill(); ffmpeg.WaitForExit(); }
        writer.Add(Tone(5));
        Assert.True(writer.Close());
        Assert.False(early.Finish(default));
        Assert.False(File.Exists(EarlyM4a.FileOf(wav)));
    }

    [DllImport("ntdll.dll")] static extern int NtSuspendProcess(nint process);

    /// <summary>Stopped as by a debugger, it takes nothing and never ends. Nobody waits for that longer than half a minute.</summary>
    [Fact]
    public async Task FfmpegHangs()
    {
        if (Tool is null) return;
        var (wav, writer, early, _) = Begin();
        writer.Add(Tone(2));
        await Until(() => _children.Started.Count == 1, "it has begun");
        await Task.Delay(500);
        using var ffmpeg = Process.GetProcessById(_children.Started[0]);
        if (OperatingSystem.IsWindows()) Assert.Equal(0, NtSuspendProcess(ffmpeg.Handle));
        else using (var stop = Process.Start("kill", ["-STOP", $"{ffmpeg.Id}"])) stop.WaitForExit();
        writer.Add(Tone(5));
        await Until(() => Wav.Seconds(wav) >= 7, "the recording goes on");
        Assert.True(writer.Close());
        var clock = Stopwatch.StartNew();
        Assert.False(early.Finish(default));
        Assert.InRange(clock.Elapsed.TotalSeconds, 15, 40);
        Assert.True(ffmpeg.WaitForExit(5000));
        Assert.False(File.Exists(EarlyM4a.FileOf(wav)));
    }
}
