---
status: superseded
verified: 2026-12-28T17:26:56Z
plans:
  - ../plans/2026-12-28-code-quality-hook.md
---

# Format and lint hook for Claude Code: design

**Date:** 2026-12-28

**Superseded on 2026-12-28:** the hook is now the `code-quality` plugin in
[avodahrwx/dotfiles-claude](https://github.com/avodahrwx/dotfiles-claude). The paths below are the old ones.

## Intent

Every file Claude writes or edits, in any project, is formatted and strictly linted without anyone asking. Failures go
straight back to Claude to fix, so sloppy code doesn't reach review.

**Goals**

- Feedback within about a second of an edit, and type checks before Claude hands work back.
- Strict rules by default. A project's own config always wins over the global one.
- Small diffs: a one-line edit never reformats a file that wasn't formatted before.

**Not goals**

- Checking files changed by shell commands, by hand, or by Codex and Antigravity workers.
- Replacing a project's CI or pre-commit hooks.
- C# analysis outside a project (a lone `.cs` file is only formatted).
- AutoHotkey, RouterOS (`.rsc`) and redscript (`.reds`) files.

**This would be a failure if** it blocked work because a linter was missing or crashed, rewrote other people's code, or
ran a program that a cloned repo supplied in place of the real linter.

## Decisions

| #   | Decision                                 | Status      | Choice                                             |
| --- | ---------------------------------------- | ----------- | -------------------------------------------------- |
| D12 | Projects with their own detailed rules   | selected    | Their rules in the hook, their own check at the end |
| D1  | Type checking for JavaScript/TypeScript  | selected    | Install TypeScript globally and run `tsc`          |
| D2  | What gets formatted                      | selected    | New files, and projects with a formatter config    |
| D3  | When the checks run                      | selected    | Fast ones per edit, slow ones at the end of a turn |
| D4  | Python type checker                      | selected    | ty                                                 |
| D5  | JavaScript, Markdown and QML linters     | selected    | Biome, rumdl, `pyside6-essentials`                 |
| D6  | Problems that were there before the edit | proposed    | Count them, show details only for changed lines    |
| D7  | Files that were already clean            | proposed    | Keep them formatted                                |
| D8  | How hard the end-of-turn check pushes    | proposed    | Send Claude back once per set of problems          |
| D9  | Where the global rules live              | proposed    | Beside the hook, passed to each tool               |
| D10 | Language of the hook script              | proposed    | Python                                             |
| D11 | Tools that run code from the repo        | proposed    | Only under `~/projects`                            |
| D13 | C, C++ and C# tools                      | selected    | clang-format, clang-tidy, CSharpier, .NET analyzers + Roslynator |
| D14 | How the C# analyzers run                 | proposed    | One `dotnet build` with both rule sets             |
| D15 | Python files outside a package           | proposed    | Turn off ruff's `INP001`                           |
| D16 | Python imports that ty can't find        | proposed    | Hide them and the errors that follow from them     |
| D17 | When a problem counts as already reported | proposed   | Same file, rule and message                        |
| D18 | What counts as a formatter config        | proposed    | For ruff and shell, only actual format settings    |

D6 to D11 were approved with the design on 2026-12-28 and stay marked as proposed because Claude chose them. D15 to D18 were
added at close-out.

### D12: Projects with their own detailed rules

| Option                                                                    | Pros                                                                 | Cons                                                                    |
| ------------------------------------------------------------------------- | -------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| **Their rules in the hook, their own check at the end** (*selected*)      | Quick feedback, and only one set of rules, so nothing is fixed twice | The final check is an instruction to Claude, so no hook enforces it     |
| Global rules while working, project rules at the end                      | The hook behaves the same everywhere                                 | The two can disagree, so code is formatted one way and then redone      |
| Turn the hook off in those projects                                       | The project is in full control                                       | Problems show up only at the end; needs a switch for each project       |

**Why:** you approved it; the reasoning is mine. The hook only decides when checks run; the project decides the rules. This is worked out
per tool: a project that configures only ruff still gets the global rules for its Markdown. Looser project rules win too.
"Their own check" is what the project already uses: CI, pre-commit, or a script such as DotForge's `Invoke-DFLint.ps1`.
Claude runs it once before calling work finished, because it can cover more than edited files. A line in the global
`CLAUDE.md` says so.

### D1: Type checking for JavaScript/TypeScript

Biome lints but isn't a type checker, so it can't enforce `strict: true`. Bun
doesn't check types either: it strips them and runs the code. In a test, Bun ran `const n: number = "not a number"`
without a complaint, and `tsc` 7.1.2 rejected it in 0.4 s.

| Option                                   | Pros                                             | Cons                                                                                |
| ---------------------------------------- | ------------------------------------------------ | ----------------------------------------------------------------------------------- |
| **Global TypeScript** (*selected*)       | Real type checks; works in every project         | One more global package; its version can differ from the project's                   |
| The project's own `node_modules` copy    | Always the right version                         | Runs a program supplied by the repo; nothing is checked where it isn't installed    |
| Biome only                               | Nothing to install                               | Type errors go unnoticed, against the strict-everywhere rule                        |

**Why:** you approved it; the reasoning is mine. It's the only option that is both strict and safe. It runs only where a
`tsconfig.json` exists, such as closeout. Bun installs it, because Bun's program folder doesn't move the way fnm's does.

### D2: What gets formatted

| Option                                                | Pros                                       | Cons                                                        |
| ----------------------------------------------------- | ------------------------------------------ | ----------------------------------------------------------- |
| **New files and configured projects** (*selected*)    | Small diffs; clones are safe               | Existing files stay unformatted until a repo gets a config  |
| Everything touched                                    | Simplest and most consistent               | Noisy diffs, including in other people's code               |
| Own repos, after one "format all" commit each         | Cleanest result                            | Most work up front                                          |

**Why:** you picked this one; no reason given. Mine for recommending it was that formatters rewrite whole files.

### D3: When the checks run

| Option                                          | Pros                                         | Cons                                                               |
| ----------------------------------------------- | -------------------------------------------- | ------------------------------------------------------------------ |
| **Fast per edit, slow at the end** (*selected*) | Quick feedback; type checks see finished work | Needs two hooks; type errors show up later                         |
| Everything per edit                             | One hook                                     | False errors halfway through a change that spans several files     |
| Git pre-commit in each repo                     | Also covers your own edits                   | Setup in every repo; problems show up only at commit               |

**Why:** you picked this one; no reason given. ty is fast enough to run per edit, but the false errors would remain, so
type checks stay at the end.

### D4: Python type checker

Measured on 2026-12-28, with ty 1.5.0:

| Project (Python files)   | ty     | basedpyright |
| ------------------------ | ------ | ------------ |
| yasb-uxlint (4)          | 180 ms | 1,941 ms     |
| yasb-addons-prefs (3)    | 140 ms | 622 ms       |
| yasb-addons-drives (2)   | 131 ms | 624 ms       |
| a private mod (1)        | 153 ms | 1,009 ms     |

| Option              | Pros                                                                                     | Cons                                                                                 |
| ------------------- | ---------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| **ty** (*selected*) | 4 to 11 times faster; found the same real bugs in a test file, with less noise           | No single strict switch, so every rule is turned on; doesn't flag missing annotations |
| basedpyright        | Has a strict mode; reports missing annotations itself                                    | Slower; 341 errors and 2,346 warnings on yasb-uxlint alone                           |

**Why:** you suggested it, and the test supports it. ruff's `ANN` rules flag the missing annotations and `Any` parameters
that ty leaves out. The Pyright editor plugin isn't affected.

### D5: JavaScript, Markdown and QML linters

| Option                                                        | Pros                                                                   | Cons                                                        |
| ------------------------------------------------------------- | ---------------------------------------------------------------------- | ----------------------------------------------------------- |
| **Biome, rumdl, pyside6-essentials** (*selected*)             | Fast; each also formats; the Qt version matches YASB's (6.12.1)        | Biome has fewer rules and plugins than ESLint               |
| ESLint, markdownlint, Qt through aqtinstall                   | The most rules and plugins                                             | Slower Node tools; aqtinstall needs a second step to get Qt |

**Why:** you chose the tools. Between your two QML options, `pyside6-essentials` was my pick, because it installs in one step.

### D6: Problems that were there before the edit

| Option                                                  | Pros                                                | Cons                                                                       |
| ------------------------------------------------------- | --------------------------------------------------- | -------------------------------------------------------------------------- |
| **Details for changed lines, a count for the rest** (*proposed*) | Claude fixes its own work without side trips        | A problem that an edit causes on another line is only counted              |
| Everything in the file                                  | Nothing is hidden                                   | A small edit to an old file turns into a cleanup                           |

**Why:** the reasoning is mine. It matches D2: small, focused diffs. In new files, every line counts as changed. A syntax error is always
shown in full, wherever it is.

### D7: Files that were already clean

| Option                                         | Pros                                                              | Cons                                                    |
| ---------------------------------------------- | ----------------------------------------------------------------- | ------------------------------------------------------- |
| **Keep a clean file clean** (*proposed*)       | Files Claude created stay formatted later; adds no diff noise     | One more formatter run, on the content before the edit  |
| Follow D2 to the letter                        | Simpler                                                           | A new file is formatted once, then drifts               |

**Why:** the reasoning is mine. If a file matched the formatter before the edit, formatting it again only touches the edit.

### D8: How hard the end-of-turn check pushes

| Option                                        | Pros                                              | Cons                                                        |
| --------------------------------------------- | ------------------------------------------------- | ----------------------------------------------------------- |
| **Once per set of problems** (*proposed*)     | Can't loop; Claude can explain an old problem     | Claude could stop with a problem unfixed, but has to say so |
| Until everything is clean                     | Strictest                                         | Can trap Claude on errors it didn't cause                   |
| Report only                                   | Never delays the end of a turn                    | Easy to ignore                                              |

**Why:** the reasoning is mine. The message tells Claude to fix what it caused and to report the rest to you.
A problem that was already reported doesn't send Claude back again (D17).

### D9: Where the global rules live

| Option                                              | Pros                                                       | Cons                                                              |
| --------------------------------------------------- | ---------------------------------------------------------- | ----------------------------------------------------------------- |
| **Beside the hook, passed to each tool** (*proposed*) | Tracked in dotfiles; one folder; your manual runs don't change | Running `ruff` by hand gives different results from the hook      |
| Each tool's own user config folder                  | The same rules by hand and in the hook                     | Scattered over `%APPDATA%` and `~/.config`; not every tool has one |

**Why:** the reasoning is mine. The settings are still config files, not environment variables.

### D10: Language of the hook script

| Option                    | Pros                                                | Cons                                                       |
| ------------------------- | --------------------------------------------------- | ---------------------------------------------------------- |
| **Python** (*proposed*)   | Starts in 0.09 s; ruff and ty can check the hook    | Your other hooks are PowerShell                            |
| PowerShell                | Matches your other hooks                            | Starts in 0.34 s, on every edit                            |
| Node                      | Starts in 0.08 s                                    | fnm's `node` path changes with each shell session          |

**Why:** the reasoning is mine. It runs on every edit, so startup time matters most.

### D11: Tools that run code from the repo

Clippy and `dotnet build` run a project's build scripts, and Prettier can load JavaScript configs and plugins from the
repo. The final review showed that some linter configs run code too: luacheck, PSScriptAnalyzer and rumdl configs, and
Rust's toolchain file. Outside `~/projects`, the hook ignores those and uses its own rules. It
also ignores qmllint's settings file there. YAML isn't formatted outside `~/projects`, and neither are web files in
projects that use Prettier.

| Option                                    | Pros                                             | Cons                                                              |
| ----------------------------------------- | ------------------------------------------------ | ----------------------------------------------------------------- |
| **Only under `~/projects`** (*proposed*)  | Reading a clone in `~/src` never runs its code   | Clones kept in `~/projects`, such as komorebi, count as trusted   |
| Everywhere                                | Same checks in every folder                      | One edit in an untrusted clone could run its code                 |
| Nowhere                                   | Safest                                           | No clippy and no C# analysis                                      |

**Why:** the reasoning is mine. Those are the repos you build anyway.

### D13: C, C++ and C# tools

| Option                                                                            | Pros                                                              | Cons                                                                     |
| --------------------------------------------------------------------------------- | ----------------------------------------------------------------- | ------------------------------------------------------------------------ |
| **clang-format, clang-tidy, CSharpier, .NET analyzers + Roslynator** (*selected*) | The standard tools; clang and the .NET analyzers were already installed | clang-tidy needs the project's compile settings to understand its headers |
| `dotnet format` in place of CSharpier                                             | Comes with the SDK; follows `.editorconfig`                       | Loads the whole project, so it's too slow per edit; leaves more layout choices open |
| cppcheck in place of clang-tidy                                                   | Works without compile settings                                    | Fewer checks                                                             |

**Why:** you chose the tools; no reason given.

### D14: How the C# analyzers run

| Option                                                   | Pros                                                                   | Cons                                                                  |
| -------------------------------------------------------- | ---------------------------------------------------------------------- | --------------------------------------------------------------------- |
| **One `dotnet build` with both rule sets** (*proposed*)  | One run; build output goes to `%LOCALAPPDATA%\code-quality-hook`, so the project is untouched | The first build is slow: 14 s for a tiny test project                 |
| `dotnet build`, then the `roslynator` command            | Uses Roslynator's own tool                                             | Two runs; the command comes without rules, so they're needed anyway   |
| Add the Roslynator package to each project               | Also works in Visual Studio and CI                                     | Changes every project file                                            |

**Why:** the reasoning is mine. Tested on 2026-12-28: one build reported compiler, Microsoft and Roslynator warnings.

### D15: Python files outside a package

| Option                                    | Pros                 | Cons                                     |
| ----------------------------------------- | -------------------- | ---------------------------------------- |
| **Turn off ruff's `INP001`** (*proposed*) | Single scripts pass  | A forgotten `__init__.py` isn't reported |
| Keep it on                                | Catches that mistake | Every single script fails                |

**Why:** the reasoning is mine. Single scripts are common here.

### D16: Python imports that ty can't find

| Option                                                            | Pros                                                         | Cons                                       |
| ----------------------------------------------------------------- | ------------------------------------------------------------ | ------------------------------------------ |
| **Hide them, and the `Unknown` errors in that file** (*proposed*) | YASB addons, whose PyQt6 is only inside YASB, aren't flooded | Can hide a real error or a mistyped import |
| Report everything                                                 | Nothing is hidden                                            | False errors on every addon edit           |

**Why:** the reasoning is mine. False errors would teach Claude to ignore the check.

### D17: When a problem counts as already reported

| Option                                       | Pros                               | Cons                                               |
| -------------------------------------------- | ---------------------------------- | -------------------------------------------------- |
| **Same file, rule and message** (*proposed*) | Moving code doesn't raise it again | An identical second problem in that file is missed |
| Include the line number                      | Catches the second one             | Any edit above it sends Claude back again          |

**Why:** the reasoning is mine. It keeps D8's promise not to loop.

### D18: What counts as a formatter config

| Option                                                           | Pros                                | Cons                                                                               |
| ---------------------------------------------------------------- | ----------------------------------- | ---------------------------------------------------------------------------------- |
| **For ruff and shell, only actual format settings** (*proposed*) | Lint-only projects keep small diffs | A project that relies on ruff's default format needs an empty `[tool.ruff.format]` |
| Any config file for the tool                                     | Simpler                             | A lint-only config or an unrelated `.editorconfig` reformats whole files           |

**Why:** the reasoning is mine. It follows D2's goal of small diffs.

## How it works

### After each edit (PostToolUse on `Write|Edit`)

1. Skip the file if it's a type we don't handle, a lock file, or in `.git`, `node_modules`, `target`, `.venv`, `dist`,
   `.superpowers`, the temp folder or Claude's own config folder. The hook's own files are the exception and are checked. A C# project's
   `bin` and `obj` folders are skipped too.
2. Format it if it's new, the project has a config for that formatter, or it was clean before the edit (D2, D7). Lint
   settings alone don't count as a formatter config. If a formatter returns nothing, the file stays as it is.
3. Lint it. The hook never applies lint fixes, because they can delete an import before the code that uses it is written.
4. If there are problems, return them to Claude: `file:line rule message`, at most 20, plus the count from D6. A syntax
   error is always returned, wherever it is in the file.
5. If formatting changed the file, tell Claude, so its next edit uses the current text.
6. Add the file to a list for this session.

### At the end of a turn (Stop)

1. Take the files on the list. Files edited by subagents are on it too. If it's empty, stop here.
2. Run ty, clippy, `tsc`, clang-tidy and `dotnet build` in parallel, once per project, and keep the problems in listed files.
3. If there are any, send Claude back with them, once per set (D8): problems it was already sent back with don't count
   again. Otherwise, clear the list.

### Rules for each language

| Files                    | Format                         | Lint per edit                         | At the end of a turn                          |
| ------------------------ | ------------------------------ | ------------------------------------- | --------------------------------------------- |
| Python                   | ruff                           | ruff, all rules minus a short list    | ty, all rules as errors                       |
| PowerShell               | `Invoke-Formatter`             | PSScriptAnalyzer, all default rules but one (BOM) |                                               |
| Rust                     | rustfmt                        |                                       | clippy, warnings as errors, pedantic          |
| JS, TS, JSON, CSS        | Biome                          | Biome, recommended rules plus no `any` | `tsc`, where there's a `tsconfig.json` (D1)   |
| Markdown                 | rumdl                          | rumdl, no line-length rule            |                                               |
| QML                      | `pyside6-qmlformat`            | `pyside6-qmllint` with YASB's types   |                                               |
| Lua                      | stylua                         | luacheck                              |                                               |
| Shell                    | shfmt                          | shellcheck, all optional checks       |                                               |
| C, C++                   | clang-format, LLVM style       |                                       | clang-tidy, compiler warnings on              |
| C#                       | CSharpier                      |                                       | `dotnet build`: all .NET rules, Roslynator, nullable |
| TOML                     | taplo                          | taplo                                 |                                               |
| YAML                     | Prettier                       |                                       |                                               |

- **Projects with a Prettier config** use Prettier in place of Biome's formatter. SCSS is formatted only in those
  projects.
- **PowerShell strict mode:** a new `.ps1` or `.psm1` file without `Set-StrictMode -Version Latest` is reported.
- **C and C++ headers:** clang-tidy uses the project's `compile_commands.json`, which CMake can write. Without one it
  assumes C17 or C++20, and a header it can't find is ignored. It took 2 s on a small test file.
- **Python imports:** ty uses the project's `.venv` if it has one. An import it can't find is hidden (D16). The YASB addons
  import PyQt6, which only YASB itself has.
- **ruff's short list** drops only rules that contradict each other or the formatter. Each one gets a comment saying why.

### When something goes wrong

- **A tool is missing, crashes or takes too long** (20 s per edit, 120 s at the end): the edit stands, and you get a
  one-line warning naming the tool, once per session. The first clippy run in a project can be slow: 18 s on ondisk,
  then 0.3 s.
- **Finding the tools:** from PATH, then from a fixed list of install folders, using absolute paths only, and never from inside the repo being checked.

## Files

All in the dotfiles repo, under `linked/claude/`:

- `hooks/code-quality/hook.py` and its `cq/` modules: the program, with one mode per event
- `hooks/code-quality/config/`: the global rules for each tool
- `hooks/code-quality/tests/`: the tests
- `settings.json`: one new entry each under `PostToolUse` and `Stop`; the Typora, notification and Orca hooks stay as they are

Also in the dotfiles repo: `packages.yaml` gets Biome, rumdl, `pyside6-essentials`, TypeScript, CSharpier and
Roslynator's rules, until DotForge manages them. Biome and the .NET tools go in as `native`, which reports them when
they're missing but doesn't install them.

## Testing

- For each language, a badly formatted, faulty sample: check that it's formatted and that the right rule is reported.
- An unformatted existing file with no project config: check that only the edited lines change.
- A missing tool, a crashing tool, and a fake `ruff.exe` in the repo: check that the edit stands and the fake never runs.
- The Stop check: check that it sends Claude back once, then lets it finish.
- A live test: make a real edit in a session and watch both hooks run.
- The hook passes its own rules.

## Left to the builder

- The exact ruff and Biome rule lists, within the table above.
- The format of the session list, as long as parallel edits can't corrupt it.
- Whether the edit event includes the file's earlier content, which D6 and D7 need. If it doesn't, use git's copy.

## Outcome

**Built differently from the plan**

- The edit event leaves out the earlier text of larger files. The hook rebuilds it from the patch instead of using git's
  copy.
- A review before the commit found that the first version could empty generated C# files and run code from untrusted
  configs. Both were fixed, along with the other important findings; the tests are in `test_review_findings.py`.

**Tested:** 115 automated tests, ruff and ty on the hook itself, and live edits, including a generated C# file and a file
with an old problem. The end-of-turn check was tested in a real session on 2026-12-28: it sent Claude back with two type
errors, then let it finish when only one of them was fixed.

**Not tried yet:** clippy and the C# build in the finished hook on a full-size project; edits made by subagents.

**Known gaps:** clippy writes to the project's `target` folder and may create `Cargo.lock`. New files get LF unless
written with CRLF, even if ruff's config asks for CRLF.
