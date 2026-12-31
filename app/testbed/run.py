#!/usr/bin/env python3
"""Lectern's test bed: every case in its own sandbox, one report.

    app/testbed.sh                     the default suites
    app/testbed.sh nightly watchdog    these suites
    app/testbed.sh 'parser-found-*'    these cases (a pattern, or one id)
    app/testbed.sh --failed            what failed the last time it ran
    app/testbed.sh --all               also the suites that need the models or the microphone
    app/testbed.sh --coverage          and list the code no case reaches
    app/testbed.sh --part 1/3          a third of the work, so that several Macs share a run
    app/testbed.sh --without-linux     leave out what a Linux machine runs in the same run on GitHub
    app/testbed.sh --learn-linux <folder>  which cases those are, from reports of runs on Linux
    app/testbed.sh --times <folder>    learn how long each case takes from GitHub's reports
    app/testbed.sh --list
"""
from __future__ import annotations

import argparse
import fnmatch
import importlib
import json
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import suppress
from datetime import datetime
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import bed  # noqa: E402
from bed import CACHE, CASES, RESULTS, RUN, Box, Case, judge, row, running  # noqa: E402

# Suites that need the speech models or the microphone, so they run only when asked for.
OPTIONAL = {"transcribe", "accuracy", "hardware"}
STATE = RESULTS / "state.json"      # the latest result of every case, across runs
SUMMARY = RESULTS / "summary.json"  # this run
LINUX_CASES = bed.BED / "linux.json"  # the cases that GitHub's Linux machines run and its Macs leave out, see --learn-linux
# Suites with cases of the pipeline alone. What the others check is the app, the scripts or macOS, whatever passes elsewhere.
LINUX_SUITES = {"saving", "nightly", "fastpass", "remote", "tools", "classify", "jobs", "corrections", "edits", "imports",
                "handover", "live", "questions", "pipeline"}
# What a case is about when it stays on the Macs although it passes on Linux: there it would say nothing about a Mac.
MACS_OWN = re.compile(r"\b(macOS|Mac|Mac's|Finder|iCloud|disks?|disk's|locked|accents?|accented|name as long|names? is nearly)\b", re.I)
TIMES = bed.BED / "times.json"      # how many seconds each case takes on GitHub's Macs, see --times


def load_suites() -> list[dict]:
    """Load every suite. One that cannot be loaded is a failed result and does not stop the others."""
    broken = []
    for path in sorted((bed.BED / "suites").glob("*.py")):
        if path.name.startswith("_"):
            continue
        name = f"suites.{path.stem}"
        try:
            importlib.import_module(name)
            ids = [c.id for c in CASES]
            own = [c.id for c in CASES if c.file == name]
            twice = sorted({i for i in own if ids.count(i) > 1})
            if twice:
                raise ValueError(f"two cases are called {', '.join(twice)}")
            if not own:
                raise ValueError("there is no case in it")
        except (Exception, SystemExit) as e:  # noqa: BLE001
            # Suites use each other's helpers, so another suite's cases may have come in with this one. Those stay.
            CASES[:] = [c for c in CASES if c.file != name]
            broken.append(row(f"{path.stem}-loads", path.stem, "fail", f"suites/{path.name}: {type(e).__name__}: {e}", 0))
    return broken


def read_state() -> dict:
    try:
        return json.loads(STATE.read_text())
    except (OSError, ValueError):
        return {}


def select(args: argparse.Namespace, state: dict, broken: set[str]) -> list[Case]:
    wanted = [*args.targets, *(args.suite or [])]
    if args.failed:
        failed = {i for i, r in state.items() if r["status"] == "fail"}
        # One self-test part answers for many checks: rerun the part a failed check came from.
        failed |= {state[i]["part"] for i in failed if state[i].get("part")}
        return [c for c in CASES if c.id in failed]
    if not wanted:
        return [c for c in CASES if args.all or c.suite not in OPTIONAL]
    chosen: list[Case] = []
    for want in wanted:
        hit = [c for c in CASES if want in (c.suite, c.id)] or [c for c in CASES if fnmatch.fnmatch(c.id, want)]
        if not hit and state.get(want, {}).get("part"):
            hit = [c for c in CASES if c.id == state[want]["part"]]
        if not hit and want not in broken:
            sys.exit(f"No case or suite matches {want}. app/testbed.sh --list shows them all.")
        chosen += [c for c in hit if c not in chosen]
    return chosen


def known_times() -> dict[str, int]:
    """{case: ms} on GitHub's Macs. It only spreads the work, so a file that is missing or damaged costs time and no case."""
    try:
        said = json.loads(TIMES.read_text())
        return {i: int(s * 1000) for i, s in said.items() if type(s) in (int, float) and 0 <= s < 3600}
    except (OSError, ValueError, AttributeError):
        return {}


def expected(cases: list[Case], times: dict[str, int]) -> dict[str, int]:
    """How long each case will take. One that nobody has timed yet counts as the middle one of its suite."""
    suites: dict[str, list[int]] = {}
    for c in cases:
        if c.id in times:
            suites.setdefault(c.suite, []).append(times[c.id])
    middle = {name: sorted(ms)[len(ms) // 2] for name, ms in suites.items()}
    return {c.id: times.get(c.id, middle.get(c.suite, 1000)) for c in cases}


def share(cases: list[Case], part: str) -> list[Case]:
    """The cases that part "2/3" of a run takes. Each case, the longest first, goes to the part with the least to do.
    Every Mac works out the same parts: only the names and times.json count, not the order in which a suite lists its cases."""
    found = re.fullmatch(r"([1-9]\d*)/([1-9]\d*)", part)
    if not found or int(found[1]) > int(found[2]):
        sys.exit(f"--part is written as 1/3, 2/3 or 3/3, not {part}.")
    ms = expected(cases, known_times())
    work, parts = [0] * int(found[2]), [set() for _ in range(int(found[2]))]
    for i in sorted(ms, key=lambda i: (-ms[i], i)):
        least = min(range(len(work)), key=lambda n: (work[n], len(parts[n])))
        parts[least].add(i)
        work[least] += ms[i]
    return [c for c in cases if c.id in parts[int(found[1]) - 1]]


def learn_times(folder: Path) -> str:
    """Write times.json anew from every summary.json in a folder: the middle time of each case there is."""
    seen: dict[str, list[int]] = {}
    for path in sorted(folder.rglob("summary.json")):
        said = json.loads(path.read_text())
        for r in said["results"] if said.get("system") != "linux" else []:   # the times are a Mac's
            seen.setdefault(r["id"], []).append(r["ms"])
    known, times = known_times(), {}
    for c in CASES:
        if c.id in seen:
            times[c.id] = round(statistics.median(seen[c.id]) / 1000, 1)
        elif c.id in known:   # the reports are of some parts only
            times[c.id] = known[c.id] / 1000
    TIMES.write_text(json.dumps(times, indent=0, sort_keys=True) + "\n")
    return f"{sum(c.id in seen for c in CASES)} of {len(CASES)} cases timed, in {TIMES}"


def on_linux() -> set[str]:
    """The cases that Linux runs for the Macs. A list that can't be read, or with a case that does not exist here, ends the
    run: a case that one machine leaves out has to be one that the other runs."""
    listed = json.loads(LINUX_CASES.read_text())
    if gone := sorted(set(listed) - {c.id for c in CASES}):
        sys.exit(f"{LINUX_CASES.name} has cases that do not exist: {', '.join(gone[:9])}. Take them off the list.")
    return set(listed)


def learn_linux(folder: Path) -> str:
    """Write linux.json anew: what passed each time in the reports of runs on Linux in this folder, and is not a Mac's own."""
    reports, passed, other = 0, set(), set()
    for path in sorted(folder.rglob("*.json")):
        said = json.loads(path.read_text())
        if said["system"] == "linux":
            reports += 1
            for r in said["results"]:
                (passed if r["status"] == "ok" else other).add(r["id"])
    always = passed - other
    chosen = sorted(c.id for c in CASES if c.id in always and c.suite in LINUX_SUITES and not (c.mac or c.serial or MACS_OWN.search(c.about)))
    LINUX_CASES.write_text(json.dumps(chosen, indent=0) + "\n")
    return f"{len(chosen)} of {len(CASES)} cases run on Linux, by {reports} reports, in {LINUX_CASES}"


def stale_build() -> str:
    """Why the built app is not the code in this folder, or ''. An old build passes or fails for the wrong reason."""
    if not RUN.binary.exists():
        return "The app is not built."
    # build.sh keeps a list of what it built from beside the app. File times say nothing here: a kept app is older than a new checkout.
    kept = bed.BUILT_APP.with_name("Lectern.app.inputs")
    if not kept.exists():
        return "Nothing says what the app was built from."
    now = subprocess.run([str(bed.APP / "build.sh"), "--inputs"], capture_output=True, text=True, check=True).stdout
    changed = sorted({line.split("  ", 1)[-1].removeprefix("./") for line in set(now.splitlines()) ^ set(kept.read_text().splitlines())})
    if changed:
        return f"The build is older than {', '.join(changed[:4])}{' and more' if len(changed) > 4 else ''}."
    return ""


# ---------------------------------------------------------------- running


def run_case(c: Case) -> list[dict]:
    """One case, or one process that answers for several."""
    box = None

    shutil.rmtree(RESULTS / "failures" / c.id, ignore_errors=True)   # what an earlier run kept is no longer the news

    def work():
        nonlocal box
        box = Box(c.id, c.timeout)
        said = c.run(box)
        box.kept_from_claude()
        return said

    made = judge(c, time.monotonic(), work)
    rows = made if isinstance(made, list) else [made]
    if not rows:
        rows = [row(c.id, c.suite, "fail", "it gave no result", 0)]
    if box:
        failed = [r for r in rows if r["status"] == "fail"]
        kept = box.close(c.id if failed else None)
        for r in failed:
            r["kept"] = kept
    return rows


def run_batch(cases: list[Case]) -> list[dict]:
    started = time.monotonic()
    try:
        rows = cases[0].batch(cases)
        silent = {c.id for c in cases} - {r["id"] for r in rows}
        return rows + [row(i, cases[0].suite, "fail", "the shared process gave no result for this case", 0) for i in sorted(silent)]
    except (Exception, SystemExit) as e:  # noqa: BLE001
        ms = int((time.monotonic() - started) * 1000)
        return [row(c.id, c.suite, "fail", f"the shared process failed: {e}", ms) for c in cases]


class Report:
    def __init__(self) -> None:
        self.rows: list[dict] = []
        self.lock = threading.Lock()

    def add(self, rows: list[dict]) -> None:
        marks = {"ok": "ok   ", "fail": "FAIL ", "known": "known", "skip": "skip "}
        with self.lock:
            for r in rows:
                self.rows.append(r)
                said = r["detail"].split(" [")[0] if r["status"] == "known" else r["detail"]
                print(f"{marks[r['status']]} {r['id']}" + ("" if r["status"] == "ok" else ": " + " / ".join(said.splitlines())),
                      flush=True)
                if r.get("kept"):
                    print(f"      sandbox kept in {r['kept']}")


class GuardWatch:
    """Listens for writes the guard refused, so a case that shrugs off the refusal is still reported."""

    def __init__(self) -> None:
        self.log = open(RUN.folder / "guard.log", "w+")
        self.proc = subprocess.Popen(
            ["/usr/bin/log", "stream", "--style", "compact", "--predicate", f'eventMessage CONTAINS "{bed.GUARD_TAG}"'],
            stdout=self.log, stderr=subprocess.DEVNULL)
        self.heard = False

    def connect(self) -> None:
        """The log takes a moment to connect, and a listener that hears nothing would pass every run. So it has to hear this."""
        probe = bed.REAL_SUPPORT.parent / ".guard-probe"
        for _ in range(40):
            subprocess.run(["/usr/bin/sandbox-exec", "-f", str(RUN.guard), "/usr/bin/touch", str(probe)], capture_output=True)
            time.sleep(0.25)
            if ".guard-probe" in Path(self.log.name).read_text(errors="replace"):
                self.heard = True
                break

    def verdict(self) -> dict:
        listening = self.proc.poll() is None
        refused = self.refused()
        if not listening:
            return row("guard-real-files", "guard", "fail", "the log of refused writes stopped during the run, so it proves nothing", 0)
        if not self.heard:
            return row("guard-real-files", "guard", "fail", "the log of refused writes said nothing about a write that was refused, so it proves nothing", 0)
        if refused:
            return row("guard-real-files", "guard", "fail", "tried to write outside the sandbox: " + "; ".join(refused[:12]), 0)
        return row("guard-real-files", "guard", "ok", "nothing tried to write to this Mac's own Lectern files", 0)

    def close(self) -> None:
        if self.proc.poll() is None:
            self.proc.kill()
        Path(self.log.name).unlink(missing_ok=True)

    def refused(self) -> list[str]:
        time.sleep(1)
        self.proc.terminate()
        self.proc.wait()
        text = Path(self.log.name).read_text(errors="replace")
        mine = ("Lectern", "MeetingRecorder", "meeting-transcriber", "Meetings", "LaunchAgents", ".config/")
        hits = set()
        for line in text.splitlines():
            if "deny" in line and "file-write" in line:
                path = line.split(" /", 1)[-1].split(bed.GUARD_TAG)[0].strip()
                who = line.split("Sandbox: ", 1)[-1].split("(")[0]
                if any(m in path for m in mine) and "/.guard-probe" not in path:
                    hits.add(f"{who} -> /{path}")
        return sorted(hits)


def clear_leftovers() -> None:
    """The sandboxes, processes and log listeners of runs that were killed."""
    for folder in Path(tempfile.gettempdir()).glob("lectern-bed-*"):
        profile = folder / "guard.sb"
        owner = re.search(r"lectern-bed-guard-(\d+)", profile.read_text()) if profile.exists() else None
        if owner and not running(int(owner[1])):
            shutil.rmtree(folder, ignore_errors=True)
    for pid, plans in bed.at_work():
        if not plans.exists() and "/lectern-bed-" in str(plans):
            bed.end_process(pid)
    for line in subprocess.run(["/bin/ps", "-Axo", "pid=,command="], capture_output=True, text=True, errors="replace").stdout.splitlines():
        found = re.match(r"\s*(\d+) /usr/bin/log stream .*lectern-bed-guard-(\d+)", line)
        if found and not running(int(found[2])):
            bed.end_process(int(found[1]), signal.SIGTERM)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("targets", nargs="*", help="suites, case ids, or patterns")
    parser.add_argument("--suite", action="append", help="a suite to run; repeatable")
    parser.add_argument("--all", action="store_true", help="also the optional suites")
    parser.add_argument("--failed", action="store_true", help="rerun what failed the last time it ran")
    parser.add_argument("--known", action="store_true", help="the known bugs")
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--part", help="1/3 for the first of three machines that share a run")
    share_of = parser.add_mutually_exclusive_group()
    share_of.add_argument("--without-linux", action="store_true", help="leave out the cases that a Linux machine runs in the same run on GitHub")
    share_of.add_argument("--linux", action="store_true", help="only those cases")
    parser.add_argument("--learn-linux", type=Path, metavar="FOLDER", help="write linux.json from the reports of runs on Linux in this folder")
    parser.add_argument("--times", type=Path, metavar="FOLDER", help="write times.json from the reports of GitHub's runs in this folder")
    parser.add_argument("--jobs", type=int, default=max(2, (os.cpu_count() or 4) // 2))
    parser.add_argument("--build", action="store_true", help="build the app first when the code is newer")
    parser.add_argument("--stale-ok", action="store_true", help="test the app as built, even if the code is newer")
    parser.add_argument("--keep", action="store_true", help="keep every sandbox")
    parser.add_argument("--python", help="the Python that runs the pipeline")
    parser.add_argument("--coverage", action="store_true", help="record which code the run reaches")
    args = parser.parse_args()

    broken = load_suites()
    if args.times:
        print(learn_times(args.times))
        return 0
    if args.learn_linux:
        print(learn_linux(args.learn_linux))
        return 0
    state = read_state()
    if args.targets or args.suite or args.failed:
        for r in broken:
            print(f"not loaded: {r['detail']}", file=sys.stderr)
        # What failed may be in the suite that no longer loads, so --failed keeps every broken one.
        broken = [r for r in broken if args.failed or r["suite"] in args.targets]
    chosen = select(args, state, {r["suite"] for r in broken})
    if args.linux or args.without_linux:
        theirs = on_linux()
        chosen = [c for c in chosen if (c.id in theirs) == args.linux]
    if args.part:
        chosen = share(chosen, args.part)
    if args.list:
        for c in chosen:
            print(f"{c.suite:12} {c.id:44} {c.about.splitlines()[0] if c.about else ''}")
        print(f"{len(chosen)} cases" + ("" if args.all or args.targets else f"; optional suites: {', '.join(sorted(OPTIONAL))}"))
        return 0
    if args.known:
        suites = {c.suite for c in chosen}
        bugs = {i: r["detail"].split(" [")[0] for i, r in state.items() if r["status"] == "known" and r["suite"] in suites}
        bugs.update({c.id: c.known for c in chosen if c.known})
        for i in sorted(bugs):
            print(f"{i}\n    {bugs[i]}")
        print(f"{len(bugs)} known bugs")
        return 0
    if not chosen and not broken:
        print("Nothing to run.")
        return 0

    if bed.LINUX and bed.online():
        sys.exit("On Linux nothing keeps a case from the internet, so the bed runs only where there is none: "
                 "docker run --network none, or sudo unshare --net as in .github/workflows/mac-tests.yml.")
    why = "" if bed.LINUX else stale_build()
    if why and args.build:
        subprocess.run([str(bed.APP / "build.sh"), "--build-only"], check=True)
    elif why and not (args.stale_ok and RUN.binary.exists()):
        sys.exit(f"{why} Run app/build.sh --build-only, or app/testbed.sh --build.")

    if not any(c.suite in OPTIONAL for c in chosen):   # those say how fast the models are
        with suppress(OSError):   # it is as low as it goes
            os.nice(10)   # whoever is using the Mac goes first
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("stopped"))   # a kill tidies up as Ctrl-C does
    clear_leftovers()
    RESULTS.mkdir(parents=True, exist_ok=True)
    CACHE.mkdir(parents=True, exist_ok=True)
    RUN.folder = Path(tempfile.mkdtemp(prefix="lectern-bed-")).resolve()
    RUN.python = args.python or bed.pipeline_python()
    RUN.keep = args.keep
    if not bed.LINUX:
        RUN.guard = RUN.folder / "guard.sb"
        RUN.guard.write_text(bed.guard_profile())
    recorder = None
    source = bed.BUILT_APP
    if args.coverage:
        import coverage_run
        RUN.coverage = True
        recorder = coverage_run.Recorder()
        source = recorder.app
        RUN.python, RUN.env = recorder.python, recorder.env
    else:
        bed.compile_python()
    if not bed.LINUX:
        RUN.binary = bed.clone_app(RUN.folder, source=source)

    started = time.monotonic()
    report, watch = Report(), None if bed.LINUX else GuardWatch()
    report.add(broken)
    try:
        if watch:
            watch.connect()
        batches: dict = {}
        for c in chosen:
            if c.batch:
                batches.setdefault(c.batch, []).append(c)
        single = [c for c in chosen if not c.batch]
        # Longest first, so one slow case does not run alone at the end. What this Mac measured itself counts before times.json.
        ms = expected(chosen, {**known_times(), **{i: r["ms"] for i, r in state.items()}})
        work = [(run_case, c, c.serial, ms[c.id]) for c in single]
        work += [(run_batch, group, group[0].serial, sum(ms[c.id] for c in group)) for group in batches.values()]
        work.sort(key=lambda w: -w[3])
        # The serial ones come after all the others, one at a time.
        for serial, workers in ((False, max(1, args.jobs)), (True, 1)):
            with ThreadPoolExecutor(max_workers=workers) as pool:
                jobs = [pool.submit(do, what) for do, what, alone, _ in work if alone == serial]
                try:
                    for job in as_completed(jobs):
                        report.add(job.result())
                except BaseException:   # Ctrl-C or a kill: do not work through the rest of the list first
                    for job in jobs:
                        job.cancel()
                    bed.stop_everything()
                    raise
        if watch:
            report.add([watch.verdict()])
        if recorder:
            recorder.report()
    finally:
        if watch:
            watch.close()
            bed.forget_workers()
        if args.keep:
            (RUN.folder / "guard.sb").unlink(missing_ok=True)   # by which the next run would know the folder, and clear it away
            print(f"sandboxes: {RUN.folder}")
        else:
            shutil.rmtree(RUN.folder, ignore_errors=True)

    for r in report.rows if args.linux else []:
        if r["status"] == "skip":   # the Macs leave it out, so nobody ran it
            r.update(ok=False, status="fail", detail=f"it was skipped on Linux, and the Macs leave it out: {r['detail']}")
    return finish(report.rows, state, time.monotonic() - started)


def finish(rows: list[dict], state: dict, seconds: float) -> int:
    rows.sort(key=lambda r: (r["suite"], r["id"]))
    count = {s: sum(r["status"] == s for r in rows) for s in ("ok", "fail", "known", "skip")}
    now = datetime.now().isoformat(timespec="seconds")
    summary = {"ok": not count["fail"], "at": now, "system": sys.platform, "seconds": round(seconds, 1), "total": len(rows), **count, "results": rows}
    SUMMARY.write_text(json.dumps(summary, indent=2) + "\n")
    # A run of one suite must not forget what failed in the others, so the latest row of each case is kept.
    known_ids = {c.id for c in CASES}
    state = {i: r for i, r in state.items() if i in known_ids or r.get("part") in known_ids or r["suite"] == "guard"}
    ran_parts = {r.get("part") for r in rows if r.get("part")}
    state = {i: r for i, r in state.items() if r.get("part") not in ran_parts}
    state.update({r["id"]: {**r, "at": now} for r in rows})
    STATE.write_text(json.dumps(state, indent=1) + "\n")

    suites: dict[str, list[dict]] = {}
    for r in rows:
        suites.setdefault(r["suite"], []).append(r)
    print()
    for name, group in suites.items():
        bad = sum(r["status"] == "fail" for r in group)
        notes = [f"{n} {word}" for word, n in (("known bugs", sum(r["status"] == "known" for r in group)),
                                                ("skipped", sum(r["status"] == "skip" for r in group))) if n]
        print(f"  {name:12} {sum(r['status'] == 'ok' for r in group):4} ok  {bad or '':>3}{' FAILED' if bad else ''}"
              f"{'  ' + ', '.join(notes) if notes else ''}")
    for r in rows:
        if r["status"] == "fail":
            print(f"\nFAIL {r['id']}\n     {r['detail']}")
    print(f"\ntestbed: {count['ok']} passed, {count['fail']} failed, {count['known']} known bugs, "
          f"{count['skip']} skipped in {seconds:.0f} s")
    return 0 if not count["fail"] else 1


if __name__ == "__main__":
    sys.exit(main())
