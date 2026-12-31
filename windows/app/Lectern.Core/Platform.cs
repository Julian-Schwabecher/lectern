// What Core needs of Windows. Lectern.Windows has the real ones; tests have their own.
namespace Lectern.Core;

public interface IRecycleBin
{
    void Recycle(IReadOnlyList<string> files);
}

/// <summary>For what another computer deleted: nobody here may be asked, and nothing may be erased for good.</summary>
public interface IQuietBin
{
    /// <summary>A file, or a folder with all that is in it. Throws, and leaves it where it is, when it can't go to the Recycle Bin.</summary>
    void RecycleQuietly(string path);
}

/// <summary>Ties a child process to this one: when Lectern ends, however it ends, so does the child.</summary>
public interface IChildProcesses
{
    void Adopt(System.Diagnostics.Process child);
}

public interface IScheduledTasks
{
    /// <summary>Creates or replaces a task of the current user, from Task Scheduler's own XML.</summary>
    void Register(string name, string xml);
    void Remove(string name);
    /// <summary>Null: can't tell. False: the task is missing or turned off.</summary>
    bool? Works(string name) => null;
}
