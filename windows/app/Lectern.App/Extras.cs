// What the window needs beyond Contracts.cs, all of it its own: formulas, the microphone's switch in Windows, looks, word lists.
using System.IO;
using System.Text.Json;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.App;

/// <summary>The words From up to, not including, To of a turn's text are this formula: `math_spans` in the transcript's JSON.</summary>
public sealed record MathSpan(int From, int To, string Latex);

/// <summary>The formulas of a transcript, by turn. Contracts.cs has no place for them, so they are read from the same file.</summary>
public static class Notation
{
    /// <summary>For sample lectures, which have no file.</summary>
    public static Func<Transcript, int, IReadOnlyList<MathSpan>>? Pretend { get; set; }

    public static IReadOnlyDictionary<int, IReadOnlyList<MathSpan>> Of(Transcript transcript)
    {
        Dictionary<int, IReadOnlyList<MathSpan>> all = [];
        if (Pretend is { } pretend)
        {
            for (var i = 0; i < transcript.Turns.Count; i++) if (pretend(transcript, i) is { Count: > 0 } spans) all[i] = spans;
            return all;
        }
        try
        {
            using var file = new FileStream(transcript.Lecture.JsonPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bytes = new byte[file.Length];
            file.ReadExactly(bytes);
            if (bytes.AsSpan().IndexOf("\"math_spans\""u8) < 0) return all;   // most have none, and to look costs less than to read it all
            file.Position = 0;
            using var json = JsonDocument.Parse(file);
            if (!json.RootElement.TryGetProperty("turns", out var turns)) return all;
            var turn = 0;
            foreach (var raw in turns.EnumerateArray())
            {
                // The transcript leaves out turns without text.
                if (!raw.TryGetProperty("text", out var text) || string.IsNullOrWhiteSpace(text.GetString())) continue;
                if (turn >= transcript.Turns.Count) break;
                if (raw.TryGetProperty("math_spans", out var spans) && spans.ValueKind == JsonValueKind.Array)
                    all[turn] = [.. spans.EnumerateArray().Select(s => new MathSpan(s.GetProperty("from").GetInt32(), s.GetProperty("to").GetInt32(), s.GetProperty("latex").GetString() ?? "")).Where(s => s.To > s.From && s.Latex != "")];
                turn++;
            }
        }
        // Then the words stay as they were said.
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException or InvalidOperationException or KeyNotFoundException or FormatException) { all.Clear(); }
        return all;
    }
}

public enum Microphone { Unknown, Allowed, Denied }

/// <summary>Windows' own switch for the microphone (Settings, Privacy & security, Microphone).</summary>
public static class MicrophoneAccess
{
    /// <summary>For pictures and tests.</summary>
    public static Microphone? Pretend { get; set; }

    public static Microphone State
    {
        get
        {
            if (Pretend is { } pretend) return pretend;
            const string key = @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
            foreach (var root in new[] { Registry.LocalMachine, Registry.CurrentUser })
                foreach (var path in new[] { key, key + @"\NonPackaged" })
                {
                    using var at = root.OpenSubKey(path);
                    if (at?.GetValue("Value") is "Deny") return Microphone.Denied;
                }
            using var user = Registry.CurrentUser.OpenSubKey(key);
            return user?.GetValue("Value") is "Allow" ? Microphone.Allowed : Microphone.Unknown;
        }
    }

    public static void OpenSettings() => Open.Link("ms-settings:privacy-microphone");
}

/// <summary>What only this window remembers: colours of the classes, its size, the size of the text.</summary>
public sealed class WindowState
{
    public Dictionary<string, int> ClassColours { get; set; } = [];
    /// <summary>Those of them that Lectern gave by itself.</summary>
    public HashSet<string> AutomaticColours { get; set; } = [];
    public Dictionary<string, string> ClassIcons { get; set; } = [];
    public double Width { get; set; } = 1360;
    public double Height { get; set; } = 840;
    public double? Left { get; set; }
    public double? Top { get; set; }
    public bool Maximized { get; set; }
    public bool NavigationClosed { get; set; }
    public bool ContentsClosed { get; set; }
    public double TextSize { get; set; } = 15;
    public double Speed { get; set; } = 1;
    /// <summary>Said once: that the app stays in the notification area.</summary>
    public bool SaidItStays { get; set; }
    /// <summary>Said once: that the study tools run in the cloud.</summary>
    public bool HandOverNoted { get; set; }

    private string? file;

    public static WindowState Load(string? support)
    {
        var file = support is null ? null : Path.Combine(support, "window.json");
        WindowState? state = null;
        try { if (File.Exists(file)) state = JsonSerializer.Deserialize<WindowState>(File.ReadAllText(file)); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { }
        state ??= new();
        state.ClassColours ??= [];
        state.ClassIcons ??= [];
        state.AutomaticColours ??= [];
        state.file = file;
        return state;
    }

    public void Save()
    {
        if (file is null) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllText(file + ".new", JsonSerializer.Serialize(this));
            File.Move(file + ".new", file, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }   // only looks, never worth a message
    }
}

/// <summary>A class's word list, `Vocab\Class.txt`: a class is there when its list is.</summary>
public sealed class ClassLists(LecternPaths paths)
{
    private static readonly char[] never = [.. Path.GetInvalidFileNameChars()];

    public IReadOnlyList<string> Names => Directory.Exists(paths.Vocab)
        ? [.. Directory.EnumerateFiles(paths.Vocab, "*.txt").Select(Path.GetFileNameWithoutExtension).OfType<string>()
            .Where(n => !n.StartsWith('_')).Order(StringComparer.CurrentCultureIgnoreCase)]
        : [];

    public string PathOf(string cls) => Path.Combine(paths.Vocab, cls + ".txt");

    public string Read(string cls) => File.Exists(PathOf(cls)) ? File.ReadAllText(PathOf(cls)) : "";

    /// <summary>What is wrong with a name for a new class, or null.</summary>
    public string? Problem(string name) =>
        name.Trim() is not { Length: > 0 } n ? "Type a name."
        : n.IndexOfAny(never) >= 0 || n.StartsWith('_') || n.EndsWith('.') ? "A class name can't start with _, end with a dot, or have any of these: \\ / : * ? \" < > |"
        : Names.Contains(n, StringComparer.OrdinalIgnoreCase) ? "There is a class with this name already."
        : null;

    /// <summary>Whole or not at all, so the engine never reads half a list.</summary>
    public void Save(string cls, string text)
    {
        Directory.CreateDirectory(paths.Vocab);
        var file = PathOf(cls);
        File.WriteAllText(file + ".new", text.ReplaceLineEndings("\n"));
        File.Move(file + ".new", file, overwrite: true);
    }
}
