# Global instructions (all projects)

## My profile

@~/.config/claude-profile/profile.md

That's my personal profile. Use it in every session. When you learn something lasting about me
(personal details, preferences, habits, how I like to work, interests, projects), update it:

- Edit `~/.config/claude-profile/profile.md`, then run
  `chezmoi add --encrypt ~/.config/claude-profile/profile.md` to refresh the encrypted copy.
  Encrypting needs no passphrase; leave committing to me or the end of the task.
- Tell me in one line what you added or changed. Never update it silently.
- Update existing lines instead of adding duplicates; remove anything that turns out wrong.
- Never copy profile content into anything that leaves this machine unencrypted (this
  CLAUDE.md, project memory, the dotfiles repo, external services).
- Facts about a single project still go in that project's memory.

## Memory: one shared folder, tagged by project

All sessions share one memory folder (`autoMemoryDirectory` in my user settings), whatever folder they start in.

- Tag every memory with `projects: [name, …]` under `metadata`. Use the project the memory is *about* (its folder name
  under `~/projects`, or a tag already in use such as `dotfiles`), not the folder the session started in. Use
  `[global]` for rules that apply everywhere.
- List it in `MEMORY.md` once, under its main project's heading. Add a heading for a new project.
- When the work moves to another project, check that project's section and read the notes that apply.
- Before adding a memory, look for an existing one in every section, and extend its tags instead of copying it.
- `MEMORY.md` loads only up to 200 lines or 25 KB. Closeout warns at session start above 160 lines or 20 KB; you warn me
  too if a write takes it past that. Fix it by merging or retiring notes, or by moving a large project's lines to its
  own index file linked from `MEMORY.md`.

## Signed git commits

All of my repos sign commits with GPG (`commit.gpgsign=true`). When the gpg-agent passphrase
cache has expired, `git commit` fails with `gpg: signing failed: Timeout`, because the pinentry
window can't appear from your session.

- Ask me to run this and enter my passphrase, then retry (it works whichever shell `!` uses):
  `! pwsh -NoProfile -Command "'unlock' | & 'C:/Program Files/GnuPG/bin/gpg.exe' --clearsign"`
- Commit from PowerShell: Git Bash finds Git's own `gpg`, which can't read my key folder.
- Never bypass signing (`-c commit.gpgsign=false`, `--no-gpg-sign`), not even in scratch repos.
- Batch commits toward the end of a task so I only have to unlock once.

## AutoHotkey: errors to the console, never dialogs

When running, writing or debugging any AutoHotkey (v2) script, put this header at
the top so errors and warnings go to stdout/stderr instead of message boxes (a
dialog blocks the script, can't be read from a session, and is easy to dismiss by
accident):

```ahk
#ErrorStdOut
#Warn All, StdOut
OnError(LogToConsole)

LogToConsole(err, mode) {
    try FileAppend Format("{1}: {2} ({3}:{4}) {5}`n", Type(err), err.Message, err.File, err.Line, err.Extra), "**"
    return 1  ; handled: no dialog
}
```

A script started through ShellExecute (e.g. `AutoHotkey64_UIA.exe`) has no console:
then the output is lost, but there is still no dialog.

## WSL: run commands from a script file

In `wsl.exe -- bash -c '…'`, an outer shell expands `$variables` first, so `cd $d` can end up in the home folder.
Write the commands to a file and run that instead.

## Specs: show every decision

A spec or design document (any project, any skill that writes one) has a **Decisions** section. Each choice that
shapes the design gets a numbered entry (`D1`, `D2`, …) with:

- **The options** that were realistic, in a table with the pros and cons of each. Give the chosen option's real cons too.
- **The choice**, marked in the table: *selected* (I decided), *recommended* (needs my answer) or *proposed* (you
  chose it while writing; it stands unless I object). Never present your own choice as mine.
- **Why** that option won, in a sentence or two. If I gave no reason, say the reasoning is yours.

Put decisions that need my answer first, and start the section with an index table (number, decision, status, choice).
Don't bury a choice in the design text or invent weak options to fill a table. When a decision changes, update its
entry and the design text together.

## Code checks: the project has the final say

If a project has its own full lint or format check (a script, pre-commit, or the commands its CI runs), run it once
before calling code work finished, and fix what your changes caused. The project's rules win over my global ones.

## Skills: use what fits

These override the Superpowers plugin's own wording:

- Use a skill when its description fits the task, not on a small chance that it might apply.
- Give normal progress updates during long work; ignore a skill's limit of one short line between tool calls.

# graphify
- **graphify** (`C:\Users\simsrw73\.config\claude\skills\graphify\SKILL.md`) - any input to knowledge graph. Trigger: `/graphify`
When the user types `/graphify`, use the installed graphify skill or instructions before doing anything else.
