// The account as a whole: the real client, key, engine and helper (account_shelf.py), with folders of made-up lectures and the
// repository's own stand-in for the server. A "Mac" here is only a key and a sign-in: it puts what a Mac would, with names Windows forbids.
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

sealed class WorldPc : IDisposable
{
    public const string Mail = "a@example.com";
    static readonly Lazy<string?> Python = new(() =>
    {
        try
        {
            using var ask = Process.Start(new ProcessStartInfo(OperatingSystem.IsWindows() ? "python" : "python3") { ArgumentList = { "-c", "import sys; print(sys.executable)" }, RedirectStandardOutput = true })!;
            return ask.StandardOutput.ReadToEnd().Trim();
        }
        catch (System.ComponentModel.Win32Exception) { return null; }
    });

    sealed class Backwards : ISecretKeeper
    {
        public byte[] Protect(byte[] plain) => [.. plain.Reverse()];
        public byte[] Unprotect(byte[] kept) => [.. kept.Reverse()];
    }

    /// <summary>Moves into a folder, so that a test sees what was in it.</summary>
    sealed class Bin(WorldPc pc, string at) : IQuietBin
    {
        int _count;
        public void RecycleQuietly(string path)
        {
            pc.AskedOfTheBin++;
            if (pc.HasNoBin) throw new IOException("There is no Recycle Bin.");
            Directory.CreateDirectory(at);
            Directory.Move(path, Path.Combine(at, $"{++_count}-{Path.GetFileName(path)}"));
        }
    }

    public sealed class Looks : IAccountLooks
    {
        public Dictionary<string, string> Now { get; } = new() { ["textSize"] = "15", ["contents"] = "true", ["speed"] = "1" };
        /// <summary>As the window does for a class that has no colour: the first one, and nobody chose it.</summary>
        public Dictionary<string, int> Colours { get; } = [];
        public HashSet<string> Automatic { get; } = [];
        public void Draw(string cls)
        {
            if (!Now.ContainsKey("colour:" + cls) && Colours.TryAdd(cls, 0)) Automatic.Add(cls);
        }
        public Dictionary<string, string> Read() => ClassMarks.Chosen(Colours, Automatic, new Dictionary<string, string>(), ["Blue"], _ => true).Concat(Now).ToDictionary();
        public bool Apply(string name, string json)
        {
            if (json.Contains("future") || name is "surprise") return false;
            Now[name] = json;
            return true;
        }
        public T Alone<T>(Func<T> work) => work();
    }

    public sealed class Store : ISettingsStore
    {
        public Settings Current { get; private set; } = new();
        public event Action<Settings>? Changed;
        public void Save(Settings settings) { Current = settings; Changed?.Invoke(settings); }
    }

    readonly string _root = Directory.CreateTempSubdirectory("lectern-account-").FullName;
    public LecternPaths Paths { get; }
    public Looks Window { get; } = new();
    public Store Settings { get; } = new();
    public AccountController Account { get; private set; } = null!;
    public AccountShelf Shelf { get; private set; } = null!;
    public volatile bool Records;
    public bool HasNoBin;
    public int AskedOfTheBin;
    readonly AccountConfig? _config;

    /// <summary>`meetings`: a folder that another PC has too, as with OneDrive.</summary>
    public WorldPc(AccountConfig? config, string? meetings = null)
    {
        _config = config;
        Paths = new(Path.Combine(_root, "support"), meetings ?? Path.Combine(_root, "Meetings"), Path.GetFullPath(Path.Combine(ScheduleTestFolder.TestData, "..", "..", "engine")));
        foreach (var folder in new[] { Paths.Support, Paths.Transcripts, Paths.Vocab, Paths.Inbox }) Directory.CreateDirectory(folder);
        if (config is not null) File.WriteAllText(Path.Combine(Paths.Support, "account-server.json"), JsonSerializer.Serialize(config));
        Open();
    }

    public static bool HasPython => Python.Value is not null;

    public AccountShelf NewShelf(IAccountLooks? looks, AccountFile? file)
    {
        // Everywhere with the names of Windows, or this would prove nothing on Linux.
        var helper = Support("helper.py");
        File.WriteAllText(helper, $"import sys\nsys.path.insert(0, {AccountKey.Quoted(Paths.Engine)})\nimport osdep\nosdep.begin()\nosdep.WINDOWS_NAMES = True\nimport account_shelf\nsys.exit(account_shelf.serve())\n");
        var shelf = new AccountShelf(Paths, new Bin(this, Trash), null, looks, Settings, file) { Command = () => (Python.Value!, helper) };
        // What only a Mac has, as the Mac's own tests give it to a Linux machine.
        if (!OperatingSystem.IsWindows()) shelf.Environment["PYTHONPATH"] = Path.Combine(Paths.Engine, "..", "app", "testbed", "fakes", "linux");
        shelf.Environment["CACHES_DIR"] = Path.Combine(Paths.Support, "Caches");
        return shelf;
    }

    /// <summary>As at the start of Lectern.</summary>
    public void Open()
    {
        Account = new(new(Paths, new AccountSecretFiles(Paths.Support, new Backwards()), (looks, file) => Shelf = NewShelf(looks, file))
        {
            Busy = () => Records, Times = new(3600, 3600, 0.1),
            Server = (config, secrets) => new AccountClient(config, secrets),   // as long as the app waits: with 5 s a busy test machine looked like no server
        });
        Account.Begin(Window);
    }

    public void Again()
    {
        Account.Dispose();
        Open();
    }

    public string Trash => Path.Combine(_root, "bin");
    public string Support(string name) => Path.Combine(Paths.Support, name);
    public string At(string relative) => Path.Combine([Paths.Meetings, .. relative.Split('/')]);
    public Task Look() => Account.LookThroughAsync();
    public AccountStatus Status => Account.View.Status;

    public void Dispose()
    {
        Account.Dispose();
        for (var tries = 0; ; tries++)
            try { Directory.Delete(_root, true); return; }
            catch (Exception e) when (Files.IsBusy(e) && tries < 20) { Thread.Sleep(100); }
    }

    /// <summary>A lecture as the engine writes one, in short. Returns its id.</summary>
    public string Lecture(string cls, string name, string says, string status = "draft-only", JsonObject? more = null)
    {
        var id = Guid.NewGuid().ToString();
        var json = new JsonObject
        {
            ["source"] = name + ".m4a", ["duration"] = 60.0, ["engine"] = "cohere", ["class"] = cls, ["id"] = id, ["title"] = name, ["status"] = status, ["schema_version"] = 1,
            ["audio"] = Path.Combine(Paths.Processed, name + ".m4a"),
            ["turns"] = new JsonArray(new JsonObject { ["speaker"] = "Instructor", ["start"] = 0.5, ["end"] = 4.0, ["text"] = says, ["words"] = new JsonArray() }),
        };
        foreach (var (key, value) in more ?? []) json[key] = value?.DeepClone();
        Directory.CreateDirectory(At($"Transcripts/{cls}"));
        File.WriteAllText(At($"Transcripts/{cls}/{name}.md"), $"# {name}\n\n**Instructor** [00:00]\n{says}\n");
        File.WriteAllText(At($"Transcripts/{cls}/{name}.json"), json.ToJsonString());
        return id;
    }

    public void Says(string relative, string says)
    {
        var file = At($"Transcripts/{relative}.json");
        var json = JsonNode.Parse(File.ReadAllText(file))!;
        json["turns"]![0]!["text"] = says;
        File.WriteAllText(file, json.ToJsonString());
    }

    public string Read(string relative) => JsonNode.Parse(File.ReadAllText(At($"Transcripts/{relative}.json")))!["turns"]![0]!["text"]!.GetValue<string>();

    public List<string> Lectures() => [.. Directory.EnumerateFiles(Paths.Transcripts, "*.json", SearchOption.AllDirectories).Where(f => Path.GetFileName(f) != "index.json")
        .Select(f => Path.GetRelativePath(Paths.Transcripts, f)[..^5].Replace(Path.DirectorySeparatorChar, '/')).Order(StringComparer.Ordinal)];

    /// <summary>Through every step a person takes for a new account. Returns the recovery key.</summary>
    public async Task<string> SignUp(AccountServerBox server)
    {
        await Account.AskForCodeAsync(Mail);
        Assert.Equal(AccountNext.NewKey, await Account.SignInAsync(Mail, await server.CodeAsync(Mail)));
        var key = Account.NewKey();
        Assert.Equal(AccountNext.Done, await Account.UseNewKeyAsync(key, reset: false));
        return key.RecoveryText;
    }

    public async Task SignIn(AccountServerBox server, string key)
    {
        await Account.AskForCodeAsync(Mail);
        Assert.Equal(AccountNext.EnterKey, await Account.SignInAsync(Mail, await server.CodeAsync(Mail)));
        Assert.True(await Account.UseRecoveryKeyAsync(AccountKey.FromRecovery(key)));
    }

    public async Task Agree()
    {
        await Look();
        Assert.Equal(AccountPhase.AsksToUpload, Status.Phase);
        Assert.True(await Account.AnswerUploadAsync(true));
        await Look();
        Assert.True(Status.Phase == AccountPhase.Working, $"{Status}");
    }
}

/// <summary>Another computer that is only its key and its calls to the server.</summary>
sealed class WorldMac(AccountClient client, AccountKey key, string epoch) : IDisposable
{
    sealed class Kept : IAccountSecrets
    {
        readonly Dictionary<AccountSecret, byte[]> _all = [];
        public byte[]? Read(AccountSecret secret) => _all.GetValueOrDefault(secret);
        public void Write(AccountSecret secret, byte[] value) => _all[secret] = value;
        public void Remove(AccountSecret secret) => _all.Remove(secret);
    }

    public static async Task<WorldMac> SignIn(AccountServerBox server, string recovery)
    {
        var client = new AccountClient(server.Config, new Kept());
        await client.AskForCodeAsync(WorldPc.Mail);
        await client.SignInAsync(WorldPc.Mail, await server.CodeAsync(WorldPc.Mail));
        return new(client, AccountKey.FromRecovery(recovery), (await client.HelloAsync()).Epoch!);
    }

    public static string Json(string text) => AccountKey.Quoted(text);

    public async Task<Dictionary<AccountRef, (AccountItem Item, long Rev)>> All()
    {
        var all = new Dictionary<AccountRef, (AccountItem, long)>();
        for (long after = 0; ;)
        {
            var page = await client.ChangesAsync(epoch, after, 50);
            foreach (var r in page.Records)
            {
                var item = key.Open(r.Body!, r.Id, r.Rev);
                after = r.Seq;
                all[item.Ref] = (item, r.Rev);
            }
            if (!page.More) return all;
        }
    }

    public async Task<long> LastSeq() => (await client.HelloAsync()).LastSeq;

    public async Task Put(AccountItem item)
    {
        var rev = (await All()).TryGetValue(item.Ref, out var there) ? there.Rev : 0;
        Assert.True((await client.PutAsync(epoch, key.RecordId(item.Ref), rev, Guid.NewGuid().ToString(), key.Seal(item, rev + 1))).Saved);
    }

    /// <summary>In the form account_shelf.py gives a lecture.</summary>
    public async Task<AccountRef> Lecture(string? cls, string name, string says)
    {
        var item = new AccountRef(AccountRef.Lecture, Guid.NewGuid().ToString());
        var text = new JsonObject
        {
            ["account_files"] = new JsonObject { [".md"] = $"# \ue000name\ue000\n\n**Instructor** [00:00]\n{says}\n" }, ["duration"] = 60.0, ["engine"] = "cohere", ["schema_version"] = 1,
            ["source"] = "sound.m4a", ["status"] = "draft-only",
            ["turns"] = new JsonArray(new JsonObject { ["end"] = 4.0, ["speaker"] = "Instructor", ["start"] = 0.5, ["text"] = says }),
        };
        // The names as Python writes them: only ASCII.
        await Put(new(item)
        {
            Fields = new Dictionary<string, string> { ["name"] = JsonSerializer.Serialize(name), ["class"] = cls is null ? "null" : JsonSerializer.Serialize(cls), ["marks"] = "[]" },
            Text = Encoding.UTF8.GetBytes(text.ToJsonString()), Rank = 2,
        });
        return item;
    }

    public Task Words(string cls, string text) => Put(new(new(AccountRef.Words, cls)) { Text = Encoding.UTF8.GetBytes(text) });

    public void Dispose() => client.Dispose();
}

public sealed class AccountWorldTests
{
    static AccountServerBox? Server() => WorldPc.HasPython ? AccountServerBox.Start() : null;

    [Fact]
    public async Task WithoutAServerNothingShowsAndNothingStarts()
    {
        using var pc = new WorldPc(null);
        await pc.Look();
        Assert.False(pc.Account.View.Shown);
        Assert.Null(pc.Shelf);
        Assert.Empty(Directory.EnumerateFileSystemEntries(pc.Paths.Support));
    }

    [Fact]
    public async Task ALectureGoesFromOnePcToAnotherAndNothingBeforeYes()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        a.Lecture("Calculus", "2026-10-05 14.10 Limits", "The limit of a sum.");
        File.WriteAllText(a.At("Vocab/Calculus.txt"), "@folder: C:/School/Calculus\nepsilon\n");
        await a.Look();
        Assert.True(a.Account.View.Shown);
        Assert.Empty(await server.CallsAsync());   // a server is known, but nobody has an account

        var key = await a.SignUp(server);
        await a.Look();
        Assert.Equal((AccountPhase.AsksToUpload, 1), (a.Status.Phase, a.Status.Count));
        Assert.False(a.Account.View.InUse);
        Assert.DoesNotContain(await server.CallsAsync(), c => c.Call == "put");
        Assert.True(await a.Account.AnswerUploadAsync(false));
        Assert.True(a.Account.View.Declined);
        await a.Look();
        Assert.DoesNotContain(await server.CallsAsync(), c => c.Call == "put");
        await a.Agree();
        Assert.True(a.Account.View.InUse);
        Assert.Equal(0, a.Status.Waiting);

        await b.SignIn(server, key);
        await b.Look();
        Assert.Equal(["Calculus/2026-10-05 14.10 Limits"], b.Lectures());
        Assert.Equal("The limit of a sum.", b.Read("Calculus/2026-10-05 14.10 Limits"));
        Assert.Equal(File.ReadAllText(a.At("Transcripts/Calculus/2026-10-05 14.10 Limits.md")), File.ReadAllText(b.At("Transcripts/Calculus/2026-10-05 14.10 Limits.md")));
        Assert.Equal("epsilon\n", File.ReadAllText(b.At("Vocab/Calculus.txt")));   // the folder is only that PC's
        await b.Agree();

        // What is stored tells nothing.
        var stored = (await server.StateAsync(WorldPc.Mail)).GetRawText();
        foreach (var word in new[] { "Limits", "Calculus", "epsilon" }) Assert.DoesNotContain(word, stored);

        // A correction there comes back here, and the microphone, the recording and the folder here stay.
        b.Says("Calculus/2026-10-05 14.10 Limits", "The limit of a product.");
        await b.Look();
        await a.Look();
        Assert.Equal("The limit of a product.", a.Read("Calculus/2026-10-05 14.10 Limits"));
        Assert.EndsWith("Limits.m4a", JsonNode.Parse(File.ReadAllText(a.At("Transcripts/Calculus/2026-10-05 14.10 Limits.json")))!["audio"]!.GetValue<string>());
        Assert.StartsWith("@folder", File.ReadAllText(a.At("Vocab/Calculus.txt")));
        var calls = (await server.CallsAsync()).Count(c => c.Call == "put");
        await a.Look();
        await b.Look();
        Assert.Equal(calls, (await server.CallsAsync()).Count(c => c.Call == "put"));   // it has come to rest
    }

    [Fact]
    public async Task TwoCorrectionsAtOnceAreBothKeptAndADeletionGoesToTheBin()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        a.Lecture("Calculus", "2026-10-05 14.10 Limits", "first");
        a.Lecture("Calculus", "2026-10-06 14.10 Series", "second");
        var key = await a.SignUp(server);
        await a.Agree();
        await b.SignIn(server, key);
        await b.Agree();

        a.Says("Calculus/2026-10-05 14.10 Limits", "from a");
        b.Says("Calculus/2026-10-05 14.10 Limits", "from b");
        await a.Look();
        await b.Look();
        Assert.Contains("Both versions were kept", b.Status.Note);
        await a.Look();
        foreach (var pc in new[] { a, b })
        {
            Assert.Equal(3, pc.Lectures().Count);
            Assert.Equal(["from a", "from b", "second"], pc.Lectures().Select(pc.Read).Order(StringComparer.Ordinal));
        }
        Assert.True(await b.Account.ReadNoteAsync());

        // Deleted on one, and gone to the bin on both. The other one is only missing on this PC.
        var lecture = new Lecture("x", "Series", "Calculus", null, TimeSpan.Zero, LectureState.Final, a.At("Transcripts/Calculus/2026-10-06 14.10 Series.json"), null);
        Assert.True(await a.Account.DeleteEverywhereAsync(lecture));
        await a.Look();
        await b.Look();
        foreach (var pc in new[] { a, b })
        {
            Assert.DoesNotContain(pc.Lectures(), l => l.Contains("Series"));
            Assert.Contains(Directory.EnumerateFiles(pc.Trash, "*", SearchOption.AllDirectories), f => f.EndsWith("Series.json"));
        }
        foreach (var file in Directory.EnumerateFiles(a.At("Transcripts/Calculus"), "2026-10-05 14.10 Limits.*").ToList()) File.Delete(file);
        await a.Look();
        Assert.Equal(1, a.Account.View.Missing);
        await b.Look();
        Assert.Equal(2, b.Lectures().Count);
        Assert.True(await a.Account.BringBackAsync());
        await a.Look();
        Assert.Equal((0, 2), (a.Account.View.Missing, a.Lectures().Count));
    }

    [Fact]
    public async Task NamesThatWindowsForbidStayInTheFolderAndOverwriteNothing()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        a.Lecture("Philosophy", "Why", "was here first");
        Directory.CreateDirectory(a.At("Transcripts/What is art"));
        a.Lecture("What is art", "Mine", "a class of this PC");
        var key = await a.SignUp(server);
        await a.Agree();
        using var mac = await WorldMac.SignIn(server, key);

        string[] names = ["Why?", "Why", "WHY", "Ratio 3:2 <draft> \"x\" | y*", "CON", "con.lecture", "LPT1", "ends with a dot.", "ends with spaces  ", @"back\slash", @"C:\evil", @"x\..\..\evil", "tab~1", "Prüfung ∑ 😀",
            new string('x', 230)];
        string?[] classes = ["Philosophy", "What is art?", "What is art", "AUX", "Sociology: an introduction", null];
        var put = new Dictionary<AccountRef, (string Name, string? Class)>();
        foreach (var name in names) put[await mac.Lecture("Philosophy", name, $"says {name}")] = (name, "Philosophy");
        foreach (var cls in classes) put[await mac.Lecture(cls, "2026-10-07 Talk", $"in {cls}")] = ("2026-10-07 Talk", cls);
        await mac.Words("What is art?", "Duchamp\n");
        await mac.Words("What is art", "Warhol\n");

        await a.Look();
        await a.Look();
        var before = await mac.LastSeq();

        // All of them are here, under the name they have everywhere, with their own text.
        foreach (var pc in new[] { a, b })
        {
            if (pc == b)
            {
                await b.SignIn(server, key);
                await b.Look();
            }
            var shelf = pc.Shelf;
            var there = shelf.List();
            foreach (var (item, (name, cls)) in put)
            {
                Assert.True(there.ContainsKey(item), $"{name} in {cls}");
                var read = shelf.Read(item)!;
                Assert.Equal((name, cls), (JsonSerializer.Deserialize<string>(read.Fields["name"])!, JsonSerializer.Deserialize<string?>(read.Fields["class"])));
                Assert.Contains(name == "2026-10-07 Talk" ? $"in {cls}" : JsonEncodedText.Encode("says ").ToString(), Encoding.UTF8.GetString(read.Text!));
            }
            Assert.Equal("Duchamp\n", Encoding.UTF8.GetString(shelf.Read(new(AccountRef.Words, "What is art?"))!.Text!));
            Assert.Equal("Warhol\n", Encoding.UTF8.GetString(shelf.Read(new(AccountRef.Words, "What is art"))!.Text!));
            Assert.Equal(2, Directory.GetFiles(pc.Paths.Vocab, "*.txt").Length);
            // Windows takes each of these names.
            Assert.All(Directory.EnumerateFileSystemEntries(pc.Paths.Meetings, "*", SearchOption.AllDirectories).Select(f => Path.GetFileName(f)), n =>
                Assert.True(n.IndexOfAny([.. "<>:\"/\\|?*"]) < 0 && n[^1] is not ('.' or ' ') && n.Split('.')[0].ToUpperInvariant() is not ("CON" or "AUX" or "LPT1"), n));
            // Nothing outside, nothing twice, and each of its files beside the others.
            Assert.Equal(put.Count + 2, pc.Lectures().Count);
            Assert.All(pc.Lectures(), l => Assert.True(File.Exists(pc.At($"Transcripts/{l}.md")), l));
            Assert.DoesNotContain(Directory.EnumerateFileSystemEntries(Path.GetDirectoryName(pc.Paths.Meetings)!, "*", SearchOption.AllDirectories), f => f.Contains("evil") && !f.StartsWith(pc.Paths.Transcripts));
        }
        Assert.Equal("was here first", a.Read("Philosophy/Why"));
        Assert.Equal("a class of this PC", a.Read("What is art/Mine"));

        // And neither PC takes its own spelling of a name for a change.
        await b.Agree();
        await a.Look();
        await b.Look();
        Assert.Equal(before, await mac.LastSeq());

        // A new name and another class from the Mac arrive under names that Windows takes, too.
        var why = put.First(p => p.Value.Name == "Why?").Key;
        var (old, _) = (await mac.All())[why];
        await mac.Put(old.With(new Dictionary<string, string>(old.Fields) { ["name"] = "\"Why not?\"", ["class"] = "\"What is art?\"" }));
        await a.Look();
        var now = a.Shelf.Read(why)!;
        Assert.Equal(("\"Why not?\"", "\"What is art?\""), (now.Fields["name"], now.Fields["class"]));
        Assert.Equal(put.Count + 2, a.Lectures().Count);
        before = await mac.LastSeq();
        await a.Look();
        Assert.Equal(before, await mac.LastSeq());

        // These are no names from Lectern, on any computer. They stay on the server, and the rest goes on.
        foreach (var name in new[] { "../evil", @"..\evil", "a/b", ".hidden", "..", "line\nbreak" }) await mac.Lecture("Philosophy", name, "hostile");
        await mac.Lecture("../out", "Hostile class", "hostile");
        await mac.Lecture("Philosophy", "One more", "fine");
        await a.Look();
        Assert.Equal(put.Count + 3, a.Lectures().Count);
        Assert.DoesNotContain(a.Lectures().Select(a.Read), t => t == "hostile");
        Assert.DoesNotContain(Directory.EnumerateFileSystemEntries(Path.GetDirectoryName(a.Paths.Meetings)!, "*", SearchOption.AllDirectories), f => Path.GetFileName(f) is "out" or "evil.json" or "evil.md" or "b.json");
    }

    static async Task<(int Lectures, string Classes)> Lectures(WorldMac mac)
    {
        var all = (await mac.All()).Values.Select(v => v.Item).Where(i => i.Ref.Kind == AccountRef.Lecture && !i.Deleted).ToList();
        return (all.Count, string.Join(" ", all.Select(i => i.Fields["class"]).Distinct()));
    }

    const string Who = "Who am I?";

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task AClassThatWindowsForbidsKeepsItsColourAndIcon(bool settingsFirst)
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        var key = await a.SignUp(server);
        await a.Agree();
        using var mac = await WorldMac.SignIn(server, key);
        async Task Settings()
        {
            var now = (await mac.All())[AccountShelf.SettingsRef].Item;
            await mac.Put(now.With(new Dictionary<string, string>(now.Fields) { ["colour:" + Who] = "\"Green\"", ["icon:" + Who] = "\"brain\"" }));
        }
        if (settingsFirst) await Settings();
        await a.Look();
        await mac.Lecture(Who, "2026-10-07 Talk", "a talk");
        if (!settingsFirst) { await a.Look(); a.Window.Draw("Who am I"); await Settings(); }
        await b.SignIn(server, key);
        await b.Agree();
        foreach (var pc in new[] { a, b, a, b })
        {
            await pc.Look();
            pc.Window.Draw("Who am I");   // the class shows in the window
            await pc.Look();
            Assert.Equal(["Who am I/2026-10-07 Talk"], pc.Lectures());
            Assert.Equal(("\"Green\"", "\"brain\""), (pc.Window.Now["colour:Who am I"], pc.Window.Now["icon:Who am I"]));
        }
        var fields = (await mac.All())[AccountShelf.SettingsRef].Item.Fields;
        Assert.Equal(("\"Green\"", "\"brain\""), (fields["colour:" + Who], fields["icon:" + Who]));
        Assert.DoesNotContain("colour:Who am I", fields.Keys);
    }

    [Fact]
    public void OnlyWhatSomebodyChoseCountsForAClass()
    {
        var said = ClassMarks.Chosen(new Dictionary<string, int> { ["Chosen"] = 1, ["By itself"] = 0, ["Gone"] = 7 }, new HashSet<string> { "By itself" },
            new Dictionary<string, string> { ["Chosen"] = "brain", ["Taken away"] = ClassMarks.NoIcon, ["Unknown"] = "x" }, ["Blue", "Green"], i => i == "brain");
        Assert.Equal(new Dictionary<string, string> { ["colour:Chosen"] = "\"Green\"", ["icon:Chosen"] = "\"brain\"", ["icon:Taken away"] = "null" }, said);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task TheNamesOfClassesAreFoundAgain(bool alsoWithoutTheirFile)
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using var a = new WorldPc(server.Config);
        var key = await a.SignUp(server);
        await a.Agree();
        using var mac = await WorldMac.SignIn(server, key);
        for (var i = 1; i < 3; i++) await mac.Lecture(Who, $"2026-10-0{i} Talk", $"talk {i}");
        await mac.Words(Who, "Descartes\n");
        if (!alsoWithoutTheirFile) await mac.Words("What is art?", "Duchamp\n");   // no lecture says this one
        await a.Look();
        a.Lecture("Who am I", "2026-10-03 Talk", "recorded here");
        await a.Look();
        await a.Look();
        Assert.Equal((3, $"\"{Who}\""), await Lectures(mac));
        // The one from here says the name too: it may be the only one left.
        Assert.Equal(Who, JsonNode.Parse(File.ReadAllText(a.At("Transcripts/Who am I/2026-10-03 Talk.json")))!["account"]!["class"]!.GetValue<string>());

        void Same(WorldPc pc)
        {
            Assert.Equal(["Who am I/2026-10-01 Talk", "Who am I/2026-10-02 Talk", "Who am I/2026-10-03 Talk"], pc.Lectures());
            Assert.Equal(alsoWithoutTheirFile ? ["Who am I.txt"] : ["What is art.txt", "Who am I.txt"], Directory.GetFiles(pc.Paths.Vocab).Select(f => Path.GetFileName(f)).Order());
        }
        // Lectern was removed with its settings and comes back.
        a.Account.Dispose();
        Directory.Delete(a.Paths.Support, true);
        if (alsoWithoutTheirFile) File.Delete(a.At("account-classes.json"));
        Directory.CreateDirectory(a.Paths.Support);
        File.WriteAllText(a.Support("account-server.json"), JsonSerializer.Serialize(server.Config));
        a.Open();
        await a.SignIn(server, key);
        await a.Agree();
        Same(a);
        Assert.Equal((3, $"\"{Who}\""), await Lectures(mac));

        // A second PC with the same folder, where that file has not arrived yet.
        if (alsoWithoutTheirFile) File.Delete(a.At("account-classes.json"));
        using var b = new WorldPc(server.Config, a.Paths.Meetings);
        await b.SignIn(server, key);
        await b.Agree();
        await a.Look();
        await b.Look();
        Same(b);
        Assert.Equal((3, $"\"{Who}\""), await Lectures(mac));
        Assert.Equal(alsoWithoutTheirFile ? 1 : 2, (await mac.All()).Keys.Count(r => r.Kind == AccountRef.Words));
    }

    [Fact]
    public async Task WithoutARecycleBinNothingIsErasedAndNobodyIsAskedAgain()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        a.Lecture("Calculus", "2026-10-05 Limits", "words");
        var key = await a.SignUp(server);
        await a.Agree();
        await b.SignIn(server, key);
        await b.Agree();
        b.HasNoBin = true;
        Assert.True(await a.Account.DeleteEverywhereAsync(new Lecture("x", "Limits", "Calculus", null, TimeSpan.Zero, LectureState.Final, a.At("Transcripts/Calculus/2026-10-05 Limits.json"), null)));
        await a.Look();
        await b.Look();
        Assert.Empty(b.Lectures());
        using var mac = await WorldMac.SignIn(server, key);
        var last = await mac.LastSeq();
        await b.Look();
        b.Again();
        await b.Look();
        Assert.Equal((1, last, AccountPhase.Working), (b.AskedOfTheBin, await mac.LastSeq(), b.Status.Phase));
        Assert.Contains("words", File.ReadAllText(b.At("Replaced/No Recycle Bin/2026-10-05 Limits/2026-10-05 Limits.json")));
        Assert.True(File.Exists(b.At("Replaced/No Recycle Bin/2026-10-05 Limits/2026-10-05 Limits.md")));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ASettingThatAnotherComputerDroppedStaysGone(bool memoryLost)
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using var a = new WorldPc(server.Config);
        var key = await a.SignUp(server);
        await a.Agree();
        using var mac = await WorldMac.SignIn(server, key);
        var main = AccountShelf.SettingsRef;
        async Task Put(bool with)
        {
            var now = (await mac.All())[main].Item;
            var fields = new Dictionary<string, string>(now.Fields);
            if (with) fields["surprise"] = "1"; else fields.Remove("surprise");
            await mac.Put(now.With(fields));
        }
        await Put(true);
        await a.Look();
        // Carried along with a change of this PC.
        a.Window.Now["speed"] = "1.5";
        await a.Look();
        var there = (await mac.All())[main].Item.Fields;
        Assert.Equal(("1", "1.5"), (there["surprise"], there["speed"]));
        await Put(false);
        var last = await mac.LastSeq();
        if (memoryLost)
        {
            a.Account.Dispose();
            File.Delete(a.Support("account-sync.json"));
            a.Open();
            await a.Agree();
        }
        await a.Look();
        await a.Look();
        Assert.Equal(last, await mac.LastSeq());
        a.Window.Now["speed"] = "2";
        await a.Look();
        there = (await mac.All())[main].Item.Fields;
        Assert.Equal((false, "2"), (there.ContainsKey("surprise"), there["speed"]));
    }

    [Fact]
    public async Task WhatOnlyThisPcKnowsDoesNotLeaveIt()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using var a = new WorldPc(server.Config);
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var secret = OperatingSystem.IsWindows() ? @"D:\Planted folder\slides.pdf" : "/Planted folder/slides.pdf";
        a.Lecture("Calculus", "2026-10-05 14.10 Limits", $"He said it is in {secret}.", more: new()
        {
            ["deck"] = secret, ["note"] = $"made in {home} today",
            ["capture"] = new JsonObject { ["mode"] = "mic", ["input"] = new JsonObject { ["name"] = "Planted microphone", ["uid"] = "00-11" } },
        });
        var key = await a.SignUp(server);
        await a.Agree();
        using var mac = await WorldMac.SignIn(server, key);
        var item = (await mac.All()).Values.Select(v => v.Item).Single(i => i.Ref.Kind == AccountRef.Lecture);
        var text = JsonNode.Parse(item.Text!)!;
        Assert.Equal(("slides.pdf", "made in ~ today"), (text["deck"]!.GetValue<string>(), text["note"]!.GetValue<string>()));
        Assert.DoesNotContain("Planted microphone", text.ToJsonString());
        Assert.Null(text["audio"]);
        Assert.Contains("Planted folder", text["turns"]![0]!["text"]!.GetValue<string>());   // what was said is what was said
        // None of the secrets is readable in its file.
        Assert.DoesNotContain(WorldPc.Mail, File.ReadAllText(a.Support("account-session.json")));
    }

    [Fact]
    public async Task ASyncThatIsCutOffLosesNothing()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        for (var i = 0; i < 5; i++) a.Lecture("Calculus", $"2026-10-0{i + 1} Talk", $"lecture {i}");
        var key = await a.SignUp(server);
        // Its answer is lost, then the network goes, then Lectern is closed and opened.
        await a.Look();
        await server.FaultAsync("put", "no_answer_after", skip: 1);
        await server.FaultAsync("put", "no_answer_before", skip: 2, times: 2);
        Assert.True(await a.Account.AnswerUploadAsync(true));
        await a.Look();
        await server.ClearFaultsAsync();
        a.Again();
        await a.Look();
        await a.Look();
        Assert.Equal((AccountPhase.Working, 0), (a.Status.Phase, a.Status.Waiting));
        using var mac = await WorldMac.SignIn(server, key);
        Assert.All((await mac.All()).Values, v => Assert.Equal(1, v.Rev));   // each once

        await server.FaultAsync("changes", "cut", skip: 1);
        await b.SignIn(server, key);
        await b.Look();
        // The helper dies in the middle of it.
        if (b.Shelf.HelperId is { } id) try { Process.GetProcessById(id).Kill(); } catch (ArgumentException) { }
        await b.Look();
        await b.Look();
        Assert.Equal(["lecture 0", "lecture 1", "lecture 2", "lecture 3", "lecture 4"], b.Lectures().Select(b.Read).Order());
        Assert.Empty(Directory.Exists(b.Trash) ? Directory.GetFileSystemEntries(b.Trash) : []);
    }

    [Fact]
    public async Task ARestoredServerAndALostMemoryLoseNothing()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        a.Lecture("Calculus", "2026-10-05 Limits", "old");
        var key = await a.SignUp(server);
        await a.Agree();
        await b.SignIn(server, key);
        await b.Agree();
        await server.BackupAsync();
        a.Says("Calculus/2026-10-05 Limits", "newer than the backup");
        await a.Look();
        await b.Look();
        await server.RestoreAsync();
        File.Delete(b.Support("account-sync.json"));
        b.Again();
        await a.Look();
        await b.Look();
        if (b.Status.Phase == AccountPhase.AsksToUpload) await b.Account.AnswerUploadAsync(true);
        await b.Look();
        await a.Look();
        foreach (var pc in new[] { a, b }) Assert.Contains("newer than the backup", pc.Lectures().Select(pc.Read));
    }

    [Fact]
    public async Task SettingsAreTheSameOnBothAndTheMacsOwnAreNotLost()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        a.Window.Now["colour:Calculus"] = "\"Teal\"";
        a.Window.Now["icon:Calculus"] = "\"function\"";
        a.Settings.Save(a.Settings.Current with { Reminders = false, ReminderMinutes = 5 });
        new NamingScheme("custom", ["date", "text: – ", "class"]).Save(a.Paths);
        var key = await a.SignUp(server);
        await a.Agree();
        using var mac = await WorldMac.SignIn(server, key);
        var main = AccountShelf.SettingsRef;
        var sent = (await mac.All())[main].Item;
        Assert.Equal(new Dictionary<string, string>
        {
            ["colour:Calculus"] = "\"Teal\"", ["icon:Calculus"] = "\"function\"", ["naming"] = "{\"preset\":\"custom\",\"tokens\":[\"date\",\"text: – \",\"class\"]}",
            ["reminder"] = "false", ["reminderMinutes"] = "5", ["textSize"] = "15", ["contents"] = "true", ["speed"] = "1",
        }.OrderBy(f => f.Key), sent.Fields.OrderBy(f => f.Key));

        // A newer Lectern on a Mac has settings and values that this one doesn't know.
        await mac.Put(sent.With(new Dictionary<string, string>(sent.Fields)
        {
            ["surprise"] = "1", ["colour:Calculus"] = "\"future\"", ["naming"] = "{\"preset\":\"future\"}", ["textSize"] = "18", ["reminderMinutes"] = "90",
        }));
        await b.SignIn(server, key);
        await b.Agree();
        await a.Look();
        foreach (var pc in new[] { a, b })
        {
            Assert.Equal("18", pc.Window.Now["textSize"]);
            Assert.False(pc.Settings.Current.Reminders);
            Assert.Equal(pc == a ? 5 : 10, pc.Settings.Current.ReminderMinutes);
        }
        // Somebody changes one of them here: that one counts, and the others are still there.
        b.Window.Now["speed"] = "1.5";
        b.Window.Now["colour:Calculus"] = "\"Pink\"";
        await b.Look();
        await a.Look();
        var fields = (await mac.All())[main].Item.Fields;
        Assert.Equal(("1", "\"Pink\"", "{\"preset\":\"future\"}", "90", "1.5"), (fields["surprise"], fields["colour:Calculus"], fields["naming"], fields["reminderMinutes"], fields["speed"]));
        Assert.Equal("\"Pink\"", a.Window.Now["colour:Calculus"]);
        var last = await mac.LastSeq();
        await a.Look();
        await b.Look();
        Assert.Equal(last, await mac.LastSeq());
    }

    [Fact]
    public async Task ARecordingComesFirst()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using var a = new WorldPc(server.Config);
        a.Lecture("Calculus", "2026-10-05 Limits", "words");
        await a.SignUp(server);
        await a.Look();
        await server.ForgetCallsAsync();
        a.Records = true;
        await a.Look();
        Assert.True(a.Account.View.WaitsForRecording);
        Assert.Empty(await server.CallsAsync());
        a.Records = false;
        // One that begins during a pass stops it.
        await server.FaultAsync("hello", "slow", seconds: 3);
        var look = a.Look();
        await Task.Delay(300);
        a.Records = true;
        await look.WaitAsync(TimeSpan.FromSeconds(2.5));
        Assert.True(a.Account.View.WaitsForRecording);
        a.Records = false;
        await a.Look();
        Assert.Equal(AccountPhase.AsksToUpload, a.Status.Phase);
    }

    [Fact]
    public async Task EverythingCanBeExportedAndLeavingLeavesTheLectures()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using var a = new WorldPc(server.Config);
        a.Lecture("Calculus", "2026-10-05 Limits", "words");
        File.WriteAllText(a.At("Vocab/Calculus.txt"), "epsilon\n");
        var key = await a.SignUp(server);
        await a.Agree();
        var into = Directory.CreateDirectory(Path.Combine(a.Paths.Support, "exports")).FullName;
        var done = await a.Account.ExportAsync(into);
        Assert.Equal((1, 0), (done.Lectures, done.Unreadable));
        Assert.True(File.Exists(Path.Combine(done.Folder, "Transcripts", "Calculus", "2026-10-05 Limits.json")));
        Assert.True(File.Exists(Path.Combine(done.Folder, "Transcripts", "Calculus", "2026-10-05 Limits.md")));
        Assert.Equal("epsilon\n", File.ReadAllText(Path.Combine(done.Folder, "Vocab", "Calculus.txt")));
        Assert.Contains("textSize", File.ReadAllText(Path.Combine(done.Folder, "settings.json")));

        Assert.Equal(key, await a.Account.RecoveryKeyAsync(0));
        await a.Account.SignOutAsync();
        Assert.False(File.Exists(a.Support("account-key.json")) || File.Exists(a.Support("account-session.json")));
        Assert.Equal((AccountPhase.None, false), (a.Status.Phase, a.Account.View.SignedIn));
        Assert.Single(a.Lectures());

        // In again with the key, and the account is deleted.
        await a.SignIn(server, key);
        await a.Look();
        await a.Account.AskForCodeAsync(WorldPc.Mail);
        var error = await Assert.ThrowsAsync<AccountException>(() => a.Account.DeleteAccountAsync("000000"));
        Assert.Equal(AccountProblem.WrongCode, error.Problem);
        Assert.True(a.Account.View.SignedIn);
        await server.FaultAsync("delete_account", "no_answer_after");
        await Assert.ThrowsAsync<AccountException>(async () => await a.Account.DeleteAccountAsync(await server.CodeAsync(WorldPc.Mail)));
        Assert.True(a.Account.View.DeletionAsked);
        a.Again();
        await a.Look();
        Assert.True(a.Account.View.DeletionAsked);   // also after a new start: nothing is synced until it is settled
        await a.Account.AskForCodeAsync(WorldPc.Mail);
        await a.Account.DeleteAccountAsync(await server.CodeAsync(WorldPc.Mail));
        Assert.Contains("Your account is deleted", a.Account.View.Note);
        Assert.False(File.Exists(a.Support("account-sync.json")));
        Assert.Single(a.Lectures());
    }

    [Fact]
    public async Task ALostKeyStartsAgainAndTheOtherPcAsksForTheNewOne()
    {
        if (Server() is not { } server) return;
        using var _ = server;
        using WorldPc a = new(server.Config), b = new(server.Config);
        a.Lecture("Calculus", "2026-10-05 Limits", "words");
        var old = await a.SignUp(server);
        await a.Agree();
        await b.Account.AskForCodeAsync(WorldPc.Mail);
        Assert.Equal(AccountNext.EnterKey, await b.Account.SignInAsync(WorldPc.Mail, await server.CodeAsync(WorldPc.Mail)));
        Assert.False(await b.Account.UseRecoveryKeyAsync(new AccountKey()));
        var key = b.Account.NewKey();
        Assert.Equal(AccountNext.EnterKey, await b.Account.UseNewKeyAsync(key, reset: false));   // not without being asked for
        Assert.Equal(AccountNext.Done, await b.Account.UseNewKeyAsync(key, reset: true));
        await b.Look();
        await a.Look();
        Assert.Equal(AccountPhase.NeedsKey, a.Status.Phase);
        Assert.False(await a.Account.UseRecoveryKeyAsync(AccountKey.FromRecovery(old)));
        Assert.Single(a.Lectures());
        Assert.True(await a.Account.UseRecoveryKeyAsync(key));
        await a.Agree();
        await b.Look();
        Assert.Equal(a.Lectures(), b.Lectures());
    }
}
