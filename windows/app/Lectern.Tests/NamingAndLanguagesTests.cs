using System.Diagnostics;
using System.Text;
using System.Text.Json;
using Lectern.Core;
using Xunit;

public sealed class NamingAndLanguagesTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    static readonly string Root = Path.GetFullPath(Path.Combine(ScheduleTestFolder.TestData, "..", ".."));
    static readonly string Engine = Path.Combine(Root, "engine");

    public void Dispose() => _folder.Dispose();

    /// <summary>What the engine itself says, or null where there is no Python.</summary>
    static string? Python(string code, string? naming = null)
    {
        var start = new ProcessStartInfo(OperatingSystem.IsWindows() ? "python" : "python3") { RedirectStandardOutput = true, WorkingDirectory = Engine, StandardOutputEncoding = Encoding.UTF8 };
        foreach (var argument in (string[])["-X", "utf8", "-c", code]) start.ArgumentList.Add(argument);
        start.Environment["PYTHONPATH"] = Engine;
        if (naming is not null) start.Environment["NAMING_CONFIG"] = naming;
        try
        {
            using var python = Process.Start(start)!;
            var said = python.StandardOutput.ReadToEnd();
            python.WaitForExit();
            Assert.Equal(0, python.ExitCode);
            return said.Trim();
        }
        catch (System.ComponentModel.Win32Exception) { return null; }
    }

    static readonly string[][] Names =
    [
        ["date", "course_code", "number"], ["date", "sep_dash", "class", "sep_comma", "content_2"], ["text:LEC", "number", "text: – ", "fmt_upper", "class"],
        ["text: - ", "fmt_lower", "content", "text:_"], ["text:…"], ["text: "], ["time", "kind", "text:, ", "content_4", "content_3"],
    ];

    [Fact]
    public void ThePreviewIsWhatTheEngineWouldWrite()
    {
        if (Python($"import json, naming\nfor t in json.loads(r'''{JsonSerializer.Serialize(Names)}'''): print('|' + naming.preview(t) + '|')") is not { } said) return;
        Assert.Equal(said.ReplaceLineEndings("\n").Split('\n'), Names.Select(t => $"|{new NamingScheme("custom", t).Preview()}|"));
    }

    [Fact]
    public void ThePresetsAndLanguagesAreTheEngines()
    {
        if (Python("""
            import json, naming, languages
            print(json.dumps([[k, v["name"], v["tokens"]] for k, v in naming.PRESETS.items() if k != "current"]))
            print(json.dumps([t for t in naming.TOKENS if not t[0].startswith("sep_")]))
            print(json.dumps(languages.NAMES))
            print(json.dumps([languages.code_of(s) for s in ("fr", "FR-ca", " French ", "zh_Hans", "Klingon")]))
            """) is not { } said) return;
        var lines = said.ReplaceLineEndings("\n").Split('\n');
        static string Json(object value) => JsonSerializer.Serialize(value).Replace(" ", "");
        Assert.Equal(lines[0].Replace(" ", ""), Json(NamingScheme.Presets.Skip(1).Select(p => new object[] { p.Id, p.Name, p.Tokens })));
        Assert.Equal(lines[1].Replace(" ", ""), Json(NamingScheme.Fields.Concat(NamingScheme.Formats).Select(f => new[] { f.Id, f.Name })));
        Assert.Equal(JsonSerializer.Deserialize<Dictionary<string, string>>(lines[2])!.OrderBy(n => n.Key), ClassLanguage.Names.OrderBy(n => n.Key));
        Assert.Equal(lines[3].Replace(" ", ""), Json(new[] { "fr", "FR-ca", " French ", "zh_Hans", "Klingon" }.Select(ClassLanguage.Code)));
    }

    [Fact]
    public void TheEngineReadsTheSavedScheme()
    {
        var paths = _folder.Paths;
        Assert.Equal("current", NamingScheme.Load(paths).Preset);
        new NamingScheme("custom", ["date", "text: – ", "class", "text:a/b", "text:?", "class", "nonsense"]).Save(paths);
        var file = Path.Combine(paths.Support, "naming.json");
        Assert.Contains("text: – ", File.ReadAllText(file));
        Assert.Equal(["date", "text: – ", "class", "text:a b "], NamingScheme.Load(paths).Tokens);
        if (Python("import json, naming; print(json.dumps(naming.load()['tokens'], ensure_ascii=False))", file) is { } said)
            Assert.Equal("""["date", "text: – ", "class", "text:a b "]""", said);
        (NamingScheme.Load(paths) with { Preset = "short-topic" }).Save(paths);
        Assert.DoesNotContain("tokens", File.ReadAllText(file));
        Assert.Equal(["date", "class", "content_3"], NamingScheme.Load(paths).Tokens);
        Assert.Equal(["date", "text: ", "class", "text: ", "content_3"], NamingScheme.Load(paths).ForEditor());
        File.WriteAllText(file, """{"preset": 3, "tokens": {"a": 1}}""");
        Assert.Equal("current", NamingScheme.Load(paths).Preset);
    }

    [Fact]
    public void ANameIsEditedPieceByPiece()
    {
        var line = new NamingLine(["date", "text: – ", "class"]);
        Assert.Equal(["", " – ", ""], line.Texts);
        Assert.False(line.Insert("class", 0));
        Assert.True(line.Insert("number", 1));
        Assert.Equal(["date", "text: – ", "number", "class"], line.Tokens);
        line.Type(0, "LEC:");
        line.Move(0, 3);
        Assert.Equal(["text:LEC  – ", "number", "class", "date"], line.Tokens);
        line.Move(2, 0);
        Assert.Equal(["text:LEC  – ", "date", "number", "class"], line.Tokens);
        line.Move(1, 1);
        line.Remove(0);
        Assert.Equal(["text:LEC  – ", "number", "class"], line.Tokens);
        Assert.False(line.Uses("date"));
        Assert.True(line.Insert("fmt_upper", 9) && line.Insert("fmt_upper", 0));
    }

    [Fact]
    public void WhatTheChosenModelsWrite()
    {
        var paths = _folder.Paths with { Engine = Engine };
        var both = ModelLanguages.Of(paths, new Settings { DraftModel = "ultra", AccurateModel = "cohere2" });
        Assert.Equal("en", both.Offered[0]);
        Assert.Contains("fr", both.Offered);
        Assert.DoesNotContain("ja", both.Offered);
        Assert.DoesNotContain("sv", both.Offered);
        Assert.Contains("Parakeet Ultra does not know Japanese", both.Warning("ja"));
        Assert.Contains("the quick draft is the transcript", both.Warning("sv"));
        Assert.Equal(ClassLanguage.LeftOut, both.About("fr"));
        Assert.Equal("", both.Warning("en"));
        Assert.Contains("sv", ModelLanguages.Of(paths, new Settings { DraftModel = "ultra" }).Offered);
        Assert.Equal(["en"], ModelLanguages.Of(paths, new Settings { DraftModel = "v2", AccurateModel = "cohere2" }).Offered);
        Directory.CreateDirectory(paths.Support);
        File.WriteAllText(Path.Combine(paths.Support, "cloud-clients.json"), """{"draft": "a", "accurate": null, "clients": [{"id": "a"}]}""");
        Assert.Contains("ja", ModelLanguages.Of(paths, new Settings { DraftModel = "v2", AccurateModel = "cohere2" }).Offered);
    }
}
