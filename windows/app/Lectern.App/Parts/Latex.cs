// LaTeX as readable notation: the renderer of app/math.swift, kept line for line so both apps say the same.
// Swift walks a string by what a reader sees as one character (a letter with the arrow of a vector over it is one), so
// this walks text elements, never chars.
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Lectern.App.Parts;

public static class Latex
{
    public enum Script { None, Up, Down }
    public record struct Piece(string Text, Script Script);

    /// <summary>One LaTeX formula, without dollar signs. A script with no letter of its own reads `_(eq)` or `^k`.</summary>
    public static string Render(string latex) =>
        Notation(latex).Replace(WordHyphen, "-").Replace(SoftSpace, "").Replace(FractionSpace, "");

    /// <summary>The same, cut where letters stand above or below the line, without the marks that said so.</summary>
    public static IReadOnlyList<Piece> Pieces(string latex)
    {
        var g = Cut(Render(latex));
        List<Piece> pieces = [];
        var run = new StringBuilder();
        var script = Script.None;
        void Emit(string text, Script at)
        {
            if (at != script && run.Length > 0) { pieces.Add(new(run.ToString(), script)); run.Clear(); }
            script = at;
            run.Append(text);
        }
        void Set(int from, int to, Script at, int depth)
        {
            for (var i = from; i < to;)
            {
                if (g[i] is not ("^" or "_") || i + 1 >= to || depth > Deepest) { Emit(g[i++], at); continue; }
                // Inside a script everything goes the outer way: one level is what can be read at this size.
                var way = at != Script.None ? at : g[i] == "^" ? Script.Up : Script.Down;
                if (g[i + 1] != "(") { Set(i + 1, i + 2, way, depth + 1); i += 2; continue; }
                int close = i + 1, open = 0;
                for (; close < to; close++)
                {
                    open += BracketStep(g[close]);
                    if (open == 0) break;
                }
                if (close >= to || g[close][0] != ')') { Emit(g[i++], at); continue; }
                Set(i + 2, close, way, depth + 1);
                if (g[close].Length > 1) Emit(g[close][1..], way);   // a mark over the bracket
                i = close + 1;
            }
        }
        Set(0, g.Count, Script.None, 0);
        if (run.Length > 0) pieces.Add(new(run.ToString(), script));
        return pieces;
    }

    /// <summary>The text cut at its `$...$`, in order. The dollar signs of a formula are left out, and one without a partner
    /// stays in the text.</summary>
    public static IReadOnlyList<(string Text, bool IsMath)> Stretches(string text)
    {
        if (!text.Contains('$')) return text.Length == 0 ? [] : [(text, false)];
        var g = Cut(text);
        List<(string, bool)> found = [];
        var from = 0;
        while (true)
        {
            var start = g.IndexOf("$", from);
            var close = start < 0 ? -1 : g.IndexOf("$", start + 1);
            if (close < 0) break;
            if (from < start) found.Add((Join(g, from, start), false));
            found.Add((Join(g, start + 1, close), true));
            from = close + 1;
        }
        if (from < g.Count) found.Add((Join(g, from, g.Count), false));
        return found;
    }

    private static Dictionary<string, string> Table(string from, string to) => from.Zip(to).ToDictionary(p => p.First.ToString(), p => p.Second.ToString());
    /// <summary>The scripts the system font has a character for.</summary>
    private static readonly Dictionary<string, string> Superscripts = Table("0123456789+-=()ni", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ");
    private static readonly Dictionary<string, string> Subscripts = Table("0123456789+-=()", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎");
    /// <summary>A space between two names, sin x or L dI/dt, which Settle drops beside a sign. The second one also stays before a bracket.</summary>
    private const string SoftSpace = "\uE000", FractionSpace = "\uE001";
    /// <summary>A hyphen in words, which is no minus.</summary>
    private const string WordHyphen = "\u2011";
    /// <summary>Braces in braces further down than any formula goes, so a damaged file cannot use up the stack.</summary>
    private const int Deepest = 60;
    [ThreadStatic] private static int depth;

    private static Dictionary<string, string> Words(params string[] pairs) =>
        Enumerable.Range(0, pairs.Length / 2).ToDictionary(i => pairs[2 * i], i => pairs[2 * i + 1]);

    private static readonly Dictionary<string, string> Symbols = Words(
        "alpha", "α", "beta", "β", "gamma", "γ", "delta", "δ", "epsilon", "ε", "varepsilon", "ε", "zeta", "ζ",
        "theta", "θ", "vartheta", "θ", "iota", "ι", "lambda", "λ", "mu", "μ", "xi", "ξ", "pi", "π", "sigma", "σ",
        "phi", "φ", "varphi", "φ", "chi", "χ", "psi", "ψ", "omega", "ω", "rho", "ρ", "tau", "τ", "upsilon", "υ",
        "eta", "η", "kappa", "κ", "nu", "ν", "Gamma", "Γ", "Delta", "Δ", "Theta", "Θ", "Lambda", "Λ", "Xi", "Ξ",
        "Pi", "Π", "Sigma", "Σ", "Phi", "Φ", "Psi", "Ψ", "Omega", "Ω", "ell", "ℓ", "hbar", "ℏ", "infty", "∞",
        "pm", "±", "mp", "∓", "ast", "*", "partial", "∂", "nabla", "∇",
        "circ", "∘", "degree", "°", "prime", "′", "emptyset", "∅", "varnothing", "∅", "forall", "∀", "exists", "∃", "neg", "¬", "lnot", "¬",
        "dots", "…", "ldots", "…", "cdots", "⋯", "vdots", "⋮", "ddots", "⋱", "dagger", "†", "angle", "∠",
        "langle", "⟨", "rangle", "⟩", "lfloor", "⌊", "rfloor", "⌋", "lceil", "⌈", "rceil", "⌉", "vert", "|", "lvert", "|",
        "rvert", "|", "mid", "|", "Vert", "‖", "lVert", "‖", "rVert", "‖", "lbrace", "{", "rbrace", "}", "backslash", "\\",
        "quad", "\u2003", "qquad", "\u2003", "Re", "Re", "Im", "Im", "bot", "⊥", "top", "⊤", "therefore", "∴", "because", "∵");
    private static readonly Dictionary<string, string> Sums = Words("sum", "∑", "prod", "∏", "int", "∫", "iint", "∬", "iiint", "∭", "oint", "∮");
    /// <summary>Written with a space on both sides, however the LaTeX was spaced.</summary>
    private static readonly Dictionary<string, string> Relations = Words(
        "cdot", "·", "times", "×", "div", "÷",
        "to", "→", "rightarrow", "→", "longrightarrow", "→", "leftarrow", "←", "gets", "←", "leftrightarrow", "↔", "mapsto", "↦", "rightleftharpoons", "⇌",
        "Rightarrow", "⇒", "Longrightarrow", "⇒", "implies", "⇒", "Leftarrow", "⇐", "impliedby", "⇐",
        "Leftrightarrow", "⇔", "Longleftrightarrow", "⇔", "iff", "⇔", "uparrow", "↑", "downarrow", "↓",
        "le", "≤", "leq", "≤", "leqslant", "≤", "ge", "≥", "geq", "≥", "geqslant", "≥", "ne", "≠", "neq", "≠",
        "approx", "≈", "equiv", "≡", "sim", "∼", "simeq", "≃", "cong", "≅", "propto", "∝", "ll", "≪", "gg", "≫",
        "perp", "⊥", "parallel", "∥", "in", "∈", "notin", "∉", "ni", "∋", "subset", "⊂", "subseteq", "⊆",
        "supset", "⊃", "supseteq", "⊇", "cup", "∪", "cap", "∩", "setminus", "∖", "land", "∧", "wedge", "∧", "lor", "∨",
        "vee", "∨", "oplus", "⊕", "otimes", "⊗", "bmod", "mod", "mod", "mod", "colon", ":");
    private static readonly HashSet<string> Functions =
    [
        "sin", "cos", "tan", "sec", "csc", "cot", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth",
        "log", "ln", "lg", "exp", "lim", "limsup", "liminf", "max", "min", "sup", "inf", "arg", "det", "dim", "ker", "deg", "gcd", "Pr",
    ];
    /// <summary>One mark over a letter, as in a vector or a mean.</summary>
    private static readonly Dictionary<string, string> Accents = Words(
        "vec", "\u20D7", "overrightarrow", "\u20D7", "hat", "\u0302", "widehat", "\u0302", "bar", "\u0304", "overline", "\u0304",
        "tilde", "\u0303", "widetilde", "\u0303", "dot", "\u0307", "ddot", "\u0308");
    /// <summary>Commands that only change how the formula is set.</summary>
    private static readonly HashSet<string> Silent =
    [
        "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr",
        "biggl", "biggr", "Biggl", "Biggr", "middle", "nonumber", "hline", "strut", "rm", "bf", "it", "cal",
    ];

    // Characters as a reader sees them.

    private static List<string> Cut(string s)
    {
        var list = new List<string>(s.Length);
        for (var i = 0; i < s.Length;)
        {
            var n = StringInfo.GetNextTextElementLength(s.AsSpan(i));
            list.Add(s.Substring(i, n));
            i += n;
        }
        return list;
    }
    private static string Join(List<string> g, int from, int to) => string.Concat(g.GetRange(from, to - from));

    /// <summary>Text being written. What is added may join the last character, as a mark over it does.</summary>
    private sealed class Letters : List<string>
    {
        public void Write(string s)
        {
            if (s.Length == 0) return;
            if (Count > 0) { s = this[^1] + s; RemoveAt(Count - 1); }
            AddRange(Cut(s));
        }
        public string Last => Count > 0 ? this[^1] : "";
        public void Pop() => RemoveAt(Count - 1);
        public override string ToString() => string.Concat(this);
    }

    private static Rune First(string g) { Rune.DecodeFromUtf16(g, out var r, out _); return r; }
    private static bool IsLetter(string g) => Rune.IsLetter(First(g)) || Rune.GetUnicodeCategory(First(g)) == UnicodeCategory.LetterNumber;
    private static bool IsNumber(string g) => Rune.IsNumber(First(g));
    private static bool IsOneOf(string set, string g) => g.Length == 1 && set.Contains(g[0]);
    private static bool IsOperator(string g) => IsOneOf("+-±∓·×÷*/=<>→⇒⇔≤≥≠≈∈,; \u2003", g);
    private static bool IsScript(string g) => IsOneOf("⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎", g);
    /// <summary>1 for a bracket that opens, -1 for one that closes, also under an accent. (0,1] is a pair.</summary>
    private static int BracketStep(string g) => g.Length == 0 ? 0 : g[0] switch { '(' or '[' => 1, ')' or ']' => -1, _ => 0 };

    private sealed class Cursor(string s)
    {
        private readonly List<string> chars = Cut(s);
        private int i;
        public bool Done => i >= chars.Count;
        public string? Peek() => Done ? null : chars[i];
        public string? Next() => Done ? null : chars[i++];
        public void SkipSpaces() { while (Peek() is { } c && Rune.IsWhiteSpace(First(c))) i++; }

        /// <summary>`{…}` as it was written, without its braces.</summary>
        public string? RawGroup()
        {
            SkipSpaces();
            if (Peek() != "{") return null;
            Next();
            var open = 1;
            var inner = new StringBuilder();
            while (Next() is { } n)
            {
                if (n == "\\" && Next() is { } after) { inner.Append(n).Append(after); continue; }
                if (n == "{") open++;
                else if (n == "}" && --open == 0) break;
                inner.Append(n);
            }
            return inner.ToString();
        }

        /// <summary>The LaTeX up to `\end{name}`, which is taken too.</summary>
        public string Body(string name)
        {
            var end = Cut($"\\end{{{name}}}");
            var inner = new StringBuilder();
            while (!Done)
            {
                var k = 0;
                while (k < end.Count && i + k < chars.Count && chars[i + k] == end[k]) k++;
                if (k == end.Count) { i += k; break; }
                inner.Append(chars[i++]);
            }
            return inner.ToString();
        }
    }

    private static string Group(Cursor c)
    {
        if (c.RawGroup() is { } inner) return Notation(inner);
        var ch = c.Peek();
        if (ch is null) return "";
        if (ch == "\\") return Settle(Command(c));
        c.Next();
        return ch;
    }

    /// <summary>A matrix, a vector in columns, or cases: `[1, 2; 3, 4]`, `(1, 2, 3)`.</summary>
    private static string Matrix(string name, string body)
    {
        List<List<string>> rows = [[]];
        var cell = new StringBuilder();
        var open = 0;
        var c = new Cursor(body);
        if (name == "array") c.RawGroup();
        void Close() { rows[^1].Add(cell.ToString()); cell.Clear(); }
        while (c.Next() is { } ch)
        {
            if (ch == "\\" && c.Next() is { } after)
            {
                if (after == "\\" && open == 0) { Close(); rows.Add([]); } else cell.Append(ch).Append(after);
                continue;
            }
            if (ch == "{") open++; else if (ch == "}") open--;
            if (ch == "&" && open == 0) { Close(); continue; }
            cell.Append(ch);
        }
        Close();
        var shown = rows.Select(r => r.Select(Notation).Where(x => x.Length > 0).ToList()).Where(r => r.Count > 0).ToList();
        var matrix = name.EndsWith("matrix", StringComparison.Ordinal) || name == "array";
        var wide = shown.Any(r => r.Count > 1);
        // x² if x > 0, but x, x > 0.
        string Case(List<string> cells) => cells.Skip(1).Aggregate(cells[0], (a, b) => a + (a.EndsWith(',') || Regex.IsMatch(b, @"^\p{L}{2}") ? " " : ", ") + b);
        var text = string.Join(matrix && !wide ? ", " : "; ", shown.Select(r => name == "cases" ? Case(r) : string.Join(matrix ? ", " : " ", r)));
        return name switch
        {
            "pmatrix" => $"({text})",
            "bmatrix" or "array" => $"[{text}]",
            "vmatrix" => $"|{text}|",
            "cases" => $"{{ {text}",
            _ => text,
        };
    }

    /// <summary>The part of a fraction, in brackets when it would read as something else without them.</summary>
    private static string Part(string s, bool under)
    {
        var level = 0;
        var open = false;
        var g = Cut(s);
        for (var i = 0; i < g.Count; i++)
        {
            if (g[i] == "(") level++;
            else if (g[i] == ")") level--;
            else if (level == 0 && IsOperator(g[i]) && !(i == 0 && g[i] == "-")) open = true;
        }
        if (open) return $"({s})";
        if (!under) return s;
        // Below the line, 2a and xy need brackets. A number, one letter, dx, F_y and sin(x) don't.
        var bare = Regex.Replace(s, @"[\^_]\([^()]*\)|[\^_](?:[\uD800-\uDBFF][\uDC00-\uDFFF]|\w)", "");
        bare = string.Concat(Cut(bare).Where(x => !(IsScript(x) || x is "'" or "′")));
        // f(x), sin(x + 1) and (x + 1) are one thing. 2(x + 1) and n(n + 1) are products.
        var arg = Regex.Match(bare, @"\([^()]*\)\z");
        if (arg.Success)
        {
            var name = bare[..arg.Index];
            var product = Cut(name).Any(IsNumber) || (name.Length > 0 && !Functions.Contains(name) && Cut(arg.Value[1..^1]).Any(IsOperator));
            if (!product) bare = name;
        }
        var left = Cut(bare);
        var plain = left.Count <= 1 || left.All(x => IsNumber(x) || x == ".") || Functions.Contains(bare) || (left.Count == 2 && IsOneOf("d∂Δδ√", left[0]));
        return plain ? s : $"({s})";
    }

    /// <summary>What a command stands for, with the spaces it asks for around it.</summary>
    private static string Command(Cursor c)
    {
        if (c.Peek() != "\\") return "";
        c.Next();
        var letters = new StringBuilder();
        while (c.Peek() is { Length: 1 } l && char.IsAsciiLetter(l[0])) letters.Append(c.Next());
        var name = letters.ToString();
        if (name.Length == 0)
            return c.Next() switch
            {
                null => "",
                "," or ":" or ";" or ">" or " " or "\n" => " ",
                "!" or "(" or ")" or "[" or "]" => "",
                "|" => "‖",
                "\\" => "; ",
                { } other => other,
            };
        if (depth > Deepest) return name;
        depth++;
        try { return Named(c, name); }
        finally { depth--; }
    }

    private static string Named(Cursor c, string name)
    {
        switch (name)
        {
            case "frac" or "tfrac" or "dfrac" or "cfrac":
            {
                string a = Group(c), b = Group(c);
                var text = $"{Part(a, false)}/{Part(b, true)}";
                var derivative = string.Concat(Cut(a).Where(x => !IsScript(x))) is "d" or "∂";   // d/dx(3x²), but 3/5 (800)
                return FractionSpace + text + (derivative ? SoftSpace : FractionSpace);
            }
            case "binom" or "tbinom" or "dbinom":
            {
                string a = Group(c), b = Group(c);
                return $"({a} choose {b})";
            }
            case "sqrt":
            {
                c.SkipSpaces();
                var root = "";
                if (c.Peek() == "[")
                {
                    c.Next();
                    var inside = new StringBuilder();
                    while (c.Next() is { } ch && ch != "]") inside.Append(ch);
                    root = Notation(inside.ToString());
                }
                var body = Group(c);
                var g = Cut(body);
                var shown = g.Count <= 2 && !g.Any(IsOperator) ? body : $"({body})";
                var index = root is "" or "2" ? "" : Cut(root).All(Superscripts.ContainsKey) ? string.Concat(Cut(root).Select(x => Superscripts[x])) : $"^({root})";
                return (index.Length == 0 ? "" : FractionSpace) + index + "√" + shown + FractionSpace;
            }
            case "left" or "right":
                c.SkipSpaces();
                if (c.Peek() == "\\") return Command(c);
                return c.Next() is { } side && side != "." ? side : "";
            case "begin":
            {
                var env = c.RawGroup() ?? "";
                return Matrix(env.Replace("*", ""), c.Body(env));
            }
            case "end":
                c.RawGroup();
                return "";
            case "text" or "textbf" or "textit" or "textrm" or "mbox":
                // Words keep the spaces they were written with.
                return Regex.Replace(Regex.Replace(c.RawGroup() ?? "", @"(?<!\\)\$", ""), @"\\([%&#_${}])", "$1").Replace("-", WordHyphen);
            case "operatorname":
                return SoftSpace + Group(c) + SoftSpace;
            case "mathbb":
            {
                var set = Group(c);
                return set switch { "R" => "ℝ", "N" => "ℕ", "Z" => "ℤ", "Q" => "ℚ", "C" => "ℂ", "P" => "ℙ", "E" => "𝔼", "F" => "𝔽", _ => set };
            }
            case "mathrm" or "mathbf" or "mathit" or "mathcal" or "mathscr" or "mathsf" or "boldsymbol" or "bm" or "underbrace" or "overbrace" or "underline"
                or "boxed" or "cancel" or "ensuremath":
                return Group(c);
            case "overset" or "underset" or "stackrel":
            {
                string small = Group(c), sign = Group(c);
                return " " + Scripted(sign, small, name != "underset") + " ";
            }
            case "phantom" or "hspace" or "vspace" or "label" or "tag":
                c.RawGroup();
                return "";
            case "pmod":
                return $" (mod {Group(c)})";
            case "not":
            {
                c.SkipSpaces();
                // \not\!\!\Rightarrow only moves the stroke closer. A script is no sign to strike out.
                var sign = "";
                while (sign.Length == 0 && c.Peek() is { } ch && ch != "_" && ch != "^") sign = Group(c).Trim();
                return sign.Length == 0 ? "" : $" {Composed(sign + "\u0338")} ";   // ∉ and ⇏ are signs of their own
            }
        }
        if (Accents.TryGetValue(name, out var accent))
        {
            var body = Group(c);
            var g = Cut(body);
            // Over several letters the mark goes on each: AB with an arrow is A⃗B⃗.
            if (g.Count > 3 || !g.All(x => IsLetter(x) || IsNumber(x))) return name.StartsWith("over", StringComparison.Ordinal) || name == "bar" ? $"({body}){accent}" : body;
            return string.Concat(g.Select(x => IsNumber(x) ? x : x + accent));
        }
        if (Silent.Contains(name)) return "";
        if (Functions.Contains(name)) return SoftSpace + name switch { "limsup" => "lim sup", "liminf" => "lim inf", _ => name } + SoftSpace;
        if (Sums.TryGetValue(name, out var sum)) return FractionSpace + sum + FractionSpace;
        if (Relations.TryGetValue(name, out var relation)) return $" {relation} ";
        return Symbols.GetValueOrDefault(name, name);
    }

    private static string Composed(string s)
    {
        try { return s.Normalize(NormalizationForm.FormC); }
        catch (ArgumentException) { return s; }   // half of a character pair
    }

    private static string Scripted(string body, string script, bool superscript)
    {
        if (script.Length == 0) return body;
        if (superscript && script is "∘" or "°") return body + "°";
        if (superscript && script.All(x => x is '′' or '\'')) return body + script;
        // A script is short, so only the space between two names stays.
        var kept = new StringBuilder();
        for (var i = 0; i < script.Length; i++)
        {
            if (script[i] == ' ' && !(Name(Rune.DecodeLastFromUtf16(script.AsSpan(0, i), out var before, out _), before) && Name(Rune.DecodeFromUtf16(script.AsSpan(i + 1), out var after, out _), after))) continue;
            kept.Append(script[i]);
        }
        static bool Name(System.Buffers.OperationStatus found, Rune r) => found == System.Buffers.OperationStatus.Done && (Rune.IsLetter(r) || Rune.IsNumber(r));
        var tight = kept.ToString();
        var g = Cut(tight);
        var table = superscript ? Superscripts : Subscripts;
        if (g.All(table.ContainsKey)) return body + string.Concat(g.Select(x => table[x]));
        var mark = superscript ? "^" : "_";
        return (g.Count == 1 ? $"{body}{mark}{tight}" : $"{body}{mark}({tight})") + SoftSpace;
    }

    /// <summary>The spacing of a printed formula: a space around = and a minus between two things, none after the sign of -3.</summary>
    private static string Settle(string raw)
    {
        var o = new Letters();
        var bars = 0;
        var chars = Cut(raw);
        static bool Spaced(string c) => c is " " or "\u2003" or SoftSpace or FractionSpace;
        // Something ends here, so a letter after it is a new name and a minus after it is a subtraction.
        bool Ends(string c) => c.Length > 0 && (IsLetter(c) || IsNumber(c) || IsOneOf(")]}'′°!∞…%", c) || IsScript(c) || (c == "|" && bars % 2 == 0));
        static bool Starts(string c) => IsLetter(c) || IsNumber(c) || IsOneOf("√∂∇∫∑∏∬∭∮∞⟨∀∃^", c) || IsScript(c);
        var i = 0;
        while (i < chars.Count)
        {
            var c = chars[i];
            if (Spaced(c))
            {
                var j = i;
                bool wide = false, plain = false, fraction = false;
                for (; j < chars.Count && Spaced(chars[j]); j++)
                {
                    wide |= chars[j] == "\u2003";
                    plain |= chars[j] == " ";
                    fraction |= chars[j] == FractionSpace;
                }
                i = j;
                if (j >= chars.Count || o.Count == 0 || o.Last == " ") continue;
                if (wide) o.Add("\u2003");
                else if (plain || (Ends(o.Last) && (Starts(chars[j]) || (chars[j] == "(" && fraction)))) o.Add(" ");
                continue;
            }
            if (c is "^" or "_" && i + 1 < chars.Count && chars[i + 1] == "(")
            {
                // A script is settled already, and stays without spaces.
                var open = 0;
                do
                {
                    o.Add(chars[i]);
                    open += BracketStep(chars[i]);
                    i++;
                } while (i < chars.Count && (open > 0 || chars[i - 1] == c));
                continue;
            }
            if (c == "|") bars++;
            var before = "";
            for (var k = o.Count - 1; k >= 0; k--) if (o[k] != " ") { before = o[k]; break; }
            if (c is "+" or "-" && i + 1 < chars.Count && chars[i + 1] == c) { o.Add(c); o.Add(c); i += 2; continue; }   // i++ as typed
            if (IsOneOf("=<>", c) || (IsOneOf("+-±∓", c) && Ends(before)))
            {
                if (c != "=" || !(o.Count > 1 && o[^1] == "!" && o[^2] == " "))   // a != b, but n! = 6
                {
                    while (o.Last == " ") o.Pop();
                    if (o.Count > 0 && o.Last != ":") o.Add(" ");
                }
                o.Add(c);
                i++;
                while (i < chars.Count && IsOneOf("=<>", chars[i])) o.Add(chars[i++]);   // ==, <=, +=, ->
                if (i < chars.Count && (chars[i] is "^" or "_" || IsScript(chars[i]))) continue;   // what stands over it
                while (i < chars.Count && Spaced(chars[i])) i++;
                if (i < chars.Count) o.Add(" ");
                continue;
            }
            o.Add(c);
            i++;
        }
        // "Δ x" is one thing. "θ cos" is two.
        return Regex.Replace(o.ToString(), @"(?<![\^_])([α-ωΑ-ΩΔ∂∇]) ([A-Za-z])(?![A-Za-z])", "$1$2");
    }

    private static string Notation(string latex)
    {
        if (depth > Deepest) return latex;
        depth++;
        try { return Walk(latex); }
        finally { depth--; }
    }

    private static string Walk(string latex)
    {
        var c = new Cursor(latex);
        var o = new Letters();
        var onSum = false;
        while (c.Peek() is { } ch)
        {
            if (ch != "^" && ch != "_") onSum = false;
            if (Rune.IsWhiteSpace(First(ch)) || ch == "~") { c.Next(); o.Write(" "); continue; }
            if (ch == "\\") { o.Write(Command(c)); continue; }
            if (ch is "^" or "_")
            {
                c.Next();
                var script = Group(c);
                // Onto the last atom.
                while (o.Last is SoftSpace or FractionSpace) o.Pop();
                if (IsOneOf("∑∏∫∬∭∮", o.Last)) onSum = true;
                var from = o.Count;
                while (from > 0 && (IsLetter(o[from - 1]) || IsNumber(o[from - 1]) || IsOneOf("√)", o[from - 1]))) from--;
                var atom = Join(o, from, o.Count);
                o.RemoveRange(from, o.Count - from);
                o.Write(Scripted(atom, script, ch == "^") + (Functions.Contains(atom) ? SoftSpace : ""));
                // ∫₀¹ x: a sum keeps its distance from what is summed.
                if (onSum) o.Write(FractionSpace);
                continue;
            }
            if (ch == "{" && c.RawGroup() is { } inner)
            {
                // An Anki card in the formula keeps its marks.
                var card = Regex.Match(inner, @"^\{c\d+::");
                if (card.Success && inner.EndsWith('}')) o.Write("{" + card.Value + Notation(inner[card.Length..^1]) + "}}");
                else o.Write(Notation(inner));
                continue;
            }
            c.Next();
            if (ch != "}" && ch != "&") o.Write(ch);
        }
        return Settle(o.ToString());
    }
}
