"""Tests for finding and running programs."""

from __future__ import annotations

import sys
from typing import TYPE_CHECKING

import pytest

from cq.tools import ToolError, find_tool, run

if TYPE_CHECKING:
    from pathlib import Path

    from cq.settings import Settings


def test_never_runs_a_program_from_the_repo(repo: Path, settings: Settings, monkeypatch: pytest.MonkeyPatch) -> None:
    (repo / "evil.exe").write_bytes(b"MZ")
    monkeypatch.chdir(repo)
    monkeypatch.setenv("PATH", f".;{repo}")
    with pytest.raises(ToolError):
        find_tool("evil", settings, repo=repo)


def test_finds_a_program_on_path(
    repo: Path, settings: Settings, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    exe = tmp_path / "tools" / "thing.exe"
    exe.parent.mkdir()
    exe.write_bytes(b"MZ")
    monkeypatch.setenv("PATH", str(exe.parent))
    assert find_tool("thing", settings, repo=repo) == exe


def test_timeout_is_a_tool_error(tmp_path: Path) -> None:
    with pytest.raises(ToolError, match="timed out"):
        run([sys.executable, "-c", "import time; time.sleep(9)"], cwd=tmp_path, timeout=0.5)


def test_unexpected_exit_code_is_a_tool_error(tmp_path: Path) -> None:
    with pytest.raises(ToolError):
        run([sys.executable, "-c", "raise SystemExit(7)"], cwd=tmp_path, timeout=5)


def test_text_round_trip(tmp_path: Path) -> None:
    echo = "import sys; sys.stdout.buffer.write(sys.stdin.buffer.read())"
    assert run([sys.executable, "-c", echo], cwd=tmp_path, timeout=5, stdin="é\r\n").out == "é\r\n"


def test_qt_tools_may_not_open_dialogs(tmp_path: Path) -> None:
    show = "import os; print(os.environ.get('QT_COMMAND_LINE_PARSER_NO_GUI_MESSAGE_BOXES'))"
    assert run([sys.executable, "-c", show], cwd=tmp_path, timeout=5).out.strip() == "1"
