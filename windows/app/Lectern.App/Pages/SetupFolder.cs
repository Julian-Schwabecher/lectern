// Where recordings go: the usual folder, and whether Lectern can write in one. Setup and Settings both ask.
using System.IO;
using System.Security;

namespace Lectern.App.Pages;

/// <summary>`Problem` says why the folder can't be used, or is null. `Free` is null when the disk doesn't say.</summary>
internal sealed record FolderCheck(string? Problem, long? Free);

internal static class SetupFolder
{
    /// <summary>The same folder Lectern uses when Settings names none.</summary>
    public static string Usual => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Documents", "Lectern");

    public static bool Same(string one, string other) =>
        string.Equals(Path.TrimEndingDirectorySeparator(one), Path.TrimEndingDirectorySeparator(other), StringComparison.OrdinalIgnoreCase);

    /// <summary>Touches the disk, so never on the window's thread. It tries the nearest folder that is there and
    /// leaves nothing behind: nothing is made before the choice is saved.</summary>
    public static FolderCheck Check(string folder)
    {
        const string no = "Lectern can't write in this folder. Pick another one.";
        try
        {
            if (!Path.IsPathFullyQualified(folder)) return new(no, null);
            var at = folder;
            while (at is not null && !Directory.Exists(at))
            {
                if (File.Exists(at)) return new("There is a file with this name. Pick another folder.", null);
                at = Path.GetDirectoryName(at);
            }
            if (at is null) return new("Lectern can't find the disk of this folder. Connect it, or pick another folder.", null);
            using (new FileStream(Path.Combine(at, $".lectern-{Guid.NewGuid():N}"), FileMode.CreateNew, FileAccess.Write, FileShare.None, 1, FileOptions.DeleteOnClose)) { }
            return new(null, Free(at));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException or SecurityException)
        {
            return new(no, null);
        }
    }

    private static long? Free(string folder)
    {
        try { return new DriveInfo(Path.GetPathRoot(folder)!).AvailableFreeSpace; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { return null; }   // a network share
    }
}
