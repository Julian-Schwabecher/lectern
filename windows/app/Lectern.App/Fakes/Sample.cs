// Made-up lectures: no real class, person or recording is in here.
using Lectern.Core;

namespace Lectern.App.Fakes;

public static class Sample
{
    public static readonly string[] Classes = ["Calculus", "Physics", "Linear Algebra", "Programming", "Economics", "Philosophy"];

    public static readonly ClassTime[] Times =
    [
        T("Calculus", DayOfWeek.Monday, 14, 50, "Hall 1130"), T("Calculus", DayOfWeek.Tuesday, 14, 50, "Hall 1130"), T("Calculus", DayOfWeek.Thursday, 14, 50, "Hall 1130"),
        T("Physics", DayOfWeek.Monday, 11, 50, "Science 203"), T("Physics", DayOfWeek.Wednesday, 11, 50, "Science 203"),
        T("Physics", DayOfWeek.Friday, 15, 110, "Lab 4", "Lab"),
        T("Linear Algebra", DayOfWeek.Tuesday, 9, 50, "Hall 1050"), T("Linear Algebra", DayOfWeek.Friday, 9, 50, "Hall 1050"),
        T("Programming", DayOfWeek.Tuesday, 10, 50, "Online"), T("Programming", DayOfWeek.Wednesday, 14, 50, "Online"),
        T("Economics", DayOfWeek.Friday, 13, 50, "West 120"), T("Economics", DayOfWeek.Wednesday, 16, 50, "West 120", "Tutorial"),
        T("Philosophy", DayOfWeek.Thursday, 16, 80, "Library Annex"),
    ];
    private static ClassTime T(string cls, DayOfWeek day, int hour, int minutes, string room, string kind = "Lecture") =>
        new(cls, day, new(hour, 10), new TimeOnly(hour, 10).AddMinutes(minutes), room, kind, new(2026, 9, 7), new(2026, 12, 9));

    public static readonly Job[] Jobs =
    [
        new("Rolling without slipping", JobStage.Draft, 0.62, "Writing down what was said, 30 of 48 minutes"),
        new("The squeeze theorem", JobStage.Accurate, 0.2, "Listening again on your graphics card"),
        new("Limits and continuity", JobStage.Waiting, null, "For the accurate pass, tonight after 1:00"),
        new("Guest talk 2026-10-09", JobStage.Failed, null, "The file has no sound in it."),
    ];

    /// <summary>The newest first. Ages in days before Clock.Today.</summary>
    public static IEnumerable<Lecture> Lectures()
    {
        (string Title, string? Class, int Days, int Hour, int Minutes, LectureState State)[] all =
        [
            ("Rolling without slipping", "Physics", 0, 11, 48, LectureState.Draft),
            ("The squeeze theorem", "Calculus", 1, 14, 49, LectureState.Final),
            ("Recursion and the call stack", "Programming", 1, 10, 51, LectureState.Final),
            ("Price elasticity of demand", "Economics", 5, 13, 47, LectureState.Final),
            ("Change of basis and eigenvectors", "Linear Algebra", 5, 9, 50, LectureState.Final),
            ("Descartes and the method of doubt", "Philosophy", 6, 16, 72, LectureState.Final),
            ("Limits and continuity", "Calculus", 6, 14, 49, LectureState.Draft),
            ("Conservative forces and potential energy", "Physics", 7, 11, 48, LectureState.Final),
            ("Career evening, questions about internships", null, 8, 18, 95, LectureState.Final),
            ("Loops and invariants", "Programming", 14, 14, 50, LectureState.Final),
            ("Supply, demand and equilibrium", "Economics", 19, 13, 46, LectureState.Final),
            ("Null space and rank", "Linear Algebra", 19, 9, 51, LectureState.Final),
            ("What is an argument?", "Philosophy", 27, 16, 78, LectureState.Final),
            ("Functions and their inverses", "Calculus", 34, 14, 121, LectureState.Final),
        ];
        return all.Select((x, i) =>
        {
            var at = Clock.Today.AddDays(-x.Days).AddHours(x.Hour).AddMinutes(10);
            var name = $"{at:yyyy-MM-dd HH.mm} {x.Class ?? "Unsorted"}";
            return new Lecture($"sample-{i}", x.Title, x.Class, at, TimeSpan.FromMinutes(x.Minutes), x.State,
                $@"C:\Users\Sam\Documents\Lectern\Transcripts\{x.Class ?? "Unsorted"}\{name}.json", $@"C:\Users\Sam\Documents\Lectern\Processed\{name}.m4a");
        });
    }

    private static readonly (double At, string Who, string Text)[] squeeze =
    [
        (2, "Instructor", "Okay, let's get started. Last time we finished the precise definition of a limit. Today we use it to prove something that looks obvious but is not. If f is squeezed between g and h, and both of them go to zero, then f has no choice and goes to zero as well."),
        (27, "Student 1", "Does it matter whether the inequality holds at the point itself, or only near it?"),
        (33, "Instructor", "Only near it. A limit never looks at the point itself."),
        (41, "Instructor", "The standard example is x squared times sine of one over x. Sine of one over x oscillates infinitely often as x goes to zero, so you cannot just plug in."),
        (64, "Instructor", "But its size is never more than one, so the whole product sits between minus x squared and x squared, and both of those go to zero. Write that inequality down. On the midterm I will ask you to justify each step."),
        (331, "Instructor", "Now the derivative of sine at zero is the same kind of limit. We want sine of x over x as x goes to zero, and again plugging in gives nothing."),
        (672, "Instructor", "Compare the two triangles with the sector between them. The small triangle has area one half sine x, the sector one half x, and the large triangle one half tangent x."),
        (785, "Student 2", "Why is the sector always between the two triangles?"),
        (793, "Instructor", "Because the small one is inside it and the large one contains it. Draw it once and you will not forget it."),
        (1164, "Instructor", "So the limit we were looking for is one. Divide by sine x, turn the fractions over, and the squeeze theorem does the rest."),
        (1300, "Instructor", "I will say this once more because people lose marks here every year: turning the fractions over also turns the inequalities around."),
        (1600, "Student 1", "Could we use L'Hôpital's rule there instead?"),
        (1606, "Instructor", "Not here. That rule needs the derivative of sine, and this limit is how we get it. It would be a circle."),
        (1678, "Instructor", "Cosine works the same way, with one extra step. Multiply by one plus cosine x and you are back at sine squared."),
        (2162, "Instructor", "Let's work through a question from an old midterm. Take the square root of x times e to the sine of pi over x, and let x go to zero from the right."),
        (2658, "Instructor", "Problem set four is due on Friday at five. Question three is exactly this argument with different letters."),
        (2775, "Student 3", "Can we quote the squeeze theorem on the problem set without proving it?"),
        (2781, "Instructor", "Yes. Name it, state the two bounds, and show that both limits agree. See you on Thursday."),
    ];

    private static readonly string[] filler =
    [
        "Let me write the definition on the board again, because everything after this depends on it.",
        "A function takes each input to exactly one output, and the inverse goes back the other way when it can.",
        "Look at the graph first. If a horizontal line meets it twice, there is no way to tell which input you came from.",
        "So we restrict the domain, and on that smaller piece the function has an inverse after all.",
        "Try it with x squared on the positive numbers, and you get the square root you already know.",
        "I will leave the picture up for a moment while you copy it down.",
        "The notation is unfortunate, because the small minus one is not a power here.",
        "Now compose the two in either order and check that you are back where you started.",
        "Some of you wrote this differently last week, and both ways are fine as long as you say which one you mean.",
        "We will need this again for the logarithm, so keep the page.",
    ];

    public static Transcript Transcript(Lecture lecture)
    {
        List<Turn> turns = [];
        List<TimedNote> marks = [], chapters = [], slides = [];
        string? notes = null;
        if (lecture.Title == "The squeeze theorem")
        {
            foreach (var (at, who, text) in squeeze) turns.Add(Say(who, at, text));
            marks = [new(58, "this matters"), new(1300, "didn't follow"), new(2671, "deadline")];
            chapters = [new(0, "The squeeze theorem"), new(331, "Now the derivative of sine at zero is the same kind of limit"), new(672, "Compare the two triangles with the sector between them"),
                new(1164, "So the limit we were looking for is one"), new(1678, "Cosine works the same way, with one extra step"), new(2162, "Let's work through a question from an old midterm"),
                new(2658, "Problem set four is due on Friday at five")];
            slides = [new(40, "week-07.pdf p. 4 · The squeeze theorem"), new(331, "week-07.pdf p. 9 · Sine near zero")];
            notes = "# The squeeze theorem\n\nIf two functions close in on the same limit, whatever is between them has that limit too.\n\n## Key terms\n\n- **Squeeze theorem**: g ≤ f ≤ h near a point, with equal limits of g and h.\n- **Sector**: the slice of the circle between the two triangles.\n\n## Deadlines\n\n- Problem set four, Friday at 17:00\n";
        }
        else
        {
            // Long enough to show whether a lecture of two hours still scrolls.
            double at = 1, end = lecture.Duration.TotalSeconds - 20;
            for (var i = 0; at < end; i++)
            {
                var student = i % 23 == 11;
                var n = student ? 1 : 3 + i % 4;
                var text = student ? "Is that also true when the function is not continuous?" : string.Join(" ", Enumerable.Range(i * 3, n).Select(k => filler[k % filler.Length]));
                turns.Add(Say(student ? $"Student {1 + i % 3}" : "Instructor", at, text));
                at = turns[^1].End + 2;
                if (i % 40 == 5) chapters.Add(new(turns[^1].Start, text[..Math.Min(60, text.Length)]));
            }
            marks.Add(new(end / 3, "this matters"));
        }
        return new(lecture, turns, marks, chapters, slides, notes);
    }

    private static Turn Say(string who, double at, string text)
    {
        List<Word> words = [];
        var t = at;
        foreach (var word in text.Split(' '))
        {
            var length = 0.12 + word.Length * 0.045;
            words.Add(new(word, t, t + length, word is "L'Hôpital's"));
            t += length + 0.06;
        }
        return new(who, at, t, text, words);
    }

    private static readonly (string Words, string Latex)[] formulas =
    [
        ("x squared times sine of one over x.", @"x^{2} \cdot \sin(1/x)"), ("Sine of one over x", @"\sin(1/x)"), ("minus x squared", "-x^{2}"), ("x squared,", "x^{2}"), ("x squared", "x^{2}"),
        ("sine of x over x", @"\frac{\sin x}{x}"), ("one half sine x,", @"\frac{1}{2}\sin x"), ("one half tangent x.", @"\frac{1}{2}\tan x"), ("one plus cosine x", @"1 + \cos x"),
        ("square root of x times e to the sine of pi over x,", @"\sqrt{x} \cdot e^{\sin(\pi/x)}"),
    ];

    public static IReadOnlyList<MathSpan> Notation(Transcript transcript, int turn)
    {
        var words = transcript.Turns[turn].Words;
        List<MathSpan> spans = [];
        for (var i = 0; i < words.Count; i++)
            foreach (var (said, latex) in formulas)
            {
                var parts = said.Split(' ');
                if (i + parts.Length > words.Count || !parts.Select((p, k) => words[i + k].Text == p).All(x => x)) continue;
                spans.Add(new(i, i + parts.Length - 1, latex));
                i += parts.Length - 1;
                break;
            }
        return spans;
    }

    public static string WordList(string cls) => cls switch
    {
        "Philosophy" => "@match: Phil, PHIL110\n@about: Introduction to philosophy: arguments, knowledge, mind\n\n# Names the models get wrong\nDescartes: day cart, they cart\nToulmin: Toolman, Tolman\nmodus ponens\ncogito\nepistemology\n",
        "Calculus" => "@match: Calc, MATH101\n@about: Limits, derivatives and integrals of one variable\n@folder: ~/School/MATH101/Lectures\n\nL'Hôpital: low petal, hospital\nRiemann: remon, Raymond\nsqueeze theorem\nepsilon-delta\n",
        _ => $"@match: {cls[..4]}\n\n",
    };
}
