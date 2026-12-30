"""Two Macs and one account, with everything real but the server and the Keychain: the app's page, client, key, engine and shelf, and the lectures' own files.

Each Mac is a sandbox of its own. The app's copy is the same, so its settings are put aside when the other Mac has its turn.
"""
import json
import subprocess
import threading
from contextlib import contextmanager

from bed import Box, case, expect, load_json, same, tone, worker_app
from fakes.account_server import AccountServer
from suites.account_page import recovery
from suites.nightly import accurate, draft, turn
from suites.ui import click_through, passed

EMAIL, OTHER = "sam@example.com", "kim@example.com"
KEY = recovery(7)
A, B, C = "2026-11-04 14.10 Calculus", "2026-11-05 10.10 Physics", "2026-11-06 09.10 Calculus"
DONE = ["until 40 Up to date", "wait 300"]


class Mac:
    def __init__(self, box: Box, name: str, server: AccountServer):
        self.box, self.name, self.server, self.settings = box, name, server, None
        (box.work / "account-server.json").write_text(json.dumps({"url": server.url, "app_key": server.app_key}))
        box.env["LECTERN_ACCOUNT_SECRETS"] = str(box.root / "secrets")
        self.launches, self.key, self.every = 0, 7, 300

    @property
    def start(self) -> list[str]:
        return [f"account real-disk {self.key}", f"account times {self.every} 0.3 60 0.1", "account start", "page Account"]

    @contextmanager
    def turn(self):
        """This Mac's settings are the ones the app finds."""
        self.box.binary
        bundle_id, aside = worker_app()[0], self.box.root / "settings.plist"
        subprocess.run(["/usr/bin/defaults", "delete", bundle_id], capture_output=True)
        if aside.exists():
            subprocess.run(["/usr/bin/defaults", "import", bundle_id, aside], check=True, capture_output=True)
        try:
            yield
        finally:
            subprocess.run(["/usr/bin/defaults", "export", bundle_id, aside], check=True, capture_output=True)

    def open(self, *steps: str):
        """One launch."""
        self.launches += 1
        with self.turn():
            passed(click_through(self.box, {f"{self.name}{self.launches}": [*self.start, *steps]}, timeout=120)[f"{self.name}{self.launches}"])

    def sync(self):
        self.open(*DONE)

    def lectures(self) -> dict:
        """{id: (class, name, the words, marks)}"""
        found = {}
        for j in self.box.transcripts.rglob("*.json"):
            d = load_json(j)
            if j.name.endswith(".fast.json") or "turns" not in d:
                continue
            expect(d["id"] not in found, f"{d['id']} is there twice on Mac {self.name}")
            for kind in (".md", ".srt"):
                expect(j.with_suffix(kind).exists(), f"{j.name} has no {kind} on Mac {self.name}")
            found[d["id"]] = (j.parent.name, j.stem, " ".join(t["text"] for t in d["turns"]), json.dumps([{"t": m["t"], "label": m["label"]} for m in d.get("marks", [])]))   # `turn` is worked out by each Mac
        return found

    def path(self, key: str):
        return next(j for j in self.box.transcripts.rglob("*.json") if load_json(j).get("id") == key)

    def edit(self, key: str, **fields):
        j = self.path(key)
        j.write_text(json.dumps({**load_json(j), **fields}, indent=2))

    def rename(self, key: str, new: str):
        self.box.python("import transcribe_meetings as t\nt.rename_lecture(Path(sys.argv[1]), sys.argv[2])", self.path(key), new)


@contextmanager
def codes(server: AccountServer, email: str, *boxes: Box):
    """Writes each new code for this address to `code` in the boxes, as someone reading mail would."""
    done, before = threading.Event(), server.code(email)

    def post():
        last = before
        while not done.wait(0.05):
            if (code := server.code(email)) and code != last:
                last = code
                for box in boxes:
                    (box.root / "code.new").write_text(code)
                    (box.root / "code.new").rename(box.root / "code")
    for box in boxes:
        (box.root / "code").unlink(missing_ok=True)
    thread = threading.Thread(target=post)
    thread.start()
    try:
        yield
    finally:
        done.set()
        thread.join()


def sign_in(mac: Mac, email: str, *then: str):
    with codes(mac.server, email, mac.box):
        mac.open("click Continue…", f"type Email address = {email}", "until 9 Enter the code", f"account code {mac.box.root}/code", *then)


def new(n: int = 7) -> list[str]:
    return ["until 9 Save your recovery key", "click I saved it", f"type Part of the recovery key = {recovery(n).split('-')[2]}", "until 15 Upload", "click Upload", *DONE]
SECOND = ["until 9 Enter your recovery key", f"type Recovery key = {KEY}"]
YES = ["until 40 Sync this Mac?", "click Sync", *DONE]          # it has nothing that the account hasn't, and asks all the same


@contextmanager
def two_macs(box: Box):
    other = Box("account-second-mac", timeout=box.timeout)
    try:
        with AccountServer(box.root / "server") as server:
            yield Mac(box, "a", server), Mac(other, "b", server), server
    finally:
        other.close()


def three_lectures(box: Box):
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc\nderivative\n@folder: /Users/someone/School/Calculus\n")
    for stem, cls, words in ((A, "Calculus", "The derivative of x squared is two x."), (C, "Calculus", "The integral is an area.")):
        accurate(box, stem, cls, turns=[turn(0, 4, words, "Instructor")])
        tone(box.meetings / f"Processed/{cls}/{stem}.m4a", 6)
    draft(box, B, "Physics", turns=[turn(0, 4, "Torque is a force that turns.")])


@case("account_macs", "a-term", timeout=600)
def a_term(box: Box):
    "Lectures go from one Mac to the other, edits come back, a conflict keeps both, a deletion goes to the Trash, and signing out or deleting the account leaves every lecture."
    three_lectures(box)
    with two_macs(box) as (a, b, server):
        first = a.lectures()
        sign_in(a, EMAIL, *new())
        same(a.lectures(), first, "Mac A after its first upload")
        sign_in(b, EMAIL, *SECOND, *YES)
        same(b.lectures(), first, "what arrived on Mac B")
        words = (b.box.vocab / "Calculus.txt").read_text()
        expect("derivative" in words and "@folder" not in words and "someone" not in words, f"the word list on Mac B: {words}")
        seen = json.dumps(server.state(EMAIL), default=str)
        for secret in ("derivative", "Calculus", "Torque", "someone", KEY):
            expect(secret not in seen, f"the server can read {secret}")

        a.open(*DONE, "click Export…", "until 30 Exported 3 lectures")
        out = next(a.box.root.rglob("Lectern export *"))
        same(sorted(p.stem for p in out.glob("Transcripts/*/*.md")), [A, B, C], "the lectures in the export")
        expect("derivative" in (out / "Vocab/Calculus.txt").read_text(), "the word list is not in the export")
        a.sync()
        same(a.lectures(), first, "Mac A after an export")

        # Different edits of one lecture on the two Macs, and one of another.
        one, two, three = (f"id of {s}" for s in (A, B, C))
        a.edit(one, marks=[{"t": 1.0, "label": "deadline"}])
        b.rename(one, "2026-11-04 14.10 Calculus – Slopes")
        b.edit(three, marks=[{"t": 2.0, "label": "this matters"}])
        for mac in (a, b, a):
            mac.sync()
        same(a.lectures(), b.lectures(), "both Macs after edits")
        expect("Slopes" in a.lectures()[one][1] and "deadline" in a.lectures()[one][3], f"one of the two edits is lost: {a.lectures()[one]}")
        expect("this matters" in a.lectures()[three][3], "an edit on Mac B is lost")

        # The same words changed on both: both stay.
        a.edit(three, turns=[turn(0, 4, "Corrected on Mac A.", "Instructor")])
        b.edit(three, turns=[turn(0, 4, "Corrected on Mac B.", "Instructor")])
        for mac in (a, b, a, b):
            mac.sync()
        said = [l[2] for l in a.lectures().values()]
        same(a.lectures(), b.lectures(), "both Macs after a conflict")
        same((said.count("Corrected on Mac A."), said.count("Corrected on Mac B."), len(said)), (1, 1, 4), "both versions, once each")

        # The accurate pass on one Mac replaces the draft on the other.
        a.edit(two, engine="cohere-asr", status="accurate", ready=True, pipeline=9, turns=[turn(0, 4, "Torque is a force that turns things.", "Instructor")])
        a.sync(); b.sync()
        expect("turns things" in b.lectures()[two][2] and load_json(b.path(two))["status"] == "accurate", "the draft stayed on Mac B")

        gone, left = a.path(two), a.lectures()
        # Taken off this Mac by hand is no deletion: it stays on the server and on the other Mac.
        for f in gone.parent.glob(f"{gone.stem}.*"):
            f.unlink()
        a.sync(); b.sync()
        same(b.lectures(), left, "a file that is missing on Mac A was taken for a deletion")

        kept = b.lectures()
        b.open(*DONE, "answer Sign out", "click Sign out…", "until 9 You don't need an account")
        same(b.lectures(), kept, "Mac B after signing out")
        with codes(server, EMAIL, a.box):
            a.open(*DONE, "answer Send code", "click Delete…", "until 9 Delete your account", f"account code {a.box.root}/code", "until 9 Your account is deleted")
        same(len(a.lectures()), 3, "lectures on Mac A after the account was deleted")
        expect("Calculus" not in json.dumps(server.state(EMAIL), default=str), "something is left on the server")


@case("account_macs", "deleted-everywhere", timeout=300)
def deleted_everywhere(box: Box):
    "Delete everywhere… on one Mac takes the lecture to the Trash of both, and leaves the recording."
    three_lectures(box)
    with two_macs(box) as (a, b, server):
        sign_in(a, EMAIL, *new())
        sign_in(b, EMAIL, *SECOND, *YES)
        before = set(a.lectures())
        a.open(*DONE, "page Lectures", "answer Delete everywhere", "delete-everywhere 0", "wait 1500", "page Account", *DONE)
        gone = before - set(a.lectures())
        same(len(gone), 1, "lectures deleted on Mac A")
        b.sync()
        same(set(b.lectures()), before - gone, "Mac B after a deletion on Mac A")
        for mac in (a, b):
            expect(any((mac.box.work / "Trash").rglob("*.json")), f"nothing is in the Trash of Mac {mac.name}")
        same(len(list((a.box.meetings / "Processed").rglob("*.m4a"))), 3, "recordings on Mac A")


@case("account_macs", "cut-off", timeout=400)
def cut_off(box: Box):
    "Killed in the middle of a sync again and again, with answers that get lost: in the end both Macs have every lecture once."
    three_lectures(box)
    for n in range(12):
        accurate(box, f"2026-10-{n + 1:02d} 14.10 Calculus", turns=[turn(0, 4, f"Lecture number {n}.", "Instructor")])
    with two_macs(box) as (a, b, server):
        first = a.lectures()
        a.every = b.every = 3                          # it has to go on by itself, without a click
        server.fault("put", "no_answer_after", times=2, skip=1)
        sign_in(a, EMAIL, *new()[:-len(DONE)], "until 60 Up to date")
        server.fault("changes", "cut", times=1)
        server.limits(changes_bytes=1)                 # one lecture a second, so that a kill comes in the middle on a slow Mac too
        server.fault("changes", "slow", times=0, seconds=1)
        sign_in(b, EMAIL, *SECOND, "wait 50")          # quits while the first lectures arrive
        def there() -> int:
            return len([j for j in b.box.transcripts.rglob("*.json") if j.name != "index.json"])
        cut = []
        for n in (1, 3, 6, 9, 12):                     # the moment that so many lectures are there
            if there() >= n:
                continue
            with b.turn():
                script = b.box.write("cut.txt", "".join(f"{s}\n" for s in [*b.start, "wait 60000"]))
                app = b.box.start([b.box.binary, "--uitest-ui", b.box.out / f"cut-{n}", "--script", script])
                b.box.until(f"{n} lectures on Mac B", lambda: there() >= n, 40)
                b.box.stop(app)
            cut.append(there())
        expect(sum(0 < n < len(first) for n in cut) >= 2, f"hardly a kill came in the middle, so this shows nothing: {cut} lectures after each")
        server.clear()
        server.limits(changes_bytes=8 << 20)
        b.box.pipeline(ok=None)                        # the next run finishes what a save had begun
        b.open(*YES); a.sync(); b.sync()
        same(b.lectures(), first, "Mac B in the end")
        same(a.lectures(), first, "Mac A in the end")


@case("account_macs", "another-person", timeout=300)
def another_person(box: Box):
    "Someone else's account on the second Mac gets nothing of the first person's, and nothing goes up from that Mac before a yes."
    three_lectures(box)
    with two_macs(box) as (a, b, server):
        sign_in(a, EMAIL, *new())
        accurate(b.box, "2026-11-09 14.10 History", "History", turns=[turn(0, 4, "Kim's own lecture.", "Instructor")])
        own, b.key = b.lectures(), 8
        sign_in(b, OTHER, *new(8)[:3], "until 15 Upload")
        same(len(server.state(OTHER)["records"]), 0, "records that went up without a yes")
        b.open("until 15 Upload", "click Upload", *DONE)
        same(b.lectures(), own, "Mac B with an account of its own")
        same(len(a.lectures()), 3, "Mac A")
        expect(not {r["id"] for r in server.state(EMAIL)["records"]} & {r["id"] for r in server.state(OTHER)["records"]}, "two people share a record")
