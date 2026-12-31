using System.ComponentModel;
using System.Diagnostics;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>The machine that makes the accurate version instead of this PC, over SSH (transcribe_meetings.py, ACCURATE_HOST).</summary>
public static partial class GpuMachine
{
    // Not a dash first: ssh would take it for an option.
    [GeneratedRegex(@"^[A-Za-z0-9._:][A-Za-z0-9._:-]*@[A-Za-z0-9._:][A-Za-z0-9._:-]*\z")]
    private static partial Regex Login();
    [GeneratedRegex(@"^[\p{L}\p{N}._][\p{L}\p{N}._ -]*(/[\p{L}\p{N}._ -]+)*\z")]
    private static partial Regex Folder();

    /// <summary>me@192.168.1.20 or me@gpu.</summary>
    public static bool IsLogin(string text) => Login().IsMatch(text);

    /// <summary>What is wrong with a folder under that machine's home, or null. The engine clears old jobs in it.</summary>
    public static string? FolderProblem(string text) =>
        Folder().IsMatch(text) && !text.Split('/').Any(part => part.Trim() is "." or "..") ? null : "That is no folder under its home. One looks like meeting-asr or work/meeting-asr.";

    /// <summary>Settings after a machine was named or taken away. A pass that was off gets that machine's model, or nothing would be
    /// sent; and a model for a graphics card goes with the machine when this PC has no such card.</summary>
    public static Settings Follow(Settings now, bool named, bool cardHere) =>
        named && now.AccurateModel is "off" or "" ? now with { AccurateModel = Model }
        : !named && !cardHere && now.AccurateModel == Model ? now with { AccurateModel = "off", WakeAtNight = now.WakeAtNight && now.DraftAtNight }
        : now;

    /// <summary>What the Mac recommends for a machine with an NVIDIA card (models.json, level gpu8).</summary>
    const string Model = "cohere2";

    /// <summary>Null when the machine answers and has all the accurate pass needs, or what is missing.</summary>
    public static async Task<string?> TestAsync(string login, string folder, string ssh = "ssh", TimeSpan? patience = null)
    {
        if (!IsLogin(login)) return "That is no SSH login yet. One looks like me@192.168.1.20 or me@gpu.";
        if (FolderProblem(folder) is { } wrong) return wrong;
        var start = new ProcessStartInfo(ssh) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
        // The engine's own options: nobody is there to type a password at night.
        foreach (var option in (string[])["-o", "BatchMode=yes", "-o", "ConnectTimeout=15", login,
            $"cd '{folder}' 2>/dev/null || echo no-folder; test -x venv/bin/python || echo no-venv; command -v ffmpeg >/dev/null || echo no-ffmpeg; "
            + "nvidia-smi >/dev/null 2>&1 || echo no-card; echo asked"]) start.ArgumentList.Add(option);
        try
        {
            using var process = Process.Start(start)!;
            process.StandardInput.Close();
            var output = process.StandardOutput.ReadToEndAsync();
            var error = process.StandardError.ReadToEndAsync();
            using var limit = new CancellationTokenSource(patience ?? TimeSpan.FromSeconds(30));
            try { await process.WaitForExitAsync(limit.Token).ConfigureAwait(false); }
            catch (OperationCanceledException)
            {
                AgentRun.End(process);
                return $"{login} did not answer in time.";
            }
            var (said, wrongs) = ((await output.ConfigureAwait(false)).Split('\n', StringSplitOptions.TrimEntries), await error.ConfigureAwait(false));
            if (!said.Contains("asked")) return Unreached(login, wrongs);
            if (said.Contains("no-folder")) return $"{login} answers, but has no folder {folder} in its home.";
            if (said.Contains("no-venv")) return $"{login} answers, but {folder} has no venv with the accurate pass's tools.";
            if (said.Contains("no-ffmpeg")) return $"{login} answers, but has no ffmpeg.";
            return said.Contains("no-card") ? $"{login} answers, but nvidia-smi finds no NVIDIA card there." : null;
        }
        catch (Win32Exception) { return "This PC has no SSH client. Add OpenSSH Client in Windows Settings, System, Optional features."; }
    }

    static string Unreached(string login, string error) =>
        error.Contains("Host key verification failed") ? $"This PC doesn't know {login} yet. Connect once in Terminal with: ssh {login}"
        : error.Contains("REMOTE HOST IDENTIFICATION") ? $"The key of {login} has changed. Check that it is still your machine, then connect once in Terminal."
        : error.Contains("Permission denied") ? $"{login} did not let this PC in. It needs a key that works without a password."
        : error.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).LastOrDefault() is { } last ? $"{login} can't be reached: {last}"
        : $"{login} can't be reached.";
}

/// <summary>The Claude Code CLI, where transcribe_meetings.py looks for it.</summary>
public static class ClaudeCode
{
    public static string? Find(LecternPaths paths)
    {
        var typed = AgentFiles.Read(AgentFiles.Draft(paths))?.GetValueOrDefault("CLAUDE_BIN");
        if (typed is { Length: > 0 }) return File.Exists(typed) ? typed : null;
        string[] names = OperatingSystem.IsWindows() ? ["claude.exe", "claude.cmd"] : ["claude"];
        return (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Append(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin"))
            .SelectMany(folder => names.Select(name => Path.Combine(folder.Trim('"'), name))).FirstOrDefault(File.Exists);
    }
}
