// A word list as the engine reads it (transcribe_meetings.py), changed one line at a time. Lines it does not
// understand, comments, blank lines and their order stay as they are.
using System.IO;
using Lectern.Core;

namespace Lectern.App.Pages;

/// <summary>One line of words: how it is written, how it was misheard, and where it is from.</summary>
public sealed record WordEntry(string Word, IReadOnlyList<string> Heard, TermSource Source = TermSource.Hand);

public sealed class WordListText
{
    private static readonly string[] directives = ["@match:", "@about:", "@language:", "@folder:", "@sources:", "@remind:"];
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
    public static string Decode(byte[] raw) => ListText.Decode(raw);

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

    public void SetMatch(string value) => Set(0, Match, value);
    public void SetAbout(string value) => Set(1, About, value);
    public void SetFolder(string value) => Set(3, Folder, value);

    /// <summary>A code such as "fr". English is the list without the line.</summary>
    public string Language => ClassLanguage.Code(First("@language:"));
    public void SetLanguage(string code)
    {
        if (code != Language) Set(2, First("@language:"), code == ClassLanguage.English ? "" : code);
    }

    /// <summary>The folder with the class's course files, read for new words.</summary>
    public string Sources => First("@sources:");
    public void SetSources(string value) => Set(4, Sources, value);

    /// <summary>Whether tutorials count as the class's, and not only its lectures.</summary>
    public bool Tutorials => lines.Any(l => Is(l.Text, "@remind:") && l.Text.Contains("tutorial", StringComparison.OrdinalIgnoreCase));
    public void SetTutorials(bool on)
    {
        if (on != Tutorials) Set(5, First("@remind:"), on ? "lectures, tutorials" : "");
    }

    /// <summary>A folder of recordings that is no course, such as a career fair.</summary>
    public bool NoClass => lines.Any(l => IsNoClass(l.Text));
    private static bool IsNoClass(string line) => line.Trim().Equals("@noclass", StringComparison.OrdinalIgnoreCase);
    public void SetNoClass(bool on)
    {
        if (on == NoClass) return;
        if (on) Insert(0, "@noclass"); else lines.RemoveAll(l => IsNoClass(l.Text));
    }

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

    public IReadOnlyList<WordEntry> Words
    {
        get
        {
            var all = new List<WordEntry>();
            var source = TermSource.Hand;   // until a comment says something else
            foreach (var (text, _) in lines)
            {
                if (ListText.SourceOf(text) is { } said) source = said;
                if (!IsWord(text)) continue;
                var parts = text.Trim().Split(':', 2);
                all.Add(new(parts[0].Trim(), parts.Length > 1 ? Heard(parts[1]) : [], source));
            }
            return all;
        }
    }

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

    /// <summary>After the last word that was typed by hand, so it is part of the list and not of what follows, and does
    /// not count as one from the documents. Without such a word: above those.</summary>
    public void Add(string word, string heard)
    {
        var last = Words.ToList().FindLastIndex(w => w.Source == TermSource.Hand);
        var gathered = lines.FindIndex(l => ListText.SourceOf(l.Text) is not null);
        Insert(last >= 0 ? At[last] + 1 : gathered >= 0 ? gathered : lines.Count, Line(word, heard));
    }

    public void Change(int word, string to, string heard)
    {
        var i = At[word];
        lines[i] = (Line(to, heard), lines[i].End);
    }

    public void Remove(int word) => lines.RemoveAt(At[word]);
}
