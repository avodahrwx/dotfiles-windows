#Requires -Version 7
<#
.SYNOPSIS
Installs the Roslynator rule files that the code quality hook passes to `dotnet build`.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$version = '5.1.1'
$hash = 'EF2E556A394DA1DDE36470323407088174EC520DD328B1DE9ACDC115F035A2DC'
$target = [IO.Path]::Combine($env:LOCALAPPDATA, 'code-quality-hook', 'roslynator')
$temp = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "roslynator-$([guid]::NewGuid())")
try {
    $zip = Join-Path $temp 'rules.zip'
    Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/roslynator.analyzers/$version/roslynator.analyzers.$version.nupkg" -OutFile $zip
    if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $hash) { throw 'The download does not match the expected hash.' }
    Expand-Archive $zip (Join-Path $temp 'package')
    $null = New-Item -ItemType Directory -Path $target -Force
    Copy-Item (Join-Path $temp 'package/analyzers/dotnet/roslyn5.0/cs/*.dll') $target -Force
    "Installed Roslynator $version rules in $target"
} finally {
    Remove-Item $temp -Recurse -Force
}
