using System.Security.Cryptography;
using System.Text;
using Lectern.Core;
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

    [Fact]
    public void TheKeyOfTheAccountIsKeptForThisUserOnly()
    {
        var folder = Directory.CreateTempSubdirectory("lectern-account-").FullName;
        try
        {
            var secrets = new AccountSecretFiles(folder, new UserSecrets());
            var key = new AccountKey();
            key.Store(secrets);
            Assert.Equal(key.RecoveryText, AccountKey.Stored(secrets)!.RecoveryText);
            // As from another PC: there may be a key, so it is not the same as none.
            File.WriteAllText(Path.Combine(folder, "account-key.json"), """{"protected":"AAECAwQFBgcICQ=="}""");
            Assert.Throws<AccountException>(() => AccountKey.Stored(secrets));
        }
        finally { Directory.Delete(folder, true); }
    }
}
