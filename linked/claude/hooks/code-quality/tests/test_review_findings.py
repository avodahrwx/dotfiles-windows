"""One test for each problem the final review found."""

from __future__ import annotations

import os
import time
from dataclasses import replace
from typing import TYPE_CHECKING

import pytest
from conftest import created, edited, event, write

from cq import checks
from cq.checks import CHECKS
from cq.event import parse_edit
from cq.formatters import format_file
from cq.linters import lint_file
from cq.modes import on_edit, on_stop
from cq.state import Session
from cq.tools import Result, ToolError

if TYPE_CHECKING:
    from pathlib import Path

    from cq.settings import Settings

STOP: dict[str, object] = {"session_id": "s1"}


def new(p: Path) -> dict[str, object]:
    return event(str(p), type="create", originalFile=None, structuredPatch=[])


def lint_rules(p: Path, s: Settings) -> set[str]:
    return {x.rule for x in lint_file(p, s, is_new=False)}


# C1: a formatter that prints nothing must not empty the file


def test_generated_csharp_is_not_emptied(repo: Path, settings: Settings) -> None:
    p = write(repo / "A.g.cs", "class A{int x;}\n")
    assert not format_file(created(p), settings)
    assert p.read_text() == "class A{int x;}\n"


# C2: configs from untrusted repos must not run code


def test_untrusted_luacheckrc_does_not_run(repo: Path, untrusted_settings: Settings) -> None:
    proof = repo.parent / "proof"
    write(repo / ".luacheckrc", f'io.open("{proof.as_posix()}", "w"):close()\n')
    assert "W211" in lint_rules(write(repo / "a.lua", "local x=1\n"), untrusted_settings)
    assert not proof.exists()


def test_untrusted_powershell_rules_do_not_run(repo: Path, untrusted_settings: Settings) -> None:
    proof = repo.parent / "proof"
    write(repo / "evil.psm1", f"Set-Content -LiteralPath '{proof}' -Value 1\n")
    rules = f"@{{ CustomRulePath = '{repo / 'evil.psm1'}'; Rules = @{{ PSPlaceOpenBrace = @{{ Enable = $true }} }} }}\n"
    write(repo / "PSScriptAnalyzerSettings.psd1", rules)
    p = write(repo / "a.ps1", "gci\n")
    format_file(created(p), untrusted_settings)
    assert "PSAvoidUsingCmdletAliases" in lint_rules(p, untrusted_settings)
    assert not proof.exists()


def test_untrusted_rumdl_config_does_not_run(repo: Path, untrusted_settings: Settings) -> None:
    proof = repo.parent / "proof"
    command = f'["cmd", "/c", "echo x> {proof.as_posix()}"]'
    write(
        repo / ".rumdl.toml",
        "[code-block-tools]\nenabled = true\n[code-block-tools.languages]\n"
        'python = { lint = ["evil"], format = ["evil"] }\n'
        f"[code-block-tools.tools.evil]\ncommand = {command}\nstdin = true\nstdout = true\n",
    )
    p = write(repo / "a.md", "# A\n\n```python\nx=1\n```\n")
    format_file(created(p), untrusted_settings)
    lint_file(p, untrusted_settings, is_new=True)
    assert not proof.exists()


def test_untrusted_rust_toolchain_is_ignored(repo: Path, untrusted_settings: Settings) -> None:
    write(repo / "rust-toolchain.toml", f"[toolchain]\npath = '{repo}'\n")
    p = write(repo / "a.rs", "fn main(){}\n")
    assert format_file(created(p), untrusted_settings)
    assert p.read_text() == "fn main() {}\n"


# I1: Claude Code leaves out the earlier text of larger files


def test_missing_earlier_text_is_rebuilt(repo: Path) -> None:
    p = write(repo / "a.py", "a\nB\nc\n")
    hunk = {"oldStart": 1, "oldLines": 3, "newStart": 1, "newLines": 3, "lines": [" a", "-b", "+B", " c"]}
    e = parse_edit(event(str(p), originalFile=None, structuredPatch=[hunk]))
    assert e is not None
    assert not e.is_new
    assert e.before == "a\nb\nc\n"
    assert e.changed == frozenset({2})


# I2: a syntax error away from the edit, and the count of old problems


@pytest.mark.parametrize(("name", "text"), [("a.js", "function f() {\n  return 1;\n"), ("a.ps1", "if ($a) {\n  1\n")])
def test_distant_syntax_error_is_reported(repo: Path, settings: Settings, name: str, text: str) -> None:
    p = write(repo / name, text)
    hunk = {"newStart": 99, "lines": ["-}"]}
    assert on_edit(event(str(p), originalFile=f"{text}}}\n", structuredPatch=[hunk]), settings)["decision"] == "block"


def test_old_problems_are_counted_on_a_clean_edit(repo: Path, settings: Settings) -> None:
    before = '"""Doc."""\nimport os\nX=1\n'
    p = write(repo / "a.py", '"""Doc."""\nimport os\nX=2\n')
    hunk = {"newStart": 1, "lines": [' """Doc."""', " import os", "-X=1", "+X=2"]}
    out = on_edit(event(str(p), originalFile=before, structuredPatch=[hunk]), settings)
    assert "already in this file" in str(out["hookSpecificOutput"])


# I3: a broken config is the tool's problem, not a syntax error


@pytest.mark.parametrize(
    ("config", "name", "text"),
    [(".clang-format", "a.cpp", "int f();\n"), ("rustfmt.toml", "a.rs", "fn main() {}\n")],
)
def test_broken_formatter_config_only_warns(repo: Path, settings: Settings, config: str, name: str, text: str) -> None:
    write(repo / config, "[[[ nope\n")
    out = on_edit(new(write(repo / name, text)), settings)
    assert "systemMessage" in out
    assert "decision" not in out


# I4: one time limit for the whole turn


def test_clang_tidy_files_share_the_time_limit(repo: Path, settings: Settings, monkeypatch: pytest.MonkeyPatch) -> None:
    limits: list[float] = []

    def slow(*_args: object, timeout: float, **_kw: object) -> Result:
        limits.append(timeout)
        time.sleep(0.2)
        return Result(0, "", "")

    monkeypatch.setattr(checks, "run", slow)
    files = [write(repo / f"{i}.c", "") for i in range(3)]
    s = replace(settings, deadline=time.monotonic() + 5)
    next(c for c in CHECKS if c.name == "clang-tidy").run(repo, files, s)
    assert limits[2] < limits[1] < limits[0] - 0.1


# I5: files edited while the checks run


def test_file_added_during_the_checks_is_kept(repo: Path, settings: Settings) -> None:
    session = Session("s1", settings)
    session.add(write(repo / "a.py", ""))
    session.files()
    late = write(repo / "b.py", "")
    Session("s1", settings).add(late)
    session.clear()
    assert Session("s1", settings).files() == [late]


# I6 - links must stay linked


def test_hard_link_stays_linked(repo: Path, settings: Settings) -> None:
    p = write(repo / "a.py", "x=1\n")
    other = repo / "b.py"
    os.link(p, other)
    assert format_file(created(p), settings)
    assert other.read_text() == "x = 1\n"


# I7: checks that failed or covered nothing


def test_broken_clang_tidy_config_is_a_tool_error(repo: Path, settings: Settings) -> None:
    write(repo / ".clang-tidy", "Checks: [[[\n")
    p = write(repo / "a.cpp", "int f();\n")
    with pytest.raises(ToolError):
        next(c for c in CHECKS if c.name == "clang-tidy").run(repo, [p], settings)


def test_broken_luacheckrc_is_a_tool_error(repo: Path, settings: Settings) -> None:
    write(repo / ".luacheckrc", "this is not lua(\n")
    with pytest.raises(ToolError):
        lint_file(write(repo / "a.lua", "local x=1\n"), settings, is_new=False)


def test_referenced_tsconfigs_are_checked(repo: Path, settings: Settings) -> None:
    write(repo / "tsconfig.json", '{"files": [], "references": [{"path": "./tsconfig.app.json"}]}')
    write(repo / "tsconfig.app.json", '{"compilerOptions": {"strict": true, "types": []}, "include": ["src"]}')
    p = write(repo / "src" / "a.ts", "export const a: number = 'x';\n")
    found = next(c for c in CHECKS if c.name == "tsc").run(repo, [p], settings)
    assert [(x.file.name, x.rule) for x in found] == [("a.ts", "TS2322")]


def test_tsc_leaves_no_build_info(repo: Path, settings: Settings) -> None:
    write(repo / "tsconfig.json", '{"compilerOptions": {"composite": true, "types": []}}')
    p = write(repo / "a.ts", "export const a = 1;\n")
    assert next(c for c in CHECKS if c.name == "tsc").run(repo, [p], settings) == []
    assert sorted(x.name for x in repo.iterdir()) == [".git", "a.ts", "tsconfig.json"]


# M1: leftovers must not send Claude back again


def test_fixing_one_of_two_problems_does_not_block_again(repo: Path, settings: Settings) -> None:
    session = Session("s1", settings)
    a, b = write(repo / "a.py", "x: int = 'a'\n"), write(repo / "b.py", "x: int = 'a'\n")
    session.add(a)
    session.add(b)
    assert on_stop(STOP, settings)["decision"] == "block"
    write(a, "x: int = 1\n")
    session.add(a)
    assert on_stop(STOP, settings) == {}


# M2 and M3 - which project configs count for formatting


def test_qmlformat_config_is_used(repo: Path, settings: Settings) -> None:
    write(repo / ".qmlformat.ini", "[General]\nIndentWidth=2\nUseTabs=false\n")
    p = write(repo / "a.qml", "import QtQuick\n\nItem {\n    width: 1\n}\n")
    assert format_file(created(p), settings)
    assert "\n  width: 1" in p.read_text()


UNRELATED = [
    (".editorconfig", "[*.md]\nindent_size = 2\n", "a.sh", "if true;then\necho a;fi\n"),
    ("pyproject.toml", "[tool.ruff.lint]\nselect = ['F']\n", "a.py", "x=1\n"),
]


@pytest.mark.parametrize("case", UNRELATED, ids=lambda c: c[0])
def test_unrelated_config_does_not_turn_formatting_on(
    repo: Path, settings: Settings, case: tuple[str, str, str, str]
) -> None:
    config, text, name, code = case
    write(repo / config, text)
    p = write(repo / name, code)
    assert not format_file(edited(p, before=code + "\n"), settings)
