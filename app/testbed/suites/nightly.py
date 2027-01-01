"""The accurate pass on this Mac: which drafts it redoes, what a finished lecture looks like, and what is left when it breaks."""
import fcntl
import json
import os
import re
import shutil
import stat
import threading
import time
import zipfile
from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from bed import PIPELINE, REAL_SUPPORT, REPO, RUN, Box, Skip, case, expect, ffmpeg, load_json, same, tone

STEM = "2026-11-04 14.10 Calculus"
COHERE = "CohereLabs/cohere-transcribe-2.0"
NEWEST = 5   # the version of the accurate pass (ACCURATE_VERSION in transcribe_meetings.py)
NIGHT = {"NIGHT_START": "0", "NIGHT_END": "24", "NOTES": "0"}   # always night, so the clock decides nothing


def turn(start, end, text, speaker="Speaker 1", **more) -> dict:
    said = text.split()
    step = (end - start) / len(said)
    return {"speaker": speaker, "start": start, "end": end, "text": text, "words_from": "draft", **more, "words": [
        {"text": w, "start": round(start + i * step, 3), "end": round(start + (i + 1) * step, 3), "confidence": 0.9}
        for i, w in enumerate(said)]}


def put(box: Box, stem: str, cls, data: dict, kind: str = ""):
    """The three files of one transcript; kind is ".fast" for the kept draft. Returns the JSON's path."""
    at = "/".join(filter(None, ["meetings/Transcripts", cls, stem + kind]))
    box.write(f"{at}.md", f"# {stem}\n\n- Recorded file: `{stem}.m4a`\n- Audio quality: good\n\n---\n\n" + "".join(
        f"**{t['speaker']}** [{t['start'] // 60:02.0f}:{t['start'] % 60:02.0f}]: {t['text']}\n\n" for t in data["turns"]))
    box.write(f"{at}.srt", f"1\n00:00:00,000 --> 00:00:04,000\n{data['turns'][0]['text']}\n")
    return box.json(f"{at}.json", {
        "source": f"{stem}.m4a", "duration": 6.0, "class": cls, "id": f"id of {stem}", "math_version": 2,
        "audio": "/".join(filter(None, ["Processed", cls, f"{stem}.m4a"])), "schema_version": 1, **data})


def draft(box: Box, stem=STEM, cls="Calculus", sound=True, turns=None, **data):
    """A lecture the fast pass has finished."""
    data = {"engine": "cohere", "asr_model": "cohere-nano", "status": "draft", "ready": False,
            "turns": turns or [turn(0, 4, "Today we define the derivative.")], **data}
    j = put(box, stem, cls, data)
    if sound:   # as long as the lecture, or what was said later counts as cut off
        tone(box.meetings / load_json(j)["audio"], load_json(j)["duration"])
    return j


def accurate(box: Box, stem=STEM, cls="Calculus", was=None, turns=None, version=NEWEST, **data):
    """A lecture the accurate pass has finished, by an older version of the pass if asked, with its draft beside it."""
    turns = turns or [turn(0, 4, "Today we define the derivative.", "Instructor")]
    marks = {1: {}, 2: {"draft_turns_kept": 0}}.get(version, {"draft_turns_kept": 0, "pipeline": version})
    if was:
        put(box, stem, cls, {"engine": "cohere", "status": "draft", "ready": False, "turns": was}, ".fast")
    return put(box, stem, cls, {"engine": "cohere-asr", "status": "accurate", "ready": True, "turns": turns,
                                "quality": {"rating": "good", "words_per_min": 120, "draft_share": 0.0, "why": ""}, **marks, **data})


def night(box: Box, *args, env=None, **kw):
    return box.pipeline("--nightly", *args, env={**NIGHT, **(env or {})}, **kw)


def hasty_night(box: Box, *args):
    """The same run, but a cloud service that is busy is asked again at once, and not for a minute."""
    return box.python("import cloud_clients as c, transcribe_meetings as t\nc.BUSY_WAITS = (0,) * len(c.BUSY_WAITS)\n"
                      "sys.argv[0] = 'transcribe_meetings.py'\nsys.exit(t.main())", "--nightly", *args, env=NIGHT)


def heard(j) -> str:
    return " ".join(t["text"] for t in load_json(j)["turns"])


def disk(folder) -> dict:
    """Every file below a folder but the catalogue, which is written again on every run."""
    return {str(p.relative_to(folder)): (p.read_bytes(), p.stat().st_mtime) for p in sorted(folder.rglob("*"))
            if p.is_file() and p.name not in ("index.json", ".DS_Store")}


def changed(before: dict, after: dict) -> list[str]:
    return sorted(f for f in {*before, *after} if before.get(f) != after.get(f))


def course(box: Box, cls="Calculus", code="MAT185", words=""):
    """A class with a course folder; returns the folder."""
    folder = box.root / "school" / code / "Lectures"
    box.write(f"meetings/Vocab/{cls}.txt", f"@folder: {folder}\n{words}")
    return folder


def family(stem: str, *exts) -> list[str]:
    return sorted(f"{stem}{e}" for e in exts or (".md", ".json", ".srt", ".fast.md", ".fast.json", ".fast.srt"))


# ---------------------------------------------------------------- one lecture


@case("nightly", "draft-becomes-accurate")
def becomes_accurate(box: Box):
    "Overnight the accurate text replaces the draft everywhere it is kept, and the draft stays beside it unchanged as .fast.*"
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    school = course(box)
    box.plan("fluidaudiocli", {"text": "Today we define the derivatives of a function."})
    box.pipeline(tone(box.inbox / f"{STEM}.m4a", 6), env=NIGHT)
    folder = box.transcripts / "Calculus"
    was = {f.replace(STEM, f"{STEM}.fast"): (folder / f).read_text() for f in box.files(folder)}
    old = load_json(folder / f"{STEM}.json")
    box.plan("venv-python", {"text": {"0": "Today we define the derivative of a function."}})
    night(box)

    same(box.files(folder), family(STEM), "files in Transcripts")
    same({f: (folder / f).read_text() for f in was}, was, "the kept draft")
    new = load_json(folder / f"{STEM}.json")
    stays = ("id", "title", "started_at", "kind", "class", "source", "audio", "duration", "asr_model", "acoustics")
    same({k: new[k] for k in stays}, {k: old[k] for k in stays}, "what the accurate pass keeps")
    same({k: new.get(k) for k in ("status", "ready", "engine", "accurate_model", "model", "pipeline", "draft_turns_kept")},
         {"status": "accurate", "ready": True, "engine": "cohere-asr", "accurate_model": "cohere2", "model": COHERE,
          "pipeline": NEWEST, "draft_turns_kept": 0}, "how it was made")
    same([(t["speaker"], t["text"]) for t in new["turns"]],
         [("Instructor", "Today we define the derivative of a function.")], "turns")
    body = (folder / f"{STEM}.md").read_text()
    same(body.split("---\n")[1].strip(), "**Instructor** [00:00]: Today we define the derivative of a function.", "the page")
    expect(f"- Accurate pass (Cohere Transcribe 2.0); the fast draft is kept as `{STEM}.fast.md`\n" in body, body)
    same(" ".join((folder / f"{STEM}.srt").read_text().splitlines()[2:]), "Instructor: Today we define the derivative of a function.",
         "subtitle")
    same({f: (school / f).read_text() for f in box.files(school)},
         {f: (folder / f).read_text() for f in family(STEM, ".md", ".json", ".srt")}, "the course folder")
    same([(l["stem"], l["pass"], l["quality"]) for l in load_json(box.transcripts / "index.json")["lectures"]],
         [(STEM, "accurate", new["quality"]["rating"])], "the catalogue")
    same((new["quality"]["rating"], len(box.calls("osascript"))), ("poor", 1), "a recording of seconds is no poor lecture: only the draft was announced")


@case("nightly", "turns-kept-and-dropped")
def kept_and_dropped(box: Box):
    "A sentence the model failed on keeps the draft's words and is marked, one with no speech goes, and word times say where they came from."
    box.write("meetings/Vocab/Calculus.txt", "Riemann: Reeman\n")
    j = draft(box, marks=[{"t": 6, "label": "didn't follow"}], turns=[
        turn(0, 8, "We use reeman sums. Then two terms go. Uh huh yeah. That is the area."), turn(10, 12, "Is it exact?", "Speaker 2")])
    box.plan("venv-python", {"turns": [
        {"speaker": "Speaker 1", "start": 0.0, "end": 2.133, "text": "We use Reeman sums.", "kept_draft": False,
         "words": [{"text": w, "start": i / 2, "end": i / 2 + 0.4} for i, w in enumerate("We use Reeman sums.".split())]},
        {"speaker": "Speaker 1", "start": 2.133, "end": 4.267, "text": "Then two terms go.", "kept_draft": True},
        {"speaker": "Speaker 1", "start": 5.867, "end": 8.0, "text": "This is the area.", "kept_draft": False},
        {"speaker": "Speaker 2", "start": 10, "end": 12, "text": "Is it exact?", "kept_draft": False}]})
    night(box)
    new = load_json(j)
    same([[t.get(k) for k in ("speaker", "text", "kept_draft", "alias", "words_from")] for t in new["turns"]], [
        ["Speaker 1", "We use Riemann sums.", None, True, "accurate"],
        ["Speaker 1", "[unclear] Then two terms go.", True, None, "draft"],
        ["Speaker 1", "This is the area.", None, None, "aligned"],
        ["Speaker 2", "Is it exact?", None, None, "aligned"]], "turns")
    same([(w["text"], w["start"], w["confidence"]) for w in new["turns"][2]["words"]],
         [("This", 5.867, None), ("is", 6.4, 0.9), ("the", 6.933, 0.9), ("area.", 7.467, 0.9)], "words of a changed sentence")
    same((new["draft_turns_kept"], new["quality"]["draft_share"], new["marks"]),
         (1, 0.25, [{"t": 6, "label": "didn't follow", "turn": 2}]), "count, share and marks")
    expect("; 1 of 4 turns keep the draft's text where the accurate model failed, marked [unclear]\n" in j.with_suffix(".md").read_text(),
           "the page does not say that a turn kept the draft")


@case("nightly", "what-the-worker-gets")
def worker_input(box: Box):
    "The model gets the draft sentence by sentence, the speech the draft missed, the class's words, and the chosen model's name."
    box.write("meetings/Vocab/_common.txt", "Toronto\n")
    box.write("meetings/Vocab/Calculus.txt", "# topics\n@match: Calc\nRiemann: Reeman, Rayman\nepsilon-delta\nToronto\n")
    box.write(f"meetings/Transcripts/Calculus/{STEM}.otter.txt", "SUMMARY KEYWORDS\nlimit, derivative\n\nSpeaker 1  00:00\nToday\n")
    draft(box, source="Calculus (3 people).m4a", turns=[
        turn(0, 8, "Today we define limits. Any questions so far?"), turn(12, 14, "Yes, one.", "Speaker 2"),
        {**turn(30, 38, "First this. Then that."), "words": None}])
    box.plan("fluidaudiocli", {"segments": [["a", 0, 8], ["b", 10, 13], ["a", 12.5, 20], ["a", 21, 22.5]]})
    box.plan("venv-python", {"turns": [{"speaker": "Speaker 1", "start": 0, "end": 4, "text": "Today.", "kept_draft": False}]})
    night(box)
    [call] = box.calls("venv-python")
    same(call["stdin"], {"segments": [
        [0.0, 4.0, "Speaker 1", "Today we define limits."], [4.0, 8.0, "Speaker 1", "Any questions so far?"],
        [10, 12, "Speaker 2", None], [12.0, 14.0, "Speaker 2", "Yes, one."], [14, 20, "Speaker 2", None],
        [30.0, 38.0, "Speaker 1", "First this. Then that."]],
        "hotwords": ["Toronto", "Riemann", "epsilon-delta", "limit", "derivative"]}, "segments and hotwords")
    same(call["env"]["ACCURATE_MODEL"], COHERE, "model")
    same(box.calls("fluidaudiocli")[0]["argv"][-2:], ["--num-speakers", "3"], "the number of speakers in the file name")


@case("nightly", "hotwords-from-the-deck")
def deck_words(box: Box):
    "A deck attached to the recording adds its own words to the hints, spelled as on the slides."
    box.write("meetings/Vocab/Calculus.txt", "Riemann\n")
    j = draft(box, turns=[turn(0, 4, "The Bunyakovsky inequality bounds integrals of products over compact intervals.")])
    beside = box.meetings / f"Processed/Calculus/{STEM}"
    box.json(f"{beside}.slides.json", {"files": [{"name": "week 9.pptx", "stored": "week 9.pptx"}]})
    box.write(f"{beside}.slides/x", "")
    with zipfile.ZipFile(f"{beside}.slides/week 9.pptx", "w") as deck:
        deck.writestr("ppt/slides/slide1.xml", "<p><a:t>Bunyakovsky inequality</a:t>"
                      "<a:t>bounds integrals products compact intervals over the unit</a:t></p>")
    night(box)
    same(box.calls("venv-python")[0]["stdin"]["hotwords"],
         ["Riemann", "Bunyakovsky", "inequality", "bounds", "integrals", "products", "compact", "intervals"], "hotwords")
    same(load_json(j)["deck"], ["week 9.pptx"], "the deck named in the JSON")


@case("nightly", "recording-details-stay")
def details(box: Box):
    "Where and when the class met, and how it was recorded, stay on the lecture through the accurate pass."
    details = {"course": "MAT185", "room": "BA 1130", "scheduled_start": "2026-11-04T14:00:00-05:00", "meeting": "tutorial",
               "capture": {"input": "MacBook Pro Microphone", "silent_spans": []}}
    j = draft(box, **details)
    night(box)
    same({k: load_json(j).get(k) for k in details}, details, "details")


@case("nightly", "hotwords-stop-at-120")
def hotwords_limit(box: Box):
    "Of a long word list the model gets the first 120 terms, the shared list first."
    box.write("meetings/Vocab/_common.txt", "shared\n")
    box.write("meetings/Vocab/Calculus.txt", "".join(f"term {i}\n" for i in range(200)))
    draft(box)
    night(box)
    same(box.calls("venv-python")[0]["stdin"]["hotwords"], ["shared", *(f"term {i}" for i in range(119))], "hotwords")


for choice, repo, engine in (("cohere-nano", "CohereLabs/cohere-transcribe-2.0-nano", "cohere-asr"),
                             ("cohere2-8bit", "mlx-community/cohere-transcribe-2.0-8bit", "cohere-asr"),
                             ("qwen17-8bit", "mlx-community/Qwen3-ASR-1.7B-8bit", "qwen3-asr")):
    @case("nightly", f"model-{choice}", args=(choice, repo, engine))
    def model_choice(box: Box, choice, repo, engine):
        "The model picked in Models is the one that runs, and the lecture says so."
        box.json("work/models.json", {"fast": "cohere-nano", "accurate": choice})
        box.plan("venv-python", {"model": repo})
        j = draft(box)
        night(box, env={"ACCURATE_MODEL": COHERE})
        same([c["env"]["ACCURATE_MODEL"] for c in box.calls("venv-python")], [repo], "model asked for")
        same([load_json(j)[k] for k in ("engine", "accurate_model", "model", "asr_model")], [engine, choice, repo, "cohere-nano"],
             "model written down")


for name, folder, talk, speakers in (
        ("one-voice", True, 7, ["Instructor", "Student 1", "Student 2"]),
        ("discussion", True, 3, ["Speaker 1", "Speaker 2", "Speaker 3"]),
        ("no-course", False, 7, ["Speaker 1", "Speaker 2", "Speaker 3"])):
    @case("nightly", f"speakers-{name}", args=(folder, talk, speakers))
    def speaker_names(box: Box, folder, talk, speakers):
        "In a course lecture the voice with 60% of the talking is the Instructor and the others are students, in order; elsewhere names stay."
        course(box) if folder else box.write("meetings/Vocab/Calculus.txt", "limit\n")
        j = draft(box, turns=[turn(0, 2, "Can we start?", "Speaker 2"), turn(2, 2 + talk, "Yes we can.", "Speaker 1"),
                              turn(20, 22, "Which page?", "Speaker 3")])
        night(box)
        same((load_json(j)["speakers"], [t["speaker"] for t in load_json(j)["turns"]]),
             (speakers, [speakers[1], speakers[0], speakers[2]]), "speakers")


# ---------------------------------------------------------------- which drafts, and when


@case("nightly", "oldest-draft-first")
def order(box: Box):
    "Drafts are taken oldest first and --limit stops after that many; finished lectures and imported texts are left alone."
    for age, stem, cls, more in ((1, "2026-11-02 09.00 Newest", None, {}), (3, "2026-11-04 09.00 Oldest", "Calculus", {}),
                                 (2, "2026-11-03 09.00 Middle", "Club", {"status": "draft-only", "ready": True})):
        j = draft(box, stem, cls, turns=[turn(0, 4, stem.split()[-1])], **more)
        os.utime(j, (time.time() - age * 3600,) * 2)
    accurate(box, "2026-11-01 09.00 Finished", was=[turn(0, 4, "Finished")])
    draft(box, "2026-11-01 10.00 Imported", turns=[turn(0, 4, "Imported")], engine="import")
    left = {f: v for f, v in disk(box.transcripts).items() if "Finished" in f or "Imported" in f}
    night(box, "--limit", "2")
    order = lambda: [c["stdin"]["segments"][0][3] for c in box.calls("venv-python")]
    same(order(), ["Oldest", "Middle"], "the first run")
    night(box)
    same(order(), ["Oldest", "Middle", "Newest"], "after the second run")
    same(changed(left, {f: v for f, v in disk(box.transcripts).items() if "Finished" in f or "Imported" in f}), [], "touched")


for name, env, ac, args, runs in (
        ("night-plugged-in", {}, True, (), True),
        ("night-on-battery", {}, False, (), False),
        ("day-plugged-in", {"NIGHT_START": "0", "NIGHT_END": "0"}, True, (), False),
        ("day-on-battery-forced", {"NIGHT_START": "0", "NIGHT_END": "0"}, False, ("--force",), True)):
    @case("nightly", f"when-{name}", args=(env, ac, args, runs))
    def gate(box: Box, env, ac, args, runs):
        "Without --force it runs only at night and plugged in; otherwise the draft stays as it is and no model is started."
        j = draft(box)
        before = disk(box.meetings)
        box.plan("pmset", {"ac": ac})
        night(box, *args, env=env)
        same((len(box.calls("venv-python")), load_json(j)["status"]), (1, "accurate") if runs else (0, "draft"), "runs of the model")
        same(changed(before, disk(box.meetings)), [f"Transcripts/Calculus/{f}" for f in family(STEM)] if runs else [], "changed files")


@case("nightly", "night-hours")
def night_hours(box: Box):
    "The night is 01:00 to 07:00 unless it is set otherwise. It can begin before midnight, and from an hour to the same hour is no night."
    hours = ("import transcribe_meetings as tm\n"
             "class Clock(tm.datetime):\n"
             "    now = classmethod(lambda cls, tz=None: cls(2026, 11, 4, cls.hour_, 30))\n"
             "tm.datetime = Clock\ngot = []\n"
             "for Clock.hour_ in range(24):\n"
             "    if tm.in_night_window(): got.append(Clock.hour_)\n"
             "out(got)")
    same(box.python(hours), [1, 2, 3, 4, 5, 6], "hours by default")
    for start, end, night in (("0", "4", [0, 1, 2, 3]), ("22", "5", [0, 1, 2, 3, 4, 22, 23]), ("22", "0", [22, 23]), ("0", "24", list(range(24))), ("0", "0", []), ("5", "5", [])):
        same(box.python(hours, env={"NIGHT_START": start, "NIGHT_END": end}), night, f"hours when set to {start} to {end}")


@case("nightly", "unplugged-halfway")
def unplugged(box: Box):
    "Unplugged in the middle, the lecture being worked on is finished and the rest wait."
    first, second = draft(box, "2026-11-03 09.00 First"), draft(box, "2026-11-04 09.00 Second")
    os.utime(first, (1, 1))
    box.plan("venv-python", {"sleep": 1.5})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env=NIGHT)
    box.until("the model was not started", lambda: box.calls("venv-python"))
    box.plan("pmset", {"ac": False})
    same((run.wait(20), load_json(first)["status"], load_json(second)["status"]), (0, "accurate", "draft"), "exit and lectures")


@case("nightly", "accurate-off")
def accurate_off(box: Box):
    "With the accurate pass off, drafts stand and the model is not started, even by hand."
    box.json("work/models.json", {"fast": "cohere-nano", "accurate": "off"})
    draft(box)
    before = disk(box.meetings)
    night(box, "--force")
    same((box.calls("venv-python"), changed(before, disk(box.meetings))), ([], []), "calls and changed files")


@case("nightly", "recording-moved")
def moved(box: Box):
    "A recording that was filed elsewhere is found by its name and length, or in --audio-dir; one that is gone leaves its draft waiting."
    near, far, gone, namesake = (draft(box, f"2026-11-04 {h}.00 {n}", sound=False) for h, n in (
        ("09", "Near"), ("10", "Far"), ("11", "Gone"), ("13", "Namesake")))
    never_moved = draft(box, "2026-11-04 12.00 Desktop", sound=False, audio=str(tone(box.root / "desktop/talk.m4a")))
    tone(box.meetings / "Processed/Physics/2026-11-04 09.00 Near.m4a", 6)
    tone(box.root / "usb/2026-11-04 10.00 Far.m4a", 6)
    tone(box.meetings / "Processed/Physics/2026-11-04 13.00 Namesake.m4a", 20)   # another recording that has the same name
    done = night(box, "--audio-dir", box.root / "usb")
    same([load_json(j)["status"] for j in (near, far, never_moved, gone, namesake)], ["accurate"] * 3 + ["draft"] * 2, "lectures")
    expect("no audio for 2026-11-04 11.00 Gone (2026-11-04 11.00 Gone.m4a), skipping" in done.stdout, done.stdout)


# ---------------------------------------------------------------- when it breaks


for name, tool, plan, says in (
        ("worker-crashes", "venv-python", {"fail": "Metal ran out of memory"}, "Metal ran out of memory"),
        ("nothing-heard", "venv-python", {"turns": []}, "accurate pass produced no text"),
        ("speakers-fail", "fluidaudiocli", {"fail": {"process": "no speaker model"}}, "no speaker model")):
    @case("nightly", f"fails-{name}", args=(tool, plan, says))
    def fails(box: Box, tool, plan, says):
        "A pass that fails says why, leaves the draft exactly as it was, and the next run tries again."
        course(box)
        j = draft(box)
        before = disk(box.meetings)
        box.plan(tool, plan)
        (box.root / "tmp").mkdir(exist_ok=True)
        done = night(box, env={"TMPDIR": box.root / "tmp"})
        expect(f"accurate pass FAILED {STEM}: " in done.stdout and says in done.stdout, done.stdout)
        same((changed(before, disk(box.meetings)), box.files(box.root / "tmp"), (box.root / "school").exists()), ([], [], False),
             "changed files, temporary files, course folder")
        box.plan(tool, {})
        night(box)
        same(load_json(j)["status"], "accurate", "after the next run")


KEPT = [{**turn(3 * i, 3 * i + 3, " ".join(f"word{i}-{n}" for n in range(15))), "kept_draft": True} for i in range(3)]


@case("nightly", "nothing-heard-stays-a-draft")
def nothing_heard(box: Box):
    "When the model can use next to nothing of a lecture, the draft stays the draft and is not passed off as an accurate transcript."
    j = draft(box, turns=[{k: v for k, v in t.items() if k != "kept_draft"} for t in KEPT], duration=9.0)
    before = disk(box.meetings)
    box.plan("venv-python", {"turns": KEPT})
    done = night(box)
    expect("the accurate model heard next to nothing: 45 of 45 words would be the draft's" in done.stdout, done.stdout)
    same(changed(before, disk(box.meetings)), [], "changed files")
    box.plan("venv-python", {"turns": [{**KEPT[0]}, *({**t, "kept_draft": False} for t in KEPT[1:])]})
    night(box)
    same(load_json(j)["status"], "accurate", "when it heard two of three sentences")


@case("nightly", "nothing-to-hear-is-finished")
def nothing_to_hear(box: Box):
    "A recording of a silent room, and one that was cut off after its draft was made, are done once and not tried for ever."
    quiet = draft(box, "2026-11-04 09.00 Calculus", turns=KEPT, duration=300.0)
    short = draft(box, "2026-11-05 09.00 Calculus", turns=[turn(0, 3, "All of this is there."), *({**t, "start": t["start"] + 60, "end": t["end"] + 60} for t in KEPT)])
    box.plan("venv-python", {"turns": KEPT})
    night(box, "--limit", "1")
    box.plan("venv-python", {"turns": [{**turn(0, 3, "All of this is there."), "kept_draft": False}] + [{**t, "start": t["start"] + 60, "end": t["end"] + 60} for t in KEPT]})
    night(box)
    same([load_json(j)["status"] for j in (quiet, short)], ["accurate"] * 2, "the lectures")


@case("nightly", "failed-ones-wait")
def failed_wait(box: Box):
    "A lecture the model fails on goes behind the others. After three tries it rests until the next night, unless you press Run now."
    bad, good = draft(box, "2026-11-03 09.00 Bad", sound=False), draft(box, "2026-11-04 09.00 Good", sound=False)
    os.utime(bad, (1, 1))
    for j in (bad, good):
        box.write(f"meetings/Processed/Calculus/{j.stem}.m4a", "not audio")
    tried = lambda *args: [line.split("FAILED ")[1][11:21].split(":")[0] for line in night(box, *args).stdout.splitlines() if " FAILED " in line]
    same(tried(), ["09.00 Bad", "09.00 Good"], "the first run, the oldest first")
    new = draft(box, "2026-11-05 09.00 New", sound=False)
    box.write(f"meetings/Processed/Calculus/{new.stem}.m4a", "not audio")
    same([tried() for _ in range(4)], [["09.00 New", "09.00 Bad", "09.00 Good"]] * 2 + [["09.00 New"], []],
         "the runs after it")
    same(sorted(tried("--force")), ["09.00 Bad", "09.00 Good", "09.00 New"], "Run now")
    notes = box.caches / "meeting-transcriber-tries.json"
    hours = lambda n: notes.write_text(json.dumps({k: {**t, "last": t["last"] - n * 3600} for k, t in load_json(notes).items()}))
    hours(21)
    same(tried(), [], "the next night, after a fourth try that failed")
    hours(20)
    tone(box.meetings / f"Processed/Calculus/{bad.stem}.m4a", 6)
    night(box)
    same((load_json(bad)["status"], str(bad) in load_json(notes)), ("accurate", False), "the lecture with a whole recording, two nights later")


@case("nightly", "failed-ones-wait-for-new-drafts")
def failed_wait_for_new(box: Box):
    "A draft that is finished during the run comes before a lecture that failed on an earlier night, and none is tried twice in one run, also when the run starts over for a draft that is finished during the notes."
    first, *later = [draft(box, f"2026-11-0{n} 09.00 {name}") for n, name in ((3, "First"), (4, "Late"), (5, "Last"))]
    bad = draft(box, "2026-11-02 09.00 Bad")
    for j in later:
        j.rename(j.with_suffix(".later"))
    did = box.python(f"""import transcribe_meetings as t
real, did = t.upgrade, []
def arrives(name):
    for f in Path({str(first.parent)!r}).glob(f"* {{name}}.later"):
        f.rename(f.with_suffix(".json"))
        t.kick_accurate_pass()
def upgrade(j, audio):
    did.append(j.stem.split()[-1])
    arrives("Late")
    if did[-1] == "Bad": raise RuntimeError("no")
    return real(j, audio)
def notes(limit=None):
    did.append("notes")
    arrives("Last")
    return 0
t.note_try(Path({str(bad)!r}))   # the earlier night
t.upgrade, t.notes_pass = upgrade, notes
sys.argv[0] = "transcribe_meetings.py"
t.main()
out(did)""", "--nightly", env=NIGHT)
    same(did, ["First", "Late", "Bad", "notes", "Last", "notes"], "what was done, in this order")


@case("nightly", "unplugged-for-a-moment")
def unplugged_for_a_moment(box: Box):
    "A lecture that was not begun because the Mac was off power just then is done when the same run starts over."
    first, _, last = [draft(box, f"2026-11-0{n} 09.00 {name}") for n, name in ((3, "First"), (4, "Second"), (5, "Last"))]
    last.rename(last.with_suffix(".later"))
    did = box.python(f"""import transcribe_meetings as t
real, did, off, last = t.upgrade, [], [True], Path({str(last)!r})
def upgrade(j, audio):
    did.append(j.stem.split()[-1])
    return real(j, audio)
def notes(limit=None):
    did.append("notes")
    if not last.exists() and did.count("notes") == 1:
        last.with_suffix(".later").rename(last)
        t.kick_accurate_pass()
    return 0
t.upgrade, t.notes_pass, t.on_ac_power = upgrade, notes, lambda: not (did == ["First"] and off and off.pop())
sys.argv[0] = "transcribe_meetings.py"
t.main()
out(did)""", "--nightly", env=NIGHT)
    same(did, ["First", "notes", "Second", "Last", "notes"], "what was done, in this order")


@case("nightly", "model-that-hangs")
def hangs(box: Box):
    "A model that never comes to an end is stopped, the log says how far it was, and the draft stays."
    j = draft(box)
    before = disk(box.meetings)
    box.plan("venv-python", {"sleep": 60})
    done = night(box, env={"WORKER_TIMEOUT": "2"})
    expect(f"accurate pass FAILED {STEM}: venv-python " in done.stdout and "was stopped after" in done.stdout, done.stdout)
    same(changed(before, disk(box.meetings)), [], "changed files")
    box.plan("venv-python", {})
    night(box)
    same(load_json(j)["status"], "accurate", "after the next run")


@case("nightly", "draft-renamed-meanwhile")
def renamed_meanwhile(box: Box):
    "A draft that is renamed in Finder while another one is done does not end the run."
    one, two, three = (draft(box, f"2026-11-0{d} 09.00 Calculus") for d in (3, 4, 5))
    for i, j in enumerate((one, two, three)):
        os.utime(j, (i + 1, i + 1))
    box.plan("venv-python", {"sleep": 3})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env=NIGHT)
    box.until("the model was not started", lambda: box.calls("venv-python"))
    for f in list(two.parent.glob(f"{two.stem}.*")):
        f.rename(f.with_name(f.name.replace("Calculus", "Renamed")))
    same((run.wait(30), load_json(one)["status"], load_json(three)["status"]), (0, "accurate", "accurate"), "exit and the other two")
    box.plan("venv-python", {})
    night(box)
    same(load_json(two.with_name(two.name.replace("Calculus", "Renamed")))["status"], "accurate", "the renamed one after the next run")


@case("nightly", "one-bad-recording")
def one_bad(box: Box):
    "A recording that cannot be read does not hold up the others, and does not use up --limit."
    bad, good = draft(box, "2026-11-03 09.00 Bad", sound=False), draft(box, "2026-11-04 09.00 Good")
    os.utime(bad, (1, 1))
    box.write("meetings/Processed/Calculus/2026-11-03 09.00 Bad.m4a", "not audio")
    night(box, "--limit", "1")
    same((load_json(bad)["status"], load_json(good)["status"]), ("draft", "accurate"), "lectures")


@case("nightly", "stray-json")
def stray(box: Box):
    "Files in Transcripts that are not transcripts do not stop the pass."
    j = draft(box)
    box.write("meetings/Transcripts/half.json", '{"turns": [')
    box.write("meetings/Transcripts/Calculus/homework.json", '["a list, not a lecture"]')
    done = night(box, ok=None)
    same((done.returncode, load_json(j)["status"]), (0, "accurate"), "exit and lecture")


@case("nightly", "course-folder-away")
def folder_away(box: Box):
    "When one class's course folder cannot be reached, lectures of the other classes still get their accurate version."
    box.write("meetings/Vocab/Physics.txt", f"@folder: {box.write('unplugged', '')}/PHY180/Lectures\n")
    accurate(box, "2026-11-03 09.00 Physics", "Physics", math_version=1)
    j = draft(box)
    done = night(box, ok=None)
    same((done.returncode, load_json(j)["status"]), (0, "accurate"), "exit and lecture")


@case("nightly", "course-folder-comes-back")
def folder_back(box: Box):
    "A lecture finished while its course folder was away is copied there by a later run, in place of the draft that was there."
    school = course(box)
    box.pipeline("--publish-all")
    j = draft(box)
    box.pipeline("--publish-all")
    school.parent.parent.rename(box.root / "unplugged")
    box.write("school", "")
    done = night(box)
    same((load_json(j)["status"], "no copy of" in done.stdout), ("accurate", True), "the lecture, and whether the log says so")
    (box.root / "school").unlink()
    (box.root / "unplugged").rename(box.root / "school")
    same(load_json(school / j.name)["status"], "draft", "the copy until then")
    box.pipeline()
    same({f: (school / f).read_bytes() for f in box.files(school)}, {f: j.with_name(f).read_bytes() for f in family(STEM, ".md", ".json", ".srt")},
         "the course folder after the next draft run")


def disk_gone(box: Box, *args, env=NIGHT) -> None:
    "A nightly run that finds the disk with the lectures unplugged as soon as it has begun. After it the disk is back."
    box.python("""import transcribe_meetings as t
here, elsewhere = t.MEETINGS_DIR, t.MEETINGS_DIR.with_name("unplugged")
def without_disk(step):
    def run(*args):
        here.rename(elsewhere)
        try:
            return step(*args)
        finally:
            elsewhere.rename(here)
    return run
t.share_owed, t.nightly = without_disk(t.share_owed), without_disk(t.nightly)
sys.argv[0] = "transcribe_meetings.py"
t.main()""", "--nightly", *args, env=env)


@case("nightly", "disk-gone-for-a-moment")
def gone_for_a_moment(box: Box):
    "Unplugged during a run, the disk's lectures are not taken for deleted: what still waits for one stays, and so does what a cloud client has read."
    school = course(box)
    named, waiting = accurate(box), draft(box, "2026-11-05 14.10 Calculus")
    kept = [Path(p) for p in box.python(f"""import transcribe_meetings as t
j, waiting = Path({str(named)!r}), Path({str(waiting)!r})
notes = [t.owed_copy(j), t.owed_name(j), t.answers_file(waiting)]
t.save(*t.owe_copy(j, "Calculus"), (notes[1], json.dumps(str(j))), (notes[2], "{{}}"))
out(notes)""")]
    with Cloud(box, ["Today we define the derivative."]) as cloud:
        disk_gone(box)
        same(([f.exists() for f in kept], cloud.asked), ([True] * 3, []), "copy owed, topic owed, answers kept; and requests")
        waiting.chmod(0)
        night(box, ok=None)
        waiting.chmod(0o644)
        same((kept[2].exists(), cloud.asked), (True, []), "answers kept while only the draft can't be read; and requests")
        night(box)
    same(([f.exists() for f in kept], len(cloud.asked) > 0, load_json(waiting)["status"]), ([False] * 3, True, "accurate"), "the same with the disk back")
    same(box.files(school), sorted(family(named.stem, ".md", ".json", ".srt") + family(waiting.stem, ".md", ".json", ".srt")), "the course folder")


@case("nightly", "word-list-closed-for-one-run")
def list_closed(box: Box):
    "The class's word list, which names its course folder, can't be read during one run. The lecture finished then is copied there by the next one."
    school = course(box)
    j = draft(box)
    box.pipeline("--publish-all")
    words = box.meetings / "Vocab/Calculus.txt"
    words.chmod(0)
    said = [night(box).stdout, box.pipeline().stdout]
    words.chmod(0o644)
    same([load_json(f)["status"] for f in (j, school / j.name)], ["accurate", "draft"], f"the lecture and its copy until then; {said}")
    box.pipeline()
    same([load_json(f)["status"] for f in (j, school / j.name)], ["accurate"] * 2, "the lecture and its copy")


@case("nightly", "very-long-name")
def very_long_name(box: Box):
    "A file of another program with a name as long as a disk allows does not stop the run."
    j = draft(box)
    (box.transcripts / f"{'x' * 245}.json").write_text("[]")
    night(box)
    same(load_json(j)["status"], "accurate", "the lecture")


@case("nightly", "app-quit-meanwhile")
def app_quit(box: Box):
    "Lectern is quit during Run now, so that nobody reads what the pass says any more. It finishes both lectures."
    lectures = [draft(box), draft(box, "2026-11-05 14.10 Calculus")]
    box.python("""import transcribe_meetings as t
real = t.upgrade
def upgrade(*args, **more):
    unread, said = os.pipe()
    os.close(unread)
    os.dup2(said, 1), os.dup2(said, 2)
    return real(*args, **more)
t.upgrade = upgrade
sys.argv[0] = "transcribe_meetings.py"
t.main()""", "--nightly", "--force", env=NIGHT, ok=None)
    same([load_json(j)["status"] for j in lectures], ["accurate"] * 2, "the lectures")


@case("nightly", "course-copy-locked")
def copy_locked(box: Box):
    "A copy in the course folder that is locked in Finder is left alone, the runs until then leave nothing behind there, and once it is unlocked the next one replaces it."
    school = course(box)
    j = draft(box)
    box.pipeline("--publish-all")
    os.chflags(school / f"{STEM}.md", stat.UF_IMMUTABLE)
    said = night(box).stdout + box.pipeline().stdout + box.pipeline().stdout
    left = sorted(os.listdir(school)), box.files(box.caches / "meeting-transcriber-saves"), load_json(school / j.name)["status"]
    os.chflags(school / f"{STEM}.md", 0)
    same(left, (family(STEM, ".md", ".json", ".srt"), [], "draft"), "the course folder, what is still to be saved, and the copy")
    expect(f"{STEM}.md is locked in Finder" in said, said)
    box.pipeline()
    same([load_json(f)["status"] for f in (j, school / j.name)], ["accurate"] * 2, "the lecture and its copy")


@case("nightly", "killed-in-the-model")
def killed(box: Box):
    "Killed while the model runs, the draft is as it was, and the next run finishes it."
    j = draft(box)
    before = disk(box.meetings)
    box.plan("venv-python", {"sleep": 30})
    (box.root / "tmp").mkdir(exist_ok=True)
    run = box.start([RUN.python, PIPELINE, "--nightly"], env={**NIGHT, "TMPDIR": box.root / "tmp"})
    box.until("the model was not started", lambda: box.calls("venv-python"))
    box.stop(run)
    same(changed(before, disk(box.meetings)), [], "changed files")
    box.plan("venv-python", {})
    night(box)
    same((load_json(j)["status"], box.files(j.parent)), ("accurate", family(STEM)), "after the next run")


@case("nightly", "killed-while-saving")
def killed_saving(box: Box):
    "Killed while it writes the finished lecture, the lecture is still in the list, and the next run finishes it."
    j = draft(box)
    box.python("import signal, transcribe_meetings as tm\n"
               "tm.write_outputs = lambda *a, **k: os.kill(os.getpid(), signal.SIGKILL)\n"
               "sys.argv = ['transcribe_meetings.py', '--nightly']\ntm.main()", env=NIGHT, ok=False)
    night(box)
    same((j.exists() and load_json(j)["status"], [l["stem"] for l in load_json(box.transcripts / "index.json")["lectures"]]),
         ("accurate", [STEM]), "after the next run")


def lost(box: Box, stem: str, left: str) -> dict:
    """A lecture as a stopped 0.0.18 left it, or as someone deleted it: the kept draft, and of the finished version what `left` says."""
    j = accurate(box, stem, was=[turn(0, 4, f"The draft of {stem}.")])
    tone(box.meetings / load_json(j)["audio"], 6)
    if left == "half the JSON":
        j.write_text(j.read_text()[:200])
    else:
        j.unlink()
    for ext in (".md", ".srt") if left == "nothing" else ():
        j.with_suffix(ext).unlink()
    return j


@case("nightly", "lost-lecture-comes-back")
def comes_back(box: Box):
    "A lecture that 0.0.18 lost while it saved is brought back and finished by the next run. One that may have been deleted is not."
    school = course(box)
    half, page = lost(box, "2026-11-03 09.00 Calculus", "half the JSON"), lost(box, "2026-11-04 09.00 Calculus", "the page")
    deleted = lost(box, "2026-11-05 09.00 Calculus", "nothing")
    gone = lost(box, "2026-11-06 09.00 Calculus", "the page")
    (box.meetings / f"Processed/Calculus/{gone.stem}.m4a").unlink()
    was = {f: half.with_name(f).read_bytes() for f in family(half.stem, ".md", ".json", ".srt")}
    before = disk(box.meetings)
    night(box)
    same(changed(before, disk(box.meetings)), [], "changed while iCloud may still be bringing the rest")
    night(box, env={"LOST_AFTER": "0"})
    same([load_json(j)["status"] for j in (half, page)], ["accurate"] * 2, "the lost lectures")
    same(heard(half), f"The draft of {half.stem}.", "what the first one says")
    same({f: (box.meetings / "Replaced/stopped/Calculus" / f).read_bytes() for f in was}, was, "what was there of its finished version")
    same((deleted.exists(), gone.exists()), (False, False), "the deleted one, and the one without a recording")
    same(sorted({f[:10] for f in box.files(school)}), ["2026-11-03", "2026-11-04"], "lectures in the course folder")


@case("nightly", "lost-lecture-by-command")
def back_by_command(box: Box):
    "--bring-back also takes a lecture of which only the draft and the recording are left, by name or all, and --dry-run changes nothing."
    one, two = (lost(box, f"2026-11-0{d} 09.00 Calculus", "nothing") for d in (3, 4))
    kept = accurate(box, "2026-11-05 09.00 Calculus", was=[turn(0, 4, "The draft said this.")])
    env, before = {"LOST_AFTER": "0"}, disk(box.meetings)
    done = box.pipeline("--bring-back", "--dry-run", env=env)
    same([line[20:] for line in done.stdout.splitlines()], [f"would bring back Calculus/{j.stem}: only its kept draft is there" for j in (one, two)]
         + ["2 lecture(s) would come back"], "what --dry-run says")
    same(changed(before, disk(box.meetings)), [], "changed by --dry-run")
    expect("nothing was changed" in box.pipeline("--bring-back", "--dryrun", env=env, ok=False).stdout, "a mistyped option")
    box.pipeline("--bring-back", two.stem, env=env)
    same((one.exists(), load_json(two)["status"], heard(two)), (False, "draft", f"The draft of {two.stem}."), "the named one")
    box.pipeline("--bring-back", env=env)
    same((load_json(one)["status"], load_json(kept)["status"]), ("draft", "accurate"), "all, and a lecture that was never lost")
    same([l["stem"] for l in load_json(box.transcripts / "index.json")["lectures"]], [kept.stem, two.stem, one.stem], "the list")


@case("nightly", "lost-lecture-stays-lost")
def stays_lost(box: Box):
    "What --bring-back can't bring back it does not count, and says why."
    one, two = lost(box, "2026-11-03 09.00 Calculus", "nothing"), draft(box, "2026-11-04 09.00 Calculus")
    two.write_bytes(two.read_bytes()[:200])
    os.chflags(one.with_suffix(".fast.md"), stat.UF_IMMUTABLE)
    said = [[line[20:].split("; looked in")[0] for line in box.pipeline("--bring-back", j.stem, env={"LOST_AFTER": "0"}).stdout.splitlines()]
            for j in (one, two)]
    os.chflags(one.with_suffix(".fast.md"), 0)
    same(said[0], [f"bringing back Calculus/{one.stem}: only its kept draft is there",
                   f"could not bring back Calculus/{one.stem}: {one.stem}.fast.md is locked in Finder", "0 lecture(s) came back"], "a locked file")
    same((len(said[1]), "no draft was kept" in said[1][0], said[1][-1]), (2, True, "0 lecture(s) came back"), f"one that was cut off: {said[1]}")


@case("nightly", "lost-lecture-whole-in-course-folder")
def whole_in_course(box: Box):
    "A finished lecture whose JSON was cut off gets it back from its course folder. Nothing is transcribed again, and the notes stay as they are."
    course(box)
    box.plan("claude", {"answers": [ANSWER]})
    j = accurate(box, was=[turn(0, 4, "The draft said this.")], duration=900.0)
    box.write(f"meetings/Transcripts/Calculus/{STEM}.notes.md", "notes, and a line of my own\n")
    box.pipeline("--publish-all")
    want = {f: j.with_name(f).read_bytes() for f in box.files(j.parent)}
    j.write_bytes(want[j.name][:200])
    night(box, env={"LOST_AFTER": "0", **NOTES_ON})
    same({f: j.with_name(f).read_bytes() for f in box.files(j.parent)}, want, "the lecture's files")
    same(box.calls("claude"), [], "asked of Claude")
    same((box.calls("venv-python"), box.files(box.meetings / "Replaced")), ([], []), "work for the model, and replaced files")


@case("nightly", "lost-lecture-keeps-what-was-added")
def keeps_added(box: Box):
    "Notes and corrections someone added to a lost lecture are kept in Replaced before it is transcribed again."
    school = course(box)
    j = lost(box, STEM, "half the JSON")
    box.write(f"meetings/Transcripts/Calculus/{STEM}.notes.md", "a line of my own\n")
    box.write(school / f"{STEM}.md", "corrected right here\n")
    night(box, env={"LOST_AFTER": "0"})
    same(load_json(j)["status"], "accurate", "the lecture")
    kept = box.meetings / "Replaced/stopped/Calculus"
    same([(kept / f"{STEM}{ext}").read_text() for ext in (".notes.md", " (course folder).md")], ["a line of my own\n", "corrected right here\n"], "what was kept")


@case("nightly", "lost-lecture-not-twice")
def not_twice(box: Box):
    "A lecture deleted but for its subtitles does not come back by itself. One that was moved, or transcribed again, is not lost. One without a draft is named."
    deleted = accurate(box, "2026-11-03 09.00 Calculus", was=[turn(0, 4, "Deleted.")])
    moved = accurate(box, "2026-11-04 09.00 Calculus", was=[turn(0, 4, "Moved.")])
    again = lost(box, "2026-11-05 09.00 Calculus", "the page")
    accurate(box, "2026-11-05 09.00 Calculus (2)", audio=load_json(again.with_name(f"{again.stem}.fast.json"))["audio"])
    only = draft(box, "2026-11-06 09.00 Calculus")
    for j in (deleted, moved):
        tone(box.meetings / load_json(j)["audio"], 6)
    deleted.unlink(), deleted.with_suffix(".md").unlink()
    (box.transcripts / "Week 9").mkdir()
    for ext in (".md", ".json", ".srt"):
        moved.with_suffix(ext).rename(box.transcripts / "Week 9" / f"{moved.stem}{ext}")
    only.write_text(only.read_text()[:300])
    env, before = {"LOST_AFTER": "0"}, disk(box.meetings)
    night(box, env=env)
    same(changed(before, disk(box.meetings)), [], "changed by a night")
    said = [line[20:] for line in box.pipeline("--bring-back", "--dry-run", env=env).stdout.splitlines()]
    same((said[0], said[1].split(":")[0], said[2:]), (f"would bring back Calculus/{deleted.stem}: only its kept draft is there",
         f"Calculus/{only.stem} stays as it is", ["1 lecture(s) would come back"]), "what --bring-back would do")


@case("nightly", "name-of-a-lost-lecture")
def name_taken(box: Box):
    "A new recording with the name of a lost lecture gets a number, so that its draft does not write over the last text of the other."
    j = lost(box, "New Recording 5", "nothing")
    kept = j.with_name("New Recording 5.fast.json").read_bytes()
    box.plan("fluidaudiocli", {"text": "Another lecture."})
    box.pipeline(tone(box.inbox / "Calculus/New Recording 5.m4a", 3), env={**NIGHT, "NAMER": "0", "MODEL_FAST": "v2"})
    expect(j.with_name("New Recording 5 (2).md").exists() or j.with_name("New Recording 5 (2).fast.md").exists(), f"no second lecture: {box.files(j.parent)}")
    night(box)
    same(j.with_name("New Recording 5.fast.json").read_bytes(), kept, "the lost lecture's draft")


@case("nightly", "course-folder-away-while-renamed")
def renamed_away(box: Box):
    "A lecture that gets its topic, or turns out to be a second recording, while its course folder is away leaves no old copy there."
    school = course(box)
    old = accurate(box, "2026-11-04 14.12 Calculus", duration=660, quality={"rating": "poor", "words_per_min": 1, "draft_share": 0.0, "why": ""})
    j = long_draft(box)
    box.pipeline("--publish-all")
    same(len(box.files(school)), 6, "copies before")
    school.parent.parent.rename(box.root / "unplugged")
    box.write("school", "")
    box.plan("venv-python", {"print": {"--topic": "Chain rule"}})
    night(box, env={"NAMER": "1"})
    expect(j.with_name(f"{STEM} – Chain rule.md").exists(), "the lecture did not get its topic")
    (box.root / "school").unlink()
    (box.root / "unplugged").rename(box.root / "school")
    box.pipeline()
    same(box.files(school), family(f"{STEM} – Chain rule", ".md", ".json", ".srt"), "the course folder when it is back")
    same(load_json(old)["alternate_of"], f"{STEM} – Chain rule", "what the second recording points to")


def cramped(box: Box, *args, kb: int):
    """The pipeline on a disk where no file can grow past `kb`."""
    return box.cramped([RUN.python, PIPELINE, *args], kb, env=NIGHT, ok=None)


@case("nightly", "disk-full-while-saving")
def disk_full(box: Box):
    "When the finished lecture does not fit on the disk, the draft is still the lecture, and the next run finishes it."
    # One word 900 times would be a loop, which goes, and the sound of a longer lecture would fill the disk first.
    j = draft(box, duration=2.0, turns=[turn(0, 2, " ".join(f"limit{i}" for i in range(900)))])
    done = cramped(box, "--nightly", kb=80)
    expect("File too large" in done.stdout + done.stderr, "the disk was not full: " + done.stdout)
    same([l["stem"] for l in load_json(box.transcripts / "index.json")["lectures"]], [STEM], "lectures in the list")
    night(box)
    same(load_json(j)["status"], "accurate", "after the next run")


@case("nightly", "disk-full-maths")
def disk_full_maths(box: Box):
    "When a transcript cannot be written again with its maths, the old one is still there."
    j = accurate(box, math_version=None, turns=[turn(0, 4, "limit " * 900 + "end.")])
    before = j.read_text()
    done = cramped(box, "--math", kb=80)
    expect("File too large" in done.stdout + done.stderr, "the disk was not full: " + done.stdout)
    expect(j.read_text() == before, f"{len(j.read_text())} of the transcript's {len(before)} characters are left")


@case("nightly", "two-runs-at-once")
def two_runs(box: Box):
    "A second run while one is working leaves at once, and each draft is transcribed once."
    j = draft(box)
    box.plan("venv-python", {"sleep": 4})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env=NIGHT)
    box.until("the model was not started", lambda: box.calls("venv-python"))
    same(night(box).stdout, "", "what the second run says")
    same((run.poll(), load_json(j)["status"]), (None, "draft"), "the first run, still going")
    same((run.wait(20), len(box.calls("venv-python")), load_json(j)["status"]), (0, 1, "accurate"), "exit, runs of the model, lecture")


@case("nightly", "recorded-meanwhile")
def recorded_meanwhile(box: Box):
    "A lecture recorded while the accurate pass is at work gets its draft at once, not when the pass is through, and the pass then does it too."
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    j = draft(box)
    box.plan("venv-python", {"sleep": 5})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env=NIGHT)
    box.until("the model was not started", lambda: box.calls("venv-python"))
    new = "2026-11-05 14.10 Calculus"
    box.pipeline(tone(box.inbox / "Calculus" / f"{new}.m4a"), env=NIGHT)
    same((run.poll(), load_json(j.with_name(f"{new}.json"))["status"], load_json(j)["status"]), (None, "draft", "draft"),
         "the pass, still going, the new lecture, and the one it works on")
    same((run.wait(20), load_json(j)["status"]), (0, "accurate"), "when the pass is through")
    night(box)
    same(load_json(j.with_name(f"{new}.json"))["status"], "accurate", "the new lecture after the next run")


for flag in ("--redo-damaged", "--redo-all", "--rename-all", "--chapters", "--math", "--notes"):
    @case("nightly", f"busy{flag[1:]}", args=(flag,))
    def busy(box: Box, flag):
        "While the accurate pass is running, a command that rewrites transcripts refuses, says so, and changes nothing."
        accurate(box, "2026-11-04 14.10 Calc", version=1, was=[turn(0, 4, "Fine.")], turns=[turn(0, 4, "wait " * 40)], math_version=None)
        course(box, words="@match: Calc\n")
        before = disk(box.meetings)
        with open(box.caches / "meeting-transcriber-nightly.lock", "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            done = box.pipeline(flag, ok=False)
        expect("the accurate pass is running; try again when it has finished" in done.stdout, done.stdout)
        same(changed(before, disk(box.meetings)), [], "changed files")


@case("nightly", "no-model-installed")
def no_venv(box: Box):
    "Without Lectern's venv the pass fails and says what to do, and the draft stays."
    if (REPO / "vendor/venv/bin/python").exists():
        raise Skip("this checkout has its own venv, which the pass would use")
    draft(box)
    before = disk(box.meetings)
    done = night(box, env={"VENV_PYTHON": box.root / "gone/python"}, ok=False)
    expect(f"accurate pass skipped: {box.root / 'gone/python'} missing (open Lectern, which installs it" in done.stdout, done.stdout)
    same(changed(before, disk(box.meetings)), [], "changed files")


@case("nightly", "waits-for-another-network")
def on_a_hotspot(box: Box):
    "On a phone's hotspot or in Low Data Mode a missing overnight model or its tools are not fetched, the draft stays, and that is no failure."
    draft(box, turns=[turn(0, 4, "Today we define the derivative of a function at a point.")])
    before, box.overnight_model = disk(box.meetings), False
    why = "for another network, because this Mac is on a hotspot or in Low Data Mode"
    for marks in ("EXPENSIVE", "CONSTRAINED", "EXPENSIVE,ULTRA_CONSTRAINED"):
        box.plan("ifconfig", {"marks": marks})
        expect(f"accurate pass skipped: its model waits {why}" in night(box).stdout, f"{marks}: it does not say why")
    box.json("home/Library/Application Support/Lectern/setup.json", {"completed": True})
    os.utime(box.home / "Library/Application Support/Lectern/setup.json", (1_700_000_000,) * 2)   # finished long ago
    done = night(box, env={"VENV_PYTHON": box.root / "gone/python"})
    expect(f"accurate pass skipped: its tools wait {why}" in done.stdout, done.stdout)
    same((box.calls("venv-python"), changed(before, disk(box.meetings)), {c["argv"][-1] for c in box.calls("ifconfig")}), ([], [], {"en0"}),
         "calls of the model, changed files, and the connection that was looked at")
    # A model that is here needs no network, so the pass runs there too. The one that names lectures is only fetched elsewhere.
    box.overnight_model = True
    night(box, env={"NAMER": "1"})
    same([load_json(j)["status"] for j in box.transcripts.glob("Calculus/*.json") if ".fast." not in j.name], ["accurate"], "the lecture")
    named = [c["argv"][1:] for c in box.calls("venv-python") if c["argv"][0].endswith("namer.py")]
    box.plan("ifconfig", {})
    draft(box, "2026-11-05 14.10 Calculus", turns=[turn(0, 4, "Today we integrate the function over a closed interval.")])
    night(box, env={"NAMER": "1"})
    same((named, [c["argv"][1:] for c in box.calls("venv-python") if c["argv"][0].endswith("namer.py")][len(named):]),
         ([["--topic"]], [["--topic", "--download-if-missing"]]), "how the namer was asked, there and elsewhere")


@case("nightly", "model-does-not-come")
def no_model(box: Box):
    "When the overnight model can't be fetched the pass is not started, the drafts stay, and the last line says why."
    for stem in (STEM, "2026-11-05 14.10 Calculus"):
        draft(box, stem)
    before, box.overnight_model = disk(box.meetings), False
    done = night(box, "--force")
    expect("accurate pass skipped: its model is not on this Mac yet, and nothing answers" in done.stdout, done.stdout)
    same((box.calls("venv-python"), changed(before, disk(box.meetings))), ([], []), "calls of the model and changed files")


@case("nightly", "model-of-ones-own")
def own_model(box: Box):
    "A model set by hand in ACCURATE_MODEL is the worker's to find, so the pass runs without Lectern's own model, also on a hotspot."
    j = draft(box, turns=[turn(0, 4, "Today we define the derivative of a function at a point.")])
    (box.work / "models.json").unlink()   # an install on which nobody has chosen a model in the window
    box.overnight_model = False
    box.plan("ifconfig", {"marks": "EXPENSIVE"})
    own = {"ACCURATE_MODEL": "someone/whisper-of-their-own"}
    done = night(box, env=own)
    same(load_json(j)["status"], "accurate", f"the lecture, after {done.stdout[-400:]}")
    box.pipeline(env=own)
    status = (box.caches / "meeting-transcriber.status").read_text()
    expect("accurate waits" not in status, f"the watchdog is told that the model is missing: {status}")


@case("nightly", "second-run-changes-nothing")
def second_run(box: Box):
    "Run again with nothing new, it starts no model and rewrites no file."
    course(box)
    draft(box)
    night(box)
    before = disk(box.root / "school") | disk(box.meetings)
    night(box)
    same((len(box.calls("venv-python")), changed(before, disk(box.root / "school") | disk(box.meetings))), (1, []),
         "runs of the model, changed files")


# ---------------------------------------------------------------- what is remembered of each lecture between runs


REMEMBERED = "caches/meeting-transcriber-lectures.json"


def catalogue(box: Box) -> list:
    return [{k: v for k, v in l.items() if k != "updated"} for l in load_json(box.transcripts / "index.json")["lectures"]]


def planted(box: Box, rating="planted", **more) -> str:
    """What is remembered now, but with another quality for each lecture. It shows in the catalogue when a run goes by it."""
    kept = load_json(box.root / REMEMBERED)
    for _, head in kept["lectures"].values():
        head["quality"] = {"rating": rating}
    return json.dumps({**kept, **more})


def said_by(run) -> list[str]:
    """The log of a run without the times."""
    return [line[20:] for line in run.stdout.splitlines()]


@case("nightly", "remembered-until-the-file-changes")
def edited(box: Box):
    "What a run remembers of a lecture is used by the next one, but not after an edit, also one that keeps the file's size and date."
    j = accurate(box)
    night(box)
    box.write(REMEMBERED, planted(box))
    night(box)
    same([l["quality"] for l in catalogue(box)], ["planted"], "quality while the file is as it was")
    was, text = j.stat(), j.read_text()
    j.write_text(text.replace('"rating": "good"', '"rating": "fair"'))
    os.utime(j, ns=(was.st_atime_ns, was.st_mtime_ns))
    same((j.stat().st_size, j.stat().st_mtime_ns, j.stat().st_ino), (was.st_size, was.st_mtime_ns, was.st_ino), "size, date and number of the file")
    night(box)
    same([l["quality"] for l in catalogue(box)], ["fair"], "quality after the edit")
    j.unlink()
    night(box)
    same((catalogue(box), load_json(box.root / REMEMBERED)["lectures"]), ([], {}), "the catalogue and what is remembered, once the lecture is deleted")


@case("nightly", "remembered-damaged")
def remembered_damaged(box: Box):
    "What is remembered counts for nothing when its file is damaged, or was written by another version: every lecture is read again."
    accurate(box)
    said = said_by(night(box))
    right, good = catalogue(box), load_json(box.root / REMEMBERED)
    for text in ("", '{"made_by": [', "[]", "{}", "null", json.dumps({**good, "lectures": None}), json.dumps({**good, "lectures": [1]}),
                 json.dumps({**good, "lectures": {k: 5 for k in good["lectures"]}}),
                 json.dumps({**good, "lectures": {k: [mark, None] for k, (mark, _) in good["lectures"].items()}}),
                 json.dumps({**good, "lectures": {k: [mark, {}] for k, (mark, _) in good["lectures"].items()}}),
                 planted(box, made_by=[0, *good["made_by"][1:]]), planted(box, made_by=[good["made_by"][0], 60.0, 4.0])):
        box.write(REMEMBERED, text)
        same((said_by(night(box)), catalogue(box)), (said, right), f"log and catalogue after {text[:200]!r}")
        same(load_json(box.root / REMEMBERED), good, f"what is remembered after {text[:200]!r}")


@case("nightly", "remembered-nowhere")
def remembered_nowhere(box: Box):
    "When what is remembered can't be saved, a night ends the same and says nothing of it."
    course(box)
    draft(box)
    accurate(box, "2026-11-03 14.10 Calculus", turns=LONG)
    for name in ("meetings", "school"):
        (box.root / name).mkdir(exist_ok=True)
        shutil.copytree(box.root / name, box.root / "start" / name)
    ends = []
    for blocked in (False, True):
        for name in ("meetings", "school") if blocked else ():
            shutil.rmtree(box.root / name)
            shutil.copytree(box.root / "start" / name, box.root / name)
        if blocked:
            (box.root / REMEMBERED).unlink()
            (box.root / REMEMBERED).mkdir()   # a file can't take the place of a folder
        runs = [night(box), night(box), box.pipeline(env=NIGHT)]
        ends.append(([[re.sub(r"\d+s\b", "…s", line) for line in said_by(r)] for r in runs], catalogue(box),
                     {str(p.relative_to(box.root)): heard(p) for p in sorted(box.transcripts.rglob("*.json")) if p.name != "index.json"}))
    same(ends[1], ends[0], "logs, catalogue and transcripts")
    same([l["pass"] for l in ends[1][1]], ["accurate"] * 2, "the lectures")
    same([f for f in os.listdir(box.caches) if "lectures" in f], [Path(REMEMBERED).name], "what is left in the caches folder")


@case("nightly", "remembered-draft")
def remembered_draft(box: Box):
    "A draft that an earlier run has already seen is still a draft: the status file names it with its length, and the night finishes it."
    j = draft(box)
    status = lambda: [line for line in (box.caches / "meeting-transcriber.status").read_text().splitlines() if line.startswith("draft ")]
    for run in ("first", "second"):
        box.pipeline()
        same(status(), [f"draft {j.stat().st_mtime:.0f} 6 Calculus/{STEM}.json"], f"the status after the {run} run")
    said = night(box).stdout
    box.pipeline()   # only this one writes the status
    same((load_json(j)["status"], said.count("upgraded 1 transcript(s), 0 draft(s) left"), status()), ("accurate", 1, []), f"the lecture, the log and the status; {said}")


@case("nightly", "remembered-and-then-moved")
def remembered_moved(box: Box):
    "A lecture that an earlier run has seen is moved to another class: it gets that class, and keeps every word."
    box.write("meetings/Vocab/Physics.txt", "")
    j = accurate(box, was=LONG, turns=LONG)
    night(box)
    before = load_json(j)
    (box.transcripts / "Physics").mkdir()
    for f in family(STEM):
        (j.parent / f).rename(box.transcripts / "Physics" / f)
    said = night(box).stdout
    same(said.count(f"{STEM} was moved from Calculus to Physics"), 1, "times the log says so")
    same(load_json(box.transcripts / f"Physics/{STEM}.json"), {**before, "class": "Physics"}, "the transcript")
    same([(l["class"], l["json"]) for l in catalogue(box)], [("Physics", f"Physics/{STEM}.json")], "the catalogue")


@case("nightly", "remembered-chapters-and-maths")
def remembered_chapters(box: Box):
    "Chapters that go missing from the page come back, a lecture whose turns can't be read is reported by every run, and maths that is due is added with every word kept."
    j, odd = accurate(box, turns=LONG), accurate(box, "2026-11-05 14.10 Calculus", chapters=BREAKS)
    box.json(odd.relative_to(box.root), {**load_json(odd), "turns": [{"text": "Nobody said this."}]})
    with odd.with_suffix(".md").open("a") as f:
        f.write("## 05:10\n\n## 10:12\n")   # so that nothing else is wrong with it
    failed = f"chapters FAILED for {odd.stem}: 'speaker'"
    same(said_by(night(box)).count(failed), 1, "reported by the first run")
    page, data = j.with_suffix(".md"), load_json(j)
    same(headings(j), ["## 05:10", "## 10:12"], "chapters")
    whole = page.read_text()
    page.write_text(re.sub(r"## .*\n\n?", "", whole))
    same(headings(j), [], "chapters once they are taken out")
    same(said_by(night(box)).count(failed), 1, "reported by the second run")
    same((page.read_text(), load_json(j)), (whole, data), "the page and the transcript")
    box.json(j.relative_to(box.root), {k: v for k, v in data.items() if k != "math_version"})
    box.pipeline("--chapters")   # so that it is remembered before its maths is looked at
    night(box)
    same(load_json(j)["turns"], [{**t, **({"math": new["math"], "math_spans": new["math_spans"]} if "math" in new else {})}
                                 for t, new in zip(data["turns"], load_json(j)["turns"])], "the turns with their maths")
    same([t["math"] for t in load_json(j)["turns"] if "math" in t], ["Here is $x^2$."], "maths")


# ---------------------------------------------------------------- long lectures


LONG = [turn(0, 20, "Last time we met limits."), turn(100, 120, "Here is x squared."), turn(310, 330, "Now the derivative."),
        turn(340, 360, "It is a limit too."), turn(612, 632, "See you on Thursday.")]
BREAKS = [{"turn": 2, "start": 310, "heading": "05:10"}, {"turn": 4, "start": 612, "heading": "10:12"}]


def long_draft(box: Box):
    """Eleven quiet minutes, already drafted."""
    j = draft(box, sound=False, turns=LONG, duration=660, acoustics={"peak_dbfs": -9.0})
    ffmpeg("-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono", "-t", 660, tone(box.meetings / load_json(j)["audio"]))
    box.plan("fluidaudiocli", {"segments": [["1", 0, 20]]})
    return j


def headings(j) -> list[str]:
    return [line for line in j.with_suffix(".md").read_text().splitlines() if line.startswith("## ")]


@case("nightly", "long-lecture")
def long_lecture(box: Box):
    "A long lecture gets chapter breaks at its pauses, and one that could barely be heard sends a notification."
    course(box)
    j = long_draft(box)
    night(box)
    same((load_json(j)["chapters"], headings(j)), (BREAKS, ["## 05:10", "## 10:12"]), "chapters")
    same([t["math"] for t in load_json(j)["turns"] if "math" in t], ["Here is $x^2$."], "maths")
    same(load_json(j)["quality"], {"rating": "poor", "words_per_min": 2, "draft_share": 0.0,
                                   "why": "2 words a minute; the accurate model failed on 0 of 5 turns"}, "quality")
    same([c["argv"][1] for c in box.calls("osascript")], [
        'display notification "Calculus 2026-11-04 14.10: 2 words a minute; the accurate model failed on 0 of 5 turns. '
        'An instructor recording may be clearer." with title "Lecture audio was poor"'], "notifications")


@case("nightly", "chapters-without-a-pause")
def no_pause(box: Box):
    "Someone who talks for twenty minutes without a long pause still gets chapters, one every seven and a half minutes or so."
    j = draft(box, turns=[turn(i * 60, i * 60 + 58, f"This is minute {i} of it.") for i in range(20)])
    night(box)
    same((len(load_json(j)["turns"]), [(c["turn"], c["heading"]) for c in load_json(j)["chapters"]], headings(j)),
         (20, [(8, "08:00"), (16, "16:00")], ["## 08:00", "## 16:00"]), "turns and chapters")


@case("nightly", "adds-chapters-and-maths")
def backfills(box: Box):
    "Even by day, lectures from before chapters and maths get both; the spoken words, the kept draft and the file dates do not change."
    school = course(box)
    done = accurate(box, turns=LONG, was=LONG, math_version=None)
    waiting = draft(box, "2026-11-05 14.10 Calculus", sound=False, turns=LONG, math_version=None)
    for j in (done, waiting):
        for f in (j, j.with_suffix(".md")):
            os.utime(f, (1e9, 1e9))
    before, old = disk(box.meetings), {j: load_json(j) for j in (done, waiting)}
    for flag in ("--chapters", "--math"):
        box.pipeline(flag, "--dry-run")
    same(changed(before, disk(box.meetings)), [], "changed by --dry-run")
    night(box, env={"NIGHT_END": "0"})
    after = disk(box.meetings)
    same(changed(before, after), [f"Transcripts/Calculus/{f}" for f in (f"{STEM}.json", f"{STEM}.md", "2026-11-05 14.10 Calculus.json")],
         "changed files")
    same({f: after[f][1] for f in changed(before, after)}, {f: 1e9 for f in changed(before, after)}, "file dates")
    same((load_json(done)["chapters"], headings(done), headings(waiting)), (BREAKS, ["## 05:10", "## 10:12"], []), "chapters")
    for j in (done, waiting):
        new = load_json(j)
        same(new["turns"][1]["math"], "Here is $x^2$.", "maths")
        turns = [{k: v for k, v in t.items() if not k.startswith("math")} for t in new["turns"]]
        same({**new, "turns": turns, "math_version": None}, {**old[j], **({"chapters": BREAKS} if j == done else {})}, "the rest")
    same((school / f"{STEM}.json").read_text(), done.read_text(), "the course folder")


def timed(j) -> list:
    """The words a click can seek to: text, start, end, and whether the time was only guessed."""
    return [(w["text"], round(w["start"], 2), round(w["end"], 2), bool(w.get("guessed"))) for t in load_json(j)["turns"] for w in t.get("words") or []]


@case("nightly", "word-times-for-old-lectures")
def old_word_times(box: Box):
    "Lectures from before word times get them from the kept draft, or by hearing the recording again, or spread over each turn when there is none; the text stays."
    school = course(box)
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    said = "We define the limits."
    bare = [{**turn(10, 14, said, "Instructor"), "words": None}]
    drafted = accurate(box, "2026-10-05 09.00 Calculus", turns=bare, was=[turn(10, 13, "We define limits.")])
    recorded, lost = (accurate(box, f"2026-10-0{day} 09.00 Calculus", turns=bare) for day in (4, 3))
    for j in (drafted, recorded):
        tone(box.meetings / load_json(j)["audio"])
    box.plan("fluidaudiocli", {"words": [["Hello.", 1, 2, 0.9], *([w, 10.1 + i, 10.9 + i, 0.8] for i, w in enumerate(said.split()))]})
    before, old = disk(box.meetings), {j: load_json(j) for j in (drafted, recorded, lost)}
    done = box.pipeline("--backfill-words", "--dry-run")
    same(([line[20:] for line in done.stdout.splitlines()][-1], changed(before, disk(box.meetings))),
         ("3 transcript(s) would get word times; 0 already had them; 0 skipped", []), "what --dry-run says and changes")
    calls = [len(box.calls("fluidaudiocli"))]
    box.pipeline("--backfill-words", "--limit", "1")
    same(changed(before, disk(box.meetings)), [f"Transcripts/Calculus/{drafted.name}"], "changed with --limit 1, the newest lecture first")
    calls.append(len(box.calls("fluidaudiocli")))
    box.pipeline("--backfill-words")
    calls.append(len(box.calls("fluidaudiocli")))
    same({j.stem[:10]: timed(j) for j in old}, {
        "2026-10-05": [("We", 10, 11, False), ("define", 11, 12, False), ("the", 12, 12, True), ("limits.", 12, 13, False)],
        "2026-10-04": [(w, 10.1 + i, 10.9 + i, False) for i, w in enumerate(said.split())],
        "2026-10-03": [(w, 10 + i, 11 + i, True) for i, w in enumerate(said.split())]}, "word times")
    same([b - a for a, b in zip(calls, calls[1:])], [0, 1], "recordings heard for the lecture with a kept draft, and for the others")
    for j, was in old.items():
        now = load_json(j)
        same({**now, "turns": [{**t, "words": None} for t in now["turns"]]}, was, "the rest of the JSON")
        same((school / j.name).read_text(), j.read_text(), "the copy in the course folder")
    same(box.pipeline("--backfill-words").stdout.splitlines()[-1][20:], "0 transcript(s) got word times; 3 already had them; 0 skipped", "a second run")


@case("nightly", "word-times-only-guessed")
def guessed_word_times(box: Box):
    "--guess-only does not hear the recording again."
    j = draft(box, turns=[{**turn(10, 14, "We define the limits."), "words": None}])
    box.pipeline("--backfill-words", "--guess-only")
    same((timed(j), box.calls("fluidaudiocli")), ([(w, 10 + i, 11 + i, True) for i, w in enumerate("We define the limits.".split())], []), "word times, models used")


@case("nightly", "word-times-dry-run", known="--backfill-words --dry-run hears every recording from start to end before it says what it would do")
def word_times_dry_run(box: Box):
    "--dry-run lists the lectures it would fill without hearing them, which for a term of lectures takes hours."
    draft(box, turns=[{**turn(0, 4, "We define the limits."), "words": None}])
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    done = box.pipeline("--backfill-words", "--dry-run")
    expect("1 transcript(s) would get word times; " in done.stdout, done.stdout)
    same(box.calls("fluidaudiocli"), [], "models used")


@case("nightly", "word-times-cost-no-notes")
def word_times_no_notes(box: Box):
    "Notes are not written again because a lecture got its word times, as they are not for chapters or maths."
    course(box)
    j = accurate(box, duration=660, turns=[{**turn(10, 14, "We define the limits."), "words": None}])
    os.utime(j, (1e9, 1e9))
    box.write(f"meetings/Transcripts/Calculus/{STEM}.notes.md", "the notes")
    box.plan("claude", {"answers": [ANSWER]})
    box.pipeline("--backfill-words", "--guess-only")
    same(len(timed(j)), 4, "words with a time")
    notes(box)
    same(asked_about(box), [], "lectures Claude is asked about")


for name, other, minutes, wpm, dropped in (
        ("new-one-clearer", "2026-11-04 14.12 Calculus", 11, 1, "other"), ("old-one-clearer", "2026-11-04 14.12 Calculus", 11, 300, "new"),
        ("scrap", "2026-11-04 14.10 Calc scrap", 1, 300, None), ("barely-overlapping", "2026-11-04 14.16 Calculus", 11, 300, None)):
    @case("nightly", f"two-recordings-{name}", args=(other, minutes, wpm, dropped))
    def two_recordings(box: Box, other, minutes, wpm, dropped):
        "Of two recordings of one lecture the clearer stays in the course folder and the other is marked; a scrap or a short overlap is neither."
        school = course(box)
        old = accurate(box, other, duration=minutes * 60, quality={"rating": "good", "words_per_min": wpm, "draft_share": 0.0, "why": ""})
        box.pipeline("--publish-all")
        new = long_draft(box)
        night(box)
        kept, drop = {"other": (new, old), "new": (old, new), None: (None, None)}[dropped]
        same({j.stem: load_json(j).get("alternate_of") for j in (old, new)},
             {j.stem: kept.stem if j == drop else None for j in (old, new)}, "alternates")
        same(box.files(school), sorted(f for j in (old, new) if j != drop for f in family(j.stem, ".md", ".json", ".srt")), "the course folder")
        same(box.files(new.parent), sorted(family(STEM) + family(other, ".md", ".json", ".srt")), "files in Transcripts")
        for j in (old, new):
            said = f"\n- Second recording of this lecture; the clearer one is `{kept and kept.stem}.md`\n" in j.with_suffix(".md").read_text()
            same(said, j == drop, f"the line about the clearer one in {j.stem}.md")
        same(len(box.calls("osascript")), int(drop != new), "notifications about poor audio")


@case("nightly", "two-lectures-a-day-of-a-number-code")
def two_lectures_number_code(box: Box):
    "Two lectures of 18.06 on one day are not two recordings of one: the 18.06 in their names is no hour, and both stay in the course folder."
    school = box.home / "School/18.06/Lectures"
    school.mkdir(parents=True)
    box.write("meetings/Vocab/18.06.txt", "@match: 18.06\n@folder: ~/School/18.06/Lectures\neigenvalue\n")
    said = {"rating": "good", "words_per_min": 100, "draft_share": 0.0, "why": ""}
    both = [accurate(box, f"2026-11-04 18.06 0{n}", "18.06", duration=3000, quality=said) for n in (4, 5)]
    box.pipeline("--publish-all")
    box.python("import transcribe_meetings as t\nout(t.pick_alternates(Path(sys.argv[1])))", both[1])
    same([load_json(j).get("alternate_of") for j in both], [None, None], "alternates")
    same(box.files(school), sorted(f for j in both for f in family(j.stem, ".md", ".json", ".srt")), "the course folder")


for name, known_copy in (("", True), ("-from-an-older-lectern", False)):
    @case("nightly", f"corrected-in-the-course-folder{name}", args=(known_copy,))
    def corrected_copy(box: Box, known_copy: bool):
        "What you corrected in the course folder is in Replaced after the accurate pass, once, and the log says so. A copy nobody touched is only replaced."
        school = course(box)
        mine, other = draft(box), draft(box, "2026-11-05 14.10 Calculus")
        box.pipeline("--publish-all")
        if not known_copy:
            shutil.rmtree(box.caches / "meeting-transcriber-copied")
        copy = school / f"{mine.stem}.md"
        copy.write_text(copy.read_text().replace("derivative", "antiderivative"))
        corrected = copy.read_text()
        said = night(box).stdout
        same([(school / f"{j.stem}.md").read_text() == j.with_suffix(".md").read_text() for j in (mine, other)], [True, True], "whether the copies are as the accurate transcripts")
        replaced = box.meetings / "Replaced/Calculus"
        same({f: (replaced / f).read_text() for f in box.files(replaced)}, {f"{mine.stem} (course folder).md": corrected}, "Replaced")
        same(said.count("was corrected in"), 1, "lines about it in the log")
        box.pipeline("--publish-all")
        same(len(box.files(replaced)), 1, "files in Replaced after every transcript is copied again")


@case("nightly", "corrected-before-the-name-changes")
def corrected_renamed(box: Box):
    "What you corrected in the course folder is kept also when the lecture gets its topic in the name, which takes the copy with the old name away."
    school = course(box)
    j = accurate(box)
    box.pipeline("--publish-all")
    copy = school / f"{j.stem}.md"
    copy.write_text(copy.read_text() + "The exam is on Monday.\n")
    corrected = copy.read_text()
    box.python(f"import transcribe_meetings as t\nfrom pathlib import Path\nt.rename_lecture(Path({str(j)!r}), {j.stem + ' – Limits'!r})")
    same(box.files(school), family(f"{j.stem} – Limits", ".md", ".json", ".srt"), "the course folder")
    replaced = box.meetings / "Replaced/Calculus"
    same({f: (replaced / f).read_text() for f in box.files(replaced)}, {f"{j.stem} (course folder).md": corrected}, "Replaced")


@case("nightly", "two-recordings-and-a-correction")
def two_recordings_corrected(box: Box):
    "When a clearer recording takes a lecture's place in the course folder, what you corrected in the copy there is in Replaced."
    school = course(box)
    old = accurate(box, "2026-11-04 14.12 Calculus", duration=660, quality={"rating": "good", "words_per_min": 1, "draft_share": 0.0, "why": ""})
    was = load_json(old)
    box.pipeline("--publish-all")
    mine = school / f"{old.stem}.md"
    mine.write_text(mine.read_text() + "The exam is on Monday.\n")
    corrected = mine.read_text()
    titles = mine.with_suffix(".srt")
    titles.write_text(titles.read_text() + "\n99\n00:10:00,000 --> 00:10:05,000\nThe exam is on Monday.\n")
    subtitles = titles.read_text()
    long_draft(box)
    night(box)
    same(box.files(school), family(STEM, ".md", ".json", ".srt"), "the course folder")
    same(load_json(old), {**was, "alternate_of": STEM}, "the transcript of the other one")
    replaced = box.meetings / "Replaced/Calculus"
    same({f: (replaced / f).read_text() for f in box.files(replaced)},
         {f"{old.stem} (course folder).md": corrected, f"{old.stem} (course folder).srt": subtitles}, "Replaced")


@case("nightly", "two-recordings-one-unreadable")
def two_recordings_unreadable(box: Box):
    "When the other recording's copy in the course folder can't be saved first, both stay there, and the new lecture is finished all the same."
    school = course(box)
    old = accurate(box, "2026-11-04 14.12 Calculus", duration=660, quality={"rating": "good", "words_per_min": 1, "draft_share": 0.0, "why": ""})
    box.pipeline("--publish-all")
    (school / f"{old.stem}.md").chmod(0)
    long_draft(box)
    box.plan("venv-python", {"print": {"--topic": "Chain rule"}})
    said = night(box, env={"NAMER": "1"}).stdout
    expect("FAILED" not in said and "can't be saved" in said, said)
    same(box.files(school), sorted(family(f"{STEM} – Chain rule", ".md", ".json", ".srt") + family(old.stem, ".md", ".json", ".srt")), "the course folder")
    same([load_json(j).get("alternate_of") for j in sorted(old.parent.glob("*.json"))], [None] * 3, "alternates")


@case("nightly", "two-recordings-a-few-sentences-failed")
def two_recordings_few_failed(box: Box):
    "A recording with more words a minute stays in the course folder although the accurate model failed on a few sentences: it goes by words, not by turns."
    school = course(box)
    fewer = accurate(box, "2026-11-04 14.12 Calculus", duration=660, quality={"rating": "good", "words_per_min": 115, "draft_share": 0.0, "why": ""})
    box.pipeline("--publish-all")
    j = long_draft(box)   # 11 minutes, 140 words in each, and a sentence of six words in every other one that is the draft's
    box.plan("venv-python", {"turns": [{**t, "kept_draft": failed} for n in range(11) for t, failed in (
        (turn(60 * n, 60 * n + 54, "word " * 139 + "end."), False), (turn(60 * n + 55, 60 * n + 58, "We say that once more here."), n % 2 == 0))]})
    night(box)
    quality = load_json(j)["quality"]
    expect(quality["words_per_min"] > 140 and quality["draft_share"] > 0.2, f"many turns failed, and few words: {quality}")
    same([load_json(x).get("alternate_of") for x in (fewer, j)], [j.stem, None], "alternates")
    same(box.files(school), family(STEM, ".md", ".json", ".srt"), "the course folder")


@case("nightly", "two-recordings-one-cut-off")
def two_recordings_cut_off(box: Box):
    "A recording that was cut off after its draft was made does not take a complete one's place: the words after the cut are only the draft's."
    school = course(box)
    whole = accurate(box, "2026-11-04 14.12 Calculus", duration=1200, quality={"rating": "good", "words_per_min": 95, "draft_share": 0.0, "why": ""})
    box.pipeline("--publish-all")
    j = long_draft(box)   # 660 s of what was a recording of 20 minutes, with 100 words in each
    box.plan("venv-python", {"turns": [{**turn(60 * n, 60 * n + 58, "word " * 100), "kept_draft": n > 10} for n in range(20)]})
    night(box)
    quality = load_json(j)["quality"]
    expect(95 < quality["words_per_min"] < 110, f"words a minute, with a mark on each of the draft's turns: {quality}")
    same([load_json(x).get("alternate_of") for x in (whole, j)], [None, whole.stem], "alternates")
    same(box.files(school), family(whole.stem, ".md", ".json", ".srt"), "the course folder")


for name, minutes, words, kept, rating in (
        ("clear", 10, 1100, 6, "good"), ("slow", 10, 1094, 0, "fair"), ("some-failed", 10, 1100, 7, "fair"),
        ("hardly-heard", 10, 844, 0, "poor"), ("many-failed", 10, 1500, 13, "poor"), ("a-few-seconds", 0.1, 110, 0, "good")):
    @case("nightly", f"quality-{name}", args=(minutes, words, kept, rating))
    def quality(box: Box, minutes, words, kept, rating):
        "Under 85 words a minute or over 12% failed turns is poor, under 110 or over 6% is fair, the rest is good."
        got = box.python("import transcribe_meetings as tm\n"
                         f"turns = [tm.Turn('Instructor', 0, 1, 'word ' * ({words} - 99))] + [tm.Turn('Instructor', 0, 1, 'word')] * 99\n"
                         f"out(tm.rate_quality(turns, {minutes * 60}, {kept}))")
        same((got["rating"], got["words_per_min"], got["draft_share"]), (rating, round(words / max(minutes, 1)), kept / 100), "rating")


# ---------------------------------------------------------------- doing it again


LOOPED = "so " + "wait " * 20 + "done."


@case("nightly", "redo-damaged")
def redo_damaged(box: Box):
    "Lectures the first version of the pass spoiled become drafts again and the spoiled files go to Replaced; --dry-run only lists them."
    school = course(box)
    said = [turn(0, 4, "So we wait.")]
    bad = accurate(box, "2026-10-02 09.00 Calculus", version=1, was=said, turns=[turn(0, 4, LOOPED)])
    accurate(box, "2026-10-03 09.00 Calculus", version=1, was=said)
    accurate(box, "2026-10-04 09.00 Calculus", was=said, turns=[turn(0, 4, LOOPED)])
    accurate(box, "2026-10-05 09.00 Calculus", version=1, turns=[turn(0, 4, LOOPED)])
    before = disk(box.meetings)
    done = box.pipeline("--redo-damaged", "--dry-run")
    same([line[20:] for line in done.stdout.splitlines()], [
        "would redo Calculus/2026-10-02 09.00 Calculus: a phrase repeats 20 times in a row",
        "1 accurate transcript(s) would go back to the draft"], "what --dry-run says")
    same(changed(before, disk(box.meetings)), [], "changed by --dry-run")
    box.pipeline("--redo-damaged")
    after = disk(box.meetings)
    own = family(bad.stem, ".md", ".json", ".srt")
    same({f: after[f"Replaced/Calculus/{f}"][0] for f in own}, {f: before[f"Transcripts/Calculus/{f}"][0] for f in own}, "Replaced")
    same({f: after[f"Transcripts/Calculus/{f}"][0] for f in own},
         {f: before[f"Transcripts/Calculus/{f.replace(bad.stem, bad.stem + '.fast')}"][0] for f in own}, "the lecture")
    same(changed(before, after), sorted([*(f"Transcripts/Calculus/{f}" for f in family(bad.stem)), *(f"Replaced/Calculus/{f}" for f in own)]),
         "changed files")
    same((box.files(school), (school / own[0]).read_text()), (own, bad.read_text()), "the course folder")
    same([l["stem"] for l in load_json(box.transcripts / "index.json")["lectures"] if l["pass"] == "draft"], [bad.stem], "drafts in the list")


@case("nightly", "redo-all")
def redo_all(box: Box):
    "Every lecture an older pass made is done again, the old version is kept by its number, and nothing kept earlier is written over."
    was = [turn(0, 4, "The draft said this.")]
    older = range(1, NEWEST)
    stems = {v: f"2026-10-0{v} 09.00 Calculus" for v in (*older, NEWEST)}
    made = {v: accurate(box, stem, version=v, was=was) for v, stem in stems.items()}
    for stem in stems.values():
        tone(box.meetings / f"Processed/Calculus/{stem}.m4a", 6)   # as long as the transcript says
    box.write(f"meetings/Replaced/v1/Calculus/{stems[1]}.md", "from the last time")
    newest = disk(box.transcripts / "Calculus")
    box.pipeline("--redo-all")
    same(box.files(box.meetings / "Replaced"), sorted([f"v1/Calculus/{stems[1]} (2).md"] + [
        f"v{v}/Calculus/{f}" for v in older for f in family(stems[v], ".md", ".json", ".srt")]), "Replaced")
    same((box.meetings / f"Replaced/v1/Calculus/{stems[1]}.md").read_text(), "from the last time", "the file kept earlier")
    same([heard(made[v]) for v in made], ["The draft said this."] * len(older) + ["Today we define the derivative."], "lectures")
    night(box)
    same([load_json(made[v])["pipeline"] for v in made], [NEWEST] * len(made), "after the next night")
    same([f for f in changed(newest, disk(box.transcripts / "Calculus")) if f.startswith(stems[NEWEST])], [], "changed files of the newest version")
    expect("0 accurate transcript(s) went back" in box.pipeline("--redo-all").stdout, "it does the same lectures once more")


for name, hours, says in (("over-midnight", ("22", "5"), "; the accurate pass redoes them"),
                          ("without-a-night", ("0", "0"), "; with Fast drafts only they stay drafts until you press Run now on Activity")):
    @case("nightly", f"redo-all-{name}", args=(hours, says))
    def redo_all_says(box: Box, hours: tuple, says: str):
        "It says when the lectures are done again: in the night, also one that begins before midnight, or only when someone presses Run now."
        accurate(box, "2026-10-01 09.00 Calculus", version=1, was=[turn(0, 4, "The draft said this.")])
        tone(box.meetings / "Processed/Calculus/2026-10-01 09.00 Calculus.m4a", 6)
        said = box.pipeline("--redo-all", env={"NIGHT_START": hours[0], "NIGHT_END": hours[1]}).stdout
        expect(f"1 accurate transcript(s) went back to the draft{says}" in said, said)


for name, setup, model, host, does in (("not-now", {"completed": False, "notNow": True}, "", "", False), ("off", {"completed": True}, "off", "", False),
                                       ("host", {"completed": False, "notNow": True}, "", "me@gpu", True)):
    @case("nightly", f"redo-all-{name}", args=(setup, model, host, does))
    def redo_all_unwanted(box: Box, setup: dict, model: str, host: str, does: bool):
        "Where nothing would do them again, accurate transcripts stay as they are. A machine that does them is an answer, whatever setup says."
        old = accurate(box, "2026-10-01 09.00 Calculus", version=1, was=[turn(0, 4, "The draft said this.")])
        tone(box.meetings / "Processed/Calculus/2026-10-01 09.00 Calculus.m4a", 6)
        box.json("work/setup.json", setup)
        (box.work / "models.json").unlink(missing_ok=True)
        if model:
            box.json("work/models.json", {"fast": "cohere-nano", "accurate": model})
        done = box.pipeline("--redo-all", env={"VENV_PYTHON": str(box.root / "gone/python"), "ACCURATE_HOST": host}, ok=None)
        same((done.returncode, heard(old)), (0, "The draft said this.") if does else (1, "Today we define the derivative."), "the exit code, and the lecture")
        same("nothing would redo them" in done.stdout, not does, f"whether it says so: {done.stdout}")


@case("nightly", "what-counts-as-damaged")
def worse(box: Box):
    "Damaged means a fifth of a long draft's words are gone, or a phrase loops 8 times and more than twice as often as in the draft."
    many = lambda n: " ".join(f"w{i}" for i in range(n))
    table = [(many(200), many(159), "kept 80% of the draft's words"), (many(200), many(160), None), (many(199), many(10), None),
             ("no", "no " * 8, "a phrase repeats 8 times in a row"), ("no", "no " * 7, None),
             ("no " * 4, "no " * 8, None), ("no " * 4, "no " * 9, "a phrase repeats 9 times in a row"),
             ("fine", "And so on, then " * 8, "a phrase repeats 8 times in a row"), ("fine", "", None)]
    got = box.python("import transcribe_meetings as tm\nt = lambda text: {'turns': [{'text': text}]}\n"
                     f"out([tm.worse_than_draft(t(a), t(b)) for a, b, _ in {table!r}])")
    same(got, [why for _, _, why in table], "verdicts")


# ---------------------------------------------------------------- names


TALK = [turn(0, 4, "Today we look at how the derivative of a composite works.")]


def named(box: Box):
    """A course lecture ready for the naming model, with everything that can lie beside it."""
    school = course(box, words="@match: Calc\n")
    j = draft(box, turns=TALK)
    for ext in (".otter.txt", ".otter-summary.txt", ".notes.md"):
        box.write(f"meetings/Transcripts/Calculus/{STEM}{ext}", f"beside {STEM}")
    box.write(f"meetings/Transcripts/Calculus/{STEM}.slides/week 9.pdf", "slides")
    box.json(f"meetings/Transcripts/Calculus/{STEM}.slides.json", {"files": [{"name": "week 9.pdf", "stored": "week 9.pdf"}]})
    box.json("meetings/notices.json", [{"lecture": STEM, "what": "Quiz"}, {"lecture": "another", "what": "Lab"}])
    box.json("meetings/Reference/clips.json", [{"lecture": f"Calculus/{STEM}", "at": 3}])
    box.json("meetings/renames.json", {"Calculus/2026-11-04 14.10 Calc": f"Calculus/{STEM}"})
    return school, j


@case("nightly", "locked-in-finder")
def locked_in_finder(box: Box):
    "A lecture with a file that is locked in Finder keeps its name, and gets its notes: Claude is not asked for them again and again."
    named(box)
    j = accurate(box, duration=660, turns=LONG)
    os.chflags(j.with_suffix(".md"), stat.UF_IMMUTABLE)
    box.plan("claude", {"answers": [ANSWER, ANSWER]})
    said = [box.pipeline("--notes", env=NOTES_ON).stdout for _ in range(2)]
    os.chflags(j.with_suffix(".md"), 0)   # or the sandbox can't be cleared away
    expect(f"could not rename {STEM}: {STEM}.md is locked in Finder" in said[0], said[0])
    same((len(box.calls("claude")), j.exists(), j.with_name(f"{STEM}.notes.md").exists()), (1, True, True), "times Claude was asked, the lecture, its notes")


@case("nightly", "named-by-topic")
def named_by_topic(box: Box):
    "The naming model's topic goes into the lecture's name, and every file and list that names the lecture follows."
    school, j = named(box)
    box.plan("venv-python", {"print": {"--topic": "Chain rule"}})
    box.pipeline("--publish-all")
    night(box, env={"NAMER": "1"})
    new = f"{STEM} – Chain rule"
    beside = (".otter.txt", ".otter-summary.txt", ".notes.md", ".slides.json", ".slides/week 9.pdf")
    same(box.files(j.parent), sorted(family(new) + family(new, *beside)), "files in Transcripts")
    same(box.files(school), family(new, ".md", ".json", ".srt", ".notes.md", ".otter-summary.txt"), "the course folder")
    data = load_json(j.with_name(f"{new}.json"))
    same([data[k] for k in ("id", "title", "source", "audio", "status")],
         [f"id of {STEM}", "Calculus – Chain rule", f"{STEM}.m4a", f"Processed/Calculus/{STEM}.m4a", "accurate"], "the JSON")
    same(load_json(j.with_name(f"{new}.fast.json"))["title"], "Calculus – Chain rule", "the kept draft's title")
    same([n["lecture"] for n in load_json(box.meetings / "notices.json")], [new, "another"], "notices.json")
    same(load_json(box.meetings / "Reference/clips.json"), [{"lecture": f"Calculus/{new}", "at": 3}], "clips.json")
    same(load_json(box.meetings / "renames.json"), {"Calculus/2026-11-04 14.10 Calc": f"Calculus/{new}", f"Calculus/{STEM}": f"Calculus/{new}"},
         "renames.json")
    same([l["stem"] for l in load_json(box.transcripts / "index.json")["lectures"]], [new], "the catalogue")


@case("nightly", "renamed-page-names-its-recording")
def recorded_file(box: Box):
    "After a rename the page still names the sound file that exists."
    _, j = named(box)
    box.plan("venv-python", {"print": {"--topic": "Chain rule"}})
    night(box, env={"NAMER": "1"})
    page = j.with_name(f"{STEM} – Chain rule.md").read_text()
    [line] = [line for line in page.splitlines() if line.startswith("- Recorded file:")]
    same(line, f"- Recorded file: `{STEM}.m4a`", "the page's line")


@case("nightly", "renamed-alternate-link")
def alternate_link(box: Box):
    "After the clearer recording gets its topic, the other one's JSON and page both point to a file that exists."
    course(box)
    old = accurate(box, "2026-11-04 14.12 Calculus", duration=660, quality={"rating": "poor", "words_per_min": 1, "draft_share": 0.0, "why": ""})
    j = long_draft(box)
    box.plan("venv-python", {"print": {"--topic": "Chain rule"}})
    night(box, env={"NAMER": "1"})
    expect(j.with_name(f"{STEM} – Chain rule.md").exists(), "the lecture did not get its topic")
    same(load_json(old)["alternate_of"], f"{STEM} – Chain rule", "alternate_of")
    expect(f"the clearer one is `{STEM} – Chain rule.md`" in old.with_suffix(".md").read_text(), "the page still points to the old name")


for name, stem, plan, asked in (
        ("typed-title", "2026-11-04 14.10 Guest lecture on bridges", {"print": {"--topic": "Chain rule"}}, 0),
        ("has-topic", f"{STEM} – Limits", {"print": {"--topic": "Chain rule"}}, 0),
        ("model-fails", STEM, {"run": {"--topic": 1}, "print": {"--topic": "Chain rule"}}, 1),
        ("one-word", STEM, {"print": {"--topic": "Calculus"}}, 1),
        ("rambling", STEM, {"print": {"--topic": "This lecture is about the chain rule and its uses"}}, 1),
        ("no-answer", STEM, {}, 1)):
    @case("nightly", f"name-stays-{name}", args=(stem, plan, asked))
    def name_stays(box: Box, stem, plan, asked):
        "A title someone typed, a topic already there, or a naming model without a usable answer leave the lecture's name alone."
        course(box, words="@match: Calc\n")
        j = draft(box, stem, turns=TALK)
        box.plan("venv-python", plan)
        night(box, env={"NAMER": "1"})
        same((box.files(j.parent), load_json(j)["status"]), (family(stem), "accurate"), "files and status")
        same(sum("--topic" in c["argv"] for c in box.calls("venv-python")), asked, "times the naming model was asked")


for scheme, want, asked in (("course-number", "2026-11-04 MAT185 02", 0), ("short-topic", "2026-11-04 Calculus The chain rule", 1)):
    @case("nightly", f"scheme-{scheme}", args=(scheme, want, asked))
    def naming_scheme(box: Box, scheme, want, asked):
        "A finished lecture is named by the scheme picked in Settings, and the naming model runs only if the scheme has a topic."
        course(box)
        accurate(box, "2026-11-02 14.10 Calculus")
        j = draft(box, turns=TALK)
        box.json("naming.json", {"preset": scheme})
        box.plan("venv-python", {"print": {"--topic": "The chain rule for composites"}})
        night(box, env={"NAMER": "1"})
        same(box.files(j.parent), sorted(family(want) + family("2026-11-02 14.10 Calculus", ".md", ".json", ".srt")), "files")
        same(sum("--topic" in c["argv"] for c in box.calls("venv-python")), asked, "times the naming model was asked")


@case("nightly", "rename-all")
def rename_all(box: Box):
    "--rename-all gives course lectures their names, the longest recording first, and leaves typed titles and unsorted ones."
    course(box, words="@match: Calc\n")
    scrap = accurate(box, "2026-10-15 14.10 Calc", duration=7)
    accurate(box, "2026-10-15 14.10 New Recording 5", duration=3000)
    accurate(box, "2026-10-16 14.10 Calculus Guest talk", duration=3000)
    accurate(box, "2026-10-16 14.10 Meeting", None)
    before = disk(box.meetings)
    done = box.pipeline("--rename-all", "--dry-run")
    same([line[20:] for line in done.stdout.splitlines()], [
        "would rename Calculus/2026-10-15 14.10 New Recording 5 -> 2026-10-15 14.10 Calculus",
        "would rename Calculus/2026-10-15 14.10 Calc -> 2026-10-15 14.10 Calculus", "2 transcript(s) would be renamed"], "what --dry-run says")
    same(changed(before, disk(box.meetings)), [], "changed by --dry-run")
    box.pipeline("--rename-all")
    names = ("2026-10-15 14.10 Calculus", "2026-10-15 14.10 Calculus (2)", "2026-10-16 14.10 Calculus Guest talk")
    same(box.files(scrap.parent), sorted(f for n in names for f in family(n, ".md", ".json", ".srt")), "files")
    same([load_json(scrap.with_name(f"{n}.json"))["duration"] for n in names], [3000, 7, 3000], "which one kept the plain name")
    expect("0 transcript(s) renamed" in box.pipeline("--rename-all").stdout, "a second run renames again")


# ---------------------------------------------------------------- study notes


ANSWER = {
    "title": "Chain rule", "summary": ["The chain rule was proved."], "key_terms": [{"term": "Composite", "definition": "f of g"}],
    "formulas": [{"latex": "$y'=f'(g)g'$", "meaning": "the rule"}], "questions": [{"question": "Is it exact?", "answer": "Yes", "at": "01:40"}],
    "logistics": [{"what": "Quiz 4", "when": "Friday", "quote": "quiz on Friday", "at": "10:12"}], "anki": ["The {{c1::chain}} rule"]}
NOTES_ON = {"NOTES": "1"}


def notes(box: Box, *args, env=None, **kw):
    return box.pipeline("--notes", *args, env={**NOTES_ON, **(env or {})}, **kw)


def stem_of(days: int) -> str:
    return f"{datetime.now() - timedelta(days=days):%Y-%m-%d} 09.00 Calculus"


def asked_about(box: Box) -> list[str]:
    return [c["stdin"].splitlines()[1].removeprefix("Lecture: ") for c in box.calls("claude")]


@case("nightly", "notes-written")
def notes_written(box: Box):
    "Claude's answer becomes the notes page beside the lecture and in the course folder, its title names the lecture, and its notices are filed."
    school = course(box)
    j = accurate(box, was=LONG, turns=LONG, duration=660, slides=[{"turn": 1, "marker": "▸ Slides: w9.pdf p. 2"}])
    data = load_json(j)
    data["turns"][2].update(kept_draft=True)   # an older file, without the mark in its text
    data["turns"][3].update(text="[unclear] It is a limit too.", kept_draft=True)
    box.json(j.relative_to(box.root), data)
    box.pipeline("--publish-all")
    box.plan("claude", {"answers": [ANSWER]})
    notes(box, env={"ANTHROPIC_API_KEY": "sk-billed", "ANTHROPIC_AUTH_TOKEN": "billed"})

    [call] = box.calls("claude")
    same(call["stdin"].split("\n\n", 2)[0::2], ["Course: MAT185 (Calculus)\nLecture: 2026-11-04 14.10", "\n".join([
        "[00:00] Speaker 1: Last time we met limits.", "▸ Slides: w9.pdf p. 2", "[01:40] Speaker 1: Here is x squared.",
        "[05:10] Speaker 1: [unclear] Now the derivative.", "[05:40] Speaker 1: [unclear] It is a limit too.",
        "[10:12] Speaker 1: See you on Thursday."])], "what Claude reads")
    same([k for k in call["env"] if k.startswith("ANTHROPIC")], [], "keys that would be billed")
    new = f"{STEM} – Chain rule"
    same(box.files(j.parent), sorted(family(new) + [f"{new}.notes.md"]), "files in Transcripts")
    same(box.files(school), family(new, ".md", ".json", ".srt", ".notes.md"), "the course folder")
    page = (school / f"{new}.notes.md").read_text()
    same(page, "\n".join([
        "# Notes: MAT185 (Calculus), 2026-11-04 14.10 – Chain rule", "",
        f"Written by Claude from `{new}.md` (speech recognition, so check anything surprising against the recording). "
        "Words marked (?) were probably misheard.", "",
        "## Summary", "", "- The chain rule was proved.", "",
        "## Logistics", "", "- **Quiz 4** (Friday) · [10:12] “quiz on Friday”", "",
        "## Key terms", "", "- **Composite**: f of g", "",
        "## Formulas", "", "- $y'=f'(g)g'$: the rule", "",
        "## Questions asked", "", "- [01:40] Is it exact? → Yes", "",
        "## Anki cloze ideas", "", "- The {{c1::chain}} rule", ""]), "the notes")
    same(j.with_name(f"{new}.notes.md").read_text(), page, "the copy in Transcripts")
    same(load_json(box.meetings / "notices.json"),
         [{"course": "MAT185 (Calculus)", "lecture": new, **ANSWER["logistics"][0]}], "notices.json")


@case("nightly", "notes-for-which")
def notes_due(box: Box):
    "Only finished course lectures of ten minutes or more get notes, once each, the newest first and four a run."
    course(box)
    box.write("meetings/Vocab/Club.txt", "@noclass\n")
    full = {"duration": 660}
    accurate(box, "2026-11-01 09.00 Calculus – Short", duration=599)
    accurate(box, "2026-11-01 10.00 Calculus – Copy", alternate_of="another", **full)
    accurate(box, "2026-11-01 11.00 Calculus – Old pass", version=2, **full)
    accurate(box, "2026-11-01 12.00 Fair", "Club", **full)
    accurate(box, "2026-11-01 13.00 Calculus – Has notes", **full)
    box.write("meetings/Transcripts/Calculus/2026-11-01 13.00 Calculus – Has notes.notes.md", "mine")
    draft(box, "2026-11-01 14.00 Calculus – Draft", sound=False, **full)
    for day in (2, 6, 4, 3, 5):
        accurate(box, f"2026-11-0{day} 09.00 Calculus – Day {day}", **full)
    box.plan("claude", {"answers": [{**ANSWER, "logistics": []}]})
    want = [f"2026-11-0{day} 09.00" for day in (6, 5, 4, 3, 2)]
    notes(box, "--limit", "1")
    same(asked_about(box), want[:1], "asked with --limit 1")
    notes(box, env={"NOTES_PER_RUN": "3"})
    same(asked_about(box), want[:4], "asked after NOTES_PER_RUN=3")
    night(box, env=NOTES_ON)
    night(box, env=NOTES_ON)
    same(asked_about(box), want, "asked after two nights more")
    same((box.transcripts / "Calculus/2026-11-01 13.00 Calculus – Has notes.notes.md").read_text(), "mine", "notes that were there")


@case("nightly", "notes-while-the-tools-wait")
def notes_on_a_hotspot(box: Box):
    "Without the tools of the accurate pass, which wait on a hotspot, lectures that are finished still get their notes."
    course(box)
    accurate(box, "2026-11-02 09.00 Calculus – Limits", duration=660)
    box.plan("ifconfig", {"marks": "EXPENSIVE"})
    box.plan("claude", {"answers": [ANSWER]})
    done = night(box, env={**NOTES_ON, "VENV_PYTHON": box.root / "gone/python"})
    expect("accurate pass skipped: its tools wait" in done.stdout, done.stdout)
    same(asked_about(box), ["2026-11-02 09.00"], "what Claude was asked about")
    # Their installation was cut off, and this network would let it go on.
    venv = box.root / "half/bin/python"
    box.write("half/bin/python", "")
    box.write("half/.installing", "")
    accurate(box, "2026-11-03 09.00 Calculus – Series", duration=660)
    box.plan("ifconfig", {})
    done = night(box, env={**NOTES_ON, "VENV_PYTHON": venv}, ok=None)
    expect(f"accurate pass skipped: {venv} is not complete" in done.stdout, done.stdout)
    same(asked_about(box)[1:], ["2026-11-03 09.00"], "what Claude was asked about without the tools")


@case("nightly", "notes-again")
def notes_again(box: Box):
    "When a lecture changes its notes are written again: its notices are replaced, others stay, its name stays, and nothing is announced twice."
    course(box)
    stem = stem_of(1)
    j = accurate(box, stem, duration=660)
    box.json("meetings/notices.json", [{"course": "PHY180 (Physics)", "lecture": "2026-01-05 09.00 Physics", "what": "Lab 1"}])
    box.plan("claude", {"answers": [ANSWER, {**ANSWER, "title": "Something else",
                                             "logistics": [{**ANSWER["logistics"][0], "what": "Quiz four"}]}]})
    notes(box)
    new = j.with_name(f"{stem} – Chain rule.json")
    os.utime(new, (time.time() + 5,) * 2)
    notes(box)
    same(box.files(j.parent), family(f"{stem} – Chain rule", ".md", ".json", ".srt", ".notes.md"), "files")
    same([(n["lecture"], n["what"]) for n in load_json(box.meetings / "notices.json")],
         [(f"{stem} – Chain rule", "Quiz four"), ("2026-01-05 09.00 Physics", "Lab 1")], "notices")
    expect("**Quiz four**" in new.with_suffix(".notes.md").read_text(), "the notes were not written again")
    same([c["argv"][1] for c in box.calls("osascript")],
         ['display notification "Friday · said at 10:12: “quiz on Friday”" with title "MAT185 lecture: Quiz 4"'],
         "notifications")


@case("nightly", "old-notices-stay-quiet")
def old_notices(box: Box):
    "Notices from a lecture more than a week old are filed without a notification."
    course(box)
    accurate(box, stem_of(9), duration=660)
    box.plan("claude", {"answers": [ANSWER]})
    notes(box)
    same((len(load_json(box.meetings / "notices.json")), box.calls("osascript")), (1, []), "notices and notifications")


for name, plan, env in (
        ("usage-limit", {"error": "You've hit your limit"}, {}), ("not-json", {"raw": "Error: not logged in", "exit": 1}, {}),
        ("empty-answer", {"answers": [{}]}, {}), ("no-answer-in-time", {"sleep": 20, "answers": [ANSWER]}, {"NOTES_TIMEOUT": "2"}),
        ("half-an-answer", {"raw": json.dumps({"is_error": False, "result": '{"title": "Chain rule"}'})}, {})):
    @case("nightly", f"notes-fail-{name}", args=(plan, env))
    def notes_fail(box: Box, plan, env):
        "When Claude does not answer properly nothing is written or renamed, the night still ends well, and the next run tries again."
        course(box)
        for day in (4, 5):
            accurate(box, f"2026-11-0{day} 09.00 Calculus", duration=660)
        waiting = draft(box)
        box.plan("claude", plan)
        done = night(box, env={**NOTES_ON, **env}, ok=None)
        same((done.returncode, load_json(waiting)["status"], len(box.calls("claude"))), (0, "accurate", 1), "exit, the draft, calls")
        expect("notes skipped for 2026-11-05 09.00 Calculus: " in done.stdout, done.stdout)
        same([f for f in box.files(box.meetings) if "notes" in f or "notices" in f or "–" in f], [], "files made")
        box.plan("claude", {"answers": [ANSWER]})
        notes(box)
        same([f for f in box.files(box.transcripts) if f.endswith(".notes.md")],
             [f"Calculus/2026-11-0{day} 09.00 Calculus – Chain rule.notes.md" for day in (4, 5)], "after the next run")


@case("nightly", "notes-off")
def notes_off(box: Box):
    "With study notes off, Claude is not called by the night or by hand."
    course(box)
    accurate(box, duration=660)
    before = disk(box.meetings)
    night(box)
    box.pipeline("--notes", env={"NOTES": "0"})
    notes(box, env={"CLAUDE_BIN": box.root / "not installed"})
    same((box.calls("claude"), changed(before, disk(box.meetings))), ([], []), "calls and changed files")


# ---------------------------------------------------------------- on a cloud client


class Cloud:
    """A speech service on this Mac. It gives the answers in turn; None is a server error, 429 too many requests."""

    def __init__(self, box: Box, answers: list):
        self.asked, cloud = [], self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                self.rfile.read(int(self.headers["Content-Length"]))
                cloud.asked.append((self.path, self.headers["Authorization"]))
                said = answers[min(len(cloud.asked), len(answers)) - 1]
                words = [{"punctuated_word": w, "start": i / 9, "end": (i + 1) / 9} for i, w in enumerate(said.split() if isinstance(said, str) else [])]
                self.send_response(500 if said is None else said if isinstance(said, int) else 200)
                self.send_header("Retry-After", "0")
                self.end_headers()
                self.wfile.write(json.dumps({"results": {"channels": [{"alternatives": [{"words": words}]}]}}).encode())

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        box.json("work/cloud-clients.json", {"draft": None, "accurate": "dg", "clients": [
            {"id": "dg", "name": "Deepgram", "kind": "deepgram", "model": "nova-3",
             "base_url": f"http://127.0.0.1:{self.server.server_port}/v1"}]})
        box.json("work/cloud-keys.json", {"dg": "k-dg"})

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.server.shutdown()
        self.server.server_close()


SPOKEN = [turn(0, 2, "We define limits."), turn(3, 5, "Any questions so far?"), turn(5.1, 5.3, "Um.")]
RUSHED = "Then the limit of the sum is the sum of the limits here."


@case("nightly", "cloud-pass")
def cloud_pass(box: Box):
    "On a cloud client the pass runs by day and on battery. A stretch it could not do is sent again sentence by sentence, and a sentence it could not do keeps the draft's words."
    box.write("meetings/Vocab/Calculus.txt", "Riemann\n")
    box.plan("pmset", {"ac": False})
    j, later = draft(box, turns=[*SPOKEN, turn(6, 12, RUSHED)]), draft(box, "2026-11-05 14.10 Calculus")
    tone(box.meetings / load_json(j)["audio"], 12)
    os.utime(j, (1, 1))
    # Too few words for the whole recording, which is not asked about twice. Then each sentence: heard, a server error, too few words.
    with Cloud(box, ["We defined limits.", "We defined limits.", None, "Then."]) as cloud:
        night(box, "--limit", "1", env={"NIGHT_END": "0"})
    same(cloud.asked, [("/v1/listen?model=nova-3&language=en&punctuate=true&smart_format=true&keyterm=Riemann", "Token k-dg")] * 4, "requests")
    data = load_json(j)
    same([data[k] for k in ("status", "engine", "accurate_model", "model")],
         ["accurate", "cloud-asr", "Deepgram (nova-3)", "Deepgram (nova-3)"], "how it was made")
    same([t["text"] for t in data["turns"]], ["We defined limits.", "[unclear] Any questions so far?", "[unclear] Um.", f"[unclear] {RUSHED}"],
         "turns (a word of a fifth of a second is too short to be sent)")
    same((box.calls("venv-python"), load_json(later)["status"]), ([], "draft"), "local model runs, the lecture past --limit")


@case("nightly", "cloud-without-key")
def cloud_no_key(box: Box):
    "A cloud client whose key is gone is not used, and the pass runs on this Mac."
    j = draft(box)
    with Cloud(box, ["No."]) as cloud:
        box.json("work/cloud-keys.json", {})
        night(box)
    same((cloud.asked, load_json(j)["engine"]), ([], "cohere-asr"), "requests, model that ran")


@case("nightly", "cloud-down")
def cloud_down(box: Box):
    "When the cloud service cannot be reached at all, the draft stays a draft and is sent again next time."
    j = draft(box, turns=SPOKEN)
    before = disk(box.meetings)
    with Cloud(box, [None]):
        night(box)
    same(changed(before, disk(box.meetings)), [], "changed files")
    with Cloud(box, ["We defined limits. Any questions so far?"]):
        night(box)
    same(heard(j), "We defined limits. Any questions so far?", "after the next run")


@case("nightly", "cloud-too-many-requests")
def cloud_too_many(box: Box):
    """A cloud service that has had too many requests is asked again. When it keeps refusing, the lecture stays a draft and
    the later ones wait too. The next run begins with those."""
    j, later = draft(box, turns=SPOKEN), draft(box, "2026-11-05 14.10 Calculus", turns=SPOKEN)
    before = disk(box.meetings)
    with Cloud(box, [429]) as cloud:
        hasty_night(box)
    same((changed(before, disk(box.meetings)), len(cloud.asked)), ([], 5), "changed files, and requests for the two lectures")
    with Cloud(box, ["We defined limits. Any questions so far?"]):
        night(box, "--limit", "1")
    same([load_json(x)["status"] for x in (j, later)], ["draft", "accurate"], "whose turn it was")
    later.write_text(json.dumps({**load_json(j), "title": "again"}))
    with Cloud(box, [429, 429, "We defined limits. Any questions so far?"]) as cloud:
        hasty_night(box)
    same([load_json(x)["status"] for x in (j, later)] + [heard(j), len(cloud.asked)], ["accurate", "accurate", "We defined limits. Any questions so far?", 4],
         "after the next run")


@case("nightly", "cloud-goes-on-where-it-stopped")
def cloud_resumes(box: Box):
    "What a cloud service read of a lecture before it refused more is kept, and the next run asks only for the rest."
    j = draft(box, turns=[turn(a, a + 22, "We define limits.") for a in (0, 24, 48)])
    tone(box.meetings / load_json(j)["audio"], 70)
    with Cloud(box, ["First.", *[429] * 5, "Second.", "Third.", "Fourth."]) as cloud:
        hasty_night(box)
        same((load_json(j)["status"], len(cloud.asked)), ("draft", 6), "the lecture, and the requests")
        night(box)
    same((heard(j), len(cloud.asked)), ("First. Second. Third. Fourth.", 9), "the lecture, and the requests after the next run")
    same(box.files(box.caches / "meeting-transcriber-cloud"), [], "answers kept when they are not needed any more")


@case("nightly", "cloud-service-taken-away")
def cloud_taken_away(box: Box):
    "What a cloud service read of a lecture before it stopped is not kept when it no longer does the accurate pass."
    j = draft(box, turns=[turn(a, a + 22, "We define limits.") for a in (0, 24, 48)])
    tone(box.meetings / load_json(j)["audio"], 70)
    kept = box.caches / "meeting-transcriber-cloud"
    with Cloud(box, ["First.", 429]):
        hasty_night(box)
    same(len(box.files(kept)), 1, "lectures with answers for the next run")
    box.json("work/cloud-clients.json", {**load_json(box.work / "cloud-clients.json"), "accurate": None})
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    night(box)
    same((load_json(j)["status"], box.files(kept)), ("draft", []), "the lecture, and the answers kept")


@case("nightly", "cloud-hears-nothing")
def cloud_hears_nothing(box: Box):
    "A cloud service that answers without a word leaves the lecture a draft. As that costs money too, it is asked again only after a day, or with Run now."
    said = "We take the limit of the sum here, and it is the sum of the limits. " * 2
    j = draft(box, duration=300.0, turns=[turn(a, a + 22, said) for a in range(0, 300, 24)])
    before = disk(box.meetings)
    with Cloud(box, [""]) as cloud:
        first = night(box).stdout
        n = len(cloud.asked)
        expect(5 <= n <= 10 and f"it heard next to nothing of what was said in {n} of {n} pieces" in first, first)
        night(box)
        same(len(cloud.asked), n, "requests after the next run")
        night(box, "--force")
        same((len(cloud.asked), changed(before, disk(box.meetings))), (2 * n, []), "requests after Run now, and changed files")
    with Cloud(box, [said]):
        night(box, "--force")
    same(load_json(j)["status"], "accurate", "the lecture once the service hears it")


@case("nightly", "cloud-accented-term")
def cloud_accents(box: Box):
    "A word list with an accent in it does not break the cloud pass."
    box.write("meetings/Vocab/Calculus.txt", "l'Hôpital's rule\n")
    j = draft(box, turns=SPOKEN)
    with Cloud(box, ["We defined limits. Any questions so far?"]):
        night(box)
    same(heard(j), "We defined limits. Any questions so far?", "the lecture")


# ---------------------------------------------------------------- accurate_worker.py


def worker(box: Box, sound, segments: list, answers: list, hotwords=()) -> dict:
    """accurate_worker.py as the pass starts it, but the model says `answers`: one list of (text, words) per request."""
    venv = REAL_SUPPORT / "venv/bin/python"
    if not venv.exists():
        raise Skip("Lectern's venv is not installed, and the worker reads sound with it")
    box.json("segments.json", {"segments": segments, "hotwords": list(hotwords)})
    return box.python(f"answers = json.loads({json.dumps(answers)!r})\n"
                      "import accurate_worker as w\nasked = []\n"
                      "class Model:\n"
                      "    def transcribe(self, clips, hotwords, penalty=None):\n"
                      "        asked.append([[round(len(c) / w.SR, 1) for c in clips], hotwords, penalty])\n"
                      "        return answers.pop(0)\n"
                      "w.load_accurate_model = Model\n"
                      f"sys.argv = ['accurate_worker.py', {str(sound)!r}, 'segments.json', 'acc.json']\nw.main()\n"
                      "out({**json.load(open('acc.json')), 'asked': asked})", python=venv)


@case("nightly", "worker-whole-recording")
def worker_whole(box: Box):
    "The recording is read from start to end in pieces of at most 30 s cut at its pauses, and each word goes to who spoke then, on the recording's clock."
    sound = box.root / "lecture.wav"
    ffmpeg("-f", "lavfi", "-i", "sine=frequency=440:duration=90:sample_rate=16000",
           "-af", "volume='if(between(t,25,25.4)+between(t,50,50.4)+between(t,75,75.4),0,1)':eval=frame", "-ac", "1", sound)
    at = lambda *timed: [" ".join(w for w, _ in timed), [{"text": w, "start": s, "end": s + 0.4} for w, s in timed]]
    got = worker(box, sound, [[80, 84, "Speaker 1", None], [5, 72, "Speaker 2", "one two three four five six"], [2, 2.5, "Speaker 1", "Hello."]],
                 [[at(("Hello!", 2), ("one", 6), ("two", 7)), at(("three", 2), ("four", 3)), at(("five", 2), ("six.", 3)), at(("More?", 7))]])
    [(lengths, hotwords, penalty)] = got["asked"]
    same(([round(n) for n in lengths], hotwords, penalty), ([25, 25, 25, 15], None, None), "what the model is asked")
    said = [(t["speaker"], w["text"], w["start"]) for t in got["turns"] for w in t["words"]]
    same([(who, word, round(start)) for who, word, start in said], [
        ("Speaker 1", "Hello!", 2), ("Speaker 2", "one", 6), ("Speaker 2", "two", 7), ("Speaker 2", "three", 27), ("Speaker 2", "four", 28),
        ("Speaker 2", "five", 52), ("Speaker 2", "six.", 53), ("Speaker 1", "More?", 82)], "the words")
    late = {word: start for _, word, start in said if not 0 <= start % 25 - {"three": 2, "five": 2, "More?": 7}.get(word, start % 25) < 0.4}
    same(late, {}, "words of pieces that were not cut in the pauses")
    same([t["kept_draft"] for t in got["turns"] if t["kept_draft"]], [], "turns kept from the draft")


DRAFTED = "one two three four five six seven eight nine ten eleven twelve"
FIRST, REST = "one two three four five", "six seven eight nine ten eleven twelve"   # what the draft has before and after 9 s, where the tone is cut
GOOD, STUCK, ECHO = f"{DRAFTED} thirteen", "wait " * 8, "Riemann, epsilon-delta, Toronto, Bunyakovsky"
TERMS = ["Riemann", "epsilon-delta", "Toronto", "Bunyakovsky", "limit"]
ONCE, AGAIN = [[21.0], TERMS, None], [[21.0], None, 1.15]

for name, answers, turns, asked in (
        ("right-away", [[GOOD]], [(GOOD, False)], [ONCE]),
        ("after-a-loop", [[STUCK], [GOOD]], [(GOOD, False)], [ONCE, AGAIN]),
        ("after-an-echo", [[ECHO], [GOOD]], [(GOOD, False)], [ONCE, AGAIN]),
        ("in-shorter-pieces", [["one two"], [FIRST, f"{REST} thirteen"]], [(FIRST, False), (f"{REST} thirteen", False)], [ONCE, "pieces"]),
        ("never", [[STUCK], [STUCK], [FIRST, STUCK], [STUCK], [STUCK], [STUCK]], [(FIRST, False), (REST, True)], [ONCE, AGAIN] + ["pieces"] * 4),
        ("silence", [[""], ["", ""], ["", ""]], [(FIRST, True), (REST, True)], [ONCE] + ["pieces"] * 2)):
    @case("nightly", f"worker-{name}", args=(answers, turns, asked))
    def worker_tries(box: Box, answers, turns, asked):
        "A piece that loops, echoes the word list or loses its words is tried again, then in 15 s pieces, then sentence by sentence, and then keeps the draft's words."
        got = worker(box, tone(box.root / "talk.wav", 21), [[0, 20, "Speaker 1", DRAFTED]], [[[t, None] for t in r] for r in answers], TERMS)
        same([(t["text"], t["kept_draft"]) for t in got["turns"]], turns, "the turns")
        same((got["turns"][0]["start"], got["turns"][-1]["end"]), (0, 20), "from when to when")
        same([a if a in (ONCE, AGAIN) else "pieces" if max(a[0]) <= 15 else a for a in got["asked"]], asked, "what the model was asked")


@case("nightly", "worker-unreadable-speech")
def worker_unreadable(box: Box):
    "Speech the draft had no words for and the model cannot read either is left out."
    loops = lambda n: [[STUCK, None]] * n
    got = worker(box, tone(box.root / "talk.wav", 14), [[0, 10, "Speaker 1", None], [12, 13, "Speaker 1", None]],
                 [loops(1), loops(1), loops(1), loops(1), loops(2), loops(2)])
    same(got["turns"], [], "turns")


@case("nightly", "worker-quiet-recording")
def worker_quiet(box: Box):
    "A recording that is very quiet as a whole is raised by one gain before the model hears it, and any other is left as it was recorded."
    venv = REAL_SUPPORT / "venv/bin/python"
    if not venv.exists():
        raise Skip("Lectern's venv is not installed, and the worker reads sound with it")
    faint, normal = tone(box.root / "faint.wav", 3, volume=0.005), tone(box.root / "normal.wav", 3, volume=0.1)
    levels = {}
    for sound in (faint, normal):
        box.json("segments.json", {"segments": [[0, 3, "Speaker 1", "Hello."]], "hotwords": []})
        levels[sound.stem] = box.python(
            "import accurate_worker as w, soundfile as sf\nheard = []\nlevel = lambda a: round(float(10 * w.math.log10((a ** 2).mean())), 1)\n"
            "import math; w.math = math\n"
            "class Model:\n    def transcribe(self, clips, hotwords, penalty=None):\n        heard.append(level(clips[0]))\n        return [['Hello.', None]]\n"
            f"w.load_accurate_model = Model\nsys.argv = ['accurate_worker.py', {str(sound)!r}, 'segments.json', 'acc.json']\nw.main()\n"
            f"out([level(sf.read({str(sound)!r})[0]), *heard])", python=venv)
    (was, quiet), (loud, same_as) = levels["faint"], levels["normal"]
    expect(was < -40 and abs(quiet + 26) < 0.2, f"a recording at {was} dBFS was heard at {quiet} dBFS")
    expect(loud > -40 and abs(same_as - loud) < 0.2, f"a recording at {loud} dBFS was heard at {same_as} dBFS")


COHERE_ASKS = {"language": "en", "transcript_mode": "verbatim", "sample_rate": 16000}
QWEN_ASKS = {"language": "English", "hotwords": TERMS, "max_tokens": 512, "repetition_penalty": None}
for repo, asks, again in ((COHERE, [COHERE_ASKS], None),   # it has no repetition penalty, so the same call would only loop again
                          ("mlx-community/Qwen3-ASR-1.7B-8bit", [QWEN_ASKS, {**QWEN_ASKS, "repetition_penalty": 1.15}], "Hello.")):
    @case("nightly", f"worker-runs-{'cohere' if repo == COHERE else 'qwen'}", args=(repo, asks, again))
    def worker_model(box: Box, repo, asks, again):
        "The worker loads the chosen model and limits the memory MLX keeps; Qwen also gets the word list, and a Cohere build that cannot time words still gives the text."
        got = box.python("import types, accurate_worker as w\nseen = []\n"
                         "class Model:\n"
                         "    def generate(self, clip, **kw):\n"
                         "        if kw.pop('word_timestamps', None): raise TypeError('word_timestamps')\n"
                         "        seen.append(kw)\n"
                         "        return types.SimpleNamespace(text=' Hello. ')\n"
                         "utils = types.ModuleType('utils')\nutils.load_model = lambda repo: seen.append(repo) or Model()\n"
                         "mlx = types.ModuleType('mlx')\nmlx.core = types.ModuleType('mlx.core')\nmlx.core.set_cache_limit = seen.append\n"
                         "sys.modules.update({'mlx': mlx, 'mlx.core': mlx.core, 'mlx_audio': utils, 'mlx_audio.stt': utils, 'mlx_audio.stt.utils': utils})\n"
                         "model = w.load_accurate_model()\n"
                         f"out([model.transcribe([b''], {TERMS!r}, None), model.transcribe([b''], {TERMS!r}, 1.15), seen])", env={"ACCURATE_MODEL": repo})
        same(got, [[["Hello.", None]], [[again, None]], [256 << 20, repo, *asks]], "the answers, and what the model was given")


@case("nightly", "speakers-asked-once")
def speakers_once(box: Box):
    "The accurate pass takes who spoke when from the draft, which asked the speaker model about the same sound. It asks again when the recording is another one, when the speaker model is, and when the answer is damaged or gone."
    asked = lambda: sum(c["argv"][0] in ("process", "nemotron3-diarize") for c in box.calls("fluidaudiocli"))
    kept = lambda: list((box.caches / "meeting-transcriber-speakers").glob("*.json"))
    answers = ("import json, sys, tempfile\nfrom pathlib import Path\nimport transcribe_meetings as t\n"
               "out([[s.speaker, s.start, s.end] for s in t.diarize(Path(sys.argv[1]), Path(tempfile.mkdtemp()), json.loads(sys.argv[2]))])")
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    course(box)
    box.plan("fluidaudiocli", {"text": "Today we define the derivative.", "segments": [["1", 0, 2], ["2", 2, 6]]})
    box.pipeline(tone(box.inbox / f"{STEM}.m4a", 6), env=NIGHT)
    same((asked(), len(kept())), (1, 1), "after the draft")
    night(box)
    same((sorted(load_json(j)["status"] for j in (box.transcripts / "Calculus").glob("*.json")), asked()), (["accurate", "draft"], 1), "after the accurate pass")
    one, two, want = tone(box.root / "one.wav", 2), tone(box.root / "two.wav", 3), [["1", 0, 2], ["2", 2, 6]]
    for name, sound, people, more, env in (("another recording", one, None, 1, None), ("the same one", one, None, 0, None), ("a headcount", one, 2, 1, None),
                                           ("a third recording", two, None, 1, None), ("another program", two, None, 1, {"FLUIDAUDIO_BIN": "other"}), ("another model", two, None, 1, None),
                                           ("the same model", two, None, 0, None), ("the other kind of model", two, None, 1, {"DIARIZER": "nemotron"})):
        if name == "another model":
            box.write("fluid-models/speaker-diarization/Embedding.mlmodelc/weights/weight.bin", "other weights")
        if env and "DIARIZER" in env:
            box.put_fluid_model("nemotron-3-diarization", ("monolithic/v2/Nemotron3Diarizer_offline",), ("learnable_sil_emb.bin",))
        if env and "FLUIDAUDIO_BIN" in env:
            other = box.write("other-fluid", "#!/bin/zsh -f\nexec fluidaudiocli \"$@\"\n")
            other.chmod(0o755)
            env = {"FLUIDAUDIO_BIN": str(other)}
        before = asked()
        same(box.python(answers, str(sound), json.dumps(people), env=env), want, f"who speaks when: {name}")
        same(asked() - before, more, f"times the speaker model ran: {name}")
    for f in kept():
        f.write_text('[["1", 0')
    before = asked()
    same((box.python(answers, str(one), "null"), asked() - before), (want, 1), "where the answer is damaged")


@case("nightly", "speakers-forgotten")
def speakers_forgotten(box: Box):
    "Who spoke when in a draft's sound goes after 30 days at the next run of either agent, also when there is nothing to transcribe."
    folder = box.caches / "meeting-transcriber-speakers"
    for what, run in (("the draft pass", lambda: box.pipeline()), ("the accurate pass", lambda: box.pipeline("--nightly"))):
        for name, days in (("old.json", 31), ("half.json.tmp", 31), ("young.json", 29)):
            f = box.json(f"caches/{folder.name}/{name}", [["1", 0, 2]])
            os.utime(f, (time.time() - days * 86400,) * 2)
        run()
        same(sorted(f.name for f in folder.iterdir()), ["young.json"], f"what is kept after {what}")


@case("nightly", "speakers-folder-is-a-link")
def speakers_linked(box: Box):
    "Where the folder for who spoke when is a link, the files it leads to stay, however old they are."
    old = box.json("elsewhere/old.json", [["1", 0, 2]])
    os.utime(old, (time.time() - 31 * 86400,) * 2)
    folder = box.caches / "meeting-transcriber-speakers"
    folder.parent.mkdir(parents=True, exist_ok=True)
    folder.symlink_to(old.parent)
    for what, run in (("the draft pass", lambda: box.pipeline()), ("the accurate pass", lambda: box.pipeline("--nightly"))):
        run()
        same((old.exists(), folder.is_symlink()), (True, True), f"the old file and the link after {what}")


@case("nightly", "worker-clips-together")
def worker_together(box: Box):
    "Cohere writes down up to eight clips at once, in the lecture's language: each gets its own text wherever it ends, and a batch that fails, a clip on its own and one that is too long are read one by one."
    venv = REAL_SUPPORT / "venv/bin/python"
    if not venv.exists():
        raise Skip("Lectern's venv is not installed, and the batches are made with its mlx")
    got = box.python("""
import types, mlx.core as mx, numpy as np, accurate_worker as w, languages
END, sizes, told = 3, [], []
class Cache:
    keys = values = None
class Decoder:  # clip n says n + 10 for n steps, and then ends. A row knows its clip from its memory, its cache and its cross-attention alike.
    config = types.SimpleNamespace(eos_token_id=END, decoder_config={})
    def prompt_tokens(self, language, mode):
        told.append(language)
        return [1, 2]
    def make_cache(self): return [{"self": Cache(), "cross": None}]
    def decode(self, ids, memory, valid, cache):
        c, n = cache[0], memory[:, 0, 0]
        sizes.append(len(n))
        if c["cross"] is None:
            c["cross"], c["self"].keys, c["self"].values = (n, n), n * 0, n
        assert mx.all(c["cross"][0] == n) and mx.all(c["self"].values == n) and mx.all(valid.sum(axis=1) == n)
        c["self"].keys = c["self"].keys + 1
        said = mx.where(c["self"].keys > n, END, n + 10).astype(mx.int32)
        return mx.eye(40)[said][:, None]
m = w.CohereMLXModel.__new__(w.CohereMLXModel)
m.model = Decoder()
long = [5, 1, 9, 2, 2, 7]
with languages.spoken("fr"):
    tokens = m.write(mx.array(long)[:, None, None], mx.arange(9)[None] < mx.array(long)[:, None])
m.model._tokenizer = types.SimpleNamespace(decode=lambda tokens, **kw: " Bonjour. ")
m.model._alignment_logits = lambda *a: (None, None)
m.aligner = types.SimpleNamespace(align_across=lambda text, language, chunks: told.append(language) or ([("Bonjour.", 0.123, 0.5)], [], None))
with languages.spoken("fr"):
    timed = m.timed(np.zeros(w.SR, dtype="float32"), [], None, None, 100)
asked, alone = [], []
def together(clips):
    asked.append([len(c) // w.SR for c in clips])
    if len(asked) == 2: raise MemoryError("full")
    return [(f"{len(c) // w.SR} s", None) for c in clips]
m.together, m.alone = together, lambda c: alone.append(len(c) // w.SR) or (f"{len(c) // w.SR} s", None)
seconds = [40, *range(20, 3, -1)]
texts = [t for t, _ in m.transcribe([np.zeros(n * w.SR, dtype="float32") for n in seconds], None)]
out({"tokens": tokens, "told": told, "timed": timed, "sizes": sizes, "asked": asked, "alone": alone, "texts": texts == [f"{n} s" for n in seconds]})
""", python=venv)
    same(got["tokens"], [[n + 10] * n for n in (5, 1, 9, 2, 2, 7)], "what each clip says")
    same((got["told"], got["timed"]), (["fr", "fr"], ["Bonjour.", [{"text": "Bonjour.", "start": 0.12, "end": 0.5}]]), "the lecture's language for the text and for the times")
    same(got["sizes"], [6] * 3 + [3] * 5 + [1] * 2, "the clips still being written at each step")
    same(got["asked"], [list(range(4, 12)), list(range(12, 20))], "the batches")
    same(got["alone"], [40, *range(20, 11, -1)], "clips read one by one, in the recording's order")
    same(got["texts"], True, "each clip has its own text")


@case("nightly", "worker-checks")
def worker_checks(box: Box):
    "Loops, echoed word lists and implausible lengths are told from ordinary speech, and word times are read from both model libraries."
    many = lambda n: " ".join(f"w{i}" for i in range(n))
    table = {
        "longest_run": [("", 1), ("so we go on", 1), ("wait wait wait", 3), ("a b a b a b c", 3), ("a b c d a b c d", 2), ("x a a b b b", 3)],
        "leaked": [("Riemann, epsilon-delta, Toronto, Bunyakovsky", True), ("Riemann, epsilon-delta, Toronto", False), ("", False),
                   ("Riemann and epsilon-delta met Bunyakovsky in Toronto, " + "which is a long way from home " * 2, False)],
        # a text, the draft's, and in how many seconds it was said
        "plausible": [("a b", None, 2, True), ("", "a", 2, False), ("", "", 2, True), (many(6), DRAFTED, 2, True), (many(5), DRAFTED, 2, False),
                      (many(31), DRAFTED, 2, True), (many(32), DRAFTED, 2, False), (many(32), DRAFTED, 10, True), ("a", many(11), 2, True),
                      ("so we go on", "so we " + "wait " * 40, 20, True)]}
    got = box.python("import types, accurate_worker as w\n"
                     f"table = {table!r}\n"
                     "ns = types.SimpleNamespace\n"
                     "timed = ns(segments=[{'words': [{'word': ' Hi ', 'start': 0, 'end': 1}, {'text': 'x', 'start': None, 'end': 2}]}, {},\n"
                     "                     {'words': [{'text': 'there', 'start': 1, 'end': 2}]}])\n"
                     "chunks = [{'chunks': [{'text': ' Hi', 'timestamp': (0, 1)}, {'text': 'x', 'timestamp': (1, None)}, {'text': ' '}]}]\n"
                     "out({'longest_run': [w.longest_run(w.words(t)) for t, _ in table['longest_run']],\n"
                     f"     'leaked': [w.leaked_hotwords(t, {TERMS!r}) for t, _ in table['leaked']],\n"
                     "     'plausible': [w.plausible(t, d, s) for t, d, s, _ in table['plausible']],\n"
                     "     'mlx': [w.mlx_words(timed), w.mlx_words(ns(segments=None)), w.mlx_words(ns(text='a'))],\n"
                     "     'cuda': [w.cuda_words(chunks), w.cuda_words([]), w.cuda_words([['a']])]})")
    hi = {"text": "Hi", "start": 0, "end": 1}
    same(got, {**{k: [row[-1] for row in rows] for k, rows in table.items()},
               "mlx": [[hi, {"text": "there", "start": 1, "end": 2}], None, None],
               "cuda": [[hi], None, None]}, "answers")
