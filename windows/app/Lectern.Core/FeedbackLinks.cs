namespace Lectern.Core;

/// <summary>All that a form may be given. Nothing about a lecture, a class, a file, the person or the name of the PC
/// belongs here.</summary>
/// <param name="Version">"0.1.0"</param>
/// <param name="Windows">"Windows 11 25H2 (26200.1234)"</param>
/// <param name="Pc">"AMD Ryzen 7 7840U, 32 GB"</param>
public sealed record FeedbackFacts(string Version = "", string Windows = "", string Pc = "");

/// <summary>Report a problem and Suggest something: a form on GitHub, opened in the browser with a few facts filled in. Lectern
/// sends nothing itself. The names are those of the forms in .github/ISSUE_TEMPLATE.</summary>
public static class FeedbackLinks
{
    const string New = "https://github.com/Julian-Schwabecher/lectern/issues/new?";

    public static string Problem(FeedbackFacts facts) =>
        Link(("template", "problem-windows.yml"), ("version", facts.Version), ("windows", facts.Windows), ("pc", facts.Pc));

    public static string Idea(FeedbackFacts facts) => Link(("template", "idea.yml"), ("version", facts.Version));

    // EscapeDataString also takes +, which GitHub would read as a space.
    static string Link(params (string Name, string Value)[] fields) =>
        New + string.Join("&", fields.Where(f => f.Value != "").Select(f => $"{f.Name}={Uri.EscapeDataString(f.Value)}"));
}
