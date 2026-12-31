"""What an update needs of the installed app: its own files, as they were signed."""
from bed import RUN, Box, case, clone_app, same
from suites.fastpass import CALC, REC, TALK, drop, tree


@case("updates", "app-unchanged", timeout=120)
def app_unchanged(box: Box):
    "The agents and the app run Python from inside the app, and it writes nothing there: the signature stays valid."
    app = clone_app(box.root / "app", source=RUN.binary.parents[2]).parents[2]
    own = app / "Contents/Resources/Pipeline"
    # The rest of the bed keeps Python from writing compiled files. The agents of an installed Lectern don't.
    env = {"PYTHONDONTWRITEBYTECODE": None, "CLASSIFIER": "rules", "NOTES": "0", "EMBED_BIN": "/usr/bin/false"}
    box.plan("fluidaudiocli", {"text": TALK})
    box.write("meetings/Vocab/Calculus.txt", CALC)
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    drop(box)
    # Apple's Python, which runs the bed where Lectern is not installed, keeps compiled files in a folder of its own.
    # Lectern's Python puts them beside the script, and with this option so does Apple's.
    python = [RUN.python, "-X", "pycache_prefix="]
    box.write("plain/part.py", "")
    box.run([*python, box.write("plain/main.py", "import part\n")], env=env)
    same(len(list((box.root / "plain").rglob("*.pyc"))), 1, "compiled files beside a script that does not prevent them")
    for script, *args in (["transcribe_meetings.py"], ["transcribe_meetings.py", "--nightly", "--force"],
                          ["models.py", "inventory", "--json"], ["namer.py", "--ready"], ["account_shelf.py", "--serve"]):
        box.run([*python, own / script, *args], env=env, ok=None if script == "namer.py" else True)
        same([p.name for p in app.rglob("*.pyc")], [], f"compiled files in the app after {script}")
    same(f"Transcripts/Calculus/{REC}.md" in tree(box), True, "a transcript was made")
    box.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app])


@case("updates", "quick-start", timeout=120)
def quick_start(box: Box):
    "What the app waits for starts from compiled copies in the caches, never in the app, and they are made again for a changed script."
    app = clone_app(box.root / "app", source=RUN.binary.parents[2]).parents[2]
    own = app / "Contents/Resources/Pipeline"
    kept = box.caches / "meeting-transcriber-python"
    env = {"PYTHONDONTWRITEBYTECODE": None, "PYTHONPYCACHEPREFIX": None}

    def start(script, *args, **kw):
        return box.run([RUN.python, own / "quick_start.py", kept, script, *args], env=env, **kw)

    start(own / "transcribe_meetings.py", "--write-index")
    names = {p.name.split(".")[0] for p in kept.rglob("*.pyc")}
    same({"transcribe_meetings", "osdep", "edits"} <= names, True, f"compiled copies in the caches: {sorted(names)}")
    same([p.name for p in app.rglob("*.pyc")], [], "compiled files in the app")
    box.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app])
    times = {p: p.stat().st_mtime_ns for p in kept.rglob("*.pyc")}
    start(own / "transcribe_meetings.py", "--write-index")
    same({p: p.stat().st_mtime_ns for p in kept.rglob("*.pyc")}, times, "the copies the second start leaves as they are")

    # The script sees what it sees when Python starts it, and its exit code and output come through.
    tell = "import sys, part\nprint(__name__, __file__, sys.argv, sys.path[0], part.said)\nsys.exit(3)\n"
    script = box.write("plain/tell.py", tell)
    box.write("plain/part.py", "said = 'one'\n")
    box.write("plain/quick_start.py", (own / "quick_start.py").read_text(encoding="utf-8"))
    straight = box.run([RUN.python, script, "a b", "--c"], env=env, ok=False).stdout
    for _ in range(2):
        done = box.run([RUN.python, box.root / "plain/quick_start.py", kept, script, "a b", "--c"], env=env, ok=False)
        same((done.returncode, done.stdout), (3, straight), "what the script was told")
    box.write("plain/tell.py", tell.replace("sys.exit(3)", "print('changed')"))
    box.write("plain/part.py", "said = 'another'\n")
    changed = box.run([RUN.python, box.root / "plain/quick_start.py", kept, script], env=env).stdout
    same(("changed" in changed, "another" in changed), (True, True), "a changed script and module are read again")

    # A folder that cannot be made costs time and nothing else.
    kept = box.write("a file", "") / "in it"
    start(own / "transcribe_meetings.py", "--write-index")


@case("updates", "old-pass-during-update", timeout=120)
def old_pass_during_update(box: Box):
    "A pass of an older Lectern, which lets Python write compiled files, goes on in the updated app: the signature stays valid."
    app = clone_app(box.root / "app", source=RUN.binary.parents[2]).parents[2]
    own = app / "Contents/Resources/Pipeline"
    modules = sorted(p.stem for p in own.glob("*.py"))
    same("cloud_clients" in modules, True, "the scripts are in the app")
    old = box.write("old/pass.py", """import importlib, sys
sys.path.insert(0, sys.argv[1])
for name in sys.argv[2:]:
    sys.dont_write_bytecode = False   # the new scripts turn it off for the whole process
    importlib.import_module(name)
""")
    python = [RUN.python, "-X", "pycache_prefix="]
    env = {"PYTHONDONTWRITEBYTECODE": None}
    # The same scripts in a plain folder: there it does write them.
    for script in own.glob("*.py"):
        box.write(f"plain/{script.name}", script.read_text(encoding="utf-8"))
    box.write("plain/models.json", (own / "models.json").read_text(encoding="utf-8"))
    box.run([*python, old, box.root / "plain", *modules], env=env)
    # Not all of them: the first script turns it off for what that script imports in its turn.
    same(any((box.root / "plain").rglob("*.pyc")), True, "compiled files in a plain folder")
    box.run([*python, old, own, *modules], env=env)
    same([p.name for p in app.rglob("*.pyc")], [], "compiled files in the app")
    box.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app])
