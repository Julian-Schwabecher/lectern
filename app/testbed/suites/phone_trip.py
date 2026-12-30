"""The whole way of a recording from your iPhone or iPad: iCloud (a folder), the Inbox, the draft, the night, a new name, and back. The app
and the pipeline are the real ones, and take turns as they do on a Mac."""
import json
import os
import time
from pathlib import Path

from bed import Box, case, expect, load_json, same, tone
from suites.nightly import NIGHT, night
from suites.phone_link import ONE, Cloud

TWO = "0B8E1F7A-3C55-4B0E-9C1D-222222222222"
STEM = "2026-12-29 14.10 Calculus"
SAID = "Today we define the derivative of a function."


def sound(box: Box, name: str = "phone", seconds: float = 6, hz: int = 440) -> bytes:
    return tone(box.root / f"{name}.m4a", seconds, hz).read_bytes()


def settle(box: Box):
    "The pipeline waits a minute before it takes a new file. That minute has passed."
    for f in box.inbox.rglob("*.m4a"):
        os.utime(f, (time.time() - 600,) * 2)


def drafts(box: Box, ok=True):
    settle(box)
    box.pipeline(env=NIGHT, ok=ok)


def audio(box: Box) -> list[str]:
    return sorted(str(p.relative_to(box.meetings)) for p in box.meetings.rglob("*.m4a") if not p.name.startswith("."))


def setup(box: Box) -> Cloud:
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101\n")
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    box.plan("fluidaudiocli", {"text": SAID})
    return Cloud(box)


def sent_back(cloud: Cloud, uuid: str = ONE) -> dict:
    return json.loads((cloud.zone / f"Result/{uuid}.transcript").read_text())


@case("phone_trip", "there-and-back", timeout=180)
def there_and_back(box: Box):
    "A recording arrives, is transcribed twice and renamed, and iCloud has each new state and the transcript as it is on this Mac."
    cloud = setup(box)
    cloud.send(audio=sound(box))
    mac = cloud.look()
    same((mac["phase"], mac["waiting"]), ("working", 0), "the link")
    same((audio(box), cloud.recordings()), ([f"Inbox/{STEM}.m4a"], []), "where the audio is")
    same(cloud.result()["state"], "taken", "state in the Inbox")

    drafts(box)
    cloud.look()
    one = cloud.result()
    same((one["state"], one["path"], one["attempt"]), ("draft", f"Calculus/{STEM}.json", 1), "after the draft")
    j = box.transcripts / one["path"]
    same(sent_back(cloud), load_json(j), "the draft that went back")
    same(load_json(j)["origin"], {"id": ONE, "attempt": 1}, "the ticket in the transcript")

    box.plan("venv-python", {"text": {"0": SAID}})
    night(box)
    cloud.look()
    two = cloud.result()
    same((two["state"], two["updatedAt"] > one["updatedAt"]), ("final", True), "after the night")
    same((sent_back(cloud), sent_back(cloud)["status"]), (load_json(j), "accurate"), "the accurate version that went back")

    box.python("import transcribe_meetings as t\nout(str(t.rename_lecture(Path(sys.argv[1]), '2026-12-29 14.10 Limits')))", j)
    cloud.look()
    same((cloud.result()["state"], cloud.result()["path"]), ("final", "Calculus/2026-12-29 14.10 Limits.json"), "after a new name")
    before = len([c for c in cloud.calls() if c.startswith("saveResult")])
    cloud.look()
    same(len([c for c in cloud.calls() if c.startswith("saveResult")]), before, "nothing new, so nothing is sent")
    same(audio(box), [f"Processed/Calculus/{STEM}.m4a"], "one copy of the audio at the end")


@case("phone_trip", "same-name-and-sent-again", timeout=180)
def same_name(box: Box):
    "Two recordings with one name, and one of them sent once more: each has its own transcript, and each answer is about the right one."
    cloud = setup(box)
    first, second = sound(box, "a", 6), sound(box, "b", 9, 660)
    cloud.send(ONE, audio=first)
    cloud.send(TWO, audio=second)
    cloud.look()
    same(len(audio(box)), 2, "both are in the Inbox")
    drafts(box)
    cloud.look()
    same([round(sent_back(cloud, u)["duration"]) for u in (ONE, TWO)], [6, 9], "whose transcript is whose")
    cloud.send(ONE, attempt=2, audio=first)
    cloud.look()
    same((cloud.result()["attempt"], cloud.result()["state"], cloud.recordings()), (2, "taken", []), "sent again")
    drafts(box)
    cloud.look()
    same((cloud.result()["attempt"], cloud.result()["state"], sent_back(cloud)["origin"]), (2, "draft", {"id": ONE, "attempt": 2}), "the new transcript")
    same(len(audio(box)), 3, "no audio was replaced")


@case("phone_trip", "fails-and-is-tried-again", timeout=180)
def fails(box: Box):
    "A recording that can't be transcribed says why, and one that is tried again from Failed is still the same one."
    cloud = setup(box)
    cloud.send(audio=sound(box))
    cloud.look()
    box.plan("fluidaudiocli", {"text": ""})
    drafts(box, ok=None)
    cloud.look()
    failed = cloud.result()
    same((failed["state"], audio(box)), ("failed", [f"Failed/{STEM}.m4a"]), "after the failure")
    expect(failed["message"], "no reason was given")
    os.rename(box.meetings / f"Failed/{STEM}.m4a", box.inbox / f"{STEM}.m4a")   # what Try again does
    cloud.look()
    same(cloud.result()["state"], "taken", "back in the Inbox")
    box.plan("fluidaudiocli", {"text": SAID})
    drafts(box)
    cloud.look()
    same((cloud.result()["state"], cloud.result().get("message")), ("draft", None), "the second time")


@case("phone_trip", "folder-gone-and-moved", timeout=180)
def folder_gone(box: Box):
    "While the folder of the recordings is away nothing is claimed and nothing is said to have failed. In its new place all goes on."
    cloud = setup(box)
    cloud.send(ONE, audio=sound(box, "a"))
    cloud.look()
    away = box.root / "away"
    box.meetings.rename(away)
    cloud.send(TWO, audio=sound(box, "b", 9))
    said = cloud.look()
    same((said["phase"], said["waiting"]), ("trouble", 1), "the link while the folder is away")
    same((box.meetings.exists(), cloud.recordings()), (False, [f"{TWO}.audio", f"{TWO}.json"]), "no folder is made, and the recording waits")
    same((cloud.result()["state"], (cloud.zone / f"Result/{TWO}.json").exists()), ("taken", False), "what iCloud says")
    away.rename(box.meetings)
    cloud.look()
    same((len(audio(box)), cloud.recordings()), (2, []), "when it is back")


@case("phone_trip", "crash-then-transcribed", timeout=180)
def crash_then_transcribed(box: Box):
    "Lectern stops right after the audio is in the Inbox, and the pipeline is done with it before Lectern is back: it does not arrive twice."
    cloud = setup(box)
    cloud.send(audio=sound(box))
    same(box.app("--selftest-phone-link", box.out, env=cloud.env(LECTERN_PHONE_STOP="arrived"), ok=None).returncode, 9, "exit code")
    same(len(cloud.recordings()), 2, "iCloud still has it")
    drafts(box)
    cloud.look()
    same((cloud.recordings(), audio(box), cloud.result()["state"]), ([], [f"Processed/Calculus/{STEM}.m4a"], "draft"), "after the restart")


@case("phone_trip", "name-taken-after-a-crash", timeout=180)
def name_taken(box: Box):
    "Lectern stopped between the side files and the audio, and this Mac's own recording of the same class took the name. Both recordings are kept, each as what it is."
    cloud = setup(box)
    phone, own = sound(box, "phone"), sound(box, "own", 9, 660)
    cloud.send(audio=phone)
    box.json(f"meetings/Inbox/{STEM}.origin.json", {"id": ONE, "attempt": 1, "size": len(phone)})
    (box.inbox / f"{STEM}.m4a").write_bytes(own)
    drafts(box)   # before the link looks again
    same([load_json(j).get("origin") for j in box.transcripts.rglob("*Calculus.json")], [None], "the Mac's own recording passes for the other one")
    cloud.look()
    drafts(box)
    cloud.look()
    same((round(sent_back(cloud)["duration"]), cloud.recordings()), (6, []), "the transcript that went back")
    same(sorted((box.meetings / f).read_bytes() for f in audio(box)), sorted([phone, own]), "both recordings")
