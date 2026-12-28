<#
Fresh-machine setup for avodahrwx/dotfiles-windows (chezmoi).

Download this file from the repo (the README has the link) and run it from Windows
PowerShell or pwsh:
    powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1

It sets the XDG folders, turns on Developer Mode and installs git and gh (a UAC
prompt each), installs scoop + the tools chezmoi needs, signs in to GitHub and Bitwarden, then runs
`chezmoi init --apply`, which installs everything else.
#>
$ErrorActionPreference = 'Stop'

# The folders come first: every later install and sign-in (gh, bw) reads them,
# or writes to AppData. Keep in step with run_before_05-user-env.ps1.tmpl, which
# sets them again on every apply (tests/Dotfiles.Tests.ps1 checks the two match).
# Written to the registry without a broadcast: the sign-out at the end applies them.
$base = [ordered]@{
    XDG_CONFIG_HOME = Join-Path $HOME '.config'
    XDG_DATA_HOME   = Join-Path $HOME '.local\share'
    XDG_STATE_HOME  = Join-Path $HOME '.local\state'
    XDG_CACHE_HOME  = Join-Path $HOME '.cache'
    XDG_BIN_HOME    = Join-Path $HOME '.local\bin'
    SCOOP           = Join-Path $HOME '.local\share\scoop'
}
foreach ($k in $base.Keys) {
    Set-ItemProperty -Path 'HKCU:\Environment' -Name $k -Value $base[$k]
    Set-Item "env:$k" $base[$k]
}

# Developer Mode lets winget link its portable apps into one folder on PATH;
# without it, winget adds each app's own folder to PATH instead.
$devMode = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock'
if ((Get-ItemProperty $devMode -ErrorAction SilentlyContinue).AllowDevelopmentWithoutDevLicense -ne 1) {
    $reg = Start-Process reg.exe -Verb RunAs -Wait -PassThru -ArgumentList 'add',
        'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock',
        '/v', 'AllowDevelopmentWithoutDevLicense', '/t', 'REG_DWORD', '/d', '1', '/f'
    if ($reg.ExitCode -ne 0) { throw "Turning on Developer Mode failed (reg.exe exit $($reg.ExitCode))." }
}

if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
    Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force
    Invoke-RestMethod get.scoop.sh | Invoke-Expression
}
$env:PATH = "$env:SCOOP\shims;$env:PATH"

# Tools the winget way when that's where this setup gets them, so a new PC doesn't start
# with scoop copies. Skips a command that's already there.
function Install-WingetTool([string] $Command, [string] $Id, [string[]] $Option = @()) {
    if (Get-Command $Command -ErrorAction SilentlyContinue) { return }
    winget install --id $Id --exact --source winget --silent --disable-interactivity `
        --accept-package-agreements --accept-source-agreements @Option
    if ($LASTEXITCODE -ne 0) { throw "winget could not install $Id (exit $LASTEXITCODE)." }
    if (-not (Get-Command $Command -ErrorAction SilentlyContinue)) {
        throw "winget installed $Id, but '$Command' isn't on PATH yet. Open a new terminal and run this again."
    }
}
# Where they land; this window's PATH was set before they existed.
$env:PATH = "$env:ProgramFiles\Git\cmd;$env:ProgramFiles\GitHub CLI;$env:LOCALAPPDATA\Microsoft\WinGet\Links;$env:PATH"

# git and gh install for the whole machine (a UAC prompt each). Scoop needs git for buckets.
Install-WingetTool git Git.Git '--scope', 'machine'
Install-WingetTool gh GitHub.cli
Install-WingetTool bw Bitwarden.CLI
Install-WingetTool pwsh Microsoft.PowerShell   # MSIX: no admin, on PATH at once

scoop bucket add extras
scoop install chezmoi gsudo gitleaks git-crypt

# DotForge's folder for the Bitwarden CLI, so the sign-in below is still there afterwards.
$env:BITWARDENCLI_APPDATA_DIR = Join-Path $HOME '.local\share\bitwarden'
New-Item -ItemType Directory -Force $env:BITWARDENCLI_APPDATA_DIR | Out-Null

# Through cmd: Windows PowerShell would stop at gh's "not logged in" message.
cmd /c 'gh auth status >nul 2>&1'
if ($LASTEXITCODE -ne 0) { gh auth login --hostname github.com --git-protocol https --web }
gh auth setup-git

if ((bw status | ConvertFrom-Json).status -eq 'unauthenticated') { bw login }

$src = Join-Path $HOME '.local\share\chezmoi'
chezmoi init https://github.com/avodahrwx/dotfiles-windows.git --source $src
git -C $src config core.hooksPath .githooks
git -C $src config filter.flowstate.clean "sed -E -f lib/flow-state.sed"
chezmoi apply -v

# Claude's memory files are git-crypt ciphertext until unlocked. The apply above
# imported the GPG key, so this asks for its passphrase once. Unlock needs a
# clean working tree; if apps have already rewritten files, run it again later.
git -C $src crypt unlock
if ($LASTEXITCODE -ne 0) { Write-Warning "git-crypt unlock failed; run 'git -C $src crypt unlock' later." }

Write-Host ''
Write-Host 'Done. Sign out and back in (env vars, process-compose logon task), then open a new terminal.'
Write-Host 'Re-login where needed: gh (done), Claude Code, Copilot, Docker, OneDrive.'
Write-Host 'Scoop install notes (reg imports, context menus): ~\.local\state\dotfiles\scoop-notes-*.md'
