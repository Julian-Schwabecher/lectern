using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>The apps whose sound can be recorded: those that play something, then those with a window.</summary>
static class RunningApps
{
    static readonly HashSet<string> NoApps = new(StringComparer.OrdinalIgnoreCase)
    { "explorer", "ApplicationFrameHost", "TextInputHost", "SystemSettings", "ShellExperienceHost", "SearchHost", "StartMenuExperienceHost", "LockApp", "audiodg", "svchost", "Idle", "System" };

    public static IReadOnlyList<AudioSource> List()
    {
        var parents = Parents();
        var found = new Dictionary<int, (string Exe, string Name, bool Plays)>();
        void Take(int pid, bool plays)
        {
            pid = Root(pid, parents);
            if (pid == Environment.ProcessId || !parents.TryGetValue(pid, out var p) || NoApps.Contains(p.Exe)) return;
            if (found.TryGetValue(pid, out var known)) { found[pid] = known with { Plays = known.Plays || plays }; return; }
            try { using var process = Process.GetProcessById(pid); found[pid] = (p.Exe, NameOf(process), plays); }
            catch (Exception e) when (e is ArgumentException or InvalidOperationException or Win32Exception) { }   // it just ended
        }
        foreach (var pid in Playing()) Take(pid, true);
        foreach (var process in Process.GetProcesses())
            using (process)
            {
                try { if (process.SessionId == Session && process.MainWindowHandle != 0 && process.MainWindowTitle.Length > 0) Take(process.Id, false); }
                catch (Exception e) when (e is InvalidOperationException or Win32Exception) { }
            }
        return [.. found.OrderByDescending(f => f.Value.Plays).ThenBy(f => f.Value.Name, StringComparer.CurrentCultureIgnoreCase)
            .Select(f => new AudioSource($"app:{f.Key}:{f.Value.Exe}", f.Value.Name, true))];
    }

    static readonly int Session = Process.GetCurrentProcess().SessionId;

    /// <summary>The process of an id from List, or the same program started again.</summary>
    public static Process? Find(string id)
    {
        var parts = id.Split(':', 3);
        if (parts.Length != 3 || !int.TryParse(parts[1], out var pid)) return null;
        try
        {
            var process = Process.GetProcessById(pid);
            if (process.ProcessName.Equals(parts[2], StringComparison.OrdinalIgnoreCase)) return process;
            process.Dispose();
        }
        catch (ArgumentException) { }
        var parents = Parents();
        var again = parents.Where(p => p.Value.Exe.Equals(parts[2], StringComparison.OrdinalIgnoreCase)).Select(p => Root(p.Key, parents)).FirstOrDefault();
        try { return again == 0 ? null : Process.GetProcessById(again); } catch (ArgumentException) { return null; }
    }

    public static string NameOf(Process process)
    {
        try { if (process.MainModule?.FileVersionInfo.FileDescription is { Length: > 0 } name) return name.Trim(); }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException or FileNotFoundException) { }
        return process.ProcessName;
    }

    /// <summary>A browser plays from one of its children, and only the first process has all of them below it.</summary>
    static int Root(int pid, Dictionary<int, (int Parent, string Exe)> all)
    {
        for (var steps = 0; steps < 20 && all.TryGetValue(pid, out var p) && all.TryGetValue(p.Parent, out var above); steps++)
        {
            if (!above.Exe.Equals(p.Exe, StringComparison.OrdinalIgnoreCase) && !p.Exe.Equals("msedgewebview2", StringComparison.OrdinalIgnoreCase)) break;
            pid = p.Parent;
        }
        return pid;
    }

    static IEnumerable<int> Playing()
    {
        var found = new List<int>();
        foreach (var device in CoreAudio.Devices(CoreAudio.Render))
        {
            if (device.Activate(typeof(IAudioSessionManager2).GUID, CoreAudio.ClsCtxAll, 0, out var made) < 0) continue;
            if (((IAudioSessionManager2)made).GetSessionEnumerator(out var sessions) < 0 || sessions.GetCount(out var count) < 0) continue;
            for (var i = 0; i < count; i++)
                if (sessions.GetSession(i, out var s) >= 0 && s is IAudioSessionControl2 session && session.IsSystemSoundsSession() != 0
                    && session.GetState(out var state) >= 0 && state == 1 && session.GetProcessId(out var pid) >= 0 && pid != 0) found.Add((int)pid);
        }
        return found;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Entry
    {
        public uint Size, Usage, Pid;
        public IntPtr Heap;
        public uint Module, Threads, Parent;
        public int Priority;
        public uint Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string File;
    }

    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")] static extern bool First(IntPtr snapshot, ref Entry entry);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")] static extern bool Next(IntPtr snapshot, ref Entry entry);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

    static Dictionary<int, (int Parent, string Exe)> Parents()
    {
        var all = new Dictionary<int, (int, string)>();
        var snapshot = CreateToolhelp32Snapshot(2, 0);
        if (snapshot == -1) return all;
        var entry = new Entry { Size = (uint)Marshal.SizeOf<Entry>() };
        for (var more = First(snapshot, ref entry); more; more = Next(snapshot, ref entry))
            all[(int)entry.Pid] = ((int)entry.Parent, Path.GetFileNameWithoutExtension(entry.File));
        CloseHandle(snapshot);
        return all;
    }
}
