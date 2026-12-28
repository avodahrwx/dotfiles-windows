"""Paths and limits, in one object that tests can replace."""

from __future__ import annotations

import math
import os
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Self

HOOK_DIR = Path(__file__).resolve().parent.parent


@dataclass(frozen=True)
class Settings:
    """Where things are and how long they may take."""

    home: Path
    hook_dir: Path
    config_dir: Path
    state_dir: Path
    claude_dir: Path
    trusted_roots: tuple[Path, ...]
    skip_roots: tuple[Path, ...]
    tool_dirs: tuple[Path, ...]
    dotnet_dir: Path  # build output, kept out of the projects
    roslynator_dir: Path  # rule files from Install-RoslynatorRules.ps1
    edit_timeout: float = 20
    stop_timeout: float = 120
    deadline: float = math.inf  # when the current event must be done, on the monotonic clock

    def time_left(self) -> float:
        """Return the seconds a tool may still take."""
        return min(self.deadline - time.monotonic(), self.stop_timeout)

    @classmethod
    def default(cls) -> Self:
        """Return the settings for the real machine."""
        home = Path.home()
        local = Path(os.environ.get("LOCALAPPDATA", home / "AppData" / "Local"))
        claude = Path(os.environ.get("CLAUDE_CONFIG_DIR", home / ".claude")).resolve()
        share = home / ".local" / "share"
        return cls(
            home=home,
            hook_dir=HOOK_DIR,
            config_dir=HOOK_DIR / "config",
            state_dir=local / "code-quality-hook",
            claude_dir=claude,
            trusted_roots=(home / "projects",),
            skip_roots=(Path(tempfile.gettempdir()).resolve(), claude),
            # Sessions started before an install have an old PATH.
            tool_dirs=(
                home / ".local" / "bin",
                home / ".dotnet" / "tools",
                share / "bun" / "bin",
                share / "cargo" / "bin",
                share / "scoop" / "shims",
                share / "scoop" / "apps" / "llvm" / "current" / "bin",
                share / "fnm" / "aliases" / "default",
                local / "Biome" / "bin",
                local / "Microsoft" / "WinGet" / "Links",
                local / "Microsoft" / "WindowsApps",
            ),
            dotnet_dir=local / "code-quality-hook" / "dotnet",
            roslynator_dir=local / "code-quality-hook" / "roslynator",
        )
