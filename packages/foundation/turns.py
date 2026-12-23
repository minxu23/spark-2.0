"""Let callers take turns. One that sends many requests at once waits behind its own, not in front of the others."""
from collections import OrderedDict, deque
from contextlib import contextmanager
from threading import Event, Lock


class Turns:
    def __init__(self, places=1):
        self.lock, self.free, self.waiting = Lock(), places, OrderedDict()

    def enter(self, caller, timeout):
        with self.lock:
            if self.free and not self.waiting:
                self.free -= 1
                return True
            mine = Event()
            self.waiting.setdefault(caller, deque()).append(mine)
        if mine.wait(timeout):
            return True
        with self.lock:
            if mine.is_set():
                return True  # The turn came at the last moment.
            queue = self.waiting[caller]
            queue.remove(mine)
            if not queue:
                del self.waiting[caller]
            return False

    def leave(self):
        with self.lock:
            if not self.waiting:
                self.free += 1
                return
            caller, queue = self.waiting.popitem(last=False)
            queue.popleft().set()
            if queue:
                self.waiting[caller] = queue  # Back to the end, behind everyone else.

    @contextmanager
    def turn(self, caller, timeout, problem):
        if not self.enter(caller, timeout):
            raise problem
        try:
            yield
        finally:
            self.leave()
