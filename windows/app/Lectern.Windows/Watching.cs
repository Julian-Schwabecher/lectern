using System.Runtime.InteropServices;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>Runs the watchdog while Lectern sits in the tray: looks about once a minute, checks every 30, and shows one
/// notification for what is due. All of it on threads of the pool.</summary>
sealed class Watching : IDisposable
{
    static readonly TimeSpan LookEvery = TimeSpan.FromMinutes(1), CheckEvery = TimeSpan.FromMinutes(30);

    readonly Watchdog _watchdog;
    readonly IEngine _engine;
    readonly ISettingsStore _settings;
    readonly IPower _power;
    readonly Notifications _notifications;
    readonly Action _clicked;
    readonly Timer _look, _check;
    readonly Lock _gate = new();
    DateTime _looked = DateTime.MinValue;
    DateTimeOffset _awake = DateTimeOffset.Now;
    bool _disposed;

    public IHealth Health => _watchdog;

    /// <summary>`clicked`: the notification was clicked, so the window should show.</summary>
    public Watching(LecternPaths paths, ISettingsStore settings, IScheduledTasks tasks, IEngine engine, IPower power,
        Notifications notifications, Action clicked)
    {
        (_settings, _engine, _power, _notifications, _clicked) = (settings, engine, power, notifications, clicked);
        _watchdog = new Watchdog(paths, () => settings.Current, tasks, () => DateTimeOffset.Now, () => _awake, OnBattery);
        _look = new Timer(_ => Look(), null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
        _check = new Timer(_ => Check(), null, LookEvery, CheckEvery);
        _engine.Changed += Soon;
        _settings.Changed += OnSettings;
        _power.Changed += OnPower;
        _look.Change(TimeSpan.Zero, LookEvery);
    }

    /// <summary>A look now, unless the last one is less than a minute old: then the timer's next one does.</summary>
    void Soon()
    {
        lock (_gate)
            if (!_disposed && DateTime.UtcNow - _looked >= LookEvery) _look.Change(TimeSpan.Zero, LookEvery);
    }

    void OnSettings(Settings _) => Soon();

    void OnPower(PowerChange change)
    {
        if (change != PowerChange.Wake) return;
        _awake = DateTimeOffset.Now;
        Soon();
    }

    void Look()
    {
        try
        {
            lock (_gate) _looked = DateTime.UtcNow;
            _watchdog.Look();
        }
        catch (Exception e) { Log.Write($"watchdog: {e}"); }   // a timer that throws ends the process
    }

    void Check()
    {
        try
        {
            if (_watchdog.Check() is { Count: > 0 } due)
                _notifications.Show("health", "Lectern needs a look", string.Join(" ", due), TimeSpan.FromHours(12), _clicked);
        }
        catch (Exception e) { Log.Write($"watchdog: {e}"); }
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PowerStatus { public byte Line, Flag, Percent, Saver; public int Life, FullLife; }
    [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out PowerStatus status);

    /// <summary>A PC without a battery never is.</summary>
    internal static bool OnBattery() => GetSystemPowerStatus(out var status) && status.Line == 0;

    public void Dispose()
    {
        _engine.Changed -= Soon;
        _settings.Changed -= OnSettings;
        _power.Changed -= OnPower;
        lock (_gate) _disposed = true;
        _look.Dispose();
        _check.Dispose();
    }
}
