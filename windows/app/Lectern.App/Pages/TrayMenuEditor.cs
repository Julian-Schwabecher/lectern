// Arranges the menu of the icon in the notification area: what it offers while nothing records and while it does, and in
// which order. Every change is saved at once; Cancel puts back what was there.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class TrayMenuEditor : StackPanel
{
    private readonly IShell shell;
    private readonly StackPanel lists = new();

    private TrayMenuEditor(IShell shell)
    {
        this.shell = shell;
        Width = 440;
        Children.Add(Ui.Text("Move a command with its arrows, or with Ctrl and the arrow keys.", "Quiet"));
        Children.Add(lists);
        var restore = Ui.Button("Restore the usual menu", () => Save("", null));
        restore.HorizontalAlignment = HorizontalAlignment.Left;
        Children.Add(restore.With(new(0, 16, 0, 0)));
        Fill(null);
    }

    public static async Task Open(IShell shell)
    {
        var before = shell.S.Settings.Current.TrayItems;
        var editor = new TrayMenuEditor(shell);
        if (!await shell.Show("The icon's menu", editor, "Done") && shell.S.Settings.Current.TrayItems != before) editor.Save(before, null);
    }

    private string Saved => shell.S.Settings.Current.TrayItems;

    private void Save(string items, string? focus)
    {
        try { shell.S.Settings.Save(shell.S.Settings.Current with { TrayItems = items }); }
        catch (Exception e) { shell.Say($"Lectern can't save this: {e.Message}", Tone.Bad); }
        Fill(focus);
    }

    /// <summary>Made again after every change. `focus` is the button that gets the keyboard back.</summary>
    private void Fill(string? focus)
    {
        lists.Children.Clear();
        Button? again = null, instead = null;
        Button Keyed(Button button, string key)
        {
            button.Tag = key;
            if (key == focus) again = button;
            else if (focus is not null && key.StartsWith(focus[..(focus.LastIndexOf('|') + 1)]) && button.IsEnabled) instead ??= button;
            return button;
        }

        foreach (var recording in new[] { false, true })
        {
            var shown = TrayMenu.Shown(Saved, recording);
            var rows = new List<UIElement>();
            for (var i = 0; i < shown.Count; i++)
            {
                var command = TrayMenu.Find(shown[i])!;
                // What is in both menus says in which one a button was pressed.
                var name = command.Title + (recording && command.When == TrayMenu.When.Both ? " while recording" : "");
                var key = $"{recording}|{command.Id}|";
                void Move(int by) => Save(TrayMenu.Move(Saved, command.Id, recording, by), key + (by < 0 ? "up" : "down"));
                var up = Ui.IconButton(Icons.Up, $"Move {name} up", () => Move(-1));
                up.IsEnabled = i > 0;
                var down = Ui.IconButton(Icons.Down, $"Move {name} down", () => Move(1));
                down.IsEnabled = i < shown.Count - 1;
                FrameworkElement last = command.Locked
                    ? Ui.Icon(Icons.Lock, 14).Named($"{command.Title} stays on the menu")
                    : Keyed(Ui.IconButton(Icons.Close, $"Remove {name}", () => Save(TrayMenu.Remove(Saved, command.Id), $"add|{command.Id}|")), key + "remove");
                last.Width = 32;
                if (last is TextBlock locked) (locked.TextAlignment, locked.VerticalAlignment, locked.ToolTip) = (TextAlignment.Center, VerticalAlignment.Center, "Stays on the menu");
                var row = Row(command, Keyed(up, key + "up"), Keyed(down, key + "down"), last);
                row.PreviewKeyDown += (_, e) =>
                {
                    if (Keyboard.Modifiers != ModifierKeys.Control || e.Key is not (Key.Up or Key.Down)) return;
                    e.Handled = true;
                    Move(e.Key == Key.Up ? -1 : 1);
                };
                rows.Add(row);
            }
            var headed = false;
            foreach (var id in TrayMenu.Palette(Saved))
            {
                var command = TrayMenu.Find(id)!;
                if (command.When != TrayMenu.When.Both && command.When == TrayMenu.When.Recording != recording) continue;
                var add = Ui.Button("Add", () => Save(TrayMenu.Add(Saved, id), $"{recording}|{id}|remove"));
                add.VerticalAlignment = VerticalAlignment.Center;
                AutomationProperties.SetName(add, $"Add {command.Title}" + (recording && command.When == TrayMenu.When.Both ? " while recording" : ""));
                if (!headed) rows.Add(Ui.Text("Not on the menu", "Strong").With(new(12, 8, 12, 4)));
                headed = true;
                rows.Add(Row(command, Keyed(add, $"add|{id}|")));
            }
            lists.Children.Add(Ui.Text(recording ? "While recording" : "When nothing records", "SectionTitle"));
            lists.Children.Add(Ui.Card([.. rows]));
        }
        var note = "Record for class shows when you have a class, the warning when something needs seeing.";
        if (!TrayMenu.Members(Saved).Contains(TrayMenu.Open)) note += " Open Lectern is off the menu. A click on the icon still has a button that opens it.";
        lists.Children.Add(Ui.Text(note, "Quiet").With(new(0, 8, 0, 0)));

        if ((again is { IsEnabled: true } ? again : instead) is { } to) Dispatcher.BeginInvoke(() => to.Focus(), System.Windows.Threading.DispatcherPriority.Input);
    }

    /// <summary>The command and what it does, with its buttons at the right.</summary>
    private static Grid Row(TrayMenu.Command command, params FrameworkElement[] buttons)
    {
        var row = new Grid { Margin = new(12, 8, 8, 8), ColumnDefinitions = { new() } };
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 8, 0) };
        words.Children.Add(Ui.Text(command.Title));
        words.Children.Add(Ui.Text(command.Subtitle, "Quiet"));
        row.Children.Add(words);
        foreach (var button in buttons)
        {
            row.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
            row.Children.Add(button.At(row.ColumnDefinitions.Count - 1));
        }
        return row;
    }
}
