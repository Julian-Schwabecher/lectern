using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

public class TypedTests
{
    static Turn Say(string stored, string? shown = null) => new("Instructor", 10, 20, shown ?? stored, []) { Stored = stored };

    [Fact]
    public void A_paragraph_takes_its_own_words_of_a_long_turn()
    {
        var typed = Typed.Of(Say("one two  three\nfour five"), 2, 4, 12);
        Assert.Equal("three four", typed.Text);
        Assert.False(typed.Changed);
        Assert.Equal("one two 3 and 4 five", (typed with { Text = " 3 and\r\n4 " }).Whole);
        Assert.True((typed with { Text = "3 4" }).Changed);
        Assert.False((typed with { Text = "three  four " }).Changed);
    }

    [Fact]
    public void The_mark_that_only_the_page_writes_is_not_saved()
    {
        var typed = Typed.Of(Say("fury a series", "[unclear] fury a series"), 0, 4, 10);
        Assert.Equal("fury a series", typed.Text);
        Assert.Equal("Fourier series", (typed with { Text = "Fourier series" }).Whole);
        // One that is in the file is.
        Assert.Equal("[unclear] a", Typed.Of(Say("[unclear] a"), 0, 2, 10).Text);
    }

    [Fact]
    public void A_turn_needs_a_word()
    {
        var one = Typed.Of(Say("[unclear] so"), 0, 2, 10);
        Assert.False((one with { Text = " " }).Says);
        Assert.False((one with { Text = "[unclear]" }).Says);
        Assert.True((Typed.Of(Say("a b c"), 0, 2, 10) with { Text = "" }).Says);
    }

    [Theory]
    [InlineData("a b c d e f", "a B1 B2 c d e f", 4, 6, "e f")]       // changed before it
    [InlineData("a b c d e f", "a b c d e", 0, 2, "a b")]             // behind it
    [InlineData("a b c d e f", "a x y z d e f", 1, 3, "x y z")]       // in it
    [InlineData("a b c d e f", "a f", 2, 4, "")]                       // all of it is gone
    [InlineData("a b c", "x", 0, 3, "x")]
    [InlineData("a a a a", "a a a", 2, 4, "a")]                        // which of them went cannot be told
    public void What_is_typed_keeps_its_place_when_the_turn_changes(string before, string now, int from, int to, string where)
    {
        var old = Say(before);
        var moved = (Typed.Of(old, from, to, 10) with { Text = "typed" }).After(old, Say(now));
        Assert.Equal(where, moved.Before);
        Assert.Equal("typed", moved.Text);
        Assert.Equal(now, moved.Turn.Stored);
        _ = moved.Whole;
    }

    [Fact]
    public void Another_turn_is_not_moved()
    {
        var typed = Typed.Of(Say("a b"), 0, 1, 10);
        Assert.Same(typed, typed.After(Say("a c"), Say("d")));
    }
}
