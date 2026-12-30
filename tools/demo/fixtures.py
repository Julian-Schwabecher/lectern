#!/usr/bin/env python3
"""fixtures.py <dir>: a made-up student's Meetings folder for the demo videos. Nothing in it is a real lecture.

The JSON has the fields transcribe_meetings.py writes. The days count back from FILM_NOW, the Wednesday the film plays on.
later/ holds what the draft pass would write for the lecture that is recorded in the film: the script moves it in."""
import datetime as dt
import json
import os
import subprocess
import sys

root = os.path.abspath(sys.argv[1])
MEETINGS, WORK, CACHES = (f"{root}/{d}" for d in ("meetings", "work", "caches"))
for d in ("Inbox", "Transcripts", "Vocab", "Failed", "Processed"):
    os.makedirs(f"{MEETINGS}/{d}", exist_ok=True)
for d in (WORK, f"{CACHES}/meeting-transcriber-remote", f"{root}/agents", f"{root}/fluid", f"{root}/hf"):
    os.makedirs(d, exist_ok=True)


def write(path, what):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(what if isinstance(what, str) else json.dumps(what, ensure_ascii=False, indent=1))


write(f"{root}/watchdog.sh", "#!/bin/zsh -f\nprint 'All good.'\n")
write(f"{root}/naming.json", {"preset": "current"})
write(f"{root}/models-choice.json", {"fast": "cohere-nano", "accurate": "cohere2"})
write(f"{root}/setup.json", {"completed": True, "meetingsDir": MEETINGS})
write(f"{CACHES}/meeting-transcriber.status", "# made up\n")

CLASSES = {
    "Calculus": ("Calc, MATH101", "MATH101 Calculus I", ["squeeze theorem", "epsilon-delta", "Riemann sum"]),
    "Physics": ("PHYS110", "PHYS110 Mechanics", ["moment of inertia", "conservative force", "torque"]),
    "Linear Algebra": ("LinAlg, MATH120", "MATH120 Linear Algebra", ["eigenvector", "null space", "Gram-Schmidt"]),
    "Programming": ("CS110", "CS110 Introduction to Programming", ["recursion", "stack frame", "hash table"]),
    "Economics": ("Econ, ECON100", "ECON100 Microeconomics", ["elasticity", "marginal cost", "deadweight loss"]),
    "Philosophy": ("Phil, PHIL105", "PHIL105 Introduction to Philosophy", ["Descartes", "cogito", "Hume"]),
}
for name, (match, about, terms) in CLASSES.items():
    write(f"{MEETINGS}/Vocab/{name}.txt", f"@match: {match}\n@about: {about}\n" + "\n".join(terms) + "\n")
write(f"{WORK}/class-list.json", list(CLASSES))

now = dt.datetime.fromtimestamp(int(os.environ["FILM_NOW"])).replace(second=0, microsecond=0)
hour = now.replace(minute=0)


def slot(day, course, room, name, minutes=50):
    apple = dt.datetime(2001, 1, 1, tzinfo=dt.timezone.utc)
    start = (day.astimezone(dt.timezone.utc) - apple).total_seconds()
    return {"start": start, "end": start + minutes * 60, "course": course, "kind": "lecture", "room": room, "className": name}


I, S1, S2, S3 = "Instructor", "Student 1", "Student 2", "Student 3"
LECTURE = [
    ("00:02", I, "Okay, let's get started. Last time we finished the precise definition of a limit. Today we use it to prove something that looks obvious but is not. If f is squeezed between g and h, and both of them go to zero, then f has no choice and goes to zero as well."),
    ("00:27", S1, "Does it matter whether the inequality holds at the point itself, or only near it?"),
    ("00:33", I, "Only near it. A limit never looks at the point itself."),
    ("00:41", I, "The standard example is x squared times sine of one over x. Sine of one over x oscillates infinitely often as x goes to zero, so you cannot just plug in."),
    ("01:04", I, "But its size is never more than one, so the whole product sits between minus x squared and x squared, and both of those go to zero. Write that inequality down. On the midterm you have to justify each step."),
    ("05:31", I, "Now the derivative of sine is the same argument with a picture. Draw the unit circle and a small angle x."),
    ("11:12", I, "Compare the two triangles with the sector between them. Their areas give you the inequality."),
    ("13:05", S2, "Why is the sector always between the two triangles?"),
    ("13:12", I, "Because the smaller triangle is inside the sector, and the sector is inside the larger one."),
    ("19:24", I, "So the limit we were looking for is one, and that is the only hard part of the derivative of sine."),
    ("26:40", S3, "Could we use L'Hôpital's rule there instead?"),
    ("26:46", I, "Good question. No, because that rule needs the derivative of sine, and that is what we are proving."),
    ("27:58", I, "Cosine works the same way, with one extra line of algebra at the start."),
    ("36:02", I, "Let's work through a question from an old midterm. Read it first, then try it with the person next to you."),
    ("44:18", I, "Problem set four is due on Friday at five, and question three uses exactly this trick with a sum instead of a product."),
    ("46:15", S1, "Can we quote the squeeze theorem on the problem set, or do we prove it?"),
    ("46:21", I, "Quote it, but check the two conditions first. See you on Thursday."),
]

# The lecture the film records, and when its mark is made in the film.
MARKED = 765.0
DRAFT = [
    ("00:03", "Speaker 1", "Good morning. Today we finally get to the chain rule. Last time we differentiated sine and cosine, and we could only do it because we had the squeeze theorem."),
    ("04:10", "Speaker 1", "So what do we do with sine of x squared? One function sits inside the other, like a box in a box."),
    ("10:20", "Speaker 1", "We take the derivative of the outside, and then we multiply by the derivative of the inside."),
    ("12:05", "Speaker 2", "Do we change the inside when we differentiate the outside?"),
    ("12:14", "Speaker 1", "No, the inside stays as it is. That is the most common mistake on the midterm, so write it down."),
    ("13:02", "Speaker 1", "Let's do one together. The derivative of sine of x squared is cosine of x squared times two x."),
    ("19:35", "Speaker 1", "Now the proof. We start from the difference quotient, and we multiply and divide by the change in the inside function."),
    ("28:50", "Speaker 1", "Implicit differentiation is the chain rule again, used on a function that we have not solved for."),
    ("41:20", "Speaker 1", "Problem set five is due on Friday at five. Questions two and four are both chain rule questions."),
]

# What the other lectures say, so that a search finds more than one.
SAID = {
    "Rolling without slipping": ["A wheel that rolls without slipping has a point at the bottom that does not move.", "So the friction there is static, and it does no work."],
    "Recursion and the call stack": ["Every call gets a stack frame of its own.", "One midterm question asks you to trace a recursive function by hand."],
    "Price elasticity of demand": ["Elasticity tells you how strongly the quantity answers to the price.", "The midterm is on Thursday at six, and today is the last topic on it."],
    "Change of basis and eigenvectors": ["A matrix is always written in some basis. Today we choose a better one, so that the matrix gets simple.",
        "An eigenvector keeps its direction, and the matrix only stretches it. The factor it is stretched by is the eigenvalue.",
        "If there are enough eigenvectors to make a basis, then in that basis the matrix is diagonal, and its powers are easy.",
        "You may bring one page of notes to the midterm, so put this method on it.",
        "Not every matrix has one. A rotation of the plane turns every vector, so no direction is kept."],
    "Descartes and the method of doubt": ["Descartes asks what is left when everything that can be doubted is put aside."],
    "Limits and continuity": ["A function is continuous where its limit is its value.", "Last year half the class lost points on the midterm for leaving out this definition."],
    "Conservative forces and potential energy": ["The work of a conservative force does not depend on the path."],
}


def seconds(clock):
    m, s = clock.split(":")
    return int(m) * 60 + int(s)


def turns(lines):
    out = []
    for i, (t, who, text) in enumerate(lines):
        start, words = float(seconds(t)), text.split()
        # At the pace of speech, but never past the next line.
        room = seconds(lines[i + 1][0]) - start - 0.4 if i + 1 < len(lines) else 1e9
        weights = [len(w) + (6 if w[-1] in ".?!" else 3 if w[-1] == "," else 2) for w in words]
        pace = min(0.062, room / sum(weights))
        at, timed = start, []
        for word, weight in zip(words, weights):
            timed.append({"text": word, "start": round(at, 2), "end": round(at + pace * (len(word) + 1.5), 2)})
            at += pace * weight
        out.append({"speaker": who, "start": start, "end": round(at, 2), "text": text, "words": timed})
    return out


def lecture(folder, day, clock, name, topic, final, length, lines, **more):
    stem = f"{day:%Y-%m-%d} {clock} {name} – {topic}"
    said = turns(lines)
    data = {"schema_version": 1, "status": "accurate" if final else "draft", "ready": final, "id": stem, "title": f"{name} – {topic}",
            "started_at": f"{day:%Y-%m-%d}T{clock.replace('.', ':')}:00", "kind": "class", "source": f"{stem}.m4a", "duration": float(length),
            "engine": "cohere-asr" if final else "cohere", "asr_model": "cohere-nano", "accurate_model": "cohere2", "class": name,
            "audio": "Processed/sample.m4a", "speakers": sorted({t["speaker"] for t in said}), "turns": said, **more}
    if final:
        data["quality"] = {"rating": "good"}
    base = f"{folder}/{name}/{stem}"
    write(base + ".json", data)
    write(base + ".md", f"# {stem}\n\n---\n" + "\n\n".join(t["text"] for t in said))
    write(base + ".srt", "1\n")


# Silence as long as the longest lecture: the player has to be able to go to every word.
subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "anullsrc=r=8000:cl=mono", "-t", "4500", "-c:a", "aac", "-b:a", "8k",
                f"{MEETINGS}/Processed/sample.m4a"], check=True)

index = {t: i for i, (t, _, _) in enumerate(LECTURE)}
SQUEEZE = {
    "marks": [{"t": 58.0, "label": "this matters"}, {"t": 1300.0, "label": "didn't follow"}, {"t": 2671.0, "label": "deadline"}],
    "chapters": [{"turn": index[t], "start": float(seconds(t)), "heading": t} for t in ("05:31", "11:12", "19:24", "27:58", "36:02", "44:18")],
    "slides": [{"turn": index["00:41"], "marker": "▸ Slides: week-07.pdf p. 4 · The squeeze theorem"},
               {"turn": index["05:31"], "marker": "▸ Slides: week-07.pdf p. 9 · Derivative of sine"}],
}
# days back, time, class, topic, minutes. Newest first, and all of them have had their second pass.
LIST = [
    (1, "14.00", "Linear Algebra", "Change of basis and eigenvectors", 50),
    (1, "10.00", "Programming", "Recursion and the call stack", 51),
    (2, "13.00", "Economics", "Price elasticity of demand", 47),
    (2, "10.00", "Calculus", "The squeeze theorem", 49),
    (5, "11.00", "Physics", "Conservative forces and potential energy", 48),
    (5, "10.00", "Calculus", "Limits and continuity", 49),
    (6, "16.00", "Philosophy", "Descartes and the method of doubt", 72),
    (8, "14.00", "Linear Algebra", "Null space and rank", 51),
    (8, "10.00", "Programming", "Loops and invariants", 50),
    (9, "13.00", "Economics", "Supply, demand and equilibrium", 46),
    (12, "11.00", "Physics", "Free body diagrams", 49),
    (12, "10.00", "Calculus", "Epsilon-delta proofs", 48),
    (13, "16.00", "Philosophy", "Hume on cause and effect", 74),
]
for back, clock, name, topic, minutes in LIST:
    day = now - dt.timedelta(days=back)
    if topic == "The squeeze theorem":
        lecture(f"{MEETINGS}/Transcripts", day, clock, name, topic, True, 2932, LECTURE, **SQUEEZE)
    else:
        lines = SAID.get(topic, [f"Today we look at {topic[0].lower() + topic[1:]}."])
        lecture(f"{MEETINGS}/Transcripts", day, clock, name, topic, True, minutes * 60, [(f"{7 * i:02d}:{12 + i:02d}", I, text) for i, text in enumerate(lines)])

# The timetable is where those lectures come from, one that was missed, and the same again next week. Calculus is on now.
CODES = {"Calculus": ("MATH101", "Hall 1130"), "Physics": ("PHYS110", "Sci 102"), "Linear Algebra": ("MATH120", "Hall 230"),
         "Programming": ("CS110", "Room 160"), "Economics": ("ECON100", "Hall 230"), "Philosophy": ("PHIL105", "Room 12")}


def on(back, clock):
    h, m = clock.split(".")
    return (now - dt.timedelta(days=back)).replace(hour=int(h), minute=int(m))


held = [slot(on(back, clock), *CODES[name], name) for back, clock, name, *_ in LIST] + [slot(on(1, "16.00"), *CODES["Philosophy"], "Philosophy")]
write(f"{WORK}/past-classes.json", held)
write(f"{WORK}/classes.json", [slot(hour + dt.timedelta(hours=h), *CODES[name], name) for h, name in ((0, "Calculus"), (1, "Physics"), (3, "Economics"))]
      + [slot(on(back - 7, clock), *CODES[name], name) for back, clock, name, *_ in LIST if back < 7])

lecture(f"{root}/later", now, f"{hour:%H}.00", "Calculus", "The chain rule", False, 2941, DRAFT,
        marks=[{"t": MARKED, "label": "this matters"}])

# The live card, 12 minutes into it: before and after the next piece of the live transcript comes in. The app adds one about every
# 90 seconds, and it ends some 20 seconds before now.
HEARD = "… so we take the derivative of the outside, and then we multiply by the derivative of the inside."
CARD = {"source": "MacBook Pro Microphone", "marks": [], "all": False}
write(f"{root}/begin.json", {**CARD, "offset": 0, "drafted": 0, "words": ""})
write(f"{root}/before.json", {**CARD, "offset": 748, "drafted": 652, "words": HEARD})
write(f"{root}/after.json", {**CARD, "offset": 748, "drafted": 744,
    "words": HEARD + " Do we change the inside when we differentiate the outside? No, the inside stays as it is. That is the most common mistake on the midterm, so write it down."})
write(f"{root}/end.json", {**CARD, "offset": 2920, "drafted": 2850, "all": True, "marks": [{"t": MARKED, "label": "this matters"}],
    "words": "… and that is question four done. If you get stuck on the inside function, come to office hours on Thursday. "
             "Next time we use the chain rule to find the derivative of the logarithm."})
