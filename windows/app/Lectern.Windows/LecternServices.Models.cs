using Lectern.Core;

namespace Lectern.Windows;

// Downloads that know the network and the power, cloud clients, the machine for the accurate pass, and the watchdog.
public sealed partial class LecternServices
{
    DownloadConditions? _conditions;
    Watching? _watching;

    partial void StartModels()
    {
        var paths = Services.Paths;
        var cloud = new CloudClients(paths, new WindowsKeys());
        _engine.PcFacts = PcFacts.Read;
        _engine.Cloud = cloud;
        _engine.Conditions = _conditions = new DownloadConditions(_window);
        Services = Services with { Cloud = cloud, ClaudeCode = () => ClaudeCode.Find(paths), TestGpuMachine = (login, folder) => GpuMachine.TestAsync(login, folder) };
        if (_options.Test) return;
        _watching = new Watching(paths, _settings, new ScheduledTasks(), _engine, _window, _notifications, () => ShowWindow?.Invoke());
        Services = Services with { Health = _watching.Health };
    }

    partial void StopModels()
    {
        _watching?.Dispose();
        _conditions?.Dispose();
    }
}
