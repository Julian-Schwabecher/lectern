// What a right click on a class in the sidebar offers. Its colours and icons are also on the class's page.
using System.Windows;
using System.Windows.Controls;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Main;

public static partial class ClassMenu
{
    /// <summary>Made when somebody asks for it: for every class it is some forty entries, and the sidebar is made anew often.</summary>
    public static void On(FrameworkElement item, IShell shell, string cls)
    {
        var menu = new ContextMenu();
        item.ContextMenu = menu;
        item.ContextMenuOpening += (_, _) => { if (menu.Items.Count == 0) Fill(menu, shell, cls); };
    }

    public static ContextMenu Of(IShell shell, string cls)
    {
        var menu = new ContextMenu();
        Fill(menu, shell, cls);
        return menu;
    }

    private static void Fill(ContextMenu menu, IShell shell, string cls)
    {
        var record = RecordControl.Item("Record class", Icons.Record, () => _ = shell.Record(cls));
        menu.Items.Add(record);
        menu.Items.Add(RecordControl.Item("Word list…", Icons.Words, () => shell.ShowClass(cls)));
        AddLectures(menu, shell, cls);
        menu.Items.Add(new Separator());
        var colours = new MenuItem { Header = "Colour" };
        foreach (var item in Colours(cls)) colours.Items.Add(item);
        menu.Items.Add(colours);
        var icons = new MenuItem { Header = "Icon" };
        foreach (var item in IconsOf(cls)) icons.Items.Add(item);
        menu.Items.Add(icons);
        menu.Opened += (_, _) => record.IsEnabled = shell.S.Recorder.Status.State is RecorderState.Idle or RecorderState.Failed;
    }

    /// <summary>What can be done with the lectures of the class, such as Hand over lectures…, in a file of its own.</summary>
    static partial void AddLectures(ContextMenu menu, IShell shell, string cls);

    public static IEnumerable<object> Colours(string cls) => ClassColours.Palette.Select((c, n) =>
    {
        var item = Item(c.Name, Ui.ColourDot(Theme.Brush(Theme.Rgb(Theme.Dark ? c.Dark : c.Light)), 12), n == ClassColours.Index(cls));
        item.Click += (_, _) => ClassColours.Set(cls, n);
        return (object)item;
    });

    public static IEnumerable<object> IconsOf(string cls)
    {
        var (now, brush) = (ClassIcons.Of(cls), ClassColours.Of(cls));
        var dot = Item("Dot", Ui.ColourDot(brush, 10), now is null);
        dot.Click += (_, _) => ClassIcons.Set(cls, null);
        yield return dot;
        foreach (var group in ClassIcons.Groups)
        {
            yield return new Separator();
            foreach (var icon in group)
            {
                var item = Item(icon.Name, ClassIcons.Draw(icon, brush, 16), icon == now);
                item.Click += (_, _) => ClassIcons.Set(cls, icon);
                yield return item;
            }
        }
    }

    // The mark takes the place of a tick, so the one that is on is bold, and a screen reader hears it.
    private static MenuItem Item(string name, FrameworkElement mark, bool on) => new MenuItem
    {
        Header = name, Icon = mark, FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal,
    }.Named(on ? $"{name}, chosen" : name);
}
