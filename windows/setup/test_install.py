"""Installs Lectern-Setup.exe on this PC, uses it, updates it and removes it. For a test machine: it asks for --yes.

    python windows/setup/test_install.py Lectern-Setup-0.1.0.exe --stub <folder of the published stub> --yes
        what Setup itself does: a recording that runs is saved, a Lectern that won't close stops the update, ...
    python windows/setup/test_install.py Lectern-Setup-0.1.0.exe --clip speech.wav --says speech.txt --yes
        the real app: the clip goes from the Inbox to a transcript, and nothing is left running
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

LOCAL = Path(os.environ["LOCALAPPDATA"])
APP = LOCAL / "Programs/Lectern"
SUPPORT = LOCAL / "Lectern"
RUNTIME = SUPPORT / "runtime"
SIGN_IN = r"Software\Microsoft\Windows\CurrentVersion\Run"
PYTHON = RUNTIME / "python/python.exe"
SYSTEM = Path(os.environ["SYSTEMROOT"])
# As on a PC with nothing else installed: no other Python, ffmpeg or DLLs to fall back on.
BARE = {**{k: v for k, v in os.environ.items() if not k.upper().startswith("PYTHON")},
        "PATH": f"{SYSTEM / 'System32'};{SYSTEM}"}
WINE = "WINELOADER" in os.environ or "WINEPREFIX" in os.environ
failed: list[str] = []


def check(what: str, good: object, detail: object = "") -> None:
    print(("  ok    " if good else "  FAIL  ") + what + (f": {detail}" if detail != "" and not good else ""), flush=True)
    if not good:
        failed.append(what)


def run(*command: object, timeout: float = 120, **more) -> subprocess.CompletedProcess:
    return subprocess.run([str(c) for c in command], capture_output=True, text=True, encoding="utf-8",
                          errors="replace", timeout=timeout, **more)


def setup(exe: Path, log: Path, *more: str) -> int:
    code = run(exe, "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", f"/LOG={log}", *more, timeout=400).returncode
    print(f"  Setup ended with {code}")
    return code


def uninstall(log: Path, *more: str) -> int:
    """The uninstaller goes on for a moment in a copy of itself."""
    code = run(APP / "unins000.exe", "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", f"/LOG={log}", *more).returncode
    for _ in range(120):   # its own file goes first, and Lectern's Python after that
        if code or not (APP / "unins000.exe").exists() and log.exists() and "Log closed." in log.read_text("utf-8", "replace"):
            break
        time.sleep(0.5)
    time.sleep(1)
    return code


def ours() -> list[str]:
    """Everything that runs from Lectern's folders."""
    if WINE:
        return []
    listed = run("powershell", "-NoProfile", "-Command",
                 "Get-CimInstance Win32_Process | Where-Object ExecutablePath | ForEach-Object ExecutablePath").stdout
    roots = tuple(str(p).lower() for p in (APP, SUPPORT))
    return [line for line in listed.splitlines() if line.lower().startswith(roots)]


def tasks() -> dict[str, bool]:
    """Lectern's scheduled tasks, and whether each is on."""
    if WINE:
        return {}
    listed = run("powershell", "-NoProfile", "-Command",
                 r"Get-ScheduledTask -TaskPath '\Lectern\*' -ErrorAction SilentlyContinue |"
                 " ForEach-Object { $_.TaskName + '=' + $_.State }").stdout
    return {line.split("=")[0]: line.split("=")[1].strip() != "Disabled" for line in listed.splitlines() if "=" in line}


def installed(exe: Path, log: Path) -> None:
    print("Install")
    check("Setup succeeds", setup(exe, log) == 0, log)
    for path in (APP / "Lectern.exe", APP / "engine/transcribe_meetings.py", APP / "engine/models.json", PYTHON,
                 RUNTIME / "bin/ffmpeg.exe", RUNTIME / "version.txt", APP / "licences/ffmpeg.txt", APP / "licences/pypdf.txt"):
        check(f"{path.name} is there", path.is_file())
    check("nothing is left of the unpacking", not list(SUPPORT.glob("runtime.*")))
    credits = (APP / "licences/README.txt").read_text("utf-8")
    check("the speech models are credited", all(w in credits for w in ("Moondream", "NVIDIA", "WeSpeaker", "Cohere", "pyannote", "CC BY 4.0")))
    link = Path(os.environ["APPDATA"]) / "Microsoft/Windows/Start Menu/Programs/Lectern.lnk"
    check("the Start menu has it", link.is_file())
    code = "import ssl, sqlite3, ctypes, venv, ensurepip, numpy, sherpa_onnx, transcribe_cpp, pypdf; print(sherpa_onnx.__version__, numpy.__version__)"
    done = run(PYTHON, "-c", code, env=BARE)
    check("Python starts, with sherpa-onnx, transcribe.cpp, numpy and pypdf", done.returncode == 0, done.stderr[-800:])
    if not WINE:   # made on Linux, it may have none
        code = "import importlib.machinery as m; m.SourceFileLoader.source_to_code = None; import transcribe_meetings, models, cloud_clients, numpy, sherpa_onnx"
        done = run(PYTHON, "-c", code, env=BARE, cwd=APP / "engine")
        check("Python finds a compiled copy of all it imports", done.returncode == 0, done.stderr[-800:])
    sound = SUPPORT / "test tone é.m4a"
    done = run(RUNTIME / "bin/ffmpeg.exe", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=d=2", "-c:a", "aac", sound, env=BARE)
    check("ffmpeg writes AAC", done.returncode == 0, done.stderr[-800:])
    done = run(RUNTIME / "bin/ffprobe.exe", "-v", "error", "-show_entries", "format=duration", "-of", "json", sound, env=BARE)
    check("ffprobe reads it", done.returncode == 0 and 1.9 < float(json.loads(done.stdout)["format"]["duration"]) < 2.2,
          done.stdout + done.stderr)
    sound.unlink(missing_ok=True)


def halfway(exe: Path, work: Path, key: str) -> None:
    """Whatever stops an update, the Lectern that was there works afterwards, all of it."""
    import winreg

    def value(path: str, name: str) -> str | None:
        try:
            with winreg.OpenKey(winreg.HKEY_CURRENT_USER, path) as opened:
                return winreg.QueryValueEx(opened, name)[0]
        except FileNotFoundError:
            return None

    def files() -> dict[str, int]:
        return {str(p.relative_to(LOCAL)): p.stat().st_size for folder in (APP, RUNTIME) for p in folder.rglob("*")
                # A Setup that was killed leaves a piece of itself, is-….tmp. The next update takes it away.
                if p.is_file() and not p.name.startswith(("unins", "is-")) and "__pycache__" not in p.parts}

    # The old version differs from the new one in these, so a mixture shows.
    (APP / "old.txt").write_text("old")
    (RUNTIME / "old.txt").write_text("old")
    (RUNTIME / "version.txt").write_text("old")
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key, 0, winreg.KEY_SET_VALUE) as opened:
        winreg.SetValueEx(opened, "DisplayVersion", 0, winreg.REG_SZ, "0.0.1")
    before = files()

    def as_before(how: str) -> None:
        now = files()
        check(f"{how}: the old Lectern is whole", now == before, sorted(set(now.items()) ^ set(before.items()))[:6])
        check(f"{how}: and its Python runs", PYTHON.is_file() and run(PYTHON, "-B", "-c", "import numpy", env=BARE).returncode == 0)
        check(f"{how}: and Windows lists it", value(key, "DisplayVersion") == "0.0.1", value(key, "DisplayVersion"))

    once = SIGN_IN + "Once"
    print("Update that dies between two renames, and Windows takes it back at the next sign-in")
    for after in ("runtime", "app"):
        check(f"Setup died after {after}", setup(exe, work / f"died-{after}.log", f"/breakoff={after}") not in (0, 7, 20))
        check(f"{after}: it was in the middle", files() != before)
        command = value(once, "LecternSetup")
        check(f"{after}: something is left to do at sign-in", command)
        if command:
            subprocess.run(command, timeout=60)
        as_before(after)
        check(f"{after}: the script is gone", not (SUPPORT / "setup-repair.cmd").exists())

    if not WINE:  # there a folder with an open file in it can be renamed, and no disk can be filled
        print("Update while another program holds a file")
        with open(APP / "engine/models.json"):
            check("Setup says so", setup(exe, work / "held.log") == 20)
        as_before("held")
        check("nothing is left to do", value(once, "LecternSetup") is None and not list(APP.parent.glob("Lectern.*")))

        print("Update that is killed while it unpacks")
        killed = subprocess.Popen([str(exe), "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"])
        for _ in range(1200):
            if Path(f"{APP}.new/Lectern.exe").exists():
                break
            time.sleep(0.05)
        check("it was unpacking", killed.poll() is None)
        run("taskkill", "/F", "/T", "/PID", killed.pid)
        killed.wait(20)
        time.sleep(1)
        as_before("killed")

        print("Update without room on the disk")
        full = SUPPORT / "full.bin"
        try:
            with open(full, "wb") as big:
                big.truncate(shutil.disk_usage(LOCAL).free - 200 * 1024 * 1024)
            check("Setup gives up", setup(exe, work / "full.log") == 7)
        finally:
            full.unlink(missing_ok=True)
        as_before("no room")

    print("Update after one that died")
    setup(exe, work / "died-again.log", "/breakoff=app")
    check("the next one succeeds", setup(exe, work / "after.log") == 0)
    check("Windows lists the new one", value(key, "DisplayVersion") not in (None, "0.0.1"))
    check("everything is the new one", not (APP / "old.txt").exists() and not (RUNTIME / "old.txt").exists() and PYTHON.is_file())
    check("nothing is left behind", value(once, "LecternSetup") is None and not list(APP.parent.glob("Lectern.*"))
          and not list(SUPPORT.glob("runtime.*")) and not (SUPPORT / "setup-repair.cmd").exists())
    # The dead ones left the tasks at rest. Lectern turns them on when it starts; the stand-in does not.


def with_stub(exe: Path, stub: Path, work: Path) -> None:
    """Setup's own promises, with a Lectern that does as it is told."""
    state = work / "stub"
    state.mkdir()
    os.environ["LECTERN_STUB"] = str(state)

    def start() -> subprocess.Popen:
        for name in ("asked", "quit", "saved", "stubborn"):
            (state / name).unlink(missing_ok=True)
        shutil.copyfile(stub / "Lectern.exe", APP / "Lectern.exe")
        app = subprocess.Popen([str(APP / "Lectern.exe")])
        for _ in range(200):
            if (state / "running").exists():
                break
            time.sleep(0.1)
        return app

    # What a user has by then.
    lecture = work / "Meetings/Transcripts/Physics/lecture.json"
    keep = [lecture, SUPPORT / "Models/some-model/model.onnx", SUPPORT / "settings.json",
            SUPPORT / "agents/meeting-transcriber.json", SUPPORT / "Recording/unsaved.wav"]
    for path in keep:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("precious")
    if not WINE:
        for name in ("Draft", "Nightly"):
            done = run("schtasks", "/Create", "/TN", rf"\Lectern\{name}", "/TR", str(APP / "Lectern.exe") + " --agent draft",
                       "/SC", "DAILY", "/ST", "03:00", "/F")
            check(f"the task {name} could be made", done.returncode == 0, done.stderr)
        run("schtasks", "/Change", "/TN", r"\Lectern\Nightly", "/DISABLE")

    def unharmed() -> None:
        check("everything of the user is untouched", all(p.is_file() and p.read_text() == "precious" for p in keep))

    print("Update while Lectern records")
    (state / "recording").write_text("a lecture")
    app = start()
    check("the update succeeds", setup(exe, work / "update.log") == 0)
    asked = (state / "asked").read_text().split("\n") if (state / "asked").exists() else []
    check("Setup asked first, then had the recording saved", asked[:2] == ["--quit", "--quit --save"], asked)
    check("the recording is saved", (state / "saved").exists())
    check("Lectern ended by itself", app.wait(20) == 0)
    check("Lectern.exe is the new one", (APP / "Lectern.exe").stat().st_size != (stub / "Lectern.exe").stat().st_size)
    if not WINE:
        check("the tasks are as they were", tasks() == {"Draft": True, "Nightly": False}, tasks())

    print("Update that Lectern started itself, but it was opened again and records")
    (state / "recording").write_text("a lecture")
    app = start()
    before = (APP / "Lectern.exe").stat().st_mtime_ns, PYTHON.stat().st_mtime_ns
    check("Setup gives up", setup(exe, work / "again-recording.log", "/startagain=window") == 7)
    asked = (state / "asked").read_text().split() if (state / "asked").exists() else []
    check("nobody asked it to stop the recording", asked == ["--quit"], asked)
    check("it still records", app.poll() is None and (state / "recording").exists())
    check("nothing changed", before == ((APP / "Lectern.exe").stat().st_mtime_ns, PYTHON.stat().st_mtime_ns))
    check("Lectern is told to offer it again", (SUPPORT / "update-postponed").is_file())
    (SUPPORT / "update-postponed").unlink(missing_ok=True)
    (state / "recording").unlink()
    if not WINE:
        check("the tasks are as they were", tasks() == {"Draft": True, "Nightly": False}, tasks())
    (state / "quit").write_text("")
    app.wait(20)

    print("Update while Lectern won't close")
    app = start()
    (state / "stubborn").write_text("")
    before = (APP / "Lectern.exe").stat().st_mtime_ns, PYTHON.stat().st_mtime_ns
    check("Setup gives up", setup(exe, work / "stubborn.log") != 0)
    check("nothing changed", before == ((APP / "Lectern.exe").stat().st_mtime_ns, PYTHON.stat().st_mtime_ns))
    check("Lectern still runs", app.poll() is None)
    if not WINE:
        check("the tasks are as they were", tasks() == {"Draft": True, "Nightly": False}, tasks())
    (state / "quit").write_text("")
    app.wait(20)

    unharmed()

    print("Update after the power went out in the middle of one")
    RUNTIME.rename(SUPPORT / "runtime.old")
    (SUPPORT / "runtime.new").mkdir()
    (SUPPORT / "runtime.new/half").write_text("")
    check("the update succeeds", setup(exe, work / "power.log") == 0)
    check("the runtime is whole", PYTHON.is_file() and not (RUNTIME / "half").exists())
    check("nothing is left of the unpacking", not list(SUPPORT.glob("runtime.*")))
    unharmed()

    print("Update that brings the same runtime")
    import winreg
    key = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\{7B0E4C52-6E0C-4B7B-9B53-3C1E0B7A9D11}_is1"
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key, 0, winreg.KEY_SET_VALUE) as opened:
        winreg.SetValueEx(opened, "DisplayVersion", 0, winreg.REG_SZ, "0.0.1")
    (RUNTIME / "same").write_text("")
    (APP / "engine/gone.py").write_text("")
    check("the update succeeds", setup(exe, work / "same.log") == 0)
    check("the runtime was left alone", (RUNTIME / "same").exists())
    check("a file that is no longer part of Lectern is gone", not (APP / "engine/gone.py").exists())

    unharmed()
    halfway(exe, work, key)
    unharmed()

    print("Uninstall")
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, SIGN_IN, 0, winreg.KEY_SET_VALUE) as opened:
        winreg.SetValueEx(opened, "Lectern", 0, winreg.REG_SZ, str(APP / "Lectern.exe") + " --background")
        winreg.SetValueEx(opened, "Someone else", 0, winreg.REG_SZ, "other.exe")
    check("it succeeds", uninstall(work / "uninstall.log") == 0)
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, SIGN_IN, 0, winreg.KEY_ALL_ACCESS) as opened:
        starts = [winreg.EnumValue(opened, i)[0] for i in range(winreg.QueryInfoKey(opened)[1])]
        check("Lectern no longer starts at sign-in, others do", "Lectern" not in starts and "Someone else" in starts, starts)
        winreg.DeleteValue(opened, "Someone else")
    check("the programs are gone", not (APP / "Lectern.exe").exists() and not RUNTIME.exists() and
          not (APP / "engine").exists(), list(APP.rglob("*"))[:5] if APP.exists() else "")
    if not WINE:
        check("the tasks are gone", not tasks(), tasks())
    for path in keep:
        check(f"{path.relative_to(path.parents[1])} is still there", path.is_file())

    print("Uninstall with everything")
    check("Setup succeeds once more", setup(exe, work / "again.log") == 0)
    check("it succeeds", uninstall(work / "everything.log", "/everything=yes") == 0)
    check("models and settings are gone", not any(path.exists() for path in keep[1:4]))
    check("the lecture and the unsaved recording are not", lecture.is_file() and keep[4].is_file())
    shutil.rmtree(SUPPORT)


def words(text: str) -> list[str]:
    return re.findall(r"[a-z']+", text.lower())


def updated_while_recording(exe: Path, clip: Path, work: Path) -> None:
    print("Update while the real Lectern records")
    lecture = work / "Lectures"
    os.environ["MEETINGS_DIR"] = str(lecture)  # also for the Lectern.exe --quit that Setup starts
    app = subprocess.Popen([str(APP / "Lectern.exe"), "--background", "--file-mic", str(clip.resolve())])
    time.sleep(6)
    run(APP / "Lectern.exe", "--record", timeout=30)
    time.sleep(5)
    check("Lectern records", app.poll() is None and run(APP / "Lectern.exe", "--quit").returncode == 3)
    check("the update succeeds", setup(exe, work / "update.log") == 0)
    check("Lectern has ended", app.poll() is not None and not ours(), ours())
    saved = [p for p in (lecture / "Inbox").glob("*") if p.suffix in (".m4a", ".wav")]
    length = run(RUNTIME / "bin/ffprobe.exe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0",
                 saved[0]).stdout.strip() if saved else ""
    check("the recording is in the Inbox and can be played", len(saved) == 1 and float(length or 0) > 3, (saved, length))
    print("Update that Lectern started itself")
    check("the update succeeds", setup(exe, work / "itself.log", "/startagain=background") == 0)
    time.sleep(5)
    check("Lectern runs again", any(line.lower().endswith("lectern.exe") for line in ours()), ours())
    check("and ends when it is asked", run(APP / "Lectern.exe", "--quit", timeout=100).returncode == 0)
    os.environ.pop("MEETINGS_DIR")


def with_app(exe: Path, clip: Path, says: str, work: Path) -> None:
    """A recording that lands in the Inbox becomes a transcript, the way the scheduled task does it."""
    print("The installed app")
    report = work / "selftest.log"
    code = run(APP / "Lectern.exe", "--selftest", report, env=BARE, timeout=300).returncode
    told = report.read_text("utf-8", "replace") if report.exists() else ""
    check("--selftest passes", code == 0, told[-3000:])
    check("it found the ffmpeg that Setup brought", "ffmpeg is there" in told, told[-3000:])

    unsaved = SUPPORT / "Recording/precious.txt"
    unsaved.parent.mkdir(parents=True, exist_ok=True)
    unsaved.write_text("precious")
    if not WINE:  # Wine lacks a function of Windows that Lectern uses on its way out
        updated_while_recording(exe, clip, work)
    check("the folder with unsaved recordings is untouched", unsaved.is_file())

    print("From the Inbox to a transcript")
    meetings = work / "Meetings"
    (meetings / "Inbox").mkdir(parents=True)
    env = {**BARE, "MEETINGS_DIR": str(meetings), "SETTLE_SECONDS": "0", "PYTHONUTF8": "1"}
    started = time.monotonic()
    done = run(PYTHON, APP / "engine/models.py", "download", "--draft", env=env, timeout=1200)
    print(f"  models: {time.monotonic() - started:.0f} s")
    check("the models come down", done.returncode == 0, (done.stdout + done.stderr)[-1500:])
    shutil.copyfile(clip, meetings / "Inbox/clip.wav")
    started = time.monotonic()
    done = run(APP / "Lectern.exe", "--agent", "draft", env=env, timeout=900)
    print(f"  draft: {time.monotonic() - started:.0f} s")
    check("the draft run succeeds", done.returncode == 0, (done.stdout + done.stderr)[-1500:])
    log = SUPPORT / "Logs/meeting-transcriber.log"
    if log.exists():
        shutil.copyfile(log, work / "engine.log")  # the workflow keeps it
    found = [p for p in (meetings / "Transcripts").rglob("*.json") if p.name != "index.json"]
    check("there is one transcript", len(found) == 1, log.read_text("utf-8", "replace")[-3000:] if log.exists() else found)
    if found:
        heard, said = set(words(found[0].read_text("utf-8"))), set(words(says))
        check("it has the words that were said", len(heard & said) >= 0.8 * len(said), sorted(said - heard))
    check("the recording is still there", any(p.suffix == ".wav" or p.suffix == ".m4a"
                                              for p in meetings.rglob("*") if p.is_file()))
    check("nothing is left running", not ours(), ours())
    recordings = {p: p.stat().st_size for p in meetings.rglob("*") if p.is_file()}

    print("Uninstall")
    check("it succeeds", uninstall(work / "uninstall.log") == 0)
    check("the programs are gone", not (APP / "Lectern.exe").exists() and not RUNTIME.exists())
    check("the folder with unsaved recordings is still there", unsaved.is_file())
    check("no task is left", not tasks(), tasks())
    check("no process is left", not ours(), ours())
    check("recordings and transcripts are as they were",
          recordings == {p: p.stat().st_size for p in meetings.rglob("*") if p.is_file()})


def main() -> int:
    ask = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ask.add_argument("setup", type=Path)
    ask.add_argument("--stub", type=Path)
    ask.add_argument("--clip", type=Path)
    ask.add_argument("--says", type=Path)
    ask.add_argument("--work", type=Path, default=Path(os.environ["TEMP"]) / "lectern-test")
    ask.add_argument("--yes", action="store_true", help="this PC is for tests")
    args = ask.parse_args()
    if not args.yes:
        ask.error("this installs and removes Lectern on this PC; add --yes on a test machine")
    if APP.exists() or RUNTIME.exists():
        ask.error("Lectern is installed here already, and this would remove it")
    shutil.rmtree(args.work, ignore_errors=True)
    args.work.mkdir(parents=True)
    installed(args.setup.resolve(), args.work / "install.log")
    if args.stub and not failed:
        with_stub(args.setup.resolve(), args.stub.resolve(), args.work)
    if args.clip and not failed:
        with_app(args.setup.resolve(), args.clip, args.says.read_text("utf-8"), args.work)
    print(f"{len(failed)} failed: {'; '.join(failed)}" if failed else "All good")
    return bool(failed)


if __name__ == "__main__":
    sys.exit(main())
