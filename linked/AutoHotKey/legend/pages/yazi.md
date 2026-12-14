---
match: Yazi: ahk_exe WindowsTerminal.exe
---
# Yazi

Terminal file manager. `F1` or `~` shows every key.

Yazi sets the terminal title to "Yazi: <folder>", which is what `match:` finds.
Inside Windows Terminal, Alt+/ then offers this page and the terminal's.
Keys marked (mine) come from ~/.config/yazi/keymap.toml.

## Move
- `H / J / K / L` Parent / down / up / open
- `Shift+H / Shift+L` Back / forward in history
- `G G / Shift+G` Top / bottom
- `Ctrl+U / Ctrl+D` Half page up / down
- `Shift+F` Jump to a file by its first letter (mine)
- `Z` Jump with fzf
- `Shift+Z` Jump with zoxide

## Go to
- `G H` Home
- `G D` Downloads
- `G C` ~/.config
- `G Shift+C` Drive C: (mine)
- `G Shift+G` Drive G: games (mine)
- `G Shift+S` Drive S: store (mine)

## Find
- `F` Filter this folder
- `S` Search names (fd)
- `Shift+S` Search contents (ripgrep)
- `/ / ?` Find next / previous
- `N / Shift+N` Next / previous match
- `.` Show hidden files

## Select
- `Space` Select
- `V` Visual select
- `Ctrl+A` Select all
- `Ctrl+R` Invert selection
- `Esc` Clear selection, cancel

## Files
- `Enter / Shift+O` Open / open with
- `Y / X` Copy / cut
- `P` Paste (into the hovered folder) (mine)
- `Shift+Y` Cancel copy or cut
- `Ctrl+Y` Copy files to the Windows clipboard (mine)
- `D` Trash
- `Shift+D` Delete permanently
- `A` Create (end with / for a folder)
- `R` Rename
- `Shift+C` Compress (ouch) (mine)
- `Alt+D` Diff selected with hovered (mine)

## Copy path
- `C C` Path
- `C D` Folder path
- `C F` File name
- `C N` Name without extension

## View
- `, M / , S / , N` Sort by modified / size / name (Shift reverses)
- `Tab` File info (spot)
- `Shift+J / Shift+K` Scroll preview
- `F9 / F10` Hide parent / preview pane (mine)
- `Ctrl+F10` Maximize preview (mine)

## Shell and Git
- `;` Run a shell command
- `:` Run and wait
- `!` PowerShell here (mine)
- `G I` lazygit (mine)
- `G V` Files changed in Git (mine)
- `W` Tasks

## Tabs
- `T T` New tab
- `T R` Rename tab
- `1–9` Switch tab
- `[ / ]` Previous / next tab
- `Ctrl+C` Close tab
- `Q` Quit
