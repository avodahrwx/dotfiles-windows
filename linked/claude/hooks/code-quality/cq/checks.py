"""The slower checks that run on whole projects at the end of a turn."""

from __future__ import annotations

import re
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path
from typing import TYPE_CHECKING

from cq.data import as_int, as_list, as_str, dig, parse
from cq.linters import Problem
from cq.project import find_config, folders_up, is_trusted, read_toml, repo_root
from cq.tools import ToolError, find_tool, run

if TYPE_CHECKING:
    from collections.abc import Callable, Sequence

    from cq.settings import Settings

    type FindRoot = Callable[[Path, Settings], Path | None]
    type Runner = Callable[[Path, Sequence[Path], Settings], list[Problem]]

TYPESCRIPT = frozenset({".ts", ".tsx", ".mts", ".cts"})
JAVASCRIPT = frozenset({".js", ".jsx", ".mjs", ".cjs"})
C_HEADERS = frozenset({".h", ".hpp"})
CARGO_FAILED = 101
MISSING_IMPORT = "import-not-found"


@dataclass(frozen=True)
class Check:
    """One check: its files, how to find the project, and how to run it."""

    name: str
    suffixes: frozenset[str]
    find_root: FindRoot
    runner: Runner
    trusted_only: bool = False

    def root(self, path: Path, s: Settings) -> Path | None:
        """Return the project folder, or None if the check doesn't apply."""
        if path.suffix.lower() not in self.suffixes or (self.trusted_only and not is_trusted(path, s)):
            return None
        return self.find_root(path, s)

    def run(self, root: Path, files: Sequence[Path], s: Settings) -> list[Problem]:
        """Return the problems in the project. Raises ToolError."""
        return self.runner(root, files, s)


def _python_root(path: Path, s: Settings) -> Path:
    found = find_config(path, ["ty.toml", "pyproject.toml"], s, table="project")
    return found.parent if found else repo_root(path, s) or path.parent


def _ty(root: Path, files: Sequence[Path], s: Settings) -> list[Problem]:
    exe = find_tool("ty", s, repo=repo_root(files[0], s))
    own = find_config(files[0], ["ty.toml", "pyproject.toml"], s, table="tool.ty")
    venv = root / ".venv"
    args = [
        *([] if own else ["--error", "all"]),
        *(["--python", str(venv)] if venv.is_dir() else []),
        "--output-format",
        "gitlab",
    ]
    result = run([exe, "check", *args, *files], cwd=root, timeout=s.time_left())
    try:
        found = as_list(parse(result.out))
    except ValueError as e:
        name = "ty"
        raise ToolError(name, "printed something other than JSON") from e
    problems = [
        Problem(
            root / as_str(dig(x, "location", "path")),
            as_int(dig(x, "location", "positions", "begin", "line")),
            as_str(dig(x, "check_name")),
            as_str(dig(x, "description")).removeprefix(f"{as_str(dig(x, 'check_name'))}: "),
        )
        for x in found
    ]
    # Everything from a missing import is `Unknown`, so errors about that follow from it.
    incomplete = {p.file for p in problems if p.rule == MISSING_IMPORT}
    return [p for p in problems if p.rule != MISSING_IMPORT and not (p.file in incomplete and "`Unknown`" in p.message)]


def _cargo_root(path: Path, s: Settings) -> Path | None:
    return next((f for f in folders_up(path, s) if (f / "Cargo.toml").is_file()), None)


def _clippy(root: Path, files: Sequence[Path], s: Settings) -> list[Problem]:
    exe = find_tool("cargo", s, repo=repo_root(files[0], s))
    manifests = [read_toml(f / "Cargo.toml") for f in folders_up(root / "Cargo.toml", s)]
    own = any(dig(m, "lints", "clippy") or dig(m, "workspace", "lints", "clippy") for m in manifests)
    pedantic = [] if own else ["-W", "clippy::pedantic"]
    argv = [exe, "clippy", "--all-targets", "--message-format=json", "--", "-D", "warnings", *pedantic]
    result = run(argv, cwd=root, timeout=s.time_left(), ok=(0, CARGO_FAILED))
    problems: list[Problem] = []
    for line in result.out.splitlines():
        message = dig(parse(line), "message") if line.startswith("{") else None
        for span in as_list(dig(message, "spans")):
            if dig(span, "is_primary"):
                file = _in_workspace(root, as_str(dig(span, "file_name")))
                rule = as_str(dig(message, "code", "code")) or "rustc"
                problems.append(Problem(file, as_int(dig(span, "line_start")), rule, as_str(dig(message, "message"))))
    if result.code and not problems:
        name = "clippy"
        raise ToolError(name, f"failed ({(result.err.strip().splitlines() or ['no output'])[-1][:200]})")
    return problems


def _in_workspace(root: Path, name: str) -> Path:
    """Cargo names files relative to the workspace, which can be above the crate."""
    return next((f / name for f in (root, *root.parents) if (f / name).is_file()), root / name)


def _tsconfig_root(path: Path, s: Settings) -> Path | None:
    config = find_config(path, ["tsconfig.json"], s)
    if config is None:
        return None
    checks_js = re.search(r'"checkJs"\s*:\s*true', config.read_text(encoding="utf-8", errors="replace"))
    return config.parent if path.suffix.lower() in TYPESCRIPT or checks_js else None


def _tsc(root: Path, files: Sequence[Path], s: Settings) -> list[Problem]:
    exe = find_tool("tsc", s, repo=repo_root(files[0], s))
    problems: set[Problem] = set()
    for config in _with_references(root / "tsconfig.json"):
        # `composite` projects always write build info, so it goes outside the project.
        info = s.dotnet_dir.parent / "tsc" / f"{sha256(str(config).encode()).hexdigest()[:16]}.tsbuildinfo"
        argv = [exe, "-p", config, "--noEmit", "--pretty", "false", "--incremental", "--tsBuildInfoFile", info]
        result = run(argv, cwd=root, timeout=s.time_left(), ok=(0, 1, 2))
        found = re.findall(r"^(.+?)\((\d+),\d+\): error (TS\d+): (.+)$", result.out, re.MULTILINE)
        if result.code and not found:
            name = "tsc"
            raise ToolError(name, f"failed ({(result.out.strip() or result.err.strip())[:200]})")
        problems |= {Problem(root / file, int(line), rule, text.strip()) for file, line, rule, text in found}
    return sorted(problems)


def _with_references(config: Path) -> list[Path]:
    """Return the config and every config it refers to. The main one often covers no files itself."""
    todo = [config]
    seen: list[Path] = []
    while todo:
        current = todo.pop()
        if current in seen or not current.is_file():
            continue
        seen.append(current)
        text = current.read_text(encoding="utf-8", errors="replace")
        for block in re.findall(r'"references"\s*:\s*\[(.*?)\]', text, re.DOTALL):
            for name in re.findall(r'"path"\s*:\s*"([^"]+)"', block):
                target = (current.parent / name).resolve()
                todo.append(target / "tsconfig.json" if target.is_dir() else target)
    return seen


def _compile_database(path: Path, s: Settings) -> Path | None:
    return find_config(path, ["compile_commands.json", "build/compile_commands.json"], s)


def _clang_root(path: Path, s: Settings) -> Path:
    database = _compile_database(path, s)
    return database.parent if database else path.parent


def _clang_tidy(root: Path, files: Sequence[Path], s: Settings) -> list[Problem]:
    exe = find_tool("clang-tidy", s, repo=repo_root(files[0], s))
    problems: list[Problem] = []
    for path in files:
        rules = [] if find_config(path, [".clang-tidy"], s) else [f"--config-file={s.config_dir / 'clang-tidy.yaml'}"]
        if _compile_database(path, s):
            before, after = ["-p", str(root)], []
        else:
            language = ["-std=c17"] if path.suffix.lower() == ".c" else ["-std=c++20"]
            header = ["-x", "c++"] if path.suffix.lower() in C_HEADERS else []
            before, after = [], ["--", *header, *language, "-Wall", "-Wextra"]
        result = run([exe, "--quiet", *before, *rules, path, *after], cwd=root, timeout=s.time_left())
        found = re.findall(r"^(.+?):(\d+):\d+: (?:warning|error): (.+) \[([\w.,-]+)\]\r?$", result.out, re.MULTILINE)
        if "Error parsing" in result.err or (result.code and not found):
            name = "clang-tidy"
            raise ToolError(name, f"failed ({(result.err.strip().splitlines() or ['no output'])[0][:200]})")
        problems += [
            Problem(Path(file), int(line), rule.split(",")[0], message)
            for file, line, message, rule in found
            if "file not found" not in message and rule != "clang-diagnostic-pragma-once-outside-header"
        ]
    return problems


def _csproj_root(path: Path, s: Settings) -> Path | None:
    config = find_config(path, ["*.csproj"], s)
    return config.parent if config else None


def _dotnet(root: Path, files: Sequence[Path], s: Settings) -> list[Problem]:
    exe = find_tool("dotnet", s, repo=repo_root(files[0], s))
    project = min(root.glob("*.csproj"))
    output = s.dotnet_dir / sha256(str(project).encode()).hexdigest()[:16]
    argv = [
        exe,
        "build",
        project,
        "-nologo",
        "-v",
        "q",
        "--no-incremental",
        "--disable-build-servers",
        "--artifacts-path",
        output,
        f"-p:CustomBeforeMicrosoftCommonProps={s.config_dir / 'dotnet.props'}",
        f"-p:CustomAfterMicrosoftCommonTargets={s.config_dir / 'dotnet.targets'}",
        f"-p:CodeQualityRoslynator={s.roslynator_dir}",
    ]
    result = run(argv, cwd=root, timeout=s.time_left())
    found = re.findall(
        r"^\s*(.+?)\((\d+),\d+\): (?:warning|error) (\w+): (.+?)(?: \[[^\]]+\])?\r?$", result.out, re.MULTILINE
    )
    if result.code and not found:
        name = "dotnet"
        lines = [x.strip() for x in (result.out + result.err).splitlines() if "error" in x]
        raise ToolError(name, f"build failed ({(lines or ['no output'])[0][:200]})")
    return sorted({Problem(root / file, int(line), rule, message) for file, line, rule, message in found})


CHECKS = (
    Check("ty", frozenset({".py", ".pyi"}), _python_root, _ty),
    Check("clippy", frozenset({".rs"}), _cargo_root, _clippy, trusted_only=True),
    Check("tsc", TYPESCRIPT | JAVASCRIPT, _tsconfig_root, _tsc),
    Check("clang-tidy", frozenset({".c", ".cc", ".cpp", ".cxx"}) | C_HEADERS, _clang_root, _clang_tidy),
    Check("dotnet", frozenset({".cs"}), _csproj_root, _dotnet, trusted_only=True),
)
