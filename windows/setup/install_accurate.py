"""The accurate pass's tools on this PC: torch for NVIDIA cards and what the model needs, in <support>\\venv.

    runtime\\python\\python.exe engine\\install_accurate.py            install, or say that everything is there
    runtime\\python\\python.exe engine\\install_accurate.py --check    only look

Lectern runs this when the accurate pass on this PC is chosen. It is a download of about 2 GB, so it can be stopped at any time and
goes on where it was: every package is downloaded by itself, and half a file is continued. The tools are put together
in venv.new and renamed when they work, so venv is always whole or not there.

Exit codes, as install-accurate.sh has them on the Mac: 0 done, 75 no answer from the server, 28 the disk is full,
1 anything else. 4: the tools are there, but torch finds no NVIDIA card. Progress is on lines
"install-accurate: progress <bytes> <of bytes> <package>".
"""
from __future__ import annotations

import errno
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
PACKAGES = HERE / "accurate-cuda.txt"
WINDOWS = os.name == "nt"
NO_ANSWER, DISK_FULL, NO_CARD = 75, 28, 4
# 2.1 GB as a download and 3.5 GB unpacked (December 2026), and both are there for a moment.
NEEDED = 6_500_000_000
QUIET = {"creationflags": 0x08000000} if WINDOWS else {}  # no console window


class Problem(Exception):
    def __init__(self, text: str, code: int = 1):
        super().__init__(text)
        self.code = code


def say(text: str) -> None:
    print(f"install-accurate: {text}", flush=True)


def support() -> Path:
    if os.environ.get("LECTERN_SUPPORT"):
        return Path(os.environ["LECTERN_SUPPORT"])
    return Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "Lectern"


def python_of(venv: Path) -> Path:
    return venv / ("Scripts/python.exe" if WINDOWS else "bin/python")


def wanted() -> str:
    return hashlib.sha256(PACKAGES.read_bytes()).hexdigest()


def whole(venv: Path) -> bool:
    """The mark is written last, and names the list the tools were made from."""
    try:
        return (venv / "lectern.txt").read_text("ascii").strip() == wanted() and python_of(venv).is_file()
    except OSError:
        return False


def run(*command: object, **more) -> subprocess.CompletedProcess:
    return subprocess.run([str(c) for c in command], text=True, encoding="utf-8", errors="replace",
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **QUIET, **more)


def pip(venv: Path, *args: object, step: str) -> None:
    done = run(python_of(venv), "-X", "utf8", "-m", "pip", "--disable-pip-version-check", "--no-input", *args)
    if done.returncode == 0:
        return
    print(done.stdout[-4000:], flush=True)
    if "No space left" in done.stdout or "Errno 28" in done.stdout:
        raise Problem("the disk is full", DISK_FULL)
    if any(sign in done.stdout for sign in ("NewConnectionError", "ConnectTimeout", "ReadTimeout", "getaddrinfo",
                                            "Connection aborted", "Max retries")):
        raise Problem("the server does not answer", NO_ANSWER)
    raise Problem(f"pip could not {step}")


def download(url: str, sha: str, dest: Path, tell) -> None:
    """Goes on with half a file, also one from an earlier try."""
    part = dest.with_name(dest.name + ".part")
    for attempt in range(8):
        have = part.stat().st_size if part.exists() else 0
        ask = urllib.request.Request(url, headers={"Range": f"bytes={have}-"} if have else {})
        try:
            with urllib.request.urlopen(ask, timeout=30) as answer:
                # A server that starts over sends 200 instead of 206.
                with open(part, "ab" if answer.status == 206 else "wb") as out:
                    have = out.tell()
                    while block := answer.read(1 << 20):
                        out.write(block)
                        have += len(block)
                        tell(have)
        except urllib.error.HTTPError as error:
            if error.code != 416:  # 416: there is nothing after what we have
                if error.code < 500:
                    raise Problem(f"{url} answers {error.code}") from error
                time.sleep(3)
                continue
        except OSError as error:
            if error.errno == errno.ENOSPC:
                raise Problem("the disk is full", DISK_FULL) from error
            time.sleep(min(3 * (attempt + 1), 15))
            continue
        with open(part, "rb") as file:
            right = hashlib.file_digest(file, "sha256").hexdigest() == sha
        if right:
            rename(part, dest)
            return
        # Cut off without an error gives a file that is too short, which goes on. Anything else starts over.
        if attempt % 2:
            part.unlink()
    raise Problem(f"{dest.name} did not come down whole", NO_ANSWER)


def size_of(url: str) -> int:
    try:
        with urllib.request.urlopen(urllib.request.Request(url, method="HEAD"), timeout=30) as answer:
            return int(answer.headers.get("Content-Length") or 0)
    except (OSError, ValueError):
        return 0


def install(base: Path) -> None:
    venv, new, old = base / "venv", base / "venv.new", base / "venv.old"
    if not venv.exists() and old.exists():
        old.rename(venv)  # stopped between the two renames below
    if whole(venv):
        say("everything was there")
        return
    if not PACKAGES.is_file():
        raise Problem(f"the list of packages is missing ({PACKAGES})")
    wheels = base / "Caches/accurate-wheels"
    wheels.mkdir(parents=True, exist_ok=True)
    there = sum(p.stat().st_size for p in wheels.iterdir())
    if shutil.disk_usage(base).free < NEEDED - there:
        raise Problem(f"the disk needs {(NEEDED - there) / 1e9:.0f} GB free", DISK_FULL)
    for leftover in (new, old):
        shutil.rmtree(leftover, ignore_errors=True)
    say("preparing")
    made = run(sys.executable, "-m", "venv", new)
    if made.returncode:
        print(made.stdout[-4000:], flush=True)
        raise Problem("could not make a venv")

    # pip works out the list and names every file with its SHA-256; the files themselves are downloaded here, because
    # pip starts a file of 2 GB over when it was stopped.
    report = wheels / "report.json"
    pip(new, "install", "--dry-run", "--ignore-installed", "--only-binary", ":all:", "--quiet", "--report", report,
        "-r", PACKAGES, step="work out the packages")
    files = []
    for item in json.loads(report.read_text("utf-8"))["install"]:
        url = item["download_info"]["url"]
        sha = item["download_info"].get("archive_info", {}).get("hashes", {}).get("sha256")
        name = urllib.parse.unquote(Path(urllib.parse.urlparse(url).path).name)
        if not sha:
            raise Problem(f"the server names no SHA-256 for {name}")
        files.append((name, url, sha))
    sizes = {name: (wheels / name).stat().st_size if (wheels / name).exists() else size_of(url) for name, url, _ in files}
    total, before, told = sum(sizes.values()), 0, 0.0
    for name, url, sha in sorted(files):
        def tell(have: int) -> None:
            nonlocal told
            if time.monotonic() - told > 1:
                told = time.monotonic()
                say(f"progress {before + have} {max(total, before + have)} {name.split('-')[0]}")
        if not (wheels / name).exists():  # a finished one was checked before it got its name
            download(url, sha, wheels / name, tell)
        before += sizes[name]
    say(f"progress {total} {total} installing")
    pip(new, "install", "--no-index", "--no-deps", "--no-compile", *[wheels / name for name, _, _ in files],
        step="install the packages")
    check(new)
    (new / "lectern.txt").write_text(wanted(), "ascii")

    if venv.exists():
        rename(venv, old)
    try:
        rename(new, venv)
    except OSError:
        if old.exists():
            old.rename(venv)
        raise
    shutil.rmtree(old, ignore_errors=True)
    shutil.rmtree(wheels, ignore_errors=True)
    say("done")


def rename(source: Path, dest: Path) -> None:
    for attempt in range(20):
        try:
            source.rename(dest)
            return
        except PermissionError:  # a virus scanner is reading the new files
            if attempt == 19:
                raise
            time.sleep(0.5)


def check(venv: Path) -> None:
    done = run(python_of(venv), "-c", os.environ.get("LECTERN_ACCURATE_CHECK") or "import torch, transformers")
    if done.returncode:
        print(done.stdout[-4000:], flush=True)
        raise Problem("the new tools do not start")


def card(venv: Path) -> bool:
    return run(python_of(venv), "-c", "import torch, sys; sys.exit(not torch.cuda.is_available())").returncode == 0


def main() -> int:
    base = support()
    if "--check" in sys.argv[1:]:
        return 0 if whole(base / "venv") else 1
    base.mkdir(parents=True, exist_ok=True)
    # One at a time. Windows and Linux both let go of the lock when the program ends, however it ends.
    with open(base / "install-accurate.lock", "a+b") as lock:
        try:
            if WINDOWS:
                import msvcrt
                lock.seek(0)
                msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            say("another one is already at work")
            return 1
        try:
            install(base)
        except Problem as problem:
            say(str(problem))
            return problem.code
        except OSError as error:
            say(str(error))
            return DISK_FULL if error.errno == errno.ENOSPC else 1
    if not os.environ.get("LECTERN_ACCURATE_CHECK") and not card(base / "venv"):
        say("there is no NVIDIA card that torch can use, or its driver is missing")
        return NO_CARD
    return 0


if __name__ == "__main__":
    sys.exit(main())
