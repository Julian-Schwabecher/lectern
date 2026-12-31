"""Runs a script of the pipeline with a compiled copy that is kept: quick_start.py FOLDER SCRIPT [ARGUMENT...]

Python compiles the script it is started with every time, and Lectern's scripts keep it from writing compiled files beside
them, which would break the app's signature. For transcribe_meetings.py that is most of the wait when a speaker is renamed.
The app starts it through this file for what somebody waits for, with a FOLDER in Library/Caches. Python compares each copy
with the time and size of its script, so an update makes new ones. Without the folder it only takes longer.
"""
import sys
from importlib.machinery import SourceFileLoader
from importlib.util import cache_from_source
from pathlib import Path


def written(script: Path):
    try:
        return Path(cache_from_source(str(script))).stat().st_mtime_ns
    except OSError:
        return None


def keep_modules(folder: Path, all_of_them: bool) -> None:
    """The scripts turn compiled files off before they import each other, so those are written at the end."""
    sys.dont_write_bytecode = False
    for name, module in list(sys.modules.items()):
        file = getattr(module, "__file__", None)
        if name != "__main__" and file and Path(file).parent == folder and (all_of_them or written(Path(file)) is None):
            try:
                SourceFileLoader(name, file).get_code(name)
            except Exception:  # an update has just replaced it, say. The work is done, and only the next start is slower
                pass


def run(cache: str, script: Path) -> None:
    may_write = not sys.dont_write_bytecode
    sys.pycache_prefix = cache
    before = written(script)
    code = SourceFileLoader("__main__", str(script)).get_code("__main__")
    new = written(script) != before
    sys.argv = sys.argv[2:]
    sys.path[0] = str(script.parent)
    main = sys.modules["__main__"].__dict__
    main.update(__file__=str(script), __doc__=None)
    try:
        exec(code, main)
    finally:
        if may_write:
            keep_modules(script.parent, new)


if __name__ == "__main__":
    run(sys.argv[1], Path(sys.argv[2]))
