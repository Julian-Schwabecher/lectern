using Lectern.Windows;
using Xunit;

public class KeysTests
{
    [Fact]
    public void AKeyComesBackAndIsNotReadableInBetween()
    {
        var keys = new WindowsKeys();
        var kept = keys.Protect("made-up-key");
        Assert.StartsWith("dpapi:", kept);
        Assert.DoesNotContain("made-up-key", kept);
        Assert.Equal("made-up-key", keys.Unprotect(kept));
        Assert.Equal("typed-by-hand", keys.Unprotect("typed-by-hand"));
        Assert.Null(keys.Unprotect("dpapi:%%"));
        Assert.Null(keys.Unprotect("dpapi:" + Convert.ToBase64String("of another account"u8)));
    }
}
