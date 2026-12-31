// The cases of the Mac's test bed (app/testbed/suites/corrections.py), with a dictionary of made-up size.
using System.Text;
using Lectern.Core;
using Xunit;

public sealed class WordOffersTests : IDisposable
{
    sealed class Words(string english, string german = "") : ISpelling
    {
        // As the dictionaries of Windows: a name is known with its capital only.
        readonly HashSet<string> _english = [.. english.Split(' ', StringSplitOptions.RemoveEmptyEntries)];
        readonly HashSet<string> _german = [.. german.Split(' ')];
        public bool? Knows(string word, string language) => language switch
        {
            "en" => _english.Count > 0 ? _english.Contains(word) : null,
            "de" => _german.Contains(word),
            _ => null,
        };
        public IReadOnlyList<string> Languages => ["en", "de"];
    }

    static readonly ISpelling Spelling = new Words(
        "the fury a series for year your rule take some here argument tool man it is feet French woman women English wasn't " +
        "squeeze theorem their turn there ten down big matrix so we do this now and then that first apply his to beams um uh ask about");

    readonly ScheduleTestFolder _folder = new();
    string Rhetoric => Path.Combine(_folder.Paths.Vocab, "Rhetoric.txt");

    public void Dispose() => _folder.Dispose();

    void Lists()
    {
        _folder.List("Rhetoric", "@match: ESC101\nsqueeze theorem: squeeze thm\nToulmin: tool man\n");
        _folder.List("Statics", "@match: CIV102\nJourawski\n");
    }

    IReadOnlyList<WordOffer> Offers(string old, string now) => WordOffers.For(old, now, "Rhetoric", _folder.Paths, Spelling);

    [Theory]
    [InlineData("the fury a series", "the Fourier series", "Fourier: fury a", "Fourier", "Every “fury a”")]
    [InlineData("the fury series", "the Fourier series", null, "Fourier", "ordinary word")]
    [InlineData("the for year series", "the Fourier series", "Fourier: for year", "Fourier", "Careful")]
    [InlineData("your offski's rule", "Jourawski's rule", "Jourawski: your offski", "Jourawski", "Every “your offski”")]
    [InlineData("take some epsolom here", "take some epsilon here", "epsilon: epsolom", "epsilon", "Every “epsolom”")]
    [InlineData("a Toolmin argument", "a Toulmin argument", "Toulmin: tool man, Toolmin", null, "Every “Toolmin”")]
    [InlineData("it is feet here", "it is Feit here", null, "Feit", "ordinary word")]
    [InlineData("it is French here", "it is Fréchet here", null, "Fréchet", "ordinary word")]
    [InlineData("it is women here", "it is Wyman here", null, "Wyman", "ordinary word")]
    [InlineData("it is English here", "it is Englert here", null, "Englert", "ordinary word")]
    [InlineData("it is wasn't here", "it is Wasserstein here", null, "Wasserstein", "ordinary word")]
    [InlineData("the squeeze thm", "the Squeeze theorem", null, null, "")]            // in the list already
    [InlineData("it is their turn", "it is there turn", null, null, "")]              // both are ordinary
    [InlineData("ten kilonewton down", "ten kilonewtons down", null, null, "")]       // the same word
    [InlineData("the fourier series", "the Fourier series", null, null, "")]          // only a capital
    [InlineData("the big matrix here", "the Jacobian matrix here", null, null, "")]   // another word, not a mishearing
    [InlineData("so we do this now and then that", "first take Jourawski and apply his rule to beams", null, null, "")]
    [InlineData("um the uh series is", "the series is", null, null, "")]
    [InlineData("ask Toulmin about it", "ask Toulmyn about it", null, "Toulmyn", "is a term in the word list")]
    public void AMisheardTermIsOfferedWithTheLineThatWouldBeWritten(string old, string now, string? both, string? term, string note)
    {
        Lists();
        var found = Offers(old, now);
        Assert.Equal(both is null && term is null ? 0 : 1, found.Count);
        Assert.Equal((both, term), (found.FirstOrDefault()?.Both, found.FirstOrDefault()?.TermOnly));
        Assert.Contains(note, found.FirstOrDefault()?.Note ?? "");
    }

    [Fact]
    public void TheNoteAndTheLineThatIsChanged()
    {
        Lists();
        Assert.Equal("Toulmin: tool man", Offers("a Toolmin argument", "a Toulmin argument")[0].Replaces);
        Assert.Contains("Another class", Offers("your offski's rule", "Jourawski's rule")[0].Note);
        Assert.Equal("“fury” is an ordinary word, so Lectern does not replace it in later Rhetoric lectures. By itself the word helps " +
            "Lectern recognise Rhetoric lectures, and some speech models listen for it.", Offers("the fury series", "the Fourier series")[0].Note);
    }

    static int Count(string heard, string term, ISpelling spelling) =>
        WordOffers.From($"it is {heard} here", $"it is {term} here", "A", "", "", new HashSet<string>(), spelling).Count;

    // Heard and term look alike, so only whether the term is ordinary decides.
    [Theory]
    [InlineData("horned", true)]      // an ending on a word that is known
    [InlineData("hornning", true)]    // and a doubled letter, as in "running"
    [InlineData("hornies", false)]
    [InlineData("horne", false)]
    public void WhatCountsAsOrdinary(string term, bool ordinary) =>
        Assert.Equal(ordinary ? 0 : 1, Count("thorn", term, new Words("it is here thorn horn")));

    [Theory]
    [InlineData("house", "haus")]        // German, with its capital
    [InlineData("podcost", "podcast")]
    public void AWordOfAnotherLanguageOrOfTodayIsOrdinary(string heard, string term) =>
        Assert.Equal(0, Count(heard, term, new Words("it is here house podcost", "Haus")));

    [Fact]
    public void WithoutAnEnglishDictionaryNothingIsOfferedForAWordThatLooksOrdinary() =>
        Assert.Equal(0, Count("fury a", "Fourier", new Words("")));

    [Fact]
    public void ChangesArePaired()
    {
        static string Show(string old, string now) => string.Join("; ",
            WordOffers.Changes(old, now).Select(c => $"{string.Join(' ', c.Heard)}>{string.Join(' ', c.Said)}"));
        Assert.Equal("fury a>Fourier", Show("The fury a series, [unclear] yes.", "the Fourier series yes"));
        Assert.Equal("a>x; >d", Show("a b c", "x b c d"));
        Assert.Equal("", Show("Fourier's “rule”", "fourier rule"));
    }

    [Fact]
    public void AClickWritesThatOneLineAndCanBeTakenBack()
    {
        const string text = "# mine\r\n@match: ESC101\r\n# from: syllabus\r\nToulmin: tool man\r\n civility";
        _folder.List("Rhetoric", "");

        string Press(string? replacing, string line, bool back = false)
        {
            File.WriteAllBytes(Rhetoric, Encoding.UTF8.GetBytes(text));
            var change = WordOffers.Add(_folder.Paths, "Rhetoric", line, replacing);
            if (back) Assert.True(WordOffers.TakeBack(change));
            return Encoding.UTF8.GetString(File.ReadAllBytes(Rhetoric));
        }

        Assert.Equal(text + "\r\n# from: hand-edited word list\r\nFourier: fury a\r\n", Press(null, "Fourier: fury a"));
        Assert.Equal(text + "\r\n# from: hand-edited word list\r\nFourier\r\n", Press(null, "Fourier"));
        Assert.Equal(text.Replace("tool man", "tool man, Toolmin"), Press("Toulmin: tool man", "Toulmin: tool man, Toolmin"));
        Assert.Equal(text, Press(null, "Fourier", back: true));
        var gone = Assert.Throws<InvalidOperationException>(() => WordOffers.Add(_folder.Paths, "Rhetoric", "x", "not there"));
        Assert.Equal("The line “not there” is not in the word list any more, so nothing was added.", gone.Message);
    }

    [Theory]
    [InlineData("utf-8", true)]
    [InlineData("utf-16", true)]
    [InlineData("windows-1252", false)]
    public void AListKeepsItsEncoding(string name, bool mark)
    {
        var encoding = name == "windows-1252" ? CodePagesEncodingProvider.Instance.GetEncoding(1252)! : Encoding.GetEncoding(name);
        byte[] Bytes(string s) => [.. mark ? encoding.GetPreamble() : [], .. encoding.GetBytes(s)];
        _folder.List("Rhetoric", "");
        File.WriteAllBytes(Rhetoric, Bytes("Fréchet\r\n"));
        var change = WordOffers.Add(_folder.Paths, "Rhetoric", "Poincaré", null);
        Assert.Equal(Bytes("Fréchet\r\nPoincaré\r\n"), File.ReadAllBytes(Rhetoric));
        File.AppendAllText(Rhetoric, "x");
        Assert.False(WordOffers.TakeBack(change));
    }

    [Fact]
    public void ANewListIsTakenAwayAgain()
    {
        var change = WordOffers.Add(_folder.Paths, "Rhetoric", "Fourier", null);
        Assert.Equal("Fourier\n", File.ReadAllText(Rhetoric));
        Assert.True(WordOffers.TakeBack(change));
        Assert.False(File.Exists(Rhetoric));
    }
}
