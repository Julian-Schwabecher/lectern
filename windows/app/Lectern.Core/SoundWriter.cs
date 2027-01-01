using System.Buffers.Binary;
using System.Runtime.InteropServices;

namespace Lectern.Core;

/// <summary>48 kHz, one channel, 16 bits: what a recording is while it runs. Two hours are 690 MB.</summary>
public static class Wav
{
    public const int Rate = 48_000, BytesPerSecond = Rate * 2, HeaderBytes = 44;

    public static byte[] Header(long dataBytes)
    {
        // Longer than 12 hours: the sizes no longer fit, and ffmpeg reads to the end of the file anyway.
        var data = (uint)Math.Min(dataBytes, uint.MaxValue - 36 - 1);
        var h = new byte[HeaderBytes];
        "RIFF"u8.CopyTo(h);
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(4), data + 36);
        "WAVEfmt "u8.CopyTo(h.AsSpan(8));
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(16), 16);
        BinaryPrimitives.WriteUInt16LittleEndian(h.AsSpan(20), 1);
        BinaryPrimitives.WriteUInt16LittleEndian(h.AsSpan(22), 1);
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(24), Rate);
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(28), BytesPerSecond);
        BinaryPrimitives.WriteUInt16LittleEndian(h.AsSpan(32), 2);
        BinaryPrimitives.WriteUInt16LittleEndian(h.AsSpan(34), 16);
        "data"u8.CopyTo(h.AsSpan(36));
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(40), data);
        return h;
    }

    /// <summary>By the length of the file, not by its header: a power cut can leave the header behind.</summary>
    public static double Seconds(string path)
    {
        try { return Math.Max(0, new FileInfo(path).Length - HeaderBytes) / (double)BytesPerSecond; }
        catch (Exception e) when (Files.IsBusy(e)) { return 0; }
    }

    /// <summary>Brings the header in line with what is in the file after a crash. The sound is not touched.</summary>
    public static void Repair(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.Read);
        var data = (file.Length - HeaderBytes) & ~1L;
        if (data <= 0) return;
        file.Write(Header(data));
        file.Flush(flushToDisk: true);
    }
}

/// <summary>
/// Writes a recording as it is heard. The sound waits in memory while the disk is slow or full, so a virus scanner, a disk
/// that wakes up or a few minutes without room cost nothing. The file is readable at any moment.
/// </summary>
public sealed class SoundWriter : IDisposable
{
    /// <summary>23 minutes of sound can wait for the disk.</summary>
    const long MostWaiting = 128L << 20;

    readonly FileStream _file;
    readonly Thread _thread;
    readonly Lock _gate = new();
    readonly Queue<byte[]> _waiting = new();
    readonly AutoResetEvent _more = new(false);
    long _waitingBytes, _written, _heard, _lost;
    bool _closing;
    string? _fault;

    public string FilePath { get; }

    public SoundWriter(string path) : this(path, new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read, bufferSize: 0)) { }

    internal SoundWriter(string path, FileStream file)
    {
        FilePath = path;
        _file = file;
        _file.Write(Wav.Header(0));
        _file.Flush(flushToDisk: true);
        _thread = new Thread(Run) { IsBackground = true, Name = "Lectern sound writer", Priority = ThreadPriority.AboveNormal };
        _thread.Start();
    }

    /// <summary>How long the recording is, with what still waits for the disk.</summary>
    public double Seconds => (double)Interlocked.Read(ref _heard) / Wav.Rate;
    /// <summary>Bytes of sound that are in the file and stay as they are.</summary>
    public long Written { get { lock (_gate) return _written; } }
    public double SecondsLost => (double)Interlocked.Read(ref _lost) / Wav.Rate;
    /// <summary>Why the disk does not take the sound at the moment.</summary>
    public string? Fault { get { lock (_gate) return _fault; } }

    /// <summary>From the thread of the sound card: it only copies.</summary>
    public void Add(ReadOnlySpan<short> samples)
    {
        if (samples.IsEmpty) return;
        var bytes = MemoryMarshal.AsBytes(samples).ToArray();
        lock (_gate)
        {
            if (_closing) return;
            if (_waitingBytes + bytes.Length > MostWaiting) { Interlocked.Add(ref _lost, samples.Length); return; }
            _waiting.Enqueue(bytes);
            _waitingBytes += bytes.Length;
            Interlocked.Add(ref _heard, samples.Length);
        }
        _more.Set();
    }

    void Run()
    {
        var synced = Environment.TickCount64;
        var giveUp = long.MaxValue;
        while (true)
        {
            byte[]? next;
            bool closing;
            lock (_gate) { _waiting.TryPeek(out next); closing = _closing; }
            if (next is null)
            {
                if (closing) break;
                _more.WaitOne(500);
                continue;
            }
            try
            {
                // Everything that waits, in one go: a sound card hands over a hundred pieces a second.
                byte[] all;
                int pieces;
                lock (_gate)
                {
                    pieces = 0;
                    var size = 0;
                    foreach (var piece in _waiting) { if (size > 0 && size + piece.Length > 1 << 20) break; size += piece.Length; pieces++; }
                    all = new byte[size];
                    var at = 0;
                    foreach (var piece in _waiting.Take(pieces)) { piece.CopyTo(all, at); at += piece.Length; }
                }
                _file.Position = Wav.HeaderBytes + _written;   // behind the last piece that went well
                _file.Write(all);
                _file.Position = 0;
                _file.Write(Wav.Header(_written + all.Length));
                lock (_gate)
                {
                    for (var i = 0; i < pieces; i++) _waitingBytes -= _waiting.Dequeue().Length;
                    _written += all.Length;
                    _fault = null;
                }
                // What Windows has not put on the disk yet is lost in a power cut: two seconds at most.
                if (Environment.TickCount64 - synced > 2000) { _file.Flush(flushToDisk: true); synced = Environment.TickCount64; }
            }
            catch (Exception e) when (Files.IsBusy(e))
            {
                lock (_gate) _fault = e.Message;
                if (closing)
                {
                    if (giveUp == long.MaxValue) giveUp = Environment.TickCount64 + 10_000;
                    if (Environment.TickCount64 > giveUp) break;
                }
                Thread.Sleep(closing ? 200 : 1000);
            }
        }
    }

    /// <summary>Everything heard is in the file afterwards. False when the disk did not take all of it.</summary>
    public bool Close()
    {
        lock (_gate) _closing = true;
        _more.Set();
        _thread.Join();
        bool whole;
        lock (_gate)
        {
            whole = _waiting.Count == 0;
            Interlocked.Add(ref _lost, _waitingBytes / 2);
            _waiting.Clear();
            _waitingBytes = 0;
        }
        try { _file.Flush(flushToDisk: true); } catch (Exception e) when (Files.IsBusy(e)) { whole = false; }
        try { _file.Dispose(); } catch (Exception e) when (Files.IsBusy(e)) { whole = false; }
        return whole;
    }

    public void Dispose() { if (!_closing) Close(); _more.Dispose(); }
}

/// <summary>How loud it is, in dB below full scale: now, and the loudest since somebody last looked.</summary>
public sealed class SoundLevel(TimeProvider clock)
{
    readonly Lock _gate = new();
    double _last = -160, _loudest = double.NaN;
    long _at = clock.GetTimestamp();

    /// <summary>How long nothing has come, not even silence.</summary>
    public TimeSpan Gap { get { lock (_gate) return clock.GetElapsedTime(_at); } }
    public double Now { get { lock (_gate) return clock.GetElapsedTime(_at) < TimeSpan.FromSeconds(1) ? _last : -160; } }

    public void Heard(ReadOnlySpan<short> samples)
    {
        var peak = 0;
        foreach (var s in samples) peak = Math.Max(peak, Math.Abs((int)s));
        var db = peak == 0 ? -160 : 20 * Math.Log10(peak / 32768.0);
        lock (_gate)
        {
            _last = db;
            _at = clock.GetTimestamp();
            _loudest = double.IsNaN(_loudest) ? db : Math.Max(_loudest, db);
        }
    }

    public double Take()
    {
        var now = Now;
        lock (_gate)
        {
            var db = double.IsNaN(_loudest) ? now : _loudest;
            _loudest = double.NaN;
            return db;
        }
    }
}
