namespace Lectern.Core;

/// <summary>When keys went down or up, in seconds on the clock of TimeProvider.System. Never which.</summary>
public interface IKeyTimes
{
    void Start();
    IReadOnlyList<double> Stop();
}

// The quality, the level of the microphone, and what softens the typing.
public sealed partial class Recorder
{
    /// <summary>Of the file that is saved, in bits a second.</summary>
    public Func<int> BitRate { get; init; } = () => 96_000;
    /// <summary>Null while Settings has it off.</summary>
    public Func<IKeyTimes?> Keys { get; init; } = () => null;
    public SoftenedCopies? Softened { get; init; }
    /// <summary>Lectern ends: nobody would be left to make a copy.</summary>
    volatile bool _ending;

    double Seconds(long timestamp) => (double)timestamp / _clock.TimestampFrequency;

    /// <summary>An extra: whatever goes wrong here, the recording goes its own way.</summary>
    IKeyTimes? WatchKeys()
    {
        try
        {
            if (Softened is null || Keys() is not { } keys) return null;
            keys.Start();
            return keys;
        }
        catch (Exception e) { Log.Write($"record: the typing is not softened: {e.Message}"); return null; }
    }

    void TakeKeys(Running run, bool soften)
    {
        try
        {
            if (run.Keys?.Stop() is not { Count: > 0 } pressed) return;
            // Turned off while it recorded: then there is no copy.
            if (!soften || Keys() is null) return;
            run.Typed = [.. pressed.Select(run.Place.Seconds).OfType<double>()];
            if (run.Typed.Count > 0) run.Softened = SoftenedCopies.NewId();
        }
        catch (Exception e) { Log.Write($"record: the typing is not softened: {e.Message}"); }
    }

    double? VolumeOf(string? microphone)
    {
        try { return microphone is null ? null : _devices.Volume(microphone); }
        catch (Exception e) { Log.Write($"record: no level of the microphone: {e.Message}"); return null; }
    }

    /// <summary>The one that records, or the one the next recording would try first.</summary>
    string? NextMicrophone()
    {
        lock (_gate) if (_now is { App: false } run) return run.InputId;
        return Microphone.Ranked(_devices.Microphones(), _chosenMicrophone()).FirstOrDefault()?.Id;
    }

    public double? InputVolume
    {
        get { try { return VolumeOf(NextMicrophone()); } catch (Exception e) { Log.Write($"sound: {e.Message}"); return null; } }
    }

    public void SetInputVolume(double volume)
    {
        try { if (NextMicrophone() is { } id) _devices.SetVolume(id, Math.Clamp(volume, 0, 1)); }
        catch (Exception e) { Log.Write($"sound: the level could not be set: {e.Message}"); }
    }
}
