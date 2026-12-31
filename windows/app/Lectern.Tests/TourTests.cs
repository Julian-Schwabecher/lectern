using Lectern.Core;
using Xunit;

public class TourTests
{
    static string Detail(int scene, TourFacts facts) => Tour.Of(scene, facts).Detail;

    [Fact]
    public void Every_scene_has_words_and_no_dashes()
    {
        TourFacts[] all = [new(), new() { HasClasses = true, Pictures = true }, new() { Reminders = false, Overnight = false, OnlyOnPower = true }, new() { NightStart = 3, NightEnd = 3, Better = false, Wake = true }];
        foreach (var facts in all)
            for (var scene = 0; scene < Tour.Count; scene++)
            {
                var copy = Tour.Of(scene, facts);
                foreach (var text in new[] { copy.Title, copy.Detail, copy.Picture })
                {
                    Assert.NotEqual("", text);
                    Assert.DoesNotContain('—', text);
                    Assert.DoesNotContain("Mac", text);
                    Assert.DoesNotContain("menu bar", text);
                }
            }
    }

    [Fact]
    public void The_timetable_names_only_what_can_be_read()
    {
        Assert.DoesNotContain("screenshot", Detail(Tour.Schedule, new() { Pictures = false }));
        Assert.DoesNotContain("PDF", Tour.Of(Tour.Schedule, new() { Pictures = false }).Picture);
        Assert.Contains("screenshot or a PDF", Detail(Tour.Schedule, TourFacts.From(new Settings(), false)));
        Assert.Contains("10 minutes into a class", Detail(Tour.Schedule, new()));
        Assert.Contains("5 minutes into a class", Detail(Tour.Schedule, TourFacts.From(new Settings { ReminderMinutes = 5 }, false)));
        Assert.Contains("when a class starts", Detail(Tour.Schedule, TourFacts.From(new Settings { ReminderMinutes = 0 }, false)));
    }

    [Fact]
    public void A_reminder_that_is_off_is_not_promised()
    {
        var copy = Tour.Of(Tour.Schedule, new() { Reminders = false });
        Assert.Contains("With Remind me to record on", copy.Detail);
        Assert.DoesNotContain("notification", copy.Picture);
    }

    [Fact]
    public void A_draft_that_waits_for_power_says_so()
    {
        Assert.DoesNotContain("plugged in", Detail(Tour.Draft, new()));
        Assert.Contains("waits until this PC is plugged in", Detail(Tour.Draft, new() { OnlyOnPower = true }));
    }

    [Fact]
    public void Overnight_follows_the_settings()
    {
        var off = TourFacts.From(new Settings(), false);
        Assert.False(off.Overnight);
        Assert.Contains("This is off now", Detail(Tour.Overnight, off));
        Assert.Contains("Settings, under Transcription", Detail(Tour.Overnight, off));

        var on = TourFacts.From(new Settings { AccurateModel = "cohere2", NightStart = 22, NightEnd = 6, WakeAtNight = true }, true);
        Assert.True(on is { Overnight: true, Better: true, HasClasses: true });
        Assert.Contains("Between 22:00 and 6:00", Detail(Tour.Overnight, on));
        Assert.Contains("wakes this PC", Detail(Tour.Overnight, on));
        Assert.Contains("Run now", Detail(Tour.Overnight, on with { NightStart = 6 }));

        var same = TourFacts.From(new Settings { AccurateModel = "cohere-nano" }, false);
        Assert.False(same.Better);
        Assert.Equal("A second look overnight", Tour.Of(Tour.Overnight, same).Title);
    }
}
