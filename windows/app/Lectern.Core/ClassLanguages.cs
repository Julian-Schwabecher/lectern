// The language of a class ("@language: fr" in its word list), and what the chosen models make of it. The names are those
// of languages.py, which reads the same line; which language a model writes is in models.json.
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public static class ClassLanguage
{
    public const string English = "en";

    /// <summary>As NAMES in languages.py. A test compares them.</summary>
    public static readonly IReadOnlyDictionary<string, string> Names = new Dictionary<string, string>
    {
        ["ar"] = "Arabic", ["bg"] = "Bulgarian", ["cs"] = "Czech", ["da"] = "Danish", ["de"] = "German", ["el"] = "Greek", ["en"] = "English",
        ["es"] = "Spanish", ["et"] = "Estonian", ["fi"] = "Finnish", ["fr"] = "French", ["hr"] = "Croatian", ["hu"] = "Hungarian",
        ["it"] = "Italian", ["ja"] = "Japanese", ["ko"] = "Korean", ["lt"] = "Lithuanian", ["lv"] = "Latvian", ["mt"] = "Maltese",
        ["nl"] = "Dutch", ["pl"] = "Polish", ["pt"] = "Portuguese", ["ro"] = "Romanian", ["ru"] = "Russian", ["sk"] = "Slovak",
        ["sl"] = "Slovenian", ["sv"] = "Swedish", ["uk"] = "Ukrainian", ["vi"] = "Vietnamese", ["zh"] = "Chinese",
    };

    public static string Name(string code) => Names.GetValueOrDefault(code) ?? $"“{code}”";

    /// <summary>"fr", "FR-CA" and "French" are all fr. What is no language stays as it was written, and "" is English.</summary>
    public static string Code(string said)
    {
        var low = string.Join(' ', said.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)).Trim('"', '\'', '“', '”', '.').ToLowerInvariant();
        if (low.Length == 0) return English;
        if (Names.FirstOrDefault(n => n.Value.Equals(low, StringComparison.OrdinalIgnoreCase)).Key is { } code) return code;
        var brief = low.Split('-', '_')[0];
        return Names.ContainsKey(brief) ? brief : low;
    }

    public const string LeftOut = "Left out, because Lectern only does it in English: keeping just the questions of students, spoken maths as formulas, and which slide a paragraph belongs to.";
}

/// <summary>What the models of Settings write. Accurate null: no accurate model has a say, because the pass is off or a
/// cloud service does it.</summary>
public sealed record ModelLanguages(IReadOnlySet<string> Draft, IReadOnlySet<string>? Accurate, string DraftName, string AccurateName)
{
    /// <summary>The languages both write, English first.</summary>
    public IReadOnlyList<string> Offered => [.. Draft.Where(l => Accurate?.Contains(l) != false).Append(ClassLanguage.English).Distinct()
        .OrderBy(l => l != ClassLanguage.English).ThenBy(ClassLanguage.Name, StringComparer.CurrentCulture)];

    /// <summary>What a class in this language has to expect of the chosen models, or "".</summary>
    public string Warning(string language) =>
        language == ClassLanguage.English ? ""
        : !Draft.Contains(language) ? $"{DraftName} does not know {ClassLanguage.Name(language)}, so recordings of this class wait in the Inbox. Choose another draft model in Settings."
        : Accurate?.Contains(language) == false ? $"{AccurateName} does not know {ClassLanguage.Name(language)}, so the quick draft is the transcript. Settings has accurate models that do."
        : "";

    /// <summary>What the picker says below it.</summary>
    public string About(string language) =>
        language == ClassLanguage.English ? "What the lectures are in. The list has the languages that both chosen models know."
        : Warning(language) is { Length: > 0 } warning ? warning : ClassLanguage.LeftOut;

    public static ModelLanguages Of(LecternPaths paths, Settings settings)
    {
        var catalog = Files.ReadObject(Path.Combine(paths.Engine, "models.json"));
        IReadOnlySet<string> every = ClassLanguage.Names.Keys.ToHashSet();
        var (draftModel, draftName) = Model("fast", settings.DraftModel is { Length: > 0 } chosen ? chosen : Text(catalog?["windows"]?["default_fast"]), "The draft model");
        var (accurateModel, accurateName) = Model("accurate", settings.AccurateModel, "The accurate model");
        // A cloud service that got a pass (cloud_clients.py) takes any language.
        var clients = Files.ReadObject(Environment.GetEnvironmentVariable("CLOUD_CLIENTS") is { Length: > 0 } file ? file : Path.Combine(paths.Support, "cloud-clients.json"));
        bool Cloud(string pass) => Text(clients?[pass]) is { Length: > 0 } id && (clients!["clients"] as JsonArray)?.OfType<JsonObject>().Any(c => Text(c["id"]) == id) == true;
        return new(Cloud("draft") ? every : draftModel, Cloud("accurate") || settings.AccurateModel is "off" or "" ? null : accurateModel, draftName, accurateName);

        (IReadOnlySet<string>, string) Model(string pass, string? id, string otherwise)
        {
            var model = (catalog?["windows"]?[pass] as JsonArray)?.OfType<JsonObject>().FirstOrDefault(m => Text(m["id"]) == id);
            var group = Text(model?["languages"]) is { } name ? catalog?["languages"]?[name] as JsonArray : null;
            return ((group?.Select(Text).OfType<string>() ?? [ClassLanguage.English]).ToHashSet(), Text(model?["name"]) ?? otherwise);
        }
    }

    static string? Text(JsonNode? node) => node?.GetValueKind() == JsonValueKind.String ? node.GetValue<string>() : null;
}
