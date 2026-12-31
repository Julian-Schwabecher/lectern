using System.Diagnostics;
using System.Security.AccessControl;
using System.Security.Principal;
using Lectern.Core;

namespace Lectern.Windows;

// Updates, and the copies with softer typing.
public sealed partial class LecternServices
{
    SoftenedCopies? _softened;
    Updates? _updates;
    Timer? _quarter;

    /// <summary>What Program does last, when the recorder is closed and this is no longer the running Lectern.</summary>
    public Action? AtTheEnd { get; private set; }

    SoftenedCopies Softened(LecternPaths paths) => _softened ??= new SoftenedCopies(() => PathsOf.Resolve(_settings.Current.MeetingsFolder), Encoder(paths));

    FfmpegEncoder Encoder(LecternPaths paths) => new(() => paths.Tool("ffmpeg"), _children, () => SoundQuality.BitRate(_settings.Current.AudioQuality));

    IKeyTimes? Keys() => _settings.Current.SoftenTyping && !_options.Test ? new KeyTimes() : null;

    partial void StartApp()
    {
        Services = Services with { Softened = _softened!.CopyOf };
        if (_options.Test) return;
        _updates = new Updates(Services.Paths, _settings, new Host(this));
        Services = Services with { Updates = _updates };
        // The recording was in the way.
        Recorder.Saved += (_, _) => Task.Run(Tick);
        _softened.Done += () => Task.Run(Tick);
        var launched = DateTime.Now;
        var tidied = false;
        _quarter = new Timer(_ =>
        {
            if (!tidied) { tidied = true; _softened.Tidy(launched); }
            Tick();
        }, null, TimeSpan.FromMinutes(1), TimeSpan.FromMinutes(1));
    }

    async void Tick()
    {
        try { await _updates!.TickAsync(); }
        catch (Exception e) { Log.Write($"update: {e}"); }   // a timer that throws ends the process, and a recording with it
    }

    partial void StopApp()
    {
        _quarter?.Dispose();
        _updates?.Dispose();
    }

    /// <summary>This user, Windows and its administrators, whatever the folder above allows. An old one goes first: somebody
    /// else could have made it.</summary>
    internal static void MakePrivate(string folder)
    {
        if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
        var rights = new DirectorySecurity();
        rights.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        using var me = WindowsIdentity.GetCurrent();
        foreach (var who in new[] { me.User!, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null) })
            rights.AddAccessRule(new(who, FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        Directory.CreateDirectory(Path.GetDirectoryName(folder)!);
        new DirectoryInfo(folder).Create(rights);
    }

    sealed class Host(LecternServices all) : IUpdateHost
    {
        public Version Ours => typeof(LecternServices).Assembly.GetName().Version ?? new(0, 0, 0);
        public int WindowsBuild => Environment.OSVersion.Version.Build;

        public void MakePrivate(string folder) => LecternServices.MakePrivate(folder);

        public long Free(string folder) => new DriveInfo(Path.GetPathRoot(Path.GetFullPath(folder))!).AvailableFreeSpace;

        public string? InTheWay(bool byItself)
        {
            var state = all.Recorder.Status.State;
            if (all.Recorder.IsRecording || state is RecorderState.Recording or RecorderState.Starting or RecorderState.Saving || all.Recorder.Unsaved.Any(u => u.Saving))
                return "Lectern installs the update when the recording is saved.";
            if (all._softened!.Working > 0) return "Lectern installs the update when the copy with softer typing is made.";
            var now = DateTime.Now;
            // Lectern is away for a minute, which must not be the first one of a lecture.
            if (byItself && (all._schedule.Now is not null || all._schedule.Between(now, now.AddMinutes(10)).Count > 0)) return "Lectern installs the update after class.";
            return null;
        }

        public void AtTheEnd(Action? act) => all.AtTheEnd = act;

        public void Run(string installer, IReadOnlyList<string> arguments)
        {
            var start = new ProcessStartInfo(installer) { UseShellExecute = false, WorkingDirectory = Environment.SystemDirectory };
            foreach (var a in arguments) start.ArgumentList.Add(a);
            Process.Start(start)!.Dispose();
        }
    }
}
