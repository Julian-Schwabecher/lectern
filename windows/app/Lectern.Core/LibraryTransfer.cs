// The import window's side of import_transfer.py: what an export holds, and the import as somebody arranged it.
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public sealed partial class Library
{
    const string NotRead = "The export could not be read. The log says why.";

    public Task<TransferPlan> PreviewImportAsync(IReadOnlyList<string> paths, string source) => Task.Run(() =>
    {
        try
        {
            var said = Ask(["--preview-import", "--from", source, .. paths]);
            if (said.Code == 0) return TransferPlan.Parse(said.Output);
            Log.Write($"import preview ended with {said.Code}");
            throw new InvalidOperationException(NotRead);
        }
        catch (Exception e) when (e is JsonException or System.ComponentModel.Win32Exception || Files.IsBusy(e))
        {
            Log.Write($"import preview failed: {e.Message}");
            throw new InvalidOperationException(NotRead, e);
        }
    });

    public Task<TransferReport> ImportPlanAsync(IReadOnlyList<string> paths, TransferPlan plan, string? toClass) => Task.Run(() =>
    {
        var landed = 0;
        try { return ImportPlan(paths, plan, InboxFor(toClass), ref landed); }
        finally { if (landed > 0) Arrived(); }
    });

    TransferReport ImportPlan(IReadOnlyList<string> paths, TransferPlan plan, string inbox, ref int landed)
    {
        if (paths.FirstOrDefault(p => !File.Exists(p) && !Directory.Exists(p)) is { } gone)
            throw new InvalidOperationException($"{Path.GetFileName(gone)} is no longer there.");
        if (!HasImporter) throw new InvalidOperationException("Lectern's engine is not installed. Run Lectern's installer again.");
        MakeRoom(inbox, paths);

        // Outside Meetings: it is nobody's file, and names files elsewhere.
        var pairings = Path.Combine(_paths.Caches(), $"transfer-pairings-{Guid.NewGuid():N}.json");
        JsonObject? report = null;
        var whole = true;
        var moved = new Dictionary<string, string>();
        try
        {
            Files.WriteWhole(pairings, plan.Pairings());
            Staged(plan.Source, ["--pairings", pairings, .. paths], inbox, said => report = said, moved, ref landed);
        }
        catch (Exception e) when (e is JsonException or System.ComponentModel.Win32Exception || Files.IsBusy(e))
        {
            Log.Write($"import failed: {e.Message}");
            if (report == null) throw new InvalidOperationException("The import failed. The log says why.", e);
            whole = false;   // the engine read it all, but not all of it got from the staging folder into the Inbox
        }
        finally
        {
            try { File.Delete(pairings); }
            catch (Exception e) when (Files.IsBusy(e)) { }
        }

        IEnumerable<JsonNode?> Rows(string key) => report![key] as JsonArray ?? [];
        (string, string) Row(JsonNode? row) => (Said(row, "title") ?? "Lecture", Said(row, "why") ?? "no reason was given");
        var failed = Rows("failed").Select(Row).ToList();
        var skipped = Rows("skipped").Select(Row).ToList();

        var lines = new List<string>();
        var ids = new List<string>();
        var tried = plan.Lectures.Where(l => !l.Skip).ToList();
        foreach (var row in Rows("landed"))
        {
            var title = Said(row, "title") ?? "Lecture";
            if (!whole && !IsIn(row, moved)) { failed.Add((title, "it could not be moved into the Inbox")); continue; }
            lines.Add(row?["text_only"] is JsonValue v && v.TryGetValue(out bool text) && text ? $"{title}: imported text, no audio to re-transcribe."
                : Said(row, "transcript") is { Length: > 0 } ? $"{title}: copied into the Inbox with its transcript."
                : $"{title}: audio copied into the Inbox.");
            // Meetings of the same name differ by their day.
            var one = tried.FirstOrDefault(l => l.Id == Said(row, "id")) ?? tried.FirstOrDefault(l => l.Title == title && l.Date == (Said(row, "date") ?? "")) ?? tried.FirstOrDefault(l => l.Title == title);
            if (one == null) continue;
            tried.Remove(one);
            ids.Add(one.Id);
        }
        return new(lines, failed, skipped) { LandedIds = ids };
    }
}
