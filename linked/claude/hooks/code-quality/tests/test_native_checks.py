"""Tests for the C, C++ and C# checks, with the real tools."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from typing import TYPE_CHECKING

import pytest
from conftest import write
from test_checks import check, found

from cq.settings import Settings

if TYPE_CHECKING:
    from pathlib import Path

    from cq.linters import Problem

CSPROJ = (
    '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType>'
    "<TargetFramework>net10.0</TargetFramework>{}</PropertyGroup></Project>"
)
PROGRAM = """class P
{
    static void Main()
    {
        string s = null;
        System.Console.WriteLine(s);
    }
}
"""


def test_clang_tidy_finds_use_after_move(repo: Path, settings: Settings) -> None:
    code = "#include <string>\nstd::string f(std::string a) {\n  auto b = std::move(a);\n  return a + b;\n}\n"
    assert (4, "bugprone-use-after-move") in found("clang-tidy", write(repo / "a.cpp", code), settings)


def test_missing_header_is_not_a_problem(repo: Path, settings: Settings) -> None:
    assert found("clang-tidy", write(repo / "a.cpp", '#include "nope.h"\n'), settings) == []


def test_c_header_is_checked(repo: Path, settings: Settings) -> None:
    p = write(repo / "a.h", "#pragma once\ninline int f() { int a = 1; int b = a; return 0; }\n")
    assert all(rule != "clang-diagnostic-error" for _, rule in found("clang-tidy", p, settings))


@pytest.fixture(scope="module")
def builds(tmp_path_factory: pytest.TempPathFactory) -> dict[str, tuple[Path, list[Problem]]]:
    """Build a project with default settings and one with its own, at the same time."""
    base = tmp_path_factory.mktemp("dotnet")
    s = replace(Settings.default(), home=base, trusted_roots=(base,), skip_roots=(), dotnet_dir=base / "artifacts")

    def build(name: str, extra: str) -> tuple[Path, list[Problem]]:
        root = base / name
        (root / ".git").mkdir(parents=True)
        write(root / "app.csproj", CSPROJ.format(extra))
        p = write(root / "P.cs", PROGRAM)
        return root, check("dotnet").run(root, [p], s)

    with ThreadPoolExecutor(2) as pool:
        plain = pool.submit(build, "plain", "")
        own = pool.submit(build, "own", "<Nullable>disable</Nullable>")
        return {"plain": plain.result(), "own": own.result()}


def test_dotnet_reports_all_three_rule_sets(builds: dict[str, tuple[Path, list[Problem]]]) -> None:
    rules = [p.rule for p in builds["plain"][1]]
    for rule in ("CS8600", "CA1852", "RCS1102"):
        assert rules.count(rule) == 1


def test_dotnet_leaves_the_project_untouched(builds: dict[str, tuple[Path, list[Problem]]]) -> None:
    assert sorted(x.name for x in builds["plain"][0].iterdir()) == [".git", "P.cs", "app.csproj"]


def test_project_settings_win(builds: dict[str, tuple[Path, list[Problem]]]) -> None:
    assert "CS8600" not in [p.rule for p in builds["own"][1]]
