// Stand-in until the Core domain's Program.cs, which owns the switches and the wiring, is merged over it.
// What it needs from here: LecternApp.Run and UiTest.Run.
using Lectern.App.Fakes;
using Lectern.App.Testing;

namespace Lectern.App;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        var at = Array.IndexOf(args, "--uitest");
        if (at >= 0) return UiTest.Run(at + 1 < args.Length ? args[at + 1] : "uitest");
        var fakes = new FakeServices();
        return LecternApp.Run(fakes.Services, fakes, hidden: args.Contains("--hidden"));
    }
}
