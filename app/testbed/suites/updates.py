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
                          ["models.py", "inventory", "--json"], ["namer.py", "--ready"]):
        box.run([*python, own / script, *args], env=env, ok=None if script == "namer.py" else True)
        same([p.name for p in app.rglob("*.pyc")], [], f"compiled files in the app after {script}")
    same(f"Transcripts/Calculus/{REC}.md" in tree(box), True, "a transcript was made")
    box.run(["/usr/bin/codesign", "--verify", "--strict", app])
