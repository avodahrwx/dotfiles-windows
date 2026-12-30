#Requires -Version 7
<#
Creates the Bitwarden items chezmoi templates read. Run while `bw` is logged in:
    $env:BW_SESSION = bw unlock --raw
    ./scripts/seed-bitwarden.ps1
Secret values go straight from local files into bw; nothing is printed.
#>
$ErrorActionPreference = 'Stop'
if (-not $env:BW_SESSION) { throw 'Set $env:BW_SESSION = (bw unlock --raw) first.' }
bw sync | Out-Null

function Get-FolderId([string] $name) {
    $f = bw list folders --search $name | ConvertFrom-Json | Where-Object name -eq $name
    if ($f) { return $f.id }
    ((@{ name = $name } | ConvertTo-Json -Compress) | bw encode | bw create folder | ConvertFrom-Json).id
}
function Get-Item-ByName([string] $name) {
    bw list items --search $name | ConvertFrom-Json | Where-Object name -eq $name | Select-Object -First 1
}
function New-SecureNote([string] $name, [string] $folderId, $fields = @()) {
    # Built by hand: `bw get template item` has no folderId in newer CLI versions.
    $item = [ordered]@{
        organizationId = $null
        collectionIds  = $null
        folderId       = $folderId
        type           = 2
        name           = $name
        notes          = 'Managed for chezmoi (dotfiles-windows).'
        favorite       = $false
        fields         = @($fields)
        secureNote     = @{ type = 0 }
        reprompt       = 0
    }
    ($item | ConvertTo-Json -Depth 5 -Compress) | bw encode | bw create item | ConvertFrom-Json
}
function Set-Attachment($item, [string] $file) {
    $leaf = Split-Path -Leaf $file
    $old = $item.attachments | Where-Object fileName -eq $leaf
    foreach ($a in $old) { bw delete attachment $a.id --itemid $item.id | Out-Null }
    bw create attachment --file $file --itemid $item.id | Out-Null
    Write-Host "  attached $leaf"
}

function Export-SigningKey([string] $gpgExe, [string] $fingerprint, [string] $file) {
    # gpg writes the file itself: piping through Set-Content -NoNewline joins the armor lines, and gpg can't read that.
    & $gpgExe --armor --output $file --export-secret-keys $fingerprint
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $file)) { throw 'gpg export failed; check the passphrase prompt.' }
    $records = @(& $gpgExe --with-colons --show-keys $file)
    if ($LASTEXITCODE -ne 0) { throw 'gpg cannot read the exported key; nothing was uploaded for it.' }
    if (-not ($records -match '^sec:') -or -not ($records -match "^fpr:.*:${fingerprint}:")) {
        throw "The export does not hold the secret key $fingerprint; nothing was uploaded for it."
    }
}

$folder = Get-FolderId 'dotfiles'

# ssh-keys
$ssh = Get-Item-ByName 'ssh-keys'
if (-not $ssh) { $ssh = New-SecureNote 'ssh-keys' $folder }
Write-Host 'ssh-keys'
foreach ($k in 'id_ed25519', 'id_a24', 'private_key', 'routeros_rsa') { Set-Attachment $ssh (Join-Path $HOME ".ssh\$k") }

# gpg-signing-key
$gpgExe = git config --get gpg.program; if (-not $gpgExe) { $gpgExe = 'gpg' }
$tmp = New-Item -ItemType Directory (Join-Path $env:TEMP "bwseed-$(New-Guid)")
try {
    Export-SigningKey $gpgExe '590E436016A49D7D09E561198FDC1EB03BECE139' "$tmp\signing-key.asc"
    & $gpgExe --export-ownertrust | Set-Content "$tmp\ownertrust.txt"
    $gpg = Get-Item-ByName 'gpg-signing-key'
    if (-not $gpg) { $gpg = New-SecureNote 'gpg-signing-key' $folder }
    Write-Host 'gpg-signing-key'
    Set-Attachment $gpg "$tmp\signing-key.asc"
    Set-Attachment $gpg "$tmp\ownertrust.txt"
}
finally { Remove-Item -Recurse -Force $tmp }

# flow-github
$flowFile = Join-Path $HOME '.config\FlowLauncher\Settings\Plugins\Github Quick Launcher\Settings.json'
if (-not (Get-Item-ByName 'flow-github')) {
    $f = New-SecureNote 'flow-github' $folder
    Set-Attachment $f $flowFile
    Write-Host 'flow-github'
}
bw sync | Out-Null
Write-Host 'done'
