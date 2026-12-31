// After a correction: does the changed word belong in the class's word list, and what exactly would be written there?
// A term with the way it was misheard behind it ("Fourier: fury a") is put right in every later lecture of the class,
// wherever those words are said. So an ordinary word is never offered as a mishearing, and nothing is written without a click.
// The Mac's word_offer.swift, with the dictionaries of Windows.
using System.Globalization;
using System.Text;

namespace Lectern.Core;

/// <summary>What a correction could add to a class's word list. Both is the line with the mishearing and TermOnly the one
/// without; null when it is not offered. Replaces is the line that is in the list now and gets the mishearing behind it.
/// Note says why the mishearing is left out, or what to think of before it goes in.</summary>
public sealed record WordOffer(string Class, string Term, string Heard)
{
    public string? Both { get; init; }
    public string? TermOnly { get; init; }
    public string? Replaces { get; init; }
    public string Note { get; init; } = "";
}

/// <summary>What a click on Add did, so that it can be taken back. Before is null for a list that was new.</summary>
public sealed record WordListChange(string File, byte[]? Before, byte[] After, string Line);

public static class WordOffers
{
    /// <summary>Words too common to be put right by a list, also as a pair: "of the".</summary>
    static readonly HashSet<string> Everyday = [.. """
        a about above after again all also am an and any are as at be because been before being below between both but by can could did do does
        doing down during each few for from further get go good had has have having he her here hers him his how i if in into is it its just let
        like look make many may me more most much my no nor not now of off on once one only or other our out over own quite really right said
        same say see she should so some such take than that the their them then there these they thing this those through to too two under until
        up us use very want was way we well were what when where which while who why will with would yes yet you your okay ok yeah um uh
        """.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)];

    /// <summary>Words that a dictionary can be too old for.</summary>
    static readonly HashSet<string> Newer = ["online", "offline", "website", "email", "internet", "software", "laptop", "app", "okay", "ok",
        "smartphone", "download", "upload", "workflow", "feedback", "database", "teamwork", "lifestyle", "startup", "blog", "podcast"];

    static readonly (string End, string Instead)[] Endings =
        [("ies", "y"), ("es", ""), ("s", ""), ("ied", "y"), ("ed", ""), ("ed", "e"), ("ing", ""), ("ing", "e")];

    const string HandComment = "# from: hand-edited word list";

    /// <summary>What this correction could add to the class's word list, one offer for each changed term. None for a sentence
    /// that was written anew, for a small fix, and for what the list has already. `list` is the text of the class's file,
    /// `common` that of _common.txt, and `others` the terms of the other classes, in lower case.</summary>
    public static IReadOnlyList<WordOffer> From(string old, string now, string cls, string list, string common, IReadOnlySet<string> others, ISpelling spelling)
    {
        if (cls.Length == 0) return [];
        var pairs = new List<(string Heard, string Term)>();
        foreach (var (heardNow, said) in Changes(old, now))
        {
            var pair = (Heard: string.Join(' ', heardNow), Term: string.Join(' ', said));
            if (!pairs.Any(p => Lower(p.Heard) == Lower(pair.Heard) && Lower(p.Term) == Lower(pair.Term))) pairs.Add(pair);
        }
        if (pairs.Count > 3) return [];   // that is another sentence, and no misheard term
        var own = Terms(list);
        var all = own.Concat(Terms(common)).ToList();
        var known = all.Select(r => Lower(r.Term)).ToHashSet();
        var offers = new List<WordOffer>();

        foreach (var (heard, term) in pairs)
        {
            var heardWords = heard.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            var termWords = term.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (heardWords.Length is < 1 or > 4 || termWords.Length is < 1 or > 3 || Letters(term).Length < 3
                || (heard + term).IndexOfAny([',', ':', '#', '@']) >= 0 || Alikeness(heard, term) < 0.5) continue;
            var (h, t) = (Lower(heard), Lower(term));
            // The same word in another form: "kilonewton" would turn every "kilonewtons" into it.
            if (new[] { "s", "es", "ed", "ing", "" }.Any(end => h + end == t || t + end == h)) continue;
            var heardIsOrdinary = heardWords.All(w => CanBeRight(w, spelling));
            if (heardIsOrdinary && termWords.All(w => IsOrdinary(w, spelling))) continue;   // "their" for "there": no list can tell them apart
            // The list puts this right already, alone or as part of a longer line: "squeeze theorem: squeeze thm".
            if (all.Any(row => Has(now, row.Term) && Has(row.Term, term) && row.Aliases.Any(a => Has(a, heard) && Has(old, a))
                || row.Aliases.Any(a => Lower(a) == h))) continue;

            var offer = new WordOffer(cls, term, heard);
            var line = own.FirstOrDefault(r => Lower(r.Term) == t);
            if (line is null && !known.Contains(t)) offer = offer with { TermOnly = term };
            var inLater = $"in later {cls} lectures";
            if (known.Contains(h))
                offer = offer with { Note = $"“{heard}” is a term in the word list itself, so it stays as it is {inLater}." };
            else if (heardIsOrdinary && (heardWords.Length == 1 || heardWords.All(w => Everyday.Contains(Lower(w)))))
                offer = offer with
                {
                    Note = heardWords.Length == 1 ? $"“{heard}” is an ordinary word, so Lectern does not replace it {inLater}."
                        : $"“{heard}” is said all the time, so Lectern does not replace it {inLater}.",
                };
            else if (Letters(h).Length < 3)
                offer = offer with { Note = $"“{heard}” is too short to replace it {inLater}." };
            else
            {
                var becomes = line?.Term ?? term;
                offer = offer with
                {
                    Both = line is null ? $"{term}: {heard}" : line.Line + (line.Aliases.Count > 0 ? ", " : line.Line.EndsWith(':') ? " " : ": ") + heard,
                    Replaces = line?.Line,
                    Note = heardIsOrdinary ? $"Careful: “{heard}” is made of ordinary words. Every “{heard}” {inLater} becomes “{becomes}”, also where it was right."
                        : $"Every “{heard}” {inLater} becomes “{becomes}”. Lectures you already have stay as they are.",
                };
            }
            if (offer.Both is null) offer = offer with { Note = offer.Note + $" By itself the word helps Lectern recognise {cls} lectures, and some speech models listen for it." };
            if (offer.TermOnly is not null && others.Contains(t))
                offer = offer with { Note = offer.Note + $" Another class lists “{term}” too, so it says less about which class a recording is from." };
            if (offer.Both is not null || offer.TermOnly is not null) offers.Add(offer);
        }
        return offers;
    }

    /// <summary>The offers for a lecture of this class, from the files in the Meetings folder. A list that can't be read gets none.</summary>
    public static IReadOnlyList<WordOffer> For(string old, string now, string cls, LecternPaths paths, ISpelling spelling)
    {
        if (cls.Length == 0 || Changes(old, now).Count == 0 || TextOf(ListFile(paths, cls)) is not { } list) return [];
        var others = new HashSet<string>();
        try
        {
            foreach (var file in Directory.Exists(paths.Vocab) ? Directory.GetFiles(paths.Vocab, "*.txt") : [])
            {
                var name = Path.GetFileNameWithoutExtension(file);
                if (name.StartsWith('_') || name.StartsWith('.') || WordLists.Fold(name) == WordLists.Fold(cls) || TextOf(file) is not { } text
                    || Lines(text).Any(l => Lower(l.Trim()) == "@noclass")) continue;
                others.UnionWith(Terms(text).Select(r => Lower(r.Term)));
            }
        }
        catch (Exception e) when (Files.IsBusy(e)) { }
        return From(old, now, cls, list, TextOf(ListFile(paths, "_common")) ?? "", others, spelling);
    }

    /// <summary>The places where a text was changed: what stood there, and what does now.</summary>
    public static IReadOnlyList<(IReadOnlyList<string> Heard, IReadOnlyList<string> Said)> Changes(string old, string now)
    {
        static string[] Words(string text) => [.. text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
            .Where(w => w != "[unclear]").Select(Bare).Where(w => w.Length > 0)];
        string[] a = Words(old), b = Words(now);
        var (gone, added) = Difference([.. a.Select(Lower)], [.. b.Select(Lower)]);
        var changes = new List<(IReadOnlyList<string>, IReadOnlyList<string>)>();
        int i = 0, j = 0;
        while (i < a.Length || j < b.Length)
        {
            List<string> heard = [], said = [];
            while (gone.Contains(i) || added.Contains(j))
            {
                if (gone.Contains(i)) heard.Add(a[i++]); else said.Add(b[j++]);
            }
            if (heard.Count > 0 || said.Count > 0) changes.Add((heard, said));
            i++;
            j++;
        }
        return changes;
    }

    /// <summary>Write this line into the class's word list: in the place of `replacing`, or at its end. Everything else in
    /// the file stays. Throws InvalidOperationException with a text to show.</summary>
    public static WordListChange Add(LecternPaths paths, string cls, string line, string? replacing)
    {
        if (!WordLists.IsSafe(cls)) throw new InvalidOperationException($"{cls} can't be the name of a file, so nothing was added.");
        var file = ListFile(paths, cls);
        try
        {
            if (!File.Exists(file))
            {
                var made = Encoding.UTF8.GetBytes(line + "\n");
                Files.WriteWhole(file, made);
                return new(file, null, made, line);
            }
            var before = ReadBytes(file);
            var (text, encoding, mark) = Decode(before);
            if (replacing is not null)
            {
                // The line itself, with whatever spaces it stands in.
                var at = -1;
                for (var from = 0; from < text.Length && at < 0;)
                {
                    var end = from;
                    while (end < text.Length && !IsNewline(text[end])) end++;
                    var here = text[from..end];
                    if (here.Trim().Trim('\uFEFF').Trim() == replacing) at = from + here.IndexOf(replacing, StringComparison.Ordinal);
                    from = end + 1;
                }
                if (at < 0) throw new InvalidOperationException($"The line “{replacing}” is not in the word list any more, so nothing was added.");
                text = text[..at] + line + text[(at + replacing.Length)..];
            }
            else
            {
                var end = text.Contains("\r\n") ? "\r\n" : "\n";
                // What follows a "# from: syllabus" counts as found there. This was added by hand.
                var marked = Terms(text).LastOrDefault()?.Marked;
                if (text.Length > 0 && !IsNewline(text[^1])) text += end;
                if (marked is not null && marked != "hand") text += HandComment + end;
                text += line + end;
            }
            var after = Encode(text, encoding, mark);
            Files.WriteWhole(file, after);
            return new(file, before, after, line);
        }
        catch (Exception e) when (Files.IsBusy(e))
        {
            throw new InvalidOperationException($"{Path.GetFileName(file)} can't be read, so nothing was added.", e);
        }
    }

    /// <summary>Take that back. False when somebody has changed the list since.</summary>
    public static bool TakeBack(WordListChange change)
    {
        try
        {
            if (!ReadBytes(change.File).AsSpan().SequenceEqual(change.After)) return false;
            if (change.Before is null) File.Delete(change.File);
            else Files.WriteWhole(change.File, change.Before);
            return true;
        }
        catch (Exception e) when (Files.IsBusy(e)) { return false; }
    }

    // MARK: words

    /// <summary>Whether people say this word outside the course too. Without an English dictionary every word counts as one.</summary>
    static bool IsOrdinary(string raw, ISpelling spelling)
    {
        var word = Lower(raw).Replace('’', '\'').Split('\'', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? "";
        if (word.Length == 0 || word.All(char.IsNumber)) return true;
        if (Everyday.Contains(word) || Newer.Contains(word) || spelling.Knows(word, "en") is null or true) return true;
        foreach (var (end, instead) in Endings)
        {
            if (word.Length <= end.Length + 2 || !word.EndsWith(end, StringComparison.Ordinal)) continue;
            var stem = word[..^end.Length] + instead;
            if (Newer.Contains(stem) || spelling.Knows(stem, "en") == true) return true;
            if (stem.Length > 1 && stem[^1] == stem[^2] && spelling.Knows(stem[..^1], "en") == true) return true;   // planned, running
        }
        // A lecture in another language: the languages this PC is set to.
        return spelling.Languages.Take(3).Where(l => l != "en").Any(l => spelling.Knows(word, l) == true || spelling.Knows(Capitalised(word), l) == true);
    }

    /// <summary>Whether a word that was heard may have been right somewhere else in the course. Stricter than IsOrdinary, which
    /// also judges the term, and a term can be a name: here French, Monday and doesn't are ordinary too.</summary>
    static bool CanBeRight(string raw, ISpelling spelling)
    {
        var word = Lower(raw).Replace('’', '\'');
        if (IsOrdinary(word, spelling) || word.Contains('\'') && !word.EndsWith("'s", StringComparison.Ordinal)) return true;
        return spelling.Knows(word, "en") == true || spelling.Knows(Capitalised(word), "en") == true;
    }

    static string Lower(string s) => s.ToLowerInvariant();

    static string Capitalised(string word) => word.Length == 0 ? word : char.ToUpperInvariant(word[0]) + word[1..];

    static Rune[] Letters(string s) => [.. s.EnumerateRunes().Where(Rune.IsLetter)];

    /// <summary>The word without what stands around it: “Fourier's,” is Fourier.</summary>
    static string Bare(string word)
    {
        word = word.Normalize(NormalizationForm.FormC);   // a Mac may write é in two characters
        int from = -1, to = 0, at = 0;
        foreach (var r in word.EnumerateRunes())
        {
            if (Rune.IsLetterOrDigit(r) || Rune.GetUnicodeCategory(r) is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark
                or UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber)
            {
                if (from < 0) from = at;
                to = at + r.Utf16SequenceLength;
            }
            at += r.Utf16SequenceLength;
        }
        var core = from < 0 ? "" : word[from..to];
        return core.EndsWith("'s", StringComparison.Ordinal) || core.EndsWith("’s", StringComparison.Ordinal) ? core[..^2] : core;
    }

    /// <summary>How much two spellings have in common, from 0 to 1. A mishearing sounds like the word, and mostly looks like it.</summary>
    static double Alikeness(string a, string b)
    {
        Rune[] x = Letters(Lower(a)), y = Letters(Lower(b));
        if (x.Length == 0 || y.Length == 0) return 0;
        var row = new int[y.Length + 1];
        foreach (var c in x)
        {
            var corner = 0;
            for (var j = 0; j < y.Length; j++)
            {
                var above = row[j + 1];
                row[j + 1] = c == y[j] ? corner + 1 : Math.Max(above, row[j]);
                corner = above;
            }
        }
        return 2.0 * row[y.Length] / (x.Length + y.Length);
    }

    /// <summary>Whether these words are in the text, one after the other, in capitals or not.</summary>
    static bool Has(string text, string words)
    {
        static string Plain(string t) => " " + string.Join(' ', t.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Select(w => Lower(Bare(w)))) + " ";
        return Plain(text).Contains(Plain(words), StringComparison.Ordinal);
    }

    /// <summary>Myers' diff, taking the same way as Swift's: which words of `a` went, and which of `b` came.</summary>
    static (HashSet<int> Gone, HashSet<int> Added) Difference(string[] a, string[] b)
    {
        int n = a.Length, m = b.Length;
        var trace = new List<int[]>();
        var v = new int[3];   // v[its middle + k]: how far along `a` diagonal k has come
        for (var d = 0; ; d++)
        {
            // Hardly anything in common in a very long text: all of one went. The table of the way would not fit.
            if (d > 2000) return ([.. Enumerable.Range(0, n)], [.. Enumerable.Range(0, m)]);
            var before = v;
            trace.Add(before);
            v = new int[2 * d + 1];
            var middle = before.Length / 2;
            for (var k = -d; k <= d; k += 2)
            {
                var x = d == 0 ? 0
                    : k == -d || k != d && before[middle + k - 1] < before[middle + k + 1] ? before[middle + k + 1]
                    : before[middle + k - 1] + 1;
                var y = x - k;
                while (x < n && y < m && a[x] == b[y]) { x++; y++; }
                v[d + k] = x;
                if (x >= n && y >= m) return Back(trace, n, m);
            }
        }
    }

    static (HashSet<int>, HashSet<int>) Back(List<int[]> trace, int x, int y)
    {
        HashSet<int> gone = [], added = [];
        for (var d = trace.Count - 1; d > 0; d--)
        {
            var v = trace[d];
            var middle = v.Length / 2;
            var k = x - y;
            var previous = k == -d || k != d && v[middle + k - 1] < v[middle + k + 1] ? k + 1 : k - 1;
            var fromX = v[middle + previous];
            var fromY = fromX - previous;
            while (x > fromX && y > fromY) { x--; y--; }
            if (y != fromY) added.Add(fromY); else gone.Add(fromX);
            (x, y) = (fromX, fromY);
        }
        return (gone, added);
    }

    // MARK: the files

    sealed record Row(string Term, IReadOnlyList<string> Aliases, string Line, string? Marked);

    static bool IsNewline(char c) => c is '\n' or '\r' or '\v' or '\f' or '\u0085' or '\u2028' or '\u2029';

    static string[] Lines(string text) => text.TrimStart('\uFEFF').Split(['\n', '\r', '\v', '\f', '\u0085', '\u2028', '\u2029'], StringSplitOptions.RemoveEmptyEntries);

    static List<Row> Terms(string text)
    {
        var rows = new List<Row>();
        string? marked = null;
        foreach (var raw in Lines(text))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line[0] == '@') continue;
            if (line[0] == '#')
            {
                var body = line[1..].Trim();
                if (body.StartsWith("from:", StringComparison.OrdinalIgnoreCase))
                    marked = Lower(body[5..].Trim()) switch
                    {
                        "canvas documents" or "canvas" => "canvas",
                        "syllabus" or "course files" => "syllabus",
                        "hand-edited word list" or "hand-edited" or "word list" => "hand",
                        _ => null,
                    };
                continue;
            }
            // As Swift splits it: an empty part is left out, so ": x" has the term "x".
            var parts = line.Split(':', 2, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            if (parts.Length == 0) continue;
            var aliases = parts.Length > 1 ? parts[1].Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries) : [];
            rows.Add(new(parts[0], aliases, line, marked));
        }
        return rows;
    }

    /// <summary>The file of a list, whatever case and Unicode form its name has (a Mac writes é in two characters).</summary>
    static string ListFile(LecternPaths paths, string name)
    {
        var usual = Path.Combine(paths.Vocab, name + ".txt");
        try
        {
            if (File.Exists(usual) || !Directory.Exists(paths.Vocab)) return usual;
            return Directory.GetFiles(paths.Vocab, "*.txt")
                .FirstOrDefault(f => WordLists.Fold(Path.GetFileNameWithoutExtension(f)) == WordLists.Fold(name)) ?? usual;
        }
        catch (Exception e) when (Files.IsBusy(e)) { return usual; }
    }

    static byte[] ReadBytes(string file)
    {
        using var open = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var all = new MemoryStream();
        open.CopyTo(all);
        return all.ToArray();
    }

    /// <summary>"" for a list that is not there, null for one that can't be read.</summary>
    static string? TextOf(string file)
    {
        try { return Decode(ReadBytes(file)).Text; }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return ""; }
        catch (Exception e) when (Files.IsBusy(e)) { return null; }
    }

    /// <summary>UTF-8 or UTF-16, else what Windows writes; and the byte order mark it began with.</summary>
    static (string Text, Encoding Encoding, byte[] Mark) Decode(byte[] raw)
    {
        foreach (var encoding in (Encoding[])[new UTF8Encoding(true), Encoding.Unicode, Encoding.BigEndianUnicode])
        {
            var mark = encoding.GetPreamble();
            if (raw.AsSpan().StartsWith(mark)) return (encoding.GetString(raw, mark.Length, raw.Length - mark.Length), encoding, mark);
        }
        try { return (new UTF8Encoding(false, true).GetString(raw), new UTF8Encoding(false), []); }
        catch (DecoderFallbackException) { return (Windows1252.GetString(raw), Windows1252, []); }
    }

    static Encoding Windows1252 => CodePagesEncodingProvider.Instance.GetEncoding(1252, EncoderFallback.ExceptionFallback, DecoderFallback.ReplacementFallback)!;

    static byte[] Encode(string text, Encoding encoding, byte[] mark)
    {
        try { return [.. mark, .. encoding.GetBytes(text)]; }
        catch (EncoderFallbackException) { return Encoding.UTF8.GetBytes(text); }   // a letter the old code page has not
    }
}
