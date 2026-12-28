"""Tests for the end-of-turn checks, with the real tools."""

from __future__ import annotations

from typing import TYPE_CHECKING

from conftest import write

from cq.checks import CHECKS, Check

if TYPE_CHECKING:
    from pathlib import Path

    from cq.settings import Settings


def check(name: str) -> Check:
    return next(c for c in CHECKS if c.name == name)


def found(name: str, path: Path, s: Settings) -> list[tuple[int, str]]:
    c = check(name)
    root = c.root(path, s)
    assert root is not None
    return [(p.line, p.rule) for p in c.run(root, [path], s) if p.file == path]


def test_ty_finds_a_type_error(repo: Path, settings: Settings) -> None:
    assert found("ty", write(repo / "a.py", "x: int = 'a'\n"), settings) == [(1, "invalid-assignment")]


def test_missing_import_is_not_a_problem(repo: Path, settings: Settings) -> None:
    assert found("ty", write(repo / "a.py", "import PyQt6\n"), settings) == []


def test_tsc_finds_a_type_error(repo: Path, settings: Settings) -> None:
    write(repo / "tsconfig.json", '{"compilerOptions": {"strict": true, "types": []}}')
    assert found("tsc", write(repo / "src" / "a.ts", "export const a: number = 'x';\n"), settings) == [(1, "TS2322")]


def test_tsc_needs_a_project(repo: Path, settings: Settings) -> None:
    assert check("tsc").root(repo / "a.ts", settings) is None


def test_tsc_skips_javascript_without_checkjs(repo: Path, settings: Settings) -> None:
    write(repo / "tsconfig.json", "{}")
    assert check("tsc").root(repo / "a.js", settings) is None
    write(repo / "tsconfig.json", '{"compilerOptions": {"checkJs": true}} // yes')
    assert check("tsc").root(repo / "a.js", settings) == repo


def test_clippy_runs_only_in_trusted_folders(repo: Path, untrusted_settings: Settings) -> None:
    write(repo / "Cargo.toml", "")
    assert check("clippy").root(repo / "src" / "main.rs", untrusted_settings) is None


def test_clippy_finds_a_warning(repo: Path, settings: Settings) -> None:
    write(repo / "Cargo.toml", '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n')
    p = write(repo / "src" / "lib.rs", "pub fn f() -> i32 {\n    return 1;\n}\n")
    assert (2, "clippy::needless_return") in found("clippy", p, settings)


def test_effects_of_a_missing_import_are_not_problems(repo: Path, settings: Settings) -> None:
    text = "import nope\n\n\n@nope.fixture\ndef f() -> int:\n    return nope.x\n\n\ny: int = 'a'\n"
    assert found("ty", write(repo / "a.py", text), settings) == [(9, "invalid-assignment")]
