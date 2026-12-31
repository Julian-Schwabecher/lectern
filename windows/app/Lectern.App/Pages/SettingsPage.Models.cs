// Settings: the way to the Models page, and the machine that makes the accurate version instead of this PC.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SettingsPage
{
    partial void Models()
    {
        Section("Models", new Row(Icons.Model, "Models and cloud clients", "What this PC can run, what is on it, and services that can transcribe instead.",
            Ui.Button("Open models", () => shell.Go(PageKey.Models))));

        const string about = "Another computer that you leave on can make the accurate version, if it has an NVIDIA card. The recording is copied to it over SSH. "
            + "Its account, key and tools are set up once, by hand.";
        var host = Typed("SSH login", "ACCURATE_HOST", "", 200, text => text == "" || GpuMachine.IsLogin(text) ? null : "That is no SSH login yet. One looks like me@192.168.1.20 or me@gpu.", out var hostRow, () =>
            Passes.Host(shell.S) is { } named && Now.AccurateModel is "off" or "" ? $"The accurate version is off, so nothing is sent to {named}. Choose a model for it under Transcription." : about);
        var folder = Typed(AdvancedSettings.Folder.Label, AdvancedSettings.Folder.Key, AdvancedSettings.Folder.Default, 160, GpuMachine.FolderProblem, out var folderRow, () => AdvancedSettings.Folder.Help);
        var wait = Typed(AdvancedSettings.Wait.Label, AdvancedSettings.Wait.Key, AdvancedSettings.Wait.Default, 80, AdvancedSettings.Wait.Problem, out var waitRow, () => AdvancedSettings.Wait.Help);

        var test = Ui.Button("Test", () => { }).Named("Test the connection");
        var testRow = new Row(Icons.Link, "Connection", "Asks the machine for its folder, tools, ffmpeg and graphics card. No recording is sent.", test);
        test.Click += async (_, _) =>
        {
            if (shell.S.TestGpuMachine is not { } ask || Passes.Host(shell.S) is not { } login) return;
            test.IsEnabled = false;
            testRow.About = $"Asking {login}…";
            try
            {
                var wrong = await ask(login, Value(AdvancedSettings.Folder));
                testRow.About = wrong ?? $"{login} answers and has what it needs.";
                testRow.SetResourceReference(Row.IconBrushProperty, wrong is null ? "SystemFillColorSuccessBrush" : "SystemFillColorCautionBrush");
            }
            catch (Exception e) { testRow.About = e.Message; }
            finally { test.IsEnabled = Passes.Host(shell.S) is not null; }
        };
        fills.Add(() => folder.IsEnabled = wait.IsEnabled = test.IsEnabled = Passes.Host(shell.S) is not null);
        Section("Another machine for the accurate version", hostRow, folderRow, waitRow, testRow);
    }

    private string Value(Knob knob) => shell.S.Settings.AgentValue(knob.Key) is { Length: > 0 } value ? value : knob.Default;

    /// <summary>A field for one value in the agents' files. Enter saves it, or leaving it. What is wrong stays in the field with
    /// the reason, and nothing is changed.</summary>
    private TextBox Typed(string title, string key, string usual, double width, Func<string, string?> problem, out Row row, Func<string> about)
    {
        var box = new TextBox { Width = width };
        var line = row = new Row(key == "ACCURATE_HOST" ? Icons.Link : key == AdvancedSettings.Folder.Key ? Icons.Folder : Icons.Deadline, title, about(), box);
        string Saved() => shell.S.Settings.AgentValue(key) is { Length: > 0 } value ? value : usual;
        var wrong = false;
        void Commit()
        {
            var text = box.Text.Trim();
            if (text == "") text = usual;
            if (text == Saved()) { wrong = false; Show(); return; }
            wrong = problem(text) is not null;
            line.About = problem(text) ?? about();
            if (wrong) return;
            try { shell.S.Settings.SaveAgentValues(new Dictionary<string, string> { [key] = text == usual ? "" : text }); }
            catch (Exception e) { shell.Say($"Lectern can't save this: {e.Message}", Tone.Bad); }
            if (key == "ACCURATE_HOST" && shell.S.Settings.AgentValue(key) == text && GpuMachine.Follow(Now, text != "", shell.S.Engine.Pc.NvidiaGb is not null) is var after && after != Now) Save(_ => after);
            if (key == "ACCURATE_HOST" && text == "") _ = shell.S.Engine.DownloadSoonAsync();   // this PC does it again, and may lack the model
            _ = Dispatcher.BeginInvoke(Fill);
        }
        void Show()
        {
            if (wrong) return;
            if (!box.IsKeyboardFocused || box.Text.Trim() == Saved()) box.Text = Saved();
            line.About = about();
        }
        box.LostKeyboardFocus += (_, _) => Commit();
        box.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Commit(); } };
        fills.Add(Show);
        return box;
    }
}
