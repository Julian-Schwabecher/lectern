"""A Mac with an Intel processor: it transcribes only at night and on power, with sherpa-onnx, and Apple Silicon notices nothing of that."""
from __future__ import annotations

import array
import json
import os
import plistlib
import re
import threading
import time
import wave
from hashlib import sha256
from pathlib import Path

from bed import ENGINE, FAKES, PIPELINE, RUN, Box, case, expect, load_json, same, tone
from suites.fastpass import ALWAYS, CALC, NEVER, REC, TALK, cohere_ready, drop, header, lecture, made, notices, status, tree
from suites.nightly import NIGHT, Cloud
from suites.nightly import draft as finished_draft
from suites.scripts import HOUR, ago, clock, health, mac
from suites.tools import REC as CLOUD_REC, Server, assign, gpt

INTEL = {"LECTERN_INTEL": "1", "PYTHONPATH": str(FAKES / "intel"), "ONNX_THREADS": "3", "SETTLE_SECONDS": "0", "NAMER": "1",
         "CLASSIFIER": "rules", "NOTES": "0", "EMBED_BIN": "/usr/bin/false", "AWAKE_CHECK": "0.1", "MODELS_CHECKED": "1"}
LATER = "2026-11-05 14.10 Calculus"
OTHERS = "meeting-transcriber"


def models(box: Box, *folders: str) -> None:
    """The models as a download on an Intel Mac leaves them: every file in its full length, with nothing in it."""
    folders = folders or ("parakeet-tdt-0.6b-v2", "speaker-diarization")   # Windows has more of them
    for folder, files in box.python("import models\nout({f: {n: s for n, (_, s, _) in files.items()} for f, files in models.ONNX_FILES.items()})").items():
        for name, size in files.items() if folder in folders else ():
            os.truncate(box.write(f"fluid-models/{folder}/onnx/{name}", ""), size)


def go(box: Box, *args, code: str = "", start: bool = False, here: bool = True, **env):
    """One run of the draft's agent on an Intel Mac. `code` changes the pipeline before it starts."""
    if here:
        models(box)
    box.write("meetings/Vocab/Calculus.txt", CALC)
    how = [PIPELINE] if not code else ["-c", f"import sys\nsys.path.insert(0, {str(PIPELINE.parent)!r})\nimport transcribe_meetings as t\n"
                                             f"sys.argv[0] = 'transcribe_meetings.py'\n{code}\nsys.exit(t.main())"]
    return (box.start if start else box.run)([RUN.python, *how, *args], env={**INTEL, **ALWAYS, **env})


def waits(box: Box, *names: str) -> list[str]:
    return [f"inbox {(box.inbox / f'{n}.m4a').stat().st_ctime:.0f} {n}.m4a" for n in names]


def untouched(box: Box) -> None:
    """Nothing that only an Apple Silicon Mac has was asked for."""
    same([box.calls(t) for t in ("fluidaudiocli", "venv-python")], [[], []], "calls of FluidAudio and of MLX")


@case("intel", "at-night")
def at_night(box: Box):
    "At night and on power a recording becomes a finished transcript with words, their times and speakers, under the class and a name from its text."
    box.json("work/models.json", {"fast": "cohere-nano", "accurate": "cohere2"})   # what a Mac with Apple Silicon had
    box.plan("sherpa_onnx", {"text": "Today we continue with the derivative. What is a limit?", "segments": [[0, 0, 3.1], [1, 3.1, 6]]})
    drop(box, seconds=6)
    run = go(box, TRANSCRIBE_WHEN="overnight", ASR_MODEL="cohere-nano")
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")
    data = lecture(box, f"Calculus/{REC}")
    same([data[k] for k in ("engine", "asr_model", "status", "ready", "accurate_model")], ["parakeet", "v2", "draft-only", True, "off"], "what made it")
    words = [w for t in data.get("all_turns") or data["turns"] for w in t["words"]]
    same([(w["text"], w["start"], w["end"], w["confidence"]) for w in words[:3]],
         [("Today", 0, 0.24, 0.9512), ("we", 0.6, 0.84, 0.9512), ("continue", 1.2, 1.44, 0.9512)], "the first words")
    same(len({t["speaker"] for t in data.get("all_turns") or data["turns"]}), 2, "speakers")
    same(header(box, f"Calculus/{REC}"), "- Fast draft (Parakeet v2); the accurate pass is off, so this is the transcript", "the header")
    same(status(box)[:2] + status(box)[-1:], ["overnight", f"night 0 24 {(box.caches / 'meeting-transcriber.ready').stat().st_mtime:.0f}", "accurate off"], "what the watchdog reads")
    said = [line[20:] for line in run.stdout.splitlines() if "awake" in line or "sleep" in line]
    same(said, ["keeping this Mac awake while the pass works", "this Mac may sleep again: the pass is done"], "how it was kept awake")
    untouched(box)


for name, setting in (("overnight", "overnight"), ("soon", "soon"), ("plugged", "plugged"), ("nonsense", "whenever"), ("nothing", None)):
    @case("intel", f"by-day-{name}", args=(setting,))
    def by_day(box: Box, setting):
        "By day nothing is transcribed, whatever the agent says about when, and the recording waits where the watchdog sees it."
        drop(box)
        go(box, TRANSCRIBE_WHEN=setting, ONLY_ON_AC="0", **NEVER)
        same(tree(box), [f"Inbox/{REC}.m4a", "Transcripts/index.json"], "the Meetings folder")
        same(status(box), ["overnight", "night 0 0 0", *waits(box, REC), "accurate off"], "what the watchdog reads")
        same((box.calls("sherpa_onnx"), box.calls("caffeinate"), notices(box)), ([], [], []), "models used, times kept awake, notifications")


@case("intel", "on-battery")
def on_battery(box: Box):
    "At night on battery nothing is transcribed either."
    box.plan("pmset", {"ac": False})
    drop(box)
    go(box)
    same((tree(box), box.calls("sherpa_onnx")), ([f"Inbox/{REC}.m4a", "Transcripts/index.json"], []), "the Meetings folder, and models used")


for name, ends in (("night-ends", "t.NIGHT_START = t.NIGHT_END = 0"), ("power-goes", "t.on_ac_power = lambda: False")):
    @case("intel", name, args=(name, ends))
    def night_ends(box: Box, name, ends):
        "A recording that was begun is finished when the night ends or the plug is pulled, and the next one waits. The Mac stays awake for it past the night, but not on battery."
        drop(box), drop(box, f"{LATER}.m4a")
        box.plan("sherpa_onnx", {"text": TALK, "sleep": 1})
        run = go(box, code=f"""real = t.write_job
def begun(*a, **k):
    real(*a, **k)
    {ends}
t.write_job = begun""")
        same(tree(box), sorted([f"Inbox/{LATER}.m4a", f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")
        expect("the night is over, or this Mac is not on power: 1 recording(s) wait for the next one" in run.stdout, run.stdout)
        expect(f"this Mac may sleep again: {'the pass is done' if name == 'night-ends' else 'it is not on power'}\n" in run.stdout, run.stdout)
        same([s for s in status(box) if s.startswith("inbox")], waits(box, LATER), "what the watchdog reads")


@case("intel", "named-file")
def named_file(box: Box):
    "Someone who names a recording gets it transcribed now, by day and on battery. One in the Inbox is filed as at night."
    box.plan("pmset", {"ac": False})
    drop(box)
    go(box, box.inbox / f"{REC}.m4a", **NEVER)
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")


@case("intel", "no-live-draft")
def no_live(box: Box):
    "Nothing is transcribed while a recording is made, also not at night on power."
    audio = drop(box)
    done = go(box, "--live", audio, "--cache", box.root / "live.json", "--stop-file", box.root / "stop")
    same((box.calls("sherpa_onnx"), (box.root / "live.json").exists(), (box.meetings / "live-draft.json").exists()), ([], False, False), "models used, and drafts")
    expect("transcribes at night" in done.stdout, done.stdout)


def spoken(path: Path, seconds: int) -> Path:
    """Sound in which every second is a word of its own: the volume is its number."""
    with wave.open(str(path), "wb") as w:
        w.setparams((1, 2, 16000, 0, "NONE", None))
        for n in range(1, seconds + 1):
            part = array.array("h", [0] * 16000)
            part[4800:11200] = array.array("h", [round(n / 1000 * 32768)] * 6400)
            w.writeframes(part.tobytes())
    return path


@case("intel", "long-recording")
def long_recording(box: Box):
    "A recording longer than the model hears at once is heard in windows: every word comes once, in order and at its own time."
    box.plan("sherpa_onnx", {"levels": True})
    models(box)
    got = box.python(f"""import transcribe_meetings as t
t.ASR_MODEL = "v2"
out([[w.text, w.start] for w in t.transcribe_onnx(Path({str(spoken(box.root / 'long.wav', 200))!r}))])""", env=INTEL)
    same([w for w, _ in got], [f"w{n}" for n in range(1, 201)], "the words")
    expect(all(abs(at - (n + 0.3)) < 0.11 for n, (_, at) in enumerate(got)), f"times: {got[:40]}")
    same(len(box.calls("sherpa_onnx")), 7, "windows")


@case("intel", "speakers-from-the-name")
def speaker_hint(box: Box):
    "The number of people in a recording's name reaches the speaker model."
    drop(box, "2026-11-04 14.10 Calculus (3 people).m4a")
    go(box)
    asked = [a for c in box.calls("sherpa_onnx-speakers") for a in c["argv"] if a.startswith("clusters")]
    same(asked, ["clusters=3"], "speakers asked for")


# ---------------------------------------------------------------- what goes wrong

GOOD, BAD = f"{LATER}.m4a", f"{REC}.m4a"


@case("intel", "failed-recording")
def failed_recording(box: Box):
    "A recording the models can't do goes to Failed with the reason, and the next one is transcribed all the same."
    for plan, why in (({"error": 440}, "the speech engine failed: RuntimeError: bad allocation"), ({"dies": 440}, "the speech engine stopped: exit 139")):
        box.plan("sherpa_onnx", {"text": TALK, **plan})
        drop(box, BAD)
        os.utime(tone(box.inbox / GOOD, 2, hz=900), (time.time() - 600,) * 2)
        go(box)
        same(sorted(p.name for p in (box.meetings / "Failed").glob("*.m4a")), [BAD], f"in Failed with {plan}")
        same(box.files(box.inbox), [], "in the Inbox")
        expect((box.transcripts / f"Calculus/{LATER}.json").exists(), "the next recording was not transcribed")
        same(load_json(box.caches / "meeting-transcriber-failed.json")[BAD]["reason"], why, "the reason")
        for p in [*(box.meetings / "Failed").iterdir(), *(box.meetings / "Processed/Calculus").iterdir(), *(box.transcripts / "Calculus").iterdir()]:
            p.unlink()


@case("intel", "failed-speakers")
def failed_speakers(box: Box):
    "When only the speaker model dies on a recording, that one goes to Failed and says so."
    box.plan("sherpa_onnx", {"speakers_die": True})
    drop(box)
    go(box)
    same(load_json(box.caches / "meeting-transcriber-failed.json")[BAD]["reason"], "the speaker labels failed: exit 139", "the reason")


@case("intel", "engine-dies-once")
def dies_once(box: Box):
    "An engine that dies in the middle is started again, and the recording loses nothing."
    box.plan("sherpa_onnx", {"text": TALK, "dies_once": True})
    drop(box)
    run = go(box)
    same(" ".join(t["text"] for t in lecture(box, f"Calculus/{REC}")["turns"]), TALK, "the words")
    expect("the speech engine stopped, and starts again: exit 139" in run.stdout, run.stdout)


for name, how, said in (("missing", "import", "is not on this Mac yet, so recordings wait in the Inbox. Open Lectern, which installs it."),
                        ("broken", "models", "does not start, so recordings wait in the Inbox. Details are in the log.")):
    @case("intel", f"engine-{name}", args=(how, said))
    def no_engine(box: Box, how, said):
        "Without an engine that starts no recording is to blame: all wait, by day the reason stays, and the next good night does them."
        box.plan("sherpa_onnx", {"missing": how})
        drop(box), drop(box, GOOD)
        blocked = f"blocked Lectern's speech engine {said}"
        go(box, code="import models\nmodels.onnx_damaged = lambda folder: []")
        same(status(box)[0], blocked, "what the watchdog reads")
        if how == "models":   # by day the run looks whether the package is there, and here it is
            go(box, **NEVER)
            same(status(box)[0], blocked, "what it reads the next day")
        same(tree(box), [f"Inbox/{BAD}", f"Inbox/{GOOD}", "Transcripts/index.json"], "the Meetings folder")
        box.plan("sherpa_onnx", {"text": TALK})
        go(box)
        same((box.files(box.inbox), [s for s in status(box) if s.startswith("blocked")]), ([], []), "the Inbox after the next night, and what is blocked")


@case("intel", "damaged-model")
def damaged_model(box: Box):
    "When the engine doesn't start because a model has the right length and the wrong contents, that file is deleted, so that the next run fetches it. A good one stays, and so do the recordings."
    good = b"as it was downloaded"
    box.plan("sherpa_onnx", {"missing": "models"})
    drop(box)
    folder = box.root / "fluid-models/parakeet-tdt-0.6b-v2/onnx"
    box.write(str((folder / "good.onnx").relative_to(box.root)), good.decode())
    box.write(str((folder / "bad.onnx").relative_to(box.root)), "\0" * len(good))
    box.write("fluid-models/speaker-diarization/onnx/good.onnx", good.decode())
    files = {n: ("someone/a-model/resolve/abc123/" + n, len(good), sha256(good).hexdigest()) for n in ("good.onnx", "bad.onnx")}
    listed = {"parakeet-tdt-0.6b-v2": files, "speaker-diarization": {"good.onnx": files["good.onnx"]}}
    run = go(box, here=False, code=f"import models\nmodels.ONNX_FILES = {listed!r}")
    same(box.files(folder), ["good.onnx"], "the model's files")
    same(status(box)[0], "blocked A speech model on this Mac was damaged, so Lectern downloads it again. Recordings wait in the Inbox until then.", "what the watchdog reads")
    expect("is damaged (bad.onnx)" in run.stdout, run.stdout)
    same(tree(box), [f"Inbox/{BAD}", "Transcripts/index.json"], "the Meetings folder")


@case("intel", "damaged-model-that-loads")
def damaged_model_loads(box: Box):
    "A damaged model can load and hear other words. It is read before it is used, and fetched again in the same run; without a network the recording waits."
    good, name = b"as it was downloaded", "parakeet-tdt-0.6b-v2"
    files = {n: ("someone/a-model/resolve/abc123/" + n, len(good), sha256(good).hexdigest())
             for n in ("encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt")}
    voices = {n: files["tokens.txt"] for n in ("segmentation.onnx", "embedding.onnx")}
    for folder, there in ((name, files), ("speaker-diarization", voices)):
        for n in there:
            box.write(f"fluid-models/{folder}/onnx/{n}", good.decode())
    bad = box.root / f"fluid-models/{name}/onnx/encoder.int8.onnx"
    bad.write_bytes(b"\0" * len(good))
    box.plan("sherpa_onnx", {"text": TALK})
    drop(box)
    code = f"import models\nmodels.ONNX_FILES = {({name: files, 'speaker-diarization': voices})!r}\n"
    offline = go(box, here=False, code=code, MODELS_CHECKED=None)
    same((bad.exists(), box.calls("sherpa_onnx"), tree(box)), (False, [], [f"Inbox/{BAD}", "Transcripts/index.json"]), "without a network: the file, models used, and the Meetings folder")
    expect(f"{name} is damaged (encoder.int8.onnx)" in offline.stdout, offline.stdout)
    bad.write_bytes(b"\0" * len(good))
    fetch = f"def fetch(url, dest, size, sha=None):\n    if not dest.exists(): dest.write_bytes({good!r})\nt._hf_download = fetch\nsys.modules['transcribe_meetings']._hf_download = fetch"
    go(box, here=False, code=code + fetch, MODELS_CHECKED=None)
    same((bad.read_bytes(), box.files(box.inbox)), (good, []), "the file and the Inbox after a run with a network")
    same(" ".join(t["text"] for t in lecture(box, f"Calculus/{REC}")["turns"]), TALK, "the words")


@case("intel", "model-that-cannot-be-read")
def model_unreadable(box: Box):
    "A model that can't be read just now is not a damaged one: only a disk that fails deletes it."
    box.write("fluid-models/x/onnx/a", "good")
    said = box.python("""import errno
from pathlib import Path
import models
models.ONNX_FILES = {"x": {"a": ("w", 4, "0")}}
real = Path.open
def fails(code):
    def opened(self, *a, **k):
        raise OSError(code, "no")
    Path.open = opened
    try:
        return models.onnx_damaged("x"), (models.onnx_dir("x") / "a").exists()
    finally:
        Path.open = real
out([fails(errno.EMFILE), fails(errno.EACCES), fails(errno.EIO)])""", env=INTEL)
    same(said, [[[], True], [[], True], [["a"], False]], "what is called damaged, and whether the file stays")


HURRY = "t.STARTS_IN_S = t.CLIP_IN_S = t.SPEAKERS_IN_S = 3"


@case("intel", "engine-hangs-once")
def hangs_once(box: Box):
    "An engine that is stuck is ended and started again, and the recording loses nothing."
    box.plan("sherpa_onnx", {"text": TALK, "hangs": "once"})
    drop(box)
    run = go(box, code=HURRY)
    same(" ".join(t["text"] for t in lecture(box, f"Calculus/{REC}")["turns"]), TALK, "the words")
    expect("the speech engine stopped, and starts again: no answer for 0.05 minutes" in run.stdout, run.stdout)


for name, reason in (("always", "the speech engine stopped: no answer for 0.05 minutes"), ("speakers", "the speaker labels failed: no answer for 0.05 minutes")):
    @case("intel", f"engine-hangs-{name}", args=(name, reason))
    def hangs(box: Box, name, reason):
        "A recording the engine gets stuck on every time goes to Failed and says so."
        box.plan("sherpa_onnx", {"text": TALK, "hangs": name})
        drop(box)
        go(box, code=HURRY)
        same(load_json(box.caches / "meeting-transcriber-failed.json")[BAD]["reason"], reason, "the reason")


@case("intel", "engine-never-starts")
def never_starts(box: Box):
    "An engine that gets stuck on its start is no recording's fault: they wait."
    box.plan("sherpa_onnx", {"hangs": "models"})
    drop(box)
    go(box, code=HURRY + "\nimport models\nmodels.onnx_damaged = lambda folder: []")
    same(tree(box), [f"Inbox/{BAD}", "Transcripts/index.json"], "the Meetings folder")
    expect("does not start" in status(box)[0], status(box))


@case("intel", "engine-renewed")
def engine_renewed(box: Box):
    "An engine that doesn't start with good models is installed again, once a night, and only in Lectern's own Python."
    site = "support/runtime/python/lib/python3.12/site-packages"
    box.write("pipeline/install-runtime.sh", 'print "$LECTERN_SUPPORT" >> "$LECTERN_SUPPORT/installs"\n')
    box.write("support/runtime/python/bin/python3", "")
    say = f"""import sys
from pathlib import Path
import transcribe_meetings as t
t.HERE = Path({str(box.root / 'pipeline')!r})
def renew(python):
    sys.executable = str(python)
    t.renew_engine()
    return (t.ENGINE_RENEWED.exists(), len(list(Path({str(box.root / site)!r}).glob('*.dist-info'))))
real = sys.executable
"""
    def info():
        box.write(f"{site}/sherpa_onnx-2.0.4.dist-info/METADATA", "x")
        box.write(f"{site}/sherpa_onnx_core-2.0.4.dist-info/METADATA", "x")
    info()
    own = box.root / "support/runtime/python/bin/python3"
    env = {**INTEL, "LECTERN_SUPPORT": str(box.root / "support")}
    same(box.python(say + "out(renew(real))", env=env), [False, 2], "with another Python: whether it was tried, and what says that the engine is there")
    same(box.python(say + f"out(renew({str(own)!r}))", env=env), [True, 1], "with Lectern's own")
    info()
    same(box.python(say + f"out(renew({str(own)!r}))", env=env), [True, 2], "a second time in the same night")
    same((box.root / "support/installs").read_text().splitlines(), [str(box.root / "support")], "the installs")


@case("intel", "missing-model")
def missing_model(box: Box):
    "Without its model, and no way to get it, a recording waits in the Inbox and the reason is said. Nothing half of it counts as the model."
    drop(box)
    go(box, here=False)
    same(tree(box), [f"Inbox/{BAD}", "Transcripts/index.json"], "the Meetings folder")
    same(status(box)[0], "blocked The speech model is not on this Mac yet, so recordings wait in the Inbox. Lectern needs the internet once to download it.", "what the watchdog reads")
    same(box.calls("sherpa_onnx"), [], "models used")
    expect(tool(box, "status", "--draft").startswith("missing draft:v2, diarizer:pyannote"), "what the app is told")


# ---------------------------------------------------------------- the models


def tool(box: Box, *args, **env) -> str:
    return box.run([RUN.python, ENGINE / "models.py", *args], env={**INTEL, **env}).stdout


@case("intel", "model-list")
def model_list(box: Box):
    "The choice of another kind of Mac becomes one of this kind's models, and nothing for MLX is wanted unless another machine does the accurate pass."
    box.json("work/models.json", {"fast": "ultra", "accurate": "cohere2"})
    here = json.loads(tool(box, "status", "--json", DIARIZER="nemotron"))
    same([here[k] for k in ("fast", "accurate", "diarizer", "missing")], ["v2", "off", "pyannote", ["draft:v2", "diarizer:pyannote"]], "what is wanted")
    same(json.loads(tool(box, "status", "--json", "--fast", "cohere-nano", "--accurate", "qwen06"))["missing"], ["draft:v2", "diarizer:pyannote"], "what is wanted when the app asks for more")
    there = json.loads(tool(box, "status", "--json", "--host", "me@gpu"))
    same((there["accurate"], there["accurate_ready"]), ("cohere2", True), "with a GPU host")
    models(box)
    same(tool(box, "download", "--namer"), "draft v2 already downloaded\nspeaker labels pyannote already downloaded\naccurate pass model skipped\n", "with all of it there")
    rows = json.loads(tool(box, "inventory", "--json"))["items"]
    same([(r["id"], r["status"], r["can_remove"]) for r in rows], [("draft:v2", "In use", False), ("diarizer:pyannote:speaker-diarization", "In use", False)], "the list")
    os.truncate(box.root / "fluid-models/parakeet-tdt-0.6b-v2/onnx/encoder.int8.onnx", 1000)
    same(tool(box, "status", "--draft"), "missing draft:v2\n", "with a file that was cut off")
    box.write("fluid-models/parakeet-tdt-0.6b-v2/Encoder.mlmodelc/coremldata.bin", "x")
    same(tool(box, "status", "--draft"), "missing draft:v2\n", "with the Core ML files of the same model")


BITS = {"big.onnx": bytes(i % 251 for i in range(300_000)), "tokens.txt": b"a 0\n"}


@case("intel", "model-download")
def model_download(box: Box):
    "The models come from fixed addresses and are checked: damaged bytes are thrown away, a cut-off file is continued, and until the last file is there it is no model."
    broken: dict = {}

    def answer(path, _):
        if path.startswith("/api/"):
            return 200, {"id": "a model"}
        name = path.rsplit("/", 1)[1]
        start = int(server.seen[-1][2].get("Range", "bytes=0-")[6:-1])
        return broken.get(name) or (206 if start else 200, BITS[name][start:])
    folder = box.root / "fluid-models/parakeet-tdt-0.6b-v2/onnx"
    with Server(answer) as server:
        files = {n: (f"someone/a-model/resolve/abc123/{n}", len(b), sha256(b).hexdigest()) for n, b in BITS.items()}
        script = box.write("models-here.py", f"import os, sys, urllib.request as web\nsys.path.insert(0, {str(ENGINE)!r})\n" + f"""
real = web.urlopen
def here(request, **more):
    request.full_url = request.full_url.replace("https://huggingface.co", {server.url!r})
    return real(request, **more)
web.urlopen = here
import models
models.ONNX_FILES = {{f: {files!r} for f in models.ONNX_FILES}}
sys.exit(models.main(["download", "--draft"]))
""")

        def fetch(code: int) -> list[str]:
            server.seen.clear()
            same(box.run([RUN.python, script], ok=None, env=INTEL).returncode, code, "exit code")
            return box.files(folder)
        broken["big.onnx"] = (200, b"w" * 300_000)
        same(fetch(1), [".downloading"], "after damaged bytes")
        broken["big.onnx"] = (200, BITS["big.onnx"][:1000], 300_000)
        same(fetch(1), [".downloading", "big.onnx.part"], "after a lost connection")
        broken.clear()
        broken["tokens.txt"] = (503, "busy")
        same(fetch(1), [".downloading", "big.onnx"], "after the first file")
        same(server.seen[0][1:2] + (server.seen[0][2].get("Range"),), ("/someone/a-model/resolve/abc123/big.onnx", "bytes=1000-"), "what was asked for")
        broken.clear()
        same(fetch(0), ["big.onnx", "tokens.txt"], "at the end")
        same({n: (folder / n).read_bytes() for n in BITS}, BITS, "the files")
        fetch(0)
        same(server.seen, [], "what a second run asks for")


# ---------------------------------------------------------------- the night agent


def nightly(box: Box, **env):
    return box.pipeline("--nightly", env={**INTEL, **NIGHT, **env})


@case("intel", "night-agent")
def night_agent(box: Box):
    "The accurate pass's own agent finds nothing to do on this Mac, starts nothing, and ends well."
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    finished_draft(box)
    box.plan("sherpa_onnx", {"missing": "import"})
    done = nightly(box)
    same([line[20:] for line in done.stdout.splitlines()], ["0 accurate transcript(s) got chapter breaks", "0 transcript(s) got maths LaTeX",
                                                            "accurate pass is off (model choice); drafts stand"], "what it says")
    untouched(box)


@case("intel", "night-agent-cloud")
def night_agent_cloud(box: Box):
    "A cloud client still makes the accurate version, by day too, and no model runs on this Mac for it."
    j = finished_draft(box)
    with Cloud(box, ["Today we define the derivatives."]):
        nightly(box, **NEVER)
    same((load_json(j)["status"], load_json(j)["turns"][0]["text"]), ("accurate", "Today we define the derivatives."), "the lecture")
    same((box.calls("sherpa_onnx-speakers"), box.calls("sherpa_onnx")), ([], []), "models used")


@case("intel", "cloud-draft-without-times")
def cloud_draft(box: Box):
    "The draft of a cloud client waits for the night as well. One that gives no times gets those of this Mac's own engine."
    box.plan("sherpa_onnx", {"text": "Today we define the derivative."})
    with Server(gpt(lambda body: "Today we define the derivatives.")) as service:
        assign(box, "openai", service.url, "gpt-transcribe")
        go(box, **NEVER)
        same((service.seen, box.calls("sherpa_onnx"), [f.name for f in box.inbox.iterdir()]), ([], [], [f"{CLOUD_REC}.wav"]), "by day")
        go(box)
    data = lecture(box, f"Calculus/{CLOUD_REC}")
    same((data["engine"], [(w["text"], w["start"]) for t in data["turns"] for w in t["words"]]),
         ("cloud", [("Today", 0), ("we", 0.8), ("define", 1.6), ("the", 2.4), ("derivatives.", 3.2)]), "the transcript")
    untouched(box)


@case("intel", "gpu-host-gets-a-draft")
def gpu_host(box: Box):
    "With a GPU machine in Set up… the night's transcript is a draft for it, although this Mac's own agent is not told of that machine."
    box.json("work/setup.json", {"completed": True, "host": "me@gpu"})
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    drop(box)
    go(box)
    data = lecture(box, f"Calculus/{REC}")
    same((data["status"], data["ready"], data["accurate_model"]), ("draft", False, "cohere2"), "the transcript")


@case("intel", "study-notes")
def study_notes(box: Box):
    "Study notes, once they are turned on, are written from the night's transcript, because no better one comes."
    box.write("meetings/Vocab/Calculus.txt", f"@match: Calc\n@folder: {box.root / 'school/MATH101/Lectures'}\n")
    finished_draft(box, status="draft-only", ready=True, duration=1200, sound=False)
    ask = "import transcribe_meetings as t\nout([j.stem for j in t.notes_due()])"
    same(box.python(ask, env=INTEL), [REC], "due on an Intel Mac")
    same(box.python(ask, env={"LECTERN_INTEL": "0"}), [], "due with Apple Silicon")
    finished_draft(box, status="draft", duration=1200, sound=False)
    same(box.python(ask, env=INTEL), [], "due while another machine still makes the accurate version")


@case("intel", "hours-by-hand")
def hours_by_hand(box: Box):
    "A run by hand keeps the hours of the draft's agent. Those of the other agent are never."
    for agent, hours in (("", {"NIGHT_START": "2", "NIGHT_END": "5"}), (".nightly", NEVER)):
        (box.agents / f"com.{os.environ['USER']}.{OTHERS}{agent}.plist").write_bytes(plistlib.dumps({"EnvironmentVariables": hours}))
    drop(box)
    go(box, NIGHT_START=None, NIGHT_END=None, TZ=f"Etc/GMT{(time.gmtime().tm_hour - 12):+d}" if time.gmtime().tm_hour != 12 else "UTC")
    same(status(box)[:2], ["overnight", "night 2 5 0"], "the hours")


# ---------------------------------------------------------------- the watchdog

WAITED = "1 recording has waited in Meetings/Inbox since {}. This Mac transcribes them between 01:00 and 07:00, when it is awake and on power."
for name, arrived, done, late in (("for-tonight", 25, None, False), ("night-missed", 27, None, True), ("nights-missed", 80, 75, True),
                                  ("night-too-short", 80, 5, False)):
    @case("intel", f"watchdog-{name}", args=(arrived, done, late))
    def watchdog(box: Box, arrived, done, late):
        "A recording that waits for the night is not late, nor one of many that take several nights. When a whole night did none of them it is, with what a night needs."
        since = ago(arrived * 60)
        mac(box, status=("overnight", f"night 1 7 {ago(done * 60) if done else 0}", f"inbox {since} a.m4a", "accurate off"))
        same(health(box), [WAITED.format(clock(since))] if late else ["All good."], "what is wrong")


# ---------------------------------------------------------------- Apple Silicon


@case("intel", "apple-silicon-unchanged")
def apple_silicon(box: Box):
    "With Apple Silicon nothing of this is used: not the engine, its list of models or its hours, and a draft is made at once."
    box.plan("sherpa_onnx", {"missing": "import"})
    box.plan("fluidaudiocli", {"text": TALK})
    drop(box)
    cohere_ready(box)
    go(box, LECTERN_INTEL="0", MODEL_FAST="cohere-nano", MODEL_ACCURATE="off", TRANSCRIBE_WHEN="soon", **NEVER)
    data = lecture(box, f"Calculus/{REC}")
    same((data["engine"], data["asr_model"]), ("cohere", "cohere-nano"), "what made it")
    same([c["argv"][0] for c in box.calls("fluidaudiocli")], ["process", "cohere-transcribe"], "FluidAudio's commands")
    same(([s for s in status(box) if not s.startswith("draft")], box.calls("caffeinate")), (["accurate off"], []), "what the watchdog reads, and times kept awake")
    asked = "import models, runtime, sys, transcribe_meetings as t\nout([runtime.intel_mac(), runtime.onnx_engine(), models.load_catalog()['default_fast'], len(models._table('fast')), t.TRANSCRIBE_WHEN, 'intel_engine' in sys.modules])"
    same(box.python(asked, env={"LECTERN_INTEL": None if os.uname().machine == "arm64" else "0"}), [False, False, "cohere-nano", 6, "soon", False], "what this Mac is")


@case("intel", "word-times")
def word_times(box: Box):
    "Pieces of words become words with a start, an end and how sure the model is; a full stop after a pause does not make the last word longer."
    got = box.python("""import intel_engine as e
out([e.join_tokens(["▁He", "llo", ",", "▁", "3", ".", "5", "<unk>", "▁it", "'s", "."], [0, .08, .4, .8, .8, .96, 1.0, 1.1, 1.2, 1.2, 1.9],
                   [.08, .24, .1, 0, .16, .04, .4, .1, 0, .08, .3], [0] * 11), e.join_tokens([], [], [], [])])""")
    same(got, [[["Hello,", 0, 0.32, 1], ["3.5", 0.8, 1.2, 1], ["it's.", 1.2, 1.28, 1]], []], "the words")
