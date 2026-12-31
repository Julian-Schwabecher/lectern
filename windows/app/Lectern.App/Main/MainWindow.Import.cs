// What is added by drop or by picking: recordings are asked about in one question, everything else gets the import window.
using System.IO;
using Lectern.App.Pages;

namespace Lectern.App.Main;

public sealed partial class MainWindow
{
    private const string OpenForSlides = "Open the lecture these slides belong to and drop them there.";

    private static readonly string ImportFilter = "Recordings and exports|"
        + string.Join(";", Core.Library.RecordingExts.Concat(Core.Library.ExportExts).Select(e => "*" + e)) + "|All files|*.*";

    private ImportForm? importForm;

    public static bool IsSlides(string file) => Path.GetExtension(file).Equals(".pptx", StringComparison.OrdinalIgnoreCase);

    /// <summary>A folder, a zip or a transcript: there is something to pair up.</summary>
    private static bool IsExport(string file) => Directory.Exists(file) || Core.Library.ExportExts.Contains(Path.GetExtension(file));

    /// <summary>What is left for the small question: nothing, once the import window has taken over.</summary>
    private List<string> Recordings(List<string> files, string? cls)
    {
        if (files.RemoveAll(IsSlides) > 0) Say(OpenForSlides, Tone.Warning);
        if (!files.Any(IsExport)) return files;
        ShowImport(files, cls);
        return [];
    }

    public void ShowImport(IReadOnlyList<string> paths, string? cls = null)
    {
        if (FolderWaits()) return;
        // One window: more files join it, so what was arranged there stays.
        if (importForm is { IsLoaded: true }) { importForm.Add(paths); return; }
        importForm = new ImportForm(this, paths, cls ?? OpenClass);
        ShowSheet("Transfer / Import", importForm, 640, importForm.MayClose);
    }

    public void SayAdded(int count) =>
        Say($"{(count == 1 ? "Added. Its transcript is" : $"Added {count}. Their transcripts are")} written next.", Tone.Good, "Activity", () => Go(PageKey.Activity));
}
