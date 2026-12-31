using System.Buffers.Binary;
using System.Diagnostics;

namespace Lectern.Core;

/// <summary>A sound file in place of a microphone, for tests and for PCs without one. Silence follows its end.</summary>
public sealed class FileCapture(string file, bool fast = false) : ICapture
{
    readonly CancellationTokenSource _stop = new();
    Thread? _thread;

    public string Name => $"File: {Path.GetFileName(file)}";
    public bool CanPause => false;

    public void Start(SoundHandler heard, Action<Exception?> ended)
    {
        var sound = Read(file);
        _thread = new Thread(() =>
        {
            var clock = Stopwatch.StartNew();
            const int piece = Wav.Rate / 100;
            var quiet = new short[piece];
            for (long at = 0; !_stop.IsCancellationRequested; at += piece)
            {
                heard(at + piece <= sound.Length ? sound.AsSpan((int)at, piece) : quiet);
                var ahead = (at + piece) * 1000 / Wav.Rate - clock.ElapsedMilliseconds;
                if (ahead > 0 && !(fast && at < sound.Length)) _stop.Token.WaitHandle.WaitOne((int)Math.Min(ahead, 50));
            }
        }) { IsBackground = true, Name = "Lectern file microphone" };
        _thread.Start();
    }

    /// <summary>A .wav of 16 bits. Other rates and channels are made to fit, well enough for a test.</summary>
    internal static short[] Read(string path)
    {
        var all = File.ReadAllBytes(path);
        if (all.Length < 12 || !all.AsSpan(0, 4).SequenceEqual("RIFF"u8)) throw new InvalidOperationException($"{Path.GetFileName(path)} is no .wav file.");
        int channels = 0, rate = 0;
        for (var at = 12; at + 8 <= all.Length;)
        {
            var size = (int)Math.Min(BinaryPrimitives.ReadUInt32LittleEndian(all.AsSpan(at + 4)), (uint)(all.Length - at - 8));
            var body = all.AsSpan(at + 8, size);
            if (all.AsSpan(at, 4).SequenceEqual("fmt "u8))
            {
                channels = BinaryPrimitives.ReadUInt16LittleEndian(body[2..]);
                rate = BinaryPrimitives.ReadInt32LittleEndian(body[4..]);
                if (BinaryPrimitives.ReadUInt16LittleEndian(body[14..]) != 16) throw new InvalidOperationException($"{Path.GetFileName(path)} has no 16-bit sound.");
            }
            else if (all.AsSpan(at, 4).SequenceEqual("data"u8) && channels > 0)
            {
                var frames = size / 2 / channels;
                var sound = new short[(int)((long)frames * Wav.Rate / rate)];
                for (var i = 0; i < sound.Length; i++) sound[i] = BinaryPrimitives.ReadInt16LittleEndian(body[((int)((long)i * rate / Wav.Rate) * channels * 2)..]);
                return sound;
            }
            at += 8 + size + (size & 1);
        }
        throw new InvalidOperationException($"{Path.GetFileName(path)} has no sound.");
    }

    public void Dispose()
    {
        _stop.Cancel();
        if (_thread is { } t && t != Thread.CurrentThread) t.Join(2000);
    }
}

public sealed class FileDevices(string file) : ISoundDevices
{
    public IReadOnlyList<Microphone> Microphones() => [new("file-mic", $"File: {Path.GetFileName(file)}", "USB")];
    public IReadOnlyList<AudioSource> Apps() => [];
    public ICapture OpenMicrophone(string id) => new FileCapture(file, Environment.GetEnvironmentVariable("LECTERN_FILE_MIC_FAST") == "1");
    public ICapture OpenApp(string id) => throw new InvalidOperationException("There is no app to record in this test.");
}

/// <summary>ffmpeg makes the m4a, as on the Mac: AAC, one channel, in the quality of Settings.</summary>
public sealed class FfmpegEncoder(Func<string> ffmpeg, IChildProcesses? children = null, Func<int>? bitRate = null) : ISoundEncoder
{
    public bool ToM4a(string wav, string m4a, CancellationToken stop)
    {
        var tool = ffmpeg();
        if (Path.IsPathRooted(tool) && !File.Exists(tool)) return false;
        var info = new ProcessStartInfo(tool) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardError = true, RedirectStandardInput = true };
        // ignore_length: the header of a recording that was cut off can be behind what is in the file.
        foreach (var a in new[] { "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-ignore_length", "1", "-f", "wav", "-i", wav,
            "-map", "0:a:0", "-c:a", "aac", "-b:a", $"{(bitRate?.Invoke() ?? 96_000) / 1000}k", "-ac", "1", "-movflags", "+faststart", "-f", "mp4", m4a }) info.ArgumentList.Add(a);
        try
        {
            using var p = Process.Start(info)!;
            children?.Adopt(p);
            var said = p.StandardError.ReadToEndAsync(CancellationToken.None);
            using (stop.Register(() => { try { p.Kill(); } catch (InvalidOperationException) { } })) p.WaitForExit();
            if (p.ExitCode == 0) return true;
            Log.Write($"record: ffmpeg made no m4a ({p.ExitCode}): {said.Result.Trim()}");
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException || Files.IsBusy(e)) { Log.Write($"record: ffmpeg did not start: {e.Message}"); }
        return false;
    }
}
