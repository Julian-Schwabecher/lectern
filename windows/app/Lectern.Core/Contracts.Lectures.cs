// What somebody does with lectures that are there: correct them, name who speaks, add slides, hand them over, and
// bring in those of another app.
namespace Lectern.Core;

public sealed partial record Lecture
{
    /// <summary>Another recording of a lecture that is listed too.</summary>
    public bool Second { get; init; }
    /// <summary>Text from another app: no draft, and no final version follows.</summary>
    public bool Imported { get; init; }
    /// <summary>What the engine thinks of the sound: good, fair or poor.</summary>
    public string? Quality { get; init; }
}

public sealed partial record Turn
{
    /// <summary>Its place among all turns of the file. An edit names it, chapters and slides too.</summary>
    public int Index { get; init; }
    /// <summary>What Lectern itself calls this voice, when somebody gave it a name.</summary>
    public string? Label { get; init; }
    public string Own => Label ?? Speaker;
    /// <summary>The text exactly as it stands in the file.</summary>
    public string Stored { get; init; } = "";
    /// <summary>What Lectern heard, when somebody corrected it.</summary>
    public string? Was { get; init; }
}

/// <summary>A correction that the accurate version had no place for.</summary>
public sealed record UnplacedText(double Time, string Heard, string Said);

public sealed partial record Transcript
{
    /// <summary>The id in the file, or null in one from before there were ids.</summary>
    public string? Id { get; init; }
    public string Language { get; init; } = "en";
    public IReadOnlyList<string> UnplacedNames { get; init; } = [];
    public IReadOnlyList<UnplacedText> UnplacedTexts { get; init; } = [];
    /// <summary>The names of the PDF and PowerPoint files that were added to it.</summary>
    public IReadOnlyList<string> Decks { get; init; } = [];
}

/// <summary>Problem is for the person who made the edit, and null when it is saved.</summary>
public sealed record EditAnswer(string? Problem)
{
    public bool Ok => Problem is null;
}

/// <summary>One of a lecture's files: "Recording", "Notes", "Subtitles", "Course copy".</summary>
public sealed record LectureFile(string Title, string Path);

public partial interface ILibrary
{
    /// <summary>Gives the paragraph another text, in the transcript, the subtitles and the JSON.</summary>
    Task<EditAnswer> CorrectAsync(Transcript open, Turn turn, string text);
    /// <summary>"" is Lectern's own label again. `all`: other voices with the same name get it too.</summary>
    Task<EditAnswer> NameSpeakerAsync(Transcript open, Turn turn, string name, bool all);
    /// <summary>The notice about what could not be placed was read. `kind`: "name" or "text".</summary>
    Task<EditAnswer> ForgetUnplacedAsync(Transcript open, string kind);

    /// <summary>What there is of it on the disk, the transcript first.</summary>
    IReadOnlyList<LectureFile> FilesOf(Lecture lecture);

    /// <summary>Copies them beside the recording and puts their markers into the transcript. Throws with a text to show.</summary>
    Task AddSlidesAsync(Lecture lecture, IReadOnlyList<string> decks);
    /// <summary>Into the Recycle Bin.</summary>
    Task RemoveSlidesAsync(Lecture lecture);

    /// <summary>What an import of these files and folders would bring in. Changes nothing. Throws with a text to show.</summary>
    Task<TransferPlan> PreviewImportAsync(IReadOnlyList<string> paths, string source);
    /// <summary>Imports what the plan does not skip, paired as it says. Throws with a text to show when nothing was tried.</summary>
    Task<TransferReport> ImportPlanAsync(IReadOnlyList<string> paths, TransferPlan plan, string? toClass);
}

public partial interface IRecorder
{
    /// <summary>The slides added to the recording that is running.</summary>
    IReadOnlyList<string> Slides => [];
    /// <summary>A PDF or PowerPoint, copied beside the sound. Throws with a text to show.</summary>
    Task AddSlidesAsync(IReadOnlyList<string> decks) => Task.CompletedTask;
}

/// <summary>Whether a word is in a dictionary. Null: there is none for this language here.</summary>
public interface ISpelling
{
    bool? Knows(string word, string language);
    /// <summary>The languages of this Windows, "en" and "de", the first one first.</summary>
    IReadOnlyList<string> Languages { get; }
}

public sealed partial record Services
{
    /// <summary>Null where there is no dictionary: then no word is offered to a word list.</summary>
    public ISpelling? Spelling { get; init; }
}
