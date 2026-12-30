using Lectern.Core;

namespace Lectern.Windows;

/// <summary>Everything behind the window. One per process, made by Program.</summary>
public sealed class LecternServices : IDisposable
{
    public Services Services { get; }

    LecternServices(Services services) => Services = services;

    /// <summary>`fileMicrophone` plays a sound file in place of a microphone, for tests.</summary>
    public static LecternServices Create(string? fileMicrophone = null)
    {
        var paths = PathsOf.Resolve();
        Log.File = paths.LogFile();
        return new(new Services(paths, new NoRecorder(), new NoLibrary(), new NoSchedule(), new NoEngine(), new NoSettings()));
    }

    public void Dispose() { }
}
