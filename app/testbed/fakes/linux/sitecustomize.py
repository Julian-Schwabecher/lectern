"""What the pipeline asks of a Mac that Linux answers differently. Python loads this by itself in every process of a case,
on Linux only (Box._env), so the pipeline runs there as it is.

    O_EXLOCK      opening a file and locking it, in one step: here in two
    F_FULLFSYNC   writing through to the disk: here fsync
    st_flags      Finder's "Locked" and iCloud's marks: here no file has any
"""
import fcntl
import os

os.O_EXLOCK = 1 << 30   # no flag of Linux
_open, _fcntl = os.open, fcntl.fcntl


def _open_and_lock(path, flags, mode=0o777, *, dir_fd=None):
    file = _open(path, flags & ~os.O_EXLOCK, mode, dir_fd=dir_fd)
    if flags & os.O_EXLOCK:
        fcntl.flock(file, fcntl.LOCK_EX)
    return file


def _through_to_the_disk(file, command, arg=0):
    return os.fsync(file) or 0 if command == fcntl.F_FULLFSYNC else _fcntl(file, command, arg)


fcntl.F_FULLFSYNC = 1 << 30
os.open, fcntl.fcntl = _open_and_lock, _through_to_the_disk
os.stat_result.st_flags = 0
