using Lectern.App.Pages;
using Lectern.Core;

namespace Lectern.App.Main;

public sealed partial class MainWindow
{
    public void HandOver(string? cls = null, Lecture? only = null) => ShowSheet("Hand over lectures", new HandOverForm(this, cls, only), 560);
}
