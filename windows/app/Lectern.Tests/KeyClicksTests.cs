using System.Buffers.Binary;
using Lectern.Core;
using Xunit;

/// <summary>Clicks at known places in made-up speech, with key times that are late by 5 to 60 ms.</summary>
sealed class Typing
{
    const int Rate = Wav.Rate, Seconds = 45;
    public readonly float[] Clean, Noisy;
    public readonly List<double> Keys = [];
    public readonly List<(int Start, int End)> Places = [];
    ulong _seed = 7;

    public float Random()
    {
        _seed = unchecked(_seed * 6364136223846793005 + 1442695040888963407);
        return (float)(_seed >> 40) / (1 << 24) * 2 - 1;
    }

    static float Round(float x) => MathF.Round(Math.Clamp(x, -1, 1) * 32768) / 32768;

    public Typing()
    {
        // A voice: a 140 Hz buzz that rises and falls four times a second, over the noise of a room.
        Clean = new float[Rate * Seconds];
        for (var i = 0; i < Clean.Length; i++)
        {
            var at = (double)i / Rate;
            var swell = 0.5 + 0.5 * Math.Sin(2 * Math.PI * 4 * at);
            var voice = 0.0;
            for (var h = 1; h <= 12; h++) voice += Math.Sin(2 * Math.PI * 140 * h * at) / h;
            Clean[i] = Round((float)(voice * swell * 0.03) + Random() * 0.002f);
        }
        Noisy = (float[])Clean.Clone();
        for (var t = 0.7; t < Seconds - 1; t += 0.23 + Math.Abs(Random()) * 0.3)
        {
            // One lies on the seam between two pieces, at 20 × 48,128 samples.
            var at = Math.Abs(t - 20.05) < 0.15 ? 20 * 48_128 - 200 : (int)(t * Rate);
            for (var i = 0; i < 720; i++) Noisy[at + i] += Random() * 0.25f * MathF.Exp(-i / 180f);
            for (var i = 0; i < 720; i++) Noisy[at + 3600 + i] += Random() * 0.12f * MathF.Exp(-i / 180f);   // letting go is softer
            foreach (var place in new[] { at, at + 3600 })
            {
                Places.Add((place, place + 720));
                Keys.Add((double)place / Rate + 0.005 + Math.Abs(Random()) * 0.055);
            }
        }
        for (var i = 0; i < Noisy.Length; i++) Noisy[i] = Round(Noisy[i]);
    }

    public int[] KeySamples => [.. Keys.Select(k => (int)(k * Rate))];

    public double Power(float[] x, IEnumerable<(int Start, int End)> ranges)
    {
        var sum = 0.0;
        foreach (var (start, end) in ranges)
            for (var i = start; i < end; i++) sum += Math.Pow(x[i] - Clean[i], 2);
        return sum;
    }

    public static void Save(string path, float[] x)
    {
        using var file = File.Create(path);
        file.Write(Wav.Header(x.Length * 2L));
        var b = new byte[x.Length * 2];
        for (var i = 0; i < x.Length; i++) BinaryPrimitives.WriteInt16LittleEndian(b.AsSpan(i * 2), (short)Math.Clamp((int)MathF.Round(x[i] * 32768), -32768, 32767));
        file.Write(b);
    }

    public static float[] Load(string path)
    {
        var b = File.ReadAllBytes(path);
        var x = new float[(b.Length - Wav.HeaderBytes) / 2];
        for (var i = 0; i < x.Length; i++) x[i] = BinaryPrimitives.ReadInt16LittleEndian(b.AsSpan(Wav.HeaderBytes + i * 2)) / 32768f;
        return x;
    }
}

public sealed class KeyClicksTests : IDisposable
{
    readonly Place _place = new();
    public void Dispose() => _place.Dispose();

    [Fact]
    public void ClicksAreFoundAndTurnedDownAndNothingElse()
    {
        var typing = new Typing();
        var softener = new ClickSoftener();
        var keys = typing.KeySamples;
        var found = softener.Clicks(typing.Noisy, keys);
        var hits = typing.Places.Count(p => found.Any(f => f.Start < p.End && p.Start < f.End));
        Assert.True(hits >= typing.Places.Count * 95 / 100, $"found {hits} of {typing.Places.Count} clicks");
        var output = (float[])typing.Noisy.Clone();
        softener.Soften(output, found);
        var drop = 10 * Math.Log10(typing.Power(typing.Noisy, typing.Places) / typing.Power(output, typing.Places));
        Assert.True(drop > 10, $"clicks are only {drop} dB quieter");
        var near = new bool[output.Length];
        foreach (var (start, end) in found)
            for (var i = Math.Max(0, start - 1024); i < Math.Min(output.Length, end + 1024); i++) near[i] = true;
        Assert.DoesNotContain(Enumerable.Range(0, output.Length), i => !near[i] && output[i] != typing.Noisy[i]);
        Assert.Empty(softener.Clicks(typing.Clean, keys));
        Assert.Empty(softener.Clicks(typing.Noisy, []));
    }

    [Theory]
    [InlineData(0), InlineData(1), InlineData(500), InlineData(1024), InlineData(1400), InlineData(5000), InlineData(48_000)]
    public void AClickAtTheVeryStartAndTheVeryEnd(int length)
    {
        var typing = new Typing();
        var softener = new ClickSoftener();
        var x = new float[length];
        for (var i = 0; i < length; i++) x[i] = typing.Random() * 0.001f;
        for (var i = 0; i < length; i++) if (i < 300 || i > length - 90) x[i] += typing.Random() * 0.3f;
        softener.Soften(x, softener.Clicks(x, [0, 200, length - 1, length + 900]));
        Assert.Equal(length, x.Length);
        Assert.All(x, s => Assert.True(float.IsFinite(s)));
        if (length > 0) softener.Soften(x, [(Math.Max(0, length - 90), length), (0, Math.Min(length, 90))]);
    }

    [Fact]
    public void TheClockFollowsASkippingMicrophone()
    {
        var clock = new RecordingClock();
        Assert.Null(clock.Seconds(5));
        for (var i = 0; i < 500; i++) clock.Heard(100 + i / 100.0, i / 100.0);
        for (var i = 0; i < 500; i++) clock.Heard(107 + i / 100.0, 5 + i / 100.0);   // the microphone skipped 2 s
        Assert.Null(clock.Seconds(99));
        foreach (var (at, want) in new[] { (103.5, 3.5), (106, 5), (108.25, 6.25) })
            Assert.InRange(clock.Seconds(at)!.Value, want - 0.006, want + 0.006);
    }

    [Fact]
    public void FewClicksSayNothingAboutHowLateTheKeysAre()
    {
        Assert.Equal(ClickSoftener.Widest, ClickSoftener.ReachOf([.. Enumerable.Repeat(-0.02, 29)]));
        var narrow = ClickSoftener.ReachOf([.. Enumerable.Repeat(-0.02, 30)]);
        Assert.Equal(-0.032, narrow.Low, 6);
        Assert.Equal(-0.008, narrow.High, 6);
    }

    [Fact]
    public void TheSameInPiecesThroughFiles()
    {
        var typing = new Typing();
        var softener = new ClickSoftener();
        var found = softener.Clicks(typing.Noisy, typing.KeySamples);
        var wav = Path.Combine(_place.Root, "typing.wav");
        var copy = Path.Combine(_place.Root, "softened.wav");
        Typing.Save(wav, typing.Noisy);
        var count = softener.Soften(wav, typing.Keys, copy);
        Assert.InRange(count, found.Count - 1, found.Count + 1);
        var back = Typing.Load(copy);
        Assert.Equal(typing.Noisy.Length, back.Length);
        // Also proves that the copy is not shifted against the recording, or a word would play at the wrong place.
        var drop = 10 * Math.Log10(typing.Power(typing.Noisy, typing.Places) / typing.Power(back, typing.Places));
        Assert.True(drop > 8, $"in the saved copy the clicks are only {drop} dB quieter");
        // Nothing to do: every sample comes back as it was.
        Assert.Equal(0, new ClickSoftener().Soften(wav, [], copy));
        Assert.Equal(File.ReadAllBytes(wav), File.ReadAllBytes(copy));
    }

    // The copies.

    SoftenedCopies Copies(FakeEncoder? encoder = null) => new(() => _place.Paths, encoder ?? new FakeEncoder());

    static void Wait(SoftenedCopies copies) => Assert.True(SpinWait.SpinUntil(() => copies.Working == 0, 60_000));

    /// <summary>A second of a quiet tone with one click in it.</summary>
    string Recording(string name, out double[] keys, bool click = true)
    {
        var x = new float[Wav.Rate];
        var random = new Random(1);
        for (var i = 0; i < x.Length; i++) x[i] = (random.NextSingle() - 0.5f) * 0.004f;
        if (click) for (var i = 0; i < 720; i++) x[24_000 + i] += (random.NextSingle() - 0.5f) * 0.5f * MathF.Exp(-i / 180f);
        keys = [0.52];
        var path = Path.Combine(_place.Root, name);
        Typing.Save(path, x);
        return path;
    }

    string Lecture(string name, string id, string end = ".m4a")
    {
        var audio = Path.Combine(_place.Paths.Meetings, "Physics", name + end);
        Directory.CreateDirectory(Path.GetDirectoryName(audio)!);
        File.WriteAllText(audio, "sound");
        File.WriteAllText(Path.ChangeExtension(audio, ".capture.json"), $$"""{"mode": "mic", "softened": "{{id}}"}""");
        return audio;
    }

    [Fact]
    public void ATakenRecordingBecomesACopy()
    {
        var copies = Copies();
        var done = 0;
        copies.Done += () => Interlocked.Increment(ref done);
        var id = SoftenedCopies.NewId();
        Assert.Matches("^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$", id);
        var wav = Recording("meeting.wav", out var keys);
        Assert.True(copies.Take(wav, id));
        Assert.False(File.Exists(wav));
        copies.Make(id, keys);
        Wait(copies);
        Assert.True(SpinWait.SpinUntil(() => Volatile.Read(ref done) == 1, 5000));
        Assert.Equal([id + ".from", id + ".m4a"], Directory.GetFiles(copies.Folder).Select(Path.GetFileName).Order());
        Assert.Equal(Path.Combine(copies.Folder, id + ".m4a"), copies.CopyOf(Lecture("Waves", id)));
        Assert.Null(copies.CopyOf(Lecture("Optics", SoftenedCopies.NewId())));
        Assert.Null(copies.CopyOf(Lecture("Heat", "../x")));
        Assert.Null(copies.CopyOf(Path.Combine(_place.Root, "nothing.m4a")));
    }

    [Theory]
    [InlineData(false, true)]
    [InlineData(true, false)]
    public void NoCopyAndNoLeftovers(bool click, bool encoderWorks)
    {
        var copies = Copies(new FakeEncoder { Works = encoderWorks });
        var id = SoftenedCopies.NewId();
        Assert.True(copies.Take(Recording("meeting.wav", out var keys, click), id));
        copies.Make(id, keys);
        Wait(copies);
        Assert.Empty(Directory.GetFiles(copies.Folder));
    }

    [Fact]
    public void NothingIsTakenFromAFullDiskOrFromNothing()
    {
        var copies = Copies();
        Assert.False(copies.Take(Path.Combine(_place.Root, "gone.wav"), SoftenedCopies.NewId()));
        var wav = Recording("meeting.wav", out _);
        copies.FreeBytes = _ => 999_999_999;
        Assert.False(copies.Take(wav, SoftenedCopies.NewId()));
        Assert.True(File.Exists(wav));
        Assert.Empty(Directory.GetFiles(copies.Folder));
    }

    string Copy(SoftenedCopies copies, string? meetings = null)
    {
        var id = SoftenedCopies.NewId();
        Directory.CreateDirectory(copies.Folder);
        File.WriteAllText(Path.Combine(copies.Folder, id + ".m4a"), "copy");
        if (meetings != "") File.WriteAllText(Path.Combine(copies.Folder, id + ".from"), meetings ?? _place.Paths.Meetings);
        return id;
    }

    static void Tidy(SoftenedCopies copies, DateTime? launched = null)
    {
        copies.Tidy(launched ?? DateTime.Now.AddMinutes(1));
        // Jobs run one after another, so this one ends after the tidying.
        using var after = new ManualResetEventSlim();
        copies.Done += after.Set;
        copies.Make(SoftenedCopies.NewId(), []);
        Assert.True(after.Wait(60_000));
        copies.Done -= after.Set;
    }

    bool Has(SoftenedCopies copies, string name) => File.Exists(Path.Combine(copies.Folder, name));

    [Fact]
    public void TidyDeletesLeftoversAndCopiesWithoutARecording()
    {
        var copies = Copies();
        string kept = Copy(copies), orphan = Copy(copies), elsewhere = Copy(copies, Path.Combine(_place.Root, "Old")), unknown = Copy(copies, "");
        Lecture("Waves", kept, ".wav");
        var gone = Lecture("Optics", orphan);
        File.Delete(gone);
        var id = SoftenedCopies.NewId();
        string[] left = [id + ".wav", id + ".soft.wav", id + ".part.m4a", id + ".wav.part"];
        string[] others = ["notes.wav", "a.part", id + ".txt"];
        foreach (var name in left.Concat(others)) File.WriteAllText(Path.Combine(copies.Folder, name), "x");
        Tidy(copies);
        Assert.True(Has(copies, kept + ".m4a"));
        Assert.False(Has(copies, orphan + ".m4a"));
        Assert.False(Has(copies, orphan + ".from"));
        Assert.True(Has(copies, elsewhere + ".m4a"));
        Assert.True(Has(copies, unknown + ".m4a"));
        Assert.All(left, name => Assert.False(Has(copies, name)));
        Assert.All(others, name => Assert.True(Has(copies, name)));
    }

    [Fact]
    public void TidyKeepsWhatIsNewer()
    {
        var copies = Copies();
        var id = Copy(copies);
        Lecture("Waves", SoftenedCopies.NewId());
        File.WriteAllText(Path.Combine(copies.Folder, id + ".wav"), "x");
        Tidy(copies, DateTime.Now.AddHours(-1));
        Assert.True(Has(copies, id + ".m4a"));
        Assert.True(Has(copies, id + ".wav"));
    }

    [Fact]
    public void TidyDeletesNoCopyWhenItSeesNoRecordingsOrCannotReadOne()
    {
        var copies = Copies();
        var id = Copy(copies);
        Tidy(copies);                                       // no meetings folder
        Directory.CreateDirectory(_place.Paths.Meetings);
        Tidy(copies);                                       // nothing recorded in it
        Assert.True(Has(copies, id + ".m4a"));
        Lecture("Waves", SoftenedCopies.NewId());
        // A capture.json that cannot be read: a link to a folder stands in for one that OneDrive cannot fetch.
        var locked = Path.Combine(_place.Paths.Meetings, "Held.capture.json");
        if (OperatingSystem.IsWindows()) return;
        File.CreateSymbolicLink(locked, locked);
        Tidy(copies);
        Assert.True(Has(copies, id + ".m4a"));
    }
}
