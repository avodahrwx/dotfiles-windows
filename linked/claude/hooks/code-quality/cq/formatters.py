"""The formatters, and when to use them. Each one turns text into text."""

from __future__ import annotations

import re
import shutil
import tempfile
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING

from cq.data import as_str, dig
from cq.project import find_config, folders_up, is_trusted, read_toml, repo_root
from cq.tools import Result, ToolError, find_tool, run

if TYPE_CHECKING:
    from collections.abc import Callable

    from cq.event import Edit
    from cq.settings import Settings

    type Arguments = Callable[[Path, Path | None, Settings], list[str]]

# Text each formatter must accept. If it doesn't, its setup is broken, not the file.
PROBES = {".json": "{}\n", ".jsonc": "{}\n", ".qml": "import QtQuick\n\nItem {}\n"}
SHELL_SECTION = re.compile(r"^\[.*\b(sh|bash)\b.*\]", re.MULTILINE)
BOM = b"\xef\xbb\xbf"
REJECTED = range(1, 256)  # what a formatter returns for text it can't parse
WEB = frozenset({".js", ".mjs", ".cjs", ".jsx", ".ts", ".mts", ".cts", ".tsx", ".json", ".jsonc", ".css"})
RUFF_CONFIGS = ("ruff.toml", ".ruff.toml", "pyproject.toml")
BIOME_CONFIGS = ("biome.json", "biome.jsonc")
RUMDL_CONFIGS = (".rumdl.toml", "rumdl.toml", ".markdownlint*", "pyproject.toml")
PS_CONFIGS = ("PSScriptAnalyzerSettings.psd1",)
PS_FORMAT_RULES = (
    "PSPlaceOpenBrace",
    "PSPlaceCloseBrace",
    "PSUseConsistentIndentation",
    "PSUseConsistentWhitespace",
    "PSAlignAssignmentStatement",
)


class RejectedError(Exception):
    """The formatter couldn't parse the text."""


@dataclass(frozen=True)
class Formatter:
    """One formatter: its files, its project configs and its command line."""

    name: str
    suffixes: frozenset[str]
    configs: tuple[str, ...]
    arguments: Arguments
    table: str | None = None
    trusted_only: bool = False
    program: str | None = None  # when the .exe has another name
    runs_code: bool = False  # its project config can make it run code

    def config(self, path: Path, s: Settings) -> Path | None:
        """Return the project's own config for this formatter."""
        found = find_config(path, self.configs, s, table=self.table, runs_code=self.runs_code)
        if found and self.name == "powershell" and not _sets_layout(found):
            return None
        return found

    def turns_on(self, path: Path, s: Settings) -> bool:
        """Return whether the project asks for this formatter. Lint rules alone don't."""
        config = self.config(path, s)
        if config is None:
            return False
        if self.name == "ruff":
            table = "tool.ruff.format" if config.name == "pyproject.toml" else "format"
            return dig(read_toml(config), *table.split(".")) is not None
        if self.name == "shfmt":
            return SHELL_SECTION.search(config.read_text(encoding="utf-8", errors="replace")) is not None
        return True

    def apply(self, text: str, path: Path, s: Settings) -> str:
        """Return the formatted text."""
        exe = find_tool(self.program or self.name, s, repo=repo_root(path, s))
        argv = [exe, *self.arguments(path, self.config(path, s), s)]
        result = self._run(argv, text, path, s)
        if result.code in REJECTED:
            reason = _first_line(result.err or result.out)
            if self._run(argv, PROBES.get(path.suffix.lower(), "\n"), path, s).code in REJECTED:
                raise ToolError(self.name, f"failed ({reason[:200]})")
            raise RejectedError(reason)
        if "\ufffd" in result.out and "\ufffd" not in text:
            raise ToolError(self.name, "returned text that isn't UTF-8")
        # Some formatters print nothing for a file they skip, such as generated code.
        return result.out if result.out.strip() else text

    def _run(self, argv: list[Path | str], text: str, path: Path, s: Settings) -> Result:
        if self.name == "qmlformat":
            return _run_on_a_copy(argv, text, path, self.config(path, s), s)
        return run(argv, cwd=path.parent, timeout=s.time_left(), stdin=text, ok=range(256))


def _first_line(text: str) -> str:
    return next((x.strip() for x in text.splitlines() if x.strip()), "can't be parsed")


def _run_on_a_copy(argv: list[Path | str], text: str, path: Path, config: Path | None, s: Settings) -> Result:
    """Format a temporary copy, for a tool that can't read standard input."""
    with tempfile.TemporaryDirectory(prefix="cq-") as folder:
        copy = Path(folder) / path.name
        copy.write_bytes(text.encode())
        if config:
            shutil.copyfile(config, Path(folder) / config.name)
        return run([*argv, copy], cwd=path.parent, timeout=s.time_left(), ok=range(256))


def _sets_layout(config: Path) -> bool:
    text = config.read_text(encoding="utf-8", errors="replace")
    return any(rule in text for rule in PS_FORMAT_RULES)


def _ruff(path: Path, config: Path | None, s: Settings) -> list[str]:
    extra = [] if config else ["--config", str(s.config_dir / "ruff.toml")]
    return ["format", "--no-cache", *extra, "--stdin-filename", str(path), "-"]


def _biome(path: Path, config: Path | None, s: Settings) -> list[str]:
    extra = [] if config else [f"--config-path={s.config_dir / 'biome.json'}"]
    return ["format", *extra, f"--stdin-file-path={path}"]


def _rumdl(path: Path, config: Path | None, s: Settings) -> list[str]:
    extra = [] if config else ["--config", str(s.config_dir / "rumdl.toml")]
    return ["fmt", "--no-cache", "--silent", *extra, "--stdin-filename", str(path), "-"]


def _prettier(path: Path, _config: Path | None, s: Settings) -> list[str]:
    node = find_tool("node", s, repo=repo_root(path, s)).resolve().parent
    script = node / "node_modules" / "prettier" / "bin" / "prettier.cjs"
    if not script.is_file():
        name = "prettier"
        raise ToolError(name, "isn't installed")
    return [str(script), "--stdin-filepath", str(path)]


def _rustfmt(path: Path, _config: Path | None, s: Settings) -> list[str]:
    edition = "2024"
    for folder in folders_up(path, s):
        cargo = read_toml(folder / "Cargo.toml")
        found = dig(cargo, "package", "edition") or dig(cargo, "workspace", "package", "edition")
        if isinstance(found, str):
            edition = as_str(found)
            break
    # A repo's rust-toolchain file can name a folder with its own programs.
    toolchain = [] if is_trusted(path, s) else ["+stable"]
    return [*toolchain, "--edition", edition]


def _clang(path: Path, config: Path | None, _s: Settings) -> list[str]:
    return [f"--assume-filename={path}", *([] if config else ["--style=LLVM"])]


def _powershell(_path: Path, config: Path | None, s: Settings) -> list[str]:
    script = str(s.config_dir.parent / "cq" / "powershell.ps1")
    return ["-NoProfile", "-File", script, "-Mode", "Format", *(["-Settings", str(config)] if config else [])]


PRETTIER = Formatter(
    "prettier",
    WEB | {".scss", ".yaml", ".yml"},
    (".prettierrc*", "prettier.config.*", "package.json"),
    _prettier,
    trusted_only=True,
    program="node",
)
FORMATTERS = (
    Formatter("ruff", frozenset({".py", ".pyi"}), RUFF_CONFIGS, _ruff, table="tool.ruff"),
    Formatter("biome", WEB, BIOME_CONFIGS, _biome),
    Formatter("rumdl", frozenset({".md"}), RUMDL_CONFIGS, _rumdl, table="tool.rumdl", runs_code=True),
    Formatter("rustfmt", frozenset({".rs"}), ("rustfmt.toml", ".rustfmt.toml"), _rustfmt),
    Formatter(
        "stylua",
        frozenset({".lua"}),
        ("stylua.toml", ".stylua.toml"),
        lambda path, _config, _s: ["--stdin-filepath", str(path), "-"],
    ),
    Formatter(
        "shfmt",
        frozenset({".sh", ".bash"}),
        (".editorconfig",),
        lambda path, _config, _s: ["-filename", str(path)],
    ),
    Formatter("taplo", frozenset({".toml"}), ("taplo.toml", ".taplo.toml"), lambda _path, _config, _s: ["fmt", "-"]),
    Formatter(
        "clang-format",
        frozenset({".c", ".h", ".cc", ".cpp", ".cxx", ".hpp"}),
        (".clang-format", "_clang-format"),
        _clang,
    ),
    Formatter(
        "csharpier",
        frozenset({".cs"}),
        (".csharpierrc*",),
        lambda path, _config, _s: ["format", "--stdin-path", str(path)],
    ),
    Formatter(
        "qmlformat",
        frozenset({".qml"}),
        (".qmlformat.ini",),
        lambda _path, _config, _s: [],
        program="pyside6-qmlformat",
    ),
    Formatter(
        "powershell", frozenset({".ps1", ".psm1", ".psd1"}), PS_CONFIGS, _powershell, program="pwsh", runs_code=True
    ),
)


def pick_formatter(path: Path, s: Settings) -> Formatter | None:
    """Return the formatter for a file, if one may run on it."""
    suffix = path.suffix.lower()
    if suffix in PRETTIER.suffixes:
        only_prettier = suffix not in WEB
        configured = PRETTIER.config(path, s) is not None
        if configured or only_prettier:
            wanted = configured or suffix != ".scss"
            return PRETTIER if wanted and is_trusted(path, s) else None
    return next((f for f in FORMATTERS if suffix in f.suffixes), None)


def format_file(edit: Edit, s: Settings) -> bool:
    """Format the file if it should be. Return whether it changed on disk."""
    formatter = pick_formatter(edit.path, s)
    if formatter is None:
        return False
    original = edit.path.read_bytes()
    has_bom = original.startswith(BOM)
    try:
        text = original.removeprefix(BOM).decode()
    except UnicodeDecodeError:
        return False
    newline = "\r\n" if text.count("\r\n") * 2 > text.count("\n") else "\n"
    formatted = _format_text(formatter, edit, _plain(text), s)
    if formatted is None or formatted == _plain(text):
        return False
    new = formatted.replace("\n", newline).encode()
    return _replace(edit.path, original, BOM + new if has_bom else new)


def _plain(text: str) -> str:
    return text.replace("\r\n", "\n")


def _format_text(formatter: Formatter, edit: Edit, text: str, s: Settings) -> str | None:
    """Return the formatted text, or None if this file shouldn't be formatted."""
    if edit.is_new or formatter.turns_on(edit.path, s):
        return _plain(formatter.apply(text, edit.path, s))
    if edit.before is None:
        return None
    before = _plain(edit.before.removeprefix("\ufeff"))
    with ThreadPoolExecutor(2) as pool:
        was = pool.submit(formatter.apply, before, edit.path, s)
        now = pool.submit(formatter.apply, text, edit.path, s)
        try:
            was_clean = _plain(was.result()) == before
        except RejectedError:
            was_clean = False
        if not was_clean:
            now.exception()  # an unformatted file stays as it is, whatever the formatter said
            return None
        return _plain(now.result())


def _replace(path: Path, expected: bytes, new: bytes) -> bool:
    """Write the file in place, unless it changed while the formatter ran.

    Replacing it with a new file would break links and lose its permissions.
    """
    try:
        with path.open("r+b") as f:
            if f.read() != expected:
                return False
            f.seek(0)
            f.write(new)
            f.truncate()
    except OSError:
        return False
    return True
