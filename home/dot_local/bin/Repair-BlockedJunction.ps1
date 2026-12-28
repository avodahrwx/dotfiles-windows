<#
.SYNOPSIS
Recreates links that Windows refuses to follow in an SSH session.

.DESCRIPTION
Over SSH, Windows blocks junctions and symbolic links that were created without admin rights ("The
path cannot be traversed because it contains an untrusted mount point", error 448). This finds the
blocked links directly inside the given folders and recreates each one, with the same target, from
this elevated session so that Windows trusts it.

It only lists them unless you pass -Apply. Targets and their contents are never touched.

Run it in the SSH session: in a normal desktop terminal nothing is blocked, so it finds nothing.
Check the targets in the list before you use -Apply, because Windows will trust them afterwards.
Run it again after scoop, winget, uv, fnm or rustup updates something from a normal terminal.

.PARAMETER Path
Folders to look in (not their subfolders). Wildcards work; folders that don't exist are skipped.
The default is every place on this PC where a config folder or package manager keeps links.

.PARAMETER Apply
Recreate the blocked links instead of only listing them.

.EXAMPLE
powershell -NoProfile -File "%USERPROFILE%\.local\bin\Repair-BlockedJunction.ps1"

Lists the blocked links.

.EXAMPLE
powershell -NoProfile -File "%USERPROFILE%\.local\bin\Repair-BlockedJunction.ps1" -Apply

Recreates them.
#>
[CmdletBinding()]
param(
    [string[]] $Path = @(
        "$HOME\.config"
        "$HOME\.local\bin"
        "$HOME\.local\share"
        "$HOME\.local\share\uv\python"
        "$HOME\.local\share\fnm\aliases"
        "$HOME\.local\share\cargo\bin"
        "$HOME\.local\share\scoop\apps\*"
        "$HOME\.local\share\scoop\apps\*\*"
        "$HOME\AppData\Local\Microsoft\WinGet\Links"
    ),
    [switch] $Apply
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -Namespace RepairLink -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
[return: MarshalAs(UnmanagedType.U1)]
public static extern bool CreateSymbolicLinkW(string link, string target, uint flags);
'@

# '' when the file or folder opens, 'blocked' for the trust block, otherwise the error text.
function Get-PathProblem([string] $Item, [bool] $IsFolder) {
    try {
        if ($IsFolder) {
            $entries = [IO.Directory]::EnumerateFileSystemEntries($Item).GetEnumerator()
            try { [void] $entries.MoveNext() } finally { $entries.Dispose() }
        }
        else {
            $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
            [IO.File]::Open($Item, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share).Dispose()
        }
        return ''
    }
    catch {
        $inner = $_.Exception.GetBaseException()
        if (($inner.HResult -band 0xFFFF) -eq 448) { return 'blocked' }
        return $inner.Message.Trim()
    }
}

# Removes the link only. A non-recursive delete can't remove a real folder that has contents.
function Remove-Link([string] $Link, [bool] $IsFolder) {
    $attributes = [IO.File]::GetAttributes($Link)
    if (-not ($attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Not a link: $Link" }
    if ($attributes -band [IO.FileAttributes]::ReadOnly) {
        [IO.File]::SetAttributes($Link, [IO.FileAttributes]::Normal)
    }
    if ($IsFolder) { [IO.Directory]::Delete($Link, $false) } else { [IO.File]::Delete($Link) }
}

function Move-Link([string] $From, [string] $To, [bool] $IsFolder) {
    if ($IsFolder) { [IO.Directory]::Move($From, $To) } else { [IO.File]::Move($From, $To) }
}

function New-Link([string] $Link, [string] $Target, [string] $Kind, [bool] $IsFolder) {
    if ($Kind -eq 'Junction') {
        [void] (New-Item -ItemType Junction -Path $Link -Target $Target)
        return
    }
    # 1 = folder link; 2 = allowed without admin rights in Developer Mode.
    $flags = 2 + [int] $IsFolder
    if (-not [RepairLink.Native]::CreateSymbolicLinkW($Link, $Target, $flags)) {
        throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
}

function Repair-Link([string] $Link, [string] $Target, [string] $Kind, [bool] $IsFolder) {
    $new = "$Link.new-$PID"
    $old = "$Link.old-$PID"
    $readOnly = [IO.File]::GetAttributes($Link) -band [IO.FileAttributes]::ReadOnly

    New-Link $new $Target $Kind $IsFolder
    $problem = Get-PathProblem $new $IsFolder
    if ($problem) {
        Remove-Link $new $IsFolder
        throw "the new link doesn't open either ($problem); the old one is unchanged"
    }

    try { Move-Link $Link $old $IsFolder }
    catch { Remove-Link $new $IsFolder; throw }
    try { Move-Link $new $Link $IsFolder }
    catch { Move-Link $old $Link $IsFolder; Remove-Link $new $IsFolder; throw }

    Remove-Link $old $IsFolder
    if ($readOnly) {
        [IO.File]::SetAttributes($Link, [IO.File]::GetAttributes($Link) -bor [IO.FileAttributes]::ReadOnly)
    }
}

# Every blocked link in the folders, with TargetProblem = what is wrong with its target ('' = fine).
function Get-BlockedLink([string[]] $Folder) {
    foreach ($pattern in $Folder) {
        $wild = [Management.Automation.WildcardPattern]::ContainsWildcardCharacters($pattern)
        foreach ($parent in @(Get-Item -Path $pattern -Force -ErrorAction Ignore | Where-Object { $_.PSIsContainer })) {
            # A wildcard also matches links such as scoop's 'current'; the real folder is listed anyway.
            if ($wild -and $parent.LinkType) { continue }
            if (Get-PathProblem $parent.FullName $true) { Write-Warning "Can't look in $($parent.FullName)"; continue }
            foreach ($item in @(Get-ChildItem -LiteralPath $parent.FullName -Force -Attributes ReparsePoint)) {
                if ($item.LinkType -notin 'Junction', 'SymbolicLink') { continue }
                $isFolder = [bool] $item.PSIsContainer
                if ((Get-PathProblem $item.FullName $isFolder) -ne 'blocked') { continue }
                $target = [string] @($item.Target)[0]
                $fullTarget = [IO.Path]::Combine($parent.FullName, $target)
                [pscustomobject]@{
                    Path = $item.FullName; Target = $target; Kind = $item.LinkType; IsFolder = $isFolder
                    TargetProblem = if ($target) { Get-PathProblem $fullTarget $isFolder } else { 'unknown target' }
                }
            }
        }
    }
}

$identity = [Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
$elevated = $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($Apply -and -not $elevated) {
    Write-Error 'This session has no admin rights, so new links would be blocked too. Run it over SSH.' -ErrorAction Continue
    exit 1
}

$blocked = @(Get-BlockedLink $Path)
if (-not $blocked) { Write-Output 'No blocked links found in this session.'; exit 0 }

if (-not $Apply) {
    foreach ($link in $blocked) {
        Write-Output "$($link.Path)`n  -> $($link.Target)"
        if ($link.TargetProblem -eq 'blocked') { Write-Output '  (goes through another blocked link, so that one is repaired first)' }
        elseif ($link.TargetProblem) { Write-Warning "  Can't be repaired: $($link.TargetProblem)" }
    }
    Write-Output "`n$($blocked.Count) blocked. Nothing was changed; add -Apply to recreate them."
    exit 0
}

# A link can go through another blocked one, so repeat until a pass repairs nothing.
$repaired = 0
$errors = @{}
do {
    $before = $repaired
    foreach ($link in @($blocked | Where-Object { -not $_.TargetProblem })) {
        try {
            Repair-Link $link.Path $link.Target $link.Kind $link.IsFolder
            $repaired++
            Write-Output "repaired $($link.Path)"
        }
        catch { $errors[$link.Path] = $_.Exception.GetBaseException().Message.Trim() }
    }
    $blocked = @(Get-BlockedLink $Path)
} while ($blocked -and $repaired -gt $before)

Write-Output "`n$repaired repaired, $($blocked.Count) still blocked."
foreach ($link in $blocked) {
    $reason = if ($link.TargetProblem) { "target: $($link.TargetProblem)" } else { $errors[$link.Path] }
    Write-Warning "$($link.Path): $reason"
}
if ($blocked) { exit 1 }
