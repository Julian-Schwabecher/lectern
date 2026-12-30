namespace Lectern.Core;

public static class PathsOf
{
    static string? Env(string name) => Environment.GetEnvironmentVariable(name) is { Length: > 0 } value ? value : null;

    public static string Support() => Path.GetFullPath(Env("LECTERN_SUPPORT")
        ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Lectern"));

    /// <summary>The environment wins, then the folder of Settings, then the default of the engine.</summary>
    public static LecternPaths Resolve(string? chosenMeetings = null) => new(Support(),
        Path.GetFullPath(Env("MEETINGS_DIR") ?? (string.IsNullOrWhiteSpace(chosenMeetings) ? null : chosenMeetings)
            ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Documents", "Lectern")),
        Env("TRANSCRIBER") is { } script ? Path.GetDirectoryName(Path.GetFullPath(script))! : Path.Combine(AppContext.BaseDirectory, "engine"));

    // Below the support folder, as the engine has them.
    /// <summary>Setup puts Python and ffmpeg in the usual place, whatever LECTERN_SUPPORT says.</summary>
    public static string Runtime(this LecternPaths p) =>
        Path.Combine(p.Support, "runtime") is var own && Directory.Exists(own) ? own
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Lectern", "runtime");
    public static string Python(this LecternPaths p) => Path.Combine(p.Runtime(), "python", "python.exe");
    public static string VenvPython(this LecternPaths p) => Path.Combine(p.Support, "venv", "Scripts", "python.exe");
    public static string Tool(this LecternPaths p, string name) => Path.Combine(p.Runtime(), "bin", name + ".exe");
    public static string Script(this LecternPaths p) => Path.Combine(p.Engine, "transcribe_meetings.py");
    public static string Models(this LecternPaths p) => Path.Combine(p.Support, "Models");
    public static string Caches(this LecternPaths p) => Environment.GetEnvironmentVariable("CACHES_DIR") is { Length: > 0 } c ? c : Path.Combine(p.Support, "Caches");
    public static string LogFile(this LecternPaths p) => Path.Combine(p.Support, "Logs", "meeting-transcriber.log");
    public static string Agents(this LecternPaths p) => Path.Combine(p.Support, "agents");
    /// <summary>Where a recording is while it runs, and stays until it is in the Inbox.</summary>
    public static string Work(this LecternPaths p) => Path.Combine(p.Support, "Recording");
    public static string SettingsFile(this LecternPaths p) => Path.Combine(p.Support, "settings.json");
}
