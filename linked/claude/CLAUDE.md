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

## Signed git commits

All of my repos sign commits with GPG (`commit.gpgsign=true`). When the gpg-agent passphrase
cache has expired, `git commit` fails with `gpg: signing failed: Timeout`, because the pinentry
window can't appear from your session.

- Ask me to run `! 'unlock' | gpg --clearsign | Out-Null` and enter my passphrase, then retry.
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

# graphify
- **graphify** (`~\.config\claude\skills\graphify\SKILL.md`) - any input to knowledge graph. Trigger: `/graphify`
When the user types `/graphify`, use the installed graphify skill or instructions before doing anything else.
