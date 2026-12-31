// The icon a class can have in place of its dot, everywhere its colour shows. The names are those of the Mac, whose
// symbols Windows does not have, so each has a sign of Windows' own fonts that means the same.
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Lectern.App.Parts;

/// <summary>Symbol is the Mac's name for it, and what window.json keeps.</summary>
public sealed record ClassIcon(string Name, string Symbol, string Sign, string Font);

public static class ClassIcons
{
    private const string Icon = "Segoe Fluent Icons, Segoe MDL2 Assets", Picture = "Segoe UI Emoji", Letter = "Segoe UI";

    /// <summary>By subject; the menu draws a line between the groups.</summary>
    public static readonly ClassIcon[][] Groups =
    [
        [new("Function", "function", "\u0192", Letter), new("Square root", "x.squareroot", "\u221A", Letter), new("Sum", "sum", "\u2211", Letter), new("Chart", "chart.bar.fill", "\U0001F4CA", Picture)],
        [new("Atom", "atom", "\u269B", Picture), new("Flask", "flask.fill", "\U0001F9EA", Picture), new("Leaf", "leaf.fill", "\U0001F343", Picture), new("Brain", "brain", "\U0001F9E0", Picture),
            new("Stethoscope", "stethoscope", "\U0001FA7A", Picture), new("Mountains", "mountain.2.fill", "\u26F0", Picture), new("Moon", "moon.stars.fill", "\uE708", Icon)],
        [new("Code", "chevron.left.forwardslash.chevron.right", "\uE943", Icon), new("Chip", "cpu.fill", "\uE950", Icon), new("Bolt", "bolt.fill", "\uE945", Icon), new("Gear", "gearshape.fill", "\uE713", Icon),
            new("Tools", "wrench.and.screwdriver.fill", "\uE90F", Icon), new("Ruler", "ruler.fill", "\U0001F4D0", Picture), new("Cube", "cube.fill", "\U0001F9CA", Picture)],
        [new("Book", "book.fill", "\U0001F4D6", Picture), new("Pencil", "pencil", "\uE70F", Icon), new("Speech bubble", "quote.bubble.fill", "\uE8BD", Icon), new("Globe", "globe", "\uE774", Icon),
            new("Scroll", "scroll.fill", "\U0001F4DC", Picture), new("Columns", "building.columns.fill", "\U0001F3DB", Picture), new("People", "person.2.fill", "\uE716", Icon), new("Briefcase", "briefcase.fill", "\uE821", Icon)],
        [new("Palette", "paintpalette.fill", "\U0001F3A8", Picture), new("Music", "music.note", "\U0001F3B5", Picture), new("Masks", "theatermasks.fill", "\U0001F3AD", Picture), new("Runner", "figure.run", "\U0001F3C3", Picture),
            new("Star", "star.fill", "\uE735", Icon)],
    ];

    private static readonly Dictionary<string, ClassIcon> known = Groups.SelectMany(g => g).ToDictionary(i => i.Symbol);
    private static readonly Dictionary<string, Geometry> drawn = [];

    /// <summary>Null: the class has a dot. An icon that this version does not know counts as none.</summary>
    public static ClassIcon? Of(string? cls) => cls is not null && ClassColours.State.ClassIcons.TryGetValue(cls, out var symbol) ? known.GetValueOrDefault(symbol) : null;

    /// <summary>Null brings the dot back.</summary>
    public static void Set(string cls, ClassIcon? icon)
    {
        if (icon is null) ClassColours.State.ClassIcons.Remove(cls); else ClassColours.State.ClassIcons[cls] = icon.Symbol;
        ClassColours.State.Save();
        ClassColours.Repaint();
    }

    private static bool InUse => ClassColours.State.ClassIcons.Values.Any(known.ContainsKey);

    /// <summary>What stands for a class: its dot, `size` across, or its icon, which is larger to be readable. Once one
    /// class has an icon the dots take as much room, so that the names in a list stay in line.</summary>
    public static FrameworkElement Mark(string? cls, double size) =>
        Of(cls) is { } icon ? Draw(icon, ClassColours.Of(cls), size + 6)
        : InUse ? new Grid { Width = size + 6, Height = size + 6, VerticalAlignment = VerticalAlignment.Center, Children = { Ui.ColourDot(ClassColours.Of(cls), size) } }
        : Ui.ColourDot(ClassColours.Of(cls), size);

    public static FrameworkElement Draw(ClassIcon icon, Brush brush, double side) => new Path
    {
        Data = Outline(icon), Fill = brush, Stretch = Stretch.Uniform, Width = side, Height = side, VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>As a shape and not as text: the fonts leave different margins around their signs.</summary>
    private static Geometry Outline(ClassIcon icon)
    {
        if (drawn.TryGetValue(icon.Symbol, out var shape)) return shape;
        shape = new FormattedText(icon.Sign, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, Face(icon), 32, Brushes.Black, 1).BuildGeometry(new());
        shape.Freeze();
        return drawn[icon.Symbol] = shape;
    }

    private static Typeface Face(ClassIcon icon) => new(new FontFamily(icon.Font), FontStyles.Normal, icon.Font == Letter ? FontWeights.SemiBold : FontWeights.Normal, FontStretches.Normal);

    /// <summary>For the tests: icons that no font of this Windows has.</summary>
    public static IEnumerable<string> Missing => known.Values.Where(i => !i.Font.Split(", ").Any(f =>
        new Typeface(f).TryGetGlyphTypeface(out var face) && face.CharacterToGlyphMap.ContainsKey(char.ConvertToUtf32(i.Sign, 0)))).Select(i => i.Name);
}
