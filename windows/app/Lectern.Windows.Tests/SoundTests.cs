using System.Diagnostics;
using System.Runtime.InteropServices;
using Lectern.Core;
using Lectern.Windows;
using Xunit;

/// <summary>Alone, after all other tests: beside the ones that read pictures, a busy PC leaves gaps in the sound.</summary>
[CollectionDefinition("Sound", DisableParallelization = true)]
public class SoundAlone;

/// <summary>With LECTERN_TEST_SOUND=1 on a PC that has a sound card whose output comes back as a microphone, as VB-CABLE does.</summary>
[Collection("Sound")]
public class SoundTests
{
    static bool HasSound => Environment.GetEnvironmentVariable("LECTERN_TEST_SOUND") == "1";

    [DllImport("winmm.dll", CharSet = CharSet.Unicode)] static extern bool PlaySoundW(string file, nint module, uint flags);

    static string Tone(int seconds, double hz)
    {
        var path = Path.Combine(Path.GetTempPath(), $"lectern-tone-{Guid.NewGuid():N}.wav");
        var sound = new short[seconds * Wav.Rate];
        for (var i = 0; i < sound.Length; i++) sound[i] = (short)(12000 * Math.Sin(i * 2 * Math.PI * hz / Wav.Rate));
        using var w = new SoundWriter(path);
        w.Add(sound);
        return path;
    }

    static (double Seconds, double Hz, double Level) Listen(ICapture capture, Action play, int milliseconds)
    {
        var heard = new List<short>();
        Exception? error = null;
        using (capture)
        {
            capture.Start(s => { lock (heard) heard.AddRange(s); }, e => error = e);
            play();
            Thread.Sleep(milliseconds);
        }
        Assert.Null(error);
        // The last second: crossings of zero give the pitch.
        var all = heard.ToArray();
        var last = all.AsSpan(Math.Max(0, all.Length - Wav.Rate));
        var crossings = 0;
        var peak = 0;
        for (var i = 1; i < last.Length; i++) { if (last[i - 1] < 0 && last[i] >= 0) crossings++; peak = Math.Max(peak, Math.Abs((int)last[i])); }
        return (all.Length / (double)Wav.Rate, crossings, peak / 32768.0);
    }

    [Fact]
    public void DevicesAreListedWithoutAnError()
    {
        _ = new WasapiDevices().Microphones();
        _ = new WasapiDevices().Apps();
    }

    [Fact]
    public void AMicrophoneIsHeard()
    {
        if (!HasSound) return;
        var devices = new WasapiDevices();
        var mic = Assert.Single(devices.Microphones(), m => m.Name.Contains("CABLE Output"));
        var tone = Tone(8, 440);
        var (seconds, hz, level) = Listen(devices.OpenMicrophone(mic.Id), () => PlaySoundW(tone, 0, 0x20001), 5000);
        PlaySoundW(null!, 0, 0);
        Assert.InRange(seconds, 4.3, 5.6);
        Assert.InRange(hz, 430, 450);
        Assert.True(level > 0.05, $"level {level}");
    }

    [Fact]
    public void TheLevelOfAMicrophoneCanBeSet()
    {
        if (!HasSound) return;
        var devices = new WasapiDevices();
        var id = devices.Microphones()[0].Id;
        if (devices.Volume(id) is not { } before) return;   // it has none
        try
        {
            devices.SetVolume(id, 0.4);
            Assert.InRange(devices.Volume(id)!.Value, 0.38, 0.42);
        }
        finally { devices.SetVolume(id, before); }
    }

    [Fact]
    public void SoundComesWithItsTime()
    {
        if (!HasSound) return;
        var devices = new WasapiDevices();
        using var capture = devices.OpenMicrophone(devices.Microphones()[0].Id);
        var late = new List<double>();
        capture.Start(_ => { if (capture.HeardAt is { } at) lock (late) late.Add((double)Stopwatch.GetTimestamp() / Stopwatch.Frequency - at); }, _ => { });
        Thread.Sleep(1500);
        lock (late)
        {
            Assert.NotEmpty(late);
            Assert.All(late, l => Assert.InRange(l, -0.05, 1));
        }
    }

    [Fact]
    public void OnlyTheChosenAppIsHeard()
    {
        if (!HasSound) return;
        using var player = Player(Tone(20, 600));
        PlaySoundW(Tone(20, 1500), 0, 0x20009);   // this process plays something else, louder than nothing
        Thread.Sleep(2500);
        try
        {
            var devices = new WasapiDevices();
            Assert.Contains(devices.Apps(), a => a.Id.StartsWith($"app:{player.Id}:"));
            var (seconds, hz, level) = Listen(devices.OpenApp($"app:{player.Id}:powershell"), () => { }, 5000);
            Assert.InRange(seconds, 4.0, 5.6);
            Assert.InRange(hz, 585, 615);
            Assert.True(level > 0.05, $"level {level}");
        }
        finally { player.Kill(true); PlaySoundW(null!, 0, 0); }
    }

    static Process Player(string file) => Process.Start(new ProcessStartInfo("powershell")
    { ArgumentList = { "-NoProfile", "-Command", $"(New-Object Media.SoundPlayer '{file}').PlaySync(); Start-Sleep 60" }, UseShellExecute = false, CreateNoWindow = true })!;

    [Fact]
    public void AnAppThatEndsIsSaid()
    {
        if (!HasSound) return;
        using var player = Player(Tone(20, 600));
        Thread.Sleep(2500);
        using var ended = new ManualResetEventSlim();
        using var capture = new WasapiDevices().OpenApp($"app:{player.Id}:powershell");
        capture.Start(_ => { }, _ => ended.Set());
        player.Kill(true);
        Assert.True(ended.Wait(5000));
    }
}
