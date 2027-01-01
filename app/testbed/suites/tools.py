"""The smaller tools: models, lecture names, cloud clients, slides, imports from other apps and spoken maths."""
from __future__ import annotations

import json
import re
import runpy
import shutil
import subprocess
import threading
import unicodedata
import wave
import zipfile
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

from bed import ENGINE, REPO, RUN, Box, case, expect, load_json, same, tone
from suites import nightly

SETTINGS = {"NOTES": "0", "CLASSIFIER": "off", "SETTLE_SECONDS": "0", "NIGHT_START": "0", "NIGHT_END": "24"}


class Server:
    """A web service on this Mac. answer(path, body) gives the status, the body, and what else to say about its length."""

    def __init__(self, answer):
        self.seen, self.hold, server = [], None, self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_GET(self):
                body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
                server.seen.append((self.command, self.path, dict(self.headers), body))
                code, said, *length = answer(self.path, body)
                said = said if isinstance(said, bytes) else said.encode() if isinstance(said, str) else json.dumps(said).encode()
                self.send_response(code)
                self.send_header("Content-Length", str(length[0] if length else len(said)))
                self.end_headers()
                try:
                    self.wfile.write(said)
                    if server.hold:
                        server.hold.wait(8)
                except OSError:
                    pass   # the client was killed

            do_POST = do_GET

        self.http = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.http.server_port}"
        threading.Thread(target=self.http.serve_forever, daemon=True).start()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.http.shutdown()
        self.http.server_close()


def tool(box: Box, name: str, *args, ok: bool | None = True, env: dict | None = None, **kw):
    return box.run([RUN.python, ENGINE / name, *args], ok=ok, env=env, **kw)


def put(path: Path, size: int = 2000) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x" * size)
    return path


def script(box: Box, name: str, text: str) -> Path:
    path = box.write(name, text)
    path.chmod(0o755)
    return path


# ---------------------------------------------------------------- models

CATALOG = load_json(ENGINE / "models.json")
FAST, ACCURATE, TEXT, LEVELS = ({m["id"]: m for m in CATALOG[k]} for k in ("fast", "accurate", "text", "levels"))
COHERE, QWEN = "models--CohereLabs--cohere-transcribe-2.0", "models--mlx-community--Qwen3-ASR-0.6B-8bit"
NANO_DIR = "fluid-models/cohere-transcribe-2.0-nano/q8"


@case("tools", "shared-names")
def shared_names(box: Box):
    "The names of what lies beside a recording are in both apps what the definition gives, and the check notices when they are not."
    made = ("app/shared_names.swift", "windows/app/Lectern.Core/SharedNames.cs")
    definition = "docs/schema/recording-files-v1.schema.json"
    for name in ("tools/shared_names.py", definition, *made):
        box.write(f"repo/{name}", (REPO / name).read_text())
    repo = box.root / "repo"
    check = [RUN.python, "tools/shared_names.py", "--check"]
    box.run(check, cwd=repo)
    (repo / made[1]).write_bytes((repo / made[1]).read_bytes().replace(b"\n", b"\r\n"))   # as git gives it to a PC
    box.run(check, cwd=repo)
    (repo / definition).write_text((repo / definition).read_text().replace('"scheduled_start"', '"scheduled_at"'))
    said = box.run(check, cwd=repo, ok=False).stderr
    expect(all(name in said for name in made), f"it doesn't name both files: {said}")
    box.run(check[:-1], cwd=repo)
    box.run(check, cwd=repo)
    expect(all("scheduled_at" in (repo / name).read_text() for name in made), "the new name is not in both")


@case("tools", "models-catalogue")
def catalogue(box: Box):
    "Every model has its own id, a well-formed repo, a believable size, and the memory its description promises."
    for kind in ("fast", "accurate", "text", "levels"):
        ids = [m["id"] for m in CATALOG[kind]]
        same(sorted(ids), sorted(set(ids)), f"{kind} ids")
    odd = []
    for m in [*CATALOG["fast"], *CATALOG["accurate"], *CATALOG["text"]]:
        if m["id"] == "off":
            continue
        repos = [m[k] for k in ("mlx", "cuda") if k in m]
        told = re.search(r"about ([\d.]+) GB", m["blurb"])
        odd += [m["id"] for ok in (
            all(re.fullmatch(r"[A-Za-z0-9-]+/[A-Za-z0-9][A-Za-z0-9._-]+", r) for r in repos), 0.2 <= m["ram_gb"] <= 8,
            200 <= m.get("disk_mb", 200) <= 5000, not told or abs(float(told[1]) - m["ram_gb"]) <= 0.25,
            m.get("fallback", "v2") in FAST and not FAST.get(m.get("fallback"), {}).get("min_macos")) if not ok]
    same(odd, [], "models with an odd entry")
    same(sorted(m for m in ACCURATE if m != "off" and not {"mlx", "cuda"} <= set(ACCURATE[m])), [], "accurate models without a repo")


@case("tools", "models-ids-in-use")
def model_ids(box: Box):
    "Every model id the pipeline or the app names is one that models.json has."
    here = box.python("import models, transcribe_meetings as t\nout([sorted(models.FAST_DIRS), sorted(models.COHERE_FAST), t.ASR_MODEL])")
    same(sorted(set(here[0]) - {"cohere2"}), sorted(FAST), "draft models with a folder on disk")   # cohere2 as a draft is for the command line
    same((here[1], here[2] in FAST), (["cohere-nano", "cohere2"], True), "the models the pipeline fetches itself, and its default")
    named = {"fast": [], "accurate": [], "level": [], "text": []}
    for path in (REPO / "app").glob("*.swift"):
        source = path.read_text()
        named["fast"] += re.findall(r'\b(?:fast|fastModel|"ASR_MODEL")\s*[:=!]=?\s*(?:macos < 14 \? )?"([\w.-]+)"', source)
        named["accurate"] += re.findall(r'\b(?:accurate|accurateModel)\s*[:=!]=?\s*"([\w.-]+)"', source)
        named["level"] += re.findall(r'levels\.first(?:\(where:)? ?\{ \$0\.id == "([^"]+)"', source)
        named["text"] += re.findall(r'text\?\.first \{ \$0\.id == "([^"]+)"', source)
    for kind, known in (("fast", FAST), ("accurate", ACCURATE), ("level", LEVELS), ("text", TEXT)):
        expect(named[kind], f"no {kind} id found in the app's source; has it moved?")
        same(sorted(set(named[kind]) - set(known)), [], f"{kind} ids the app names and models.json lacks")


@case("tools", "models-by-memory")
def by_memory(box: Box):
    "Each size of Mac is offered the pair the guide promises, and the pair leaves the Mac 4 GB or more for the rest."
    same({lv["id"]: (lv["fast"], lv["accurate"]) for lv in CATALOG["levels"]},
         {"8": ("cohere-nano", "cohere2-8bit"), "16": ("cohere-nano", "cohere2"), "24": ("cohere-nano", "cohere2"),
          "gpu8": ("cohere-nano", "cohere2"), "gpu4": ("cohere-nano", "cohere-nano")}, "recommended pairs")
    for lv in CATALOG["levels"]:
        room = lv["memory_gb"] - 4 if "memory_gb" in lv else int(lv["id"][3:])
        need = ACCURATE[lv["accurate"]]["ram_gb" if "memory_gb" in lv else "vram_gb"]
        expect(max(need, FAST[lv["fast"]]["ram_gb"]) <= room, f"{lv['label']}: {need} GB does not fit in {room} GB")


@case("tools", "models-choice")
def model_choice(box: Box):
    "The saved choice decides, a one-run override wins over it, and an id nobody knows changes nothing."
    saved = {"fast": "v3", "accurate": "qwen06"}
    default = ("cohere-nano", "cohere2")
    for text, env, want in (
            (None, {}, default), ("{broken", {}, default), ("[1]", {}, default), ({"fast": "gone", "accurate": "gone"}, {}, default),
            (saved, {}, ("v3", "qwen06")), (saved, {"MODEL_FAST": "110m", "MODEL_ACCURATE": "off"}, ("110m", "off")),
            (saved, {"MODEL_FAST": "gone", "MODEL_ACCURATE": "gone"}, ("v3", "qwen06")), ({"accurate": "off"}, {"ASR_MODEL": "v2"}, ("v2", "off")),
            (None, {"ACCURATE_MODEL": "Qwen/Qwen3-ASR-1.7B"}, ("cohere-nano", "qwen17-4bit"))):
        box.write("work/models.json", text if isinstance(text, str) else json.dumps(text))
        if text is None:
            (box.work / "models.json").unlink()
        got = json.loads(tool(box, "models.py", "inventory", "--json", env=env).stdout)
        same((got["fast"], got["accurate"]), want, f"the models for {text} with {env}")


SPEAKERS = ["Embedding.mlmodelc/coremldata.bin", "FBank.mlmodelc/coremldata.bin", "PldaRho.mlmodelc/coremldata.bin",
            "Segmentation.mlmodelc/coremldata.bin", "plda-parameters.json"]


def speaker_labels(box: Box, size: int = 500) -> None:
    "The Pyannote models as FluidAudio leaves them."
    folder = box.root / "fluid-models/speaker-diarization"
    for name in SPEAKERS:
        put(folder / name, size if name.endswith(".bin") else 4 * size)


def downloads(box: Box) -> None:
    """What a Mac collects: two drafts, two accurate models, the speaker labels, leftovers, and another program's model."""
    fluid, hub = box.root / "fluid-models", box.root / "hf-hub"
    for name, size in {"cohere-transcribe-2.0-nano/q8/vocab.json": 585_000, "parakeet-tdt-0.6b-v2/Encoder.mlmodelc/weights.bin": 44_000,
                       "parakeet-tdt-0.6b-v2/Encoder.mlmodelc/coremldata.bin": 1000, "parakeet-ctc-110m-coreml/weights.bin": 1500, "kokoro/voice.bin": 700}.items():
        put(fluid / name, size)
    for repo, size in ((COHERE, 1_200_000), (QWEN, 640_000), ("models--intfloat--e5", 9000), ("models--mlx-community--cohere-transcribe-old", 1700)):
        blob = put(hub / repo / "blobs/abc", size)
        (hub / repo / "snapshots/rev").mkdir(parents=True)
        (hub / repo / "snapshots/rev/model.safetensors").symlink_to(blob)
        (hub / repo / "snapshots/rev/config.json").touch()
    speaker_labels(box)


@case("tools", "models-clean-up")
def clean_up(box: Box):
    "The list shows what is there and in use; Remove and Delete unused take only what Lectern no longer needs."
    same(tool(box, "models.py", "inventory").stdout, "No models downloaded.\n0 B downloaded, 0 B unused\n", "with nothing downloaded")
    downloads(box)
    same(tool(box, "models.py", "inventory").stdout.splitlines(), [
        "  1.2 MB  In use    Accurate pass     Cohere Transcribe 2.0",
        "  585 KB  In use    Draft             Cohere Transcribe 2.0 Nano",
        "  4.0 KB  In use    Speaker labels    Pyannote speaker labels",
        "  640 KB  Unused    Accurate pass     Qwen3-ASR 0.6B 8-bit",
        "   45 KB  Unused    Draft             Parakeet v2",
        "  1.7 KB  Leftover  Leftover          mlx-community/cohere-transcribe-old",
        "  1.5 KB  Leftover  Leftover          Parakeet CTC 110M",
        "2.5 MB downloaded, 688 KB unused"], "the list")
    before = box.files()
    tool(box, "models.py", "remove", "draft:v2")
    same(sorted(set(before) - set(box.files())), [f"fluid-models/parakeet-tdt-0.6b-v2/Encoder.mlmodelc/{f}.bin" for f in ("coremldata", "weights")], "after Remove")
    same(tool(box, "models.py", "prune").stdout, "1.8 MB still downloaded\n", "what Delete unused says")
    same([*box.files(box.root / "fluid-models"), *sorted(p.name for p in (box.root / "hf-hub").iterdir())], [
        "cohere-transcribe-2.0-nano/q8/vocab.json", "kokoro/voice.bin", *(f"speaker-diarization/{f}" for f in SPEAKERS), COHERE, "models--intfloat--e5"],
        "what is left")


@case("tools", "models-full-size-after-8-bit")
def full_size_unused(box: Box):
    "With the 8-bit build chosen, the full-size one is unused under its own name, though a GPU machine would run it."
    downloads(box)
    box.put_draft_models()
    box.json("work/models.json", {"fast": "cohere-nano", "accurate": "cohere2-8bit"})
    same(tool(box, "models.py", "download", "--dry-run", "--fast", "v2").stdout, "missing accurate:cohere2-8bit\n", "what is missing")
    small = "models--mlx-community--cohere-transcribe-2.0-8bit"
    put(box.root / "hf-hub" / small / "snapshots/rev/model.safetensors", 900_000)
    put(box.root / "hf-hub" / small / "snapshots/rev/config.json", 100)
    listed = [line for line in tool(box, "models.py", "inventory").stdout.splitlines() if "Accurate pass" in line and "Cohere" in line]
    same([line.split(None, 2)[2].split("  ")[0].strip() + ": " + line.split("Accurate pass")[1].strip() for line in listed],
         ["In use: Cohere Transcribe 2.0 8-bit", "Unused: Cohere Transcribe 2.0"], "the list")
    tool(box, "models.py", "prune")
    same(sorted(p.name for p in (box.root / "hf-hub").iterdir() if "cohere" in p.name.lower()), [small], "what is left")


@case("tools", "models-other-speaker-model")
def other_speakers(box: Box):
    "With Nemotron chosen for the speaker labels, Delete unused keeps it and takes Pyannote."
    for name in ("nemotron-3-diarization/weights.bin", "speaker-diarization/config.json"):
        put(box.root / "fluid-models" / name, 3000)
    same(tool(box, "models.py", "prune", "--diarizer", "nemotron").stdout, "3.0 KB still downloaded\n", "what Delete unused says")
    same(box.files(box.root / "fluid-models"), ["nemotron-3-diarization/weights.bin"], "what is left")


@case("tools", "models-refused")
def refused(box: Box):
    "Nothing is deleted when the model is in use, unknown, another program's, or a path in disguise."
    downloads(box)
    before = box.files()
    for item, said in (("draft:cohere-nano", "Cohere Transcribe 2.0 Nano is in use"), ("hf:CohereLabs/cohere-transcribe-2.0", "Cohere Transcribe 2.0 is in use"),
                       ("hf:intfloat/e5", "no downloaded model hf:intfloat/e5"), ("leftover:kokoro", "no downloaded model leftover:kokoro"),
                       ("hf:../../meetings", "no downloaded model hf:../../meetings"), ("draft:", "no downloaded model draft:")):
        done = tool(box, "models.py", "remove", item, ok=False)
        same((done.stderr.strip(), done.stdout), (said, ""), f"remove {item}")
    same([f for f in box.files() if f != "commands.log"], before, "the files")


@case("tools", "models-missing")
def missing(box: Box):
    "A dry run names what the current choice still lacks, and downloads nothing."
    need = ["draft:cohere-nano", "diarizer:pyannote", "accurate:cohere2"]
    for args, want in (([], need), (["--draft"], need[:2]), (["--accurate", "off"], need[:2]), (["--host", "me@gpu"], need[:2]),
                       (["--fast", "v3", "--diarizer", "nemotron"], ["draft:v3", "diarizer:nemotron", need[2]])):
        same(tool(box, "models.py", "download", "--dry-run", *args).stdout, f"missing {', '.join(want)}\n", f"missing with {args}")
    chosen = {"DIARIZER": "nemotron", "ACCURATE_HOST": "me@gpu"}   # how the app passes them
    same(tool(box, "models.py", "download", "--dry-run", env=chosen).stdout, "missing draft:cohere-nano, diarizer:nemotron\n", f"missing with {chosen}")
    downloads(box)
    box.put_draft_models()
    same(tool(box, "models.py", "download", "--dry-run", "--fast", "v2").stdout, "models ready\n", "with all of it there")
    same((box.calls("fluidaudiocli"), box.calls("venv-python")), ([], []), "programs started")


Q8 = {"cohere_encoder_v3.mlmodelc/coremldata.bin": 300, "cohere_encoder_v3.mlmodelc/weights/weight.bin": 300_000,
      "cohere_decoder_cache_external_v5_int8.mlmodelc/model.mil": 300, "cohere_cross_kv.mlmodelc/model.mil": 300,
      "cohere_alignment_head.mlmodelc/model.mil": 300, "alignment_tokenizer.json": 20, "vocab.json": 20}
WEIGHT = "cohere_encoder_v3.mlmodelc/weights/weight.bin"
NANO_COMMIT = CATALOG["revisions"]["FluidInference/cohere-transcribe-2.0-nano-coreml"]
QWEN_TREE = "mlx-community/Qwen3-ASR-0.6B-8bit/tree/" + CATALOG["revisions"]["mlx-community/Qwen3-ASR-0.6B-8bit"]


class Hub(Server):
    """huggingface.co with the draft model: a list with the size of every file, and files that can be asked for from some byte on.
    `broken` answers for a file by name, or for "list", until it is emptied."""

    def __init__(self, box: Box):
        self.broken = {}
        speaker_labels(box)
        files = {**Q8, "README.md": 40, "cohere_decoder_old.mlmodelc/model.mil": 300}
        inside = {name: bytes(i % 251 for i in range(size)) for name, size in files.items()}

        def answer(path, _):
            if not path.startswith("/api/"):
                name = path.split(f"/resolve/{NANO_COMMIT}/q8/")[1]
                start = int(self.seen[-1][2].get("Range", "bytes=0-")[6:-1])
                return self.broken.get(name) or (206 if start else 200, inside[name][start:])
            if "/tree/" not in path:   # asked after a failure: does the server answer at all?
                return self.broken.get("list") or (200, {"id": "a model"})
            if QWEN_TREE in path:   # nothing in it is big, so the tool in the venv gets all of it
                return 200, []
            if f"/tree/{NANO_COMMIT}/q8?" not in path:
                return 404, "Invalid rev id"
            return self.broken.get("list") or (200, [{"type": "directory", "path": "q8/cohere_cross_kv.mlmodelc", "size": 0}, *(
                {"type": "file", "path": f"q8/{f}", "size": files[f], **({"lfs": {"oid": sha256(inside[f]).hexdigest()}} if f == WEIGHT else {})}
                for f in sorted(files))])
        super().__init__(answer)
        self.box = box
        self.script = box.write("models-here.py", f"import collections, os, shutil, sys, urllib.request as web\nsys.path.insert(0, {str(ENGINE)!r})\n" + """
real = web.urlopen
def here(request, **more):
    request.full_url = request.full_url.replace("https://huggingface.co", os.environ["HUB"])
    return real(request, **more)
web.urlopen = here
if os.environ.get("ROOM"):
    Usage = collections.namedtuple("Usage", "total used free")
    shutil.disk_usage = lambda _: Usage(10 ** 12, 10 ** 12, int(os.environ["ROOM"]))
import models
sys.exit(models.main(sys.argv[1:]))
""")

    def run(self, *args, **env):
        return self.box.run([RUN.python, self.script, *args], ok=None, env={"HUB": self.url, **env})

    def fetch(self, **env):
        """Run the download; what it asked for and what is on disk with its size."""
        self.seen.clear()
        done = self.run("download", "--draft", **env)
        root = self.box.root / NANO_DIR
        return done, [p.rpartition("/q8/")[2] if "/resolve/" in p else "list" for _, p, *_ in self.seen if "/resolve/" in p or "/tree/" in p], \
            {f: (root / f).stat().st_size for f in self.box.files(root)}


@case("tools", "download-draft")
def download_draft(box: Box):
    "The draft model lands whole, with only the files it needs, and a second run fetches nothing."
    with Hub(box) as hub:
        done, asked, there = hub.fetch()
        same((done.returncode, asked, there), (0, ["list", *sorted(Q8)], Q8), "the download")
        done, asked, there = hub.fetch()
        same((done.stdout, asked, there), ("draft cohere-nano already downloaded\nspeaker labels pyannote already downloaded\n", [], Q8), "the second run")


BEFORE = sorted(f for f in Q8 if f not in (WEIGHT, "vocab.json"))   # the files that come before the weights
for name, broken, env, code, there in (
        ("missing", {WEIGHT: (404, "")}, {}, 69, BEFORE), ("commit-gone", {"list": (404, "Invalid rev id")}, {}, 69, []), ("server-error", {WEIGHT: (503, "busy")}, {}, 1, BEFORE),
        ("offline", {}, {"HUB": "http://127.0.0.1:9"}, 75, []), ("sign-in-page", {"list": (200, "<html>Welcome to Campus Wi-Fi</html>")}, {}, 75, []),
        ("disk-full", {}, {"ROOM": 400_000_000}, 28, [])):
    @case("tools", f"download-{name}", args=(broken, env, code, there))
    def download_fails(box: Box, broken, env, code, there):
        "A download that fails exits with the reason, leaves nothing that passes for the model, and the next run fetches only what is missing."
        with Hub(box) as hub:
            hub.broken = broken
            done, _, left = hub.fetch(**env)
            same((done.returncode, sorted(left)), (code, [".downloading", *there] if left else there), "exit and files after the failure")
            expect(bool(left) == (code == 28 or WEIGHT in broken), f"a folder is marked only once there is an answer: {sorted(left)}")
            expect(done.stderr.strip(), "nothing was said about the failure")
            same(tool(box, "models.py", "download", "--draft", "--dry-run").stdout, "missing draft:cohere-nano\n", "what the app is told")
            hub.broken = {}
            done, asked, left = hub.fetch()
            same((done.returncode, asked, left), (0, ["list", *sorted(set(Q8) - set(there))], Q8), "the next run")


def goes_on(hub: Hub, start: int) -> None:
    """The next run asks for the rest of the weights, and the file is the one the server has."""
    hub.broken, hub.hold = {}, None
    done, asked, there = hub.fetch()
    same((done.returncode, asked, there), (0, ["list", WEIGHT, "vocab.json"], Q8), "the next run")
    same([h.get("Range") for _, path, h, _ in hub.seen if WEIGHT in path], [f"bytes={start}-"], "what it asked for of the weights")
    same((hub.box.root / NANO_DIR / WEIGHT).read_bytes(), bytes(i % 251 for i in range(Q8[WEIGHT])), "the weights")


@case("tools", "download-connection-lost")
def download_cut(box: Box):
    "A file that arrives with fewer bytes than the server announced is not taken for the model, and the next run fetches the rest."
    with Hub(box) as hub:
        hub.broken = {WEIGHT: (200, bytes(i % 251 for i in range(1000)), 300_000)}
        done, _, there = hub.fetch()
        same((done.returncode, there[f"{WEIGHT}.part"]), (1, 1000), "exit, and the size of what is there of the weights")
        goes_on(hub, 1000)


@case("tools", "download-damaged")
def download_damaged(box: Box):
    "Weights that arrive with other bytes than the server says they have are thrown away, not used and not continued."
    with Hub(box) as hub:
        hub.broken = {WEIGHT: (200, b"w" * Q8[WEIGHT])}
        done, _, there = hub.fetch()
        same((done.returncode, sorted(there)), (1, [".downloading", *BEFORE]), "exit and files")
        hub.broken = {}
        same(hub.fetch()[2], Q8, "the files after the next run")


@case("tools", "download-killed")
def download_killed(box: Box):
    "After a restart in the middle of a download the next run fetches the rest of the model and leaves no half file."
    with Hub(box) as hub:
        for f in BEFORE:
            put(box.root / NANO_DIR / f, Q8[f])
        half = box.root / NANO_DIR / f"{WEIGHT}.part"
        hub.broken, hub.hold = {WEIGHT: (200, bytes(i % 251 for i in range(100_000)), 300_000)}, threading.Event()
        proc = box.start([RUN.python, hub.script, "download", "--draft"], env={"HUB": hub.url})
        box.until("the weights never started to arrive", lambda: half.exists())
        box.stop(proc)
        hub.hold.set()
        if not half.stat().st_size:   # stopped before the first bytes were on the disk: then there is nothing to go on from
            half.write_bytes(bytes(i % 251 for i in range(70_000)))
        goes_on(hub, half.stat().st_size)


FETCHES = '#!/bin/sh\necho "$@" >> "$HOME/asked"\nmkdir -p "$(dirname "$GETS")"\necho weights > "$GETS"\n: > "$(dirname "$GETS")/config.json"\n'


@case("tools", "download-through-tools")
def download_tools(box: Box):
    "The other models come through FluidAudio and the venv; a tool that fails, or claims success and leaves nothing, is an error."
    good, quiet, none = script(box, "bin/fetch", FETCHES), script(box, "bin/quiet", "#!/bin/sh\n"), box.root / "none"
    labels, there = "draft v3 already downloaded\ndownloading speaker labels pyannote\n", "draft v3 already downloaded\nspeaker labels pyannote already downloaded\n"
    box.put_fluid_model("parakeet-tdt-0.6b-v3", ("Preprocessor", "Encoder", "Decoder", "JointDecisionv3"), ("parakeet_vocab.json",))
    with Hub(box) as hub:
        for accurate, env, code, said, error in (
                ("off", {"FLUIDAUDIO_BIN": none}, 1, labels, f"FluidAudio CLI not found at {none}"), ("off", {"FLUIDAUDIO_BIN": quiet}, 1, labels, "speaker labels pyannote did not download"),
                ("off", {}, 0, there + "accurate pass model skipped\n", ""),
                ("qwen06", {"VENV_PYTHON": none}, 0, there + "accurate model qwen06 waits for the accurate pass tools\n", ""),
                ("qwen06", {"VENV_PYTHON": quiet}, 1, there + "downloading accurate model qwen06\n", "accurate model qwen06 did not download"),
                ("qwen06", {"VENV_PYTHON": "/usr/bin/false"}, 1, there + "downloading accurate model qwen06\n", "accurate model qwen06 did not download"),
                ("qwen06", {"VENV_PYTHON": good, "GETS": box.root / f"hf-hub/{QWEN}/snapshots/rev/model.safetensors"}, 0, there + "downloading accurate model qwen06\n", ""),
                ("qwen06", {}, 0, there + "accurate model qwen06 already downloaded\n", "")):
            if "FLUIDAUDIO_BIN" in env:
                shutil.rmtree(box.root / "fluid-models/speaker-diarization", ignore_errors=True)
            else:
                speaker_labels(box)
            done = hub.run("download", "--fast", "v3", "--accurate", accurate, **env)
            same((done.returncode, done.stdout), (code, said), f"exit and output with {accurate} and {env}")
            expect(done.stderr.strip().endswith(error) and bool(done.stderr) == bool(error), f"{accurate} {env}: {done.stderr!r}")
    asked = (box.home / "asked").read_text()
    repo = "mlx-community/Qwen3-ASR-0.6B-8bit"
    expect(f"snapshot_download({repo!r}, revision={CATALOG['revisions'][repo]!r})" in asked, asked)


PIN = f'''import hashlib, json, os, sys, urllib.request as web
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
sys.path.insert(0, {str(ENGINE)!r})
import models, transcribe_meetings as t
FOLDER = sys.argv[1]
REPO_ID, NEEDED = models.FLUID_FILES[FOLDER]
FILES = {{}}
for n in NEEDED:
    for f in [f"{{n}}/{{p}}" for p in ("coremldata.bin", "model.mil", "weights/weight.bin")] if n.endswith(".mlmodelc") else [n]:
        FILES[f] = ("pinned " + f).encode()
FILES["Other.mlmodelc/model.mil"] = FILES["README.md"] = b"not needed"
asked = []
class Hub(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        asked.append(self.path)
        tree, files = f"/api/models/{{REPO_ID}}/tree/{{models.revision(REPO_ID)}}?recursive=1", f"/{{REPO_ID}}/resolve/{{models.revision(REPO_ID)}}/"
        if self.path == tree:
            data = json.dumps([{{"type": "file", "path": f, "size": len(b), "oid": hashlib.sha1(b"blob %d\\0" % len(b) + b).hexdigest(),
                                **({{"lfs": {{"oid": hashlib.sha256(b).hexdigest()}}}} if f.endswith("weight.bin") else {{}})}} for f, b in FILES.items()]).encode()
        elif self.path.startswith(files):
            data = FILES[self.path[len(files):]]
        else:
            return self.send_error(404)
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
server = ThreadingHTTPServer(("127.0.0.1", 0), Hub)
Thread(target=server.serve_forever, daemon=True).start()
real = web.urlopen
def here(request, **more):
    request.full_url = request.full_url.replace("https://huggingface.co", f"http://127.0.0.1:{{server.server_port}}")
    return real(request, **more)
web.urlopen = here
t.log = lambda _: None
root = models.fluidaudio_models_dir() / FOLDER
def have(): return {{str(p.relative_to(root)): p.read_bytes().decode() for p in sorted(root.rglob("*")) if p.is_file()}}
def got(): n = len([a for a in asked if "/resolve/" in a]); asked.clear(); return n
'''
NEEDS = {"parakeet-tdt-0.6b-v2": 13, "parakeet-tdt-0.6b-v3": 13, "parakeet-ultra": 13, "parakeet-redux": 13, "parakeet-tdt-ctc-110m": 10,
         "parakeet-ctc-110m-coreml": 8, "nemotron-3-diarization": 4}


@case("tools", "download-fluidaudio-models")
def download_fluid(box: Box):
    "Every model FluidAudio would fetch itself comes from the commit in models.json, with only the files it needs. One that is here is not asked about, whichever commit it is of."
    box.draft_model = False
    for folder, count in NEEDS.items():
        first, whole, again, old = box.python(PIN + '''
t.fluid_model(FOLDER)
first, whole = got(), have() == {f: b.decode() for f, b in FILES.items() if b != b"not needed"} and models.fluid_ready(FOLDER)
t.fluid_model(FOLDER)
again = len(asked)
for f in root.rglob("*"):
    if f.is_file(): f.write_text("of an older commit")
kept = have()
t.fluid_model(FOLDER)
out([first, whole, again, [len(asked), have() == kept]])
''', folder)
        same((first, whole, again, old), (count, True, 0, [0, True]), folder)


@case("tools", "download-over-another-commit")
def download_mixed(box: Box):
    "Half a model of another commit is not mixed with this one: files of the same length with something else in them are replaced, the right ones are kept."
    box.draft_model = False
    same(box.python(PIN + '''
t.fluid_model(FOLDER)
right, _ = have(), got()
(root / "Encoder.mlmodelc/weights/weight.bin").unlink()
for name in ("Decoder.mlmodelc/weights/weight.bin", "Decoder.mlmodelc/model.mil"):
    (root / name).write_text("X" * len(right[name]))
(root / "Encoder.mlmodelc/weights/weight.bin.partial").write_text("half")
(root / "Encoder.mlmodelc/weights/weight.bin.partial.etag").write_text("half")
ready = models.fluid_ready(FOLDER)
t.fluid_model(FOLDER)
out([ready, got(), have() == right])
''', "parakeet-tdt-0.6b-v2"), [False, 3, True], "ready before, files fetched, and the right files after")


@case("tools", "fluidaudio-cannot-read-its-model")
def fluid_damaged(box: Box):
    "FluidAudio deletes a model it can't read, and gets no newer one: Lectern fetches its own commit once and tries again. If that is of no use either, it is about this recording and ends."
    box.draft_model = False
    same(box.python(PIN + '''
import shutil
import subprocess
from pathlib import Path
runs, broken, words = [], [1], Path(os.environ["HOME"]) / "words.json"
def run(cmd, env=None):
    runs.append(env)
    if broken:
        broken.pop()
        import shutil; shutil.rmtree(root / "Encoder.mlmodelc")
        return subprocess.CompletedProcess(cmd, 0, "", "ERROR: NSURLErrorDomain Code=-1004")
    words.write_text("{}")
t.run, t.ASR_MODEL = run, "v2"
t.fluid_model(FOLDER); got()
t.run_parakeet([t.FLUIDAUDIO, "transcribe"], words, False)
healed = [len(runs), got(), models.fluid_ready(FOLDER)]
words.unlink(); broken[:] = [1, 1, 1]; runs.clear()
try: t.run_parakeet([t.FLUIDAUDIO, "transcribe"], words, False)
except Exception as e: healed += [type(e).__name__, len(runs)]
out([healed, runs[0]])
''', "parakeet-tdt-0.6b-v2"), [[2, 3, True, "RuntimeError", 2], {"REGISTRY_URL": "https://127.0.0.1:9"}], "the runs, the files fetched, how it ends, and where FluidAudio may ask")


@case("tools", "fluidaudio-cannot-read-its-word-list-model")
def fluid_word_list_damaged(box: Box):
    "When only the model for word lists is broken and can't be fetched, the draft model stays usable for recordings without a word list, and nobody asks for its files."
    box.draft_model = False
    box.put_draft_models()
    asked = box.python('''
import json, os, shutil, subprocess, sys
from pathlib import Path
import models, transcribe_meetings as t
asked = []
def nobody(url):
    asked.append(url.split("/tree/")[0].rsplit("/", 1)[1])
    raise OSError("offline")
def run(cmd, env=None):
    shutil.rmtree(models.fluidaudio_models_dir() / models.CTC_DIR / "AudioEncoder.mlmodelc")
    return subprocess.CompletedProcess(cmd, 0, "", "ERROR: NSURLErrorDomain Code=-1004")
t._hf_json, t.run, t.ASR_MODEL = nobody, run, "v2"
try: t.run_parakeet([t.FLUIDAUDIO, "transcribe"], Path(os.environ["HOME"]) / "words.json", True)
except t.ModelUnavailable as e: asked.append(type(e).__name__)
# A repair of the draft model itself that gets no answer leaves it as it is, too.
try: t.fluid_model(models.FAST_DIRS["v2"], again=True)
except t.ModelUnavailable: pass
out([asked, models.fluid_ready(models.FAST_DIRS["v2"]), models.fluid_ready(models.CTC_DIR)])
''')
    same(asked,
         [["parakeet-ctc-110m-coreml", "ModelUnavailable", "parakeet-tdt-0.6b-v2-coreml"], True, False], "who was asked for, and what is usable")


@case("tools", "accurate-model-commit")
def accurate_commit(box: Box):
    "The accurate and the naming model load from a folder: the commit in models.json, else a copy that is here already, which asks nobody. Without a network the copy that is here does, and a commit that is gone is named."
    got = box.python('''
import types
from pathlib import Path
import accurate_worker as w
hub = Path(os.environ["HUGGINGFACE_HUB_CACHE"])
asked, fails = [], []
class RevisionNotFoundError(Exception): pass
def snapshot_download(repo, revision=None):
    asked.append(revision)
    if fails: raise fails[0]
    return str(hub / "models--a--b/snapshots" / revision)
lib = types.ModuleType("huggingface_hub"); lib.snapshot_download = snapshot_download
lib.constants = types.ModuleType("huggingface_hub.constants"); lib.constants.HF_HUB_CACHE = str(hub)
sys.modules.update({"huggingface_hub": lib, "huggingface_hub.constants": lib.constants})
def put(name, weights=True):
    folder = hub / "models--a--b/snapshots" / name
    folder.mkdir(parents=True)
    (folder / "config.json").write_text("{}")
    if weights: (folder / "model.safetensors").write_text("x")
def look(revision="pin"):
    asked.clear()
    try: found = w.model_files("a/b", revision)
    except Exception as e: found = str(e)
    return [getattr(found, "name", found), list(asked)]
answers = [look(None), look()]
fails[:] = [RevisionNotFoundError()]
answers.append(look())
fails[:] = [OSError("offline")]
answers.append(look())
put("half", weights=False)
answers.append(look())
put("older"); put("used")
(hub / "models--a--b/refs").mkdir(); (hub / "models--a--b/refs/main").write_text("older")
answers.append(look())
put("pin")
answers.append(look())
out(answers)
''')
    gone = "Hugging Face no longer has the version of a/b that this Lectern uses (pin). An update of Lectern can bring another one."
    same(got, [["a/b", []], ["pin", ["pin"]], [gone, ["pin"]], ["offline", ["pin"]], ["offline", ["pin"]], ["older", []], ["pin", ["pin"]]],
         "a model of one's own, nothing here, the commit gone, no network, half a copy, older copies, and the commit here without a network")


@case("tools", "guide-names-the-commit")
def guide_commit(box: Box):
    "The command in the guide that fetches the model on a GPU machine takes the commit Lectern uses."
    repo = "CohereLabs/cohere-transcribe-2.0"
    for page in ("docs/GUIDE.md", "docs/guide/sections/pipeline.md"):
        expect(f"snapshot_download('{repo}', revision='{CATALOG['revisions'][repo]}')" in (REPO / page).read_text(), page)


@case("tools", "download-accurate-halfway")
def accurate_halfway(box: Box):
    "The half file of an interrupted Hugging Face download does not count as the model."
    put(box.root / "hf-hub" / COHERE / "blobs/abc.incomplete", 4000)
    same(tool(box, "models.py", "download", "--dry-run", "--fast", "v2").stdout, "missing draft:v2, diarizer:pyannote, accurate:cohere2\n", "what is missing")


@case("tools", "models-on-this-mac")
def this_mac(box: Box):
    "The Models page recommends by this Mac's memory, and says which models leave it too little."
    gb = round(int(subprocess.run(["/usr/sbin/sysctl", "-n", "hw.memsize"], capture_output=True, text=True).stdout) / 2 ** 30)
    catalog = json.loads(json.dumps(CATALOG))
    for level, memory in zip(catalog["levels"], (gb, gb + 8, gb + 16)):   # this Mac becomes the smallest one
        level["memory_gb"] = memory
    free = (9, 3.9, 4, 5.9, 6, 7, 8, 9)
    for model, left in zip((m for m in catalog["accurate"] if m["id"] != "off"), free):
        model["ram_gb"] = round(gb - left, 1)
    box.app("--selftest-status", box.out, env={"MODEL_CATALOG": box.json("catalog.json", catalog)})
    rows = [r.split(" · ") for r in (box.out / "status.txt").read_text().splitlines() if " GB memory · " in r]
    same([r[-1] for r in rows], ["fits this Mac"] * len(FAST) + ["fits this Mac", "too big", "tight", "tight"] + ["fits this Mac"] * 4, "what each model says")
    same([i for i, r in enumerate(rows) if r[0] == "Recommended"], [0, len(FAST) + [m for m in ACCURATE if m != "off"].index("cohere2-8bit")], "the recommended rows")


# ---------------------------------------------------------------- where the tools are found


@case("tools", "runtime-order")
def runtime_order(box: Box):
    "A program is taken from its setting, then from Lectern's own folder, then from the Mac; the folder from before the rename counts until the new one exists."
    own, other = script(box, "work/runtime/bin/ffmpeg", "#!/bin/sh\n"), script(box, "bin/some-tool", "#!/bin/sh\n")
    find = "import runtime\nout([runtime.ffmpeg_bin(), runtime.tool_bin('some-tool'), runtime.tool_bin('no-such-tool')])"
    path = {"PATH": f"{other.parent}:/usr/bin:/bin"}
    same(box.python(find, env=path), [str(own), str(other), "no-such-tool"], "with Lectern's own ffmpeg")
    same(box.python(find, env={**path, "FFMPEG": "/x/ffmpeg"})[0], "/x/ffmpeg", "with a setting")
    where = "import runtime, naming, namer, models, cloud_clients\nout([m.app_support().name for m in (runtime, naming, namer, models, cloud_clients)])"
    for folders, want in (([], "Lectern"), (["MeetingRecorder"], "MeetingRecorder"), (["MeetingRecorder", "Lectern"], "Lectern")):
        for f in folders:
            (box.home / "Library/Application Support" / f).mkdir(parents=True, exist_ok=True)
        same(box.python(where, env={"LECTERN_SUPPORT": None}), [want] * 5, f"the support folder with {folders}")


# ---------------------------------------------------------------- names

CALCULUS = "@match: Calc, MATH101\n@folder: ~/School/MATH101/Lectures\n"
LOUD = ["fmt_upper", "class", "text: – ", "kind", "text: ", "number", "sep_comma", "content_4"]


@case("tools", "names-settings")
def name_settings(box: Box):
    "The saved naming scheme is read as it was made; what is damaged or unknown in it falls back to the scheme before."
    for text, want in (
            (None, ("current", [])), ("{", ("current", [])), ('["custom"]', ("current", [])), ('{"preset": "gone"}', ("current", [])),
            ('{"preset": "course-number", "tokens": ["time"]}', ("course-number", ["date", "course_code", "number"])),
            ('{"preset": "custom"}', ("custom", ["date", "class", "content_2"])), ('{"preset": "custom", "tokens": ["nope"]}', ("custom", ["date", "class", "content_2"])),
            ('{"preset": "custom", "tokens": ["date", "date", "sep_dash", "sep_dash", "gone", "text:a/b", "text::c", "text:", 7, " class "]}',
             ("custom", ["date", "sep_dash", "sep_dash", "text:a b c", "class"]))):
        box.write("naming.json", text) if text else (box.root / "naming.json").unlink()
        got = json.loads(tool(box, "naming.py").stdout)
        same((got["preset"], got["tokens"]), want, f"the scheme for {text}")


for name, tokens, want in (("everything", LOUD, "CALCULUS – Lecture 04, Constant multiple rule"),
                           ("odd", ["date", "date", "nope", "text:a/b:c", "time", "sep_dot", "fmt_lower", "course_code", "sep_dash"], "2026-10-19a b c15.28.mat101")):
    @case("tools", f"names-preview-{name}", args=(tokens, want))
    def name_preview(box: Box, tokens, want):
        "The example in Settings is the name the pipeline makes from the same blocks."
        box.json("naming.json", {"preset": "custom", "tokens": tokens})
        box.app("--selftest-status", box.out)
        page = (box.out / "naming.txt").read_text().splitlines()
        same(page[page.index("Preview") + 1], want, "the example in the app")
        same([page[page.index(s) + 1] for s in ("Course and lecture number", "Date, class, and 3-word topic")],
             ["2026-10-19 MAT101 04", "2026-10-19 Calculus Constant multiple rule"], "the examples of the fixed schemes")
        same(tool(box, "naming.py", "--preview").stdout.strip(), want, "the pipeline's example")


def named(box: Box, rows: tuple, transcripts: tuple = ()) -> None:
    """Check rows of scheme, recording, class, topic and the name the lecture gets."""
    box.write("meetings/Vocab/Calculus.txt", CALCULUS)
    box.write("meetings/Vocab/Clubs.txt", "@noclass\n")
    for f in transcripts:
        box.json(f"meetings/Transcripts/{f}", {})
    got = box.python("""
import naming, transcribe_meetings as t
names = []
for scheme, stem, cls, topic in json.loads(sys.argv[1]):
    naming.config_path().write_text(json.dumps({"preset": "custom", "tokens": scheme} if isinstance(scheme, list) else {"preset": scheme}))
    names.append(t.auto_name(stem, cls, "", topic))
out(names)""", json.dumps([r[:4] for r in rows]))
    for row, name in zip(rows, got):
        same(name, row[4], f"the name for {row[:4]}")


REC = "2026-10-21 10.00 Calculus"


@case("tools", "names-table")
def name_table(box: Box):
    "Each scheme builds the name from the lecture's date, class and topic; a missing piece takes its separator with it, and a typed title stays."
    named(box, (
        ("current", REC, "Calculus", "Chain rule", f"{REC} – Chain rule"), ("current", REC, "Calculus", None, REC),
        ("current", f"{REC} LEC0101", "Calculus", "Chain rule", f"{REC} Lecture – Chain rule"),
        ("current", f"{REC} TUT0204 (2)", "Calculus", None, f"{REC} Tutorial (2)"),
        ("current", "2026-10-21 10.00 Meeting", None, "Budget for spring", "2026-10-21 10.00 Budget for spring"),
        ("current", REC, "Calculus", "The constant multiple rule and the sum rule for all differentiable functions", f"{REC} – The constant multiple rule and the sum rule for all"),
        ("course-number", REC, "Calculus", "Chain rule", "2026-10-21 MATH101 03"), ("course-number", REC, None, None, REC),
        ("course-number", "2026-10-21 10.00", None, None, "2026-10-21 01"),
        ("short-topic", REC, "Calculus", "The chain rule for composites", "2026-10-21 Calculus The chain rule"),
        ("short-topic", REC, "Calculus", None, "2026-10-21 Calculus"),
        ("short-topic", f"{REC} – Squeeze theorem", "Calculus", "Chain rule", f"{REC} – Squeeze theorem"),
        ("short-topic", "2026-10-21 10.00 Midterm review", "Calculus", "Chain rule", "2026-10-21 10.00 Calculus Midterm review"),
        (["content_2", "sep_dash", "course_code"], REC, "Calculus", None, "MATH101"),
        (["date", "sep_comma", "content", "sep_dash", "class"], REC, "Calculus", None, "2026-10-21 – Calculus"),
        (["fmt_lower", "class", "sep_underscore", "fmt_upper", "content_2", "sep_dot", "time"], REC, "Calculus", "chain rule", "calculus_CHAIN RULE.10.00"),
        (["text:Week – ", "number"], REC, "Calculus", None, "Week – 03"), (["sep_dash"], REC, "Calculus", None, REC),
        (["course_code", "date"], "2026-10-21 10.00 Clubs", "Clubs", None, "2026-10-21"),
        (["class", "content_2"], "2026-10-21 10.00", "Calculus", 'a/b: "c" d', "Calculus a b")),
        ("Calculus/2026-10-14 10.00 Calculus.json", "Calculus/2026-10-19 10.00 Calculus.json", "Calculus/2026-10-19 10.00 Calculus.fast.json",
         "Calculus/2026-10-26 10.00 Calculus.json"))


@case("tools", "names-of-number-codes")
def name_number_codes(box: Box):
    "A class called 18.06 gets the same names as MATH101: named again they stay as they are, and its code is never taken for the time."
    codes = ("MATH101", "MATH1A", "18.06", "14.01", "21M.301", "6.S081", "15-112")
    for c in codes:
        box.write(f"meetings/Vocab/{c}.txt", f"@match: {c}\n")
        for day in ("05", "07", "12"):
            box.json(f"meetings/Transcripts/{c}/2026-10-{day} 10.00 {c}.json", {})
    box.write("meetings/Vocab/Linear Algebra.txt", "@match: 18.06\n@folder: /tmp/school/18.06/Lectures\n")
    got = box.python("""
import naming, transcribe_meetings as t
def named(preset, stem, cls, topic="Chain rule"):
    naming.config_path().write_text(json.dumps({"preset": preset}))
    return t.auto_name(stem, cls, "", topic)
rows = {}
for c in json.loads(sys.argv[1]):
    time = f"2026-10-19 18.06 {c}"
    first = [named(p, time, c) for p in ("current", "course-number", "short-topic")]
    rows[c] = [first, [named("current", n, c, None) for n in first], [t.identity_fields(n, c)["started_at"][11:16] for n in first],
               [t.lecture_name(n, c) for n in first]]
rows["again"] = [named("course-number", n, "Linear Algebra", None) for n in ("2026-10-19 18.06 04", "2026-10-19 18.06 Linear Algebra")]
from pathlib import Path
joined = [f"2026-10-19 14.10{end}" for end in ("_foo", "-foo", ", x", ".22 x")]
rows["joined"] = [[t.lecture_started_at(n, "MATH101")[11:16], t.lecture_title(n, "MATH101"), str(t.recorded_span(Path(f"/tmp/MATH101/{n}.json"), {})[0])[11:16]] for n in joined]
rows["generic"] = [named("current", f"2026-10-19 18.06{n}", "18.06", None) for n in (" Meeting", " 18.06 (2)", " TUT0204")]
out(rows)""", json.dumps(codes))
    for c in codes:
        names = [f"2026-10-19 18.06 {c} – Chain rule", f"2026-10-19 {c} 04", f"2026-10-19 {c} Chain rule"]
        same(got[c], [names, names, ["18:06", "00:00", "00:00"], names], f"the names in {c}, the same named again, and their start")
    same(got["again"], ["2026-10-19 Linear Algebra 18.06 04", "2026-10-19 18.06 01"], "a class whose course folder is 18.06")
    same(got["joined"], [["14:10", title, "14:10"] for title in ("_foo", "-foo", ", x", ".22 x")], "a time with no blank behind it")
    same(got["generic"][:2], ["2026-10-19 18.06 18.06", "2026-10-19 18.06 18.06 (2)"], "names that say the time")


@case("tools", "names-number-with-slides", known="the lecture number counts a slides list that lies beside a transcript as one more lecture; that happens only for lectures whose audio is gone, since a deck is otherwise kept with the audio")
def number_with_slides(box: Box):
    "The lecture number counts lectures, not the files that lie beside them."
    named(box, (("course-number", REC, "Calculus", None, "2026-10-21 MATH101 02"),),
          ("Calculus/2026-10-14 10.00 Calculus.json", "Calculus/2026-10-14 10.00 Calculus.slides.json"))


@case("tools", "names-kind", known="a recording whose name holds a section or kind (LEC0101, Calc Tut) counts as a title someone typed, so no scheme is applied and the Lecture kind block never shows")
def name_kind(box: Box):
    "A recording that carries its section takes the scheme, with the kind and number of that section."
    named(box, ((["date", "course_code", "kind", "number"], f"{REC} TUT0204", "Calculus", None, "2026-10-21 MATH101 Tutorial 204"),))


@case("tools", "names-with-accents")
def name_accents(box: Box):
    "A topic keeps its letters, accented or in another alphabet, and curly apostrophes, however the accent is spelled; punctuation and emoji still go."
    named(box, (("short-topic", REC, "Calculus", "Poincaré maps and flows", "2026-10-21 Calculus Poincaré maps and"),
                ("short-topic", REC, "Calculus", unicodedata.normalize("NFD", "Poincaré maps and flows"), "2026-10-21 Calculus Poincaré maps and"),
                ("short-topic", REC, "Calculus", "Уравнение теплопроводности: вывод и решение", "2026-10-21 Calculus Уравнение теплопроводности вывод"),
                ("short-topic", REC, "Calculus", "L’équation d'Euler 🎲️ (suite)", "2026-10-21 Calculus L’équation d'Euler suite"),
                ("short-topic", REC, "Calculus", "क्षेत्रमिति और त्रिकोणमिति के सूत्र", "2026-10-21 Calculus क्षेत्रमिति और त्रिकोणमिति"),
                (["date", "content_2"], REC, "Calculus", "intel·ligència artificial i aprenentatge", "2026-10-21 intel·ligència artificial"),
                (["date", "content_2"], REC, "Calculus", "צה״ל וארה״ב היום", "2026-10-21 צה״ל וארה״ב")))
    same(box.python("import namer, transcribe_meetings as t\nout([namer.parse_topic('Schrödinger equation'), t.content_title('Poincaré maps and Lagrange.')])"),
         ["Schrödinger equation", "Poincaré maps Lagrange"], "the topics")
    asked = ("élan vital", "Größe", "x_y 'quoted' X-ray", "The constant multiple rule for derivatives of scaled functions")
    same(box.python("import namer\nout([namer.parse_topic(t) for t in json.loads(sys.argv[1])])", json.dumps(asked)),
         ["Élan vital", None, "X y 'quoted' X ray", "The constant multiple rule for derivatives"], "what the naming model's answers become")


@case("tools", "names-accent-not-renamed")
def name_same_accent(box: Box):
    "A lecture whose new name differs only in how the accent is spelled keeps its files; it does not become a second one."
    box.json("naming.json", {"preset": "custom", "tokens": ["date", "time", "class"]})
    box.write("meetings/Vocab/Résumé.txt", "cv\n")
    stem = unicodedata.normalize("NFD", "2026-10-19 15.28 Résumé")
    for ext, text in ((".json", json.dumps({"class": "Résumé", "turns": [{"text": "Hello."}]})), (".md", "# Résumé\n")):
        box.write(f"meetings/Transcripts/Résumé/{stem}{ext}", text)
    before = box.files(box.meetings)
    box.python("import transcribe_meetings as t\nfrom pathlib import Path\nj = next((t.TRANSCRIPTS / 'Résumé').glob('*.json'))\nt.apply_local_name(j)\nt.rename_lecture(j, t.nfc(j.stem))\nout(1)")
    same(box.files(box.meetings), before, "the files")


@case("tools", "names-without-spaces")
def name_spaceless(box: Box):
    "In a language written without spaces a topic is as long as one of so many words: it is neither turned away as one word nor kept at any length."
    long = "今日は線形代数の固有値について話します、そして行列の対角化も少しだけ説明します"
    named(box, ((["date", "content_2"], REC, "Calculus", long, "2026-10-21 今日は線形"), (["date", "content_4"], REC, "Calculus", "線形代数の固有値と対角化", "2026-10-21 線形代数の固有値"),
                (["date", "content_2"], REC, "Calculus", "シュレーディンガー方程式の解", "2026-10-21 シュレーディンガー方程式"),
                (["date", "content"], REC, "Calculus", "線形代数", "2026-10-21 線形代数")))
    same(box.python("""import namer, naming, transcribe_meetings as t
long = sys.argv[1]
out([t.content_title(long + "。次は行列です。"), t.content_title("今天我们讨论线性代数！很好"), len(t.content_title("วันนี้เราจะเรียนเรื่องสมการเชิงอนุพันธ์และการประยุกต์ใช้ในชีวิตจริง")) < 60,
     [namer.parse_topic(x) for x in ("線形代数", "行列式", "解", long)], [naming.says_enough(x) for x in (long, "はい。", "Yes, this is it.", "one two three four five six seven eight")]])""", long),
         ["今日は線形代数の固有値について話します", "今天我们讨论线性代数", True,
          ["線形代数", "行列式", None, "今日は線形代数の固有値について話します"], [True, False, False, True]], "the names")


@case("tools", "names-end-to-end")
def names_end_to_end(box: Box):
    "Two lectures that come out with the same name both stay, with all their files and course copies, and the night keeps the names."
    box.json("naming.json", {"preset": "custom", "tokens": ["class", "sep_dash", "content_2"]})
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    box.write("meetings/Vocab/Calculus.txt", CALCULUS)
    box.plan("fluidaudiocli", {"text": "Today we prove the constant multiple rule for derivatives of a scaled function."})
    for day in (19, 21):
        tone(box.inbox / f"2026-10-{day} 15.28 Calculus.wav", 4)
    box.pipeline(env=SETTINGS)
    names = ["Calculus – Today prove (2)", "Calculus – Today prove"]
    want = sorted(f"{n}{e}" for n in names for e in (".json", ".md", ".srt"))
    same(box.files(box.transcripts / "Calculus"), want, "the transcripts")
    box.pipeline("--nightly", "--force", env=SETTINGS)
    same([f for f in box.files(box.transcripts / "Calculus") if ".fast" not in f], want, "the transcripts after the night")
    same(box.files(box.home / "School/MATH101/Lectures"), want, "the course folder")
    same(sorted(load_json(box.transcripts / f"Calculus/{n}.json")["source"] for n in names),
         ["2026-10-19 15.28 Calculus.wav", "2026-10-21 15.28 Calculus.wav"], "the recordings they came from")


# the naming model

FAILS_DOWNLOAD = '#!/bin/sh\ncase "$*" in *snapshot*) echo "No space left on device" >&2; exit 1;; esac\n'
NAMER_WEIGHTS = "hf-hub/models--mlx-community--Qwen3-0.6B-4bit/snapshots/rev/model.safetensors"
TALK = "today we prove the constant multiple rule for derivatives of a scaled function"
MLX = '''import json, os
class Tokenizer:
    def apply_chat_template(self, messages, **_):
        return " ".join(m["content"] for m in messages)
    def encode(self, text):
        return text.split()
    def decode(self, words):
        return " ".join(words)
def load(repo):
    return repo, Tokenizer()
def generate(model, tokenizer, prompt, **_):
    open(os.environ["PROMPT"], "w").write(prompt)
    if os.environ["REPLY"] == "crash":
        raise MemoryError("no room for the model")
    return os.environ["REPLY"]
'''


def ask_topic(box: Box, reply: str, said: str = TALK, weights: int = 1_100_000) -> tuple:
    """The naming model's answer for a talk: what is printed, what it complains about, and what the model was given."""
    box.write("mlx/mlx_lm/__init__.py", MLX)
    box.write("mlx/mlx_lm/sample_utils.py", "def make_sampler(temp):\n    return None\n")
    box.write("mlx/huggingface_hub/__init__.py", "def snapshot_download(*_, **__):\n    raise SystemExit('a model that is here was asked for again')\n")
    box.write("mlx/huggingface_hub/constants.py", f"HF_HUB_CACHE = {str(box.root / 'hf-hub')!r}\n")
    put(box.root / NAMER_WEIGHTS, weights)
    put((box.root / NAMER_WEIGHTS).with_name("config.json"), 20)
    prompt = box.write("prompt.txt", "")
    done = tool(box, "namer.py", "--topic", stdin=said, env={"PYTHONPATH": box.root / "mlx", "PROMPT": prompt, "REPLY": reply})
    return done.stdout.strip(), done.stderr.strip(), prompt.read_text()


@case("tools", "topic-answers")
def topic_answers(box: Box):
    "Of the naming model's answer only a topic of 2 to 6 words is used, without its thinking, label, quotes or forbidden characters."
    for reply, want in (
            ("Constant multiple rule", "Constant multiple rule"), ("<think>\nLimits?\n</think>\n\nchain rule proofs.", "Chain rule proofs"),
            ('Topic: "Limits: left/right"', "Limits left right"), ("\n\n  Title - Newton's laws  \nIt covers forces.", "Newton's laws"),
            ("The proof of the constant multiple rule for scaled functions", "The proof of the constant multiple"),
            ("Calculus", ""), ("", ""), ("<think>\n\n</think>", ""), ("??? !!!", "")):
        same(ask_topic(box, reply)[:2], (want, ""), f"the topic for {reply!r}")


@case("tools", "topic-from-the-talk")
def topic_talk(box: Box):
    "The model reads what was said and by whom; a talk too long for it keeps its beginning and end, and one of a few words is not sent."
    turns = [{"speaker": "Instructor", "text": TALK}, {"speaker": "", "text": "any questions"}, "broken", {"text": None}]
    expect(ask_topic(box, "x", json.dumps({"turns": turns}))[2].endswith(f"Transcript:\nInstructor: {TALK}\nany questions"), "the words of a transcript file")
    same([ask_topic(box, "Some good topic", said)[::2] for said in ("", "good morning everyone", json.dumps({"turns": []}))], [("", "")] * 3, "short talks")
    prompt = ask_topic(box, "x", " ".join(f"w{i}" for i in range(40_000)))[2].split()
    expect(29_000 < len(prompt) <= 30_000 and prompt[-1] == "w39999" and "w0" in prompt and "w20000" not in prompt, f"{len(prompt)} words, up to {prompt[-1]}")


@case("tools", "topic-without-the-model")
def topic_without(box: Box):
    "Without the whole model, or when it crashes, there is no topic and no failure: the lecture keeps its name."
    same(ask_topic(box, "Some good topic", weights=900_000), ("", "", ""), "with a model file that is not whole")
    same(ask_topic(box, "crash")[:2], ("", "namer failed: no room for the model"), "when the model crashes")
    (box.root / NAMER_WEIGHTS).unlink()
    done = tool(box, "namer.py", "--topic", "--download-if-missing", stdin=TALK, env={"VENV_PYTHON": script(box, "bin/python", FAILS_DOWNLOAD)})
    same((done.stdout, done.stderr.splitlines()[0]), ("", "namer download skipped: download failed:"), "when it cannot be downloaded")


@case("tools", "namer-download")
def namer_download(box: Box):
    "Download fetches the naming model through the venv, and says why when a step fails."
    ready = lambda env: tool(box, "namer.py", "--ready", ok=None, env=env).returncode   # noqa: E731
    script(box, "work/runtime/python/bin/python3", "#!/bin/sh\nexit 0\n")   # Lectern's own Python, so nothing gets installed
    good = {"VENV_PYTHON": script(box, "bin/python", FETCHES), "GETS": box.root / "none"}
    same(ready(good), 1, "ready before the download")
    for code, env, said in ((FAILS_DOWNLOAD, {}, "download failed:\nNo space left on device"),
                            ("#!/bin/sh\nexit 0\n", {}, "mlx-community/Qwen3-0.6B-4bit downloaded but the weights are missing"),
                            ('#!/bin/sh\ncase "$*" in *mlx_lm*) exit 1;; esac\n', {}, "mlx-lm did not install")):
        done = tool(box, "namer.py", "--download", ok=False, env={"VENV_PYTHON": script(box, "bin/other", code), **env})
        same((done.stdout, done.stderr.strip()), ("", said), "what a failed download says")
    put(box.root / NAMER_WEIGHTS, 1_100_000)
    same((tool(box, "namer.py", "--download", env=good).stdout.strip(), ready(good), ready({"VENV_PYTHON": box.root / "none"})),
         (str((box.root / NAMER_WEIGHTS).parents[2]), 0, 1), "with the model there: the path, ready, and ready without the venv")


@case("tools", "namer-download-without-tools")
def namer_tools(box: Box):
    "On a Mac without the accurate pass's tools, Download makes the venv first and installs what the naming model needs."
    python, venv = script(box, "made/python", FETCHES), box.work / "venv/bin/python"
    script(box, "work/runtime/python/bin/python3", f'#!/bin/sh\n[ "$1 $2" = "-m venv" ] && mkdir -p "$3/bin" && cp "{python}" "$3/bin/python"\n')
    put(box.root / NAMER_WEIGHTS, 1_100_000)
    done = tool(box, "namer.py", "--download", ok=None, env={"VENV_PYTHON": venv, "GETS": box.root / "none"})
    same((done.returncode, done.stdout.strip(), done.stderr), (0, str((box.root / NAMER_WEIGHTS).parents[2]), ""), "exit and output")
    asked = (box.home / "asked").read_text().splitlines()
    same([line for line in asked if line.startswith("-m pip")], [f"-m pip install -q -c {ENGINE / 'accurate-tools.txt'} mlx-lm huggingface_hub"], "what was installed")


@case("tools", "namer-in-a-venv-of-its-own-python")
def namer_own_python(box: Box):
    "The naming model's tools are found in a venv made from the very Python that asks, as on every new install."
    box.run([RUN.python, "-m", "venv", "--without-pip", box.work / "venv"])
    packages, = (box.work / "venv/lib").glob("python*/site-packages")
    (packages / "mlx_lm.py").write_text("")
    put(box.root / NAMER_WEIGHTS, 1_100_000)
    same(tool(box, "namer.py", "--ready", ok=None, env={"VENV_PYTHON": box.work / "venv/bin/python"}).returncode, 0, "ready")


@case("tools", "namer-venv-cut-off")
def namer_cut_venv(box: Box):
    "A venv that was cut off before pip was in it is made again by Download, and one with pip is kept."
    python, venv = script(box, "made/python", FETCHES), box.work / "venv/bin/python"
    script(box, "work/runtime/python/bin/python3", f'#!/bin/sh\necho "$@" >> "$HOME/made"\ncp "{python}" "$3/bin/python"\n')
    put(box.root / NAMER_WEIGHTS, 1_100_000)
    for pip, wanted in ((False, [f"-m venv {box.work / 'venv'} --clear"]), (True, [])):
        script(box, "work/venv/bin/python", '#!/bin/sh\ncase "$*" in *"import mlx_lm"*) [ -e "$HOME/lm" ];; *pip*) : > "$HOME/lm";; esac\n')
        if pip:
            script(box, "work/venv/bin/pip", "#!/bin/sh\n")
        for log in ("made", "lm"):
            (box.home / log).unlink(missing_ok=True)
        done = tool(box, "namer.py", "--download", ok=None, env={"VENV_PYTHON": venv, "GETS": box.root / "none"})
        made = (box.home / "made").read_text().splitlines() if (box.home / "made").exists() else []
        same((done.returncode, done.stderr, made), (0, "", wanted), f"exit, complaints and new venvs with{'' if pip else 'out'} pip")


@case("tools", "naming-model-cut-off")
def naming_cut_off(box: Box):
    "A naming model whose download was stopped takes room and can be removed, but does not count as downloaded."
    item = lambda: next(it for it in json.loads(tool(box, "models.py", "inventory", "--json").stdout)["items"] if it["role"] == "Lecture naming")   # noqa: E731
    put(box.root / NAMER_WEIGHTS.split("/snapshots")[0] / "blobs/abc.part", 3_000_000)
    same([item()[k] for k in ("size", "can_remove", "complete")], ["3.0 MB", True, False], "with half of it here")
    put(box.root / NAMER_WEIGHTS, 1_100_000)
    same(item()["complete"], True, "with all of it here")


# ---------------------------------------------------------------- cloud clients

KEY = "sk-SECRET-123"
HEARD = "Today we take the limit of the secant line."
WORDS = [(w, round(0.1 + i * 0.4, 1), round(0.4 + i * 0.4, 1)) for i, w in enumerate(HEARD.split())]


def assign(box: Box, kind: str, url: str, model: str = "m-1") -> None:
    """The draft goes to a cloud client, as the Models page saves it."""
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.json("work/cloud-clients.json", {"draft": "c1", "accurate": None, "clients": [
        {"id": "c1", "name": "Campus", "kind": kind, "base_url": url, "model": model, "language": "en"}]})
    box.json("work/cloud-keys.json", {"c1": KEY})
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc\nsecant line\nRiemann\n")
    tone(box.inbox / f"{REC}.wav", 4)


def draft(box: Box, hasty=False, **more):
    """One fast pass: what it said, the drafted transcript, and where everything ended up. A `hasty` one asks a service
    that does not answer again at once, and not for a minute."""
    done = box.python("import cloud_clients as c, transcribe_meetings as t\nc.BUSY_WAITS = (0,) * len(c.BUSY_WAITS)\n"
                      "sys.argv = ['transcribe_meetings.py']\nsys.exit(t.main())", env=SETTINGS, **more) if hasty else box.pipeline(env=SETTINGS, **more)
    made = box.transcripts / f"Calculus/{REC}.json"
    return done.stdout + done.stderr, load_json(made) if made.exists() else None, [f for f in box.files(box.meetings) if not f.startswith("Vocab/")]


DONE = sorted([f"Processed/Calculus/{REC}.wav", "Transcripts/index.json", *(f"Transcripts/Calculus/{REC}{e}" for e in (".json", ".md", ".srt"))])
FAILED = [f"Failed/{REC}.wav", "Transcripts/index.json"]
WAITS = [f"Inbox/{REC}.wav", "Transcripts/index.json"]


def blocked(box: Box) -> list[str]:
    """What the watchdog and Today say keeps recordings in the Inbox."""
    return [line for line in (box.caches / "meeting-transcriber.status").read_text().splitlines() if line.startswith("blocked ")]


def openai(path, body):
    return 200, {"text": HEARD, "words": [{"word": w, "start": a, "end": b} for w, a, b in WORDS]}


def deepgram(path, body):
    return 200, {"results": {"channels": [{"alternatives": [{"words": [{"word": w.lower(), "punctuated_word": w, "start": a, "end": b} for w, a, b in WORDS]}]}]}}


def assemblyai(path, body):
    return 200, {"/v2/upload": {"upload_url": "http://files/1"}, "/v2/transcript": {"id": "job-1"}}.get(
        path, {"status": "completed", "words": [{"text": w, "start": a * 1000, "end": b * 1000} for w, a, b in WORDS]})


for kind, answer, asked in (
        ("openai", openai, [("POST", "/audio/transcriptions", f"Bearer {KEY}")]),
        ("deepgram", deepgram, [("POST", "/listen?model=m-1&language=en&punctuate=true&smart_format=true&keywords=Riemann", f"Token {KEY}")]),
        ("assemblyai", assemblyai, [("POST", "/v2/upload", KEY), ("POST", "/v2/transcript", KEY), ("GET", "/v2/transcript/job-1", KEY)])):
    @case("tools", f"cloud-{kind}", args=(kind, answer, asked))
    def cloud_draft(box: Box, kind, answer, asked):
        "A draft assigned to a cloud client is sent there with the class's words, comes back with its times, and no local speech model runs."
        with Server(answer) as service:
            assign(box, kind, service.url)
            _, made, files = draft(box)
        same([(m, p, {k.lower(): v for k, v in h.items()}["authorization"]) for m, p, h, _ in service.seen], asked, "the requests")
        same(files, DONE, "the Meetings folder")
        same((made["engine"], made["asr_model"], " ".join(t["text"] for t in made["turns"]), made["turns"][0]["start"]),
             ("cloud", "Campus (m-1)", HEARD, 0.1), "the transcript")
        expect(service.seen[0][3].count(b"RIFF") == 1, "the recording was not sent as a WAV")
        if kind == "openai":
            sent = dict(re.findall(r'name="([^"]+)"\r\n\r\n(.*?)\r\n', service.seen[0][3].decode("latin-1")))
            same({k: sent.get(k) for k in ("model", "language", "response_format", "prompt")},
                 {"model": "m-1", "language": "en", "response_format": "verbose_json", "prompt": "secant line, Riemann"}, "the form")
        if kind == "assemblyai":
            same(json.loads(service.seen[1][3]), {"audio_url": "http://files/1", "language_code": "en", "speech_model": "m-1", "model": "m-1",
                                                  "word_boost": ["secant line", "Riemann"]}, "the job")
        same([c["argv"][0] for c in box.calls("fluidaudiocli")], ["process"], "local models that ran (speaker labels only)")


@case("tools", "cloud-assemblyai-takes-its-time")
def cloud_waits(box: Box):
    "While AssemblyAI is still working on a recording it is asked again, until the words are there."
    states = ["queued", "processing"]

    def answer(path, body):
        return (200, {"status": states.pop(0)}) if path.endswith("/job-1") and states else assemblyai(path, body)
    with Server(answer) as service:
        assign(box, "assemblyai", service.url)
        _, made, files = draft(box, ok=None)
    same((files, [p for _, p, *_ in service.seen][2:]), (DONE, ["/v2/transcript/job-1"] * 3), "the Meetings folder, and how often it was asked")
    same(" ".join(t["text"] for t in made["turns"]), HEARD, "the transcript")


@case("tools", "cloud-deepgram-odd-words")
def cloud_odd_words(box: Box):
    "The words of a class reach Deepgram letter by letter, also Poincaré and R&D."
    with Server(deepgram) as service:
        assign(box, "deepgram", service.url)
        box.write("meetings/Vocab/Calculus.txt", "@match: Calc\nPoincaré\nR&D\n")
        same(draft(box, ok=None)[2], DONE, "the Meetings folder")
    same(",".join(parse_qs(urlparse(service.seen[0][1]).query)["keywords"]), "Poincaré,R&D", "the words sent")


@case("tools", "cloud-openai-without-word-times")
def cloud_sentences(box: Box):
    "A compatible server that refuses to time words is asked again without that, and the times it gives its sentences place the words."
    said = [{"text": "Today we take", "start": 0.5, "end": 1.1}, {"text": "the limit of the secant line.", "start": 2.0, "end": 3.2}]

    def answer(path, body):
        boundary = service.seen[-1][2]["Content-Type"].partition("boundary=")[2].encode()
        if b"timestamp_granularities" in body or not body.startswith(b"--" + boundary) or b"secant line, Riemann" not in body:
            return 400, {"error": "cannot read this form"}
        return 200, {"text": HEARD, "segments": said}
    with Server(answer) as service:
        assign(box, "openai", service.url)
        _, made, files = draft(box, ok=None)
    same((files, len(service.seen)), (DONE, 2), "the Meetings folder, and the requests")
    same([(w["text"], round(w["start"], 1)) for t in made["turns"] for w in t["words"]],
         [("Today", 0.5), ("we", 0.7), ("take", 0.9), ("the", 2.0), ("limit", 2.2), ("of", 2.4), ("the", 2.6), ("secant", 2.8), ("line.", 3.0)], "the words")


GPT_FORM = [("model", "gpt-transcribe"), ("response_format", "json"), ("languages[]", "en"), ("keywords[]", "secant line"), ("keywords[]", "Riemann")]


def form(body: bytes) -> list[tuple[str, str]]:
    """The fields of a request without its sound."""
    return re.findall(r'name="([^"]+)"\r\n\r\n(.*?)\r\n--', body.decode("latin-1"), re.S)


def gpt(hears):
    """OpenAI's gpt-transcribe: it refuses the forms OpenAI's refuses, and gives the text hears(body) without any times."""
    def answer(path, body):
        sent = form(body)
        names = {name for name, _ in sent}
        if (("response_format", "json") not in sent or names & {"language", "timestamp_granularities[]"} or b"RIFF" not in body
                or any(name == "keywords[]" and re.search(r"[<>\r\n]", value) for name, value in sent)):
            return 400, {"error": {"message": "unsupported or invalid parameter"}}
        said = hears(body)
        return (200, {"text": said, "languages": [{"code": "en"}]}) if isinstance(said, str) else (said, {"error": {"message": "not now"}})
    return answer


def local_runs(box: Box) -> list[str]:
    """The local models that ran: the draft model is "transcribe", the speaker labels are "process"."""
    return sorted(c["argv"][0] for c in box.calls("fluidaudiocli"))


@case("tools", "cloud-gpt-transcribe")
def cloud_gpt(box: Box):
    "OpenAI's model without times gets the form it takes, once. The transcript has its text, at the times of this Mac's own draft."
    with Server(gpt(lambda body: HEARD)) as service:
        assign(box, "openai", service.url, "gpt-transcribe")
        with (box.meetings / "Vocab/Calculus.txt").open("a") as words:
            words.write("a<b\n")   # one such keyword and OpenAI refuses the request
        box.plan("fluidaudiocli", {"words": [[w.lower().strip("."), a, b, 0.9] for w, a, b in WORDS]})
        _, made, files = draft(box)
    same((files, [p for _, p, *_ in service.seen]), (DONE, ["/audio/transcriptions"]), "the Meetings folder, and the requests")
    sent = form(service.seen[0][3])
    same(sorted(f for f in sent if "<" not in f[1]), sorted(GPT_FORM), "the form")
    same((made["engine"], made["asr_model"], [(w["text"], w["start"], w["end"]) for t in made["turns"] for w in t["words"]]),
         ("cloud", "Campus (gpt-transcribe)", WORDS), "the transcript")
    same(local_runs(box), ["process", "transcribe"], "local models that ran")
    same(box.files(box.caches / "meeting-transcriber-cloud-draft"), [], "what is kept in the end")


@case("tools", "cloud-gpt-hears-other-words")
def cloud_gpt_differs(box: Box):
    "Where OpenAI and this Mac heard different words the text is OpenAI's, the words both have keep their times, and the others lie between them."
    here = [["today", 0.1, 0.3], ["we", 0.4, 0.5], ["um", 0.6, 0.7], ["take", 0.8, 1.0], ["the", 1.1, 1.2], ["limit", 1.8, 2.1], ["of", 2.2, 2.3],
            ["the", 2.4, 2.5], ["sequent", 2.6, 2.9], ["line", 3.0, 3.3]]   # "um" is not in the text, "exact" and "secant" are only there
    with Server(gpt(lambda body: "Today we take the exact limit of the secant line.")) as service:
        assign(box, "openai", service.url, "gpt-transcribe")
        box.plan("fluidaudiocli", {"words": here})
        words = [w for t in draft(box)[1]["turns"] for w in t["words"]]
    same(" ".join(w["text"] for w in words), "Today we take the exact limit of the secant line.", "the text")
    same([(w["text"], w["start"], w["end"]) for w in words if w["text"] not in ("exact", "secant")],
         [("Today", 0.1, 0.3), ("we", 0.4, 0.5), ("take", 0.8, 1.0), ("the", 1.1, 1.2), ("limit", 1.8, 2.1), ("of", 2.2, 2.3), ("the", 2.4, 2.5), ("line.", 3.0, 3.3)],
         "the words both have")
    times = [x for w in words for x in (w["start"], w["end"])]
    same(times, sorted(times), "the times, in order")


@case("tools", "cloud-gpt-down-then-back")
def cloud_gpt_back(box: Box):
    "While OpenAI takes nothing the recording waits in the Inbox, and what this Mac heard of it is kept: the next run asks only OpenAI."
    down, kept = [True], box.caches / "meeting-transcriber-cloud-draft"
    with Server(gpt(lambda body: 429 if down else HEARD)) as service:
        assign(box, "openai", service.url, "gpt-transcribe")
        box.plan("fluidaudiocli", {"words": [[*w, 0.9] for w in WORDS]})
        same((draft(box, hasty=True)[2], len(box.files(kept))), (WAITS, 1), "the Meetings folder, and the files kept")
        down.clear()
        _, made, files = draft(box, hasty=True)
    same((files, [(w["text"], w["start"], w["end"]) for t in made["turns"] for w in t["words"]]), (DONE, WORDS), "the Meetings folder and the words, with OpenAI back")
    same((local_runs(box).count("transcribe"), box.files(kept)), (1, []), "runs of the draft model, and what is kept in the end")


@case("tools", "cloud-gpt-long-recording")
def cloud_gpt_long(box: Box):
    "A long recording is cut in the pauses between the words, so that none is lost or there twice, and after a refusal it goes on where it stopped."
    here = [[f"w{i + 1}", round(0.2 + i * 0.5 + i // 3 * 0.6, 1), round(0.6 + i * 0.5 + i // 3 * 0.6, 1), 0.9] for i in range(15)]   # a pause after every third
    frames = bytearray(11 * 32000)
    for i, (_, a, b, _) in enumerate(here):
        frames[round(a * 32000):round(b * 32000)] = (1000 * (i + 1)).to_bytes(2, "little") * round((b - a) * 16000)   # word i sounds as the value i + 1 thousand
    taken: list[str] = []

    def hears(body):
        if len(taken) - hears.before >= 1:
            return 429
        at = body.index(b"data", body.index(b"RIFF")) + 8
        pcm = body[at:at + int.from_bytes(body[at - 4:at], "little")]
        values = [round(int.from_bytes(pcm[k:k + 2], "little", signed=True) / 1000) for k in range(0, len(pcm) - 320, 320)]
        taken.append(" ".join(f"w{v}" for v, before in zip(values, [0, *values]) if v and v != before))
        return taken[-1]
    with Server(gpt(hears)) as service:
        assign(box, "openai", service.url, "gpt-transcribe")
        with wave.open(str(box.inbox / f"{REC}.wav"), "wb") as out:
            out.setnchannels(1), out.setsampwidth(2), out.setframerate(16000)
            out.writeframes(bytes(frames))
        box.plan("fluidaudiocli", {"words": here})
        where = []
        while "Processed" not in where and len(where) < 8:
            hears.before = len(taken)
            box.python("import cloud_clients as c, transcribe_meetings as t\nc.BUSY_WAITS, c.CHUNK_S = (0,) * len(c.BUSY_WAITS), 4.0\n"
                       "sys.argv = ['transcribe_meetings.py']\nsys.exit(t.main())", env=SETTINGS)
            where.append(next(f for f in box.files(box.meetings) if f.endswith(".wav")).split("/")[0])
    expect(len(taken) > 2 and where == ["Inbox"] * (len(taken) - 1) + ["Processed"], f"where the recording is after each run: {where}, and what was taken: {taken}")
    same(" ".join(taken).split(), [w for w, *_ in here], "the words in the pieces taken")
    expect(all(int(piece.split()[-1][1:]) % 3 == 0 for piece in taken), f"a piece ends within a phrase: {taken}")
    made = load_json(box.transcripts / f"Calculus/{REC}.json")
    same([[w["text"].lower(), w["start"], w["end"]] for t in made["turns"] for w in t["words"]], [w[:3] for w in here], "the transcript")
    same((local_runs(box).count("transcribe"), box.files(box.caches / "meeting-transcriber-cloud-draft")), (1, []), "runs of the draft model, and what is kept in the end")


@case("tools", "cloud-gpt-stops-early")
def cloud_gpt_short(box: Box):
    "An answer that stops early is asked for again in halves, and what is still missing then stays as this Mac heard it."
    here = [[f"w{i}", round(i * 0.5, 1), round(i * 0.5 + 0.4, 1), 0.9] for i in range(120)]
    with Server(gpt(lambda body: "w0 w1 w2" if len(service.seen) < 3 else "")) as service:
        assign(box, "openai", service.url, "gpt-transcribe")
        tone(box.inbox / f"{REC}.wav", 60)
        box.plan("fluidaudiocli", {"words": here})
        said, made, files = draft(box)
    same((files, len(service.seen)), (DONE, 3), "the Meetings folder, and the requests")
    words = {w["text"].lower(): w["start"] for t in made["turns"] for w in t["words"]}
    same([w for w, *_ in here if w not in words], [], "words that are missing")
    same([words["w10"], words["w119"]], [5.0, 59.5], "their times")
    expect("left out" in said, said)


@case("tools", "cloud-gpt-accurate-pass")
def cloud_gpt_accurate(box: Box):
    "The accurate pass asks OpenAI's model without times in the form it takes, and keeps the times of the draft."
    j = nightly.draft(box, turns=nightly.SPOKEN)
    with Server(gpt(lambda body: "We defined limits. Any questions so far?")) as service:
        assign(box, "openai", service.url, "gpt-transcribe")
        (box.inbox / f"{REC}.wav").unlink()
        box.json("work/cloud-clients.json", {**load_json(box.work / "cloud-clients.json"), "draft": None, "accurate": "c1"})
        nightly.night(box)
    same([sorted(form(body)) for *_, body in service.seen if body], [sorted(GPT_FORM)], "the forms sent")
    starts = [(w["text"], w["start"]) for t in nightly.SPOKEN[:2] for w in t["words"]]   # the draft has "define"
    same((load_json(j)["engine"], [(w["text"], w["start"]) for t in load_json(j)["turns"] for w in t["words"]]),
         ("cloud-asr", [(w.replace("define", "defined"), a) for w, a in starts]), "the transcript")


REFUSES = "blocked Campus (m-1) takes no recordings now, so they wait in the Inbox. "
SILENT = "blocked Campus (m-1) can't be reached, so recordings wait in the Inbox. Lectern tries again every 10 minutes."
for name, kind, answer, says, *waits in (
        ("bad-key", "openai", (401, {"error": "bad key"}), 'POST {url}/audio/transcriptions failed (401): {{"error": "bad key"}}',
         REFUSES + "Check its API key in Settings → Models."),
        ("no-credit", "deepgram", (402, "pay first"), "POST {url}/listen failed (402): pay first", REFUSES + "Its account needs credit."),
        ("server-error", "deepgram", (500, "oops"), "POST {url}/listen failed (500): oops"),
        ("login-page", "openai", (200, "<html>Sign in</html>"), "POST {url}/audio/transcriptions returned non-JSON"),
        ("silence", "openai", (200, {"text": ""}), "Campus (m-1) returned no speech"),
        ("bad-times", "openai", (200, {"words": [{"word": "a", "start": "soon"}]}), "could not convert string to float: 'soon'"),
        ("no-upload", "assemblyai", (200, {}), "AssemblyAI upload returned no upload_url"),
        ("job-fails", "assemblyai", (200, {"upload_url": "u", "id": "1", "status": "error", "error": "no audio stream"}), "AssemblyAI failed: no audio stream"),
        ("offline", "openai", None, "POST {url}/audio/transcriptions failed: [Errno 61] Connection refused", SILENT)):
    @case("tools", f"cloud-fails-{name}", args=(kind, answer, says, waits))
    def cloud_fails(box: Box, kind, answer, says, waits):
        "When the service cannot do a recording it is kept in Failed, and it waits in the Inbox while the service takes none at all. The log says why without the key, and a second try works."
        with Server(lambda path, body: answer) as service:
            if not answer:
                service.http.server_close()
            assign(box, kind, service.url)
            said, _, files = draft(box, ok=None, hasty=not answer)
        same((files, blocked(box)), (WAITS if waits else FAILED, waits), "the Meetings folder, and what keeps recordings waiting")
        expect(f"{REC}.wav{' stays in the Inbox' if waits else ''}: {says.format(url=service.url)}" in said, said)
        logs = said + (box.root / "commands.log").read_text() + "".join(p.read_text(errors="replace") for p in box.home.rglob("*") if p.is_file())
        expect(KEY not in logs, "the key is in the log")
        same([c["argv"][1].count(f"{REC}.wav") for c in box.calls("osascript")], [] if waits else [1], "notifications")
        with Server({"openai": openai, "deepgram": deepgram, "assemblyai": assemblyai}[kind]) as service:
            assign(box, kind, service.url)
            (box.meetings / f"Failed/{REC}.wav").unlink(missing_ok=True)
            same((draft(box)[2], blocked(box)), (DONE, []), "the Meetings folder after the second try, and what keeps recordings waiting")


@case("tools", "cloud-no-answer")
def cloud_no_answer(box: Box):
    "A service that takes the recording and never answers is given up on, and the recording waits for the next run."
    late = threading.Event()
    with Server(lambda path, body: (late.wait(30), (200, ""))[1]) as service:
        assign(box, "deepgram", service.url)
        box.python("import cloud_clients as c, transcribe_meetings as t\nc.http_json.__kwdefaults__['timeout'] = 0.5\nsys.argv = ['transcribe_meetings.py']\nt.main()",
                   env=SETTINGS, timeout=12)
        late.set()
    same((box.files(box.meetings), blocked(box)), ([*WAITS, "Vocab/Calculus.txt"], [SILENT]), "the Meetings folder, and what keeps recordings waiting")


@case("tools", "cloud-answers-all-but-one")
def cloud_all_but_one(box: Box):
    "A recording the service never answers about does not keep the others waiting: the next run takes them first."
    second = "2026-11-05 14.10 Calculus"

    def answer(path, body):
        return (503, "busy") if len(body) > 200_000 else deepgram(path, body)   # only the first recording is that long
    with Server(answer) as service:
        assign(box, "deepgram", service.url)
        tone(box.inbox / f"{REC}.wav", 9)
        tone(box.inbox / f"{second}.wav", 2)
        same([[f for f in draft(box, hasty=True)[2] if f.startswith(("Inbox/", "Processed/"))] for _ in range(2)],
             [[f"Inbox/{REC}.wav", f"Inbox/{second}.wav"], [f"Inbox/{REC}.wav", f"Processed/Calculus/{second}.wav"]], "the recordings after each run")
    same(blocked(box), [SILENT], "what keeps recordings waiting")


@case("tools", "cloud-more-than-an-hour-takes")
def cloud_goes_on(box: Box):
    "A long recording of which the service takes a part each time is not sent again from its start: the next runs go on from there."
    taken: list[bytes] = []

    def answer(path, body):
        if len(taken) - answer.before >= 2:
            return 429, "that is all for this hour"
        taken.append(body)
        return deepgram(path, body)
    with Server(answer) as service:
        assign(box, "deepgram", service.url)
        tone(box.inbox / f"{REC}.wav", 9)
        where = []
        for _ in range(3):
            answer.before = len(taken)
            box.python("import cloud_clients as c, transcribe_meetings as t\nc.BUSY_WAITS = (0,) * len(c.BUSY_WAITS)\nc.CHUNK_S, c.CHUNK_OVERLAP_S = 2.0, 0.5\n"
                       "sys.argv = ['transcribe_meetings.py']\nsys.exit(t.main())", env=SETTINGS)
            where.append(next(f for f in box.files(box.meetings) if f.endswith(".wav")).split("/")[0])
    same((where, len(taken)), (["Inbox", "Inbox", "Processed"], 6), "where the recording is after each run, and how many parts were taken in all")
    same(box.files(box.caches / "meeting-transcriber-cloud-draft"), [], "what is kept of the answers in the end")


@case("tools", "cloud-busy-once")
def cloud_busy(box: Box):
    "A service that says it is busy is asked again a moment later."
    with Server(lambda path, body: deepgram(path, body) if len(service.seen) > 1 else (429, "slow down")) as service:
        assign(box, "deepgram", service.url)
        same(draft(box)[2], DONE, "the Meetings folder")


@case("tools", "cloud-answer-without-text")
def cloud_odd_answer(box: Box):
    "An answer without a transcript in it is a failure, not a transcript."
    with Server(lambda path, body: (200, "[1]")) as service:
        assign(box, "openai", service.url)
        same(draft(box)[2], FAILED, "the Meetings folder")


@case("tools", "cloud-long-recording")
def cloud_long(box: Box):
    "A long recording goes in ten-minute pieces under 25 MB, and every word comes back once, at its own time, also where two pieces meet."
    at = [5, 300, 599.2, 599.9, 600.4, 650, 1198.5, 1290]   # the third is in both pieces, the fourth is cut by the end of the first
    sound = box.root / "lecture.wav"
    with wave.open(str(sound), "wb") as out:
        out.setnchannels(1), out.setsampwidth(2), out.setframerate(16000)
        frames, second = bytearray(1300 * 32000), 32000
        for i, start in enumerate(at):
            a = round(start * second)
            frames[a:a + 9600] = (1000 * (i + 1)).to_bytes(2, "little") * 4800   # word i is 0.3 s of the value i + 1 thousand
        out.writeframes(bytes(frames))

    def listen(path, body):
        pcm = body[body.index(b"data") + 8:]
        words, last = [], 0
        for k in range(0, len(pcm) - 320, 320):   # every 10 ms
            value = round(int.from_bytes(pcm[k:k + 2], "little", signed=True) / 1000)
            if value and value != last:
                words.append({"word": f"w{value}", "start": k / 32000, "end": k / 32000 + 0.01})
            elif value:
                words[-1]["end"] = k / 32000 + 0.01
            last = value
        return 200, {"results": {"channels": [{"alternatives": [{"words": words}]}]}}

    with Server(listen) as service:
        got = box.python("import cloud_clients as c\nout(c.transcribe_words(Path(sys.argv[1]), {'kind': 'deepgram', 'base_url': sys.argv[2], 'api_key': 'k'}))",
                         sound, service.url)
    same([len(b) // 1_000_000 for *_, b in service.seen], [19, 19, 3], "megabytes sent")
    same([w for w, *_ in got], [f"w{i + 1}" for i in range(len(at))], "the words")
    same([round(s, 1) for _, s, _ in got], at, "when they start")


@case("tools", "cloud-pieces-to-the-sample")
def cloud_pieces(box: Box):
    "A piece of a recording has exactly its samples: none missing or twice where it begins and ends, wherever in the lecture that is."
    sound, rate = box.root / "lecture.wav", 16000
    count = 130 * rate + 7
    with wave.open(str(sound), "wb") as out:
        out.setnchannels(1), out.setsampwidth(2), out.setframerate(rate)
        out.writeframes(b"".join((n * 31 % 65536).to_bytes(2, "little") for n in range(count)))
    times = [(0, 60), (59, 119), (118, count / rate), (33.333, 33.9), (0.001, 0.5), (127.25, 130)]
    got = box.python("""
import wave, cloud_clients as c
pieces = []
for start, end in json.loads(sys.argv[2]):
    c.extract_wav(Path(sys.argv[1]), Path(sys.argv[1]).with_name("piece.wav"), start, end)
    with wave.open(str(Path(sys.argv[1]).with_name("piece.wav"))) as piece, wave.open(sys.argv[1]) as whole:
        first = round(start * 16000)
        whole.setpos(first)
        frames = piece.readframes(1 << 30)
        pieces.append([piece.getnframes(), frames == whole.readframes(piece.getnframes())])
out(pieces)
""", sound, json.dumps(times))
    same(got, [[round(round(end, 3) * rate) - round(start * rate), True] for start, end in times], "samples in each piece, and whether they are the recording's")


@case("tools", "cloud-not-assigned")
def cloud_off(box: Box):
    "Without an assigned client that has a key, the recording never leaves this Mac and the local draft model does the work."
    with Server(openai) as service:
        assign(box, "openai", service.url)
        client = {"id": "c1", "name": "Campus", "kind": "openai", "base_url": service.url, "model": "m-1"}
        for store, keys in (("[broken", {"c1": KEY}), ({"draft": "c1", "clients": None}, {"c1": KEY}), ({"draft": "gone", "clients": [client]}, {"gone": KEY}),
                            ({"draft": None, "clients": [client]}, {"c1": KEY}), ({"draft": "c1", "accurate": "c1", "clients": [client]}, {"c1": " "})):
            box.write("work/cloud-clients.json", store if isinstance(store, str) else json.dumps(store))
            box.json("work/cloud-keys.json", keys)
            same(box.python("import cloud_clients as c\nout([c.active('draft'), c.active('accurate')])"), [None, None], f"who gets audio with {store} and {keys}")
        same((draft(box)[1]["engine"], service.seen), ("parakeet", []), "what wrote the draft, and the requests")


@case("tools", "cloud-key-check")
def key_check(box: Box):
    "Adding a client tells a working key from a refused one, and from a server that cannot say, without sending sound."
    refused = 'The server refused the key ({}). {{"error": "no such key"}}'
    for code, want in ((200, ["ok", "The key worked."]), (401, ["refused", refused.format(401)]), (403, ["refused", refused.format(403)]),
                       (404, ["unchecked", "The server has no key-check page. The client was saved, but Lectern could not confirm the key."]),
                       (500, ["unchecked", "The key check returned 500."])):
        with Server(lambda path, body: (code, {"error": "no such key"})) as service:
            box.app("--selftest-cloud-check", service.url, KEY, box.out / "check.txt")
            same((box.out / "check.txt").read_text().splitlines(), want, f"what the app says about a {code}")
            same([(m, p, h["Authorization"], b) for m, p, h, b in service.seen], [("GET", "/models", f"Bearer {KEY}", b"")], "the request")


@case("tools", "lectern-cloud-connects")
def lectern_cloud(box: Box):
    "An account number for Lectern Cloud is looked up before it is saved. With time on it the drafts go there, and the Models page says how much is left."
    number = "1234567890123456"

    def connect(code, answer, typed="1234 5678 9012 3456", folder="cloud"):
        with Server(lambda path, body: (code, answer)) as service:
            box.app("--selftest-lectern-cloud", service.url, typed, box.out / folder, "-lecternCloudShown", "YES")
            asked = {(m, p, h.get("Authorization")) for m, p, h, _ in service.seen}
        return (box.out / folder / "saved.txt").read_text().splitlines(), (box.out / folder / "models.txt").read_text(), asked

    nothing = ["saved: nothing", "key: none", "draft: this Mac", "accurate: this Mac"]
    asks = {("GET", "/account", f"Bearer {number}")}
    for code, typed, says, asked in ((401, number, "There is no account with this number.", asks),
                                     (500, number, "Lectern Cloud can't be reached. Try again in a moment.", asks),
                                     (200, "1234 5678", "An account number has 16 digits.", set())):
        saved, page, seen = connect(code, {"error": {"message": "no"}}, typed, f"refused-{code}")
        same((saved, seen), (nothing, asked), f"what is saved and asked when the server says {code} to {typed}")
        expect(says in page, f"the page after {code}: {page}")
        expect("Buy time" not in page, "a button for a shop there isn't")

    left = {"days_left": 12.4, "hours_of_sound_left": 45.5}
    saved, page, seen = connect(200, left)
    same((saved, seen), (["saved: Lectern Cloud openai lectern-cloud", f"key: {number}", "draft: Lectern Cloud", "accurate: this Mac"], asks), "what is saved, and the request")
    for says in ("12 days left, for 45.5 hours of recordings", "Account number ending in 3456", "Copy number", "No cloud clients yet"):
        expect(says in page, f"no «{says}» in {page}")
    expect(number not in page, "the whole number is on the page")
    expect(number not in (box.work / "cloud-clients.json").read_text(), "the number is in the clients file")


@case("tools", "lectern-cloud-without-time")
def lectern_cloud_ended(box: Box):
    "An account without time is saved, but the drafts stay on this Mac."
    with Server(lambda path, body: (200, {"days_left": 0, "hours_of_sound_left": 0})) as service:
        box.app("--selftest-lectern-cloud", service.url, "1234567890123456", box.out / "cloud", "-lecternCloudShown", "YES")
    same((box.out / "cloud/saved.txt").read_text().splitlines()[2], "draft: this Mac", "who makes the drafts")
    expect("No compute time left" in (box.out / "cloud/models.txt").read_text(), "the page")


@case("tools", "lectern-cloud-hidden")
def lectern_cloud_hidden(box: Box):
    "The card is hidden unless a tester turned it on, or there is an account already."
    def page(folder, *more):
        box.app("--selftest-lectern-cloud", "http://127.0.0.1:1", "1", box.out / folder, *more)   # no number, so nothing is asked or saved
        return (box.out / folder / "models.txt").read_text().splitlines()
    expect("Cloud clients" in page("off") and "Lectern Cloud" not in page("off"), "the page as it ships")
    expect("Lectern Cloud" in page("on", "-lecternCloudShown", "YES"), "the page of a tester")
    with Server(lambda path, body: (200, {"days_left": 3, "hours_of_sound_left": 5})) as service:
        assign(box, "openai", service.url, "lectern-cloud")
        expect("Lectern Cloud" in page("account"), "the page with an account that was added by hand")


@case("tools", "lectern-cloud-languages")
def lectern_cloud_languages(box: Box):
    "A recording in a language Lectern Cloud does not know waits in the Inbox, and is not sent."
    with Server(openai) as service:
        assign(box, "openai", service.url, "lectern-cloud")
        box.write("meetings/Vocab/Calculus.txt", "@match: Calc\n@language: sv\n")
        _, made, files = draft(box)
        same((made, files, service.seen), (None, WAITS, []), "the draft, the files and the requests")
        expect("Campus does not know Swedish" in blocked(box)[0], blocked(box))


# ---------------------------------------------------------------- slides

SPIN = "moment of inertia parallel axis theorem angular velocity shear stress torsion of circular shafts radius of gyration centroid"
ROLL = "conservation of angular momentum gyroscope precession static friction kinetic friction rolling resistance instantaneous contact point"
DECK = [("Rotational kinematics &amp; torsion", SPIN), ("Rolling without slipping, and why the wheel of a bicycle does not skid", ROLL)]
MARKS = ["▸ Slides: week 7.pptx p. 1 · Rotational kinematics & torsion",
         "▸ Slides: week 7.pptx p. 2 · Rolling without slipping, and why the wheel of a bicycle …"]
OUTLINE = [("Course outline", "marking scheme office hours late penalties textbook tutorials midterm final examination weighting policy")]


def pptx(path: Path, slides: list) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as deck:
        for i, texts in enumerate(slides, 1):
            runs = "".join(f"<a:p><a:r><a:t>{t}</a:t></a:r></a:p>" for t in texts)
            deck.writestr(f"ppt/slides/slide{i}.xml", f'<?xml version="1.0"?><p:sld xmlns:a="a" xmlns:p="p">{runs}</p:sld>')
    return path


def with_decks(box: Box, *decks: Path) -> Path:
    """A finished Physics lecture: two minutes on rotation, then two on rolling, with these decks attached."""
    j = box.transcripts / "Physics/2026-10-19 15.28 Physics.json"
    turns = [{"speaker": "Instructor", "start": 0.0, "end": 100.0, "text": f"So {SPIN} today."}, {"speaker": "Instructor", "start": 130.0, "end": 240.0, "text": f"Now {ROLL} again."}]
    box.json(j, {"engine": "cohere", "class": "Physics", "duration": 240, "source": "2026-10-19 15.28 Physics.m4a", "turns": turns})
    j.with_suffix(".md").write_text("# Physics\n\n---\n\n" + "\n\n".join(f"**Instructor** [{at}]: {t['text']}" for at, t in zip(("00:00", "02:10"), turns)) + "\n")
    box.json(j.with_name(f"{j.stem}.slides.json"), {"files": [{"name": d.name, "stored": d.name} for d in decks]})
    for deck in decks:
        if deck.exists():
            put(j.with_name(f"{j.stem}.slides") / deck.name).write_bytes(deck.read_bytes())
    return j


def mark(box: Box, j: Path, **env) -> tuple:
    """--slides on one lecture: the markers in its JSON, and the page's lines."""
    box.pipeline("--slides", j, env=env)
    page = j.with_suffix(".md").read_text().split("---\n\n")[1].split("\n\n")
    return [(s["turn"], s["marker"]) for s in load_json(j).get("slides") or []], [line.strip() for line in page]


def pdftext(box: Box, *pages: str, code: int = 0) -> dict:
    """A pdftext that finds these pages in every PDF and counts its calls."""
    text = json.dumps({"pages": pages})
    exe = script(box, "bin/pdftext", f"#!/bin/sh\necho \"$1\" >> \"$HOME/pdfs\"\nprintf %s '{text}'\nexit {code}\n")
    return {"PDFTEXT_BIN": exe}


@case("tools", "slides-attached")
def slides_attached(box: Box):
    "An attached deck puts its page and title above the turn where the lecture moves to it, once; without the deck the lines go again."
    j = with_decks(box, pptx(box.root / "week 7.pptx", DECK))
    before = j.with_suffix(".md").read_text().split("---\n\n")[1].strip().split("\n\n")
    marks, page = mark(box, j)
    same(marks, [(0, MARKS[0]), (1, MARKS[1])], "the markers")
    same(page, [f"*{MARKS[0]}*", before[0], f"*{MARKS[1]}*", before[1]], "the page")
    same(load_json(j)["deck"], ["week 7.pptx"], "the deck")
    same(mark(box, j), (marks, page), "a second run")
    j.with_name(f"{j.stem}.slides.json").unlink()
    same((mark(box, j), load_json(j).get("deck")), (([], before), None), "without the deck")


@case("tools", "slides-new-version")
def slides_replaced(box: Box):
    "When a deck is replaced by a new version with the same name, the lecture is matched to the new pages."
    j = with_decks(box, pptx(box.root / "week 7.pptx", DECK))
    same([m.split(" · ")[0] for _, m in mark(box, j)[0]], ["▸ Slides: week 7.pptx p. 1", "▸ Slides: week 7.pptx p. 2"], "the first version")
    pptx(j.with_name(f"{j.stem}.slides") / "week 7.pptx", [*OUTLINE, *DECK[::-1]])
    same([m.split(" · ")[0] for _, m in mark(box, j)[0]], ["▸ Slides: week 7.pptx p. 3", "▸ Slides: week 7.pptx p. 2"], "the new version")


@case("tools", "slides-words-of-every-lecture")
def slides_common(box: Box):
    "Words that every lecture of the class uses do not make a page match, only what sets this lecture apart does."
    box.write("meetings/Vocab/Physics.txt", "@folder: ~/School/PHYS110/Lectures\n")
    box.write("home/School/PHYS110/Slides/week 7.pdf", "%PDF")
    j, env = with_decks(box), pdftext(box, SPIN, ROLL)
    same(len(mark(box, j, **env)[0]), 2, "markers while it is the only lecture")
    for day in (5, 7, 12):
        box.json(f"meetings/Transcripts/Physics/2026-10-{day:02} 15.28 Physics.json", {"class": "Physics", "turns": [{"text": f"{SPIN} {ROLL}"}]})
    same(mark(box, j, **env)[0], [], "markers when three other lectures say the same words")


@case("tools", "slides-scores")
def slides_scores(box: Box):
    "How well each page matches is the cosine of its words and the lecture's, whichever files are asked for, and a page without a word in common has none."
    got, want = box.python("""
import math, random, slides
rng = random.Random(5)
words = [a + b for a in ("tor", "ang", "mom", "kin", "vec", "lim") for b in ("que", "ular", "entum", "matics", "rix")]
said = {name: [" ".join(rng.choices(words[k:k + 18], k=40)) for _ in range(6)] for k, name in ((0, "a.pdf"), (6, "b.pdf"), (12, "c.pdf"))}
said["c.pdf"].append("apple banana cherry grape lemon mango olive peach quince raisin")
slides.deck_pages = lambda path: said[path.name]
others = [" ".join(rng.choices(words, k=9)) for _ in range(4)]
pages = slides.Pages(None, others, decks=[(name, Path(name)) for name in said])
texts = [(name, n, text) for name in said for n, text in enumerate(said[name], 1) if len(slides.words(text)) >= 8]
on = lambda w, those: sum(w in slides.words(t) for t in those)
idf = lambda w: math.log(len(texts) / on(w, [t for _, _, t in texts])) + 1
def vector(text, rare=lambda w: 1):
    v = {w: (1 + math.log(slides.words(text).count(w))) * idf(w) * rare(w) for w in slides.words(text) if on(w, [t for _, _, t in texts])}
    size = math.sqrt(sum(x * x for x in v.values())) or 1
    return {w: x / size for w, x in v.items()}
asked, got, want = " ".join(rng.choices(words[:20], k=60)), [], []
for files in (None, {"b.pdf", "c.pdf"}):
    q = vector(asked, lambda w: math.log(5 / (max(on(w, others), 1) + 1)))  # a word of no other lecture counts as the rarest of theirs
    got.append({str(i): round(s, 9) for s, i in pages.ranked(asked, files)})
    want.append({str(i): round(sum(x * vector(t).get(w, 0) for w, x in q.items()), 9) for i, (name, _, t) in enumerate(texts) if not files or name in files})
ranks = [s for s, _ in pages.ranked(asked)]
out([[got, ranks == sorted(ranks, reverse=True), got[0]["18"]], [want, True, 0]])
""")
    same(got, want, "the scores")


@case("tools", "slides-another-topic")
def slides_other(box: Box):
    "A deck that is not about the lecture, or matches only one stretch of it, gives no markers."
    for deck in (OUTLINE, OUTLINE + DECK[:1]):
        same(mark(box, with_decks(box, pptx(box.root / "week 7.pptx", deck)))[0], [], f"markers with {len(deck)} slides")


@case("tools", "slides-name-that-ends-in-a-space")
def slides_space(box: Box):
    "The deck of a recording whose name ends in a space is looked for where the app puts it."
    same(box.python("import slides\nout([slides.sidecar_path(Path(n + '.m4a')).name for n in ('a ', 'b' * 251)])"),
         ["a .slides.json", "b" * 243 + ".slides.json"], "the names")


@case("tools", "slides-one-unreadable")
def slides_unreadable(box: Box):
    "Decks that are missing, empty, no PowerPoint file at all or in another format do not keep a good one from being used."
    bad = [box.write("a.pptx", "not a zip"), box.write("b.pptx", ""), box.root / "gone.pptx", box.write("notes.key", "x"), box.write("c.pdf", "not a PDF")]
    j = with_decks(box, *bad, pptx(box.root / "week 7.pptx", DECK))
    same([m for _, m in mark(box, j, **pdftext(box, code=1))[0]], MARKS, "the markers")


@case("tools", "slides-damaged-deck")
def slides_damaged(box: Box):
    "A deck that is damaged inside, in whatever way, does not keep a good one from being used."
    whole = pptx(box.root / "whole.pptx", [(SPIN * 20,)]).read_bytes()
    entry = whole.index(b"PK\x01\x02")   # where the list of files at the end of the archive begins
    bad = []
    for name, at, data in (("words", 60, b"\xff" * 30), ("checksum", entry + 16, b"\0\0\0\0"), ("packed another way", entry + 10, b"\x63\0"), ("locked", entry + 8, b"\x01\0")):
        deck = box.root / f"{name}.pptx"
        deck.write_bytes(whole[:at] + data + whole[at + len(data):])
        bad.append(deck)
    same([m for _, m in mark(box, with_decks(box, *bad, pptx(box.root / "week 7.pptx", DECK)))[0]], MARKS, "the markers")


@case("tools", "slides-cache-cut-short")
def slides_cache(box: Box):
    "When the stored text of a deck is damaged, it is read from the deck again and stored whole; a good one is used as it is."
    j = with_decks(box, pptx(box.root / "week 7.pptx", DECK))
    mark(box, j)
    folder = box.caches / "meeting-transcriber-slides"
    [cache] = folder.iterdir()
    whole = cache.read_text()
    for damaged in (whole[:50], "", "null", "{}", "[1, 2]", "[]"):
        cache.write_text(damaged)
        same([m for _, m in mark(box, j)[0]], MARKS, f"the markers after {damaged!r}")
        same({p.name: p.read_text() for p in folder.iterdir()}, {cache.name: whole}, f"what is stored after {damaged!r}")
    cache.write_text(whole.replace("Rolling without", "Stored without"))
    expect("Stored without" in mark(box, j)[0][1][1], "a good cache was not used")


@case("tools", "slides-cache-refused")
def slides_no_cache(box: Box):
    "When the text of a deck cannot be stored, the lecture gets its markers all the same, and nothing half is left."
    j, folder = with_decks(box, pptx(box.root / "week 7.pptx", DECK)), box.caches / "meeting-transcriber-slides"
    folder.mkdir(parents=True)
    folder.chmod(0o500)
    try:
        same([m for _, m in mark(box, j)[0]], MARKS, "the markers")
        same(list(folder.iterdir()), [], "what is stored")
    finally:
        folder.chmod(0o700)


@case("tools", "slides-pdf-failed-once")
def slides_pdf_once(box: Box):
    "A PDF that could not be read is tried again the next time, also where an earlier version stored it as empty; one that was read is not."
    j = with_decks(box, box.write("week 7.pdf", "%PDF"))
    works, folder = pdftext(box, SPIN, ROLL), box.caches / "meeting-transcriber-slides"
    for earlier in (False, True):
        same(mark(box, j, **pdftext(box, code=1))[0], [], "markers while pdftext fails")
        same(box.files(folder) if folder.exists() else [], [], "what is stored of it")
        if earlier:
            box.python("import slides\nslides.CACHE.mkdir(parents=True, exist_ok=True)\n(slides.CACHE / f'{slides._cache_key(Path(sys.argv[1]))}.json').write_text('[]')\nout(1)",
                       j.with_name(f"{j.stem}.slides") / "week 7.pdf")
        pdftext(box, SPIN, ROLL)
        for _ in range(2):
            same(len(mark(box, j, **works)[0]), 2, "markers once it works")
        for f in folder.iterdir():
            f.unlink()
    same(len((box.home / "pdfs").read_text().splitlines()), 4, "times pdftext ran")


@case("tools", "slides-real-pdf")
def slides_real_pdf(box: Box):
    "A PDF is read by the app itself, without Homebrew; a locked, damaged or empty one beside it is left out and not stored, and one without words gives no markers."
    make_pdf = runpy.run_path(str(REPO / "app/testdata/canvas/serve.py"))["make_pdf"]
    good = box.root / "week 7.pdf"
    good.write_bytes(make_pdf([["Rotational kinematics", SPIN], [], ["Rolling without slipping", ROLL]]))
    blank, cut = box.root / "a scan.pdf", box.root / "cut.pdf"
    blank.write_bytes(make_pdf([[], []]))
    cut.write_bytes(good.read_bytes()[:300])
    env = {"PATH": "/usr/bin:/bin"}
    bad = [REPO / "app/testdata/slides/locked.pdf", cut, box.write("empty.pdf", ""), blank]
    want = ["▸ Slides: week 7.pdf p. 1 · Rotational kinematics", "▸ Slides: week 7.pdf p. 3 · Rolling without slipping"]
    same([m for _, m in mark(box, with_decks(box, *bad, good), **env)[0]], want, "the markers")
    stored = sorted(json.loads(p.read_text()) for p in (box.caches / "meeting-transcriber-slides").iterdir())
    same([len(pages) for pages in stored], [2, 3], "pages stored, of the scan and of the good one")
    same(mark(box, with_decks(box, *bad), **env)[0], [], "markers without the good one")


@case("tools", "slides-course-folder")
def slides_course(box: Box):
    "Without a deck of its own a lecture is matched to the class's PDFs, not its outline or schedule, or else to those saved from Canvas; each is read once."
    box.write("meetings/Vocab/Physics.txt", "@folder: ~/School/PHYS110/Lectures\n")
    j, env = with_decks(box), pdftext(box, SPIN, ROLL)
    box.write("meetings/Canvas/Physics/Slides/canvas week.pdf", "%PDF")
    for f in ("Slides/syllabus.pdf", "Slides/notes.txt", "Lectures/class16.pdf"):
        box.write(f"home/School/PHYS110/{f}", "%PDF")
    same([m.split(" · ")[0] for _, m in mark(box, j, **env)[0]], ["▸ Slides: canvas week.pdf p. 1", "▸ Slides: canvas week.pdf p. 2"], "with nothing but an outline in the course folder")
    box.write("home/School/PHYS110/Slides/Unit 2/class17.pdf", "%PDF")
    for _ in range(2):
        same([m.split(" · ")[0] for _, m in mark(box, j, **env)[0]], ["▸ Slides: class17.pdf p. 1", "▸ Slides: class17.pdf p. 2"], "with a deck in the course folder")
    same(load_json(j).get("deck"), None, "the lecture's own deck")
    same([Path(p).name for p in (box.home / "pdfs").read_text().splitlines()], ["canvas week.pdf", "class17.pdf"], "the PDFs read")


@case("tools", "slides-long-deck")
def slides_long(box: Box):
    "In a deck of 200 slides the page numbers are right, also past slide 9 and across an empty slide."
    fill = [(f"Filler number{i}", f"topic{i} alpha beta gamma delta epsilon zeta eta theta") for i in range(195)]
    j = with_decks(box, pptx(box.root / "week 7.pptx", [*fill[:10], DECK[0], *fill[10:], ("",), *fill[:2], DECK[1]]))
    same([m.split(" · ")[0] for _, m in mark(box, j)[0]], ["▸ Slides: week 7.pptx p. 11", "▸ Slides: week 7.pptx p. 200"], "the markers")


# ---------------------------------------------------------------- exports from other apps


def export(box: Box, files: dict, name: str = "export") -> Path:
    """An export folder: sound for None, text or bytes for the rest."""
    folder = box.root / name
    for file, content in files.items():
        path = folder / file
        path.parent.mkdir(parents=True, exist_ok=True)
        if content is None:
            tone(path, 3)
        else:
            path.write_bytes(content if isinstance(content, bytes) else content.encode())
    return folder


OTTER = "Calc\nFri, Sep 25, 2026 2:10PM • 50:12\n\nSUMMARY KEYWORDS\nchain rule, limit\n\nSPEAKERS\nSpeaker 1\n\nSpeaker 1  00:01\nThe chain rule.\n"
SRT = "1\n00:00:03,000 --> 00:00:06,000\nWelcome to calculus.\n\n2\n01:00:03,000 --> 01:00:06,000\n<i>Limits</i> next.\n"


for name, files, want in (
        ("otter", {"Calc_otter_ai.mp3": None, "Calc_transcript.txt": OTTER, "Calc_summary.txt": "Limits.", "Calc_otter_ai (1).mp3": None,
                   "Calc_transcript (1).txt": OTTER.replace("Sep 25", "Sep 28"), "Untitled.txt": "loose"},
         ("otter", [("Calc", "2026-09-25", "Calc_otter_ai.mp3", "Calc_transcript.txt", "Calc_summary.txt"),
                    ("Calc (1)", "2026-09-28", "Calc_otter_ai (1).mp3", "Calc_transcript (1).txt", None)], ["Untitled.txt"])),
        ("zoom", {"Calculus week 3/audio_only.m4a": None, "Calculus week 3/meeting_saved_closed_caption.txt": "14:00:01 Welcome",
                  "Calculus week 3/video1.mp4": b"x", "GMT20261002-140000_Recording.m4a": None, "GMT20261002-140000_Recording.transcript.vtt": "WEBVTT\n"},
         ("zoom", [("Calculus week 3", None, "audio_only.m4a", "meeting_saved_closed_caption.txt", None),
                   ("export", "2026-10-02", "GMT20261002-140000_Recording.m4a", "GMT20261002-140000_Recording.transcript.vtt", None)], [])),
        ("meet", {"Physics Transcript.sbv": "0:00:01.000,0:00:03.000\nHello\n", "Physics Recording.mp4": b"x", "Chat.txt": "hi", "photo.png": b"x"},
         ("meet", [("Physics", None, "Physics Recording.mp4", "Physics Transcript.sbv", None)], ["Chat.txt", "photo.png"])),
        ("sound-only", {"Week 1/a.m4a": None, "Week 1/b.m4a": None, ".hidden.m4a": b"x", "Thumbs.db": b"x"},
         ("auto", [("a", None, "a.m4a", None, None), ("b", None, "b.m4a", None, None)], [])),
        ("nothing", {}, ("auto", [], [])),
        ("only-two", {"Lecture 5.wav": None, "what was said.txt": "September 25, 2026\nHello"},
         ("auto", [("Lecture 5", "2026-09-25", "Lecture 5.wav", "what was said.txt", None)], [])),
        ("notes", {"Praxis.wav": None, "Praxis notes.txt": "Bring the model.", "Praxis.txt": "Welcome to Praxis, everyone."},
         ("auto", [("Praxis", None, "Praxis.wav", "Praxis.txt", "Praxis notes.txt")], []))):
    @case("tools", f"import-pairs-{name}", args=(files, want))
    def import_pairs(box: Box, files, want):
        "The preview pairs each recording with its own transcript and summary, dates it, names the app it came from, and lists what fits nowhere."
        folder = export(box, files)
        folder.mkdir(exist_ok=True)
        plan = json.loads(box.pipeline("--preview-import", folder).stdout)
        base = lambda p: p and Path(p).name   # noqa: E731
        same((plan["source"], [(x["title"], x["date"], base(x["audio"]), base(x["transcript"]), base(x["summary"])) for x in plan["lectures"]],
              sorted(u["name"] for u in plan["unmatched"])), want, "source, lectures and the rest")
        same(box.files(box.meetings), [], "files made by a preview")


def import_now(box: Box, *paths: Path, pairings: dict | None = None, **env) -> dict:
    """Import into the Inbox, and what the app reads from it."""
    extra = ["--pairings", box.json("pairings.json", pairings)] if pairings else []
    said = box.pipeline("--import-inbox", *extra, *paths, env={**SETTINGS, **env}).stdout
    return json.loads(said[said.index("{\n"):])


@case("tools", "import-copies")
def import_copies(box: Box):
    "Import copies what the preview showed, leaves the export as it was, and a second import puts new copies beside the first."
    folder = export(box, {"Calc_otter_ai.mp3": None, "Calc_transcript.txt": OTTER, "Calc_summary.txt": "Limits.", "Lab.m4a": None, "photo.png": b"x"})
    before = {f: (folder / f).read_bytes() for f in box.files(folder)}
    for n in ("", " (2)"):
        report = import_now(box, folder)
        same([(x["title"], Path(x["audio"]).name, x["transcript"] and Path(x["transcript"]).name) for x in report["landed"]],
             [("Lab", f"Lab{n}.m4a", None), ("Calc", f"Calc_otter_ai{n}.mp3", f"Calc_transcript{n}.txt")], "what landed")
        same(report["skipped"], [{"title": "photo.png", "why": "unmatched other"}], "what did not")
    same({f: (folder / f).read_bytes() for f in box.files(folder)}, before, "the export")
    names = ["Calc_otter_ai.mp3", "Calc_otter_ai.mp3.ready", "Calc_transcript.txt", "Calc_summary.txt", "Lab.m4a", "Lab.m4a.ready"]
    same(box.files(box.inbox), sorted(names + [re.sub(r"(\.(mp3|m4a|txt))", r" (2)\1", f, count=1) for f in names]), "the Inbox")
    same((box.inbox / "Calc_otter_ai (2).mp3").read_bytes(), before["Calc_otter_ai.mp3"], "the second copy")


@case("tools", "import-choices")
def import_choices(box: Box):
    "What was unticked or changed in the preview of a zip is what gets imported."
    with zipfile.ZipFile(box.root / "export.zip", "w") as z:
        for path in export(box, {"Calc_otter_ai.mp3": None, "Calc_transcript.txt": OTTER, "Lab.m4a": None, "Praxis.m4a": None, "Praxis.srt": SRT}).iterdir():
            z.write(path, path.name)
    plan = json.loads(box.pipeline("--preview-import", box.root / "export.zip").stdout)
    ids = {x["title"]: x["id"] for x in plan["lectures"]}
    report = import_now(box, box.root / "export.zip", pairings={"skip": [ids["Lab"]], "lectures": [{"id": ids["Praxis"], "transcript": None}]})
    same(box.files(box.inbox), ["Calc_otter_ai.mp3", "Calc_otter_ai.mp3.ready", "Calc_transcript.txt", "Praxis.m4a", "Praxis.m4a.ready"], "the Inbox")
    same(report["skipped"], [{"title": "Lab", "why": "skipped"}], "what was skipped")


@case("tools", "import-hostile-zip")
def import_zip(box: Box):
    "A zip cannot write outside its own folder; what macOS adds to it is left out, a broken one is refused, and nothing stays in the temporary folder."
    box.draft_model = False   # nothing is transcribed here
    (box.root / "tmp/deep").mkdir(parents=True)
    sound = tone(box.root / "a.m4a", 3).read_bytes()
    with zipfile.ZipFile(box.root / "export.zip", "w") as z:
        for name in ("Week 1/Calculus.m4a", "../evil.m4a", "../../evil.m4a", str(box.root / "evil.m4a"), "__MACOSX/Week 1/._Calculus.m4a", "Week 1/.hidden.m4a"):
            z.writestr(name, sound)
    before = box.files()
    report = import_now(box, box.root / "export.zip", TMPDIR=box.root / "tmp/deep")
    same([Path(x["audio"]).name for x in report["landed"]], ["Calculus.m4a"], "what landed")
    same(sorted({*box.files()} - {*before, "commands.log"}), ["meetings/Inbox/Calculus.m4a", "meetings/Inbox/Calculus.m4a.ready"], "new files")
    same(list((box.root / "tmp/deep").iterdir()), [], "the temporary folder")
    report = import_now(box, box.write("broken.zip", "not a zip"), box.root / "gone")
    same((report["landed"], box.files(box.inbox)), ([], ["Calculus.m4a", "Calculus.m4a.ready"]), "a broken zip")


def zoom(box: Box) -> Path:
    """Two Zoom meetings: each in a folder of its own, all with the same file names."""
    return export(box, {"2026-09-25 14.00 Calculus/audio_only.m4a": None, "2026-09-25 14.00 Calculus/meeting_saved_closed_caption.txt": "Jane Doe: Welcome to calculus.",
                        "2026-10-02 14.00 Physics/audio_only.m4a": tone(box.root / "p.m4a", 5).read_bytes(),
                        "2026-10-02 14.00 Physics/meeting_saved_closed_caption.txt": "Jane Doe: Welcome to physics."}, "zoom")


@case("tools", "import-zoom-zip")
def zoom_zip(box: Box):
    "Every meeting in a zip arrives with its own sound, also when their files have the same names."
    folder = zoom(box)
    with zipfile.ZipFile(box.root / "zoom.zip", "w") as z:
        for name in box.files(folder):
            z.write(folder / name, name)
    import_now(box, box.root / "zoom.zip")
    same(sorted(p.stat().st_size for p in box.inbox.glob("*.m4a")), sorted(p.stat().st_size for p in folder.rglob("*.m4a")), "sizes of the recordings in the Inbox")


@case("tools", "import-zoom-folder")
def zoom_folder(box: Box):
    "An imported Zoom meeting becomes a lecture with the date and class its folder names, and its captions go with it."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.write("meetings/Vocab/Calculus.txt", CALCULUS)
    import_now(box, zoom(box) / "2026-09-25 14.00 Calculus")
    box.pipeline(env=SETTINGS)
    same(box.files(box.inbox), [], "what is left in the Inbox")
    same([p.name[:10] for p in (box.transcripts / "Calculus").glob("*.md")], ["2026-09-25"], "the lecture")


def text_import(box: Box, files: dict) -> dict:
    """Import transcripts without sound: what each lecture says, by whom."""
    box.pipeline("--import-inbox", export(box, files), env=SETTINGS)
    return {p.stem: [(t["speaker"], t["text"]) for t in load_json(p)["turns"]] for p in box.transcripts.glob("*.json") if p.name != "index.json"}


@case("tools", "import-text")
def import_text(box: Box):
    "A transcript without sound becomes a lecture with its words and speakers, whatever format it came in, and the original is kept beside it."
    word, said = {}, box.write("word.txt", "Ana: Friction opposes motion.\nBen: Always?")
    for kind in ("docx", "doc", "rtf"):
        subprocess.run(["/usr/bin/textutil", "-convert", kind, "-output", box.root / f"word.{kind}", said], check=True)
        word[f"{kind.title()}_transcript.{kind}"] = (box.root / f"word.{kind}").read_bytes()
    fireflies = {"title": "x", "sentences": [{"speaker_name": "Ana", "text": "Energy is conserved."}, {"speaker_name": "Ben", "text": "Why?"}]}
    files = {**word, "Json_transcript.json": json.dumps(fireflies), "Srt.srt": SRT,
             "Plain_transcript.txt": "Ana: Today: limits.\nand continuity.\n\nNo name here.\n",
             "Vtt.vtt": "WEBVTT\nNOTE made by a tool\n\n00:03.000 --> 00:06.000\n<b>Vectors</b> add.\n", "Sbv.sbv": "0:00:01.000,0:00:03.000\nForces balance.\n"}
    same(text_import(box, files), {
        **{kind: [("Ana", "Friction opposes motion."), ("Ben", "Always?")] for kind in ("Docx", "Doc", "Rtf")}, "Json": [("Ana", "Energy is conserved."), ("Ben", "Why?")],
        "Srt": [("Speaker 1", "Welcome to calculus."), ("Speaker 1", "Limits next.")], "Plain": [("Ana", "Today: limits. and continuity."), ("Ana", "No name here.")],
        "Vtt": [("Speaker 1", "Vectors add.")], "Sbv": [("Speaker 1", "Forces balance.")]}, "the lectures")
    same(box.files(box.inbox), [], "the Inbox")
    same(sorted(p.name for p in (box.meetings / "Processed").iterdir()), sorted(files), "the originals")
    same((box.transcripts / "Srt.import.txt").read_text(), "Welcome to calculus.\nLimits next.", "the imported words beside the transcript")


CUES = "WEBVTT\n\n{}\n00:00:03.000 --> 00:00:06.000\n{}\n\n{}\n01:00:03.000 --> 01:00:06.000\n{}\n"
for name, file, content, want in (
        ("teams", "Talk.vtt", CUES.format("6f1a2b3c-1111/12-0", "<v Jane Doe>Welcome, everyone.</v>", "6f1a2b3c-1111/13-0", "<v Jane Doe>Today: torque.</v>"),
         "Welcome, everyone. Today: torque."),
        ("cue-numbers", "Talk.vtt", CUES.format(1, "Welcome, everyone.", 2, "Now torque."), "Welcome, everyone. Now torque."),
        ("byte-order-mark", "Talk.srt", "\ufeff" + SRT, "Welcome to calculus. Limits next."),
        ("a-number-said", "Talk.srt", SRT.replace("<i>Limits</i> next.", "42"), "Welcome to calculus. 42"),
        ("otter-times", "Talk_transcript.txt", "Speaker 1  0:01\nOkay, welcome.\n\nSpeaker 2  0:12\nAt 10:30 we meet.\n", "Okay, welcome. At 10:30 we meet."),
        ("utf-16", "Talk_transcript.txt", "Limits and continuity".encode("utf-16"), "Limits and continuity"),
        ("windows-accents", "Talk_transcript.txt", "Théorème de Bayes".encode("cp1252"), "Théorème de Bayes")):
    @case("tools", f"import-text-{name}", args=(file, content, want))
    def import_text_odd(box: Box, file, content, want):
        "Only what was said becomes the lecture's text, letter by letter."
        same(" ".join(t for _, t in text_import(box, {file: content})["Talk"]), want, "the text")


@case("tools", "import-text-times")
def import_times(box: Box):
    "Subtitles bring their times along: the lecture is as long as they say, and each line is where it was said."
    text_import(box, {"Talk.srt": SRT})
    got = load_json(box.transcripts / "Talk.json")
    same((got["duration"], [t["start"] for t in got["turns"]]), (3606, [3, 3603]), "length and starts")


@case("tools", "import-report")
def import_report(box: Box):
    "What --import-inbox prints is the report the app reads, and nothing else."
    said = box.pipeline("--import-inbox", export(box, {"Talk.srt": SRT}), env=SETTINGS).stdout
    expect(said.startswith("{"), said)


@case("tools", "import-title-endings")
def import_titles(box: Box):
    "Only a separate word at the end of a file name is taken off as the app's own."
    plan = json.loads(box.pipeline("--preview-import", export(box, {"Keynotes.m4a": b"x", "Dr Trev.m4a": b"x", "Limits_audio_only.m4a": b"x"})).stdout)
    same([x["title"] for x in plan["lectures"]], ["Dr Trev", "Keynotes", "Limits"], "the titles")


# ---------------------------------------------------------------- spoken maths

FORMULAS = {
    "so f of x equals x squared plus one, and then we differentiate": "so $f(x) = x^2 + 1$, and then we differentiate",
    "x cubed plus 2x squared minus 5x plus 1": "$x^3 + 2x^2 - 5x + 1$", "x to the fourth": "$x^4$", "i to the power of two": "$i^2$",
    "e to the x": "$e^x$", "e to the negative x": "$e^{-x}$", "two to the ten": "$2^{10}$", "two x squared": "$2x^2$",
    "y equals m x plus b": "$y = m x + b$", "a times b equals b times a": r"$a \cdot b = b \cdot a$", "five minus three is equal to two": "$5 - 3 = 2$",
    "s of t equals 5t squared": "$s(t) = 5t^2$", "x of t equals three t squared plus two": "$x(t) = 3t^2 + 2$", "f of g of x": "$f(g(x))$", "f at zero": "$f(0)$",
    "f of x minus g of x": "$f(x) - g(x)$", "f of a plus h minus f of a over h": r"$\frac{f(a + h) - f(a)}{h}$",
    "one over x squared": r"$\frac{1}{x^2}$", "x plus y over z": r"$\frac{x + y}{z}$", "x over y plus z": r"$\frac{x}{y} + z$", "x squared over two": r"$\frac{x^2}{2}$",
    "delta x over delta t": r"$\frac{\Delta x}{\Delta t}$", "lambda equals h over p": r"$\lambda = \frac{h}{p}$", "b squared minus four a c": "$b^2 - 4a c$",
    "so dy by dx equals 2x.": r"so $\frac{dy}{dx} = 2x$.", "d by dt of x": r"$\frac{d}{dt}(x)$", "the derivative of x squared is 2x": "the derivative of $x^2$ is $2x$",
    "the limit as n goes to infinity": r"$\lim_{n \to \infty}$", "the limit as x goes to zero of sine x over x": r"$\lim_{x \to 0}$ of $\frac{\sin(x)}{x}$",
    "at t equals zero": "at $t = 0$", "x equals 3.": "$x = 3$.", "is x squared, right?": "is $x^2$, right?",
    "x is greater than or equal to zero": r"$x \geq 0$", "x less than 5": "$x < 5$", "absolute value of x": "$|x|$",
    "square root of two": r"$\sqrt{2}$", "cube root of eight": r"$\sqrt[3]{8}$", "log of x": r"$\log(x)$", "n log n": r"$n \log(n)$", "tangent of theta": r"$\tan(\theta)$"}
PRETTY = {   # how the app draws some of them
    "x cubed plus 2x squared minus 5x plus 1": "x³ + 2x² - 5x + 1", "e to the negative x": "e^(-x)", "two to the ten": "2¹⁰", "one over x squared": "1/x²",
    "f of a plus h minus f of a over h": "(f(a + h) - f(a))/h", "delta x over delta t": "Δx/Δt", "lambda equals h over p": "λ = h/p",
    "the limit as x goes to zero of sine x over x": "lim_(x→0) of sin(x)/x", "x is greater than or equal to zero": "x ≥ 0", "cube root of eight": "³√8",
    "F equals m a": "F = m a", "the sum from i equals one to n of i squared": "∑_(i=1)ⁿ i²", "x equals 2 plus or minus the square root of 5": "x = 2 ± √5",
    "minus b plus or minus the square root of b squared minus four a c over two a": "(-b ± √(b² - 4a c))/(2a)", "A equals pi r squared": "A = πr²"}
PLAIN = """testing one two three|index zero one two|the exam is in room 101 at 2|chapter 3 section 4|Room 3 at 10|on page 45|in 2026|we get two
there are two or three ways to do this|I plan to go to the store|let's go over the plan|a three by four matrix|I did this four times|ten times|twenty five percent
she got an A minus on the test|see you at 3|the class is at 2 to 3|between 2 and 3|from 2 to 3|over the weekend|chapter four over the break|he scored nine out of ten
exercise 4 is due on Friday|a second derivative|type I error|i is the index|sign in at the door|wait a sec|one of the students|one to one|X-ray|the x-axis|less than ten people
that equals zero|is equal to the sum|two thirds|row two column three|a T-cell|the square root of the problem|the tangent line|sum over the class|half of the class|plus I think that's fine
minus the obvious|at least five of them|I have two exams|the power of the press|the function of the heart|a limited amount of time|she signs for the parcel|he goes to infinity and beyond
I have a question|on the one hand, a point|as easy as one two three|that is a big plus""".replace("\n", "|").split("|")


def spoken(box: Box, phrases: list) -> list:
    """What math_latex.py makes of a transcript with these phrases: its turns."""
    path = box.json("lecture.json", {"turns": [{"speaker": "Instructor", "start": i, "end": i + 1, "text": p} for i, p in enumerate(phrases)]})
    tool(box, "math_latex.py", path)
    return load_json(path)["turns"]


@case("tools", "maths-formulas")
def formulas(box: Box):
    "Formulas read aloud in a lecture are written as formulas; the spoken words stay, and each formula names the words it stands for."
    turns = spoken(box, list(FORMULAS))
    same({t["text"]: t.get("math") for t in turns}, FORMULAS, "the formulas")
    for t in turns:
        words = t["text"].split()
        for span in reversed(t["math_spans"]):
            tail = re.search(r"[.,?]*$", words[span["to"] - 1])[0]
            words[span["from"]:span["to"]] = [f"${span['latex']}${tail}"]
        same(" ".join(words), t["math"], f"the formulas put in place of their words in {t['text']!r}")


@case("tools", "maths-plain-speech")
def plain_speech(box: Box):
    "Ordinary sentences with numbers, letters and words like times, over and plus stay as they were said."
    same([t["math"] for t in spoken(box, PLAIN) if "math" in t], [], "sentences changed")


SAID = {   # what is written where the words can be taken for other maths than was meant. None: the words stay.
    "numbers": {
        "we have 1 2 3": None, "on October 22 2026": None, "chapters 3 4 and 5": None, "call 416 555 1234": None, "we have 1 2 3 plus 4": None,
        "twenty five squared": None, "room 12 3 plus 4": None, "chapter 4 over the break": None, "we ran three times. Two of us won": None,
        "it takes two hundred over five": None, "x equals two thirds": "$x$ equals two thirds", "x plus two hundred": "$x$ plus two hundred",
        "x equals 2 point 5": "$x$ equals 2 point 5", "x equals 3 4 5": "$x$ equals 3 4 5", "10x squared": "$10x^2$", "2.5 x": "$2.5x$",
        "x to the one half": r"$x^{\frac{1}{2}}$", "3 times 10 to the negative 5": r"$3 \cdot 10^{-5}$"},
    "capitals": {
        "F equals m a": "$F = m a$", "E equals m c squared": "$E = m c^2$", "Plan A and plan B": None, "vitamin C is important": None,
        "V equals I R": "$V = I R$", "I equals V over R": r"$I = \frac{V}{R}$", "F of X equals 3": "$F(X) = 3$", "P of A": "$P(A)$", "Delta T equals 5": r"$\Delta T = 5$",
        "X squared plus Y squared": "$X^2 + Y^2$", "F equals G m M over r squared": r"$F = \frac{G m M}{r^2}$", "the limit as N goes to infinity": r"$\lim_{N \to \infty}$",
        "3X squared": "$3X^2$", "2F of x": "$2F(x)$", "vitamin c": None, "section B at 3": None, "the T cell": None, "3D printing on a 5G network": None, "a B plus student": None,
        "she got an A minus 2 points off": None, "the U S economy": None, "my 401K": None},
    "everyday-words": {
        "three times a week": None, "log in to Quercus": None, "U of T students": None, "delta airlines": None, "C plus plus": None,
        "five times a year on average": None, "four times a really good one": None, "three times I went": None, "my wife and I plus two kids": None, "u of t": None, "U of A": None,
        "U of T plus Waterloo": None, "log three hours": None, "log a ticket": None, "the beta version": None, "omega three fatty acids": None, "a limit 5 to 10 people": None,
        "two to the ten people who came": None, "from 3 to the second floor": None, "3 over 2 weeks": None, "a sample with n of 10": None, "quantity five": None,
        "no one is less than 18": None, "five less than ten": None, "a 10 k run": None, "c plus plus": None, "building b at 3": None,
        "b times a": r"$b \cdot a$", "b times a and then c": r"$b \cdot a$ and then $c$", "u of t equals 3t": "$u(t) = 3t$", "log x": r"$\log(x)$", "delta x": r"$\Delta x$",
        "the angle theta": r"the angle $\theta$", "one is less than five": "$1 < 5$"},
    "sums-and-roots": {
        "x one plus x two": None, "the sum from i equals one to n of i squared": r"$\sum_{i = 1}^{n} i^2$",
        "minus b plus or minus the square root of b squared minus four a c over two a": r"$\frac{-b \pm \sqrt{b^2 - 4a c}}{2a}$",
        "x equals negative b plus or minus the square root of b squared minus 4 a c all over 2 a": r"$x = \frac{-b \pm \sqrt{b^2 - 4a c}}{2a}$",
        "x equals 2 plus or minus the square root of 5": r"$x = 2 \pm \sqrt{5}$", "10 plus or minus 2": r"$10 \pm 2$", "plus or minus 5 percent": None, "f of x plus or minus h": None,
        "x equals 3 plus or minus the square root of 2 plus 1": None, "x equals 2 plus or minus the square root of 5 over 3": None, "5 plus or minus 1 over 2": None,
        "the sum from k equals 0 to infinity of x to the k": r"$\sum_{k = 0}^{\infty} x^k$", "s equals the sum from i equals one to n minus one of i": r"$s = \sum_{i = 1}^{n - 1} i$",
        "the sum as i goes from one to n of i cubed": r"$\sum_{i = 1}^{n} i^3$", "the sum from i equals one to n of i plus one": None, "the sum from i equals one to n of a sub i": None,
        "the product from i equals one to n of i": None, "the sum from monday to friday": None, "the sum of x plus y": "the sum of $x + y$",
        "the integral from a to b of f of x": "the integral from a to b of $f(x)$", "the derivative with respect to x of x squared": "the derivative with respect to x of $x^2$",
        "x one over y plus z": None, "x sub one plus x sub two": None, "x sub n plus one": None, "delta x one": None, "m one v one plus m two v two": None, "I one plus I two": None,
        "f prime of x squared": None, "a d minus b c": "a d minus $b c$", "x one plus y squared": "x one plus $y^2$",
        "the square root of x plus one": None, "the square root of k over m": None, "the square root of x plus the square root of y": r"$\sqrt{x} + \sqrt{y}$",
        "one over the square root of two pi": None, "the square root of three over two": r"$\frac{\sqrt{3}}{2}$", "x plus one all over two": r"$\frac{x + 1}{2}$",
        "x to the n minus one": None, "e to the x plus c": "$e^x + c$", "e to the i pi": r"$e^{i \pi}$", "e to the x squared": None,
        "sine of omega t": r"$\sin(\omega t)$", "sine of 2 x": r"$\sin(2x)$", "A equals pi r squared": r"$A = \pi r^2$", "f of x y": None,
        "the derivative of x squared equals 2x": "the derivative of $x^2$ equals $2x$"},
    "ranges-and-counts": {
        "The break runs from March 3 to the ninth.": None, "From verse 3 to the seventh verse.": None, "due October 3 to the seventh": None, "Add 5 to the 10 you have.": None,
        "We led 5 to the ninth inning.": None, "Add y to the x axis.": "Add $y$ to the $x$ axis.", "Connect x to the third pin.": "Connect $x$ to the third pin.",
        "Electrons drop from the n equals 3 to the n equals 2 level.": "Electrons drop from the $n = 3$ to the $n = 2$ level.",
        "Log three sessions with a tutor.": None, "The captain's log of 1805.": None, "The sin of one man.": None, "With a p of 0.03 we reject.": None,
        "Recitation h at 2 and recitation g at 3.": None, "It happened three times one winter.": None, "They won 4 over 3 seasons.": None, "I prefer x over y.": None,
        "One sigma and two pi bonds in a triple bond.": None, "4 n plus 2 pi electrons": None, "A squared off fight.": None, "one over n factorial": None,
        "the x to the fourth term": "the $x^4$ term", "x to the fourth times x to the third": r"$x^4 \cdot x^3$", "x to the n plus y to the n equals z to the n": "$x^n + y^n = z^n$",
        "6 times 10 to the 23 molecules": r"$6 \cdot 10^{23}$ molecules", "3 times 4 is 12": r"$3 \cdot 4$ is 12", "x over y": r"$\frac{x}{y}$", "two pi radians": r"$2\pi$ radians",
        "log of 8 is": r"$\log(8)$ is", "p of 3 equals 1": "$p(3) = 1$"},
    "where-it-ends": {
        "x plus h all squared minus x squared all over h": r"$\frac{(x + h)^2 - x^2}{h}$", "x minus 1 all over x plus 1": None, "f of b minus f of a all over b minus a": None,
        "f of b minus f of a over b minus a": None, "4 over 3 pi r cubed": None, "V equals 1 over 3 pi r squared h": None, "1 over 2 pi r": None, "1 over 2x": r"$\frac{1}{2x}$",
        "f of b, minus f of a": "$f(b)$, minus $f(a)$", "x squared, minus 4, equals 0": "$x^2$, minus 4, equals 0", "so x, minus 4 x equals 3": "so $x$, minus 4 x equals 3",
        "Now f of x plus h, minus f of x, all over h.": "Now $f(x + h)$, minus $f(x)$, all over $h$.",
        "P of B given A times P of A over P of B": None, "P of A given B equals P of A and B over P of B": None, "P of A or B equals P of A plus P of B": None, "P of A and P of B": "$P(A)$ and $P(B)$",
        "y equals A sine of k x minus omega t": r"$y = A \sin(k x - \omega t)$", "sine of a x plus b y": r"$\sin(a x + b y)$", "sine of x plus y over 2": None, "cosine of pi over 2 n": None,
        "the quantity x plus h squared minus x squared over h": None, "the quantity x plus y squared": None, "P times the quantity 1 plus r to the t": None, "the quantity x plus 1": "the $(x + 1)$",
        "log base 2 of 8 equals 3": None, "the rank of A equals 2": None, "the determinant of A minus lambda I equals 0": r"the determinant of $A - \lambda I$ equals 0",
        "F of x plus C": None, "the absolute value of f of x minus L is less than epsilon": None, "f of x plus 2 g of x": "$f(x) + 2g(x)$", "f of x plus h": "$f(x + h)$",
        "x to the a times x to the b equals x to the a plus b": None, "e to the minus E over k T": None, "e to the minus t over tau": r"$e^{-\frac{t}{\tau}}$",
        "the sum from n equals 0 to infinity of x to the n over n factorial": None, "e to the i pi over 2": None,
        "B equals mu 0 I over 2 pi r": None, "E equals q over 4 pi epsilon 0 r squared": None, "E equals q over 4 pi epsilon naught r squared": None, "omega 0 squared": None,
        "sine theta one over sine theta two": None, "root 2 over 2": None, "x equals minus b plus or minus root b squared minus 4 a c over 2 a": None, "the root x equals 3": "the root $x = 3$"}}
for name, phrases in SAID.items():
    @case("tools", f"maths-{name}", args=(phrases,))
    def maths_wrong(box: Box, phrases):
        "What is shown as a formula is what was said; where that is not certain the words stay."
        same({t["text"]: t.get("math") for t in spoken(box, list(phrases))}, phrases, "the formulas")


def shown(box: Box, phrases: list) -> list:
    """What the app's transcript page shows for each phrase, before and after the maths step."""
    turns = spoken(box, phrases)
    lines = []
    for data in ({"turns": [{k: v for k, v in t.items() if not k.startswith("math")} for t in turns]}, load_json(box.root / "lecture.json")):
        box.app("--selftest-transcript", box.json("shown.json", data), box.out / "page.txt")
        [page] = [line.removeprefix("preview\t") for line in (box.out / "page.txt").read_text().splitlines() if line.startswith("preview\t")]
        lines.append([turn.split("\t", 1)[1] for turn in page.split(" | ") if "\t" in turn])   # a time, then what was said. The speaker has a line of their own.
        same(len(lines[-1]), len(phrases), "turns on the page")
    return list(zip(phrases, *lines))


@case("tools", "word-being-said")
def word_being_said(box: Box):
    "The word marked while a lecture plays has its own time, also where the text and the list of words differ."
    said = [{"text": w, "start": a, "end": b} for w, a, b in (
        ("So", 1, 1.5), ("New York", 2, 3), ("is", 9, 9.5), ("big.", 10, 11), ("Really", 15, 16), ("big.", 18, 19))]
    turns = [{"speaker": "Speaker 1", "start": 1, "end": 19, "text": text, "words": words} for text, words in (
        ("So New York is big. Really big.", said),                          # one entry with two words
        ("So New York is very big. Really big.", said),                     # a word nobody timed
        ("so, New York is big. Really, big", said),                         # other commas and capitals
        ("So New York is big. Really big.", [said[0], {"text": "um", "start": 1.6, "end": 1.8}, *said[1:]]),   # as many entries as words, but others
        ("[unclear] So New York is big. Really big.", said),
        ("[unclear] So New York is big. Really big.", [{"text": "[unclear]", "start": 0, "end": 1}, *said]))]
    for t in turns:
        (box.root / "sound.wav").write_bytes(b"x")
        box.app("--selftest-transcript", box.json("said.json", {"audio": str(box.root / "sound.wav"), "turns": [t]}), box.out / "page.txt")
        rows = [line.split("\t") for line in (box.out / "page.txt").read_text().splitlines() if line.startswith("playing\t")]
        marked = {word.strip(".,").lower(): float(at) for _, at, word in rows if word not in ("[unclear]", "very")}
        same(marked, {"so": 1, "new": 2, "york": 2.5, "is": 9, "really": 15, "big": 18}, f"when the words of {t['text']!r} are marked")


@case("tools", "maths-in-the-app")
def maths_app(box: Box):
    "The app shows the same formulas for a transcript that has not been through the maths step yet as for one that has."
    unsure = {phrase: math for group in SAID.values() for phrase, math in group.items()}
    rows = shown(box, [*FORMULAS, *PLAIN, *unsure])
    same([r for r in rows if r[1] != r[2]], [], "lines that differ, without and with the step")
    same([r[2] for r in rows if r[0] in PLAIN], PLAIN, "ordinary sentences")
    same([r[2] for r in rows if unsure.get(r[0], "") is None], [p for p, math in unsure.items() if math is None], "sentences that are not certain")
    same({r[0]: r[2] for r in rows if r[0] in PRETTY}, PRETTY, "formulas on the page")


for name, phrases, want in (
        ("roots", ["the nth root of two"], [("ⁿ√2", "ⁿ√2")]),
        ("delta", ["two f of x plus delta x"], [("2f(x + Δx)", "2f(x + Δx)")])):
    @case("tools", f"maths-in-the-app-{name}", args=(phrases, want))
    def maths_app_odd(box: Box, phrases, want):
        "What the app draws is the formula that was said, before and after the maths step."
        same([r[1:] for r in shown(box, phrases)], want, "what the app shows")


# The app reads ASCII as bytes and the rest by character. "\u0301" and "\u0600" join the space or the dollar sign beside them.
ODD = {"X SQUARED!": "X²!", "x\r\nsquared": "x²", "x\u00a0squared": "x²", "x\u2009squared\u2026 Ünlü, y cubed.": "x squared\u2026 Ünlü, y³.",
       "x \u0301squared": "x²", "so \u0600 x squared": "so \u0600 x squared", "\u201cx squared\u201d and y squared": "\u201cx squared\u201d and y²"}


@case("tools", "maths-odd-characters")
def maths_odd_characters(box: Box):
    "Accents, curly quotes and other kinds of space end a word, a formula and a dollar sign in the app where a reader sees them end."
    box.app("--selftest-transcript", box.json("odd.json", {"turns": [{"speaker": "Instructor", "start": i, "end": i + 1, "text": p} for i, p in enumerate(ODD)]}), box.out / "page.txt")
    page = (box.out / "page.txt").read_bytes().decode().split("preview\t", 1)[1].split("\ncopy-partial", 1)[0]
    same([turn.split("\t", 1)[1] for turn in page.split(" | ") if "\t" in turn], list(ODD.values()), "what the app shows")
    for name, math in {"mark": "It costs $\u0301 5, $x^2$ is \u201c$y^3$\u201d", "none": "It costs $5, x^2"}.items():
        box.json(f"meetings/Transcripts/Calculus/2026-01-05 Calculus \u2013 {name}.json", {"turns": [{"speaker": "Instructor", "start": 0, "end": 1, "text": "It costs", "math": math}]})
    for query, want in {"5, x² is \u201cy³\u201d": ["mark"], "costs $5, x^2": ["none"]}.items():
        box.app("--selftest-lecture-search", query, box.out / "search.txt")
        same([line.rsplit(" ", 1)[-1] for line in (box.out / "search.txt").read_text().splitlines()], want, f"lectures found for {query!r}")


@case("tools", "word-times-on-the-page")
def word_times(box: Box):
    "On the transcript page each word, and nothing beside it, has the time it was said: also after an accent or an emoji, in a turn marked [unclear], around a formula, and spread over the rest of the turn for words the file has no time for."
    def turn(at: int, text: str, times: list | None = None, **more) -> dict:
        said = text.split() if times is None else times
        return {"speaker": "Instructor", "start": at, "end": at + 8, "text": text,
                "words": [{"text": w, "start": at + i / 4, "end": at + i / 4 + 0.2} for i, w in enumerate(said)], **more}
    turns = [turn(10, "So the limit  is\nfour."), turn(20, "Le cafe\u0301 d\u00e9j\u00e0 \U0001f469\u200d\U0001f4bb vu, it\u2019s\u00a0fine."), turn(30, "Now \u0301 is next."),
             turn(40, "why is that", kept_draft=True), turn(50, "Then \U0001f600 x squared is e\u0301gal."), turn(60, "one two three four", ["one"]),
             turn(70, "blank ones", ["blank", " ", "ones"])]
    turns[0]["words"][1]["start"] = turns[0]["words"][2]["start"]   # two words at one time stay two
    turns.append({**turn(80, "no times"), "words": [{"text": "no", "start": None}, {"text": "times", "start": "81"}]})
    audio = box.write("meetings/Processed/a.m4a", "x")
    box.app("--selftest-transcript", box.json("shown.json", {"audio": str(audio), "turns": turns}), box.out / "page.txt")
    [timed] = [line.removeprefix("timed\t") for line in (box.out / "page.txt").read_text().split("\n") if line.startswith("timed\t")]
    same(timed.split(" | "), [
        "10.00 So", "10.50 the", "10.50 limit", "10.75 is", "11.00 four.",
        "20.00 Le", "20.25 cafe\u0301", "20.50 d\u00e9j\u00e0", "20.75 \U0001f469\u200d\U0001f4bb", "21.00 vu,", "21.25 it\u2019s", "21.50 fine.",
        # A lone accent belongs to the space before it, so the page has three words where the file has four. Each keeps its own time.
        "30.00 Now", "30.50 is", "30.75 next.",
        "40.00 [unclear]", "40.00 why", "40.25 is", "40.50 that",
        "50.00 Then", "50.25 \U0001f600", "50.50 x\u00b2", "51.00 is", "51.25 e\u0301gal.",
        "60.00 one", "60.20 two", "62.80 three", "65.40 four",
        "70.00 blank", "70.50 ones",
        "80.00 no", "84.00 times"], "what each time is on")


@case("tools", "copy-from-within-a-turn")
def copy_within(box: Box):
    "A copy that starts in the middle of a turn has the time of its first word, also in a turn with a formula. Without a recording it has the turn's."
    def turn(at: int, text: str) -> dict:
        return {"speaker": "Instructor", "start": at, "end": at + 20, "text": text,
                "words": [{"text": w, "start": at + i, "end": at + i + 0.5} for i, w in enumerate(text.split())]}
    turns = [turn(60, "So now the limit of a function is next."), turn(100, "Then x squared is the value of it.")]
    audio = box.write("meetings/Processed/a.m4a", "x")
    for data, limit, value in (({"audio": str(audio), "turns": turns}, "01:03", "01:45"), ({"turns": turns}, "01:00", "01:40")):
        box.app("--selftest-transcript", box.json("shown.json", data), box.out / "page.txt")
        rows = dict(line.split("\t", 1) for line in (box.out / "page.txt").read_text().splitlines() if line.startswith("copy-"))
        same((rows["copy-partial"], rows["copy-later"]), (f"**Instructor** [{limit}]: limit of a function", f"**Instructor** [{value}]: value"), "the copies")
        same(rows["copy-all"], "**Instructor** [01:00]: So now the limit of a function is next. | **Instructor** [01:40]: Then x\u00b2 is the value of it.", "all of it")


@case("tools", "maths-on-old-transcripts")
def maths_backfill(box: Box):
    "--math adds formulas to finished transcripts once, and takes away those an older version saw in plain words; drafts, damaged files and the readable page are left alone, and a dry run changes nothing. Formulas that a later version wrote stay, so that an update does not write every lecture again."
    box.json("meetings/Transcripts/Calculus/2026-10-20 10.00 Calculus.json", {"class": "Calculus", "math_version": 2, "turns": [
        {"text": "F equals m a", "math": "$f = m a$", "math_spans": [{"from": 0, "to": 4, "latex": "f = m a"}]}]})
    j = box.json(f"meetings/Transcripts/Calculus/{REC}.json", {"class": "Calculus", "math_version": 1, "turns": [
        {"speaker": "Instructor", "start": 0, "end": 1, "text": "So e to the x."}, {"text": "Go over it.", "math": r"$\frac{g}{i}$.", "math_spans": [{"from": 0, "to": 3, "latex": r"\frac{g}{i}"}]}]})
    odd = box.json("meetings/Transcripts/Calculus/2026-10-19 10.00 Calculus.json", {"class": "Calculus", "math_version": "2", "turns": [{"text": "x squared"}]})   # not by Lectern
    for name, text in ((f"{REC}.md", "So e to the x."), (f"{REC}.fast.json", j.read_text()), ("broken.json", "{"), ("other.json", "[]")):
        box.write(f"meetings/Transcripts/Calculus/{name}", text)
    before = {f: (box.meetings / f).read_bytes() for f in box.files(box.meetings)}
    box.pipeline("--math", "--dry-run")
    same({f: (box.meetings / f).read_bytes() for f in box.files(box.meetings)}, before, "after a dry run")
    box.pipeline("--math")
    after = {f: (box.meetings / f).read_bytes() for f in box.files(box.meetings)}
    same([f for f in after if after[f] != before.get(f)], [str(odd.relative_to(box.meetings)), f"Transcripts/Calculus/{REC}.json"], "changed files")
    same([(t["text"], t.get("math")) for t in load_json(j)["turns"]], [("So e to the x.", "So $e^x$."), ("Go over it.", None)], "the turns")
    same([len(t.get("math_spans", [])) for t in load_json(j)["turns"]], [1, 0], "formulas in each turn")
    expect("0 transcript(s) got maths LaTeX" in box.pipeline("--math").stdout, "the second run did it again")
    same((box.meetings / f"Transcripts/Calculus/{REC}.json").read_bytes(), after[f"Transcripts/Calculus/{REC}.json"], "after a second run")
