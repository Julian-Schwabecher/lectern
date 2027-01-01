using System.Diagnostics;
using Lectern.Core;
using Xunit;

/// <summary>The real reader: EngineDocuments with read_documents.py and the engine's modules beside it, as they are installed.</summary>
public sealed class EngineDocumentsTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    static readonly string Root = Path.GetFullPath(Path.Combine(ScheduleTestFolder.TestData, "..", ".."));

    public EngineDocumentsTests()
    {
        Directory.CreateDirectory(_folder.Paths.Engine);
        foreach (var file in Directory.EnumerateFiles(Path.Combine(Root, "engine"), "*.py").Append(Path.Combine(Root, "windows", "engine", "read_documents.py")))
            File.Copy(file, Path.Combine(_folder.Paths.Engine, Path.GetFileName(file)));
    }

    public void Dispose() => _folder.Dispose();

    /// <summary>GitHub's machines and ours have one. Without it these tests must fail, not pass unseen.</summary>
    static string Python()
    {
        using var ask = Process.Start(new ProcessStartInfo(OperatingSystem.IsWindows() ? "python" : "python3") { ArgumentList = { "-c", "import sys; print(sys.executable)" }, RedirectStandardOutput = true })!;
        return ask.StandardOutput.ReadToEnd().Trim();
    }

    sealed class NoSecrets : ISecretKeeper { public byte[] Protect(byte[] plain) => plain; public byte[] Unprotect(byte[] kept) => kept; }
    sealed class NoBin : IRecycleBin { public void Recycle(IReadOnlyList<string> files) => throw new IOException(); }

    EngineDocuments Reader => new(_folder.Paths, null, Python());

    [Fact]
    public async Task HalfALetterInADocumentStopsNoWordList()
    {
        // What pypdf makes of some formulas: 0xD835, the first half of a mathematical letter. The Python of these machines
        // has no pypdf, so its answer stands here; windows/engine/test.py has a PDF that makes the real one say it.
        File.WriteAllText(Path.Combine(_folder.Paths.Engine, "pypdf.py"), "class PdfReader:\n    def __init__(self, path): self.pages = [None]\n");
        File.WriteAllText(Path.Combine(_folder.Paths.Engine, "slides.py"), "def pdf_pages(path): return ['Hamiltonian \\ud835 operator']\n");
        var half = _folder.File("Course/a formula.pdf", "%PDF");
        _folder.File("Course/b.txt", "Lagrange multipliers\n");
        _folder.List("Mechanics", $"@sources: {Path.GetDirectoryName(half)}\n");
        var texts = await Reader.ReadAsync([half], null, default);
        Assert.Contains("Hamiltonian", texts[half]);
        Assert.Contains('\uFFFD', texts[half]);
        using var courses = new Courses(_folder.Paths, new NoSecrets(), Reader, new NoBin());
        await courses.RefreshAsync("Mechanics");
        Assert.Contains("Lagrange multipliers\n", File.ReadAllText(Path.Combine(_folder.Paths.Vocab, "Mechanics.txt")));
    }

    [Fact]
    public async Task ABadLineCostsOneFile()
    {
        File.WriteAllText(Path.Combine(_folder.Paths.Engine, "read_documents.py"), """
            import sys
            sys.stdin.read()   # as the real one does: without it, writing to it can fail once it has ended
            print('{"path": "a", "text": "half \\ud835 a letter"}')
            print('no JSON')
            print('{"path": "b", "text": 5}')
            print('{"path": "c", "text": "good"}')
            """);
        var done = 0;
        var texts = await Reader.ReadAsync(["a", "x", "b", "c"], n => done = n, default);
        Assert.Equal("good", Assert.Single(texts).Value);
        Assert.Equal(4, done);
    }
}
