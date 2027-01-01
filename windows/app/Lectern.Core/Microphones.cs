namespace Lectern.Core;

/// <summary>Bus is Windows' name of what it hangs on: USB, BTHENUM, HDAUDIO, INTELAUDIO, SWD, ROOT…</summary>
public sealed record Microphone(string Id, string Name, string Bus, bool IsDefault = false, bool IsHeadset = false)
{
    // The worst first. A class in the room is the point: a headset hears the one who wears it.
    internal enum Kind { Virtual, Wearable, Other, BuiltIn, Desk }

    static readonly string[] Worn = ["airpod", "beats", "headset", "headphone", "earpod", "earbud", "buds", "hands-free", "handsfree"];
    // Display glasses hang on USB like a desk microphone, but hear the one who wears them.
    static readonly string[] Glasses = ["glasses", "nreal", "xreal", "viture", "rayneo", "tcl air", "rokid"];
    static readonly string[] NoMicrophone = ["virtual", "cable output", "stereo mix", "what u hear", "wave out", "voicemeeter", "line in", "loopback"];

    internal Kind Is
    {
        get
        {
            bool Has(string[] words) => words.Any(w => Name.Contains(w, StringComparison.OrdinalIgnoreCase));
            var bus = Bus.ToUpperInvariant();
            if (Has(NoMicrophone) || bus == "ROOT") return Kind.Virtual;
            if (Has(Worn) || Has(Glasses) || IsHeadset) return Kind.Wearable;
            if (bus.StartsWith("BTH")) return Has(["speakerphone", "conference"]) ? Kind.Desk : Kind.Wearable;
            if (bus == "USB") return Kind.Desk;
            return bus is "HDAUDIO" or "INTELAUDIO" or "PCI" or "ACPI" or "AMDI" or "SOUNDWIRE" ? Kind.BuiltIn : Kind.Other;
        }
    }

    /// <summary>The order in which a recording tries them: the chosen one, then what hears a room best.</summary>
    public static IReadOnlyList<Microphone> Ranked(IEnumerable<Microphone> all, string? chosen) =>
        [.. all.OrderByDescending(m => m.Id == chosen).ThenByDescending(m => m.Is).ThenByDescending(m => m.IsDefault)
            .ThenBy(m => m.Name, StringComparer.CurrentCultureIgnoreCase)];
}

public delegate void SoundHandler(ReadOnlySpan<short> samples);

/// <summary>One microphone, or one app. It hands over 48 kHz mono from a thread of its own.</summary>
public interface ICapture : IDisposable
{
    string Name { get; }
    /// <summary>An app that plays nothing can send nothing. A microphone always sends something.</summary>
    bool CanPause { get; }
    /// <summary>While it hands over sound: when the first of it was heard, in seconds on the clock of TimeProvider.System.</summary>
    double? HeardAt => null;
    /// <summary>Throws when it cannot start. `ended` comes at most once, when it stops by itself.</summary>
    void Start(SoundHandler heard, Action<Exception?> ended);
}

public interface ISoundDevices
{
    IReadOnlyList<Microphone> Microphones();
    IReadOnlyList<AudioSource> Apps();
    ICapture OpenMicrophone(string id);
    ICapture OpenApp(string id);
    /// <summary>The level of a microphone, 0 to 1. Null: it has none that can be set.</summary>
    double? Volume(string id) => null;
    void SetVolume(string id, double volume) { }
}

public enum PowerChange { Sleep, Wake, SessionEnd }

public interface IPower
{
    /// <summary>Sleep and SessionEnd wait for the handlers, but Windows gives them only seconds.</summary>
    event Action<PowerChange>? Changed;
    /// <summary>The PC does not fall asleep by itself until this is disposed.</summary>
    IDisposable KeepAwake(string why);
}

public interface ISoundEncoder
{
    /// <summary>False when it could not be made. What is at `m4a` is then of no use.</summary>
    bool ToM4a(string wav, string m4a, CancellationToken stop);
    /// <summary>The same m4a from sound that is still being recorded. Null: this one cannot.</summary>
    IEarlyEncoding? Begin(string m4a) => null;
}
