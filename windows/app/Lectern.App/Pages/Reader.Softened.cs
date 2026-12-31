// The player can play a recording's copy with softer typing. The recording itself is never changed.
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Parts;

namespace Lectern.App.Pages;

public sealed partial class Reader
{
    /// <summary>For the test.</summary>
    internal string? PretendCopy { get; set; }
    private string? SoftCopy => PretendCopy ?? (audio is { } file ? shell.S.Softened?.Invoke(file) : null);

    private string ToPlay(string file) => shell.S.Settings.Current.PlaySoftened && SoftCopy is { } copy ? copy : file;

    /// <summary>In the menu of the speed, and only for a lecture that has a copy.</summary>
    private IEnumerable<object> Softening()
    {
        if (SoftCopy is null) yield break;
        yield return new Separator();
        var item = RecordControl.Item("Soften my typing", null, SwitchCopy);
        item.IsChecked = shell.S.Settings.Current.PlaySoftened;
        yield return item;
    }

    /// <summary>The other of the two, from the same moment on.</summary>
    internal void SwitchCopy()
    {
        try { shell.S.Settings.Save(shell.S.Settings.Current with { PlaySoftened = !shell.S.Settings.Current.PlaySoftened }); }
        catch (Exception e) { shell.Say($"Lectern can't save this: {e.Message}", Tone.Bad); return; }
        if (player is null) return;
        var (at, playing) = (Now, player.Playing);
        LetGo();
        timeline.Time = at;
        if (Ready() && playing) player!.Play();
    }
}
