// What the window may ask about classes: the school's Canvas, and word lists made from documents.
namespace Lectern.Core;

public sealed partial record Services
{
    public ICourses? Courses { get; init; }
}

/// <summary>A class to start a list for. Folder: its course files, read once for words, or "".</summary>
public sealed record NewClass(string Name, string OtherNames, string Folder);

/// <summary>What came of a new class. Saved false: what was typed for it is not on the disk, and Note says why.</summary>
public sealed record StartedClass(string Note, bool Saved);

/// <summary>Account null: not connected. Busy: what is being done now, or null. Note: what came of the last thing.</summary>
public sealed record CoursesStatus(CanvasAccount? Account, string? Busy, string Note, bool Failed);

public interface ICourses
{
    CoursesStatus Status { get; }
    event Action? Changed;

    /// <summary>These four don't throw: Status says what went wrong. One runs at a time. True: it worked.</summary>
    Task<bool> ConnectAsync(string address, string token);
    Task<bool> CheckAsync();
    Task<bool> MakeListsAsync();
    /// <summary>The course is no class: its Canvas files and its word list go to the Recycle Bin, and it does not come back.</summary>
    Task<bool> RemoveAsync(long course);
    /// <summary>Forgets the token.</summary>
    void Disconnect();

    /// <summary>How many files of the courses are on this PC. Looks at the disk.</summary>
    int SavedFiles();
    string CanvasFolder { get; }

    /// <summary>Which documents of a class are on this PC, in a sentence. Looks at the disk.</summary>
    string AboutDocuments(string cls);
    /// <summary>Reads the class's documents again, and adds their new words to its list. Throws with words for the user.</summary>
    Task<string> RefreshAsync(string cls, Action<string>? progress = null);

    /// <summary>A list for each new class, with the words of its course files. One answer for each, in their order. `meetings`: another
    /// Meetings folder than the one in use, for the setup.</summary>
    Task<IReadOnlyList<StartedClass>> StartListsAsync(IReadOnlyList<NewClass> classes, string? meetings = null);
}
