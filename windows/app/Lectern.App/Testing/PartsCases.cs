// The parts of the transcript reader, each on a page of its own: formulas, study notes, the timeline and the player.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Parts;

namespace Lectern.App;

public static partial class UiTest
{
    private static readonly UiCase[] PartsCases =
    [
        new("parts-formulas", FormulaPage),
        new("parts-notes", NotesPage),
        new("parts-timeline", TimelinePage),
        new("parts-player", PlayerPage),
    ];

    /// <summary>What the Mac app's tests expect (selftest.sh, testbed/suites/windows.py and tools.py).</summary>
    private static readonly (string Latex, string Shown)[] MacFormulas =
    [
        (@"\frac{1}{n(n+1)}", "1/(n(n + 1))"),
        (@"\frac{GM}{r(r+h)}", "GM/(r(r + h))"),
        (@"\frac{1}{f(x)}", "1/f(x)"),
        (@"\frac{1}{2}(x+1)", "1/2 (x + 1)"),
        (@"2\sqrt[3]{x}", "2 ³√x"),
        (@"\int_{(0,1]}\frac{1}{x}\,dx = \infty", "∫_((0,1]) 1/x dx = ∞"),
        (@"X_n \overset{d}{\to} X", "X_n →^d X"),
        (@"\underset{\theta}{\arg\max}\, L(\theta)", "arg max_θ L(θ)"),
        (@"a \stackrel{?}{=} b", "a =^? b"),
        (@"p \not\!\!\Longrightarrow q", "p ⇏ q"),
        (@"\text{10\% off}", "10% off"),
        (@"i += 1", "i += 1"),
        (@"f: A -> B", "f: A -> B"),
        (@"f(x) = \begin{cases} x & x > 0 \\ -x & x \le 0 \end{cases}", "f(x) = { x, x > 0; -x, x ≤ 0"),
        ("|x| = \\begin{cases} x & \\text{if } x \\ge 0 \\\\\n-x & \\text{otherwise} \\end{cases}", "|x| = { x if x ≥ 0; -x otherwise"),
        (@"x_a\not_b", "x_a_b"),
        (@"g\le f \le h", "g ≤ f ≤ h"),
        (@"\lim_{x\to0}\frac{\sin x}{x}=1", "lim_(x→0) (sin x)/x = 1"),
        (@"\int_0^1 x^2\,dx=\tfrac13", "∫₀¹ x² dx = 1/3"),
        (@"\vec F = m\vec{a}", "F⃗ = ma⃗"),
        (@"\frac{d}{dx}x^n=nx^{n-1}", "d/dx xⁿ = nxⁿ⁻¹"),
        (@"C_y=2A_y-3B_y", "C_y = 2A_y - 3B_y"),
        (@"\begin{pmatrix}1&2\\3&4\end{pmatrix}", "(1, 2; 3, 4)"),
        (@"x\in\mathbb{R},\ x\not\in A", "x ∈ ℝ, x ∉ A"),
        (@"30\sqrt{2}\approx42.4\text{ kN}", "30√2 ≈ 42.4 kN"),
        (@"e^{x\ln b}", "e^(x ln b)"),
        (@"\frac{1}{2\pi}\sqrt{k/m}", "1/(2π) √(k/m)"),
        (@"90^\circ", "90°"),
        (@"-3+x", "-3 + x"),
        (@"|\sin\theta|\le1", "|sin θ| ≤ 1"),
        (@"x^2", "x²"),
        (@"\frac{d}{dx}(3x^2)", "d/dx(3x²)"),
        (@"c \cdot f(x)", "c · f(x)"),
        (@"(a + b)^2", "(a + b)²"),
        (@"x^3 + 2x^2 - 5x + 1", "x³ + 2x² - 5x + 1"),
        (@"e^{-x}", "e^(-x)"),
        (@"2^{10}", "2¹⁰"),
        (@"\frac{1}{x^2}", "1/x²"),
        (@"\frac{f(a + h) - f(a)}{h}", "(f(a + h) - f(a))/h"),
        (@"\frac{\Delta x}{\Delta t}", "Δx/Δt"),
        (@"\lambda = \frac{h}{p}", "λ = h/p"),
        (@"x \geq 0", "x ≥ 0"),
        (@"\sqrt[3]{8}", "³√8"),
        (@"F = m a", "F = m a"),
        (@"\sum_{i = 1}^{n} i^2", "∑_(i=1)ⁿ i²"),
        (@"x = 2 \pm \sqrt{5}", "x = 2 ± √5"),
        (@"\frac{-b \pm \sqrt{b^2 - 4a c}}{2a}", "(-b ± √(b² - 4a c))/(2a)"),
        (@"A = \pi r^2", "A = πr²"),
        (@"\sqrt[n]{2}", "ⁿ√2"),
        (@"2f(x + \Delta x)", "2f(x + Δx)"),
    ];

    /// <summary>A page over the window, for a part that no page holds here.</summary>
    private static StackPanel Sheet(Stage s)
    {
        var column = new StackPanel { MaxWidth = 860, Margin = new(24, 16, 24, 24) };
        var back = new Border { Child = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false } };
        back.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        var root = (Grid)s.Window.Content;
        Grid.SetColumnSpan(back, Math.Max(1, root.ColumnDefinitions.Count));
        Grid.SetRowSpan(back, Math.Max(1, root.RowDefinitions.Count));
        root.Children.Add(back);
        return column;
    }

    private static Task FormulaPage(Stage s)
    {
        foreach (var (latex, shown) in MacFormulas) s.Check(Latex.Render(latex) == shown, $"{latex} reads “{shown}”, not “{Latex.Render(latex)}”");

        static string Cut(string latex) => string.Join("|", Latex.Pieces(latex).Select(p => p.Script switch { Latex.Script.Up => "^", Latex.Script.Down => "_", _ => "" } + p.Text));
        void Pieces(string latex, string want) => s.Check(Cut(latex) == want, $"the pieces of {latex} are “{want}”, not “{Cut(latex)}”");
        Pieces(@"\lim_{x\to0} x", "lim|_x→0| x");
        Pieces(@"C_y=2A_y", "C|_y| = 2A|_y");
        Pieces(@"e^{x\ln b}+1", "e|^x ln b| + 1");
        Pieces(@"\sum_{i=1}^{n} i^2", "∑|_i=1|ⁿ i²");
        Pieces(@"e^{x_i}", "e|^xi");
        Pieces(@"\vec{v}_{eq}", "v⃗|_eq");
        Pieces("x^2", "x²");

        static string Parts(string text) => string.Join("|", Latex.Stretches(text).Select(p => p.IsMath ? "$" + Latex.Render(p.Text) : p.Text));
        void Stretches(string text, string want) => s.Check(Parts(text) == want, $"the stretches of {text} are “{want}”, not “{Parts(text)}”");
        Stretches(@"the limit $\lim_{x \to 0}$ of $\frac{\sin(x)}{x}$", "the limit |$lim_(x→0)| of |$sin(x)/x");
        Stretches("costs $5, x^2", "costs $5, x^2");
        Stretches("It costs $\u0301 5, $x^2$ is “$y^3$”", "It costs $\u0301 5, |$x²| is “|$y³|”");
        s.Check(Latex.Render(new string('{', 5000) + "x").Length < 6000, "braces without end do no harm");
        s.Check(Latex.Render(@"\frac{1}" + string.Concat(Enumerable.Repeat(@"\left", 5000))).Length < 30000, "nor do commands");

        var column = Sheet(s);
        foreach (var latex in (string[])
        [
            @"\lim_{x\to0}\frac{\sin x}{x}=1", @"\int_0^1 x^2\,dx=\tfrac13", @"\sum_{i = 1}^{n} i^2 = \frac{n(n+1)(2n+1)}{6}", @"x = \frac{-b \pm \sqrt{b^2 - 4a c}}{2a}",
            @"e^{x\ln b}", @"C_y=2A_y-3B_y", @"\vec F = m\vec{a},\quad \hat n \cdot \bar v = 0", @"\begin{pmatrix}1&2\\3&4\end{pmatrix}\begin{bmatrix}x\\y\end{bmatrix}",
            @"f(x) = \begin{cases} x & x > 0 \\ -x & x \le 0 \end{cases}", @"x\in\mathbb{R},\ x\not\in A", @"X_n \overset{d}{\to} X", @"\oint_C \vec E \cdot d\vec l = -\frac{d\Phi_B}{dt}",
            @"v_{max} = \omega_0 A,\ T_{1/2} = \frac{\ln 2}{\lambda}", @"\int_{(0,1]}\frac{1}{x}\,dx = \infty",
        ])
        {
            var line = Ui.Text("", "Body");
            line.FontSize = 18;
            line.Margin = new(0, 0, 0, 12);
            foreach (var run in Markdown.Formula(latex, 18)) line.Inlines.Add(run);
            column.Children.Add(line);
        }
        return Task.CompletedTask;
    }

    private const string Notes = """
        # Notes: Calculus, 2026-10-14

        Written by Claude from `2026-10-14 14.10 Calculus.md` (speech recognition, so check anything surprising against the recording). Words marked (?) were probably misheard.

        # The squeeze theorem

        ## Summary

        - If two functions close in on the same limit, whatever is **between** them has that limit *too*.
        - Sine of $1/x$ has no limit at zero, but $x^2 \sin(1/x)$ does.
          - The bounds are $-x^2$ and $x^2$.
          - Both go to $0$.

        ## Logistics

        - **Problem set four** (Friday) · [44:31] “due on Friday at five”

        ### Steps

        1. Find two bounds $g(x) \le f(x) \le h(x)$ near the point.
        2. Show that $\lim_{x \to a} g(x) =
        \lim_{x \to a} h(x) = L$.
        3. Then `f` has the limit $L$ too.

        > The squeeze theorem says nothing when the bounds have different limits.
        >
        > Check both of them.

        ---

        | Function | Limit at 0 | Why |
        |---|---|---|
        | $\frac{\sin x}{x}$ | 1 | Compare the two triangles with the sector between them |
        | $|x| \sin(1/x)$ | 0 | Bounded by $-|x|$ and $|x|$ |

        A formula on its own:

        $$
        \int_0^1 x^2\,dx = \frac{1}{3}
        $$

        Kept as text: <b>bold?</b>, [a link](https://example.com), a * b and 2 ** 8.

        ## Anki cloze ideas

        - The limit of {{c1::$\sin x / x$}} at 0 is {{c2::1}}.
        """;

    private static async Task NotesPage(Stage s)
    {
        var page = Markdown.Build(Notes);
        Sheet(s).Children.Add(page);
        await Stage.Settle();
        var texts = UiTest.Tree(page).OfType<TextBlock>().ToList();
        string Said(TextBlock t) => new System.Windows.Documents.TextRange(t.ContentStart, t.ContentEnd).Text;
        bool Has(string words) => texts.Any(t => Said(t) == words);
        s.Check(!texts.Any(t => Said(t).StartsWith("Notes: ")), "the file's title is left out");
        s.Check(texts.Any(t => Said(t).StartsWith("Written by Claude from the transcript (")), "the file's name is left out");
        s.Check(texts.Any(t => Said(t) == "The squeeze theorem" && AutomationProperties.GetHeadingLevel(t) == AutomationHeadingLevel.Level1), "a first heading");
        s.Check(texts.Any(t => Said(t) == "Steps" && AutomationProperties.GetHeadingLevel(t) == AutomationHeadingLevel.Level3), "a third heading");
        s.Check(Has("Sine of 1/x has no limit at zero, but x² sin(1/x) does."), "formulas in a bullet");
        s.Check(Has("Show that lim_(x→a) g(x) = lim_(x→a) h(x) = L.".Replace("_(x→a)", "x→a")), "a formula over two lines");
        s.Check(Has("∫₀¹ x² dx = 1/3"), "a formula on its own");
        s.Check(Has("Kept as text: <b>bold?</b>, [a link](https://example.com), a * b and 2 ** 8."), "HTML, links and lone stars stay");
        s.Check(Has("The limit of {{c1::sin x/x}} at 0 is {{c2::1}}.") || Has("The limit of {{c1::sin x / x}} at 0 is {{c2::1}}."), "a card keeps its marks");
        s.Check(Has("|x| sin(1/x)"), "a bar in a formula is not the edge of a cell");
        s.Check(texts.SelectMany(t => t.Inlines).Any(r => r.FontWeight == FontWeights.SemiBold) && texts.SelectMany(t => t.Inlines).Any(r => r.FontStyle == FontStyles.Italic), "bold and italic");
        s.Check(page.ContextMenu?.Items.OfType<MenuItem>().Any(m => (string)m.Header == "Copy notes") == true, "the menu copies the notes");
    }

    private static readonly (double Start, double End)[] asked = [(900, 925), (1500, 1540), (2300, 2302)];
    private static readonly (double Time, string Label, string Brush)[] marked = [(58, "This matters", "MattersBrush"), (1300, "Didn't follow", "DidntFollowBrush"), (2671, "Deadline", "DeadlineBrush")];
    private static readonly double[] starts = [0, 331, 672, 1164, 1678, 2162, 2658];
    private static readonly string[] named = ["The squeeze theorem", "Sine at zero", "Two triangles and a sector", "The limit is one", "Cosine", "An old midterm", "Problem set four"];

    private static async Task TimelinePage(Stage s)
    {
        var column = Sheet(s);
        Timeline Add(string title, double time, bool empty = false)
        {
            column.Children.Add(Ui.Text(title, "SectionTitle"));
            var line = new Timeline();
            if (empty) line.Set(0, [], [], [], []);
            else line.Set(2880, starts, named, asked, marked);
            line.Time = time;
            column.Children.Add(Ui.Card(new Border { Child = line, Padding = new(16, 12, 16, 12) }));
            return line;
        }
        var none = Add("No recording", 0, true);
        Add("At the start", 0);
        var middle = Add("In the middle", 1320);
        Add("At the end", 2880);
        await Stage.Settle();

        var seeks = new List<double>();
        middle.Seek += seeks.Add;
        none.Seek += seeks.Add;
        static void Press(Timeline t, Key key) => t.RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(t)!, 0, key) { RoutedEvent = Keyboard.KeyDownEvent });
        Press(none, Key.End);
        Press(none, Key.Right);
        s.Check(seeks.Count == 0 && none.Time == 0, "nothing to move through");
        void Then(Key key, double want) { Press(middle, key); s.Check(middle.Time == want && seeks[^1] == want, $"{key} goes to {want}, not {middle.Time}"); }
        middle.Time = 252;

        var peer = UIElementAutomationPeer.CreatePeerForElement(middle);
        var words = (IValueProvider)peer.GetPattern(PatternInterface.Value);
        var range = (IRangeValueProvider)peer.GetPattern(PatternInterface.RangeValue);
        s.Check(peer.GetAutomationControlType() == AutomationControlType.Slider && peer.GetName() == "Position in the lecture", "a slider with its name");
        s.Check(words.Value == "4 minutes 12 seconds of 48 minutes", $"the value in words: {words.Value}");
        s.Check(range is { Value: 252, Maximum: 2880, IsReadOnly: false }, "the value as a number");
        s.Check(middle.Focusable && middle.FocusVisualStyle is not null && middle.ActualHeight is >= 24 and <= 32 && middle.ActualWidth > 200, "focusable, and as wide as its place");

        Then(Key.Right, 257);
        Then(Key.Left, 252);
        Then(Key.PageUp, 312);
        Then(Key.PageDown, 252);
        Then(Key.Home, 0);
        Then(Key.Left, 0);
        Then(Key.End, 2880);
        range.SetValue(1320);
        s.Check(middle.Time == 1320 && seeks[^1] == 1320, "a screen reader can move it");
        s.Check(middle.Told(0) == "00:00 · The squeeze theorem", $"the tooltip at the start: {middle.Told(0)}");
        s.Check(middle.Told(middle.ActualWidth) == "48:00 · Problem set four", $"the tooltip at the end: {middle.Told(middle.ActualWidth)}");
    }

    private static async Task<bool> Until(Func<bool> done, int milliseconds = 10_000)
    {
        for (var waited = 0; !done() && waited < milliseconds; waited += 50) await Task.Delay(50);
        return done();
    }

    /// <summary>Three seconds of a quiet tone.</summary>
    private static void Wave(string file)
    {
        const int rate = 16_000, samples = 3 * rate;
        using var w = new BinaryWriter(File.Create(file));
        w.Write("RIFF"u8); w.Write(36 + 2 * samples); w.Write("WAVEfmt "u8);
        w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(rate); w.Write(2 * rate); w.Write((short)2); w.Write((short)16);
        w.Write("data"u8); w.Write(2 * samples);
        for (var i = 0; i < samples; i++) w.Write((short)(300 * Math.Sin(i * 2 * Math.PI * 440 / rate)));
    }

    private static async Task PlayerPage(Stage s)
    {
        var column = Sheet(s);
        void Note(string words) => column.Children.Add(Ui.Text(words, "Body").With(new(0, 0, 0, 8)));

        var fake = new FakePlayer(100);
        var told = 0;
        fake.Changed += () => told++;
        fake.Load("x.m4a");
        fake.Play();
        s.Check(fake is { Playing: true, Duration: 100, Position: 0 }, "the fake plays, and its time stands");
        fake.Position = 100;
        s.Check(!fake.Playing && told == 3, "the fake ends where it is told to");

        var folder = Directory.CreateTempSubdirectory("lectern-parts-").FullName;
        var wave = Path.Combine(folder, "three seconds.wav");
        var wrong = Path.Combine(folder, "not sound.wav");
        var absent = Path.Combine(folder, "absent.m4a");
        Wave(wave);
        File.WriteAllText(wrong, "This is not a recording. " + new string('.', 2000));
        // Needs no speakers: neither a file loaded over nor a closed player may answer later.
        async Task LeftBehind(Player player)
        {
            var said = new List<string>();
            player.Failed += said.Add;
            player.Load(wave);
            player.Load(absent);
            await Task.Delay(700);
            s.Check(player.Duration == 0 && said.SequenceEqual([Player.Missing]), "a file that was opening does not come back: " + string.Join(" ", said));
            player.Failed -= said.Add;

            var gone = new Player();
            var late = 0;
            gone.Load(wave);
            gone.Changed += () => late++;
            gone.Failed += _ => late++;
            gone.Dispose();
            await Task.Delay(700);
            s.Check(late == 0 && gone.Duration == 0, "nothing comes after Dispose");
            Note("Loading over a file and closing while one opens leave nothing behind.");
        }
        try
        {
            using var player = new Player();
            string? failed = null;
            player.Failed += why => failed = why;
            player.Load(absent);
            s.Check(await Until(() => failed is not null) && failed == Player.Missing && player.Duration == 0, $"a missing file says so: {failed}");

            failed = null;
            player.Load(wave);
            player.Position = 2;
            s.Check(player.Position == 2, "a seek before the file is open is kept");
            await Until(() => player.Duration > 0 || failed is not null);
            if (player.Duration <= 0)
            {
                s.Check(Environment.GetEnvironmentVariable("LECTERN_TEST_SOUND") != "1", $"this PC has sound, but the file does not play: {failed}");
                var foundation = File.Exists(Path.Combine(Environment.SystemDirectory, "mfplat.dll"));
                var outputs = Player.Outputs;
                var why = $"Media Foundation {(foundation ? "is there" : "is missing")}, {outputs} sound outputs, {failed ?? "no answer in 10 s"}";
                // Windows can read the file without playing it: then the way to it is right, and only the sound is missing.
                string read;
                try
                {
                    using var alone = global::Windows.Media.Core.MediaSource.CreateFromStorageFile(await global::Windows.Storage.StorageFile.GetFileFromPathAsync(wave));
                    await alone.OpenAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(10));
                    read = $"read alone it is {alone.Duration?.TotalSeconds:0.0} s long";
                }
                catch (Exception e) { read = $"read alone: {e.GetType().Name} 0x{e.HResult:X8}"; }
                why += $"; {player.Detail}; {read}";
                s.Check(!foundation || outputs == 0, "the player opens a WAV: " + why);
                Console.Error.WriteLine("Skipped the player: this PC cannot play sound. " + why);
                Note("This PC cannot play sound: " + why);
                s.Check(outputs > 0 || failed == Player.Silent, $"it says that there is nothing to play on: {failed}");
                await LeftBehind(player);
                return;
            }
            s.Check(Math.Abs(player.Duration - 3) < 0.1, $"three seconds, not {player.Duration}");
            s.Check(await Until(() => !player.Seeking, 5000) && Math.Abs(player.Position - 2) < 0.2, $"the seek to 2 s sticks: {player.Position}");
            (player.Position, player.Position, player.Position) = (0.5, 2.5, 1);
            s.Check(player.Position == 1, "the last of several seeks is the answer at once");
            s.Check(await Until(() => !player.Seeking, 8000) && Math.Abs(player.Position - 1) < 0.2, $"and in the end: {player.Position}");
            player.Rate = 1.5;
            s.Check(player.Rate == 1.5, "the speed is kept");
            Note($"A WAV of {player.Duration:0.0} s, moved to {player.Position:0.0} s.");

            if (Player.Outputs == 0) { Console.Error.WriteLine("Skipped playing: this PC has no sound output."); Note("No sound output, so nothing was played."); }
            else
            {
                player.Play();
                s.Check(player.Playing, "it plays");
                s.Check(await Until(() => !player.Playing, 8000) && failed is null && player.Position > 2.8, $"to the end: at {player.Position}, {failed}");
                player.Play();
                await Task.Delay(300);
                player.Pause();
                s.Check(!player.Playing && player.Position < 2, $"and again from the start: {player.Position}");
                Note("Played to the end and again from the start.");
            }

            failed = null;
            player.Load(wrong);
            s.Check(await Until(() => failed is not null) && failed == Player.Unplayable, $"a file that is no sound says so: {failed ?? "nothing"}");
            Note(failed!);

            failed = null;
            player.Load(wrong);
            player.Load(wave);
            await Until(() => player.Duration > 0);
            await Task.Delay(700);
            s.Check(failed is null && Math.Abs(player.Duration - 3) < 0.1, $"the file before stays gone: {failed}");
            await LeftBehind(player);
        }
        finally
        {
            try { Directory.Delete(folder, true); }
            catch (IOException) { }   // Windows still holds the last file for a moment
        }
    }
}
