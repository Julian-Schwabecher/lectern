// Which of the files dropped on the window are a timetable, and what becomes of them.
using System.IO;
using Lectern.App.Pages;
using Lectern.App.Parts;

namespace Lectern.App.Main;

public sealed partial class MainWindow
{
    private const string TimetableFilter = "Calendar files|*.ics";
    private static readonly string[] pictures = [".pdf", ".png", ".jpg", ".jpeg", ".heic", ".webp", ".bmp"];

    private static bool IsTimetable(string file) => Path.GetExtension(file).ToLowerInvariant() is var kind && (kind == ".ics" || pictures.Contains(kind));

    private async Task AddTimetable(IReadOnlyList<string> files)
    {
        if (files.FirstOrDefault(f => Path.GetExtension(f).Equals(".ics", StringComparison.OrdinalIgnoreCase)) is not { } plan)
        {
            Say("Lectern can't read a timetable from a picture or a PDF yet. Use your school's .ics file, or enter the times by hand.", Tone.Warning, "Schedule", () => Go(PageKey.Schedule));
            return;
        }
        Go(PageKey.Schedule);
        await ((SchedulePage)pages[PageKey.Schedule]).Add(plan);
    }
}
