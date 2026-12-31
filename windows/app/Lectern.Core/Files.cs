using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>Small files that another program can read, sync or hold open at any moment.</summary>
public static class Files
{
    public static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,   // names stay readable, as in the engine's files
    };

    static readonly UTF8Encoding Utf8 = new(encoderShouldEmitUTF8Identifier: false);

    /// <summary>Replaces the file in one step, so nobody reads half of it and a power cut leaves the old one.</summary>
    public static void WriteWhole(string path, string text) => WriteWhole(path, Utf8.GetBytes(text));

    /// <summary>For a file that keeps an encoding of its own.</summary>
    public static void WriteWhole(string path, byte[] bytes)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        // The dot keeps the engine and the library from taking it for a file of their own.
        var part = Path.Combine(Path.GetDirectoryName(path)!, $".{Path.GetFileName(path)}.{Guid.NewGuid():N}.part");
        try
        {
            using (var file = new FileStream(part, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                file.Write(bytes);
                file.Flush(flushToDisk: true);
            }
            Retry(() => File.Move(part, path, overwrite: true));
        }
        catch
        {
            try { File.Delete(part); } catch (Exception e) when (IsBusy(e)) { }
            throw;
        }
    }

    public static void WriteJson<T>(string path, T value) => WriteWhole(path, JsonSerializer.Serialize(value, Json) + "\n");

    /// <summary>Null when it is not there, or is no JSON of this kind.</summary>
    public static T? ReadJson<T>(string path) where T : class
    {
        try { return JsonSerializer.Deserialize<T>(ReadText(path), Json); }
        catch (Exception e) when (e is JsonException || IsBusy(e)) { return null; }
    }

    public static JsonObject? ReadObject(string path)
    {
        try { return JsonNode.Parse(ReadText(path)) as JsonObject; }
        catch (Exception e) when (e is JsonException || IsBusy(e)) { return null; }
    }

    /// <summary>Reads a file that the engine or a sync program may be replacing at the same time.</summary>
    public static string ReadText(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var reader = new StreamReader(file, Utf8, detectEncodingFromByteOrderMarks: true);
        return reader.ReadToEnd();
    }

    /// <summary>A virus scanner or OneDrive holds a new file for a moment. That is no reason to fail.</summary>
    public static void Retry(Action action)
    {
        for (var tries = 1; ; tries++)
        {
            try { action(); return; }
            catch (Exception e) when (tries < 8 && e is IOException or UnauthorizedAccessException && e is not (FileNotFoundException or DirectoryNotFoundException))
            {
                Thread.Sleep(40 * tries);
            }
        }
    }

    public static bool IsBusy(Exception e) => e is IOException or UnauthorizedAccessException;

    static readonly HashSet<string> Reserved = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };

    /// <summary>A name Windows takes for a file or folder. "/" and ":" become what the Mac makes of them.</summary>
    public static string SafeName(string raw)
    {
        var name = new StringBuilder();
        foreach (var c in raw.Trim())
            name.Append(c switch { '/' or '\\' => '-', ':' => '.', '"' => '\'', '<' or '>' or '|' or '?' or '*' => ' ', < ' ' => ' ', _ => c });
        var safe = name.ToString().TrimStart('.').Trim().TrimEnd('.', ' ');
        return Reserved.Contains(safe.Split('.')[0]) ? "_" + safe : safe;
    }
}

/// <summary>One log for the app and the engine, as on the Mac.</summary>
public static class Log
{
    static readonly Lock Gate = new();
    public static string? File { get; set; }

    public static void Write(string line)
    {
        if (File is not { } path) return;
        lock (Gate)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                using var file = new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
                file.Write(Encoding.UTF8.GetBytes($"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {line}\n"));
            }
            catch (Exception e) when (Files.IsBusy(e)) { }   // a full disk must not end a recording over its log
        }
    }
}
