"""Safe access to parsed JSON, whose shape isn't known."""

from __future__ import annotations

import json


def parse(text: str) -> object:
    """Parse JSON without letting `Any` spread."""
    value: object = json.loads(text)
    return value


def as_dict(value: object) -> dict[str, object]:
    """Return a dictionary, empty if the value isn't one."""
    return {str(k): v for k, v in value.items()} if isinstance(value, dict) else {}


def as_list(value: object) -> list[object]:
    """Return a list, empty if the value isn't one."""
    return list(value) if isinstance(value, list) else []


def as_str(value: object) -> str:
    """Return text, empty for a missing value."""
    return "" if value is None else str(value)


def as_int(value: object, default: int = 1) -> int:
    """Return a whole number, or the default."""
    return value if isinstance(value, int) else default


def dig(value: object, *keys: str) -> object:
    """Follow keys through nested dictionaries."""
    for key in keys:
        value = as_dict(value).get(key)
    return value
