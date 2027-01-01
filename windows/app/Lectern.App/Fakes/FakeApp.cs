using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeServices
{
    public FakeUpdates Updates { get; } = new();

    partial void AddApp(bool empty)
    {
        ReportFacts.Pretend = new("0.1.0", "Windows 11 25H2 (26200.1)", "Made-up chip, 16 GB");
        Services = Services with { Updates = Updates, FolderMoves = FolderMoves };
    }
}

public sealed partial class FakeServices
{
    public FakeFolderMoves FolderMoves { get; } = new();
}

public sealed class FakeFolderMoves : IFolderMoves
{
    public string? Problem { get; private set; }
    public event Action? Changed;
    public void Say(string? problem) { Problem = problem; Changed?.Invoke(); }
}

public sealed partial class FakeRecorder
{
    public double? InputVolume { get; set; } = 0.72;
    public void SetInputVolume(double volume) => InputVolume = volume;
}

public sealed class FakeUpdates : IUpdates
{
    private UpdateStatus status = new(UpdatePhase.Idle, LastCheck: new(2026, 10, 14, 9, 5, 0, TimeZoneInfo.Local.GetUtcOffset(new DateTime(2026, 10, 14))));
    public UpdateStatus Status { get => status; set { status = value; Changed?.Invoke(); } }
    public event Action? Changed;
    public List<string> Done { get; } = [];
    public Task CheckAsync() { Done.Add("check"); return Task.CompletedTask; }
    public Task InstallAsync() { Done.Add("install"); return Task.CompletedTask; }
    public Func<bool, string?>? Window { get; set; }
    public Func<bool>? Leave { get; set; }
}
