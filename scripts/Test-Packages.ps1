#Requires -Version 7
<#
.SYNOPSIS
Compares packages.yaml and DotForge's requests with what is installed. Changes nothing.

.DESCRIPTION
Reports:
  Missing    listed, or requested in DotForge, but not installed: the next chezmoi apply
             installs it (native apps: you do)
  Unlisted   installed, but not listed, not DotForge's and not under ignore
  Source     installed from somewhere other than the list says
  Duplicate  a command that two package managers provide; the first one runs
and counts the apps that are both listed and requested in DotForge.

It sees what winget, scoop, uv, bun, npm, cargo and PSResourceGet know about. Apps with their
own installer are only checked if they're listed under native.

Exit code: 0 no drift, 1 drift, 2 something couldn't be read.

.PARAMETER ShowShared
List the apps that are both in packages.yaml and requested in DotForge.
#>
[CmdletBinding()]
param([switch] $ShowShared)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
Import-Module (Join-Path $repo 'lib/Dotfiles.psm1') -Force
# Not a module requirement at the top: with one, pwsh -File always exits 0.
Import-Module powershell-yaml

$data = Join-Path $HOME '.local\share'
$uvTools = Join-Path $data 'uv\tools'
$bunRoot = Join-Path $data 'bun'
$cargoBin = Join-Path $data 'cargo\bin'
$scoopShims = Join-Path $data 'scoop\shims'
$fnmDefault = Join-Path $data 'fnm\aliases\default'

function New-Entry([string] $Manager, [string] $Id, [string] $Source = '') {
    [pscustomobject]@{ Manager = $Manager; Id = $Id; Source = $Source }
}

# --- what the list says
$p = (Get-Content -Raw (Join-Path $repo 'home/.chezmoidata/packages.yaml') | ConvertFrom-Yaml).packages
$listed = @(
    foreach ($a in $p.scoop.apps) { $bucket, $name = if ($a -match '/') { $a -split '/', 2 } else { '', $a }; New-Entry scoop $name $bucket }
    foreach ($a in @($p.winget.user) + @($p.winget.elevated)) { New-Entry winget $a }
    foreach ($a in $p.winget.msstore) { New-Entry msstore $a }
    foreach ($a in $p.pwsh) { New-Entry psgallery $a }
    foreach ($a in $p.cargo) { New-Entry cargo $a.crate ($a.ContainsKey('git') ? $a.git : 'crates.io') }
    foreach ($a in $p.node.npm) { New-Entry npm $a }
    foreach ($a in $p.bun) { New-Entry bun $a.name 'npm' }
    foreach ($a in $p.uvtools) { New-Entry uv $a 'pypi' }
    foreach ($a in $p.uvgit) { New-Entry uv $a.name $a.git }
    foreach ($a in $p.native) { New-Entry native $a.name }
)

# --- what this PC has. Each reader is independent, so they run side by side.
$readers = [ordered]@{
    winget    = {
        $file = Join-Path $env:TEMP "winget-installed-$PID-$(New-Guid).json"
        winget export -o $file --accept-source-agreements --disable-interactivity | Out-Null
        try { (Get-Content $file -Raw | ConvertFrom-Json).Sources | ForEach-Object { $m = $_.SourceDetails.Name; $_.Packages | ForEach-Object { @{ M = $m; I = $_.PackageIdentifier; S = '' } } } }
        finally { Remove-Item $file -ErrorAction SilentlyContinue }
    }
    scoop     = { (scoop export 6>$null | ConvertFrom-Json).apps | ForEach-Object { @{ M = 'scoop'; I = $_.Name; S = $_.Source } } }
    psgallery = { Get-InstalledPSResource | ForEach-Object { @{ M = 'psgallery'; I = $_.Name; S = $_.Repository } } }
    cargo     = {
        & (Join-Path $using:cargoBin 'cargo.exe') install --list | ForEach-Object {
            if ($_ -match '^(\S+) v\S+?(?: \(([^)#?]+)[^)]*\))?:$') { @{ M = 'cargo'; I = $Matches[1]; S = $Matches.ContainsKey(2) ? $Matches[2] : 'crates.io' } }
        }
    }
    npm       = {
        $modules = Join-Path $using:fnmDefault 'node_modules'
        Get-ChildItem -LiteralPath $modules -Directory | ForEach-Object {
            if ($_.Name -like '@*') { $scope = $_.Name; Get-ChildItem -LiteralPath $_.FullName -Directory | ForEach-Object { @{ M = 'npm'; I = "$scope/$($_.Name)"; S = '' } } }
            elseif ($_.Name -notlike '.*') { @{ M = 'npm'; I = $_.Name; S = '' } }
        }
    }
    bun       = {
        $deps = (Get-Content -Raw (Join-Path $using:bunRoot 'install\global\package.json') | ConvertFrom-Json -AsHashtable).dependencies
        $deps.GetEnumerator() | ForEach-Object { @{ M = 'bun'; I = $_.Key; S = $_.Value -match '[:/]' ? $_.Value : 'npm' } }
    }
    uv        = {
        Import-Module (Join-Path $using:repo 'lib/Dotfiles.psm1')
        Get-ChildItem -LiteralPath $using:uvTools -Directory | ForEach-Object {
            $receipt = Join-Path $_.FullName 'uv-receipt.toml'
            if (Test-Path -LiteralPath $receipt) { @{ M = 'uv'; I = $_.Name; S = Get-UvToolSource (Get-Content -Raw $receipt) } }
        }
    }
    # A process of its own: a session changes environment variables.
    dotforge  = {
        $json = pwsh -NoProfile -Command {
            Import-Module DotForge
            Start-DFSession *> $null
            $status = @(Get-DFToolStatus | Where-Object State -ne 'Excluded')
            $wanted = @($status | ForEach-Object Name)
            $absent = @($status | Where-Object State -notin 'Active' | ForEach-Object { [pscustomobject]@{ M = 'dotforge'; I = $_.Name; S = "$($_.State)" } })
            $out = foreach ($t in Get-DFTool | Where-Object name -in $wanted) {
                foreach ($k in $t.packages.PSObject.Properties) { $id = $k.Value -is [string] ? $k.Value : $k.Value.id; [pscustomobject]@{ M = $k.Name; I = $id; S = '' } }
            }
            ConvertTo-Json (@($out) + $absent) -Compress
        } -OutputFormat Text 6>$null
        if (-not $json) { throw 'DotForge reported no tools' }
        $managers = @{ pypi = 'uv'; crates = 'cargo' }
        $json | ConvertFrom-Json | ForEach-Object { @{ M = $managers[$_.M] ?? $_.M; I = $_.M -eq 'scoop' ? ($_.I -split '/')[-1] : $_.I; S = $_.S } }
    }
}
$jobs = [ordered]@{}
foreach ($name in $readers.Keys) { $jobs[$name] = Start-ThreadJob -ThrottleLimit 8 -Name $name -ScriptBlock $readers[$name] }
$unread = @()
$read = @{}
foreach ($name in $jobs.Keys) {
    $read[$name] = @()
    try { $read[$name] = @(Receive-Job $jobs[$name] -Wait -ErrorAction Stop | ForEach-Object { New-Entry $_.M $_.I $_.S }) }
    catch { $unread += $name; Write-Warning "couldn't read ${name}: $($_.Exception.Message)" }
    if (-not $read[$name] -and $name -notin $unread) { $unread += $name; Write-Warning "$name reported nothing" }
}
$jobs.Values | Remove-Job -Force
$owned = @($read.dotforge | Where-Object Manager -ne 'dotforge')
$absentTools = @($read.dotforge | Where-Object Manager -eq 'dotforge')
$installed = @($readers.Keys | Where-Object { $_ -ne 'dotforge' } | ForEach-Object { $read[$_] }) + @(
    foreach ($a in $p.native) {
        $check = [Environment]::ExpandEnvironmentVariables($a.check) -replace '^~', $HOME
        $there = if ($check -match '[\\/]') { Test-Path -LiteralPath $check } else { [bool] (Get-Command $check -ErrorAction SilentlyContinue) }
        if ($there) { New-Entry native $a.name }
    }
)
# A manager that couldn't be read would make everything it lists look missing.
$skip = $unread | ForEach-Object { $_ -eq 'winget' ? @('winget', 'msstore') : $_ }
$drift = @(Compare-Package -Listed @($listed | Where-Object Manager -notin $skip) -Installed $installed -Owned $owned -Ignore $p.ignore) + @(
    foreach ($t in $absentTools) { [pscustomobject]@{ Kind = 'Missing'; Manager = 'dotforge'; Id = $t.Id; Detail = $t.Source.ToLowerInvariant() } }
)

# --- the same command from two managers, in the saved PATH's order
$ownerOf = @{
    $scoopShims = 'scoop'; $cargoBin = 'cargo'; (Join-Path $bunRoot 'bin') = 'bun'; $fnmDefault = 'npm'
    (Join-Path $HOME '.local\bin') = 'uv or ~/.local/bin'; (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links') = 'winget'
}
$folders = [ordered]@{}
$saved = 'Machine', 'User' | ForEach-Object { [Environment]::GetEnvironmentVariable('Path', $_) -split ';' }
foreach ($dir in @($saved) + $fnmDefault) {
    $dir = [Environment]::ExpandEnvironmentVariables($dir).TrimEnd('\')
    if ($dir -and $ownerOf.ContainsKey($dir) -and -not $folders.Contains($dir)) { $folders[$dir] = $ownerOf[$dir] }
}
$duplicates = @(Find-DuplicateCommand -Folder $folders)

# --- report
$titles = [ordered]@{ Missing = 'Listed or requested, but not installed'; Unlisted = 'Installed but not listed'; Source = 'Installed from another source' }
foreach ($kind in $titles.Keys) {
    $rows = @($drift | Where-Object Kind -eq $kind)
    if (-not $rows) { continue }
    Write-Host "`n$($titles[$kind]) ($($rows.Count))" -ForegroundColor Yellow
    $rows | Sort-Object Manager, Id | ForEach-Object { Write-Host ('  {0,-10} {1}{2}' -f $_.Manager, $_.Id, $($_.Detail ? "  ($($_.Detail))" : '')) }
}
if ($duplicates) {
    Write-Host "`nSame command from two places; the first one runs ($($duplicates.Count))" -ForegroundColor Yellow
    $duplicates | Sort-Object Command | ForEach-Object { Write-Host "  $($_.Command): $($_.Owners -join ', then ')" }
}
$ownedKeys = @($owned | ForEach-Object { "$($_.Manager)|$($_.Id)" })
$shared = @($listed | Where-Object { "$($_.Manager)|$($_.Id)" -in $ownedKeys })
if ($shared) {
    Write-Host "`n$($shared.Count) listed apps are also requested in DotForge$($ShowShared ? ':' : ' (-ShowShared lists them)')"
    if ($ShowShared) { $shared | Sort-Object Manager, Id | ForEach-Object { Write-Host ('  {0,-10} {1}' -f $_.Manager, $_.Id) } }
}
if ($unread) { Write-Host "`nIncomplete: couldn't read $($unread -join ', ')" -ForegroundColor Red; exit 2 }
if ($drift -or $duplicates) { exit 1 }
Write-Host "`nNo drift: $($listed.Count) listed apps, all in place." -ForegroundColor Green
