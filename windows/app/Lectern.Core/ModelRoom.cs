namespace Lectern.Core;

public enum Room { Unknown, Fits, Tight, TooBig }

/// <summary>Whether this PC has the memory for a model, as the Mac's modelRoom says it: with under 4 GB left beside it, it is
/// too big, under 6 GB is tight. Advice only: nothing keeps anybody from using it.</summary>
public static class ModelRoom
{
    public static Room Of(ModelChoice model, double memoryGb)
    {
        if (model.OnCard || model.MemoryGb <= 0 || memoryGb <= 0) return Room.Unknown;
        // Windows gives a 16 GB PC 15.7: what the firmware keeps is no less memory for the user.
        var free = Math.Ceiling(memoryGb) - model.MemoryGb;
        return free < 4 ? Room.TooBig : free < 6 ? Room.Tight : Room.Fits;
    }
}
