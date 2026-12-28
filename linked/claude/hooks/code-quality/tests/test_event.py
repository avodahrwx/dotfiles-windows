"""Tests for reading edit events."""

from __future__ import annotations

from conftest import event

from cq.event import parse_edit


def test_new_file_counts_every_line() -> None:
    e = parse_edit(event(type="create", originalFile=None, structuredPatch=[]))
    assert e is not None
    assert e.is_new
    assert e.changed is None
    assert e.before is None


def test_changed_lines_come_from_added_lines() -> None:
    hunk = {"oldStart": 3, "oldLines": 2, "newStart": 3, "newLines": 3, "lines": [" a", "-b", "+c", "+d"]}
    e = parse_edit(event(originalFile="x", structuredPatch=[hunk]))
    assert e is not None
    assert not e.is_new
    assert e.changed == frozenset({4, 5})


def test_unrelated_response_is_ignored() -> None:
    assert parse_edit({"tool_response": "error text"}) is None


def test_overwrite_without_the_old_text_is_not_new() -> None:
    e = parse_edit(event(type="update", originalFile=None, structuredPatch=[]))
    assert e is not None
    assert not e.is_new
