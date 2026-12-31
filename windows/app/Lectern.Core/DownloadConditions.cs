namespace Lectern.Core;

/// <summary>What Windows knows that decides whether a download goes on. Events can come from any thread.</summary>
public interface IDownloadConditions
{
    bool Online { get; }
    /// <summary>A network that is paid by the byte, or one that is told to spare them.</summary>
    bool Metered { get; }
    /// <summary>Plugged in, or a PC with no battery.</summary>
    bool OnPower { get; }
    event Action? Changed;
    event Action? Woke;
    /// <summary>The PC does not fall asleep by itself until this is disposed.</summary>
    IDisposable KeepAwake(string why);
}

/// <summary>Until Windows' own are set: online, free and plugged in.</summary>
sealed class NoConditions : IDownloadConditions, IDisposable
{
    public bool Online => true;
    public bool Metered => false;
    public bool OnPower => true;
    public event Action? Changed { add { } remove { } }
    public event Action? Woke { add { } remove { } }
    public IDisposable KeepAwake(string why) => this;
    public void Dispose() { }
}
