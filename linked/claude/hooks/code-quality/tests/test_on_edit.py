"""Tests for the edit mode."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import TYPE_CHECKING

from conftest import event, write

from cq import linters
from cq.modes import on_edit
from cq.state import Session
from cq.tools import ToolError

if TYPE_CHECKING:
    import pytest

    from cq.settings import Settings

HOOK = Path(__file__).resolve().parent.parent / "hook.py"


def new(p: Path) -> dict[str, object]:
    return event(str(p), type="create", originalFile=None, structuredPatch=[])


def test_problem_goes_back_to_claude(repo: Path, settings: Settings) -> None:
    out = on_edit(new(write(repo / "a.py", "import os\n")), settings)
    assert out["decision"] == "block"
    assert "a.py:1 F401" in str(out["reason"])


def test_old_problems_are_only_counted(repo: Path, settings: Settings) -> None:
    before = '"""Doc."""\nimport os\nX=1\n'
    p = write(repo / "a.py", '"""Doc."""\nimport os\nX=2\n')
    hunk = {"newStart": 1, "lines": [' """Doc."""', " import os", "-X=1", "+X=2"]}
    assert "decision" not in on_edit(event(str(p), originalFile=before, structuredPatch=[hunk]), settings)


def test_clean_edit_is_silent(repo: Path, settings: Settings) -> None:
    p = write(repo / "a.py", '"""Doc."""\n')
    assert on_edit(new(p), settings) == {}
    assert Session("s1", settings).files() == [p]


def test_reformatting_is_announced(repo: Path, settings: Settings) -> None:
    out = on_edit(new(write(repo / "a.py", '"""Doc."""\n\nX=1\n')), settings)
    assert "reformatted" in json.dumps(out["hookSpecificOutput"])


def test_missing_tool_warns_once(repo: Path, settings: Settings, monkeypatch: pytest.MonkeyPatch) -> None:
    def missing(*_args: object, **_kw: object) -> None:
        tool = "ruff"
        raise ToolError(tool, "isn't installed")

    monkeypatch.setattr(linters, "find_tool", missing)
    p = write(repo / "a.py", '"""Doc."""\n')
    assert "ruff isn't installed" in str(on_edit(new(p), settings)["systemMessage"])
    assert on_edit(new(p), settings) == {}


def test_syntax_error_is_a_problem_not_a_crash(repo: Path, settings: Settings) -> None:
    p = write(repo / "a.py", "def f(:\n")
    out = on_edit(new(p), settings)
    assert out["decision"] == "block"
    assert "systemMessage" not in out
    assert p.read_text() == "def f(:\n"


def test_syntax_error_without_a_linter_is_reported(repo: Path, settings: Settings) -> None:
    out = on_edit(new(write(repo / "a.yaml", "a: [1\n")), settings)
    assert "a.yaml:" in str(out["reason"])


def test_path_with_space_and_accent(repo: Path, settings: Settings) -> None:
    p = write(repo / "my dir" / "é.py", "import os\nx=1\n")
    assert "é.py:1 F401" in str(on_edit(new(p), settings)["reason"])
    assert "x = 1" in p.read_text()


def test_long_lists_are_cut(repo: Path, settings: Settings) -> None:
    out = on_edit(new(write(repo / "a.py", "".join(f"import m{i}\n" for i in range(30)))), settings)
    assert "more" in str(out["reason"])


def test_hook_survives_bad_input() -> None:
    argv = [sys.executable, "-I", str(HOOK), "edit"]
    r = subprocess.run(argv, input=b"not json", capture_output=True, check=False)  # noqa: S603 - our own script
    assert r.returncode == 0
    assert "systemMessage" in json.loads(r.stdout)


def test_changed_lines_follow_the_formatter(repo: Path, settings: Settings) -> None:
    before = '"""Doc."""\n\nA = 1\n'
    p = write(repo / "a.py", '"""Doc."""\n\nA = 1\ndef f(): return 1\n')
    hunk = {"newStart": 3, "lines": [" A = 1", "+def f(): return 1"]}
    out = on_edit(event(str(p), originalFile=before, structuredPatch=[hunk]), settings)
    assert ":6 ANN201" in str(out["reason"])
