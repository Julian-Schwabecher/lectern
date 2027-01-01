// Plays a lecture's recording with Windows' own media player, pitch kept at every speed.
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Threading;
using Source = global::Windows.Media.Core.MediaSource;
using Media = global::Windows.Media.Playback.MediaPlayer;
using MediaError = global::Windows.Media.Playback.MediaPlayerError;
using PlayState = global::Windows.Media.Playback.MediaPlaybackState;

namespace Lectern.App.Parts;

public interface IPlayer : IDisposable
{
    void Load(string file);
    void Play();
    void Pause();
    /// <summary>Seconds.</summary>
    double Position { get; set; }
    /// <summary>0 until known.</summary>
    double Duration { get; }
    /// <summary>Pitch stays.</summary>
    double Rate { get; set; }
    bool Playing { get; }
    /// <summary>Playing, duration or end. On the window's thread.</summary>
    event Action? Changed;
    /// <summary>A plain sentence. On the window's thread.</summary>
    event Action<string>? Failed;
}

/// <summary>Made and used on the window's thread.</summary>
public sealed class Player : IPlayer
{
    public const string Missing = "The recording’s file is missing.";
    public const string Unplayable = "Windows can’t play this kind of file.";
    public const string Silent = "There are no speakers or headphones to play on.";

    // Windows calls the file unsupported when it is only the speakers that are missing.
    [DllImport("winmm.dll")] private static extern uint waveOutGetNumDevs();
    internal static uint Outputs => waveOutGetNumDevs();

    private readonly Dispatcher window = Dispatcher.CurrentDispatcher;
    // One of Windows' players for each file, so nothing late from the file before can reach this one.
    private Media? media;
    private Source? source;
    private int load;
    private bool open, gone, started, has;   // has: a file is open or opening
    private double? asked;   // where to be, until Windows says it is there
    private double sent;
    private readonly DispatcherTimer patience;
    private double rate = 1;

    public event Action? Changed;
    public event Action<string>? Failed;

    public double Duration { get; private set; }
    public bool Playing { get; private set; }
    /// <summary>For the test: what Windows said when it failed.</summary>
    internal string? Detail { get; private set; }
    /// <summary>For the test: a seek that Windows has not finished.</summary>
    internal bool Seeking => asked is not null;

    public Player()
    {
        // Windows says nothing about a seek to where it already is.
        patience = new(TimeSpan.FromSeconds(1.5), DispatcherPriority.Normal, (_, _) => Arrived(), window);
        patience.Stop();
    }

    public double Rate
    {
        get => rate;
        set
        {
            rate = value;
            if (media is not null) media.PlaybackSession.PlaybackRate = value;
        }
    }

    public double Position
    {
        get => asked ?? (open ? media!.PlaybackSession.Position.TotalSeconds : 0);
        set
        {
            if (gone) return;
            var busy = patience.IsEnabled;
            asked = Math.Clamp(double.IsFinite(value) ? value : 0, 0, Duration > 0 ? Duration : 1e8);
            // One seek at a time: the last one asked for goes when this one is done.
            if (open && !busy) Send();
        }
    }

    private void Send()
    {
        sent = asked!.Value;
        media!.PlaybackSession.Position = TimeSpan.FromSeconds(sent);
        patience.Stop();
        patience.Start();
    }

    private void Arrived()
    {
        patience.Stop();
        if (asked is null || !open) return;
        if (asked != sent) Send();
        else asked = null;
    }

    public async void Load(string file)
    {
        if (gone) return;
        var mine = ++load;
        Close();
        has = true;
        Changed?.Invoke();
        try
        {
            if (!File.Exists(file)) { Fail(mine, Missing); return; }
            var stored = await global::Windows.Storage.StorageFile.GetFileFromPathAsync(Path.GetFullPath(file));
            if (mine != load) return;
            // The first one of a day loads much of Windows' media code, and the window would stand still for half a second.
            var player = await Task.Run(() => new Media { AutoPlay = false });
            if (mine != load) { player.Dispose(); return; }
            media = player;
            player.CommandManager.IsEnabled = false;   // no system media controls
            // Windows calls these from threads of its own.
            void Here(Action act) => window.BeginInvoke(() => { if (mine == load) act(); });
            player.MediaOpened += (_, _) => Here(Opened);
            player.MediaEnded += (_, _) => Here(() => { Playing = started = false; Changed?.Invoke(); });
            player.MediaFailed += (_, e) =>
            {
                var error = e.Error;
                Detail = $"{error} 0x{e.ExtendedErrorCode?.HResult:X8} {e.ErrorMessage}";
                Here(() => Fail(mine, !File.Exists(file) ? Missing : Outputs == 0 ? Silent
                    : error is MediaError.SourceNotSupported or MediaError.DecodingError ? Unplayable : "Windows couldn’t play this recording."));
            };
            player.PlaybackSession.NaturalDurationChanged += (_, _) => Here(Measure);
            player.PlaybackSession.PlaybackStateChanged += (_, _) => Here(Turned);
            player.PlaybackSession.SeekCompleted += (_, _) => Here(Arrived);
            source = Source.CreateFromStorageFile(stored);
            player.Source = source;
            player.PlaybackSession.PlaybackRate = rate;
            if (Playing) player.Play();
        }
        catch (FileNotFoundException) { Fail(mine, Missing); }
        catch (Exception) { Fail(mine, Unplayable); }   // no file may stop the window
    }

    private void Opened()
    {
        open = true;
        media!.PlaybackSession.PlaybackRate = rate;
        Measure();
        if (asked is not { } to) return;
        if (Duration > 0) asked = Math.Min(to, Duration);
        Send();
    }

    private void Measure()
    {
        var seconds = media!.PlaybackSession.NaturalDuration.TotalSeconds;
        if (seconds <= 0 || seconds > TimeSpan.FromDays(30).TotalSeconds || seconds == Duration) return;
        Duration = seconds;
        Changed?.Invoke();
    }

    /// <summary>Windows may pause by itself, as when the speakers go away.</summary>
    private void Turned()
    {
        var state = media!.PlaybackSession.PlaybackState;
        if (state == PlayState.Playing)
        {
            started = true;
            if (Playing) return;
            Playing = true;
        }
        else if (state == PlayState.Paused && started)
        {
            Playing = started = false;
        }
        else return;
        Changed?.Invoke();
    }

    public void Play()
    {
        if (gone || Playing || !has) return;
        if (open && Duration > 0 && Position >= Duration - 0.05) Position = 0;
        Playing = true;
        started = false;
        media?.Play();
        Changed?.Invoke();
    }

    public void Pause()
    {
        if (!Playing) return;
        Playing = started = false;
        media?.Pause();
        Changed?.Invoke();
    }

    private void Fail(int mine, string why)
    {
        if (mine != load) return;
        load++;
        Close();
        Changed?.Invoke();
        Failed?.Invoke(why);
    }

    private void Close()
    {
        patience.Stop();
        open = started = has = Playing = false;
        asked = null;
        Duration = 0;
        media?.Dispose();
        source?.Dispose();
        (media, source) = (null, null);
    }

    public void Dispose()
    {
        if (gone) return;
        gone = true;
        load++;
        Close();
    }
}

/// <summary>For tests: nothing is heard, and time moves only when Position is set.</summary>
public sealed class FakePlayer(double length = 2880) : IPlayer
{
    private double position, rate = 1;
    public string? File { get; private set; }
    public double Duration { get; private set; }
    public bool Playing { get; private set; }
    public double Rate { get => rate; set => rate = value; }
    public event Action? Changed;
    public event Action<string>? Failed;

    public double Position
    {
        get => position;
        set
        {
            position = Math.Clamp(value, 0, Duration > 0 ? Duration : length);
            if (Playing && position >= length) { Playing = false; Changed?.Invoke(); }
        }
    }

    public void Load(string file)
    {
        (File, Duration, position, Playing) = (file, length, 0, false);
        Changed?.Invoke();
    }

    public void Play()
    {
        if (Playing || File is null) return;
        if (position >= length) position = 0;
        Playing = true;
        Changed?.Invoke();
    }

    public void Pause()
    {
        if (!Playing) return;
        Playing = false;
        Changed?.Invoke();
    }

    public void Fail(string why)
    {
        (Duration, position, Playing) = (0, 0, false);
        Changed?.Invoke();
        Failed?.Invoke(why);
    }

    public void Dispose() => (File, Playing) = (null, false);
}
