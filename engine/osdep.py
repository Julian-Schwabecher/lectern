"""What macOS and Windows do differently, so that the rest of the engine need not ask which one it runs on.

On the Mac each function does what the engine did before there was a Windows version.
"""

from __future__ import annotations

import base64
import contextlib
import errno
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import threading
import time
import uuid
from pathlib import Path

WINDOWS = sys.platform == "win32"
AGENT_FILES = {"meeting-transcriber": "draft", "meeting-transcriber.nightly": "nightly"}

if WINDOWS:
    import ctypes
    import msvcrt
    from ctypes import wintypes

    _k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    HANDLE = wintypes.HANDLE
    _INVALID = HANDLE(-1).value

    class _Overlapped(ctypes.Structure):
        _fields_ = [("Internal", ctypes.c_void_p), ("InternalHigh", ctypes.c_void_p),
                    ("Offset", wintypes.DWORD), ("OffsetHigh", wintypes.DWORD), ("hEvent", HANDLE)]

    class _Power(ctypes.Structure):
        _fields_ = [("ACLineStatus", ctypes.c_ubyte), ("BatteryFlag", ctypes.c_ubyte), ("BatteryLifePercent", ctypes.c_ubyte),
                    ("SystemStatusFlag", ctypes.c_ubyte), ("BatteryLifeTime", wintypes.DWORD), ("BatteryFullLifeTime", wintypes.DWORD)]

    class _BasicLimits(ctypes.Structure):
        _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
                    ("LimitFlags", wintypes.DWORD), ("MinimumWorkingSetSize", ctypes.c_size_t),
                    ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", wintypes.DWORD),
                    ("Affinity", ctypes.c_size_t), ("PriorityClass", wintypes.DWORD), ("SchedulingClass", wintypes.DWORD)]

    class _JobLimits(ctypes.Structure):
        _fields_ = [("Basic", _BasicLimits), ("Io", ctypes.c_uint64 * 6), ("ProcessMemoryLimit", ctypes.c_size_t),
                    ("JobMemoryLimit", ctypes.c_size_t), ("PeakProcessMemoryUsed", ctypes.c_size_t), ("PeakJobMemoryUsed", ctypes.c_size_t)]

    class _Guid(ctypes.Structure):
        _fields_ = [("bytes", ctypes.c_ubyte * 16)]

    def _api(name: str, result, *args):
        f = getattr(_k32, name)
        f.restype, f.argtypes = result, args
        return f

    _CreateFile = _api("CreateFileW", HANDLE, wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p,
                       wintypes.DWORD, wintypes.DWORD, HANDLE)
    _LockFileEx = _api("LockFileEx", wintypes.BOOL, HANDLE, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD,
                       ctypes.POINTER(_Overlapped))
    _UnlockFileEx = _api("UnlockFileEx", wintypes.BOOL, HANDLE, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, ctypes.POINTER(_Overlapped))
    _PeekNamedPipe = _api("PeekNamedPipe", wintypes.BOOL, HANDLE, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p,
                          ctypes.POINTER(wintypes.DWORD), ctypes.c_void_p)
    _CloseHandle = _api("CloseHandle", wintypes.BOOL, HANDLE)
    _OpenProcess = _api("OpenProcess", HANDLE, wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
    _WaitForSingleObject = _api("WaitForSingleObject", wintypes.DWORD, HANDLE, wintypes.DWORD)
    _GetSystemPowerStatus = _api("GetSystemPowerStatus", wintypes.BOOL, ctypes.POINTER(_Power))
    _SetThreadExecutionState = _api("SetThreadExecutionState", wintypes.DWORD, wintypes.DWORD)
    _CreateJobObject = _api("CreateJobObjectW", HANDLE, ctypes.c_void_p, wintypes.LPCWSTR)
    _SetInformationJobObject = _api("SetInformationJobObject", wintypes.BOOL, HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD)
    _AssignProcessToJobObject = _api("AssignProcessToJobObject", wintypes.BOOL, HANDLE, HANDLE)
    _GetCurrentProcess = _api("GetCurrentProcess", HANDLE)
    _SetPriorityClass = _api("SetPriorityClass", wintypes.BOOL, HANDLE, wintypes.DWORD)

    class _Blob(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("data", ctypes.c_void_p)]

    _crypt32 = ctypes.WinDLL("crypt32", use_last_error=True)
    _LocalFree = _api("LocalFree", ctypes.c_void_p, ctypes.c_void_p)
    for _f in (_crypt32.CryptProtectData, _crypt32.CryptUnprotectData):   # in, description, entropy, reserved, prompt, flags, out
        _f.restype = wintypes.BOOL
        _f.argtypes = [ctypes.POINTER(_Blob), ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p,
                       wintypes.DWORD, ctypes.POINTER(_Blob)]

    def _dpapi(work, data: bytes) -> bytes:
        buffer = ctypes.create_string_buffer(data, len(data))
        given, made = _Blob(len(data), ctypes.addressof(buffer)), _Blob()
        if not work(ctypes.byref(given), None, None, None, None, 1, ctypes.byref(made)):   # 1: CRYPTPROTECT_UI_FORBIDDEN
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            return ctypes.string_at(made.data, made.size)
        finally:
            _LocalFree(made.data)
else:
    import fcntl
    import plistlib
    import select


# ---------------------------------------------------------------- the process itself

_job = None   # the job object: Windows ends what is in it when its last handle is closed, however this process ended


def begin() -> None:
    """Called once by a program of the engine, before anything else. On Windows: UTF-8 for every file, pipe and the
    log, nothing it starts outlives it, and nothing it starts opens a console window."""
    if not WINDOWS:
        return
    _one_job()
    _no_windows()
    # Whoever sits at the PC comes before the transcription. The Mac's agents have that in their settings.
    _SetPriorityClass(_GetCurrentProcess(), 0x4000)   # BELOW_NORMAL_PRIORITY_CLASS, for what it starts too
    if not sys.flags.utf8_mode:
        # Python 3.12 reads and writes files in the code page of the country otherwise, and it can only be told at its start.
        env = {**os.environ, "PYTHONUTF8": "1", "LECTERN_PARENT": os.environ.get("LECTERN_PARENT") or str(os.getppid())}
        sys.stdout.flush()
        raise SystemExit(subprocess.run([sys.executable, *sys.orig_argv[1:]], env=env).returncode)


def _one_job() -> None:
    global _job
    if _job:
        return
    job = _CreateJobObject(None, None)
    limits = _JobLimits()
    limits.Basic.LimitFlags = 0x2000   # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    if job and _SetInformationJobObject(job, 9, ctypes.byref(limits), ctypes.sizeof(limits)) and _AssignProcessToJobObject(job, _GetCurrentProcess()):
        _job = job
    elif job:
        _CloseHandle(job)


def _no_windows() -> None:
    """ffmpeg, ssh and the others are console programs, and each would open a black window when the app starts Python without one."""
    if getattr(subprocess.Popen, "lectern", False):
        return
    start = subprocess.Popen.__init__

    def quietly(self, *args, **kw):
        kw["creationflags"] = kw.get("creationflags", 0) | subprocess.CREATE_NO_WINDOW
        for name, fd in (("stdout", 1), ("stderr", 2)):   # without a console of ours it would write to nowhere
            if kw.get(name) is None:
                with contextlib.suppress(OSError):
                    os.fstat(fd)
                    kw[name] = fd
        start(self, *args, **kw)

    subprocess.Popen.__init__ = quietly
    subprocess.Popen.lectern = True


class Parent:
    """The program that started this one, to find out when it is gone."""

    def __init__(self) -> None:
        self.pid = int(os.environ.get("LECTERN_PARENT") or os.getppid()) if WINDOWS else os.getppid()
        # Windows never gives a child another parent, and it gives numbers out again. So its handle is held.
        self.handle = _OpenProcess(0x100000, False, self.pid) if WINDOWS else None   # SYNCHRONIZE

    def gone(self) -> bool:
        if WINDOWS:
            return not self.handle or _WaitForSingleObject(self.handle, 0) == 0
        return self.pid == 1 or os.getppid() != self.pid


def end_with_children(proc: subprocess.Popen) -> None:
    """Stop a program that was started with **own_group(), and all it started."""
    if WINDOWS:
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(proc.pid)], capture_output=True)
        with contextlib.suppress(OSError):
            proc.kill()
    else:
        import signal
        os.killpg(proc.pid, signal.SIGKILL)


def own_group() -> dict:
    return {} if WINDOWS else {"start_new_session": True}


# ---------------------------------------------------------------- secrets


def protect(text: str) -> str:
    """A secret as a file keeps it. On Windows only this user of this PC can read it back (DPAPI), and the app writes
    the same form. Unchanged on the Mac."""
    if not WINDOWS or not text:
        return text
    return "dpapi:" + base64.b64encode(_dpapi(_crypt32.CryptProtectData, text.encode())).decode()


def unprotect(text: str) -> str:
    """The secret again. One that was never protected still reads; "" for one of another account or PC."""
    if not WINDOWS or not text.startswith("dpapi:"):
        return text
    try:
        return _dpapi(_crypt32.CryptUnprotectData, base64.b64decode(text[6:], validate=True)).decode()
    except (OSError, ValueError):
        return ""


# ---------------------------------------------------------------- folders and settings


def app_support() -> Path:
    """Lectern's files on Windows. The Mac's callers know their own, with the folder from before the rename."""
    if os.environ.get("LECTERN_SUPPORT"):
        return Path(os.environ["LECTERN_SUPPORT"])
    return Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData/Local") / "Lectern"


def documents() -> Path:
    """The Documents folder, which OneDrive likes to move."""
    if WINDOWS:
        with contextlib.suppress(OSError):
            import winreg
            with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders") as key:
                said = Path(os.path.expandvars(winreg.QueryValueEx(key, "Personal")[0]))
                if said.is_absolute():
                    return said
    return Path.home() / "Documents"


def meetings_dir() -> Path:
    return documents() / "Lectern" if WINDOWS else Path.home() / "Library/Mobile Documents/com~apple~CloudDocs/Meetings"


def caches_dir() -> Path:
    return app_support() / "Caches" if WINDOWS else Path.home() / "Library/Caches"


def is_link(folder: Path) -> bool:
    """Whether this folder is a link, or a junction of Windows, to another one."""
    try:
        found = os.lstat(folder)
    except OSError:
        return False
    return stat.S_ISLNK(found.st_mode) or WINDOWS and bool(found.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT)


def venv_python(venv: Path) -> Path:
    return venv / ("Scripts/python.exe" if WINDOWS else "bin/python")


def site_packages(venv: Path, package: str) -> bool:
    """Whether a venv has this package."""
    return any(venv.glob(f"Lib/site-packages/{package}" if WINDOWS else f"lib/python*/site-packages/{package}"))


def agent_file(agent: str) -> Path:
    folder = os.environ.get("LAUNCH_AGENTS_DIR")
    if WINDOWS:
        return (Path(folder) if folder else app_support() / "agents") / f"{agent}.json"
    user = os.environ.get("USER") or Path.home().name
    return Path(folder or Path.home() / "Library/LaunchAgents") / f"com.{user}.{agent}.plist"


def agent_settings(agent: str) -> dict | None:
    """What Lectern wrote into one of its agents, or None when it has no such agent. Raises when the file can't be read."""
    try:
        raw = agent_file(agent).read_bytes()
    except FileNotFoundError:
        return None
    # utf-8-sig: .NET and Notepad put a mark in front
    said = json.loads(raw.decode("utf-8-sig")) if WINDOWS else plistlib.loads(raw)
    return dict(said.get("EnvironmentVariables") or {})


def write_agent_settings(agent: str, settings: dict) -> None:
    """For the self-tests: the app writes the real ones."""
    path = agent_file(agent)
    path.parent.mkdir(parents=True, exist_ok=True)
    said = {"EnvironmentVariables": settings}
    path.write_bytes(json.dumps(said).encode() if WINDOWS else plistlib.dumps(said))


def is_agent(agent: str) -> bool:
    """Whether this run was started by that agent, and not by hand."""
    if WINDOWS:
        return os.environ.get("LECTERN_AGENT") == AGENT_FILES[agent]
    user = os.environ.get("USER") or Path.home().name
    return os.environ.get("XPC_SERVICE_NAME") == f"com.{user}.{agent}"


def kick(agent: str) -> None:
    """Start this agent now. Nothing happens while it is running."""
    if WINDOWS:
        cmd = ["schtasks", "/Run", "/TN", rf"\Lectern\{AGENT_FILES[agent].capitalize()}"]
    else:
        user = os.environ.get("USER") or Path.home().name
        cmd = ["launchctl", "kickstart", f"gui/{os.getuid()}/com.{user}.{agent}"]
    subprocess.run(cmd, capture_output=True)


# ---------------------------------------------------------------- files

NAME_LIMIT = 255   # letters in the name of a file. An emoji counts as two
PATH_LIMIT = 259   # and in a whole path on Windows, unless somebody changed the registry
WINDOWS_NAMES = WINDOWS   # whether names follow the rules of Windows. A test of ours turns it on elsewhere, for nothing but names
_FORBIDDEN = re.compile(r'[<>:"/\\|?*\x00-\x1f]')
_RESERVED = re.compile(r"(?:con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³])(?=\.|$)", re.I)


def longest_name(folder: Path) -> int:
    """How many letters the name of a file in this folder can have. Some are kept back in Windows for the hidden name under
    which save() writes, and never are there fewer than 60: a folder that deep needs long paths to be on."""
    return NAME_LIMIT if not WINDOWS_NAMES else max(60, min(NAME_LIMIT, PATH_LIMIT - len(os.path.abspath(folder)) - 1))


def possible_name(name: str) -> str:
    """A name Windows takes: what a lecture was called on a Mac, or what a model or person made of it, can have a question
    mark in it. Unchanged on the Mac."""
    if not WINDOWS_NAMES:
        return name
    name = _FORBIDDEN.sub(lambda m: {":": ".", '"': "'", "/": "-", "\\": "-", "|": "-", "<": "(", ">": ")"}.get(m[0], ""), name).rstrip(" .")
    return f"_{name}" if _RESERVED.match(name) else name or "_"


def open_shared(path: Path | str, mode: str = "r"):
    """open(), but the file can be renamed and deleted while it is open, as always on a Mac. mode: r, r+ or x+."""
    if not WINDOWS:
        return open(path, mode)
    access = 0x80000000 | (0x40000000 if "+" in mode or "x" in mode else 0)
    handle = _CreateFile(str(path), access, 7, None, 1 if "x" in mode else 3, 0x80, None)
    if handle in (None, _INVALID):
        code = ctypes.get_last_error()
        raise OSError(None, ctypes.FormatError(code).strip(), str(path), code)   # Python makes a FileNotFoundError of it, say
    fd = msvcrt.open_osfhandle(handle, os.O_RDWR if access & 0x40000000 else os.O_RDONLY)
    return open(fd, "r+" if "x" in mode else mode)


def lock(f, wait: bool = False) -> None:
    """Hold a file that is open, alone among all processes, until it is closed or this process ends in whatever way.
    BlockingIOError when another one holds it. Its contents can be read by everyone meanwhile."""
    if not WINDOWS:
        fcntl.flock(f, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
        return
    _lock_byte(f, 2 | (0 if wait else 1))   # LOCKFILE_EXCLUSIVE_LOCK, LOCKFILE_FAIL_IMMEDIATELY


def lock_shared(f) -> None:
    """The same, but others can hold it like this too. Nobody can hold it alone meanwhile."""
    if WINDOWS:
        _lock_byte(f, 1)
    else:
        fcntl.flock(f, fcntl.LOCK_SH | fcntl.LOCK_NB)


def _lock_byte(f, how: int) -> None:
    # Windows keeps others from reading what is locked. So one byte is, far behind the end of any file.
    where = _Overlapped(Offset=0, OffsetHigh=0x40000000)
    if not _LockFileEx(msvcrt.get_osfhandle(f.fileno()), how, 0, 1, 0, ctypes.byref(where)):
        code = ctypes.get_last_error()
        if code in (33, 997):   # ERROR_LOCK_VIOLATION, ERROR_IO_PENDING
            raise BlockingIOError(errno.EWOULDBLOCK, "another process holds it")
        raise ctypes.WinError(code)


def new_locked(path: Path):
    """A new file, open for writing and locked from its first moment."""
    if not WINDOWS:
        return open(os.open(path, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_EXLOCK, 0o644), "w")
    # Here there is a moment between the two. Who finds the plan of a save then finds it empty, and
    # finish_saves() leaves one that is so young alone.
    f = open_shared(path, "x+")
    lock(f, wait=True)
    return f


def to_disk(f) -> None:
    """Have what was written to f so far survive a power cut."""
    f.flush()
    if WINDOWS:
        os.fsync(f.fileno())   # FlushFileBuffers, which empties the disk's own cache too
        return
    try:
        fcntl.fcntl(f, fcntl.F_FULLFSYNC)
    except OSError:  # a network disk can't
        os.fsync(f.fileno())


def only_shared(f) -> bool:
    """Whether those who hold the lock of this file share it, as the account's sync does."""
    try:
        lock_shared(f)
    except BlockingIOError:
        return False
    if WINDOWS:
        where = _Overlapped(Offset=0, OffsetHigh=0x40000000)
        if not _UnlockFileEx(msvcrt.get_osfhandle(f.fileno()), 0, 1, 0, ctypes.byref(where)):
            raise ctypes.WinError(ctypes.get_last_error())
    else:
        fcntl.flock(f, fcntl.LOCK_UN)
    return True


def readable(fd: int, seconds: float | None = None) -> bool:
    """Whether a read of this pipe would not have to wait, also because its other end is closed. Waits so long for that, or for good."""
    if not WINDOWS:
        return bool(select.select([fd], [], [], seconds)[0])
    # Asked again and again: a thread that waits in a read holds up whatever else touches the pipe, such as starting a program.
    handle, there, began = msvcrt.get_osfhandle(fd), wintypes.DWORD(), time.monotonic()
    while True:
        if not _PeekNamedPipe(handle, None, 0, None, ctypes.byref(there), None) or there.value:   # it fails for a closed end and for a file
            return True
        waited = time.monotonic() - began
        if seconds is not None and waited >= seconds:
            return False
        time.sleep(0.002 if waited < 1 else 0.05)


PATIENCE = 8.0   # seconds a file may be held by a virus scanner, OneDrive or a reader before a rename gives up


def in_the_way(e: BaseException | None) -> bool:
    """Whether this error says that another program has the file open."""
    while e:
        if getattr(e, "winerror", None) in (5, 32, 33) and isinstance(e, OSError):   # access denied, sharing violation, lock violation
            return True
        e = e.__cause__
    return False


def patiently(work, *args):
    """Do this once more, for some seconds, while another program has the file open. A Mac does not mind."""
    if not WINDOWS:
        return work(*args)
    until, pause = time.monotonic() + PATIENCE, 0.02
    while True:
        try:
            return work(*args)
        except OSError as e:
            if not in_the_way(e) or time.monotonic() > until:
                raise
        time.sleep(pause)
        pause = min(0.5, pause * 2)


def replace(source: Path | str, target: Path | str) -> None:
    patiently(Path(source).replace, target)


def delete(path: Path | str) -> None:
    """Gone, or was not there."""
    patiently(Path(path).unlink, True)


def held(path: Path) -> bool:
    """Whether another program has this file open in a way that keeps it from being moved: the recorder, a copy that is still
    going on, a player. Never on a Mac, where that is no obstacle."""
    if not WINDOWS:
        return False
    handle = _CreateFile(str(path), 0x80000000 | 0x10000, 7, None, 3, 0x80, None)   # GENERIC_READ | DELETE
    if handle not in (None, _INVALID):
        _CloseHandle(handle)
        return False
    return ctypes.get_last_error() in (32, 33)


def closed(folder: Path) -> bool:
    """Whether Windows keeps this program from writing here, although the folder is there: its protection against ransomware
    does that to Documents. Never on a Mac, which says so itself."""
    if not WINDOWS or not folder.is_dir():
        return False
    probe = folder / f".lectern-{os.getpid()}"
    try:
        probe.write_bytes(b"")
        probe.unlink()
    except PermissionError:
        return True
    except OSError:
        pass
    return False


def said_here(text: str) -> str:
    """A sentence for the log, the app or a notification, which the engine words for a Mac."""
    if not WINDOWS:
        return text
    return re.sub(r"\b([Tt]his|[Aa]) Mac\b", r"\1 PC", text).replace("in the menu bar", "in Lectern's window")


def is_locked(path: Path | str) -> bool:
    """Locked in Finder, or read-only in Explorer."""
    st = os.lstat(path)
    if WINDOWS:
        return bool(st.st_file_attributes & stat.FILE_ATTRIBUTE_READONLY) and not stat.S_ISDIR(st.st_mode)
    return bool(st.st_flags & stat.UF_IMMUTABLE)


LOCKED_IN = "is read-only" if WINDOWS else "is locked in Finder"


def unlock(path: Path) -> None:
    if WINDOWS:
        if is_locked(path):
            os.chmod(path, stat.S_IWRITE)
        return
    flags = path.stat().st_flags
    if flags & stat.UF_IMMUTABLE:
        os.chflags(path, flags & ~stat.UF_IMMUTABLE)


def just_made(plan: Path) -> bool:
    """Whether this plan of a save is still empty and seconds old: its own run may not have locked it yet (new_locked)."""
    if not WINDOWS:
        return False
    st = plan.stat()
    return st.st_size == 0 and time.time() - st.st_mtime < 60


_CLOUD_ONLY = 0x1000 | 0x40000 | 0x400000   # FILE_ATTRIBUTE_OFFLINE, _RECALL_ON_OPEN, _RECALL_ON_DATA_ACCESS


def in_cloud_only(st: os.stat_result) -> bool:
    """Whether the contents are only in iCloud or OneDrive, and reading them would download them. A folder of OneDrive is filled
    by looking into it, so it never counts."""
    if WINDOWS:
        return bool(st.st_file_attributes & _CLOUD_ONLY) and not stat.S_ISDIR(st.st_mode)
    return bool(st.st_flags & 0x40000000)   # SF_DATALESS


def stat_entry(entry: os.DirEntry) -> os.stat_result:
    """entry.stat(). Windows' folders don't say which file it is, and can be late with its size and date."""
    return os.stat(entry.path) if WINDOWS else entry.stat()


def file_flags(st: os.stat_result) -> int:
    """What changes when iCloud or OneDrive takes a file's contents away."""
    return st.st_file_attributes if WINDOWS else st.st_flags


# ---------------------------------------------------------------- the machine


def on_ac_power() -> bool:
    if WINDOWS:
        power = _Power()
        return not _GetSystemPowerStatus(ctypes.byref(power)) or power.ACLineStatus != 0   # 255: a PC that can't tell has no battery
    out = subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True).stdout
    return "AC Power" in out


def on_limited_network() -> bool:
    """A phone's hotspot, or Low Data Mode; on Windows a connection marked as metered."""
    if WINDOWS:
        try:
            return bool(_network_cost() & 0x70006)   # fixed, variable, over the limit, congested, roaming
        except OSError:
            return False

    def says(*cmd: str) -> str:
        try:
            return subprocess.run(cmd, capture_output=True, text=True, timeout=10).stdout
        except (OSError, subprocess.TimeoutExpired):
            return ""

    # macOS marks the connection, and ifconfig shows the mark
    used = re.search(r"^Network interfaces: (.+)$", says("scutil", "--nwi"), re.M)
    real = [name for name in used[1].split() if not name.startswith(("utun", "ipsec"))] if used else []  # not the VPN
    return bool(real) and re.search(r"[<,](?:EXPENSIVE|(?:ULTRA_)?CONSTRAINED)\b", says("ifconfig", "-v", real[0])) is not None


def nvidia_gpu() -> dict | None:
    """The NVIDIA graphics card with the most memory: its name, memory_gb, driver, and architecture (8.6 is Ampere). None without one.
    LECTERN_GPU="GeForce RTX 3060,12288,591.44,8.6" or "none" says so for a test."""
    global _gpu
    said = os.environ.get("LECTERN_GPU")
    if said is None and _gpu is None:
        exe = shutil.which("nvidia-smi") or str(Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32/nvidia-smi.exe")
        try:
            _gpu = subprocess.run([exe, "--query-gpu=name,memory.total,driver_version,compute_cap", "--format=csv,noheader,nounits"],
                                  capture_output=True, text=True, errors="replace", timeout=30).stdout
        except (OSError, subprocess.TimeoutExpired):
            _gpu = ""
    cards = []
    for line in (_gpu if said is None else said).splitlines():
        try:
            name, memory, driver, architecture = (part.strip() for part in line.rsplit(",", 3))
            cards.append({"name": name, "memory_gb": round(float(memory) / 1024, 2), "driver": float(".".join(driver.split(".")[:2])),
                          "architecture": float(architecture)})
        except ValueError:
            continue
    return max(cards, key=lambda c: c["memory_gb"], default=None)


_gpu: str | None = None   # what nvidia-smi said


def real_cores() -> int:
    """How many cores the processor has, not counting the second thread of each. 0 when that can't be told."""
    if not WINDOWS:
        said = subprocess.run(["sysctl", "-n", "hw.physicalcpu"], capture_output=True, text=True).stdout.strip()
        return int(said) if said.isdigit() else 0
    ask = _api("GetLogicalProcessorInformationEx", wintypes.BOOL, ctypes.c_int, ctypes.c_void_p, ctypes.POINTER(wintypes.DWORD))
    size = wintypes.DWORD()
    ask(0, None, ctypes.byref(size))   # RelationProcessorCore
    room = ctypes.create_string_buffer(size.value or 1)
    if not ask(0, room, ctypes.byref(size)):
        return 0
    at = cores = 0
    while at < size.value:   # each entry begins with what it is and its length
        at += int.from_bytes(room.raw[at + 4:at + 8], "little") or size.value
        cores += 1
    return cores


def _network_cost() -> int:
    """INetworkCostManager::GetCost of Windows' network list manager."""
    ole = ctypes.OleDLL("ole32")
    guid = lambda text: _Guid.from_buffer_copy(uuid.UUID(text).bytes_le)
    try:
        ole.CoInitializeEx(None, 0)
    except OSError:   # in this thread already, in another way
        pass
    manager, cost = ctypes.c_void_p(), wintypes.DWORD()
    ole.CoCreateInstance(ctypes.byref(guid("DCB00C01-570F-4A9B-8D69-199FDBA5723B")), None, 23,
                         ctypes.byref(guid("DCB00008-570F-4A9B-8D69-199FDBA5723B")), ctypes.byref(manager))
    table = ctypes.cast(manager, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))).contents
    try:
        ctypes.WINFUNCTYPE(ctypes.HRESULT, ctypes.c_void_p, ctypes.POINTER(wintypes.DWORD), ctypes.c_void_p)(table[3])(manager, ctypes.byref(cost), None)
        return cost.value
    finally:
        ctypes.WINFUNCTYPE(ctypes.c_ulong, ctypes.c_void_p)(table[2])(manager)


class _Awake:
    """Stands in for the caffeinate process: Windows listens to a thread, for as long as that thread lives."""

    def __init__(self) -> None:
        self.over = threading.Event()
        self.thread = threading.Thread(target=self._hold, daemon=True)
        self.thread.start()

    def _hold(self) -> None:
        _SetThreadExecutionState(0x80000001)   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED. The display may go off
        self.over.wait()
        _SetThreadExecutionState(0x80000000)

    def poll(self) -> int | None:
        return None if self.thread.is_alive() else 0

    def terminate(self) -> None:
        self.over.set()

    def wait(self) -> None:
        self.thread.join(5)


def keep_awake():
    """Something with poll(), terminate() and wait(), like a process, that keeps the machine awake until it is ended or this process is gone."""
    if WINDOWS:
        return _Awake()
    return _caffeinate("-w", str(os.getpid()))


def stay_up(seconds: float) -> None:
    """Keep the machine awake that long, also after this process has ended. On Windows nothing can, and nothing has to:
    after its last program let go it stays up for two minutes at least, and the next pass has begun by then."""
    if not WINDOWS:
        # In a session of its own, or launchd ends it with this run. Without a moment in which both hold, a Mac with its lid
        # shut would be asleep at once.
        _caffeinate("-t", str(int(seconds)), start_new_session=True)
        time.sleep(2)


def _caffeinate(*args: str, **kw) -> subprocess.Popen:
    return subprocess.Popen(["caffeinate", "-i", "-s", *args], stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **kw)


def document_text(path: Path) -> str:
    """The text of a .docx, .doc or .rtf, which textutil reads on a Mac. Raises ValueError with a sentence to show."""
    suffix = path.suffix.lower()
    if suffix == ".doc":
        with open(path, "rb") as f:
            head = f.read(5)
        if head.startswith(b"PK"):          # other programs give these the name too
            suffix = ".docx"
        elif head == b"{\\rtf":
            suffix = ".rtf"
        else:
            import word_doc
            return word_doc.text(path)
    if suffix == ".docx":
        import zipfile
        from xml.etree import ElementTree
        w = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
        with zipfile.ZipFile(path) as z:
            body = ElementTree.fromstring(z.read("word/document.xml"))
        put = {f"{w}tab": "\t", f"{w}br": "\n", f"{w}cr": "\n"}
        return "\n".join("".join(put.get(e.tag) or (e.text or "" if e.tag == f"{w}t" else "") for e in p.iter()) for p in body.iter(f"{w}p")) + "\n"
    if suffix == ".rtf":
        return _rtf_text(path.read_bytes().decode("latin-1"))
    raise ValueError(f"{path.name}: save it as .docx, .rtf or .txt first")


_RTF = re.compile(r"\\([a-z]{1,32})(-?\d{1,10})?[ ]?|\\'([0-9a-f]{2})|\\([^a-z])|([{}])|[\r\n]+|(.)", re.I | re.S)
_RTF_ASIDE = {"fonttbl", "colortbl", "stylesheet", "info", "pict", "header", "footer", "generator", "listtable", "listoverridetable",
              "themedata", "datastore", "xmlnstbl", "rsidtbl", "latentstyles", "object", "fldinst", "expandedcolortbl"}


def _rtf_text(rtf: str) -> str:
    out: list[str] = []
    stack, aside, uc, skip, page = [], False, 1, 0, "cp1252"
    for m in _RTF.finditer(rtf):
        word, number, byte, sign, brace, letter = m.groups()
        if brace == "{":
            stack.append((aside, uc))
            skip = 0
        elif brace == "}":
            aside, uc = stack.pop() if stack else (False, 1)
            skip = 0
        elif sign:
            if sign == "*":
                aside = True
            elif not aside:
                out.append({"~": "\u00a0", "_": "-", "-": "", "\n": "\n", "\r": "\n"}.get(sign, sign))
        elif word:
            word = word.lower()
            if word in _RTF_ASIDE:
                aside = True
            elif word == "ansicpg" and number:
                page = f"cp{number}"
            elif word == "uc":
                uc = int(number or 1)
            elif not aside and word == "u" and number:
                out.append(chr(int(number) % 65536))
                skip = uc   # so many letters follow for programs that know no Unicode
            elif not aside:
                out.append({"par": "\n", "line": "\n", "row": "\n", "sect": "\n", "page": "\n", "tab": "\t", "cell": "\t", "emdash": "\u2014", "endash": "\u2013",
                            "lquote": "\u2018", "rquote": "\u2019", "ldblquote": "\u201c", "rdblquote": "\u201d", "bullet": "\u2022"}.get(word, ""))
        elif skip and (byte or letter):
            skip -= 1
        elif not aside and byte:
            out.append(f"\\x{byte}")
        elif not aside and letter:
            out.append(letter)
    text = "".join(out)

    def decoded(m: re.Match) -> str:   # several bytes in a row can be one letter
        try:
            return bytes.fromhex(m[0].replace("\\x", "")).decode(page, "replace")
        except LookupError:
            return bytes.fromhex(m[0].replace("\\x", "")).decode("cp1252", "replace")
    text = re.sub(r"(?:\\x[0-9a-f]{2})+", decoded, text, flags=re.I)
    return text.encode("utf-16", "surrogatepass").decode("utf-16", "replace")


class SoundSums:
    """The sums measure_acoustics() needs of a recording, a stretch of 16-bit samples at a time. An hour is 58 million of
    them: a Python loop takes 5 s for it, macOS's vDSP a third of one, NumPy on Windows about a second.
    What the high-pass y[n] = alpha * (y[n-1] + x[n] - x[n-1]) removes from x is itself a filter,
    r[n] = (1 - alpha) * x[n] + alpha * r[n-1]."""
    BLOCK = 128

    def __init__(self, alpha: float, most: int) -> None:
        self.alpha = alpha
        if WINDOWS:
            import numpy
            self.np, self.last = numpy, 0.0   # last: r[n-1]
            powers = alpha ** numpy.arange(self.BLOCK + 1.0)
            steps = numpy.arange(self.BLOCK)
            back = steps[:, None] - steps[None, :]
            self.filter = numpy.where(back >= 0, (1 - alpha) * powers[numpy.abs(back)], 0.0)   # one block of x gives one of r
            self.fade = powers[1:]                                                        # and what is left of the r before it
            return
        import ctypes
        self.c = ctypes
        self.vdsp = ctypes.CDLL("/System/Library/Frameworks/Accelerate.framework/Accelerate")
        self.low_pass = (ctypes.c_double * 5)(1.0 - alpha, 0.0, 0.0, -alpha, 0.0)
        # vDSP_deq22D wants the two samples before a block in front of it, so both buffers start with two spare places.
        self.x, self.r = (ctypes.c_double * (most + 2))(), (ctypes.c_double * (most + 2))()

    def add(self, raw: bytes) -> tuple[int, float, float]:
        """The loudest sample, the sum of the squares, and that of what the high-pass removes."""
        return self._numpy(raw) if WINDOWS else self._vdsp(raw)

    def _vdsp(self, raw: bytes) -> tuple[int, float, float]:
        c, vdsp, x, r, count = self.c, self.vdsp, self.x, self.r, len(raw) // 2
        x_new, r_new = c.byref(x, 16), c.byref(r, 16)
        one, out, size = c.c_long(1), c.c_double(), c.c_ulong(count)
        vdsp.vDSP_vflt16D(raw, one, x_new, one, size)
        vdsp.vDSP_maxmgvD(x_new, one, c.byref(out), size)
        loudest = int(out.value)
        vdsp.vDSP_svesqD(x_new, one, c.byref(out), size)
        squares = out.value
        vdsp.vDSP_deq22D(x, one, self.low_pass, r, one, size)
        vdsp.vDSP_svesqD(r_new, one, c.byref(out), size)
        x[0], x[1], r[0], r[1] = x[count], x[count + 1], r[count], r[count + 1]
        return loudest, squares, out.value

    def _numpy(self, raw: bytes) -> tuple[int, float, float]:
        np, size = self.np, self.BLOCK
        x = np.frombuffer(raw, dtype="<i2").astype(np.float64)
        blocks = np.zeros((-(-len(x) // size), size))
        blocks.flat[:len(x)] = x
        r = blocks @ self.filter.T
        ends, last = r[:, -1].tolist(), self.last
        before = []
        for end in ends:   # each block's end needs the one before it, so these few are done one by one
            before.append(last)
            last = end + float(self.fade[-1]) * last
        r += np.outer(before, self.fade)
        r = r.flat[:len(x)]
        self.last = float(r[-1])
        return int(np.abs(x).max()), float(x @ x), float(r @ r)


def notify(title: str, body: str) -> None:
    """Tell the person at this machine. On Windows Lectern's tray icon does, which reads and deletes these files."""
    body = said_here(body)
    if WINDOWS:
        folder = Path(os.environ.get("CACHES_DIR") or caches_dir()) / "notices"
        with contextlib.suppress(OSError):
            folder.mkdir(parents=True, exist_ok=True)
            for old in folder.glob("*.json"):
                if time.time() - old.stat().st_mtime > 86400:   # nobody had Lectern open
                    old.unlink(missing_ok=True)
            part = folder / f".{time.time_ns():x}.json"
            part.write_text(json.dumps({"title": title, "body": body, "at": time.time()}, ensure_ascii=False), encoding="utf-8")
            os.replace(part, folder / part.name[1:])
        return

    def said(text: str) -> str:
        """As AppleScript writes a text. It knows no \\u2013: a dash or an accent stays as it is."""
        text = text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
        return '"' + re.sub(r"[\x00-\x1f\x7f]+", " ", text) + '"'

    script = f"display notification {said(body)} with title {said(title)}"
    subprocess.run(["osascript", "-e", script], capture_output=True)


def claude_command(found: str) -> list[str]:
    """How to start this Claude Code. npm's claude.cmd on Windows runs through cmd.exe, which would take the quotes and the
    line breaks in our arguments apart, so what it starts is started here instead."""
    if WINDOWS and found.lower().endswith((".cmd", ".bat", ".ps1")):
        package = Path(found).parent / "node_modules/@anthropic-ai/claude-code"
        if (package / "bin/claude.exe").is_file():
            return [str(package / "bin/claude.exe")]
        node = shutil.which("node")
        if node and (package / "cli.js").is_file():
            return [node, str(package / "cli.js")]
        raise FileNotFoundError(f"what {found} starts was not found")
    return [found]


def sweep_temp(prefix: str = "meeting-", hours: float = 24) -> None:
    """Windows never empties its folder for temporary files, and a run that was stopped leaves up to a gigabyte of sound in it."""
    if not WINDOWS:
        return
    import tempfile
    with contextlib.suppress(OSError):
        for left in Path(tempfile.gettempdir()).glob(f"{prefix}*"):
            with contextlib.suppress(OSError):
                if left.is_dir() and time.time() - left.stat().st_mtime > hours * 3600:
                    shutil.rmtree(left, ignore_errors=True)
