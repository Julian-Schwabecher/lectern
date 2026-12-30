"""The link to the iPhone and iPad: what the engine decides, against an iCloud in a folder. Nothing here can reach the real one."""
import json
import os
import re
from pathlib import Path

from bed import Box, case, expect, same

ONE = "0B8E1F7A-3C55-4B0E-9C1D-111111111111"
AUDIO = bytes(n % 251 for n in range(40_000))
PARTS = ("arrives", "crashes", "crashes-damaged", "crashes-twice", "network", "results", "accounts", "records", "controller")
# Where a pass that brings one recording can be cut off, in this order.
STEPS = ("account", "contents", "mac", "macSaved", "intend", "claim", "claimed", "download", "downloaded", "put", "arrived", "check", "ask", "delete",
         "deleted", "tidy")


def engine(box: Box, part: str):
    "One part of the engine's own checks (phone_cloud_fake.swift)."
    done = box.app("--selftest-phone-link", box.out, env={"LECTERN_PHONE_PART": part}, ok=None)
    lines = done.stdout.splitlines()
    expect(lines and re.fullmatch(r"\d+ checks, \d+ failed", lines[-1]), f"the checks did not get to their end, exit {done.returncode}: {done.stdout[-300:]} {done.stderr[-300:]}")
    same([line for line in lines if line.startswith("FAIL")], [], "failed checks")
    expect(int(lines[-1].split()[0]) == len(lines) - 1 > 2, f"not every check was counted: {lines[-1]}")
    same(done.returncode, 0, "exit code")


for name in PARTS:
    case("phone_link", f"engine-{name}", timeout=120, args=(name,))(engine)


@case("phone_link", "engine-parts")
def parts(box: Box):
    "Every part of those checks is run here, and a part that is not there is no success."
    said = box.app("--selftest-phone-link", box.out, env={"LECTERN_PHONE_PART": "nothing"}, ok=False).stdout
    same(said.split("There are: ")[1].split(), list(PARTS), "the parts")


class Cloud:
    def __init__(self, box: Box):
        self.box, self.folder = box, box.root / "cloud"
        self.zone = self.folder / "person/Lectern"
        self.zone.mkdir(parents=True)
        (self.folder / "account").write_text("person")

    def send(self, uuid: str = ONE, attempt: int = 1, audio: bytes = AUDIO):
        to = self.zone / "Recording"
        to.mkdir(exist_ok=True)
        (to / f"{uuid}.audio").write_bytes(audio)
        new = to / f".{uuid}"
        new.write_text(json.dumps({"schema": 1, "attempt": attempt, "size": len(audio), "fileName": "2026-12-29 14.10 Calculus.m4a",
                                   "startedAt": 1798571400, "timeZone": "America/Toronto", "duration": 3}))
        os.replace(new, to / f"{uuid}.json")

    def env(self, **more) -> dict:
        return {"LECTERN_PHONE_FAKE": self.folder, **more}

    def look(self, **more) -> dict:
        return json.loads(self.box.app("--selftest-phone-link", self.box.out, env=self.env(**more)).stdout)

    def recordings(self) -> list[str]:
        return sorted(p.name for p in (self.zone / "Recording").iterdir())

    def result(self, uuid: str = ONE) -> dict:
        return json.loads((self.zone / f"Result/{uuid}.json").read_text())

    def calls(self) -> list[str]:
        log = self.folder / "calls.log"
        return log.read_text().splitlines() if log.exists() else []


def copies(box: Box) -> list[Path]:
    "The whole recording under a name that the pipeline looks at."
    return [p for p in (box.root / "meetings").rglob("*.m4a") if not p.name.startswith(".") and p.read_bytes() == AUDIO]


def killed(box: Box, *steps: str):
    "The process ends in the middle of a pass, as in a crash. The recording is always somewhere, and the next start ends with one copy in the Inbox."
    for step in steps:
        for d in ("cloud", "meetings", "work"):
            if (box.root / d).exists():
                (box.root / d).rename(box.root / f"{d}-before-{step}")
        (box.root / "meetings/Inbox").mkdir(parents=True)
        (box.root / "work").mkdir()
        cloud = Cloud(box)
        cloud.send()
        same(box.app("--selftest-phone-link", box.out, env=cloud.env(LECTERN_PHONE_STOP=step), ok=None).returncode, 9, f"exit code when killed at {step}")
        if len(copies(box)) != 1:
            same((cloud.zone / f"Recording/{ONE}.audio").read_bytes() == AUDIO, True, f"the audio is in iCloud after a crash at {step}")
        same(cloud.look()["phase"], "working", f"the pass after a crash at {step}")
        same(len(copies(box)), 1, f"copies in the Inbox after a crash at {step}")
        same(cloud.recordings(), [], f"recordings in iCloud after a crash at {step}")
        same({k: cloud.result()[k] for k in ("attempt", "state", "mac")}, {"attempt": 1, "state": "taken", "mac": "test-mac"}, f"the answer after a crash at {step}")


for n in range(4):
    case("phone_link", f"killed-{n + 1}", timeout=120, args=STEPS[n::4])(killed)


@case("phone_link", "two-at-once")
def two_at_once(box: Box):
    "Two copies of Lectern that look at the same moment bring one recording once."
    cloud = Cloud(box)
    cloud.send()
    both = [box.start([box.binary, "--selftest-phone-link", box.out], env=cloud.env()) for _ in range(2)]
    for p in both:
        same(p.wait(timeout=40), 0, "exit code")
    cloud.look()
    same(len(copies(box)), 1, "copies in the Inbox")
    same(cloud.recordings(), [], "recordings in iCloud")
    same(sum(c.startswith("download") for c in cloud.calls()), 1, "downloads")


@case("phone_link", "off-is-off")
def off_is_off(box: Box):
    "The app itself, with an iCloud at hand and the link not turned on, never calls it."
    cloud = Cloud(box)
    cloud.send()
    box.app("--uitest-ui", box.out, "--script", box.write("steps.txt", "page Integrations\npage Today\n"), env=cloud.env())
    same(cloud.calls(), [], "calls of iCloud")
    same(cloud.recordings(), [f"{ONE}.audio", f"{ONE}.json"], "what waits in iCloud")
