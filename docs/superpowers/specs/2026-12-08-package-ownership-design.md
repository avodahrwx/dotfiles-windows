# Package ownership: DotForge for CLI tools, one app inventory for the rest

Date: 2026-12-08. Status: sections A to E decided; the
drift check is built (`scripts/Test-Packages.ps1`, 2026-12-27), and the packages script
installs DotForge's tools (not yet run on a new PC); the inventory format isn't.

## Problem

Installer choices live in two places that drift apart. DotForge records them
per tool (`install.prefer`/`install.avoid` with reasons, plus `InstallOrder =
scoop, winget` in `linked/dotforge/config.psd1`). `packages.yaml` repeats many
of the same tools by hand. Experiments across package managers left tools
installed two to four times. Nothing records natively installed apps (Claude,
agy, opencode desktop). And because `chezmoi apply` only ever adds, anything
uninstalled by hand but still listed comes back.

## Decisions

1. **DotForge owns every tool your DotForge config requests.** chezmoi installs
   them by calling DotForge, never from its own list. A tool's installer
   decision is made once, in DotForge: in the tool record when it's a fact about
   the tool (`avoid: scoop` for rustup), in `InstallVia` when it's your
   preference.
2. **`packages.yaml` is the inventory of everything else**, one line per app,
   recording how it's installed, native installs included.
3. **Runtimes are left to the apps that need them** and are ignored by the
   drift check instead of listed.
4. **Removal stays manual**, but a drift check makes it visible: listed but
   missing, installed but unlisted, installed twice.
5. **Installer preference: vendor installer, then winget, then scoop**
   (2026-12-23). Scoop manifests often set user environment variables
   (`BAT_CONFIG_DIR`, `FNM_DIR`, uv's folders, `OPENCODE_DISABLE_AUTOUPDATE`)
   and reset them on update, while DotForge needs to own them. DotForge's
   `InstallOrder` is now `script, winget, scoop`, and records whose scoop
   package sets such variables say `avoid: scoop` with the reason (bat, fnm,
   uv, alongside tealdeer and tlrc).

## Inventory format

```yaml
packages:
  scoop:
    buckets: [ ...unchanged... ]
  apps:
    - { name: Steam, via: winget, id: Valve.Steam, group: games }
    - { name: AutoHotkey, via: winget, id: AutoHotkey.AutoHotkey, scope: machine, group: desktop,
        why: "only a Program Files install gets AutoHotkey64_UIA.exe (process-compose)" }
    - { name: Claude, via: native, url: "https://claude.ai/download", group: ai }
    - { name: lldb-dap Python, via: python, id: "3.14", group: dev, why: "LLVM's lldb-dap embeds 3.14" }
  ignore:   # never listed, never reported: runtimes apps install for themselves
    - Microsoft.VCRedist.*
    - Microsoft.DotNet.*
    - Microsoft.WindowsAppRuntime.*
    - Microsoft.UI.Xaml.*
    - Microsoft.VCLibs.*
    - Microsoft.DirectX
    - Microsoft.GameInput
```

- `via`: `scoop`, `winget`, `msstore`, `npm`, `uv`, `pipx`, `cargo`,
  `psgallery`, `python`, `native`. A `native` entry is a record only. chezmoi
  never runs a vendor script; the packages step prints "not installed: X, get
  it from <url>" when the app is missing.
- `id`: the manager's id (scoop `bucket/app` as today). `scope: machine` is the
  current `elevated` list.
- `group`: free-form category (shell, dev, desktop, media, games, ai, office,
  system, hardware) for reading it like a spreadsheet: `yq '.packages.apps[] |
  select(.group == "games")'`.
- `why`: only when the choice isn't obvious. It replaces today's comments.
- One line per app keeps it skimmable and diffable.

## Script changes

`run_onchange_before_20-packages.ps1.tmpl`:

- The hash also covers `linked/dotforge/config.psd1`, so a change to the
  requested tools reruns it.
- Each section filters `apps` by `via` instead of reading its own list.
  Install logic is otherwise unchanged.
- After scoop, winget and DotForge are in place: `Start-DFSession` with the
  config, then `Install-DFTool -Missing -UseDefaults`. Gaps it reports are
  printed, not fatal.
- The cargo and Visual Studio blocks go away if cargo tools move to DotForge
  or scoop (decision B below).

New `scripts/Test-Packages.ps1` (run by hand; not part of apply), reusing the
comparison done for this spec:

- Listed but not installed (what the next apply would install).
- Installed but neither listed nor owned by DotForge, minus `ignore`.
- The same command from two or more sources, and which one wins on PATH.
- An app that is both listed and requested in DotForge (it must be in one place only).

Built 2026-12-27. The config is passed to `Start-DFSession` from the repo, because the
packages script runs before the links exist. 30 shared apps left `packages.yaml`; `curl`,
`PSFzf`, `dust` and `smartmontools` stay, for the reasons at the top of that file.

## Migration decisions

Defaults are my recommendation; strike through or change what you disagree with.

### A. DotForge side

| Item | Now | Recommendation |
|---|---|---|
| gh | list: winget; DotForge: scoop; both installed (winget wins on PATH) | winget now wins in DotForge too (InstallOrder). Scoop `gh` uninstalled 2026-12-23 |
| uv | list: winget; DotForge: scoop; native copy also installed (wins on PATH) | native: DotForge's uv record now has Astral's installer, preferred, and avoids scoop (its manifest sets UV_CACHE_DIR, UV_TOOL_DIR, UV_PYTHON_INSTALL_DIR). Winget `astral-sh.uv` uninstalled and dropped from the list 2026-12-23. Until the packages script calls DotForge, a fresh machine has no uv, and the uv tools step skips with a warning |
| fnm | list: winget; DotForge: scoop; only winget installed | winget: scoop's manifest sets FNM_DIR, so DotForge's record now avoids scoop. Nothing to uninstall |
| PSFzf | psgallery; DotForge would pick scoop | Done: `install.prefer: psgallery` in DotForge's record |
| choco | requested, not installed, "no package in any source" | Chocolatey's own installer (`https://community.chocolatey.org/install.ps1`). DotForge's script source can't run it yet (needs admin, installs outside home): DotForge T-96 |
| pip | requested; Python install manager doesn't put pip.exe on PATH | Done: uv owns Python (`uv pip`, `uv tool`), so `ExcludeTools = @('pip')` |
| python | Python install manager (3.14 for lldb-dap) and uv (default 3.15) | Done: uv only. DotForge's python record prefers uv; the packages script installs `python:` with `uv python install`; Neovim finds uv's 3.14 (`cpython-3.14-windows-x86_64-none`). Install manager and its 3.14 uninstalled; `%LOCALAPPDATA%\Python` downloads deleted 2026-12-27; its `cache` folder (437 MB) is Qt's QML cache, not the install manager's, and stays |
| Pinned runtimes | DotForge's tools run on the user's default Python and Node | Open: DotForge T-97 (pin them for DotForge's tools, isolated from the user's own versions) |
| git | scoop | winget `Git.Git`, machine scope. Same system settings as scoop's (autocrlf true, GCM). Done 2026-12-24: installed, `CLAUDE_CODE_GIT_BASH_PATH` and `YAZI_FILE_ONE` repointed (user-env script and Claude settings), scoop `git` uninstalled |
| claude-code, mdcat, mdv | requested, installed, not in chezmoi | nothing: DotForge owns them now |
| posh-git, Terminal-Icons, ps-dotenv, lsd | dropped in DotForge config, still in `packages.yaml` | Done: off the list and uninstalled; `insomnia` bucket removed |
| zellij, psmux, catppuccin-whiskers | cargo installs (zellij/psmux also in scoop) | Done: cargo zellij and psmux uninstalled (scoop's remain). whiskers uninstalled 2026-12-27 |
| wpmctl, wpmd | cargo, wpm replaced by process-compose | Done: uninstalled |

### B. Cargo and Visual Studio (done 2026-12-24)

Keep a working Rust with Microsoft's C++ tools. rustup stays, and `choose`,
`rustscan` and `sd` stay in cargo. The packages script uses any Visual Studio
that has the C++ tools (Community here), adds the workload to one that lacks it,
and otherwise installs `Microsoft.VisualStudio.BuildTools` with it. The Build
Tools aren't in `packages.yaml`, which would install them next to Community.

### C. Duplicates outside DotForge (done 2026-12-23)

| Tool | Kept | Removed |
|---|---|---|
| ripgrep, bat | winget `BurntSushi.ripgrep.MSVC`, `sharkdp.bat` | scoop (also cleared scoop's `BAT_CONFIG_DIR`) |
| bw | winget `Bitwarden.CLI` (vault still in `~/.local/share/bitwarden`) | scoop `bitwarden-cli` |
| ffmpeg | winget `Gyan.FFmpeg` | scoop `ffmpeg` |
| yt-dlp | nothing | winget `yt-dlp.yt-dlp`, `yt-dlp.FFmpeg` (never on PATH), its stale PATH entry |
| aria2 | scoop (used by scoop) | winget `aria2.aria2` |
| sysinternals | winget `Microsoft.Sysinternals.Suite` | scoop (extras); `sysinternals` bucket |
| ImageGlass | winget `DuongDieuPhap.ImageGlass` | `.MSI` id from the list only: both ids match the one install |
| ruff | uv tool | scoop `ruff` |
| gpg | winget `GnuPG.Gpg4win`, machine scope (`C:\Program Files\GnuPG`); git's `gpg.program` points there | scoop `gpg4win`, whose installer had written the HKLM entries winget listed as `GnuPG.Gpg4win` and `GnuPG.GnuPG`. A gnupg DotForge tool is in DotForge's TODO-Tools. Leftover: `scoop\apps\gpg4win\5.1.2\Gpg4win\bin\gpgex.dll`, locked by Explorer until sign-out |
| opencode | native desktop | scoop `opencode`, `opencode-desktop` (also cleared `OPENCODE_DISABLE_AUTOUPDATE`); `Anomaly.OpenCode.Desktop` from the list only, it matches the native install. No opencode CLI now |
| agy | native | winget `Google.AntigravityCLI` |
| codex | native, `irm https://chatgpt.com/codex/install.ps1 \| iex` (0.180.0, `%LOCALAPPDATA%\Programs\OpenAI\Codex\bin`). The installer rewrites the user PATH as a plain string, so the entry was added first as `REG_EXPAND_SZ` | npm `@openai/codex`, winget `OpenAI.Codex` (CLI; the desktop app stays) |
| gemini | superseded by agy | npm `@google/gemini-cli`, Gemini desktop. `~/.gemini` data left in place |
| node | fnm v26 | v24 |
| Oracle JRE 8 | OpenJDK 25 | Java 8 and its updater |
| PowerShell modules | latest | old `Admin` ×2, `Fonts` ×2 (Pester already single) |

### D. Listed but not installed (done 2026-12-24)

`Amazon.SendToKindle`, `Blizzard.BattleNet`, `MiTeC.TaskManagerDeLuxe`:
dropped from the list.

### E. Installed, not listed (decided 2026-12-27)

- **Listed:** `Anthropic.Claude`, `Bitwarden.BWS`, `CXWorld.CapFrameX`,
  `Devolutions.UniGetUI`, `dorssel.usbipd-win`, `Google.GeminiDesktop`,
  `Intel.PresentMon`, `Microsoft.OpenJDK.25`, `Microsoft.VisualStudio.Community`,
  `Microsoft.VisualStudioCode`, `NirSoft.ShellExView`,
  `OlegDanilov.RapidEnvironmentEditor`, `OpenAI.ChatGPT`,
  `PlummersSoftwareLLC.TMOG`, `T3Tools.T3Code`, `Tailscale.Tailscale`,
  `topgrade-rs.topgrade`, `Anomaly.OpenCode.Desktop`, `Intel.PresentMon.Console`; Store: iCloud; scoop: `caddy`,
  `fontget`, `php85`, `vivetool`; bun: OpenCode CLI, Oh My Pi,
  `mermaid-cli`, `ticktick-cli`, `skills`; cargo: `ondisk`; modules:
  `Scoop`, `Microsoft.PowerShell.SecretManagement`; uv tools: `graphifyy`, `pytest`, `routeros-lsp`, `sara`, `ty`. `mdcat` stays with DotForge, which requests it.
- **Listed as `native`** (reported when missing, never run): Bun, Codex, Herdr CLI
  and Desktop, Jump Desktop, Pi, Perplexity CLI, Perplexity (a Store app winget has no
  Store id for).
- **Not tracked,** because Windows or another app brings them:
  `Microsoft.CLRTypesSQLServer.2019`, `Microsoft.Edge`, `Microsoft.Outlook`,
  `Microsoft.Teams`, `Microsoft.WindowsTerminal`, `Microsoft.DotNet.SDK.10`, scoop
  `vcredist2022`, `Zen-Team.Zen-Browser.Twilight`. The drift check's `ignore` list
  needs these.
- **Omitted by choice:** Stardock Object Desktop, Knossos.NET (also for `ignore`).
- **Removed:** Cursor, Bonjour, Dell Display and Peripheral Manager, NetTime,
  GlazeWM, cava, whkd, StartAllBack, Files, Zebar (all found already gone) and
  Mica For Everyone, Winaero Tweaker, ego lite, Character Map UWP, Dia, Deno,
  `samply`.
- **pipx:** `beets`, `glances` and `rich-cli` moved to uv; scoop `pipx` dropped.
- **Source matters:** `sara` comes from its GitHub repo (PyPI's `sara` is unrelated),
  so the drift check compares each tool's source as well as its name.

### F. Config not under chezmoi (separate follow-up)

- `~/.config/process-compose`: done 2026-12-27, now the junction `links.yaml`
  asks for.
- Checked 2026-12-27. **Added:** Windows Terminal, `skills/config.yaml`,
  `Typora.cmd` (now returns at once) and `Repair-BlockedJunction.ps1`.
- **DotForge writes them:** `broot`, `fastfetch`, `fzf`, `less`, `vivid`,
  `inshellisense`; the files here match its own copies.
- **Left out:** `glow` (plain defaults); VS Code (uses Settings Sync); PowerToys,
  Notepad++ and Everything (rewrite their own settings); `gnupg/gpg-agent.conf`
  (`.gitignore` keeps the whole `gnupg` folder out of this public repo). Zed was
  already managed; Espanso has no config here.
- **Dropped:** superfile, app and config (yazi replaced it); the `cava` and
  `glazewm` configs, whose apps are gone.
- Not checked closely: `opencode`, `herdr-app`.

## Order of work

1. You review this spec and settle A–E.
2. DotForge changes (PSFzf prefer, InstallVia if any, choco/pip), in the
   DotForge repo.
3. Convert `packages.yaml` to the inventory format with the settled entries;
   update the packages script; add `scripts/Test-Packages.ps1`.
4. Uninstall the removals (listed back to you first). Section C is done.
5. Run the drift check until it's clean, then commit.
