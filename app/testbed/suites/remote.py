"""The accurate pass on a GPU host: what is sent and what comes back, and what becomes of a lecture when the host is down, loses its job or cannot do it."""
import json
import os
import re
import time
import wave
from pathlib import Path

from bed import ENGINE, FAKES, PIPELINE, RUN, Box, case, checked, expect, ffmpeg, load_json, same, tone
from suites.nightly import disk_gone

ONE, TWO, THREE = (f"2026-11-0{day} 14.10 Calculus" for day in (4, 5, 6))
SAID = "Today we continue with the derivative. It is the limit of a quotient."
BETTER = "Today we continue with the second derivative."
# The night window is closed and one round is all a run gets: a host needs neither the night nor a wait.
ENV = {"ACCURATE_HOST": "me@gpu-box", "ACCURATE_WAIT_MINUTES": "0", "NOTES": "0", "NIGHT_START": "0", "NIGHT_END": "0"}
DOWN = {"fail": {"": [255, "ssh: connect to host gpu-box port 22: Operation timed out"]}}

# What state() says about one lecture on its way.
DRAFT = ({ONE: "draft"}, [], 0)
SENT = ({ONE: "draft"}, [ONE], 1)
DONE = ({ONE: "accurate", f"{ONE}.fast": "draft"}, [], 0)

# What macOS lacks, or must not really do: each writes down that it ran. bin/gpu takes the next jobs off the queue.
PROGRAMS = {
    "bin/flock": 'echo "flock $1" >> "$HOME/steps"\n: >> "$1"\nshift\nexec "$@"',
    "bin/nvidia-smi": '[ -s "$HOME/memory" ] || exit 0\nhead -n 1 "$HOME/memory" | tr " " "\\n"\nsed 1d "$HOME/memory" > "$HOME/memory.new"\nmv "$HOME/memory.new" "$HOME/memory"',
    "bin/sleep": 'echo "sleep $1" >> "$HOME/steps"',
    "FOLDER/venv/bin/python": f'echo "python $*" >> "$HOME/steps"\nexec "{FAKES}/bin/venv-python" "$@"',
    "bin/gpu": f'export HOME="$(cd "$(dirname "$0")/.." && pwd)"\nexport PATH="$HOME/bin:{Path(ffmpeg.exe).parent}:/usr/bin:/bin"\n'
               'cd\nhead -n "$1" processes > now\nsed "1,$1d" processes > later\nmv later processes\nsh now',
}


def draft(box: Box, *names: str, accurate="cohere2", folder="meeting-asr") -> None:
    "Recordings of one class that the fast pass has just finished, and a host with an empty queue."
    box.json("work/models.json", {"fast": "v2", "accurate": accurate})
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc\n@folder: ~/School/MATH101/Lectures\nderivative\n")
    box.plan("fluidaudiocli", {"text": SAID})
    for name, script in PROGRAMS.items():
        box.write(f"host/{name.replace('FOLDER', folder)}", f"#!/bin/sh\n{script}\n").chmod(0o755)
    box.pipeline(*[tone(box.inbox / "Calculus" / name, 3, 300 + 50 * i) for i, name in enumerate(names or [f"{ONE}.m4a"])], env=ENV)


def night(box: Box, *args, env: dict = {}) -> list[str]:
    "One run of the nightly agent, and what it said about the accurate pass (without times and job numbers)."
    done = box.pipeline("--nightly", *args, env={**ENV, **env})
    return [re.sub(r", job \S+\)", ")", line[20:]) for line in done.stdout.splitlines()
            if "accurate" in line and " got " not in line]


def gpu(box: Box, jobs: int = 9, **answer) -> None:
    "The host works off its queue: the real run.sh of every job, with a stand-in for the model."
    box.plan("venv-python", answer or {"text": {"0": BETTER}})
    box.run([box.root / "host/bin/gpu", jobs], ok=None)


def jobs(box: Box) -> dict[Path, dict]:
    "The jobs this Mac keeps a note of, in the order they were sent."
    notes = {f: load_json(f) for f in (box.caches / "meeting-transcriber-remote").glob("*.json")}
    return dict(sorted(notes.items(), key=lambda note: note[1]["sent"]))


def folders(box: Box, folder="meeting-asr") -> list[Path]:
    return sorted(p for p in (box.root / "host" / folder / "jobs").glob("*") if p.is_dir())


def recording(box: Box, job: dict) -> bytes:
    return (box.root / "host/meeting-asr/jobs" / job["job"] / "input.m4a").read_bytes()


def state(box: Box) -> tuple:
    "Every transcript's status, the lectures this Mac has a job for, and how many job folders the host holds."
    return ({p.stem: load_json(p)["status"] for p in box.transcripts.rglob("*.json") if p.name != "index.json"},
            [Path(j["draft"]).stem + (" failed" if j.get("failed") else "") for j in jobs(box).values()],
            len(folders(box)))


def later(box: Box, hours: float) -> None:
    "Time passes: every job was sent, or failed, that much longer ago."
    for f, job in jobs(box).items():
        box.json(f, {k: v - hours * 3600 if k in ("sent", "failed") else v for k, v in job.items()})


def contents(box: Box) -> dict[str, str]:
    "What the class's transcripts say, file by file."
    folder = box.transcripts / "Calculus"
    return {f: (folder / f).read_text() for f in box.files(folder)}


@case("remote", "what-is-sent")
def what_is_sent(box: Box):
    "The host gets the original recording, the draft's sentences with the class's words, the worker and the job script, once."
    draft(box)
    box.plan("pmset", {"ac": False})
    same(night(box), [f"accurate pass: sent {ONE} to me@gpu-box (CohereLabs/cohere-transcribe-2.0, 00:03 audio)",
                      "accurate pass on me@gpu-box: 0 finished, 1 sent, 1 waiting there, 1 draft(s) left"], "the log")
    job, = folders(box)
    same(box.files(job), ["accurate_worker.py", "input.m4a", "languages.py", "run.sh", "segments.json"], "the job's files")
    same((job / "input.m4a").read_bytes() == (box.meetings / f"Processed/Calculus/{ONE}.m4a").read_bytes(), True, "the recording")
    same((job / "accurate_worker.py").read_bytes() == (ENGINE / "accurate_worker.py").read_bytes(), True, "the worker")
    spec = load_json(job / "segments.json")
    same([[s, t] for _, _, s, t in spec["segments"]],
         [["Speaker 1", "Today we continue with the derivative."], ["Speaker 1", "It is the limit of a quotient."]], "segments")
    same(spec["hotwords"], ["derivative"], "hotwords")
    same((box.root / "host/processes").read_text().split(), ["sh", f"meeting-asr/jobs/{job.name}/run.sh", "meeting-asr"], "the job started")


@case("remote", "closed-folder")
def closed_folder(box: Box):
    "When macOS does not let the nightly run read Transcripts, a job the host has finished is kept, and so is what a cloud client has read."
    draft(box)
    night(box)
    gpu(box)
    kept = box.json("caches/meeting-transcriber-cloud/a.json", {})
    before = jobs(box), folders(box), (box.transcripts / "index.json").read_text()
    box.transcripts.chmod(0o300)
    try:
        done = box.pipeline("--nightly", env=ENV, ok=False)
    finally:
        box.transcripts.chmod(0o755)
    same((jobs(box), folders(box), (box.transcripts / "index.json").read_text()), before, "the jobs and the catalog")
    expect(kept.exists(), "the cloud client's answers are gone")
    expect("accurate pass skipped: cannot read" in done.stdout, done.stdout)
    night(box)
    same(state(box), DONE, "when the folder is open again")


@case("remote", "disk-gone-for-a-moment")
def gone_for_a_moment(box: Box):
    "Unplugged when the run asks the host, the disk's drafts are not taken for deleted: the result waits there for the next run."
    draft(box)
    night(box)
    gpu(box)
    before = sorted(map(str, jobs(box))), folders(box)
    disk_gone(box, env=ENV)
    same((sorted(map(str, jobs(box))), folders(box)), before, "the job, and its folder on the host")
    night(box)
    same(state(box), DONE, "with the disk back")
    same(len(box.calls("venv-python")), 1, "times the host did it")


@case("remote", "name-used-again")
def name_used_again(box: Box):
    "While the host is at work the lecture is deleted, and another recording gets its name. It does not get the first one's words."
    draft(box)
    night(box)
    gpu(box, text={"0": "The words of the first recording."})
    for f in [*(box.transcripts / "Calculus").iterdir(), *(box.meetings / "Processed/Calculus").iterdir()]:
        f.unlink()
    draft(box)
    night(box)
    same(state(box), SENT, "the next run sends the new one")
    gpu(box)
    night(box)
    same((state(box), "first recording" in contents(box)[f"{ONE}.md"]), (DONE, False), "and its words")


@case("remote", "handoff")
def handoff(box: Box):
    "One run sends, later runs wait without sending again, and the run after the host is done brings the accurate transcript."
    draft(box)
    before = contents(box)
    same(sorted(before), [f"{ONE}{ext}" for ext in (".json", ".md", ".srt")], "the draft's files")
    night(box)
    same(state(box), SENT, "after the first run")
    sent = jobs(box)
    same((night(box, env={"NIGHT_END": "24"}), box.calls("venv-python")), ([], []), "a run by night, while the host is busy")
    same((state(box), jobs(box)), (SENT, sent), "after that run")
    gpu(box)
    said = night(box)
    same(state(box), DONE, "after the host is done")
    same(said[-1], "accurate pass on me@gpu-box: 1 finished, 0 sent, 0 waiting there, 0 draft(s) left", "the summary")
    after = contents(box)
    kept = {f.replace(ONE, f"{ONE}.fast"): text for f, text in before.items()}
    same({f: text for f, text in after.items() if f not in before}, kept, "the draft that is kept")
    now = json.loads(after[f"{ONE}.json"])
    same((" ".join(t["text"] for t in now["turns"]), now["engine"], now["accurate_model"], now["ready"], now["audio"]),
         (f"{BETTER} It is the limit of a quotient.", "cohere-asr", "cohere2", True, f"Processed/Calculus/{ONE}.m4a"), "the transcript")
    course = box.home / "School/MATH101/Lectures"
    same({f: (course / f).read_text() for f in box.files(course)}, {f: after[f] for f in before}, "the course folder")
    same([(e["stem"], e["pass"]) for e in load_json(box.transcripts / "index.json")["lectures"]], [(ONE, "accurate")], "the index")
    copies = len(box.calls("scp"))
    same((night(box), state(box), len(box.calls("scp"))), ([], DONE, copies), "a run with nothing to do")


def nightly_on_a_fast_clock(box: Box, *args, setup: str = "", nap: str = "", wait: int = 10) -> dict:
    "One nightly run in which a wait takes no time. `nap` runs during each wait. Answers with the waits and the log."
    return box.python(f"""
import contextlib, io, runpy, shutil, subprocess, time
passed, naps, real_time, real_sleep, log = 0, [], time.time, time.sleep, io.StringIO()
def sleep(seconds):
    global passed
    if seconds < 1:
        return real_sleep(seconds)
    passed += seconds
    naps.append(seconds)
    {nap or 'pass'}
time.time, time.sleep = lambda: real_time() + passed, sleep
{setup}
sys.argv = [{str(PIPELINE)!r}, "--nightly", *{args!r}]
with contextlib.redirect_stdout(log):
    try:
        runpy.run_path(sys.argv[0], run_name="__main__")
    except SystemExit as end:
        out(dict(exit=end.code, naps=naps, log=[line[20:] for line in log.getvalue().splitlines() if "accurate pass" in line]))
""", env={**ENV, "ACCURATE_WAIT_MINUTES": wait})


@case("remote", "one-run-waits-for-the-host")
def one_run(box: Box):
    "A run looks again every 30 s while jobs are out, sends a draft that turns up meanwhile, and ends when all are back."
    draft(box, f"{ONE}.m4a", f"{TWO}.m4a")
    aside = box.root / "aside"
    aside.mkdir()
    for f in (box.transcripts / "Calculus").glob(f"{TWO}.*"):
        f.rename(aside / f.name)
    box.plan("venv-python", {"text": {"0": BETTER}})
    run = nightly_on_a_fast_clock(box, nap=f"subprocess.run([{str(box.root / 'host/bin/gpu')!r}, '9']); "
                                           f"[shutil.move(f, {str(box.transcripts / 'Calculus')!r}) for f in Path({str(aside)!r}).glob('*')]")
    same((run["exit"], run["naps"]), (0, [30, 30]), "the waits")
    same(run["log"][-1], "accurate pass on me@gpu-box: 2 finished, 2 sent, 0 waiting there, 0 draft(s) left", "the summary")
    same(state(box), ({s: "accurate" for s in (ONE, TWO)} | {f"{s}.fast": "draft" for s in (ONE, TWO)}, [], 0), "in the end")


@case("remote", "one-run-gives-up-waiting")
def gives_up(box: Box):
    "ACCURATE_WAIT_MINUTES ends the wait for a slow host, --limit counts for the whole run, and the job stays listed for the next."
    draft(box, f"{ONE}.m4a", f"{TWO}.m4a")
    run = nightly_on_a_fast_clock(box, "--limit", "1", wait=2)
    same((run["exit"], run["naps"]), (0, [30] * 4), "the waits")
    same(state(box), ({ONE: "draft", TWO: "draft"}, [ONE], 1), "in the end")


@case("remote", "limit")
def limit(box: Box):
    "--limit sends that many drafts, oldest first, and the next run goes on with the rest."
    draft(box, f"{ONE}.m4a", f"{TWO}.m4a", f"{THREE}.m4a")
    now = time.time()
    for age, stem in enumerate((TWO, THREE, ONE)):
        os.utime(box.transcripts / f"Calculus/{stem}.json", (now, now - age * 60))
    night(box, "--limit", 2)
    same(state(box)[1], [ONE, THREE], "sent first")
    night(box, "--limit", 2)
    same(state(box), ({s: "draft" for s in (ONE, TWO, THREE)}, [ONE, THREE, TWO], 3), "after the second run")


@case("remote", "host-down")
def host_down(box: Box):
    "While the host cannot be reached drafts wait: one log line for each outage, a marker for the app, no work on this Mac."
    draft(box)
    marker = box.caches / "meeting-transcriber-remote/unreachable"
    line = "accurate pass: me@gpu-box unreachable, drafts wait for it: ssh: connect to host gpu-box port 22: Operation timed out"
    box.plan("ssh", DOWN)
    same((night(box), marker.exists(), state(box)), ([line], True, DRAFT), "the first run of an outage")
    same((night(box, env={"NIGHT_END": "24"}), marker.exists(), state(box)), ([], True, DRAFT), "the second run of an outage, by night")
    box.plan("ssh", {})
    night(box)
    same((marker.exists(), state(box)), (False, SENT), "after the outage")
    later(box, 7)
    box.plan("ssh", DOWN)
    same((night(box), marker.exists(), state(box)), ([line], True, SENT), "the next outage, with a job out")
    same(box.calls("venv-python"), [], "work for this Mac's own accurate model")
    same(box.calls("osascript")[1:], [], "notifications after the fast pass")


@case("remote", "host-does-not-answer")
def host_hangs(box: Box):
    "A host that takes the connection and then says nothing counts as unreachable; the run does not hang with it."
    draft(box)
    box.plan("ssh", {"sleep": 15})
    # 120 s of patience, a hundred times as fast
    run = nightly_on_a_fast_clock(box, setup="patient = subprocess.run\nsubprocess.run = lambda *a, timeout=None, **k: patient(*a, timeout=timeout and timeout / 100, **k)")
    same((run["exit"], run["log"]), (0, ["accurate pass: me@gpu-box unreachable, drafts wait for it: no answer in 1 s"]), "the run")
    same(state(box), DRAFT, "in the end")


@case("remote", "copy-breaks-off")
def copy_breaks(box: Box):
    "A recording that is only half copied leaves nothing on the host and no job here; the others go out, and the next run sends it."
    draft(box, f"{ONE}.m4a", f"{TWO}.wav")
    box.plan("scp", {"fail": {"input.m4a": [1, "scp: write remote: No space left on device"]}})
    said = night(box)
    same((len(said), said[0].startswith(f"accurate pass: could not send {ONE} to me@gpu-box: ")), (3, True), "the log")
    both = {ONE: "draft", TWO: "draft"}
    same(state(box), (both, [TWO], 1), "after the broken copy")
    same(box.files(folders(box)[0]), ["accurate_worker.py", "input.wav", "languages.py", "run.sh", "segments.json"], "the other lecture's job")
    box.plan("scp", {})
    night(box)
    same(state(box), (both, [TWO, ONE], 2), "after the next run")


@case("remote", "no-room-on-host")
def no_room(box: Box):
    "A host that cannot make the job folder is written down once a run, and the draft goes out when it can again."
    draft(box)
    box.plan("ssh", {"fail": {"mkdir": [1, "mkdir: cannot create directory: No space left on device"]}})
    said = night(box)
    same((len(said), said[0].startswith(f"accurate pass: could not send {ONE} to me@gpu-box"), "No space left" in said[0]), (1, True, True), "the log")
    same(state(box), DRAFT, "after the run")
    box.plan("ssh", {})
    night(box)
    same(state(box), SENT, "after the next run")


@case("remote", "host-dies-mid-copy")
def dies_mid_copy(box: Box):
    "When the connection dies during the upload the draft waits; the next run sends it whole, and the torn copy is swept up days later."
    draft(box)
    box.plan("scp", {"fail": {"input.m4a": [255, "lost connection"]}})
    box.plan("ssh", {"fail": {"rm -rf": DOWN["fail"][""]}})
    same(night(box), [f"accurate pass: me@gpu-box unreachable, drafts wait for it: {DOWN['fail'][''][1]}"], "the log")
    same(state(box), ({ONE: "draft"}, [], 1), "after the broken upload")
    torn, = folders(box)
    box.plan("scp", {})
    box.plan("ssh", {})
    night(box)
    same(state(box), ({ONE: "draft"}, [ONE], 2), "after the next run")
    job, = jobs(box).values()
    same(recording(box, job) == Path(job["audio"]).read_bytes(), True, "the recording")
    os.utime(torn, (time.time() - 4 * 86400,) * 2)
    night(box)
    same((state(box), [f.name for f in folders(box)]), (SENT, [job["job"]]), "four days later")


@case("remote", "answer-to-the-start-is-lost")
def start_is_lost(box: Box):
    "If the connection drops as the job is started, the lecture is sent again and still comes back once."
    draft(box)
    box.plan("ssh", {"drop": "setsid"})
    night(box)
    same(state(box), DRAFT, "after the dropped connection")
    box.plan("ssh", {})
    night(box)
    same(state(box), SENT, "after the next run")
    gpu(box)
    night(box)
    same(state(box), DONE, "in the end")


@case("remote", "mac-dies-mid-copy")
def mac_dies(box: Box):
    "A run killed during the upload leaves no job behind, and the next run sends the lecture."
    draft(box)
    box.plan("scp", {"hold": True})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env=ENV)
    box.until("the upload did not start", lambda: box.calls("scp"))
    box.stop(run)
    same(state(box), ({ONE: "draft"}, [], 1), "after the kill")
    box.plan("scp", {})
    night(box)
    same(state(box), ({ONE: "draft"}, [ONE], 2), "after the next run")


@case("remote", "two-runs-at-once")
def two_at_once(box: Box):
    "A second nightly run started during an upload leaves at once, and the lecture goes out once."
    draft(box)
    box.plan("scp", {"hold": True})
    first = box.start([RUN.python, PIPELINE, "--nightly"], env=ENV)
    box.until("the upload did not start", lambda: box.calls("scp"))
    same((night(box), first.poll()), ([], None), "the second run, and the first one still at it")
    box.plan("scp", {})
    same((first.wait(20), len(box.calls("scp")), state(box)), (0, 2, SENT), "when the first is done")


@case("remote", "job-fails")
def job_fails(box: Box):
    "A job the host could not do is logged with the host's own words, holds up nothing, and is sent again after 24 hours."
    draft(box, f"{ONE}.m4a", f"{TWO}.m4a")
    night(box)
    gpu(box, 1, fail="torch.OutOfMemoryError: CUDA out of memory")
    gpu(box)
    said = night(box)
    same(said[0], f"accurate pass FAILED on me@gpu-box for {ONE} (exit 1), trying again in 24 h: torch.OutOfMemoryError: CUDA out of memory", "the log")
    after = {ONE: "draft", TWO: "accurate", f"{TWO}.fast": "draft"}
    same(state(box), (after, [f"{ONE} failed"], 0), "after the failure")
    later(box, 23)
    same((nightly_on_a_fast_clock(box), state(box)), ({"exit": 0, "naps": [], "log": []}, (after, [f"{ONE} failed"], 0)), "23 hours later")
    later(box, 2)
    night(box)
    same(state(box), (after, [ONE], 1), "25 hours later")
    gpu(box)
    night(box)
    same(state(box), ({**after, ONE: "accurate", f"{ONE}.fast": "draft"}, [], 0), "in the end")


@case("remote", "unreadable-on-the-host")
def unreadable_there(box: Box):
    "When the host's ffmpeg cannot read the recording, the model is not started and the log says what ffmpeg said."
    draft(box)
    night(box)
    (folders(box)[0] / "input.m4a").write_text("not audio")
    gpu(box)
    said = night(box)
    same(box.calls("venv-python"), [], "calls of the model")
    expect(re.fullmatch(rf"accurate pass FAILED on me@gpu-box for {ONE} \(exit [1-9]\d*\), trying again in 24 h: \S.*", said[0]), f"the log: {said}")
    same(state(box), ({ONE: "draft"}, [f"{ONE} failed"], 0), "after the failure")


@case("remote", "job-lost")
def job_lost(box: Box):
    "A job without a result is left alone for 6 hours, and longer while the host still has it queued; then it is sent again."
    draft(box)
    night(box)
    first = folders(box)
    queue = box.root / "host/processes"
    waiting = queue.read_text()
    queue.write_text("")
    later(box, 5)
    same((night(box), folders(box)), ([], first), "5 hours without a trace of it")
    queue.write_text(waiting)
    later(box, 2)
    same((night(box), folders(box)), ([], first), "7 hours, still queued on the host")
    queue.write_text("sh meeting-asr/jobs/some-other-job/run.sh meeting-asr\n")
    said = night(box)
    same(said[0], f"accurate pass: no result for {ONE} from me@gpu-box after 6 h, sending again", "the log")
    same((state(box), folders(box) == first), (SENT, False), "7 hours, gone from the host")
    gpu(box)
    night(box)
    same(state(box), DONE, "in the end")


def deleted(box: Box):
    for f in (box.transcripts / "Calculus").glob(f"{ONE}.*"):
        f.unlink()


def redone_here(box: Box):
    box.plan("venv-python", {"text": {"0": "Redone on this Mac."}})
    night(box, "--force", env={"ACCURATE_HOST": ""})


def overtaken(box: Box, change, lectures: dict):
    "When the draft is gone, or already accurate, the job is dropped here and on the host, and its result changes nothing."
    draft(box)
    night(box)
    change(box)
    left = contents(box)
    gpu(box)
    night(box)
    same((state(box), contents(box)), ((lectures, [], 0), left), "after the next run")


case("remote", "draft-deleted-meanwhile", args=(deleted, {}))(overtaken)
case("remote", "upgraded-meanwhile", args=(redone_here, DONE[0]))(overtaken)


@case("remote", "renamed-meanwhile")
def renamed(box: Box):
    "A lecture renamed while its job is out gets its accurate version under the new name, and is not sent a second time."
    draft(box, "2026-11-04 14.10 Week 9.m4a")
    night(box)
    same(state(box)[1], ["2026-11-04 14.10 Calculus Week 9"], "sent")
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, Week 9\n")
    box.pipeline("--rename-all")
    same((night(box), state(box)), ([], SENT), "after the rename")
    gpu(box)
    night(box)
    same(state(box), DONE, "in the end")


@case("remote", "recording-gone-meanwhile")
def recording_gone(box: Box):
    "A recording deleted while its job is out does not cost the lecture its accurate version."
    draft(box)
    night(box)
    (box.meetings / f"Processed/Calculus/{ONE}.m4a").unlink()
    gpu(box)
    night(box)
    same(state(box), DONE, "in the end")


@case("remote", "no-recording")
def no_recording(box: Box):
    "A draft whose recording is missing is named and skipped, the others go out, and --audio-dir finds it elsewhere."
    draft(box, f"{ONE}.m4a", f"{TWO}.m4a")
    sound = box.write(f"stick/{ONE}.m4a", "")
    (box.meetings / f"Processed/Calculus/{ONE}.m4a").rename(sound)
    same(night(box)[0], f"accurate pass: no audio for {ONE} ({ONE}.m4a), skipping", "the log")
    both = {ONE: "draft", TWO: "draft"}
    same(state(box), (both, [TWO], 1), "after the first run")
    night(box, "--audio-dir", sound.parent)
    same(state(box), (both, [TWO, ONE], 2), "with --audio-dir")
    same(recording(box, list(jobs(box).values())[1]) == sound.read_bytes(), True, "the recording")


def moved_recording(box: Box, name: str):
    "A recording filed in another folder of Processed is still found by its name."
    draft(box, name)
    (box.meetings / "Processed/Calculus" / name).rename(box.write(f"meetings/Processed/Old term/{name}", ""))
    night(box)
    same(len(jobs(box)), 1, "jobs sent")


case("remote", "recording-moved", args=(f"{ONE}.m4a",))(moved_recording)
case("remote", "recording-moved-brackets", args=("2026-11-04 14.10 Quiz review [2].m4a",))(moved_recording)


@case("remote", "result-copy-breaks-off")
def result_breaks(box: Box):
    "When the connection dies while the result is fetched, the draft, the job and the host's result stay as they are, and the next run gets it."
    draft(box)
    night(box)
    gpu(box)
    before = contents(box)
    box.plan("scp", {"fail": {"acc.json": [255, "lost connection"]}})
    box.pipeline("--nightly", env=ENV, ok=None)
    same((state(box), contents(box)), (SENT, before), "after the broken copy")
    box.plan("scp", {})
    night(box)
    same(state(box), DONE, "after the next run")


@case("remote", "result-copy-breaks-off-quietly")
def result_breaks_quietly(box: Box):
    "Losing the connection while a result is fetched is an outage like any other: a log line, not a crashed run."
    draft(box)
    night(box)
    gpu(box)
    box.plan("scp", {"fail": {"acc.json": [255, "lost connection"]}})
    with checked():
        lines = night(box)
    same(len(lines), 1, "log lines")


@case("remote", "no-room-for-the-result")
def no_room_for_result(box: Box):
    "When this Mac's disk is full while a result is fetched, the result stays on the host, and the next run fetches it."
    draft(box)
    night(box)
    gpu(box)
    box.plan("scp", {"fail": {"acc.json": [1, 'scp: write local "acc.json": No space left on device']}})
    night(box)
    same(state(box), SENT, "after the full disk")
    box.plan("scp", {})
    night(box)
    same(state(box), DONE, "after the next run")


@case("remote", "useless-result")
def useless_result(box: Box):
    "A result without a word in it leaves that lecture a draft and does not keep the other lectures from finishing."
    draft(box, f"{ONE}.m4a", f"{TWO}.m4a")
    night(box)
    gpu(box, 1, turns=[])
    gpu(box)
    box.pipeline("--nightly", env=ENV, ok=None)
    same(state(box)[0], {ONE: "draft", TWO: "accurate", f"{TWO}.fast": "draft"}, "the lectures")


@case("remote", "nothing-heard")
def nothing_heard(box: Box):
    "A result that is nearly all the draft's own words is no transcript: the draft stays, and goes out again a day later."
    draft(box)
    night(box)
    gpu(box, turns=[{"speaker": "Speaker 1", "start": 0, "end": 3, "text": "word " * 40, "kept_draft": True}])
    done = box.pipeline("--nightly", env=ENV)
    expect("heard next to nothing: 40 of 40 words" in done.stdout, done.stdout)
    same(state(box)[:2], ({ONE: "draft"}, [f"{ONE} failed"]), "the lecture and its job")
    later(box, 25)
    box.pipeline("--nightly", env=ENV)
    box.pipeline("--nightly", env=ENV)
    gpu(box)
    box.pipeline("--nightly", env=ENV)
    same(state(box)[0], DONE[0], "after the next try")


@case("remote", "damaged-job-file")
def damaged_job(box: Box):
    "An empty job file, left by a full disk or a power cut, does not stop the pass for the other lectures."
    draft(box)
    box.write("caches/meeting-transcriber-remote/20261104-150000-1-0.json", "")
    box.pipeline("--nightly", env=ENV, ok=None)
    same(len(folders(box)), 1, "jobs on the host")


@case("remote", "host-goes-after-the-result")
def goes_after(box: Box):
    "If the host goes away right after a result is filed, the next run only tidies up and the transcript is not touched again."
    draft(box)
    night(box)
    gpu(box)
    box.plan("ssh", {"fail": {"rm -rf": DOWN["fail"][""]}})
    night(box)
    same(state(box), (DONE[0], [ONE], 1), "after the outage")
    left = contents(box)
    box.plan("ssh", {})
    same((night(box), state(box), contents(box)), ([], DONE, left), "after the next run")


@case("remote", "names-from-hell")
def hostile_names(box: Box):
    "Spaces, quotes, a leading dash, shell code and other scripts in a file name change nothing: every lecture goes out and comes back."
    names = ["-rf notes", "Bob's \"maths\" $(touch pwned) `touch pwned`; touch pwned", "a & b * [1] ~ # %", "講義 é ½"]
    draft(box, *[f"{n}.m4a" for n in names])
    night(box)
    same([box.files(f) for f in folders(box)], [["accurate_worker.py", "input.m4a", "languages.py", "run.sh", "segments.json"]] * 4, "the files of each job")
    same([Path(j["audio"]).name for j in jobs(box).values() if recording(box, j) != Path(j["audio"]).read_bytes()], [], "jobs with another recording")
    gpu(box)
    night(box)
    same(state(box), ({n: "accurate" for n in names} | {f"{n}.fast": "draft" for n in names}, [], 0), "in the end")
    same([f for f in box.files() if "pwned" in Path(f).name and not Path(f).name.startswith("Bob")], [], "files the names made")


@case("remote", "old-leftovers")
def leftovers(box: Box):
    "Job folders older than two days are cleared off the host; newer ones, and everything outside jobs/, are left."
    draft(box)
    host = box.root / "host/meeting-asr"
    for name, days in (("jobs/old-job", 4), ("jobs/new-job", 1), ("bench-venv", 40)):
        box.write(f"host/meeting-asr/{name}/input.m4a", "x")
        os.utime(host / name, (time.time() - days * 86400,) * 2)
    for name in ("jobs/gpu.lock", "models.txt"):
        os.utime(box.write(f"host/meeting-asr/{name}", "x"), (time.time() - 40 * 86400,) * 2)
    night(box, "--limit", 0)
    same(box.files(host), ["bench-venv/input.m4a", "jobs/gpu.lock", "jobs/new-job/input.m4a", "models.txt", "venv/bin/python"], "what the host still has")


@case("remote", "long-queue")
def long_queue(box: Box):
    "A job that has waited days for the GPU is still queued on the host, so its files stay until its turn comes."
    draft(box)
    night(box)
    later(box, 4 * 24)
    os.utime(folders(box)[0], (time.time() - 4 * 86400,) * 2)
    night(box)
    same(state(box), SENT, "four days later")


def other_folder(box: Box, folder: str):
    "ACCURATE_REMOTE_DIR is where the jobs run on the host, and nothing beside it is touched."
    draft(box, folder=folder)
    box.write("host/gpu/thesis/chapter.tex", "years of work")
    os.utime(box.root / "host/gpu/thesis", (time.time() - 40 * 86400,) * 2)
    env = {"ACCURATE_REMOTE_DIR": folder}
    night(box, env=env)
    same((box.root / "host/gpu/thesis/chapter.tex").exists(), True, "another folder on the host is still there")
    gpu(box)
    night(box, env=env)
    same((state(box), folders(box, folder)), (DONE, []), "in the end")


case("remote", "folder-below-another", args=("gpu/asr",))(other_folder)
case("remote", "folder-with-a-space", args=("gpu asr",))(other_folder)


@case("remote", "job-script")
def job_script(box: Box):
    "On the host a job takes the shared lock, waits while anything else holds 1 GiB of the GPU, and runs the worker on 16 kHz mono sound."
    draft(box)
    night(box)
    box.write("host/memory", "2048 300\n1024\n1023 20\n")
    gpu(box)
    job, = folders(box)
    same((box.root / "host/steps").read_text().splitlines(),
         ["flock ../gpu.lock", "sleep 60", "sleep 60", "python accurate_worker.py audio.wav segments.json acc.json"], "the steps")
    same(box.files(job.parent), sorted(["gpu.lock", *(f"{job.name}/{f}" for f in (
        "acc.json", "accurate_worker.py", "audio.wav", "exit", "input.m4a", "languages.py", "run.sh", "segments.json", "worker.log"))]), "the files")
    same((job / "exit").read_text(), "0\n", "the exit code")
    with wave.open(str(job / "audio.wav")) as w:
        same((w.getnchannels(), w.getframerate(), round(w.getnframes() / 16000)), (1, 16000, 3), "the sound")
    call, = box.calls("venv-python")
    same({k: v for k, v in call["env"].items() if k in ("ACCURATE_BACKEND", "ACCURATE_MODEL")},
         {"ACCURATE_BACKEND": "cuda", "ACCURATE_MODEL": "CohereLabs/cohere-transcribe-2.0"}, "the worker's settings")


@case("remote", "model-in-the-job")
def model_in_job(box: Box):
    "Every accurate model on offer reaches the host as its GPU repo in a script sh can read; a broken choice falls back to the default."
    offered = {m["id"]: m["cuda"] for m in load_json(ENGINE / "models.json")["accurate"] if m["id"] != "off"}
    default = offered["cohere2"]
    rows = [({"accurate": i}, None, repo) for i, repo in offered.items()]
    rows += [({}, None, default), ({"accurate": "no-such-model"}, None, default), ({}, "Qwen/Qwen3-ASR-0.6B", "Qwen/Qwen3-ASR-0.6B"),
             ({"accurate": "cohere2"}, "Qwen/Qwen3-ASR-0.6B", default), ({}, "x; touch pwned", default)]
    got = box.python("""
import re, subprocess, models, transcribe_meetings
answers = []
for choice, env in json.loads(sys.argv[1]):
    Path(os.environ["MODEL_CONFIG"]).write_text(json.dumps(choice))
    os.environ.pop("ACCURATE_MODEL", None)
    if env:
        os.environ["ACCURATE_MODEL"] = env
    models.activate()
    script = transcribe_meetings.runner_script()
    parsed = subprocess.run(["/bin/sh", "-n"], input=script, text=True).returncode
    answers.append([parsed, re.findall(r'ACCURATE_BACKEND=cuda ACCURATE_MODEL=(.*) "\\$HOME', script)])
out(answers)
""", json.dumps([row[:2] for row in rows]))
    commits = load_json(ENGINE / "models.json")["revisions"]
    same(got, [[0, [f"{repo} ACCURATE_REVISION={commits[repo]}"]] for _, _, repo in rows], "sh -n, the model and its commit, by choice")


@case("remote", "chosen-model",
      known="accurate_model names the first catalogue entry with the same GPU repo, not the one that was chosen")
def chosen_model(box: Box):
    "The transcript says which model wrote it: the one that was chosen when the job was sent."
    draft(box, accurate="qwen17")
    night(box)
    gpu(box, model="Qwen/Qwen3-ASR-1.7B", text={"0": BETTER})
    same(box.calls("venv-python")[0]["env"]["ACCURATE_MODEL"], "Qwen/Qwen3-ASR-1.7B", "the worker's model")
    night(box)
    now = load_json(box.transcripts / f"Calculus/{ONE}.json")
    same((now["engine"], now["model"], now["accurate_model"]), ("qwen3-asr", "Qwen/Qwen3-ASR-1.7B", "qwen17"), "the transcript's model")


@case("remote", "model-changed-meanwhile",
      known="the .md header names the model that is chosen now, not the one that wrote the transcript")
def model_changed(box: Box):
    "Choosing another model while a job is out does not change what the transcript says wrote it."
    draft(box)
    night(box)
    box.json("work/models.json", {"fast": "v2", "accurate": "qwen17"})
    gpu(box)
    night(box)
    header = (box.transcripts / f"Calculus/{ONE}.md").read_text().splitlines()[4]
    same(header, f"- Accurate pass (Cohere Transcribe 2.0); the fast draft is kept as `{ONE}.fast.md`", "the header")


def stays_here(box: Box, setup):
    "With the accurate pass off or given to a cloud client, nothing leaves over SSH, whatever host is still named."
    draft(box)
    setup(box)
    nightly_on_a_fast_clock(box)   # the client is not there, and is asked again for a minute
    same((box.calls("ssh"), box.calls("scp")), ([], []), "calls over SSH")


def cloud(box: Box):
    box.json("work/cloud-clients.json", {"draft": None, "accurate": "mine", "clients": [
        {"id": "mine", "name": "Mine", "kind": "openai", "base_url": "http://127.0.0.1:9/v1", "model": "whisper-1"}]})
    box.json("work/cloud-keys.json", {"mine": "key"})


def off(box: Box):
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})


case("remote", "stays-here-pass-off", args=(off,))(stays_here)
case("remote", "stays-here-cloud", args=(cloud,))(stays_here)


@case("remote", "stays-here-no-host")
def no_host(box: Box):
    "Without a host the draft waits for the night on this Mac, and nothing leaves over SSH."
    draft(box)
    night(box, env={"ACCURATE_HOST": ""})
    same((box.calls("ssh"), box.calls("scp"), state(box)), ([], [], DRAFT), "calls over SSH, and the draft")


@case("remote", "host-taken-out",
      known="a lecture that was out when the GPU host was taken out of the settings stays 'On the GPU host' on Activity, also once this Mac has done it")
def host_taken_out(box: Box):
    "Once no GPU host is named, no lecture counts as being there."
    draft(box)
    night(box)
    night(box, env={"ACCURATE_HOST": ""})
    same(state(box)[1], [], "the lectures this Mac has a job for")


@case("remote", "imported-text")
def imported_text(box: Box):
    "Imported text has no recording to redo, so nothing about it goes to the host."
    draft(box)
    text = box.write("Guest talk.txt", "Speaker 1: Welcome to the guest talk about bridges.\n")
    box.pipeline(text, env={**ENV, "CLASSIFIER": "off"})
    night(box)
    same(state(box), ({**DRAFT[0], "Guest talk": "draft-only"}, [ONE], 1), "after the run")
