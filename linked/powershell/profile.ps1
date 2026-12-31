#Requires -Version 7.0

Set-StrictMode -Version 'Latest'

$OutputEncoding = [console]::InputEncoding = [console]::OutputEncoding = New-Object System.Text.UTF8Encoding

# The real profile: $PROFILE is only a stub that dot-sources this file. DotForge sets up the
# command line tools; what is here is personal or not in DotForge yet
# (DotForge's TODO-Tools.md, "Still in the user's profile").

# ── Output verbosity ─────────────────────────────────────────────────────────
# Set $Global:ProfileLogLevel to control startup output:
#   [LogLevel]::Warn  — warnings/errors only (scripting, CI)
#   [LogLevel]::Info  — key status lines (default)
#   [LogLevel]::Debug — full detail: modules, file loads, tool inventory
enum LogLevel {
    Error = 0; Warn = 1; Info = 2; Debug = 3
}
$Global:ProfileLogLevel = [LogLevel]::Info

$isDebuggingProfile = $false
if ($isDebuggingProfile) {
    $ErrorActionPreference = 'Stop'
    $VerbosePreference = 'Continue'

    $Global:ProfileLogLevel = [LogLevel]::Debug
    Write-Host 'Debug mode: verbose output enabled' -ForegroundColor Yellow
}

function global:Write-ProfileMsg {
    param(
        [Parameter(Mandatory)][string]$Message,
        [LogLevel]$Level = [LogLevel]::Info,
        [string]$Color = ''
    )
    $_effectiveLevel = if ($null -eq $Global:ProfileLogLevel) {
        [LogLevel]::Info
    } else {
        $Global:ProfileLogLevel
    }
    if ([int]$Level -gt [int]$_effectiveLevel) {
        return
    }
    switch ($Level) {
        ([LogLevel]::Error) {
            Write-Error $Message; return
        }
        ([LogLevel]::Warn) {
            Write-Warning $Message; return
        }
    }
    $c = if ($Color) {
        $Color
    } else {
        switch ($Level) {
            ([LogLevel]::Info) {
                'Cyan'
            }
            ([LogLevel]::Debug) {
                'DarkGray'
            }
            default {
                'White'
            }
        }
    }
    Write-Host $Message -ForegroundColor $c
}

# ── DotForge config: ~/.config/dotforge/config.psd1 (linked/dotforge) ────────
# Read here and passed with -Config until the installed DotForge reads the file
# itself (the release after 0.7.1); then this block goes and the call below becomes plain Start-DFSession.
$DFConfigFile = Join-Path ($Env:XDG_CONFIG_HOME ?? (Join-Path $HOME '.config')) 'dotforge' 'config.psd1'
try {
    $DFConfig = Import-PowerShellDataFile -LiteralPath $DFConfigFile -ErrorAction Stop
} catch {
    Write-Warning "DotForge config not loaded ($DFConfigFile): $($_.Exception.Message)"
    $DFConfig = @{}
}

# ── DotForge ─────────────────────────────────────────────────────────────────
# First: the rest reads the XDG variables that Start-DFSession exports.
Import-Module DotForge -ErrorAction Continue
Start-DFSession -Config $DFConfig

# ── Environment ──────────────────────────────────────────────────────────────
$Env:EDITOR = 'zed --wait'
$Env:VISUAL = 'zed --wait'
$Env:GIT_EDITOR = 'micro'

# DotForge makes moor the pager; this only adds "no line numbers".
$Env:MOOR = '-style catppuccin-mocha -no-linenumbers'
# For gh. glow gets its style from DotForge.
$Env:GLAMOUR_STYLE = Join-Path $Env:XDG_CONFIG_HOME 'glamour' 'themes' 'catppuccin-mocha.json'

$Env:PYTHONUTF8 = 1
$Env:BUN_INSTALL = Join-Path $Env:XDG_DATA_HOME 'bun'
$Env:KOMOREBI_CONFIG_HOME = Join-Path $Env:XDG_CONFIG_HOME 'komorebi'
# Until the DotForge release with gnupg; then it sets this.
$Env:GNUPGHOME = Join-Path $Env:XDG_CONFIG_HOME 'gnupg'

# Terminals that don't name themselves
if (-not $Env:TERM_PROGRAM) {
    if ($Env:ALACRITTY_LOG) {
        $Env:TERM_PROGRAM = 'Alacritty'
    } elseif ($Env:LC_EXTRATERM_COOKIE) {
        $Env:TERM_PROGRAM = 'ExtraTerm'
    } elseif ($Env:WT_SESSION) {
        $Env:TERM_PROGRAM = 'wt'
    }
}

# ── yazi ─────────────────────────────────────────────────────────────────────
$Env:YAZI_CONFIG_HOME = Join-Path $Env:XDG_CONFIG_HOME 'yazi'
# yazi needs file.exe, which Git for Windows brings along.
if (-not $Env:YAZI_FILE_ONE -and -not (Get-Command file -ErrorAction Ignore)) {
    $gitFile = @(
        Join-Path $Env:ProgramFiles 'Git' 'usr' 'bin' 'file.exe'
        if ($Env:SCOOP) {
            Join-Path $Env:SCOOP 'apps' 'git' 'current' 'usr' 'bin' 'file.exe'
        }
    ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if ($gitFile) {
        $Env:YAZI_FILE_ONE = $gitFile
    } else {
        Write-Warning 'file.exe not found on PATH or in Git. yazi may not work correctly.'
    }
}

# yazi, then go to the folder it was in when it closed
function y {
    $tmp = (New-TemporaryFile).FullName
    yazi.exe @args --cwd-file="$tmp"
    $cwd = Get-Content -Path $tmp -Encoding UTF8
    if ($cwd -and $cwd -ne $PWD.Path -and (Test-Path -LiteralPath $cwd -PathType Container)) {
        Set-Location -LiteralPath (Resolve-Path -LiteralPath $cwd).Path
    }
    Remove-Item -Path $tmp
}

# ── Aliases ──────────────────────────────────────────────────────────────────
Remove-Alias -Name r -Force -Scope Global -ErrorAction SilentlyContinue

Set-Alias -Name ssh-copy-id -Value Copy-SSHID -Scope Global
Set-Alias -Name cc -Value claude
Set-Alias -Name oc -Value opencode

# ── Functions ────────────────────────────────────────────────────────────────
function global:Test-AdminRole {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function global:Get-PubIP {
    [CmdletBinding()]
    param()
    try {
        (Invoke-WebRequest 'https://ifconfig.me/ip' -UseBasicParsing).Content.Trim()
    } catch {
        Write-Warning "Could not reach ifconfig.me: $($_.Exception.Message)"
    }
}

function global:Copy-SSHID {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Destination)
    try {
        Get-Content "$Env:USERPROFILE\.ssh\id_rsa.pub" |
            ssh $Destination 'mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys'
    } catch {
        Write-Warning "Error copying key to $Destination`: $($_.Exception.Message)"
    }
}

function global:Measure-Profile {
    $t = Measure-Command { . $PROFILE }
    Write-ProfileMsg "Profile load: $([math]::Round($t.TotalMilliseconds))ms" -Color Cyan
}

# ── Suggestions for commands that aren't installed ───────────────────────────
#f45873b3-b655-43a6-b217-97c00aa0db58 PowerToys CommandNotFound module
try {
    Import-Module -Name Microsoft.WinGet.CommandNotFound -ErrorAction Stop
} catch {
    Write-ProfileMsg '  · Microsoft.WinGet.CommandNotFound not available' -Level Debug
}
#f45873b3-b655-43a6-b217-97c00aa0db58

# ── Prompt extras (starship p9cat) ───────────────────────────────────────────
# After Start-DFSession: they need starship's init and zoxide's prompt wrapper.
# Transient: collapses each submitted prompt to "time dir ❯".
$p9catTransient = Join-Path $HOME '.config' 'starship' 'p9cat.transient.ps1'
if (Test-Path $p9catTransient) {
    . $p9catTransient
}

# VS Code's terminal stops here.
if ($Env:TERM_PROGRAM -eq 'vscode') {
    return
}

# Responsive: full, compact, bare or tall by window width.
$p9catResponsive = Join-Path $HOME '.config' 'starship' 'p9cat.responsive.ps1'
if (Test-Path $p9catResponsive) {
    . $p9catResponsive
}

if (Test-AdminRole) {
    Write-ProfileMsg '⚡ Administrator' -Color Cyan
}
$_sshAgent = Get-Service ssh-agent -ErrorAction Ignore
if (-not $_sshAgent -or $_sshAgent.Status -ne 'Running') {
    Write-ProfileMsg '  · ssh-agent not running — run: Start-Service ssh-agent (requires admin)' -Level Debug
}

# ── Weekly module update (Fridays, once a day) ───────────────────────────────
if ((Get-Date).DayOfWeek -eq 'Friday') {
    $_sentinel = Join-Path ($Env:XDG_STATE_HOME ?? "$HOME/.local/state") 'ps_friday_maintenance'
    $_today = Get-Date -Format 'yyyy-MM-dd'
    $_lastRun = if (Test-Path $_sentinel) {
        "$(Get-Content $_sentinel -Raw)".Trim()
    } else {
        ''
    }
    if ($_lastRun -ne $_today) {
        Write-ProfileMsg '⚙  Running weekly module update…'
        Update-DFModule -All -Prune -UpdateHelp |
            Where-Object Result -in 'Updated', 'Failed' |
            Format-Table Module, Result, Version, Detail -AutoSize | Out-Host
        Set-Content $_sentinel $_today -NoNewline
    }
}

# ── Transcript ───────────────────────────────────────────────────────────────
if ($Host.Name -eq 'ConsoleHost') {
    $myDocuments = [Environment]::GetFolderPath('MyDocuments')
    $TranscriptRoot = Join-Path $myDocuments 'PowerShell.Transcripts'
    $RetentionDays = 7

    if (-not (Test-Path $TranscriptRoot)) {
        New-Item -Path $TranscriptRoot -ItemType Directory -Force | Out-Null
    }

    $todayFolder = Join-Path $TranscriptRoot (Get-Date -Format 'yyyy-MM-dd')
    if (-not (Test-Path $todayFolder)) {
        New-Item -Path $todayFolder -ItemType Directory -Force | Out-Null
    }

    $tsName = "Transcript_$($env:USERNAME)_$($env:COMPUTERNAME)_PS$($PSVersionTable.PSVersion)_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"
    $tsPath = Join-Path $todayFolder $tsName

    try {
        Start-Transcript -LiteralPath $tsPath -Append -IncludeInvocationHeader -ErrorAction Stop | Out-Null
        Write-ProfileMsg "  → Transcript: $tsPath" -Level Debug
    } catch {
        Write-Warning "Failed to start transcript: $($_.Exception.Message)"
    }

    # Prune transcripts older than $RetentionDays
    try {
        $cutoff = (Get-Date).AddDays(-$RetentionDays)
        Get-ChildItem -Path $TranscriptRoot -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $cutoff } |
            Remove-Item -Force -ErrorAction SilentlyContinue
        Get-ChildItem -Path $TranscriptRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { -not (Get-ChildItem -Path $_.FullName -Recurse -File -ErrorAction SilentlyContinue) } |
            Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
    } catch {
        Write-Warning "Failed to prune old transcripts: $($_.Exception.Message)"
    }
}
