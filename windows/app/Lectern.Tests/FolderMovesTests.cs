using Lectern.Core;
using Xunit;

/// <summary>Another recordings folder: what waits in the old one comes along.</summary>
public sealed class FolderMovesTests : IDisposable
{
    readonly Place _place = new();
    readonly LecternPaths _old, _new;
    string _now;
    readonly FolderMoves _moves;
    const string Stem = "2026-11-04 14.10 Calculus";

    public FolderMovesTests()
    {
        _old = _place.Paths;
        _new = _old with { Meetings = Path.Combine(_place.Root, "Other") };
        _now = _new.Meetings;
        _moves = Moves();
        FolderMoves.Leave(_old, _old.Meetings);
    }

    public void Dispose() => _place.Dispose();
    FolderMoves Moves() => new(_old, () => _now);

    static void Put(string folder, params string[] names)
    {
        foreach (var name in names) Folders.Put(Path.Combine(folder, name), name);
    }

    static string[] In(LecternPaths paths) => !Directory.Exists(paths.Meetings) ? [] :
        [.. Directory.EnumerateFiles(paths.Meetings, "*", SearchOption.AllDirectories).Select(f => Path.GetRelativePath(paths.Meetings, f).Replace('\\', '/')).Order(StringComparer.Ordinal)];

    [Theory, InlineData(true), InlineData(false)]
    public void WhatWaitsComesAlongWithAllThatBelongsToItAndFinishedLecturesStay(bool sameDisk)
    {
        _moves.OnOneDisk = (_, _) => sameDisk;
        Put(_old.Inbox, $"{Stem}.m4a", $"{Stem}.m4a.ready", $"{Stem}.marks.json", $"{Stem}.slot.json", $"{Stem}.slides.json", $"{Stem}.slides/week1.pdf", "Chess/a.wav", "Chess/a.wav.ready");
        Put(_old.Failed, "b.mp3", "b.marks.json");
        Put(_old.Transcripts, "Calculus/done.json");
        Put(_old.Processed, "Calculus/done.m4a");
        var written = new DateTime(2026, 11, 4, 14, 10, 0, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(Path.Combine(_old.Inbox, $"{Stem}.m4a"), written);
        Assert.Equal(3, _moves.Run());
        Assert.Equal(["Failed/b.marks.json", "Failed/b.mp3", $"Inbox/{Stem}.m4a", $"Inbox/{Stem}.m4a.ready", $"Inbox/{Stem}.marks.json", $"Inbox/{Stem}.slides.json",
            $"Inbox/{Stem}.slides/week1.pdf", $"Inbox/{Stem}.slot.json", "Inbox/Chess/a.wav", "Inbox/Chess/a.wav.ready"], In(_new).Order(StringComparer.Ordinal));
        Assert.Equal(["Processed/Calculus/done.m4a", "Transcripts/Calculus/done.json"], In(_old));
        Assert.Equal($"{Stem}.m4a", File.ReadAllText(Path.Combine(_new.Inbox, $"{Stem}.m4a")));
        Assert.Equal(written, File.GetLastWriteTimeUtc(Path.Combine(_new.Inbox, $"{Stem}.m4a")));
        Assert.Null(_moves.Problem);
        Assert.Empty(_moves.Before);
    }

    [Fact]
    public void ANameThatIsTakenIsLeftToTheOtherRecording()
    {
        Put(_old.Inbox, $"{Stem}.m4a", $"{Stem}.m4a.ready", $"{Stem}.marks.json");
        Folders.Put(Path.Combine(_new.Inbox, $"{Stem}.wav"), "theirs");
        Folders.Put(Path.Combine(_new.Inbox, $"{Stem}.marks.json"), "theirs");
        Assert.Equal(1, _moves.Run());
        Assert.Equal([$"Inbox/{Stem} (2).m4a", $"Inbox/{Stem} (2).m4a.ready", $"Inbox/{Stem} (2).marks.json", $"Inbox/{Stem}.marks.json", $"Inbox/{Stem}.wav"], In(_new));
        Assert.Equal("theirs", File.ReadAllText(Path.Combine(_new.Inbox, $"{Stem}.marks.json")));
    }

    [Fact]
    public void ARecordingThatIsHeldKeepsItsMarksAndComesTheNextTime()
    {
        Put(_old.Inbox, $"{Stem}.m4a", $"{Stem}.marks.json", "b.m4a");
        var move = _moves.MoveFile;
        _moves.MoveFile = (from, to) => { if (from.EndsWith($"{Stem}.m4a")) throw new UnauthorizedAccessException("held"); move(from, to); };
        Assert.Equal(1, _moves.Run());
        Assert.Equal([$"Inbox/{Stem}.m4a", $"Inbox/{Stem}.marks.json"], In(_old));
        Assert.Equal(["Inbox/b.m4a"], In(_new));
        Assert.StartsWith("1 recording is still in", _moves.Problem);
        _moves.MoveFile = move;
        Assert.Equal(1, _moves.Run());
        Assert.Empty(In(_old));
        Assert.Null(_moves.Problem);
    }

    [Fact]
    public void AfterACrashBetweenTheCopyAndTheEndThereIsOneRecording()
    {
        Put(_old.Inbox, $"{Stem}.m4a");
        Put(_new.Inbox, $"{Stem}.m4a", $"{Stem}.marks.json", ".lectern-move-half.m4a");
        _moves.Run();
        Assert.Empty(In(_old));
        Assert.Equal([$"Inbox/{Stem}.m4a", $"Inbox/{Stem}.marks.json"], In(_new));
    }

    [Fact]
    public void AnImportComesWithItsTextsAndWaitsWhenOneOfThemCannot()
    {
        Put(_old.Inbox, "Week 1.lectern-import.json", "notes from Otter.txt");
        Folders.Put(Path.Combine(_new.Inbox, "notes from Otter.txt"), "another");
        Assert.Equal(0, _moves.Run());
        Assert.Equal(["Inbox/Week 1.lectern-import.json", "Inbox/notes from Otter.txt"], In(_old));
        File.Delete(Path.Combine(_new.Inbox, "notes from Otter.txt"));
        Assert.Equal(1, _moves.Run());
        Assert.Equal(["Inbox/Week 1.lectern-import.json", "Inbox/notes from Otter.txt"], In(_new));
    }

    [Fact]
    public void WordListsAreCopiedWhereThereAreNoneAndThatOfARecordingsClassAlways()
    {
        Put(_old.Inbox, "a.m4a");
        Put(_old.Vocab, "Calculus.txt", "Physics.txt");
        _moves.Run();
        Assert.Equal(["Inbox/a.m4a", "Vocab/Calculus.txt", "Vocab/Physics.txt"], In(_new));

        File.Delete(Path.Combine(_new.Vocab, "Calculus.txt"));
        Put(_old.Inbox, "b.m4a");
        Folders.Put(Path.Combine(_old.Inbox, "b.slot.json"), """{"class": "Calculus", "course": "MATH101"}""");
        FolderMoves.Leave(_old, _old.Meetings);
        _moves.Run();
        Assert.Contains("Vocab/Calculus.txt", In(_new));
        Assert.Equal(["Vocab/Calculus.txt", "Vocab/Physics.txt"], In(_old));
    }

    [Fact]
    public void ItWaitsForAPassThatIsAtWork()
    {
        Put(_old.Inbox, "a.m4a");
        Directory.CreateDirectory(_old.Caches());
        using (var held = new FileStream(Path.Combine(_old.Caches(), Engine.DraftLock), FileMode.Create, FileAccess.ReadWrite, OperatingSystem.IsWindows() ? FileShare.ReadWrite : FileShare.None))
        {
            if (OperatingSystem.IsWindows()) held.Lock(0x4000_0000_0000_0000, 1);
            Assert.Equal(0, _moves.Run());
            Assert.Equal(["Inbox/a.m4a"], In(_old));
        }
        Assert.Equal(1, _moves.Run());
    }

    [Fact]
    public void WhatLandsInTheOldFolderAfterTheChangeComesToo()
    {
        _moves.Note();
        Assert.Equal(0, _moves.Run());
        Put(_old.Inbox, "late.m4a");   // a recording that was being saved
        Assert.Equal(1, _moves.Run());
        Assert.Single(_moves.Before);
        Assert.Equal(0, Moves().Run());   // after a new start
        Assert.Empty(_moves.Before);
    }

    [Fact]
    public void AFolderThatIsInUseAgainIsNotEmptied()
    {
        Put(_old.Inbox, "a.m4a");
        _now = _old.Meetings;
        Assert.Equal(0, _moves.Run());
        Assert.Equal(["Inbox/a.m4a"], In(_old));
        _now = _new.Meetings;
        Assert.Equal(1, _moves.Run());
    }

    [Fact]
    public void OnlyAnotherFolderAfterSetupIsNoted()
    {
        using var f = new Folders();
        var store = new SettingsStore(f.Paths, new FakeTasks(), "Lectern.exe");
        var moves = new FolderMoves(f.Paths, () => "");
        store.Save(new() { MeetingsFolder = f.Paths.Meetings + "1", SetUp = true });
        Assert.Empty(moves.Before);   // the first setup
        store.Save(store.Current with { DraftModel = "v2" });
        Assert.Empty(moves.Before);
        store.Save(store.Current with { MeetingsFolder = f.Paths.Meetings + "2" });
        store.Save(store.Current with { MeetingsFolder = f.Paths.Meetings + "3" });
        Assert.Equal([f.Paths.Meetings + "1", f.Paths.Meetings + "2"], moves.Before);
    }
}
