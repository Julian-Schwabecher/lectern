using System.Windows.Controls;
using Lectern.App.Parts;

namespace Lectern.App.Main;

public static partial class ClassMenu
{
    static partial void AddLectures(ContextMenu menu, IShell shell, string cls)
    {
        if (shell.S.Library.Lectures.Any(l => l.Class == cls)) menu.Items.Add(RecordControl.Item("Hand over lectures…", Icons.Export, () => shell.HandOver(cls)));
    }
}
