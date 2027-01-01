// How often the account's engine reads what is on this PC. Each reading of a real lecture takes the helper about 50 ms, so with a thousand of
// them it counts whether a pass reads what it can't send.
using Lectern.Core;
using Xunit;
using static Lectern.Tests.Made;

namespace Lectern.Tests;

public sealed class AccountSyncReadsTests : AccountWorlds
{
    (World, Pc) With(int lectures, int piece = 10)
    {
        var w = NewWorld("a");
        var a = w.Pcs[0];
        for (var i = 0; i < lectures; i++) a.Shelf.Set(Lecture($"l{i:00}"));
        a.Piece = piece;
        a.Restart();
        return (w, a);
    }

    static async Task<(AccountEngine.Outcome Outcome, int Reads)> Pass(Pc a)
    {
        var before = a.Shelf.Reads;
        var outcome = await a.Sync();
        return (outcome!, a.Shelf.Reads - before);
    }

    [Fact]
    public async Task AFirstUploadReadsEachLectureOnceAndOneMoreForEachPiece()
    {
        var (w, a) = With(35);
        var (asked, reads) = await Pass(a);
        Assert.Equal((AccountPhase.AsksToUpload, 35, 35), (asked.Status.Phase, asked.Status.Count, asked.Status.Waiting));
        Assert.Equal(1, reads);
        a.Engine.AgreeToUpload();
        foreach (var (left, wait, most) in new (int, double?, int)[] { (25, 1, 11), (15, 1, 11), (5, 1, 11), (0, null, 5) })
        {
            var (o, n) = await Pass(a);
            Assert.Equal((AccountPhase.Working, left, wait), (o.Status.Phase, o.Status.Waiting, o.Wait));
            Assert.Equal(most, n);
        }
        Assert.Equal(35, w.Server.Count("put"));
        Assert.Equal("", w.Differs());
        Assert.Equal(0, (await Pass(a)).Reads);
    }

    // What the account knows is still compared: only its content tells whether there is anything to send.
    [Fact]
    public async Task ChangedLecturesBeyondThePieceAreStillCompared()
    {
        var (w, a) = With(25, piece: 100);
        await a.Join();
        a.Piece = 10;
        a.Restart();
        for (var i = 0; i < 25; i++) a.Write($"l{i:00}", i < 12 ? "changed" : "words");   // the last thirteen only look changed
        var (o, reads) = await Pass(a);
        Assert.Equal((2, (double?)1, 25), (o.Status.Waiting, o.Wait, reads));
        (o, reads) = await Pass(a);
        Assert.Equal((0, null, 2), (o.Status.Waiting, o.Wait, reads));
        Assert.Equal(37, w.Server.Count("put"));
        Assert.Equal("", w.Differs());
    }

    [Fact]
    public async Task AFullAccountDoesNotReadEverythingInEachPass()
    {
        var (w, a) = With(30, piece: 100);
        await a.Sync();
        a.Engine.AgreeToUpload();
        w.Server.Allowed = 1000;
        var (o, _) = await Pass(a);
        var up = w.OnServer().Count;
        Assert.InRange(up, 1, 29);
        Assert.Equal((AccountPhase.Trouble, AccountEngine.Sentence(AccountProblem.Full), 30 - up), (o.Status.Phase, o.Status.Why, o.Status.Waiting));
        var (again, reads) = await Pass(a);
        Assert.Equal((o.Status.Phase, o.Status.Why, o.Status.Waiting), (again.Status.Phase, again.Status.Why, again.Status.Waiting));
        Assert.InRange(reads, 0, 2);   // the one that was refused, and the next
        w.Server.Allowed = 1 << 30;
        a.Now += TimeSpan.FromHours(1);
        await a.Sync();
        Assert.Equal(30, w.OnServer().Count);
        Assert.Equal("", w.Differs());
    }

    [Fact]
    public async Task OneThatCannotBeReadIsSaidWhenItsTurnComesAndHoldsUpNothing()
    {
        var (w, a) = With(25);
        a.Shelf.Broken = [Ref("l00"), Ref("l20")];
        var (o, _) = await Pass(a);
        Assert.Equal(AccountPhase.AsksToUpload, o.Status.Phase);
        a.Engine.AgreeToUpload();
        for (var i = 0; i < 3; i++) (o, _) = await Pass(a);
        Assert.Equal((AccountPhase.Trouble, 2, 23), (o.Status.Phase, o.Status.Waiting, w.OnServer().Count));
        a.Shelf.Broken = [];
        await a.Sync();
        Assert.Equal("", w.Differs());
    }

    // With nothing that could be read there is nothing to ask about, as before.
    [Fact]
    public async Task ThingsThatCannotBeReadAreNoReasonToAsk()
    {
        var (_, a) = With(3);
        a.Shelf.Broken = [Ref("l00"), Ref("l01"), Ref("l02")];
        var (o, _) = await Pass(a);
        Assert.Equal((AccountPhase.Trouble, 0), (o.Status.Phase, o.Status.Count));
    }
}
