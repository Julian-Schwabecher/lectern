// The Models page, and what Settings says about models, drafts, the other machine and the advanced values.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> ModelPageCases =>
    [
        new("models", async s =>
        {
            await ToModels(s);
            s.Check(s.Says("Radeon 780M") && s.Says("16 GB") && s.Says("RTX 4060"), "what this PC has");
            s.Check(s.Says("Using the recommended pair"), "the sample uses the recommended pair");
        }),
        new("models-lists", async s =>
        {
            s.Fakes.Engine.OnProcessor = true;
            await ToModels(s);
            ScrollModels(s, "Accurate version");
            s.Check(s.Says("English only") && s.Says("14 languages") && s.Says("fits this PC") && s.Says("tight on this PC"), "languages and room");
        }),
        new("models-no-card", async s =>
        {
            (s.Fakes.Engine.HasGpu, s.Fakes.Engine.OnProcessor) = (false, true);
            s.Fakes.Engine.Pc = new("Intel(R) Celeron(R) N4020 CPU @ 1.10GHz", 2, 3.8, "Intel(R) UHD Graphics 600", null);
            await ToModels(s);
            s.Check(s.Says("too big for this PC") && s.Says("has no NVIDIA graphics card"), "what is too much for it");
            await s.Press("Use recommended");
            s.Check(s.Fakes.Settings.Current is { DraftModel: "cohere-nano", AccurateModel: "cohere2-cpu" } && s.Fakes.Engine.Done.Contains("download"), "the pair is chosen and fetched");
        }),
        new("models-use", async s =>
        {
            s.Fakes.Cloud.Fill();
            await ToModels(s);
            s.Check(s.Says("On OpenAI"), "a pass that goes elsewhere");
            await s.Press("Use Parakeet v2");
            s.Check(s.Fakes.Settings.Current.DraftModel == "v2" && s.Fakes.Cloud.Of(CloudRole.Draft) is null, "a model picked here brings the draft back");
            ScrollModels(s, "Cloud clients");
        }),
        new("models-disk", async s =>
        {
            await ToModels(s);
            await s.Press("Remove unused");
            s.Check(!s.Fakes.Engine.Done.Contains("remove unused"), "it asks first");
            await s.Press("Remove");
            s.Check(s.Fakes.Engine.Done.Contains("remove unused") && s.Says("Every download is in use"), "then what is not used is gone");
            await s.Press("Download the model that names lectures");
            s.Check(s.Says("Remove it below"), "the model for names is optional, and here now");
            ScrollModels(s, "Names for lectures");
        }),
        new("models-metered", async s =>
        {
            s.Fakes.Engine.ModelsReady = false;
            s.Fakes.Engine.Download = new(false, null, 0, "The accurate model waits, because this PC is on a metered network.") { Trouble = DownloadTrouble.Metered };
            await ToModels(s);
            await s.Press("Download now");
            s.Check(s.Fakes.Engine.Done.Contains("download"), "Download now goes on");
        }),
        new("models-empty", async s => { await ToModels(s); ScrollModels(s, "On this PC"); s.Check(s.Says("Nothing downloaded yet"), "nothing yet"); }, Empty: true),

        new("settings-draft-overnight", async s =>
        {
            s.Fakes.Settings.Set(x => x with { AccurateModel = "off" });
            await ToSettings(s);
            s.All<ComboBox>().Single(b => Stage.NameOf(b) == "When the draft is written").SelectedIndex = 2;
            await Stage.Settle();
            s.Check(s.Fakes.Settings.Current is { DraftAtNight: true, OnlyOnPower: false, Draft: DraftWhen.Overnight }, "overnight is saved");
            s.Check(s.Says("Between 1:00 and 7:00, and only on power.") && s.Says("The draft is made only while this PC is awake"), "and says when");
            Scroll(s, "Transcription");
        }),
        new("settings-machine", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Another machine for the accurate version");
            await Type(s, "SSH login", "me@gpu; rm");
            s.Check(s.Says("That is no SSH login yet") && s.Fakes.Settings.Agents.Count == 0, "what is no login is not saved");
            await Type(s, "SSH login", "me@gpu-box");
            s.Check(s.Fakes.Settings.AgentValue("ACCURATE_HOST") == "me@gpu-box", "a login is");
            s.Fakes.Machine = "me@gpu-box answers, but has no ffmpeg.";
            await s.Press("Test the connection");
            s.Check(s.Says("has no ffmpeg"), "the test says what is missing");
        }),
        new("settings-machine-off", async s =>
        {
            s.Fakes.Settings.Set(x => x with { AccurateModel = "off" });
            await ToSettings(s);
            await Type(s, "SSH login", "me@gpu-box");
            s.Check(s.Fakes.Settings.Current.AccurateModel == "cohere2", "a machine gets a model to work with");
            s.Window.Go(PageKey.Activity);
            await Stage.Settle();
            s.Check(s.Says("On me@gpu-box, as soon as"), "then it does the work");
            s.Fakes.Settings.Set(x => x with { AccurateModel = "off" });
            await Stage.Settle();
            s.Check(!s.Says("me@gpu-box") && s.Says("Off: the draft is the transcript"), "with the pass off, Activity names no machine");
            await ToModels(s);
            s.Check(!s.Says("me@gpu-box"), "nor does Models");
            await ToSettings(s);
            s.Check(s.Says("so nothing is sent to me@gpu-box"), "and Settings says why");
            Scroll(s, "Another machine for the accurate version");
        }),
        new("settings-advanced", async s =>
        {
            s.Fakes.Settings.SaveAgentValues(new Dictionary<string, string> { ["SETTLE_SECONDS"] = "99999", ["NOTES_PER_RUN"] = "8" });
            await ToSettings(s);
            s.Check(s.Says("2 values changed."), "how many are changed");
            await s.Press("Open advanced settings…");
            Knob(s, "Least confidence").Text = "2";
            await s.Press("Save");
            s.Check(s.Says("Least confidence: from 0 to 1, please."), "a wrong value is refused");
            Knob(s, "Least confidence").Text = "0,6";
            Knob(s, "Notes per run").Text = "";
            await s.Press("Save");
            var now = s.Fakes.Settings.Agents;
            s.Check(now["CLASSIFIER_MIN_CONFIDENCE"] == "0.6" && !now.ContainsKey("NOTES_PER_RUN") && now["SETTLE_SECONDS"] == "99999", "only what was changed is written");
            await s.Press("Open advanced settings…");
        }),
        new("settings-claude-missing", async s =>
        {
            s.Fakes.Claude = null;
            await ToSettings(s);
            Scroll(s, "Privacy");
            Switch(s, "Study notes from Claude").IsChecked = true;
            await Stage.Settle();
            s.Check(s.Says("Claude Code isn't on this PC yet.") && !s.Fakes.Settings.Current.ClaudeNotes, "it says so before anything is on");
        }),
    ];

    private static TextBox Knob(Stage s, string name) => s.All<TextBox>().Single(b => b.IsVisible && Stage.NameOf(b) == name);

    private static async Task Type(Stage s, string name, string text)
    {
        var box = Knob(s, name);
        box.Text = text;
        box.RaiseEvent(new System.Windows.Input.KeyEventArgs(System.Windows.Input.Keyboard.PrimaryDevice, PresentationSource.FromVisual(s.Window)!, 0, System.Windows.Input.Key.Enter) { RoutedEvent = UIElement.KeyDownEvent });
        await Stage.Settle();
    }

    private static async Task ToModels(Stage s)
    {
        s.Window.Go(PageKey.Models);
        await Stage.Settle();
    }

    private static void ScrollModels(Stage s, string section)
    {
        var scroll = (ScrollViewer)s.All<ModelsPage>().Single().Content;
        var head = s.All<ModelsPage>().SelectMany(Tree).OfType<TextBlock>().First(t => t.Text == section && t.FontSize > 14 || t.Text == section && t.FontWeight == FontWeights.SemiBold);
        scroll.ScrollToVerticalOffset(head.TransformToAncestor((Visual)scroll.Content).Transform(new Point()).Y);
    }
}
