using System.Runtime.InteropServices;
using Lectern.Core;
using Windows.Security.Credentials.UI;

namespace Lectern.Windows;

// The optional account. Without account-server.json in the support folder nothing of this does anything.
public sealed partial class LecternServices
{
    AccountController? _account;

    partial void StartAccount()
    {
        if (_options.Test || _conditions is not { } conditions) return;
        var paths = Services.Paths;
        _account = new(new(paths, new AccountSecretFiles(paths.Support, new UserSecrets()),
            (looks, file) => new AccountShelf(paths, new RecycleBin(), _children, looks, _settings, file))
        {
            Busy = () => Recorder.IsRecording || Recorder.Status.State is RecorderState.Starting or RecorderState.Saving || Recorder.Unsaved.Any(u => u.Saving)
                // Another folder waits for a restart, or the setup was never finished: then nobody would look for a lecture here.
                || !_settings.Current.SetUp || !string.Equals(PathsOf.Resolve(_settings.Current.MeetingsFolder).Meetings, paths.Meetings, StringComparison.OrdinalIgnoreCase),
            ConfirmPerson = ConfirmPerson,
        });
        conditions.Woke += Woke;
        conditions.Changed += Network;
        Recorder.Saved += (_, _) => _account?.Back(5);
        Services = Services with { Account = _account };
    }

    void Woke() => _account?.Back();   // the network needs a moment
    void Network() => _account?.NetworkIs(_conditions!.Online);

    partial void StopAccount()
    {
        if (_conditions is { } conditions)
        {
            conditions.Woke -= Woke;
            conditions.Changed -= Network;
        }
        _account?.Dispose();
        _account = null;
    }

    /// <summary>Windows Hello: a face, a finger or the PIN. On a PC without it there is nothing to ask for: whoever sits there is signed in
    /// to Windows as this user, for whom the key is kept.</summary>
    static async Task<bool> ConfirmPerson(nint window)
    {
        try
        {
            if (await UserConsentVerifier.CheckAvailabilityAsync() is UserConsentVerifierAvailability.DeviceNotPresent
                or UserConsentVerifierAvailability.NotConfiguredForUser or UserConsentVerifierAvailability.DisabledByPolicy) return true;
            return await UserConsentVerifierInterop.RequestVerificationForWindowAsync(window, "Lectern wants to show your recovery key.") == UserConsentVerificationResult.Verified;
        }
        catch (COMException e)
        {
            Log.Write($"account: Windows Hello: {e.Message}");
            return false;
        }
    }
}
