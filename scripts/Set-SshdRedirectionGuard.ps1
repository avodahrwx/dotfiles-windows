#Requires -Version 7
<#
.SYNOPSIS
Turns Redirection Guard off (or back on) for sshd.exe and restarts sshd.

.DESCRIPTION
Windows runs sshd with Redirection Guard, and SSH sessions inherit it, so they can't follow
junctions and symlinks made without admin rights (error 448, "untrusted mount point"). Package
managers make such links on every update.

Set-ProcessMitigation has no name for this setting, so the script changes it in sshd.exe's
MitigationOptions value and leaves every other mitigation alone. ssh-agent.exe keeps the guard.
A Windows or OpenSSH update may turn it back on; run the script again then.

With the guard off, a program without admin rights could plant a link that sshd or an admin
SSH session follows.

Needs admin rights. Open SSH sessions keep the old setting: reconnect to get the new one.

.PARAMETER On
Turn the guard back on (the Windows default for sshd).

.EXAMPLE
sudo pwsh -NoProfile -File Set-SshdRedirectionGuard.ps1

.EXAMPLE
pwsh -NoProfile -File Set-SshdRedirectionGuard.ps1 -WhatIf

Shows the change without making it. Doesn't need admin rights.
#>
[CmdletBinding(SupportsShouldProcess)]
param([switch] $On)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\sshd.exe'
$name = 'MitigationOptions'
# Redirection trust is a two-bit field in byte 18: 0x00 default (off), 0x10 enforce, 0x30 audit.
$index = 18
$field = 0x30
$enforce = 0x10

$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $WhatIfPreference) { throw 'Run this as administrator.' }

function Format-Bytes([byte[]] $Bytes) { ($Bytes | ForEach-Object { $_.ToString('X2') }) -join ' ' }

$old = [byte[]] (Get-ItemPropertyValue -LiteralPath $key -Name $name)
if ($old.Count -le $index) { throw "Unexpected $name value, not changing it: $(Format-Bytes $old)" }

$new = [byte[]] $old.Clone()
$new[$index] = [byte] (($old[$index] -band (0xFF -bxor $field)) -bor ($On ? $enforce : 0))

Write-Host "before: $(Format-Bytes $old)"
Write-Host "after:  $(Format-Bytes $new)"
if ($new[$index] -eq $old[$index]) { Write-Host 'Already set; nothing to change.'; return }

if ($PSCmdlet.ShouldProcess($key, "Set $name")) {
    Set-ItemProperty -LiteralPath $key -Name $name -Value $new -Type Binary
}
if ($PSCmdlet.ShouldProcess('sshd', 'Restart service')) {
    Restart-Service sshd
    Write-Host "sshd: $((Get-Service sshd).Status). Redirection Guard is $($On ? 'on' : 'off') for new SSH sessions."
}
