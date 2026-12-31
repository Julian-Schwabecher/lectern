namespace Lectern.Core;

/// <summary>What of the colours and icons of classes the person chose, for the account. A colour that Lectern gave a class by itself and an icon
/// that nobody picked say nothing: they would replace what was chosen on another computer.</summary>
public static class ClassMarks
{
    /// <summary>In window.json: a class whose icon the person took away. One that never had an icon is not in there.</summary>
    public const string NoIcon = "";

    /// <summary>By the names of the Mac, "colour:…" and "icon:…", each value as JSON.</summary>
    public static Dictionary<string, string> Chosen(IReadOnlyDictionary<string, int> colours, IReadOnlySet<string> automatic, IReadOnlyDictionary<string, string> icons,
        IReadOnlyList<string> palette, Func<string, bool> knownIcon)
    {
        var all = new Dictionary<string, string>();
        foreach (var (cls, i) in colours)
            if (cls != "" && i >= 0 && i < palette.Count && !automatic.Contains(cls)) all["colour:" + cls] = AccountKey.Quoted(palette[i]);
        foreach (var (cls, icon) in icons)
            if (cls != "" && (icon == NoIcon || knownIcon(icon))) all["icon:" + cls] = icon == NoIcon ? "null" : AccountKey.Quoted(icon);
        return all;
    }
}
