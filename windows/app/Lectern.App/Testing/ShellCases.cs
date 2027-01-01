using System.Windows;
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static readonly UiCase[] ShellCases =
    [
        new("today", s => Task.CompletedTask),
        new("today-empty", s => { s.Window.Go(PageKey.Today); return Task.CompletedTask; }, Empty: true),
        new("today-recording", async s =>
        {
            Recording(s);
            await Stage.Settle();
            s.Check(s.Says("42:17"), "the card shows the time");
            s.Check(s.Says("0") && s.Says("This matters"), "the mark is on the card");
        }),
        new("today-unsaved", async s =>
        {
            s.Fakes.Recorder.Unsaved = [new("a", "Calculus", Clock.Now.AddDays(-1), 2940, false, "The disk was full."), new("b", "", Clock.Now.AddHours(-3), 610, true, null)];
            await Stage.Settle();
            s.Check(s.Says("The disk was full."), "it says why");
            await s.Press("Save Calculus");
            s.Check(s.Fakes.Recorder.Unsaved.Count == 1, "Save saves it");
            s.Fakes.Recorder.Unsaved = [new("a", "Calculus", Clock.Now.AddDays(-1), 2940, false, "The disk was full."), .. s.Fakes.Recorder.Unsaved];
        }),
        new("restart", async s =>
        {
            var asked = false;
            Restart.Instead = () => asked = true;
            s.Fakes.Settings.Set(x => x with { MeetingsFolder = @"D:\Lectures" });
            await Stage.Settle();
            Recording(s);
            await Stage.Settle();
            s.Check(!s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Restart Lectern"), "no restart while it records");
            await s.Fakes.Recorder.StopAsync();
            await Stage.Settle();
            await s.Press("Restart Lectern");
            s.Check(asked, "it restarts");
            s.Check(s.Window.FolderWaits(), "nothing is added to the old folder");
        }),
        new("folder-before", async s =>
        {
            s.Fakes.FolderMoves.Say(@"2 recordings are still in D:\Lectures. Lectern keeps trying to take them along.");
            await Stage.Settle();
            s.Check(s.Says(@"2 recordings are still in D:\Lectures. Lectern keeps trying to take them along."), "it says what could not come along");
        }),
        new("dialog", s => { _ = s.Window.AskText("Rename lecture", "Title", "The squeeze theorem", "Rename"); return Task.CompletedTask; }),
        new("dialog-danger", async s =>
        {
            var answer = s.Window.Ask("Discard your changes?", "The class times you changed are not saved.", "Discard", danger: true);
            await Stage.Settle();
            var buttons = s.All<Button>().Where(b => b.IsVisible).ToList();
            s.Check(buttons.Single(b => Stage.NameOf(b) == "Cancel").IsDefault && !buttons.Single(b => Stage.NameOf(b) == "Discard").IsDefault, "Enter keeps the changes");
            s.Check(!answer.IsCompleted, "it waits for an answer");
        }),
        new("message", s => { s.Window.Say("Saved. The draft is ready in a few minutes.", Tone.Good, "Activity", () => { }); return Task.CompletedTask; }),
        new("flyout", s => { Flyout(s); return Task.CompletedTask; }),
        new("flyout-recording", s => { Recording(s); Flyout(s); return Task.CompletedTask; }),
        .. RecordingCases,
    ];

    private static void Recording(Stage s)
    {
        s.Fakes.Recorder.Marks.AddRange([new(312, "This matters"), new(1840, "Didn't follow")]);
        for (var i = 0; i < 60; i++) s.Fakes.Recorder.Set(new(RecorderState.Recording, "Programming", new(0, 42, 17), 0.35 + 0.3 * Math.Sin(i * 0.9) * Math.Cos(i * 0.37), "No sound has arrived for a minute. Check the microphone."));
        s.Fakes.Engine.LiveDraft = "and that is the whole idea of recursion: the function calls itself on a smaller piece, and somewhere there has to be a piece so small that it answers at once. If you forget that case, the call stack grows until there is no room left for it.";
    }

    /// <summary>The small window's content, in the middle of the big one.</summary>
    private static void Flyout(Stage s)
    {
        var box = new Border { Child = RecordingFlyout.Body(s.Window, () => { }), Width = 360, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, BorderThickness = new(1), CornerRadius = new(8) };
        box.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        box.SetResourceReference(Border.BorderBrushProperty, "SurfaceStrokeColorDefaultBrush");
        var cover = new Grid { Children = { box } };
        cover.SetResourceReference(Panel.BackgroundProperty, "PaneBrush");
        Grid.SetColumnSpan(cover, 2);
        ((Grid)s.Window.Content).Children.Add(cover);
    }
}
