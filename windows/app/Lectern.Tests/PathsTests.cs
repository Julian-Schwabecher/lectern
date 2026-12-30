using Lectern.Core;
using Xunit;

public class PathsTests
{
    [Fact]
    public void FoldersAreInsideMeetings() =>
        Assert.Equal(Path.Combine("m", "Inbox"), new LecternPaths("s", "m", "e").Inbox);
}
