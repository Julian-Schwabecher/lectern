// The icon in the notification area, its menu, and the colour of the app icon.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Markup;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SettingsPage
{
    partial void Look()
    {
        var icon = new ComboBox { Width = 180 };
        foreach (var (id, title) in TrayMenu.Icons) icon.Items.Add(new ComboBoxItem { Content = title, Tag = id });
        icon.SelectionChanged += (_, _) => { if (!filling && icon.SelectedItem is ComboBoxItem { Tag: string id }) Save(x => x with { TrayIcon = id }); };
        fills.Add(() => icon.SelectedItem = icon.Items.OfType<ComboBoxItem>().First(i => (string)i.Tag == TrayMenu.Icon(Now.TrayIcon)));

        var arrange = Ui.Button("Arrange…", () => _ = TrayMenuEditor.Open(shell));
        AutomationProperties.SetName(arrange, "Arrange menu…");

        Section("Notification area",
            new Row(Icons.Microphone, "Icon", "What it shows while nothing records.", icon),
            new Row(Icons.Record, "Red dot while recording", "With the time off too, the dot stays: a recording always shows.", Switch(x => x.TrayDot, on => Save(x => x with { TrayDot = on }))),
            new Row(Icons.Deadline, "Elapsed time while recording", "In the tooltip and at the top of the menu.", Switch(x => x.TrayTime, on => Save(x => x with { TrayTime = on }))),
            new Row(Icons.Menu, "Menu", "What a right click on the icon offers, and in which order.", arrange));

        var swatches = new WrapPanel { Margin = new(8) };
        var look = new ComboBox { Width = 140 };
        foreach (var (id, title) in new[] { ("auto", "Automatic"), ("light", "Light"), ("dark", "Dark") }) look.Items.Add(new ComboBoxItem { Content = title, Tag = id });
        look.SelectionChanged += (_, _) => { if (!filling && look.SelectedItem is ComboBoxItem { Tag: string id }) Save(x => x with { IconLook = id }); };

        var template = (ControlTemplate)XamlReader.Parse(SwatchLook);
        var pictures = new Dictionary<RadioButton, (string Id, Image Picture)>();
        foreach (var (id, name) in AppIcon.Palettes)
        {
            var picture = new Image { Width = 48, Height = 48 };
            var label = Ui.Text(name, "Body");
            label.HorizontalAlignment = HorizontalAlignment.Center;
            label.Margin = new(0, 6, 0, 0);
            var swatch = new RadioButton
            {
                GroupName = "IconColour", Template = template, Width = 84, Margin = new(2),
                Content = new StackPanel { Children = { picture, label } },
            };
            AutomationProperties.SetName(swatch, $"{name} icon");
            swatch.Checked += (_, _) => { if (!filling) Save(x => x with { IconColour = id }); };
            pictures[swatch] = (id, picture);
            swatches.Children.Add(swatch);
        }

        var drawnDark = (bool?)null;
        void Show()
        {
            var dark = AppIcon.Dark(Now.IconLook);
            if (dark != drawnDark)
            {
                drawnDark = dark;
                foreach (var (id, picture) in pictures.Values) picture.Source = AppIcon.Picture(id, dark, 96);
            }
            foreach (var (swatch, (id, _)) in pictures) swatch.IsChecked = id == AppIcon.Colour(Now.IconColour);
            look.SelectedItem = look.Items.OfType<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == Now.IconLook) ?? look.Items[0];
        }
        fills.Add(Show);
        // Automatic follows Windows, also while Settings is open.
        Action? themed = null;
        swatches.Live(a => { themed = a; Theme.Changed += themed; }, _ => Theme.Changed -= themed, () => Run([Show]));

        Section("App icon", swatches, new Row(Icons.Night, "Appearance", "Automatic follows the light or dark mode Windows uses for apps.", look));
        Under("Lectern.exe in File Explorer, the list of installed apps and Setup keep the amber icon. A button pinned to the taskbar can take until the next sign-in to change.");
    }

    // A picture with its name, and a ring round the chosen one.
    private const string SwatchLook = """
        <ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="RadioButton">
          <Border x:Name="ring" BorderThickness="2" CornerRadius="8" Padding="2,8" Background="Transparent" BorderBrush="Transparent">
            <ContentPresenter/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True">
              <Setter TargetName="ring" Property="Background" Value="{DynamicResource SubtleFillColorSecondaryBrush}"/>
            </Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="ring" Property="BorderBrush" Value="{DynamicResource AccentFillColorDefaultBrush}"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
        """;
}
