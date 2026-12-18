#!/usr/bin/env python3
"""Which speech models the pipeline runs, sized to the machine.

Lectern writes the choice to
~/Library/Application Support/Lectern/models.json
({"fast": "v2", "accurate": "qwen17-8bit"}). The next run of this pipeline
reads it. MODEL_FAST and MODEL_ACCURATE override that file for one run.
With no file, the fast draft stays on ASR_MODEL (default v2) and the accurate
pass stays on ACCURATE_MODEL (default Qwen3-ASR 1.7B 8-bit on the Mac,
Qwen3-ASR 1.7B bf16 on a GPU host).

The catalogue is models.json, next to this file. The same file feeds the
status window, so the names there and the repos here cannot drift.
"""

import json
import os
import platform
import re
from pathlib import Path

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
    return _catalog or None


def _table(kind: str) -> dict[str, dict]:
    cat = load_catalog() or {}
    return {m["id"]: m for m in cat.get(kind, []) if isinstance(m, dict) and m.get("id")}


def macos_major() -> int:
    ver = platform.mac_ver()[0]
    try:
        return int(ver.split(".")[0])
    except (ValueError, IndexError):
        return 99


def activate() -> None:
    """Read the choice file and the one-run overrides. Safe to call again."""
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
        if file_value and file_value not in table and not env_value:
            warnings.append(f"unknown {key} model {file_value!r} in {path.name}; keeping the current one")
        value = env_value or (file_value if file_value in table else None)
        if value:
            chosen[key] = value

    fast_id = chosen.get("fast")
    accurate_id = chosen.get("accurate")
    running_fast = None
    if fast_id:
        running_fast, warn = resolve_fast(fast_id)
        if warn:
            warnings.append(warn)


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

    No saved choice: the historical default, with ACCURATE_MODEL winning if set.
    A saved choice wins over ACCURATE_MODEL. On cuda, 4-bit and 8-bit 1.7B are
    the same full-precision repo: the GPU host has no quantized Qwen build here.
    """
    if accurate_id == "off":
        return None
    if accurate_id:
        spec = _table("accurate").get(accurate_id) or {}
        return _repo(spec, "cuda" if backend == "cuda" else "mlx")
    env = os.environ.get("ACCURATE_MODEL")
    if env and SAFE_REPO.fullmatch(env):
        return env
    if backend == "cuda":
        return "Qwen/Qwen3-ASR-1.7B"
    return "mlx-community/Qwen3-ASR-1.7B-8bit"


def fast_name() -> str | None:
    if not running_fast:
        return None
    return (_table("fast").get(running_fast) or {}).get("name")


def accurate_name() -> str | None:
    if not accurate_id or accurate_id == "off":
        return None
    return (_table("accurate").get(accurate_id) or {}).get("name")


def check() -> None:
    """Catalogue and choice resolution. Raises AssertionError on failure."""
    global _catalog, fast_id, accurate_id, running_fast, warnings
    _catalog = None
    cat = load_catalog()
    assert cat, "models.json did not load"
    fast = _table("fast")
    acc = _table("accurate")
    assert cat["default_fast"] in fast and cat["default_accurate"] in acc
    assert set(fast) >= {"v2", "v3", "ultra", "redux", "110m"}
    for spec in list(fast.values()) + list(acc.values()):
        assert spec.get("for"), spec["id"]
    levels = cat["levels"]
    assert {lv["id"] for lv in levels} == {"8", "16", "24", "gpu8", "gpu4"}
    for lv in levels:
        assert lv["fast"] in fast and lv["accurate"] in acc, lv["id"]
    for spec in list(fast.values()) + list(acc.values()):
        for key in ("mlx", "cuda"):
            repo = spec.get(key)
            if repo:
                assert SAFE_REPO.fullmatch(repo), repo
    assert acc["qwen17-4bit"]["cuda"] == acc["qwen17-8bit"]["cuda"] == acc["qwen17"]["cuda"]
    assert acc["qwen06-4bit"]["cuda"] == acc["qwen06"]["cuda"]
    assert not acc["off"].get("mlx")
    assert resolve_fast("redux", macos=14)[0] == "v3"
    assert resolve_fast("redux", macos=15)[0] == "redux"
    assert resolve_fast("v2", macos=14) == ("v2", None)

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


if __name__ == "__main__":
    check()
    print("models: OK")
