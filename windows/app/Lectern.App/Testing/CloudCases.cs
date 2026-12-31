// The cloud clients, on a sheet of their own.
using System.Windows.Controls;
using Lectern.App.Fakes;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> CloudCases =>
    [
        new("cloud-none", async s =>
        {
            await CloudSheet(s, new());
            s.Check(s.Says("No cloud clients yet"), "none yet");
        }),
        new("cloud-several", async s =>
        {
            var cloud = new FakeCloud();
            cloud.Fill();
            await CloudSheet(s, cloud);
            s.Check(s.Says("No API key"), "a client without a key says so");
            s.Check(s.Says("Not checked"), "so does one that is not checked");
        }),
        new("cloud-add", async s =>
        {
            await CloudSheet(s, new());
            await s.Press("Add a cloud client");
            s.Check(s.Says("Audio for an assigned pass goes to OpenAI."), "what is sent is said before a key is typed");
        }),
        new("cloud-custom", async s =>
        {
            var cloud = new FakeCloud();
            await CustomForm(s, cloud);
            s.Check(s.Says("This address is not encrypted"), "plain http is said");
            await s.Press("Check and add");
            s.Check(cloud.Clients.Count == 1 && cloud.HasKey(cloud.Clients[0].Id) && cloud.Clients[0].Ready, "saved with its key");
        }),
        new("cloud-refused", async s =>
        {
            var cloud = new FakeCloud { Result = ("refused", "The server refused the key (401).") };
            await CustomForm(s, cloud);
            await s.Press("Check and add");
            s.Check(cloud.Clients.Count == 0, "a refused key is not saved");
            s.Check(s.Says("The key was refused.") && CloudField(s, "Name").Text == "Campus server", "and what was typed is still there");
        }),
        new("cloud-consent", async s =>
        {
            var cloud = new FakeCloud();
            cloud.Fill();
            await CloudSheet(s, cloud);
            s.All<ComboBox>().First(b => b.IsVisible && Stage.NameOf(b) == "Accurate version").SelectedIndex = 1;
            await Stage.Settle();
            s.Check(s.Says("the sound of your lectures"), "it asks what will be sent");
            s.Check(cloud.Of(CloudRole.Accurate) is null, "nothing is assigned before the answer");
        }),
    ];

    private static async Task CloudSheet(Stage s, FakeCloud cloud)
    {
        var column = Sheet(s);
        // Under the messages and dialogs, not over them.
        var root = (Grid)s.Window.Content;
        var sheet = root.Children[^1];
        root.Children.RemoveAt(root.Children.Count - 1);
        root.Children.Insert(root.Children.IndexOf(root.Children.OfType<StackPanel>().First()), sheet);
        column.Children.Add(new CloudSection((IShell)s.Window, cloud));
        await Stage.Settle();
    }

    private static TextBox CloudField(Stage s, string name) => s.All<TextBox>().First(t => t.IsVisible && Stage.NameOf(t) == name);

    private static async Task CustomForm(Stage s, FakeCloud cloud)
    {
        await CloudSheet(s, cloud);
        await s.Press("Add a cloud client");
        s.All<ComboBox>().First(b => b.IsVisible && Stage.NameOf(b) == "Provider").SelectedIndex = CloudClients.Presets.Count - 1;
        await Stage.Settle();
        (CloudField(s, "Name").Text, CloudField(s, "Server address").Text) = ("Campus server", "http://server.example:8000/v1");
        s.All<PasswordBox>().First(p => p.IsVisible).Password = "made-up-key";
        await Stage.Settle();
    }
}
