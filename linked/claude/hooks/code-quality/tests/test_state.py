"""Tests for the per-session record."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from typing import TYPE_CHECKING

from conftest import write

from cq.state import Session

if TYPE_CHECKING:
    from pathlib import Path

    from cq.settings import Settings


def test_parallel_adds_are_all_kept(repo: Path, settings: Settings) -> None:
    paths = [write(repo / f"{i}.py", "") for i in range(20)]
    with ThreadPoolExecutor(20) as pool:
        list(pool.map(lambda p: Session("s1", settings).add(p), paths))
    assert sorted(Session("s1", settings).files()) == sorted(paths)


def test_warns_once(settings: Settings) -> None:
    assert Session("s1", settings).warn_once("ruff")
    assert not Session("s1", settings).warn_once("ruff")


def test_clear_keeps_warnings(repo: Path, settings: Settings) -> None:
    s = Session("s1", settings)
    s.add(write(repo / "a.py", ""))
    s.warn_once("ruff")
    s.files()
    s.clear()
    assert s.files() == []
    assert not s.warn_once("ruff")


def test_reported_problems(settings: Settings) -> None:
    s = Session("s1", settings)
    assert s.reported == frozenset()
    s.reported = frozenset({"abc", "def"})
    assert Session("s1", settings).reported == {"abc", "def"}
