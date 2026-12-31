using System.Windows.Controls;
using Lectern.App.Pages;
using Lectern.App.Parts;

namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> ImportCases =>
    [
        new("import-preview", async s =>
        {
            await ImportWindow(s);
            s.Check(s.Says("Detected source: Otter.ai") && s.Says("Course outline.pdf"), "what was found is listed");
        }),
        new("import-paired", async s =>
        {
            await ImportWindow(s);
            var pair = s.All<ComboBox>().First(c => Stage.NameOf(c) == "Transcript for Related rates");
            pair.SelectedIndex = 1;
            await Stage.Settle();
            await s.Press("Skip Limits and continuity");
            s.Check(s.Says("skipped") && s.Says(".m4a · Wednesday captions"), "the row has what was picked, and the other is skipped");
            Tree(s.All<ImportForm>().Single()).OfType<ScrollViewer>().First().ScrollToEnd();
        }),
        new("import-failed", async s =>
        {
            await ImportWindow(s);
            s.Fakes.Library.FailImport = "Related rates";
            await s.Press("Import");
            s.Check(s.Says("Could not import Related rates"), "it says what failed");
            // Today, behind the sheet, has a button of that name too.
            Tree(s.All<ImportForm>().Single()).OfType<Button>().First(b => Stage.NameOf(b) == "Try again").RaiseEvent(new(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            await Stage.Settle();
            s.Check(s.Says("skipped") && s.Says("3 lectures recognised"), "another try leaves out what landed");
            await s.Press("Include Limits and continuity");
            await s.Press("Skip Limits and continuity");
            s.Fakes.Library.FailImport = "Related rates";
            await s.Press("Import");
        }),
    ];

    private static async Task ImportWindow(Stage s)
    {
        s.Window.ShowImport([@"C:\Users\Sam\Downloads\Otter export"]);
        await Stage.Settle();
    }
}
