"""Tests for formatting, with the real formatters."""

from __future__ import annotations

from typing import TYPE_CHECKING

import pytest
from conftest import created, edited, write

from cq import formatters
from cq.formatters import format_file, pick_formatter

if TYPE_CHECKING:
    from pathlib import Path

    from cq.settings import Settings

SAMPLES = [
    ("a.py", "x=1\n", "x = 1\n"),
    ("a.ts", "const a={b:1}\n", "const a = { b: 1 };\n"),
    ("a.json", '{"a":1}\n', '{ "a": 1 }\n'),
    ("a.css", "a{color:red}\n", "a {\n  color: red;\n}\n"),
    ("a.yaml", "a:   1\n", "a: 1\n"),
    ("a.md", "# A\ntext\n", "# A\n\ntext\n"),
    ("a.rs", "fn main(){let x=1;}\n", "fn main() {\n    let x = 1;\n}\n"),
    ("a.lua", "local x={1,2}\n", "local x = { 1, 2 }\n"),
    ("a.sh", "if true;then\necho a;fi\n", "if true; then\n\techo a\nfi\n"),
    ("a.toml", "a=1\n", "a = 1\n"),
    ("a.cpp", "int  f( ){return 1;}\n", "int f() { return 1; }\n"),
    ("a.cs", "class A{int x;}\n", "class A\n{\n    int x;\n}\n"),
    ("a.qml", "import QtQuick\nItem{width:1}\n", "import QtQuick\n\nItem {\n    width: 1\n}\n"),
    ("a.ps1", "if($a){\ngci\n}\n", "if ($a) {\n    gci\n}\n"),
]


@pytest.mark.parametrize(("name", "bad", "good"), SAMPLES)
def test_new_file_is_formatted(repo: Path, settings: Settings, name: str, bad: str, good: str) -> None:
    p = write(repo / name, bad)
    assert format_file(created(p), settings)
    assert p.read_bytes().decode() == good


def test_unformatted_file_without_config_is_left_alone(repo: Path, settings: Settings) -> None:
    p = write(repo / "a.py", "x=1\ny = 2\n")
    assert not format_file(edited(p, before="x=1\ny = 1\n"), settings)
    assert p.read_text() == "x=1\ny = 2\n"


def test_clean_file_stays_clean(repo: Path, settings: Settings) -> None:
    p = write(repo / "a.py", "x = 1\ny=2\n")
    assert format_file(edited(p, before="x = 1\n"), settings)
    assert p.read_text() == "x = 1\ny = 2\n"


def test_project_config_turns_formatting_on(repo: Path, settings: Settings) -> None:
    write(repo / "ruff.toml", "[format]\nquote-style = 'single'\n")
    p = write(repo / "a.py", 'x="1"\ny = 2\n')
    assert format_file(edited(p, before='x="1"\n'), settings)
    assert p.read_text() == "x = '1'\ny = 2\n"


def test_crlf_and_bom_survive(repo: Path, settings: Settings) -> None:
    p = repo / "a.py"
    p.write_bytes(b"\xef\xbb\xbfx=1\r\n")
    format_file(created(p), settings)
    assert p.read_bytes() == b"\xef\xbb\xbfx = 1\r\n"


def test_newer_text_is_not_overwritten(repo: Path, settings: Settings, monkeypatch: pytest.MonkeyPatch) -> None:
    p = write(repo / "a.py", "x=1\n")

    def slow_apply(*_args: object) -> str:
        write(p, "newer=1\n")
        return "x = 1\n"

    monkeypatch.setattr(formatters.Formatter, "apply", slow_apply)
    assert not format_file(created(p), settings)
    assert p.read_text() == "newer=1\n"


def test_prettier_needs_a_trusted_folder(repo: Path, untrusted_settings: Settings) -> None:
    assert pick_formatter(repo / "a.yaml", untrusted_settings) is None


def test_prettier_project_uses_prettier_for_javascript(repo: Path, settings: Settings) -> None:
    write(repo / ".prettierrc", '{"singleQuote": true}')
    f = pick_formatter(repo / "a.js", settings)
    assert f is not None
    assert f.name == "prettier"


def test_non_utf8_file_is_left_alone(repo: Path, settings: Settings) -> None:
    p = repo / "a.py"
    p.write_bytes(b"x='\xe9'\n")
    assert not format_file(created(p), settings)
    assert p.read_bytes() == b"x='\xe9'\n"
