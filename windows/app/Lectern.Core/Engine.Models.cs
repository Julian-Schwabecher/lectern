using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

// The models: what this PC is offered, what is on the disk, and what can go.
public sealed partial class Engine
{
    IReadOnlyList<ModelChoice>? _draftModels, _accurateModels;
    IReadOnlyList<ModelChoice>? _accurateFiles;   // the models alone, without the tools that some of them need
    bool _speakersReady = true;
    double? _nvidiaGb;
    ThisPc? _pc;
    DateTime _asked = DateTime.MinValue;
    Task? _asking;
    int _choiceVersion;
    Task<string?>? _removal;

    /// <summary>Processor, cores, memory and the card's name, which only Windows can say.</summary>
    public Func<ThisPc> PcFacts { get; set; } = () => new("", 0, 0, null, null);

    public ThisPc Pc => (_pc ??= PcFacts()) with { NvidiaGb = _nvidiaGb };

    public DateTime? AccurateRan =>
        Path.Combine(_paths.Caches(), "meeting-transcriber-nightly.ran") is var ran && File.Exists(ran) ? File.GetLastWriteTime(ran) : null;

    public IReadOnlyList<ModelChoice> Needed
    {
        get
        {
            var plan = Wanted();
            return new[]
            {
                plan.FastHere ? Chosen(DraftModels(), plan.Fast) : null,
                plan.AccurateHere ? AccurateModels().FirstOrDefault(m => m.Id == plan.Accurate) : null,
            }.OfType<ModelChoice>().ToList();
        }
    }

    public IReadOnlyList<ModelChoice> DraftModels()
    {
        if (DateTime.UtcNow - _asked > TimeSpan.FromMinutes(1)) _ = RefreshModelsAsync();
        return _draftModels ?? Catalogue("fast");
    }

    public IReadOnlyList<ModelChoice> AccurateModels()
    {
        if (DateTime.UtcNow - _asked > TimeSpan.FromMinutes(1)) _ = RefreshModelsAsync();
        return _accurateModels ?? Catalogue("accurate").FindAll(m => m.Id != "off");
    }

    void OnSettings(Settings settings)
    {
        lock (_gate)
        {
            (_choiceVersion, _asked) = (_choiceVersion + 1, DateTime.MinValue);
            Replan();
        }
        _ = RefreshModelsAsync();
    }

    /// <summary>Asks the engine what this PC can run and what is on the disk. It looks at the graphics card and the
    /// files, which takes a moment, so the answer is kept and Changed says when there is another one.</summary>
    public Task RefreshModelsAsync()
    {
        lock (_gate)
        {
            if (Closing) return Task.CompletedTask;
            if (_asking is { IsCompleted: false }) return _asking;
            _asked = DateTime.UtcNow;
            return _asking = Task.Run(AskModels);
        }
    }

    async Task AskModels()
    {
        try
        {
            int version;
            do
            {
                lock (_gate) version = _choiceVersion;
                if (!File.Exists(_paths.Python())) return;
                var (code, output) = await RunPython("models.py", ["choices", "--json"]);
                if (code != 0 || Answer(output) is not { } answer) return;
                var files = Choices(answer["accurate"]).Where(m => m.Id != "off").ToList();
                var (draft, accurate) = (Choices(answer["fast"]), files.Select(WithTools).ToList());
                var speakers = answer["speakers_ready"]?.GetValueKind() != JsonValueKind.False;
                // A card that no model can use is not one that Lectern can use.
                double? nvidia = answer["gpu"] is JsonObject gpu && files.Any(m => m is { OnCard: true, FitsThisPc: true })
                    ? Decimal(gpu, "memory_gb") : null;
                var changed = _draftModels is null || !draft.SequenceEqual(_draftModels) || !accurate.SequenceEqual(_accurateModels!)
                    || speakers != _speakersReady || nvidia != _nvidiaGb;
                (_draftModels, _accurateModels, _accurateFiles, _speakersReady, _nvidiaGb) = (draft, accurate, files, speakers, nvidia);
                if (changed) Tell();
            }
            while (version != _choiceVersion);   // Settings changed while it looked
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            Log.Write($"the models could not be listed: {e.Message}");
        }
    }

    static List<ModelChoice> Choices(JsonNode? list) =>
    [.. from model in (list as JsonArray ?? []).OfType<JsonObject>()
        let fits = model["fits"]?.GetValueKind() != JsonValueKind.False
        select new ModelChoice(Text(model, "id") ?? "", Text(model, "name") ?? "", Text(model, "description") ?? "",
            Number(model, "download_bytes"), model["ready"]?.GetValueKind() == JsonValueKind.True, fits)
        {
            Languages = (int)Math.Max(1, Number(model, "languages")),
            MemoryGb = Decimal(model, "memory_gb"),
            OnCard = model["on_card"]?.GetValueKind() == JsonValueKind.True,
            Recommended = model["recommended"]?.GetValueKind() == JsonValueKind.True,
            WhyNot = fits ? "" : Text(model, "why_not") ?? "",
        }];

    static double Decimal(JsonObject of, string name) =>
        of[name] is JsonValue value && value.TryGetValue<double>(out var number) ? number : 0;

    static long Number(JsonObject of, string name) => (long)Decimal(of, name);

    /// <summary>models.json of the engine, until it has answered: names and sizes, nothing known to be there.</summary>
    List<ModelChoice> Catalogue(string kind)
    {
        var catalogue = Files.ReadObject(Path.Combine(_paths.Engine, "models.json"));
        var usual = catalogue?["windows"] is JsonObject windows ? Text(windows, "default_fast") : null;
        return [.. from model in (catalogue?["windows"]?[kind] as JsonArray ?? []).OfType<JsonObject>()
            let id = Text(model, "id") ?? ""
            let onCard = Text(model, "cuda") is not null && Text(model, "cpu") is null
            select new ModelChoice(id, Text(model, id == "off" ? "menu" : "name") ?? id, "",
                Number(model, "disk_mb") * 1_000_000, Ready: id == "off", FitsThisPc: kind == "fast" || id == "off")
            {
                Languages = Math.Max(1, (catalogue!["languages"]?[Text(model, "languages") ?? ""] as JsonArray)?.Count ?? 1),
                MemoryGb = Decimal(model, onCard ? "vram_gb" : "ram_gb"),
                OnCard = onCard,
                Recommended = kind == "fast" && id == usual,
            }];
    }

    // MARK: the tools of the accurate pass

    /// <summary>Whether this choice still needs the tools that run its model on this PC. A GPU host has its own.</summary>
    bool LacksTools(string accurate) => accurate is not ("off" or "") && !OnProcessor(accurate) && !File.Exists(_paths.VenvPython()) && File.Exists(ToolsScript)
        && !HasHost();

    /// <summary>A model that runs on the processor, in Lectern's own Python, and needs no more than its file.</summary>
    bool OnProcessor(string accurate) =>
        (Files.ReadObject(Path.Combine(_paths.Engine, "models.json"))?["windows"]?["accurate"] as JsonArray ?? [])
            .OfType<JsonObject>().Any(model => Text(model, "id") == accurate && Text(model, "cpu") is not null);

    string ToolsScript => Path.Combine(_paths.Engine, "install_accurate.py");

    ModelChoice WithTools(ModelChoice model) =>
        model.FitsThisPc && LacksTools(model.Id) ? model with { Ready = false, DownloadBytes = model.DownloadBytes + ToolsBytes } : model;

    // MARK: what is on the disk

    public async Task<ModelInventory> InventoryAsync()
    {
        const string failed = "The downloaded models could not be listed. The log says why.";
        try
        {
            if (!File.Exists(_paths.Python())) return new(0, 0, [], "Lectern's Python is missing. Install Lectern again.");
            var (code, output) = await RunPython("models.py", ["inventory", "--json"]);
            if (code != 0 || Answer(output) is not { } answer) return new(0, 0, [], failed);
            return new(Number(answer, "total_bytes"), Number(answer, "unused_bytes"),
            [.. from item in (answer["items"] as JsonArray ?? []).OfType<JsonObject>()
                select new StoredModel(Text(item, "id") ?? "", Text(item, "name") ?? "", Text(item, "role") ?? "", Text(item, "status") ?? "",
                    Number(item, "bytes"), item["can_remove"]?.GetValueKind() == JsonValueKind.True,
                    item["complete"]?.GetValueKind() != JsonValueKind.False)]);
        }
        catch (OperationCanceledException) { return new(0, 0, []); }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception || Files.IsBusy(e)) { return new(0, 0, [], failed); }
    }

    public Task<string?> RemoveModelAsync(string id) => Remove(["remove", id, "--json"]);

    public Task<string?> RemoveUnusedAsync() => Remove(["prune", "--json"]);

    /// <summary>Not while a download runs: it would delete what is arriving.</summary>
    Task<string?> Remove(string[] arguments)
    {
        lock (_gate)
        {
            if (Closing) return Task.FromResult<string?>(null);
            if (_download is not null || _namer is { IsCompleted: false } || !_oneAtATime.Wait(0))
                return Task.FromResult<string?>("Wait until the download has finished.");
            return _removal = Task.Run(async () =>
            {
                string? why = null;
                try
                {
                    var said = new List<string>();
                    var (code, _) = await RunPython("models.py", arguments, errors: line => { lock (said) said.Add(line); });
                    if (code != 0) lock (said) why = WhyNotRemoved(said);
                }
                catch (OperationCanceledException) { }
                catch (Exception e) when (e is System.ComponentModel.Win32Exception || Files.IsBusy(e)) { why = e.Message; }
                finally { _oneAtATime.Release(); }
                lock (_gate) _choiceVersion++;
                await RefreshModelsAsync();
                return why;
            });
        }
    }

    static string WhyNotRemoved(List<string> said)
    {
        // Windows' own words for a file that another program holds.
        if (said.Any(l => l.Contains("WinError 32") || l.Contains("WinError 5")))
            return "A file of it is in use. Try again in a moment, or when the transcript at work is done.";
        return said.LastOrDefault(l => l.EndsWith(" is in use")) is { } used ? used + "." : "It could not be removed. The log says why.";
    }

    // MARK: the model that names lectures

    public long NamerBytes
    {
        get
        {
            var text = Files.ReadObject(Path.Combine(_paths.Engine, "models.json"))?["windows"]?["text"];
            var entry = text is JsonArray list ? list.OfType<JsonObject>().FirstOrDefault() : text as JsonObject;
            return entry is null ? 0 : Number(entry, "disk_mb") * 1_000_000;
        }
    }

    public Task<string?> DownloadNamerAsync()
    {
        lock (_gate)
        {
            if (Closing) return Task.FromResult<string?>(null);
            return _namer is { IsCompleted: false } ? _namer : _namer = Task.Run(FetchNamer);
        }
    }

    async Task<string?> FetchNamer()
    {
        var held = false;
        try
        {
            await _oneAtATime.WaitAsync(_closing.Token);   // after a download that runs, not beside it
            held = true;
            var before = Download;
            const string what = "Lecture naming";
            Report(new(true, what, 0, null));
            var (code, _) = await RunPython("models.py", ["download", "--namer", "--only-namer", "--progress"], default, line =>
            {
                if (Answer(line) is { } said && Number(said, "total") is > 0 and var total)
                    Report(new(true, what, Math.Clamp(Decimal(said, "done") / total, 0, 1), null));
            });
            // What still waits for the other models is said again.
            Report(before.Trouble != DownloadTrouble.None ? before with { Running = false }
                : new(false, null, code == 0 ? 1 : Download.Progress, null));
            lock (_gate) _choiceVersion++;
            _ = RefreshModelsAsync();
            return code switch
            {
                0 => null,
                28 => "The disk is too full for it.",
                75 => "Nothing answers. Check the network, then try again.",
                _ => "It could not be downloaded. The log says why.",
            };
        }
        catch (OperationCanceledException) { return null; }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception || Files.IsBusy(e)) { return e.Message; }
        finally { if (held) _oneAtATime.Release(); }
    }
}
