using System.Runtime.InteropServices;
using Lectern.Core;
using Windows.Networking.Connectivity;

namespace Lectern.Windows;

/// <summary>The network, the power and waking up, for the downloads.</summary>
public sealed class DownloadConditions : IDownloadConditions, IDisposable
{
    [StructLayout(LayoutKind.Sequential)]
    struct PowerStatus { public byte Line, Battery, Percent, Flag; public uint Time, FullTime; }
    [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out PowerStatus status);

    readonly IPower _power;
    readonly Timer _plug;
    bool _onPower;

    public event Action? Changed;
    public event Action? Woke;

    public DownloadConditions(IPower power)
    {
        _power = power;
        _onPower = OnPower;
        power.Changed += OnPowerChange;
        NetworkInformation.NetworkStatusChanged += OnNetwork;
        // Plugging in or out says nothing to this class, so it looks once a minute.
        _plug = new Timer(_ =>
        {
            if (OnPower == _onPower) return;
            _onPower = !_onPower;
            Changed?.Invoke();
        }, null, TimeSpan.FromMinutes(1), TimeSpan.FromMinutes(1));
    }

    public bool Online
    {
        get
        {
            try { return NetworkInformation.GetInternetConnectionProfile()?.GetNetworkConnectivityLevel() == NetworkConnectivityLevel.InternetAccess; }
            catch (Exception e) when (e is COMException or InvalidOperationException) { return true; }
        }
    }

    public bool Metered
    {
        get
        {
            try
            {
                return NetworkInformation.GetInternetConnectionProfile()?.GetConnectionCost() is { } cost
                    && (cost.NetworkCostType is NetworkCostType.Fixed or NetworkCostType.Variable
                        || cost.OverDataLimit || cost.Roaming || cost.BackgroundDataUsageRestricted);
            }
            catch (Exception e) when (e is COMException or InvalidOperationException) { return false; }
        }
    }

    public bool OnPower => !GetSystemPowerStatus(out var status) || status.Line != 0;   // 0 is on battery

    public IDisposable KeepAwake(string why) => _power.KeepAwake(why);

    void OnNetwork(object sender)
    {
        try { Changed?.Invoke(); }
        catch (Exception e) { Log.Write($"network change: {e}"); }   // an exception may not cross into Windows
    }

    void OnPowerChange(PowerChange change)
    {
        if (change == PowerChange.Wake) Woke?.Invoke();
    }

    public void Dispose()
    {
        _plug.Dispose();
        _power.Changed -= OnPowerChange;
        NetworkInformation.NetworkStatusChanged -= OnNetwork;
    }
}
