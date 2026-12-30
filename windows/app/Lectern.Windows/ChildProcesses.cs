using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Lectern.Core;
using Microsoft.Win32.SafeHandles;

namespace Lectern.Windows;

/// <summary>A job object: Windows ends what is in it when its last handle is closed, so also when this process is
/// killed or crashes.</summary>
public sealed partial class ChildProcesses : IChildProcesses, IDisposable
{
    // One for the whole process, never closed: that is what Windows does when the process ends.
    static readonly Lazy<Job> Shared = new(NewJob);
    readonly Job? _own;

    public ChildProcesses() { }
    ChildProcesses(Job own) => _own = own;

    /// <summary>A job of its own, so that a test can close it as the end of the process would.</summary>
    public static ChildProcesses Separate() => new(NewJob());

    public void Dispose() => _own?.Dispose();

    public void Adopt(Process child)
    {
        try
        {
            if (AssignProcessToJobObject(_own ?? Shared.Value, child.SafeHandle) || child.HasExited) return;
            Log.Write($"a helper could not be tied to Lectern: {new Win32Exception(Marshal.GetLastPInvokeError()).Message}");
        }
        catch (InvalidOperationException) { }   // it has ended already
    }

    /// <summary>Ending the process is how every command of the engine is stopped: what it started ends with it, and the
    /// next run finishes what it was saving (windows/engine/README.md).</summary>
    public bool AskToStop(Process child)
    {
        try
        {
            if (!child.HasExited) child.Kill(entireProcessTree: true);
            return true;
        }
        catch (InvalidOperationException) { return true; }
        catch (Exception e) when (e is Win32Exception or AggregateException) { return false; }
    }

    static Job NewJob()
    {
        var job = CreateJobObject(0, 0);
        if (job.IsInvalid) throw new Win32Exception(Marshal.GetLastPInvokeError());
        var limits = new ExtendedLimits { Basic = { LimitFlags = 0x2000 } };   // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if (!SetInformationJobObject(job, 9, in limits, (uint)Marshal.SizeOf<ExtendedLimits>()))
            throw new Win32Exception(Marshal.GetLastPInvokeError());
        return job;
    }

    internal sealed class Job : SafeHandleZeroOrMinusOneIsInvalid
    {
        public Job() : base(ownsHandle: true) { }
        protected override bool ReleaseHandle() => CloseHandle(handle);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct BasicLimits
    {
        public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
        public uint LimitFlags;
        public nuint MinimumWorkingSetSize, MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public nuint Affinity;
        public uint PriorityClass, SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ExtendedLimits
    {
        public BasicLimits Basic;
        public ulong ReadOperations, WriteOperations, OtherOperations, ReadBytes, WriteBytes, OtherBytes;
        public nuint ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }

    [LibraryImport("kernel32.dll", EntryPoint = "CreateJobObjectW", SetLastError = true)]
    private static partial Job CreateJobObject(nint attributes, nint name);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetInformationJobObject(Job job, int kind, in ExtendedLimits limits, uint size);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AssignProcessToJobObject(Job job, SafeProcessHandle process);

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CloseHandle(nint handle);
}
