// The Fluent theme with Lectern's own warm accent instead of the one from Windows' settings, and the colours that mean
// something: recording, marks, students. A contrast theme keeps every colour the user chose.
using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;

namespace Lectern.App;

public static class Theme
{
    public static bool Dark { get; private set; }
    public static bool HighContrast => SystemParameters.HighContrast;
    /// <summary>After the colours changed. Whatever draws by itself draws again.</summary>
    public static event Action? Changed;
    /// <summary>Text that slides or fades is off when Windows' animation effects are.</summary>
    public static bool Motion => PretendMotion ?? SystemParameters.ClientAreaAnimation;
    /// <summary>For pictures: a server has its animations off.</summary>
    public static bool? PretendMotion { get; set; }

    private static readonly string[] fills =
    [
        "AccentFillColorDefaultBrush", "AccentButtonBackground", "CalendarViewSelectedBackground", "CalendarViewSelectedBorderBrush",
        "CalendarViewTodayBackground", "CheckBoxCheckBackgroundFillIndeterminate", "CheckBoxCheckBackgroundFillChecked",
        "CheckBoxCheckBackgroundStrokeIndeterminate", "CheckBoxCheckBackgroundStrokeChecked", "ComboBoxBorderBrushFocused",
        "ComboBoxItemPillFillBrush", "DatePickerBorderBrushFocused", "ListViewItemPillFillBrush", "NavigationViewSelectionIndicatorForeground",
        "ProgressBarForeground", "ProgressRingForegroundThemeBrush", "RadioButtonOuterEllipseCheckedStroke",
        "RadioButtonOuterEllipseCheckedStrokePointerOver", "RadioButtonCheckOuterEllipseCheckedStrokePressed", "RadioButtonOuterEllipseCheckedFill",
        "SliderThumbBackground", "TextControlFocusedBorderBrush", "ToggleButtonBackgroundChecked", "ToggleSwitchStrokeOn", "ToggleSwitchFillOn",
        "TreeViewItemSelectionIndicatorForeground", "DatePickerFocusedBorderBrush", "SystemFillColorAttentionBrush",
        "AccentFillColorSelectedTextBackgroundBrush", "TextControlSelectionHighlightColor", "AccentControlElevationBorderBrush", "AccentButtonBorderBrush", "InfoBarInformationalSeverityIconBackground",
    ];
    private static readonly string[] hovers =
    [
        "AccentFillColorSecondaryBrush", "AccentButtonBackgroundPointerOver", "CheckBoxCheckBackgroundFillIndeterminatePointerOver",
        "CheckBoxCheckBackgroundFillCheckedPointerOver", "CheckBoxCheckBackgroundStrokeIndeterminatePointerOver",
        "CheckBoxCheckBackgroundStrokeCheckedPointerOver", "RadioButtonCheckOuterEllipseCheckedFillPointerOver", "SliderThumbBackgroundPointerOver",
        "ToggleButtonBackgroundCheckedPointerOver", "ToggleSwitchStrokeOnPointerOver", "ToggleSwitchFillOnPointerOver",
    ];
    private static readonly string[] presses =
    [
        "AccentFillColorTertiaryBrush", "AccentButtonBackgroundPressed", "CheckBoxCheckBackgroundFillIndeterminatePressed",
        "CheckBoxCheckBackgroundFillCheckedPressed", "CheckBoxCheckBackgroundStrokeIndeterminatePressed",
        "CheckBoxCheckBackgroundStrokeCheckedPressed", "RadioButtonCheckOuterEllipseCheckedFillPressed", "ToggleButtonBackgroundCheckedPressed",
    ];
    private static readonly string[] texts =
    [
        "AccentTextFillColorPrimaryBrush", "AccentTextFillColorSecondaryBrush", "AccentTextFillColorTertiaryBrush", "HyperlinkForeground",
        "HyperlinkForegroundPointerOver", "HyperlinkButtonForeground", "HyperlinkButtonForegroundPointerOver", "HyperlinkButtonForegroundPressed",
    ];

    /// <summary>Lectern's own names: light, dark, and in a contrast theme the system colour.</summary>
    private static readonly (string Name, uint Light, uint Dark, Func<Color> Contrast)[] own =
    [
        ("RecordBrush", 0xFFC42B1C, 0xFFE5484D, () => SystemColors.HighlightColor),
        ("RecordHoverBrush", 0xFFB02618, 0xFFEC5D5E, () => SystemColors.HighlightColor),
        ("OnRecordBrush", 0xFFFFFFFF, 0xFFFFFFFF, () => SystemColors.HighlightTextColor),
        ("RecordTextBrush", 0xFFC42B1C, 0xFFFF8F88, () => SystemColors.WindowTextColor),
        ("MattersBrush", 0xFF7C3AED, 0xFFB794F6, () => SystemColors.WindowTextColor),
        ("MattersBackBrush", 0x147C3AED, 0x24B794F6, () => SystemColors.WindowColor),
        ("DidntFollowBrush", 0xFF9A5B00, 0xFFF0B45A, () => SystemColors.WindowTextColor),
        ("DidntFollowBackBrush", 0x189A5B00, 0x22F0B45A, () => SystemColors.WindowColor),
        ("DeadlineBrush", 0xFFB3261E, 0xFFFF8A80, () => SystemColors.WindowTextColor),
        ("DeadlineBackBrush", 0x14B3261E, 0x22FF8A80, () => SystemColors.WindowColor),
        ("StudentBrush", 0xFF1D5FBF, 0xFF8AB8FF, () => SystemColors.WindowTextColor),
        ("StudentBackBrush", 0x121D5FBF, 0x1C8AB8FF, () => SystemColors.WindowColor),
        ("SaidBackBrush", 0x40F97316, 0x66F97316, () => SystemColors.HighlightColor),
        ("FoundBackBrush", 0x66FACC15, 0x59CA8A04, () => SystemColors.HighlightColor),
        // A picked row has texts in colours of their own, so high contrast frames it instead of filling it.
        ("SelectedBackBrush", 0x14C2410C, 0x24FF9A5C, () => SystemColors.WindowColor),
        ("SelectedLineBrush", 0x00000000, 0x00000000, () => SystemColors.HighlightColor),
        ("SelectedTextBrush", 0xE4000000, 0xFFFFFFFF, () => SystemColors.WindowTextColor),
        ("PaneBrush", 0xFFFBFBFB, 0xFF272727, () => SystemColors.WindowColor),
        ("PaneSolidBrush", 0xFFF3F3F3, 0xFF202020, () => SystemColors.WindowColor),
    ];

    /// <summary>Follow Windows from now on.</summary>
    public static void Follow(Application app)
    {
        app.ThemeMode = ThemeMode.System;
        AddStyles(app);
        Paint(app, SystemDark());
        SystemEvents.UserPreferenceChanged += (_, e) =>
        {
            if (e.Category is not (UserPreferenceCategory.General or UserPreferenceCategory.Color or UserPreferenceCategory.Accessibility or UserPreferenceCategory.VisualStyle)) return;
            // WPF changes its own dictionary in the same message; ours goes on top after it.
            app.Dispatcher.BeginInvoke(() => Paint(app, SystemDark()));
        };
    }

    public static void Set(Application app, bool dark)
    {
        app.ThemeMode = dark ? ThemeMode.Dark : ThemeMode.Light;
        AddStyles(app);
        Paint(app, dark);
    }

    /// <summary>After the Fluent theme, on which they build.</summary>
    private static void AddStyles(Application app)
    {
        var source = new Uri("pack://application:,,,/Lectern;component/Styles.xaml");
        if (app.Resources.MergedDictionaries.All(d => d.Source != source)) app.Resources.MergedDictionaries.Add(new ResourceDictionary { Source = source });
    }

    private static bool SystemDark() =>
        Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is 0;

    private static void Paint(Application app, bool dark)
    {
        Dark = dark;
        var r = app.Resources;
        foreach (var (name, light, darkColor, contrast) in own)
            r[name] = Brush(HighContrast ? contrast() : Rgb(dark ? darkColor : light));
        var accent = Rgb(dark ? 0xFFFF9A5C : 0xFFC2410C);
        foreach (var (names, opacity) in new[] { (fills, 1.0), (hovers, 0.9), (presses, 0.8) })
            foreach (var name in names)
                if (HighContrast) r.Remove(name); else r[name] = Brush(accent, opacity);
        // A field that has the focus: the accent below, a thin line around the rest.
        foreach (var name in new[] { "TextControlElevationBorderFocusedBrush", "TextControlBorderBrushFocused" })
        {
            if (HighContrast) { r.Remove(name); continue; }
            var line = new LinearGradientBrush
            {
                MappingMode = BrushMappingMode.Absolute, EndPoint = new(0, 2), RelativeTransform = new ScaleTransform(1, -1, 0, 0.5),
                GradientStops = { new(accent, 1), new(Rgb(dark ? 0x12FFFFFFu : 0x0F000000u), 1) },
            };
            line.Freeze();
            r[name] = line;
        }
        foreach (var name in texts)
            if (HighContrast) r.Remove(name); else r[name] = Brush(Rgb(dark ? 0xFFFFB287 : 0xFFA8380A));
        // Mica shows through where Windows draws it. Everywhere else the window has a colour of its own.
        r["WindowBackBrush"] = Mica ? Brushes.Transparent : r["PaneSolidBrush"];
        Changed?.Invoke();
    }

    /// <summary>For pictures: they are drawn without the desktop behind the window.</summary>
    public static bool NoMica { get; set; }
    private static bool Mica => !NoMica && !HighContrast && Environment.OSVersion.Version.Build >= 22621
        && Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "EnableTransparency", 1) is not 0;

    public static Color Rgb(uint argb) => Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb);

    public static SolidColorBrush Brush(Color color, double opacity = 1)
    {
        var brush = new SolidColorBrush(color) { Opacity = opacity };
        brush.Freeze();
        return brush;
    }

    public static Brush Get(string name) => Application.Current.TryFindResource(name) as Brush ?? Brushes.Gray;
}
