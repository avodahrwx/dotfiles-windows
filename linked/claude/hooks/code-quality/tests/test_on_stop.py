"""Tests for the end-of-turn mode."""

from __future__ import annotations

from typing import TYPE_CHECKING

from conftest import write

from cq import checks
from cq.modes import on_stop
from cq.state import Session
from cq.tools import ToolError

if TYPE_CHECKING:
    from pathlib import Path

    import pytest

    from cq.settings import Settings

STOP: dict[str, object] = {"session_id": "s1", "stop_hook_active": False}


def bad(path: Path, value: str = "'a'") -> Path:
    return write(path, f"x: int = {value}\n")


def test_blocks_once_then_lets_go(repo: Path, settings: Settings) -> None:
    session = Session("s1", settings)
    session.add(bad(repo / "a.py"))
    out = on_stop(STOP, settings)
    assert out["decision"] == "block"
    assert "a.py:1 invalid-assignment" in str(out["reason"])
    assert on_stop(STOP, settings) == {}
    assert session.files() == []


def test_new_problems_block_again(repo: Path, settings: Settings) -> None:
    session = Session("s1", settings)
    session.add(bad(repo / "a.py"))
    on_stop(STOP, settings)
    session.add(bad(repo / "b.py"))
    assert on_stop(STOP, settings)["decision"] == "block"


def test_problems_in_other_files_are_left_out(repo: Path, settings: Settings) -> None:
    write(repo / "tsconfig.json", '{"compilerOptions": {"strict": true, "types": []}}')
    write(repo / "old.ts", "export const a: number = 'x';\n")
    Session("s1", settings).add(write(repo / "new.ts", "export const b = 1;\n"))
    assert on_stop(STOP, settings) == {}


def test_deleted_file_is_dropped(repo: Path, settings: Settings) -> None:
    p = bad(repo / "a.py")
    Session("s1", settings).add(p)
    p.unlink()
    assert on_stop(STOP, settings) == {}


def test_nothing_edited_runs_nothing(settings: Settings, monkeypatch: pytest.MonkeyPatch) -> None:
    def fail(*_args: object, **_kw: object) -> None:
        raise AssertionError

    monkeypatch.setattr(checks, "run", fail)
    assert on_stop(STOP, settings) == {}


def test_failed_check_warns_and_lets_go(repo: Path, settings: Settings, monkeypatch: pytest.MonkeyPatch) -> None:
    def fail(*_args: object, **_kw: object) -> None:
        tool = "ty"
        raise ToolError(tool, "timed out after 120 s")

    monkeypatch.setattr(checks, "run", fail)
    Session("s1", settings).add(bad(repo / "a.py"))
    out = on_stop(STOP, settings)
    assert "ty timed out" in str(out["systemMessage"])
    assert "decision" not in out
