#!/usr/bin/env python3
"""Which tests start for which change? Tries mac-tests.yml and windows-tests.yml out on small repos made here.
    python3 .github/test-triggers.py
The scripts and the lines of the workflows (if, group, name and the result) are the real ones. Only GitHub is played.
It needs git and bash, and no network."""
import itertools
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
FLOWS = {name: (HERE / f"workflows/{name}-tests.yml").read_text() for name in ("mac", "windows")}
PARTS = {"mac": ["test", "linux"], "windows": ["app", "window", "sound", "engine", "setup"]}
REPO, MAIN = "owner/lectern", "refs/heads/main"
wrong, checks = [], []


def same(got, want, what):
    checks.append(what)
    if got != want:
        wrong.append(f"{what}: {got!r}, not {want!r}")


# ---------------------------------------------------------------- the workflows

def job(flow: str, name: str) -> str:
    return re.search(rf"^  {name}:\n(.*?)(?=^  [\w-]+:\n|\Z)", FLOWS[flow].partition("\njobs:\n")[2], re.M | re.S)[1]


def value(expression: str, event: dict, needs: dict | None = None, cancelled=False):
    """What GitHub makes of the inside of ${{ }}: its && and || give one of their sides, as Python's do."""
    known = {**event, **{f"needs.{k}": v for k, v in (needs or {}).items()}}
    code = re.sub(r"'[^']*'|\b(?:github|needs)\.[\w.]+", lambda m: m[0] if m[0][0] == "'" else f"known.get({m[0]!r}, '')", expression)
    code = re.sub(r"!(?!=)", " not ", code.replace("&&", " and ").replace("||", " or ").replace("\n", " "))
    return eval(code.strip(), {"known": known, "cancelled": lambda: cancelled, "always": lambda: True, "success": lambda: not cancelled,
                               "format": lambda text, *a: text.format(*a)})


def field(text: str, name: str) -> str:
    return re.search(rf"^ *(?:- )?{name}: (?:>-\n\s*)?(.*?)(?=\n *(?:- )?[\w-]+:|\Z)", text, re.M | re.S)[1]


def inside(text: str) -> str:
    return re.search(r"\$\{\{(.*?)\}\}", text, re.S)[1]


def event(kind: str, *, branch="topic", draft=False, fork=False, base="main", number=7, run=1) -> dict:
    known = {"github.event_name": kind, "github.repository": REPO, "github.run_id": str(run), "github.ref": f"refs/heads/{branch}"}
    if kind == "pull_request":
        known |= {"github.event.pull_request.draft": draft, "github.head_ref": branch, "github.base_ref": base, "github.ref": f"refs/pull/{number}/merge",
                  "github.event.pull_request.head.repo.full_name": "someone/lectern" if fork else REPO}
    return known


def group(flow: str, happened: dict) -> str:
    text = field(FLOWS[flow], "group")
    return re.sub(r"\$\{\{.*?\}\}", lambda m: str(value(inside(m[0]), happened)), text, flags=re.S).strip()


def verdicts(flow: str, asked: list) -> list:
    """Does the result job end green, for each (run, results of the parts)? Runs its own lines, in one bash for all."""
    text = job(flow, "result")
    script = re.sub("(?m)^ {10}", "", re.search(r"        run: \|\n((?:          .*\n)+)", text)[1])
    names = ["RUN", "PARTS"] if flow == "windows" else ["RUN", "TEST", "LINUX"]
    lines = "".join(",".join([run, *([" ".join(results)] if flow == "windows" else results)]) + "\n" for run, results in asked)
    loop = f"while IFS=, read -r {' '.join(names)}; do ( set -e\n{script}) > /dev/null; echo $?; done"
    said = subprocess.run(["bash", "-c", loop], input=lines, capture_output=True, text=True, check=True).stdout.split()
    same(len(said), len(asked), f"{flow}: answers of the result")
    return [code == "0" for code in said]


def whole_run(flow: str, happened: dict, answer: str) -> tuple:
    """What a run comes to when every test passes: whether the tests start, and the name and the end of the result."""
    asked = value(inside(field(job(flow, "needed"), "if")), happened)
    run = answer if asked else ""
    starts = {bool(value(inside(field(job(flow, part), "if")), happened, {"needed.outputs.run": run})) for part in PARTS[flow]}
    same(len(starts), 1, f"{flow}: parts that do not start together")
    starts = starts.pop()
    text = job(flow, "result")
    same(field(text, "if").strip(), "${{ always() }}", f"{flow}: when the result reports")
    looks = value(inside(re.search(r"- if: (.*)", text)[1]), happened)
    green = verdicts(flow, [(run, ["success" if starts else "skipped"] * len(PARTS[flow]))])[0] if looks else True
    return starts, value(inside(field(text, "name")), happened), green


# ---------------------------------------------------------------- small repos

class Repo:
    def __init__(self, folder: Path):
        self.at = folder
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env |= {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", **{f"GIT_{who}_{what}": "t@example.com" for who in ("AUTHOR", "COMMITTER") for what in ("NAME", "EMAIL")}}
        folder.mkdir()
        self.git("init", "-q", "-b", "main")
        for name in ("app/main.swift", "app/testdata/parser-db/catalog.json", "app/testdata/shared/calendar.json", "app/testdata/schedule-week.ics",
                     "app/testbed/fakes/account_server.py", "app/testdata/lecture.txt", "windows/app/Program.cs", "windows/old.txt", "windows/README.md",
                     "engine/models.py", "engine/transcribe_meetings.py", "engine/models.json", "engine/watchdog.sh", "docs/index.html", "docs/appcast.xml", "docs/guide/install.html", "README.md", "LICENSE",
                     "bench/a.py", "server/README.md", "tools/build_docs.py", "docs/images/icon-256.png", ".github/workflows/mac-tests.yml",
                     ".github/workflows/windows-tests.yml", ".github/workflows/intel-build.yml", ".github/ISSUE_TEMPLATE/problem.yml"):
            self.write(name, f"{name}\n" * 20)
        self.write("windows/setup/parts.sh", "#!/bin/bash\necho a\n", 0o755)
        self.commit()

    def git(self, *args) -> str:
        return subprocess.run(["git", *args], cwd=self.at, env=self.env, check=True, capture_output=True, text=True).stdout.strip()

    def write(self, name, text, mode=0o644):
        path = self.at / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        path.chmod(mode)

    def commit(self) -> str:
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "x")
        return self.git("rev-parse", "HEAD")

    def ask(self, script: str, *args, gh: str | None = None) -> str:
        env = dict(self.env, GITHUB_REPOSITORY=REPO)
        if gh is not None:
            tools = self.at.parent / f"{self.at.name}-tools"
            tools.mkdir(exist_ok=True)
            (tools / "gh").write_text(f"#!/bin/bash\n{gh}\n")
            (tools / "gh").chmod(0o755)
            env["PATH"] = f"{tools}:{env['PATH']}"
        done = subprocess.run([HERE / script, *args], cwd=self.at, env=env, capture_output=True, text=True)
        same((done.returncode, done.stdout in ("run=true\n", "run=false\n")), (0, True), f"{script} {args}: how it ends")
        return done.stdout.strip().removeprefix("run=")


def edit(*names):
    return lambda r: [r.write(n, (r.at / n).read_text() + "new\n" if (r.at / n).exists() else "new\n") for n in names]


def script(name, text, mode=0o755):
    return lambda r: r.write(name, text, mode)


def move(old, new):
    return lambda r: ((r.at / new).parent.mkdir(parents=True, exist_ok=True), r.git("mv", old, new))


# What changes, and whether it starts the Mac tests and the Windows tests.
CHANGES = {
    "the Mac app": (edit("app/main.swift"), "true", "false"),
    "a lecture of the Mac's tests": (edit("app/testdata/lecture.txt"), "true", "false"),
    "names both apps share": (edit("docs/schema/recording-files-v1.schema.json"), "true", "true"),
    "a timetable both test": (edit("app/testdata/parser-db/catalog.json"), "true", "true"),
    "a calendar both test": (edit("app/testdata/schedule-week.ics"), "true", "true"),
    "a case for both apps": (edit("app/testdata/shared/calendar.json"), "true", "true"),
    "the stand-in for the account server": (edit("app/testbed/fakes/account_server.py"), "true", "true"),
    "a new file of cases for both apps": (edit("app/testdata/shared/new.json"), "true", "true"),
    "the Windows app": (edit("windows/app/Program.cs"), "false", "true"),
    "the Windows app, a new file": (edit("windows/app/a file, new.cs"), "false", "true"),
    "shared Python": (edit("engine/models.py"), "true", "true"),
    "models.json": (edit("engine/models.json"), "true", "true"),
    "a Mac script of the engine": (edit("engine/watchdog.sh"), "true", "false"),
    "the website": (edit("docs/index.html", "docs/guide/install.html"), "true", "false"),
    "the Mac's update feed": (edit("docs/appcast.xml"), "true", "false"),
    "the Windows update feed": (edit("docs/windows-update.json"), "false", "false"),
    "Windows release notes": (edit("windows/releases/0.1.0.md"), "false", "true"),
    "a new page of the website": (edit("docs/guide/windows.html"), "true", "false"),
    "the icon in both": (edit("docs/images/icon-256.png"), "true", "true"),
    "the README": (edit("README.md"), "true", "false"),
    "the README of Windows": (edit("windows/README.md"), "false", "false"),
    "the licence": (edit("LICENSE"), "false", "true"),
    "the server": (edit("server/README.md"), "true", "false"),
    "bench": (edit("bench/a.py"), "false", "false"),
    "an issue form": (edit(".github/ISSUE_TEMPLATE/problem.yml"), "true", "false"),
    "mac-tests.yml": (edit(".github/workflows/mac-tests.yml"), "true", "false"),
    "windows-tests.yml": (edit(".github/workflows/windows-tests.yml"), "false", "true"),
    "another workflow": (edit(".github/workflows/intel-build.yml"), "false", "false"),
    ".gitattributes": (edit(".gitattributes"), "true", "true"),
    "a file nobody has named": (edit("something.new"), "true", "true"),
    "a name with a line break": (edit("app/two\nwindows"), "true", "false"),
    "the Windows app and the feed": (edit("windows/app/Program.cs", "docs/windows-update.json"), "false", "true"),
    "both apps": (edit("windows/app/Program.cs", "app/main.swift"), "true", "true"),
    "moved from windows/ to app/": (move("windows/old.txt", "app/old.txt"), "true", "true"),
    "moved from windows/ to bench/": (move("windows/old.txt", "bench/old.txt"), "true", "true"),
    "moved from app/ to windows/": (move("app/testdata/lecture.txt", "windows/lecture.txt"), "true", "true"),
    "deleted in windows/": (lambda r: r.git("rm", "-q", "windows/old.txt"), "true", "true"),
    "deleted in app/": (lambda r: r.git("rm", "-q", "app/main.swift"), "true", "false"),
    "a deleted engine file": (lambda r: r.git("rm", "-q", "engine/models.py"), "true", "true"),
    "a link in windows/": (lambda r: (r.at / "windows/link").symlink_to("old.txt"), "false", "true"),
    "a file that is a link now": (lambda r: ((r.at / "windows/old.txt").unlink(), (r.at / "windows/old.txt").symlink_to("README.md")), "true", "true"),
    "a Windows script": (script("windows/setup/parts.sh", "#!/bin/bash\necho b\n"), "false", "true"),
    "a Windows script with an error": (script("windows/setup/parts.sh", "#!/bin/bash\nif\n"), "true", "true"),
    "a Windows script that cannot be started": (script("windows/setup/new.sh", "#!/bin/bash\necho b\n", 0o644), "true", "true"),
    "a Windows script without a first line": (script("windows/setup/new.sh", "echo b\n"), "true", "true"),
    "a Windows script for zsh": (script("windows/tool", "#!/bin/zsh\nprint b\n"), "true", "true"),
    "nothing": (lambda r: None, "true", "true"),
}


def one_change(folder: Path, what: str, change, mac: str, windows: str):
    r = Repo(folder / f"change-{list(CHANGES).index(what)}")
    r.git("switch", "-q", "-c", "topic")
    change(r)
    r.commit()
    # Main has gone on with both apps since. That is not the pull request's change.
    r.git("switch", "-q", "main")
    edit("app/later.swift", "windows/later.cs")(r)
    before = r.commit()
    r.git("merge", "-q", "--no-ff", "-m", "merge", "topic")
    for flow, want in (("mac", mac), ("windows", windows)):
        needed = f"{flow}-tests-needed.sh"
        same(r.ask(needed), want, f"{what}, a pull request, {flow}")
        same(r.ask(needed, before), want, f"{what}, merged to main, {flow}")
        for fork in (False, True):
            same(whole_run(flow, event("pull_request", fork=fork), want), (want == "true", f"{flow.capitalize()} tests result", True), f"{what}, {flow}, fork {fork}")


def pushes(folder: Path):
    r = Repo(folder / "pushes")
    first = r.git("rev-parse", "HEAD")
    for flow in FLOWS:
        same(r.ask(f"{flow}-tests-needed.sh"), "true", f"{flow}: not a merge")
        same(r.ask(f"{flow}-tests-needed.sh", "0" * 40), "true", f"{flow}: a new branch")
        same(r.ask(f"{flow}-tests-needed.sh", ""), "true", f"{flow}: no commit before")
    # Two commits in one push: the second says nothing about the first.
    edit("windows/app/Program.cs")(r)
    r.commit()
    edit("docs/windows-update.json")(r)
    r.commit()
    same(r.ask("windows-tests-needed.sh", first), "true", "a push of two commits")
    same(r.ask("windows-tests-needed.sh", "HEAD^1"), "false", "only the second of them")

    # What has passed on main before.
    tree = lambda commit: r.git("rev-parse", f"{commit}^{{tree}}")
    says = lambda *trees: "case $2 in " + " ".join(f"*passed-{t}*) echo 42 ;;" for t in trees) + " *) ;; esac"
    asks = lambda before, gh: r.ask("mac-tests-passed.sh", *before, gh=gh)
    same(asks([first], says(tree("HEAD"))), "false", "the very same files have passed")
    same(asks([], says(tree(first))), "true", "without the commit before, only the same files count")
    same(asks([first], says(tree(first))), "false", "only Windows' files are new since files that passed")
    same(asks([first], says()), "true", "the files before have not passed")
    same(asks([first], "exit 1"), "true", "GitHub does not answer")
    same(asks(["0" * 40], says(tree(first))), "true", "the commit before is not there")
    edit("app/main.swift")(r)
    r.commit()
    same(asks([first], says(tree(first))), "true", "the Mac app is new")


def rules():
    ways = ("success", "failure", "cancelled", "skipped")
    for flow, parts in PARTS.items():
        n, title = len(parts), f"{flow.capitalize()} tests result"
        asked = list(itertools.product(("true", "false", ""), itertools.product(ways, repeat=n)))
        for (run, results), green in zip(asked, verdicts(flow, asked)):
            want = set(results) == {"success"} or run == "false" and set(results) == {"skipped"}
            same(green, want, f"{flow}: the result with run={run!r} and {results}")
        # Every part is in the result.
        jobs = set(re.findall(r"^  ([\w-]+):\n", FLOWS[flow].partition("\njobs:\n")[2], re.M)) - {"result", "app" if flow == "mac" else ""}
        same(set(re.search(r"needs: \[(.*)\]", job(flow, "result"))[1].split(", ")), jobs, f"{flow}: what the result waits for")
        same(bool(re.search(r"^ +pull_request_target:|\bsecrets\b *[.\[]", FLOWS[flow], re.M)), False, f"{flow}: a fork's code near secrets")
        same(re.search(r"^permissions:\n((?:  .*\n)+)", FLOWS[flow], re.M)[1].count("write"), 0, f"{flow}: rights to write")

        # A draft: no test, and no check with the name that a branch rule waits for.
        starts, name, green = whole_run(flow, event("pull_request", draft=True), "true")
        same((starts, name != title, green), (False, True, True), f"{flow}: a draft")
        # Pointed at main later, it would keep this check, and what is new to main was never looked at.
        starts, name, green = whole_run(flow, event("pull_request", base="other"), "false")
        same((starts, name != title, green), (False, True, True), f"{flow}: a pull request to another branch")
        # By hand, and main.
        same(whole_run(flow, event("workflow_dispatch"), "false"), (True, title, True), f"{flow}: by hand")
        same(whole_run(flow, event("push", branch=f"{flow}-tests/x"), "false"), (True, title, True), f"{flow}: by a push to its branch")
        same(whole_run(flow, event("push", branch="main"), "false"), (False, title, True), f"{flow}: main, not needed")
        same(whole_run(flow, event("push", branch="main"), "true"), (True, title, True), f"{flow}: main, needed")
        same(whole_run(flow, event("pull_request"), ""), (True, title, True), f"{flow}: the question breaks")
        # A run that is ended does not start its parts any more.
        for part in parts:
            same(bool(value(inside(field(job(flow, part), "if")), event("pull_request"), cancelled=True)), False, f"{flow}: {part} after the end")

        # Who ends whom.
        pull = group(flow, event("pull_request"))
        same(group(flow, event("pull_request", run=2)), pull, f"{flow}: a newer push to a pull request")
        same(group(flow, event("workflow_dispatch", run=2)), pull, f"{flow}: by hand on the same branch")
        others = [event("pull_request", draft=True, run=3), event("pull_request", fork=True), event("pull_request", branch="other"), event("pull_request", base="other", number=8), event("push", branch="main", run=4)]
        same(len({pull, *(group(flow, e) for e in others)}), 6, f"{flow}: runs that have nothing to do with each other")
        same(group(flow, event("pull_request", branch="main", fork=True)) != group(flow, event("push", branch="main")), True, f"{flow}: a fork's branch called main")
    two = [group("windows", event("push", branch="main", run=n)) for n in (1, 2)]
    same(two[0] != two[1], True, "windows: every push to main has a run of its own")
    for name in ("mac-tests", "intel-build", "intel-engine"):
        text = (HERE / f"workflows/{name}.yml").read_text()
        ends = lambda ref: value(inside(field(text, "cancel-in-progress")), {"github.ref": ref})
        same((ends(MAIN), ends("refs/heads/topic")), (False, True), f"{name}: main's run is finished, others make way")


with tempfile.TemporaryDirectory() as folder:
    rules()
    with ThreadPoolExecutor() as side_by_side:
        list(side_by_side.map(lambda item: one_change(Path(folder), item[0], *item[1]), CHANGES.items()))
    pushes(Path(folder))
print("\n".join(f"FAIL {line}" for line in wrong) or f"ok: {len(checks)} checks, {len(CHANGES)} kinds of change")
sys.exit(bool(wrong))
