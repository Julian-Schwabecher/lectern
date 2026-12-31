// Settings: what most people never need. The values are in the agents' files, where the engine reads them.
using System.Windows;
using System.Windows.Controls;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SettingsPage
{
    partial void Advanced()
    {
        var row = new Row(Icons.Settings, "Advanced settings", "", Ui.Button("Open advanced settings…", () => _ = Tune()));
        fills.Add(() =>
        {
            var changed = AdvancedSettings.Sections.SelectMany(s => s.Knobs).Count(k => Value(k) != k.Default);
            row.About = "How the engine sorts, waits and warns. Most people never need these." + (changed == 0 ? "" : $" {Format.Count(changed, "value")} changed.");
        });
        Section("Advanced", row);
    }

    private async Task Tune()
    {
        var form = new StackPanel { MaxWidth = 640 };
        var fields = new List<(Knob Knob, string Before, Func<string> Read, Action<string> Write)>();
        var reset = Ui.Button("Use defaults", () => { foreach (var f in fields) f.Write(f.Knob.Default); });
        reset.HorizontalAlignment = HorizontalAlignment.Left;
        form.Children.Add(Ui.Text("An empty field means the default. What else is in the agents' files stays.", "Quiet"));
        form.Children.Add(reset.With(new(0, 12, 0, 0)));
        foreach (var (title, knobs) in AdvancedSettings.Sections)
        {
            form.Children.Add(Ui.Text(title, "SectionTitle"));
            form.Children.Add(Ui.Card([.. knobs.Select(knob =>
            {
                var before = Value(knob);
                FrameworkElement control;
                if (knob.Options is { } options)
                {
                    var box = new ComboBox { Width = 90 };
                    foreach (var option in options) box.Items.Add(option);
                    if (!options.Contains(before)) box.Items.Add(before);   // typed into the file by somebody
                    box.SelectedItem = before;
                    fields.Add((knob, before, () => (string)box.SelectedItem, x => box.SelectedItem = x));
                    control = box;
                }
                else
                {
                    var box = new TextBox { Text = before, Width = knob.IsText ? 150 : 90 };
                    fields.Add((knob, before, () => box.Text, x => box.Text = x));
                    control = box;
                }
                var usual = knob.Default == "" ? "" : $"Default: {knob.Default}.";
                return new Row("", knob.Label, string.Join(" ", new[] { knob.Help, usual, knob.Limits, $"({knob.Key})" }.Where(t => t != "")), control);
            })]));
        }
        // Only what was changed here is judged and written.
        IEnumerable<(Knob Knob, string Text)> Changed() => fields.Where(f => f.Read().Trim() != f.Before).Select(f => (f.Knob, f.Read()));
        if (!await shell.Show("Advanced settings", form, "Save", () => Changed().Select(c => c.Knob.Problem(c.Text)).FirstOrDefault(p => p is not null))) return;
        var changes = Changed().ToDictionary(c => c.Knob.Key, c => c.Knob.Clean(c.Text) is var text && text == c.Knob.Default ? "" : text);
        try { shell.S.Settings.SaveAgentValues(changes); }
        catch (Exception e) { shell.Say($"Lectern can't save this: {e.Message}", Tone.Bad); }
        Fill();
    }
}
