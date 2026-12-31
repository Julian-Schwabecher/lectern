// The small controls every page uses. How they look is in Styles.xaml.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Lectern.App
{
    public enum Tone { Info, Good, Warning, Bad }
}

namespace Lectern.App.Parts
{
    /// <summary>One line of a card or of Settings: icon, title, what it means, its control at the right.
    /// The control takes the row's title as its name for screen readers unless it has one.</summary>
    public class Row : ContentControl
    {
        public static readonly DependencyProperty IconProperty = DependencyProperty.Register(nameof(Icon), typeof(string), typeof(Row), new(""));
        public static readonly DependencyProperty IconBrushProperty = DependencyProperty.Register(nameof(IconBrush), typeof(Brush), typeof(Row));
        public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(nameof(Title), typeof(string), typeof(Row), new("", (d, _) => ((Row)d).NameControl()));
        public static readonly DependencyProperty AboutProperty = DependencyProperty.Register(nameof(About), typeof(string), typeof(Row), new("", (d, _) => ((Row)d).NameControl()));
        public string Icon { get => (string)GetValue(IconProperty); set => SetValue(IconProperty, value); }
        public Brush IconBrush { get => (Brush)GetValue(IconBrushProperty); set => SetValue(IconBrushProperty, value); }
        public string Title { get => (string)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
        public string About { get => (string)GetValue(AboutProperty); set => SetValue(AboutProperty, value ?? ""); }

        public Row() => SetResourceReference(IconBrushProperty, "TextFillColorPrimaryBrush");
        public Row(string icon, string title, string? about = null, object? control = null) : this()
        {
            (Icon, Title, About, Content) = (icon, title, about ?? "", control);
        }

        protected override void OnContentChanged(object old, object now) { base.OnContentChanged(old, now); NameControl(); }

        private bool named;
        private void NameControl()
        {
            if (Content is not Control control || (!named && AutomationProperties.GetName(control) != "")) return;
            if (control is Button) return;   // says what it does by itself
            named = true;
            AutomationProperties.SetName(control, Title);
            AutomationProperties.SetHelpText(control, About);
        }
    }

    /// <summary>Something to know, in one box across the page: an InfoBar. A screen reader says it when it appears.</summary>
    public class Notice : ContentControl
    {
        public static readonly DependencyProperty ToneProperty = DependencyProperty.Register(nameof(Tone), typeof(Tone), typeof(Notice), new(Tone.Info));
        public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(nameof(Title), typeof(string), typeof(Notice), new(""));
        public static readonly DependencyProperty TextProperty = DependencyProperty.Register(nameof(Text), typeof(string), typeof(Notice), new(""));
        public Tone Tone { get => (Tone)GetValue(ToneProperty); set => SetValue(ToneProperty, value); }
        public string Title { get => (string)GetValue(TitleProperty); set => SetValue(TitleProperty, value ?? ""); }
        public string Text { get => (string)GetValue(TextProperty); set => SetValue(TextProperty, value ?? ""); }

        public Notice()
        {
            AutomationProperties.SetLiveSetting(this, AutomationLiveSetting.Polite);
            Loaded += (_, _) => Announce();
        }
        public Notice(Tone tone, string title, string text = "", object? control = null) : this() => (Tone, Title, Text, Content) = (tone, title, text, control);

        public void Announce()
        {
            AutomationProperties.SetName(this, $"{Title} {Text}".Trim());
            (UIElementAutomationPeer.FromElement(this) ?? UIElementAutomationPeer.CreatePeerForElement(this))?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        }
        protected override AutomationPeer OnCreateAutomationPeer() => new FrameworkElementAutomationPeer(this);
    }

    public static class Corners
    {
        public static readonly DependencyProperty RadiusProperty = DependencyProperty.RegisterAttached("Radius", typeof(CornerRadius), typeof(Corners), new(new CornerRadius(4)));
        public static void SetRadius(DependencyObject d, CornerRadius r) => d.SetValue(RadiusProperty, r);
        public static CornerRadius GetRadius(DependencyObject d) => (CornerRadius)d.GetValue(RadiusProperty);
    }

    /// <summary>Building pages in code: text and buttons in one style, and rows with lines between them.</summary>
    public static class Ui
    {
        public static TextBlock Text(string text, string style = "Body", string? brush = null)
        {
            var block = new TextBlock { Text = text };
            block.SetResourceReference(FrameworkElement.StyleProperty, style);
            if (brush is not null) block.SetResourceReference(TextBlock.ForegroundProperty, brush);
            return block;
        }

        public static TextBlock Icon(string icon, double size = 16, string? brush = null)
        {
            var block = Text(icon, "Icon", brush);
            block.FontSize = size;
            return block;
        }

        /// <summary>`style`: null for Windows' own button, "AccentButtonStyle", "SubtleButton", "LinkButton", "RecordButton".</summary>
        public static Button Button(string text, Action click, string? style = null, string? icon = null)
        {
            var button = new Button { MinHeight = 32 };
            if (icon is null) button.Content = text;
            else
            {
                var line = new StackPanel { Orientation = Orientation.Horizontal };
                line.Children.Add(Icon(icon));
                line.Children.Add(new TextBlock { Text = text, Margin = new(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
                button.Content = line;
                AutomationProperties.SetName(button, text);
            }
            if (style is not null) button.SetResourceReference(FrameworkElement.StyleProperty, style);
            button.Click += (_, _) => click();
            return button;
        }

        /// <summary>Only an icon. Its name is its tooltip and what a screen reader says.</summary>
        public static Button IconButton(string icon, string name, Action click)
        {
            var button = new Button { Content = icon, ToolTip = name };
            button.SetResourceReference(FrameworkElement.StyleProperty, "IconButton");
            AutomationProperties.SetName(button, name);
            button.Click += (_, _) => click();
            return button;
        }

        public static CheckBox Switch(bool on, Action<bool> flip)
        {
            var box = new CheckBox { IsChecked = on };
            box.SetResourceReference(FrameworkElement.StyleProperty, "Switch");
            // Not Click: a screen reader toggles without one.
            box.Checked += (_, _) => flip(true);
            box.Unchecked += (_, _) => flip(false);
            return box;
        }

        /// <summary>Rows in one card with a line between them.</summary>
        public static Border Card(params UIElement[] rows)
        {
            var stack = new StackPanel();
            foreach (var row in rows)
            {
                if (stack.Children.Count > 0) stack.Children.Add(Line());
                stack.Children.Add(row);
            }
            var card = new Border { Child = stack, Padding = new(0) };
            card.SetResourceReference(FrameworkElement.StyleProperty, "Card");
            return card;
        }

        public static Rectangle Line()
        {
            var line = new Rectangle { Height = 1, SnapsToDevicePixels = true };
            line.SetResourceReference(Shape.FillProperty, "DividerStrokeColorDefaultBrush");
            return line;
        }

        public static StackPanel Across(double gap, params UIElement[] parts)
        {
            var line = new StackPanel { Orientation = Orientation.Horizontal };
            foreach (var part in parts)
            {
                if (part is FrameworkElement e && line.Children.Count > 0) e.Margin = new(gap, e.Margin.Top, e.Margin.Right, e.Margin.Bottom);
                line.Children.Add(part);
            }
            return line;
        }

        /// <summary>What stands for a class: a dot in its colour, or the icon that was picked for it.</summary>
        public static FrameworkElement Dot(string? cls, double size = 10) => ClassIcons.Mark(cls, size);

        public static Ellipse ColourDot(Brush colour, double size = 10) => new() { Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center, Fill = colour };

        public static T Named<T>(this T element, string name) where T : DependencyObject { AutomationProperties.SetName(element, name); return element; }
        public static T At<T>(this T element, int column = 0, int row = 0) where T : UIElement { Grid.SetColumn(element, column); Grid.SetRow(element, row); return element; }
        public static T With<T>(this T element, Thickness margin) where T : FrameworkElement { element.Margin = margin; return element; }

        /// <summary>Runs `fill` on the window's thread now and after every such event, as long as the element is on screen.</summary>
        public static void Live(this FrameworkElement element, Action<Action> add, Action<Action> remove, Action fill)
        {
            var waits = false;
            void Changed()
            {
                if (waits) return;   // ten events at once are one redraw
                waits = true;
                element.Dispatcher.BeginInvoke(() => { waits = false; if (element.IsLoaded) fill(); });
            }
            element.Loaded += (_, _) => { add(Changed); fill(); };
            element.Unloaded += (_, _) => remove(Changed);
        }
    }

    /// <summary>One colour for each class, the same everywhere. Red (recording) and orange (Lectern itself) are left out.</summary>
    public static class ClassColours
    {
        public static readonly (string Name, uint Light, uint Dark)[] Palette =
        [
            ("Blue", 0xFF2574DB, 0xFF5AA2FF), ("Green", 0xFF2A8F50, 0xFF4CC57C), ("Purple", 0xFF8450CF, 0xFFB48CFF), ("Teal", 0xFF138A94, 0xFF3FC4CF),
            ("Pink", 0xFFCB3F80, 0xFFFF7DB4), ("Gold", 0xFF9A7400, 0xFFE2B93B), ("Indigo", 0xFF4C55C9, 0xFF8D96FF), ("Brown", 0xFF8F6239, 0xFFD0A077),
            ("Graphite", 0xFF5B6675, 0xFFA3AFBF),
        ];
        public static WindowState State { get; set; } = new();
        public static event Action? Changed;

        /// <summary>A class not seen before takes the colour used least.</summary>
        public static int Index(string cls)
        {
            if (State.ClassColours.TryGetValue(cls, out var i) && i >= 0 && i < Palette.Length) return i;
            i = Enumerable.Range(0, Palette.Length).MinBy(n => State.ClassColours.Values.Count(v => v == n));
            State.ClassColours[cls] = i;
            State.AutomaticColours.Add(cls);
            State.Save();
            return i;
        }

        public static void Set(string cls, int index)
        {
            State.ClassColours[cls] = index;
            State.AutomaticColours.Remove(cls);
            State.Save();
            Changed?.Invoke();
        }

        /// <summary>An icon changed: whoever draws a class draws it again.</summary>
        internal static void Repaint() => Changed?.Invoke();

        public static Color Color(string? cls)
        {
            if (Theme.HighContrast) return SystemColors.WindowTextColor;
            if (string.IsNullOrEmpty(cls)) return Theme.Rgb(Theme.Dark ? 0xFF8A8A8A : 0xFF8A8A8A);
            var (_, light, dark) = Palette[Index(cls)];
            return Theme.Rgb(Theme.Dark ? dark : light);
        }

        public static Brush Of(string? cls, double opacity = 1) => Theme.Brush(Color(cls), opacity);
    }
}
