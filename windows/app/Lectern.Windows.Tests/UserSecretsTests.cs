using System.Security.Cryptography;
using System.Text;
using Lectern.Windows;
using Xunit;

public sealed class UserSecretsTests
{
    [Fact]
    public void WhatIsKeptCanOnlyBeReadBackWhole()
    {
        var keeper = new UserSecrets();
        var plain = Encoding.UTF8.GetBytes("7~an access token");
        var kept = keeper.Protect(plain);
        Assert.DoesNotContain("access", Encoding.Latin1.GetString(kept));
        Assert.Equal(plain, keeper.Unprotect(kept));
        kept[^1] ^= 1;
        Assert.Throws<CryptographicException>(() => keeper.Unprotect(kept));
        Assert.Throws<CryptographicException>(() => keeper.Unprotect([1, 2, 3]));
    }
}
