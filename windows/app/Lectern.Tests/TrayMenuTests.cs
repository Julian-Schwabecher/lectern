using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

public class TrayMenuTests
{
    [Fact]
    public void NothingSavedIsTheUsualMenu()
    {
        Assert.Equal(TrayMenu.Commands.Select(c => c.Id), TrayMenu.Members(""));
        Assert.Equal("stop", TrayMenu.Shown("", true)[0]);
        Assert.DoesNotContain("record", TrayMenu.Shown("", true));
        Assert.DoesNotContain("stop", TrayMenu.Shown("", false));
        Assert.Empty(TrayMenu.Palette(null));
    }

    [Fact]
    public void UnknownIdsGoAndStopAndQuitStay()
    {
        Assert.Equal(["stop", "record", "quit"], TrayMenu.Members(" record, nonsense,record"));
        Assert.Equal(TrayMenu.Members(""), TrayMenu.Members("nonsense"));
    }

    [Fact]
    public void RemoveAndAdd()
    {
        var without = TrayMenu.Remove("", "oneOff");
        Assert.DoesNotContain("oneOff", TrayMenu.Members(without));
        Assert.Equal(["oneOff"], TrayMenu.Palette(without));
        var back = TrayMenu.Members(TrayMenu.Add(without, "oneOff"));
        Assert.Equal(["oneOff", "quit"], back.TakeLast(2));
        Assert.Equal("", TrayMenu.Remove("", "stop"));
        Assert.Equal("", TrayMenu.Remove("", "quit"));
        Assert.Equal(without, TrayMenu.Add(without, "nonsense"));
    }

    [Fact]
    public void MoveLeavesTheOtherStateInPlace()
    {
        var moved = TrayMenu.Move("", "open", recording: false, by: -1);
        Assert.Equal(["record", "systemAudio", "class", "oneOff", "open", "problem", "settings", "guide", "quit"], TrayMenu.Shown(moved, false));
        var before = TrayMenu.Members("");
        var after = TrayMenu.Members(TrayMenu.Move("", "record", false, 1));
        Assert.Equal(before.ToList().IndexOf("markFollow"), after.ToList().IndexOf("markFollow"));
        Assert.Equal("systemAudio", after[1]);
        Assert.Equal("record", after[2]);
        Assert.Equal("", TrayMenu.Move(TrayMenu.Move("", "record", false, 1), "record", false, -1));
        Assert.Equal("", TrayMenu.Move("", "record", false, -1));
        Assert.Equal("", TrayMenu.Move("", "record", true, 1));
    }

    [Fact]
    public void AnUnknownIconIsTheAppIcon()
    {
        Assert.Equal("app", TrayMenu.Icon("x"));
        Assert.Equal("waveform", TrayMenu.Icon("waveform"));
    }
}
