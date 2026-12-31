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
