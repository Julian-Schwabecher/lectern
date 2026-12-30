// A word list as the engine reads it (transcribe_meetings.py), changed one line at a time. Lines it does not
// understand, comments, blank lines and their order stay as they are.
using System.IO;
using System.Text;

namespace Lectern.App.Pages;

/// <summary>One line of words: how it is written, and how it was misheard.</summary>
public sealed record WordEntry(string Word, IReadOnlyList<string> Heard);

public sealed class WordListText
{
    private static readonly string[] directives = ["@match:", "@about:", "@folder:"];
    private readonly List<(string Text, string End)> lines = [];

    public WordListText(string text)
    {
        var from = 0;
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] is not ('\r' or '\n')) continue;
            var length = text[i] == '\r' && i + 1 < text.Length && text[i + 1] == '\n' ? 2 : 1;
            lines.Add((text[from..i], text.Substring(i, length)));
            from = (i += length - 1) + 1;
        }
        if (from < text.Length) lines.Add((text[from..], ""));
    }

    public override string ToString() => string.Concat(lines.Select(l => l.Text + l.End));

    /// <summary>The engine's reading of a file: UTF-8, else what Windows writes.</summary>
    public static string Decode(byte[] raw)
    {
        if (raw is [0xFF, 0xFE, ..]) return Encoding.Unicode.GetString(raw, 2, raw.Length - 2);
        if (raw is [0xFE, 0xFF, ..]) return Encoding.BigEndianUnicode.GetString(raw, 2, raw.Length - 2);
        var bom = raw is [0xEF, 0xBB, 0xBF, ..] ? 3 : 0;
        try { return new UTF8Encoding(false, true).GetString(raw, bom, raw.Length - bom); }
        catch (DecoderFallbackException) { return CodePagesEncodingProvider.Instance.GetEncoding(1252)!.GetString(raw); }
    }

    /// <summary>The text of a list, or why it can't be read. Neither: there is no such file.</summary>
    public static (string? Text, string? Error) Read(string file)
    {
        try { return (File.Exists(file) ? Decode(File.ReadAllBytes(file)) : null, null); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return (null, e.Message); }
    }

    // MARK: the @ lines

    private static bool Is(string line, string directive) => line.Trim().StartsWith(directive, StringComparison.OrdinalIgnoreCase);
    private static string After(string line) => line[(line.IndexOf(':') + 1)..].Trim();
    private string First(string directive) => lines.FirstOrDefault(l => Is(l.Text, directive)).Text is { } line ? After(line) : "";

    /// <summary>Every @match line counts.</summary>
    public string Match => string.Join(", ", lines.Where(l => Is(l.Text, "@match:")).SelectMany(l => After(l.Text).Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)));
    public string About => First("@about:");
    public string Folder => First("@folder:");
    /// <summary>Words for a folder of recordings that is no class.</summary>
    public bool NoClass => lines.Any(l => l.Text.Trim().Equals("@noclass", StringComparison.OrdinalIgnoreCase));

    public void SetMatch(string value) => Set(0, Match, value);
    public void SetAbout(string value) => Set(1, About, value);
    public void SetFolder(string value) => Set(2, Folder, value);

    private void Set(int which, string now, string value)
    {
        var name = directives[which];
        value = value.ReplaceLineEndings(" ").Trim();
        if (value == now) return;
        var first = lines.FindIndex(l => Is(l.Text, name));
        if (value == "") { lines.RemoveAll(l => Is(l.Text, name)); return; }
        var line = $"{name} {value}";
        if (first < 0) { Insert(Place(which), line); return; }
        lines[first] = (line, lines[first].End);
        // The one line now says all of them.
        if (which == 0) for (var i = lines.Count - 1; i > first; i--) if (Is(lines[i].Text, name)) lines.RemoveAt(i);
    }

    /// <summary>Where a new @ line goes: in the order match, about, folder, else below the comments at the top.</summary>
    private int Place(int which)
    {
        var before = lines.FindLastIndex(l => directives.Take(which).Any(d => Is(l.Text, d)));
        if (before >= 0) return before + 1;
        var after = lines.FindIndex(l => directives.Skip(which + 1).Any(d => Is(l.Text, d)));
        if (after >= 0) return after;
        var other = lines.FindLastIndex(l => l.Text.Trim().StartsWith('@'));
        if (other >= 0) return other + 1;
        var i = 0;
        while (i < lines.Count && lines[i].Text.Trim().StartsWith('#')) i++;
        return i < lines.Count && lines[i].Text.Trim() == "" ? i + 1 : i == lines.Count ? i : 0;
    }

    private void Insert(int at, string line)
    {
        var end = lines.FirstOrDefault(l => l.End != "").End ?? "\n";
        if (at > 0 && lines[at - 1].End == "") lines[at - 1] = (lines[at - 1].Text, end);
        lines.Insert(at, (line, end));
    }

    // MARK: the words

    private static bool IsWord(string line) => line.Trim() is { Length: > 0 } t && t[0] is not ('#' or '@' or ':');
    private List<int> At => [.. Enumerable.Range(0, lines.Count).Where(i => IsWord(lines[i].Text))];

    public IReadOnlyList<WordEntry> Words => [.. At.Select(i =>
    {
        var parts = lines[i].Text.Trim().Split(':', 2);
        return new WordEntry(parts[0].Trim(), parts.Length > 1 ? Heard(parts[1]) : []);
    })];

    public static IReadOnlyList<string> Heard(string commas) => commas.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);

    private static string Line(string word, string heard) =>
        Heard(heard) is { Count: > 0 } h ? $"{word.Trim()}: {string.Join(", ", h)}" : word.Trim();

    /// <summary>What is wrong with a word, or null. <paramref name="but"/>: the entry being changed.</summary>
    public string? Problem(string word, int? but = null) =>
        word.Trim() is not { Length: > 0 } w ? "Type the word as it should be written."
        : w.Contains(':') ? "The word can't have a colon: what follows one counts as a mishearing."
        : w[0] is '#' or '@' ? "A word can't start with # or @."
        : Words.Where((_, i) => i != but).Any(x => x.Word.Equals(w, StringComparison.OrdinalIgnoreCase)) ? "This word is on the list already."
        : null;

    /// <summary>After the last word, so it is part of the list and not of what follows.</summary>
    public void Add(string word, string heard) => Insert(At is { Count: > 0 } at ? at[^1] + 1 : lines.Count, Line(word, heard));

    public void Change(int word, string to, string heard)
    {
        var i = At[word];
        lines[i] = (Line(to, heard), lines[i].End);
    }

    public void Remove(int word) => lines.RemoveAt(At[word]);
}
