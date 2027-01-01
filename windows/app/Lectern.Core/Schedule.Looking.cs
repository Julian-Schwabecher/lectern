// Whether the recordings have to be looked through again. The window asks every 20 seconds, and for a term of lectures it is
// hundreds of small files, while in most of these times nothing was recorded, moved or edited.
using System.IO.Enumeration;

namespace Lectern.Core;

public sealed partial class Schedule
{
    /// <summary>A transcript can name a recording that lies somewhere else, and a file can be held by another program while it is
    /// read. Everything is looked through this often, and as long as a file is this new.</summary>
    static readonly TimeSpan RecordingsAtLeast = TimeSpan.FromMinutes(2), StillNew = TimeSpan.FromMinutes(1);

    /// <summary>A file or folder as the listing has it, without opening it.</summary>
    readonly record struct Entry(string Path, DateTimeOffset Written, long Size, FileAttributes Kind);

    List<Entry>? _entries;
    TimeZoneInfo? _entriesZone;
    DateTimeOffset _entriesRead;

    /// <summary>Whether anything in the folders of the recordings is other than last time.</summary>
    bool RecordingsChanged(DateTimeOffset now)
    {
        var entries = Entries();
        var zone = _clock.LocalTimeZone;
        if (entries is not null && _entries is not null && zone.Equals(_entriesZone) && now >= _entriesRead && now - _entriesRead < RecordingsAtLeast
            && entries.SequenceEqual(_entries)) return false;
        // The times of files are those of this PC, whatever clock a test has.
        var settled = DateTimeOffset.UtcNow - StillNew;
        (_entries, _entriesZone, _entriesRead) = (entries?.Exists(e => e.Written > settled) == true ? null : entries, zone, now);
        return true;
    }

    /// <summary>Null when a folder could not be listed.</summary>
    List<Entry>? Entries()
    {
        // Hidden ones too: a slot.json that is hidden counts.
        var all = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.None, MaxRecursionDepth = 8 };
        try
        {
            List<Entry> found = [];
            foreach (var folder in (string[])[_paths.Inbox, _paths.Processed, _paths.Failed, _paths.Transcripts])
                if (Directory.Exists(folder))
                    found.AddRange(new FileSystemEnumerable<Entry>(folder, static (ref FileSystemEntry e) => new(e.ToFullPath(), e.LastWriteTimeUtc, e.IsDirectory ? 0 : e.Length, e.Attributes), all));
            return found;
        }
        catch (Exception e) when (Files.IsBusy(e)) { return null; }
    }
}
