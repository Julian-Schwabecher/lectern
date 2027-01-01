using Lectern.Core;
using Xunit;

/// <summary>The folders of the recordings are read again only when something in them is other than before. Nothing that happens
/// there may be missed for it.</summary>
public sealed class ScheduleLookingTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    readonly ScheduleTestClock _clock = new(new(2026, 9, 15, 15, 0, 0));
    readonly Schedule _schedule;
    static readonly ClassTime Physics = new("PHYS110", DayOfWeek.Tuesday, new(13, 0), new(14, 0), "Hall 1130", "lecture", new(2026, 9, 1), new(2026, 12, 1));

    public ScheduleLookingTests()
    {
        _schedule = new(_folder.Paths, _clock);
        _schedule.Save([Physics]);
        foreach (var folder in (string[])[_folder.Paths.Inbox, _folder.Paths.Processed, _folder.Paths.Transcripts]) Directory.CreateDirectory(folder);
    }

    public void Dispose() => _folder.Dispose();

    /// <summary>All files as if they had been there since yesterday: new ones are always read again.</summary>
    void Settle()
    {
        foreach (var entry in Directory.EnumerateFileSystemEntries(_folder.Paths.Meetings, "*", SearchOption.AllDirectories).ToList())
            if (Directory.Exists(entry)) Directory.SetLastWriteTimeUtc(entry, DateTime.UtcNow.AddDays(-1)); else File.SetLastWriteTimeUtc(entry, DateTime.UtcNow.AddDays(-1));
    }

    bool IsRecorded()
    {
        Settle();
        _clock.Local = _clock.Local.AddSeconds(16);
        return Assert.Single(_schedule.Between(new(2026, 9, 15), new(2026, 9, 16))).Recorded;
    }

    [Fact]
    public void ARecordingThatComesGoesOrChangesIsSeen()
    {
        Assert.False(IsRecorded());
        Assert.False(IsRecorded());
        var file = _folder.File("Inbox/2026-09-15 13.00 PHYS110.m4a", "sound");
        Assert.True(IsRecorded());
        Assert.True(IsRecorded());
        var moved = Path.Combine(_folder.Paths.Inbox, "2026-09-14 13.00 PHYS110.m4a");
        File.Move(file, moved);
        Assert.False(IsRecorded());
        var slot = _folder.File("Inbox/2026-09-14 13.00 PHYS110.slot.json", """{"class":"PHYS110","kind":"lecture","scheduled_start":"2026-09-15T13:00:00-04:00"}""");
        Assert.True(IsRecorded());
        File.WriteAllText(slot, """{"class":"PHYS110","kind":"lecture","scheduled_start":"2026-09-08T13:00:00-04:00"}""" + "\n");
        Assert.False(IsRecorded());
        File.Delete(slot);
        File.Move(moved, Path.Combine(Directory.CreateDirectory(Path.Combine(_folder.Paths.Processed, "PHYS110")).FullName, "2026-09-15 13.05 Meeting.m4a"));
        Assert.True(IsRecorded());
    }

    [Fact]
    public void AfterALectureTheFilesOfTheClassesFollowTheClock()
    {
        string Past() => File.ReadAllText(Path.Combine(_folder.Paths.Support, "past-classes.json"));
        _clock.Local = new(2026, 9, 22, 12, 0, 0);
        _schedule.Refresh();
        _ = _schedule.Slots;
        var during = Past();
        _clock.Local = new(2026, 9, 22, 14, 30, 0);
        _schedule.Refresh();
        _ = _schedule.Slots;
        Assert.NotEqual(during, Past());
    }
}
