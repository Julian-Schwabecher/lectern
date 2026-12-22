"""app/selftest.sh: the app's own checks. Its parts run side by side, each in its own sandbox."""
import os
import re
import time
from contextlib import nullcontext

from bed import APP, RUN, Box, alone, case, expect, photo_reader, row

SCRIPT = APP / "selftest.sh"


def written() -> dict[str, int]:
    """How many checks each part of the script makes, counted in its text."""
    count: dict[str, int] = {}
    part = ""
    for line in SCRIPT.read_text().splitlines():
        if line.startswith("if part "):
            part = line.split()[2].rstrip(";")
            count[part] = 0
        elif line.startswith("fi  # part "):
            part = ""
        elif re.match(r"\s*check ", line):
            expect(part, f"a check is outside every part, so the bed never runs it: {line[:80]}")
            count[part] += 1
    return count


def checks(box: Box, part: str) -> list[dict]:
    (box.root / "tmp").mkdir(exist_ok=True)
    binary, reader = photo_reader() if part == "photo" else (box.binary, {})
    # The script sets its own folders. What it does not set falls back to the sandbox's home, not to this one.
    own = {k: None for k in ("MEETINGS_DIR", "WORK_DIR", "CACHES_DIR", "LAUNCH_AGENTS_DIR", "WATCHDOG", "LECTERN_SUPPORT",
                             "SETUP_FILE", "NAMING_CONFIG", "MODEL_CONFIG", "MODEL_CATALOG", "CLOUD_CLIENTS", "CANVAS_FILE",
                             "CANVAS_TOKEN_FILE", "GOOGLE_CALENDAR_MCP_DIR", "FLUIDAUDIO_MODELS", "HUGGINGFACE_HUB_CACHE",
                             "TRANSCRIBER", "FLUIDAUDIO_BIN", "VENV_PYTHON", "CLAUDE_BIN", "EMBED_BIN", "NAMER", "LIVE_DRAFT")}
    if not os.environ.get("CI"):
        own["LECTERN_TEST_CAPTURE"] = "0"   # what plays on this Mac is recorded only on a cloud Mac
    # One of the controls is the global shortcut, and only one app on the Mac can have it.
    with alone("shortcut") if part == "controls" else nullcontext():
        started = time.monotonic()
        done = box.run(["/bin/zsh", "-f", RUN.selftest or SCRIPT, part], ok=None,
                       env={**own, **reader, "LECTERN_BIN": binary, "TMPDIR": box.root / "tmp"})
    ms = int((time.monotonic() - started) * 1000)
    rows, seen = [], {}
    for line in done.stdout.splitlines():
        if line[:5] in ("ok   ", "FAIL "):
            text = line[5:]
            # The id comes from what the check says, so adding a check does not rename the others.
            slug = re.sub(r"[^a-z0-9]+", "-", text.split(": expected «")[0].lower()).strip("-")[:90]
            seen[slug] = seen.get(slug, 0) + 1
            rows.append(row(f"selftest-{slug}" + (f"-{seen[slug]}" if seen[slug] > 1 else ""), "selftest",
                            "ok" if line[0] == "o" else "fail", text, 0, part=f"selftest-{part}"))
    want = written()[part]
    complete = len(rows) == want and done.returncode == (1 if any(r["status"] == "fail" for r in rows) else 0)
    rows.append(row(f"selftest-{part}", "selftest", "ok" if complete else "fail",
                    f"all {want} checks ran" if complete else
                    f"{len(rows)} of {want} checks ran, exit {done.returncode}: {done.stderr.strip()[-300:]}", ms))
    return rows


for name in written():
    case("selftest", name, args=(name,), timeout=240)(checks)
