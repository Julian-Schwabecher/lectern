namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> ModelCases => [.. ModelPageCases, .. CloudCases, .. HealthCases];
}
