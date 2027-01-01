using System.ComponentModel;
using System.Diagnostics;

namespace Lectern.Core;

// The m4a that is made while the recording runs: the same ffmpeg with the same wishes, fed through a pipe.
public sealed partial class FfmpegEncoder
{
    int Rate => bitRate?.Invoke() ?? 96_000;

    /// <summary>One list for both ways, or the files would not be the same.</summary>
    static ProcessStartInfo Start(string tool, string from, string m4a, int rate)
    {
        var info = new ProcessStartInfo(tool) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardError = true, RedirectStandardInput = true };
        // ignore_length: the header of a recording that was cut off can be behind what is in the file.
        foreach (var a in new[] { "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-ignore_length", "1", "-f", "wav", "-i", from,
            "-map", "0:a:0", "-c:a", "aac", "-b:a", $"{rate / 1000}k", "-ac", "1", "-movflags", "+faststart", "-f", "mp4", m4a }) info.ArgumentList.Add(a);
        return info;
    }

    /// <summary>What decides the bytes of the m4a, beside the sound.</summary>
    string Recipe()
    {
        var tool = ffmpeg();
        var file = new FileInfo(tool);
        return $"{tool} {(file.Exists ? $"{file.Length} {file.LastWriteTimeUtc.Ticks}" : "")} {Rate}";
    }

    public IEarlyEncoding? Begin(string m4a)
    {
        var tool = ffmpeg();
        if (Path.IsPathRooted(tool) && !File.Exists(tool)) return null;
        var recipe = Recipe();
        var started = Process.Start(Start(tool, "pipe:0", m4a, Rate))!;
        try
        {
            children?.Adopt(started);
            // Behind everything else on the PC, the live draft too. When Windows refuses, nothing is made early.
            started.PriorityClass = ProcessPriorityClass.Idle;
            var early = new Early(started, () => Recipe() == recipe);
            var head = Wav.Header(0);
            early.Add(head, head.Length);
            return early;
        }
        catch
        {
            try { started.Kill(); } catch (Exception e) when (e is InvalidOperationException or Win32Exception) { }
            started.Dispose();
            throw;
        }
    }

    sealed class Early(Process ffmpeg, Func<bool> same) : IEarlyEncoding
    {
        /// <summary>Of looks, four a second, so that the time a PC sleeps does not count.</summary>
        const int Patience = 5 * 60 * 4, PatienceAtTheEnd = 20 * 4, MostAtTheEnd = 2 * 60 * 4;

        readonly Task<string> _said = ffmpeg.StandardError.ReadToEndAsync(CancellationToken.None);
        volatile bool _hurry;

        public bool Same => same();

        public void Add(byte[] sound, int count) => Wait(ffmpeg.StandardInput.BaseStream.WriteAsync(sound, 0, count));

        /// <summary>A write into the pipe of a program that hangs never comes back. A busy PC gives it no time for a while.</summary>
        void Wait(Task work)
        {
            var (looks, hurried) = (0, _hurry);
            while (Task.WaitAny([work], 250) < 0)
            {
                if (_hurry != hurried) (looks, hurried) = (0, _hurry);
                if (++looks > (hurried ? PatienceAtTheEnd : Patience)) throw new TimeoutException("ffmpeg takes no more sound.");
            }
            work.GetAwaiter().GetResult();
        }

        public void Hurry()
        {
            _hurry = true;
            try { ffmpeg.PriorityClass = ProcessPriorityClass.Normal; }
            catch (Exception e) when (e is InvalidOperationException or Win32Exception) { }   // it has ended, and that is noticed
        }

        public bool End()
        {
            Wait(Task.Run(ffmpeg.StandardInput.Close));
            var (used, quiet) = (TimeSpan.Zero, 0);
            for (var looks = 0; !ffmpeg.WaitForExit(250); looks++)
            {
                ffmpeg.Refresh();
                var now = ffmpeg.TotalProcessorTime;
                (used, quiet) = (now, now == used ? quiet + 1 : 0);
                if (quiet > PatienceAtTheEnd || looks > MostAtTheEnd) throw new TimeoutException("ffmpeg does not end.");
            }
            if (ffmpeg.ExitCode == 0) return true;
            Log.Write($"record: ffmpeg made no m4a ({ffmpeg.ExitCode}): {_said.Result.Trim()}");
            return false;
        }

        public void Kill()
        {
            try { if (!ffmpeg.HasExited) ffmpeg.Kill(); } catch (Exception e) when (e is InvalidOperationException or Win32Exception) { }
        }

        /// <summary>After this its file can be deleted.</summary>
        public void Dispose()
        {
            try { ffmpeg.WaitForExit(3000); } catch (Exception e) when (e is InvalidOperationException or Win32Exception) { }
            ffmpeg.Dispose();
        }
    }
}
