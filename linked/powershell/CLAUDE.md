# PowerShell Profile

Personal PowerShell 7+ profile for Windows 11, in one file. The command line tools are set up by the
**DotForge** module (`~/projects/DotForge`), so the profile holds only what is personal or not in DotForge yet.

## Files

| File | What it is |
| --- | --- |
| `profile.ps1` | The whole profile. The stubs in `Documents/PowerShell` dot-source it |
| `Microsoft.PowerShell_profile.ps1` | Microsoft's coreutils code and the terminal's shell integration. Loaded after `profile.ps1`, only by the console |
| `~/.config/dotforge/config.psd1` | DotForge's settings and tool list (chezmoi links it to `linked/dotforge`) |
| `install.ps1`, `Setup.Config.Junctions.txt` | Setup of a new PC by hand, from before chezmoi |

Keep the shell integration inside the `Set-StrictMode -Off` block: it fails under strict mode.

## Where a change goes

- **A tool, alias, picker, completion or theme:** DotForge, not here. Edit the tool list in `config.psd1`.
- **Something DotForge can't do yet:** `profile.ps1`, under the matching heading, and a line in DotForge's
  `TODO-Tools.md`, "Still in the user's profile". Remove both when DotForge has it.
- DotForge's pickers and aliases are listed in its `docs/reference.md`.

## Startup order in `profile.ps1`

1. Output level (`$Global:ProfileLogLevel`) and `Write-ProfileMsg`
2. `Import-Module DotForge; Start-DFSession`: first, because the rest reads the XDG variables it exports
3. Environment, yazi, aliases, functions, suggestions for missing commands
4. Transient prompt: after DotForge, because it needs starship's init and zoxide's prompt wrapper
5. **VS Code's terminal stops here** (`$Env:TERM_PROGRAM -eq 'vscode'`)
6. Responsive prompt, administrator and ssh-agent messages
7. Fridays: `Update-DFModule -All -Prune -UpdateHelp`
8. Transcript (`PowerShell.Transcripts/YYYY-MM-DD/` in Documents, kept 7 days)

Everything uses **Catppuccin Mocha**. The prompt is starship with the p9cat preset
(github.com/avodahrwx/starship-p9cat); its two scripts are in `~/.config/starship`.

## Working here

- Always use Context7 MCP for library docs without me asking
- git add/git commit at logical milestones
- Test a change by starting new shells, both plain and with `TERM_PROGRAM=vscode`, and compare the aliases, functions and
  variables with those from before
