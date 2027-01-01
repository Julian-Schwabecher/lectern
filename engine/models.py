#!/usr/bin/env python3
"""Which speech models the pipeline runs, sized to the machine.

Lectern writes the choice to
~/Library/Application Support/Lectern/models.json
({"fast": "cohere-nano", "accurate": "cohere2"}). The next run of this pipeline
reads it. MODEL_FAST and MODEL_ACCURATE override that file for one run.
With no file, the fast draft stays on ASR_MODEL (default Cohere Transcribe
2.0 Nano) and the accurate pass stays on ACCURATE_MODEL (default Cohere
Transcribe 2.0).

The catalogue is models.json, next to this file. The same file feeds the
status window, so the names there and the repos here cannot drift.

Downloaded weights live in two caches: FluidAudio's Core ML folder for the
draft and speaker labels, and the Hugging Face hub for the accurate pass.
A Mac with an Intel processor has its own list of draft models ("intel" in the
catalogue) and keeps them in the first folder too, in ONNX_FILES' folders. So does a
Windows PC ("windows"), whose accurate pass needs an NVIDIA GPU: `choices` says
what this one can run.
`inventory`, `remove` and `prune` list those files and delete unused ones.
`download` fetches the models the current choice needs: `--draft` only what a
draft needs, `--overnight` only the rest. `status` reports which of those files
are already here. The app runs both during Set up….

Every download names one commit of its repository: "revisions" in models.json,
and the addresses in ONNX_FILES and HUB_FILES. So a model changes only with a
release of Lectern. A copy from another commit that is here already stays in
use. The Pyannote speaker labels are FluidAudio's to fetch, and it has its own
fixed commit for them (Repo.revision in its ModelNames.swift).
"""

from __future__ import annotations

import contextlib
import errno
import fnmatch
import json
import os
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import wave
import zipfile
from pathlib import Path

# Before Lectern's own files are read: Python would keep a compiled copy of each beside it, inside the app. That breaks
# the app's signature, and macOS checks it when an update is first opened, after the agents have already run from it.
sys.dont_write_bytecode = True
import languages
import osdep
from runtime import onnx_engine

HERE = Path(__file__).resolve().parent
CATALOG_PATH = Path(os.environ.get("MODEL_CATALOG") or HERE / "models.json")
SAFE_REPO = re.compile(r"[A-Za-z0-9_./+-]+")

fast_id = None          # choice id, or None when the file has no draft model
accurate_id = None      # choice id, or None when the file has no accurate model
running_fast = None     # CLI --model-version actually used (redux falls back below macOS 15)
warnings: list[str] = []
_catalog = None


def app_support() -> Path:
    """Lectern's files. A folder left from before the rename is used until the app moves it."""
    if osdep.WINDOWS:
        return osdep.app_support()
    new = Path.home() / "Library/Application Support/Lectern"
    old = Path.home() / "Library/Application Support/MeetingRecorder"
    if new.exists() or not old.exists():
        return new
    return old


def choice_path() -> Path:
    if os.environ.get("MODEL_CONFIG"):
        return Path(os.environ["MODEL_CONFIG"])
    return app_support() / "models.json"


def load_catalog() -> dict | None:
    global _catalog
    if _catalog is None:
        try:
            _catalog = json.loads(CATALOG_PATH.read_text())
        except (OSError, ValueError):
            _catalog = {}
        own = "windows" if osdep.WINDOWS else "intel"
        if onnx_engine() and _catalog.get(own):
            _catalog = {**_catalog, "default_accurate": "off", **_catalog[own]}
    return _catalog or None


def revision(repo: str) -> str | None:
    """The commit of a Hugging Face repository that this version of Lectern downloads. None for a model of someone's own."""
    return ((load_catalog() or {}).get("revisions") or {}).get(repo)


def _table(kind: str) -> dict[str, dict]:
    cat = load_catalog() or {}
    return {m["id"]: m for m in cat.get(kind, []) if isinstance(m, dict) and m.get("id")}


def macos_major() -> int:
    ver = platform.mac_ver()[0]
    try:
        return int(ver.split(".")[0])
    except (ValueError, IndexError):
        return 99


def activate(host: str = "") -> None:
    """Read the choice file and the one-run overrides. Safe to call again. `host` does the accurate pass, when the caller
    knows of one."""
    global fast_id, accurate_id, running_fast, warnings
    warnings = []
    fast_models, acc_models = _table("fast"), _table("accurate")
    if not fast_models or not acc_models:
        warnings.append(f"model catalogue missing or unreadable ({CATALOG_PATH}); keeping the defaults")
        fast_id = accurate_id = running_fast = None
        return

    chosen: dict[str, str] = {}
    path = choice_path()
    try:
        raw = json.loads(path.read_text())
    except (OSError, ValueError):
        raw = {}
    if raw and not isinstance(raw, dict):
        warnings.append(f"model choice {path} is not a dict; ignoring it")
        raw = {}
    if not isinstance(raw, dict):
        raw = {}
    for key, table in (("fast", fast_models), ("accurate", acc_models)):
        env_name = "MODEL_FAST" if key == "fast" else "MODEL_ACCURATE"
        env_value = os.environ.get(env_name)
        file_value = raw.get(key)
        if env_value and env_value not in table:
            warnings.append(f"unknown {key} model {env_value!r}; keeping the saved choice")
            env_value = None
        if file_value and file_value not in table and not env_value and not (onnx_engine() and key == "fast"):
            warnings.append(f"unknown {key} model {file_value!r} in {path.name}; keeping the current one")
        value = env_value or (file_value if file_value in table else None)
        if value:
            chosen[key] = value

    fast_id = chosen.get("fast")
    accurate_id = chosen.get("accurate")
    if onnx_engine():   # the choice can come from a Mac with Apple Silicon, and ASR_MODEL is one of its models
        fast_id = fast_id or load_catalog()["default_fast"]
        accurate_id = accurate_id if host or gpu_host() or accurate_id and runs_here(accurate_id) else "off"
    running_fast = None
    if fast_id:
        running_fast, warn = resolve_fast(fast_id)
        if warn:
            warnings.append(warn)


def local_backend(accurate: str | None = None) -> str:
    """What runs the accurate pass on this machine itself: the chosen model, or this one."""
    if not osdep.WINDOWS:
        return "mlx"
    return "cpu" if (_table("accurate").get(accurate or accurate_id or "") or {}).get("cpu") else "cuda"


def gpu_too_small(model_id: str) -> str:
    """Why this PC can't run this accurate model itself, in a sentence, or nothing."""
    spec = _table("accurate").get(model_id) or {}
    if not spec.get("vram_gb"):
        return ""
    gpu = osdep.nvidia_gpu()
    if not gpu:
        return "This PC has no NVIDIA graphics card that Lectern can use."
    if gpu["architecture"] < 7.5:   # Turing, 2018. PyTorch has given up the older ones
        return f"The {gpu['name']} is too old for it."
    if gpu["driver"] < 580:
        return "The graphics driver is too old for it. Update it with the NVIDIA app or Windows Update."
    if gpu["memory_gb"] + 0.3 < spec["vram_gb"]:   # an 8 GB card says 7.996
        return f"It needs a graphics card with {spec['vram_gb']} GB of memory, and the {gpu['name']} has {gpu['memory_gb']:.0f} GB."
    return ""


def runs_here(model_id: str) -> bool:
    """Whether this machine runs this accurate model itself, where that is no matter of course."""
    return osdep.WINDOWS and model_id in _table("accurate") and not gpu_too_small(model_id)


def gpu_host() -> str:
    """The machine that does the accurate pass for this Mac. The draft's agent is not told, but Set up… wrote it down."""
    import runtime
    if os.environ.get("ACCURATE_HOST"):
        return os.environ["ACCURATE_HOST"].strip()
    if osdep.WINDOWS:   # there the app writes it into the nightly agent's file, and nowhere else
        try:
            return str((osdep.agent_settings("meeting-transcriber.nightly") or {}).get("ACCURATE_HOST") or "").strip()
        except (OSError, ValueError, AttributeError, TypeError):
            return ""
    try:
        setup = json.loads(Path(os.environ.get("SETUP_FILE") or runtime.app_support() / "setup.json").read_text())
        return str(setup.get("host") or "").strip()
    except (OSError, ValueError, AttributeError):
        return ""


def resolve_fast(model_id: str, macos: int | None = None) -> tuple[str, str | None]:
    """CLI model version for a draft choice. Redux needs macOS 15; below that, its fallback."""
    spec = _table("fast").get(model_id) or {}
    need = spec.get("min_macos")
    major = macos_major() if macos is None else macos
    if need and major < int(need):
        fallback = spec.get("fallback") or "v2"
        if fallback not in _table("fast"):
            fallback = "v2"
        name = spec.get("name") or model_id
        other = _table("fast")[fallback].get("name") or fallback
        return fallback, f"{name} needs macOS {need}; using {other}"
    return model_id, None


def _repo(spec: dict, key: str) -> str | None:
    repo = spec.get(key)
    if not repo:
        return None
    if not SAFE_REPO.fullmatch(repo):
        warnings.append(f"refusing model id {repo!r}")
        return None
    return repo


def accurate_repo(backend: str) -> str | None:
    """Hugging Face repo for the accurate pass, or None when that pass is off.

    No saved choice: the catalogue default, with ACCURATE_MODEL winning if set.
    A saved choice wins over ACCURATE_MODEL. On cuda, 4-bit and 8-bit 1.7B are
    the same full-precision repo: the GPU host has no quantized Qwen build here.
    """
    if accurate_id == "off":
        return None
    if accurate_id:
        spec = _table("accurate").get(accurate_id) or {}
        return _repo(spec, backend if backend in ("cuda", "cpu") else "mlx")
    env = os.environ.get("ACCURATE_MODEL")
    if env and SAFE_REPO.fullmatch(env):
        return env
    spec = _table("accurate").get((load_catalog() or {}).get("default_accurate") or "") or {}
    repo = _repo(spec, "cuda" if backend == "cuda" else "mlx")
    if repo:
        return repo
    if backend == "cuda":
        return "CohereLabs/cohere-transcribe-2.0"
    return "CohereLabs/cohere-transcribe-2.0"


def fast_name() -> str | None:
    if not running_fast:
        return None
    return (_table("fast").get(running_fast) or {}).get("name")


def accurate_name() -> str | None:
    if not accurate_id or accurate_id == "off":
        return None
    return (_table("accurate").get(accurate_id) or {}).get("name")


# ---------------------------------------------------------------- languages

def languages_of(kind: str, model_id: str | None) -> set[str]:
    """The languages one model of the catalogue writes. One that names none was made for English alone."""
    known = (load_catalog() or {}).get("languages") or {}
    return set(known.get((_table(kind).get(model_id or "") or {}).get("languages"), ())) or {languages.ENGLISH}


def draft_languages(model_id: str | None = None) -> set[str]:
    """What the draft model of this run writes. `model_id` is the one the pipeline uses where no choice was saved."""
    return languages_of("fast", running_fast or resolve_fast(model_id or "")[0])


def accurate_languages(backend: str) -> set[str] | None:
    """What the accurate model writes, or None where there is no such pass to say no."""
    if accurate_id == "off":
        return None
    if accurate_id:
        return languages_of("accurate", accurate_id)
    repo = accurate_repo(backend) or ""   # ACCURATE_MODEL can name one that is not in the catalogue
    for model_id, spec in _table("accurate").items():
        if repo in (spec.get("mlx"), spec.get("cuda"), spec.get("cpu")):
            return languages_of("accurate", model_id)
    known = (load_catalog() or {}).get("languages") or {}
    return set(known.get("qwen" if "qwen" in repo.lower() else "cohere" if "cohere" in repo.lower() else "", ())) or {languages.ENGLISH}


# Folders FluidAudio uses for Lectern's draft models. The 110M draft is the
# TDT-CTC build; parakeet-ctc-110m-coreml is an older leftover.
FAST_DIRS = {
    "cohere-nano": "cohere-transcribe-2.0-nano",
    "v2": "parakeet-tdt-0.6b-v2",
    "v3": "parakeet-tdt-0.6b-v3",
    "ultra": "parakeet-ultra",
    "redux": "parakeet-redux",
    "110m": "parakeet-tdt-ctc-110m",
    "cohere2": "cohere-transcribe-2.0",
}
DIARIZER_DIRS = {
    "pyannote": ("speaker-diarization", "speaker-diarization-coreml"),
    "nemotron": ("nemotron-3-diarization", "nemotron-3-diarization-coreml"),
}
LEFTOVER_FLUID = {
    "parakeet-ctc-110m-coreml": "Parakeet CTC 110M",
    "cohere-transcribe": "Cohere Transcribe (older Core ML)",
}
HF_PREFIXES = (
    "CohereLabs/cohere-transcribe",
    "mlx-community/cohere-transcribe",
    "mlx-community/Qwen3-ASR",
    "Qwen/Qwen3-ASR",
    "mlx-community/Qwen3-0.6B",
    "Qwen/Qwen3-0.6B",
    "beshkenadze/cohere-transcribe",
    "handy-computer/cohere-transcribe",
)


def text_repo() -> str | None:
    """Hugging Face repo for the on-device lecture namer, or None."""
    if onnx_engine() and not osdep.WINDOWS:   # it needs MLX
        return None
    specs = (load_catalog() or {}).get("text") or []
    spec = next((m for m in specs if isinstance(m, dict) and m.get("id") == "qwen3-06b"), None)
    if spec is None and specs:
        spec = specs[0] if isinstance(specs[0], dict) else None
    return _repo(spec or {}, "gguf" if osdep.WINDOWS else "mlx")


def fluidaudio_models_dir() -> Path:
    if os.environ.get("FLUIDAUDIO_MODELS"):
        return Path(os.environ["FLUIDAUDIO_MODELS"])
    if osdep.WINDOWS:
        return osdep.app_support() / "Models"
    return Path.home() / "Library/Application Support/FluidAudio/Models"


def hf_hub_dir() -> Path:
    if os.environ.get("HUGGINGFACE_HUB_CACHE"):
        return Path(os.environ["HUGGINGFACE_HUB_CACHE"])
    if os.environ.get("HF_HUB_CACHE"):
        return Path(os.environ["HF_HUB_CACHE"])
    if osdep.WINDOWS:
        return fluidaudio_models_dir() / "hub"
    home = Path(os.environ["HF_HOME"]) if os.environ.get("HF_HOME") else Path.home() / ".cache/huggingface"
    return home / "hub"


def format_bytes(n: int) -> str:
    if n < 1000:
        return f"{n} B"
    if n < 1_000_000:
        kb = n / 1000
        return f"{kb:.0f} KB" if kb >= 10 else f"{kb:.1f} KB"
    if n < 1_000_000_000:
        mb = n / 1_000_000
        return f"{mb:.0f} MB" if mb >= 10 else f"{mb:.1f} MB"
    return f"{n / 1_000_000_000:.1f} GB"


def dir_bytes(path: Path) -> int:
    """Bytes on disk, following Hugging Face cache symlinks and counting each inode once."""
    if not path.exists():
        return 0
    seen: set[tuple[int, int]] = set()
    total = 0
    if path.is_file() or path.is_symlink():
        try:
            st = path.stat()
        except OSError:
            return 0
        return st.st_size
    for root, _dirs, files in os.walk(path, followlinks=False):
        for name in files:
            p = Path(root) / name
            try:
                st = p.stat()
            except OSError:
                continue
            key = (st.st_dev, st.st_ino)
            if key in seen:
                continue
            seen.add(key)
            total += st.st_size
    return total


def _under(path: Path, root: Path) -> bool:
    try:
        path.resolve().relative_to(root.resolve())
        return path.resolve() != root.resolve()
    except (OSError, ValueError):
        return False


def hf_repo_dir(repo: str, hub: Path | None = None) -> Path:
    hub = hub or hf_hub_dir()
    return hub / ("models--" + repo.replace("/", "--"))


def hf_repo_name(folder: str) -> str | None:
    if not folder.startswith("models--"):
        return None
    rest = folder[len("models--"):]
    if "--" not in rest:
        return rest
    org, name = rest.split("--", 1)
    return f"{org}/{name.replace('--', '/')}"


def _hf_blob_refs(hub: Path) -> set[Path]:
    refs: set[Path] = set()
    if not hub.is_dir():
        return refs
    for model_dir in hub.glob("models--*"):
        if not model_dir.is_dir():
            continue
        for p in model_dir.rglob("*"):
            try:
                if p.is_symlink() or p.is_file():
                    refs.add(p.resolve())
            except OSError:
                continue
    return refs


def _delete_unreferenced_hf_blobs(hub: Path) -> None:
    blobs = hub / "blobs"
    if not blobs.is_dir():
        return
    refs = _hf_blob_refs(hub)
    for p in blobs.rglob("*"):
        if not p.is_file():
            continue
        try:
            resolved = p.resolve()
        except OSError:
            continue
        if resolved not in refs and _under(p, blobs):
            try:
                p.unlink()
            except OSError:
                pass
    for d in sorted((p for p in blobs.rglob("*") if p.is_dir()), reverse=True):
        try:
            d.rmdir()
        except OSError:
            pass


def _choice_ids(fast: str | None, accurate: str | None, host: str = "") -> tuple[str, str]:
    cat = load_catalog() or {}
    if fast is None or accurate is None:
        activate(host)
    fast_id_now = fast or running_fast or os.environ.get("ASR_MODEL") or cat.get("default_fast") or "cohere-nano"
    if fast_id_now not in _table("fast") and (onnx_engine() or fast_id_now not in FAST_DIRS):
        fast_id_now = cat.get("default_fast") or "cohere-nano"
    resolved, _warn = resolve_fast(fast_id_now) if fast_id_now in _table("fast") else (fast_id_now, None)
    acc = accurate if accurate is not None else accurate_id
    if acc is None:
        env_acc = os.environ.get("ACCURATE_MODEL")
        if env_acc:
            for spec in (cat.get("accurate") or []):
                if env_acc in (spec.get("mlx"), spec.get("cuda"), spec.get("cpu"), spec.get("id")):
                    acc = spec["id"]
                    break
        acc = acc or cat.get("default_accurate") or "cohere2"
    if onnx_engine() and not host and not runs_here(acc):
        acc = "off"
    return resolved, acc


def _speaker_model(kind: str | None) -> str:
    """Which model tells the speakers apart."""
    return "pyannote" if onnx_engine() else (kind or os.environ.get("DIARIZER") or "pyannote").strip() or "pyannote"


def _accurate_repos_in_use(accurate: str, host: str) -> set[str]:
    if accurate == "off" or host:
        return set()
    spec = _table("accurate").get(accurate) or {}
    if spec.get("mlx"):   # on a Mac "cuda" is what another machine downloads
        return {spec["mlx"]}
    return {spec[key] for key in ("cuda", "cpu") if spec.get(key)}


def inventory(fast: str | None = None, accurate: str | None = None,
              diarizer: str | None = None, host: str | None = None) -> dict:
    """Downloaded Lectern models, with size and whether the current choice still needs them."""
    import namer
    cat = load_catalog() or {}
    host = accurateHost(host)
    fast_now, acc_now = _choice_ids(fast, accurate, host)
    diarizer = _speaker_model(diarizer)
    fluid = fluidaudio_models_dir()
    hub = hf_hub_dir()
    items: list[dict] = []

    def add(item_id: str, name: str, role: str, path: Path, in_use: bool, leftover: bool = False, more: Path | None = None) -> None:
        size = dir_bytes(path) + (dir_bytes(more) if more else 0)
        if size <= 0:
            return
        status = "Leftover" if leftover else ("In use" if in_use else "Unused")
        # Lecture naming is optional: it can be removed even while naming uses it.
        optional = role == "Lecture naming"
        items.append({
            "id": item_id,
            "name": name,
            "role": role,
            "status": status,
            "bytes": size,
            "size": format_bytes(size),
            "path": str(path),
            "can_remove": optional or not in_use,
            # its download may have been cut off
            "complete": not optional or (namer.ready() if osdep.WINDOWS else namer.weights_present(item_id[3:])),
        })

    fast_names = {m["id"]: m.get("name") or m["id"] for m in cat.get("fast") or []}
    seen_fluid: set[str] = set()
    for model_id, folder in FAST_DIRS.items():
        path = fluid / folder
        seen_fluid.add(folder)
        add(f"draft:{model_id}", fast_names.get(model_id) or folder, "Draft", path, model_id == fast_now)
    for kind, folders in DIARIZER_DIRS.items():
        label = "Pyannote speaker labels" if kind == "pyannote" else "Nemotron speaker labels"
        for folder in folders:
            seen_fluid.add(folder)
            add(f"diarizer:{kind}:{folder}", label, "Speaker labels", fluid / folder, kind == diarizer)
    for folder, label in LEFTOVER_FLUID.items():
        seen_fluid.add(folder)
        add(f"leftover:{folder}", label, "Leftover", fluid / folder, False, leftover=True)

    catalog_repos: dict[str, str] = {}
    for key in ("cuda", "cpu", "mlx"):   # a build's own name wins over that of a smaller one, which a GPU runs in full size
        for spec in cat.get("accurate") or []:
            repo = spec.get(key)
            if repo:
                catalog_repos[repo] = spec.get("name") or repo
    in_use_repos = _accurate_repos_in_use(acc_now, host)
    seen_repos: set[str] = set()
    for repo, name in catalog_repos.items():
        seen_repos.add(repo)
        add(f"hf:{repo}", name, "Accurate pass", hf_repo_dir(repo, hub), repo in in_use_repos)
    text_repos: dict[str, str] = {}
    for spec in cat.get("text") or []:
        repo = spec.get("gguf" if osdep.WINDOWS else "mlx") if isinstance(spec, dict) else None
        if repo:
            text_repos[repo] = spec.get("name") or repo
    namer_repo = text_repo()
    for repo, name in text_repos.items():
        seen_repos.add(repo)
        # On Windows its program goes with the model, in the size and in removing it
        program = llama_root() if osdep.WINDOWS and repo == namer_repo else None
        add(f"hf:{repo}", name, "Lecture naming", hf_repo_dir(repo, hub), repo == namer_repo, more=program)
    if hub.is_dir():
        for model_dir in sorted(hub.glob("models--*")):
            repo = hf_repo_name(model_dir.name)
            if not repo or repo in seen_repos:
                continue
            if not any(repo.startswith(p) for p in HF_PREFIXES):
                continue
            add(f"hf:{repo}", repo, "Leftover", model_dir, False, leftover=True)

    items.sort(key=lambda it: (0 if it["status"] == "In use" else 1 if it["status"] == "Unused" else 2, -it["bytes"], it["name"]))
    total = sum(it["bytes"] for it in items)
    unused = sum(it["bytes"] for it in items if it["can_remove"] and it["status"] != "In use")
    return {
        "fast": fast_now,
        "accurate": acc_now,
        "diarizer": diarizer,
        "host": host,
        "total_bytes": total,
        "total": format_bytes(total),
        "unused_bytes": unused,
        "unused": format_bytes(unused),
        "items": items,
    }


def accurateHost(host: str | None) -> str:
    if host is not None:
        return host.strip()
    return (os.environ.get("ACCURATE_HOST") or "").strip()


def _item_path(item_id: str) -> Path | None:
    fluid = fluidaudio_models_dir()
    hub = hf_hub_dir()
    if item_id.startswith("draft:"):
        folder = FAST_DIRS.get(item_id.split(":", 1)[1])
        return fluid / folder if folder else None
    if item_id.startswith("diarizer:"):
        folder = item_id.split(":")[-1]
        allowed = {name for folders in DIARIZER_DIRS.values() for name in folders}
        return fluid / folder if folder in allowed else None
    if item_id.startswith("leftover:"):
        folder = item_id.split(":", 1)[1]
        return fluid / folder if folder in LEFTOVER_FLUID else None
    if item_id.startswith("hf:"):
        repo = item_id[3:]
        if not SAFE_REPO.fullmatch(repo):
            return None
        return hf_repo_dir(repo, hub)
    return None


def remove_model(item_id: str, fast: str | None = None, accurate: str | None = None,
                 diarizer: str | None = None, host: str | None = None) -> dict:
    """Delete one unused download. Refuses a model the current choice still needs."""
    inv = inventory(fast, accurate, diarizer, host)
    match = next((it for it in inv["items"] if it["id"] == item_id), None)
    if match is None:
        raise FileNotFoundError(f"no downloaded model {item_id}")
    if not match["can_remove"]:
        raise PermissionError(f"{match['name']} is in use")
    path = _item_path(item_id)
    if path is None:
        raise ValueError(f"unknown model {item_id}")
    fluid = fluidaudio_models_dir()
    hub = hf_hub_dir()
    root = hub if item_id.startswith("hf:") else fluid
    if not _under(path, root):
        raise PermissionError(f"refusing to delete {path}")
    if path.is_dir():
        shutil.rmtree(path)
    elif path.exists():
        path.unlink()
    if item_id.startswith("hf:"):
        lock = hub / ".locks" / path.name
        if lock.exists() and _under(lock, hub):
            if lock.is_dir():
                shutil.rmtree(lock)
            else:
                lock.unlink()
        _delete_unreferenced_hf_blobs(hub)
    if osdep.WINDOWS and match["role"] == "Lecture naming" and llama_root().is_dir():
        shutil.rmtree(llama_root())
    return inventory(fast, accurate, diarizer, host)


def prune_unused(fast: str | None = None, accurate: str | None = None,
                 diarizer: str | None = None, host: str | None = None) -> dict:
    inv = inventory(fast, accurate, diarizer, host)
    for item in list(inv["items"]):
        if item["can_remove"] and item["status"] != "In use":
            inv = remove_model(item["id"], fast, accurate, diarizer, host)
    return inv


def check() -> None:
    """Catalogue and choice resolution, for both kinds of Mac or for Windows. Raises AssertionError on failure."""
    global _catalog
    if osdep.WINDOWS:
        _catalog = None
        check_windows()
        check_revisions()
        return
    told = os.environ.get("LECTERN_INTEL")
    try:
        for kind, look in (("1", check_intel), ("0", check_apple)):
            os.environ["LECTERN_INTEL"], _catalog = kind, None
            look()
            check_revisions()
    finally:
        os.environ.pop("LECTERN_INTEL")
        if told is not None:
            os.environ["LECTERN_INTEL"] = told
        _catalog = None


def check_revisions() -> None:
    """Whatever this Lectern can download has its commit: a branch would be another model one day."""
    commit = re.compile(r"[0-9a-f]{40}")
    known = (load_catalog() or {}).get("revisions") or {}
    assert known and all(commit.fullmatch(state) for state in known.values()), known
    wanted = {spec[key] for kind in ("accurate", "text") for spec in _table(kind).values() for key in ("mlx", "cuda", "cpu", "gguf") if spec.get(key)}
    wanted |= {repo for repo, _ in FLUID_FILES.values()}
    assert not wanted - set(known), f"without a commit: {wanted - set(known)}"
    for repo, (state, _) in HUB_FILES.items():
        assert known.get(repo) == state, f"{repo} has two commits"
    for folder, files in ONNX_FILES.items():
        for name, (where, _, _) in files.items():
            assert commit.fullmatch(where.split("/resolve/")[1].split("/")[0]), f"{folder}/{name}"
    for folder in FAST_DIRS.values():
        assert folder in FLUID_FILES or folder.startswith("cohere-"), folder


def check_intel() -> None:
    cat = load_catalog()
    assert cat and cat["default_accurate"] == "off", "models.json has no list for Intel"
    fast = _table("fast")
    assert cat["default_fast"] in fast
    for spec in fast.values():
        assert spec.get("for") and FAST_DIRS[spec["id"]] in ONNX_FILES, spec["id"]
        size = sum(size for _, size, _ in ONNX_FILES[FAST_DIRS[spec["id"]]].values()) / 1e6
        assert abs(spec["disk_mb"] - size) < 2, f"{spec['id']} is {size:.0f} MB"


def check_windows() -> None:
    global _catalog
    check_intel()
    assert text_repo() in HUB_FILES and _table("text")["qwen3-06b"].get("for")
    size = (LLAMA_SIZE + sum(size for size, _ in HUB_FILES[text_repo()][1].values())) / 1e6
    assert abs(_table("text")["qwen3-06b"]["disk_mb"] - size) < 2, f"the namer is {size:.0f} MB"
    for spec in _table("accurate").values():
        if spec["id"] == "off":
            continue
        size = sum(size for size, _ in HUB_FILES[spec.get("cuda") or spec["cpu"]][1].values()) / 1e6
        assert abs(spec["disk_mb"] - size) < 2, f"{spec['id']} is {size:.0f} MB"
    told = {name: os.environ.pop(name, None) for name in ("LECTERN_GPU", "MODEL_ACCURATE", "ACCURATE_HOST", "MODEL_CONFIG", "SETUP_FILE", "LAUNCH_AGENTS_DIR")}
    try:
        with tempfile.TemporaryDirectory() as tmp:
            os.environ["MODEL_CONFIG"], os.environ["SETUP_FILE"] = str(Path(tmp) / "models.json"), str(Path(tmp) / "setup.json")
            os.environ["LAUNCH_AGENTS_DIR"] = str(Path(tmp) / "agents")
            for gpu, want, runs in (("none", "cohere2", "off"), ("none", "cohere2-cpu", "cohere2-cpu"), ("GeForce RTX 3060,12288,591.44,8.6", "cohere2", "cohere2"),
                                    ("GeForce RTX 4060,8188,591.44,8.9", "cohere2", "cohere2"), ("GeForce RTX 3050,4096,591.44,8.6", "cohere2", "off"),
                                    ("GeForce RTX 3050,4096,591.44,8.6", "cohere-nano", "cohere-nano"), ("GeForce GTX 1080,8192,580.88,6.1", "cohere-nano", "off"),
                                    ("GeForce RTX 3060,12288,561.09,8.6", "cohere2", "off")):
                os.environ["LECTERN_GPU"] = gpu
                Path(os.environ["MODEL_CONFIG"]).write_text(json.dumps({"fast": "cohere-nano", "accurate": want}))
                activate()
                assert (fast_id, accurate_id) == (load_catalog()["default_fast"], runs), (gpu, want, fast_id, accurate_id, warnings)
                assert _choice_ids(None, None)[1] == runs
                assert runs == "off" or accurate_repo(local_backend()) in HUB_FILES, runs
            for gpu, best in (("none", "cohere2-cpu"), ("GeForce RTX 3050,4096,591.44,8.6", "cohere2-cpu"), ("GeForce RTX 4060,8188,591.44,8.9", "cohere2")):
                os.environ["LECTERN_GPU"] = gpu
                assert recommended_accurate() == best, (gpu, recommended_accurate())
            os.environ.update(LECTERN_GPU="none", ACCURATE_HOST="me@gpu")
            Path(os.environ["MODEL_CONFIG"]).write_text(json.dumps({"accurate": "cohere2"}))
            activate()
            assert accurate_id == "cohere2", "a GPU host does it for this PC"
            del os.environ["ACCURATE_HOST"]
            if osdep.WINDOWS:   # without it in the environment, as the draft's agent is
                osdep.write_agent_settings("meeting-transcriber.nightly", {"ACCURATE_HOST": "me@gpu"})
                activate()
                assert (gpu_host(), accurate_id) == ("me@gpu", "cohere2"), "the nightly agent's file names it"
            told.update({name: os.environ.pop(name, None) for name in ("FLUIDAUDIO_MODELS", "HUGGINGFACE_HUB_CACHE", "HF_HUB_CACHE")})
            os.environ["FLUIDAUDIO_MODELS"], os.environ["HF_HUB_CACHE"] = str(Path(tmp) / "models"), str(Path(tmp) / "hub")   # shared with other programs
            own, stranger = (hf_repo_dir(repo) for repo in (text_repo(), "unsloth/Qwen3-0.6B-unsloth-bnb-4bit"))
            for folder in (own, stranger):
                folder.mkdir(parents=True)
                (folder / "model.safetensors").write_bytes(b"u" * 7000)
            assert [it["role"] for it in inventory()["items"]] == ["Lecture naming"], inventory()["items"]
            prune_unused()
            assert own.is_dir() and stranger.is_dir(), "unused models of another program were removed"
            data = download_status("cohere-nano", "off", None, "", no_fast=True)
            assert not any(m.startswith("draft:") for m in data["missing"]), data
            assert [name for name, _, _ in wanted_files(data, True, False, no_fast=True) if name != "Speaker labels"] == []
    finally:
        for name, value in told.items():
            os.environ.pop(name, None) if value is None else os.environ.update({name: value})
        activate()


def check_apple() -> None:
    global _catalog, fast_id, accurate_id, running_fast, warnings
    _catalog = None
    cat = load_catalog()
    assert cat, "models.json did not load"
    fast = _table("fast")
    acc = _table("accurate")
    assert cat["default_fast"] in fast and cat["default_accurate"] in acc
    assert set(fast) >= {"cohere-nano", "v2", "v3", "ultra", "redux", "110m"}
    assert set(acc) >= {"cohere-nano", "cohere2", "off"}
    text = _table("text")
    assert "qwen3-06b" in text
    assert text["qwen3-06b"]["mlx"] == "mlx-community/Qwen3-0.6B-4bit"
    assert text_repo() == "mlx-community/Qwen3-0.6B-4bit"
    for spec in list(fast.values()) + list(acc.values()) + list(text.values()):
        assert spec.get("for"), spec["id"]
    for spec in list(fast.values()) + list(acc.values()):  # the app checks the room with it, and the time left
        assert spec["id"] == "off" or spec.get("disk_mb"), spec["id"]
    levels = cat["levels"]
    assert {lv["id"] for lv in levels} == {"8", "16", "24", "gpu8", "gpu4"}
    for lv in levels:
        assert lv["fast"] in fast and lv["accurate"] in acc, lv["id"]
    for spec in list(fast.values()) + list(acc.values()) + list(text.values()):
        for key in ("mlx", "cuda"):
            repo = spec.get(key)
            if repo:
                assert SAFE_REPO.fullmatch(repo), repo
    assert acc["cohere2-8bit"]["cuda"] == acc["cohere2"]["cuda"]
    assert acc["qwen17-4bit"]["cuda"] == acc["qwen17-8bit"]["cuda"] == acc["qwen17"]["cuda"]
    assert acc["qwen06-4bit"]["cuda"] == acc["qwen06"]["cuda"]
    assert not acc["off"].get("mlx")
    assert resolve_fast("redux", macos=14)[0] == "v3"
    assert resolve_fast("redux", macos=15)[0] == "redux"
    assert resolve_fast("v2", macos=14) == ("v2", None)
    assert resolve_fast("cohere-nano", macos=13)[0] == "v2"
    assert resolve_fast("cohere-nano", macos=14) == ("cohere-nano", None)

    env = os.environ
    saved = {k: env.get(k) for k in ("MODEL_CONFIG", "MODEL_FAST", "MODEL_ACCURATE")}
    try:
        import tempfile
        tmp = Path(tempfile.mkdtemp()) / "models.json"
        env.pop("MODEL_FAST", None)
        env.pop("MODEL_ACCURATE", None)
        env["MODEL_CONFIG"] = str(tmp)
        activate()
        assert fast_id is None and accurate_id is None and running_fast is None
        tmp.write_text(json.dumps({"fast": "110m", "accurate": "qwen06"}))
        activate()
        assert running_fast == "110m" and accurate_id == "qwen06"
        assert accurate_repo("mlx") == "mlx-community/Qwen3-ASR-0.6B-8bit"
        assert accurate_repo("cuda") == "Qwen/Qwen3-ASR-0.6B"
        tmp.write_text(json.dumps({"fast": "cohere-nano", "accurate": "cohere2"}))
        env.pop("MODEL_FAST", None)
        env.pop("MODEL_ACCURATE", None)
        activate()
        assert running_fast == "cohere-nano" and accurate_id == "cohere2"
        assert accurate_repo("mlx") == "CohereLabs/cohere-transcribe-2.0"
        assert accurate_repo("cuda") == "CohereLabs/cohere-transcribe-2.0"
        tmp.write_text(json.dumps({"fast": "110m", "accurate": "qwen06"}))
        env["MODEL_FAST"] = "ultra"
        env["MODEL_ACCURATE"] = "off"
        activate()
        assert running_fast == "ultra" and accurate_id == "off" and accurate_repo("mlx") is None
        env["MODEL_FAST"] = "nope"
        activate()
        assert any("unknown" in w for w in warnings) and running_fast == "110m"
        tmp.write_text(json.dumps({"fast": "not-a-model", "accurate": "qwen17"}))
        env.pop("MODEL_FAST")
        env.pop("MODEL_ACCURATE")
        activate()
        assert fast_id is None and accurate_id == "qwen17"
        assert accurate_repo("mlx") == "mlx-community/Qwen3-ASR-1.7B-bf16"
    finally:
        for k, v in saved.items():
            if v is None:
                env.pop(k, None)
            else:
                env[k] = v
        _catalog = None
        fast_id = accurate_id = running_fast = None
        warnings = []

    env = os.environ
    saved_inv = {k: env.get(k) for k in (
        "MODEL_CONFIG", "MODEL_FAST", "MODEL_ACCURATE", "FLUIDAUDIO_MODELS",
        "HUGGINGFACE_HUB_CACHE", "HF_HUB_CACHE", "HF_HOME", "DIARIZER", "ACCURATE_HOST",
        "ASR_MODEL",
    )}
    try:
        import tempfile
        root = Path(tempfile.mkdtemp())
        fluid = root / "fluid"
        hub = root / "hub"
        choice = root / "choice.json"
        env["FLUIDAUDIO_MODELS"] = str(fluid)
        env["HUGGINGFACE_HUB_CACHE"] = str(hub)
        env.pop("HF_HUB_CACHE", None)
        env.pop("HF_HOME", None)
        env.pop("MODEL_FAST", None)
        env.pop("MODEL_ACCURATE", None)
        env.pop("ASR_MODEL", None)
        env.pop("ACCURATE_HOST", None)
        env["DIARIZER"] = "pyannote"
        env["MODEL_CONFIG"] = str(choice)
        choice.write_text(json.dumps({"fast": "v2", "accurate": "qwen17-8bit"}))
        (fluid / "parakeet-tdt-0.6b-v2").mkdir(parents=True)
        (fluid / "parakeet-tdt-0.6b-v2" / "Encoder.mlmodelc").write_bytes(b"v" * 2000)
        (fluid / "parakeet-tdt-0.6b-v3").mkdir(parents=True)
        (fluid / "parakeet-tdt-0.6b-v3" / "Encoder.mlmodelc").write_bytes(b"w" * 3000)
        (fluid / "speaker-diarization").mkdir(parents=True)
        (fluid / "speaker-diarization" / "config.json").write_bytes(b"d" * 400)
        qwen = hf_repo_dir("mlx-community/Qwen3-ASR-1.7B-8bit", hub)
        (qwen / "snapshots" / "rev").mkdir(parents=True)
        blob = hub / "blobs" / "aa" / "deadbeef"
        blob.parent.mkdir(parents=True)
        blob.write_bytes(b"q" * 5000)
        (qwen / "snapshots" / "rev" / "model.safetensors").symlink_to(blob)
        cohere = hf_repo_dir("CohereLabs/cohere-transcribe-2.0", hub)
        (cohere / "snapshots" / "rev").mkdir(parents=True)
        (cohere / "snapshots" / "rev" / "model.safetensors").write_bytes(b"c" * 8000)
        leftover = hf_repo_dir("mlx-community/cohere-transcribe-03-2026-mlx-8bit", hub)
        (leftover / "weights.bin").parent.mkdir(parents=True)
        (leftover / "weights.bin").write_bytes(b"l" * 1500)
        namer = hf_repo_dir("mlx-community/Qwen3-0.6B-4bit", hub)
        (namer / "snapshots" / "rev").mkdir(parents=True)
        (namer / "snapshots" / "rev" / "model.safetensors").write_bytes(b"n" * 4000)
        other = hf_repo_dir("intfloat/multilingual-e5-small", hub)
        other.mkdir(parents=True)
        (other / "model.safetensors").write_bytes(b"e" * 9000)
        strangers = [hf_repo_dir(f"unsloth/Qwen3-0.6B{end}", hub) for end in ("-GGUF", "-unsloth-bnb-4bit")]   # another program's
        for stranger in strangers:
            stranger.mkdir(parents=True)
            (stranger / "model.safetensors").write_bytes(b"u" * 7000)
        _catalog = None
        activate()
        inv = inventory()
        by_id = {it["id"]: it for it in inv["items"]}
        assert by_id["draft:v2"]["status"] == "In use" and not by_id["draft:v2"]["can_remove"]
        assert by_id["draft:v3"]["status"] == "Unused" and by_id["draft:v3"]["can_remove"]
        assert by_id["diarizer:pyannote:speaker-diarization"]["status"] == "In use"
        assert by_id["hf:mlx-community/Qwen3-ASR-1.7B-8bit"]["status"] == "In use"
        assert by_id["hf:mlx-community/Qwen3-ASR-1.7B-8bit"]["bytes"] == 5000
        assert by_id["hf:CohereLabs/cohere-transcribe-2.0"]["status"] == "Unused"
        assert by_id["hf:mlx-community/cohere-transcribe-03-2026-mlx-8bit"]["status"] == "Leftover"
        assert by_id["hf:mlx-community/Qwen3-0.6B-4bit"]["role"] == "Lecture naming"
        assert by_id["hf:mlx-community/Qwen3-0.6B-4bit"]["status"] == "In use"
        assert by_id["hf:mlx-community/Qwen3-0.6B-4bit"]["can_remove"]
        assert not by_id["hf:mlx-community/Qwen3-0.6B-4bit"]["complete"]   # 4000 bytes are no model
        assert "hf:intfloat/multilingual-e5-small" not in by_id
        try:
            remove_model("draft:v2")
            raise AssertionError("removed the draft in use")
        except PermissionError:
            pass
        after = remove_model("draft:v3")
        assert not (fluid / "parakeet-tdt-0.6b-v3").exists()
        assert all(it["id"] != "draft:v3" for it in after["items"])
        pruned = prune_unused()
        assert (fluid / "parakeet-tdt-0.6b-v2").exists()
        assert (fluid / "speaker-diarization").exists()
        assert qwen.exists()
        assert namer.exists()
        assert not cohere.exists()
        assert not leftover.exists()
        assert other.exists()
        assert all(stranger.exists() for stranger in strangers), "unused models of another program were removed"
        assert pruned["unused_bytes"] == 0
        after_namer = remove_model("hf:mlx-community/Qwen3-0.6B-4bit")
        assert not namer.exists()
        assert all(it["id"] != "hf:mlx-community/Qwen3-0.6B-4bit" for it in after_namer["items"])
        host_inv = inventory(host="gpu.local")
        assert next(it for it in host_inv["items"] if it["id"].endswith("Qwen3-ASR-1.7B-8bit"))["can_remove"]
    finally:
        for k, v in saved_inv.items():
            if v is None:
                env.pop(k, None)
            else:
                env[k] = v
        _catalog = None
        fast_id = accurate_id = running_fast = None
        warnings = []


# What FluidAudio reads of its models that Lectern downloads itself: folder -> (repository, files and Core ML bundles).
_PARAKEET_V3 = ("Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc", "parakeet_vocab.json")
CTC_DIR = "parakeet-ctc-110m-coreml"   # with a class's word list, FluidAudio looks for its words with this one
NEMOTRON_DIR, NEMOTRON_SUB = "nemotron-3-diarization", "monolithic/v2"
FLUID_FILES = {
    "parakeet-tdt-0.6b-v2": ("FluidInference/parakeet-tdt-0.6b-v2-coreml", (
        "Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecision.mlmodelc", "parakeet_vocab.json")),
    "parakeet-tdt-0.6b-v3": ("FluidInference/parakeet-tdt-0.6b-v3-coreml", _PARAKEET_V3),
    "parakeet-ultra": ("FluidInference/parakeet-ultra-coreml", _PARAKEET_V3),
    "parakeet-redux": ("FluidInference/parakeet-redux-coreml", _PARAKEET_V3),
    "parakeet-tdt-ctc-110m": ("FluidInference/parakeet-tdt-ctc-110m-coreml", (
        "Preprocessor.mlmodelc", "Decoder.mlmodelc", "JointDecision.mlmodelc", "parakeet_vocab.json")),
    CTC_DIR: ("FluidInference/parakeet-ctc-110m-coreml", (
        "MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "vocab.json", "tokenizer.json")),
    NEMOTRON_DIR: ("FluidInference/nemotron-3-diarization-coreml", (
        f"{NEMOTRON_SUB}/Nemotron3Diarizer_offline.mlmodelc", "learnable_sil_emb.bin")),
}


def fluid_ready(folder: str) -> bool:
    """Every file FluidAudio will look for is there, and nothing of a download that was stopped. It judges the same way."""
    root = fluidaudio_models_dir() / folder

    def whole(name: str) -> bool:
        path = root / name
        if not name.endswith(".mlmodelc"):
            return path.is_file() and path.stat().st_size > 0
        return (all((path / part).is_file() and (path / part).stat().st_size for part in ("coremldata.bin", "model.mil", "weights/weight.bin"))
                and not any(path.rglob("*.partial")))
    try:
        return not (root / DOWNLOADING).exists() and all(whole(name) for name in FLUID_FILES[folder][1])
    except OSError:
        return False


def fluid_megabytes(folder: str) -> int:
    """About what a download of it takes: from the catalogue for a draft model, and for the others as much as the larger one."""
    return next((spec["disk_mb"] for name, spec in _table("fast").items() if FAST_DIRS.get(name) == folder), 210)


COHERE_FAST = {
    "cohere-nano": ("2.0-nano", "q8", "cohere_decoder_cache_external_v5_int8.mlmodelc"),
    "cohere2": ("2.0", "f16", "cohere_decoder_cache_external_v5.mlmodelc"),
}
COHERE_NEEDED = (
    "cohere_encoder_v3.mlmodelc",
    "cohere_cross_kv.mlmodelc",
    "vocab.json",
    "cohere_alignment_head.mlmodelc",
    "alignment_tokenizer.json",
)


# What intel_engine.py reads, .onnx or .gguf: folder -> {file: (where it is on Hugging Face, its size, its SHA-256)}. Each address names one
# state of its repository, so what arrives is what was tested.
_PARAKEET = "csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/resolve/c71fb9dd741f3f98f5149db796c59affd29341f3/"
ONNX_FILES = {
    "parakeet-tdt-0.6b-v2": {
        "encoder.int8.onnx": (_PARAKEET + "encoder.int8.onnx", 652_282_309,
                              "928beda4b0aeebed5f577a60d7047a798228073fc3d32782ed3e7526f5760353"),
        "decoder.int8.onnx": (_PARAKEET + "decoder.int8.onnx", 7_257_753,
                              "4d097bae3bac5c96018d5293ba39f1b657296102b142affda40378f38b020f41"),
        "joiner.int8.onnx": (_PARAKEET + "joiner.int8.onnx", 1_739_080,
                             "77a29f3e5ac7d37074e0af465391b80f314015d5b97f0f90c6c7767f1d56f428"),
        "tokens.txt": (_PARAKEET + "tokens.txt", 9_384,
                       "ec182b70dd42113aff6c5372c75cac58c952443eb22322f57bbd7f53977d497d"),
    },
    "speaker-diarization": {
        "segmentation.onnx": ("csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/9403a6902bb58e3d5ae8c7e77c3422de279db2e0/model.onnx",
                              5_992_913, "220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079"),
        "embedding.onnx": ("csukuangfj/speaker-embedding-models/resolve/7829dca2f727a909e19d85983779c16db91a8f98/wespeaker_en_voxceleb_resnet34_LM.onnx",
                           26_530_589, "ce2c5db3fb2c438f1d58de35577c951bc27ea0d41ef74968de4a480a1a59e39b"),
    },
}


_ULTRA = "csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-ultra-int8/resolve/4b0343cafa24552cee726dedd0c36d7aaf97d87d/"
ONNX_FILES["parakeet-ultra"] = {
    "encoder.int8.onnx": (_ULTRA + "encoder.int8.onnx", 653_312_951, "11c856ea0e80397aeff33bdb14ff80e7adf67d331da1797626a9c57b16aa1250"),
    "decoder.int8.onnx": (_ULTRA + "decoder.int8.onnx", 11_845_274, "1fab98fe6c12aded87d2da66272cc9e148d0a0044ce3850a12fe56302ec4a922"),
    "joiner.int8.onnx": (_ULTRA + "joiner.int8.onnx", 6_355_277, "8a71aaccfdba3d451775507a889afd2257d2e754463fd81095a8c8f290f924c2"),
    "tokens.txt": (_ULTRA + "tokens.txt", 93_939, "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d"),
}
# For transcribe.cpp, which intel_engine.py uses for a .gguf.
ONNX_FILES["cohere-transcribe-2.0-nano"] = {
    "cohere-transcribe-2.0-nano-Q8_0.gguf": (
        "handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/e964315c3683c5c767418452ccce0819f455ac11/cohere-transcribe-2.0-nano-Q8_0.gguf",
        527_797_280, "2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89"),
}
if osdep.WINDOWS:   # of the same lectures the ONNX file above got 24.1% of the words wrong, and this one 17.3%
    ONNX_FILES["parakeet-tdt-0.6b-v2"] = {
        "parakeet-tdt-0.6b-v2-Q8_0.gguf": (
            "handy-computer/parakeet-tdt-0.6b-v2-gguf/resolve/58239cf6d0ecb0af921e7936c1e5e0a8dba91dbb/parakeet-tdt-0.6b-v2-Q8_0.gguf",
            729_574_912, "f0d0e99cebb6d3b83f1f7069b82b5d3c2e39a54545b0da039cb4bafd9c4e5caa"),
    }
# The accurate models as Windows fetches them: repository -> (its state, {file: (size, SHA-256)}). huggingface_hub needs symbolic links
# there, which Windows gives to administrators only, and would keep every file twice.
_COHERE_SMALL = {
    "alignment_tokenizer/tokenizer.json": (1_639_617, "f8cc0473d6eddf38289a2084c3a12bbf211911ff95819fe5f3ee43c113bb1587"),
    "alignment_tokenizer/tokenizer_config.json": (269, "0c661b8af99274bf302673793b8e85ae90050d330a8be42cf121f61c64c75f68"),
    "chat_template.jinja": (1_921, "54a355aeca36937a3152140f93316847497717c68bdcbd534ec0db154812746c"),
    "generation_config.json": (250, "66f1c7bee7c16a0ec29b660a9c178693aa3aebc527b5b49491eae5485f947bf4"),
    "processor_config.json": (1_187, "c6b8badb39b4621af0348edf9c2fca088ff178d8b6e664933c5023ced493b773"),
    "special_tokens_map.json": (4_086, "d385b32b139031cd70ae6d5010b6ad47803e4e5e672418a8e2a10353eddb09bf"),
    "tokenizer.json": (1_816_684, "e1d0e811976d86979b8d4320d26b52c626b45588b1d9bb39846613bdb054fee5"),
    "tokenizer_config.json": (4_238, "9acb489676f6933e83f121cb0974d1f055b283dca5b7bf7c99cc647c7942abc3"),
}
HUB_FILES = {
    "handy-computer/cohere-transcribe-2.0-gguf": ("c5ee570b152bafdede71a08da15a10526d889209", {
        "cohere-transcribe-2.0-Q8_0.gguf": (2_352_361_856, "5541edf296d1c2eac72aa299d653ad750dc1161c8986e1a3df560c3f1507d9ca")}),
    "CohereLabs/cohere-transcribe-2.0": ("e7a14c47621a0b2f905fe22e42f601ac0e218201", {
        **_COHERE_SMALL, "config.json": (1_938, "ef82fbeab78cb16d616784ca68a0b718c1fefde75bb22de1703fb7a9fa006a68"),
        "model.safetensors": (4_294_823_566, "fa297096a0ca09110b7d21c89a8987ed5e8bfbd377809221dd45f0da11319e30")}),
    "CohereLabs/cohere-transcribe-2.0-nano": ("d99838e261282b5198596c33d7a106ca66230ff0", {
        **_COHERE_SMALL, "config.json": (1_936, "257e3681520efc671c34dc065cb04efdb93cb0688ace7654ea2662e5ee506d95"),
        "model.safetensors": (912_147_414, "4b59b6cec716eb988ac7e2e519293d42c5ddd6c615f58914849508f6d2bedc14")}),
}


HUB_FILES["unsloth/Qwen3-0.6B-GGUF"] = ("50968a4468ef4233ed78cd7c3de230dd1d61a56b", {   # names lectures, see namer.py
    "Qwen3-0.6B-Q4_K_M.gguf": (396_705_472, "ac2d97712095a558e31573f62f466a3f9d93990898b0ec79d7c974c1780d524a")})
# The program that runs it: llama.cpp's own build for any x64 processor, the one of its release 1.2.0.
LLAMA_BUILD = "b13368"
LLAMA_URL = f"https://github.com/ggml-org/llama.cpp/releases/download/{LLAMA_BUILD}/llama-{LLAMA_BUILD}-bin-win-cpu-x64.zip"
LLAMA_SIZE, LLAMA_SHA = 27_446_602, "6ddc1b22f4d41c191097cb1474e6ccc64d76f006c2b178cb04c61e64cddc103f"
# Of its many programs, what the two that are used need. ggml picks the ggml-cpu DLL that fits the processor.
LLAMA_KEEP = ("llama-completion.exe", "llama-completion-impl.dll", "llama-tokenize.exe", "llama-common.dll", "llama.dll", "ggml.dll",
              "ggml-base.dll", "ggml-cpu-*.dll", "libomp.dll", "LICENSE*")


def llama_root() -> Path:
    return fluidaudio_models_dir() / "llama.cpp"


def llama_dir() -> Path:
    return llama_root() / LLAMA_BUILD


def llama_ready() -> bool:
    return (llama_dir() / "llama-completion.exe").is_file()   # the folder gets its name only when everything is in it


def fetch_llama() -> None:
    import transcribe_meetings as tm
    archive, part = llama_root() / f"llama-{LLAMA_BUILD}.zip", llama_root() / f"{LLAMA_BUILD}.part"
    tm._hf_download(LLAMA_URL, archive, LLAMA_SIZE, LLAMA_SHA)
    shutil.rmtree(part, ignore_errors=True)
    part.mkdir()
    with zipfile.ZipFile(archive) as z:
        for name in z.namelist():
            if "/" not in name and "\\" not in name and any(fnmatch.fnmatch(name, keep) for keep in LLAMA_KEEP):
                z.extract(name, part)
    shutil.rmtree(llama_dir(), ignore_errors=True)
    osdep.replace(part, llama_dir())
    archive.unlink()
    for old in llama_root().iterdir():   # of an earlier version of Lectern
        if old != llama_dir():
            shutil.rmtree(old) if old.is_dir() else old.unlink()


def download_pc_namer() -> None:
    """Windows' naming model and its program. Only ever because the user asked for them."""
    repo = text_repo()
    with download_lock(hf_hub_dir() / ".locks" / hf_repo_dir(repo).name):
        if not hf_snapshot_complete(repo):
            fetch_hub_model(repo)
        if not llama_ready():
            fetch_llama()


def hub_snapshot(repo: str) -> Path:
    return hf_repo_dir(repo) / "snapshots" / HUB_FILES[repo][0]


def fetch_hub_model(repo: str) -> None:
    """One of HUB_FILES into the folder where transformers looks for it. A file is there whole, or is a .part."""
    import transcribe_meetings as tm
    state, files = HUB_FILES[repo]
    for name, (size, sha) in files.items():
        tm._hf_download(f"https://huggingface.co/{repo}/resolve/{state}/{name}", hub_snapshot(repo) / name, size, sha)
    ref = hf_repo_dir(repo) / "refs/main"
    ref.parent.mkdir(parents=True, exist_ok=True)
    ref.write_text(state)


def onnx_dir(folder: str) -> Path:
    """Beside the Core ML files of the same model, which a Mac that was moved from Apple Silicon can have."""
    return fluidaudio_models_dir() / folder / "onnx"


def onnx_ready(folder: str) -> bool:
    """Every file is there in its full length, and no download was stopped halfway."""
    dest, files = onnx_dir(folder), ONNX_FILES.get(folder) or {}
    try:
        return bool(files) and not (dest / DOWNLOADING).exists() and all((dest / name).stat().st_size == size for name, (_, size, _) in files.items())
    except OSError:
        return False


def onnx_model(folder: str) -> Path:
    """The folder with these models, downloaded on first use."""
    import http.client
    import transcribe_meetings as tm
    dest = onnx_dir(folder)
    if onnx_ready(folder):
        return dest
    with download_lock():
        if onnx_ready(folder):  # Set up… finished it while this waited
            return dest
        try:
            dest.mkdir(parents=True, exist_ok=True)
            (dest / DOWNLOADING).touch()
            for name, (where, size, sha) in ONNX_FILES[folder].items():
                tm._hf_download(f"https://huggingface.co/{where}", dest / name, size, sha)
            (dest / DOWNLOADING).unlink()
        except (OSError, ValueError, KeyError, http.client.HTTPException, tm.ModelUnavailable) as e:
            raise tm.ModelUnavailable(f"could not download {folder}: {e}") from e
    return dest


def onnx_damaged(folder: str) -> list[str]:
    """The files of these models that are not what was downloaded, in the right length but with something else in them, as a
    bad disk or a power cut leaves them. They are deleted, so that they are fetched again."""
    import hashlib
    bad = []
    for name, (_, _, sha) in (ONNX_FILES.get(folder) or {}).items():
        file, digest = onnx_dir(folder) / name, hashlib.sha256()
        try:
            with file.open("rb") as f:
                while block := f.read(1 << 20):
                    digest.update(block)
            if digest.hexdigest() == sha:
                continue
        except FileNotFoundError:
            continue
        except OSError as e:
            if e.errno != errno.EIO:   # a part of the disk that can't be read any more. Others say nothing about the file
                continue
        try:
            file.unlink(missing_ok=True)
        except PermissionError:   # Windows, while another run has it open: the next one does this
            continue
        bad.append(name)
    return bad


DOWNLOADING = ".downloading"  # in a draft model's folder from its first file to its last


def cohere_complete(dest: Path, needed: tuple[str, ...] | list[str]) -> bool:
    """Every part is there, and no download was stopped halfway."""
    return all((dest / name).exists() for name in needed) and not (dest / DOWNLOADING).exists()


@contextlib.contextmanager
def download_lock(folder: Path | None = None):
    """One download into a models folder at a time, FluidAudio's unless named. A lecture that ends
    while Set up… is still fetching its model waits for that copy instead of fetching a second one."""
    folder = folder or fluidaudio_models_dir()
    folder.mkdir(parents=True, exist_ok=True)
    with (folder / ".lectern-download.lock").open("w") as lock:
        osdep.lock(lock, wait=True)
        yield


# What `download` exits with, so the app can say what went wrong.
NO_ANSWER, NO_SPACE, GONE = 75, 28, 69
GONE_SAID = "Hugging Face no longer has the version of it that this Lectern uses. An update of Lectern can bring another one."
_child: subprocess.Popen | None = None


def _run_child(cmd: list[str], env: dict | None = None) -> int:
    """Run a downloader that stops when this process is told to (see `_stop`)."""
    global _child
    _child = subprocess.Popen(cmd, env=env)
    try:
        return _child.wait()
    finally:
        _child = None


def _stop(signum, _frame) -> None:
    """The app stops this process when another model is chosen. Without this the child would go on
    fetching gigabytes nobody asked for."""
    if _child:
        _child.terminate()
    raise SystemExit(128 + signum)


def _hf_host_answers() -> bool:
    import urllib.error
    import urllib.request
    try:
        req = urllib.request.Request("https://huggingface.co/api/models/CohereLabs/cohere-transcribe-2.0",
                                     headers={"User-Agent": "Lectern"})
        with urllib.request.urlopen(req, timeout=10) as resp:  # a Wi-Fi sign-in page is not JSON
            return isinstance(json.loads(resp.read()), dict)
    except urllib.error.HTTPError:  # it refuses, or has a problem of its own. More internet would not help.
        return True
    except (OSError, ValueError):
        return False


def _failure_code(error: BaseException) -> int:
    """Why a download stopped: the disk is full, the server can't be reached, or something else."""
    cause: BaseException | None = error
    while cause:
        if isinstance(cause, OSError) and cause.errno == errno.ENOSPC:
            return NO_SPACE
        if getattr(cause, "gone", False):   # ModelGone. This file can know that class by two names
            return GONE
        cause = cause.__cause__
    for folder in (fluidaudio_models_dir(), hf_hub_dir()):
        if folder.is_dir() and shutil.disk_usage(folder).free < 200_000_000:
            return NO_SPACE
    return 1 if _hf_host_answers() else NO_ANSWER


def _drop_unfinished(keep: str | None) -> None:
    """Delete what stopped downloads of the accurate models left, up to 4 GB each. The chosen model's
    own *.part stays, because that download is continued."""
    for spec in _table("accurate").values():
        repo = spec.get(local_backend(spec["id"]))
        if not repo:
            continue
        for path in (hf_repo_dir(repo) / ("snapshots" if osdep.WINDOWS else "blobs")).glob("*/*" if osdep.WINDOWS else "*"):
            mine = path.suffix == ".part" and repo != keep
            # huggingface_hub never continues these. One written to in the last 10 minutes may be in use.
            theirs = path.suffix == ".incomplete" and time.time() - path.lstat().st_mtime > 600
            if mine or theirs:
                path.unlink(missing_ok=True)


BIG_FILE = 50_000_000


def _fetch_weights(repo: str) -> None:
    """Put the big weight files into the hub cache first. snapshot_download starts a file from zero
    when it was cut off; this continues it. It then finds them there and adds the small files."""
    import transcribe_meetings as tm
    blobs = hf_repo_dir(repo) / "blobs"
    state = revision(repo) or "main"
    big = {item["lfs"]["oid"]: item for item in tm._hf_json(f"https://huggingface.co/api/models/{repo}/tree/{state}?recursive=1")
           if (item.get("lfs") or {}).get("oid") and item["size"] > BIG_FILE}
    for part in blobs.glob("*.part"):
        if part.stem not in big:  # of a file that has been replaced since
            part.unlink(missing_ok=True)
    for sha, item in big.items():
        if not (blobs / sha).exists():
            tm._hf_download(f"https://huggingface.co/{repo}/resolve/{state}/{item['path']}", blobs / sha, item["size"], sha)


def fluid_bin() -> Path:
    if os.environ.get("FLUIDAUDIO_BIN"):
        return Path(os.environ["FLUIDAUDIO_BIN"])
    bundled = HERE.parent.parent / "MacOS" / "fluidaudiocli"
    if bundled.is_file():
        return bundled
    return HERE.parent / "vendor/FluidAudio/.build/release/fluidaudiocli"


def _silent_wav(path: Path, seconds: float = 1.0) -> None:
    rate = 16000
    with wave.open(str(path), "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(rate)
        wav.writeframes(b"\x00\x00" * int(rate * seconds))


def fast_ready(model_id: str) -> bool:
    resolved, _warn = resolve_fast(model_id) if model_id in _table("fast") else (model_id, None)
    folder = FAST_DIRS.get(resolved)
    if not folder:
        return False
    if onnx_engine():
        return onnx_ready(folder)
    root = fluidaudio_models_dir() / folder
    spec = COHERE_FAST.get(resolved)
    if spec:
        _kind, sub, decoder = spec
        dest = root / sub
        return cohere_complete(dest, (*COHERE_NEEDED, decoder))
    return fluid_ready(folder)


PYANNOTE_NEEDED = ("Segmentation.mlmodelc", "FBank.mlmodelc", "Embedding.mlmodelc", "PldaRho.mlmodelc",
                   "plda-parameters.json")


def fluid_complete(root: Path, needed: tuple[str, ...] = ()) -> bool:
    """A FluidAudio folder with nothing half-written: a file still arriving is *.partial, and a
    finished Core ML model has its coremldata.bin."""
    if not root.is_dir() or any(not p.with_suffix("").exists() for p in root.rglob("*.partial")):
        return False
    models = [p for p in root.rglob("*.mlmodelc") if p.is_dir()]
    return (bool(models) and all((m / "coremldata.bin").is_file() for m in models)
            and all((root / name).exists() for name in needed))


def diarizer_ready(kind: str) -> bool:
    kind = kind if kind in DIARIZER_DIRS else "pyannote"
    if onnx_engine():
        return onnx_ready(DIARIZER_DIRS["pyannote"][0])
    if kind == "nemotron":
        return fluid_ready(NEMOTRON_DIR)
    return any(fluid_complete(fluidaudio_models_dir() / name, PYANNOTE_NEEDED) for name in DIARIZER_DIRS[kind])


def accurate_mlx_repo(accurate: str) -> str | None:
    if accurate == "off":
        return None
    spec = _table("accurate").get(accurate) or {}
    return _repo(spec, local_backend(accurate))


def hf_snapshot_complete(repo: str) -> bool:
    """The weights are all there, of this Lectern's commit or of another one."""
    if osdep.WINDOWS and repo in HUB_FILES:
        try:
            return (hf_repo_dir(repo) / "refs/main").is_file() and all(
                (hub_snapshot(repo) / name).stat().st_size == size for name, (size, _) in HUB_FILES[repo][1].items())
        except OSError:
            return False
    from accurate_worker import whole_snapshot
    return whole_snapshot(hf_repo_dir(repo), revision(repo)) is not None


def accurate_ready(accurate: str, host: str) -> bool:
    if accurate == "off" or host:
        return True
    repo = accurate_mlx_repo(accurate)
    return bool(repo) and hf_snapshot_complete(repo)


def _download_fast(model_id: str) -> None:
    resolved, warn = resolve_fast(model_id) if model_id in _table("fast") else (model_id, None)
    if warn:
        print(warn)
    if fast_ready(resolved):
        print(f"draft {resolved} already downloaded")
        return
    print(f"downloading draft model {resolved}")
    if onnx_engine():
        onnx_model(FAST_DIRS[resolved])
        return
    if resolved in COHERE_FAST:
        import transcribe_meetings
        transcribe_meetings.cohere_model_dir(COHERE_FAST[resolved][0])
        return
    import transcribe_meetings
    transcribe_meetings.fluid_model(FAST_DIRS[resolved])


def _download_diarizer(kind: str) -> None:
    if diarizer_ready(kind):
        print(f"speaker labels {kind} already downloaded")
        return
    print(f"downloading speaker labels {kind}")
    if onnx_engine():
        onnx_model(DIARIZER_DIRS["pyannote"][0])
        return
    if kind == "nemotron":
        import transcribe_meetings
        transcribe_meetings.fluid_model(NEMOTRON_DIR)
        return
    cli = fluid_bin()
    if not cli.is_file():
        raise FileNotFoundError(f"FluidAudio CLI not found at {cli}")
    with tempfile.TemporaryDirectory() as tmp:
        wav = Path(tmp) / "silence.wav"
        _silent_wav(wav)
        with download_lock():
            _run_child([str(cli), "process", str(wav), "--mode", "offline",
                        "--output", str(Path(tmp) / "diar.json")])
    if not diarizer_ready(kind):
        raise RuntimeError(f"speaker labels {kind} did not download")


def _download_accurate(accurate: str, host: str) -> None:
    """Setup and the overnight pass both fetch this model, so the second one waits for the first."""
    if accurate == "off" or host:
        print("accurate pass model skipped")
        return
    repo = accurate_mlx_repo(accurate)
    if not repo:
        print(f"no accurate model repo for {accurate}")
        return
    if accurate_ready(accurate, host):
        print(f"accurate model {accurate} already downloaded")
        return
    if osdep.WINDOWS:   # needs nothing of the venv, which can be on its way at the same time
        print(f"downloading accurate model {accurate}")
        with download_lock(hf_hub_dir() / ".locks" / hf_repo_dir(repo).name):
            if not accurate_ready(accurate, host):
                fetch_hub_model(repo)
        return
    py = Path(os.environ.get("VENV_PYTHON") or osdep.venv_python(app_support() / "venv"))
    if not py.is_file():
        print(f"accurate model {accurate} waits for the accurate pass tools")
        return
    print(f"downloading accurate model {accurate}")
    with download_lock(hf_hub_dir() / ".locks" / hf_repo_dir(repo).name):
        if not accurate_ready(accurate, host):
            _fetch_weights(repo)
            env = os.environ.copy()
            env["HF_HUB_DISABLE_TELEMETRY"] = "1"
            _run_child([str(py), "-c",
                        "from huggingface_hub import snapshot_download; "
                        f"snapshot_download({repo!r}, revision={revision(repo)!r})"], env)
    if not accurate_ready(accurate, host):
        raise RuntimeError(f"accurate model {accurate} did not download")


def _download_namer() -> None:
    """The small model that names lectures. Without this the first lecture would fetch it while its
    draft is being written. Not having it stops nothing, so a failure here doesn't either."""
    import namer
    try:
        if namer.weights_present():
            for part in (hf_repo_dir(namer.REPO) / "blobs").glob("*.part"):  # the first lecture was faster
                part.unlink(missing_ok=True)
        elif namer.venv_python().exists():
            print("downloading the naming model")
            with download_lock(hf_hub_dir() / ".locks" / hf_repo_dir(namer.REPO).name):
                _fetch_weights(namer.REPO)
            namer.download()
    except Exception as e:
        print(f"naming model: {e}", file=sys.stderr)


def _namer_cut_off() -> bool:
    """Its download was stopped. Someone who removed the model has no such file, and doesn't get it back."""
    import namer
    return any((hf_repo_dir(namer.REPO) / "blobs").glob("*.part"))


def download_status(fast: str | None = None, accurate: str | None = None,
                    diarizer: str | None = None, host: str | None = None,
                    draft_only: bool = False, no_fast: bool = False) -> dict:
    """Which of the current choice's models are already on this Mac."""
    host = accurateHost(host)
    fast_now, acc_now = _choice_ids(fast, accurate, host)
    diarizer = _speaker_model(diarizer)
    missing = []
    fast_ok = fast_ready(fast_now)
    diarizer_ok = diarizer_ready(diarizer)
    accurate_ok = accurate_ready(acc_now, host)
    if not fast_ok and not no_fast:
        missing.append(f"draft:{fast_now}")
    if not diarizer_ok:
        missing.append(f"diarizer:{diarizer}")
    if not draft_only and not accurate_ok:
        missing.append(f"accurate:{acc_now}")
    return {"fast": fast_now, "accurate": acc_now, "diarizer": diarizer,
            "host": host, "fast_ready": fast_ok, "diarizer_ready": diarizer_ok,
            "accurate_ready": accurate_ok, "missing": missing}


def accurate_here() -> bool:
    """The model of the overnight pass is on this Mac. One of someone's own in ACCURATE_MODEL is not in the list, so
    this can't tell: the pass starts, and its worker looks for that model and fetches it."""
    now = download_status()
    return now["accurate_ready"] or accurate_repo(local_backend()) != accurate_mlx_repo(now["accurate"])


def download_models(fast: str | None = None, accurate: str | None = None,
                    diarizer: str | None = None, host: str | None = None,
                    draft_only: bool = False, dry_run: bool = False,
                    overnight_only: bool = False, namer: bool = False, no_fast: bool = False, only_namer: bool = False) -> dict:
    """Fetch the models the current choice needs. Safe to call again. `no_fast`: something else makes the drafts, so only
    the speaker labels are fetched of what a draft needs. `only_namer`: Windows' naming model and nothing else."""
    data = download_status(fast, accurate, diarizer, host, draft_only=draft_only, no_fast=no_fast)
    if only_namer:
        if not dry_run:
            download_pc_namer()
        return data
    if dry_run:
        if data["missing"]:
            print("missing " + ", ".join(data["missing"]))
        else:
            print("models ready")
        return data
    fast_now, acc_now = data["fast"], data["accurate"]
    diarizer, host = data["diarizer"], data["host"]
    if not overnight_only:
        if not no_fast:
            _download_fast(fast_now)
        _download_diarizer(diarizer)
    if not draft_only:  # first of all: the app counts these files as free space
        _drop_unfinished(None if accurate_ready(acc_now, host) else accurate_mlx_repo(acc_now))
    if not onnx_engine() and (namer or (not draft_only and _namer_cut_off())):
        _download_namer()
    if not draft_only:
        _download_accurate(acc_now, host)
    return download_status(fast_now, acc_now, diarizer, host, draft_only=draft_only, no_fast=no_fast)


def recommended_accurate() -> str:
    """The best accurate model this PC's graphics card has room for, or off."""
    return next((i for i in _table("accurate") if i != "off" and not gpu_too_small(i)), "off")


def choices(host: str | None = None) -> dict:
    """What Settings and Set up… offer on this PC, with what fits, what is here and what is chosen."""
    host = accurateHost(host)
    fast_now, acc_now = _choice_ids(None, None, host)
    best = {"fast": (load_catalog() or {}).get("default_fast"), "accurate": recommended_accurate()}
    out: dict = {"gpu": None, "speakers_ready": diarizer_ready(_speaker_model(None)), "fast": [], "accurate": []}
    gpu = osdep.nvidia_gpu()
    if gpu:
        out["gpu"] = {"name": gpu["name"], "memory_gb": gpu["memory_gb"]}
    for kind, now in (("fast", fast_now), ("accurate", acc_now)):
        for spec in _table(kind).values():
            why = "" if kind == "fast" or host else gpu_too_small(spec["id"])
            ready = fast_ready(spec["id"]) if kind == "fast" else spec["id"] == "off" or accurate_ready(spec["id"], "")
            on_card = bool(spec.get("cuda") and not spec.get("cpu") and spec.get("vram_gb"))   # its memory is the card's
            out[kind].append({"id": spec["id"], "name": "Off" if spec["id"] == "off" else spec["name"], "description": spec["blurb"],
                              "download_bytes": spec.get("disk_mb", 0) * 1_000_000, "ready": ready, "fits": not why, "why_not": why,
                              "selected": spec["id"] == now, "recommended": spec["id"] == best[kind],
                              "languages": len(languages_of(kind, spec["id"])), "on_card": on_card,
                              "memory_gb": spec.get("vram_gb" if on_card else "ram_gb", 0)})
    return out


def wanted_files(data: dict, draft_only: bool, overnight_only: bool, no_fast: bool = False, only_namer: bool = False) -> list[tuple[str, Path, int]]:
    """What download_models() will fetch here and what of it is there already: (the model's name, file, size)."""
    files = []
    if only_namer:
        repo, name = text_repo(), _table("text")["qwen3-06b"]["name"]
        files = [(name, hub_snapshot(repo) / file, size) for file, (size, _) in HUB_FILES[repo][1].items()]
        return files + [(name, llama_root() / f"llama-{LLAMA_BUILD}.zip", LLAMA_SIZE)]
    if not overnight_only:
        for name, folder in ((_table("fast").get(data["fast"], {}).get("name", data["fast"]), FAST_DIRS.get(data["fast"], "")),
                             ("Speaker labels", DIARIZER_DIRS["pyannote"][0])):
            if no_fast and folder != DIARIZER_DIRS["pyannote"][0]:
                continue
            files += [(name, onnx_dir(folder) / file, size) for file, (_, size, _) in (ONNX_FILES.get(folder) or {}).items()]
    repo = None if draft_only or data["host"] else accurate_mlx_repo(data["accurate"])
    if repo in HUB_FILES:
        files += [(_table("accurate")[data["accurate"]]["name"], hub_snapshot(repo) / file, size) for file, (size, _) in HUB_FILES[repo][1].items()]
    return files


def download_telling(fast: str | None, accurate: str | None, host: str | None, draft_only: bool, overnight_only: bool,
                     no_fast: bool = False, only_namer: bool = False) -> int:
    """`download --progress`: JSON lines on standard output, for the app's progress bar. Everything else goes to standard error."""
    out, sys.stdout = sys.stdout, sys.stderr
    tell = lambda said: print(json.dumps(said, ensure_ascii=False), file=out, flush=True)
    over = threading.Event()
    files = wanted_files(download_status(fast, accurate, None, host), draft_only, overnight_only, no_fast, only_namer)

    def there(path: Path, size: int) -> int:
        if path.suffix == ".zip" and llama_ready():   # unpacked and gone
            return size
        for name in (path, path.with_name(f"{path.name}.part")):
            with contextlib.suppress(OSError):
                return min(size, name.stat().st_size)   # of the file, not of its folder's list, which Windows updates late
        return 0

    def watch() -> None:
        last = None
        while True:
            last_time = over.wait(0.5)
            have = [there(path, size) for _, path, size in files]
            now = next((name for (name, _, size), got in zip(files, have) if got < size), files[-1][0] if files else "")
            said = {"what": now, "done": sum(have), "total": sum(size for *_, size in files)}
            if said != last:
                tell(said)
            last = said
            if last_time:
                return
    watcher = threading.Thread(target=watch, daemon=True)
    watcher.start()
    try:
        download_models(fast, accurate, None, host, draft_only=draft_only, overnight_only=overnight_only, no_fast=no_fast, only_namer=only_namer)
        end: dict = {"finished": True}
    except Exception as e:
        print(f"models: {e}", file=sys.stderr)
        code = _failure_code(e)
        end = {"error": {NO_SPACE: "There is not enough room on the disk.", NO_ANSWER: "The download server can't be reached. Is this PC online?",
                         GONE: "A model can't be downloaded: " + GONE_SAID}
               .get(code, "The download did not work. Details are in the log."), "code": code}
    finally:
        over.set()
        watcher.join(5)
        sys.stdout = out
    print(json.dumps(end, ensure_ascii=False), flush=True)
    return end.get("code", 0)


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv == ["check"]:
        check()
        print("models: OK")
        return 0
    cmd = argv[0]
    flags = argv[1:]

    def take(name: str) -> str | None:
        if name in flags:
            i = flags.index(name)
            if i + 1 >= len(flags):
                raise SystemExit(f"{name} needs a value")
            value = flags[i + 1]
            del flags[i:i + 2]
            return value
        return None

    def flag(name: str) -> bool:
        there = name in flags
        if there:
            flags.remove(name)
        return there

    as_json, dry_run, namer, progress = flag("--json"), flag("--dry-run"), flag("--namer"), flag("--progress")
    draft_only, overnight_only, no_fast, only_namer = flag("--draft"), flag("--overnight"), flag("--no-fast"), flag("--only-namer")
    if only_namer and not (osdep.WINDOWS and namer):
        raise SystemExit("--only-namer goes with --namer, on Windows")
    fast = take("--fast")
    accurate = take("--accurate")
    diarizer = take("--diarizer")
    host = take("--host")
    if cmd == "choices":
        print(json.dumps(choices(host), ensure_ascii=False, indent=None if as_json else 1))
        return 0
    if cmd == "download" and flags:   # the draft model can be named without --fast
        fast = fast or flags.pop(0)
        if flags or fast not in _table("fast"):
            raise SystemExit(f"download does not know {' '.join([fast, *flags])}")
    if cmd == "download" and progress:
        if not onnx_engine():
            raise SystemExit("--progress is for the engine of Windows and Intel Macs")
        return download_telling(fast, accurate, host, draft_only, overnight_only, no_fast, only_namer)
    if cmd == "download":
        signal.signal(signal.SIGTERM, _stop)
        try:
            data = download_models(fast, accurate, diarizer, host, draft_only=draft_only, dry_run=dry_run,
                                   overnight_only=overnight_only, namer=namer, no_fast=no_fast, only_namer=only_namer)
        except Exception as e:
            print(f"models: {e}", file=sys.stderr)
            return _failure_code(e)
        if as_json:
            print(json.dumps(data))
        return 0
    if cmd == "status":
        data = download_status(fast, accurate, diarizer, host, draft_only=draft_only, no_fast=no_fast)
        if as_json:
            print(json.dumps(data))
        elif data["missing"]:
            print("missing " + ", ".join(data["missing"]))
        else:
            print("models ready")
        return 0
    if cmd == "inventory":
        data = inventory(fast, accurate, diarizer, host)
        if as_json:
            print(json.dumps(data))
        else:
            if not data["items"]:
                print("No models downloaded.")
            for it in data["items"]:
                print(f"{it['size']:>8}  {it['status']:<8}  {it['role']:<16}  {it['name']}")
            print(f"{data['total']} downloaded, {data['unused']} unused")
        return 0
    if cmd == "remove":
        if not flags:
            raise SystemExit("remove needs a model id")
        data = remove_model(flags[0], fast, accurate, diarizer, host)
        print(json.dumps(data) if as_json else f"removed {flags[0]}")
        return 0
    if cmd == "prune":
        data = prune_unused(fast, accurate, diarizer, host)
        print(json.dumps(data) if as_json else f"{data['total']} still downloaded")
        return 0
    raise SystemExit("usage: models.py [check|choices|inventory|download [ID]|status|remove ID|prune] [--json] [--progress] [--draft|--overnight] [--no-fast] [--namer [--only-namer]] [--dry-run] [--fast ID] [--accurate ID] [--diarizer NAME] [--host NAME]")


if __name__ == "__main__":
    osdep.begin()
    try:
        raise SystemExit(main())
    except (FileNotFoundError, PermissionError, ValueError) as e:
        print(e, file=sys.stderr)
        raise SystemExit(1)
