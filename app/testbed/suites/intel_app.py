"""An Intel Mac, played by LECTERN_INTEL=1: it records by day and transcribes at night, and every page says so.
The rules themselves, Set up… and the background jobs are in app/selftest.sh, part intel. LECTERN_INTEL=0 is how every
other suite runs on Apple Silicon."""
from __future__ import annotations

import time

from bed import Box, case, expect, load_json, same, tone
from suites.ui import faults
from suites.windows import agent, controls, drive, install_agents, page, said, set_up, transcript

INTEL = {"LECTERN_INTEL": "1"}
TODAY, OLD = "2026-11-05 14.10 Calculus.m4a", "2026-11-03 14.10 Physics.m4a"
# At any hour the tests run: before the night, during it on power, and during it on battery.
TONIGHT = ("Tonight, from 1:00, when this Mac is plugged in", "Tonight, in turn", "Tonight, as soon as this Mac is plugged in")


def waiting(box: Box, *names: tuple[str, float]) -> None:
    """Recordings in the Inbox, with the seconds since they came, as the last run of the transcriber wrote it down."""
    lines = ["# as transcribe_meetings.py writes it", "overnight"]
    for name, ago in names:
        tone(box.inbox / name, 1)
        lines.append(f"inbox {time.time() - ago:.0f} {name}")
    box.write("caches/meeting-transcriber.status", "\n".join([*lines, "accurate off"]) + "\n")


def intel(box: Box) -> None:
    set_up(box, fastModel="v2", accurateModel="cohere2", when="soon")
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    install_agents(box, TRANSCRIBE_WHEN="overnight", ONLY_ON_AC="1")


@case("intel_app", "waits-for-the-night")
def waits_for_the_night(box: Box):
    "A recording of today waits for the night on Today and on Activity, and nothing calls it late or offers a pass this Mac doesn't have."
    intel(box)
    waiting(box, (TODAY, 60))
    dumps = drive(box, "page Today", "dump today", "page Activity", "dump activity", env=INTEL)
    today, activity = page(dumps["today"]), page(dumps["activity"])
    i = today.index("1 recording waits for the night")
    expect(today[i + 1] in TONIGHT, f"Today: {today}")
    j = activity.index(TODAY)
    expect(activity[j + 1] in TONIGHT and activity[j + 2] == "For tonight", f"Activity: {activity}")
    for lines in (today, activity):
        expect("Needs attention" not in lines, f"it is not late yet: {lines}")
        same([s for s in lines if "draft" in s.lower() or s == "Run now"], [], "words about a draft, and the button for the accurate pass")
    same(said(dumps["activity"], "None on this Mac").startswith("The transcript made at night is the only one."), True, "the accurate pass")


@case("intel_app", "missed-a-night")
def missed_a_night(box: Box):
    "A recording that a whole night went by needs attention on both pages, which say what this Mac has to be. One of today does not count."
    intel(box)
    waiting(box, (OLD, 2 * 86400), (TODAY, 60))
    dumps = drive(box, "page Today", "dump today", "page Activity", "dump activity", env=INTEL)
    for name in dumps:
        same(said(dumps[name], "Needs attention"), "1 recording was not transcribed last night. This Mac has to be awake and plugged in between 1:00 and 7:00. "
             "It is tried again tonight. Settings → General can wake it at 1:30.", name)
    activity = page(dumps["activity"], "Waiting", "Accurate pass")
    at = activity.index(OLD)
    expect(activity[at + 1].startswith("Not transcribed last night. Next try tonight") and activity[at + 2] == "Missed a night", f"the late one: {activity}")
    same(activity[activity.index(TODAY) + 2], "For tonight", "the one of today")


@case("intel_app", "apple-silicon-says-what-it-did")
def apple_silicon(box: Box):
    "LECTERN_INTEL=0: the same recordings wait for their draft, and the accurate pass has its button."
    set_up(box)
    box.json("work/models.json", {"fast": "cohere-nano", "accurate": "cohere2"})
    waiting(box, (OLD, 2 * 86400), (TODAY, 60))
    dumps = drive(box, "page Today", "dump today", "page Activity", "dump activity", env={"LECTERN_INTEL": "0"})
    activity = page(dumps["activity"])
    same([activity.count("For its draft"), "Run now" in activity, "Needs attention" in activity], [2, True, False], f"Activity: {activity}")
    expect(not any("night" in s for s in page(dumps["today"])), f"Today: {page(dumps['today'])}")


@case("intel_app", "while-it-records")
def while_it_records(box: Box):
    "During a recording Today and Activity say when it is transcribed. No live draft is started, and the message after Stop & save says the same."
    intel(box)
    dumps = drive(box, "record", "wait 1500", "page Today", "dump today", "page Activity", "dump activity", "stop", "page Today", "open-window", "until 10 transcribed tonight", "dump saved",
                  env={**INTEL, "LIVE_DRAFT": "1", "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 15)})
    line = said(dumps["today"], "Transcript")
    expect(line.startswith("Made at night on this Mac: tonight"), f"Today: {line}")
    expect(said(dumps["activity"], "Recording").startswith("This Mac transcribes it tonight"), f"Activity: {page(dumps['activity'])}")
    expect("Live draft" not in page(dumps["activity"]), "a live draft is named")
    # By day it is a sentence of its own, with the hours; in the night "; transcribed tonight, in turn".
    expect(any("transcribed tonight" in s for s in page(dumps["saved"])), f"after Stop & save: {page(dumps['saved'])}")
    same([p for p in box.files(box.work) if p.endswith((".draft.json", ".stop"))] + [p for p in box.files(box.meetings) if "live-draft" in p], [], "files of a live draft")


@case("intel_app", "settings")
def settings(box: Box):
    "General states when this Mac transcribes and offers the wake. Models has its own list, and no second pass, namer or timing it can't do."
    intel(box)
    dumps = drive(box, "page General", "dump general", "audit general", "page Models", "dump models", "audit models", env=INTEL)
    general = page(dumps["general"])
    expect(said(dumps["general"], "Transcripts").startswith("An Intel Mac records by day and transcribes at night, between 1:00 and 7:00"), f"General: {general}")
    menus = controls(dumps["general"], "NSPopUpButton")
    same([k for k in menus if k.startswith("Draft")], [], "a menu for when the draft is written")
    same([v for k, v in menus.items() if k.startswith(("Accurate pass", "When this Mac is asleep"))], ["None", "Don't wake it"], "the two menus that stay")
    models = page(dumps["models"])
    same([s for s in models if s in ("Draft marketplace", "Accurate pass marketplace", "Lecture naming", "Models for this Mac")], ["Models for this Mac"], "the lists on Models")
    expect(said(dumps["models"], "Transcript").startswith("At night, between 1:00 and 7:00"), f"Models: {models}")
    same({p.name: f for p in box.out.glob("window-*/go/*.audit.json") if (f := faults(p))}, {}, "layout faults")


@case("intel_app", "another-machine")
def another_machine(box: Box):
    "A GPU host named in Settings gets the accurate pass with a model for it, and None takes both away. This Mac goes on transcribing at night."
    intel(box)
    drive(box, "page General", "choose Accurate pass = Another machine", "type name@host = lab@gpu", "page Models",
          "sees Accurate pass", "sees On the GPU host.", env=INTEL)
    same([load_json(box.work / "models.json")["accurate"], agent(box, ".nightly")["ACCURATE_HOST"], agent(box)["TRANSCRIBE_WHEN"]], ["cohere2", "lab@gpu", "overnight"], "with a host")
    drive(box, "page General", "choose Accurate pass = None", env=INTEL)
    same([load_json(box.work / "models.json")["accurate"], agent(box, ".nightly")["ACCURATE_HOST"], agent(box)["TRANSCRIBE_WHEN"]], ["off", "", "overnight"], "and without one")


@case("intel_app", "a-finished-transcript")
def finished(box: Box):
    "The only transcript there will be is not marked Draft on an Intel Mac, and is on Apple Silicon."
    intel(box)
    box.write("meetings/Transcripts/Calculus/2026-11-04 14.10 Calculus – Limits.json", transcript("the limit", engine="parakeet", status="draft-only"))
    for kind, badge in (("1", []), ("0", ["Draft"])):
        dump = drive(box, "page Today", "dump", env={"LECTERN_INTEL": kind})["dump"]
        lines = page(dump, "Latest lectures")
        expect("Limits" in lines, f"the lecture is not there: {lines}")
        same([s for s in lines if s == "Draft"], badge, f"the badge with LECTERN_INTEL={kind}")
