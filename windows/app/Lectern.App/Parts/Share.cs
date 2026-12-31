// Windows' share sheet, and the slide decks somebody picks or drops.
using System.IO;
using System.Windows;
using System.Windows.Interop;
using Lectern.App.Main;
using Lectern.Windows;
using Microsoft.Win32;

namespace Lectern.App.Parts;

public static class Share
{
    /// <summary>A test looks here instead of at Windows.</summary>
    public static Action<IReadOnlyList<string>>? Instead { get; set; }

    public static void Files(Window owner, IReadOnlyList<string> files, string title)
    {
        if (Instead is { } instead) { instead(files); return; }
        if (!ShareSheet.Show(new WindowInteropHelper(owner).Handle, files, title))
            (owner as IShell)?.Say("Windows can't share this just now. You can drag it out of Lectern instead.", Tone.Warning);
    }
}

public static class Decks
{
    /// <summary>A test picks without Windows' dialog.</summary>
    public static Func<IReadOnlyList<string>>? Instead { get; set; }

    public static bool Is(string file) => Path.GetExtension(file).ToLowerInvariant() is ".pdf" or ".pptx";
    public static IReadOnlyList<string> Dropped(DragEventArgs e) => e.Data.GetDataPresent("LecternOwn") ? [] : e.Data.GetData(DataFormats.FileDrop) as string[] ?? [];

    public static IReadOnlyList<string> Pick(Window? owner)
    {
        if (Instead is { } instead) return instead();
        var dialog = new OpenFileDialog { Title = "Add slides: PDF or PowerPoint for this lecture", Multiselect = true, Filter = "Slides|*.pdf;*.pptx" };
        return dialog.ShowDialog(owner) == true ? dialog.FileNames : [];
    }
}
