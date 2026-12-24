"""Let callers take turns. One that sends many requests at once waits behind its own, not in front of the others."""
from collections import Counter, OrderedDict, deque
from contextlib import contextmanager
from threading import Event, Lock


class Turns:
    def __init__(self, places=1, each=None):
        """`each` is how many places one caller may hold. With fewer than all, the others always find a free one."""
        self.lock, self.free, self.each, self.inside, self.waiting = Lock(), places, each or places, Counter(), OrderedDict()

    def _admit(self):
        """Give the free places to those who wait. The one who gets a place goes to the end, behind everyone else."""
        while self.free:
            # The service itself waits as None, which is a caller like any other.
            ready = [name for name in self.waiting if self.inside[name] < self.each][:1]
            if not ready:
                return
            caller, = ready
            queue = self.waiting[caller]
            queue.popleft().set()
            if queue:
                self.waiting.move_to_end(caller)
            else:
                del self.waiting[caller]
            self.free -= 1
            self.inside[caller] += 1

    def enter(self, caller, timeout):
        with self.lock:
            if self.free and self.inside[caller] < self.each and caller not in self.waiting:
                self.free -= 1
                self.inside[caller] += 1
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

    def leave(self, caller):
        with self.lock:
            self.free += 1
            self.inside[caller] -= 1
            if not self.inside[caller]:
                del self.inside[caller]
            self._admit()

    @contextmanager
    def turn(self, caller, timeout, problem):
        if not self.enter(caller, timeout):
            raise problem
        try:
            yield
        finally:
            self.leave(caller)
