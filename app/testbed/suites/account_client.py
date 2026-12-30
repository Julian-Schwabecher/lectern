"""The optional account: the calls to the server, the sign-in, the keychain's stand-in, the key and sealed records.
The app does the steps a case gives it (accountClientSelftest in app/account_client.swift) and the server is
fakes/account_server.py. No case touches a keychain."""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import ssl
import subprocess
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

from bed import APP, CACHE, Box, case, expect, same
from fakes.account_server import AccountServer

ANNA, BEN = "anna@example.com", "ben@example.com"
FLAG = "--selftest-account-client"
_building = threading.Lock()


def program(box: Box) -> Path:
    """The app when it knows the flag. Until then a small program from the same files."""
    if FLAG in (APP / "main.swift").read_text(encoding="utf-8"):
        return box.binary
    files = [APP / f"account_{part}.swift" for part in ("types", "client", "crypto")]
    main = "import Foundation\nexit(accountClientSelftest(URL(fileURLWithPath: CommandLine.arguments[2])))\n"
    mark = hashlib.sha256(main.encode() + b"".join(f.read_bytes() for f in files)).hexdigest()[:16]
    folder = CACHE / f"account-client-{mark}"
    with _building:
        if not (folder / "test").exists():
            folder.mkdir(parents=True, exist_ok=True)
            (folder / "main.swift").write_text(main, encoding="utf-8")
            made = subprocess.run(["/usr/bin/swiftc", "-target", "arm64-apple-macos14.0", "-O", folder / "main.swift", *files, "-o", folder / "new"],
                                  capture_output=True, text=True)
            expect(made.returncode == 0, f"it does not compile: {made.stderr[-1500:]}")
            os.replace(folder / "new", folder / "test")
    return folder / "test"


class Mac:
    """One Mac with a sign-in of its own. `do` starts the app once and gives what came of each step: a value, or "error:about"."""

    def __init__(self, box: Box, server, name: str = "mac", **plan):
        self.box, self.folder = box, box.root / name
        self.plan = {"url": server.url, "app_key": server.app_key, **plan}
        self.folder.mkdir()

    def do(self, *steps, env: dict | None = None) -> list:
        (self.folder / "answers.json").unlink(missing_ok=True)
        (self.folder / "steps.json").write_text(json.dumps({**self.plan, "steps": steps}), encoding="utf-8")
        done = self.box.run([program(self.box), FLAG, self.folder], env=env)
        same(done.stdout + done.stderr, "", "what it prints")
        return [plain(a) for a in json.loads((self.folder / "answers.json").read_text(encoding="utf-8"))]

    def one(self, *step):
        return self.do(list(step))[0]

    def sign_in(self, server, email: str = ANNA) -> None:
        same(self.one("ask", email), True, "asking for a code")
        same(self.one("sign-in", email, server.code(email)), True, "signing in")

    @property
    def session(self) -> dict:
        return json.loads((self.folder / "secrets/account-session").read_text(encoding="utf-8"))


def plain(answer):
    if isinstance(answer, list):
        return [plain(a) for a in answer]
    if isinstance(answer, dict) and set(answer) == {"ok"}:
        return plain(answer["ok"])
    if isinstance(answer, dict) and "error" in answer:
        return f"error {answer['error']}" + (f" {answer['about']}" if "about" in answer else "")
    return answer


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


def rid(name: str) -> str:
    return hashlib.sha256(name.encode()).hexdigest()


def calls(server, *names: str) -> list:
    """[call, status] of these calls, or of all."""
    return [[c["call"], c["status"]] for c in server.calls() if not names or c["call"] in names]


OFFLINE, OUT, NOT_ALLOWED = "error offline", "error signedOut", "error notAllowed"
UNREADABLE = "error other The account server gave an answer that Lectern doesn't understand."
KEY = bytes(range(32))


# ---------------------------------------------------------------- the server


@case("account_client", "every-call", timeout=300)
def every_call(box: Box):
    "Sign in, start, save, read, change, delete, reset and delete the account: each call says what the server says."
    with AccountServer(box.root / "server") as server:
        mac = Mac(box, server)
        same(mac.do(["person"], ["hello"]), [None, OUT], "before signing in")
        same(calls(server), [], "calls without a sign-in")
        mac.sign_in(server)
        me = mac.one("person")
        same(me["email"], ANNA, "who is signed in, after a new start")
        nothing = {"protocol": 1, "epoch": None, "key_check": None, "last_seq": 0, "bytes_used": 0, "bytes_allowed": 1 << 30}
        check = bytes(range(100))     # long enough for a line break in the server's base64
        hello, epoch, exists, after = mac.do(["hello"], ["start", b64(check)], ["start", b64(b"other")], ["hello"])
        same((hello, exists), (nothing, None), "a new account, and starting it twice")
        same(after, {**nothing, "epoch": epoch, "key_check": b64(check)}, "hello after the start")

        a, b, w = rid("a"), rid("b"), [str(uuid.uuid4()) for _ in range(5)]
        body = os.urandom(300)
        same(mac.do(["put", epoch, a, 0, w[0], b64(body)], ["put", epoch, b, 0, w[1], b64(b"b1")],
                    ["put", epoch, a, 1, w[2], b64(body[::-1])], ["put", epoch, a, 1, w[3], b64(b"late")],
                    ["put", epoch, a, 1, w[2], b64(body[::-1])], ["put", epoch, rid("c"), 4, w[3], b64(b"c")],
                    ["put", epoch, b, 1, w[4], None]),
             [["saved", 1, 1], ["saved", 1, 2], ["saved", 2, 3], ["conflict", 2], ["saved", 2, 3], ["conflict", 0], ["saved", 2, 4]], "put")
        first = {"id": a, "rev": 2, "seq": 3, "write_id": w[2], "deleted": False, "body": b64(body[::-1])}
        second = {"id": b, "rev": 2, "seq": 4, "write_id": w[4], "deleted": True, "body": None}
        same(mac.do(["changes", epoch, 0, 1], ["changes", epoch, 3, 10], ["changes", epoch, 4, 10]),
             [{"more": True, "records": [first]}, {"more": False, "records": [second]}, {"more": False, "records": []}], "changes")
        new = mac.one("reset", epoch, b64(b"new"))
        expect(isinstance(new, str) and new != epoch, f"the new epoch: {new}")
        wrong = "error wrongEpoch"
        same(mac.do(["put", epoch, a, 0, w[0], b64(b"x")], ["changes", epoch, 0, 9], ["reset", epoch, b64(b"y")], ["changes", new, 0, 9]),
             [wrong, wrong, wrong, {"more": False, "records": []}], "the old epoch")
        server.limits(bytes_allowed=5000, record_bytes=4000)
        same(mac.do(["put", new, a, 0, w[0], b64(bytes(4001))], ["put", new, a, 0, w[0], b64(bytes(4000))], ["put", new, b, 0, w[1], b64(bytes(1001))]),
             ["error tooBig", ["saved", 1, 1], "error full"], "limits")
        same(mac.do(["delete-account"], ["person"], ["hello"]), [True, None, OUT], "after deleting the account")
        same(server.state(ANNA)["records"], [], "what the server still has")
        mac.sign_in(server)
        expect(mac.one("person")["id"] != me["id"], "the same address is a new person after deleting")


@case("account_client", "largest-record", timeout=300)
def largest(box: Box):
    "A record of 8 MiB goes there and back, and two of them come one at a time."
    with AccountServer(box.root / "server") as server:
        mac = Mac(box, server)
        mac.sign_in(server)
        epoch = mac.one("start", b64(b"check"))
        w = [str(uuid.uuid4()) for _ in range(3)]
        same(mac.do(["put", epoch, rid("1"), 0, w[0], 8 << 20], ["put", epoch, rid("2"), 0, w[1], 8 << 20], ["put", epoch, rid("3"), 0, w[2], (8 << 20) + 1]),
             [["saved", 1, 1], ["saved", 1, 2], "error tooBig"], "put")
        one, two = mac.do(["changes", epoch, 0, 100], ["changes", epoch, 1, 100])
        same([(c["more"], [r["body"] for r in c["records"]]) for c in (one, two)],
             [(True, ["8388608 bytes"]), (False, ["8388608 bytes"])], "changes")


@case("account_client", "codes", timeout=300)
def codes(box: Box):
    "A code is taken as people type it. A wrong, used or incomplete one is wrongCode, and an incomplete one isn't sent."
    with AccountServer(box.root / "server") as server:
        mac = Mac(box, server)
        same(mac.do(["ask", f"  {ANNA}\n"], ["ask", "nobody"]), [True, "error other The server doesn't take this email address."], "asking")
        code = server.code(ANNA)
        other = f"{(int(code) + 1) % 1000000:06}"
        server.forget_calls()
        same(mac.do(["sign-in", ANNA, ""], ["sign-in", ANNA, code[:5]], ["sign-in", ANNA, code + "1"], ["sign-in", ANNA, "12345x"]),
             ["error wrongCode"] * 4, "no six digits")
        same(calls(server), [], "calls for these")
        same(mac.do(["sign-in", ANNA, other], ["person"], ["sign-in", ANNA, f" {code[:3]} {code[3:]}\n"], ["sign-in", ANNA, code]),
             ["error wrongCode", None, True, "error wrongCode"], "wrong, right, used")
        same(mac.one("person")["email"], ANNA, "a wrong code later signs nobody out")
        for on, step in (("otp", ["ask", ANNA]), ("verify", ["sign-in", ANNA, "123456"])):
            for kind, seconds, want in (("429", 7, "error busy 7"), ("429", 0, "error busy 60"), ("403", 0, NOT_ALLOWED), ("no_answer_before", 0, OFFLINE),
                                        ("garbage", 0, True if on == "otp" else OFFLINE)):
                server.fault(on, kind, seconds=seconds)
                same(mac.one(*step), want, f"{on} with {kind}")
        same(Mac(box, server, "stranger", app_key="wrong").do(["ask", ANNA], ["sign-in", ANNA, "123456"]), [NOT_ALLOWED] * 2, "a wrong app key")


@case("account_client", "faults", timeout=300)
def faults(box: Box):
    "Each way a call can fail is the error the contract has for it, and never another kind of error."
    with AccountServer(box.root / "server") as server:
        mac = Mac(box, server, patience=1)
        mac.sign_in(server)
        epoch = mac.one("start", b64(b"check"))
        w = str(uuid.uuid4())
        put, get = ["put", epoch, rid("a"), 0, w, b64(b"a" * 500)], ["changes", epoch, 0, 9]
        for kind, seconds, want in (("no_answer_before", 0, OFFLINE), ("cut", 0, OFFLINE), ("slow", 3, OFFLINE), ("garbage", 0, OFFLINE),
                                    ("429", 30, "error busy 30"), ("429", 0, "error busy 60"), ("503", 0, "error busy 60"), ("502", 0, "error busy 60"),
                                    ("500", 0, "error other The account server answered with error 500."), ("403", 0, NOT_ALLOWED),
                                    ("wrong_epoch", 0, "error wrongEpoch")):
            server.fault("changes", kind, seconds=seconds)
            broken, then = mac.do(get, get)
            same(broken, want, f"changes with {kind} {seconds}")
            same(then, {"more": False, "records": []}, f"the next changes after {kind}")
        for kind, want in (("conflict", ["conflict", 0]), ("full", "error full"), ("too_big", "error tooBig")):
            server.fault("put", kind)
            same(mac.one(*put), want, f"put with {kind}")
        same(server.state(ANNA)["records"], [], "what these left on the server")
        server.fault("put", "no_answer_after")
        same(mac.do(put, put, get)[:2], [OFFLINE, ["saved", 1, 1]], "the answer got lost, and the same call again")
        same(len(server.state(ANNA)["records"]), 1, "records after that")
        gone = Mac(box, server, "gone")
    same(gone.do(["ask", ANNA]), [OFFLINE], "no server at all")


@case("account_client", "answers-that-make-no-sense", timeout=300)
def nonsense(box: Box):
    "An answer that would make the Mac miss a record or ask forever is refused. One broken record doesn't hold up the others."
    record = {"id": rid("a"), "rev": 1, "seq": 5, "write_id": "w", "deleted": False, "body": "YQ=="}
    says = []

    class Odd(BaseHTTPRequestHandler):
        def do_POST(self):
            self.rfile.read(int(self.headers["Content-Length"]))
            tokens = {"access_token": "a", "refresh_token": "r", "expires_in": 3600, "user": {"id": "u", "email": ANNA}}
            data = json.dumps(tokens if "/auth/" in self.path else says[-1]).encode()
            self.send_response(200)
            self.send_header("Set-Cookie", "odd=cookie-of-the-server; Max-Age=9999")
            self.send_header("Cache-Control", "max-age=9999")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            seen.append(dict(self.headers))

        def log_message(self, *_):
            pass

    seen: list[dict] = []
    server = HTTPServer(("127.0.0.1", 0), Odd)
    server.url, server.app_key = f"http://127.0.0.1:{server.server_port}", "k"
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        mac = Mac(box, server)
        same(mac.one("sign-in", ANNA, "123456"), True, "signing in")
        ok = {"status": "ok", "more": False}
        for name, answer in {"an old seq": {**ok, "records": [{**record, "seq": 4}]}, "out of order": {**ok, "records": [record, {**record, "seq": 5}]},
                             "more of nothing": {"status": "ok", "more": True, "records": []}, "another status": {**ok, "status": "fine", "records": []},
                             "no records": ok, "a list": [], "rev 0": {**ok, "records": [{**record, "rev": 0}]},
                             "a rev near the end": {**ok, "records": [{**record, "rev": 2**63 - 1}]}, "a seq near the end": {**ok, "records": [{**record, "seq": 2**63 - 1}]}, "a word": "ok"}.items():
            says.append(answer)
            same(mac.one("changes", "e", 4, 9), UNREADABLE, name)
        says.append({**ok, "records": [{**record, "body": None}, {**record, "seq": 6, "body": "?"}, {**record, "seq": 7}]})
        same([r["body"] for r in mac.one("changes", "e", 4, 9)["records"]], ["", "", "YQ=="], "bodies, broken ones as empty")
        for headers in seen:
            same((headers["User-Agent"], headers["Accept-Language"], headers.get("Cookie")), ("Lectern", "en", None), "what the headers tell about the Mac")
    finally:
        server.shutdown()
        server.server_close()


@case("account_client", "where-it-connects", timeout=300)
def where(box: Box):
    "Only https, except to this Mac. A redirect is not followed, and a certificate nobody vouches for gets nothing."
    with AccountServer(box.root / "server") as server, AccountServer(box.root / "elsewhere") as elsewhere:
        https = "error other The address of the account server has to begin with https."
        for i, (url, want) in enumerate({"http://example.com": https, "http://127.0.0.1.example.com": https, "http://localhost.example.com": https,
                                         "ftp://127.0.0.1": https, "file:///etc": https, "": https,
                                         "https://a:b@example.com": "error other The address of the account server has more in it than an address.",
                                         server.url.replace("127.0.0.1", "localhost"): True, server.url + "/": True}.items()):
            same(Mac(box, server, f"address-{i}", url=url).one("ask", ANNA), want, url)
        mac = Mac(box, server)
        mac.sign_in(server)
        for on, step in (("hello", ["hello"]), ("otp", ["ask", ANNA])):
            server.fault(on, "redirect", to=f"{elsewhere.url}/rest/v1/rpc/hello")
            same(mac.one(*step), "error other The account server sent Lectern to another address.", f"{on} redirected")
        same(calls(elsewhere), [], "what the other address got")

        box.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem", "-days", "2",
                 "-subj", "/CN=localhost"])
        got = []

        class Seen(BaseHTTPRequestHandler):
            def do_POST(self):
                got.append(self.path)

            def log_message(self, *_):
                pass

        class Quiet(HTTPServer):
            def handle_error(self, *_):
                pass

        false = Quiet(("127.0.0.1", 0), Seen)
        how = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        how.load_cert_chain(box.root / "cert.pem", box.root / "key.pem")
        false.socket = how.wrap_socket(false.socket, server_side=True)
        threading.Thread(target=false.serve_forever, daemon=True).start()
        same(Mac(box, server, "tls", url=f"https://localhost:{false.server_port}").one("ask", ANNA),
             "error other The connection to the account server isn't secure.", "a certificate of its own making")
        false.shutdown()
        false.server_close()
        same(got, [], "what it got")


# ---------------------------------------------------------------- tokens


@case("account_client", "refresh-once", timeout=300)
def refresh_once(box: Box):
    "When the access token has run out, many calls at once get one new pair between them, and all succeed."
    with AccountServer(box.root / "server") as server:
        mac = Mac(box, server)
        mac.sign_in(server)
        old = mac.session
        server.expire(ANNA)
        server.forget_calls()
        server.fault("token", "slow", seconds=0.5)
        answers = mac.one("together", 12, "hello")
        same([a.get("protocol") if isinstance(a, dict) else a for a in answers], [1] * 12, "twelve calls at once")
        same(calls(server, "token"), [["token", 200]], "refreshes")
        expect(mac.session["refresh"] != old["refresh"], "the new tokens are not kept")
        same(mac.one("hello")["protocol"], 1, "after a new start")
        same(len(calls(server, "token")), 1, "refreshes after a new start")


@case("account_client", "refresh-early", timeout=300)
def refresh_early(box: Box):
    "A token that is about to run out is renewed before the call, so the server never sees an old one."
    with AccountServer(box.root / "server", access_seconds=2) as server:
        mac = Mac(box, server)
        mac.sign_in(server)
        server.forget_calls()
        same([a["protocol"] for a in mac.do(["wait", 1300], ["hello"], ["wait", 1300], ["hello"])[1::2]], [1, 1], "calls")
        same([c for c, _ in calls(server)], ["token", "hello"] * 2, "what was called")
        same({s for _, s in calls(server)}, {200}, "how it went")


@case("account_client", "refresh-interrupted", timeout=300)
def refresh_interrupted(box: Box):
    "Lost answers, a kill in the middle and a keychain that won't save: the person stays signed in."
    with AccountServer(box.root / "server") as server:
        mac = Mac(box, server)
        mac.sign_in(server)
        for kind in ("no_answer_after", "no_answer_before", "cut"):
            server.expire(ANNA)
            server.fault("token", kind)
            broken, then = mac.do(["hello"], ["hello"])
            same((broken, then["protocol"]), (OFFLINE, 1), f"a refresh with {kind}, and the next call")
        for kind, want in (("429", "error busy 9"), ("503", "error busy 9"), ("403", NOT_ALLOWED), ("500", "error other The account server answered with error 500.")):
            server.expire(ANNA)
            server.fault("token", kind, seconds=9)
            broken, then = mac.do(["hello"], ["hello"])
            expect(broken == want or kind == "503" and broken == "error busy 60", f"a refresh with {kind}: {broken}")
            same(then["protocol"], 1, f"the call after {kind}")

        # Killed after the server has handed out a new pair and before the Mac has it.
        server.expire(ANNA)
        before = mac.session
        server.fault("hello", "slow", seconds=20, skip=1)
        (mac.folder / "steps.json").write_text(json.dumps({**mac.plan, "steps": [["hello"]]}), encoding="utf-8")
        kept = (mac.folder / "secrets/account-session").read_bytes()
        running = box.start([program(box), FLAG, mac.folder])
        box.until("the refresh was not made", lambda: mac.session["refresh"] != before["refresh"])
        box.stop(running)
        server.clear()
        (mac.folder / "secrets/account-session").write_bytes(kept)   # as if the kill had come before it was saved
        same(mac.one("hello")["protocol"], 1, "after a kill, with the tokens from before")

        # The keychain refuses for a while: the new tokens work meanwhile, and are saved as soon as it lets them.
        server.expire(ANNA)
        old, locked = mac.session["refresh"], mac.folder / "locked"
        server.forget_calls()
        server.fault("token", "slow", seconds=0.5)

        def lock_and_open():
            box.until("no refresh was begun", lambda: calls(server, "token"))
            locked.touch()
            box.until("no refresh", lambda: ["hello", 200] in calls(server, "hello"))
            locked.unlink()
        keychain = threading.Thread(target=lock_and_open)
        keychain.start()
        answers = mac.do(["hello"], ["wait", 1000], ["hello"])
        keychain.join()
        same((answers[0]["protocol"], answers[2]["protocol"]), (1, 1), "calls while the keychain refuses, and after")
        expect(mac.session["refresh"] != old, "the tokens were never saved")
        same(len(calls(server, "token")), 1, "refreshes")
        locked.touch()
        same(mac.do(["person"], ["hello"]), ["error other locked"] * 2, "a keychain that can't be read is not the same as signed out")


@case("account_client", "signed-out", timeout=300)
def signed_out(box: Box):
    "Signing out forgets the tokens in any case, and only this Mac's. A sign-in the server has ended is signedOut."
    with AccountServer(box.root / "server") as server:
        mac, other, third = Mac(box, server), Mac(box, server, "other"), Mac(box, server, "third")
        for m in (mac, other, third):
            m.sign_in(server)
        same(server.state(ANNA)["sessions"], 3, "sessions")
        file = mac.folder / "secrets/account-session"
        same(mac.do(["sign-out"], ["person"], ["hello"], ["sign-out"]), [True, None, OUT, True], "signing out")
        same((file.exists(), server.state(ANNA)["sessions"]), (False, 2), "the tokens, and the sessions of the others")
        same(other.one("hello")["protocol"], 1, "the other Mac")

        server.expire(ANNA)      # it takes a new token to say goodbye
        same(other.do(["sign-out"], ["person"]), [True, None], "signing out with an old token")
        same(server.state(ANNA)["sessions"], 1, "sessions then")

        server.fault("logout", "no_answer_before")
        same(third.do(["sign-out"], ["person"]), [True, None], "signing out offline")
        same((third.folder / "secrets/account-session").exists(), False, "its tokens")

        mac.sign_in(server)
        server.end_sessions(ANNA)
        same(mac.do(["hello"], ["person"]), [OUT, None], "a session the server has ended")
        same(file.exists(), False, "its tokens")

        # Signed out while a refresh is under way: its answer must not sign the person in again.
        mac.sign_in(server)
        server.expire(ANNA)
        server.fault("token", "slow", seconds=1)
        same(mac.do(["during", 300, ["hello"], ["sign-out"]], ["person"])[1], None, "signing out during a refresh")
        same(file.exists(), False, "the tokens after that")

        mac.sign_in(server, ANNA)
        mac.sign_in(server, BEN)
        same(mac.one("person")["email"], BEN, "signing in as someone else")

        # 401 that a new token doesn't cure
        server.fault("hello", "401", times=2)
        same(mac.do(["hello"], ["person"])[0], OUT, "401 twice")
        same(mac.one("hello")["protocol"], 1, "and when the server takes it again")


@case("account_client", "cancelled", timeout=300)
def cancelled(box: Box):
    "A call that is cancelled ends at once with an AccountError, and one that waits for the same refresh still gets its answer."
    with AccountServer(box.root / "server") as server:
        mac = Mac(box, server)
        mac.sign_in(server)
        server.fault("hello", "slow", seconds=5)
        started = time.monotonic()
        same(mac.one("during", 300, ["hello"], ["cancel"])[0], OFFLINE, "a cancelled call")
        expect(time.monotonic() - started < 4.5, "it waited for the server")
        server.expire(ANNA)
        server.fault("token", "slow", seconds=1)
        same(mac.do(["during", 300, ["hello"], ["cancel"]], ["hello"])[1]["protocol"], 1, "after a cancelled refresh")


@case("account_client", "leaves-nothing-behind", timeout=300)
def nothing_behind(box: Box):
    "Tokens and the key are in the keychain's stand-in only: no cache, cookie or log has them, or the address, and errors don't either."
    with AccountServer(box.root / "server") as server:
        mac = Mac(box, server)
        mac.sign_in(server)
        code = server.code(ANNA)
        epoch = mac.one("start", b64(b"check"))
        mac.do(["put", epoch, rid("a"), 0, str(uuid.uuid4()), b64(b"some sealed words")], ["changes", epoch, 0, 9], ["keep-key", b64(KEY)])
        session = mac.session
        same(mac.one("kept-key"), b64(KEY), "the key after a new start")
        same(sorted(box.files(mac.folder / "secrets")), ["account-key", "account-session"], "what is kept")
        for name in ("account-key", "account-session"):
            same(oct((mac.folder / "secrets" / name).stat().st_mode & 0o777), "0o600", f"who may read {name}")
        (mac.folder / "steps.json").unlink()
        (mac.folder / "answers.json").unlink()
        secret = [session["access"], session["refresh"], ANNA, b64(KEY), b64(b"some sealed words")] + ([code] if code else [])
        for file in box.root.rglob("*"):
            if file.is_file() and not {"server", "secrets"} & set(file.relative_to(box.root).parts):
                text = file.read_bytes()
                for s in secret:
                    expect(s.encode() not in text, f"{file.relative_to(box.root)} has something of the sign-in in it")
        same(mac.do(["which-secrets"], env={"LECTERN_ACCOUNT_SECRETS": None}), ["AccountMemorySecrets"], "what a test gets instead of the keychain")
        same(mac.do(["which-secrets"], env={"LECTERN_ACCOUNT_SECRETS": box.root / "x"}), ["AccountFolderSecrets"], "with a folder")


@case("account_client", "retry-after", timeout=300)
def retry_after(box: Box):
    "Retry-After as seconds or as a date, never less than a second or more than a day."
    with AccountServer(box.root / "server") as server:
        dates = [formatdate(time.time() + s, usegmt=True) for s in (120, -50)]
        got = Mac(box, server).do(*(["retry-after", t] for t in ("5", " 0 ", "-3", "1e99", "nan", "soon", "", *dates)))
        same(got[:7] + got[8:], [5, 1, 1, 86400, None, None, None, 1], "waits")
        expect(100 <= got[7] <= 121, f"a date in two minutes: {got[7]}")


# ---------------------------------------------------------------- the key


# Made once with Node's crypto from the description at the top of account_crypto.swift, not with the app: words "Calculus", rev 3.
# When one of these has to change, everything people have on the server can no longer be read.
SHORT = ("ASIiIiIiIiIiIiIiIpnA8vttRehfNbLgdVOaj7vs+mgolFi9+htv9wdY6+Vwxx7zmDfqChP3TfqFr/v6ETMzMzMzMzMzMzMzM4SDUkajknUs78PJC85Oj0x16jVPqK3s2JQvK7+B0qhr"
         "+Wc7spSCzTUZnY8gyDrNoiTalyPXMRt7D656wySRpz59ERbCzyayfpon611yd1boK33k9mYHAqYMjMOmzvwrjysf2PdkmYRz1kYrgrxhm8Tu9TsVWB9hPuicnEqf2w==")
PACKED = ("ASIiIiIiIiIiIiIiIpnA8vttRehfNbLgdVOaj7vs+mgolFi9+htv9wdY6+Vwxx7zmDfqChP3TfqFr/v6ETMzMzMzMzMzMzMzM4WDUkTTf/4duDjbfaN4GKSry61RsCye9vw5y+T3tqUA"
          "XlowD5cnLNlNNGWjbY77Wx+B9xOQ0oAc2Rg70AjxWQEB3D6iqIcDpHiiBGRYnxl1YQCyK1uQHF6ptqsVuCx7FxNixdx4Rw3Eqs5KcrUOBVtauLj7FZFbh03wpQ==")
CALCULUS = {"kind": "words", "id": "Calculus", "fields": {"title": '"A/B"'}, "text": "epsilon\n", "rank": 0, "format": 1}


def derived(what: str) -> bytes:
    """HKDF-SHA256 for 32 bytes, RFC 5869."""
    first = hmac.new(b"Lectern account 1", KEY, hashlib.sha256).digest()
    return hmac.new(first, what.encode() + b"\x01", hashlib.sha256).digest()


def recovery_text(key: bytes) -> str:
    bits = int.from_bytes(key + hashlib.sha256(b"Lectern recovery key 1" + key).digest()[:3], "big")
    letters = "".join("0123456789ABCDEFGHJKMNPQRSTVWXYZ"[bits >> 5 * i & 31] for i in reversed(range(56)))
    return "-".join(letters[i:i + 4] for i in range(0, 56, 4))


class Nowhere:
    url, app_key = "http://127.0.0.1:9", "none"


@case("account_client", "format", timeout=300)
def fixed_format(box: Box):
    "The format can't change unnoticed: ids, the key check, the recovery key and sealed records are what others compute, and old records open."
    mac, key = Mac(box, Nowhere), b64(KEY)
    same(mac.do(["record-id", key, CALCULUS], ["key-check", key], ["recovery", key]),
         [hmac.new(derived("ids"), b"words\0Calculus", hashlib.sha256).hexdigest(), b64(hmac.new(derived("key check"), b"Lectern", hashlib.sha256).digest()),
          recovery_text(KEY)], "id, key check, recovery key")
    rid_ = mac.one("record-id", key, CALCULUS)
    long = {**CALCULUS, "text": "derivative\n" * 40, "rank": 2}
    same(mac.do(["open", key, SHORT, rid_, 3], ["open", key, PACKED, rid_, 3]), [CALCULUS, long], "records from before")
    same(mac.one("seal-fixed", key, CALCULUS, 3), SHORT, "the same record sealed now")
    # é as one letter or as two is one class. Kinds are kept apart.
    ids = mac.do(*(["record-id", key, {"kind": k, "id": n}] for k, n in (("words", "Caf\u00e9"), ("words", "Cafe\u0301"), ("words", "Cafe"), ("lecture", "Caf\u00e9"))))
    same((ids[0] == ids[1], len(set(ids))), (True, 3), "ids")


@case("account_client", "sealing", timeout=300)
def sealing(box: Box):
    "Everything comes back as it was, two seals of one thing differ, and a record opens only with its key, id and rev, whole and unchanged."
    mac, key, other = Mac(box, Nowhere), b64(KEY), b64(bytes(32))
    lecture = {"kind": "lecture", "id": "2026-11-04 14.10 Prüfung ∑", "format": 1, "rank": 3,
               "fields": {"name": '"Limits \\/ \\u00e9"', "marks": "[]"}, "text": json.dumps({"words": ["limit"] * 20000})}
    for item in (lecture, {**lecture, "text": None}, {**lecture, "text": ""}, {"kind": "settings", "id": "main", "format": 1, "rank": 0, "fields": {}, "text": None}):
        name = mac.one("record-id", key, item)
        one, two = mac.do(["seal", key, item, 7], ["seal", key, item, 7])
        expect(one != two, "two seals are the same")
        same(mac.one("open", key, one, name, 7), item, "opened again")
    big = mac.one("seal", key, lecture, 7)
    expect(len(big) < 3000, f"not compressed: {len(big)}")
    expect(b"limit" not in base64.b64decode(big), "readable")

    name = mac.one("record-id", key, CALCULUS)
    body = base64.b64decode(mac.one("seal", key, CALCULUS, 7))
    damaged = "error damaged"
    wrong = [["open", other, b64(body), name, 7], ["open", key, b64(body), name, 8], ["open", key, b64(body), rid("x"), 7], ["open", key, "", name, 7]]
    wrong += [["open", key, b64(body[:n]), name, 7] for n in (1, 60, 61, 62, 80, len(body) - 1)]
    wrong += [["open", key, b64(body[:i] + bytes([body[i] ^ 1]) + body[i + 1:]), name, 7] for i in range(1, len(body), 5)]
    wrong += [["open", key, b64(b"\0" + body[1:]), name, 7]]
    same(set(mac.do(*wrong)), {damaged}, "with another key, rev or id, cut or changed")
    same(mac.one("open", key, b64(b"\x02" + body[1:]), name, 7), "error newer", "a newer layout")
    same(mac.one("open", key, mac.one("seal", key, {**CALCULUS, "format": 2}, 7), name, 7), "error newer", "a newer format")


@case("account_client", "unpacking", timeout=300)
def unpacking(box: Box):
    "What is inside is not trusted either: a few bytes that unpack to gigabytes, wrong lengths, and a thing under another's id."
    import zlib
    mac, key = Mac(box, Nowhere), b64(KEY)
    name = mac.one("record-id", key, CALCULUS)

    def whole(header: object, text: bytes = b"") -> bytes:
        h = json.dumps(header).encode()
        return len(h).to_bytes(4, "big") + h + text

    def deflated(data: bytes) -> bytes:
        z = zlib.compressobj(9, zlib.DEFLATED, -15)
        return z.compress(data) + z.flush()

    def opened(contents: bytes):
        sealed, = mac.do(["seal-contents", key, b64(contents), CALCULUS, 1])
        return mac.one("open", key, sealed, name, 1)

    header = {"format": 1, "kind": "words", "id": "Calculus", "fields": {}, "rank": 0, "text": True}
    good = whole(header, b"epsilon\n")
    size = lambda n: n.to_bytes(4, "big")
    same(opened(b"\0" + size(len(good)) + good), {**CALCULUS, "fields": {}}, "made here, as it is")
    same(opened(b"\1" + size(len(good)) + deflated(good)), {**CALCULUS, "fields": {}}, "made here, compressed")
    bomb = deflated(bytes(200 << 20))
    for what, contents in {"more than allowed": b"\1" + size(200 << 20) + bomb, "more than it says": b"\1" + size(5000) + bomb,
                           "less than it says": b"\1" + size(len(good) + 1) + deflated(good), "nothing": b"", "only a start": b"\0" + size(9),
                           "a header longer than the record": b"\0" + size(8) + size(900) + b"abcd",
                           "another's id": b"\0" + (lambda w: size(len(w)) + w)(whole({**header, "id": "Physics"})),
                           "an unknown kind": b"\0" + (lambda w: size(len(w)) + w)(whole({**header, "kind": "audio"})),
                           "a text that isn't meant to be there": b"\0" + (lambda w: size(len(w)) + w)(whole({**header, "text": False}, b"x")),
                           "no JSON": b"\0" + size(8) + size(4) + b"abcd"}.items():
        same(opened(contents), "error damaged", what)
    newer = whole({"format": 9, "something": ["else"]})
    same(opened(b"\0" + size(len(newer)) + newer), "error newer", "a newer header this app can't read")
    same(opened(b"\7" + size(len(good)) + good), "error newer", "another compression")
    same(mac.one("too-much", key, CALCULUS), "error tooBig", "sealing more than can be opened")


@case("account_client", "recovery-key", timeout=300)
def recovery_key(box: Box):
    "The recovery key is read as people type it, and a typing mistake is noticed and named without trying the key."
    mac, key = Mac(box, Nowhere), b64(KEY)
    made = mac.do(["new-key"], ["new-key"])
    expect(made[0][0] != made[1][0] and len(base64.b64decode(made[0][0])) == 32, "two new keys")
    for new, text in made:
        same((text, mac.one("typed", text)), (recovery_text(base64.b64decode(new)), new), "a new key and its text")
    text = recovery_text(KEY)
    bare = text.replace("-", "")
    ways = [text, bare, text.lower(), text.replace("-", " "), f"  {text[:34]}\n{text[34:]}\n", text.replace("-", "–"), text.replace("-", "\u2011\u200b"),
            text.replace("0", "O").replace("1", "l"), text.replace("0", "o").replace("1", "I")]
    same(set(mac.do(*(["typed", t] for t in ways))), {key}, "ways to type it")

    def swap(i: int, letter: str) -> str:
        return bare[:i] + letter + bare[i + 1:]
    letters = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
    wrong = [swap(i, letters[(letters.index(bare[i]) + n) % 32]) for i in range(56) for n in (1, 16)]
    wrong += [swap(i, bare[i + 1])[:i + 1] + bare[i] + bare[i + 2:] for i in range(55) if bare[i] != bare[i + 1]]
    same(set(mac.do(*(["typed", t] for t in wrong))), {"error typing"}, f"{len(wrong)} typing mistakes")
    same(mac.do(["typed", bare[:-1]], ["typed", bare + "0"], ["typed", ""], ["typed", swap(9, "U")], ["typed", swap(0, "é")]),
         ["error length(55)", "error length(57)", "error length(0)", "error character(group: 3)", "error character(group: 1)"], "other mistakes")

    check = mac.one("key-check", key)
    same(mac.do(["fits", key, check], ["fits", b64(bytes(32)), check], ["fits", key, ""], ["fits", key, check[:20]]), [True, False, False, False], "whose key check it is")
    shown = mac.one("key-shown", key)
    same(shown.replace("AccountKey", "").replace("-", "").strip(), "", "what printing a key shows")
