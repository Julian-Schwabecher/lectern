using System.Buffers.Binary;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Lectern.Core;
using Xunit;

// The cases of app/testbed/suites/account_client.py about the key.

public sealed class AccountKeyTests
{
    static readonly byte[] KeyBytes = [.. Enumerable.Range(0, 32).Select(i => (byte)i)];
    static readonly AccountKey Key = new(KeyBytes);
    static readonly AccountKey Other = new(new byte[32]);

    // Made once with Node's crypto from the description at the top of account_crypto.swift, not with either app: words "Calculus", rev 3.
    // When one of these has to change, everything people have on the server can no longer be read.
    const string Short = "ASIiIiIiIiIiIiIiIpnA8vttRehfNbLgdVOaj7vs+mgolFi9+htv9wdY6+Vwxx7zmDfqChP3TfqFr/v6ETMzMzMzMzMzMzMzM4SDUkajknUs78PJC85Oj0x16jVPqK3s2JQvK7+B0qhr"
        + "+Wc7spSCzTUZnY8gyDrNoiTalyPXMRt7D656wySRpz59ERbCzyayfpon611yd1boK33k9mYHAqYMjMOmzvwrjysf2PdkmYRz1kYrgrxhm8Tu9TsVWB9hPuicnEqf2w==";
    const string Packed = "ASIiIiIiIiIiIiIiIpnA8vttRehfNbLgdVOaj7vs+mgolFi9+htv9wdY6+Vwxx7zmDfqChP3TfqFr/v6ETMzMzMzMzMzMzMzM4WDUkTTf/4duDjbfaN4GKSry61RsCye9vw5y+T3tqUA"
        + "XlowD5cnLNlNNGWjbY77Wx+B9xOQ0oAc2Rg70AjxWQEB3D6iqIcDpHiiBGRYnxl1YQCyK1uQHF6ptqsVuCx7FxNixdx4Rw3Eqs5KcrUOBVtauLj7FZFbh03wpQ==";

    static readonly AccountItem Calculus = Item(AccountRef.Words, "Calculus", "epsilon\n", new() { ["title"] = "\"A/B\"" });

    static AccountItem Item(string kind, string id, string? text = null, Dictionary<string, string>? fields = null, int rank = 0, int format = 1) =>
        new(new(kind, id)) { Format = format, Rank = rank, Fields = fields ?? [], Text = text is null ? null : Encoding.UTF8.GetBytes(text) };

    static void Same(AccountItem want, AccountItem got) =>
        Assert.True(AccountItem.Alike(want, got), $"{got.Ref}, format {got.Format}, rank {got.Rank}, {got.Fields.Count} fields, {got.Text?.Length} bytes of text");

    static AccountProblem Problem(Action work) => Assert.Throws<AccountException>(work).Problem;

    // MARK: computed here, as the Python does, not by the app

    /// <summary>HKDF-SHA256 for 32 bytes, RFC 5869.</summary>
    static byte[] Derived(string what)
    {
        var first = HMACSHA256.HashData(Encoding.UTF8.GetBytes("Lectern account 1"), KeyBytes);
        byte[] info = [.. Encoding.UTF8.GetBytes(what), 1];
        return HMACSHA256.HashData(first, info);
    }

    static string RecoveryText(byte[] key)
    {
        byte[] all = [.. key, .. SHA256.HashData([.. "Lectern recovery key 1"u8, .. key])[..3]];
        var bits = new System.Numerics.BigInteger(all, isUnsigned: true, isBigEndian: true);
        var letters = string.Concat(Enumerable.Range(0, 56).Reverse().Select(i => "0123456789ABCDEFGHJKMNPQRSTVWXYZ"[(int)(bits >> 5 * i & 31)]));
        return string.Join('-', Enumerable.Range(0, 14).Select(i => letters.Substring(4 * i, 4)));
    }

    // MARK: the format

    [Fact]
    public void IdsTheKeyCheckAndTheRecoveryKeyAreWhatOthersCompute()
    {
        Assert.Equal(Convert.ToHexStringLower(HMACSHA256.HashData(Derived("ids"), "words\0Calculus"u8.ToArray())), Key.RecordId(Calculus.Ref));
        Assert.Equal(HMACSHA256.HashData(Derived("key check"), "Lectern"u8.ToArray()), Key.KeyCheck());
        Assert.Equal(RecoveryText(KeyBytes), Key.RecoveryText);
    }

    [Fact]
    public void RecordsSealedBeforeStillOpen()
    {
        var id = Key.RecordId(Calculus.Ref);
        Same(Calculus, Key.Open(Convert.FromBase64String(Short), id, 3));
        var longer = Item(AccountRef.Words, "Calculus", string.Concat(Enumerable.Repeat("derivative\n", 40)), new() { ["title"] = "\"A/B\"" }, rank: 2);
        Same(longer, Key.Open(Convert.FromBase64String(Packed), id, 3));
    }

    [Fact]
    public void TheSameRecordSealedNowIsByteForByteTheSame()
    {
        byte[] Filled(byte with, int n) => [.. Enumerable.Repeat(with, n)];
        var made = Key.SealContents(AccountKey.Pack(Calculus), Calculus.Ref, 3, Filled(0x11, 32), Filled(0x22, 12), Filled(0x33, 12));
        Assert.Equal(Short, Convert.ToBase64String(made));
    }

    [Fact]
    public void AnAccentAsOneLetterOrTwoIsOneClassAndKindsAreKeptApart()
    {
        string[] ids = [.. new[] { (AccountRef.Words, "Caf\u00e9"), (AccountRef.Words, "Cafe\u0301"), (AccountRef.Words, "Cafe"), (AccountRef.Lecture, "Caf\u00e9") }
            .Select(n => Key.RecordId(new(n.Item1, n.Item2)))];
        Assert.Equal(ids[0], ids[1]);
        Assert.Equal(3, ids.Distinct().Count());
    }

    // MARK: sealing

    static readonly string Words = JsonSerializer.Serialize(new { words = Enumerable.Repeat("limit", 20000) });
    static AccountItem Lecture(string? text) =>
        Item(AccountRef.Lecture, "2026-11-04 14.10 Prüfung ∑", text, new() { ["name"] = "\"Limits \\/ \\u00e9\"", ["marks"] = "[]" }, rank: 3);

    [Fact]
    public void EverythingComesBackAsItWasAndTwoSealsDiffer()
    {
        foreach (var item in new[] { Lecture(Words), Lecture(null), Lecture(""), Item(AccountRef.Settings, "main") })
        {
            var (one, two) = (Key.Seal(item, 7), Key.Seal(item, 7));
            Assert.NotEqual(one, two);
            Same(item, Key.Open(one, Key.RecordId(item.Ref), 7));
        }
        var big = Key.Seal(Lecture(Words), 7);
        Assert.True(Convert.ToBase64String(big).Length < 3000, $"not compressed: {big.Length}");
        Assert.DoesNotContain("limit", Encoding.Latin1.GetString(big));
    }

    [Fact]
    public void ARecordOpensOnlyWithItsKeyIdAndRevWholeAndUnchanged()
    {
        var name = Key.RecordId(Calculus.Ref);
        var body = Key.Seal(Calculus, 7);
        var wrong = new List<(AccountKey Key, byte[] Body, string Id, long Rev)>
        {
            (Other, body, name, 7), (Key, body, name, 8), (Key, body, new string('0', 64), 7), (Key, [], name, 7), (Key, [0, .. body[1..]], name, 7),
        };
        foreach (var n in new[] { 1, 60, 61, 62, 80, body.Length - 1 }) wrong.Add((Key, body[..n], name, 7));
        for (var i = 1; i < body.Length; i += 5)
        {
            byte[] changed = [.. body];
            changed[i] ^= 1;
            wrong.Add((Key, changed, name, 7));
        }
        foreach (var (key, bytes, id, rev) in wrong) Assert.Equal(AccountProblem.Damaged, Problem(() => key.Open(bytes, id, rev)));
        Assert.Equal(AccountProblem.Newer, Problem(() => Key.Open([2, .. body[1..]], name, 7)));
        var later = Key.Seal(Item(AccountRef.Words, "Calculus", "epsilon\n", format: 2), 7);
        Assert.Equal(AccountProblem.Newer, Problem(() => Key.Open(later, name, 7)));
    }

    // MARK: unpacking

    static byte[] Size(long n)
    {
        var four = new byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(four, (uint)n);
        return four;
    }

    static byte[] Whole(object header, string text = "")
    {
        var said = JsonSerializer.SerializeToUtf8Bytes(header);
        return [.. Size(said.Length), .. said, .. Encoding.UTF8.GetBytes(text)];
    }

    static byte[] Plain(byte[] whole) => [0, .. Size(whole.Length), .. whole];

    static byte[] Deflated(byte[] piece, int times = 1)
    {
        using var small = new MemoryStream();
        using (var deflate = new DeflateStream(small, CompressionLevel.SmallestSize, leaveOpen: true))
            for (var i = 0; i < times; i++) deflate.Write(piece);
        return small.ToArray();
    }

    /// <summary>Opens contents that Seal would never make.</summary>
    static AccountItem Opened(byte[] contents)
    {
        var sealedUp = Key.SealContents(contents, Calculus.Ref, 1, RandomNumberGenerator.GetBytes(32), RandomNumberGenerator.GetBytes(12), RandomNumberGenerator.GetBytes(12));
        return Key.Open(sealedUp, Key.RecordId(Calculus.Ref), 1);
    }

    static Dictionary<string, object> Header(string id = "Calculus", string kind = "words", bool text = true) =>
        new() { ["format"] = 1, ["kind"] = kind, ["id"] = id, ["fields"] = new Dictionary<string, string>(), ["rank"] = 0, ["text"] = text };

    [Fact]
    public void WhatIsInsideIsNotTrusted()
    {
        var good = Whole(Header(), "epsilon\n");
        var plain = Item(AccountRef.Words, "Calculus", "epsilon\n");
        Same(plain, Opened(Plain(good)));
        Same(plain, Opened([1, .. Size(good.Length), .. Deflated(good)]));
        var bomb = Deflated(new byte[1 << 20], 200);
        var damaged = new Dictionary<string, byte[]>
        {
            ["more than allowed"] = [1, .. Size(200 << 20), .. bomb],
            ["more than it says"] = [1, .. Size(5000), .. bomb],
            ["less than it says"] = [1, .. Size(good.Length + 1), .. Deflated(good)],
            ["nothing"] = [],
            ["only a start"] = [0, .. Size(9)],
            ["a header longer than the record"] = [0, .. Size(8), .. Size(900), .. "abcd"u8],
            ["another's id"] = Plain(Whole(Header(id: "Physics"))),
            ["an unknown kind"] = Plain(Whole(Header(kind: "audio"))),
            ["a text that isn't meant to be there"] = Plain(Whole(Header(text: false), "x")),
            ["no JSON"] = [0, .. Size(8), .. Size(4), .. "abcd"u8],
        };
        foreach (var (what, contents) in damaged)
        {
            var caught = Record.Exception(() => Opened(contents));
            Assert.True(caught is AccountException { Problem: AccountProblem.Damaged }, $"{what}: {caught?.GetType().Name} {caught?.Message}");
        }
    }

    [Fact]
    public void WhatANewerLecternMadeSaysSoAndTooMuchIsNotSealed()
    {
        var newer = Whole(new Dictionary<string, object> { ["format"] = 9, ["something"] = new[] { "else" } });
        Assert.Equal(AccountProblem.Newer, Problem(() => Opened(Plain(newer))));
        Assert.Equal(AccountProblem.Newer, Problem(() => Opened([7, .. Plain(Whole(Header(), "epsilon\n"))[1..]])));
        var big = Calculus.With(text: new byte[AccountKey.MostUnpacked]);
        Assert.Equal(AccountProblem.TooBig, Problem(() => Key.Seal(big, 1)));
    }

    // MARK: the recovery key

    [Fact]
    public void ANewKeyIsNewAndItsTextGivesItBack()
    {
        var (one, two) = (new AccountKey(), new AccountKey());
        Assert.NotEqual(one.Bytes, two.Bytes);
        Assert.Equal(32, one.Bytes.Length);
        foreach (var key in new[] { one, two })
        {
            Assert.Equal(RecoveryText(key.Bytes), key.RecoveryText);
            Assert.Equal(key.Bytes, AccountKey.FromRecovery(key.RecoveryText).Bytes);
        }
    }

    [Fact]
    public void TheRecoveryKeyIsReadAsPeopleTypeIt()
    {
        var text = RecoveryText(KeyBytes);
        var bare = text.Replace("-", "");
        string[] ways = [text, bare, text.ToLowerInvariant(), text.Replace("-", " "), $"  {text[..34]}\n{text[34..]}\n", text.Replace("-", "\u2013"), text.Replace("-", "\u2011\u200b"),
            text.Replace("0", "O").Replace("1", "l"), text.Replace("0", "o").Replace("1", "I")];
        foreach (var way in ways) Assert.Equal(KeyBytes, AccountKey.FromRecovery(way).Bytes);
    }

    static (AccountKeyFault, int) Mistake(string typed)
    {
        var mistake = Assert.Throws<AccountKeyMistake>(() => AccountKey.FromRecovery(typed));
        return (mistake.Fault, mistake.Number);
    }

    [Fact]
    public void ATypingMistakeIsNoticedAndNamed()
    {
        const string letters = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
        var bare = RecoveryText(KeyBytes).Replace("-", "");
        string Swap(int i, char letter) => bare[..i] + letter + bare[(i + 1)..];
        var wrong = Enumerable.Range(0, 56).SelectMany(i => new[] { 1, 16 }.Select(n => Swap(i, letters[(letters.IndexOf(bare[i]) + n) % 32])))
            .Concat(Enumerable.Range(0, 55).Where(i => bare[i] != bare[i + 1]).Select(i => bare[..i] + bare[i + 1] + bare[i] + bare[(i + 2)..])).ToList();
        foreach (var typed in wrong) Assert.Equal((AccountKeyFault.Typing, 0), Mistake(typed));
        Assert.Equal((AccountKeyFault.Length, 55), Mistake(bare[..^1]));
        Assert.Equal((AccountKeyFault.Length, 57), Mistake(bare + "0"));
        Assert.Equal((AccountKeyFault.Length, 0), Mistake(""));
        Assert.Equal((AccountKeyFault.Character, 3), Mistake(Swap(9, 'U')));
        Assert.Equal((AccountKeyFault.Character, 1), Mistake(Swap(0, 'é')));
    }

    [Fact]
    public void AKeyCheckSaysWhoseItIsAndPrintingAKeyShowsNothing()
    {
        var check = Key.KeyCheck();
        Assert.True(Key.Fits(check));
        Assert.False(Other.Fits(check));
        Assert.False(Key.Fits([]));
        Assert.False(Key.Fits(check[..15]));
        Assert.Equal("AccountKey", $"{Key}");
    }

    // MARK: where it is kept

    sealed class Backwards : ISecretKeeper
    {
        public bool Refuses;
        public byte[] Protect(byte[] plain) => Turn(plain);
        public byte[] Unprotect(byte[] kept) => Turn(kept);
        byte[] Turn(byte[] bytes) => Refuses ? throw new CryptographicException("not for this user") : [.. bytes.Reverse()];
    }

    [Fact]
    public void TheKeyIsKeptInAFileThatDoesNotShowItAndARefusalIsNotNoKey()
    {
        var folder = Directory.CreateTempSubdirectory("lectern-account-key-").FullName;
        try
        {
            var keeper = new Backwards();
            var secrets = new AccountSecretFiles(folder, keeper);
            Assert.Null(AccountKey.Stored(secrets));
            Key.Store(secrets);
            Assert.Equal(KeyBytes, AccountKey.Stored(secrets)!.Bytes);
            var file = File.ReadAllBytes(Path.Combine(folder, "account-key.json"));
            Assert.Equal(-1, file.AsSpan().IndexOf(KeyBytes.AsSpan(0, 8)));
            var text = Encoding.Latin1.GetString(file);
            Assert.DoesNotContain(Convert.ToBase64String(KeyBytes)[..12], text);
            Assert.DoesNotContain(Convert.ToHexStringLower(KeyBytes)[..12], text);
            keeper.Refuses = true;
            Assert.Equal(AccountProblem.Other, Problem(() => secrets.Read(AccountSecret.Key)));
            Assert.Equal(AccountProblem.Other, Problem(() => AccountKey.Stored(secrets)));
            Assert.Equal(AccountProblem.Other, Problem(() => Key.Store(secrets)));
            keeper.Refuses = false;
            secrets.Remove(AccountSecret.Key);
            secrets.Remove(AccountSecret.Key);
            Assert.Null(secrets.Read(AccountSecret.Key));
        }
        finally { Directory.Delete(folder, true); }
    }
}
