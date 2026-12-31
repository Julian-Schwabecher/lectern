using System.Net;
using System.Net.Http.Headers;

namespace Lectern.Core;

/// <summary>What updates need of Windows and of the rest of Lectern.</summary>
public interface IUpdateHost
{
    Version Ours { get; }
    int WindowsBuild { get; }
    /// <summary>Makes the folder so that no other account can write in it.</summary>
    void MakePrivate(string folder);
    /// <summary>In bytes, on the disk of this folder.</summary>
    long Free(string folder);
    /// <summary>Why no update can start now, in a sentence, or null. `byItself`: nobody asked for it, so also not while
    /// Lectern is being used or a class is about to begin.</summary>
    string? InTheWay(bool byItself);
    /// <summary>The last thing the process does when it ends, after the recorder has let go of everything. Null takes it back.</summary>
    void AtTheEnd(Action? act);
    /// <summary>Starts the installer that `file` has open. The file stays open until Windows has started it.</summary>
    void Run(string installer, IReadOnlyList<string> arguments);
}

/// <summary>What is remembered between two starts, updates.json in the support folder.</summary>
public sealed record UpdateMemory
{
    public DateTimeOffset? LastCheck { get; init; }
    /// <summary>The version whose installer was started last. When it is not the one that runs, the installer failed.</summary>
    public string? Tried { get; init; }
}

/// <summary>
/// Looks for a newer Lectern once a day, downloads it and hands over to its installer. The feed's signature is checked before
/// anything is downloaded, the file's hash right before it runs. Lectern ends first: the installer then never has to stop a
/// recording.
/// </summary>
public sealed class Updates : IUpdates, IDisposable
{
    static readonly TimeSpan Often = TimeSpan.FromHours(24), Again = TimeSpan.FromHours(1);

    readonly string _folder, _memoryFile, _log, _postponed;
    readonly IReadOnlyList<string> _keys;
    readonly ISettingsStore _settings;
    readonly IUpdateHost _host;
    readonly HttpClient _http;
    readonly TimeProvider _clock;
    readonly Lock _gate = new();
    readonly SemaphoreSlim _one = new(1, 1);
    readonly CancellationTokenSource _stop = new();
    UpdateMemory _memory;
    UpdateOffer? _offer;
    string? _file;
    bool _asked, _leaving;
    DateTimeOffset _notBefore;

    public UpdateStatus Status { get; private set; } = new(UpdatePhase.None);
    public event Action? Changed;
    public Func<bool, string?>? Window { get; set; }
    public Func<bool>? Leave { get; set; }

    public Updates(LecternPaths paths, ISettingsStore settings, IUpdateHost host, HttpMessageHandler? net = null, IReadOnlyList<string>? keys = null, TimeProvider? clock = null)
    {
        (_settings, _host, _keys, _clock) = (settings, host, keys ?? UpdateFeed.PublicKeys, clock ?? TimeProvider.System);
        (_folder, _memoryFile, _log) = (Path.Combine(paths.Support, "Updates"), Path.Combine(paths.Support, "updates.json"), Path.Combine(paths.Support, "Logs", "update.log"));
        _postponed = Path.Combine(paths.Support, "update-postponed");
        _http = new(net ?? new SocketsHttpHandler { AllowAutoRedirect = false, ConnectTimeout = TimeSpan.FromSeconds(20) }) { Timeout = Timeout.InfiniteTimeSpan };
        // GitHub wants a name. It gets the program's, not the version and nothing about the PC.
        _http.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("Lectern", null));
        _memory = Files.ReadJson<UpdateMemory>(_memoryFile) ?? new();
        if (_keys.Count == 0) return;
        ReadPostponed();
        Status = new(UpdatePhase.Idle, LastCheck: _memory.LastCheck, Problem: Failed ? $"Lectern {_memory.Tried} could not be installed. Logs\\update.log says why." : null);
        // The last installer has done its work, or never will.
        try { if (Directory.Exists(_folder)) Directory.Delete(_folder, recursive: true); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"update: the old installer stays: {e.Message}"); }
    }

    /// <summary>Setup gave up because Lectern was opened again and in use by then. That is no failure: it is offered again, and
    /// may install by itself another time.</summary>
    bool ReadPostponed()
    {
        if (!File.Exists(_postponed)) return false;
        TryDelete(_postponed);
        Remember(m => m with { Tried = null, LastCheck = null });
        return true;
    }

    bool Failed => _memory.Tried is { } tried && Version.TryParse(tried, out var v) && v > _host.Ours;

    void Say(Func<UpdateStatus, UpdateStatus> change)
    {
        lock (_gate)
        {
            var now = change(Status);
            if (now == Status) return;
            Status = now;
        }
        Changed?.Invoke();
    }

    /// <summary>Every minute or so: the check that is due, and an update that waits for a quiet moment.</summary>
    public async Task TickAsync()
    {
        if (Status.Phase == UpdatePhase.None || _leaving) return;
        // Setup can say so while this Lectern runs already.
        if (Status.Phase is UpdatePhase.Idle or UpdatePhase.Offered && ReadPostponed()) Say(s => s with { Problem = null, LastCheck = null });
        if (Status.Phase == UpdatePhase.Waiting) { Start(); return; }
        var now = _clock.GetUtcNow();
        if (!_settings.Current.SetUp || !_settings.Current.CheckForUpdates || now < _notBefore) return;
        // A clock that was set back must not stop the checks for years.
        if (_memory.LastCheck is { } last && now - last < Often && last <= now) { await InstallByItself(); return; }
        _notBefore = now + Again;
        await CheckAsync(quiet: true);
        await InstallByItself();
    }

    async Task InstallByItself()
    {
        // One that failed is not tried again by itself: that would start Lectern over and over.
        if (_settings.Current.InstallUpdates && Status is { Phase: UpdatePhase.Offered } && _offer?.Version != _memory.Tried) await InstallAsync(asked: false);
    }

    public Task CheckAsync() => CheckAsync(quiet: false);

    async Task CheckAsync(bool quiet)
    {
        if (Status.Phase is not (UpdatePhase.Idle or UpdatePhase.Offered) || !await _one.WaitAsync(0)) return;
        try
        {
            var before = Status;
            if (!quiet) Say(s => s with { Phase = UpdatePhase.Checking, Problem = null });
            try
            {
                var json = await Feed();
                _offer = json is null ? null : UpdateFeed.Read(json, _keys, _host.Ours, _host.WindowsBuild);
                Remember(m => m with { LastCheck = _clock.GetUtcNow() });
                _notBefore = default;
                var failed = _offer is not null && _offer.Version == _memory.Tried;
                Say(s => _offer is { } o
                    ? new(UpdatePhase.Offered, o.Version, o.Notes, o.Size, LastCheck: _memory.LastCheck, Problem: failed ? s.Problem ?? before.Problem : null)
                    : new(UpdatePhase.Idle, LastCheck: _memory.LastCheck));
            }
            catch (Exception e) when (e is HttpRequestException or OperationCanceledException or InvalidDataException or IOException)
            {
                Log.Write($"update: {e.Message}");
                // Without the network a check nobody asked for says nothing. A wrong signature is worth a word either way.
                var problem = e is InvalidDataException ? e.Message : quiet ? before.Problem : "Lectern could not ask for updates. Check the internet connection.";
                Say(_ => before with { Problem = problem });
            }
        }
        finally { _one.Release(); }
    }

    /// <summary>Follows redirects by hand, because one that leads away from HTTPS has to fail.</summary>
    async Task<HttpResponseMessage> Get(string address, CancellationToken stop)
    {
        var at = new Uri(address);
        for (var hops = 0; ; hops++)
        {
            if (at.Scheme != Uri.UriSchemeHttps) throw new HttpRequestException($"{at.Host} is not asked without HTTPS");
            var answer = await _http.GetAsync(at, HttpCompletionOption.ResponseHeadersRead, stop);
            if ((int)answer.StatusCode is not (301 or 302 or 303 or 307 or 308)) return answer;
            using (answer)
            {
                if (hops == 5 || answer.Headers.Location is not { } to) throw new HttpRequestException($"{at.Host} leads nowhere");
                at = new Uri(at, to);
            }
        }
    }

    /// <summary>Null: there is no feed, so no update.</summary>
    async Task<string?> Feed()
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token);
        limit.CancelAfter(TimeSpan.FromSeconds(60));
        using var answer = await Get(UpdateFeed.Address, limit.Token);
        if (answer.StatusCode == HttpStatusCode.NotFound) return null;
        answer.EnsureSuccessStatusCode();
        await using var body = await answer.Content.ReadAsStreamAsync(limit.Token);
        var text = new MemoryStream();
        var piece = new byte[16 * 1024];
        for (int n; (n = await body.ReadAsync(piece, limit.Token)) > 0;)
        {
            text.Write(piece, 0, n);
            if (text.Length > UpdateFeed.MostText) throw new InvalidDataException("The answer about updates could not be read.");
        }
        text.Position = 0;
        return await new StreamReader(text).ReadToEndAsync(limit.Token);
    }

    public Task InstallAsync() => InstallAsync(asked: true);

    async Task InstallAsync(bool asked)
    {
        if (asked && Status.Phase == UpdatePhase.Waiting) { _asked = true; Start(); return; }
        if (Status.Phase != UpdatePhase.Offered || _offer is not { } offer || !await _one.WaitAsync(0)) return;
        try
        {
            _asked = asked;
            Say(s => s with { Phase = UpdatePhase.Downloading, Progress = 0, Problem = null });
            try
            {
                _file = await Task.Run(() => Download(offer));
                Say(s => s with { Phase = UpdatePhase.Waiting, Progress = 1 });
            }
            catch (Exception e) when (e is HttpRequestException or OperationCanceledException or InvalidDataException || Files.IsBusy(e))
            {
                Log.Write($"update: {e.Message}");
                _notBefore = _clock.GetUtcNow() + Again;
                Say(s => s with { Phase = UpdatePhase.Offered, Problem = e is InvalidDataException ? e.Message : "The update could not be downloaded. Lectern stays as it is." });
                return;
            }
        }
        finally { _one.Release(); }
        Start();
    }

    async Task<string> Download(UpdateOffer offer)
    {
        // The installer, and all that is in it beside what is there now. Setup counts exactly, before it changes anything.
        if (_host.Free(_folder) < offer.Size * 4) throw new InvalidDataException($"The update needs {offer.Size * 4 / 1_000_000} MB of free space. Lectern stays as it is.");
        _host.MakePrivate(_folder);
        var file = Path.Combine(_folder, $"Lectern-Setup-{offer.Version}.exe");
        using var answer = await Get(offer.Url, _stop.Token);
        answer.EnsureSuccessStatusCode();
        await using (var body = await answer.Content.ReadAsStreamAsync(_stop.Token))
        await using (var to = new FileStream(file, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
        {
            var piece = new byte[128 * 1024];
            long got = 0;
            while (true)
            {
                // A line that went quiet, not a slow one, ends it.
                using var limit = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token);
                limit.CancelAfter(TimeSpan.FromSeconds(60));
                var n = await body.ReadAsync(piece, limit.Token);
                if (n == 0) break;
                if ((got += n) > offer.Size) break;
                await to.WriteAsync(piece.AsMemory(0, n), _stop.Token);
                var part = Math.Floor(100.0 * got / offer.Size) / 100;
                if (part != Status.Progress) Say(s => s with { Progress = part });
            }
            if (got == offer.Size && UpdateFeed.Is(offer, to)) return file;
        }
        TryDelete(file);
        throw new InvalidDataException("The download is not the update that was announced, so it was thrown away.");
    }

    /// <summary>Ends Lectern and lets the installer run, or says what is in the way.</summary>
    void Start()
    {
        if (_offer is not { } offer || _file is not { } file) return;
        lock (_gate)
        {
            if (_leaving || Status.Phase != UpdatePhase.Waiting) return;
            _leaving = true;
        }
        try
        {
            var why = Window?.Invoke(!_asked) ?? _host.InTheWay(byItself: !_asked);
            if (why is null && Leave is { } leave)
            {
                Say(s => s with { Phase = UpdatePhase.Installing, InTheWay = null });
                var window = _asked;
                _host.AtTheEnd(() => Install(offer, file, window));
                if (leave()) return;
                _host.AtTheEnd(null);
            }
            Say(s => s with { Phase = UpdatePhase.Waiting, InTheWay = why });
        }
        catch (Exception e)
        {
            // A window that is stuck. Lectern goes on, and the next minute tries again.
            Log.Write($"update: {e.Message}");
            _host.AtTheEnd(null);
            Say(s => s with { Phase = UpdatePhase.Waiting });
        }
        _leaving = false;
    }

    /// <summary>The recorder has let go of everything by now. From the check of the file to its start nobody can write to it.</summary>
    void Install(UpdateOffer offer, string file, bool window)
    {
        try
        {
            using var held = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (!UpdateFeed.Is(offer, held)) throw new InvalidDataException("the installer is not the file that was checked");
            Remember(m => m with { Tried = offer.Version });
            Directory.CreateDirectory(Path.GetDirectoryName(_log)!);
            _host.Run(file, ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", $"/LOG={_log}", $"/startagain={(window ? "window" : "background")}"]);
        }
        catch (Exception e) { Log.Write($"update: {e.Message}"); throw; }
    }

    void Remember(Func<UpdateMemory, UpdateMemory> change)
    {
        _memory = change(_memory);
        try { Files.WriteJson(_memoryFile, _memory); } catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"update: {e.Message}"); }
    }

    static void TryDelete(string file) { try { File.Delete(file); } catch (Exception e) when (Files.IsBusy(e)) { } }

    public void Dispose()
    {
        _stop.Cancel();
        _http.Dispose();
    }
}
