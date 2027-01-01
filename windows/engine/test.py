"""Tests the engine on Windows, with the real speech models and a voice of Windows itself.

    python windows/engine/test.py                everything
    python windows/engine/test.py held disk      only the cases with one of these words in their name
    python windows/engine/test.py --list

Run it with the Python that Lectern installs (sherpa_onnx, transcribe_cpp and numpy in it), and with ffmpeg and ffprobe on the PATH.
The models, 4.3 GB, are fetched once into LECTERN_TEST_MODELS, or .cache\\lectern-test-models in the home folder. Everything else happens in a
temporary folder, with an é and a ü in its name. Nothing goes to Claude, and nothing of an installed Lectern is touched.
"""
from __future__ import annotations

import contextlib
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import zipfile
import traceback
import wave
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
ENGINE = ROOT / "engine"
sys.path.insert(0, str(ENGINE))
if sys.platform != "win32":
    raise SystemExit("this is for Windows; app/testbed.sh tests the engine on a Mac")
if not sys.flags.utf8_mode:
    raise SystemExit(subprocess.run([sys.executable, "-X", "utf8", *sys.argv]).returncode)

import ctypes  # noqa: E402

import osdep  # noqa: E402

SAYS = ("Good morning. Today we look at the second law of thermodynamics. Heat flows from a warm body to a cold body, "
        "and never the other way by itself. Please read chapter seven before the next lecture.")
REPLY = ("Excuse me, I have a question. Does the entropy of a refrigerator go down, or does it go up when the motor is running all day?")
MODELS = Path(os.environ.get("LECTERN_TEST_MODELS") or Path.home() / ".cache/lectern-test-models")
SPEAKERS = "speaker-diarization"
CASES: list = []
TMP = Path()     # set in main()
CLIPS = Path()


class Skip(Exception):
    pass


def case(alone: bool = False):
    """A test. `alone`: with nothing beside it, because it measures time or changes the machine."""
    def keep(work):
        work.alone = alone
        CASES.append(work)
        return work
    return keep


def same(got, want, what: str) -> None:
    if got != want:
        raise AssertionError(f"{what}: {str(got)[:1500]!r}, not {str(want)[:1500]!r}")


def true(yes, what: str) -> None:
    if not yes:
        raise AssertionError(what)


def until(ask, seconds: float, what: str):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            got = ask()
        except PermissionError:   # Windows says so of a file at the moment another one takes its place
            got = None
        if got:
            return got
        time.sleep(0.05)
    raise AssertionError(f"not within {seconds} s: {what}")


class Box:
    """A PC of its own: Meetings, support folder, settings."""

    def __init__(self, name: str, meetings: Path | None = None, **settings: str) -> None:
        self.root = TMP / f"{name} Zoé Müller"
        self.support = self.root / "AppData Lectern"
        self.meetings = meetings or self.root / "Lectern"
        self.inbox, self.transcripts = self.meetings / "Inbox", self.meetings / "Transcripts"
        self.caches = self.support / "Caches"
        self.temp = self.root / "Temp"
        for folder in (self.inbox, self.transcripts, self.support, self.temp):
            folder.mkdir(parents=True)
        # The models by a path with an é in it, as in the profile of somebody with such a name.
        subprocess.run(["cmd", "/c", "mklink", "/J", str(self.support / "Models"), str(MODELS)], check=True, capture_output=True)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("ACCURATE", "MODEL_", "LECTERN_"))}
        self.env.update({"LECTERN_GPU": "none"}, LECTERN_SUPPORT=str(self.support), MEETINGS_DIR=str(self.meetings), PYTHONUTF8="1", TEMP=str(self.temp), TMP=str(self.temp),
                        CLASSIFIER="rules", NOTES="0", LAUNCH_AGENTS_DIR=str(self.root / "agents"), CLAUDE_BIN="no-claude-here",
                        ONNX_THREADS="2", **settings)

    def start(self, *args: object, script: str = "transcribe_meetings.py", engine: Path = ENGINE, **more) -> subprocess.Popen:
        return subprocess.Popen([sys.executable, str(engine / script), *map(str, args)], env={**self.env, **more.pop("env", {})}, text=True, encoding="utf-8",
                                stdout=subprocess.PIPE, stderr=more.pop("stderr", subprocess.STDOUT), creationflags=subprocess.CREATE_NO_WINDOW, **more)

    def run(self, *args: object, code: int = 0, **more) -> str:
        proc = self.start(*args, **more)
        said = proc.communicate(timeout=600)[0]
        if proc.returncode != code:
            raise AssertionError(f"{args} ended with {proc.returncode}, not {code}:\n{said[-3000:]}")
        return said

    def python(self, text: str, code: int = 0) -> str:
        """Runs some lines beside the engine's own."""
        file = self.root / f"lines{time.time_ns()}.py"
        file.write_text(f"import sys\nsys.path.insert(0, {str(ENGINE)!r})\n{text}", encoding="utf-8")
        done = subprocess.run([sys.executable, str(file)], env=self.env, capture_output=True, text=True, encoding="utf-8", timeout=300)
        if done.returncode != code:
            raise AssertionError(f"ended with {done.returncode}, not {code}: {done.stdout[-1500:]} {done.stderr[-2500:]}")
        return done.stdout.strip()

    def drop(self, name: str, clip: str = "one.m4a") -> Path:
        """A recording as the app puts it in the Inbox."""
        dest = self.inbox / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(CLIPS / clip, dest)
        dest.with_name(f"{dest.name}.ready").touch()
        return dest

    def json(self, path: Path):
        return json.loads(path.read_text(encoding="utf-8"))

    def lectures(self) -> list[Path]:
        return sorted(p for p in self.transcripts.rglob("*.json") if p.name != "index.json" and "." not in p.stem[17:])

    def blocked(self) -> str:
        said = (self.caches / "meeting-transcriber.status").read_text(encoding="utf-8")
        return next((line[8:] for line in said.splitlines() if line.startswith("blocked ")), "")


def spoken(text: str) -> list[str]:
    return re.sub(r"[^a-z0-9 ]+", " ", text.lower().replace("7", "seven")).split()


def wrong(got: str, want: str) -> float:
    """The share of the words that are wrong."""
    a, b = spoken(got), spoken(want)
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1] / len(b)


def text_of(data: dict) -> str:
    return " ".join(turn["text"] for turn in data["turns"])


def children_of(pid: int) -> list[int]:
    out = subprocess.run(["powershell", "-NoProfile", "-Command",
                          "Get-CimInstance Win32_Process | % { \"$($_.ProcessId) $($_.ParentProcessId)\" }"], capture_output=True, text=True).stdout
    of = {int(a): int(b) for a, b in (line.split() for line in out.splitlines() if line.strip())}
    found, more = [], [pid]
    while more:
        more = [p for p, parent in of.items() if parent in more and p not in found]
        found += more
    return found


def alive(pid: int) -> bool:
    handle = ctypes.windll.kernel32.OpenProcess(0x100000, False, pid)
    if not handle:
        return False
    try:
        return ctypes.windll.kernel32.WaitForSingleObject(handle, 0) != 0
    finally:
        ctypes.windll.kernel32.CloseHandle(handle)


# ---------------------------------------------------------------- small things


@case()
def names_and_paths():
    "Names that Windows does not take become ones it does, and a long title fits in a deep folder."
    for name, want in (("What is entropy?", "What is entropy"), ("9:30 a/b", "9.30 a-b"), ("CON", "_CON"), ("nul.txt", "_nul.txt"), ("ends with. ", "ends with"),
                       ('He said "no"', "He said 'no'"), ("???", "_"), ("Zoé 講義", "Zoé 講義"), ("console", "console")):
        same(osdep.possible_name(name), want, name)
        (TMP / f"names-{osdep.possible_name(name)}").write_text("x")
    box = Box("names")
    deep = box.inbox / "Calculus and Linear Algebra for Engineers"
    title = "2026-11-04 14.10 " + "a very long title about eigenvalues " * 6
    box.drop(f"{deep.name}/{title[:osdep.longest_name(deep) - 14].strip()}.m4a")
    box.run()
    lecture = box.lectures()
    same(len(lecture), 1, "lectures from a recording with a very long name")
    true(all(len(str(p)) < 260 for p in box.meetings.rglob("*")), "every path is one that every program can open")


@case()
def locks_and_open_files():
    "A lock is for one process alone and ends with it, its file can be read meanwhile, and a shared file can be renamed."
    folder = TMP / "locks"
    folder.mkdir()
    path = folder / "lock"
    holder = subprocess.Popen([sys.executable, "-c", f"import sys,time; sys.path.insert(0,{str(ENGINE)!r}); import osdep; f=open({str(path)!r},'w'); f.write('held'); f.flush(); "
                               "osdep.lock(f); print('ok',flush=True); time.sleep(60)"], stdout=subprocess.PIPE, text=True)
    holder.stdout.readline()
    with open(path, "r+") as f:
        same(f.read(), "held", "a locked file read by another process")
        try:
            osdep.lock(f)
            raise AssertionError("two processes hold one lock")
        except BlockingIOError:
            pass
        holder.kill()
        until(lambda: not alive(holder.pid), 5, "the killed holder is gone")
        osdep.lock(f, wait=True)
    a, b = folder / "a", folder / "b"
    a.write_text("a")
    with osdep.open_shared(a) as f:
        osdep.replace(a, b)
        same(f.read(), "a", "a renamed file that is open")
    b_open = open(b)
    true(osdep.held(b), "a file that is open without leave to delete it is held")
    threading.Timer(1.5, b_open.close).start()
    osdep.replace(b, a)   # waits until it is closed
    true(a.exists() and not osdep.held(a), "a rename waits for a file somebody else has open")
    b_open = open(a)
    osdep.PATIENCE, before = 0.3, osdep.PATIENCE
    try:
        osdep.replace(a, b)
        raise AssertionError("a held file was renamed")
    except OSError as e:
        true(osdep.in_the_way(e), f"this error means that the file is held: {e!r}")
    finally:
        osdep.PATIENCE = before
        b_open.close()


@case()
def documents_and_power():
    "What Windows is asked by hand answers: power, network, cores, awake. A .docx and an .rtf have their text."
    true(osdep.on_ac_power() in (True, False), "power")
    true(osdep.on_limited_network() in (True, False), "network")
    true(1 <= osdep.real_cores() <= (os.cpu_count() or 1), f"{osdep.real_cores()} cores of {os.cpu_count()}")
    awake = osdep.keep_awake()
    same(awake.poll(), None, "kept awake")
    awake.terminate()
    awake.wait()
    same(awake.poll(), 0, "no longer kept awake")
    rtf = TMP / "a.rtf"
    rtf.write_bytes(rb"{\rtf1\ansi\ansicpg1252{\fonttbl{\f0 Arial;}}\f0 Entropy \'e9 \u8211? up\par Next}")
    same(osdep.document_text(rtf), "Entropy é – up\nNext", "an .rtf")


@case()
def old_word_files():
    "A Word 97-2003 .doc has its text, which no program of Windows reads for us, and one with a password says so."
    import import_transfer
    import word_doc
    doc = TMP / "a.doc"
    doc.write_bytes(word_doc._doc([("Entropy \u2013 up\r", True), ("\u0394S \u2265 0\r", False)]))
    same(osdep.document_text(doc), "Entropy \u2013 up\n\u0394S \u2265 0\n", "a .doc")
    same(import_transfer.read_words(doc).text, "Entropy \u2013 up\n\u0394S \u2265 0\n", "a .doc that is imported")
    locked = TMP / "locked.doc"
    locked.write_bytes(word_doc._doc([("x\r", True)], flags=0x0300))
    true("password" in (import_transfer.read_words(locked).problem or ""), "a .doc with a password")
    same(Box("worddoc").run("--selftest", script="word_doc.py").strip(), "OK", "word_doc.py's own tests")


@case()
def damaged_documents():
    "A folder with .docx files that are damaged in different ways is previewed all the same: each is one file that can't be read."
    import import_transfer
    folder = TMP / "damaged"
    folder.mkdir()
    import_transfer.write_minimal_docx(folder / "plain.zip", "Monday notes about related rates and limits.")
    with zipfile.ZipFile(folder / "plain.zip") as plain, zipfile.ZipFile(folder / "Good.docx", "w", zipfile.ZIP_DEFLATED) as good:
        good.writestr("word/document.xml", plain.read("word/document.xml"))   # the only entry, so its places are easy to find
    (folder / "plain.zip").unlink()
    whole = (folder / "Good.docx").read_bytes()
    at, name = 30 + len("word/document.xml"), whole.rindex(b"PK\x01\x02")   # its bytes, and its entry in the list at the end
    for title, changes in {"Bad stream": {at: b"\xff" * 20}, "Encrypted": {name + 8: b"\x01"}, "Unknown method": {name + 10: b"\x63"}}.items():
        broken = bytearray(whole)
        for place, new in changes.items():
            broken[place:place + len(new)] = new
        (folder / f"{title}.docx").write_bytes(broken)
        true(import_transfer.read_words(folder / f"{title}.docx").problem, f"{title}: it says that it can't be read")
    plan = import_transfer.preview([folder])
    same([x["title"] for x in plan["lectures"]], ["Good"], "the one that can be read")
    same(sorted(x["name"] for x in plan["unmatched"]), ["Bad stream.docx", "Encrypted.docx", "Unknown method.docx"], "the others")


@case()
def self_tests():
    "The engine's own tests, those that need no program of the Mac's."
    names = ("split", "index", "json", "slides", "acoustics", "live", "naming", "confidence", "chapters", "backfill-words", "math", "questions",
             "publish", "redo", "transfer", "accurate", "capture")
    box = Box("selftests", LECTERN_GPU="NVIDIA GeForce RTX 3060,12288,591.44,8.6")

    def one(name: str) -> str:
        proc = box.start(f"--selftest-{name}")
        try:
            said = proc.communicate(timeout=100)[0]
        except subprocess.TimeoutExpired:
            proc.kill()
            said = "stopped after 100 s: " + proc.communicate()[0]
        return "" if proc.returncode == 0 else f"{name}: {said[-1500:]}"
    with ThreadPoolExecutor(3) as pool:
        bad = [said for said in pool.map(one, names) if said]
    same("\n".join(bad), "", "self-tests that failed")


@case()
def cloud_keys():
    "A key of a cloud client is kept for this Windows user alone, as the app writes it, and a pass gets it back."
    box = Box("cloud keys")
    said = box.python("""
import base64, json, subprocess, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import cloud_clients as cc, osdep

heard = []

class Server(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        heard.append(self.headers.get("Authorization"))
        self.send_response(200)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

server = ThreadingHTTPServer(("127.0.0.1", 0), Server)
threading.Thread(target=server.serve_forever, daemon=True).start()
cc.save_store({"draft": "c", "accurate": None, "clients": [{"id": "c", "name": "Local", "kind": "openai",
    "base_url": f"http://127.0.0.1:{server.server_port}/v1", "model": "whisper-1", "language": "en"}]})
cc.save_keys({"c": "made-up-key"})
kept = cc.keys_path().read_text()
client = cc.active("draft")
print("made-up-key" in kept, '"dpapi:' in kept)
print(client["api_key"], cc.check_key(client, client["api_key"])["status"], heard)
# What .NET's ProtectedData makes, the app's side of the same Windows call, reads too.
made = subprocess.run(["powershell", "-NoProfile", "-Command", "Add-Type -AssemblyName System.Security;"
    "[Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect("
    "[Text.Encoding]::UTF8.GetBytes('from-dotnet'), $null, 'CurrentUser'))"], capture_output=True, text=True, check=True).stdout.strip()
cc.keys_path().write_text(json.dumps({"c": "dpapi:" + made}))
print(cc.active("draft")["api_key"])
cc.keys_path().write_text(json.dumps({"c": "typed-by-hand"}))
print(cc.active("draft")["api_key"])
cc.keys_path().write_text(json.dumps({"c": "dpapi:" + base64.b64encode(b"of another account").decode()}))
print(cc.active("draft"), osdep.unprotect("dpapi:%%"))
""")
    same(said.split("\n"), ["False True", "made-up-key ok ['Bearer made-up-key']", "from-dotnet", "typed-by-hand", "None"], "a key that is kept")


# ---------------------------------------------------------------- models


@case()
def what_a_pc_is_offered():
    "models.py knows Windows' models, and a graphics card that is too small, too old or not there is told so in a sentence."
    box = Box("choices")
    same(box.run("check", script="models.py").strip(), "models: OK", "models.py check")

    def ask(gpu: str) -> dict:
        return json.loads(box.run("choices", "--json", script="models.py", env={"LECTERN_GPU": gpu}))
    without = ask("none")
    same(without["gpu"], None, "no card")
    same([(c["id"], c["fits"]) for c in without["accurate"]], [("off", True), ("cohere2", False), ("cohere2-cpu", True), ("cohere-nano", False)], "without a card")
    same([c["id"] for c in without["accurate"] if c["recommended"]], ["cohere2-cpu"], "the best without a card")
    same([c["id"] for c in without["accurate"] if c["selected"]], ["off"], "chosen without a card")
    same([(c["id"], c["selected"], c["ready"]) for c in without["fast"]], [("cohere-nano", True, True), ("ultra", False, True), ("v2", False, True)], "drafts")
    small, big = ask("NVIDIA GeForce RTX 3050,4096,591.44,8.6"), ask("NVIDIA GeForce RTX 3060,12288,591.44,8.6")
    same([c["id"] for c in small["accurate"] if c["recommended"]], ["cohere2-cpu"], "for 4 GB")
    same([c["id"] for c in big["accurate"] if c["recommended"]], ["cohere2"], "for 12 GB")
    true("has 4 GB" in small["accurate"][1]["why_not"], small["accurate"][1]["why_not"])
    same(json.loads(box.run("status", "--json", script="models.py"))["missing"], [], "missing models")


@case()
def downloads():
    "A download that was cut off goes on where it was, tells how far it is, and one that arrived damaged is not kept."
    box = Box("downloads", FLUIDAUDIO_MODELS=str(TMP / "fresh models"))
    fresh = TMP / "fresh models" / SPEAKERS / "onnx"
    lines = box.run("download", "--draft", "--progress", script="models.py", stderr=subprocess.DEVNULL, env={"FLUIDAUDIO_MODELS": str(MODELS)}).splitlines()
    same(json.loads(lines[-1]), {"finished": True}, "with everything there")
    fresh.mkdir(parents=True)
    said = box.python(f"""
import models, transcribe_meetings as tm
from pathlib import Path
name, (where, size, sha) = max(models.ONNX_FILES["speaker-diarization"].items(), key=lambda f: f[1][1])
whole = Path({str(MODELS)!r}) / {SPEAKERS!r} / "onnx" / name
dest = Path({str(fresh)!r}) / name
part = dest.with_name(name + ".part")
part.write_bytes(whole.read_bytes()[:size // 2])
tm._hf_download("https://huggingface.co/" + where, dest, size, sha)
print(dest.read_bytes() == whole.read_bytes(), part.exists())
dest.unlink()
part.write_bytes(bytes(size))
try:
    tm._hf_download("https://huggingface.co/" + where, dest, size, sha)
except tm.ModelUnavailable as e:
    print("arrived damaged" in str(e), dest.exists(), part.exists())
""")
    same(said.split("\n"), ["True False", "True False False"], "half a file, and a damaged one")
    proc = box.start("download", "--draft", "--progress", script="models.py", stderr=subprocess.DEVNULL)
    first = [json.loads(proc.stdout.readline()) for _ in range(2)]
    true(all(line["total"] > 500_000_000 and 0 <= line["done"] <= line["total"] and line["what"] for line in first), f"progress: {first}")
    proc.kill()
    proc.wait()


@case()
def the_naming_model():
    "Fetched only when asked for, it names a long lecture through the engine, and goes again with its program."
    own = TMP / "namer modèle"   # not the shared folder: with this model there, the other cases' lectures would be named by it
    box = Box("namer", FLUIDAUDIO_MODELS=str(own))
    lines = box.run("download", "--namer", "--only-namer", "--progress", script="models.py", stderr=subprocess.DEVNULL).splitlines()
    same(json.loads(lines[-1]), {"finished": True}, "the download")
    last = json.loads(lines[-2])
    same(last["done"], last["total"], "its progress")
    lecture = ("Good morning everyone. The problem set is due on Friday. Today we look at the second law of thermodynamics. "
               "Entropy of an isolated system never goes down. Heat flows from a warm body to a cold body. A heat engine "
               "can't turn all of its heat into work, and Carnot showed how much it can at best. ") * 300   # more than it reads
    said = box.python(f"""
import transcribe_meetings as tm
print(tm.local_topic({lecture!r}))
""").splitlines()[-1]
    true(re.search("thermo|entrop|heat|carnot", said, re.I), f"the topic: {said!r}")
    same([p.name for p in box.caches.glob(".namer-*")], [], "files with the transcript")
    items = json.loads(box.run("inventory", "--json", script="models.py", stderr=subprocess.DEVNULL))["items"]
    item = next(i for i in items if i["role"] == "Lecture naming")
    same((item["complete"], item["can_remove"], item["bytes"] > 420_000_000), (True, True, True), f"in the inventory: {item}")
    box.run("remove", item["id"], "--json", script="models.py", stderr=subprocess.DEVNULL)
    same([p.name for p in own.rglob("*") if p.suffix in (".gguf", ".exe", ".dll")], [], "left after removing it")
    same(box.run("--ready", script="namer.py", code=1).strip(), "", "not ready any more")


# ---------------------------------------------------------------- transcripts


@case()
def a_recording_becomes_a_transcript():
    "Two voices of Windows in a recording: the words are right, at their times, by two speakers, and everything the app reads is there."
    box = Box("whole")
    box.drop("Physik Übung/2026-11-04 14.10 Heat.m4a", "two.m4a")
    said = box.run()
    true(len(box.lectures()) == 1, said)
    j = box.lectures()[0]
    data = box.json(j)
    length = seconds(CLIPS / "two.wav")
    true(wrong(text_of(data), f"{SAYS} {REPLY}") < 0.12, f"the words: {text_of(data)}")
    true(abs(data["duration"] - length) < 0.3, f"the length: {data['duration']}, not {length}")
    words = [w for t in data["turns"] for w in t.get("words") or []]
    true(len(words) > 40 and all(0 <= w["start"] <= w["end"] <= length + 0.5 for w in words), "every word has its times")
    same([w["start"] for w in words], sorted(w["start"] for w in words), "words in the order of their times")
    turns = [t for t in data["turns"] if "refrigerator" in t["text"] or "thermodynamics" in t["text"]]
    same(len({t["speaker"] for t in turns}), 2, f"speakers of {[(t['speaker'], t['text'][:40]) for t in data['turns']]}")
    for end in (".md", ".srt"):
        true(j.with_suffix(end).stat().st_size > 100, f"the {end}")
    true(b"\r\n" not in j.read_bytes(), "the same line ends as on a Mac")
    entry = box.json(box.transcripts / "index.json")["lectures"][0]
    same((entry["json"], "\\" in json.dumps(entry, ensure_ascii=False)), (j.relative_to(box.transcripts).as_posix(), False), "index.json")
    same([p.name for p in box.inbox.rglob("*") if p.is_file()], [], "left in the Inbox")
    same([p.suffix for p in (box.meetings / "Processed").rglob("*") if p.is_file()], [".m4a"], "in Processed")
    same(box.json(box.caches / "meeting-transcriber.ready")["transcript"], str(j), "what finished last")
    notices = list((box.caches / "notices").glob("*.json"))
    same([box.json(n)["title"] for n in notices], ["Meeting transcribed"], "notices")
    same([p.name for p in box.temp.iterdir()], [], "left in the temporary folder")
    true("this Mac" not in said and " Mac " not in said, f"the log speaks of a PC: {said}")


@case()
def the_other_draft_models():
    "Parakeet Ultra, which runs in sherpa-onnx, and v2 write a transcript too."
    for model in ("ultra", "v2"):
        box = Box(f"parakeet {model}")
        (box.support / "models.json").write_text(json.dumps({"fast": model}))
        box.drop("2026-11-04 14.10 Heat.m4a")
        said = box.run()
        data = box.json(box.lectures()[0])
        same((data["engine"], data["asr_model"]), ("parakeet", model), said)
        true(wrong(text_of(data), SAYS) < 0.12, f"the words of {model}: {text_of(data)}")


@case()
def two_runs_at_once():
    "A second pass ends at once while the first is at work, and each recording is done once."
    box = Box("twice")
    for n in (1, 2):
        box.drop(f"2026-11-0{n} 09.00 Lecture.m4a", "short.m4a")
    first = box.start()
    until(lambda: (box.caches / "meeting-transcriber.job").exists(), 60, "the first run is at work")
    mark = box.caches / "meeting-transcriber.began"
    mark.write_text("1")   # as if it had begun long ago
    began = time.monotonic()
    box.run()
    same(mark.read_text(), "1", "when the first began, which the second leaves alone")
    true(first.poll() is None, "the first is still at work when the second has ended")
    true(time.monotonic() - began < 15, "the second ends at once")
    said = first.communicate(timeout=300)[0]
    same((first.returncode, len(box.lectures()), said.count("processing ")), (0, 2, 2), said)


@case()
def stopped_at_work():
    "A pass that is terminated takes what it started with it, loses nothing, and the next one does the recording."
    box = Box("stopped")
    box.drop("2026-11-04 14.10 Heat.m4a", "two.m4a")
    proc = box.start()
    until(lambda: box.caches.joinpath("meeting-transcriber.job").exists() and '"transcribing"' in box.caches.joinpath("meeting-transcriber.job").read_text(), 90, "it transcribes")
    begun = until(lambda: children_of(proc.pid), 30, "it has started the speech engine")
    proc.kill()
    until(lambda: not any(map(alive, begun)), 10, "what it started is gone too")
    same([p.name for p in box.inbox.iterdir() if p.suffix == ".m4a"], ["2026-11-04 14.10 Heat.m4a"], "the recording")
    box.run()
    same(len(box.lectures()), 1, "lectures after the next run")


@case()
def crash_halfway_through_a_save():
    "Terminated at any of the steps of a save, all of its files are the old ones or, after the next run, all the new ones."
    box = Box("crash")
    folder = box.transcripts / "Physics"
    ends = []
    for step in range(12):
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir()
        for name in ("a.json", "a.md", "gone.txt"):
            (folder / name).write_text("old")
        (folder / "moved.txt").write_text("moves")
        out = subprocess.run([sys.executable, "-c", f"""
import ctypes, sys
from pathlib import Path
sys.path.insert(0, {str(ENGINE)!r})
import transcribe_meetings as tm, osdep
left = {step}
def counted(work):
    def do(*args):
        global left
        if left == 0:
            ctypes.windll.kernel32.TerminateProcess(ctypes.c_void_p(-1), 9)
        left -= 1
        return work(*args)
    return do
osdep.replace, osdep.delete, tm.to_disk = counted(osdep.replace), counted(osdep.delete), counted(osdep.to_disk)
f = Path({str(folder)!r})
tm.save((f / "a.md", "new"), (f / "there.txt", f / "moved.txt"), (f / "a.json", "new"), (f / "gone.txt", None))
"""], env=box.env, capture_output=True, text=True)
        true(out.returncode in (0, 9), out.stderr)
        for plan in (box.caches / "meeting-transcriber-saves").iterdir():   # an empty one is left alone for a minute
            os.utime(plan, (time.time() - 120,) * 2)
        box.python("import transcribe_meetings as tm\ntm.finish_saves()")
        now = {p.name: p.read_text() for p in folder.iterdir()}
        old = {"a.json": "old", "a.md": "old", "gone.txt": "old", "moved.txt": "moves"}
        new = {"a.json": "new", "a.md": "new", "there.txt": "moves"}
        true(now in (old, new), f"stopped at step {step}: {now}")
        same(list((box.caches / "meeting-transcriber-saves").iterdir()), [], "plans that are left")
        ends.append((out.returncode, now == new))
        if out.returncode == 0:
            break
    true((9, False) in ends and (9, True) in ends and ends[-1] == (0, True), f"stopped before, in and after the save: {ends}")


@case()
def old_speakers():
    "Who spoke when in a draft's sound goes after 30 days. Where its folder is a junction, the files it leads to stay."
    box = Box("speakers")
    kept, elsewhere = box.caches / "meeting-transcriber-speakers", box.root / "elsewhere"
    for folder, left in ((kept, []), (elsewhere, ["old.json"])):
        folder.mkdir(parents=True)
        (folder / "old.json").write_text("[]")
        os.utime(folder / "old.json", (time.time() - 31 * 86400,) * 2)
        if folder is elsewhere:
            kept.rmdir()
            subprocess.run(["cmd", "/c", "mklink", "/J", str(kept), str(elsewhere)], check=True, capture_output=True)
        box.python("import transcribe_meetings as tm\ntm.forget_speakers()")
        same([f.name for f in folder.iterdir()], left, f"what is left in {folder.name}")


@case()
def held_open():
    "A recording another program has open waits while the others are done. A lecture with an open file is not renamed by half."
    box = Box("held")
    held = box.drop("2026-11-04 14.10 Held.m4a", "short.m4a")
    box.drop("2026-11-05 14.10 Free.m4a", "short.m4a")
    with open(held, "rb"):
        proc = box.start()
        until(lambda: len(box.lectures()) == 1, 120, "the other recording is done")
        true(proc.poll() is None and held.exists(), "it waits for the one that is open")
    said = proc.communicate(timeout=120)[0]
    same((proc.returncode, len(box.lectures()), held.exists()), (0, 2, False), said)

    j = box.lectures()[0]
    before = {p.name: p.read_bytes() for p in j.parent.iterdir() if p.name.startswith(j.stem)}
    with open(j.with_suffix(".srt")):
        answer = json.loads(box.run("--rename", j, "Entropy: what is it?", code=1, stderr=subprocess.DEVNULL))
        true("open" in answer["error"], f"the reason: {answer}")
    box.run("--write-index")
    now = {p.name: p.read_bytes() for p in j.parent.iterdir()}
    true(all(now.get(name) == was for name, was in before.items()), f"nothing of the lecture has changed: {sorted(now)}")
    answer = json.loads(box.run("--rename", j, "Heat: what is it?", stderr=subprocess.DEVNULL))
    new = Path(answer["transcript"])
    same((new.name, new.exists(), j.exists()), ("Heat. what is it.json", True, False), "the renamed lecture")
    true(all((new.with_suffix(end)).exists() for end in (".md", ".srt")), "its other files have the name too")


@case()
def failed_and_again():
    "A file without sound goes to Failed with a reason, --retry brings it back to its folder, and one that is not there is told."
    box = Box("failed")
    bad = box.inbox / "Physics" / "2026-11-04 14.10 broken.m4a"
    bad.parent.mkdir()
    bad.write_bytes(b"this is no sound" * 100)
    bad.with_name(bad.name + ".ready").touch()
    box.run()
    reasons = box.json(box.caches / "meeting-transcriber-failed.json")
    true(reasons[bad.name]["reason"], "a reason")
    same(((box.meetings / "Failed" / bad.name).exists(), bad.exists()), (True, False), "moved to Failed")
    answer = json.loads(box.run("--retry", bad.name, "never there.m4a", code=1, stderr=subprocess.DEVNULL))
    same((answer["moved"], [f["name"] for f in answer["failed"]], bad.exists()), ([bad.name], ["never there.m4a"], True), "--retry")
    os.remove(bad)
    for left in (box.meetings / "Failed").iterdir():   # what lay beside it, and is fetched when it is read again
        left.unlink()

    # A transcript without sound that could not be imported comes back with what belongs to it.
    failed = box.meetings / "Failed"
    (failed / "Week 1.txt").write_text("Professor  0:00\nGood morning. Today we look at the second law of thermodynamics.\n", encoding="utf-8")
    job = failed / "Week 1.lectern-import.json"
    job.write_text(json.dumps({"transcript": str(box.inbox / "Week 1.txt"), "summary": None, "title": "Week 1", "source": "auto", "extras": []}), encoding="utf-8")
    json.loads(box.run("--retry", job.name, stderr=subprocess.DEVNULL))
    said = box.run()
    same((len(box.lectures()), sorted(p.name for p in failed.iterdir())), (1, []), said)


@case()
def live_draft():
    "A recording that grows, with a header that is behind, is heard while it runs. The pass then takes those words."
    box = Box("live")
    with wave.open(str(CLIPS / "two48.wav")) as w:
        sound, rate = w.readframes(w.getnframes()), w.getframerate()
    sound = sound * 2   # about a minute
    growing = box.root / "2026-11-04 14.10 Heat.wav"
    header = bytearray((CLIPS / "two48.wav").read_bytes()[:44])
    header[40:44] = bytes(4)   # no length yet
    cache, stop, public = box.root / "d.json", box.root / "stop", box.meetings / "live-draft.json"
    with osdep.open_shared(growing, "x+") as f:
        f.buffer.write(bytes(header) + sound[:rate * 2 * 5])
        f.flush()
        proc = box.start("--live", growing, "--cache", cache, "--stop-file", stop, "--publish", public, "--title", "Heat",
                         "--started-at", "2026-11-04T19:10:00Z", env={"LIVE_CHUNK_S": "10", "LIVE_POLL_S": "0.2"})
        until(public.exists, 60, "live-draft.json is there")
        f.buffer.write(sound[rate * 2 * 5:rate * 2 * 40])
        f.flush()
        live = until(lambda: (d := box.json(public))["words"] and d, 90, "words while it records")
        true(live["complete"] is False and live["committed"] < 40.5, f"while it records: {live['committed']} s")
        f.buffer.write(sound[rate * 2 * 40:])
    stop.touch()
    said = proc.communicate(timeout=180)[0]
    same(proc.returncode, 0, said)
    draft = box.json(cache)
    true(draft["complete"], "the draft is whole")
    true(wrong(" ".join(w["text"] for w in draft["words"]), f"{SAYS} {REPLY} {SAYS} {REPLY}") < 0.12, " ".join(w["text"] for w in draft["words"]))
    dest = box.inbox / growing.name
    shutil.copyfile(growing, dest)
    # The app writes the right header when it saves. Here the wrong one stays, as after a crash.
    shutil.copyfile(cache, dest.with_name(f"{dest.stem}.draft.json"))
    dest.with_name(f"{dest.name}.ready").touch()
    said = box.run()
    true("using the live draft" in said, said)
    same(len(box.lectures()), 1, "lectures")

    # The app is killed in the middle of a recording: its live draft ends too.
    lone = subprocess.Popen([sys.executable, "-c", "import subprocess,sys; p=subprocess.Popen(sys.argv[1:]); print(p.pid,flush=True); p.wait()",
                             sys.executable, str(ENGINE / "transcribe_meetings.py"), "--live", str(growing), "--cache", str(cache), "--stop-file", str(box.root / "never"),
                             "--publish", str(public)], env={**box.env, "LIVE_POLL_S": "0.2"}, stdout=subprocess.PIPE, text=True)
    pid = int(lone.stdout.readline())
    time.sleep(2)
    lone.kill()
    until(lambda: not alive(pid), 90, "the live draft ends with the app")


@case()
def by_night_without_a_card():
    "Without a graphics card the accurate pass is off, and says so once, without complaint. A GPU host is asked over ssh."
    box = Box("night")
    box.drop("2026-11-04 14.10 Heat.m4a", "short.m4a")
    (box.support / "models.json").write_text(json.dumps({"fast": "cohere-nano", "accurate": "cohere2"}))
    box.run()
    said = box.run("--nightly", "--force")
    true("accurate pass is off" in said and "FAILED" not in said, said)
    true("accurate off" in (box.caches / "meeting-transcriber.status").read_text(), "the status says that it is off")
    said = box.run("--nightly", "--force", env={"ACCURATE_HOST": "nobody@127.0.0.1"})
    true("127.0.0.1" in said and "Traceback" not in said, said)
    same(len(box.lectures()), 1, "the draft stands")


@case(alone=True)
def by_night_on_the_processor():
    "Without a card and without a venv, Cohere 2.0 reads the lecture again on the processor, and its words have their times."
    box = Box("processor")
    box.drop("2026-11-04 14.10 Heat.m4a", "two.m4a")
    (box.support / "models.json").write_text(json.dumps({"fast": "cohere-nano", "accurate": "cohere2-cpu"}))
    box.env["ONNX_THREADS"] = str(osdep.real_cores())
    box.run()
    said = box.run("--nightly", "--force")
    data = box.json(box.lectures()[0])
    true("upgraded 1 transcript" in said, said)
    same((data["engine"], data["accurate_model"]), ("cohere-asr", "cohere2-cpu"), "who wrote it")
    true(wrong(text_of(data), f"{SAYS} {REPLY}") < 0.08, f"the words: {text_of(data)}")
    same([t["words_from"] for t in data["turns"] if t.get("words_from") != "accurate"], [], "whose times the words have")
    same(len(list((box.caches / "meeting-transcriber-speakers").glob("*.json"))), 1, "answers about who spoke when, for both passes")
    true(box.lectures()[0].with_name(f"{box.lectures()[0].stem}.fast.json").exists(), "the draft is kept")


@case()
def by_night_on_a_card():
    "With a card, the tools and the model, the worker is started as it should be, and its words replace the draft."
    box = Box("card", LECTERN_GPU="NVIDIA GeForce RTX 3060,12288,591.44,8.6")
    box.drop("2026-11-04 14.10 Heat.m4a", "short.m4a")
    (box.support / "models.json").write_text(json.dumps({"fast": "cohere-nano", "accurate": "cohere-nano"}))
    engine = box.root / "engine"
    engine.mkdir()
    for file in [*ENGINE.glob("*.py"), ENGINE / "models.json"]:
        shutil.copyfile(file, engine / file.name)
    (engine / "accurate_worker.py").write_text("""
import json, os, sys, wave
from pathlib import Path
repo = os.environ["ACCURATE_MODEL"]
assert os.environ["ACCURATE_BACKEND"] == "cuda" and os.environ["HF_HUB_OFFLINE"] == "1"
assert repo == "CohereLabs/cohere-transcribe-2.0-nano" and (Path(os.environ["ACCURATE_FOLDER"]) / "config.json").is_file()
wave.open(sys.argv[1]).close()
segments = json.load(open(sys.argv[2], encoding="utf-8"))["segments"]
turns = [{"speaker": s[2], "start": s[0], "end": s[1], "text": s[3] or "", "kept_draft": False} for s in segments]
json.dump({"model": repo, "turns": turns}, open(sys.argv[3], "w", encoding="utf-8"))
print("1 pieces of up to 30 s; 0 failed", file=sys.stderr)
""", encoding="utf-8")
    # The model by its size alone, and a venv that is this Python. Neither is anybody's real one: Models is a folder of this box now.
    os.rmdir(box.support / "Models")   # the junction, not what it leads to
    hub = box.support / "Models"
    hub.mkdir()
    for folder in ("cohere-transcribe-2.0-nano", SPEAKERS):
        subprocess.run(["cmd", "/c", "mklink", "/J", str(hub / folder), str(MODELS / folder)], check=True, capture_output=True)
    box.python("""
import models
for repo in ("CohereLabs/cohere-transcribe-2.0-nano",):
    for name, (size, _) in models.HUB_FILES[repo][1].items():
        path = models.hub_snapshot(repo) / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "wb") as f:
            f.truncate(size)
    ref = models.hf_repo_dir(repo) / "refs/main"
    ref.parent.mkdir(parents=True)
    ref.write_text(models.HUB_FILES[repo][0])
""")
    subprocess.run([sys.executable, "-m", "venv", "--without-pip", str(box.support / "venv")], check=True)
    (box.support / "venv/Lib/site-packages/transformers").mkdir(parents=True)
    box.run(engine=engine)
    said = box.run("--nightly", "--force", engine=engine)
    data = box.json(box.lectures()[0])
    true("upgraded 1 transcript" in said, said)
    same(data["engine"], "cohere-asr", "who wrote it")
    true(box.lectures()[0].with_name(f"{box.lectures()[0].stem}.fast.json").exists(), "the draft is kept")


@case()
def by_a_cloud_client():
    "With a client for both passes, neither needs a speech model on this PC. The client is a server of this test's own."
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    asked: list[str] = []

    class Service(BaseHTTPRequestHandler):
        def log_message(self, *_args) -> None:
            return

        def say(self, what: dict) -> None:
            body = json.dumps(what).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:  # noqa: N802
            self.say({"data": []})

        def do_POST(self) -> None:  # noqa: N802
            self.rfile.read(int(self.headers["Content-Length"]))
            asked.append(self.path)
            self.say({"text": SAYS, "words": [{"word": w, "start": i * 0.2, "end": i * 0.2 + 0.15} for i, w in enumerate(SAYS.split())]})

    box = Box("cloud")
    os.rmdir(box.support / "Models")   # the junction, not what it leads to
    (box.support / "Models").mkdir()
    subprocess.run(["cmd", "/c", "mklink", "/J", str(box.support / "Models" / SPEAKERS), str(MODELS / SPEAKERS)], check=True, capture_output=True)
    server = ThreadingHTTPServer(("127.0.0.1", 0), Service)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        client = {"id": "test", "name": "Test", "kind": "openai", "base_url": f"http://127.0.0.1:{server.server_port}/v1", "model": "whisper-1"}
        (box.support / "cloud-clients.json").write_text(json.dumps({"draft": "test", "accurate": "test", "clients": [client]}))
        (box.support / "cloud-keys.json").write_text(json.dumps({"test": "not-a-key"}))
        said = box.run("download", "--draft", "--progress", "--no-fast", "--accurate", "off", script="models.py", stderr=subprocess.DEVNULL)
        same(json.loads(said.splitlines()[-1]), {"finished": True}, "the speaker labels alone")
        box.drop("2026-11-04 14.10 Heat.m4a", "short.m4a")
        box.run()
        same(box.json(box.lectures()[0])["engine"], "cloud", "who wrote the draft")
        said = box.run("--nightly", "--force")
        true("upgraded 1 transcript" in said, said)
        same(box.json(box.lectures()[0])["engine"], "cloud-asr", "who wrote it in the end")
        true(asked, "nothing was asked of the service")
        same(sorted(p.name for p in (box.support / "Models").iterdir() if not p.name.startswith(".")), [SPEAKERS], "no speech model was fetched")
    finally:
        server.shutdown()
        server.server_close()


@case()
def an_import():
    "A folder with a recording and another app's transcript goes into the Inbox as a pair, and the lecture has both."
    box = Box("import")
    source = box.root / "From Otter"
    source.mkdir()
    shutil.copyfile(CLIPS / "short.m4a", source / "Heat and Work.m4a")
    (source / "Heat and Work.txt").write_text("Professor  0:00\nGood morning. Today we look at the second law of thermodynamics.\n", encoding="utf-8")
    seen = json.loads(box.run("--preview-import", source, stderr=subprocess.DEVNULL))
    same(len(seen["lectures"]), 1, f"lectures in the preview: {seen}")
    landed = json.loads(box.run("--import-inbox", source, stderr=subprocess.DEVNULL))
    same((len(landed["landed"]), landed["failed"]), (1, []), f"the import: {landed}")
    said = box.run()
    same(len(box.lectures()), 1, said)


@case()
def documents_of_a_class():
    "The text of a PDF, a deck, a Word file and an old text file, for the word lists. A damaged one does not stop the others."
    box = Box("documents")
    sys.path.insert(0, str(ROOT / "app/testdata/canvas"))
    import zipfile
    import import_transfer
    import serve
    files = [box.root / name for name in ("wéek.pdf", "damaged.pdf", "deck.pptx", "notes.docx", "old.txt", "formula.pdf")]
    files[0].write_bytes(serve.SLIDES_PDF)
    files[1].write_bytes(b"%PDF-1.4 nothing")
    with zipfile.ZipFile(files[2], "w") as z:
        z.writestr("ppt/slides/slide1.xml", "<p:sld xmlns:a='a' xmlns:p='p'><a:t>Fourier series</a:t></p:sld>")
    import_transfer.write_minimal_docx(files[3], "Eigenvalue decomposition")
    files[4].write_bytes("théorème".encode("cp1252"))
    # A font that calls its letter half of a mathematical 𝐴, as some PDFs from TeX do. pypdf passes the half on.
    names = b"begincmap\n1 begincodespacerange <00> <FF> endcodespacerange\n1 beginbfchar <41> <D835> endbfchar\nendcmap"
    formula = serve.make_pdf([["Hamiltonian A"]]).replace(b"/BaseFont /Helvetica", b"/BaseFont /Helvetica /ToUnicode 9 0 R")
    files[5].write_bytes(formula.replace(b"xref\n", b"9 0 obj\n<< /Length %d >>\nstream\n%s\nendstream\nendobj\nxref\n" % (len(names), names), 1))
    # Git for Windows brings a pdftotext along, which slides.py would take. Most PCs have none, and pypdf reads there.
    path = os.pathsep.join(d for d in os.environ["PATH"].split(os.pathsep) if not (Path(d or ".") / "pdftotext.exe").is_file())
    done = subprocess.run([sys.executable, str(HERE / "read_documents.py")], env={**box.env, "PATH": path, "PYTHONPATH": os.pathsep.join([str(ENGINE), box.env.get("PYTHONPATH", "")])},
                          input=json.dumps([str(f) for f in files]), capture_output=True, text=True, encoding="utf-8", timeout=120, check=True)
    said = [json.loads(line) for line in done.stdout.splitlines()]
    same([Path(s["path"]).name for s in said], [f.name for f in files], "one line for each, in order")
    true("moment of inertia" in said[0]["text"] and "Rolling without slipping" in said[0]["text"], f"both pages of the PDF: {said[0]}")
    true("error" in said[1], "the damaged one says so")
    true("\\ufffd" in done.stdout.splitlines()[5] and "\\ud835" not in done.stdout, f"half a letter is none: {said[5]}")
    same([s["text"].strip() for s in said[2:5]], ["Fourier series", "Eigenvalue decomposition", "théorème"], "the others")


@case(alone=True)
def a_full_disk():
    "On a disk that is full the recording waits in the Inbox, whole, with the reason, and is done when there is room."
    if not ctypes.windll.shell32.IsUserAnAdmin():
        raise Skip("it makes a small disk, which only an administrator can")
    image, letter = TMP / "small.vhdx", next(c for c in "ZYXWVUT" if not Path(f"{c}:/").exists())

    def diskpart(*lines: str) -> None:
        script = TMP / "diskpart.txt"
        script.write_text("\n".join(lines))
        done = subprocess.run(["diskpart", "/s", str(script)], capture_output=True, text=True)
        true(done.returncode == 0, done.stdout)
    diskpart(f'create vdisk file="{image}" maximum=64 type=expandable', f'select vdisk file="{image}"', "attach vdisk", "create partition primary",
             "format fs=ntfs quick", f"assign letter={letter}")
    try:
        box = Box("disk", meetings=Path(f"{letter}:/Meetings"))
        recording = box.drop("2026-11-04 14.10 Heat.m4a", "short.m4a")
        whole = recording.read_bytes()
        filler = open(f"{letter}:/filler", "wb", buffering=0)
        with contextlib.suppress(OSError):
            size = 1 << 20
            while size:
                try:
                    filler.write(bytes(size))
                except OSError:
                    size //= 2
        filler.close()
        said = box.run()
        true("stays in the Inbox" in said, said)
        same((recording.read_bytes() == whole, box.lectures()), (True, []), "the recording and the lectures on the full disk")
        true("disk is too full" in box.blocked(), f"the reason: {box.blocked()!r}")
        same([p.name for p in box.meetings.rglob(".lectern-*")], [], "half-written files")
        os.unlink(f"{letter}:/filler")
        said = box.run()
        same((len(box.lectures()), recording.exists(), box.blocked()), (1, False, ""), said)
    finally:
        diskpart(f'select vdisk file="{image}"', "detach vdisk")


def made_pdf(*pages: tuple[str, str]) -> bytes:
    """A PDF of Helvetica text. A page: what stands in its dictionary beside the size, and its content stream."""
    objects = ["<< /Type /Catalog /Pages 2 0 R >>", "", "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    kids = []
    for extra, content in pages:
        kids.append(f"{len(objects) + 1} 0 R")
        objects.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << /Font << /F 3 0 R >> >> /Contents {len(objects) + 2} 0 R {extra} >>")
        objects.append(f"<< /Length {len(content)} >>\nstream\n{content}\nendstream")
    objects[1] = f"<< /Type /Pages /Kids [{' '.join(kids)}] /Count {len(kids)} >>"
    out, at = "%PDF-1.4\n", []
    for number, body in enumerate(objects, 1):
        at.append(len(out))
        out += f"{number} 0 obj\n{body}\nendobj\n"
    table = "".join(f"{offset:010} 00000 n \n" for offset in at)
    return f"{out}xref\n0 {len(objects) + 1}\n0000000000 65535 f \n{table}trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{len(out)}\n%%EOF".encode("latin-1")


@case()
def a_pdf_timetable():
    "A PDF timetable is read with where its words stand: the columns of a row stay apart, on a turned and cut page too."
    box = Box("pdf")
    path = box.root / "Week ü.pdf"
    # A heading row in one text object, a class in two, a row written as one string with spaces for columns, and a form of day names.
    plain = ("BT /F 10 Tf 100 700 Td (Monday) Tj 150 0 Td (Tuesday) Tj ET BT /F 10 Tf 1 0 0 1 100 650 Tm [(MATH) -20 (101)] TJ ( lecture) Tj ET "
             "q 1 0 0 1 0 -100 cm BT /F 10 Tf 100 700 Td (PHYS110          CIV102) Tj ET Q")
    turned = "q 0 1 -1 0 600 0 cm BT /F 10 Tf 100 500 Td (Friday) Tj ET Q"   # upright once the page is turned by 90
    path.write_bytes(made_pdf(("", plain), ("/Rotate 90 /CropBox [0 0 600 700]", turned)))

    def read() -> dict:
        return json.loads(box.run(path, script="read_timetable.py", engine=HERE, stderr=subprocess.DEVNULL))
    first, second = read()["pages"]
    items = {i["text"]: i for i in first["items"]}
    same(sorted(items), ["CIV102", "MATH101 lecture", "Monday", "PHYS110", "Tuesday"], "the pieces of the page")
    same((round(items["Monday"]["x"], 3), round(items["Tuesday"]["x"], 3), round(items["PHYS110"]["y"], 2)), (0.167, 0.417, 0.75), "where they stand")
    true("MATH" in first["text"], first["text"])
    friday = second["items"][0]
    same((friday["text"], round(friday["x"], 3), friday["w"] < 0.1, friday["h"] < 0.05), ("Friday", 0.143, True, True), f"on the turned page: {friday}")
    path.write_bytes(b"no PDF")
    true("damaged" in read()["error"], "a damaged file says so")


# ---------------------------------------------------------------- running them


def seconds(wav: Path) -> float:
    with wave.open(str(wav)) as w:
        return w.getnframes() / w.getframerate()


def make_clips() -> None:
    """Speech from the voices every Windows has, without playing it."""
    speak = CLIPS / "speak.ps1"
    speak.write_text("""param($out, $a, $b)
Add-Type -AssemblyName System.Speech
$v = New-Object System.Speech.Synthesis.SpeechSynthesizer
$f = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(48000, 'Sixteen', 'Mono')
$names = $v.GetInstalledVoices() | % { $_.VoiceInfo } | ? { $_.Culture.Name -like 'en-*' }
$man = ($names | ? { $_.Gender -eq 'Male' } | select -First 1).Name
$woman = ($names | ? { $_.Gender -eq 'Female' } | select -First 1).Name
$v.SelectVoice($man); $v.SetOutputToWaveFile("$out\\a.wav", $f); $v.Speak($a)
if ($woman) { $v.SelectVoice($woman) }
$v.SetOutputToWaveFile("$out\\b.wav", $f); $v.Speak($b); $v.Dispose()
""", encoding="utf-8-sig")
    subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(speak), str(CLIPS), SAYS, REPLY], check=True)
    sound = b""
    for name in ("a", "b"):
        with wave.open(str(CLIPS / f"{name}.wav")) as w:
            sound += w.readframes(w.getnframes()) + bytes(48000)
    with wave.open(str(CLIPS / "two48.wav"), "wb") as w:
        w.setparams((1, 2, 48000, 0, "NONE", None))
        w.writeframes(sound)

    def convert(source: str, dest: str, *more: str) -> None:
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(CLIPS / source), *more, str(CLIPS / dest)], check=True)
    convert("two48.wav", "two.m4a", "-c:a", "aac")
    convert("two48.wav", "two.wav", "-ar", "16000")
    convert("a.wav", "one.m4a", "-c:a", "aac")
    convert("a.wav", "short.m4a", "-c:a", "aac", "-t", "6")


def main() -> int:
    global TMP, CLIPS
    asked = [a for a in sys.argv[1:] if not a.startswith("--")]
    todo = [c for c in CASES if not asked or any(a in c.__name__ for a in asked)]
    if "--list" in sys.argv:
        print("\n".join(f"{c.__name__}: {c.__doc__}" for c in CASES))
        return 0
    began = time.monotonic()
    MODELS.mkdir(parents=True, exist_ok=True)
    env = {**os.environ, "FLUIDAUDIO_MODELS": str(MODELS), "PYTHONUTF8": "1", "LECTERN_SUPPORT": str(MODELS), "LECTERN_GPU": "none"}
    for model in (["ultra"], ["v2"], ["cohere-nano", "--accurate", "cohere2-cpu"]):
        subprocess.run([sys.executable, str(ENGINE / "models.py"), "download", *model, *(["--draft"] if len(model) == 1 else [])], env=env, check=True)
    print(f"models after {time.monotonic() - began:.0f} s", flush=True)
    results: list[tuple[str, str]] = []
    with tempfile.TemporaryDirectory(prefix="lectern-engine-", ignore_cleanup_errors=True) as tmp:
        TMP = Path(tmp).resolve()
        CLIPS = TMP / "clips"
        CLIPS.mkdir()
        if importlib.util.find_spec("transcribe_cpp") is None:   # an installer from before it had this package
            subprocess.run([sys.executable, "-m", "pip", "install", "-q", "--disable-pip-version-check", "--require-hashes", "--no-deps",
                            "-r", str(HERE / "speech.txt"), "--target", str(TMP / "packages")], check=True)
            (TMP / "packages/transcribe_cpp_native/_native/ggml-vulkan.dll").unlink()   # the installer leaves it out too
            os.environ["PYTHONPATH"] = str(TMP / "packages")
        make_clips()

        def one(work) -> None:
            start = time.monotonic()
            try:
                work()
                how, why = "ok", ""
            except Skip as e:
                how, why = "skipped", str(e)
            except Exception as e:
                how, why = "FAILED", "".join(traceback.format_exception(e)[-3:])
            results.append((how, work.__name__))
            print(f"{how:8}{work.__name__} ({time.monotonic() - start:.0f} s)" + (f"\n{why}" if why else ""), flush=True)
        with ThreadPoolExecutor(3) as pool:
            list(pool.map(one, [c for c in todo if not c.alone]))
        for work in [c for c in todo if c.alone]:
            one(work)
        for box in TMP.glob("*/AppData Lectern"):   # the junctions first: rmtree must never go through one into the models
            for link in (box / "Models", *(box / "Models").glob("*")):
                if link.is_junction():
                    os.rmdir(link)
    bad = [name for how, name in results if how == "FAILED"]
    print(f"{len(results) - len(bad)} of {len(results)} fine after {time.monotonic() - began:.0f} s" + (f"; FAILED: {', '.join(bad)}" if bad else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
