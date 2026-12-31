// The school's Canvas, read with an access token of the user's. Only questions (GET), one after the other, and the
// token goes to that school's address and nowhere else, over HTTPS.
using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Lectern.Core;

public sealed record CanvasCourse(
    [property: JsonPropertyName("id")] long Id, [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("code")] string Code, [property: JsonPropertyName("className")] string ClassName)
{
    /// <summary>What a calendar may call the class: its @match line.</summary>
    public IReadOnlyList<string> Names => [.. new[] { Code, Name, ClassName }.Select(n => n.Trim().Replace(",", "")).Where(n => n.Length > 0).Distinct(StringComparer.OrdinalIgnoreCase)];
}

/// <summary>canvas.json, the same as on the Mac. Ignored: the courses the user removed, because they are no class.</summary>
public sealed record CanvasAccount(string Url, string User, IReadOnlyList<CanvasCourse> Courses, IReadOnlyList<long> Ignored);

/// <summary>What went wrong, in words for the user. Refused: Canvas itself said no.</summary>
public sealed class CanvasException(string message, HttpStatusCode? refused = null) : Exception(message)
{
    public HttpStatusCode? Refused => refused;
}

/// <summary>Makes a text unreadable for anybody but this Windows user, and readable again. Tests replace it.</summary>
public interface ISecretKeeper
{
    byte[] Protect(byte[] plain);
    byte[] Unprotect(byte[] kept);
}

/// <summary>canvas.json, and the token beside it: `{"protected": "…"}` where the Mac has a plain `{"token": "…"}`.</summary>
public sealed class CanvasFile(string support, ISecretKeeper secrets)
{
    readonly string _account = Environment.GetEnvironmentVariable("CANVAS_FILE") is { Length: > 0 } f ? f : Path.Combine(support, "canvas.json");
    string TokenFile => Environment.GetEnvironmentVariable("CANVAS_TOKEN_FILE") is { Length: > 0 } f ? f : Path.Combine(Path.GetDirectoryName(_account)!, "canvas-token.json");

    public CanvasAccount? Account
    {
        get
        {
            if (Files.ReadObject(_account) is not { } saved) return null;
            try
            {
                var url = saved["url"]?.GetValue<string>() ?? "";
                return url.Length == 0 ? null : new(url, saved["user"]?.GetValue<string>() ?? "",
                    [.. (saved["courses"]?.Deserialize<List<CanvasCourse>>() ?? []).Where(c => c is { Name: not null, Code: not null } && WordLists.IsSafe(c.ClassName ?? ""))],
                    saved["ignored"]?.Deserialize<List<long>>() ?? []);
            }
            catch (Exception e) when (e is JsonException or InvalidOperationException or FormatException) { return null; }
        }
    }

    public void Save(CanvasAccount account) => Files.WriteWhole(_account, new JsonObject
    {
        ["courses"] = JsonSerializer.SerializeToNode(account.Courses), ["ignored"] = JsonSerializer.SerializeToNode(account.Ignored),
        ["url"] = account.Url, ["user"] = account.User,
    }.ToJsonString(Files.Json) + "\n");

    /// <summary>"" when there is none, or another Windows user kept it.</summary>
    public string Token
    {
        get
        {
            try
            {
                return Files.ReadObject(TokenFile)?["protected"]?.GetValue<string>() is { Length: > 0 } kept
                    ? System.Text.Encoding.UTF8.GetString(secrets.Unprotect(Convert.FromBase64String(kept))) : "";
            }
            catch (Exception e) when (e is FormatException or InvalidOperationException or System.Security.Cryptography.CryptographicException) { return ""; }
        }
        set => Files.WriteWhole(TokenFile, new JsonObject { ["protected"] = Convert.ToBase64String(secrets.Protect(System.Text.Encoding.UTF8.GetBytes(value))) }.ToJsonString() + "\n");
    }

    public void Forget()
    {
        Files.Retry(() => File.Delete(TokenFile));   // the token first: without it nothing can be asked
        Files.Retry(() => File.Delete(_account));
    }
}

public sealed class CanvasClient : IDisposable
{
    const int MostPages = 20, MostRedirects = 8;
    const long LongestAnswer = 20_000_000;
    readonly HttpClient _http;
    readonly Uri _origin;
    readonly string _token;

    public CanvasClient(Uri origin, string token, HttpMessageHandler? transport = null)
    {
        (_origin, _token) = (origin, token);
        // Redirects by hand: a file lies on another server, which must not get the token.
        _http = new HttpClient(transport ?? new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false, ConnectTimeout = TimeSpan.FromSeconds(20) }, transport is null)
        {
            Timeout = TimeSpan.FromSeconds(60),
        };
        _http.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("Lectern", null));
    }

    public void Dispose() => _http.Dispose();

    bool IsSchool(Uri uri) => uri.Scheme == _origin.Scheme && uri.Host.Equals(_origin.Host, StringComparison.OrdinalIgnoreCase) && uri.Port == _origin.Port;
    bool MayAsk(Uri uri) => uri.Scheme == Uri.UriSchemeHttps || CanvasNames.IsThisPc(_origin) && CanvasNames.IsThisPc(uri);
    Uri Api(string path, string query = "per_page=50") => new(_origin, $"/api/v1/{path}?{query}");

    async Task<(byte[] Data, HttpResponseHeaders Headers)> Get(Uri uri, long most, CancellationToken stop)
    {
        try
        {
            for (var hops = 0; hops <= MostRedirects; hops++)
            {
                if (!MayAsk(uri)) throw new CanvasException("Canvas sent Lectern to an address without HTTPS.");
                using var ask = new HttpRequestMessage(HttpMethod.Get, uri);
                if (IsSchool(uri))
                {
                    ask.Headers.Authorization = new("Bearer", _token);
                    ask.Headers.Accept.Add(new("application/json"));
                }
                using var answer = await _http.SendAsync(ask, HttpCompletionOption.ResponseHeadersRead, stop).ConfigureAwait(false);
                if ((int)answer.StatusCode is >= 300 and < 400 && answer.Headers.Location is { } next) { uri = new(uri, next); continue; }
                var data = await Read(answer.Content, answer.IsSuccessStatusCode ? most : 100_000, stop).ConfigureAwait(false);
                if (!answer.IsSuccessStatusCode) throw new CanvasException(Why(data, answer.StatusCode), answer.StatusCode);
                return (data, answer.Headers);
            }
            throw new CanvasException("Canvas kept sending Lectern to another address.");
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new CanvasException("Canvas did not answer in time."); }
        catch (HttpRequestException e) { throw new CanvasException($"Canvas could not be reached. {(e.HttpRequestError == HttpRequestError.NameResolutionError ? "Check the address and your internet connection." : e.Message)}"); }
        catch (IOException) { throw new CanvasException("The connection to Canvas was lost."); }
    }

    static async Task<byte[]> Read(HttpContent content, long most, CancellationToken stop)
    {
        using var from = await content.ReadAsStreamAsync(stop).ConfigureAwait(false);
        using var all = new MemoryStream();
        var part = new byte[81920];
        // The timeout of HttpClient ends with the headers, so each part has one of its own.
        using var slow = CancellationTokenSource.CreateLinkedTokenSource(stop);
        while (true)
        {
            slow.CancelAfter(TimeSpan.FromSeconds(60));
            var n = await from.ReadAsync(part, slow.Token).ConfigureAwait(false);
            if (n == 0) return all.ToArray();
            if (all.Length + n > most) throw new CanvasException("Canvas sent more than Lectern reads.", HttpStatusCode.RequestEntityTooLarge);
            all.Write(part, 0, n);
        }
    }

    static string Why(byte[] data, HttpStatusCode status)
    {
        try
        {
            var said = JsonNode.Parse(data) as JsonObject;
            var words = Text(said, "message") ?? Text((said?["errors"] as JsonArray)?.FirstOrDefault() as JsonObject, "message");
            if (words is { Length: > 0 and < 300 }) return words;
        }
        catch (JsonException) { }
        return status switch
        {
            HttpStatusCode.Unauthorized => "Canvas rejected the token.",
            HttpStatusCode.Forbidden => "This token cannot read that.",
            HttpStatusCode.NotFound => "That Canvas address was not found.",
            _ => $"Canvas returned {(int)status}.",
        };
    }

    static JsonNode? Parse(byte[] data)
    {
        try { return JsonNode.Parse(data); }
        catch (JsonException) { throw new CanvasException("This address did not answer as Canvas does. Check it."); }
    }

    public async Task<JsonObject> One(string path, string query = "", CancellationToken stop = default) =>
        Parse((await Get(Api(path, query), LongestAnswer, stop).ConfigureAwait(false)).Data) as JsonObject ?? throw new CanvasException("Canvas sent an answer Lectern doesn't understand.");

    public async Task<IReadOnlyList<JsonObject>> List(string path, string query = "per_page=50", CancellationToken stop = default)
    {
        var all = new List<JsonObject>();
        Uri? at = Api(path, query);
        for (var page = 0; at is not null && page < MostPages; page++)
        {
            var (data, headers) = await Get(at, LongestAnswer, stop).ConfigureAwait(false);
            if (Parse(data) is JsonArray rows) all.AddRange(rows.OfType<JsonObject>());
            at = Next(headers, at);
        }
        return all;
    }

    static Uri? Next(HttpResponseHeaders headers, Uri from)
    {
        if (!headers.TryGetValues("Link", out var links)) return null;
        foreach (var link in string.Join(",", links).Split(','))
        {
            var bits = link.Split(';', StringSplitOptions.TrimEntries);
            if (bits.Length > 1 && bits.Skip(1).Any(b => b is "rel=\"next\"" or "rel=next") && Uri.TryCreate(from, bits[0].Trim('<', '>'), out var next)) return next;
        }
        return null;
    }

    public async Task<byte[]> Download(Uri file, long most, CancellationToken stop = default) => (await Get(file, most, stop).ConfigureAwait(false)).Data;

    public async Task<string> User(CancellationToken stop = default)
    {
        var self = await One("users/self", stop: stop).ConfigureAwait(false);
        return (Text(self, "name") ?? Text(self, "short_name") ?? "").Trim();
    }

    /// <summary>The courses the token can see. One that is known already keeps its class, so nothing is filed under a
    /// second name.</summary>
    public async Task<IReadOnlyList<CanvasCourse>> Courses(IReadOnlyCollection<long> ignored, IReadOnlyList<CanvasCourse> known, CancellationToken stop = default)
    {
        var rows = await List("courses", "enrollment_state=active&include[]=term&per_page=50", stop).ConfigureAwait(false);
        var before = known.GroupBy(c => c.Id).ToDictionary(g => g.Key, g => g.First());
        var taken = rows.Select(r => Id(r) is { } id ? before.GetValueOrDefault(id)?.ClassName : null).OfType<string>().ToHashSet(StringComparer.OrdinalIgnoreCase);
        var courses = new List<CanvasCourse>();
        foreach (var row in rows)
        {
            if (Yes(row, "access_restricted_by_date") || Text(row, "workflow_state") is "deleted" or "completed") continue;
            if (Id(row) is not { } id || ignored.Contains(id)) continue;
            var name = (Text(row, "name") ?? "").Trim();
            var old = before.GetValueOrDefault(id);
            var code = old?.Code ?? CanvasNames.CourseCode(Text(row, "course_code") ?? "");
            if (name.Length == 0 && code.Length == 0) continue;
            var cls = old?.ClassName ?? CanvasNames.ClassName(code, name, id, taken);
            taken.Add(cls);
            courses.Add(new(id, name.Length == 0 ? cls : name, code, cls));
            if (courses.Count >= 24) break;
        }
        return [.. courses.OrderBy(c => c.ClassName, StringComparer.CurrentCultureIgnoreCase)];
    }

    internal static string? Text(JsonObject? from, string name) => from?[name] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;
    internal static bool Yes(JsonObject from, string name) => from[name] is JsonValue v && v.TryGetValue<bool>(out var b) && b;
    internal static long? Number(JsonObject from, string name) => from[name] is JsonValue v && v.TryGetValue<long>(out var n) ? n : null;
    static long? Id(JsonObject from) => Number(from, "id");
}
