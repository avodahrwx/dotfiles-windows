#Requires -Version 7
# Helpers used by chezmoi run_ scripts and cutover. Kept here so they can be
# tested with Pester; run_ scripts import this file from the source working tree.

function Get-Missing {
    [OutputType([string])]
    param([string[]] $Wanted = @(), [string[]] $Installed = @())
    $have = [Collections.Generic.HashSet[string]]::new([string[]] @($Installed | Where-Object { $_ }), [StringComparer]::OrdinalIgnoreCase)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    @($Wanted | Where-Object { $_ -and -not $have.Contains($_) -and $seen.Add($_) })
}

function Get-BackupPath {
    param([Parameter(Mandatory)][string] $Path, [datetime] $Now = (Get-Date))
    $base = '{0}.pre-chezmoi-{1:yyyyMMdd}' -f $Path, $Now
    $candidate = $base
    $n = 1
    while (Test-Path -LiteralPath $candidate) { $candidate = "$base-$n"; $n++ }
    $candidate
}

# Over SSH, Windows won't follow a junction or symlink made without admin rights (error
# 448, "untrusted mount point"). Enable-LinkTrustCheck turns the same block on for this
# process, so Test-LinkBlocked can see it from the desktop. It can't be turned off again:
# call it only in a process of its own.
function Enable-LinkTrustCheck {
    if (-not ('Dotfiles.Mitigation' -as [type])) {
        Add-Type -Namespace Dotfiles -Name Mitigation -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)]
[return: MarshalAs(UnmanagedType.Bool)]
public static extern bool SetProcessMitigationPolicy(int policy, ref uint flags, UIntPtr length);
'@
    }
    $enforce = [uint32] 1
    $redirectionTrust = 16
    if (-not [Dotfiles.Mitigation]::SetProcessMitigationPolicy($redirectionTrust, [ref] $enforce, [UIntPtr]::new(4))) {
        throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
}

function Test-LinkBlocked {
    # True when this process may not follow the link. Always false in a desktop process
    # that hasn't called Enable-LinkTrustCheck.
    [OutputType([bool])]
    param([Parameter(Mandatory)][string] $Path)
    try {
        $entries = [IO.Directory]::EnumerateFileSystemEntries($Path).GetEnumerator()
        try { [void] $entries.MoveNext() } finally { $entries.Dispose() }
        $false
    }
    catch { ($_.Exception.GetBaseException().HResult -band 0xFFFF) -eq 448 }
}

function Set-DirectoryLink {
    # Returns created, relinked, backed-up, unchanged, renewed (same target, made again
    # because it was blocked) or blocked (it still is: this process has no admin rights).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Target,
        [ValidateSet('Junction', 'SymbolicLink')][string] $Kind = 'Junction',
        [datetime] $Now = (Get-Date)
    )
    $Target = [IO.Path]::GetFullPath($Target).TrimEnd('\')
    if (-not (Test-Path -LiteralPath $Target -PathType Container)) {
        throw "Link target does not exist: $Target"
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item -and $item.LinkType) {
        $current = [IO.Path]::GetFullPath(@($item.Target)[0]).TrimEnd('\')
        if ($current -ieq $Target) {
            if (-not (Test-LinkBlocked $Path)) { return 'unchanged' }
            $readOnly = [IO.File]::GetAttributes($Path).HasFlag([IO.FileAttributes]::ReadOnly)
            $new = "$Path.new-$PID"
            $old = "$Path.old-$PID"
            New-Item -ItemType $item.LinkType -Path $new -Target $Target -ErrorAction Stop | Out-Null
            if (Test-LinkBlocked $new) { [IO.Directory]::Delete($new, $false); return 'blocked' }
            try { [IO.Directory]::Move($Path, $old) }
            catch { [IO.Directory]::Delete($new, $false); throw }
            try { [IO.Directory]::Move($new, $Path) }
            catch { [IO.Directory]::Move($old, $Path); [IO.Directory]::Delete($new, $false); throw }
            # A read-only link (OneDrive marks them) can't be deleted until that's cleared.
            if ($readOnly) { [IO.File]::SetAttributes($old, [IO.FileAttributes]::Normal) }
            [IO.Directory]::Delete($old, $false)
            if ($readOnly) { [IO.File]::SetAttributes($Path, [IO.FileAttributes]::ReadOnly) }
            return 'renewed'
        }
        if ($item.Attributes.HasFlag([IO.FileAttributes]::ReadOnly)) { [IO.File]::SetAttributes($Path, [IO.FileAttributes]::Normal) }
        $item.Delete()   # removes only the link, never the old target's contents
        $result = 'relinked'
    }
    elseif ($item) {
        Move-Item -LiteralPath $Path -Destination (Get-BackupPath -Path $Path -Now $Now) -ErrorAction Stop
        $result = 'backed-up'
    }
    else {
        $parent = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        $result = 'created'
    }
    New-Item -ItemType $Kind -Path $Path -Target $Target -ErrorAction Stop | Out-Null
    $result
}

function Move-IntoLinked {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Live,
        [Parameter(Mandatory)][string] $Linked,
        [datetime] $Now = (Get-Date)
    )
    $liveItem = Get-Item -LiteralPath $Live -Force -ErrorAction Stop
    if ($liveItem.LinkType) { return 'already-linked' }
    $Live = $liveItem.FullName.TrimEnd('\')
    $Linked = [IO.Path]::GetFullPath($Linked).TrimEnd('\')

    # Get-ChildItem does not descend into directory links, so nested links are
    # reported as single items and recreated rather than copied through.
    # The live folder is what apps use, so its bytes win. A file that differs from
    # the checkout (often only in line endings) is overwritten and named in a
    # warning; the committed version stays in git and the live dir is backed up.
    $items = Get-ChildItem -LiteralPath $Live -Recurse -Force
    foreach ($i in $items) {
        $rel = [IO.Path]::GetRelativePath($Live, $i.FullName)
        # Git metadata comes from the clone (and its submodules), never the live dir.
        if ($rel -split '\\' -contains '.git') { continue }
        $dest = Join-Path $Linked $rel
        if (Test-Path -LiteralPath $dest) {
            if ($i.PSIsContainer -or $i.LinkType) { continue }
            if ((Get-FileHash -LiteralPath $dest).Hash -ne (Get-FileHash -LiteralPath $i.FullName).Hash) {
                Copy-Item -LiteralPath $i.FullName -Destination $dest -Force
                Write-Warning "kept live version of $rel"
            }
            continue
        }
        if ($i.LinkType) {
            New-Item -ItemType $i.LinkType -Path $dest -Target @($i.Target)[0] | Out-Null
        }
        elseif ($i.PSIsContainer) {
            New-Item -ItemType Directory -Path $dest -Force | Out-Null
        }
        else {
            New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
            Copy-Item -LiteralPath $i.FullName -Destination $dest
        }
    }
    Set-DirectoryLink -Path $Live -Target $Linked -Kind Junction -Now $Now
}

function Update-HomePath {
    # Points paths under another profile folder (C:\Users\<old>\...) at HomeDir, for
    # files apps write with absolute paths. Handles plain, JSON-escaped (\\), forward
    # slash and POSIX (/c/Users/...) forms. Returns how many paths it changed; the file
    # is rewritten, in its own encoding, only when that is more than zero.
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][string] $Path, [string] $HomeDir = $HOME)
    if ($HomeDir.TrimEnd('\', '/') -notmatch '^([A-Za-z]):[\\/]Users[\\/]([^\\/]+)$') {
        throw "Home is not C:\Users\<name>: $HomeDir"
    }
    $drive = $Matches[1].ToUpper()
    $user = $Matches[2]
    $keep = @($user, 'Public', 'Default')
    $count = [ref] 0

    $reader = [IO.StreamReader]::new($Path, [Text.UTF8Encoding]::new($false), $true)
    try { $text = $reader.ReadToEnd(); $encoding = $reader.CurrentEncoding }
    finally { $reader.Dispose() }

    $windows = {
        param($m)
        if ($keep -contains $m.Groups['name'].Value) { return $m.Value }
        $count.Value++
        $s = $m.Groups['sep'].Value
        "${drive}:${s}Users$s$user$s"
    }
    $posix = {
        param($m)
        if ($keep -contains $m.Groups['name'].Value) { return $m.Value }
        $count.Value++
        "/$($drive.ToLower())/Users/$user/"
    }
    $text = [regex]::Replace($text, '(?i)\b[A-Z]:(?<sep>\\\\|\\|/)Users\k<sep>(?<name>[^\\/"\s]+)\k<sep>', $windows)
    $text = [regex]::Replace($text, '(?i)(?<![\w:])/[a-z]/Users/(?<name>[^/"\s]+)/', $posix)
    if ($count.Value) { [IO.File]::WriteAllText($Path, $text, $encoding) }
    $count.Value
}

function ConvertFrom-CargoInstallList {
    # Crate names from `cargo install --list`: unindented "name vX.Y.Z[ (source)]:" lines.
    param([string[]] $Lines = @())
    foreach ($l in $Lines) { if ($l -match '^(\S+) v\S+.*:$') { $Matches[1] } }
}

function ConvertFrom-NameVersionList {
    # Tool names from `pipx list --short` / `uv tool list`: "name [v]1.2.3" lines.
    param([string[]] $Lines = @())
    foreach ($l in $Lines) { if ($l -match '^([^\s-]\S*) v?\d') { $Matches[1] } }
}

function Get-ScoopNote {
    # The "Notes" scoop prints after install (reg imports, setup scripts), read from
    # the installed manifest with scoop's variables expanded. Nothing if no notes.
    param([Parameter(Mandatory)][string] $App, [string] $ScoopRoot = $env:SCOOP)
    $current = Join-Path $ScoopRoot "apps\$App\current"
    $manifest = Join-Path $current 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifest)) { return }
    $m = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    if (-not $m.notes) { return }
    $text = @($m.notes) -join "`n"
    # `current` rather than the versioned dir, so the paths survive updates.
    $vars = [ordered]@{
        '$original_dir' = $current
        '$persist_dir'  = Join-Path $ScoopRoot "persist\$App"
        '$scoopdir'     = $ScoopRoot
        '$version'      = [string] $m.version
        '$dir'          = $current
        '$app'          = $App
    }
    foreach ($k in $vars.Keys) { $text = $text.Replace($k, $vars[$k]) }
    [pscustomobject]@{ App = $App; Notes = $text }
}

function ConvertTo-PackageEntry {
    # The apps in packages.yaml as Compare-Package entries: the id is the name unless the app
    # has its own, and Source says where it must come from. Throws on an entry it can't read,
    # so a typo doesn't quietly drop an app. Python versions are left out: uv handles those.
    param([object[]] $App = @())
    $usual = @{ cargo = 'crates.io'; bun = 'npm'; uv = 'pypi' }
    $managers = 'scoop', 'winget', 'msstore', 'npm', 'bun', 'uv', 'cargo', 'psgallery', 'python', 'native'
    $fields = 'name', 'via', 'id', 'group', 'why', 'scope', 'trust', 'git', 'rev', 'check', 'get'
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($a in $App) {
        $name, $via = $a['name'], $a['via']
        if (-not $name) { throw "packages.yaml: an app has no name ($($a['id']))" }
        $odd = @($a.Keys | Where-Object { $_ -notin $fields })
        if ($odd) { throw "packages.yaml: $name has an unknown field: $($odd -join ', ')" }
        if ($via -notin $managers) { throw "packages.yaml: $name has an unknown via: $via" }
        if (-not $a['group']) { throw "packages.yaml: $name has no group" }
        if ($a['scope'] -and ($via -ne 'winget' -or $a['scope'] -ne 'machine')) { throw "packages.yaml: $name has an unknown scope: $($a['scope'])" }
        if ($via -eq 'native' -and -not ($a['check'] -and $a['get'])) { throw "packages.yaml: $name needs check and get" }
        $id = $a['id'] ? [string] $a['id'] : [string] $name
        $source = $a['git'] ? $a['git'] : $usual[$via]
        if ($via -eq 'scoop' -and $id -match '^([^/]+)/(.+)$') { $source, $id = $Matches[1], $Matches[2] }
        if (-not $seen.Add("$via|$id")) { throw "packages.yaml: $name is listed twice ($via $id)" }
        if ($via -ne 'python') { [pscustomobject]@{ Manager = $via; Id = $id; Source = [string] $source } }
    }
}

function Compare-Package {
    # Drift between the package list and this PC. Entries have Manager, Id and Source;
    # an empty Source in the list means any. Owned entries (DotForge's) and Ignore
    # wildcards only keep things out of Unlisted. Returns Kind, Manager, Id, Detail.
    param([object[]] $Listed = @(), [object[]] $Installed = @(), [object[]] $Owned = @(), [string[]] $Ignore = @())
    $key = { param($e) "$($e.Manager)|$($e.Id)".ToLowerInvariant() }
    $plain = { param($s) ($s.TrimEnd('/') -replace '\.git$', '').ToLowerInvariant() }
    $have = @{}
    foreach ($e in $Installed) { $have[(& $key $e)] = $e }
    $known = [Collections.Generic.HashSet[string]]::new()
    foreach ($e in $Owned) { [void] $known.Add((& $key $e)) }

    foreach ($e in $Listed) {
        $k = & $key $e
        [void] $known.Add($k)
        $found = $have[$k]
        if (-not $found) {
            [pscustomobject]@{ Kind = 'Missing'; Manager = $e.Manager; Id = $e.Id; Detail = '' }
        }
        elseif ($e.Source -and (& $plain $e.Source) -ne (& $plain $found.Source)) {
            [pscustomobject]@{ Kind = 'Source'; Manager = $e.Manager; Id = $e.Id; Detail = "installed from $($found.Source), list says $($e.Source)" }
        }
    }
    foreach ($e in $Installed) {
        if ($known.Contains((& $key $e)) -or ($Ignore | Where-Object { $e.Id -like $_ })) { continue }
        [pscustomobject]@{ Kind = 'Unlisted'; Manager = $e.Manager; Id = $e.Id; Detail = $e.Source }
    }
}

function Get-UvToolSource {
    # Where a uv tool came from, given its uv-receipt.toml: a repo, an address or folder, or pypi.
    [OutputType([string])]
    param([Parameter(Mandatory)][string] $Receipt)
    if ($Receipt -match '(?<![\w-])(?:git|url|path|directory|editable)\s*=\s*"([^"?#]+)') { $Matches[1] } else { 'pypi' }
}

function Find-DuplicateCommand {
    # Commands that more than one owner provides. Folder maps each folder, in PATH order,
    # to its owner. Returns Command and Owners; the first owner is the one that runs.
    param([Parameter(Mandatory)][Collections.Specialized.OrderedDictionary] $Folder)
    $owners = [ordered]@{}
    foreach ($dir in $Folder.Keys) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        foreach ($f in Get-ChildItem -LiteralPath $dir -File | Where-Object Extension -in '.exe', '.cmd', '.bat', '.ps1', '.com') {
            $name = $f.BaseName.ToLowerInvariant()
            if (-not $owners.Contains($name)) { $owners[$name] = [Collections.Generic.List[string]]::new() }
            if (-not $owners[$name].Contains($Folder[$dir])) { $owners[$name].Add($Folder[$dir]) }
        }
    }
    foreach ($name in $owners.Keys) {
        if ($owners[$name].Count -gt 1) { [pscustomobject]@{ Command = $name; Owners = @($owners[$name]) } }
    }
}

Export-ModuleMember -Function ConvertTo-PackageEntry, Compare-Package, Get-UvToolSource, Find-DuplicateCommand, ConvertFrom-CargoInstallList, ConvertFrom-NameVersionList, Get-Missing, Get-ScoopNote, Get-BackupPath, Enable-LinkTrustCheck, Test-LinkBlocked, Set-DirectoryLink, Move-IntoLinked, Update-HomePath
