"""Entry point for the Claude Code hooks: `hook.py edit` and `hook.py stop`."""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))


def main() -> None:
    """Read the event, run the mode and print its answer. Never fail: that would block work."""
    try:
        from cq import modes  # noqa: PLC0415 - an import error must be caught too
        from cq.data import as_dict, parse  # noqa: PLC0415
        from cq.settings import Settings  # noqa: PLC0415

        event = as_dict(parse(sys.stdin.buffer.read().decode()))
        mode = modes.on_stop if sys.argv[1:] == ["stop"] else modes.on_edit
        out = mode(event, Settings.default())
    except Exception as e:  # noqa: BLE001 - see the docstring
        out = {"systemMessage": f"Code quality hook failed: {type(e).__name__}: {e}"}
    sys.stdout.buffer.write(json.dumps(out).encode())


if __name__ == "__main__":
    main()
