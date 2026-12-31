using System.Text;
using Lectern.Core;
using Xunit;

public sealed class CoursesTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    readonly FakeCanvas _canvas = new();
    readonly Bin _bin = new();
    readonly Courses _courses;

    public CoursesTests() => _courses = New();
    Courses New() => new(_folder.Paths, new Backwards(), new PlainFiles(), _bin);

    public void Dispose()
    {
        _courses.Dispose();
        _canvas.Dispose();
        _folder.Dispose();
    }

    sealed class Backwards : ISecretKeeper
    {
        public byte[] Protect(byte[] plain) => [.. Enumerable.Reverse(plain)];
        public byte[] Unprotect(byte[] kept) => [.. Enumerable.Reverse(kept)];
    }

    sealed class PlainFiles : IDocumentReader
    {
        public Task<IReadOnlyDictionary<string, string>> ReadAsync(IReadOnlyList<string> files, Action<int>? at, CancellationToken stop) =>
            Task.FromResult<IReadOnlyDictionary<string, string>>(files.ToDictionary(f => f, File.ReadAllText));
    }

    sealed class Bin : IRecycleBin
    {
        public List<string> Gone { get; } = [];
        public bool Full { get; set; }
        public void Recycle(IReadOnlyList<string> files)
        {
            if (Full) throw new IOException("no bin");
            foreach (var file in files) { Gone.Add(Path.GetFileName(file)); File.Delete(file); }
        }
    }

    string Support(string name) => File.ReadAllText(Path.Combine(_folder.Paths.Support, name));
    string List(string cls) => File.ReadAllText(Path.Combine(_folder.Paths.Vocab, cls + ".txt"));
    string Saved(string relative) => Path.Combine(_folder.Paths.Meetings, "Canvas", relative);
    IEnumerable<string> Classes => _courses.Status.Account!.Courses.Select(c => c.ClassName);

    [Fact]
    public async Task ATokenListsTheActiveClassesAndIsKeptApart()
    {
        Assert.True(await _courses.ConnectAsync(_canvas.Address + "/courses/5", " Bearer test-token\n"), _courses.Status.Note);
        Assert.Equal("Ada Lovelace", _courses.Status.Account!.User);
        Assert.Equal(["CHEM100", "PHYS110"], Classes);
        Assert.Equal("Connected. 2 classes.", _courses.Status.Note);
        Assert.Equal(0, _courses.SavedFiles());
        // As the Mac reads it.
        Assert.Contains("\"className\": \"PHYS110\"", Support("canvas.json"));
        Assert.Contains($"\"url\": \"{_canvas.Address}\"", Support("canvas.json"));
        Assert.Contains("\"ignored\": []", Support("canvas.json"));
        Assert.DoesNotContain("test-token", Support("canvas.json") + Support("canvas-token.json"));
        using var again = New();
        Assert.NotNull(again.Status.Account);
        Assert.True(await again.CheckAsync());
    }

    [Fact]
    public async Task AWrongTokenOrAddressKeepsNothing()
    {
        Assert.False(await _courses.ConnectAsync(_canvas.Address, "wrong"));
        Assert.Equal("Invalid access token.", _courses.Status.Note);
        Assert.False(await _courses.ConnectAsync("http://canvas.school.edu", "test-token"));
        Assert.Contains("https://", _courses.Status.Note);
        Assert.False(await _courses.ConnectAsync(_canvas.Address, "two words"));
        Assert.False(await _courses.CheckAsync());
        Assert.Equal("Connect Canvas first.", _courses.Status.Note);
        Assert.False(Directory.Exists(_folder.Paths.Support) && Directory.EnumerateFiles(_folder.Paths.Support).Any());
    }

    [Fact]
    public async Task EachClassGetsTheWordsOnlyItsDocumentsUse()
    {
        await _courses.ConnectAsync(_canvas.Address, "test-token");
        _folder.List("PHYS110", "@match: PHYS110\n");   // as the first recording writes it
        Assert.True(await _courses.MakeListsAsync(), _courses.Status.Note);
        var (physics, chemistry) = (List("PHYS110"), List("CHEM100"));
        Assert.StartsWith("@match: PHYS110, Classical Mechanics\n@about: Classical Mechanics\n# from: syllabus\n", physics);
        Assert.Contains("\nmoment of inertia\n", physics);
        Assert.Contains("\nstoichiometry\n", chemistry);
        Assert.Contains("\nmolar mass\n", chemistry);
        Assert.DoesNotContain("free body diagram", physics + chemistry);
        Assert.True(File.Exists(Saved("PHYS110/syllabus.html")) && File.Exists(Saved("PHYS110/Resources/week-1.txt")) && File.Exists(Saved("CHEM100/Resources/week-1.html")));
        // The second file of that name, which wanted to go up two folders.
        Assert.True(File.Exists(Saved("PHYS110/Resources/week-1-2.txt")));
        Assert.False(File.Exists(Saved("PHYS110/Resources/lecture.mp4")));
        // Only the school gets the token, not the server its files lie on.
        Assert.All(_canvas.Asked, a => Assert.Equal("Bearer test-token", a.Token));
        Assert.NotEmpty(_canvas.Store!.Asked);
        Assert.All(_canvas.Store.Asked, a => Assert.Null(a.Token));

        Assert.True(await _courses.MakeListsAsync());
        Assert.Contains("PHYS110: already had these words.", _courses.Status.Note);
        Assert.Equal(physics, List("PHYS110"));
    }

    [Fact]
    public async Task ALostConnectionChangesNoList()
    {
        await _courses.ConnectAsync(_canvas.Address, "test-token");
        _canvas.Dispose();
        Assert.False(await _courses.MakeListsAsync());
        Assert.Contains("could not be reached", _courses.Status.Note);
        Assert.False(Directory.Exists(_folder.Paths.Vocab));
        Assert.NotNull(_courses.Status.Account);
    }

    [Fact]
    public async Task ARemovedCourseDoesNotComeBack()
    {
        await _courses.ConnectAsync(_canvas.Address, "test-token");
        await _courses.MakeListsAsync();
        _bin.Full = true;
        Assert.False(await _courses.RemoveAsync(101));
        Assert.Equal(["CHEM100", "PHYS110"], Classes);
        _bin.Full = false;
        Assert.True(await _courses.RemoveAsync(101), _courses.Status.Note);
        Assert.Contains("PHYS110.txt", _bin.Gone);
        Assert.False(Directory.Exists(Saved("PHYS110")));
        await _courses.CheckAsync();
        Assert.Equal(["CHEM100"], Classes);
        await _courses.ConnectAsync(_canvas.Address, "test-token");
        Assert.Equal(["CHEM100"], Classes);
        _courses.Disconnect();
        Assert.Null(_courses.Status.Account);
        Assert.Empty(Directory.EnumerateFiles(_folder.Paths.Support));
        Assert.True(File.Exists(Path.Combine(_folder.Paths.Vocab, "CHEM100.txt")));
    }

    [Fact]
    public async Task AKnownCourseKeepsItsClass()
    {
        await _courses.ConnectAsync(_canvas.Address, "test-token");
        var file = Path.Combine(_folder.Paths.Support, "canvas.json");
        File.WriteAllText(file, File.ReadAllText(file).Replace("\"className\": \"CHEM100\"", "\"className\": \"General Chemistry\""));
        await _courses.CheckAsync();
        Assert.Equal(["General Chemistry", "PHYS110"], Classes);
    }

    [Fact]
    public async Task RefreshReadsTheCourseFilesAndKeepsWhatIsThere()
    {
        const string before = "@match: Calc\nepsilon-delta\nsqueeze theorem: squeeze thm";
        var sources = Path.GetDirectoryName(_folder.File("Course/week 1.md", "# Taylor polynomials\n- related rates\nsee https://example.com\nTheorem 3: Rolle\n"))!;
        _folder.List("Calculus", $"{before}\n@sources: {sources}\n");
        _folder.List("Physics", "related rates\n");
        _folder.File("Canvas/Calculus/notes.html", "<h1>Riemann&nbsp;sums</h1><script>alert(1)</script>");
        Assert.Equal("On this PC: 1 course file and 1 document from Canvas.", _courses.AboutDocuments("Calculus"));
        Assert.Equal("Calculus: 2 new words.", await _courses.RefreshAsync("Calculus"));
        Assert.Equal($"{before}\n@sources: {sources}\n# from: syllabus\nTaylor polynomials\n# from: Canvas documents\nRiemann sums\n", List("Calculus"));
        Assert.Contains("no documents", (await Assert.ThrowsAsync<CanvasException>(() => _courses.RefreshAsync("Physics"))).Message);
    }

    [Fact]
    public async Task SeveralClassesStartFromTheirCourseFiles()
    {
        var files = Path.GetDirectoryName(_folder.File("Course/syllabus.txt", "Lagrange multipliers\nWeek 1\n"))!;
        _folder.List("Taken", "word\n");
        _folder.List("Bare", "@match: Bare\n");
        var notes = await _courses.StartListsAsync([new("Calculus", "Calc, MATH101", files), new("Taken", "", ""), new("taken", "Other", ""), new("Bare", "BIO1", ""), new("a/b", "", "")]);
        Assert.Equal(["Calculus: 1 word.", "Taken: already has a word list, left as it is.", "Bare: added.", "a/b: no file can have this name."], notes.Where((_, i) => i != 2).Select(n => n.Note));
        Assert.Equal([true, true, false, true, false], notes.Select(n => n.Saved));
        Assert.Contains("other names and course files were not added", notes[2].Note);
        Assert.EndsWith($"\n@match: Calc, MATH101\n@sources: {files}\n\n# from: syllabus\nLagrange multipliers\n", List("Calculus"));
        Assert.Contains("@match: Bare, BIO1\n", List("Bare"));
        Assert.Equal("word\n", List("Taken"));
        var other = Path.Combine(_folder.Paths.Support, "elsewhere");
        await _courses.StartListsAsync([new("Physics", "", "")], other);
        Assert.True(File.Exists(Path.Combine(other, "Vocab", "Physics.txt")));
    }

    [Fact]
    public async Task AClassWhoseListCannotBeWrittenIsNotSaved()
    {
        Directory.CreateDirectory(_folder.Paths.Meetings);
        File.WriteAllText(_folder.Paths.Vocab, "a file where the folder should be");
        var notes = await _courses.StartListsAsync([new("Calculus", "Calc", ""), new("Physics", "", "")]);
        Assert.All(notes, n => Assert.False(n.Saved));
        Assert.StartsWith("Calculus: the word list could not be written", notes[0].Note);
        Assert.StartsWith("Physics: ", notes[1].Note);
    }

    void School(string text) => _canvas.Store!.Answer("/kept/1", text);

    [Fact]
    public async Task AFileTheStudentChangedSurvives()
    {
        await _courses.ConnectAsync(_canvas.Address, "test-token");
        await _courses.MakeListsAsync();
        var (mine, syllabus, other) = (Saved("PHYS110/Resources/week-1.txt"), Saved("PHYS110/syllabus.html"), Saved("PHYS110/Resources/week-1-2.txt"));
        File.WriteAllText(mine, "Coriolis acceleration\n");
        File.WriteAllText(syllabus, "<li>my own remarks</li>");
        School("Lagrangian mechanics\n");
        for (var again = 0; again < 2; again++) Assert.True(await _courses.MakeListsAsync(), _courses.Status.Note);
        await _courses.RefreshAsync("PHYS110");
        Assert.Equal("Coriolis acceleration\n", File.ReadAllText(mine));
        Assert.Equal("<li>my own remarks</li>", File.ReadAllText(syllabus));
        Assert.Contains("\nCoriolis acceleration\n", List("PHYS110"));   // read as it is
        // One that nobody changed follows the school, and needs no bin.
        Assert.Equal("Lagrangian mechanics\n", File.ReadAllText(other));
        Assert.Empty(_bin.Gone);
        Assert.Equal(5, _courses.SavedFiles());   // Lectern's own record is no document
    }

    [Fact]
    public async Task AFileLecternDidNotSaveGoesToTheRecycleBinFirst()
    {
        await _courses.ConnectAsync(_canvas.Address, "test-token");
        var file = _folder.File("Canvas/PHYS110/Resources/week-1.txt", "from a Mac, or mine");
        _bin.Full = true;
        Assert.True(await _courses.MakeListsAsync(), _courses.Status.Note);
        Assert.Equal("from a Mac, or mine", File.ReadAllText(file));
        _bin.Full = false;
        School("Lagrangian mechanics\n");
        Assert.True(await _courses.MakeListsAsync(), _courses.Status.Note);
        Assert.Equal(["week-1.txt"], _bin.Gone);
        Assert.Equal("Lagrangian mechanics\n", File.ReadAllText(file));
    }

    [Fact]
    public void ACourseCodeIsReadTheWayATimetableNamesIt()
    {
        // The list and what comes of it are those of the Mac's self-test (canvas.swift, selftest.sh).
        string[] written = ["MATH 101", "MATH101-01", "Math-101", "F26 MATH-101-01", "FA26 MATH 101", "Fall 2026 MATH 101", "MATH.1300.201", "CS 61A", "MAT186H1 F LEC0101", "FS2026-CS-1570-101",
            "COMPSCI 1026A 001 FW26", "MATH 1ZA3 C01", "MATH_V 100 2026W1", "LEC 001", "Calculus I", "Grade 11 Physics", "Class of 2030",
            "MATH 1A", "Math 1A-LEC-001", "CHEM 1AL DIS 101", "PHYS 2 Fall 2026", "18.06", "FA26 6.S081", "21M.301 (Spring 2026)", "F26-15-112-A", "Algebra 2", "SPANISH 3", "Section 1B", "Week 3.10 notes",
            "12.24.2026", "2.105.1 Lab"];
        Assert.Equal("MATH101 MATH101 MATH101 MATH101 MATH101 MATH101 MATH1300 CS61A MAT186 CS1570 COMPSCI1026A MATH1ZA3 MATH100 - - - - MATH1A MATH1A CHEM1AL PHYS2 18.06 6.S081 21M.301 15-112 - - - - - -",
            string.Join(" ", written.Select(w => CanvasNames.CourseCode(w) is { Length: > 0 } code ? code : "-")));
    }

    [Theory]
    [InlineData("q.school.edu", "https://q.school.edu")]
    [InlineData(" https://me:pw@canvas.school.edu:8443/login?x=1#y ", "https://canvas.school.edu:8443")]
    [InlineData("http://localhost:80/x", "http://localhost")]
    [InlineData("http://canvas.school.edu", null)]
    [InlineData("ftp://canvas.school.edu", null)]
    [InlineData("", null)]
    public void OnlyHttpsIsAnAddress(string typed, string? origin) =>
        Assert.Equal(origin, CanvasNames.Origin(typed) is { } uri ? CanvasNames.Written(uri) : null);

    [Fact]
    public void NamesFromCanvasCanBeFiles()
    {
        Assert.Equal("Intro Physics", CanvasNames.ClassName("", "Intro: Physics?", 1, new HashSet<string>()));
        Assert.Equal("Physics 7", CanvasNames.ClassName("", "Physics", 7, new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "PHYSICS" }));
        Assert.Equal("Course 3", CanvasNames.ClassName("", "???", 3, new HashSet<string>()));
        Assert.True(WordLists.IsSafe(CanvasNames.ClassName("", new string('x', 400), 3, new HashSet<string>())));
        Assert.Equal("passwd.txt", CanvasNames.StoredName("../../etc/passwd", "txt"));
        Assert.Equal("Week 1. Sets.pdf", CanvasNames.StoredName("Week 1. Sets", "pdf"));
        Assert.Equal("_nul.txt", CanvasNames.StoredName("nul.txt", "txt"));
        Assert.True(CanvasNames.StoredName(new string('a', 300) + ".pdf", "pdf").Length <= 104);
    }

    [Fact]
    public void WordsOfADocument()
    {
        var text = "# Applications of derivatives\n- related rates\n• Week 1\nMATH101\nlimit\nJourawski\nwell-posed\nThis is a sentence that goes on for longer than a heading would. And on.\nrelated rates\nIs this one?\n@noclass\n";
        Assert.Equal(["Applications of derivatives", "related rates", "Jourawski", "well-posed"], CourseTerms.In(text));
    }

    [Fact]
    public void ALineOnTheListKeepsItsSource()
    {
        Assert.Equal(TermSource.Canvas, ListText.SourceOf("# from: Canvas documents"));
        Assert.Equal(TermSource.Syllabus, ListText.SourceOf("  #from: Course files"));
        Assert.Null(ListText.SourceOf("# Names the models get wrong"));
        Assert.Null(ListText.SourceOf("from: syllabus"));
        Assert.Equal("aé", ListText.Decode([(byte)'a', 0xE9]));
    }
}
