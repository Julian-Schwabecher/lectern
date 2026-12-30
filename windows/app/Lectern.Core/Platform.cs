// What Core needs of Windows. Lectern.Windows has the real ones; tests have their own.
namespace Lectern.Core;

public interface IRecycleBin
{
    void Recycle(IReadOnlyList<string> files);
}

/// <summary>Ties a child process to this one: when Lectern ends, however it ends, so does the child.</summary>
public interface IChildProcesses
{
    void Adopt(System.Diagnostics.Process child);
    /// <summary>Asks it to end cleanly. False when it could not be asked.</summary>
    bool AskToStop(System.Diagnostics.Process child);
}

public interface IScheduledTasks
{
    /// <summary>Creates or replaces a task of the current user, from Task Scheduler's own XML.</summary>
    void Register(string name, string xml);
    void Remove(string name);
}
