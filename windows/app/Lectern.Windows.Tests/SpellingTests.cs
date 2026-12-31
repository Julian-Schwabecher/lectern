using Lectern.Windows;
using Xunit;

public class SpellingTests
{
    [Fact]
    public async Task WindowsKnowsAWord()
    {
        using var spelling = new Spelling();
        Assert.NotEmpty(spelling.Languages);
        if (spelling.Knows("hello", "en") is not { } hello) return;   // a Windows without the English dictionary
        Assert.True(hello);
        Assert.False(spelling.Knows("fourrierx", "en"));
        Assert.True(await Task.Run(() => spelling.Knows("series", "en")));   // from another thread
        Assert.Null(spelling.Knows("hello", "zz"));
    }
}
