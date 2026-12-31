// The helper behind the account (account_shelf.py): what happens when it dies, hangs or talks nonsense, and that it keeps out of the
// way of a transcription. AccountWorldTests has the lectures themselves.
using System.Diagnostics;
using System.Text;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

public sealed class AccountShelfTests
{
    /// <summary>A helper that misbehaves when it is asked to.</summary>
    const string Fake = """
        import base64, json, os, sys, time
        for line in sys.stdin:
            r = json.loads(line)
            a = {"n": r["n"]}
            what = (r.get("ref") or (r.get("item") or {}).get("ref") or {}).get("id")
            if r["do"] == "write" and what == "die":
                with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "writes"), "a") as f:
                    f.write("die\n")
            if r["do"] == "list":
                a.update(things=[], to_trash=[r"C:\Windows", "/etc", os.path.join(os.environ["MEETINGS_DIR"], "Transcripts"), os.path.join(os.environ["MEETINGS_DIR"], "Replaced", "Deleted", "..", "..", "Vocab")])
            elif what == "die":
                os._exit(1)
            elif what == "junk":
                print("junk", flush=True)
                continue
            elif what == "slow":
                time.sleep(30)
            elif what in ("busy", "damaged", "newer", "locked"):
                a["error"] = what
            elif r["do"] == "write":
                a["done"] = True
            elif what == "big":
                a["item"] = {"format": 1, "ref": r["ref"], "fields": {}, "rank": 0, "text": base64.b64encode(b"A" * 15000000).decode()}
            else:
                a["item"] = None
            print(json.dumps(a), flush=True)
        """;

    static AccountRef Lecture(string id) => new(AccountRef.Lecture, id);

    static bool Gone(int id)
    {
        try { using var p = Process.GetProcessById(id); return p.WaitForExit(3000); } catch (ArgumentException) { return true; }
    }

    [Fact]
    public void AHelperThatFailsIsStartedAgainAndNothingIsWrittenTwice()
    {
        if (!WorldPc.HasPython) return;
        using var pc = new WorldPc(null);
        var script = Path.Combine(pc.Paths.Support, "fake.py");
        File.WriteAllText(script, Fake);
        using var shelf = pc.NewShelf(null, null);
        var python = shelf.Command().Program;
        shelf.Command = () => (python, script);

        Assert.Empty(shelf.List());
        Assert.True(Directory.Exists(pc.Paths.Vocab) && Directory.Exists(pc.Paths.Transcripts));   // only what is in Replaced\Deleted goes to the bin
        Assert.False(Directory.Exists(pc.Trash));
        var first = shelf.HelperId!.Value;
        shelf.List();
        Assert.Equal(first, shelf.HelperId);
        Process.GetProcessById(first).Kill();
        Assert.True(Gone(first));
        shelf.List();
        Assert.NotEqual(first, shelf.HelperId);

        AccountException Fails(Action what) => Assert.Throws<AccountException>(what);
        Fails(() => shelf.Write(new(Lecture("die")), null));
        Assert.Equal("die", File.ReadAllText(Path.Combine(pc.Paths.Support, "writes")).Trim());
        Assert.Null(shelf.Read(Lecture("none")));
        var talks = shelf.HelperId!.Value;
        Fails(() => shelf.Read(Lecture("junk")));
        Assert.True(Gone(talks));
        Assert.Null(shelf.Read(Lecture("none")));
        Assert.Equal((AccountProblem.Busy, 30), (Fails(() => shelf.Read(Lecture("busy"))) is var busy ? (busy.Problem, busy.Wait) : default));
        Assert.Equal(AccountProblem.Damaged, Fails(() => shelf.Read(Lecture("damaged"))).Problem);
        Assert.Equal(AccountProblem.Newer, Fails(() => shelf.Read(Lecture("newer"))).Problem);
        Assert.Contains("not allowed", Fails(() => shelf.Read(Lecture("locked"))).Why);

        shelf.Limit = TimeSpan.FromSeconds(1);
        var slow = shelf.HelperId!.Value;
        Assert.Contains("too long", Fails(() => shelf.Read(Lecture("slow"))).Why);
        Assert.True(Gone(slow));
        shelf.Limit = TimeSpan.FromMinutes(1);
        var big = shelf.Read(Lecture("big"))!;
        Assert.Equal(15_000_000, big.Text!.Length);
        Assert.True(shelf.Write(big, big));

        shelf.RestsAfter = TimeSpan.FromSeconds(0.2);
        shelf.List();
        for (var i = 0; i < 50 && shelf.HelperId is not null; i++) Thread.Sleep(100);
        Assert.Null(shelf.HelperId);   // it ends when nothing is asked of it
    }

    [Fact]
    public async Task ATranscriptionAtWorkIsNotDisturbed()
    {
        if (!WorldPc.HasPython) return;
        using var pc = new WorldPc(null);
        using var shelf = pc.NewShelf(null, null);
        var id = pc.Lecture("Calculus", "2026-10-05 Limits", "before");
        shelf.List();
        var was = shelf.Read(Lecture(id))!;
        var text = JsonNode.Parse(was.Text!)!;
        text["turns"]![0]!["text"] = "after";
        var next = was.With(text: Encoding.UTF8.GetBytes(text.ToJsonString()));

        // A pass of the engine holds its lock. Then nothing is written, and a pass that begins during a write waits for it.
        var python = shelf.Command().Program;
        async Task<string> Engine(string code, Func<StreamReader, Task> meanwhile)
        {
            var start = new ProcessStartInfo(python) { RedirectStandardOutput = true, RedirectStandardInput = true, RedirectStandardError = true, ArgumentList = { "-c", $"import sys\nsys.path.insert(0, r'{pc.Paths.Engine}')\nimport osdep, transcribe_meetings as tm\n{code}" } };
            foreach (var (name, value) in shelf.Environment) start.Environment[name] = value;
            (start.Environment["MEETINGS_DIR"], start.Environment["LECTERN_SUPPORT"], start.Environment["PYTHONUTF8"]) = (pc.Paths.Meetings, pc.Paths.Support, "1");
            using var engine = Process.Start(start)!;
            var log = engine.StandardError.ReadToEndAsync();
            await meanwhile(engine.StandardOutput);
            engine.StandardInput.Close();
            var said = await engine.StandardOutput.ReadToEndAsync();
            await engine.WaitForExitAsync();
            Assert.True(engine.ExitCode == 0, await log);
            return said;
        }
        await Engine("tm.LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)\nf = open(tm.LOCK_PATH, 'a'); osdep.lock(f); print('held', flush=True); sys.stdin.read()", async said =>
        {
            Assert.Equal("held", await said.ReadLineAsync());
            Assert.False(shelf.Write(next, was));
            Assert.Equal("before", pc.Read("Calculus/2026-10-05 Limits"));
        });
        Assert.True(shelf.Write(next, was));
        Assert.Equal("after", pc.Read("Calculus/2026-10-05 Limits"));

        var waited = await Engine("""
            import threading, time
            held = open(tm.LOCK_PATH, 'a'); osdep.lock_shared(held)
            other = open(tm.LOCK_PATH, 'a'); osdep.lock_shared(other)   # two can share it
            threading.Timer(0.5, lambda: (held.close(), other.close())).start()
            began = time.monotonic()
            print('took', tm.take_lock(open(tm.LOCK_PATH, 'a')), time.monotonic() - began > 0.3)
            alone = open(tm.LOCK_PATH, 'a')
            print('shared', osdep.only_shared(alone))
            """, _ => Task.CompletedTask);
        Assert.Contains("took True True", waited);
        Assert.Contains("shared True", waited);   // the one that took it was closed by then
    }

    [Fact]
    public void LongNamesAreShortenedHereAndNowhereElseAndCanBeDeleted()
    {
        if (!WorldPc.HasPython) return;
        using var pc = new WorldPc(null);
        using var shelf = pc.NewShelf(null, null);
        var id = pc.Lecture("Calculus", "2026-10-05 Limits", "words");
        shelf.List();
        var was = shelf.Read(Lecture(id))!;
        string name = "2026-10-05 " + new string('a', 220), other = name + "b";
        AccountItem Called(string n, string key) => was.With(new Dictionary<string, string>(was.Fields) { ["name"] = AccountKey.Quoted(n), ["class"] = AccountKey.Quoted("A class with quite a long name: the second part") }, item: Lecture(key));
        Assert.True(shelf.Write(Called(name, "one"), null));
        Assert.True(shelf.Write(Called(other, "two"), null));
        foreach (var (n, key) in new[] { (name, "one"), (other, "two") })
        {
            Assert.True(shelf.List().ContainsKey(Lecture(key)));
            Assert.True(AccountItem.Alike(Called(n, key), shelf.Read(Lecture(key))));
        }
        Assert.All(pc.Lectures(), l => Assert.True(!OperatingSystem.IsWindows() || pc.At($"Transcripts/{l}.json").Length < 260));
        Assert.True(shelf.Trash(Lecture("one"), Called(name, "one")));
        Assert.True(shelf.DeleteEverywhere(Lecture("two")));
        Assert.Equal([Lecture("two")], shelf.Deletions());
        Assert.Single(pc.Lectures());
        Assert.Equal(2, Directory.GetDirectories(pc.Trash).Length);
        Assert.False(Directory.Exists(pc.At("Replaced/Deleted")) && Directory.EnumerateFileSystemEntries(pc.At("Replaced/Deleted")).Any());
        shelf.Forget(Lecture("two"));
        Assert.Empty(shelf.Deletions());
    }
}
