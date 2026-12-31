using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeLibrary
{
    /// <summary>The next import cannot copy the lecture of this title.</summary>
    public string? FailImport { get; set; }

    public Task<TransferPlan> PreviewImportAsync(IReadOnlyList<string> paths, string source)
    {
        Done.Add($"preview {paths.Count} {source}");
        static TransferLecture One(string id, string title, string date, string? audio, string? transcript) =>
            new(id, title, date, "otter", "Otter.ai", audio, transcript, null, "", audio is null) { Found = transcript };
        return Task.FromResult(new TransferPlan(source == "auto" ? "otter" : source, source == "auto" ? "Otter.ai" : TransferPlan.LabelOf(source),
            [
                One("a", "Limits and continuity", "2026-10-02", "/export/Limits_otter_ai.mp3", "/export/Limits_transcript.docx"),
                One("b", "Related rates", "2026-10-07", "/export/Related rates, recorded in the big lecture hall on Wednesday.m4a", null),
                One("c", "Seminar notes", "2026-10-09", null, "/export/Seminar notes.txt"),
            ],
            [
                new("Wednesday captions from the second camera in the lecture hall.vtt", "transcript", "/export/Wednesday captions from the second camera in the lecture hall.vtt", ""),
                new("Course outline.pdf", "other", "/export/Course outline.pdf", ""),
                new("Chat.txt", "transcript", "/export/Chat.txt", "a chat, not what was said"),
            ]));
    }

    public Task<TransferReport> ImportPlanAsync(IReadOnlyList<string> paths, TransferPlan plan, string? toClass)
    {
        var tried = plan.Lectures.Where(l => !l.Skip).ToList();
        var there = tried.Where(l => l.Title != FailImport).ToList();
        Done.Add($"import plan {there.Count} {toClass}");
        var report = new TransferReport([.. there.Select(l => $"{l.Title}: audio copied into the Inbox.")],
            [.. tried.Except(there).Select(l => (l.Title, "could not be copied into the Inbox: the file is in use"))],
            [.. plan.Lectures.Where(l => l.Skip).Select(l => (l.Title, "skipped"))]) { LandedIds = [.. there.Select(l => l.Id)] };
        FailImport = null;
        return Task.FromResult(report);
    }
}
