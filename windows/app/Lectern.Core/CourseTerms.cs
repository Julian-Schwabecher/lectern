// The words of a class out of its documents: a port of courseTerms, gatheredTerms and mergeDictionaryTerms on the Mac
// (app/onboarding.swift, app/dictionary.swift), so both write the same word lists. One difference: a line with a colon in it is no
// term here, because the engine takes what follows the colon for a mishearing and replaces it everywhere.
using System.Text;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>Where a word of a list is from: the line "# from: …" above it.</summary>
public enum TermSource { Syllabus, Canvas, Hand }

/// <summary>The text of one document of a class.</summary>
public sealed record CourseText(TermSource Source, string Name, string Text);

public sealed record CourseTerm(string Term, TermSource Source);

public static partial class CourseTerms
{
    static readonly HashSet<string> Common = [.. """
        the a an of and or to for in on with from by at as is are was were be this that these those into over under about your our their its
        week lecture lectures chapter notes note introduction intro summary example examples homework assignment question questions page slides
        slide class course today agenda overview review practice problem problems solution part section unit module reading readings due date
        office hours syllabus schedule outline appendix figure table lab tutorial practical studio welcome hello important please students
        student instructor professor exam midterm final quiz grade grades policy policies academic integrity textbook required recommended
        learning objectives objective goal goals topic topics
        """.Split((char[])[' ', '\n', '\r'], StringSplitOptions.RemoveEmptyEntries)];

    [GeneratedRegex("^[A-Za-z]{2,5}[0-9]{2,4}[A-Za-z]?$")] private static partial Regex Code();

    static string Bare(string word)
    {
        int from = 0, to = word.Length;
        while (from < to && char.IsPunctuation(word[from])) from++;
        while (to > from && char.IsPunctuation(word[to - 1])) to--;
        return word[from..to];
    }

    static string[] Words(string s) => s.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);

    /// <summary>Headings, list items and short lines that say something, in the order of the text.</summary>
    public static IReadOnlyList<string> In(string text, int limit = 40)
    {
        var found = new List<string>();
        var seen = new HashSet<string>();
        foreach (var raw in text.Split(['\n', '\r', '\u000B', '\u000C', '\u0085', '\u2028', '\u2029'], StringSplitOptions.RemoveEmptyEntries))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line.Contains("http") || line.Contains("www.")) continue;
            if (line[0] is '#' or '-' or '*' or '•' || line.Length <= 70 && !line.Contains(". ") && Words(line).Length <= 6) Consider(line);
            if (found.Count >= limit) break;
        }
        return found;

        void Consider(string raw)
        {
            var s = raw.TrimStart('#', '-', '*', '•', '·').Trim().Trim('.', ':', ';', ',');
            // A comment, an @ line and a mishearing are written with these, so no word may bring them along.
            if (s.Length is 0 or > 60 || s[0] is '@' or '#' || s.Contains(':') || s.Contains('?') || s.Contains(". ")) return;
            var words = Words(s);
            if (words.Length is 0 or > 5) return;
            var cores = words.Select(w => Bare(w).ToLowerInvariant()).ToArray();
            if (!cores.Any(c => c.Length >= 3 && !Common.Contains(c))) return;
            if (words.Length == 1)
            {
                var whole = Bare(words[0]);
                if (Code().IsMatch(whole) || WordLists.IsOneDigitCode(whole) || WordLists.IsNumberCode(whole)) return;
                if (!whole.Contains('-') && whole.Length < 8) return;
            }
            if (seen.Add(string.Join(" ", cores))) found.Add(string.Join(" ", words));
        }
    }

    /// <summary>The words of all documents of a class, those of its syllabus first.</summary>
    public static IReadOnlyList<CourseTerm> Gather(IEnumerable<CourseText> documents, int limit = 120)
    {
        var all = new List<CourseTerm>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var document in documents.OrderBy(d => d.Source).ThenBy(d => d.Name, StringComparer.Ordinal))
            foreach (var term in In(document.Text, limit))
            {
                if (seen.Add(term)) all.Add(new(term, document.Source));
                if (all.Count >= limit) return all;
            }
        return all;
    }

    /// <summary>The terms that only one class has. A word two courses share cannot tell them apart.</summary>
    public static IReadOnlyDictionary<string, IReadOnlyList<CourseTerm>> Unique(IReadOnlyDictionary<string, IReadOnlyList<CourseTerm>> byClass)
    {
        var classes = byClass.Values.SelectMany(terms => terms.Select(t => t.Term).Distinct(StringComparer.OrdinalIgnoreCase))
            .GroupBy(t => t, StringComparer.OrdinalIgnoreCase).ToDictionary(g => g.Key, g => g.Count(), StringComparer.OrdinalIgnoreCase);
        return byClass.ToDictionary(c => c.Key, c => (IReadOnlyList<CourseTerm>)[.. c.Value.Where(t => classes[t.Term] == 1)]);
    }
}

/// <summary>A word list as text: what the engine, the Mac and this app read in it the same way.</summary>
public static class ListText
{
    /// <summary>The engine's reading of a file: UTF-8, else what Windows writes.</summary>
    public static string Decode(byte[] raw)
    {
        if (raw is [0xFF, 0xFE, ..]) return Encoding.Unicode.GetString(raw, 2, raw.Length - 2);
        if (raw is [0xFE, 0xFF, ..]) return Encoding.BigEndianUnicode.GetString(raw, 2, raw.Length - 2);
        var bom = raw is [0xEF, 0xBB, 0xBF, ..] ? 3 : 0;
        try { return new UTF8Encoding(false, true).GetString(raw, bom, raw.Length - bom); }
        catch (DecoderFallbackException) { return CodePagesEncodingProvider.Instance.GetEncoding(1252)!.GetString(raw); }
    }

    public static string SourceLine(TermSource source) => source switch
    {
        TermSource.Syllabus => "# from: syllabus", TermSource.Canvas => "# from: Canvas documents", _ => "# from: hand-edited word list",
    };

    /// <summary>What a comment says about the words below it, or null when it says nothing about that.</summary>
    public static TermSource? SourceOf(string line)
    {
        var s = line.Trim().TrimStart('#').Trim();
        if (!line.TrimStart().StartsWith('#') || !s.StartsWith("from:", StringComparison.OrdinalIgnoreCase)) return null;
        return s[5..].Trim().ToLowerInvariant() switch
        {
            "canvas documents" or "canvas" => TermSource.Canvas,
            "syllabus" or "course files" => TermSource.Syllabus,
            _ => TermSource.Hand,
        };
    }

    public static string[] Lines(string text) => text.TrimStart('\uFEFF').ReplaceLineEndings("\n").Split('\n');

    /// <summary>What follows "@name:" on the first such line, or "".</summary>
    public static string Directive(string text, string name) =>
        Lines(text).Select(l => l.Trim()).FirstOrDefault(l => l.StartsWith(name + ":", StringComparison.OrdinalIgnoreCase))?[(name.Length + 1)..].Trim() ?? "";

    public static bool IsNoClass(string text) => Lines(text).Any(l => l.Trim().Equals("@noclass", StringComparison.OrdinalIgnoreCase));

    /// <summary>The words, without how they were misheard.</summary>
    public static IEnumerable<string> Terms(string text) =>
        Lines(text).Select(l => l.Trim()).Where(l => l.Length > 0 && l[0] is not ('#' or '@' or ':')).Select(l => l.Split(':')[0].Trim());

    static IEnumerable<string> Names(string commas) => commas.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);

    /// <summary>The names in a list that holds nothing else, as Lectern writes it when a class is first recorded, or null.</summary>
    public static IReadOnlyList<string>? BareNames(string text)
    {
        var lines = Lines(text).Select(l => l.Trim()).Where(l => l.Length > 0).ToList();
        return lines.Count == 1 && lines[0].StartsWith("@match:", StringComparison.OrdinalIgnoreCase) ? [.. Names(lines[0]["@match:".Length..])] : null;
    }

    static string Match(IEnumerable<string> names) => $"@match: {string.Join(", ", names.Distinct(StringComparer.OrdinalIgnoreCase))}\n";

    static int AddTerms(StringBuilder to, IEnumerable<CourseTerm> terms, HashSet<string> have)
    {
        var added = 0;
        TermSource? last = null;
        foreach (var (term, source) in terms.Where(t => have.Add(t.Term)))
        {
            if (last != source) to.Append(SourceLine(source)).Append('\n');
            last = source;
            to.Append(term).Append('\n');
            added++;
        }
        return added;
    }

    /// <summary>The list with new terms at its end. What is in it stays as it is.</summary>
    public static (string Text, int Added) Merge(string text, IEnumerable<CourseTerm> terms, IReadOnlyList<string> names, string about)
    {
        var have = Terms(text).ToHashSet(StringComparer.OrdinalIgnoreCase);
        text = text.TrimStart('\uFEFF');
        if (BareNames(text) is { } own) text = Match(own.Concat(names));   // the course's names join the ones Lectern wrote
        else if (Directive(text, "@match") == "" && names.Count > 0 && !Lines(text).Any(l => l.Trim().StartsWith("@match:", StringComparison.OrdinalIgnoreCase))) text = Match(names) + text;
        var all = new StringBuilder(text);
        void End() { if (all.Length > 0 && all[^1] != '\n') all.Append('\n'); }
        if (about.Length > 0 && Directive(text, "@about") == "") { End(); all.Append($"@about: {about}\n"); }
        End();
        var added = AddTerms(all, terms, have);
        return (all.ToString(), added);
    }

    /// <summary>A new list. `first`: the comment that says what it was started from.</summary>
    public static (string Text, int Added) Start(string first, IEnumerable<CourseTerm> terms, IReadOnlyList<string> names, string about = "", string sources = "")
    {
        var all = new StringBuilder($"# {first}\n# Guesses. Delete ordinary words, and any term another class would also say.\n");
        if (names.Count > 0) all.Append(Match(names));
        if (about.Length > 0) all.Append($"@about: {about}\n");
        if (sources.Length > 0) all.Append($"@sources: {sources}\n");
        all.Append('\n');
        var added = AddTerms(all, terms, new(StringComparer.OrdinalIgnoreCase));
        return (all.ToString(), added);
    }
}
