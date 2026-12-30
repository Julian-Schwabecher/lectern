using System.Text;
using Lectern.Core;
using Xunit;

public sealed class WordListsTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    WordLists Lists => new(_folder.Paths);

    public void Dispose() => _folder.Dispose();

    [Fact]
    public void ClassesHaveNicknamesCodesAndTutorials()
    {
        _folder.List("Calculus", "\uFEFF@match: Calc, MATH 101\r\n@remind: lectures, tutorials\r\nlimit\r\n");
        _folder.List("_common", "@match: Nothing\n");
        var calc = Lists.Nicknames();
        Assert.Equal(["MATH 101", "Calc"], calc.Select(n => n.Word));
        Assert.All(calc, n => Assert.Equal(("Calculus", "MATH 101", true), (n.ClassName, n.Code, n.Tutorials)));
        Assert.Equal("Calculus", Lists.Classes()["MATH101"]);
        Assert.Equal("Calculus", Lists.Classes()["MATH 101"]);
        Assert.True(Lists.IsClassFolderName("calc"));
        Assert.False(Lists.IsClassFolderName("Nothing"));
    }

    [Fact]
    public void AnEventIsNoClass()
    {
        _folder.List("Career Fair", "@noclass\n@match: Fall Career Fair\n");
        Assert.Equal(["Fall Career Fair", "Career Fair"], Lists.Events().Select(e => e.Word));
        Assert.Empty(Lists.Nicknames());
        Assert.False(Lists.IsClassFolderName("Career Fair"));
    }

    [Fact]
    public void ListsAreReadAndSavedAsTheyAre()
    {
        var lists = Lists;
        lists.Save("Physics", "@match: PHYS110\n@folder: ~/School/PHYS110/Lectures\n");
        Assert.Equal(["Physics"], lists.All());
        Assert.Equal("~/School/PHYS110/Lectures", lists.Folder("physics"));
        Assert.Contains("PHYS110", lists.ReadText("PHYSICS"));
        Assert.Throws<ArgumentException>(() => lists.Save("a/b", ""));
        Assert.Equal("", lists.ReadText("Nothing"));
    }

    /// <summary>A Mac writes é as two characters in a file name.</summary>
    [Fact]
    public void ANameWithAnAccentWrittenApartIsTheSame()
    {
        _folder.List("Poe\u0301sie".Normalize(NormalizationForm.FormD), "@match: LIT201\n");
        var lists = Lists;
        Assert.True(lists.IsClassFolderName("Po\u00e9sie"));
        Assert.Contains("LIT201", lists.ReadText("po\u00e9sie"));
        Assert.Equal("Po\u00e9sie", lists.Classes()["LIT201"]);
    }

    [Fact]
    public void TheFirstRecordingOfAClassOrEventWritesItsList()
    {
        var lists = Lists;
        Assert.False(lists.EnsureClass("MATH101", "MATH101", []));
        Assert.Equal("@match: MATH101\n", lists.ReadText("MATH101"));
        Assert.False(lists.EnsureClass("Physics", "PHYS110", []));
        Assert.Equal("@match: Physics, PHYS110\n", lists.ReadText("Physics"));
        lists.EnsureEvent("Career Fair");
        Assert.Equal("@noclass\n@match: Career Fair\n", lists.ReadText("Career Fair"));
        // An event that has a list keeps it.
        lists.Save("Career Fair", "@noclass\nname\n");
        lists.EnsureEvent("Career Fair");
        Assert.Equal("@noclass\nname\n", lists.ReadText("Career Fair"));
    }

    [Fact]
    public void AClassFiledUnderAnotherNameGetsNoSecondList()
    {
        _folder.List("Calculus", "@match: Calc\n");
        _folder.File("Transcripts/Calculus/2026-12-15 09.43 Calculus MATH101.md", "");
        var lists = Lists;
        Assert.True(lists.EnsureClass("MATH101", "MATH101", []));
        Assert.Equal("", lists.ReadText("MATH101"));
        // Unless that other class is on the timetable as well: one lecture sorted wrongly is no reason.
        Assert.False(lists.EnsureClass("MATH101", "MATH101", ["Calculus"]));
    }

    [Fact]
    public void RecordableNames()
    {
        Assert.True(WordLists.IsRecordableClassName("Calculus"));
        Assert.False(WordLists.IsRecordableClassName("Engineering Hub"));
        Assert.False(WordLists.IsRecordableClassName("New student orientation"));
    }
}
