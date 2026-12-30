using System.Diagnostics;
using System.IO;
using Lectern.Core;
using Lectern.Windows;

namespace Lectern.App;

/// <summary>`--selftest [report.txt]`: records from a file, is killed, goes to sleep, and checks that every second is there.
/// Works in a folder of its own. Exit code 0 when all is well.</summary>
static class SelfTest
{
    public static int Run(string? report)
    {
        var root = Directory.CreateTempSubdirectory("lectern-selftest-").FullName;
        var lines = new List<string>();
        var failed = 0;
        void Say(string line) { lock (lines) lines.Add(line); }
        void Check(string what, bool good, string? saw = null) { if (!good) failed++; Say($"{(good ? "ok    " : "FAILED")} {what}{(saw is null ? "" : $": {saw}")}"); }

        // The runtime of the installed app, if there is one: with it the recordings become .m4a.
        Environment.SetEnvironmentVariable("LECTERN_SUPPORT", Path.Combine(root, "support"));
        Environment.SetEnvironmentVariable("MEETINGS_DIR", Path.Combine(root, "Meetings"));
        var paths = PathsOf.Resolve();
        var tone = Path.Combine(root, "tone.wav");
        try
        {
            WriteTone(tone, 60);
            Say($"Windows {Environment.OSVersion.Version}, ffmpeg {(File.Exists(paths.Tool("ffmpeg")) ? "is there" : "is not there: recordings stay .wav")}");
            string[] Sounds() => Directory.Exists(paths.Inbox) ? [.. Directory.GetFiles(paths.Inbox).Where(f => Path.GetExtension(f) is ".m4a" or ".wav").Order()] : [];
            static double Seconds(string file) => Path.GetExtension(file) == ".wav" ? Wav.Seconds(file) : RecordingFiles.Mp4Seconds(file);

            using (var services = LecternServices.Create(new(tone, Test: true)))
            {
                var r = services.Recorder;
                r.StartAsync(new("Physics", null)).Wait();
                Wait(() => r.Status.State != RecorderState.Starting, 20);   // the state follows when the first sound is there
                Check("a recording starts", r.Status.State == RecorderState.Recording, r.Status.Warning);
                Thread.Sleep(3000);
                Check("the level moves", r.Status.Level > 0.3, $"{r.Status.Level:0.00}");
                r.Mark(MarkKind.Matters);
                var saved = r.StopAsync().Result;
                Check("it is saved", saved is not null && Seconds(saved) is > 2.5 and < 5, saved is null ? r.Status.Warning : $"{Path.GetFileName(saved)}, {Seconds(saved):0.0} s");
                Check("with its marks", saved is not null && File.Exists(RecordingFiles.Beside(saved, ".marks.json")));

                r.StartAsync(new("Sleep", null)).Wait();
                Thread.Sleep(2000);
                services.PretendSleep();
                Check("sleep stops the recording", !r.IsRecording);
                Wait(() => r.Status.State == RecorderState.Idle, 60);
                Check("and saves it", Sounds().Any(f => f.Contains("Sleep") && Seconds(f) > 1.5));
            }

            // Lectern is killed in the middle of a recording. Only its last moments may be missing.
            using (var child = Process.Start(new ProcessStartInfo(Environment.ProcessPath!) { ArgumentList = { "--selftest-record", "--file-mic", tone }, UseShellExecute = false })!)
            {
                string? wav = null;
                Wait(() => (wav = Directory.Exists(paths.Work()) ? Directory.GetFiles(paths.Work(), "*.wav").FirstOrDefault() : null) is not null && Wav.Seconds(wav) > 3, 40);
                var heard = wav is null ? 0 : Wav.Seconds(wav);
                child.Kill();
                child.WaitForExit();
                Check("another Lectern records", heard > 3, $"{heard:0.0} s when it was killed");
                using var services = LecternServices.Create(new(tone, Test: true));
                services.Recorder.SaveLeftoversAsync().Wait();
                var saved = Sounds().FirstOrDefault(f => f.Contains("Killed"));
                Check("the next start saves what the killed one heard", saved is not null && Seconds(saved) >= heard - 0.1, saved is null ? "nothing" : $"{Seconds(saved):0.0} s");
                Check("under its class, with its marks", saved is not null && File.Exists(RecordingFiles.Beside(saved, ".marks.json")));
                Check("and nothing stays behind", Directory.GetFiles(paths.Work()).Length == 0, string.Join(", ", Directory.GetFiles(paths.Work()).Select(Path.GetFileName)));
            }

            try
            {
                var devices = new WasapiDevices();
                Say($"       microphones: {string.Join(", ", devices.Microphones().Select(m => $"{m.Name} ({m.Bus})"))}");
                Say($"       apps: {devices.Apps().Count}");
            }
            catch (Exception e) { Check("Windows lists its sound devices", false, e.Message); }
        }
        catch (Exception e) { failed++; Say($"FAILED {e}"); }
        Say(failed == 0 ? "All good." : $"{failed} failed.");
        if (failed > 0 && File.Exists(paths.LogFile())) Say(Files.ReadText(paths.LogFile()));
        if (report is not null) File.WriteAllLines(report, lines);
        try { Directory.Delete(root, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        return failed == 0 ? 0 : 1;
    }

    public static int RecordUntilKilled(string file)
    {
        using var services = LecternServices.Create(new(file, Test: true));
        services.Recorder.StartAsync(new("Killed", null)).Wait();
        Thread.Sleep(1000);
        services.Recorder.Mark(MarkKind.Deadline);
        Thread.Sleep(TimeSpan.FromMinutes(2));   // nobody may be left waiting when the test itself was ended
        return 1;
    }

    static void Wait(Func<bool> done, int seconds) { for (var i = 0; i < seconds * 10 && !done(); i++) Thread.Sleep(100); }

    static void WriteTone(string path, int seconds)
    {
        var sound = new short[seconds * Wav.Rate];
        for (var i = 0; i < sound.Length; i++) sound[i] = (short)(8000 * Math.Sin(i * 2 * Math.PI * 440 / Wav.Rate));
        using var w = new SoundWriter(path);
        w.Add(sound);
    }
}
