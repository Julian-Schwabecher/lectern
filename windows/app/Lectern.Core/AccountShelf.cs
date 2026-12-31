// The optional Lectern account: what is synced, as it is on this PC. Lectures and word lists go through account_shelf.py, which stays
// running for a while; settings are handled here. See Contracts.Account.cs and app/account_shelf.swift.
using System.Diagnostics;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>account.json: what the account needs to know at the next start, without anything secret.</summary>
public sealed class AccountFile(string support)
{
    /// <summary>A setting that this Lectern can't use: the value as it came, and what stood here when it did.</summary>
    public sealed record Kept(string Raw, string Was);

    public sealed record Contents
    {
        /// <summary>The server's id of whoever signed in last. The same address has another one after its account was deleted.</summary>
        public string? Person { get; init; }
        /// <summary>The account was to be deleted and the server did not confirm it.</summary>
        public bool DeletionAsked { get; init; }
        /// <summary>Whose account Settings came from.</summary>
        public string? SettingsOf { get; init; }
        public Dictionary<string, Kept> Settings { get; init; } = [];
    }

    public const string Name = "account.json";
    readonly string _file = Path.Combine(support, Name);
    readonly Lock _gate = new();
    Contents? _now;

    public Contents Now
    {
        get
        {
            lock (_gate)
            {
                if (_now is not null) return _now;
                // Held by another program for a moment is not the same as empty.
                try { Files.Retry(() => _now = JsonSerializer.Deserialize<Contents>(Files.ReadText(_file), Files.Json)); }
                catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException or JsonException) { }
                return _now = _now is { Settings: not null } ? _now : new();
            }
        }
    }

    public void Change(Func<Contents, Contents> change)
    {
        lock (_gate)
        {
            var next = change(Now);
            Files.WriteJson(_file, next);
            _now = next;
        }
    }
}

public sealed class AccountShelf : IAccountShelf, IDisposable
{
    readonly LecternPaths _paths;
    readonly IQuietBin _bin;
    readonly IAccountLooks? _looks;
    readonly ISettingsStore? _settings;
    readonly AccountFile? _file;
    readonly IChildProcesses? _children;
    readonly string? _scratch;
    readonly Lock _gate = new();
    Helper? _helper;
    int _asked;
    Timer? _rest;

    /// <summary>How the helper is started: the program and what comes before "--serve", and more for its environment. Tests change both.</summary>
    internal Func<(string Program, string Script)> Command;
    internal Dictionary<string, string> Environment { get; } = [];
    internal TimeSpan ListLimit = TimeSpan.FromMinutes(15), Limit = TimeSpan.FromMinutes(5), RestsAfter = TimeSpan.FromMinutes(5);
    internal int? HelperId { get { lock (_gate) return _helper?.Id; } }

    /// <summary>`looks`, `settings` and `file` null: a folder without settings, for an export.</summary>
    public AccountShelf(LecternPaths paths, IQuietBin bin, IChildProcesses? children = null, IAccountLooks? looks = null, ISettingsStore? settings = null, AccountFile? file = null)
    {
        (_paths, _bin, _children, _looks, _settings, _file) = (paths, bin, children, looks, settings, file);
        Command = () => (paths.Python(), Path.Combine(paths.Engine, "account_shelf.py"));
    }

    AccountShelf(LecternPaths paths, IQuietBin bin, IChildProcesses? children, string scratch) : this(paths, bin, children) => _scratch = scratch;

    /// <summary>One that writes into another folder. What the helper remembers is about one recordings folder, so this one has a memory of
    /// its own, or each would take the other's.</summary>
    public AccountShelf Into(string folder)
    {
        var scratch = Path.Combine(Path.GetTempPath(), $"lectern-export-{Guid.NewGuid():N}");
        var made = new AccountShelf(_paths with { Meetings = folder }, _bin, _children, scratch) { Command = Command };
        foreach (var (name, value) in Environment) made.Environment[name] = value;
        foreach (var (name, sub) in new[] { ("LECTERN_SUPPORT", "support"), ("CACHES_DIR", "caches") })
            made.Environment[name] = Directory.CreateDirectory(Path.Combine(scratch, sub)).FullName;
        return made;
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _rest?.Dispose();
            _helper?.End();
            _helper = null;
        }
        if (_scratch is not null) try { Directory.Delete(_scratch, recursive: true); } catch (Exception e) when (Files.IsBusy(e)) { }
    }

    static AccountException Other(string why) => new(AccountProblem.Other, why);

    // MARK: IAccountShelf

    public static readonly AccountRef SettingsRef = new(AccountRef.Settings, "main");

    public Dictionary<AccountRef, string> List()
    {
        var answer = Ask("list", limit: ListLimit);
        Discard(answer);
        var all = new Dictionary<AccountRef, string>();
        foreach (var thing in answer.GetProperty("things").EnumerateArray())
            if (thing.GetArrayLength() == 3 && thing[0].GetString() is AccountRef.Lecture or AccountRef.Words)
                all[new(thing[0].GetString()!, thing[1].GetString()!)] = thing[2].GetString()!;
        if (_looks is not null)
        {
            var said = string.Concat(SettingsNow().OrderBy(f => f.Key, StringComparer.Ordinal).Select(f => $"{f.Key}\0{f.Value}\0"));
            all[SettingsRef] = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(said)));
        }
        return all;
    }

    public AccountItem? Read(AccountRef item)
    {
        if (item.Kind == AccountRef.Settings) return item == SettingsRef && _looks is not null ? SettingsItem() : null;
        // "item": null says there is none; an answer without it says nothing.
        var said = Ask("read", item).GetProperty("item");
        return said.ValueKind == JsonValueKind.Null ? null : ItemOf(said);
    }

    public bool Write(AccountItem item, AccountItem? over) =>
        item.Ref.Kind == AccountRef.Settings ? WriteSettings(item, over)
            : Ask("write", more: new() { ["item"] = Json(item), ["over"] = over is null ? null : Json(over) }).GetProperty("done").GetBoolean();

    public AccountRef KeepBeside(AccountItem item) =>
        item.Ref.Kind == AccountRef.Settings ? throw Other("Settings can't be kept twice.") : RefOf(Ask("beside", more: new() { ["item"] = Json(item) }).GetProperty("ref"));

    public bool Trash(AccountRef item, AccountItem over)
    {
        if (item.Kind == AccountRef.Settings) return false;
        var answer = Ask("trash", item, new() { ["over"] = Json(over) });
        Discard(answer);
        return answer.GetProperty("done").GetBoolean();
    }

    /// <summary>The command for the person: this lecture goes to the Recycle Bin here and is to be deleted everywhere. `at`: its transcript
    /// JSON. When there is another one with the same id, only this one goes to the Recycle Bin.</summary>
    public bool DeleteEverywhere(AccountRef item, string? at = null)
    {
        if (item.Kind == AccountRef.Settings) return false;
        var answer = Ask("delete", item, at is null ? null : new() { ["path"] = at });
        Discard(answer);
        return answer.GetProperty("done").GetBoolean();
    }

    public IReadOnlyList<AccountRef> Deletions() => [.. Ask("deletions").GetProperty("refs").EnumerateArray().Select(RefOf)];

    public void Forget(AccountRef deletion) => Ask("forget", deletion);

    /// <summary>What a drive without a Recycle Bin can't take goes into a folder that nobody empties, and is not named again. Only what is in
    /// Replaced\Deleted is ever moved.</summary>
    void Discard(JsonElement answer)
    {
        var home = Path.GetFullPath(Path.Combine(_paths.Meetings, "Replaced", "Deleted")) + Path.DirectorySeparatorChar;
        foreach (var said in answer.GetProperty("to_trash").EnumerateArray())
        {
            if (said.GetString() is not { } folder || !Path.IsPathFullyQualified(folder) || !Path.GetFullPath(folder).StartsWith(home, StringComparison.OrdinalIgnoreCase)) continue;
            try { _bin.RecycleQuietly(folder); }
            catch (Exception e) when (Files.IsBusy(e))
            {
                if (!Directory.Exists(folder)) continue;
                var kept = Path.Combine(_paths.Meetings, "Replaced", "No Recycle Bin");
                var to = Path.Combine(kept, Path.GetFileName(folder));
                for (var n = 2; Path.Exists(to); n++) to = Path.Combine(kept, $"{Path.GetFileName(folder)} ({n})");
                try
                {
                    Directory.CreateDirectory(kept);
                    Directory.Move(folder, to);
                    Log.Write($"account: a deleted lecture is kept in {to}: {e.Message}");
                }
                catch (Exception held) when (Files.IsBusy(held)) { Log.Write($"account: a deleted lecture waits in {folder}: {held.Message}"); }   // the helper names it again
            }
        }
    }

    // MARK: the helper

    static JsonObject Json(AccountRef item) => new() { ["kind"] = item.Kind, ["id"] = item.Id };

    static JsonObject Json(AccountItem item) => new()
    {
        ["format"] = item.Format, ["ref"] = Json(item.Ref), ["fields"] = new JsonObject(item.Fields.Select(f => KeyValuePair.Create(f.Key, (JsonNode?)f.Value))),
        ["text"] = item.Text is null ? null : Convert.ToBase64String(item.Text), ["rank"] = item.Rank, ["deleted"] = item.Deleted,
    };

    static AccountRef RefOf(JsonElement said) => new(said.GetProperty("kind").GetString()!, said.GetProperty("id").GetString()!);

    static AccountItem ItemOf(JsonElement said) => new(RefOf(said.GetProperty("ref")))
    {
        Format = said.GetProperty("format").GetInt32(), Rank = said.GetProperty("rank").GetInt32(),
        Fields = said.GetProperty("fields").EnumerateObject().ToDictionary(f => f.Name, f => f.Value.GetString()!),
        Text = said.TryGetProperty("text", out var text) && text.ValueKind == JsonValueKind.String ? text.GetBytesFromBase64() : null,
    };

    JsonElement Ask(string what, AccountRef? item = null, JsonObject? more = null, TimeSpan? limit = null)
    {
        lock (_gate)
        {
            if (_helper is { Usable: false } old)
            {
                old.End();
                _helper = null;
            }
            var running = _helper ??= Start();
            var ask = more ?? [];
            (ask["n"], ask["do"]) = (++_asked, what);
            if (item is not null) ask["ref"] = Json(item);
            try
            {
                var answer = running.Exchange(JsonSerializer.SerializeToUtf8Bytes(ask), limit ?? Limit);
                if (answer.GetProperty("n").GetInt32() != _asked) throw new InvalidDataException();
                if (answer.TryGetProperty("error", out var error) && error.GetString() is { } kind) throw Said(kind);
                return answer;
            }
            catch (AccountException) { throw; }
            catch (Exception e) when (e is TimeoutException or IOException or InvalidDataException or JsonException or KeyNotFoundException or InvalidOperationException or FormatException)
            {
                // What it would say next can't be trusted. The next call starts another.
                running.Kill();
                _helper = null;
                throw Other(e is TimeoutException ? "Reading your lectures took too long." : "The part of Lectern that reads your lectures stopped unexpectedly.");
            }
            finally { RestLater(); }
        }
    }

    Helper Start()
    {
        var (program, script) = Command();
        if (!File.Exists(program) || !File.Exists(script)) throw Other("A part of Lectern is missing. Install Lectern again.");
        var start = new ProcessStartInfo(program)
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardErrorEncoding = Encoding.UTF8, ArgumentList = { script, "--serve" },
        };
        (start.Environment["MEETINGS_DIR"], start.Environment["LECTERN_SUPPORT"], start.Environment["PYTHONUTF8"]) = (_paths.Meetings, _paths.Support, "1");
        foreach (var (name, value) in Environment) start.Environment[name] = value;
        try { return new(start, _children); }
        catch (System.ComponentModel.Win32Exception) { throw Other("The part of Lectern that reads your lectures could not be started."); }
    }

    /// <summary>With the lock held. The helper ends when nothing was asked of it for a while.</summary>
    void RestLater()
    {
        var last = _asked;
        _rest?.Dispose();
        _rest = new(_ =>
        {
            lock (_gate)
            {
                if (_asked != last) return;
                _helper?.End();
                _helper = null;
            }
        }, null, RestsAfter, Timeout.InfiniteTimeSpan);
    }

    static AccountException Said(string kind) => kind switch
    {
        "damaged" => new(AccountProblem.Damaged),
        "newer" => new(AccountProblem.Newer),
        "busy" => new(AccountProblem.Busy, wait: 30),
        "unreachable" => Other("Lectern can't reach your recordings folder right now."),
        "full" => Other("There is not enough free space for your lectures."),
        "locked" => Other("Lectern is not allowed to change something in your recordings folder."),
        _ => Other("Something in your recordings folder could not be read or changed."),
    };

    /// <summary>One running account_shelf.py: a line of JSON to it, a line back. Used by one thread at a time.</summary>
    sealed class Helper
    {
        readonly Process _process;
        bool _over;

        public Helper(ProcessStartInfo start, IChildProcesses? children)
        {
            _process = Process.Start(start)!;
            children?.Adopt(_process);
            _process.ErrorDataReceived += (_, e) => { if (e.Data is { Length: > 0 } line) Log.Write(line); };
            _process.BeginErrorReadLine();
        }

        public int Id => _process.Id;
        public bool Usable => !_over && !_process.HasExited;

        public JsonElement Exchange(byte[] ask, TimeSpan limit)
        {
            // On a thread of its own, because a pipe can't be read for a limited time. After a timeout the process is ended, which ends it too.
            var answer = Task.Factory.StartNew(() =>
            {
                var to = _process.StandardInput.BaseStream;
                to.Write(ask);
                to.WriteByte((byte)'\n');
                to.Flush();
                using var all = new MemoryStream();
                var piece = new byte[1 << 16];
                while (true)
                {
                    var n = _process.StandardOutput.BaseStream.Read(piece);
                    if (n == 0) throw new EndOfStreamException();
                    // Only what has just come is searched, so a long answer is gone through once.
                    var end = Array.IndexOf(piece, (byte)'\n', 0, n);
                    if (end >= 0 && end != n - 1) throw new InvalidDataException();
                    all.Write(piece, 0, end >= 0 ? end : n);
                    if (end >= 0) break;
                }
                using var json = JsonDocument.Parse(all.GetBuffer().AsMemory(0, (int)all.Length));
                return json.RootElement.Clone();
            }, default, TaskCreationOptions.LongRunning, TaskScheduler.Default);
            if (Task.WaitAny([answer], limit) < 0)
            {
                _ = answer.ContinueWith(t => t.Exception, TaskScheduler.Default);
                throw new TimeoutException();
            }
            return answer.GetAwaiter().GetResult();
        }

        /// <summary>Closing its input asks it to end.</summary>
        public void End()
        {
            if (_over) return;
            try { _process.StandardInput.Close(); } catch (IOException) { }
            if (_process.WaitForExit(2000)) { _over = true; _process.Dispose(); } else Kill();
        }

        /// <summary>At once. The helper may be ended at any moment.</summary>
        public void Kill()
        {
            if (_over) return;
            _over = true;
            try { _process.Kill(); _process.WaitForExit(5000); }
            catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }   // it has ended already
            _process.Dispose();
        }
    }

    // MARK: settings

    /// <summary>What a name that is not there stands for.</summary>
    static string Absent(string name) => name.StartsWith("icon:", StringComparison.Ordinal) ? "null" : "";

    /// <summary>A naming scheme in the shape and order in which the Mac writes one.</summary>
    static string NamingJson(string? preset, IEnumerable<string>? tokens)
    {
        if (NamingScheme.Presets.All(p => p.Id != preset)) preset = "current";
        if (preset != "custom") return $"{{\"preset\":{AccountKey.Quoted(preset!)}}}";
        var clean = NamingScheme.Clean(tokens ?? []);
        return $"{{\"preset\":\"custom\",\"tokens\":[{string.Join(',', (clean.Count > 0 ? clean : ["date", "class", "content_2"]).Select(AccountKey.Quoted))}]}}";
    }

    /// <summary>{class here: class everywhere else}, which account_shelf.py keeps for the few names that Windows doesn't take.</summary>
    Dictionary<string, string> Classes
    {
        get
        {
            var text = "{}";
            // Held by another program is not the same as none: the colours would go out under the names from here.
            try { Files.Retry(() => text = Files.ReadText(Path.Combine(_paths.Meetings, "account-classes.json"))); }
            catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { }
            return JsonSerializer.Deserialize<Dictionary<string, string>>(text) ?? [];
        }
    }

    /// <summary>What the classes of these settings are called here. The helper gives one a name when it has none yet, so that a colour
    /// is under the right one also when it comes before the first lecture.</summary>
    List<(string There, string Here)> NamesHere(IEnumerable<string> settings)
    {
        var classes = settings.Where(n => n.StartsWith("colour:", StringComparison.Ordinal) || n.StartsWith("icon:", StringComparison.Ordinal))
            .Select(n => AccountRef.Same(n[(n.IndexOf(':') + 1)..])).Distinct().ToList();
        if (classes.Count == 0) return [];
        var here = Ask("classes", more: new() { ["names"] = new JsonArray([.. classes.Select(c => (JsonNode)c)]) }).GetProperty("names");
        return [.. classes.Zip(here.EnumerateArray().Select(n => n.GetString()!))];
    }

    static string Renamed(string name, IEnumerable<(string From, string To)> classes)
    {
        foreach (var kind in new[] { "colour:", "icon:" })
            if (name.StartsWith(kind, StringComparison.Ordinal) && AccountRef.Same(name[kind.Length..]) is var cls)
                return kind + (classes.FirstOrDefault(c => c.From.Equals(cls, StringComparison.OrdinalIgnoreCase)).To ?? cls);
        return name;
    }

    /// <summary>The settings as this Lectern has them.</summary>
    Dictionary<string, string> LocalSettings()
    {
        var classes = Classes.Select(c => (c.Key, c.Value)).ToList();
        var fields = new Dictionary<string, string>();
        foreach (var (name, value) in _looks!.Read().OrderBy(f => f.Key, StringComparer.Ordinal))
        {
            // The class as it is called here goes before one that only has its name from elsewhere.
            var there = Renamed(name, classes);
            if (there == name) fields.TryAdd(there, value); else fields[there] = value;
        }
        if (_settings is not null)
        {
            fields["reminder"] = _settings.Current.Reminders ? "true" : "false";
            fields["reminderMinutes"] = Number(_settings.Current.ReminderMinutes);
        }
        var scheme = NamingScheme.Load(_paths);
        fields["naming"] = NamingJson(scheme.Preset, scheme.Tokens);
        return fields;
    }

    /// <summary>With the values that this Lectern can't use, such as a newer one's and those that only a Mac has, as long as the person has
    /// not changed that setting here. Left out, they would count as removed.</summary>
    Dictionary<string, string> WithKept()
    {
        var fields = LocalSettings();
        var over = new List<string>();
        foreach (var (name, kept) in _file!.Now.Settings)
            if (kept.Was == (fields.GetValueOrDefault(name) ?? Absent(name))) fields[name] = kept.Raw; else over.Add(name);
        if (over.Count > 0) _file.Change(f => f with { Settings = f.Settings.Where(k => !over.Contains(k.Key)).ToDictionary() });
        return fields;
    }

    Dictionary<string, string> SettingsNow() => Settings(WithKept);

    AccountItem SettingsItem() => Settings(() =>
    {
        var now = WithKept();
        var own = LocalSettings();
        return new AccountItem(SettingsRef) { Fields = now, Carried = now.Keys.Where(n => !own.ContainsKey(n)).ToHashSet() };
    });

    /// <summary>On the window's thread, so that the person can't change anything between the look and the writing.</summary>
    T Settings<T>(Func<T> work)
    {
        try { return _looks!.Alone(work); }
        catch (Exception e) when (e is not (OperationCanceledException or AccountException)) { throw Other("Lectern could not save a setting."); }
    }

    bool WriteSettings(AccountItem item, AccountItem? over)
    {
        if (item.Ref != SettingsRef || _looks is null) return false;
        var classes = NamesHere(item.Fields.Keys);   // not on the window's thread: the helper may be at work
        return Settings(() => WriteSettings(item, over, classes));
    }

    bool WriteSettings(AccountItem item, AccountItem? over, List<(string, string)> classes)
    {
        var now = WithKept();
        if (over is not null ? !AccountItem.AlikeFields(now, over.Fields) : item.Fields.Any(f => now.TryGetValue(f.Key, out var mine) && mine != f.Value)) return false;
        // One that is not in there any more was taken out by another computer.
        var kept = _file!.Now.Settings.Where(k => item.Fields.ContainsKey(k.Key)).ToDictionary();
        // Sorted: the colours come before the icons.
        foreach (var (name, raw) in item.Fields.OrderBy(f => f.Key, StringComparer.Ordinal))
        {
            if (raw == now.GetValueOrDefault(name)) continue;
            if (Apply(name, raw, classes)) kept.Remove(name);
            else kept[name] = new(raw, LocalSettings().GetValueOrDefault(name) ?? Absent(name));
        }
        _file.Change(f => f with { Settings = kept });
        return true;
    }

    /// <summary>False: this Lectern can't use the value.</summary>
    bool Apply(string name, string raw, List<(string, string)> classes)
    {
        JsonNode? value;
        try { value = JsonNode.Parse(raw); } catch (JsonException) { return false; }
        switch (name)
        {
            case "reminder":
                if (_settings is null || value is not JsonValue flag || !flag.TryGetValue<bool>(out var on)) return false;
                if (_settings.Current.Reminders != on) _settings.Save(_settings.Current with { Reminders = on });
                return true;
            case "reminderMinutes":
                if (_settings is null || value is not JsonValue count || !count.TryGetValue<double>(out var minutes) || minutes is < 0 or > 60 || minutes != Math.Floor(minutes)) return false;
                if (_settings.Current.ReminderMinutes != (int)minutes) _settings.Save(_settings.Current with { ReminderMinutes = (int)minutes });
                return true;
            case "naming":
                if (value is not JsonObject scheme || (scheme["preset"] as JsonValue)?.GetValueKind() != JsonValueKind.String) return false;
                var preset = scheme["preset"]!.GetValue<string>();
                var tokens = (scheme["tokens"] as JsonArray)?.Where(t => t?.GetValueKind() == JsonValueKind.String).Select(t => t!.GetValue<string>()).ToList();
                if (NamingJson(preset, tokens) != raw) return false;
                new NamingScheme(preset, tokens ?? NamingScheme.PresetOf(preset).Tokens).Save(_paths);
                return true;
            default: return _looks!.Apply(Renamed(name, classes), raw);
        }
    }

    /// <summary>The same on every computer: 15 and not 15.0, 1.25 and not 1.250000.</summary>
    public static string Number(double value) => value.ToString("R", CultureInfo.InvariantCulture);
}
