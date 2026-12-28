# Format and lint hook implementation plan

> **Status: superseded, 2026-12-28.** This is an archival record, not a work order. Don't carry out
> this plan. For what was built, see the [spec](../specs/2026-12-28-code-quality-hook-design.md).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or
> superpowers:executing-plans to implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Format and strictly lint every file Claude writes or edits, and type-check the edited files before a turn ends.

**Architecture:** One Python program with two modes. `edit` runs on PostToolUse: it formats the file, lints it and returns
the problems. `stop` runs on Stop: it runs the slow, whole-project checks on the files edited in the session. Every
formatter turns text into text, and every linter returns the same `Problem` type, so a language is a small table entry.

**Tech stack:** Python 3.15 standard library only; pytest 9 (installed with uv) for tests.

**Spec:** `docs/superpowers/specs/2026-12-28-code-quality-hook-design.md` (read it with this plan)

## Global constraints

- All code lives in `linked/claude/hooks/code-quality/`. `~/.config/claude` is a junction to `linked/claude`, so files are
  live once saved. Nothing runs until Task 8 registers the hook.
- A hook failure never blocks an edit: a missing, crashing or slow tool gives one warning per tool per session.
- Time limits: 20 s per edit, 120 s at the end of a turn.
- At most 20 problems per message, as `file:line rule message`.
- The hook never applies lint fixes.
- Programs run by absolute path, never from inside the repo being checked. No `shell=True`.
- Clippy, `dotnet build` and Prettier run only under `~/projects`.
- A project's own config wins over the global one, tool by tool, even when it's looser.
- No caches or build output in the project (`--no-cache` for ruff and rumdl). Clippy is the exception: it uses the
  project's own `target`.
- The code passes its own rules: ruff with the global config, and `ty check --error all`.
- Run tests from `linked/claude/hooks/code-quality` with `pytest -q`. The suite must finish within a minute.
- Commits wait for Task 8, so the GPG key is unlocked once. This repo is public: no personal details in code or tests.

## Review focus

1. **CRLF files and files with a BOM:** formatting keeps both as they were. (Task 3)
2. **A file with a syntax error halfway through a change:** the text stays as it is, and the linter reports the error; it
   doesn't count as a tool crash. (Task 5)
3. **The file changes again while the hook is formatting:** the hook doesn't overwrite the newer text. (Task 3)
4. **Paths with spaces and non-ASCII characters:** formatted and linted like any other. (Task 5)
5. **A file on the list is deleted or renamed before the turn ends:** it's dropped without an error. (Task 6)

## File map

| File                   | Responsibility                                                          |
| ---------------------- | ----------------------------------------------------------------------- |
| `hook.py`              | Entry point: reads the event, calls a mode, prints JSON, always exits 0 |
| `cq/settings.py`       | Paths and limits, in one object that tests can replace                  |
| `cq/event.py`          | Parses the edit event: path, new or not, earlier text, changed lines    |
| `cq/project.py`        | Skip rules, repo root, config lookup, trusted folders                   |
| `cq/tools.py`          | Finds programs safely and runs them with a time limit                   |
| `cq/formatters.py`     | Formatter table and the decision to format                              |
| `cq/linters.py`        | Linter table and output parsers                                         |
| `cq/state.py`          | Per-session file list, last problem set, warnings already given         |
| `cq/checks.py`         | End-of-turn checks: ty, clippy, `tsc`, clang-tidy, `dotnet build`       |
| `cq/modes.py`          | `on_edit` and `on_stop`                                                 |
| `cq/powershell.ps1`    | Runs `Invoke-Formatter` or PSScriptAnalyzer and prints JSON             |
| `config/`              | Global rules                                                            |
| `tests/`               | One test file per module, plus `samples/`                               |

---

### Task 1: Events, settings and project rules

**Files:** create `cq/__init__.py`, `cq/settings.py`, `cq/event.py`, `cq/project.py`, `tests/conftest.py`,
`tests/test_event.py`, `tests/test_project.py`

**Interfaces (produces):**

```python
@dataclass(frozen=True)
class Settings:
    home: Path; config_dir: Path; state_dir: Path; claude_dir: Path
    trusted_roots: tuple[Path, ...]; skip_roots: tuple[Path, ...]; tool_dirs: tuple[Path, ...]
    edit_timeout: float = 20; stop_timeout: float = 120
    @classmethod
    def default(cls) -> Self: ...

@dataclass(frozen=True)
class Edit:
    path: Path; session: str; is_new: bool; before: str | None
    changed: frozenset[int] | None   # new-file line numbers; None means every line
def parse_edit(event: Mapping[str, object]) -> Edit | None

def is_skipped(path: Path, s: Settings) -> bool
def repo_root(path: Path, s: Settings) -> Path | None
def find_config(path: Path, names: Sequence[str], s: Settings, *, table: str | None = None) -> Path | None
def is_trusted(path: Path, s: Settings) -> bool
```

Values:

- `state_dir` is `%LOCALAPPDATA%\code-quality-hook`; `trusted_roots` is `~/projects`; `skip_roots` is the temp folder and
  `claude_dir`. `hooks/code-quality` inside `claude_dir` isn't skipped. Compare resolved paths, so the junction and its
  target count as the same folder.
- Skipped folder names: `.git`, `node_modules`, `target`, `.venv`, `dist`, `.superpowers`, `obj`, `bin` beside a `.csproj`.
- Skipped files: `package-lock.json`, `pnpm-lock.yaml`, `bun.lock`, `yarn.lock`, `Cargo.lock`, `uv.lock`, `poetry.lock`,
  `packages.lock.json`, and any `*.lock`.
- `parse_edit` reads `tool_response.filePath`, `originalFile` (null for a new file) and `structuredPatch`. `changed` holds
  the lines starting with `+`, counted from each hunk's `newStart`.
- `find_config` walks up from the file's folder to the repo root. Without a repo, it stops below `home`. `table` is for
  `pyproject.toml`: it counts only if that table exists.

- [ ] **Step 1: Write the failing tests**

```python
def test_new_file_counts_every_line():
    e = parse_edit(event(type="create", originalFile=None, structuredPatch=[]))
    assert e.is_new and e.changed is None and e.before is None

def test_changed_lines_come_from_added_lines():
    hunk = {"oldStart": 3, "oldLines": 2, "newStart": 3, "newLines": 3, "lines": [" a", "-b", "+c", "+d"]}
    assert parse_edit(event(originalFile="x", structuredPatch=[hunk])).changed == frozenset({4, 5})

def test_unrelated_response_is_ignored(): assert parse_edit({"tool_response": "error text"}) is None

@pytest.mark.parametrize("p", ["node_modules/a.js", "Cargo.lock", ".git/x.py", "target/a.rs"])
def test_skips(repo, settings, p): assert is_skipped(repo / p, settings)

def test_claude_folder_is_skipped_except_the_hook(settings):
    assert is_skipped(settings.claude_dir / "projects/x.md", settings)
    assert not is_skipped(settings.claude_dir / "hooks/code-quality/hook.py", settings)

def test_config_search_stops_at_repo_root(repo, settings):
    (repo.parent / "ruff.toml").touch()
    assert find_config(repo / "src/a.py", ["ruff.toml"], settings) is None

def test_pyproject_counts_only_with_its_table(repo, settings):
    (repo / "pyproject.toml").write_text("[project]\nname='x'\n")
    assert find_config(repo / "a.py", ["pyproject.toml"], settings, table="tool.ruff") is None
```

- [ ] **Step 2:** Run `pytest -q`. Expected: import errors.
- [ ] **Step 3:** Implement the three modules. `conftest.py` provides `repo` (a temp folder with `.git`) and `settings`
  (temp folders, with the temp folder left out of `skip_roots`).
- [ ] **Step 4:** Run `pytest -q`. Expected: all pass.

### Task 2: Finding and running programs

**Files:** create `cq/tools.py`, `tests/test_tools.py`

**Interfaces:**

- Consumes: `Settings`
- Produces:

```python
class ToolError(Exception): tool: str; reason: str      # missing, timed out or crashed
@dataclass(frozen=True)
class Result: code: int; out: str; err: str
def find_tool(name: str, s: Settings, *, repo: Path | None) -> Path          # raises ToolError
def run(argv: Sequence[str | Path], *, cwd: Path, timeout: float, stdin: str | None = None,
        ok: Container[int] = (0, 1)) -> Result                               # raises ToolError
```

- `find_tool` checks absolute PATH entries, then `s.tool_dirs`, for `<name>.exe`. It ignores relative entries and any inside
  `repo`. Don't use `shutil.which`: on Windows it looks in the current folder first.
- `tool_dirs`, for sessions started with an old PATH: `~/.local/bin`, `~/.dotnet/tools`, `~/.local/share/bun/bin`,
  `%LOCALAPPDATA%\Biome\bin`, `%LOCALAPPDATA%\Microsoft\WinGet\Links`, the scoop shims, and fnm's default Node folder.
- `run` uses UTF-8 in both directions without newline translation, and on a timeout ends the whole process tree it
  started, not only the parent.

- [ ] **Step 1: Write the failing tests**

```python
def test_never_runs_a_program_from_the_repo(repo, settings, monkeypatch):
    (repo / "ruff.exe").write_bytes(b"MZ"); monkeypatch.chdir(repo)
    monkeypatch.setenv("PATH", f".;{repo}")
    with pytest.raises(ToolError): find_tool("ruff", settings, repo=repo)

def test_timeout_is_a_tool_error(tmp_path):
    with pytest.raises(ToolError, match="timed out"):
        run([sys.executable, "-c", "import time; time.sleep(9)"], cwd=tmp_path, timeout=0.5)

def test_unexpected_exit_code_is_a_tool_error(tmp_path):
    with pytest.raises(ToolError): run([sys.executable, "-c", "raise SystemExit(7)"], cwd=tmp_path, timeout=5)

def test_text_round_trip(tmp_path):
    echo = "import sys; sys.stdout.buffer.write(sys.stdin.buffer.read())"
    assert run([sys.executable, "-c", echo], cwd=tmp_path, timeout=5, stdin="é\r\n").out == "é\r\n"
```

- [ ] **Step 2:** Run `pytest -q tests/test_tools.py`. Expected: FAIL.
- [ ] **Step 3:** Implement `cq/tools.py`.
- [ ] **Step 4:** Run it again. Expected: PASS.

### Task 3: Formatters

**Files:** create `cq/formatters.py`, `cq/powershell.ps1`, `config/` files below, `tests/test_formatters.py`

**Interfaces:**

- Consumes: `Edit`, `Settings`, `find_config`, `is_trusted`, `find_tool`, `run`
- Produces:

```python
@dataclass(frozen=True)
class Formatter:
    name: str; suffixes: frozenset[str]; configs: tuple[str, ...]; table: str | None; trusted_only: bool
    def apply(self, text: str, path: Path, s: Settings) -> str      # raises ToolError or SyntaxProblem
class SyntaxProblem(Exception): ...                                  # the formatter rejected the text itself
def pick_formatter(path: Path, s: Settings) -> Formatter | None
def should_format(edit: Edit, f: Formatter, s: Settings) -> bool
def format_file(edit: Edit, s: Settings) -> bool                     # True if the file changed on disk
```

Commands, all checked on 2026-12-28. Each reads stdin and runs in the file's folder:

| Formatter      | Suffixes                                  | Command                                              | Project config                                                                 |
| -------------- | ----------------------------------------- | ---------------------------------------------------- | ------------------------------------------------------------------------------ |
| ruff           | `.py .pyi`                                | `ruff format --no-cache --stdin-filename F -`        | `ruff.toml`, `.ruff.toml`, `pyproject.toml` with `tool.ruff`                   |
| biome          | `.js .mjs .cjs .jsx .ts .mts .cts .tsx .json .jsonc .css` | `biome format --stdin-file-path=F`   | `biome.json`, `biome.jsonc`                                                    |
| prettier       | `.yaml .yml`, plus biome's suffixes and `.scss` if the project has a Prettier config | `node <npm global>/prettier/bin/prettier.cjs --stdin-filepath F` | `.prettierrc*`, `prettier.config.*`, `package.json` with a `prettier` key |
| rumdl          | `.md`                                     | `rumdl fmt --no-cache --stdin-filename F -`          | `.rumdl.toml`, `rumdl.toml`, `.markdownlint*`, `pyproject.toml` with `tool.rumdl` |
| rustfmt        | `.rs`                                     | `rustfmt --edition E`, E from the nearest `Cargo.toml` or its workspace | `rustfmt.toml`, `.rustfmt.toml`                             |
| stylua         | `.lua`                                    | `stylua --stdin-filepath F -`                        | `stylua.toml`, `.stylua.toml`                                                  |
| shfmt          | `.sh .bash`                               | `shfmt -filename F`                                  | `.editorconfig`                                                                |
| taplo          | `.toml`                                   | `taplo fmt -`                                        | `taplo.toml`, `.taplo.toml`                                                    |
| clang-format   | `.c .h .cc .cpp .cxx .hpp`                | `clang-format --assume-filename=F`, plus `--style=LLVM` without a project config | `.clang-format`, `_clang-format`                   |
| csharpier      | `.cs`                                     | `csharpier format --stdin-path F` (F must be absolute) | `.csharpierrc*`                                                              |
| qmlformat      | `.qml`                                    | `pyside6-qmlformat` on a temp copy (no stdin)        | `.qmlformat.ini`                                                               |
| powershell     | `.ps1 .psm1 .psd1`                        | `pwsh -NoProfile -File cq/powershell.ps1 -Mode Format` | `PSScriptAnalyzerSettings.psd1`, only if it names a formatting rule such as `PSUseConsistentIndentation` |

- Without a project config, pass the global one from `config/` where the tool takes one: `ruff.toml` (line length 120),
  `biome.json`, `rumdl.toml` (MD013 off), `PSScriptAnalyzerSettings.psd1`.
- `should_format` is true if the file is new, the project has a config, or `apply(edit.before) == edit.before`. A
  `trusted_only` formatter (Prettier) is never picked outside a trusted folder.
- `format_file` reads bytes and keeps the BOM and the main newline style. Just before writing, it reads the file again and
  gives up if the bytes changed. It writes through a temp file in the same folder and `os.replace`.

- [ ] **Step 1: Write the failing tests** (real tools)

```python
@pytest.mark.parametrize("name,bad,good", SAMPLES)     # one per row above, e.g. ("a.py", "x=1\n", "x = 1\n")
def test_new_file_is_formatted(repo, settings, name, bad, good): ...

def test_unformatted_file_without_config_is_left_alone(repo, settings):
    p = write(repo / "a.py", "x=1\ny = 2\n")
    assert not format_file(edited(p, before="x=1\ny = 1\n"), settings) and p.read_text() == "x=1\ny = 2\n"

def test_clean_file_stays_clean(repo, settings):
    p = write(repo / "a.py", "x = 1\ny=2\n")
    assert format_file(edited(p, before="x = 1\n"), settings) and p.read_text() == "x = 1\ny = 2\n"

def test_project_config_turns_formatting_on(repo, settings): ...      # same as the first, with ruff.toml: formatted

def test_crlf_and_bom_survive(repo, settings):
    p = repo / "a.py"; p.write_bytes(b"\xef\xbb\xbfx=1\r\n")
    format_file(created(p), settings); assert p.read_bytes() == b"\xef\xbb\xbfx = 1\r\n"

def test_newer_text_is_not_overwritten(repo, settings, monkeypatch): ...  # apply() rewrites the file itself; its text stays

def test_prettier_needs_a_trusted_folder(repo, untrusted_settings):
    assert pick_formatter(repo / "a.yaml", untrusted_settings) is None
```

- [ ] **Step 2:** Run `pytest -q tests/test_formatters.py`. Expected: FAIL.
- [ ] **Step 3:** Implement the module, the PowerShell helper and the config files.
- [ ] **Step 4:** Run it again. Expected: PASS.

### Task 4: Linters

**Files:** create `cq/linters.py`, `tests/test_linters.py`; extend `cq/powershell.ps1`; add rules to `config/`

**Interfaces:**

- Consumes: Tasks 1 and 2
- Produces:

```python
@dataclass(frozen=True, order=True)
class Problem: file: Path; line: int; rule: str; message: str
def lint_file(path: Path, s: Settings, *, is_new: bool) -> list[Problem]        # raises ToolError
def split_by_change(ps: Sequence[Problem], changed: frozenset[int] | None) -> tuple[list[Problem], int]
```

| Linter             | Command and output                                                      | Global rules                                                                                   |
| ------------------ | ----------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| ruff               | `ruff check --no-cache --output-format json F`                          | `select = ["ALL"]`; ignore `CPY001`, `D203`, `D213`, `COM812`, `ISC001`, each with a comment saying why |
| biome              | `biome lint --reporter=json F`                                          | recommended, plus `noExplicitAny`, `noNonNullAssertion` and `noUnusedVariables` as errors       |
| rumdl              | `rumdl check --no-cache --output-format json F`                         | all but MD013                                                                                  |
| shellcheck         | `shellcheck -o all -f json1 F`                                          | all optional checks; the project's `.shellcheckrc` replaces `-o all`                             |
| luacheck           | `luacheck --formatter plain --codes F`                                  | its defaults; the project's `.luacheckrc` if there is one                                      |
| taplo              | `taplo lint F`; the line comes from the `F:line:col` in its message     | its defaults                                                                                   |
| qmllint            | `pyside6-qmllint --json - F`                                            | adds `-I "C:/Program Files/YASB/core/qml"` and `…/core/qmltypes` if those folders exist         |
| PSScriptAnalyzer   | `cq/powershell.ps1 -Mode Lint`, JSON                                    | all default rules but `PSUseBOMForUnicodeEncodedFile`                                          |

- Project configs are the ones in Task 3's table; any `PSScriptAnalyzerSettings.psd1` counts here.
- A new `.ps1` or `.psm1` file without `Set-StrictMode -Version Latest` adds a `strict-mode` problem on line 1.
- `split_by_change` returns the problems on changed lines and the number of others.

- [ ] **Step 1: Write the failing tests** (real tools)

```python
@pytest.mark.parametrize("name,text,line,rule", FAULTS)
# ("l.py","import os\n",1,"F401") ("l.ts","const a: any = 1;\n",1,"lint/suspicious/noExplicitAny")
# ("l.sh","#!/bin/bash\necho $1\n",2,"SC2086") ("l.lua","local x=1\n",1,"W211") ("l.md","# A\ntext\n",1,"MD022")
# ("l.toml","a=1\na=2\n",2,"taplo") ("l.ps1","Set-StrictMode -Version Latest\ngci\n",2,"PSAvoidUsingCmdletAliases")
def test_fault_is_reported(repo, settings, name, text, line, rule): ...

def test_new_powershell_needs_strict_mode(repo, settings): ...        # "Get-Date\n" → rule "strict-mode", line 1
def test_project_rules_win(repo, settings): ...                       # ruff.toml ignoring F401 → no F401
def test_split_by_change():
    ps = [Problem(F, 1, "A", ""), Problem(F, 5, "B", "")]
    assert split_by_change(ps, frozenset({5})) == ([ps[1]], 1) and split_by_change(ps, None) == (ps, 0)
def test_no_cache_folder_is_left_behind(repo, settings): ...          # the repo holds only the sample and .git
```

- [ ] **Step 2:** Run `pytest -q tests/test_linters.py`. Expected: FAIL.
- [ ] **Step 3:** Implement. Check the Biome rule names with `biome explain <rule>`.
- [ ] **Step 4:** Run it again. Expected: PASS.

### Task 5: The edit mode

**Files:** create `cq/state.py`, `cq/modes.py`, `hook.py`, `tests/test_state.py`, `tests/test_on_edit.py`

**Interfaces:**

- Consumes: Tasks 1 to 4
- Produces:

```python
class Session:                                    # folder: state_dir/<session id>/
    def __init__(self, session: str, s: Settings) -> None
    def add(self, path: Path) -> None             # one small file per path, named by its hash: safe in parallel
    def files(self) -> list[Path]                 # existing files only
    def clear(self) -> None
    def warn_once(self, tool: str) -> bool        # True the first time; exclusive file creation
    last_problems: str | None                     # hash, read and written as a property
def on_edit(event: Mapping[str, object], s: Settings) -> dict[str, object]
```

`on_edit` runs these in order: parse, skip, `format_file`, `lint_file`, `Session.add`. Its output:

- **Problems on changed lines:** `{"decision": "block", "reason": R}`. R has up to 20 `file:line rule message` lines, then
  `… and N more` if cut, then `N other problems were already in this file.`
- **Reformatted:** `hookSpecificOutput` with `hookEventName: "PostToolUse"` and `additionalContext`: `The hook reformatted
  <file>. Read it again before editing lines near your change.` It can come together with problems.
- **`ToolError`, first time for that tool:** `{"systemMessage": "Code quality hook: <tool> <reason>; its checks are off for
  this file."}`. Formatting and linting fail separately.
- **Otherwise:** `{}`.

`hook.py edit|stop` adds its own folder to `sys.path`, reads stdin and prints the JSON as UTF-8. It turns any exception into
a `systemMessage` and exits 0. Session folders older than 7 days are deleted when a new one is created.

- [ ] **Step 1: Write the failing tests**

```python
def test_problem_goes_back_to_claude(repo, settings): ...     # new a.py "import os\n" → decision "block", "a.py:1 F401" in reason
def test_old_problems_are_only_counted(repo, settings): ...   # existing file, F401 on line 1, edit on line 3 → no block
def test_clean_edit_is_silent(repo, settings): ...            # {} and the file is on the session list
def test_missing_tool_warns_once(repo, settings_without_ruff): ...  # systemMessage on the first call, {} on the second
def test_syntax_error_is_a_problem_not_a_crash(repo, settings): ... # "def f(:\n" → block, text unchanged, no systemMessage
def test_path_with_space_and_accent(repo, settings): ...      # "my dir/é.py" → formatted and linted
def test_parallel_adds_are_all_kept(settings): ...            # 20 threads → 20 files
def test_hook_survives_bad_input(): ...                       # hook.py with stdin "not json" → exit 0, valid JSON
```

- [ ] **Step 2:** Run `pytest -q tests/test_state.py tests/test_on_edit.py`. Expected: FAIL.
- [ ] **Step 3:** Implement the three files.
- [ ] **Step 4:** Run them again. Expected: PASS.

### Task 6: The stop mode, with ty, clippy and tsc

**Files:** create `cq/checks.py`, `tests/test_checks.py`, `tests/test_on_stop.py`; modify `cq/modes.py`

**Interfaces:**

- Consumes: `Session`, `Problem`, `run`, `find_config`, `is_trusted`
- Produces:

```python
@dataclass(frozen=True)
class Check:
    name: str; suffixes: frozenset[str]; trusted_only: bool
    def root(self, path: Path, s: Settings) -> Path | None              # None: the check doesn't apply
    def run(self, root: Path, files: Sequence[Path], s: Settings) -> list[Problem]
CHECKS: tuple[Check, ...]
def on_stop(event: Mapping[str, object], s: Settings) -> dict[str, object]
```

| Check  | Root                                             | Command                                                                                                    |
| ------ | ------------------------------------------------ | ---------------------------------------------------------------------------------------------------------- |
| ty     | the repo root, or the file's folder              | `ty check --output-format gitlab [--python .venv] F…`, plus `--error all` if the project has no ty config   |
| clippy | nearest `Cargo.toml` (trusted folders only)      | `cargo clippy --all-targets --message-format=json -- -D warnings`, plus `-W clippy::pedantic` if there's no `[lints.clippy]` |
| tsc    | nearest `tsconfig.json`                          | `tsc -p ROOT --noEmit --pretty false`; for `.js` files only if `checkJs` is on                             |

- `on_stop` groups files by check and root, and runs the groups in parallel, at most 4 at once, within 120 s in total. It
  keeps only problems in listed files. ty's `import-not-found` never counts as a problem.
- **Problems, and their hash differs from `last_problems`:** store the hash and return `decision: "block"`. The reason lists
  them and says: `Fix the ones your changes caused. Tell the user about any you leave.`
- **The same hash again:** clear the list and return `{}`, so the turn ends and later turns don't repeat the check.
- **No problems:** clear the list and the hash, and return `{}`.

- [ ] **Step 1: Write the failing tests**

```python
def test_ty_finds_a_type_error(repo, settings): ...            # "x: int = 'a'\n" → rule "invalid-assignment", line 1
def test_missing_import_is_not_a_problem(repo, settings): ...  # "import PyQt6\n" → no problems
def test_tsc_finds_a_type_error(repo, settings): ...           # rule "TS2322", line 1
def test_clippy_runs_only_in_trusted_folders(repo, untrusted_settings): ...  # root() is None
def test_clippy_finds_a_warning(repo, settings): ...           # small crate without dependencies: "clippy::needless_return"
def test_blocks_once_then_lets_go(repo, settings): ...         # block, then {} for the same problems, then an empty list
def test_new_problems_block_again(repo, settings): ...
def test_problems_in_other_files_are_left_out(repo, settings): ...
def test_deleted_file_is_dropped(repo, settings): ...
def test_nothing_edited_runs_nothing(settings, monkeypatch): ...   # run() isn't called
```

- [ ] **Step 2:** Run `pytest -q tests/test_checks.py tests/test_on_stop.py`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run them again. Expected: PASS.

### Task 7: C, C++ and C# checks

**Files:** modify `cq/checks.py`; create `config/clang-tidy.yaml`, `config/dotnet.props`, `config/dotnet.targets`,
`config/Install-RoslynatorRules.ps1`, `tests/test_native_checks.py`

**Interfaces:** adds two `Check` entries to `CHECKS`.

- **clang-tidy:** its root is the folder of the nearest `compile_commands.json`, also looking in `build/`, or else the file's
  folder. Command: `clang-tidy --quiet [-p DIR] [--config-file=config/clang-tidy.yaml] F`. Without a compile database, add
  `-- -std=c++20 -Wall -Wextra` (C: `-std=c17`). Global checks: `bugprone-*`, `clang-analyzer-*`, `cppcoreguidelines-*`,
  `performance-*`, `modernize-*`. A project's `.clang-tidy` replaces them. A missing header (`file not found`) isn't a problem.
- **dotnet:** its root is the nearest `.csproj`, in trusted folders only. Command:
  `dotnet build -nologo -v q --no-incremental --disable-build-servers --artifacts-path <state_dir>/dotnet/<hash of root>
  -p:CustomBeforeMicrosoftCommonProps=config/dotnet.props -p:CustomAfterMicrosoftCommonTargets=config/dotnet.targets`.
  - `dotnet.props` sets `Nullable=enable`, `AnalysisLevel=latest-all` and `EnforceCodeStyleInBuild=true`. They go in props,
    not in `-p:`, because `-p:` would override the project's own values.
  - `dotnet.targets` adds the Roslynator rule DLLs as `Analyzer` items, if they're installed.
  - Remove duplicates: the build prints each warning twice.
- **`Install-RoslynatorRules.ps1`** downloads `roslynator.analyzers` 5.1.1 from NuGet, checks a pinned SHA-256 and unpacks
  `analyzers/dotnet/roslyn5.0/cs` to `%LOCALAPPDATA%\code-quality-hook\roslynator`. The hook never downloads anything.

- [ ] **Step 1: Write the failing tests**

```python
def test_clang_tidy_finds_use_after_move(repo, settings): ...     # rule "bugprone-use-after-move"
def test_missing_header_is_not_a_problem(repo, settings): ...     # #include "nope.h" → no problems
def test_dotnet_reports_all_three_rule_sets(repo, settings): ...  # CS8600, CA1852 and RCS1102, each once
def test_dotnet_leaves_the_project_untouched(repo, settings): ... # no bin or obj folder
def test_project_settings_win(repo, settings): ...                # <Nullable>disable</Nullable> → no CS8600
```

The three `dotnet` tests share one module-scoped build where they can, because each build takes about 14 s.

- [ ] **Step 2:** Run `pytest -q tests/test_native_checks.py`. Expected: FAIL.
- [ ] **Step 3:** Implement, then run `Install-RoslynatorRules.ps1`.
- [ ] **Step 4:** Run it again. Expected: PASS.

### Task 8: Turn it on

**Files:** modify `linked/claude/settings.json`, `home/.chezmoidata/packages.yaml`, the spec, `.gitignore` if needed

- [ ] **Step 1: The hook passes its own rules.** Run ruff with `config/ruff.toml`, `ty check --error all` and `pytest -q` in
  parallel. Expected: no problems, all tests pass. Fix the code rather than the rules.
- [ ] **Step 2: Time it.** Pipe a real event into `hook.py edit` for a `.py`, `.md` and `.ps1` file. Expected: under 1 s for
  Python and Markdown, and under 3 s for PowerShell. Report the numbers.
- [ ] **Step 3: Register both hooks**, adding to the arrays without changing the existing entries:

```json
{ "matcher": "Write|Edit",
  "hooks": [{ "type": "command", "command": "C:\\Users\\simsrw73\\.local\\bin\\python.exe",
    "args": ["-I", "-X", "pycache_prefix=C:\\Users\\simsrw73\\AppData\\Local\\code-quality-hook\\pycache",
             "C:\\Users\\simsrw73\\.config\\claude\\hooks\\code-quality\\hook.py", "edit"],
    "timeout": 30, "statusMessage": "Formatting and linting..." }] }
```

  The `Stop` entry has no matcher, ends in `"stop"`, and uses `timeout: 130` and `"Checking types..."`. Validate with
  `jq -e '.hooks.PostToolUse, .hooks.Stop' settings.json`.
- [ ] **Step 4: Live test** in a scratch repo under `~/projects`, deleted afterwards. Write a badly formatted `.py` file with
  an unused import: it gets formatted and F401 comes back. Edit it again without reading it first: the edit works. Leave a
  type error and end the turn: Claude is sent back once. If the hooks don't fire, the user opens `/hooks` once or restarts.
- [ ] **Step 5: Package inventory.** Add to the dev group: rumdl (`winget`, `rvben.rumdl`), pyside6-essentials (`uv`),
  typescript (`bun`), and as `native`: Biome, CSharpier and Roslynator's rules, with `check` and `get`. Don't run
  `chezmoi apply`; run `scripts/Test-Packages.ps1`.
- [ ] **Step 6: Commit.** Set the spec's status to `implemented`. Ask the user to unlock GPG first. Commit from PowerShell:
  the spec and plan; the hook; settings, packages and `CLAUDE.md`. `settings.json` and the plugin files already had
  uncommitted changes, so stage only this plan's lines and leave the rest. Commit `TODO-Tools.md` separately in DotForge.
  Don't push.

## Known effect

The end-of-turn notification hook also runs on Stop, at the same time. When this hook sends Claude back, the user gets one
notification early and another when the turn really ends.
