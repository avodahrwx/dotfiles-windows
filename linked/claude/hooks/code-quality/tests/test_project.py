"""Tests for skip rules and config lookup."""

from __future__ import annotations

from typing import TYPE_CHECKING

import pytest

from cq.project import find_config, is_skipped, is_trusted

if TYPE_CHECKING:
    from pathlib import Path

    from cq.settings import Settings


@pytest.mark.parametrize("p", ["node_modules/a.js", "Cargo.lock", ".git/x.py", "target/a.rs", "package-lock.json"])
def test_skips(repo: Path, settings: Settings, p: str) -> None:
    assert is_skipped(repo / p, settings)


def test_ordinary_file_is_not_skipped(repo: Path, settings: Settings) -> None:
    assert not is_skipped(repo / "bin" / "a.py", settings)


def test_dotnet_output_is_skipped(repo: Path, settings: Settings) -> None:
    (repo / "a.csproj").touch()
    assert is_skipped(repo / "bin" / "a.json", settings)


def test_claude_folder_is_skipped_except_the_hook(settings: Settings) -> None:
    assert is_skipped(settings.claude_dir / "projects/x.md", settings)
    assert not is_skipped(settings.claude_dir / "hooks/code-quality/hook.py", settings)


def test_config_search_stops_at_repo_root(repo: Path, settings: Settings) -> None:
    (repo.parent / "ruff.toml").touch()
    assert find_config(repo / "src/a.py", ["ruff.toml"], settings) is None


def test_config_is_found_above_the_file(repo: Path, settings: Settings) -> None:
    (repo / ".prettierrc.json").touch()
    assert find_config(repo / "src/a.py", [".prettierrc*"], settings) == repo / ".prettierrc.json"


def test_pyproject_counts_only_with_its_table(repo: Path, settings: Settings) -> None:
    p = repo / "pyproject.toml"
    p.write_text("[project]\nname='x'\n")
    assert find_config(repo / "a.py", ["pyproject.toml"], settings, table="tool.ruff") is None
    p.write_text("[tool.ruff.lint]\nselect=['F']\n")
    assert find_config(repo / "a.py", ["pyproject.toml"], settings, table="tool.ruff") == p


def test_trust(repo: Path, settings: Settings, untrusted_settings: Settings) -> None:
    assert is_trusted(repo / "a.rs", settings)
    assert not is_trusted(repo / "a.rs", untrusted_settings)
