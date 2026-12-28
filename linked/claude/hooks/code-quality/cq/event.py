"""Reads the event Claude Code sends after an edit."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING

from cq.data import as_dict, as_int, as_list, as_str

if TYPE_CHECKING:
    from collections.abc import Mapping


@dataclass(frozen=True)
class Edit:
    """One edit to one file."""

    path: Path
    session: str
    is_new: bool
    before: str | None
    changed: frozenset[int] | None  # line numbers in the new file; None means every line


def parse_edit(event: Mapping[str, object]) -> Edit | None:
    """Return the edit, or None if the event isn't about a changed file."""
    response = as_dict(event.get("tool_response"))
    name = as_str(response.get("filePath"))
    if not name:
        return None
    path = Path(name)
    original = response.get("originalFile")
    patch = response.get("structuredPatch")
    is_new = original is None and response.get("type") == "create"
    before = None if original is None else as_str(original)
    if before is None and not is_new:
        before = _undo(path, patch)  # Claude Code leaves out the original text of larger files
    return Edit(
        path=path,
        session=as_str(event.get("session_id")) or "unknown",
        is_new=is_new,
        before=before,
        changed=None if is_new else _added_lines(patch),
    )


def _undo(path: Path, patch: object) -> str | None:
    """Rebuild the text from before the edit, or return None if the patch doesn't fit the file."""
    try:
        lines = path.read_text(encoding="utf-8-sig").split("\n")
    except (OSError, UnicodeDecodeError):
        return None
    hunks = [as_dict(h) for h in as_list(patch)]
    for hunk in reversed(hunks):
        texts = [t for t in map(as_str, as_list(hunk.get("lines"))) if not t.startswith("\\")]
        new = [t[1:].rstrip("\r") for t in texts if not t.startswith("-")]
        old = [t[1:].rstrip("\r") for t in texts if not t.startswith("+")]
        start = as_int(hunk.get("newStart")) - 1
        if lines[start : start + len(new)] != new:
            return None
        lines[start : start + len(new)] = old
    return "\n".join(lines) if hunks else None


def _added_lines(patch: object) -> frozenset[int]:
    added: set[int] = set()
    for hunk in map(as_dict, as_list(patch)):
        line = as_int(hunk.get("newStart"))
        for text in map(as_str, as_list(hunk.get("lines"))):
            if text.startswith("+"):
                added.add(line)
            if not text.startswith(("-", "\\")):
                line += 1
    return frozenset(added)
