using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App;

// What the window and the notification area make of a recording.
public static partial class UiTest
{
    private static IEnumerable<UiCase> RecordingCases =>
    [
        new("tray-recorder", async s =>
        {
            using var tray = new Tray(s.Window);
            void Is(RecorderState state, string? warning, string what) => s.Check(tray.Shows == (state, warning), what);
            await Hear(s, RecorderState.Starting, 0);
            await Hear(s, RecorderState.Recording, 1);
            Is(RecorderState.Recording, null, "it records");
            await Hear(s, RecorderState.Recording, 2, "Is it muted?");
            Is(RecorderState.Recording, "Is it muted?", "the warning");
            await Hear(s, RecorderState.Recording, 3);
            Is(RecorderState.Recording, null, "the warning is over");
            await Hear(s, RecorderState.Recording, 4, "Is it muted?");
            Is(RecorderState.Recording, "Is it muted?", "the same warning again");
            await Hear(s, RecorderState.Saving, 4);
            await Hear(s, RecorderState.Idle, 0);
            Is(RecorderState.Idle, null, "it is over");
        }),
    ];

    /// <summary>From another thread, as the recorder does it.</summary>
    private static async Task Hear(Stage s, RecorderState state, double seconds, string? warning = null, double level = 0.5)
    {
        await Task.Run(() => s.Fakes.Recorder.Set(new(state, "Physics", TimeSpan.FromSeconds(seconds), level, warning)));
        await Stage.Settle();
    }
}
