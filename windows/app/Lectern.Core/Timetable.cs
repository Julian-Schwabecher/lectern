namespace Lectern.Core;

/// <summary>What the recorder asks about classes: which one is on, and which folder a recording belongs to.</summary>
public interface ITimetable
{
    /// <summary>The class or event that is on, as `slotOnNow` on the Mac.</summary>
    ClassSlot? OnNow(DateTime now);
    /// <summary>The slot of the class somebody picked by hand, as `slotForRecording` on the Mac.</summary>
    ClassSlot? ForRecording(string className, DateTime now);
    /// <summary>A recording that started then is of this slot (`recordingStartLinesUp`).</summary>
    bool LinesUp(DateTime start, ClassSlot slot);
    /// <summary>A one-off made before, or an event on the timetable, and no class (`namesEvent`).</summary>
    bool IsEvent(string name);
    /// <summary>Writes Vocab\name.txt with @noclass unless it is there (`ensureEventVocab`).</summary>
    void EnsureEvent(string name);
    /// <summary>Writes Vocab\name.txt for a class of the timetable with its first recording. True when there is none
    /// because its lectures are filed under another class (`isElsewhere` and `ensureClassVocab`).</summary>
    bool EnsureClass(string name, string? course);
    /// <summary>The recording that is running, or null: its class is not missed, and nothing asks to record it.</summary>
    void RecordingIs(DateTime? startedAt, string? name, ClassSlot? slot);
}

/// <summary>Without a timetable a recording is named from what is said in it.</summary>
public sealed class NoTimetable : ITimetable
{
    public ClassSlot? OnNow(DateTime now) => null;
    public ClassSlot? ForRecording(string className, DateTime now) => null;
    public bool LinesUp(DateTime start, ClassSlot slot) => false;
    public bool IsEvent(string name) => false;
    public void EnsureEvent(string name) { }
    public bool EnsureClass(string name, string? course) => false;
    public void RecordingIs(DateTime? startedAt, string? name, ClassSlot? slot) { }
}
