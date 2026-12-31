// The Models page's part about cloud transcription: which pass goes where, and the services that were added.
// Assigning a pass is what sends lectures away, so it asks first.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

/// <summary>Shows nothing when this Lectern has no cloud clients.</summary>
public sealed class CloudSection : StackPanel
{
    private const string ThisPc = "On this PC";

    private readonly IShell shell;
    private readonly ICloudClients? cloud;
    private readonly ComboBox draft = new() { Width = 220 }, accurate = new() { Width = 220 };
    private readonly ContentControl list = new() { Focusable = false };
    // A form that is not saved yet, kept so that nothing typed is lost.
    private Form? pending;
    private bool filling, asking, checking;

    public CloudSection(IShell shell, ICloudClients? clients = null)
    {
        this.shell = shell;
        cloud = clients ?? shell.S.Cloud;
        if (cloud is null) { Visibility = Visibility.Collapsed; return; }
        draft.SelectionChanged += (_, _) => _ = Picked(CloudRole.Draft, draft);
        accurate.SelectionChanged += (_, _) => _ = Picked(CloudRole.Accurate, accurate);
        Children.Add(Ui.Text("Where the passes run", "SectionTitle"));
        Children.Add(Ui.Card(
            new Row(Icons.Document, "Draft", $"The fast pass, minutes after a recording lands. {ThisPc} keeps the local model.", draft),
            new Row(Icons.Model, "Accurate version", "The second pass. A cloud client runs whenever a draft is waiting.", accurate)));
        Children.Add(Ui.Text("Cloud clients", "SectionTitle"));
        Children.Add(list);
        Children.Add(Ui.Text("Audio for an assigned pass goes to that client. Speaker labels stay on this PC. Keys are stored for your Windows account only. "
            + "Check your school's rules before sending a lecture off this PC.", "Quiet").With(new(0, 8, 0, 0)));

        Action? changed = null;
        this.Live(a => { changed = a; cloud.Changed += changed; }, _ => cloud.Changed -= changed, Fill);
    }

    private static string State(CloudClient c) => c.Check switch { "ok" => "Ready", "refused" => "Key refused", _ => "Not checked" };

    private void Fill()
    {
        if (cloud is null) return;
        var clients = cloud.Clients;
        filling = true;
        Choices(draft, clients, cloud.Of(CloudRole.Draft)?.Id);
        Choices(accurate, clients, cloud.Of(CloudRole.Accurate)?.Id);
        filling = false;

        var rows = clients.Select(c => (UIElement)Client(c)).ToList();
        var add = Ui.Button("Add a cloud client", () => _ = Edit(null));
        add.IsEnabled = !checking;
        var about = checking ? "Checking the key…"
            : clients.Count == 0 ? "Pick a provider, then paste its key. Lectern fills in the usual model."
            : "Another provider, or a second key for the same one.";
        rows.Add(new Row(Icons.Cloud, clients.Count == 0 ? "No cloud clients yet" : "Add a cloud client", about, add));
        list.Content = Ui.Card([.. rows]);
    }

    private static void Choices(ComboBox box, IReadOnlyList<CloudClient> clients, string? chosen)
    {
        box.Items.Clear();
        box.Items.Add(new ComboBoxItem { Content = ThisPc });
        foreach (var c in clients) box.Items.Add(new ComboBoxItem { Content = c.Ready ? c.Name : $"{c.Name} ({State(c)})", Tag = c.Id });
        box.SelectedItem = box.Items.OfType<ComboBoxItem>().FirstOrDefault(i => i.Tag as string == chosen) ?? box.Items[0];
        box.ToolTip = ((ComboBoxItem)box.SelectedItem).Content;
    }

    private Row Client(CloudClient c)
    {
        var uses = new List<string>();
        if (cloud!.Of(CloudRole.Draft)?.Id == c.Id) uses.Add("Draft");
        if (cloud.Of(CloudRole.Accurate)?.Id == c.Id) uses.Add("Accurate version");
        var used = uses.Count == 0 ? "Not assigned" : string.Join(" and ", uses);
        var edit = Ui.Button("Edit", () => _ = Edit(c));
        AutomationProperties.SetName(edit, $"Edit {c.Name}");
        edit.IsEnabled = !checking;
        var remove = Ui.Button("Remove", () => _ = Remove(c));
        AutomationProperties.SetName(remove, $"Remove {c.Name}");
        remove.IsEnabled = !checking;
        var row = new Row(Icons.Cloud, c.Name, $"{c.Model} · {used} · {(cloud.HasKey(c.Id) ? State(c) : "No API key")}", Ui.Across(8, edit, remove));
        if (c is { Ready: false, CheckDetail: { Length: > 0 } detail }) row.ToolTip = detail;
        return row;
    }

    private async Task Picked(CloudRole role, ComboBox box)
    {
        if (filling || box.SelectedItem is not ComboBoxItem item) return;
        var id = item.Tag as string;
        if (id == cloud!.Of(role)?.Id) return;
        if (id is null) { Try(() => cloud.Assign(role, null)); Local(); return; }
        // Back to what it was until the question is answered.
        _ = Dispatcher.BeginInvoke(Fill);
        if (asking || cloud.Clients.FirstOrDefault(c => c.Id == id) is not { } client) return;
        asking = true;
        var preset = CloudClients.PresetOf(client);
        var what = role == CloudRole.Draft ? "the draft" : "the accurate version";
        var where = preset.Id == "custom" ? $"{client.Name} at {client.BaseUrl}" : client.Name;
        var yes = await shell.Ask($"Send lectures to {client.Name}?",
            $"What will be sent to {where}: the sound of your lectures, for {what}.\n\n{preset.Sent}\n\n"
            + (CloudClients.Unencrypted(client.BaseUrl) ? Unsafe + "\n\n" : "")
            + "Some courses forbid uploading course material to AI services. Check your course's rules first.",
            "Turn on");
        asking = false;
        if (yes) Try(() => cloud.Assign(role, id));
    }

    private const string Unsafe = "This address is not encrypted: the key and the sound can be read on the way. Use https unless the server is this PC itself.";

    private void Try(Action change)
    {
        try { change(); }
        catch (Exception e) { shell.Say($"Lectern can't save this: {e.Message}", Tone.Bad); }
        _ = Dispatcher.BeginInvoke(Fill);
    }

    private async Task Remove(CloudClient c)
    {
        if (await shell.Ask($"Remove {c.Name}?", "The key is deleted too. A pass assigned to this client goes back to this PC.", "Remove", danger: true))
        {
            Try(() => cloud!.Remove(c.Id));
            Local();
        }
    }

    /// <summary>A pass that came back to this PC may need a model that was never fetched.</summary>
    private void Local() => _ = shell.S.Engine.DownloadSoonAsync();

    private async Task Edit(CloudClient? existing)
    {
        if (checking) return;
        var form = pending is { } kept && kept.Existing?.Id == existing?.Id ? kept : new Form(existing);
        while (true)
        {
            // It is still inside the last dialog's panel.
            (form.Parent as Panel)?.Children.Remove(form);
            var yes = await shell.Show(existing is null ? "Add a cloud client" : "Edit cloud client", form, existing is null ? "Check and add" : "Check and save", form.Missing);
            // A form that was never put in a dialog (another one was open) is kept; one that was cancelled is not.
            if (!yes) { if (form.Parent is not null) pending = null; return; }
            pending = form;
            var (client, key) = form.Result();
            checking = true;
            Fill();
            string status, detail;
            try { (status, detail) = await cloud!.CheckAsync(client, key); }
            catch (Exception e) { (status, detail) = ("unchecked", e.Message); }
            finally { checking = false; Fill(); }
            if (status == "refused")
            {
                form.Refused(detail);
                (form.Parent as Panel)?.Children.Remove(form);   // so that a dialog which can't open now keeps it
                shell.Say($"The key for {client.Name} was refused. The client was not saved.", Tone.Warning);
                continue;
            }
            try { cloud!.Save(client with { Check = status, CheckDetail = detail }, key); }
            catch (Exception e) { shell.Say($"Lectern can't save this: {e.Message}", Tone.Bad); return; }
            pending = null;
            if (status == "ok") shell.Say($"{client.Name} is ready. Choose it for the draft or the accurate version.", Tone.Good);
            else shell.Say($"{client.Name} is saved, but its key is not checked. {detail}", Tone.Warning);
            Fill();
            return;
        }
    }

    /// <summary>The provider, what goes to it, and only what that provider needs.</summary>
    private sealed class Form : StackPanel
    {
        private readonly ComboBox provider = new ComboBox().Named("Provider");
        private readonly TextBlock sent = Ui.Text("", "Quiet").With(new(0, 8, 0, 0));
        private readonly TextBox name = new TextBox().Named("Name"), address = new TextBox().Named("Server address"), model = new TextBox().Named("Model");
        private readonly PasswordBox key = new PasswordBox().Named("API key");
        private readonly TextBlock keyLabel = Ui.Text("", "Quiet").With(new(0, 12, 0, 4));
        private readonly TextBlock open = Ui.Text(Unsafe, "Quiet", "SystemFillColorCriticalBrush").With(new(0, 4, 0, 0));
        private readonly TextBlock refused = Ui.Text("", "Body", "SystemFillColorCriticalBrush").With(new(0, 12, 0, 0));
        private readonly StackPanel own = new();
        private readonly string id;
        public CloudClient? Existing { get; }

        private CloudPreset Preset => CloudClients.Presets[Math.Max(0, provider.SelectedIndex)];

        public Form(CloudClient? existing)
        {
            Existing = existing;
            id = existing?.Id ?? CloudClients.NewId();
            MinWidth = 320;
            MaxWidth = 460;
            foreach (var preset in CloudClients.Presets) provider.Items.Add(preset.Title);
            var was = existing is null ? CloudClients.Presets[0] : CloudClients.PresetOf(existing);
            provider.SelectedIndex = CloudClients.Presets.ToList().IndexOf(was);
            if (existing is not null && was.Id == "custom") (name.Text, address.Text, model.Text) = (existing.Name, existing.BaseUrl, existing.Model);
            else model.Text = "whisper-1";
            Children.Add(Ui.Text("Provider", "Quiet").With(new(0, 0, 0, 4)));
            Children.Add(provider);
            Children.Add(sent);
            foreach (var (label, box) in new (string, TextBox)[] { ("Name", name), ("Server address", address), ("Model", model) })
            {
                own.Children.Add(Ui.Text(label, "Quiet").With(new(0, 12, 0, 4)));
                own.Children.Add(box);
            }
            own.Children.Add(open);
            Children.Add(own);
            Children.Add(keyLabel);
            Children.Add(key);
            refused.Visibility = Visibility.Collapsed;
            AutomationProperties.SetLiveSetting(refused, AutomationLiveSetting.Assertive);
            Children.Add(refused);
            keyLabel.Text = existing is null ? "API key" : "API key (leave blank to keep the saved key)";
            provider.SelectionChanged += (_, _) => Follow();
            address.TextChanged += (_, _) => Follow();
            Follow();
        }

        private void Follow()
        {
            var preset = Preset;
            var custom = preset.Id == "custom";
            own.Visibility = custom ? Visibility.Visible : Visibility.Collapsed;
            sent.Text = custom ? $"{preset.Sent} The usual model is whisper-1." : $"{preset.Sent} Lectern will use {ModelOf(preset)} at {preset.BaseUrl}.";
            open.Visibility = custom && CloudClients.Unencrypted(address.Text) ? Visibility.Visible : Visibility.Collapsed;
        }

        /// <summary>What a client was saved with stays, as long as it is of the same service.</summary>
        private string ModelOf(CloudPreset preset) => Existing is { } e && CloudClients.PresetOf(e).Id == preset.Id ? e.Model : preset.Model;

        public (CloudClient Client, string? Key) Result()
        {
            var preset = Preset;
            var custom = preset.Id == "custom";
            var same = Existing is { } e && CloudClients.PresetOf(e).Id == preset.Id;
            var client = new CloudClient(id, custom ? name.Text.Trim() : same ? Existing!.Name : preset.Title, preset.Kind,
                custom ? address.Text.Trim() : preset.BaseUrl, custom ? model.Text.Trim() : ModelOf(preset), Existing?.Language ?? "en");
            var typed = CloudClients.CleanKey(key.Password);
            return (client, typed == "" ? null : typed);
        }

        /// <summary>What is still missing, or null.</summary>
        public string? Missing()
        {
            refused.Visibility = Visibility.Collapsed;
            var (client, typed) = Result();
            if (client.Name == "" || client.BaseUrl == "" || client.Model == "") return "A custom server needs a name, an address, a model and an API key.";
            if (Preset.Id == "custom" && !(Uri.TryCreate(client.BaseUrl, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https"))
                return "The server address starts with https:// or http://.";
            if (typed is not null) return null;
            // The saved key was given for one server, and goes to no other.
            return Existing is { } e && Server(e.BaseUrl) == Server(client.BaseUrl) ? null : $"Paste the API key for {client.Name}.";
        }

        private static string Server(string address) => Uri.TryCreate(address, UriKind.Absolute, out var uri) ? $"{uri.Scheme}://{uri.Authority}" : address;

        public void Refused(string detail)
        {
            refused.Text = $"The key was refused. {detail} The client was not saved.";
            refused.Visibility = Visibility.Visible;
        }
    }
}
