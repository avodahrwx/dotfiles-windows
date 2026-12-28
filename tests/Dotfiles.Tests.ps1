BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\lib\Dotfiles.psm1') -Force
    $now = [datetime]'2026-09-27'
}

Describe 'Get-ScoopNote' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        function New-Manifest([string] $App, [hashtable] $Manifest) {
            $d = Join-Path $root "apps\$App\current"
            New-Item -ItemType Directory $d -Force | Out-Null
            $Manifest | ConvertTo-Json | Set-Content (Join-Path $d 'manifest.json')
        }
    }
    It 'returns a string note' {
        New-Manifest 'foo' @{ version = '1.0'; notes = 'hello' }
        $n = Get-ScoopNote -App 'foo' -ScoopRoot $root
        $n.App | Should -Be 'foo'
        $n.Notes | Should -Be 'hello'
    }
    It 'joins array notes with newlines' {
        New-Manifest 'foo' @{ version = '1.0'; notes = @('one', 'two') }
        (Get-ScoopNote -App 'foo' -ScoopRoot $root).Notes | Should -Be "one`ntwo"
    }
    It 'expands scoop note variables' {
        New-Manifest 'foo' @{ version = '2.3'; notes = 'reg import "$dir\a.reg"; $original_dir; $persist_dir; $app $version; $scoopdir' }
        (Get-ScoopNote -App 'foo' -ScoopRoot $root).Notes |
            Should -Be "reg import `"$root\apps\foo\current\a.reg`"; $root\apps\foo\current; $root\persist\foo; foo 2.3; $root"
    }
    It 'returns nothing when the manifest has no notes' {
        New-Manifest 'foo' @{ version = '1.0' }
        Get-ScoopNote -App 'foo' -ScoopRoot $root | Should -BeNullOrEmpty
    }
    It 'returns nothing when the app has no manifest' {
        Get-ScoopNote -App 'nope' -ScoopRoot $root | Should -BeNullOrEmpty
    }
}

Describe 'Get-Missing' {
    It 'returns wanted items not installed, case-insensitively' {
        Get-Missing -Wanted 'Git','fzf','bat' -Installed 'git','BAT' | Should -Be @('fzf')
    }
    It 'handles nothing installed' {
        Get-Missing -Wanted 'a','b' -Installed @() | Should -Be @('a','b')
    }
    It 'de-duplicates and skips empty names' {
        Get-Missing -Wanted 'a','A','','b' -Installed @() | Should -Be @('a','b')
    }
    It 'returns empty array when all installed' {
        @(Get-Missing -Wanted 'a' -Installed 'a').Count | Should -Be 0
    }
}

Describe 'Get-BackupPath' {
    It 'uses the date suffix' {
        Get-BackupPath -Path "$TestDrive\x" -Now $now | Should -Be "$TestDrive\x.pre-chezmoi-20260927"
    }
    It 'adds a counter when the backup name is taken' {
        New-Item -ItemType Directory "$TestDrive\y.pre-chezmoi-20260927" | Out-Null
        Get-BackupPath -Path "$TestDrive\y" -Now $now | Should -Be "$TestDrive\y.pre-chezmoi-20260927-1"
    }
}

Describe 'Set-DirectoryLink' {
    BeforeEach {
        $target = Join-Path $TestDrive "target $(New-Guid)"   # space on purpose
        New-Item -ItemType Directory $target | Out-Null
        Set-Content "$target\f.txt" 'hi'
        $path = Join-Path $TestDrive "parent $(New-Guid)\link"
    }
    It 'creates a junction and its parent' {
        Set-DirectoryLink -Path $path -Target $target -Now $now | Should -Be 'created'
        (Get-Item $path).LinkType | Should -Be 'Junction'
        Get-Content "$path\f.txt" | Should -Be 'hi'
    }
    It 'creates a symbolic link when asked' {
        Set-DirectoryLink -Path $path -Target $target -Kind SymbolicLink -Now $now | Should -Be 'created'
        (Get-Item $path).LinkType | Should -Be 'SymbolicLink'
    }
    It 'is a no-op when already linked to the target' {
        Set-DirectoryLink -Path $path -Target $target -Now $now | Out-Null
        Set-DirectoryLink -Path $path -Target $target -Now $now | Should -Be 'unchanged'
    }
    It 'treats a symlink to the same target as unchanged even when Junction is requested' {
        Set-DirectoryLink -Path $path -Target $target -Kind SymbolicLink -Now $now | Out-Null
        Set-DirectoryLink -Path $path -Target $target -Kind Junction -Now $now | Should -Be 'unchanged'
    }
    It 'relinks a link pointing elsewhere without touching the old target' {
        $other = Join-Path $TestDrive "other $(New-Guid)"
        New-Item -ItemType Directory $other | Out-Null
        Set-Content "$other\keep.txt" 'keep'
        Set-DirectoryLink -Path $path -Target $other -Now $now | Out-Null
        Set-DirectoryLink -Path $path -Target $target -Now $now | Should -Be 'relinked'
        Test-Path "$other\keep.txt" | Should -BeTrue
        (Get-Item $path).Target | Should -Be $target
    }
    It 'backs up a real directory' {
        New-Item -ItemType Directory $path -Force | Out-Null
        Set-Content "$path\mine.txt" 'mine'
        Set-DirectoryLink -Path $path -Target $target -Now $now | Should -Be 'backed-up'
        Get-Content "$path.pre-chezmoi-20260927\mine.txt" | Should -Be 'mine'
        (Get-Item $path).LinkType | Should -Be 'Junction'
    }
    It 'throws when the target is missing and leaves the path alone' {
        { Set-DirectoryLink -Path $path -Target "$TestDrive\nope" -Now $now } | Should -Throw '*does not exist*'
        Test-Path $path | Should -BeFalse
    }
    It 'throws when the live directory cannot be moved' {
        New-Item -ItemType Directory $path -Force | Out-Null
        $lock = [IO.File]::Open("$path\busy.txt", 'Create', 'ReadWrite', 'None')
        try {
            { Set-DirectoryLink -Path $path -Target $target -Now $now } | Should -Throw
            (Get-Item $path).LinkType | Should -BeNullOrEmpty
        }
        finally { $lock.Dispose() }
    }
}

Describe 'Blocked links' {
    BeforeAll {
        # The trust check can't be turned off again, so it runs in a child process.
        function Invoke-Trusted([string] $Code) {
            $module = (Resolve-Path "$PSScriptRoot/../lib/Dotfiles.psm1").Path
            pwsh -NoProfile -Command "Import-Module '$module'; Enable-LinkTrustCheck; $Code"
        }
        $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
    }
    BeforeEach {
        $target = Join-Path $TestDrive "target $(New-Guid)"
        $path = Join-Path $TestDrive "link-$(New-Guid)"
        New-Item -ItemType Directory $target | Out-Null
        Set-Content "$target\f.txt" 'hi'
        New-Item -ItemType Junction -Path $path -Target $target | Out-Null
    }
    It 'sees a link made without admin rights only when the check is on' {
        if ($isAdmin) { Set-ItResult -Skipped -Because 'links made as admin are trusted' }
        Test-LinkBlocked $path | Should -BeFalse
        Invoke-Trusted "Test-LinkBlocked '$path'; Test-LinkBlocked '$target'" | Should -Be 'True', 'False'
    }
    It 'reports blocked and keeps the old link when it has no admin rights' {
        if ($isAdmin) { Set-ItResult -Skipped -Because 'links made as admin are trusted' }
        Invoke-Trusted "Set-DirectoryLink -Path '$path' -Target '$target'" | Should -Be 'blocked'
        Get-Content "$path\f.txt" | Should -Be 'hi'
        @(Get-ChildItem $TestDrive | Where-Object Name -like "$(Split-Path -Leaf $path).*").Count | Should -Be 0
    }
    It 'swaps in a new link when the old one is blocked' {
        # Blocked for the old link, fine for the new one: what an elevated run sees.
        Mock -ModuleName Dotfiles Test-LinkBlocked { $Path -notlike '*.new-*' }
        Set-DirectoryLink -Path $path -Target $target | Should -Be 'renewed'
        (Get-Item $path).Target | Should -Be $target
        Get-Content "$path\f.txt" | Should -Be 'hi'
        @(Get-ChildItem $TestDrive | Where-Object Name -like "$(Split-Path -Leaf $path).*").Count | Should -Be 0
    }
    It 'replaces a read-only link, as OneDrive marks them, and keeps it read-only' {
        Mock -ModuleName Dotfiles Test-LinkBlocked { $Path -notlike '*.new-*' }
        [IO.File]::SetAttributes($path, [IO.FileAttributes]::ReadOnly)
        try {
            Set-DirectoryLink -Path $path -Target $target | Should -Be 'renewed'
            [IO.File]::GetAttributes($path).HasFlag([IO.FileAttributes]::ReadOnly) | Should -BeTrue
            @(Get-ChildItem $TestDrive | Where-Object Name -like "$(Split-Path -Leaf $path).*").Count | Should -Be 0
        }
        finally { Get-ChildItem $TestDrive | Where-Object LinkType | ForEach-Object { [IO.File]::SetAttributes($_.FullName, 'Normal') } }
    }
    It 'relinks a read-only link pointing elsewhere' {
        $other = Join-Path $TestDrive "other $(New-Guid)"
        New-Item -ItemType Directory $other | Out-Null
        [IO.File]::SetAttributes($path, [IO.FileAttributes]::ReadOnly)
        try { Set-DirectoryLink -Path $path -Target $other | Should -Be 'relinked' }
        finally { [IO.File]::SetAttributes($path, 'Normal') }
        (Get-Item $path).Target | Should -Be $other
    }
}

Describe 'Move-IntoLinked' {
    BeforeEach {
        $live = Join-Path $TestDrive "live $(New-Guid)"
        $linked = Join-Path $TestDrive "linked $(New-Guid)"
        New-Item -ItemType Directory "$live\sub", "$linked\sub" | Out-Null
        Set-Content "$live\tracked.txt" 'same'
        Set-Content "$linked\tracked.txt" 'same'
        Set-Content "$live\sub\ignored.log" 'runtime'
        New-Item -ItemType Directory "$live\empty" | Out-Null
    }
    It 'copies files the linked dir lacks, backs up live, and links it' {
        Move-IntoLinked -Live $live -Linked $linked -Now $now | Should -Be 'backed-up'
        Get-Content "$linked\sub\ignored.log" | Should -Be 'runtime'
        Test-Path "$linked\empty" -PathType Container | Should -BeTrue
        (Get-Item $live).LinkType | Should -Be 'Junction'
        Test-Path "$live.pre-chezmoi-20260927\tracked.txt" | Should -BeTrue
    }
    It 'recreates nested directory links instead of copying through them' {
        $ext = Join-Path $TestDrive "ext $(New-Guid)"
        New-Item -ItemType Directory $ext | Out-Null
        New-Item -ItemType Junction -Path "$live\nested" -Target $ext | Out-Null
        Move-IntoLinked -Live $live -Linked $linked -Now $now | Out-Null
        (Get-Item "$linked\nested").LinkType | Should -Be 'Junction'
        (Get-Item "$linked\nested").Target | Should -Be $ext
    }
    It 'keeps the live bytes when a file differs, and warns naming it' {
        Set-Content "$linked\tracked.txt" 'different'
        $r = Move-IntoLinked -Live $live -Linked $linked -Now $now -WarningVariable w -WarningAction SilentlyContinue
        $r | Should -Be 'backed-up'
        Get-Content "$linked\tracked.txt" | Should -Be 'same'
        "$w" | Should -BeLike '*tracked.txt*'
    }
    It 'does not warn when files are identical' {
        Move-IntoLinked -Live $live -Linked $linked -Now $now -WarningVariable w -WarningAction SilentlyContinue | Out-Null
        @($w).Count | Should -Be 0
    }
    It 'skips git metadata, including nested submodule .git dirs' {
        New-Item -ItemType Directory "$live\.git", "$live\sub\mod\.git\hooks" | Out-Null
        Set-Content "$live\sub\mod\.git\config" 'x'
        Set-Content "$live\sub\mod\file.txt" 'keep'
        Move-IntoLinked -Live $live -Linked $linked -Now $now | Out-Null
        Test-Path "$linked\.git" | Should -BeFalse
        Test-Path "$linked\sub\mod\.git" | Should -BeFalse
        Get-Content "$linked\sub\mod\file.txt" | Should -Be 'keep'
    }
    It 'reports already-linked' {
        Move-IntoLinked -Live $live -Linked $linked -Now $now | Out-Null
        Move-IntoLinked -Live $live -Linked $linked -Now $now | Should -Be 'already-linked'
    }
}

Describe 'Update-HomePath' {
    BeforeEach {
        $file = Join-Path $TestDrive "$(New-Guid).json"
        $homeDir = 'C:\Users\newname'
    }
    It 'rewrites plain, JSON-escaped, forward-slash and POSIX paths' {
        $in = @(
            'C:\Users\old\AppData\x.exe'
            '"C:\\Users\\old\\.config\\y.png"'
            'c:/Users/old/.local/z'
            'exec "/c/Users/old/.local/share/node"'
        ) -join "`n"
        Set-Content -LiteralPath $file -Value $in -NoNewline
        Update-HomePath -Path $file -HomeDir $homeDir | Should -Be 4
        Get-Content -LiteralPath $file -Raw | Should -Be (@(
            'C:\Users\newname\AppData\x.exe'
            '"C:\\Users\\newname\\.config\\y.png"'
            'C:/Users/newname/.local/z'
            'exec "/c/Users/newname/.local/share/node"'
        ) -join "`n")
    }
    It 'leaves current, Public and Default paths, and the file, alone' {
        Set-Content -LiteralPath $file -Value 'C:\Users\NewName\a; C:\Users\Public\b; C:\Users\Default\c' -NoNewline
        $before = (Get-Item -LiteralPath $file).LastWriteTimeUtc
        Start-Sleep -Milliseconds 20
        Update-HomePath -Path $file -HomeDir $homeDir | Should -Be 0
        (Get-Item -LiteralPath $file).LastWriteTimeUtc | Should -Be $before
    }
    It 'keeps a UTF-8 BOM and CRLF line endings' {
        [IO.File]::WriteAllText($file, "C:\Users\old\a`r`nb", [Text.UTF8Encoding]::new($true))
        Update-HomePath -Path $file -HomeDir $homeDir | Should -Be 1
        $bytes = [IO.File]::ReadAllBytes($file)
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        [Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) | Should -Be "C:\Users\newname\a`r`nb"
    }
    It 'throws for a home outside C:\Users' {
        Set-Content -LiteralPath $file -Value 'x'
        { Update-HomePath -Path $file -HomeDir 'D:\home\me' } | Should -Throw '*not C:\Users*'
    }
}

Describe 'bootstrap and user-env variables' {
    BeforeAll {
        # Name -> folder under $HOME, from lines like `XDG_DATA_HOME = Join-Path $HOME '.local\share'`.
        function Get-HomeVar([string] $Path) {
            $vars = @{}
            foreach ($m in [regex]::Matches((Get-Content -Raw $Path), "(XDG_\w+_HOME|SCOOP)\s*=\s*Join-Path \`$HOME '([^']+)'")) {
                $vars[$m.Groups[1].Value] = $m.Groups[2].Value
            }
            $vars
        }
        $root = Join-Path $PSScriptRoot '..'
        $script:Bootstrap = Get-HomeVar (Join-Path $root 'bootstrap.ps1')
        $script:UserEnv = Get-HomeVar (Join-Path $root 'home\.chezmoiscripts\run_before_05-user-env.ps1.tmpl')
    }
    It 'sets the five XDG folders and SCOOP in the bootstrap' {
        @($script:Bootstrap.Keys | Sort-Object) |
            Should -Be @('SCOOP', 'XDG_BIN_HOME', 'XDG_CACHE_HOME', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME')
    }
    It 'sets the same folders in both' {
        foreach ($k in $script:Bootstrap.Keys) { $script:UserEnv[$k] | Should -Be $script:Bootstrap[$k] -Because $k }
        @($script:UserEnv.Keys).Count | Should -Be @($script:Bootstrap.Keys).Count
    }
}

Describe 'ConvertFrom-CargoInstallList' {
    It 'returns crate names from `cargo install --list` output, including git installs' {
        $text = @(
            'choose v1.3.7:'
            '    choose.exe'
            'wpmd v0.1.0 (https://github.com/LGUG2Z/wpm#38728307):'
            '    wpmd.exe'
        )
        ConvertFrom-CargoInstallList $text | Should -Be @('choose', 'wpmd')
    }
    It 'returns nothing for empty output' {
        @(ConvertFrom-CargoInstallList @()).Count | Should -Be 0
    }
}

Describe 'ConvertFrom-NameVersionList' {
    It 'reads `pipx list --short` output' {
        ConvertFrom-NameVersionList @('beets 2.13.1', 'rich-cli 1.8.1') | Should -Be @('beets', 'rich-cli')
    }
    It 'reads `uv tool list` output, skipping the executable lines' {
        ConvertFrom-NameVersionList @('pls v6.0.0.post1', '- pls', '- pls-dev', 'pynvim v0.6.0', '- pynvim-python') | Should -Be @('pls', 'pynvim')
    }
    It 'ignores blank lines and messages like "No tools installed"' {
        @(ConvertFrom-NameVersionList @('', 'No tools installed')).Count | Should -Be 0
    }
}

Describe 'ConvertTo-PackageEntry' {
    It 'uses the id, or the name when there is none' {
        $r = @(ConvertTo-PackageEntry @{ name = 'Steam'; via = 'winget'; id = 'Valve.Steam'; group = 'games' }, @{ name = 'jq'; via = 'scoop'; group = 'shell' })
        $r.Id | Should -Be 'Valve.Steam', 'jq'
        $r.Manager | Should -Be 'winget', 'scoop'
    }
    It 'takes the source from a scoop bucket, a repo, or the usual place' {
        $r = @(ConvertTo-PackageEntry @(
                @{ name = 'php'; via = 'scoop'; id = 'versions/php85'; group = 'dev' }
                @{ name = 'sara'; via = 'uv'; git = 'https://github.com/x/sara'; rev = 'abc'; group = 'network' }
                @{ name = 'ruff'; via = 'uv'; group = 'dev' }
                @{ name = 'sd'; via = 'cargo'; group = 'shell' }))
        $r.Id | Should -Be 'php85', 'sara', 'ruff', 'sd'
        $r.Source | Should -Be 'versions', 'https://github.com/x/sara', 'pypi', 'crates.io'
    }
    It 'leaves Python versions out' {
        ConvertTo-PackageEntry @{ name = 'Python 3.14'; via = 'python'; id = '3.14'; group = 'dev' } | Should -BeNullOrEmpty
    }
    It 'stops on <Why>' -ForEach @(
        @{ Why = 'a misspelled via'; App = @{ name = 'x'; via = 'wignet'; group = 'dev' }; Message = '*unknown via*' }
        @{ Why = 'a misspelled field'; App = @{ name = 'x'; via = 'bun'; group = 'dev'; turst = $true }; Message = '*unknown field: turst*' }
        @{ Why = 'an unknown scope'; App = @{ name = 'x'; via = 'winget'; group = 'dev'; scope = 'machin' }; Message = '*unknown scope*' }
        @{ Why = 'a missing name'; App = @{ via = 'winget'; id = 'A.B'; group = 'dev' }; Message = '*no name*' }
        @{ Why = 'a missing group'; App = @{ name = 'x'; via = 'winget' }; Message = '*no group*' }
        @{ Why = 'a native app without check or get'; App = @{ name = 'x'; via = 'native'; group = 'dev' }; Message = '*needs check and get*' }
    ) {
        { ConvertTo-PackageEntry $App } | Should -Throw $Message
    }
    It 'stops on an app listed twice' {
        { ConvertTo-PackageEntry @{ name = 'a'; via = 'winget'; id = 'A.B'; group = 'dev' }, @{ name = 'b'; via = 'winget'; id = 'a.b'; group = 'dev' } } |
            Should -Throw '*listed twice*'
    }
}

Describe 'Compare-Package' {
    BeforeAll {
        function New-Entry($Manager, $Id, $Source = '') { [pscustomobject]@{ Manager = $Manager; Id = $Id; Source = $Source } }
    }
    It 'finds nothing when list and PC match, whatever the case' {
        Compare-Package -Listed (New-Entry winget 'Valve.Steam') -Installed (New-Entry winget 'valve.steam') | Should -BeNullOrEmpty
    }
    It 'reports listed but not installed as Missing' {
        $r = @(Compare-Package -Listed (New-Entry scoop 'jq') -Installed @())
        $r.Count | Should -Be 1
        $r[0].Kind | Should -Be 'Missing'
        $r[0].Id | Should -Be 'jq'
    }
    It 'reports installed but not listed as Unlisted, per manager' {
        $r = @(Compare-Package -Listed (New-Entry scoop 'jq') -Installed (New-Entry scoop 'jq'), (New-Entry cargo 'jq'))
        $r.Count | Should -Be 1
        $r[0].Kind | Should -Be 'Unlisted'
        $r[0].Manager | Should -Be 'cargo'
    }
    It 'leaves out what DotForge owns and what is ignored' {
        $installed = (New-Entry winget 'sharkdp.fd'), (New-Entry winget 'Microsoft.VCRedist.2015+.x64'), (New-Entry npm 'npm')
        Compare-Package -Listed @() -Installed $installed -Owned (New-Entry winget 'sharkdp.fd') -Ignore 'Microsoft.VCRedist.*', 'npm' |
            Should -BeNullOrEmpty
    }
    It 'still reports a listed app that is missing when it matches ignore' {
        @(Compare-Package -Listed (New-Entry winget 'A.B') -Installed @() -Ignore 'A.*')[0].Kind | Should -Be 'Missing'
    }
    It 'reports the same name from another source' {
        $r = @(Compare-Package -Listed (New-Entry uv 'sara' 'https://github.com/ifritnoises/sara') -Installed (New-Entry uv 'sara' 'pypi'))
        $r.Count | Should -Be 1
        $r[0].Kind | Should -Be 'Source'
        $r[0].Detail | Should -BeLike '*pypi*ifritnoises*'
    }
    It 'compares sources only when the list names one' {
        Compare-Package -Listed (New-Entry scoop 'jq') -Installed (New-Entry scoop 'jq' 'main') | Should -BeNullOrEmpty
    }
    It 'ignores .git, a trailing slash and case in repo addresses' {
        Compare-Package -Listed (New-Entry uv 'a' 'https://github.com/X/a') -Installed (New-Entry uv 'a' 'https://github.com/x/a.git/') |
            Should -BeNullOrEmpty
    }
}

Describe 'Get-UvToolSource' {
    It 'reads a git source without its commit' {
        Get-UvToolSource 'requirements = [{ name = "sara", git = "https://github.com/ifritnoises/sara?rev=29bf0da" }]' |
            Should -Be 'https://github.com/ifritnoises/sara'
    }
    It 'reads a plain package as pypi, whatever its install-path' {
        Get-UvToolSource "requirements = [{ name = `"ruff`" }]`nentrypoints = [`n    { name = `"ruff`", install-path = `"C:/x/ruff.exe`" }`n]" | Should -Be 'pypi'
    }
    It 'reads a local folder' {
        Get-UvToolSource 'requirements = [{ name = "x", editable = "C:/src/x" }]' | Should -Be 'C:/src/x'
    }
}

Describe 'Find-DuplicateCommand' {
    BeforeAll {
        function New-Command($Dir, $Name) {
            New-Item -ItemType Directory -Force $Dir | Out-Null
            Set-Content (Join-Path $Dir $Name) ''
        }
    }
    It 'names a command found under two owners, first on PATH first' {
        $a = Join-Path $TestDrive "a $(New-Guid)"; $b = Join-Path $TestDrive "b $(New-Guid)"
        New-Command $a 'zellij.exe'; New-Command $b 'zellij.exe'; New-Command $b 'only.exe'
        $r = @(Find-DuplicateCommand -Folder ([ordered]@{ $a = 'cargo'; $b = 'scoop' }))
        $r.Count | Should -Be 1
        $r[0].Command | Should -Be 'zellij'
        $r[0].Owners | Should -Be @('cargo', 'scoop')
    }
    It 'does not count one owner twice, or files that are not commands' {
        $a = Join-Path $TestDrive "a $(New-Guid)"; $b = Join-Path $TestDrive "b $(New-Guid)"
        New-Command $a 'x.exe'; New-Command $a 'x.cmd'; New-Command $a 'x.shim'; New-Command $b 'x.txt'
        Find-DuplicateCommand -Folder ([ordered]@{ $a = 'scoop'; $b = 'uv' }) | Should -BeNullOrEmpty
    }
    It 'skips folders that do not exist' {
        Find-DuplicateCommand -Folder ([ordered]@{ "$TestDrive\nope" = 'scoop' }) | Should -BeNullOrEmpty
    }
}
