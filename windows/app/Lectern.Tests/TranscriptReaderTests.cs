using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

public sealed class TranscriptReaderTests : IDisposable
{
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    [Fact]
    public async Task Reads_turns_words_marks_chapters_and_slides()
    {
        box.Put("Transcripts/t.json", """
            {"schema_version": 1, "status": "accurate", "duration": 60, "turns": [
              {"speaker": "Instructor", "start": 0.125, "end": 4, "text": "Limits, then.",
               "words": [{"text": "Limits,", "start": 0.1234567, "end": 1}, {"text": "then.", "start": 1.5}]},
              {"speaker": "Speaker 2", "start": 5, "end": 6, "text": "", "words": null},
              {"speaker": "Speaker 2", "start": 7, "end": 9, "text": "what was it", "kept_draft": true, "words": [{"text": "what", "start": 7, "end": 7.2}]}
             ],
             "marks": [{"t": 8, "label": "didn't follow"}, {"t": 2, "label": "deadline"}],
             "chapters": [{"turn": 2, "start": 7, "heading": "Questions"}],
             "slides": [{"turn": 2, "marker": "Slides: 4"}, {"turn": 99, "marker": "Slides: 5"}]}
            """);
        var library = await box.Open();

        var read = library.Open(library.Lectures.Single());

        Assert.Equal(LectureState.Final, read.Lecture.State);
        Assert.Equal(2, read.Turns.Count);
        Assert.Equal(0.1234567, read.Turns[0].Words[0].Start);
        Assert.Equal(new Word("then.", 1.5, 1.5, false), read.Turns[0].Words[1]);
        Assert.Equal("[unclear] what was it", read.Turns[1].Text);
        Assert.True(read.Turns[1].Words[0].Uncertain);
        Assert.Equal(["deadline", "didn't follow"], read.Marks.Select(m => m.Label));
        Assert.Equal(new TimedNote(7, "Questions"), read.Chapters.Single());
        Assert.Equal([7, 0], read.Slides.Select(s => s.Time));
        Assert.Null(read.NotesMarkdown);
    }

    [Fact]
    public async Task Takes_a_file_from_before_the_format_had_a_version()
    {
        box.Put("Transcripts/2026-09-01 Old.json", "\uFEFF" + """{"turns": [{"text": "only this"}], "duration": "long", "class": 3}""");
        var library = await box.Open();

        var read = library.Open(library.Lectures.Single());

        Assert.Equal(("Speaker", "only this"), (read.Turns[0].Speaker, read.Turns[0].Text));
        Assert.Empty(read.Turns[0].Words);
        Assert.Equal(TimeSpan.Zero, read.Lecture.Duration);
    }
}
