"""Settings → Account and what decides when to sync (app/account_page.swift).

The server, the key and the engine are stand-ins inside the app (`UItestAccount`), so nothing here reaches a real server or
the Keychain. Every address, code and key is made up. The `account` steps are described in app/testbed/README.md.
"""
import hashlib
import json
import re
import shutil
import threading
import time
from contextlib import contextmanager

from bed import RESULTS, Box, case, expect, same
from fakes.account_server import AccountServer
from suites.lectures import LECTURES
from suites.ui import PANE_SIZES, click_through, faults, library, note, passed

EMAIL = "sam@example.com"


def recovery(n: int) -> str:
    """The recovery key of 32 bytes of n, which is what `key=n` and `account=n` stand for."""
    key = bytes([n]) * 32
    bits = "".join(f"{b:08b}" for b in key + hashlib.sha256(b"Lectern recovery key 1" + key).digest()[:3])
    text = "".join("0123456789ABCDEFGHJKMNPQRSTVWXYZ"[int(bits[i:i + 5], 2)] for i in range(0, len(bits), 5))
    return "-".join(text[i:i + 4] for i in range(0, len(text), 4))


KEY, KEY2 = recovery(1), recovery(2)
PART, PART2 = KEY.split("-")[2], KEY2.split("-")[2]      # the group that is asked for in tests
IN = [f"account set email={EMAIL} | key=1 | account=1"]       # signed in, with the key
AGREED = ["account start", "page Account", "until 5 Upload 3 lectures?", "click Upload", "until 5 Up to date"]
SHOTS = RESULTS / "ui"
QUICK = "account times 300 0.3 60 0.1"


def server(box: Box) -> None:
    (box.work / "account-server.json").write_text(json.dumps({"url": "http://127.0.0.1:9", "app_key": "made-up"}))


def run(box: Box, steps: list[str], known_server: bool = True, **kw) -> dict:
    if known_server:
        server(box)
    report = click_through(box, {"it": steps}, **kw)["it"]
    passed(report)
    return report


def acct(name: str, about: str, **kw):
    def add(fn):
        fn.__doc__ = about
        return case("account_page", name, **kw)(fn)
    return add


# ---------------------------------------------------------------- not there, and silent


@acct("no-server", "Without account-server.json there is no page, no menu line, no sentence in Factory reset, and nothing is asked.")
def no_server(box: Box):
    library(box)
    report = run(box, [*IN, "account start", "wait 500", "page General", "click Reset…", "dialog reset", "account reset-warning",
                       "page Lectures", "delete-everywhere none", "account asked"], known_server=False)
    expect("account" not in note(report, "dialog reset").lower(), f"Factory reset speaks of an account: {note(report, 'dialog reset')}")
    box.app("--selftest-status", box.out / "status", ok=None)
    said = box.out / "status" / "status.txt"
    expect(said.exists() and "[Integrations]" in said.read_text(), "the pages were not written down")
    expect("[Account]" not in said.read_text(), "Settings has the page")


@acct("damaged-server-file", "A server file that can't be read counts as none.")
def damaged_server_file(box: Box):
    (box.work / "account-server.json").write_text("{")
    run(box, [*IN, "account start", "wait 300", "account reset-warning", "account asked"], known_server=False)


@acct("no-account-no-request", "With a server and without an account nothing is asked of it: at launch, after a while, and when files change.")
def no_account_no_request(box: Box):
    library(box)
    run(box, ["account times 0.2 0.1 60 0.1", "account start", "page Account", "sees You don't need an account", "refute Sign out",
              f"shell touch '{box.transcripts}/Calculus/new'", "wait 1500", "click Continue…", "sees Your email address", "disabled Send code",
              "click Cancel", "page Lectures", "delete-everywhere none", "account asked"])


# ---------------------------------------------------------------- creating and signing in


def to_code(email: str = EMAIL) -> list[str]:
    return ["click Continue…", f"type Email address = {email}", "until 5 Enter the code"]


@acct("create", "A new account: address, code, the key shown once and checked, then the question before anything goes up.")
def create(box: Box):
    run(box, ["account start", "page Account", "click Continue…", "type Email address = sam", "sees That isn't a whole email address yet",
              f"type Email address = {EMAIL}", "until 5 Enter the code", f"sees {EMAIL}", f"account asked code for {EMAIL}",
              "type Six-digit code = 12345", "sees The code has six digits", "disabled Continue",
              "type Six-digit code = 123 456", "until 5 Save your recovery key", f"account asked sign in {EMAIL} 123456, forget key, hello",
              f"sees {KEY}", "sees nobody can read what is on the server", "sees the people who make Lectern",
              "click Copy", "sees Copied", "click Save…", "sees Saved as Lectern recovery key.txt", "click Print…",
              f"account asked copy {KEY}, print {KEY}",
              "click I saved it", "sees type the third group", f"refute {KEY}",
              f"type Part of the recovery key = {PART2}", "sees That isn't the same", "account asked",
              "click Show key again", f"sees {KEY}", "click I saved it", f"type Part of the recovery key = {PART.lower()}",
              "until 5 Upload 3 lectures?", "account asked hello, start, pass",
              "click Upload", "until 5 Up to date", "account asked pass"])
    saved = box.work / "Lectern recovery key.txt"
    expect(KEY in saved.read_text() and EMAIL in saved.read_text(), "the file has the key and the address")
    same(oct(saved.stat().st_mode & 0o777), "0o600", "who may read the file")


@acct("second-mac", "Another Mac asks for the key, and says at once when it has a typing mistake or is another account's.")
def second_mac(box: Box):
    run(box, ["account set account=1", "account start", "page Account", *to_code(),
              "type Six-digit code = 123456", "until 5 Enter your recovery key",
              f"account asked code for {EMAIL}, sign in {EMAIL} 123456, forget key, hello",
              "disabled Continue", f"type Recovery key = {KEY[:7]}u", "sees There is a typing mistake in the second group", "disabled Continue",
              f"type Recovery key = {KEY[:9]}", "refute There is a typing mistake", "sees 48 signs to go", "disabled Continue",
              f"type Recovery key = {KEY[:-1]}{'0' if KEY[-1] != '0' else '1'}", "sees There is a typing mistake in the key", "disabled Continue",
              f"type Recovery key = {KEY2}", "until 5 That is the key of another account", "account asked hello",
              f"type Recovery key = {KEY.lower().replace('-', ' ')}", "until 5 Upload 3 lectures?"])


@acct("left-halfway", "Leaving before the key is saved makes no account. The page says so and goes on from there.")
def left_halfway(box: Box):
    run(box, ["account start", "page Account", *to_code(), "type Six-digit code = 123456", "until 5 Save your recovery key",
              "page General", "page Account", f"sees {KEY}", "click Cancel", "sees Your account isn't finished",
              "click Continue…", "sees Save your recovery key", f"sees {KEY2}",
              f"account asked code for {EMAIL}, sign in {EMAIL} 123456, forget key, hello"])


@acct("codes", "A wrong code, too many tries and no network each have words of their own, and a new code can be asked for after a wait.")
def codes(box: Box):
    run(box, ["account times 300 1 2 1", "account start", "page Account", "click Continue…", "account set fail code for=offline",
              f"type Email address = {EMAIL}", "until 5 The server can't be reached", "sees Your email address",
              "account set fail code for=busy", "click Send code", "until 5 That was too often. Try again in 2 minutes", "click Send code",
              "until 5 Enter the code", "disabled Send a new code", "sees You can ask for a new code in",
              "type Six-digit code = 654321", "until 5 That code doesn't work", "sees too old",
              "account set fail sign in=busy", "type Six-digit code = 654321", "until 5 That was too often",
              "until 5 or ask for a new code", "enabled Send a new code",
              f"account asked code for {EMAIL}, code for {EMAIL}, code for {EMAIL}, sign in {EMAIL} 654321, sign in {EMAIL} 654321",
              "click Send a new code", "until 5 You can ask for a new code in", f"account asked code for {EMAIL}"])


@acct("look-after-sign-in-fails", "When only the look after a good code fails, the code counts, and the page goes on by itself.")
def look_after_sign_in_fails(box: Box):
    run(box, ["account start", "page Account", *to_code(), "account set fail hello=busy-short", "type Six-digit code = 123456",
              "until 5 Your account isn't finished", "refute Enter the code"])


@acct("other-mac-faster", "When another Mac made the key first, this one asks for that key and says that its own is of no use.")
def other_mac_faster(box: Box):
    run(box, ["account start", "page Account", *to_code(), "type Six-digit code = 123456", "until 5 Save your recovery key",
              "account set account=2", "click I saved it", f"type Part of the recovery key = {PART}",
              "until 5 Another Mac has set up this account", "sees Enter your recovery key",
              f"type Recovery key = {KEY2}", "until 5 Upload 3 lectures?"])


@acct("lost-key", "Starting again without the key says what is lost, asks, and changes the server only after the new key is saved.")
def lost_key(box: Box):
    run(box, [f"account set email={EMAIL} | account=2", "account start", "page Account", "until 5 This Mac needs your recovery key", "account asked hello",
              "click Enter key…", "click I lost my key…", "sees Do you still have a Mac that is signed in?", "sees deletes everything on the server",
              "click Start again with a new key", "dialog Delete everything on the server?", "sees If you lost your key",
              "answer Make a new key", "click Start again with a new key", f"sees {KEY}", "account asked",
              "click I saved it", f"type Part of the recovery key = {PART}", "until 5 Upload 3 lectures?",
              "account asked hello, start over, pass"])


@acct("lost-answer", "When the answer to a reset is lost, trying again finds that it was done and doesn't reset twice.")
def lost_answer(box: Box):
    run(box, [f"account set email={EMAIL} | account=2", "account start", "page Account", "until 5 This Mac needs your recovery key",
              "click Enter key…", "click I lost my key…", "answer Make a new key", "click Start again with a new key", "click I saved it",
              "account asked hello", "account set fail start over=offline", f"type Part of the recovery key = {PART}", "until 5 The server can't be reached",
              "account set account=1", "click Continue", "until 5 Upload 3 lectures?", "account asked hello, start over, hello, pass"])


# ---------------------------------------------------------------- before anything goes up


@acct("asks-first", "Nothing goes up before yes, not after a while or a change either. Yes is kept, until the account has another key.")
def asks_first(box: Box):
    library(box)
    run(box, [*IN, "account times 0.3 0.1 60 0.1", "account start", "page Account", "until 5 Upload 3 lectures?", "sees Nothing is uploaded until you say yes",
              "account asked pass", f"shell touch '{box.transcripts}/Calculus/new'", "wait 1200", "click Not now", "gone 5 Not now",
              "sees Upload 3 lectures?", "wait 600", "account asked", "page Lectures", "delete-everywhere none", "page Account",
              "click Upload", "until 5 Up to date", "account quit"])
    run(box, [*IN, "account set agreed=yes", "account start", "page Account", "until 5 Up to date", "refute Upload", "account asked pass",
              "account set account=2", "click Sync now", "until 5 The recovery key of this account was changed on another Mac",
              "account asked pass", "click Enter key…", f"type Recovery key = {KEY2}", "until 5 Upload 3 lectures?"])


@acct("another-account", "Another account gets nothing of the first one's: not its key, and not its yes.")
def another_account(box: Box):
    run(box, [*IN, *AGREED, "account set fail pass=signed-out", "click Sync now", "until 5 You are signed out of your account", "refute Show…",
              "account asked pass, pass, pass", "account set account=",
              "click Sign in…", "type Email address = kim@example.com", "until 5 Enter the code", "type Six-digit code = 123456",
              "until 5 Save your recovery key", "account asked code for kim@example.com, sign in kim@example.com 123456, forget key, hello"])


@acct("no-lectures-here", "A Mac without lectures is asked too, because word lists and settings would go up.")
def no_lectures_here(box: Box):
    run(box, [*IN, "account set lectures=0", "account start", "page Account", "until 5 Sync this Mac?", "sees New lectures, word lists and a few settings go to it from now on",
              "click Sync", "until 5 Up to date"])


# ---------------------------------------------------------------- when it looks


@acct("one-at-a-time", "Looks asked for during a pass are one more pass after it, never a second one beside it.")
def one_at_a_time(box: Box):
    run(box, [*IN, QUICK, *AGREED, "account asked pass, pass", "account set takes=1.5", "click Sync now", "until 5 You can go on working", "disabled Sync now",
              "account look", "account look", "account look", "wait 4500", "account asked pass, pass", "until 5 Up to date"])


@acct("file-change", "A changed lecture or word list is synced soon after, without a click.")
def file_change(box: Box):
    library(box)
    run(box, [*IN, QUICK, *AGREED, "wait 2500", "account set takes=0", "account asked-any", f"shell touch '{box.transcripts}/Calculus/new.json'",
              "wait 2500", "account asked pass", f"shell touch '{box.meetings}/Vocab/Calculus.txt'", "wait 2500", "account asked pass"])


@acct("every-few-minutes", "It looks again by itself after a while.")
def every_few_minutes(box: Box):
    run(box, [*IN, *AGREED, "account quit"])
    run(box, [*IN, "account set agreed=yes", "account times 3 5 60 1", "account start", "account asked pass", "account asked pass"])


@acct("recording", "No pass begins during a recording, one that runs stops, and it goes on when the recording is saved.")
def recording(box: Box):
    run(box, [*IN, "account times 1 5 60 0.1", *AGREED, "account set takes=30", "until 5 You can go on working", "account recording on",
              "until 5 Waiting for the recording", "wait 700", "account asked-any", "wait 2500", "account asked",
              "account set takes=0", "account recording off", "until 5 Up to date", "account asked pass"])


@acct("quit", "Quitting stops a pass at once, and nothing is asked after it.")
def quit_stops(box: Box):
    run(box, [*IN, *AGREED, "account set takes=30", "click Sync now", "until 5 You can go on working", "account quit", "wait 300",
              "account set takes=0", "account look", "wait 700", "account asked pass, pass, pass, pass stopped"])


# ---------------------------------------------------------------- what goes wrong


PROBLEMS = {"offline": "Your account can't be reached", "busy": "The server is busy and asked Lectern to wait", "not-allowed": "The server doesn't accept this Mac",
            "other": "The server did not answer as expected", "signed-out": "Sign in again to go on"}


@acct("problems", "Each thing that can go wrong has a sentence, says when it last worked, and Sync now gets over it.")
def problems(box: Box):
    steps = [*IN, *AGREED]
    for error, words in PROBLEMS.items():
        steps += [f"account set fail pass={error} | waiting=2", "click Sync now", f"until 5 {words}", "sees Last synced just now", "sees 2 changes"]
        if error != "signed-out":   # there it has to be Sign in…
            steps += ["click Sync now", "until 5 Up to date", f"refute {words}", "refute 2 changes"]
    run(box, [*steps, "refute Sync now", "enabled Sign in…"])


@acct("busy-waits", "When the server says wait, Lectern waits that long and then goes on by itself.")
def busy_waits(box: Box):
    run(box, [*IN, *AGREED, "account asked pass, pass", "account set fail pass=busy-short", "click Sync now",
              "until 5 The server is busy", "until 5 Up to date", "account asked pass, pass"])


@acct("note", "What happened in a pass, such as two versions that were kept, is said on the page until it was read.")
def says_note(box: Box):
    run(box, [*IN, "account set note=Two versions of a lecture were kept.", *AGREED, "sees Two versions of a lecture were kept.", "account asked-any",
              "click OK", "until 5 Up to date", "wait 300", "refute Two versions", "account asked pass"])


@acct("missing", "What was removed on this Mac only stays away, is said, and comes back when it is asked for.")
def missing(box: Box):
    run(box, [*IN, "account set missing=2", *AGREED, "sees 2 things of your account aren't on this Mac any more", "account asked-any",
              "click Bring back", "until 5 Up to date", "wait 300", "refute Removed on this Mac", "account asked bring back, pass"])


# ---------------------------------------------------------------- the key, export, leaving


@acct("show-key", "The key is shown only after Touch ID or the password, and is gone when the page is left.")
def show_key(box: Box):
    run(box, [*IN, *AGREED, "account asked pass, pass", "account set person=no", "click Show…", "wait 300", f"refute {KEY}",
              "account set person=yes", "click Show…", f"until 5 {KEY}", "account asked confirm person, confirm person",
              "page General", "page Account", f"refute {KEY}", "click Show…", f"until 5 {KEY}", "close", "page Account", f"refute {KEY}",
              "click Show…", f"until 5 {KEY}", "click Done", f"refute {KEY}"])


@acct("export", "Export writes into the folder that was picked, and says how many lectures and what could not be opened.")
def export(box: Box):
    run(box, [*IN, *AGREED, "account asked pass, pass", "click Export…", "until 5 Exported 3 lectures into",
              "wait 300", "account asked export, pass", "account set unreadable=2", "click Export…", "until 5 2 things on the server could not be opened",
              "account set fail export=offline", "click Export…", "until 5 The server can't be reached"])
    expect((box.work / "exported.txt").exists(), "nothing was written")


@acct("sign-out", "Signing out asks, says what stays and what waits, and forgets the key. Nothing is asked of the server after it.")
def sign_out(box: Box):
    library(box)
    before = sorted(str(p) for p in box.transcripts.rglob("*"))
    run(box, [*IN, *AGREED, "account set fail pass=not-allowed | waiting=2", "click Sync now", "until 5 2 changes",
              "click Sign out…", "dialog The lectures stay on this Mac", "sees Signed in on this Mac", "account asked pass, pass, pass",
              "account set fail forget key=other", "answer Sign out", "click Sign out…", "until 5 Keychain didn't let go of your key", "sees Signed in on this Mac",
              "wait 300", "account asked forget key", "click Sign out…", "dialog 2 changes of this Mac are not on the server yet. If this is your only Mac",
              "until 5 You don't need an account", "wait 200", "account asked forget key, sign out",
              "account times 0.2 0.1 60 0.1", "wait 800", "page Lectures", "delete-everywhere none", "account asked"])
    same(sorted(str(p) for p in box.transcripts.rglob("*")), before, "the lectures")


@acct("delete-account", "Deleting asks, offers the export, needs a new code, and says what stays and for how long.")
def delete_account(box: Box):
    run(box, [*IN, *AGREED, "account asked pass, pass", "click Delete…", "dialog The server's backups are gone after about a week",
              "account asked", "answer Export first…", "click Delete…", "until 5 Exported 3 lectures", "wait 300", "account asked export, pass",
              "answer Send code", "click Delete…", "until 5 Delete your account", f"sees {EMAIL}", "sees The lectures stay on this Mac",
              "type Six-digit code = 111111", "until 5 That code doesn't work", "account asked code for sam@example.com, sign in sam@example.com 111111",
              "type Six-digit code = 123456", "until 5 Your account is deleted", "sees after about a week", "sees Create an account or sign in", "wait 200",
              "account asked sign in sam@example.com 123456, delete account, sign out, forget account, forget key"])


@acct("delete-unconfirmed", "When the server doesn't confirm the deletion, Lectern never says that it is done, stops syncing, and still says so after a restart.")
def delete_unconfirmed(box: Box):
    first = run(box, [*IN, "account times 0.5 0.1 60 0.1", *AGREED, "answer Send code", "account set fail delete account=offline", "click Delete…", "until 5 Delete your account",
                      "type Six-digit code = 123456", "until 5 Not confirmed", "sees couldn't confirm that your account is deleted", "refute Your account is deleted, with",
                      "refute Sync now", "enabled Delete…", "enabled Keep account", "dump"])
    asked = run(box, [*IN, "account set agreed=yes", "account start", "page Account", "until 5 Not confirmed", "wait 500", "account asked", "refute Your account is deleted, with",
                      "answer Send code", "click Delete…", "until 5 Delete your account", "account set fail delete account=signed-out",
                      "type Six-digit code = 123456", "until 5 The account may be deleted already", "refute Your account is deleted, with",
                      "click Keep account", "until 5 Up to date", "refute Not confirmed"])
    expect(first["ok"] and asked["ok"], "both launches")


# ---------------------------------------------------------------- with the real client, key and engine


@contextmanager
def real_server(box: Box):
    """The account server of the test bed. Each code that it sends is written to code-1, code-2, …"""
    with AccountServer(box.root / "server") as server:
        (box.work / "account-server.json").write_text(json.dumps({"url": server.url, "app_key": server.app_key}))
        box.env["LECTERN_ACCOUNT_SECRETS"] = str(box.root / "secrets")
        done = threading.Event()

        def post():
            last, n = None, 0
            while not done.wait(0.05):
                code = server.code(EMAIL)
                if code and code != last:
                    n += 1
                    new = box.root / "code-new"
                    new.write_text(code)
                    new.rename(box.root / f"code-{n}")
                last = code
        thread = threading.Thread(target=post)
        thread.start()
        try:
            yield server
        finally:
            done.set()
            thread.join()


@acct("real-parts", "With the real client, key and engine: create, upload, export, restart, sign out, sign in with the key, and delete.", timeout=150)
def real_parts(box: Box):
    with real_server(box) as server:
        def calls():
            return [c["call"] for c in server.calls()]
        first = click_through(box, {"it": ["account real", "account start", "page Account", "wait 300", *to_code(), f"account code {box.root}/code-1", "until 9 Save your recovery key",
                                           f"sees {recovery(7)}", "click I saved it", f"type Part of the recovery key = {recovery(7).split('-')[2]}",
                                           "until 9 Upload 3 lectures?", "dump asked", "click Upload", "until 9 Up to date",
                                           "click Export…", "until 9 Exported 3 lectures into"]})["it"]
        passed(first)
        expect(calls().count("put") >= 3, f"the lectures did not go up: {calls()}")
        folders = [p for p in box.work.iterdir() if re.fullmatch(r"Lectern export .*", p.name)]
        same([sorted(p.name for p in f.glob("lecture-*.json")) for f in folders], [[f"lecture-{n}.json" for n in (1, 2, 3)]], "the export")
        body = json.dumps(server.state(EMAIL), default=str)
        expect("Lecture 1" not in body and recovery(7) not in body, "the server can read it")
        passed(click_through(box, {"it": ["account real", "account start", "page Account", "until 9 Up to date", "refute Upload", "answer Sign out", "click Sign out…",
                                          "until 9 You don't need an account", *to_code(), f"account code {box.root}/code-2", "until 9 Enter your recovery key",
                                          f"type Recovery key = {recovery(2)}", "until 9 That is the key of another account", f"type Recovery key = {recovery(7)}",
                                          "until 9 Up to date", "answer Send code", "click Delete…", "until 9 Delete your account",
                                          f"account code {box.root}/code-3", "until 9 Your account is deleted, with", "sees Create an account or sign in"]})["it"])
        expect("delete_account" in calls(), f"nothing was deleted: {calls()}")
        before = len(calls())
        passed(click_through(box, {"it": ["account real", "account times 0.3 0.1 60 0.1", "account start", "page Account", "wait 1200", "sees You don't need an account"]})["it"])
        same(len(calls()), before, "calls after the account is gone")
        same([p.name for p in (box.root / "secrets").iterdir() if p.stat().st_size], [], "secrets that stayed")


# ---------------------------------------------------------------- a lecture, and Factory reset


@acct("delete-everywhere", "Delete everywhere… is in a lecture's menu while an account is in use, says what the other Macs do, and then syncs.")
def delete_everywhere(box: Box):
    library(box)
    before = {p.name for p in box.transcripts.rglob("*.json")}
    report = run(box, [*IN, *AGREED, "account asked pass, pass", "page Lectures", "delete-everywhere 0", "dialog on your other Macs the next time they sync",
                       "account asked", f"rows {len(LECTURES)}", "answer Delete everywhere", "delete-everywhere 0", "wait 500", "refresh",
                       f"rows {len(LECTURES) - 1}", "page Account", "until 5 Up to date", "dump"])
    gone = before - {p.name for p in box.transcripts.rglob("*.json")}
    same(len(gone), 1, "lectures that were deleted")
    expect("Trash" in note(report, "dialog on your other Macs the next time they sync"), "the question doesn't say Trash")


@acct("delete-in-use", "A lecture that Lectern is working on is not deleted, and Lectern says so.")
def delete_in_use(box: Box):
    library(box)
    run(box, [*IN, *AGREED, "account set in-use=yes", "account asked pass, pass", "page Lectures", "answer Delete everywhere", "delete-everywhere 0",
              "dialog Lectern is working on it just now", "refresh", f"rows {len(LECTURES)}", "account asked"])


@acct("reset-during-a-pass", "A pass that runs when Lectern is reset ends, and nothing of the account comes back with it.")
def reset_during_a_pass(box: Box):
    run(box, [*IN, *AGREED, "account set takes=30 | waiting=2", "click Sync now", "until 5 You can go on working", "account asked pass, pass, pass", "page General",
              "answer Reset", "click Reset…", "wait 700", "account asked-all forget account, forget key, pass stopped, sign out", "page Account",
              "until 5 You don't need an account", "refute 2 changes"], timeout=90)


@acct("factory-reset", "Factory reset says that the account is signed out and the key forgotten, warns about the last Mac, and does it.")
def factory_reset(box: Box):
    library(box)
    run(box, [*IN, *AGREED, "account asked pass, pass", "page General", "click Reset…", "dialog signed out of your Lectern account and forgets its key",
              "account asked", "account reset-warning haven't saved the recovery key",
              "answer Reset", "click Reset…", "wait 500", "page Account", "until 5 You don't need an account"], timeout=90)


# ---------------------------------------------------------------- how it looks


STATES = {
    "none": "none",
    "needs-key": f"needs-key | email={EMAIL}",
    "unfinished": f"needs-key | email={EMAIL} | new",
    "asks": f"asks | email={EMAIL} | count=84 | used=12",
    "syncing": f"syncing | email={EMAIL} | checked=300 | used=12 | waiting=3",
    "working": f"working | email={EMAIL} | checked=300 | used=12",
    "missing": f"working | email={EMAIL} | checked=300 | used=12 | missing=2",
    "long": f"working | email=a.very.long.address.of.a.student@department.university.example.com | checked=300 | used=12 | missing=1 | note=Something was changed on two Macs at once. Both versions were kept, side by side.",
    "paused": f"paused | email={EMAIL} | checked=7200 | used=1000 | waiting=12 | says=The space of your account is full, so new lectures stay on this Mac only. Lectures that you delete everywhere make room.",
    "trouble": f"trouble | email={EMAIL} | checked=7200 | waiting=1 | says=The server can't be reached. Lectern tries again when this Mac is online.",
    "sign-in-again": f"paused | email={EMAIL} | checked=7200 | signin | says=The server no longer knows this sign-in. Sign in again to go on. Nothing on this Mac was changed.",
    "not-confirmed": f"paused | email={EMAIL} | deleting | says=Lectern couldn't confirm that your account is deleted. Nothing is synced until you try again or keep the account.",
}


def looks(size: str, dark: bool):
    def check(box: Box):
        shot = "picture-dark" if dark else "picture"
        steps = [f"account set email={EMAIL}", "account start", *(["appearance dark"] if dark else []), "page Account", f"resize {PANE_SIZES[size]}"]
        for name, status in STATES.items():
            steps += [f"account status {status}", f"audit {name}", f"{shot} {name}"]
        # The steps of signing in, with the made-up key.
        steps += ["account forget", "account set email=", "account start", "page Account", "click Continue…", "audit email", "picture email", f"type Email address = {EMAIL}",
                  "until 5 Enter the code", "type Six-digit code = 1", "audit code", "picture code", "type Six-digit code = 123456", "until 5 Save your recovery key",
                  "click Copy", "audit new-key", "picture new-key", "click I saved it", "audit confirm", "picture confirm", "type Part of the recovery key = no", "click Show key again",
                  "account set account=2", "click I saved it", f"type Part of the recovery key = {PART}", "until 5 Enter your recovery key", "audit enter-key", "picture enter-key",
                  "click I lost my key…", "audit lost", "picture lost"]
        report = run(box, [s.replace("picture ", f"{shot} ") for s in steps], timeout=120)
        found = {}
        for path in sorted(report["folder"].glob("*.audit.json")):
            audit = json.loads(path.read_text())
            same(audit["look"], "dark" if dark else "light", f"the look of {path.name}")
            if wrong := faults(path):
                found[path.name] = wrong
        same(found, {}, "layout faults")
        same(len(list(report["folder"].glob("*.audit.json"))), len(STATES) + 6, "pages looked at")
        keep(report, f"account-{size}{'-dark' if dark else ''}")
    return check


def keep(report: dict, name: str) -> None:
    """The pictures of the last run, beside those of the ui suite."""
    shutil.rmtree(SHOTS / name, ignore_errors=True)
    shutil.copytree(report["folder"], SHOTS / name)


for size in PANE_SIZES:
    acct(f"layout-{size}", "On every state and step no text is cut off, nothing overlaps or leaves the window, and every button has a name.", timeout=150)(looks(size, False))
acct("dark", "In dark mode every label of every state still stands out.", timeout=150)(looks("default", True))


@acct("comes-and-goes", "The pane is in the toolbar of Settings only while there is a server, and Settings doesn't stay on it without one.")
def comes_and_goes(box: Box):
    report = run(box, ["page General", "account start", "page Account", "sees You don't need an account", "resize 620x360", "account panes 7", "account status hidden", "sees Factory reset…", "dump"])
    same(json.loads((report["folder"] / "dump.dump.json").read_text())["windows"][0]["title"], "General", "the pane that shows")
