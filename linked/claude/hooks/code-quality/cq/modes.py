"""The hook's modes: after an edit, and at the end of a turn."""

from __future__ import annotations

import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from difflib import SequenceMatcher
from hashlib import sha256
from typing import TYPE_CHECKING

from cq.checks import CHECKS, Check
from cq.data import as_str
from cq.event import parse_edit
from cq.formatters import RejectedError, format_file
from cq.linters import Problem, lint_file, split_by_change
from cq.project import is_skipped
from cq.state import Session
from cq.tools import ToolError

if TYPE_CHECKING:
    from collections.abc import Mapping, Sequence
    from pathlib import Path

    from cq.settings import Settings

    type Output = dict[str, object]

LIMIT = 20


def describe(problems: Sequence[Problem]) -> str:
    """List problems for Claude, cut to a readable length."""
    lines = [f"{p.file}:{p.line} {p.rule} {' '.join(p.message.split())}" for p in problems[:LIMIT]]
    if len(problems) > LIMIT:
        lines.append(f"… and {len(problems) - LIMIT} more")
    return "\n".join(lines)


def warning(errors: Sequence[ToolError], session: Session, effect: str) -> Output:
    """Tell the user about failed tools, once each per session."""
    new = [str(e) for e in errors if session.warn_once(e.tool)]
    return {"systemMessage": f"Code quality hook: {'; '.join(new)}; {effect}."} if new else {}


def move_lines(old: Sequence[str], new: Sequence[str], changed: frozenset[int]) -> frozenset[int]:
    """Return where the changed lines are after formatting."""
    moved: set[int] = set()
    for tag, a, a_end, b, b_end in SequenceMatcher(None, old, new, autojunk=False).get_opcodes():
        if tag == "equal":
            moved.update(n + b - a for n in range(a + 1, a_end + 1) if n in changed)
        elif changed.intersection(range(a + 1, a_end + 1)):
            moved.update(range(b + 1, b_end + 1))
    return frozenset(moved)


def _lines(path: Path) -> list[str]:
    return path.read_text(encoding="utf-8-sig", errors="replace").splitlines()


def on_edit(event: Mapping[str, object], s: Settings) -> Output:
    """Format and lint the edited file."""
    edit = parse_edit(event)
    if edit is None or is_skipped(edit.path, s) or not edit.path.is_file():
        return {}
    s = replace(s, deadline=time.monotonic() + s.edit_timeout)
    session = Session(edit.session, s)
    errors: list[ToolError] = []
    rejected = ""
    reformatted = False
    problems: list[Problem] = []
    written = _lines(edit.path)
    try:
        reformatted = format_file(edit, s)
    except RejectedError as e:
        rejected = str(e)
    except ToolError as e:
        errors.append(e)
    try:
        problems = lint_file(edit.path, s, is_new=edit.is_new)
    except ToolError as e:
        errors.append(e)
    session.add(edit.path)

    changed = edit.changed
    if reformatted and changed is not None:
        changed = move_lines(written, _lines(edit.path), changed)
    mine, others = split_by_change(problems, changed)
    if rejected and not problems:
        mine = [Problem(edit.path, 1, "syntax", rejected)]
    out = warning(errors, session, "its checks are off for this file")
    return out | _feedback(edit.path, mine, others, reformatted=reformatted)


def _feedback(path: Path, mine: Sequence[Problem], others: int, *, reformatted: bool) -> Output:
    """Tell Claude about its problems, how many old ones there are, and any reformatting."""
    out: Output = {}
    old = f"{others} other problems were already in this file." if others else ""
    notes: list[str] = []
    if mine:
        out |= {
            "decision": "block",
            "reason": f"The code quality hook found problems:\n{describe(mine)}\n{old}".strip(),
        }
    elif old:
        notes.append(old)
    if reformatted:
        notes.append(f"The hook reformatted {path}. Read it again before editing lines near your change.")
    if notes:
        out["hookSpecificOutput"] = {"hookEventName": "PostToolUse", "additionalContext": " ".join(notes)}
    return out


def on_stop(event: Mapping[str, object], s: Settings) -> Output:
    """Type-check the files edited in this session. Send Claude back once per set of problems."""
    session = Session(as_str(event.get("session_id")) or "unknown", s)
    files = session.files()
    if not files:
        session.clear()
        return {}
    problems, errors = _run_checks(files, s)
    out = warning(errors, session, "those checks were skipped")
    # Line numbers are left out, so moving an old problem doesn't make it a new one.
    now = frozenset(sha256(f"{p.file} {p.rule} {p.message}".encode()).hexdigest()[:16] for p in problems)
    if now <= session.reported:
        session.clear()
        if not now:
            session.reported = frozenset()
        return out
    session.reported |= now
    reason = (
        f"The end-of-turn checks found problems in files edited this session:\n{describe(problems)}\n"
        "Fix the ones your changes caused. Tell the user about any you leave."
    )
    return out | {"decision": "block", "reason": reason}


def _run_checks(files: Sequence[Path], s: Settings) -> tuple[list[Problem], list[ToolError]]:
    """Run every check that applies, once per project, at most four at a time."""
    s = replace(s, deadline=time.monotonic() + s.stop_timeout)
    groups: dict[tuple[Check, Path], list[Path]] = {}
    for path in files:
        for check in CHECKS:
            root = check.root(path, s)
            if root:
                groups.setdefault((check, root), []).append(path)

    def run_group(group: tuple[tuple[Check, Path], list[Path]]) -> list[Problem] | ToolError:
        (check, root), paths = group
        try:
            return check.run(root, paths, s)
        except ToolError as e:
            return e

    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(run_group, groups.items()))
    wanted = {p.resolve() for p in files}
    problems = {p for r in results if not isinstance(r, ToolError) for p in r if p.file.resolve() in wanted}
    return sorted(problems), [r for r in results if isinstance(r, ToolError)]
