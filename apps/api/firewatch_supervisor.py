"""Background task supervisor for the FastAPI lifespan.

Owns every background coroutine the server starts and classifies them as daemon
loops that must keep running, or one-shot tasks whose successful completion is
the expected end state. A daemon that exits unexpectedly — by exception or by
returning on its own — is restarted with exponential backoff; after
max_restarts consecutive failures it is marked failed and left alone so the
health endpoint can surface the degradation. Cancellation is never swallowed:
a supervisor stop is a clean shutdown, and CancelledError propagates so the
task ends as stopped rather than crashing into a restart loop.
"""

import asyncio
from dataclasses import dataclass


@dataclass
class TaskState:
    """Public observability state for one supervised task."""

    name: str
    kind: str  # "daemon" or "oneshot"
    state: str = "pending"  # pending / running / restarting / failed / stopped / completed
    restarts: int = 0
    last_error: str | None = None


class Supervisor:
    """Starts, watches, restarts and stops background tasks by name."""

    def __init__(self, base_delay=1.0, max_delay=60.0, max_restarts=5, stable_seconds=60.0):
        self._base_delay = base_delay
        self._max_delay = max_delay
        self._max_restarts = max_restarts
        self._stable_seconds = stable_seconds
        self._tasks = {}  # name -> (asyncio.Task | None, TaskState)
        self._factories = {}  # name -> zero-arg callable returning a coroutine

    def add(self, name, factory, kind="daemon"):
        """Register a task by name; factory is called fresh on every (re)start."""
        if kind not in ("daemon", "oneshot"):
            raise ValueError(f"unknown task kind: {kind}")
        self._tasks[name] = (None, TaskState(name=name, kind=kind))
        self._factories[name] = factory

    async def start(self):
        """Spawn every registered task once."""
        for name in self._tasks:
            self._spawn(name)

    def _spawn(self, name):
        task = asyncio.create_task(self._watch(name))
        self._tasks[name] = (task, self._tasks[name][1])
        self._tasks[name][1].state = "running"

    async def _watch(self, name):
        state = self._tasks[name][1]
        loop = asyncio.get_running_loop()
        started_at = loop.time()
        try:
            await self._factories[name]()
            if state.kind == "daemon":
                # A daemon loop that returns on its own never planned to stop.
                if loop.time() - started_at >= self._stable_seconds:
                    state.restarts = 0
                await self._restart(name)
            else:
                state.state = "completed"
        except asyncio.CancelledError:
            state.state = "stopped"
            raise
        except Exception as exc:
            state.last_error = f"{type(exc).__name__}: {str(exc)[:120]}"
            if loop.time() - started_at >= self._stable_seconds:
                state.restarts = 0
            await self._restart(name)

    async def _restart(self, name):
        state = self._tasks[name][1]
        if state.state == "failed":
            return
        state.restarts += 1
        if state.restarts > self._max_restarts:
            state.state = "failed"
            return
        state.state = "restarting"
        delay = min(self._base_delay * (2 ** (state.restarts - 1)), self._max_delay)
        try:
            await asyncio.sleep(delay)
        except asyncio.CancelledError:
            state.state = "stopped"
            raise
        task, _ = self._tasks[name]
        if task is None or task.cancelled():
            return
        self._spawn(name)

    @property
    def healthy(self):
        """True unless a daemon task has exhausted its restarts and failed."""
        return not any(state.state == "failed" for _, state in self._tasks.values() if state.kind == "daemon")

    def status(self):
        """Public summary of every supervised task, safe to expose over HTTP."""
        return [{"name": state.name, "kind": state.kind, "state": state.state,
                 "restarts": state.restarts, "last_error": state.last_error}
                for _, state in self._tasks.values()]

    async def stop(self):
        """Cancel every task and wait for it; idempotent and safe to call repeatedly."""
        tasks = [task for task, _ in self._tasks.values() if task is not None]
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)
        for _, state in self._tasks.values():
            if state.state not in ("completed", "stopped"):
                state.state = "stopped"
