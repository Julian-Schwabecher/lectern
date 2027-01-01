namespace Lectern.Core;

// The m4a is made while the recording runs: see EarlyM4a.
public sealed partial class Recorder
{
    /// <summary>A PC without a battery always is. Null: every m4a is made at Stop.</summary>
    public Func<bool>? PluggedIn { get; init; }
    /// <summary>At Stop it is at most this far behind, in time.</summary>
    internal TimeSpan EarlyEvery { get; init; } = TimeSpan.FromSeconds(10);
    internal double EarlyFrom { get; init; } = 30;

    /// <summary>An extra: whatever goes wrong here, the recording goes its own way.</summary>
    EarlyM4a? MakeEarly(string wav, SoundWriter writer)
    {
        if (PluggedIn is not { } plugged) return null;
        try { return new EarlyM4a(wav, () => writer.Written, _encoder, plugged, _files.RoomLeft, EarlyEvery, EarlyFrom); }
        catch (Exception e) { Log.Write($"record: no m4a while it records: {e.Message}"); return null; }
    }
}
