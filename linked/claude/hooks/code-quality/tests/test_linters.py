"""Tests for linting, with the real linters."""

from __future__ import annotations

from pathlib import Path
from typing import TYPE_CHECKING

import pytest
from conftest import write

from cq.linters import Problem, lint_file, split_by_change

if TYPE_CHECKING:
    from cq.settings import Settings

F = Path("f")
FAULTS = [
    ("l.py", "import os\n", 1, "F401"),
    ("l.ts", "const a: any = 1;\n", 1, "lint/suspicious/noExplicitAny"),
    ("l.sh", "#!/bin/bash\necho $1\n", 2, "SC2086"),
    ("l.lua", "local x=1\n", 1, "W211"),
    ("l.md", "# A\ntext\n", 1, "MD022"),
    ("l.toml", "a=1\na=2\n", 2, "taplo"),
    ("l.qml", "import QtQuick\nItem { nope: 1 }\n", 2, "missing-property"),
    ("l.ps1", "Set-StrictMode -Version Latest\ngci\n", 2, "PSAvoidUsingCmdletAliases"),
]


@pytest.mark.parametrize("fault", FAULTS, ids=lambda f: f[0])
def test_fault_is_reported(repo: Path, settings: Settings, fault: tuple[str, str, int, str]) -> None:
    name, text, line, rule = fault
    p = write(repo / name, text)
    assert (line, rule) in {(x.line, x.rule) for x in lint_file(p, settings, is_new=False)}


def test_new_powershell_needs_strict_mode(repo: Path, settings: Settings) -> None:
    p = write(repo / "a.ps1", "Get-Date\n")
    assert [(x.line, x.rule) for x in lint_file(p, settings, is_new=True)] == [(1, "strict-mode")]


def test_project_rules_win(repo: Path, settings: Settings) -> None:
    write(repo / "ruff.toml", "[lint]\nignore = ['F401']\n")
    assert lint_file(write(repo / "a.py", "import os\n"), settings, is_new=True) == []


def test_split_by_change() -> None:
    ps = [Problem(F, 1, "A", ""), Problem(F, 5, "B", "")]
    assert split_by_change(ps, frozenset({5})) == ([ps[1]], 1)
    assert split_by_change(ps, None) == (ps, 0)


@pytest.mark.parametrize("name", ["a.py", "a.md"])
def test_no_cache_folder_is_left_behind(repo: Path, settings: Settings, name: str) -> None:
    lint_file(write(repo / name, "\n"), settings, is_new=True)
    assert sorted(x.name for x in repo.iterdir()) == [".git", name]


def test_project_imports_are_first_party(repo: Path, settings: Settings) -> None:
    write(repo / "demo" / "__init__.py", "")
    text = '"""Doc."""\n\nimport pytest\n\nimport demo\n\nprint(pytest, demo)\n'
    found = lint_file(write(repo / "tests" / "a.py", text), settings, is_new=True)
    assert "I001" not in {p.rule for p in found}
