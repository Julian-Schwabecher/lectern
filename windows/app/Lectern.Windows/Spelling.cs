// The dictionaries of Windows (spellcheck.h), to tell an ordinary word from a term. Nothing leaves the PC.
using System.Collections.Concurrent;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using Lectern.Core;
using Windows.System.UserProfile;

namespace Lectern.Windows;

public sealed class Spelling : ISpelling, IDisposable
{
    readonly Lazy<IReadOnlyList<string>> _preferred = new(Preferred);
    readonly ConcurrentDictionary<(string Word, string Language), bool> _known = new();
    // One set for each thread: a checker made on the window's thread need not answer on another one.
    readonly ThreadLocal<Dictionary<string, ISpellChecker[]>> _checkers = new(() => new(StringComparer.OrdinalIgnoreCase));

    public IReadOnlyList<string> Languages => [.. _preferred.Value.Select(Short).Distinct().Take(3)];

    public bool? Knows(string word, string language)
    {
        var key = (word, Short(language));
        if (_known.TryGetValue(key, out var known)) return known;
        try
        {
            var checkers = For(key.Item2);
            if (checkers.Length == 0) return null;
            known = checkers.Any(c => c.Check(word).Next(out _) != 0);   // S_FALSE: no mistake to report
        }
        catch (Exception e) when (e is COMException or InvalidCastException or ArgumentException or ObjectDisposedException)
        {
            Log.Write($"spelling: {e.Message}");
            return null;
        }
        if (_known.Count > 5000) _known.Clear();
        return _known[key] = known;
    }

    /// <summary>The dictionaries for a language: the user's own, and for English both spellings.</summary>
    ISpellChecker[] For(string language)
    {
        var made = _checkers.Value!;
        if (made.TryGetValue(language, out var found)) return found;
        var factory = (ISpellCheckerFactory)new SpellCheckerFactory();
        var wanted = _preferred.Value.Where(tag => Short(tag) == language).ToList();
        if (language == "en") wanted.AddRange(["en-US", "en-GB"]);
        var there = wanted.Distinct(StringComparer.OrdinalIgnoreCase).Where(factory.IsSupported).ToList();
        if (there.Count == 0 && Supported(factory).FirstOrDefault(tag => Short(tag) == language) is { } any) there.Add(any);
        return made[language] = [.. there.Select(factory.CreateSpellChecker)];
    }

    static string Short(string tag) => tag.Split('-', '_')[0].ToLowerInvariant();

    static IReadOnlyList<string> Preferred()
    {
        try
        {
            if (GlobalizationPreferences.Languages is { Count: > 0 } languages) return [.. languages];
        }
        catch (Exception e) when (e is COMException or InvalidCastException) { Log.Write($"spelling: {e.Message}"); }
        return [CultureInfo.CurrentUICulture.Name is { Length: > 0 } name ? name : "en"];
    }

    static List<string> Supported(ISpellCheckerFactory factory)
    {
        var all = factory.SupportedLanguages();
        var one = new string[1];
        var tags = new List<string>();
        while (tags.Count < 500 && all.Next(1, one, IntPtr.Zero) == 0) tags.Add(one[0]);
        return tags;
    }

    public void Dispose() => _checkers.Dispose();

    [ComImport, Guid("7AB36653-1796-484B-BDFA-E74F1DB7C1DC")]
    class SpellCheckerFactory;

    // The methods in the order of spellcheck.h, as far as they are used.
    [ComImport, Guid("8E018A9D-2415-4677-BF08-794EA61F94BB"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISpellCheckerFactory
    {
        IEnumString SupportedLanguages();
        [return: MarshalAs(UnmanagedType.Bool)]
        bool IsSupported([MarshalAs(UnmanagedType.LPWStr)] string tag);
        ISpellChecker CreateSpellChecker([MarshalAs(UnmanagedType.LPWStr)] string tag);
    }

    [ComImport, Guid("B6FD0B71-E2BC-4653-8D05-F197E412770B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISpellChecker
    {
        [return: MarshalAs(UnmanagedType.LPWStr)]
        string LanguageTag();
        IEnumSpellingError Check([MarshalAs(UnmanagedType.LPWStr)] string text);
    }

    [ComImport, Guid("803E3BD4-2828-4410-8290-418D1D73C762"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IEnumSpellingError
    {
        [PreserveSig]
        int Next([MarshalAs(UnmanagedType.IUnknown)] out object? error);
    }
}
