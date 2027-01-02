namespace Lectern.Core;

/// <summary>An m4a that is made from sound handed over bit by bit. It is byte for byte what ToM4a makes of the whole.</summary>
public interface IEarlyEncoding : IDisposable
{
    /// <summary>False when the settings or the encoder are no longer those it began with.</summary>
    bool Same { get; }
    /// <summary>The next bytes of the .wav, behind its header. Throws when the encoder has ended or takes nothing any more.</summary>
    void Add(byte[] sound, int count);
    /// <summary>Somebody waits for it now.</summary>
    void Hurry();
    /// <summary>There is no more. True when it ended well.</summary>
    bool End();
    /// <summary>From any thread, at any time. What the others do then fails.</summary>
    void Kill();
}

/// <summary>
/// Makes the m4a of a recording while it runs, so that nobody waits for it at Stop. Only while the PC is plugged in: on
/// battery it rests, and goes on where it was. It reads the .wav behind the writer and never touches it, and the .wav
/// stays until the m4a is whole. Whatever goes wrong here, the m4a is made at Stop as if this had never been.
/// </summary>
public sealed class EarlyM4a : IDisposable
{
    /// <summary>In the work folder, which only Lectern reads. No start of Lectern ever takes one for a recording.</summary>
    public const string Ending = ".early.m4a";
    /// <summary>With less room, in seconds of sound, all of it is for the recording itself.</summary>
    const double LeastRoom = 20 * 60;
    const int Block = 256 << 10;   // under three seconds of sound

    readonly string _wav, _file;
    readonly Func<long> _written;
    readonly ISoundEncoder _encoder;
    readonly Func<bool> _pluggedIn;
    readonly Func<double> _room;
    readonly TimeSpan _every;
    readonly double _from;
    readonly Thread _thread;
    readonly Lock _gate = new();
    readonly AutoResetEvent _wake = new(false);
    IEarlyEncoding? _encoding;
    volatile bool _finish, _dropped;
    bool _whole;

    /// <param name="written">How many bytes of sound are in the .wav for good.</param>
    /// <param name="room">Seconds of sound that still fit on the disk.</param>
    /// <param name="from">A recording shorter than this, in seconds, is made at Stop.</param>
    public EarlyM4a(string wav, Func<long> written, ISoundEncoder encoder, Func<bool> pluggedIn, Func<double> room, TimeSpan every, double from)
    {
        (_wav, _file, _written, _encoder, _pluggedIn, _room, _every, _from) = (wav, FileOf(wav), written, encoder, pluggedIn, room, every, from);
        // Not below normal. On a PC whose cores are all busy, Windows gives such a thread no time for seconds on end, and then the
        // sound thread waits for it: for a lock that both take, or for a garbage collection. ffmpeg does the work, and is idle.
        _thread = new Thread(Run) { IsBackground = true, Name = "Lectern early m4a" };
        _thread.Start();
    }

    public static string FileOf(string wav) => RecordingFiles.Beside(wav, Ending);

    void Run()
    {
        FileStream? sound = null;
        try
        {
            var block = new byte[Block];
            while (true)
            {
                if (!_finish) _wake.WaitOne(_every);
                if (_dropped) return;
                var last = _finish;
                if (last && _encoding is null) return;
                if (!last)
                {
                    if (_written() < _from * Wav.BytesPerSecond || !_pluggedIn()) continue;
                    if (_room() < LeastRoom) { Log.Write("record: little room on the disk, so the m4a is made at the end"); return; }
                }
                if (_encoding is null && !Begin()) return;
                if (!_encoding!.Same) { Log.Write("record: the sound quality was changed, so the m4a is made at the end"); return; }
                if (sound is null)
                {
                    sound = new FileStream(_wav, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, bufferSize: 0);
                    sound.Position = Wav.HeaderBytes;
                }
                // While it records, only what the writer has done with: a piece that a full disk broke off is written again.
                var until = last ? sound.Length : Wav.HeaderBytes + _written();
                while (sound.Position < until && !_dropped && (last || !_finish && _pluggedIn()))
                {
                    var read = sound.Read(block, 0, (int)Math.Min(block.Length, until - sound.Position));
                    if (read == 0) throw new EndOfStreamException("The recording is shorter than it was.");
                    _encoding.Add(block, read);
                }
                if (!last) continue;
                _whole = !_dropped && sound.Position == sound.Length && _encoding.Same && _encoding.End()
                    && Math.Abs(RecordingFiles.Mp4Seconds(_file) - Wav.Seconds(_wav)) < 0.1;
                if (!_whole && !_dropped) Log.Write("record: the m4a made while it recorded is not whole, so it is made again");
                return;
            }
        }
        catch (Exception e) { if (!_dropped) Log.Write($"record: no m4a while it records: {e.Message}"); }   // a thread that throws ends the process, and the recording with it
        finally
        {
            sound?.Dispose();
            IEarlyEncoding? done;
            lock (_gate) (done, _encoding) = (_encoding, null);
            done?.Kill();
            done?.Dispose();
            if (!_whole) Delete(_file);
        }
    }

    bool Begin()
    {
        var made = _encoder.Begin(_file);
        if (made is null) return false;
        lock (_gate)
        {
            _encoding = made;
            if (_finish) made.Hurry();
            return !_dropped;   // else it is killed on the way out
        }
    }

    /// <summary>The recording is closed. Waits for the rest. True: the m4a is at FileOf, and the caller's. Else make one.</summary>
    public bool Finish(CancellationToken stop)
    {
        lock (_gate) { _finish = true; _encoding?.Hurry(); }
        _wake.Set();
        using (stop.Register(Drop)) _thread.Join();
        return _whole;
    }

    /// <summary>It is not wanted any more. Does not wait.</summary>
    public void Drop()
    {
        lock (_gate) { _dropped = true; _encoding?.Kill(); }
        _wake.Set();
    }

    /// <summary>Nothing of it stays in the work folder.</summary>
    public void Dispose()
    {
        Drop();
        if (_thread.Join(5000)) Delete(_file);   // else the next start does
    }

    /// <summary>What a crash left when the recording itself is gone.</summary>
    public static void Tidy(string folder)
    {
        try
        {
            if (!Directory.Exists(folder)) return;
            foreach (var file in Directory.GetFiles(folder, "*" + Ending))
                if (!File.Exists(file[..^Ending.Length] + ".wav")) Delete(file);
        }
        catch (Exception e) when (Files.IsBusy(e)) { }
    }

    internal static void Delete(string file)
    {
        try { File.Delete(file); } catch (Exception e) when (Files.IsBusy(e)) { }
    }
}
