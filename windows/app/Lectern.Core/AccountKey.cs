// The optional Lectern account: the person's key, the recovery key as text, and sealing records. Byte for byte the format of
// app/account_crypto.swift, which describes it:
//
//   1 byte     1, the version of this layout
//   60 bytes   the record's own random key, locked with the person's key (AES-GCM: nonce 12, key 32, tag 16)
//   the rest   the contents, locked with that key (nonce 12, contents, tag 16)
//
// Both locks also cover the record's id and rev. The contents, once open:
//
//   1 byte     0 as they are, 1 compressed (raw deflate)
//   4 bytes    how long they are uncompressed
//   the rest   4 bytes with the length of the header, the header (JSON), the text as it is
//
// Numbers are big-endian. AccountKeyTests has the Mac's fixed examples: what was sealed once has to open for good.
using System.Buffers.Binary;
using System.Globalization;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Lectern.Core;

/// <summary>What is wrong with a recovery key that was typed. Says nothing about the key.</summary>
public enum AccountKeyFault
{
    /// <summary>Number: letters and digits that were typed, instead of AccountKey.RecoveryLength.</summary>
    Length,
    /// <summary>Number: the first group, from 1, with something that no recovery key has.</summary>
    Character,
    /// <summary>The length is right, but at least one character is not.</summary>
    Typing,
}

public sealed class AccountKeyMistake(AccountKeyFault fault, int number = 0) : Exception("not a recovery key")
{
    public AccountKeyFault Fault => fault;
    public int Number => number;
}

/// <summary>The 32 random bytes that everything on the server is locked with. Never sent, and never printed.</summary>
public sealed class AccountKey : IAccountSealer
{
    public const int NewestFormat = 1;         // the newest AccountItem.Format this Lectern reads
    public const int MostUnpacked = 64 << 20;  // more than any lecture. A record that says it holds more is not opened
    const int Nonce = 12, Tag = 16;

    readonly byte[] _key, _ids, _checks, _records;

    /// <summary>A new key, for a new account.</summary>
    public AccountKey() : this(RandomNumberGenerator.GetBytes(32)) { }

    public AccountKey(byte[] bytes)
    {
        if (bytes.Length != 32) throw new ArgumentException("A key has 32 bytes.");
        _key = [.. bytes];
        byte[] Derived(string what) => HKDF.DeriveKey(HashAlgorithmName.SHA256, _key, 32, "Lectern account 1"u8.ToArray(), Encoding.UTF8.GetBytes(what));
        (_ids, _checks, _records) = (Derived("ids"), Derived("key check"), Derived("records"));
    }

    internal byte[] Bytes => [.. _key];
    public override string ToString() => "AccountKey";

    // MARK: ids and the check

    /// <summary>The same on every computer with this key. A class name can be stored with é as one letter or as two: both give one id.</summary>
    public string RecordId(AccountRef item) =>
        Convert.ToHexStringLower(HMACSHA256.HashData(_ids, Encoding.UTF8.GetBytes(item.Kind + "\0" + AccountRef.Same(item.Id))));

    public byte[] KeyCheck() => HMACSHA256.HashData(_checks, "Lectern"u8);

    public bool Fits(byte[] keyCheck) => CryptographicOperations.FixedTimeEquals(keyCheck, KeyCheck());

    // MARK: sealing

    static byte[] Bound(string part, string id, long rev) => Encoding.UTF8.GetBytes(string.Create(CultureInfo.InvariantCulture, $"Lectern {part} 1 {id} {rev}"));

    static byte[] Lock(byte[] key, byte[] plain, byte[] nonce, byte[] bound)
    {
        var all = new byte[Nonce + plain.Length + Tag];
        nonce.CopyTo(all, 0);
        using var aes = new AesGcm(key, Tag);
        aes.Encrypt(nonce, plain, all.AsSpan(Nonce, plain.Length), all.AsSpan(Nonce + plain.Length), bound);
        return all;
    }

    static byte[] Unlock(byte[] key, ReadOnlySpan<byte> all, byte[] bound)
    {
        var plain = new byte[all.Length - Nonce - Tag];
        using var aes = new AesGcm(key, Tag);
        aes.Decrypt(all[..Nonce], all[Nonce..^Tag], all[^Tag..], plain, bound);
        return plain;
    }

    public byte[] Seal(AccountItem item, long rev) =>
        SealContents(Pack(item), item.Ref, rev, RandomNumberGenerator.GetBytes(32), RandomNumberGenerator.GetBytes(Nonce), RandomNumberGenerator.GetBytes(Nonce));

    /// <summary>With the random parts given, for the fixed examples in the tests. Everything else calls the one above.</summary>
    internal byte[] SealContents(byte[] contents, AccountRef item, long rev, byte[] own, byte[] keyNonce, byte[] nonce)
    {
        var id = RecordId(item);
        return [1, .. Lock(_records, own, keyNonce, Bound("key", id, rev)), .. Lock(own, contents, nonce, Bound("record", id, rev))];
    }

    public AccountItem Open(byte[] body, string id, long rev)
    {
        if (body.Length == 0 || body[0] == 0) throw new AccountException(AccountProblem.Damaged);
        if (body[0] != 1) throw new AccountException(AccountProblem.Newer);
        if (body.Length < 61 + Nonce + Tag) throw new AccountException(AccountProblem.Damaged);
        byte[] contents;
        try
        {
            var own = Unlock(_records, body.AsSpan(1, 60), Bound("key", id, rev));
            contents = Unlock(own, body.AsSpan(61), Bound("record", id, rev));
        }
        catch (CryptographicException) { throw new AccountException(AccountProblem.Damaged); }
        var item = Unpack(contents);
        return RecordId(item.Ref) == id ? item : throw new AccountException(AccountProblem.Damaged);
    }

    // MARK: packing

    internal static byte[] Pack(AccountItem item)
    {
        // Written by hand, so that it is what the Mac writes: sorted names, and only what JSON asks for is escaped.
        var header = new StringBuilder("{");
        if (item.Deleted) header.Append("\"deleted\":true,");
        header.Append("\"fields\":{").AppendJoin(',', item.Fields.OrderBy(f => f.Key, StringComparer.Ordinal).Select(f => $"{Quoted(f.Key)}:{Quoted(f.Value)}"))
            .Append(CultureInfo.InvariantCulture, $"}},\"format\":{item.Format},\"id\":{Quoted(item.Ref.Id)},\"kind\":{Quoted(item.Ref.Kind)},\"rank\":{item.Rank},\"text\":{(item.Text is null ? "false" : "true")}}}");
        var said = Encoding.UTF8.GetBytes(header.ToString());
        if (4L + said.Length + (item.Text?.Length ?? 0) > MostUnpacked) throw new AccountException(AccountProblem.TooBig);
        byte[] whole = [.. Length(said.Length), .. said, .. item.Text ?? []];
        var packed = whole;
        if (whole.Length >= 256)   // below that it saves next to nothing
        {
            using var small = new MemoryStream();
            using (var deflate = new DeflateStream(small, CompressionLevel.Optimal, leaveOpen: true)) deflate.Write(whole);
            if (small.Length < whole.Length) packed = small.ToArray();
        }
        return [(byte)(packed == whole ? 0 : 1), .. Length(whole.Length), .. packed];
    }

    static byte[] Length(int n)
    {
        var four = new byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(four, (uint)n);
        return four;
    }

    /// <summary>A text in JSON as Swift writes it.</summary>
    internal static string Quoted(string text)
    {
        var said = new StringBuilder("\"");
        foreach (var c in text)
            _ = c switch
            {
                '"' => said.Append("\\\""), '\\' => said.Append(@"\\"), '\b' => said.Append(@"\b"), '\f' => said.Append(@"\f"), '\n' => said.Append(@"\n"),
                '\r' => said.Append(@"\r"), '\t' => said.Append(@"\t"),
                < ' ' => said.Append(CultureInfo.InvariantCulture, $"\\u{(int)c:x4}"),
                _ => said.Append(c),
            };
        return said.Append('"').ToString();
    }

    static AccountItem Unpack(byte[] contents)
    {
        var damaged = new AccountException(AccountProblem.Damaged);
        if (contents.Length <= 5) throw damaged;
        var size = BinaryPrimitives.ReadUInt32BigEndian(contents.AsSpan(1));
        if (size is < 4 or > MostUnpacked) throw damaged;
        byte[] whole;
        switch (contents[0])
        {
            case 0:
                whole = contents[5..];
                break;
            case 1:
                // One byte more than it says, so that a text that is longer is noticed. It never gets more room than that.
                var room = new byte[size + 1];
                int count;
                try
                {
                    using var inflate = new DeflateStream(new MemoryStream(contents, 5, contents.Length - 5), CompressionMode.Decompress);
                    count = inflate.ReadAtLeast(room, room.Length, throwOnEndOfStream: false);
                }
                catch (InvalidDataException) { throw damaged; }
                whole = room[..count];
                break;
            default: throw new AccountException(AccountProblem.Newer);
        }
        if (whole.Length != size) throw damaged;
        var end = 4L + BinaryPrimitives.ReadUInt32BigEndian(whole);
        if (end > whole.Length) throw damaged;
        var text = whole[(int)end..];
        try
        {
            using var json = JsonDocument.Parse(whole.AsMemory(4, (int)end - 4));
            var header = json.RootElement;
            // The format first: a newer header may not be readable here at all.
            var format = header.GetProperty("format").GetInt32();
            if (format <= 0) throw damaged;
            if (format > NewestFormat) throw new AccountException(AccountProblem.Newer);
            var kind = header.GetProperty("kind").GetString();
            var has = header.GetProperty("text").GetBoolean();
            if (kind is not (AccountRef.Lecture or AccountRef.Words or AccountRef.Settings) || !has && text.Length > 0 || header.GetProperty("id").GetString() is not { } id) throw damaged;
            var fields = new Dictionary<string, string>();
            // An é as one letter or as two: one name, as on the Mac.
            foreach (var field in header.GetProperty("fields").EnumerateObject()) fields[AccountRef.Same(field.Name)] = field.Value.GetString() ?? throw damaged;
            return new(new(kind, id))
            {
                Format = format, Fields = fields, Text = has ? text : null, Rank = header.GetProperty("rank").GetInt32(),
                Deleted = header.TryGetProperty("deleted", out var gone) && gone.ValueKind != JsonValueKind.Null && gone.GetBoolean(),
            };
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException or FormatException) { throw damaged; }
    }

    // MARK: the recovery key

    public const int RecoveryLength = 56;
    /// <summary>Crockford's base 32. There is no I, L, O or U. I and L are read as 1, and O as 0.</summary>
    const string Letters = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

    static byte[] RecoveryCheck(byte[] key) => SHA256.HashData([.. "Lectern recovery key 1"u8, .. key])[..3];

    /// <summary>14 groups of four: the key, and 3 bytes by which a typing mistake is noticed before the key is tried.</summary>
    public string RecoveryText
    {
        get
        {
            var text = new StringBuilder();
            int bits = 0, held = 0;
            foreach (var b in (byte[])[.. _key, .. RecoveryCheck(_key)])
            {
                bits = (bits << 8 | b) & 0xFFFF;
                held += 8;
                while (held >= 5)
                {
                    held -= 5;
                    text.Append(Letters[bits >> held & 31]);
                }
            }
            return string.Join('-', text.ToString().Chunk(4).Select(g => new string(g)));
        }
    }

    /// <summary>Reads it as a person types or pastes it: lower case, spaces, line breaks and missing dashes are fine.
    /// Throws AccountKeyMistake.</summary>
    public static AccountKey FromRecovery(string typed)
    {
        // Notes and mail programs turn a dash into another one.
        var signs = typed.ToUpperInvariant().EnumerateRunes().Where(r => !Rune.IsWhiteSpace(r) && r.Value != 0x2212
            && Rune.GetUnicodeCategory(r) is not (UnicodeCategory.DashPunctuation or UnicodeCategory.Format or UnicodeCategory.Control)).ToList();
        var values = new List<int>();
        foreach (var (i, sign) in signs.Index())
        {
            var value = sign.Value switch { 'I' or 'L' => 1, 'O' => 0, < 128 => Letters.IndexOf((char)sign.Value), _ => -1 };
            values.Add(value >= 0 ? value : throw new AccountKeyMistake(AccountKeyFault.Character, i / 4 + 1));
        }
        if (values.Count != RecoveryLength) throw new AccountKeyMistake(AccountKeyFault.Length, values.Count);
        var all = new List<byte>();
        int bits = 0, held = 0;
        foreach (var value in values)
        {
            bits = (bits << 5 | value) & 0xFFFF;
            held += 5;
            if (held < 8) continue;
            held -= 8;
            all.Add((byte)(bits >> held));
        }
        byte[] key = [.. all.Take(32)];
        return RecoveryCheck(key).AsSpan().SequenceEqual(all.Skip(32).ToArray()) ? new(key) : throw new AccountKeyMistake(AccountKeyFault.Typing);
    }

    // MARK: where it is kept

    /// <summary>Null: this PC has none. Throws when there may be one that can't be read now.</summary>
    public static AccountKey? Stored(IAccountSecrets secrets) => secrets.Read(AccountSecret.Key) is not { } bytes ? null
        : bytes.Length == 32 ? new(bytes) : throw new AccountException(AccountProblem.Other, "The key of the account on this PC is damaged.");

    public void Store(IAccountSecrets secrets) => secrets.Write(AccountSecret.Key, Bytes);
}

public enum AccountSecret { Session, Key }

/// <summary>Where the tokens and the key are kept. Throws only AccountException.</summary>
public interface IAccountSecrets
{
    /// <summary>Null: there is none. Throws when there may be one.</summary>
    byte[]? Read(AccountSecret secret);
    void Write(AccountSecret secret, byte[] value);
    void Remove(AccountSecret secret);
}

/// <summary>Two files in the support folder, `{"protected": "…"}` as the token of Canvas: readable only for this Windows user (DPAPI). Their
/// names end in .json because the uninstaller takes those away with the settings.</summary>
public sealed class AccountSecretFiles(string support, ISecretKeeper keeper) : IAccountSecrets
{
    public static string Name(AccountSecret secret) => secret == AccountSecret.Key ? "account-key.json" : "account-session.json";
    string At(AccountSecret secret) => Path.Combine(support, Name(secret));

    public byte[]? Read(AccountSecret secret)
    {
        try
        {
            var kept = "";
            Files.Retry(() => kept = Files.ReadText(At(secret)));
            using var json = JsonDocument.Parse(kept);
            return keeper.Unprotect(json.RootElement.GetProperty("protected").GetBytesFromBase64());
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return null; }
        catch (Exception e) when (e is CryptographicException or JsonException or KeyNotFoundException or InvalidOperationException or FormatException || Files.IsBusy(e))
        {
            throw new AccountException(AccountProblem.Other, "Windows did not let Lectern read what it keeps for your account.");
        }
    }

    public void Write(AccountSecret secret, byte[] value)
    {
        try { Files.WriteWhole(At(secret), $"{{\"protected\":\"{Convert.ToBase64String(keeper.Protect(value))}\"}}\n"); }
        catch (Exception e) when (e is CryptographicException || Files.IsBusy(e))
        {
            throw new AccountException(AccountProblem.Other, "Windows did not let Lectern keep your sign-in.");
        }
    }

    public void Remove(AccountSecret secret)
    {
        try { Files.Retry(() => File.Delete(At(secret))); }
        catch (DirectoryNotFoundException) { }
        catch (Exception e) when (Files.IsBusy(e))
        {
            throw new AccountException(AccountProblem.Other, "Windows did not let Lectern remove what it keeps for your account.");
        }
    }
}
