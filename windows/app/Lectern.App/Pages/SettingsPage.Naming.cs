// Settings, Lecture names: which scheme, what a name looks like, and the editor.
using System.Windows.Controls;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SettingsPage
{
    partial void Naming()
    {
        var paths = shell.S.Paths;
        var pick = new ComboBox { Width = 260 };
        foreach (var preset in NamingScheme.Presets) pick.Items.Add(new ComboBoxItem { Content = preset.Name, Tag = preset.Id });
        var scheme = new Row(Icons.Rename, "Naming scheme", "What a new lecture is called.", pick);
        var preview = new Row(Icons.Document, "Example", "", Ui.Button("Edit…", () => _ = Edit(NamingScheme.Load(paths))).Named("Edit the naming scheme"));
        fills.Add(() =>
        {
            var now = NamingScheme.Load(paths);
            pick.SelectedItem = pick.Items.OfType<ComboBoxItem>().First(i => (string)i.Tag == now.Preset);
            preview.About = now.Preview();
        });
        pick.SelectionChanged += (_, _) =>
        {
            if (filling || pick.SelectedItem is not ComboBoxItem { Tag: string id }) return;
            // Custom starts from the name there is, and is chosen once it is saved.
            if (id == "custom") _ = Edit(NamingScheme.Load(paths)); else Keep(new(id, NamingScheme.PresetOf(id).Tokens));
        };
        Section("Lecture names", scheme, preview);
        Under("A title you typed yourself stays. Lectures that have their name keep it.");

        void Keep(NamingScheme now)
        {
            try { now.Save(paths); }
            catch (Exception e) { shell.Say($"Lectern can’t save this: {e.Message}", Tone.Bad); }
            _ = Dispatcher.BeginInvoke(Fill);
        }

        async Task Edit(NamingScheme from)
        {
            // The list has closed by then. A question takes the focus.
            await System.Windows.Threading.Dispatcher.Yield(System.Windows.Threading.DispatcherPriority.Background);
            var editor = new NamingEditor(from);
            if (await shell.Show("Lecture names", editor, "Save", editor.Problem)) Keep(editor.Scheme); else Fill();
        }
    }
}
