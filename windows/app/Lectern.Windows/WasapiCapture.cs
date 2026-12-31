using System.Diagnostics;
using System.Runtime.InteropServices;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>One microphone, or the sound of one app, as 48 kHz mono. Windows converts from what the device has.</summary>
sealed class WasapiCapture(string name, Func<IAudioClient> activate, bool app, Process? watch = null) : ICapture
{
    readonly ManualResetEvent _stop = new(false);
    readonly AutoResetEvent _ready = new(false);
    Thread? _thread;

    public string Name => name;
    public bool CanPause => app;
    public double? HeardAt { get; private set; }

    public void Start(SoundHandler heard, Action<Exception?> ended)
    {
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        // All calls from one thread that belongs to no window, as COM wants it.
        _thread = new Thread(() => Run(heard, ended, started)) { IsBackground = true, Name = "Lectern sound", Priority = ThreadPriority.Highest };
        _thread.SetApartmentState(ApartmentState.MTA);
        _thread.Start();
        if (!started.Task.Wait(TimeSpan.FromSeconds(15))) { _stop.Set(); throw new TimeoutException($"{name} did not answer."); }
        started.Task.GetAwaiter().GetResult();
    }

    void Run(SoundHandler heard, Action<Exception?> ended, TaskCompletionSource started)
    {
        IAudioClient? client = null;
        IntPtr priority = 0;
        try
        {
            var channels = app ? 2 : 1;
            client = Prepare(channels);
            var service = typeof(IAudioCaptureClient).GUID;
            CoreAudio.Check(client.GetService(service, out var made));
            var capture = (IAudioCaptureClient)made;
            uint index = 0;
            priority = CoreAudio.JoinAudioThreads("Audio", ref index);
            CoreAudio.Check(client.Start());
            started.SetResult();

            var mono = Array.Empty<short>();
            var last = Stopwatch.GetTimestamp();
            WaitHandle[] either = [_stop, _ready];
            while (WaitHandle.WaitAny(either, 200) != 0)
            {
                while (true)
                {
                    CoreAudio.Check(capture.GetNextPacketSize(out var waiting));
                    if (waiting == 0) break;
                    CoreAudio.Check(capture.GetBuffer(out var data, out var frames, out var flags, out _, out var when));
                    var count = (int)frames;
                    if (count > 0)
                    {
                        if (mono.Length < count) mono = new short[count];
                        Mix(data, (flags & 2) != 0, channels, mono.AsSpan(0, count));   // 2: silence, whatever is in the buffer
                    }
                    CoreAudio.Check(capture.ReleaseBuffer(frames));
                    // In 100 ns on the counter that Stopwatch reads too. 4: the driver did not know.
                    HeardAt = (flags & 4) == 0 && when > 0 && Math.Abs(when / 1e7 - (double)Stopwatch.GetTimestamp() / Stopwatch.Frequency) < 2 ? when / 1e7 : null;
                    if (count > 0) heard(mono.AsSpan(0, count));
                    last = Stopwatch.GetTimestamp();
                }
                if (watch is { HasExited: true }) { ended(null); return; }
                // A Bluetooth microphone that went away can leave without a word.
                if (!app && Stopwatch.GetElapsedTime(last) > TimeSpan.FromSeconds(10)) throw new InvalidOperationException($"{name} sends nothing.");
            }
        }
        catch (Exception e)
        {
            var said = e.HResult == CoreAudio.AccessDenied
                ? new InvalidOperationException("Windows does not let Lectern use the microphone. Allow it in Settings → Privacy & security → Microphone, also for desktop apps.", e) : e;
            if (!started.TrySetException(said)) ended(said);
        }
        finally
        {
            try { client?.Stop(); } catch (Exception e) { Log.Write($"sound: {e.Message}"); }
            if (client is not null) Marshal.FinalReleaseComObject(client);
            if (priority != 0) CoreAudio.LeaveAudioThreads(priority);
        }
    }

    IAudioClient Prepare(int channels)
    {
        var flags = CoreAudio.EventCallback | CoreAudio.AutoConvert | CoreAudio.GoodQuality | (app ? CoreAudio.Loopback : 0);
        // Two seconds of room: a PC that is busy for a moment then costs nothing. The older loopback wants no wish at all.
        var error = 0;
        foreach (var room in new long[] { 20_000_000, 0 })
        {
            var client = activate();
            error = client.Initialize(0, flags, room, 0, WaveFormat.Pcm16(channels, Wav.Rate), 0);
            if (error >= 0) error = client.SetEventHandle(_ready.SafeWaitHandle.DangerousGetHandle());
            if (error >= 0) return client;
            Marshal.FinalReleaseComObject(client);
        }
        CoreAudio.Check(error);
        throw new InvalidOperationException();
    }

    static unsafe void Mix(IntPtr data, bool silent, int channels, Span<short> mono)
    {
        if (silent || data == 0) { mono.Clear(); return; }
        var from = new ReadOnlySpan<short>((void*)data, mono.Length * channels);
        if (channels == 1) from.CopyTo(mono);
        else for (var i = 0; i < mono.Length; i++) mono[i] = (short)((from[2 * i] + from[2 * i + 1]) / 2);
    }

    public void Dispose()
    {
        _stop.Set();
        if (_thread is { } t && t != Thread.CurrentThread) t.Join(5000);
        watch?.Dispose();
    }
}

public sealed class WasapiDevices : ISoundDevices
{
    public IReadOnlyList<Microphone> Microphones()
    {
        var found = new List<Microphone>();
        var standard = CoreAudio.Enumerator().GetDefaultAudioEndpoint(CoreAudio.Capture, 0, out var d) >= 0 && d.GetId(out var s) >= 0 ? s : null;
        foreach (var device in CoreAudio.Devices(CoreAudio.Capture))
        {
            if (device.GetId(out var id) < 0 || device.OpenPropertyStore(0, out var about) < 0) continue;
            var name = CoreAudio.Text(about, CoreAudio.FriendlyName);
            found.Add(new(id, name.Length > 0 ? name : "Microphone", CoreAudio.Text(about, CoreAudio.Bus), id == standard,
                CoreAudio.Number(about, CoreAudio.FormFactor) is 3 or 5));
        }
        return found;
    }

    public ICapture OpenMicrophone(string id)
    {
        CoreAudio.Check(CoreAudio.Enumerator().GetDevice(id, out var device));
        var name = device.OpenPropertyStore(0, out var about) >= 0 ? CoreAudio.Text(about, CoreAudio.FriendlyName) : "Microphone";
        return new WasapiCapture(name, () =>
        {
            CoreAudio.Check(CoreAudio.Enumerator().GetDevice(id, out var again));
            CoreAudio.Check(again.Activate(typeof(IAudioClient).GUID, CoreAudio.ClsCtxAll, 0, out var made));
            return (IAudioClient)made;
        }, app: false);
    }

    static IAudioEndpointVolume? Level(string id) =>
        CoreAudio.Enumerator().GetDevice(id, out var device) >= 0 && device.Activate(typeof(IAudioEndpointVolume).GUID, CoreAudio.ClsCtxAll, 0, out var made) >= 0
            ? (IAudioEndpointVolume)made : null;

    public double? Volume(string id) => Level(id) is { } level && level.GetMasterVolumeLevelScalar(out var now) >= 0 ? now : null;

    /// <summary>The same level as in Windows' own settings, so it stays that way for other apps too.</summary>
    public void SetVolume(string id, double volume)
    {
        if (Level(id) is not { } level) return;
        CoreAudio.Check(level.SetMasterVolumeLevelScalar((float)volume, 0));
    }

    // MARK: apps

    public IReadOnlyList<AudioSource> Apps() => RunningApps.List();

    public ICapture OpenApp(string id)
    {
        var process = RunningApps.Find(id) ?? throw new InvalidOperationException("That app is not running any more.");
        var pid = (uint)process.Id;
        return new WasapiCapture(RunningApps.NameOf(process), () => ActivateLoopback(pid), app: true, process);
    }

    sealed class Handler : IActivateAudioInterfaceCompletionHandler, IAgileObject
    {
        public readonly ManualResetEventSlim Done = new();
        public void ActivateCompleted(IActivateAudioInterfaceAsyncOperation operation) => Done.Set();
    }

    static unsafe IAudioClient ActivateLoopback(uint pid)
    {
        var what = new ProcessLoopbackParams { ActivationType = 1, Process = pid, Mode = 0 };
        var wrapped = new PropVariant { Type = 65, Number = (uint)sizeof(ProcessLoopbackParams), BlobData = (IntPtr)(&what) };   // VT_BLOB
        var handler = new Handler();
        var hr = CoreAudio.ActivateAudioInterfaceAsync(@"VAD\Process_Loopback", typeof(IAudioClient).GUID, wrapped, handler, out var operation);
        if (hr >= 0 && !handler.Done.Wait(TimeSpan.FromSeconds(10))) throw new TimeoutException("Windows did not answer.");
        object? made = null;
        if (hr >= 0) CoreAudio.Check(operation.GetActivateResult(out hr, out made));
        if (hr < 0 || made is null)
            throw new InvalidOperationException("Windows cannot record the sound of one app here. It needs Windows 10 version 2004 or later.", Marshal.GetExceptionForHR(hr));
        return (IAudioClient)made;
    }
}
