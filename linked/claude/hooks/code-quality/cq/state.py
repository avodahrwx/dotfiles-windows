"""What the hook remembers during a session."""

from __future__ import annotations

import hashlib
import shutil
import time
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from cq.settings import Settings

KEEP_SECONDS = 7 * 24 * 60 * 60


class Session:
    """A folder per session, with one small file per fact, so parallel hooks can't corrupt it."""

    def __init__(self, session: str, s: Settings) -> None:
        """Open the session's folder, and delete old ones if it's new."""
        sessions = s.state_dir / "sessions"
        self._root = sessions / _key(session)
        if not self._root.exists():
            _delete_old(sessions)
        self._files = self._root / "files"
        self._warned = self._root / "warned"
        self._seen: dict[Path, int] = {}
        self._files.mkdir(parents=True, exist_ok=True)
        self._warned.mkdir(exist_ok=True)

    def add(self, path: Path) -> None:
        """Remember an edited file for the end of the turn."""
        (self._files / _key(str(path))).write_text(str(path), encoding="utf-8")

    def files(self) -> list[Path]:
        """Return the remembered files that still exist."""
        self._seen = {x: x.stat().st_mtime_ns for x in self._files.iterdir()}
        paths = (Path(x.read_text(encoding="utf-8")) for x in self._seen)
        return sorted(p for p in paths if p.is_file())

    def clear(self) -> None:
        """Forget the files that `files` returned, but not those edited since."""
        for x, time_ns in self._seen.items():
            if x.exists() and x.stat().st_mtime_ns == time_ns:
                x.unlink(missing_ok=True)

    def warn_once(self, tool: str) -> bool:
        """Return True the first time a tool fails in this session."""
        try:
            (self._warned / _key(tool)).touch(exist_ok=False)
        except FileExistsError:
            return False
        return True

    @property
    def reported(self) -> frozenset[str]:
        """Fingerprints of the problems Claude was already sent back with."""
        path = self._root / "reported"
        return frozenset(path.read_text(encoding="utf-8").split()) if path.is_file() else frozenset()

    @reported.setter
    def reported(self, value: frozenset[str]) -> None:
        (self._root / "reported").write_text("\n".join(sorted(value)), encoding="utf-8")


def _key(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()[:32]


def _delete_old(sessions: Path) -> None:
    if not sessions.is_dir():
        return
    limit = time.time() - KEEP_SECONDS
    for folder in sessions.iterdir():
        if folder.stat().st_mtime < limit:
            shutil.rmtree(folder, ignore_errors=True)
