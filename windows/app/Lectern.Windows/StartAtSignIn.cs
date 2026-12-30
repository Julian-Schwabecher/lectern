using Microsoft.Win32;

namespace Lectern.Windows;

/// <summary>The value `Lectern` of the user's Run key. Setup takes it away with the app.</summary>
static class StartAtSignIn
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run", Value = "Lectern";

    public static void Set(bool on, string exe)
    {
        using var key = Registry.CurrentUser.CreateSubKey(Key);
        var command = $"\"{exe}\" --background";
        if (!on) key.DeleteValue(Value, throwOnMissingValue: false);
        else if (key.GetValue(Value) as string != command) key.SetValue(Value, command);
    }
}
