namespace Lectern.App.Fakes;

public sealed partial class FakeRecorder
{
    private readonly List<string> slides = [];
    public IReadOnlyList<string> Slides => slides;
    public Task AddSlidesAsync(IReadOnlyList<string> decks)
    {
        slides.AddRange(decks.Select(d => System.IO.Path.GetFileName(d)));
        Changed?.Invoke(Status);
        return Task.CompletedTask;
    }
}
