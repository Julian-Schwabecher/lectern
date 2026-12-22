"""What the stand-ins in bin/ share: each one writes down how it was called and answers from its plan.

    calls/<tool>.jsonl   one line per call, read by Box.calls()
    plans/<tool>.json    what to answer, written by Box.plan()
"""
import fcntl
import json
import os
import sys
from pathlib import Path


def called(tool: str, stdin=None) -> int:
    """Note this call. Returns how many came before it."""
    folder = Path(os.environ["BED_CALLS"])
    keep = {k: v for k, v in os.environ.items() if k.startswith(("ACCURATE_", "ANTHROPIC_", "MODEL_"))}
    with open(folder / (tool + ".jsonl"), "a+", encoding="utf-8") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        f.seek(0)
        before = sum(1 for _ in f)
        f.write(json.dumps({"argv": sys.argv[1:], "stdin": stdin, "env": keep, "cwd": os.getcwd(), "group": os.getpgrp()}) + "\n")
    return before


def plan(tool: str, default=None):
    path = Path(os.environ["BED_PLANS"]) / (tool + ".json")
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else default
