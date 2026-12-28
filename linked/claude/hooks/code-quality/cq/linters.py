"""The linters, and how to read what they print."""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING

from cq.data import as_dict, as_int, as_list, as_str, dig, parse
from cq.formatters import BIOME_CONFIGS, PS_CONFIGS, RUFF_CONFIGS, RUMDL_CONFIGS, WEB
from cq.project import find_config, is_trusted, repo_root
from cq.tools import ToolError, find_tool, run

if TYPE_CHECKING:
    from collections.abc import Callable, Sequence

    from cq.settings import Settings

SHELL_SYNTAX = range(1000, 2000)  # ShellCheck's parser errors
STRICT_MODE = re.compile(r"^\s*Set-StrictMode\s+-Version\s+(Latest|3)", re.IGNORECASE | re.MULTILINE)
YASB_TYPES = (Path("C:/Program Files/YASB/core/qml"), Path("C:/Program Files/YASB/core/qmltypes"))


@dataclass(frozen=True, order=True)
class Problem:
    """One thing a tool found."""

    file: Path
    line: int
    rule: str
    message: str
    fatal: bool = False  # the file can't be parsed, so it matters wherever it is


def lint_file(path: Path, s: Settings, *, is_new: bool) -> list[Problem]:
    """Return what the file's linter found, sorted by line."""
    linter = LINTERS.get(path.suffix.lower())
    problems = linter(path, s) if linter else []
    if is_new and path.suffix.lower() in {".ps1", ".psm1"}:
        text = path.read_text(encoding="utf-8", errors="replace")
        if not STRICT_MODE.search(text):
            problems.append(Problem(path, 1, "strict-mode", "Add `Set-StrictMode -Version Latest`."))
    return sorted(set(problems))


def split_by_change(ps: Sequence[Problem], changed: frozenset[int] | None) -> tuple[list[Problem], int]:
    """Return the problems on changed lines, and how many others there are."""
    mine = [p for p in ps if changed is None or p.fatal or p.line in changed]
    return mine, len(ps) - len(mine)


def _json(name: str, args: Sequence[str], path: Path, s: Settings, *, cwd: Path | None = None) -> object:
    """Run a linter that prints JSON. Anything else means it failed."""
    exe = find_tool(name, s, repo=repo_root(path, s))
    result = run([exe, *args], cwd=cwd or path.parent, timeout=s.time_left(), ok=range(256))
    try:
        return parse(result.out)
    except ValueError as e:
        detail = next((x.strip() for x in result.err.splitlines() if x.strip()), "no output")
        raise ToolError(name, f"failed with exit code {result.code} ({detail[:200]})") from e


def _ruff(path: Path, s: Settings) -> list[Problem]:
    own = find_config(path, RUFF_CONFIGS, s, table="tool.ruff")
    extra = [] if own else ["--config", str(s.config_dir / "ruff.toml")]
    args = ["check", "--no-cache", *extra, "--output-format", "json", str(path)]
    # From the repo root, ruff can tell the project's own modules from installed ones.
    found = _json("ruff", args, path, s, cwd=repo_root(path, s))
    return [
        Problem(
            path,
            as_int(dig(x, "location", "row")),
            as_str(dig(x, "code")),
            as_str(dig(x, "message")),
            fatal=dig(x, "code") in {None, "invalid-syntax"},
        )
        for x in as_list(found)
    ]


def _biome(path: Path, s: Settings) -> list[Problem]:
    own = find_config(path, BIOME_CONFIGS, s)
    extra = [] if own else [f"--config-path={s.config_dir / 'biome.json'}"]
    found = _json("biome", ["lint", *extra, "--reporter=json", "--max-diagnostics=none", str(path)], path, s)
    return [
        Problem(
            path,
            as_int(dig(x, "location", "start", "line")),
            as_str(dig(x, "category")),
            as_str(dig(x, "message")),
            fatal=dig(x, "category") == "parse",
        )
        for x in as_list(dig(found, "diagnostics"))
        if dig(x, "severity") != "info"
    ]


def _rumdl(path: Path, s: Settings) -> list[Problem]:
    own = find_config(path, RUMDL_CONFIGS, s, table="tool.rumdl", runs_code=True)
    extra = [] if own else ["--config", str(s.config_dir / "rumdl.toml"), "--no-code-block-tools"]
    found = _json("rumdl", ["check", "--no-cache", *extra, "--output-format", "json", str(path)], path, s)
    return [
        Problem(path, as_int(dig(x, "line")), as_str(dig(x, "rule")), as_str(dig(x, "message"))) for x in as_list(found)
    ]


def _shellcheck(path: Path, s: Settings) -> list[Problem]:
    own = find_config(path, [".shellcheckrc", "shellcheckrc"], s)
    found = _json("shellcheck", [*([] if own else ["-o", "all"]), "-f", "json1", str(path)], path, s)
    return [
        Problem(
            path,
            as_int(dig(x, "line")),
            f"SC{as_str(dig(x, 'code'))}",
            as_str(dig(x, "message")),
            fatal=dig(x, "level") == "error" and as_int(dig(x, "code")) in SHELL_SYNTAX,
        )
        for x in as_list(dig(found, "comments"))
    ]


def _luacheck(path: Path, s: Settings) -> list[Problem]:
    # The config is a Lua program. `--no-config` keeps luacheck from finding one by itself.
    own = find_config(path, [".luacheckrc"], s, runs_code=True)
    exe = find_tool("luacheck", s, repo=repo_root(path, s))
    argv = [exe, "--formatter", "plain", "--codes", *(["--config", own] if own else ["--no-config"]), path]
    result = run(argv, cwd=path.parent, timeout=s.time_left(), ok=range(256))
    found = re.findall(r":(\d+):\d+: \(([EW]\d+)\) (.+)", result.out)
    if result.code and not found:
        detail = (result.err.strip() or result.out.strip()).splitlines() or ["no output"]
        name = "luacheck"
        raise ToolError(name, f"failed ({detail[0][:200]})")
    return [
        Problem(path, int(line), rule, message.strip(), fatal=rule.startswith("E0")) for line, rule, message in found
    ]


def _taplo(path: Path, s: Settings) -> list[Problem]:
    exe = find_tool("taplo", s, repo=repo_root(path, s))
    result = run([exe, "lint", str(path)], cwd=path.parent, timeout=s.time_left())
    found = re.findall(r"error: (.+?)\r?\n\s*┌─ .+:(\d+):\d+", result.out + result.err)
    if result.code and not found:
        name = "taplo"
        raise ToolError(name, "failed without naming a line")
    return [Problem(path, int(line), "taplo", message, fatal=True) for message, line in found]


def _qmllint(path: Path, s: Settings) -> list[Problem]:
    types = [a for folder in YASB_TYPES if folder.is_dir() for a in ("-I", str(folder))]
    own = [] if is_trusted(path, s) else ["--ignore-settings"]
    found = _json("pyside6-qmllint", [*own, *types, "--json", "-", str(path)], path, s)
    return [
        Problem(
            path,
            as_int(dig(w, "line")),
            as_str(dig(w, "id")),
            as_str(dig(w, "message")),
            fatal=dig(w, "id") == "syntax",
        )
        for x in as_list(dig(found, "files"))
        for w in as_list(as_dict(x).get("warnings"))
        if dig(w, "type") != "info"
    ]


def _powershell(path: Path, s: Settings) -> list[Problem]:
    config = find_config(path, PS_CONFIGS, s, runs_code=True) or s.config_dir / "PSScriptAnalyzerSettings.psd1"
    script = str(s.config_dir.parent / "cq" / "powershell.ps1")
    args = ["-NoProfile", "-File", script, "-Mode", "Lint", "-Path", str(path), "-Settings", str(config)]
    return [
        Problem(
            path,
            as_int(dig(x, "line")),
            as_str(dig(x, "rule")),
            as_str(dig(x, "message")),
            fatal=dig(x, "fatal") is True,
        )
        for x in as_list(_json("pwsh", args, path, s))
    ]


type Linter = Callable[[Path, Settings], list[Problem]]
LINTERS: dict[str, Linter] = {
    ".py": _ruff,
    ".pyi": _ruff,
    **dict.fromkeys(WEB, _biome),
    ".md": _rumdl,
    ".sh": _shellcheck,
    ".bash": _shellcheck,
    ".lua": _luacheck,
    ".toml": _taplo,
    ".qml": _qmllint,
    ".ps1": _powershell,
    ".psm1": _powershell,
    ".psd1": _powershell,
}
