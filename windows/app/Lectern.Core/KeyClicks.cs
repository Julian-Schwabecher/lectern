// Turns down the clicks of this PC's own keyboard in a copy of a microphone recording.
// While a lecture records, the app notes when a key goes down or up, never which. Those times stay in memory. After Stop
// they show where to look for a click, the click itself is found in the sound, and only what is louder than the sound
// around it is turned down. The recording is not changed, and transcripts are made from it.
using System.Buffers.Binary;

namespace Lectern.Core;

/// <summary>
/// Where in the recording a moment of the PC's clock is. The microphone can start late or skip, so one offset for the
/// whole lecture is not enough.
/// </summary>
public sealed class RecordingClock
{
    readonly Lock _gate = new();
    readonly List<(double At, double Seconds)> _points = [];

    /// <summary>The sound at `seconds` of the recording was heard at `at`. One a second is kept.</summary>
    public void Heard(double at, double seconds)
    {
        if (!double.IsFinite(at)) return;
        lock (_gate)
        {
            if (_points.Count > 0 && _points[^1] is var last && seconds - last.Seconds < 1
                && Math.Abs(at - last.At - (seconds - last.Seconds)) < 0.005) return;
            _points.Add((at, seconds));
        }
    }

    /// <summary>Null before the first sound.</summary>
    public double? Seconds(double at)
    {
        lock (_gate)
        {
            if (_points.Count == 0 || !(at >= _points[0].At)) return null;
            int low = 0, high = _points.Count;
            while (high - low > 1) { var mid = (low + high) / 2; if (_points[mid].At <= at) low = mid; else high = mid; }
            var seconds = _points[low].Seconds + at - _points[low].At;
            return low + 1 < _points.Count ? Math.Min(seconds, _points[low + 1].Seconds) : seconds;
        }
    }
}

/// <summary>Finds the clicks in 48 kHz sound and turns them down. One for each recording.</summary>
public sealed class ClickSoftener
{
    const double Rate = Wav.Rate;
    /// <summary>How long before (and after) a key is noted its click can be, in seconds. `Lags` narrows it for a recording.</summary>
    internal static readonly (double Low, double High) Widest = (-0.12, 0.03);
    internal (double Low, double High) Reach = Widest;
    // How much louder than its surroundings a click has to be, and a part of it to be turned down. A consonant is often
    // 8 times as loud as what is around it, and taking one for a click does more harm than leaving a soft click in.
    internal const float Loud = 20, Over = 6;
    const int Step = 128;                              // of the search, 2.7 ms
    const int Size = 1024, Hop = 256, Bins = 513;      // of the repair, 21 ms

    static readonly float[] Window = [.. Enumerable.Range(0, Size).Select(i => MathF.Sin(MathF.PI * (i + 0.5f) / Size))];
    static readonly float[] Cos = [.. Enumerable.Range(0, Size / 2).Select(i => (float)Math.Cos(2 * Math.PI * i / Size))];
    static readonly float[] Sin = [.. Enumerable.Range(0, Size / 2).Select(i => (float)Math.Sin(2 * Math.PI * i / Size))];
    static readonly int[] Reversed = [.. Enumerable.Range(0, Size).Select(i =>
    {
        var r = 0;
        for (var bit = 1; bit < Size; bit <<= 1) r = (r << 1) | ((i & bit) != 0 ? 1 : 0);
        return r;
    })];

    /// <summary>The clicks near these times (samples of `x`), each with the key it belongs to. A key that made no sound has none.</summary>
    internal List<(int Key, int Peak, int Start, int End)> Find(float[] x, IReadOnlyList<int> keys, float loud = Loud)
    {
        var count = x.Length / Step;
        var found = new List<(int, int, int, int)>();
        if (count <= 8 || keys.Count == 0) return found;
        // Speech is mostly low. The difference between samples brings a click out.
        var level = new float[count];
        for (var f = 0; f < count; f++)
        {
            var sum = 1e-9f;
            for (var i = Math.Max(1, f * Step); i < (f + 1) * Step; i++) { var d = x[i] - x[i - 1]; sum += d * d; }
            level[f] = sum;
        }
        var taken = new bool[count];
        foreach (var key in keys)
        {
            int low = Math.Max(0, (key + (int)(Reach.Low * Rate)) / Step), high = Math.Min(count - 1, (key + (int)(Reach.High * Rate)) / Step);
            if (low >= high) continue;
            var around = level[Math.Max(0, low - 40)..(Math.Min(count - 1, high + 40) + 1)];
            Array.Sort(around);
            var usual = around[around.Length / 2];
            // A press and its release are two clicks, so each is taken once.
            var peak = -1;
            for (var f = low; f <= high; f++) if (!taken[f] && (peak < 0 || level[f] > level[peak])) peak = f;
            if (peak < 0 || !(level[peak] > usual * loud)) continue;
            int a = peak, b = peak;
            while (a > 0 && peak - a < 5 && level[a - 1] > usual * 2) a--;
            while (b + 1 < count && b - peak < 12 && level[b + 1] > usual * 2) b++;
            for (var f = a; f <= b; f++) taken[f] = true;
            found.Add((key, peak * Step, Math.Max(0, a * Step - Step / 2), Math.Min(x.Length, (b + 1) * Step + Step / 2)));
        }
        return found;
    }

    /// <summary>What to turn down, in order, with nothing twice.</summary>
    internal List<(int Start, int End)> Clicks(float[] x, IReadOnlyList<int> keys)
    {
        var merged = new List<(int Start, int End)>();
        foreach (var r in Find(x, keys).OrderBy(c => c.Start))
        {
            if (merged.Count > 0 && r.Start <= merged[^1].End) merged[^1] = (merged[^1].Start, Math.Max(merged[^1].End, r.End));
            else merged.Add((r.Start, r.End));
        }
        return merged;
    }

    /// <summary>
    /// One keyboard on one PC is about equally late every time. The clicks that stand out say how late, and then a
    /// consonant a tenth of a second away is no longer in question.
    /// </summary>
    internal static (double Low, double High) ReachOf(IReadOnlyList<double> lags)
    {
        if (lags.Count < 30) return Widest;
        double[] l = [.. lags.Order()];
        double low = Math.Max(Widest.Low, l[l.Length / 10] - 0.012), high = Math.Min(Widest.High, l[l.Length * 9 / 10] + 0.012);
        return low < high ? (low, high) : Widest;
    }

    internal IEnumerable<double> Lags(float[] x, IReadOnlyList<int> keys)
    {
        Reach = Widest;
        return [.. Find(x, keys, Loud * 2).Select(c => (c.Peak - c.Key) / Rate)];
    }

    /// <summary>Turns the clicks down to the sound just before and after them. Every other sample stays exactly as it was.</summary>
    internal void Soften(float[] x, IReadOnlyList<(int Start, int End)> clicks)
    {
        var frames = (x.Length - Size) / Hop + 1;
        if (frames <= 2 || clicks.Count == 0) return;
        var hit = new bool[frames];
        foreach (var (start, stop) in clicks)
        {
            // A window is faint at its ends. A click that only reaches those is no reason to touch the speech in the rest.
            int low = Math.Max(0, (start + 192 - Size) / Hop + 1), high = Math.Min(frames - 1, (stop - 193) / Hop);
            for (var f = low; f <= high; f++) hit[f] = true;
        }
        var source = (float[])x.Clone();
        float[] re = new float[Size], im = new float[Size];
        void Spectrum(int f)
        {
            for (var i = 0; i < Size; i++) { re[i] = Window[i] * source[f * Hop + i]; im[i] = 0; }
            Transform(re, im, inverse: false);
        }
        // Log power, evened out over five bins.
        float[] Shape(List<int> list)
        {
            var power = new float[Bins];
            Array.Fill(power, 1e-12f);
            foreach (var f in list)
            {
                Spectrum(f);
                for (var k = 0; k < Bins; k++) power[k] += (re[k] * re[k] + im[k] * im[k]) / list.Count;
            }
            var shape = new float[Bins];
            for (var k = 0; k < Bins; k++)
            {
                int from = Math.Max(0, k - 2), to = Math.Min(Bins - 1, k + 2);
                var sum = 0f;
                for (var i = from; i <= to; i++) sum += power[i];
                shape[k] = MathF.Log(sum / (to - from + 1));
            }
            return shape;
        }
        for (var f = 0; f < frames; f++)
        {
            if (!hit[f]) continue;
            var end = f;
            while (end + 1 < frames && hit[end + 1]) end++;
            // Two untouched frames on either side, no further than a fifth of a second away.
            List<int> left = [], right = [];
            for (var g = f - 1; g >= Math.Max(0, f - 40) && left.Count < 2; g--) if (!hit[g]) left.Add(g);
            for (var g = end + 1; g <= Math.Min(frames - 1, end + 40) && right.Count < 2; g++) if (!hit[g]) right.Add(g);
            float[]? a = left.Count == 0 ? null : Shape(left), b = right.Count == 0 ? null : Shape(right);
            if ((a ?? b) is { } from && (b ?? a) is { } to)
            {
                for (var g = f; g <= end; g++)
                {
                    var t = (float)(g - f + 1) / (end - f + 2);
                    Spectrum(g);
                    for (var k = 0; k < Bins; k++)
                    {
                        var power = re[k] * re[k] + im[k] * im[k];
                        var wanted = MathF.Exp(from[k] * (1 - t) + to[k] * t) * 1.5f;
                        // How much to take away. Nothing where the click is no louder than its surroundings.
                        var gain = power > wanted * Over ? MathF.Max(0.03f, MathF.Sqrt(wanted / power)) - 1 : 0;
                        re[k] *= gain; im[k] *= gain;
                        if (k > 0 && k < Bins - 1) { re[Size - k] = re[k]; im[Size - k] = -im[k]; }
                    }
                    Transform(re, im, inverse: true);
                    const float scale = 0.5f / Size;   // four windows overlap, and add up to two
                    for (var i = 0; i < Size; i++) x[g * Hop + i] += re[i] * Window[i] * scale;
                }
            }
            f = end;
        }
    }

    /// <summary>A radix-2 FFT of `Size` points in place. Neither direction is scaled.</summary>
    static void Transform(float[] re, float[] im, bool inverse)
    {
        for (var i = 0; i < Size; i++)
        {
            var j = Reversed[i];
            if (j > i) { (re[i], re[j]) = (re[j], re[i]); (im[i], im[j]) = (im[j], im[i]); }
        }
        for (var half = 1; half < Size; half <<= 1)
        {
            var stride = Size / 2 / half;
            for (var start = 0; start < Size; start += half * 2)
                for (var k = 0; k < half; k++)
                {
                    float wr = Cos[k * stride], wi = inverse ? Sin[k * stride] : -Sin[k * stride];
                    int a = start + k, b = a + half;
                    float tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr;
                    re[b] = re[a] - tr; im[b] = im[a] - ti;
                    re[a] += tr; im[a] += ti;
                }
        }
    }

    /// <summary>
    /// Writes `source` to `dest` (both 48 kHz mono 16-bit .wav) with its clicks turned down, and says how many there
    /// were. In pieces, so that three hours need no more memory than one minute. Each piece is worked out with a second on
    /// both sides, so none has a seam.
    /// </summary>
    public int Soften(string source, IReadOnlyList<double> keys, string dest)
    {
        using var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var header = new byte[Wav.HeaderBytes];
        if (input.ReadAtLeast(header, header.Length, throwOnEndOfStream: false) < header.Length
            || !header.AsSpan(0, 4).SequenceEqual("RIFF"u8) || !header.AsSpan(8, 8).SequenceEqual("WAVEfmt "u8)
            || BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(20)) != 1
            || BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(22)) != 1
            || BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(24)) != Wav.Rate
            || BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(34)) != 16)
            throw new InvalidDataException("not a 48 kHz mono recording");
        // The margin is a whole number of steps of both the search and the repair.
        const int margin = 48_128, core = 20 * 48_128;
        // By the length of the file, not by its header, as everywhere.
        var total = (int)Math.Min((input.Length - Wav.HeaderBytes) / 2, int.MaxValue - core - margin);
        int[] at = [.. keys.Where(double.IsFinite).Select(k => (int)(k * Rate)).Order()];
        float[] Read(int start, int stop)
        {
            var bytes = new byte[(stop - start) * 2];
            input.Position = Wav.HeaderBytes + start * 2L;
            input.ReadExactly(bytes);
            var x = new float[stop - start];
            for (var i = 0; i < x.Length; i++) x[i] = BinaryPrimitives.ReadInt16LittleEndian(bytes.AsSpan(i * 2)) / 32768f;
            return x;
        }

        var lags = new List<double>();
        var next = 0;
        for (var from = 0; from < total && lags.Count < 200; from += core)
        {
            var end = Math.Min(total, from + core);
            while (next < at.Length && at[next] < from) next++;
            var last = next;
            while (last < at.Length && at[last] < end) last++;
            if (last > next) lags.AddRange(Lags(Read(from, end), [.. at[next..last].Select(k => k - from)]));
        }
        Reach = ReachOf(lags);

        using var output = new FileStream(dest, FileMode.Create, FileAccess.Write, FileShare.None);
        output.Write(Wav.Header(total * 2L));
        var count = 0;
        next = 0;
        for (var from = 0; from < total; from += core)
        {
            int start = Math.Max(0, from - margin), stop = Math.Min(total, from + core + margin), end = Math.Min(total, from + core);
            var x = Read(start, stop);
            while (next < at.Length && at[next] < start) next++;
            var last = next;
            while (last < at.Length && at[last] < stop) last++;
            var clicks = Clicks(x, [.. at[next..last].Select(k => k - start)]);
            count += clicks.Count(c => c.Start + start >= from && c.Start + start < end);
            Soften(x, clicks);
            var bytes = new byte[(end - from) * 2];
            for (var i = 0; i < end - from; i++)
            {
                var s = Math.Clamp((int)MathF.Round(x[from - start + i] * 32768), short.MinValue, short.MaxValue);
                BinaryPrimitives.WriteInt16LittleEndian(bytes.AsSpan(i * 2), (short)s);
            }
            output.Write(bytes);
        }
        output.Flush(flushToDisk: true);
        return count;
    }
}

/// <summary>
/// The softened copies. They are in Lectern's own folder and not beside the recordings, where the transcriber would take
/// one for another lecture and OneDrive would store it. The recording's .capture.json, which goes wherever the recording
/// goes, says which copy is its own.
/// </summary>
public sealed class SoftenedCopies(Func<LecternPaths> where, ISoundEncoder encoder)
{
    const string Field = CaptureFile.Key.Softened;
    readonly Lock _gate = new();
    readonly Queue<Action> _jobs = new();
    bool _running;
    int _working;

    internal Func<string, long> FreeBytes = folder => new DriveInfo(Path.GetPathRoot(folder)!).AvailableFreeSpace;

    public string Folder => Path.Combine(where().Support, "Softened");

    /// <summary>As the Mac writes them.</summary>
    public static string NewId() => Guid.NewGuid().ToString("D").ToUpperInvariant();

    /// <summary>Copies being made, or waiting for it.</summary>
    public int Working => Volatile.Read(ref _working);

    /// <summary>One was finished or given up. From the background thread.</summary>
    public event Action? Done;

    /// <summary>
    /// Takes the lossless recording once its m4a is saved, instead of deleting it. When it cannot be moved because another
    /// program holds it, it is copied, and the caller deletes the original. False when the disk is nearly full: then its
    /// room is needed for what is saved next.
    /// </summary>
    public bool Take(string wav, string id)
    {
        string? from = null, part = null;
        try
        {
            var folder = Path.GetFullPath(Folder);
            Directory.CreateDirectory(folder);
            if (FreeBytes(folder) < 1_000_000_000) return false;
            var taken = Path.Combine(folder, id + ".wav");
            // Which meetings folder the recording is in: only while that is the one of now can Tidy judge the copy.
            from = Path.Combine(folder, id + ".from");
            File.WriteAllText(from, Path.GetFullPath(where().Meetings));
            try { File.Move(wav, taken); }
            catch (Exception e) when (Files.IsBusy(e) && e is not (FileNotFoundException or DirectoryNotFoundException))
            {
                part = taken + ".part";
                File.Copy(wav, part, overwrite: true);
                Files.Retry(() => File.Move(part, taken));
            }
            return true;
        }
        catch (Exception e) when (Files.IsBusy(e) || e is ArgumentException)
        {
            Delete(part);
            Delete(from);
            return false;
        }
    }

    /// <summary>Makes the copy of a taken recording in the background, one after another.</summary>
    public void Make(string id, IReadOnlyList<double> keys)
    {
        double[] times = [.. keys];
        Interlocked.Increment(ref _working);
        Queue(() =>
        {
            try { MakeNow(id, times); }
            finally
            {
                Interlocked.Decrement(ref _working);
                try { Done?.Invoke(); }
                catch (Exception e) { Log.Write($"could not show that the typing was softened: {e.Message}"); }
            }
        });
    }

    void MakeNow(string id, double[] keys)
    {
        string? source = null, soft = null, part = null, from = null;
        var made = false;
        try
        {
            var folder = Folder;
            source = Path.Combine(folder, id + ".wav");
            soft = Path.Combine(folder, id + ".soft.wav");
            part = Path.Combine(folder, id + ".part.m4a");
            from = Path.Combine(folder, id + ".from");
            var clicks = new ClickSoftener().Soften(source, keys, soft);
            if (clicks > 0)
            {
                if (!encoder.ToM4a(soft, part, CancellationToken.None)) throw new IOException("the copy could not be saved");
                var copy = Path.Combine(folder, id + ".m4a");
                Files.Retry(() => File.Move(part, copy, overwrite: true));
                made = true;
            }
            Log.Write($"softened {clicks} clicks near {keys.Length} key presses and releases");
        }
        catch (Exception e) { Log.Write($"could not soften the typing: {e.Message}"); }
        finally
        {
            Delete(source);
            Delete(soft);
            Delete(part);
            if (!made) Delete(from);
        }
    }

    /// <summary>The softened copy of a recording, or null.</summary>
    public string? CopyOf(string audio)
    {
        try
        {
            var folder = Folder;
            if (!Directory.Exists(folder) || IdIn(Files.ReadObject(RecordingFiles.Beside(audio, CaptureFile.Ending))) is not { } id) return null;
            var copy = Path.Combine(folder, id + ".m4a");
            return File.Exists(copy) ? copy : null;
        }
        catch (Exception e) when (Files.IsBusy(e) || e is ArgumentException) { return null; }
    }

    static string? IdIn(System.Text.Json.Nodes.JsonObject? capture) =>
        capture?[Field] is System.Text.Json.Nodes.JsonValue value && value.TryGetValue(out string? text) && Guid.TryParseExact(text, "D", out var id)
            ? id.ToString("D").ToUpperInvariant() : null;

    /// <summary>
    /// Deletes what a crash left, and copies whose recording is gone. When it can't read every recording's file, it deletes
    /// no copy: OneDrive may be offline, or the folder on a disk that is not connected. Copies from another meetings folder
    /// stay as well, because transcribed recordings stay in the old one.
    /// </summary>
    public void Tidy(DateTime launched) => Queue(() =>
    {
        try { TidyNow(launched.ToUniversalTime()); }
        catch (Exception e) { Log.Write($"could not tidy the softened copies: {e.Message}"); }
    });

    void TidyNow(DateTime launched)
    {
        var folder = Folder;
        if (!Directory.Exists(folder)) return;
        bool Old(string file) => File.GetLastWriteTimeUtc(file) < launched;
        var meetings = Path.GetFullPath(where().Meetings);
        var copies = new List<(string Id, string File)>();
        foreach (var file in Directory.GetFiles(folder))
        {
            // Only what this class made: an id and one of its endings.
            var name = Path.GetFileName(file);
            if (name.Length < 37 || !Guid.TryParseExact(name[..36], "D", out _) || !Old(file)) continue;
            var id = name[..36];
            var end = name[36..];
            if (end is ".wav" or ".soft.wav" || (end.StartsWith('.') && (end == ".part.m4a" || end.EndsWith(".part")))) Delete(file);
            else if (end == ".m4a" && IsFrom(Path.Combine(folder, id + ".from"), meetings)) copies.Add((id, file));
            // Its copy was never made.
            else if (end == ".from" && !File.Exists(Path.Combine(folder, id + ".m4a"))) Delete(file);
        }
        if (copies.Count == 0) return;

        var used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var seen = 0;
        try
        {
            var all = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = false, AttributesToSkip = 0 };
            foreach (var capture in Directory.EnumerateFiles(meetings, "*", all))
            {
                const string suffix = CaptureFile.Ending;
                if (!capture.EndsWith(suffix, StringComparison.OrdinalIgnoreCase)) continue;
                seen++;
                System.Text.Json.Nodes.JsonObject? json = null;
                try { json = System.Text.Json.Nodes.JsonNode.Parse(Files.ReadText(capture)) as System.Text.Json.Nodes.JsonObject; }
                catch (System.Text.Json.JsonException) { }   // read, but it names no copy
                var audio = capture[..^suffix.Length];
                if (IdIn(json) is { } id && new[] { ".m4a", ".caf", ".wav" }.Any(e => File.Exists(audio + e))) used.Add(id);
            }
        }
        catch (Exception e) when (Files.IsBusy(e)) { return; }
        if (seen == 0) return;
        foreach (var (id, file) in copies)
        {
            if (used.Contains(id)) continue;
            Delete(file);
            if (!File.Exists(file)) Delete(Path.Combine(folder, id + ".from"));
        }
    }

    static bool IsFrom(string from, string meetings)
    {
        try
        {
            return string.Equals(Path.TrimEndingDirectorySeparator(Files.ReadText(from).Trim()), Path.TrimEndingDirectorySeparator(meetings),
                OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);
        }
        catch (Exception e) when (Files.IsBusy(e)) { return false; }
    }

    static void Delete(string? file)
    {
        if (file is null) return;
        try { File.Delete(file); }
        catch (Exception e) when (Files.IsBusy(e)) { }   // the next Tidy takes it
    }

    /// <summary>One thread at a time, below the others: a recording may be running.</summary>
    void Queue(Action job)
    {
        lock (_gate)
        {
            _jobs.Enqueue(job);
            if (_running) return;
            _running = true;
        }
        new Thread(() =>
        {
            while (true)
            {
                Action? next;
                lock (_gate)
                {
                    if (!_jobs.TryDequeue(out next)) { _running = false; return; }
                }
                next();
            }
        })
        { IsBackground = true, Name = "Lectern click softener", Priority = ThreadPriority.BelowNormal }.Start();
    }
}
