"""Decides which files to check and which rules apply."""

from __future__ import annotations

import tomllib
from typing import TYPE_CHECKING

from cq.data import as_dict, dig, parse

if TYPE_CHECKING:
    from collections.abc import Iterator, Sequence
    from pathlib import Path

    from cq.settings import Settings

SKIPPED_FOLDERS = frozenset({".git", "node_modules", "target", ".venv", "dist", ".superpowers"})
DOTNET_OUTPUT = frozenset({"bin", "obj"})
LOCK_FILES = frozenset({"package-lock.json", "pnpm-lock.yaml", "packages.lock.json"})


def is_skipped(path: Path, s: Settings) -> bool:
    """Return whether the hook should ignore the file."""
    path = path.resolve()
    if path.is_relative_to(s.hook_dir.resolve()):
        return False
    if any(path.is_relative_to(root) for root in s.skip_roots):
        return True
    if path.name in LOCK_FILES or path.suffix == ".lock":
        return True
    root = repo_root(path, s)
    folders = path.relative_to(root).parts[:-1] if root else path.parts[:-1]
    if SKIPPED_FOLDERS.intersection(folders):
        return True
    return any(p.name in DOTNET_OUTPUT and any(p.parent.glob("*.csproj")) for p in path.parents)


def repo_root(path: Path, s: Settings) -> Path | None:
    """Return the folder that holds `.git`, if there is one."""
    return next((p for p in path.parents if p != s.home and (p / ".git").exists()), None)


def folders_up(path: Path, s: Settings) -> Iterator[Path]:
    """Yield the file's folders up to the repo root, or below home without a repo."""
    root = repo_root(path, s)
    for folder in path.parents:
        if root is None and (folder in {s.home, folder.parent}):
            return
        yield folder
        if folder == root:
            return


def find_config(
    path: Path, names: Sequence[str], s: Settings, *, table: str | None = None, runs_code: bool = False
) -> Path | None:
    """Return the nearest config file. `table` is the one `pyproject.toml` needs to count.

    A config that can make its tool run code (`runs_code`) only counts in a trusted folder.
    """
    if runs_code and not is_trusted(path, s):
        return None
    for folder in folders_up(path, s):
        for name in names:
            for found in folder.glob(name):
                if found.is_file() and _counts(found, table):
                    return found
    return None


def is_trusted(path: Path, s: Settings) -> bool:
    """Return whether code from the file's project may run."""
    path = path.resolve()
    return any(path.is_relative_to(root.resolve()) for root in s.trusted_roots)


def read_toml(path: Path) -> dict[str, object]:
    """Read a TOML file, empty if it can't be read."""
    try:
        return as_dict(tomllib.loads(path.read_text(encoding="utf-8")))
    except (OSError, ValueError):
        return {}


def _counts(found: Path, table: str | None) -> bool:
    if found.name == "pyproject.toml":
        return table is not None and dig(read_toml(found), *table.split(".")) is not None
    if found.name == "package.json":
        try:
            return "prettier" in as_dict(parse(found.read_text(encoding="utf-8")))
        except (OSError, ValueError):
            return False
    return True
