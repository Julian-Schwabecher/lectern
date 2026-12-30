using System.Globalization;

namespace Lectern.Core;

/// <summary>One class of the timetable on one day, in local time. Kind is lecture, tutorial or event.</summary>
public sealed record ClassSlot(DateTime Start, string Course, string Kind, string Room, string ClassName, DateTime? End = null)
{
    /// <summary>A class without an end stays open this long, as on the Mac.</summary>
    public static readonly TimeSpan DefaultLength = TimeSpan.FromHours(2);

    public string Key => string.Create(CultureInfo.InvariantCulture, $"{Course} {Kind} {Start:yyyy-MM-dd HH:mm}");
    public bool IsEvent => Kind == "event";
    public DateTime Close => End ?? Start + DefaultLength;
}
