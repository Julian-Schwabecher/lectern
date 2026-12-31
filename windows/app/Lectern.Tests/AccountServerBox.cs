using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Lectern.Core;

/// <summary>The repository's own stand-in for the account server (app/testbed/fakes/account_server.py), on 127.0.0.1 with a folder
/// of its own. Its docstring has the /_test/ calls.</summary>
public sealed class AccountServerBox : IDisposable
{
    readonly Process _python;
    readonly string _folder;
    readonly HttpClient _test = new(new SocketsHttpHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(30) };

    public string Url { get; }
    public string AppKey { get; }
    public AccountConfig Config => new(Url, AppKey);

    AccountServerBox(Process python, string folder, string url, string appKey) => (_python, _folder, Url, AppKey) = (python, folder, url, appKey);

    /// <summary>Null where there is no Python.</summary>
    public static AccountServerBox? Start(int accessSeconds = 3600)
    {
        var script = Path.Combine(App(), "testbed", "fakes", "account_server.py");
        var folder = Directory.CreateTempSubdirectory("lectern-account-server-").FullName;
        var start = new ProcessStartInfo(OperatingSystem.IsWindows() ? "python" : "python3")
        {
            RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8,
        };
        foreach (var argument in (string[])["-X", "utf8", script, folder, "--port", "0", "--access-seconds", $"{accessSeconds}"]) start.ArgumentList.Add(argument);
        Process python;
        try { python = Process.Start(start)!; }
        catch (System.ComponentModel.Win32Exception)
        {
            Directory.Delete(folder, true);
            return null;
        }
        // Read all the time, or a server that complains a lot would stand still.
        var complaints = new StringBuilder();
        python.ErrorDataReceived += (_, e) => { lock (complaints) complaints.AppendLine(e.Data); };
        python.BeginErrorReadLine();
        var line = python.StandardOutput.ReadLineAsync();
        if (!line.Wait(TimeSpan.FromSeconds(30)) || line.Result is not { } said)
        {
            python.Kill(true);
            python.WaitForExit();
            lock (complaints) throw new InvalidOperationException("The stand-in server did not start: " + complaints);
        }
        using var json = JsonDocument.Parse(said);
        return new(python, folder, json.RootElement.GetProperty("url").GetString()!, json.RootElement.GetProperty("app_key").GetString()!);
    }

    /// <summary>The repository's app folder: found as the test data is, or, when the build went somewhere else, from this file.</summary>
    static string App([CallerFilePath] string here = "")
    {
        try { return Path.GetFullPath(Path.Combine(ScheduleTestFolder.TestData, "..")); }
        catch (DirectoryNotFoundException) { return Path.GetFullPath(Path.Combine(here, "..", "..", "..", "..", "app")); }
    }

    bool _stopped;

    /// <summary>May be called twice: a test stops the server itself to see what follows.</summary>
    public void Dispose()
    {
        if (_stopped) return;
        _stopped = true;
        _test.Dispose();
        try { _python.Kill(true); } catch (InvalidOperationException) { }
        _python.WaitForExit();
        _python.Dispose();
        try { Directory.Delete(_folder, true); } catch (IOException) { }
    }

    async Task<JsonElement> Ask(HttpMethod method, string what, object? body = null)
    {
        using var ask = new HttpRequestMessage(method, $"{Url}/_test/{what}");
        if (body is not null) ask.Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json");
        using var answer = await _test.SendAsync(ask);
        var said = await answer.Content.ReadAsStringAsync();
        if (!answer.IsSuccessStatusCode) throw new InvalidOperationException($"/_test/{what}: {said}");
        using var json = JsonDocument.Parse(said);
        return json.RootElement.Clone();
    }

    /// <summary>The code that was "mailed". Empty when there is none that still counts.</summary>
    public async Task<string> CodeAsync(string email) =>
        (await Ask(HttpMethod.Get, "code?email=" + Uri.EscapeDataString(email))).GetProperty("code").GetString() ?? "";

    public Task FaultAsync(string on, string kind, int times = 1, int skip = 0, double seconds = 0, string to = "") =>
        Ask(HttpMethod.Post, "fault", new { on, kind, times, skip, seconds, to });

    public Task ClearFaultsAsync() => Ask(HttpMethod.Delete, "fault");
    public Task ForgetCallsAsync() => Ask(HttpMethod.Delete, "calls");

    public async Task<List<(string Call, int Status)>> CallsAsync() =>
        [.. (await Ask(HttpMethod.Get, "calls")).EnumerateArray().Select(c => (c.GetProperty("call").GetString()!, c.GetProperty("status").GetInt32()))];

    public Task ExpireAsync(string email) => Ask(HttpMethod.Post, "expire", new { email });
    public Task EndSessionsAsync(string email) => Ask(HttpMethod.Post, "end-sessions", new { email });

    public Task LimitsAsync(long? bytesAllowed = null, long? recordBytes = null, long? changesBytes = null) =>
        Ask(HttpMethod.Post, "limits", new { bytes_allowed = bytesAllowed, record_bytes = recordBytes, changes_bytes = changesBytes });

    /// <summary>{"account", "records", "sessions"}.</summary>
    public Task<JsonElement> StateAsync(string email) => Ask(HttpMethod.Get, "state?email=" + Uri.EscapeDataString(email));

    public Task BackupAsync() => Ask(HttpMethod.Post, "backup");
    public Task RestoreAsync() => Ask(HttpMethod.Post, "restore");
}
