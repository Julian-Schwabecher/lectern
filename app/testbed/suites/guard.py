"""The bed's promise that a run leaves this Mac alone. If these fail, no other result can be trusted."""
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

from bed import REAL_HOME, REAL_SUPPORT, REPO, RESULTS, Box, Case, case, checked, expect, judge, load_json, row, same, Skip, Stuck


@case("guard", "real-home-is-read-only")
def real_home(box: Box):
    "A write into the real home folder is refused, and one into the sandbox is not."
    probe = REAL_SUPPORT.parent / ".guard-probe"
    box.run(["/usr/bin/touch", probe], ok=False)
    expect(not probe.exists(), f"{probe} was written")
    box.run(["/usr/bin/touch", box.root / "fine"])


@case("guard", "no-internet")
def no_internet(box: Box):
    "Nothing leaves this Mac: an outside connection is refused, this Mac's own mock servers still answer."
    done = box.run(["/usr/bin/curl", "-sS", "-m", "5", "http://1.1.1.1/"], ok=False)
    expect("connect" in done.stderr.lower(), done.stderr)


@case("guard", "no-launchd-or-notifications")
def no_launchd(box: Box):
    "The real launchctl and osascript cannot start; the fakes answer in their place and note the call."
    for tool in ("/bin/launchctl", "/usr/bin/osascript"):
        box.run([tool, "list"], ok=False)
    box.run(["/bin/zsh", "-fc", "launchctl list; osascript -e 'display notification \"x\"'"])
    same((len(box.calls("launchctl")), len(box.calls("osascript"))), (1, 1), "calls the fakes noted")


@case("guard", "home-is-the-sandbox")
def home(box: Box):
    "Python and zsh both take the sandbox for the home folder."
    same(box.python("out(str(Path.home()))"), str(box.home), "Path.home()")
    same(box.run(["/bin/zsh", "-fc", "print ~"]).stdout.strip(), str(box.home), "~")
    expect(str(REAL_HOME) != str(box.home), "the sandbox is the real home")


@case("guard", "out-of-the-way")
def out_of_the_way(box: Box):
    "Windows and dialogs that a test opens are never on the screen, never take the focus, and put nothing in the Dock."
    script = box.write("script.txt", "\n".join(["case go", "hidden", "page General", "click Advanced settings…", "hidden",
                                                "click Factory reset…", "dialog Factory reset", "hidden", "page Schedule", "hidden"]) + "\n")
    box.app("--uitest-ui", box.out, "--script", script, ok=None)
    steps = load_json(box.out / "go/steps.json")
    same(steps["problems"], [], "problems")
    expect("Advanced" in steps["steps"][3]["note"], f"no second window was open, so this case checks nothing: {steps['steps'][3]}")


def verdict(work, known: str = "") -> str:
    return judge(Case("guard", "sample", None, known=known), time.monotonic(), work)["status"]


@case("guard", "verdicts")
def verdicts(box: Box):
    "A case that fails, crashes or exits is a failure, and so is a known bug that is gone, or one the case no longer gets to."
    def broken():
        raise KeyError("x")
    got = [verdict(lambda: None), verdict(lambda: same(1, 2, "x")), verdict(broken), verdict(lambda: same(1, 2, "x"), "a bug"),
           verdict(lambda: None, "a bug"), verdict(broken, "a bug"), verdict(lambda: sys.exit(0)), verdict(lambda: sys.exit(0), "a bug")]
    same(got, ["ok", "fail", "fail", "known", "fail", "fail", "fail", "fail"], "verdicts")
    def exits():
        box.run(["/usr/bin/false"])
    def bad_exit():
        with checked():
            exits()
    same([verdict(exits, "a bug"), verdict(bad_exit, "a bug")], ["fail", "known"], "a command that fails before the check, and one that is the check")

    def left_out():
        raise Skip("why")
    same(verdict(left_out), "skip", "a case that cannot run")


@case("guard", "no-result-is-a-failure")
def no_result(box: Box):
    "A case or a shared process that says nothing about a case fails it, and never drops it from the report."
    import run
    silent = run.run_case(Case("guard", "guard-sample-silent", lambda box: []))
    same([(r["id"], r["status"]) for r in silent], [("guard-sample-silent", "fail")], "a case with an empty answer")
    shutil.rmtree(RESULTS / "failures/guard-sample-silent", ignore_errors=True)
    half = lambda cases: [row(cases[0].id, "guard", "ok", "ok", 1)]
    pair = [Case("guard", f"guard-sample-{n}", None, batch=half) for n in ("one", "two")]
    same([(r["id"], r["status"]) for r in run.run_batch(pair)], [("guard-sample-one", "ok"), ("guard-sample-two", "fail")], "a shared process")
    gone = [Case("guard", c.id, None, batch=lambda cases: sys.exit(0)) for c in pair]
    same([r["status"] for r in run.run_batch(gone)], ["fail", "fail"], "a shared process that exits")


@case("guard", "suite-that-does-not-load")
def broken_suite(box: Box):
    "A suite file with a mistake, none at all, or an exit in it is a failure of its own, and costs no other suite a case."
    bed = box.root / "bed"
    for name in ("run.py", "bed.py"):
        box.write(f"bed/{name}", (Path(__file__).parents[1] / name).read_text())
    box.write("bed/suites/__init__.py", "")
    good = "from bed import case\n@case('good', 'one')\ndef one(box):\n    pass\n"
    for name, text in {"good": good, "a_mistake": "import suites.good\nnot python", "b_late": "import suites.good\nnope", "c_exit": "import sys\nsys.exit(0)",
                       "d_empty": "", "e_twice": good.replace("'one'", "'two'") * 2}.items():
        box.write(f"bed/suites/{name}.py", text)
    said = box.run(["/usr/bin/python3", "-c", "import run, json; bad = run.load_suites(); print(json.dumps([[r['id'] for r in bad], [c.id for c in run.CASES]]))"], cwd=bed)
    same(json.loads(said.stdout), [["a_mistake-loads", "b_late-loads", "c_exit-loads", "d_empty-loads", "e_twice-loads"], ["good-one"]], "broken suites, and cases")


@case("guard", "parts-of-a-run")
def parts(box: Box):
    "Macs that share a run have every case between them, each once, even when they list the cases in a different order."
    import run
    cases = [Case("guard", f"guard-sample-{n}", None) for n in "hbdafceg"]
    real, kept = [c for c in run.CASES if c.suite not in run.OPTIONAL], run.TIMES
    ids = lambda cases: sorted(c.id for c in cases)
    try:
        for what, text in {"the file there is": None, "no file": "", "times": '{"guard-sample-a": 9, "guard-sample-b": 5, "guard-sample-c": 4, "gone": 7}',
                           "a damaged file": '{"guard-sample-a": 9', "another kind of file": "[1]",
                           "odd times": '{"guard-sample-a": -1, "guard-sample-b": NaN, "guard-sample-c": "9", "guard-sample-d": Infinity, "guard-sample-e": null}'}.items():
            if text is not None:
                run.TIMES = box.write("times.json", text) if text else box.root / "none.json"
            for some in (cases, real):
                for n in (1, 2, 3, 5):
                    taken = [ids(run.share(some[::(-1) ** part], f"{part}/{n}")) for part in range(1, n + 1)]
                    same(sorted(sum(taken, [])), ids(some), f"the cases of {n} parts together, with {what}")
                    same(taken[-1], ids(run.share(some, f"{n}/{n}")), f"the last part, asked with the cases in another order, with {what}")
            if what == "no file":
                same([len(ids(run.share(cases, f"{n}/3"))) for n in (1, 2, 3)], [3, 3, 2], "how many each part has when nothing is timed")
            if what == "times":
                same([ids(run.share(cases, f"{n}/2")) for n in (1, 2)],
                     [[f"guard-sample-{x}" for x in some] for some in ("aceg", "bdfh")], "the parts by time: 9 + 4 + 5 + 5 s, and 4 times 5 s")
    finally:
        run.TIMES = kept
    for wrong in ("0/3", "4/3", "3", "a/b"):
        try:
            run.share(cases, wrong)
        except SystemExit:
            continue
        raise AssertionError(f"--part {wrong} was accepted")


@case("guard", "linux-cases")
def linux_cases(box: Box):
    "Every case that the Macs leave out on GitHub is one that Linux runs there, and a failed one is seen."
    import run
    theirs = run.on_linux()   # ends when one of them does not exist
    own = sorted(c.id for c in run.CASES if c.id in theirs and (c.suite not in run.LINUX_SUITES or c.mac or run.MACS_OWN.search(c.about)))
    same((bool(theirs), own), (True, []), "cases on the list that are a Mac's own")
    text = (REPO / ".github/workflows/mac-tests.yml").read_text()
    jobs = {j.split(":")[0]: j for j in re.split(r"^  (?=[\w-]+:$)", text, flags=re.M)}
    beds = {name: re.findall(r"(?:testbed\.sh|run\.py) (--\S+)", "\n".join(l for l in j.splitlines() if "run: " in l)) for name, j in jobs.items()}
    same({name: found for name, found in beds.items() if found}, {"test": ["--without-linux"], "linux": ["--linux"]}, "what each job of the workflow runs")
    same([name for name, j in jobs.items() if '| tee "$REPORTS' in j and "shell: bash -eo pipefail {0}" not in j], [], "jobs that are green when their tests fail")
    for name in ("test", "linux"):
        parts = re.search(r"part: \[([\d, ]+)\]", jobs[name])[1].split(", ")
        same(re.findall(r"--part \S+ \S+ \}\}/(\d+)", jobs[name]), [parts[-1]], f"in how many parts {name} is, and how many run")


@case("guard", "odd-sandbox")
def odd_sandbox(box: Box):
    """A case that locks a folder, makes a pipe and leaves two processes behind is reported like any other, and all of
    it is gone after it. One process has a group of its own, as everything the app starts does."""
    import run
    pids = []
    seen = {}

    def messy(inner: Box):
        seen["root"] = inner.root
        os.mkfifo(inner.root / "pipe")
        inner.write("locked/file", "x").parent.chmod(0)
        inner.run(["/bin/zsh", "-fc", f"sleep 99 > /dev/null 2>&1 < /dev/null & print $! > {inner.root}/pid"])
        pids.append((inner.root / "pid").read_text().strip())
        pids.append(str(inner.python("""
import subprocess
quiet = {name: subprocess.DEVNULL for name in ("stdin", "stdout", "stderr")}
out(subprocess.Popen([sys.executable, "-c", "import time; time.sleep(99)"], start_new_session=True, **quiet).pid)""")))
        raise AssertionError("the real failure")
    try:
        result, = run.run_case(Case("guard", "guard-sample-messy", messy))
        same((result["status"], result["detail"]), ("fail", "the real failure"), "the result")
        expect((Path(result["kept"]) / "locked/file").exists(), "the locked folder was not kept")
        same(seen["root"].exists(), False, "the sandbox is still there")
        same(len(pids), 2, "processes it left behind")
        for pid in pids:
            box.until("a process it left behind still runs", lambda: subprocess.run(["/bin/kill", "-0", pid], capture_output=True).returncode, 5)
    finally:
        shutil.rmtree(RESULTS / "failures/guard-sample-messy", ignore_errors=True)


@case("guard", "hung-command")
def hung(box: Box):
    "A command that never ends is stopped with everything it started, and fails its case."
    started = time.monotonic()
    try:
        box.run(["/bin/zsh", "-fc", "sleep 60 & sleep 60"], timeout=1)
    except Stuck as e:
        expect("still running after 1 s" in str(e), str(e))
    else:
        raise AssertionError("the hung command was not noticed")
    expect(time.monotonic() - started < 8, "it took too long to give up")


@case("guard", "nothing-goes-to-claude-unnoticed")
def claude_unnoticed(box: Box):
    "A case in which a lecture is sent to Claude fails, unless the case said what Claude answers."
    import run
    def asks(planned: bool):
        def work(inner: Box):
            if planned:
                inner.plan("claude", {"answers": [{}]})
            inner.run(["/bin/zsh", "-fc", "print words | claude -p; true"])
        return Case("guard", f"guard-sample-claude-{planned}", work)
    same([run.run_case(asks(planned))[0]["status"] for planned in (True, False)], ["ok", "fail"], "with a plan, and without one")
    shutil.rmtree(RESULTS / "failures/guard-sample-claude-False", ignore_errors=True)
