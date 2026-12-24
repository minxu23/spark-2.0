"""Shared YouTube cooldown for channel requests and subtitle clients."""
from contextlib import contextmanager, ExitStack
import fcntl
import os
import re
import stat
import time
from urllib.parse import urlsplit


class RateLimited(ValueError):
    pass


def is_youtube(host):
    return host in ("youtube.com", "youtu.be") or host.endswith((".youtube.com", ".youtu.be"))


def on_youtube(url):
    try:
        return is_youtube((urlsplit(url).hostname or "").removesuffix("."))
    except ValueError:
        return False


def _open_lock(stack):
    def opened(path, flags, parent=None, mode=0o600):
        fd = os.open(path, flags | os.O_NOFOLLOW, mode, dir_fd=parent)
        stack.callback(os.close, fd)
        return fd

    flags = os.O_RDONLY | os.O_DIRECTORY
    home = os.environ["HOME"]
    if not os.path.isabs(home):
        raise PermissionError("Expected absolute HOME")
    parent = opened(home, flags)
    for name in (".cache", "spark2"):
        try:
            os.mkdir(name, 0o700, dir_fd=parent)
        except FileExistsError:
            pass
        parent = opened(name, flags, parent)
        info = os.fstat(parent)
        if info.st_uid != os.geteuid() or info.st_mode & 0o022:
            raise PermissionError("Unsafe cache directory")
    fd = opened("youtube-v1.lock", os.O_RDWR | os.O_CREAT | os.O_NONBLOCK, parent)
    info = os.fstat(fd)
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
            or info.st_nlink != 1 or stat.S_IMODE(info.st_mode) != 0o600):
        raise PermissionError("Unsafe YouTube lock")
    return fd


def _reserve(fd, seconds, streak):
    until = (time.time_ns() + 999999) // 1000000 + seconds * 1000
    data = f"{until} {streak}\n".encode("ascii")
    if os.pwrite(fd, data, 0) != len(data):
        raise OSError("Incomplete YouTube lock write")
    os.ftruncate(fd, len(data))


class _Gate:
    calmed = False

    def calm(self):
        """Something was really downloaded, so YouTube no longer refuses this address."""
        self.calmed = True


@contextmanager
def channel_gate():
    gate = _Gate()
    with ExitStack() as stack:
        fd = _open_lock(stack)
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                time.sleep(0.1)
        data = os.read(fd, 65)
        streak = 0
        if data:
            match = re.fullmatch(rb"([0-9]{1,19}) ([0-4])\n", data)
            if not match:
                raise ValueError("Invalid YouTube lock state")
            until, streak = map(int, match.groups())
            if until > 2**63-1:
                raise ValueError("Invalid YouTube lock time")
            delay = min(300, until / 1000 - time.time())
            if delay > 0:
                time.sleep(delay)
        _reserve(fd, 5, streak)
        delay = 5
        try:
            yield gate
            streak = 0 if gate.calmed else streak
        except RateLimited:
            streak = min(4, streak + 1)
            delay = (60, 120, 240, 300)[streak - 1]
            raise
        finally:
            # Only a successful subtitle download can reset the streak.
            _reserve(fd, delay, streak)
