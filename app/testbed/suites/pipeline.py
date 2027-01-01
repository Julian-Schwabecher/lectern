"""The self-tests the pipeline's own modules carry. Each prints OK as its last line."""
from bed import ENGINE, RUN, TESTDATA, Box, case, expect, same

SELF_TESTS = {
    "json": ("transcribe_meetings.py", "--selftest-json"),
    "index": ("transcribe_meetings.py", "--selftest-index"),
    "live": ("transcribe_meetings.py", "--selftest-live"),
    "accurate": ("transcribe_meetings.py", "--selftest-accurate"),
    "redo": ("transcribe_meetings.py", "--selftest-redo"),
    "worker": ("accurate_worker.py", "--selftest"),
    "publish": ("transcribe_meetings.py", "--selftest-publish"),
    "capture": ("transcribe_meetings.py", "--selftest-capture"),
    "slides": ("transcribe_meetings.py", "--selftest-slides"),
    "chapters": ("transcribe_meetings.py", "--selftest-chapters"),
    "confidence": ("transcribe_meetings.py", "--selftest-confidence"),
    "backfill": ("transcribe_meetings.py", "--selftest-backfill-words"),
    "acoustics": ("transcribe_meetings.py", "--selftest-acoustics"),
    "transfer": ("transcribe_meetings.py", "--selftest-transfer"),
    "questions": ("transcribe_meetings.py", "--selftest-questions"),
    "math": ("transcribe_meetings.py", "--selftest-math"),
    "namer-rules": ("transcribe_meetings.py", "--selftest-namer"),
    "split": ("transcribe_meetings.py", "--selftest-split"),
    "semantic": ("transcribe_meetings.py", "--selftest-semantic"),
    "namer": ("namer.py", "--selftest"),
    "naming": ("naming.py", "--selftest"),
    "math-latex": ("math_latex.py", "--selftest"),
    "languages": ("languages.py", "--selftest"),
    "corrections": ("corrections.py", "--selftest"),
    "cloud": ("cloud_clients.py", "--selftest"),
    "import-transfer": ("import_transfer.py", "--selftest"),
    "schema": (str(TESTDATA / "check_transcript.py"),),
}


def self_test(box: Box, script: str, *flags: str):
    done = box.run([RUN.python, ENGINE / script, *flags], timeout=180)
    lines = done.stdout.strip().splitlines()
    expect(lines, "it printed nothing")
    # "NOT OK" and "OK, 2 skipped" are not OK.
    same(lines[-1], "OK", "the last line")


for name, command in SELF_TESTS.items():
    case("pipeline", name, args=command, timeout=180)(self_test)


@case("pipeline", "models-dry")
def models_dry(box: Box):
    "Asked what it would download into an empty cache, it names the draft model and the diarizer, and downloads nothing."
    done = box.run([RUN.python, ENGINE / "models.py", "download", "--draft", "--dry-run", "--fast", "cohere-nano",
                    "--accurate", "cohere2", "--diarizer", "pyannote"])
    same(done.stdout.strip(), "missing draft:cohere-nano, diarizer:pyannote", "missing models")
    same(box.files(box.root / "fluid-models") if (box.root / "fluid-models").exists() else [], [], "downloaded files")


@case("pipeline", "python39")
def python39(box: Box):
    "Every pipeline module still imports on the system Python, which install checks and self-tests use."
    modules = ["accurate_worker", "cloud_clients", "import_transfer", "intel_engine", "math_latex", "models", "namer", "naming",
               "notes", "osdep", "runtime", "slides", "transcribe_meetings"]
    same(box.python(f"import importlib\nout([m for m in {modules!r} if not importlib.import_module(m)])",
                    python="/usr/bin/python3"), [], "modules that did not import")
