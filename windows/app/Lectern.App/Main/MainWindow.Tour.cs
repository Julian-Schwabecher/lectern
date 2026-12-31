// The walkthrough over the window.
using System.Windows.Controls;
using Lectern.App.Pages;

namespace Lectern.App.Main;

public sealed partial class MainWindow
{
    private TourPage? tour;

    public void ShowTour()
    {
        if (setup is not null || tour is not null) return;
        tour = new TourPage(this);
        tour.Done += () =>
        {
            root.Children.Remove(tour);
            tour = null;
            Fit();
            Focus();
        };
        Grid.SetColumnSpan(tour, 2);
        root.Children.Insert(root.Children.IndexOf(messages), tour);
    }
}
