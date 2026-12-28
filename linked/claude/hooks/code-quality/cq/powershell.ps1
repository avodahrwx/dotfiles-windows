#Requires -Version 7
<#
.SYNOPSIS
Formats a script from standard input, or lints a file and prints JSON.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Format', 'Lint')][string] $Mode,
    [string] $Path,
    [string] $Settings
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Import-Module PSScriptAnalyzer

$options = @{}
if ($Settings) { $options.Settings = $Settings }

if ($Mode -eq 'Format') {
    $text = [Console]::In.ReadToEnd()
    if ($text.Trim()) { $text = Invoke-Formatter -ScriptDefinition $text @options }
    [Console]::Out.Write($text)
    return
}

$literal = [Management.Automation.WildcardPattern]::Escape($Path)
$found = @(Invoke-ScriptAnalyzer -Path $literal @options | ForEach-Object {
        @{ line = $_.Line; rule = $_.RuleName; message = $_.Message; fatal = "$($_.Severity)" -eq 'ParseError' }
    })
[Console]::Out.Write((ConvertTo-Json -InputObject $found -Compress))
