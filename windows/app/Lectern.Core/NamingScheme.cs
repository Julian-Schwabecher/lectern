// How lectures are named: naming.json, as the Mac and naming.py have it. naming.py gives the names; what is here is for
// the editor and its preview, and a test holds both against each other.
using System.Text;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public sealed record NamingPreset(string Id, string Name, IReadOnlyList<string> Tokens);

/// <summary>A token is a field such as "date", or fixed text: "text: – ".</summary>
public sealed record NamingScheme(string Preset, IReadOnlyList<string> Tokens)
{
    const string TextPrefix = "text:";

    public static readonly IReadOnlyList<(string Id, string Name)> Fields =
    [
        ("date", "Date"), ("time", "Time"), ("course_code", "Course code"), ("class", "Class name"), ("kind", "Lecture kind"), ("number", "Lecture number"),
        ("content", "Content"), ("content_2", "Content, 2 words"), ("content_3", "Content, 3 words"), ("content_4", "Content, 4 words"),
    ];
    /// <summary>They change the field behind them, and can be there more than once.</summary>
    public static readonly IReadOnlyList<(string Id, string Name)> Formats = [("fmt_upper", "Uppercase next"), ("fmt_lower", "Lowercase next")];
    static readonly Dictionary<string, string> Separators = new()
    {
        ["sep_dash"] = " – ", ["sep_hyphen"] = "-", ["sep_comma"] = ", ", ["sep_underscore"] = "_", ["sep_dot"] = ".", ["sep_space"] = " ",
    };

    public static readonly IReadOnlyList<NamingPreset> Presets =
    [
        new("current", "Current", ["date", "text: ", "time", "text: ", "class", "text: – ", "content"]),
        new("course-number", "Course and lecture number", ["date", "course_code", "number"]),
        new("short-topic", "Date, class, and 3-word topic", ["date", "class", "content_3"]),
        new("custom", "Custom", ["date", "class", "content_2"]),
    ];

    public static NamingPreset PresetOf(string id) => Presets.FirstOrDefault(p => p.Id == id) ?? Presets[0];
    public static bool IsField(string token) => Fields.Any(f => f.Id == token);
    public static bool IsFormat(string token) => Formats.Any(f => f.Id == token);
    public static bool IsText(string token) => token.StartsWith(TextPrefix, StringComparison.Ordinal);
    public static string TextOf(string token) => token[TextPrefix.Length..];
    public static string AsText(string value) => TextPrefix + value;
    public static string NameOf(string token) => Fields.Concat(Formats).FirstOrDefault(f => f.Id == token).Name ?? token;

    public string Name => PresetOf(Preset).Name;

    /// <summary>What a file name on Windows or a Mac can't hold is a space.</summary>
    public static string CleanText(string value) => string.Concat(value.Select(c => c is '/' or '\\' or ':' or '"' or '<' or '>' or '|' or '?' or '*' or < ' ' ? ' ' : c));

    /// <summary>Unknown pieces and second fields go, texts beside each other become one.</summary>
    public static IReadOnlyList<string> Clean(IEnumerable<string> tokens)
    {
        var all = new List<string>();
        foreach (var token in tokens)
        {
            if (IsText(token))
            {
                var text = CleanText(TextOf(token));
                if (text.Length == 0) continue;
                if (all.Count > 0 && IsText(all[^1])) all[^1] += text; else all.Add(AsText(text));
            }
            else if (IsFormat(token) || Separators.ContainsKey(token) || IsField(token) && !all.Contains(token)) all.Add(token);
        }
        return all;
    }

    /// <summary>The tokens as the editor shows them: every space and dash is text that can be changed.</summary>
    public IReadOnlyList<string> ForEditor()
    {
        var all = new List<string>();
        foreach (var token in Tokens)
        {
            if (Separators.TryGetValue(token, out var separator)) { all.Add(AsText(separator)); continue; }
            if (IsField(token) && all.Count > 0 && IsField(all[^1])) all.Add(AsText(" "));
            all.Add(token);
        }
        return Clean(all);
    }

    static readonly Dictionary<string, string> Sample = new()
    {
        ["date"] = "2026-10-19", ["time"] = "15.28", ["course_code"] = "MAT101", ["class"] = "Calculus", ["kind"] = "Lecture", ["number"] = "04",
        ["content"] = "Constant multiple rule", ["content_2"] = "Constant multiple", ["content_3"] = "Constant multiple rule", ["content_4"] = "Constant multiple rule",
    };

    /// <summary>The name a lecture would get. naming.py's format_scheme() with every field known.</summary>
    public string Preview()
    {
        if (Preset == "current") return "2026-10-19 15.28 Calculus – Constant multiple rule";
        static bool Separates(string s) => s.All(c => char.IsWhiteSpace(c) || "–—-,_.:".Contains(c));
        var chunks = new List<(bool Field, string Text)>();
        var format = "";
        foreach (var token in Tokens)
        {
            if (IsText(token)) chunks.Add((false, TextOf(token)));
            else if (Separators.TryGetValue(token, out var separator)) chunks.Add((false, separator));
            else if (IsFormat(token)) format = token;
            else if (Sample.TryGetValue(token, out var value))
            {
                chunks.Add((true, format switch { "fmt_upper" => value.ToUpperInvariant(), "fmt_lower" => value.ToLowerInvariant(), _ => value }));
                format = "";
            }
        }
        while (chunks.Count > 0 && !chunks[0].Field && Separates(chunks[0].Text)) chunks.RemoveAt(0);
        while (chunks.Count > 0 && !chunks[^1].Field && Separates(chunks[^1].Text)) chunks.RemoveAt(chunks.Count - 1);
        var name = new StringBuilder();
        for (var i = 0; i < chunks.Count; i++)
        {
            if (i > 0 && chunks[i].Field && chunks[i - 1].Field) name.Append(' ');
            name.Append(chunks[i].Text);
        }
        return name.ToString().Trim() is { Length: > 0 } whole ? whole : "2026-10-19 15.28 Calculus";
    }

    static string FileOf(LecternPaths paths) => Environment.GetEnvironmentVariable("NAMING_CONFIG") is { Length: > 0 } f ? f : Path.Combine(paths.Support, "naming.json");

    /// <summary>The saved scheme. Without a file, or with one that can't be read, it is Current.</summary>
    public static NamingScheme Load(LecternPaths paths)
    {
        var saved = Files.ReadObject(FileOf(paths));
        static string? Text(JsonNode? n) => n?.GetValueKind() == System.Text.Json.JsonValueKind.String ? n.GetValue<string>() : null;
        var preset = PresetOf(Text(saved?["preset"]) ?? "current");
        var tokens = preset.Id == "custom" ? Clean((saved?["tokens"] as JsonArray)?.Select(Text).OfType<string>() ?? []) : preset.Tokens;
        return new(preset.Id, tokens.Count > 0 ? tokens : preset.Tokens);
    }

    public void Save(LecternPaths paths)
    {
        var json = new JsonObject { ["preset"] = Preset };
        if (Preset == "custom") json["tokens"] = new JsonArray([.. (Clean(Tokens) is { Count: > 0 } t ? t : ["date"]).Select(x => (JsonNode)x)]);
        Files.WriteWhole(FileOf(paths), json.ToJsonString(Files.Json) + "\n");
    }
}

/// <summary>A name while it is edited: text, block, text, block, …, text. Gap n is the text before block n.</summary>
public sealed class NamingLine
{
    readonly List<string> _texts = [""];
    readonly List<string> _blocks = [];

    public NamingLine(IEnumerable<string> tokens)
    {
        foreach (var token in NamingScheme.Clean(tokens))
            if (NamingScheme.IsText(token)) _texts[^1] += NamingScheme.TextOf(token);
            else { _blocks.Add(token); _texts.Add(""); }
    }

    public IReadOnlyList<string> Texts => _texts;
    public IReadOnlyList<string> Blocks => _blocks;

    public IReadOnlyList<string> Tokens
    {
        get
        {
            var all = new List<string>();
            for (var i = 0; i < _texts.Count; i++)
            {
                if (_texts[i].Length > 0) all.Add(NamingScheme.AsText(_texts[i]));
                if (i < _blocks.Count) all.Add(_blocks[i]);
            }
            return all;
        }
    }

    public bool Uses(string field) => NamingScheme.IsField(field) && _blocks.Contains(field);

    public void Type(int gap, string text) => _texts[gap] = NamingScheme.CleanText(text);

    /// <summary>Behind the text of this gap. False: a field can be in a name only once.</summary>
    public bool Insert(string block, int gap)
    {
        if (Uses(block)) return false;
        gap = Math.Clamp(gap, 0, _blocks.Count);
        _blocks.Insert(gap, block);
        _texts.Insert(gap + 1, "");
        return true;
    }

    public void Remove(int block)
    {
        _blocks.RemoveAt(block);
        _texts[block] += _texts[block + 1];
        _texts.RemoveAt(block + 1);
    }

    /// <summary>To the end of the text of another gap. The gaps are counted with the block still in its place.</summary>
    public void Move(int block, int gap)
    {
        if (gap == block) return;   // it stands behind that text already
        var it = _blocks[block];
        Remove(block);
        Insert(it, gap > block ? gap - 1 : gap);
    }
}
