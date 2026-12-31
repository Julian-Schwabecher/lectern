// Sound, looks, the tray icon and updates: what Settings has for them, and what the window may ask.
namespace Lectern.Core;

public sealed partial record Settings
{
    /// <summary>"compact", "standard" or "high", see SoundQuality.</summary>
    public string AudioQuality { get; init; } = "standard";
    /// <summary>Note when keys are pressed while a microphone records, never which, and save a second copy with softer clicks.</summary>
    public bool SoftenTyping { get; init; }
    /// <summary>Which of the two is played, for a lecture that has a softened copy.</summary>
    public bool PlaySoftened { get; init; } = true;

    /// <summary>The icon in the notification area while nothing records, see TrayMenu.Icons.</summary>
    public string TrayIcon { get; init; } = "app";
    public bool TrayDot { get; init; } = true;
    public bool TrayTime { get; init; } = true;
    /// <summary>The commands of its menu in order, with commas between them. "": as Lectern comes.</summary>
    public string TrayItems { get; init; } = "";

    /// <summary>An id of app/icon/palettes.tsv.</summary>
    public string IconColour { get; init; } = "amber";
    /// <summary>"auto", "light" or "dark".</summary>
    public string IconLook { get; init; } = "light";

    public bool CheckForUpdates { get; init; } = true;
    public bool InstallUpdates { get; init; }
}

public static class SoundQuality
{
    public static readonly (string Id, string Title, int BitRate)[] All =
        [("compact", "Compact (64 kbps)", 64_000), ("standard", "Standard (96 kbps)", 96_000), ("high", "High (160 kbps)", 160_000)];

    public static int BitRate(string? id) => All.FirstOrDefault(q => q.Id == id) is { BitRate: > 0 } found ? found.BitRate : 96_000;
}

public partial interface IRecorder
{
    /// <summary>The level of the microphone the next recording uses, 0 to 1. Null: it has none that can be set.</summary>
    double? InputVolume => null;
    void SetInputVolume(double volume) { }
}

public enum UpdatePhase
{
    /// <summary>This copy of Lectern gets no updates: it has no key to check them with.</summary>
    None,
    Idle, Checking,
    /// <summary>There is a newer Lectern, and nobody said yes yet.</summary>
    Offered,
    Downloading,
    /// <summary>Downloaded. It is installed as soon as nothing is in the way.</summary>
    Waiting,
    Installing,
}

/// <param name="Problem">Why the last check, download or installation failed, in a sentence.</param>
/// <param name="InTheWay">Waiting for what, in a sentence.</param>
public sealed record UpdateStatus(UpdatePhase Phase, string? Version = null, string? Notes = null, long Size = 0, double Progress = 0,
    DateTimeOffset? LastCheck = null, string? Problem = null, string? InTheWay = null);

public interface IUpdates
{
    UpdateStatus Status { get; }
    event Action? Changed;
    /// <summary>Asks for a newer Lectern now. Never throws: Status says what came of it.</summary>
    Task CheckAsync();
    /// <summary>Downloads what was offered and installs it when nothing is in the way.</summary>
    Task InstallAsync();
    /// <summary>From the window: why Lectern can't end now, in a sentence, or null. True: nobody asked for the update.</summary>
    Func<bool, string?>? Window { get; set; }
    /// <summary>From the window: ends Lectern, so that the installer can start. False: something came in between.</summary>
    Func<bool>? Leave { get; set; }
}

public sealed partial record Services
{
    public IUpdates? Updates { get; init; }
    /// <summary>The softened copy of a recording, or null. The player asks for it.</summary>
    public Func<string, string?>? Softened { get; init; }
}
