"""A stand-in for the account server of research_notes/accounts/protocol.md, on this Mac only. Data is kept in <folder>.

    python3 account_server.py <folder> [--port N] [--access-seconds N]
prints {"url": …, "app_key": …}, writes it to <folder>/account-server.json and serves until it is killed.

In Python:
    with AccountServer(folder) as server:           # server.url, server.app_key
        code = server.code("a@example.com")         # after the app asked for one
        server.fault("put", "no_answer_after")      # once; times=0 until server.clear()
With curl:
    curl "$URL/_test/code?email=a@example.com"
    curl -d '{"on": "hello", "kind": "429", "seconds": 5}' "$URL/_test/fault"

fault(on, kind, times=1, skip=0, seconds=0, to="")
    on    otp verify token logout hello start_account put changes reset_account delete_account *
    kind  no_answer_before no_answer_after cut slow 429 401 403 500 502 503 redirect garbage
          conflict full too_big (put), wrong_epoch (put changes reset_account), refused (token)
    skip  matching calls that are let through first. Of two faults for one call, the older one counts.

Also below /_test/, each with the Python method of the same name (- is _ there):
    GET calls, DELETE calls (forget_calls), DELETE fault (clear), GET state?email=
    POST expire, end-sessions {"email"}, limits {"bytes_allowed", "record_bytes", "changes_bytes"}, backup, restore
In calls(), status 0 means that no answer was sent (yet).
"""
import argparse
import base64
import json
import re
import secrets
import socket
import sqlite3
import sys
import threading
import time
import uuid
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit

SCHEMA = """
create table if not exists person(id text primary key, email text unique);
create table if not exists code(email text primary key, code text, expires real, used int);
create table if not exists session(id text primary key, user_id text);
create table if not exists refresh(token text primary key, session text, n int);
create table if not exists access(token text primary key, session text, expires real);
create table if not exists account(user_id text primary key, epoch text, key_check blob, last_seq int, bytes_used int, created_at real);
create table if not exists record(user_id text, id text, rev int, seq int, write_id text, deleted int, body blob, updated_at real,
    primary key(user_id, id), unique(user_id, seq));
create table if not exists setting(name text primary key, value int);
create table if not exists call(n integer primary key, call text, person text, status int);
create table if not exists backup_person as select * from person;
create table if not exists backup_account as select * from account;
create table if not exists backup_record as select * from record;
"""
FUNCTIONS = {"hello": (), "start_account": ("key_check",), "put": ("epoch", "id", "base_rev", "write_id", "deleted", "body"),
             "changes": ("epoch", "after_seq", "max_count"), "reset_account": ("epoch", "new_key_check"), "delete_account": ()}
CALLS = ("otp", "verify", "token", "logout") + tuple(FUNCTIONS)
# Faults that answer in place of the server, and faults that only some calls can have
INSTEAD = ("429", "401", "403", "500", "502", "503", "redirect", "garbage", "refused")
ONLY = {"conflict": ("put",), "full": ("put",), "too_big": ("put",), "wrong_epoch": ("put", "changes", "reset_account"),
        "refused": ("token",)}
KINDS = ("no_answer_before", "no_answer_after", "cut", "slow", "conflict", "full", "too_big", "wrong_epoch") + INSTEAD
LIMITS = {"bytes_allowed": 1 << 30, "record_bytes": 8 << 20, "changes_bytes": 8 << 20}
MAX_REQUEST = 32 << 20


class Refused(Exception):
    """An error answer. Nothing of the call is kept."""
    def __init__(self, status, body):
        self.status, self.body = status, body


def auth_error(status, code, message):
    return status, {"code": status, "error_code": code, "msg": message}


def invalid(what):
    return Refused(400, {"code": "22023", "message": "invalid " + what})


def clean(email):
    return email.strip().lower() if isinstance(email, str) else ""


def b64(data):
    "As Postgres writes it: a newline after each 76 characters."
    if data is None:
        return None
    text = base64.b64encode(data).decode()
    lines = "\n".join(text[i:i + 76] for i in range(0, len(text), 76))
    return lines + "\n" if data and len(data) % 57 == 0 else lines


def unb64(value, what):
    try:
        return base64.b64decode("".join(value.split()), validate=True)
    except (AttributeError, ValueError):
        raise invalid(what)


def as_uuid(value, what):
    try:
        return str(uuid.UUID(value))
    except (AttributeError, TypeError, ValueError):
        raise invalid(what)


def as_count(value, what):
    if type(value) is not int or not 0 <= value < 1 << 63:
        raise invalid(what)
    return value


def as_record(row):
    return {"id": row["id"], "rev": row["rev"], "seq": row["seq"], "write_id": row["write_id"],
            "deleted": bool(row["deleted"]), "body": b64(row["body"])}


class AccountServer:
    def __init__(self, folder, access_seconds=3600, app_key="test-app-key", port=0):
        self.folder = Path(folder)
        self.folder.mkdir(parents=True, exist_ok=True)
        self.access_seconds, self._app_key, self._port = access_seconds, app_key, port
        self._lock = threading.RLock()
        self._stopping = threading.Event()
        self._faults, self._db, self._http, self._thread = [], None, None, None
        self._open()

    def _open(self):
        if self._db is None:
            self._db = sqlite3.connect(str(self.folder / "account-server.sqlite"), check_same_thread=False, isolation_level=None)
            self._db.row_factory = sqlite3.Row
            self._db.executescript(SCHEMA)
        if self._http is None:
            self._http = _Server(("127.0.0.1", self._port), _Handler)
            self._http.app = self
            self._port = self._http.server_address[1]

    @property
    def url(self):
        return "http://127.0.0.1:%d" % self._port

    @property
    def app_key(self):
        return self._app_key

    def start(self):
        if self._thread is None:
            self._open()
            self._stopping.clear()
            self._thread = threading.Thread(target=self._http.serve_forever, args=(0.05,), daemon=True)
            self._thread.start()
        return self

    def stop(self):
        self._stopping.set()
        if self._thread:
            self._http.shutdown()
            self._thread.join()
        if self._http:
            for connection in list(self._http.open):  # also those kept alive: a stopped server answers nothing more
                try:
                    connection.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
            self._http.server_close()
        with self._lock:
            if self._db:
                self._db.close()
            self._db, self._http, self._thread = None, None, None

    __enter__ = start

    def __exit__(self, *error):
        self.stop()

    @contextmanager
    def _tx(self):
        "One change at a time, whole or not at all."
        with self._lock:
            db = self._db
            if db is None:
                raise OSError("the server has stopped")
            db.execute("begin immediate")
            try:
                yield db
                db.execute("commit")
            except BaseException:
                db.execute("rollback")
                raise

    # --- what tests use ---

    def _user(self, db, email):
        row = db.execute("select id from person where email = ?", (clean(email),)).fetchone()
        return row["id"] if row else None

    def code(self, email):
        with self._tx() as db:
            row = db.execute("select code from code where email = ? and used = 0 and expires > ?",
                             (clean(email), time.time())).fetchone()
            return row["code"] if row else None

    def fault(self, on, kind, times=1, skip=0, seconds=0, to=""):
        if on != "*" and on not in CALLS:
            raise ValueError("unknown call: %s" % on)
        if kind not in KINDS or (on != "*" and on not in ONLY.get(kind, (on,))):
            raise ValueError("no fault %s for %s" % (kind, on))
        if kind == "redirect" and not to:
            raise ValueError("redirect needs to")
        with self._lock:
            self._faults.append({"on": on, "kind": kind, "times": times, "skip": skip, "seconds": seconds, "to": to})

    def clear(self):
        with self._lock:
            del self._faults[:]

    def calls(self):
        with self._tx() as db:
            return [dict(row) for row in db.execute("select call, person, status from call order by n")]

    def forget_calls(self):
        with self._tx() as db:
            db.execute("delete from call")

    def state(self, email):
        with self._tx() as db:
            user = self._user(db, email)
            account = db.execute("select * from account where user_id = ?", (user,)).fetchone()
            records = db.execute("select * from record where user_id = ? order by seq", (user,))
            return {"account": dict(account, key_check=b64(account["key_check"])) if account else None,
                    "records": [dict(as_record(r), updated_at=r["updated_at"]) for r in records],
                    "sessions": db.execute("select count(*) from session where user_id = ?", (user,)).fetchone()[0]}

    def expire(self, email):
        with self._tx() as db:
            db.execute("update access set expires = 0 where session in (select id from session where user_id = ?)",
                       (self._user(db, email),))

    def end_sessions(self, email):
        with self._tx() as db:
            self._end(db, "user_id", self._user(db, email))

    def limits(self, bytes_allowed=None, record_bytes=None, changes_bytes=None):
        with self._tx() as db:
            for name, value in zip(LIMITS, (bytes_allowed, record_bytes, changes_bytes)):
                if value is not None:
                    db.execute("insert or replace into setting values(?, ?)", (name, int(value)))
            return {name: self._limit(db, name) for name in LIMITS}

    def backup(self):
        with self._tx() as db:
            for table in ("person", "account", "record"):
                db.execute("delete from backup_" + table)
                db.execute("insert into backup_%s select * from %s" % (table, table))
            db.execute("insert or replace into setting values('backup', 1)")

    def restore(self):
        with self._tx() as db:
            if not db.execute("select 1 from setting where name = 'backup'").fetchone():
                raise ValueError("there is no backup")
            # Sessions stay. A person deleted since then comes back, unless the address has signed up again.
            db.execute("insert or ignore into person select * from backup_person")
            for table in ("account", "record"):
                db.execute("delete from " + table)
                db.execute("insert into %s select * from backup_%s where user_id in (select id from person)" % (table, table))
            for row in db.execute("select user_id from account").fetchall():
                db.execute("update account set epoch = ? where user_id = ?", (str(uuid.uuid4()), row["user_id"]))

    # --- one call ---

    def _limit(self, db, name):
        row = db.execute("select value from setting where name = ?", (name,)).fetchone()
        return row["value"] if row else LIMITS[name]

    def _session(self, db, bearer):
        return db.execute("select s.id, s.user_id, p.email, a.expires from access a join session s on s.id = a.session "
                          "join person p on p.id = s.user_id where a.token = ?", (bearer,)).fetchone()

    def _end(self, db, column, value):
        for row in db.execute("select id from session where %s = ?" % column, (value,)).fetchall():
            for table, key in (("access", "session"), ("refresh", "session"), ("session", "id")):
                db.execute("delete from %s where %s = ?" % (table, key), (row["id"],))

    def _take_fault(self, name):
        with self._lock:
            for fault in self._faults:
                if fault["on"] in (name, "*") and name in ONLY.get(fault["kind"], (name,)):
                    if fault["skip"]:
                        fault["skip"] -= 1
                        return None
                    if fault["times"]:
                        fault["times"] -= 1
                        if not fault["times"]:
                            self._faults.remove(fault)
                    return fault
        return None

    def _arrived(self, name, bearer, args):
        "Note the call and who makes it, before it can end their session. Returns its number."
        with self._tx() as db:
            if name in ("otp", "verify"):
                person = clean(args.get("email")) or None
            elif name == "token":
                row = db.execute("select p.email from refresh r join session s on s.id = r.session join person p on p.id = s.user_id "
                                 "where r.token = ?", (str(args.get("refresh_token")),)).fetchone()
                person = row["email"] if row else None
            else:
                row = self._session(db, bearer)
                person = row["email"] if row else None
            return db.execute("insert into call(call, person, status) values(?, ?, 0)", (name, person)).lastrowid

    def _answered(self, number, status):
        with self._tx() as db:
            db.execute("update call set status = ? where n = ?", (status, number))

    def _do(self, name, bearer, query, args, forced):
        try:
            with self._tx() as db:
                if name not in FUNCTIONS:
                    return getattr(self, "_" + name)(db, args, bearer, query)
                session = self._session(db, bearer)
                if not session or session["expires"] <= time.time():
                    raise Refused(401, {"code": "PGRST303", "message": "JWT expired"})
                if set(args) != set(FUNCTIONS[name]):
                    raise Refused(404, {"code": "PGRST202", "message": "Could not find the function public.%s(%s)"
                                        % (name, ", ".join(sorted(args)))})
                return 200, getattr(self, "_" + name)(db, session["user_id"], args, forced)
        except Refused as refused:
            return refused.status, refused.body

    # --- sign-in ---

    def _otp(self, db, args, bearer, query):
        email = clean(args.get("email"))
        if not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", email):
            return auth_error(400, "validation_failed", "Unable to validate email address: invalid format")
        code = "%06d" % secrets.randbelow(10 ** 6)
        db.execute("insert or replace into code values(?, ?, ?, 0)", (email, code, time.time() + 3600))
        return 200, {}

    def _verify(self, db, args, bearer, query):
        if args.get("type") != "email":
            return auth_error(400, "validation_failed", "Verify requires a type of email")
        email = clean(args.get("email"))
        row = db.execute("select * from code where email = ?", (email,)).fetchone()
        if not row or row["used"] or row["expires"] <= time.time() or row["code"] != args.get("token"):
            return auth_error(403, "wrong_code", "The code is wrong or no longer valid.")
        db.execute("update code set used = 1 where email = ?", (email,))
        db.execute("insert or ignore into person values(?, ?)", (str(uuid.uuid4()), email))
        session, refresh = str(uuid.uuid4()), secrets.token_urlsafe(16)
        db.execute("insert into session values(?, ?)", (session, self._user(db, email)))
        db.execute("insert into refresh values(?, ?, 1)", (refresh, session))
        return self._tokens(db, session, refresh)

    def _token(self, db, args, bearer, query):
        if query.get("grant_type") != "refresh_token":
            return auth_error(400, "validation_failed", "unsupported_grant_type")
        row = db.execute("select * from refresh where token = ?", (str(args.get("refresh_token")),)).fetchone()
        if not row:
            return auth_error(400, "refresh_token_not_found", "Invalid Refresh Token: Refresh Token Not Found")
        current = db.execute("select token, n from refresh where session = ? order by n desc", (row["session"],)).fetchone()
        refresh = current["token"]
        if row["n"] == current["n"]:
            refresh = secrets.token_urlsafe(16)
            db.execute("insert into refresh values(?, ?, ?)", (refresh, row["session"], current["n"] + 1))
        elif row["n"] < current["n"] - 1:  # older than the parent: someone else may have it
            self._end(db, "id", row["session"])
            return auth_error(400, "refresh_token_already_used", "Invalid Refresh Token: Already Used")
        return self._tokens(db, row["session"], refresh)

    def _tokens(self, db, session, refresh):
        access, expires = secrets.token_urlsafe(32), time.time() + self.access_seconds
        db.execute("insert into access values(?, ?, ?)", (access, session, expires))
        user = db.execute("select p.id, p.email from session s join person p on p.id = s.user_id where s.id = ?",
                          (session,)).fetchone()
        return 200, {"access_token": access, "token_type": "bearer", "expires_in": self.access_seconds,
                     "expires_at": int(expires), "refresh_token": refresh, "user": dict(user)}

    def _logout(self, db, args, bearer, query):
        if not bearer:
            return auth_error(401, "no_authorization", "This endpoint requires a Bearer token")
        session = self._session(db, bearer)
        if not session or session["expires"] <= time.time():
            return auth_error(403, "bad_jwt", "invalid JWT")
        if query.get("scope") == "local":
            self._end(db, "id", session["id"])
        else:
            self._end(db, "user_id", session["user_id"])
        return 204, None

    # --- the functions ---

    def _account(self, db, user):
        return db.execute("select * from account where user_id = ?", (user,)).fetchone()

    def _wrong_epoch(self, account, args, forced):
        epoch = None if args["epoch"] is None else as_uuid(args["epoch"], "epoch")
        return forced == "wrong_epoch" or not account or account["epoch"] != epoch

    def _hello(self, db, user, args, forced):
        account = self._account(db, user)
        return {"protocol": 1, "epoch": account["epoch"] if account else None,
                "key_check": b64(account["key_check"]) if account else None,
                "last_seq": account["last_seq"] if account else 0, "bytes_used": account["bytes_used"] if account else 0,
                "bytes_allowed": self._limit(db, "bytes_allowed")}

    def _start_account(self, db, user, args, forced):
        key_check = unb64(args["key_check"], "key_check")
        if self._account(db, user):
            return {"status": "exists"}
        epoch = str(uuid.uuid4())
        db.execute("insert into account values(?, ?, ?, 0, 0, ?)", (user, epoch, key_check, time.time()))
        return {"status": "started", "epoch": epoch}

    def _put(self, db, user, args, forced):
        thing, deleted = args["id"], args["deleted"]
        if not isinstance(thing, str) or not re.fullmatch("[0-9a-f]{64}", thing):
            raise invalid("id")
        base_rev, write_id = as_count(args["base_rev"], "base_rev"), as_uuid(args["write_id"], "write_id")
        body = None if args["body"] is None else unb64(args["body"], "body")
        if type(deleted) is not bool or deleted != (body is None):
            raise invalid("deleted: true goes with a null body, and only that")
        account = self._account(db, user)
        if self._wrong_epoch(account, args, forced):
            return {"status": "wrong_epoch"}
        if forced in ("full", "too_big"):
            return {"status": forced}
        old = db.execute("select * from record where user_id = ? and id = ?", (user, thing)).fetchone()
        rev, seq = (old["rev"], old["seq"]) if old else (0, 0)
        if forced != "conflict" and old and old["write_id"] == write_id:
            return {"status": "saved", "rev": rev, "seq": seq}
        if forced == "conflict" or base_rev != rev:
            return {"status": "conflict", "rev": rev, "seq": seq}
        size = len(body or b"")
        if size > self._limit(db, "record_bytes"):
            return {"status": "too_big"}
        more = size - len((old["body"] if old else None) or b"")
        if more > 0 and account["bytes_used"] + more > self._limit(db, "bytes_allowed"):
            return {"status": "full"}
        rev, seq = rev + 1, account["last_seq"] + 1
        db.execute("insert or replace into record values(?, ?, ?, ?, ?, ?, ?, ?)",
                   (user, thing, rev, seq, write_id, deleted, body, time.time()))
        db.execute("update account set last_seq = ?, bytes_used = bytes_used + ? where user_id = ?", (seq, more, user))
        return {"status": "saved", "rev": rev, "seq": seq}

    def _changes(self, db, user, args, forced):
        after, most = as_count(args["after_seq"], "after_seq"), as_count(args["max_count"], "max_count")
        if self._wrong_epoch(self._account(db, user), args, forced):
            return {"status": "wrong_epoch"}
        records, size, more, limit = [], 0, False, self._limit(db, "changes_bytes")
        for row in db.execute("select * from record where user_id = ? and seq > ? order by seq", (user, after)):
            size += len(row["body"] or b"")
            if records and (len(records) >= most or size > limit):
                more = True
                break
            records.append(as_record(row))
        return {"status": "ok", "records": records, "more": more}

    def _reset_account(self, db, user, args, forced):
        key_check = unb64(args["new_key_check"], "new_key_check")
        if self._wrong_epoch(self._account(db, user), args, forced):
            return {"status": "wrong_epoch"}
        epoch = str(uuid.uuid4())
        db.execute("delete from record where user_id = ?", (user,))
        db.execute("update account set epoch = ?, key_check = ?, last_seq = 0, bytes_used = 0 where user_id = ?",
                   (epoch, key_check, user))
        return {"status": "reset", "epoch": epoch}

    def _delete_account(self, db, user, args, forced):
        self._end(db, "user_id", user)
        db.execute("delete from code where email = (select email from person where id = ?)", (user,))
        for table, key in (("record", "user_id"), ("account", "user_id"), ("person", "id")):
            db.execute("delete from %s where %s = ?" % (table, key), (user,))
        return {"status": "deleted"}


class _Server(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64

    def __init__(self, *args):
        self.open = set()
        super().__init__(*args)

    def process_request(self, request, address):
        self.open.add(request)
        super().process_request(request, address)

    def shutdown_request(self, request):
        self.open.discard(request)
        super().shutdown_request(request)

    def handle_error(self, request, address):
        if not isinstance(sys.exc_info()[1], OSError):  # a connection that broke, often on purpose, is no news
            super().handle_error(request, address)


class _Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True

    def log_message(self, *args):
        pass

    def do_GET(self):
        url = urlsplit(self.path)
        query = {name: values[0] for name, values in parse_qs(url.query.replace("+", "%2B")).items()}
        length = int(self.headers.get("Content-Length") or 0)
        too_large, raw = length > MAX_REQUEST, b""
        while too_large and length > 0:  # read it away, so that the answer arrives
            chunk = self.rfile.read(min(length, 1 << 16))
            length = length - len(chunk) if chunk else 0
        if not too_large:
            raw = self.rfile.read(length)
        try:
            args = json.loads(raw or b"{}")
        except ValueError:
            args = None
        if url.path.startswith("/_test/"):
            return self._test(url.path[7:], query, args)
        app = self.server.app
        parts = unquote(url.path).strip("/").split("/")
        name = parts[-1] if parts[-1] in CALLS else ""
        where = ["rest", "v1", "rpc", name] if name in FUNCTIONS else ["auth", "v1", name]
        if self.command != "POST" or parts != where:
            return self._send(404, {"message": "not found"})
        scheme, _, bearer = (self.headers.get("Authorization") or "").partition(" ")
        bearer = bearer.strip() if scheme.lower() == "bearer" else ""
        number = app._arrived(name, bearer, args if isinstance(args, dict) else {})
        fault = app._take_fault(name)
        kind = fault["kind"] if fault else ""
        if kind == "slow":
            app._stopping.wait(fault["seconds"])
        if kind == "no_answer_before" or app._stopping.is_set():
            return self._drop()
        headers = {}
        if too_large:
            status, body = 413, {"message": "request entity too large"}
        elif kind in INSTEAD:
            status, body, headers = self._instead(kind, fault)
        elif self.headers.get("apikey") != app.app_key:
            status, body = 401, {"message": "Invalid authentication credentials"}
        elif not isinstance(args, dict):
            status, body = 400, {"code": "PGRST102", "error_code": "bad_json", "message": "not a JSON object"}
        else:
            status, body = app._do(name, bearer, query, args, kind if kind in ONLY else "")
        silent = kind == "no_answer_after" or (kind == "cut" and body is None)
        app._answered(number, 0 if silent else status)
        if silent:
            return self._drop()
        self._send(status, body, headers, cut=kind == "cut")

    do_POST = do_DELETE = do_GET

    def _instead(self, kind, fault):
        if kind == "redirect":
            return 307, {}, {"Location": fault["to"]}
        if kind == "garbage":
            return 200, b"<!doctype html><title>Sign in</title><p>Please sign in to this network.</p>", {"Content-Type": "text/html"}
        if kind == "refused":
            return auth_error(400, "refresh_token_not_found", "Invalid Refresh Token: Refresh Token Not Found") + ({},)
        status = int(kind)
        if status == 403:
            return 403, {"code": "not_allowed", "error_code": "not_allowed", "message": "not_allowed"}, {}
        if status == 401 and self.path.startswith("/rest/"):
            return 401, {"code": "PGRST303", "message": "JWT expired"}, {}
        codes = {401: "no_authorization", 429: "over_request_rate_limit"}
        headers = {"Retry-After": "%g" % fault["seconds"]} if status == 429 and fault["seconds"] else {}
        return auth_error(status, codes.get(status, "unexpected_failure"), "a fault of the test") + (headers,)

    def _test(self, what, query, args):
        app, method = self.server.app, self.command
        try:
            given = dict(query, **(args or {}))
            if (method, what) == ("GET", "code"):
                answer = {"code": app.code(given["email"])}
            elif (method, what) == ("GET", "state"):
                answer = app.state(given["email"])
            elif (method, what) == ("GET", "calls"):
                answer = app.calls()
            elif (method, what) == ("DELETE", "calls"):
                answer = app.forget_calls()
            elif (method, what) == ("DELETE", "fault"):
                answer = app.clear()
            elif (method, what) == ("POST", "fault"):
                answer = app.fault(**args)
            elif (method, what) == ("POST", "limits"):
                answer = app.limits(**args)
            elif method == "POST" and what in ("expire", "end-sessions"):
                answer = getattr(app, what.replace("-", "_"))(given["email"])
            elif method == "POST" and what in ("backup", "restore"):
                answer = getattr(app, what)()
            else:
                return self._send(404, {"message": "not found"})
        except (KeyError, TypeError, ValueError) as error:
            return self._send(400, {"message": str(error)})
        self._send(200, {"ok": True} if answer is None else answer)

    def _send(self, status, body, headers=None, cut=False):
        data = b"" if body is None else body if isinstance(body, bytes) else json.dumps(body).encode()
        headers = dict({"Content-Type": "application/json"}, **(headers or {}))
        if body is not None:
            headers["Content-Length"] = str(len(data))
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data[:len(data) // 2] if cut else data)
        if cut:
            self._drop()

    def _drop(self):
        "Close the connection for real."
        self.close_connection = True
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass


def main():
    options = argparse.ArgumentParser(description="A stand-in for the account server.")
    options.add_argument("folder")
    options.add_argument("--port", type=int, default=0)
    options.add_argument("--access-seconds", type=int, default=3600)
    given = options.parse_args()
    server = AccountServer(given.folder, access_seconds=given.access_seconds, port=given.port).start()
    line = json.dumps({"url": server.url, "app_key": server.app_key})
    note = server.folder / "account-server.json"
    note.with_suffix(".part").write_text(line + "\n", encoding="utf-8")
    note.with_suffix(".part").replace(note)  # whole, for whoever waits for the file
    print(line, flush=True)
    try:
        threading.Event().wait()
    except KeyboardInterrupt:
        server.stop()


if __name__ == "__main__":
    main()
