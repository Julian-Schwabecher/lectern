// Settings, Classes and Canvas: several classes at once, and the school's Canvas.
using System.Windows;
using System.Windows.Controls;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SettingsPage
{
    // What is typed stays while the section is drawn again.
    private readonly TextBox canvasAddress = new() { Width = 260 };
    private readonly PasswordBox canvasToken = new() { Width = 260 };
    private readonly StackPanel canvasRows = new();
    private readonly TextBlock canvasNote = Ui.Text("", "Quiet");
    private Row? canvasBusy;
    private bool canvasClassesClosed;
    private string canvasShown = "";

    partial void Canvas()
    {
        if (shell.S.Courses is not { } courses) return;
        Section("Classes", new Row(Icons.Words, "Add several classes",
            "Names the models don’t know get misheard. Lectern can start a class’s word list from a syllabus, slides or notes. Take ordinary words off it afterwards, on the Classes page."), new ClassDrafts(shell));

        canvasAddress.Named("Canvas address").ToolTip = "Such as canvas.school.edu";
        canvasToken.Named("Access token");
        canvasAddress.KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) canvasToken.Focus(); };
        canvasToken.KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) _ = Connect(courses); };
        Section("Canvas", canvasRows);
        System.Windows.Automation.AutomationProperties.SetLiveSetting(canvasNote, System.Windows.Automation.AutomationLiveSetting.Polite);
        column.Children.Add(canvasNote.With(new(0, 8, 0, 0)));
        FillCanvas(courses);
        this.Live(a => courses.Changed += a, a => courses.Changed -= a, () => FillCanvas(courses));
    }

    private const string CanvasAsks = "Lectern asks your school’s Canvas, over HTTPS, for your name and your classes. Make word lists also downloads the syllabus, files and pages of each class. "
        + "It only reads there: no recording and no transcript is sent. The token is kept on this PC, encrypted for your Windows account.";

    private void FillCanvas(ICourses courses)
    {
        var now = courses.Status;
        var key = $"{now.Account?.User} {now.Account?.Url} {string.Join('|', now.Account?.Courses.Select(c => $"{c.Id} {c.ClassName} {c.Name}") ?? [])} {now.Busy is null} {now.Note} {canvasClassesClosed}";
        if (key == canvasShown)
        {
            // While it works only one line changes, so that what has the focus keeps it.
            if (now.Busy is { } doing && canvasBusy is not null) canvasBusy.About = doing;
            return;
        }
        canvasShown = key;
        canvasRows.Children.Clear();
        canvasBusy = null;
        void Add(UIElement row)
        {
            if (canvasRows.Children.Count > 0) canvasRows.Children.Add(Ui.Line());
            canvasRows.Children.Add(row);
        }
        var free = now.Busy is null;
        Button Do(string text, Action click, string? style = null)
        {
            var button = Ui.Button(text, click, style);
            button.IsEnabled = free;
            return button;
        }

        if (now.Account is { } account)
        {
            Add(new Row(Icons.Cloud, account.User == "" ? "Connected" : account.User, account.Url, Do("Disconnect…", () => _ = Disconnect(courses))));
            var classes = new Row(Icons.Words, account.Courses.Count == 0 ? "No classes yet" : Format.Count(account.Courses.Count, "class", "classes"),
                account.Courses.Count == 0 ? "Check classes reads the courses this token can see." : "Remove what is not a class.");
            var check = Do("Check classes", () => { if (!shell.FolderWaits()) _ = courses.CheckAsync(); });
            classes.Content = account.Courses.Count == 0 ? check
                : Ui.Across(8, Ui.Button(canvasClassesClosed ? "Show" : "Hide", () => { canvasClassesClosed = !canvasClassesClosed; FillCanvas(courses); }).Named(canvasClassesClosed ? "Show the classes" : "Hide the classes"), check);
            Add(classes);
            if (!canvasClassesClosed)
                foreach (var course in account.Courses)
                {
                    var about = string.Join(" · ", new[] { course.Code, course.Name }.Where(x => x != "" && x != course.ClassName));
                    Add(new Row("", course.ClassName, about, Do("Remove…", () => _ = RemoveCourse(courses, course)).Named($"Remove {course.ClassName}")));
                }
            var files = new Row(Icons.Folder, "Files", "", Ui.Button("Open", () => Try(() => Open.Folder(courses.CanvasFolder), "The folder can’t be opened")).Named("Open the folder with the files from Canvas"));
            Add(files);
            _ = Count(files);
            Add(new Row(Icons.Document, "Words from Canvas", "Downloads the syllabus, files and pages of each class. Each gets the words that only its own documents use.",
                Do("Make word lists", () => { if (!shell.FolderWaits()) _ = courses.MakeListsAsync(); }, "AccentButtonStyle").Named("Make word lists from Canvas")));
        }
        else
        {
            canvasAddress.IsEnabled = canvasToken.IsEnabled = free;
            Add(new Row(Icons.Link, "Canvas address", "Your school’s Canvas, such as canvas.school.edu.", Free(canvasAddress)));
            Add(new Row(Icons.Lock, "Access token", "In Canvas: Account, Settings, New Access Token.", Free(canvasToken)));
            Add(new Row(Icons.Cloud, "Connect", "Lists the classes this token can see. Nothing is downloaded yet.", Do("Connect", () => _ = Connect(courses), "AccentButtonStyle").Named("Connect Canvas")));
        }
        if (now.Busy is { } busy) Add(canvasBusy = new Row(Icons.Retry, "Working", busy));
        canvasNote.Text = now.Note == "" ? CanvasAsks : now.Note;
        canvasNote.SetResourceReference(TextBlock.ForegroundProperty, now.Failed ? "SystemFillColorCriticalBrush" : "TextFillColorSecondaryBrush");

        async Task Count(Row row)
        {
            var n = await Task.Run(courses.SavedFiles);
            row.About = n == 0 ? "None yet." : $"{Format.Count(n, "file")} from Canvas on this PC, in {courses.CanvasFolder}.";
        }
    }

    /// <summary>A field that is used again must leave the row it was in.</summary>
    private static T Free<T>(T control) where T : Control
    {
        if (control.Parent is ContentControl row) row.Content = null;
        return control;
    }

    private async Task Connect(ICourses courses)
    {
        if (await courses.ConnectAsync(canvasAddress.Text, canvasToken.Password)) canvasToken.Clear();
    }

    private async Task Disconnect(ICourses courses)
    {
        if (await shell.Ask("Disconnect Canvas?", "The token is forgotten. Word lists and files that are here stay.", "Disconnect", danger: true)) courses.Disconnect();
    }

    private async Task RemoveCourse(ICourses courses, CanvasCourse course)
    {
        if (shell.FolderWaits()) return;
        if (await shell.Ask($"Remove {course.ClassName}?", "Lectern no longer takes this Canvas course for a class, and Check classes does not bring it back. "
            + "Its files from Canvas and its word list, with what you typed on it, go to the Recycle Bin. Lectures stay.", "Remove", danger: true)) await courses.RemoveAsync(course.Id);
    }
}
