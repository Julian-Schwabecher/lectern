"""What every test bed suite shares: the case list, the sandbox, the write guard, and the fakes.

A suite is a file in suites/ that registers cases:

    from bed import Box, case, expect, same

    @case("watchdog", "all-good")
    def all_good(box: Box):
        "One line that says what has to be true."
        done = box.run(["/bin/zsh", "-f", ENGINE / "watchdog.sh", "--dry-run"])
        same(done.stdout.strip(), "All good.", "the watchdog's report")

A case passes when it returns, fails when it raises, and is left out with a reason when it raises Skip.
See README.md for the rules (what makes a case worth having, how to mark a known bug).
"""
from __future__ import annotations

import fcntl
import itertools
import json
import os
import pwd
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from contextlib import contextmanager
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

BED = Path(__file__).resolve().parent
APP = BED.parent
REPO = APP.parent
ENGINE = REPO / "engine"
TESTDATA = APP / "testdata"
PARSER = TESTDATA / "parser-db"
LECTURES = TESTDATA / "lectures"
CLIPS = LECTURES / "media" / "clips"
FAKES = BED / "fakes"
RESULTS = Path(os.environ.get("BED_RESULTS") or BED / "results").resolve()   # elsewhere for a second run at the same time
CACHE = BED / "cache"            # kept between runs: recognized timetable photos, compiled Python, coverage builds
COMPILED = CACHE / "python"
PIPELINE = ENGINE / "transcribe_meetings.py"
BUILT_APP = APP / "build" / "Lectern.app"
LINUX = sys.platform == "linux"  # GitHub's Linux machines run the cases that need neither the app nor macOS, without the guard
REAL_HOME = Path.home()
REAL_SUPPORT = REAL_HOME / "Library/Application Support/Lectern"
# The app under test runs as its own app, so macOS keeps its preferences apart from the installed Lectern's.
BUNDLE_ID = "com.lectern.testbed"
GUARD_TAG = f"lectern-bed-guard-{os.getpid()}"
# The bed and all it starts are in one time zone, so a Mac in Tokyo gets the results of one in Toronto. TZ=… tries another.
os.environ.setdefault("TZ", "America/Toronto")
# The agents are named after the account, and a shell that nobody logged in to can have no name here or root's.
os.environ["USER"] = os.environ["LOGNAME"] = pwd.getpwuid(os.getuid()).pw_name
time.tzset()
OWN_FOLDERS = ("Caches", "HTTPStorages", "Saved Application State", "WebKit")  # where macOS keeps things per bundle ID
GRAPHICS = Path((not LINUX and os.confstr(65538)) or tempfile.gettempdir())   # and what it compiled to draw an app's windows (_CS_DARWIN_USER_CACHE_DIR)


class Skip(Exception):
    """The case cannot run here, and why (no clips, no models, no microphone permission)."""


# ---------------------------------------------------------------- cases


@dataclass
class Case:
    suite: str
    id: str
    run: Callable
    about: str = ""
    timeout: int = 60
    serial: bool = False          # runs alone, after the parallel cases
    known: str = ""               # a known bug: the case must keep failing until the mark is removed
    batch: Callable | None = None  # several cases answered by one process: batch(cases) -> rows
    file: str = ""                # the suite file it was registered in, such as suites.windows
    mac: bool = False             # GitHub's Macs keep it, even if it would pass on Linux (see linux.json)

    def __post_init__(self) -> None:
        frame = sys._getframe(1)
        while frame and not (frame.f_code.co_name == "<module>" and frame.f_globals["__name__"].startswith("suites.")):
            frame = frame.f_back
        self.file = frame.f_globals["__name__"] if frame else ""


CASES: list[Case] = []


def case(suite: str, name: str, *, timeout: int = 60, serial: bool = False, known: str = "", args: tuple = (),
         mac: bool = False):
    """Register a case. `args` are passed after the box, for cases made in a loop."""
    def add(fn: Callable) -> Callable:
        CASES.append(Case(suite, f"{suite}-{name}" if not name.startswith(f"{suite}-") else name,
                          (lambda box: fn(box, *args)), (fn.__doc__ or "").strip(), timeout, serial, known, mac=mac))
        return fn
    return add


class Stuck(Exception):
    """The case could not do its steps (no such button, the app stopped), so it says nothing about what it checks.
    It is a failure even in a case with a known bug, or a broken test would hide behind the mark for good."""


@contextmanager
def checked():
    """Around a command whose exit code or time limit is itself what the case checks, so that it can be the known bug."""
    try:
        yield
    except Stuck as e:
        raise AssertionError(str(e)) from None


class Known(Exception):
    """Still the shortcoming the case's data already admits to (a timetable marked knownGap)."""


def judge(c: Case, started: float, work: Callable, ms: int | None = None) -> dict:
    """Run `work` and say how the case went. Whatever goes wrong becomes a result, never a crash of the bed."""
    status, detail = "ok", "ok"
    try:
        said = work()
        if isinstance(said, list):
            return said
        detail = said if isinstance(said, str) else "ok"
        if c.known:
            status, detail = "fail", f"passes now: remove its known-bug mark ({c.known})"
    except Skip as why:
        status, detail = "skip", str(why)
    except Known as why:
        status, detail = "known", str(why)
    except (Exception, SystemExit) as e:  # noqa: BLE001
        status, detail = "fail", str(e)
        if not isinstance(e, (AssertionError, Stuck)) or not detail:
            detail = f"{type(e).__name__}: {e} ({traceback.extract_tb(e.__traceback__)[-1].name})"
        if c.known and isinstance(e, AssertionError):
            status, detail = "known", f"{c.known} [{detail[:800]}]"
        elif c.known:
            detail = f"broke before it came to its known bug ({c.known}): {detail}"
    return row(c.id, c.suite, status, detail, int((time.monotonic() - started) * 1000) if ms is None else ms)


def expect(ok: object, message: str) -> None:
    if not ok:
        raise AssertionError(message)


def same(got: object, want: object, what: str) -> None:
    if got != want:
        raise AssertionError(f"{what}: expected {_short(want)}, got {_short(got)}")


def _short(value: object, limit: int = 600) -> str:
    text = value if isinstance(value, str) else json.dumps(value, ensure_ascii=False, default=str)
    return repr(text) if len(text) <= limit else repr(text[:limit]) + f"… ({len(text)} characters)"


def row(case_id: str, suite: str, status: str, detail: str, ms: int, **extra) -> dict:
    """status: ok, fail, known (a known bug, still there) or skip."""
    return {"id": case_id, "suite": suite, "ok": status != "fail", "status": status,
            "ms": ms, "detail": detail, **extra}


# ---------------------------------------------------------------- the run


@dataclass
class Run:
    """Set once by run.py before any case starts."""
    binary: Path = BUILT_APP / "Contents/MacOS/Lectern"
    python: str = sys.executable     # runs the pipeline
    guard: Path | None = None        # sandbox-exec profile
    env: dict = field(default_factory=dict)  # added to every process (coverage)
    keep: bool = False
    folder: Path | None = None
    selftest: Path | None = None     # another copy of selftest.sh (coverage)
    coverage: bool = False           # counters slow the code down, so nothing is timed
    stopping: bool = False           # someone stopped the run: start nothing more
    live: set = field(default_factory=set)   # process groups of commands that are running now


RUN = Run()


def pipeline_python() -> str:
    """Lectern's own Python when it is installed: that is what the agents run in real use."""
    private = REAL_SUPPORT / "runtime/python/bin/python3"
    return str(private) if private.exists() else sys.executable


def compile_python() -> None:
    """Compile Python's own library, the pipeline and the fakes once. Apple's Python comes without compiled files, and a case
    may not write any, so each of the thousands of processes in a run compiled what it imports for itself: a fake took
    100 ms on GitHub's Macs, of which Python needs 26. A file that changed since is compiled again."""
    code = """import compileall, re, sys, sysconfig
unused = re.compile("/(test|tests|idlelib|lib2to3|site-packages|tkinter|turtledemo|ensurepip|distutils)/")
compileall.compile_dir(sysconfig.get_paths()["stdlib"], quiet=2, rx=unused)
for folder in sys.argv[1:]:
    compileall.compile_dir(folder, maxlevels=0, quiet=2)"""
    for python in {RUN.python, "/usr/bin/python3"}:   # the second is what the fakes start with
        subprocess.run([python, "-c", code, str(ENGINE), str(FAKES)], env={**os.environ, "PYTHONPYCACHEPREFIX": str(COMPILED)},
                       capture_output=True)   # without it everything works, only slower


def guard_profile() -> str:
    """No write into the real home, no launchd, no notifications, no internet, no opening of other apps, no clipboard:
    a test that tries is refused.

    The environment variables below point the app and the pipeline at the sandbox. This is what makes a code
    path that forgets one of them a failed test and not a change to this Mac's recordings or settings.
    """
    home, bundle = str(REAL_HOME), re.escape(BUNDLE_ID)
    own = "|".join(OWN_FOLDERS)
    return f"""(version 1)
(allow default)
(deny file-write* (with message "{GUARD_TAG}") (subpath "{home}"))
(allow file-write* (subpath "{RESULTS}") (subpath "{CACHE}"))
(allow file-write* (regex #"^{re.escape(home)}/Library/({own})/{bundle}"))
(deny process-exec (literal "/bin/launchctl") (literal "/usr/bin/osascript") (literal "/usr/bin/open"))
(deny lsopen)
(deny mach-lookup (global-name "com.apple.pasteboard.1"))
(deny network-outbound (remote ip))
(allow network-outbound (remote ip "localhost:*"))
"""


def online() -> bool:
    """Whether a Linux machine has a way out. The guard refuses one on a Mac; here there must be none, or a case about a
    download that fails downloads a model."""
    routes = [Path(f"/proc/self/net/{name}") for name in ("route", "ipv6_route")]
    ways = [line.split() for f in routes if f.exists() for line in f.read_text().splitlines()]
    return any("lo" not in (way[0], way[-1]) for way in ways if way[0] != "Iface")


def guarded(cmd: list[str]) -> list[str]:
    return ["/usr/bin/sandbox-exec", "-f", str(RUN.guard), *cmd] if RUN.guard else cmd


def clone_app(folder: Path, bundle_id: str = BUNDLE_ID, source: Path = BUILT_APP) -> Path:
    """A copy of the built app with its own bundle ID. A rebuild during the run does not disturb it."""
    dest = folder / bundle_id / "Lectern.app"
    dest.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["/bin/cp", "-c", "-R", str(source), str(dest)], check=True)
    subprocess.run(["/usr/bin/plutil", "-replace", "CFBundleIdentifier", "-string", bundle_id,
                    str(dest / "Contents/Info.plist")], check=True)
    # No Dock icon. The app keeps a test run's windows out of sight itself (uitestStayOutOfTheWay).
    subprocess.run(["/usr/bin/plutil", "-replace", "LSUIElement", "-bool", "YES", str(dest / "Contents/Info.plist")], check=True)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", "--identifier", bundle_id, str(dest)],
                   check=True, capture_output=True)
    return dest / "Contents/MacOS/Lectern"


def forget_preferences(bundle_id: str = BUNDLE_ID) -> None:
    """Back to the settings the app ships with."""
    subprocess.run(["/usr/bin/defaults", "delete", bundle_id], capture_output=True)


_worker = threading.local()
_workers: list[str] = []
_workers_lock = threading.Lock()
_claims: list[int] = []   # open lock files: macOS lets go of each when this process ends, however it ends


def claim_name() -> str:
    """The first bundle ID that no other copy on this Mac has now: com.lectern.testbed.r1, r2, …

    macOS never forgets an app that used the network, and looks up every one it knows again and again. A new name for
    each run left thousands behind. app/selftest.sh does the same for its copy.
    """
    folder = Path(os.confstr(65537))   # the account's own temporary folder, whatever TMPDIR says (_CS_DARWIN_USER_TEMP_DIR)
    for n in itertools.count(1):
        lock = os.open(folder / f"{BUNDLE_ID}.r{n}.lock", os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.close(lock)
            continue
        _claims.append(lock)
        forget(f"{BUNDLE_ID}.r{n}")   # what a run that was killed left under this name
        return f"{BUNDLE_ID}.r{n}"


def worker_app() -> tuple[str, Path]:
    """This thread's own copy of the app. Two copies with one bundle ID would share, and reset, each other's settings."""
    if not hasattr(_worker, "app"):
        with _workers_lock:
            _worker.id = claim_name()
            _workers.append(_worker.id)
        _worker.app = clone_app(RUN.folder, _worker.id, RUN.binary.parents[2])
    return _worker.id, _worker.app


def running(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def forget(bundle_id: str) -> None:
    """What macOS keeps for a test copy of the app, outside its sandbox."""
    library = REAL_HOME / "Library"
    forget_preferences(bundle_id)
    (library / "Preferences" / f"{bundle_id}.plist").unlink(missing_ok=True)
    shutil.rmtree(GRAPHICS / bundle_id, ignore_errors=True)
    for folder in OWN_FOLDERS:
        shutil.rmtree(library / folder / bundle_id, ignore_errors=True)
        shutil.rmtree(library / folder / f"{bundle_id}.savedState", ignore_errors=True)


def forget_workers() -> None:
    """The copies of this run, and those of killed runs from when each run had names of its own (….r<pid>w<n>)."""
    left = {p.name.removesuffix(".plist") for folder in (REAL_HOME / "Library/Preferences", GRAPHICS) for p in folder.glob(f"{BUNDLE_ID}.r*w*")}
    killed = [name for name in left if (run := re.fullmatch(r".*\.r(\d+)w\d+", name)) and not running(int(run[1]))]
    for bundle_id in {*_workers, *killed}:
        forget(bundle_id)


# ---------------------------------------------------------------- the sandbox


class Box:
    """One case's folders, environment and fakes. Nothing in it is shared unless a suite says so."""

    def __init__(self, name: str, timeout: int = 60):
        self.name, self.timeout = name, timeout
        self.root = Path(tempfile.mkdtemp(prefix=f"bed-{name[:40]}-", dir=RUN.folder)).resolve()
        self.home = self.root / "home"
        self.meetings = self.root / "meetings"
        self.work = self.root / "work"
        self.caches = self.root / "caches"
        self.agents = self.root / "agents"
        self.out = self.root / "out"
        self.calls_dir = self.root / "calls"
        self.plans = self.root / "plans"
        for p in ("home/Library/Caches", "home/Library/Preferences", "home/Library/Logs", "home/Library/LaunchAgents",
                  "meetings/Inbox", "meetings/Transcripts", "meetings/Vocab", "work", "caches", "agents", "out",
                  "calls", "plans", "temp"):
            (self.root / p).mkdir(parents=True, exist_ok=True)
        self.inbox = self.meetings / "Inbox"
        self.transcripts = self.meetings / "Transcripts"
        self.vocab = self.meetings / "Vocab"
        self.write("watchdog.sh", '#!/bin/zsh -f\nprint "All good."\n').chmod(0o755)
        self.write("naming.json", '{"preset":"current"}\n')
        self.write("work/models.json", '{"fast":"cohere-nano","accurate":"cohere2"}\n')
        self._binary: Path | None = None
        self._left: list[int] = []        # process groups of finished commands in which something still runs
        self._started: list[subprocess.Popen] = []
        self.overnight_model = True       # False for a case about a Mac that doesn't have it yet
        self.draft_model = True           # False for one that doesn't have the Parakeet draft model
        self.env = self._env()

    @property
    def binary(self) -> Path:
        """The app under test, with the settings it ships with."""
        if self._binary is None:
            bundle_id, self._binary = worker_app()
            forget_preferences(bundle_id)
        return self._binary

    def _env(self) -> dict:
        # Only what a process needs, so a setting exported in the shell cannot change a result.
        keep = {k: os.environ[k] for k in ("USER", "LOGNAME", "SHELL", "TERM", "TZ") if k in os.environ}
        return {
            **keep,
            "LANG": "en_US.UTF-8",
            "TMPDIR": f"{self.root}/temp/",
            "PATH": f"{FAKES / 'bin'}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(self.home),
            "CFFIXED_USER_HOME": str(self.home),   # what HOME is to Python, this is to Cocoa
            "PYTHONDONTWRITEBYTECODE": "1",
            **({} if RUN.coverage else {"PYTHONPYCACHEPREFIX": str(COMPILED)}),   # see compile_python
            "PYTHONUTF8": "1",
            **({"PYTHONPATH": str(FAKES / "linux")} if LINUX else {}),
            "BED_CALLS": str(self.calls_dir),
            "BED_PLANS": str(self.plans),
            "MEETINGS_DIR": str(self.meetings),
            "WORK_DIR": str(self.work),
            "CACHES_DIR": str(self.caches),
            "LAUNCH_AGENTS_DIR": str(self.agents),
            "WATCHDOG": str(self.root / "watchdog.sh"),
            "LECTERN_SUPPORT": str(self.work),
            "SETUP_FILE": str(self.work / "setup.json"),
            "NAMING_CONFIG": str(self.root / "naming.json"),
            "MODEL_CONFIG": str(self.work / "models.json"),
            "MODEL_CATALOG": str(ENGINE / "models.json"),
            "CLOUD_CLIENTS": str(self.work / "cloud-clients.json"),
            "CANVAS_FILE": str(self.work / "canvas.json"),
            "CANVAS_TOKEN_FILE": str(self.work / "canvas-token.json"),
            "GOOGLE_CALENDAR_MCP_DIR": str(self.home / ".config/google-calendar-mcp"),
            "FLUIDAUDIO_MODELS": str(self.root / "fluid-models"),
            "HUGGINGFACE_HUB_CACHE": str(self.root / "hf-hub"),
            "TRANSCRIBER": str(PIPELINE),
            "FLUIDAUDIO_BIN": str(FAKES / "bin/fluidaudiocli"),
            "VENV_PYTHON": str(FAKES / "bin/venv-python"),
            "CLAUDE_BIN": str(FAKES / "bin/claude"),
            "EMBED_BIN": str(RUN.binary.parent / "embed"),
            "PDFTEXT_BIN": str(RUN.binary.parent / "pdftext"),
            "NAMER": "0",
            "LIVE_DRAFT": "0",
            "LECTERN_TEST_LID": "open",
            **RUN.env,
        }

    # files

    def write(self, name: str, text: str) -> Path:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def json(self, name: str | Path, value: object) -> Path:
        return self.write(str(name), json.dumps(value, ensure_ascii=False, indent=1))

    def files(self, folder: Path | None = None) -> list[str]:
        """Every file below a folder, as sorted relative paths."""
        base = folder or self.root
        return sorted(str(p.relative_to(base)) for p in base.rglob("*") if p.is_file() and p.name != ".DS_Store")

    def put_overnight_models(self) -> None:
        """Files with the names of every overnight model, which is what the pipeline looks for."""
        for model in json.loads((ENGINE / "models.json").read_text(encoding="utf-8"))["accurate"]:
            for name in ("config.json", "model.safetensors") if model.get("mlx") else ():
                self.write(f"hf-hub/models--{model['mlx'].replace('/', '--')}/snapshots/bed/{name}", "{}")

    def put_draft_models(self) -> None:
        """Files with the names of Parakeet v2 and of the model for word lists. Without them the pipeline would download them."""
        self.put_fluid_model("parakeet-tdt-0.6b-v2", ("Preprocessor", "Encoder", "Decoder", "JointDecision"), ("parakeet_vocab.json",))
        self.put_fluid_model("parakeet-ctc-110m-coreml", ("MelSpectrogram", "AudioEncoder"), ("vocab.json", "tokenizer.json"))

    def put_fluid_model(self, folder: str, bundles: tuple[str, ...], files: tuple[str, ...]) -> None:
        for bundle in bundles:
            for name in ("coremldata.bin", "model.mil", "weights/weight.bin"):
                self.write(f"fluid-models/{folder}/{bundle}.mlmodelc/{name}", "x")
        for name in files:
            self.write(f"fluid-models/{folder}/{name}", "{}")

    def _with(self, env: dict | None) -> dict:
        """The environment of a command, with what the case adds to it. None takes a variable away."""
        merged = {k: str(v) for k, v in {**self.env, **(env or {})}.items() if v is not None}
        if "PYTHONDONTWRITEBYTECODE" not in merged:
            merged.pop("PYTHONPYCACHEPREFIX", None)   # this case looks at where Python writes them when nobody says so
        return merged

    def _put_models(self, cmd: list) -> None:
        if self.overnight_model and any("--nightly" in str(c) for c in cmd):
            self.put_overnight_models()   # without one the night job doesn't start the stand-in for it
        if self.draft_model and any("transcribe_meetings" in str(c) for c in cmd):
            self.put_draft_models()
            self.draft_model = False      # once: a case can take them away again

    # processes

    def run(self, cmd: list, *, env: dict | None = None, timeout: int | None = None, ok: bool | None = True,
            stdin: str | None = None, cwd: Path | None = None) -> subprocess.CompletedProcess:
        """Run a command inside the guard. `ok=True` wants exit 0, `ok=False` a failure, `None` takes either."""
        if RUN.stopping:
            raise Skip("the run was stopped")
        self._put_models(cmd)
        cmd = [str(c) for c in cmd]
        merged = self._with(env)
        full = guarded(cmd)
        proc = subprocess.Popen(full, env=merged, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                errors="replace", stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL,
                                cwd=str(cwd or self.root), start_new_session=True)
        limit = timeout or self.timeout
        RUN.live.add(proc.pid)
        try:
            out, err = proc.communicate(stdin, timeout=limit)
        except subprocess.TimeoutExpired:
            _kill(proc)
            out, err = proc.communicate()
            self._log(cmd, f"stopped after {limit} s", out + err)
            raise Stuck(f"{Path(cmd[0]).name} {' '.join(cmd[1:3])} was still running after {limit} s; "
                        f"last output: {_short((err or out or '').strip()[-300:])}") from None
        finally:
            RUN.live.discard(proc.pid)
        if _alive(proc.pid):
            self._left.append(proc.pid)
        done = subprocess.CompletedProcess(cmd, proc.returncode, out, err)
        self._log(cmd, f"exit {proc.returncode}", out + err)
        if ok is True and proc.returncode != 0:
            raise Stuck(f"{Path(cmd[0]).name} {' '.join(cmd[1:3])} exited {proc.returncode}: "
                        f"{_short((err or out).strip()[-500:])}")
        if ok is False and proc.returncode == 0:
            raise AssertionError(f"{Path(cmd[0]).name} {' '.join(cmd[1:3])} was expected to fail and did not: "
                                 f"{_short(out.strip()[-300:])}")
        return done

    def _log(self, cmd: list, end: str, said: str) -> None:
        with open(self.root / "commands.log", "a", encoding="utf-8") as f:
            f.write(f"$ {' '.join(cmd)}\n{end}\n{said}\n")

    def start(self, cmd: list, env: dict | None = None) -> subprocess.Popen:
        """Start a command in the guard and go on, for cases that interrupt it. End it with `stop`.
        What it prints is in the file `proc.said`."""
        self._put_models(cmd)
        merged = self._with(env)
        said = self.root / f"started-{len(self._started) + 1}.log"
        with open(said, "wb") as log:
            proc = subprocess.Popen(guarded([str(c) for c in cmd]), env=merged,
                                    stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                    cwd=str(self.root), start_new_session=True)
        proc.said = said
        RUN.live.add(proc.pid)
        self._started.append(proc)
        return proc

    def stop(self, proc: subprocess.Popen, sig: int = signal.SIGKILL) -> None:
        """Pull the plug: by default the process gets no chance to tidy up."""
        try:
            os.killpg(proc.pid, sig)
        except (ProcessLookupError, PermissionError):
            pass
        proc.wait(10)
        RUN.live.discard(proc.pid)

    def until(self, what: str, ready: Callable, seconds: float = 20):
        """Wait for something to become true, and fail saying what did not."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            value = ready()
            if value:
                return value
            time.sleep(0.05)
        raise AssertionError(f"after {seconds:.0f} s: {what}")

    def cramped(self, cmd: list, kb: int, **kw) -> subprocess.CompletedProcess:
        """Run a command on a disk where no file can grow past `kb`."""
        # Apple's python3 only looks up the real one, and remembers it for a while. When it has forgotten, it asks xcodebuild,
        # which dies of the limit, and then no fake starts. So it is asked just before.
        self.run(["/usr/bin/python3", "-c", "0"])
        return self.run(["/bin/zsh", "-fc", f'ulimit -f {kb * 2}; exec "$@"', "zsh", *cmd], **kw)

    def app(self, *args, **kw) -> subprocess.CompletedProcess:
        """The app under test, as its own copy with its own preferences."""
        if args[0] == "--uitest-ui":
            args += ("-AppleShowScrollBars", "WhenScrolling")   # on a Mac with a mouse they take room, and every page is narrower
        return self.run([self.binary, *args], **kw)

    def pipeline(self, *args, **kw) -> subprocess.CompletedProcess:
        """transcribe_meetings.py, as launchd runs it."""
        return self.run([RUN.python, PIPELINE, *args], **kw)

    def python(self, code: str, *args, **kw):
        """Run a snippet with the repo's modules importable. It answers by calling out(value)."""
        answer = self.out / f"answer-{time.monotonic_ns()}.json"
        head = (f"import json, os, sys\nfrom pathlib import Path\nsys.path.insert(0, {str(ENGINE)!r})\n"
                f"def out(value): Path({str(answer)!r}).write_text(json.dumps(value, default=str))\n")
        done = self.run([kw.pop("python", RUN.python), "-c", head + code, *args], **kw)
        return json.loads(answer.read_text()) if answer.exists() else done

    # fakes

    def plan(self, tool: str, value: object) -> None:
        """What a fake answers. Each fake says in its own file what it reads from its plan."""
        new = self.plans / f"{tool}.new"
        new.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
        new.replace(self.plans / f"{tool}.json")   # whole, for a fake that is reading it at this moment

    def calls(self, tool: str) -> list[dict]:
        """How a fake was called, oldest first: {"argv": [...], "stdin": ..., "env": {...}}."""
        log = self.calls_dir / f"{tool}.jsonl"
        return [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()] if log.exists() else []

    def kept_from_claude(self) -> None:
        """Sending a lecture to Claude is off until someone turns it on. The pipeline shrugs off a call that fails,
        so a case that never said what Claude answers, and so expects no call, fails here when there was one."""
        if self.calls("claude") and not (self.plans / "claude.json").exists():
            raise Stuck(f"something was sent to Claude, which this case does not expect: {_short(self.calls('claude')[0]['stdin'], 200)}")

    def close(self, keep_as: str | None = None) -> str | None:
        """Drop the sandbox, or keep it under results/failures/ so the failure can be looked at."""
        kept = None
        for proc in self._started:
            if proc.poll() is None:
                self.stop(proc)
            RUN.live.discard(proc.pid)   # macOS gives the number to another process one day
        for group in self._left:
            if _alive(group):
                os.killpg(group, signal.SIGKILL)
        for pid, _ in at_work(self.plans):
            end_process(pid)
        # A case may have locked a folder; what is in it still has to be kept, and removed.
        subprocess.run(["/bin/chmod", "-R", "u+rwX", str(self.root)], capture_output=True)
        if keep_as:
            dest = RESULTS / "failures" / keep_as
            shutil.rmtree(dest, ignore_errors=True)
            dest.parent.mkdir(parents=True, exist_ok=True)
            try:
                shutil.copytree(self.root, dest, symlinks=True,
                                ignore=shutil.ignore_patterns("com.apple.python", "*.caf"))
            except (OSError, shutil.Error):
                pass   # a pipe or a file that just went away; the rest is there
            kept = str(dest)
        if not RUN.keep:
            shutil.rmtree(self.root, ignore_errors=True)
        return kept


def stop_everything() -> None:
    """End every command of this run, with what it started."""
    RUN.stopping = True
    for pid in list(RUN.live):
        try:
            os.killpg(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass


def _alive(group: int) -> bool:
    try:
        os.killpg(group, 0)
    except (ProcessLookupError, PermissionError):
        return False
    return True


def at_work(plans: Path | None = None) -> list[tuple[int, Path]]:
    """Every process that was started for a sandbox, or for this one, with the plans folder it was given.
    Its process group is not enough: whatever the app starts gets a group of its own."""
    said = subprocess.run(["/bin/ps", *(("axeww", "-o") if LINUX else ("-AEwwo",)), "pid=,command="], capture_output=True, text=True, errors="replace").stdout
    found = [(int(m[1]), Path(m[2])) for m in re.finditer(r"^ *(\d+) .*? BED_PLANS=(/\S+)", said, re.M)]
    return [(pid, folder) for pid, folder in found if plans in (None, folder)]


def end_process(pid: int, sig: int = signal.SIGKILL) -> None:
    try:
        os.kill(pid, sig)
    except (ProcessLookupError, PermissionError):
        pass


def _kill(proc: subprocess.Popen) -> None:
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(proc.pid, sig)
            proc.wait(2)
            return
        except subprocess.TimeoutExpired:
            continue
        except (ProcessLookupError, PermissionError):
            return


# ---------------------------------------------------------------- things several suites need


@contextmanager
def alone(thing: str):
    """For what the whole Mac has once, such as a global shortcut: one case at a time, also between two runs."""
    with open(Path(tempfile.gettempdir()) / f"lectern-testbed-{thing}.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


_once_lock = threading.Lock()
_once: dict[str, tuple] = {}
_once_locks: dict[str, threading.Lock] = {}


def once(key: str, make: Callable):
    """A value made by the first case that asks for it and shared by the rest of the run. So is the reason it failed."""
    with _once_lock:
        lock = _once_locks.setdefault(key, threading.Lock())
    with lock:
        if key not in _once:
            try:
                _once[key] = (make(), None)
            except Exception as e:  # noqa: BLE001
                _once[key] = (None, e)
        value, error = _once[key]
    if error:
        raise error
    return value


def photo_reader() -> tuple[Path, dict]:
    """The app copy that reads photos, and the environment it needs.

    macOS prepares its text recognition once for each app, and until that is done (about a minute) it finds no text.
    So photos are read by one copy whose bundle ID and home folder stay the same between runs.
    """
    def prepare():
        home = CACHE / "photo-home"
        (home / "Library/Caches").mkdir(parents=True, exist_ok=True)
        with _workers_lock:
            _workers.append(photos := f"{BUNDLE_ID}.photos")
        binary = clone_app(RUN.folder, photos, RUN.binary.parents[2])
        env = {"HOME": home, "CFFIXED_USER_HOME": home}
        box = Box("photo-reader", 150)
        box.write("meetings/Vocab/Calculus.txt", "@match: MATH101\n")
        out = box.out / "ocr.json"
        for _ in range(3):
            box.run([binary, "--selftest-ocr", "2026-10-22", out], ok=None, env=env)
            if out.exists() and load_json(out).get("text"):
                return binary, env
        raise Skip("macOS text recognition does not answer; is the Mac busy?")
    return once("photo-reader", prepare)


def load_json(path: Path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def ffmpeg(*args) -> None:
    subprocess.run([ffmpeg.exe, "-nostdin", "-y", "-loglevel", "error", *map(str, args)], check=True)


ffmpeg.exe = (shutil.which("ffmpeg", path=os.environ.get("PATH", os.defpath) + ":/opt/homebrew/bin:/usr/local/bin")
              or str(REAL_SUPPORT / "runtime/bin/ffmpeg"))


def tone(path: Path, seconds: float = 2, hz: int = 440, volume: float = 0.3) -> Path:
    """A short real audio file: ffmpeg reads it, and it is not silence."""
    path.parent.mkdir(parents=True, exist_ok=True)
    ffmpeg("-f", "lavfi", "-i", f"sine=frequency={hz}:duration={seconds}:sample_rate=16000",
           "-af", f"volume={volume * 8}", "-ac", "1", path)
    return path


def lecture_cases() -> list[dict]:
    return load_json(LECTURES / "catalog.json")["cases"]


def clip(case_id: str) -> Path:
    path = CLIPS / f"{case_id}.m4a"
    if not path.exists():
        raise Skip("no lecture clips; run python3 app/testdata/lectures/fetch.py")
    return path
