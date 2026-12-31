// The end of the setup also takes the first classes, while the models download. It is after the last question because
// only then the Meetings folder is settled. Whoever has none yet just opens Lectern.
using System.Windows;
using Lectern.App.Parts;

namespace Lectern.App.Pages;

public sealed partial class SetupPage
{
    private ClassDrafts? classes;

    private FrameworkElement Classes()
    {
        if (shell.S.Courses is null) return new System.Windows.Controls.StackPanel();
        classes = new ClassDrafts(shell, () => folder);
        return new System.Windows.Controls.StackPanel
        {
            Children =
            {
                Ui.Text("Your classes", "SectionTitle"),
                Ui.Text("If you like, add them now. Lectern then knows the names of each class, and can take words from a syllabus, slides or notes. You can also do this later in Settings, where your school’s Canvas can be connected too.", "Quiet").With(new(0, 0, 0, 12)),
                Ui.Card(classes),
            },
        };
    }

    /// <summary>Closes the setup. What is typed for a class is not lost: its list is made first.</summary>
    private async Task Leave()
    {
        if (classes is not null)
        {
            if (!await classes.Finish()) return;
            if (classes.Said != "") shell.Say(classes.Said, Tone.Good);
        }
        Finish();
    }
}
