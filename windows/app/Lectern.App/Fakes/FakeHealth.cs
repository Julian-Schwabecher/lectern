using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeServices
{
    public FakeHealth Health { get; } = new();
    partial void AddHealth(bool empty) => Services = Services with { Health = Health };
}

public sealed class FakeHealth : IHealth
{
    private IReadOnlyList<string> problems = [];
    public IReadOnlyList<string> Problems { get => problems; set { problems = value; Changed?.Invoke(); } }
    public event Action? Changed;
}

public sealed partial class FakeEngine
{
    public DateTime? AccurateRan { get; set; }
}
