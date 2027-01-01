using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>A newer Lectern, as the feed describes it. Only made by UpdateFeed.Read, so its signature was right.</summary>
public sealed record UpdateOffer(string Version, string Url, long Size, string Sha256, string Notes);

/// <summary>Reads windows-update.json. Nothing in it is believed before its signature is checked, and what is not signed,
/// the address and the notes, cannot do harm: the file's hash is signed, and the notes are only shown.</summary>
public static partial class UpdateFeed
{
    public const string Address = "https://julian-schwabecher.github.io/lectern/windows-update.json";
    const string From = "https://github.com/Julian-Schwabecher/lectern/releases/download/windows-v";

    /// <summary>The public halves of the keys that may sign an update, each base64 of a SubjectPublicKeyInfo, ECDSA P-256. One
    /// of them is enough, so that a new key can come before the old one goes. While there is none Lectern asks for no updates.
    /// Each key is one unbroken string on a line of its own: the release script looks for it here.</summary>
    public static readonly string[] PublicKeys =
    [
        "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEhyEBb9uIwOT8l68GAm05xKC31bGUQS/xGIwDJ0oVZhxPrODSS+bUhPFX4/pHzulKU8JzLBlL6sVLN6uHJt+vCQ==",
    ];

    /// <summary>More than a feed or an installer can have, so that a wrong answer does not fill the memory or the disk.</summary>
    public const int MostText = 512 * 1024;
    const long MostBytes = 2_000_000_000;

    [GeneratedRegex(@"^\d{1,5}\.\d{1,5}\.\d{1,5}\z", RegexOptions.CultureInvariant)] private static partial Regex Numbers();
    [GeneratedRegex(@"^[0-9a-f]{64}\z", RegexOptions.CultureInvariant)] private static partial Regex Hash();

    /// <summary>What is signed. Every line ends in a newline, the last one too.</summary>
    public static byte[] Signed(string version, long size, string sha256, int minBuild) =>
        Encoding.UTF8.GetBytes(FormattableString.Invariant($"lectern-windows-update\n1\n{version}\n{size}\n{sha256}\n{minBuild}\n"));

    /// <summary>The offer, or null when there is nothing for this PC: another format, not newer, or a Windows too old for it.
    /// Throws InvalidDataException when the feed is broken or not signed by Lectern.</summary>
    public static UpdateOffer? Read(string json, IReadOnlyList<string> publicKeys, Version ours, int windowsBuild)
    {
        string version, url, sha256, notes, signature;
        long size;
        int minBuild;
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.GetProperty("format") is not { ValueKind: JsonValueKind.Number } format || !format.TryGetInt32(out var number) || number != 1) return null;
            string Text(string name) => root.GetProperty(name).GetString() ?? throw new FormatException(name);
            (version, url, sha256, signature) = (Text("version"), Text("url"), Text("sha256"), Text("signature"));
            notes = root.TryGetProperty("notes", out var said) && said.ValueKind == JsonValueKind.String ? said.GetString()! : "";
            (size, minBuild) = (root.GetProperty("size").GetInt64(), root.GetProperty("min_build").GetInt32());
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException or FormatException)
        {
            throw new InvalidDataException("The answer about updates could not be read.", e);
        }
        if (!Numbers().IsMatch(version) || !Hash().IsMatch(sha256) || size is <= 0 or > MostBytes)
            throw new InvalidDataException("The answer about updates could not be read.");
        if (!IsSigned(Signed(version, size, sha256, minBuild), signature, publicKeys))
            throw new InvalidDataException("The update is not signed by Lectern, so it was left alone.");
        if (Version.Parse(version) <= new Version(ours.Major, ours.Minor, Math.Max(0, ours.Build)) || minBuild > windowsBuild) return null;
        // A path that climbs out of the folder of releases would be another address.
        if (!url.StartsWith(From, StringComparison.Ordinal) || !Uri.TryCreate(url, UriKind.Absolute, out var uri)
            || !uri.AbsoluteUri.StartsWith(From, StringComparison.Ordinal) || url.Contains("..") || url.Contains('\\') || url.Contains('%'))
            throw new InvalidDataException("The update is not where Lectern's releases are, so it was left alone.");
        return new(version, url, size, sha256, notes);
    }

    static bool IsSigned(byte[] what, string signature, IReadOnlyList<string> publicKeys) => publicKeys.Any(key => IsSigned(what, signature, key));

    static bool IsSigned(byte[] what, string signature, string publicKey)
    {
        try
        {
            using var key = ECDsa.Create();
            key.ImportSubjectPublicKeyInfo(Convert.FromBase64String(publicKey), out _);
            return key.KeySize == 256 && key.VerifyData(what, Convert.FromBase64String(signature), HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);
        }
        catch (Exception e) when (e is FormatException or CryptographicException) { return false; }
    }

    /// <summary>Whether this is the file of the offer, to the last byte. The stream is read from its start.</summary>
    public static bool Is(UpdateOffer offer, Stream file)
    {
        if (file.Length != offer.Size) return false;
        file.Position = 0;
        return Convert.ToHexStringLower(SHA256.HashData(file)) == offer.Sha256;
    }

    /// <summary>The notes as plain words with their links. They come from the network: no HTML, no pictures, and only https links.</summary>
    public static IReadOnlyList<UpdateNote> Notes(string markdown)
    {
        var lines = new List<UpdateNote>();
        foreach (var raw in (markdown.Length > 20_000 ? markdown[..20_000] : markdown).ReplaceLineEndings("\n").Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line.All(c => c is '-' or '*' or '_' or '=')) continue;
            var heading = line.StartsWith('#');
            var bullet = !heading && line.Length > 1 && line[0] is '-' or '*' or '+' && line[1] == ' ';
            line = heading ? line.TrimStart('#').Trim() : bullet ? line[2..].Trim() : line;
            var parts = new List<(string Text, string? Link)>();
            var at = 0;
            foreach (Match link in Link().Matches(line))
            {
                if (link.Index > at) parts.Add((Plain(line[at..link.Index]), null));
                var (words, to) = (Plain(link.Groups[1].Value), link.Groups[2].Value);
                parts.Add((words, Uri.TryCreate(to, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps && uri.UserInfo == "" ? uri.AbsoluteUri : null));
                at = link.Index + link.Length;
            }
            if (at < line.Length) parts.Add((Plain(line[at..]), null));
            parts.RemoveAll(p => p.Text.Length == 0);
            if (parts.Count > 0) lines.Add(new(heading, bullet, parts));
        }
        return lines;
    }

    [GeneratedRegex(@"!?\[([^\]\n]*)\]\(\s*<?([^)\s>]*)>?[^)\n]*\)")] private static partial Regex Link();
    [GeneratedRegex(@"<[^>\n]*>")] private static partial Regex Tag();
    static string Plain(string text) => new([.. Tag().Replace(text, "").Replace("**", "").Replace("__", "").Replace("`", "").Where(c => !char.IsControl(c))]);
}

/// <summary>One line of the release notes.</summary>
public sealed record UpdateNote(bool Heading, bool Bullet, IReadOnlyList<(string Text, string? Link)> Parts);
