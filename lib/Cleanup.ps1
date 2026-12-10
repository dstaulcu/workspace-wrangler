# Free up space and the remote audit: the assessment that decides whether a folder may be deleted, the only deleter, and the read-only GitHub audit.
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

# What deleting a folder would remove, for the "What's inside" preview. Nothing is touched; it reads the sizes the assessment measured.
function Get-CleanupPreviewText($A) {
    $nl = "`r`n"
    $s = "$($A.Path)$nl$nl"
    if ($null -eq $A.SizeBytes) { return ($s + 'The size was not measured for this folder (it is not allowed to be deleted from here, or the check has not finished).' + $nl) }
    $s += "Deleting it removes $(Format-Bytes $A.SizeBytes) in $($A.FileCount) file(s).$nl$nl"
    $s += "What is directly inside it, biggest first:$nl"
    foreach ($t in @($A.Top | Select-Object -First 20)) {
        $note = ''; if ($t.Name -ieq '.git') { $note = '   <- git history; the remote has it' }
        $s += ('  {0,10}  {1,7} file(s)  {2}{3}{4}' -f (Format-Bytes $t.Bytes), $t.Files, $t.Name, $note, $nl)
    }
    if (@($A.Top).Count -gt 20) { $s += "  ... and $(@($A.Top).Count - 20) more entries$nl" }
    if ($A.Links) { $s += "$nl$($A.Links) link(s) (junctions or symlinks) inside are removed as links; whatever they point to is not touched.$nl" }
    $s + "$nl(This preview deleted nothing.)$nl"
}

# When Claude Code last worked in a folder: the newest session file under ~\.claude\projects\<path with non-alphanumerics -> '-'>. $null if none.
function Get-ClaudeLastUsed([string]$Full) {
    try {
        $d = Join-Path (Join-Path $env:USERPROFILE '.claude\projects') ($Full -replace '[^A-Za-z0-9]', '-')
        if (-not (Test-Path -LiteralPath $d -PathType Container)) { return $null }
        $f = Get-ChildItem -LiteralPath $d -Filter '*.jsonl' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($f) { return $f.LastWriteTime }
    } catch { }
    $null
}

# Where Claude Code (and the projects) refer to folders by path: local-folder marketplaces, hooks and other settings. Built once per scan on the
# calling thread (a few small files), then handed to the assessments. Text is stored with JSON escaping removed so a path can be searched for plainly.
function Get-ClaudeRefIndex([string[]]$ProjectDirs) {
    $norm = { param($t) ([string]$t -replace '\\\\', '\') -replace '/', '\' }
    $cl = Join-Path $env:USERPROFILE '.claude'
    $idx = @{ Marketplaces = @(); Files = @(); Unreadable = @() }   # Unreadable: files that exist but could not be read, so the assessment can say "not checked" instead of "nothing refers to it"
    $byMarket = @{}
    try {
        $ip = Get-Content -LiteralPath (Join-Path $cl 'plugins\installed_plugins.json') -Raw -ErrorAction Stop | ConvertFrom-Json
        foreach ($p in $ip.plugins.PSObject.Properties) {
            $parts = $p.Name -split '@', 2
            if ($parts.Count -eq 2) { if (-not $byMarket.ContainsKey($parts[1])) { $byMarket[$parts[1]] = @() }; $byMarket[$parts[1]] += $parts[0] }
        }
    } catch { if (Test-Path -LiteralPath (Join-Path $cl 'plugins\installed_plugins.json')) { $idx.Unreadable += '~\.claude\plugins\installed_plugins.json' } }
    try {
        $km = Get-Content -LiteralPath (Join-Path $cl 'plugins\known_marketplaces.json') -Raw -ErrorAction Stop | ConvertFrom-Json
        foreach ($m in $km.PSObject.Properties) {
            $paths = @()
            if ($m.Value.installLocation) { $paths += [string]$m.Value.installLocation }
            if ($m.Value.source -and $m.Value.source.path) { $paths += [string]$m.Value.source.path }
            $idx.Marketplaces += [pscustomobject]@{ Name = $m.Name; Paths = @($paths | ForEach-Object { (& $norm $_).TrimEnd('\') }); Plugins = @($byMarket[$m.Name] | Where-Object { $_ }) }
        }
    } catch { if (Test-Path -LiteralPath (Join-Path $cl 'plugins\known_marketplaces.json')) { $idx.Unreadable += '~\.claude\plugins\known_marketplaces.json' } }
    $files = @(@{ Owner = ''; Label = '~\.claude\settings.json'; File = (Join-Path $cl 'settings.json') }, @{ Owner = ''; Label = '~\.claude\settings.local.json'; File = (Join-Path $cl 'settings.local.json') })
    foreach ($d in @($ProjectDirs)) {
        foreach ($rel in '.claude\settings.json', '.claude\settings.local.json', '.mcp.json') { $files += @{ Owner = [string]$d; Label = ((Split-Path -Leaf $d) + '\' + $rel); File = (Join-Path $d $rel) } }
    }
    foreach ($f in $files) {
        try {
            if (-not (Test-Path -LiteralPath $f.File -PathType Leaf)) { continue }
            if ((Get-Item -LiteralPath $f.File).Length -gt 1MB) { $idx.Unreadable += "$($f.Label) (over 1 MB)"; continue }
            $idx.Files += [pscustomobject]@{ Owner = $f.Owner; Label = $f.Label; Text = (& $norm (Get-Content -LiteralPath $f.File -Raw -ErrorAction Stop)) }
        } catch { $idx.Unreadable += [string]$f.Label }
    }
    $idx
}

# What refers to $Full: marketplaces installed from it, and settings files (Claude Code's, other projects') that mention its path. One string each.
function Find-ClaudeRefs($Index, [string]$Full) {
    $out = @()
    if (-not $Index) { return $out }
    $f = $Full.TrimEnd('\')
    foreach ($m in @($Index.Marketplaces)) {
        $hit = $false
        foreach ($p in @($m.Paths)) { if ($p -and ($p -ieq $f -or $p.StartsWith($f + '\', [StringComparison]::OrdinalIgnoreCase))) { $hit = $true } }
        if (-not $hit) { continue }
        $pl = @($m.Plugins | Where-Object { $_ })
        $with = ''; if ($pl.Count) { $with = " (plugins from it: $($pl -join ', '))" }
        $out += "Claude Code marketplace '$($m.Name)' is installed from this folder$with. Deleting it breaks updating and reinstalling those plugins; remove the marketplace first (/plugin marketplace remove $($m.Name))."
    }
    $rx = New-Object System.Text.RegularExpressions.Regex(([regex]::Escape($f) + '(?![A-Za-z0-9._-])'), 'IgnoreCase')
    foreach ($e in @($Index.Files)) {
        if ($e.Owner -and ([string]$e.Owner).TrimEnd('\') -ieq $f) { continue }
        if ($rx.IsMatch([string]$e.Text)) { $out += "$($e.Label) refers to this folder's path." }
    }
    $out
}

# The deletion command, as ONE definition: the confirm dialog shows Display and Start-CleanupDelete runs File + Arguments. cmd's rmdir removes a
# junction or symlink inside the folder as a link (what it points to is untouched) and copes with read-only files; Remove-Item -Recurse in Windows
# PowerShell 5.1 is unreliable with both. Its exit code cannot be trusted, so the caller checks that the folder is gone.
function Get-CleanupDeleteCommand([string]$Path) {
    $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $arg = '/d /c rmdir /s /q "' + (ConvertTo-LongPath $Path) + '"'
    [pscustomobject]@{ File = $cmd; Arguments = $arg; Display = 'cmd.exe ' + $arg }
}

# Decides whether the local copy of $Dir can be deleted without losing anything that is not on its remote. Pure: reads the folder and asks the remote
# (read-only `git ls-remote`; -Fetch also runs `git fetch`), changes nothing. Returns Verdict Safe | Review (warnings to accept) | Blocked (no override),
# the Checks behind it, the git output (Evidence), and, for a folder that is allowed to be deleted at all, size and commands.
function Get-CleanupAssessment {
    param([string]$Dir, [string[]]$AllowedParents = @(), [string[]]$AllowedFolders = @(), [string[]]$AppPaths = @(), [bool]$IsOpen = $false, $RefIndex = $null,
          $LastActive = $null, [bool]$Online = $true, [bool]$Fetch = $false, [bool]$Measure = $true, [bool]$ProbeLock = $false, [string]$ArchivedTo = '', [long]$ArchiveBytes = 0)
    $checks = New-Object System.Collections.ArrayList
    $ev = New-Object System.Text.StringBuilder
    $mask = { param([string]$s) [regex]::Replace($s, '(?<=://)[^/@\s]+@', '') }   # user:token@ in a remote URL never reaches the screen or the log
    $add = { param([string]$s, [string]$t, [string]$d) [void]$checks.Add([pscustomobject]@{ State = $s; Title = $t; Detail = (& $mask $d) }) }
    $dataTitles = New-Object System.Collections.Generic.List[string]
    $addD = {
        param([string]$s, [string]$t, [string]$d)
        if ($ArchivedTo -and ($s -eq 'block' -or $s -eq 'warn')) { & $add 'info' $t ($d + ' (kept in the archive.)') }
        else { & $add $s $t $d; if ($s -eq 'block') { [void]$dataTitles.Add($t) } }
    }
    $full = $Dir; try { $full = [System.IO.Path]::GetFullPath($Dir).TrimEnd('\') } catch { }
    $res = [pscustomobject]@{ Path = $full; Name = (Split-Path -Leaf $full); Verdict = 'Blocked'; Summary = ''; Blockers = @(); Warnings = @(); Checks = @(); Evidence = ''
        SizeBytes = $null; FileCount = $null; Top = @(); LastUsed = $null; Remote = ''; RemoteName = ''; DeleteCommand = ''; CloneCommand = ''; Links = 0; Allowed = $false; OnlyCopy = $false; Archivable = $false; Archive = ''; Regen = @(); RegenBytes = [long]0; RegenFiles = [long]0 }
    $nz = { param($p) try { ([System.IO.Path]::GetFullPath([string]$p)).TrimEnd('\') } catch { ([string]$p).TrimEnd('\') } }
    $git = {
        param([string[]]$a, [int]$t = 30, [string]$in = $null)
        $r = Invoke-GitCapture $full $a $t $in
        [void]$ev.AppendLine('> git ' + (& $mask ($a -join ' ')))
        $txt = ($r.Out.TrimEnd() + $(if ($r.Err.Trim()) { "`n" + $r.Err.TrimEnd() } else { '' })).Trim()
        if ($txt) { $ls = @($txt -split "\r?\n"); foreach ($l in ($ls | Select-Object -First 30)) { [void]$ev.AppendLine('  ' + (& $mask $l)) }; if ($ls.Count -gt 30) { [void]$ev.AppendLine("  ... ($($ls.Count - 30) more lines)") } }
        [void]$ev.AppendLine("  (exit $($r.Code))")
        $r
    }
    $finish = {
        $blk = @($checks | Where-Object { $_.State -eq 'block' }); $wrn = @($checks | Where-Object { $_.State -eq 'warn' })
        $res.Checks = @($checks); $res.Evidence = $ev.ToString()
        $res.Blockers = @($blk | ForEach-Object { $_.Title + ': ' + $_.Detail }); $res.Warnings = @($wrn | ForEach-Object { $_.Title + ': ' + $_.Detail })
        $res.Verdict = $(if ($blk.Count) { 'Blocked' } elseif ($wrn.Count) { 'Review' } else { 'Safe' })
        $res.Summary = $(if ($blk.Count) { [string]$blk[0].Title + ': ' + [string]$blk[0].Detail } elseif ($wrn.Count) { [string]$wrn[0].Title + ': ' + [string]$wrn[0].Detail } else { "All of it is on $($res.RemoteName)." })
        $res.Summary = (($res.Summary -split "\r?\n")[0])
        # Archivable: nothing blocks it except things a zip keeps (uncommitted work, stashes, unpushed commits, no remote, untracked files).
        $res.Archivable = [bool]($res.Allowed -and -not @($blk | Where-Object { $dataTitles -notcontains $_.Title }).Count)
        if ($ArchivedTo) { $res.Archive = $ArchivedTo; $res.CloneCommand = Get-ArchiveRestoreCommand $ArchivedTo $full; if ($res.Verdict -ne 'Blocked') { $res.Summary = "Archived and verified: $ArchivedTo" } }
        if ($res.Allowed -and $res.Verdict -ne 'Blocked') { $c = Get-CleanupDeleteCommand $full; $res.DeleteCommand = $c.Display }
        $res
    }

    if (-not (Test-Path -LiteralPath $full -PathType Container)) { & $add 'block' 'Folder' 'It does not exist (already deleted?).'; return (& $finish) }

    # 1. Is this a folder we are willing to delete at all?
    $pathOk = $true
    $item = Get-Item -LiteralPath $full -Force
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { & $add 'block' 'Location' 'The folder is a link (junction or symlink); it is not deleted from here.'; $pathOk = $false }
    $parent = ''; try { $parent = (Split-Path -Parent $full).TrimEnd('\') } catch { }
    $inList = $false
    foreach ($p in @($AllowedParents)) { if ($p -and (& $nz $p) -ieq $parent) { $inList = $true } }
    foreach ($p in @($AllowedFolders)) { if ($p -and (& $nz $p) -ieq $full) { $inList = $true } }
    if (-not $inList) { & $add 'block' 'Location' 'It is not directly inside one of your projects folders, so it is not touched from here.'; $pathOk = $false }
    foreach ($p in (@($env:USERPROFILE, [Environment]::CurrentDirectory) + @($AppPaths))) {
        if (-not $p) { continue }
        $pp = & $nz $p
        if ($pp -ieq $full -or $pp.StartsWith($full + '\', [StringComparison]::OrdinalIgnoreCase)) { & $add 'block' 'Location' "It holds $pp (your profile, this app or its settings, or the picker's working folder)."; $pathOk = $false; break }
    }
    if ($full -match '%') { & $add 'block' 'Location' 'The path contains a % sign, which cmd.exe would expand inside the delete command.'; $pathOk = $false }
    if ($pathOk) { & $add 'ok' 'Location' "Directly inside a projects folder ($parent)." }
    $res.Allowed = $pathOk
    if ($IsOpen) { & $add 'block' 'In use' 'It has an open terminal tab (cc: or sh:). Close its windows first.' } else { & $add 'ok' 'In use' 'No open terminal tab.' }

    # 2. Git: a repository with a remote to restore it from.
    $gitDir = Join-Path $full '.git'
    $isRepo = Test-Path -LiteralPath $gitDir -PathType Container
    $remoteName = ''; $remoteUrl = ''
    if (-not $isRepo) {
        if (Test-Path -LiteralPath $gitDir) { & $add 'block' 'Repository' 'This is a linked worktree or submodule (.git is a file); its real repository is elsewhere.' }
        else { & $addD 'block' 'Repository' 'Not a git repository: there is no remote copy to restore it from.' }
    } else {
        $rc = & $git @('config', '--get-regexp', '^remote\..+\.url$')
        $remotes = [ordered]@{}
        foreach ($l in @($rc.Out -split "\r?\n")) { if ($l -match '^remote\.(.+)\.url\s+(.+)$') { $remotes[$Matches[1]] = $Matches[2].Trim() } }
        if (-not $remotes.Count) {
            # Not a blocker: you may want to throw a scratch project away. It is a warning you must accept, because nothing can bring the folder back.
            $res.OnlyCopy = -not $ArchivedTo
            & $addD 'warn' 'Only copy' 'No remote is configured, so this folder is the ONLY copy: its commits, branches and files exist nowhere else. Deleting it cannot be undone and there is no command to restore it.'
        }
        else {
            $remoteName = $(if ($remotes.Contains('origin')) { 'origin' } else { @($remotes.Keys)[0] }); $remoteUrl = & $mask ([string]$remotes[$remoteName])
            $res.RemoteName = $remoteName; $res.Remote = $remoteUrl
            $localRemote = $null
            if ($remoteUrl -match '^file:///(.+)$') { $localRemote = ($Matches[1] -replace '/', '\') } elseif ($remoteUrl -match '^([A-Za-z]:[\\/]|\\\\)') { $localRemote = $remoteUrl -replace '/', '\' }
            if ($localRemote -and (((& $nz $localRemote) -ieq $full) -or (& $nz $localRemote).StartsWith($full + '\', [StringComparison]::OrdinalIgnoreCase))) {
                & $addD 'block' 'Remote' "The remote '$remoteName' is a folder inside this one ($remoteUrl); deleting would delete the 'remote' too."
            } else { & $add 'ok' 'Remote' "$remoteName = $remoteUrl" }
        }
        # worktrees, stashes, changes
        $wt = & $git @('worktree', 'list', '--porcelain')
        $others = @($wt.Out -split "\r?\n" | Where-Object { $_ -like 'worktree *' } | ForEach-Object { $_.Substring(9) } | Where-Object { (& $nz $_) -ine $full })
        if ($others.Count) { & $add 'block' 'Worktrees' ("It has other checked-out worktrees (their work is not checked here): " + ($others -join '; ')) } else { & $add 'ok' 'Worktrees' 'No other worktrees.' }
        $sh = & $git @('stash', 'list')
        $stashes = @($sh.Out -split "\r?\n" | Where-Object { $_ })
        if ($stashes.Count) { & $addD 'block' 'Stashes' "$($stashes.Count) stashed change(s) exist only here (git stash list)." } else { & $add 'ok' 'Stashes' 'No stashes.' }
        $st = & $git @('status', '--porcelain=v1')
        $changes = @($st.Out -split "\r?\n" | Where-Object { $_ })
        if ($st.Code -ne 0) { & $addD 'block' 'Working tree' ("git status failed: " + $st.Err.Trim()) }
        elseif ($changes.Count) { & $addD 'block' 'Working tree' ("$($changes.Count) uncommitted or untracked change(s), for example: " + (($changes | Select-Object -First 4) -join ' | ')) }
        else { & $add 'ok' 'Working tree' 'Clean: nothing uncommitted or untracked.' }

        if ($remoteName -and -not $ArchivedTo) {
            if ($Fetch) {
                $fr = & $git @('fetch', '--prune', '--quiet', $remoteName) 120
                if ($fr.Code -ne 0) { & $addD 'block' 'Fetch' ("git fetch $remoteName failed: " + (($fr.Err.Trim() -split "\r?\n")[0])) } else { & $add 'ok' 'Fetch' "Fetched $remoteName." }
            }
            # What is on the remote right now (read-only), versus what only exists here.
            $unpushed = $null; $unpushedLog = @(); $how = ''
            $local = & $git @('rev-list', '--count', '--branches', 'HEAD', '--not', '--remotes')
            if ($Online) {
                $lsr = & $git @('ls-remote', '--heads', '--tags', $remoteName) 30
                if ($lsr.Code -ne 0) {
                    & $addD 'block' 'Remote copy' ("Could not ask $remoteName ($remoteUrl): " + (($lsr.Err.Trim() -split "\r?\n")[0]) + ' Nothing can be confirmed without it.')
                } else {
                    $heads = @(); $rtags = @{}
                    foreach ($l in @($lsr.Out -split "\r?\n")) {
                        if ($l -match '^([0-9a-f]{40,64})\s+refs/heads/(.+)$') { $heads += $Matches[1] }
                        elseif ($l -match '^([0-9a-f]{40,64})\s+refs/tags/(.+)$' -and $Matches[2] -notlike '*^{}') { $rtags[$Matches[2]] = $true }
                    }
                    $heads = @($heads | Select-Object -Unique)
                    $known = @(); $unknown = 0
                    if ($heads.Count) {
                        $cb = & $git @('cat-file', '--batch-check') 30 (($heads -join "`n") + "`n")
                        foreach ($l in @($cb.Out -split "\r?\n")) { if ($l -match '^([0-9a-f]{40,64}) commit ') { $known += $Matches[1] } elseif ($l -match ' missing$') { $unknown++ } }
                    }
                    $negs = (($known | ForEach-Object { '^' + $_ }) -join "`n"); if ($negs) { $negs += "`n" } else { $negs = '' }
                    $cnt = & $git @('rev-list', '--count', '--branches', 'HEAD', '--stdin') 30 $negs
                    if ($cnt.Code -eq 0 -and "$($cnt.Out)".Trim() -match '^\d+$') {
                        $unpushed = [int]"$($cnt.Out)".Trim(); $how = "$remoteName just now (git ls-remote)"
                        if ($unpushed) { $lg = & $git @('log', '--branches', 'HEAD', '--oneline', '--decorate', '--max-count=12', '--stdin') 30 $negs; $unpushedLog = @($lg.Out -split "\r?\n" | Where-Object { $_ }) }
                        if ($unpushed -and $unknown) { $unpushedLog += "($remoteName has $unknown branch tip(s) this clone does not have yet; 'Fetch from remote' brings them in so they can be compared.)" }
                        $mt = & $git @('tag', '--list')
                        $lost = @($mt.Out -split "\r?\n" | Where-Object { $_ -and -not $rtags.ContainsKey($_) })
                        if ($lost.Count) { & $addD 'warn' 'Tags' ("$($lost.Count) local tag(s) are not on $remoteName and would be lost: " + (($lost | Select-Object -First 6) -join ', ')) }
                    } else { & $addD 'block' 'Remote copy' ('Could not compare with the remote: ' + (($cnt.Err.Trim() -split "\r?\n")[0])) }
                }
            } elseif ($local.Code -eq 0 -and "$($local.Out)".Trim() -match '^\d+$') {
                $unpushed = [int]"$($local.Out)".Trim(); $how = "your remote-tracking branches as of the last fetch (offline)"
                if ($unpushed) { $lg = & $git @('log', '--branches', 'HEAD', '--not', '--remotes', '--oneline', '--decorate', '--max-count=12'); $unpushedLog = @($lg.Out -split "\r?\n" | Where-Object { $_ }) }
            }
            if ($null -ne $unpushed) {
                if ($unpushed -gt 0) { & $addD 'block' 'Unpushed commits' (("$unpushed commit(s) exist only on this computer (compared with $how): ") + ($unpushedLog -join ' | ')) }
                else { & $add 'ok' 'Unpushed commits' "Every commit on every local branch is on $how." }
            }
        }

        # Ignored files (.env, local data, builds, caches) are in no commit: they go with the folder.
        $ig = & $git @('ls-files', '--others', '--ignored', '--exclude-standard', '--directory')
        $ignored = @($ig.Out -split "\r?\n" | Where-Object { $_ })
        $rx = '(^|/)(\.env[^/]*|[^/]*\.(pem|key|pfx|p12|kdbx|ppk|keystore|jks)|id_(rsa|dsa|ecdsa|ed25519)|[^/]*(secret|credential|token|password)[^/]*|\.npmrc|\.pypirc|[^/]*\.local\.[^/]+|[^/]*\.(sqlite3?|db|sql|bak))/?$'
        $special = @($ignored | Where-Object { $_ -match $rx })
        if ($special.Count) { & $addD 'warn' 'Ignored files' ("$($special.Count) file(s) git ignores that may be secrets or local-only data and would be lost: " + (($special | Select-Object -First 8) -join ', ') + $(if ($special.Count -gt 8) { ' ...' } else { '' })) }
        elseif ($ignored.Count) { & $add 'info' 'Ignored files' ("$($ignored.Count) ignored item(s) (builds, caches, dependencies) go too and are not on the remote, for example: " + (($ignored | Select-Object -First 5) -join ', ')) }
        else { & $add 'ok' 'Ignored files' 'No ignored files.' }
    }

    # 2b. Archived first: the zip must exist and still be the size it had when it was verified.
    if ($ArchivedTo) {
        if (Test-Path -LiteralPath $ArchivedTo -PathType Leaf) {
            $zl = (Get-Item -LiteralPath $ArchivedTo).Length
            if ($ArchiveBytes -gt 0 -and $zl -ne $ArchiveBytes) { & $add 'block' 'Archive' "The zip is not the size it had when it was verified ($zl bytes instead of $ArchiveBytes): $ArchivedTo" }
            else { & $add 'ok' 'Archive' "Verified zip: $ArchivedTo ($(Format-Bytes $zl)). Restore with: $(Get-ArchiveRestoreCommand $ArchivedTo $full)" }
        } else { & $add 'block' 'Archive' "The zip file is missing: $ArchivedTo" }
    }

    # 3. Claude Code and other projects that refer to this folder by path.
    $refs = @(Find-ClaudeRefs $RefIndex $full)
    if ($refs.Count) { foreach ($r in $refs) { & $add 'block' 'Referenced' $r } }
    $unread = @($RefIndex.Unreadable | Where-Object { $_ })
    if ($unread.Count) { & $add 'warn' 'Referenced' ("Could not read: $($unread -join ', '). Anything in them that refers to this folder was NOT checked.") }
    elseif (-not $refs.Count) { & $add 'ok' 'Referenced' 'No Claude Code marketplace, hook or other project settings refer to this folder.' }

    # 4. Recent use (Claude Code sessions count as use): a note, not a block.
    $last = $null; if ($LastActive) { try { $last = [datetime]$LastActive } catch { } }
    $cu = Get-ClaudeLastUsed $full
    if ($cu -and (-not $last -or $cu -gt $last)) { $last = $cu }
    $res.LastUsed = $last
    if ($last) { $days = [int]((Get-Date) - $last).TotalDays; & $add 'info' 'Last used' ("$($last.ToString('yyyy-MM-dd HH:mm')) ($days day(s) ago; the later of its last commit or file change and its last Claude Code session).") }

    # 5. What deleting would remove: size, and nested repositories the checks above did not cover.
    if ($pathOk -and $Measure) {
        try {
            Initialize-DiskType
            $mi = [WoDisk]::Measure((ConvertTo-LongPath $full))
            $res.SizeBytes = [long]$mi.Bytes; $res.FileCount = [long]$mi.Files; $res.Links = [int]$mi.Links
            $regenNames = 'node_modules', '.venv', 'venv', 'env', '__pycache__', '.tox', '.pytest_cache', '.mypy_cache', '.next', '.nuxt', '.gradle', '.cache', 'target', 'build', 'dist', 'out', 'obj', 'bin', 'packages', '.terraform', '.angular', '.parcel-cache', '.turbo'
            $res.Regen = @($mi.Top.GetEnumerator() | Where-Object { $regenNames -contains $_.Key -and $_.Value[1] -gt 0 } | Sort-Object { $_.Value[0] } -Descending | ForEach-Object { [pscustomobject]@{ Name = $_.Key; Bytes = [long]$_.Value[0]; Files = [long]$_.Value[1] } })
            foreach ($rg in $res.Regen) { $res.RegenBytes += $rg.Bytes; $res.RegenFiles += $rg.Files }
            $res.Top = @($mi.Top.GetEnumerator() | Sort-Object { $_.Value[0] } -Descending | ForEach-Object { [pscustomobject]@{ Name = $_.Key; Bytes = [long]$_.Value[0]; Files = [long]$_.Value[1] } })
            if ($mi.NestedGit.Count) { & $addD 'block' 'Nested repositories' ("Another git repository is inside this folder; its commits and changes are not checked here: " + (($mi.NestedGit | Select-Object -First 3 | ForEach-Object { $_ -replace '^\\\\\?\\', '' }) -join '; ')) }
            & $add 'info' 'Size' ("$(Format-Bytes $mi.Bytes) in $($mi.Files) file(s)" + $(if ($mi.Links) { "; $($mi.Links) link(s) inside are removed as links, what they point to is not touched" } else { '' }) + $(if ($mi.Errors) { "; $($mi.Errors) item(s) could not be read" } else { '' }) + '.')
        } catch { & $add 'info' 'Size' "Could not measure: $($_.Exception.Message)" }
    }
    # 6. Is anything holding the folder open (an editor, a terminal, a program)? Only asked right before a deletion (-ProbeLock): renaming the folder away and back
    # fails while a process has it or a file inside it open, which is exactly when rmdir would leave a half-deleted folder. Open terminal tabs of this app are caught above;
    # this catches the rest. Changes nothing unless the rename succeeds, and the rename is undone at once.
    if ($ProbeLock -and $pathOk -and -not @($checks | Where-Object { $_.State -eq 'block' }).Count) {
        $probe = $full + '.wrangler-probe-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $moved = $false
        try { [System.IO.Directory]::Move($full, $probe); $moved = $true } catch { & $add 'block' 'In use' 'Something has this folder or a file in it open (an editor, a terminal or another program), so it cannot be deleted cleanly. Close it and check again.' }
        if ($moved) {
            try { [System.IO.Directory]::Move($probe, $full); & $add 'ok' 'In use' 'Nothing has the folder open (a rename test just worked and was undone).' }
            catch { & $add 'block' 'Rename' "The folder was renamed to '$probe' for a lock test and could not be renamed back. Rename it back by hand." }
        }
    }
    if ($remoteUrl) { $res.CloneCommand = 'git clone "' + $remoteUrl + '" "' + $full + '"' }
    & $finish
}

# Runs Get-CleanupAssessment for many folders at once on a small runspace pool; the caller polls Receive-CleanupAnalysis (a timer, or a loop for -CleanupScan).
# $Items: @{ Key = <path>; Args = <Get-CleanupAssessment parameters as a hashtable> }.
function Start-CleanupAnalysis($Items, [int]$PoolSize = 4) {
    Initialize-DiskType
    $fns = 'Initialize-DiskType', 'Invoke-GitCapture', 'Format-Bytes', 'ConvertTo-LongPath', 'Get-ClaudeLastUsed', 'Find-ClaudeRefs', 'Get-CleanupDeleteCommand', 'Get-ArchiveRestoreCommand', 'Get-CleanupAssessment'
    $defs = ($fns | ForEach-Object { "function $_ {`n" + (Get-Item "function:$_").ScriptBlock.ToString() + "`n}" }) -join "`n"
    $body = [scriptblock]::Create('param($a)' + "`n" + $defs + "`n" + 'Get-CleanupAssessment @a')
    $pool = [runspacefactory]::CreateRunspacePool(1, [Math]::Max(1, $PoolSize)); $pool.Open()
    $jobs = @()
    foreach ($it in @($Items)) {
        $ps = [powershell]::Create(); $ps.RunspacePool = $pool
        [void]$ps.AddScript($body.ToString()).AddArgument($it.Args)
        $jobs += [pscustomobject]@{ Key = [string]$it.Key; PS = $ps; Handle = $ps.BeginInvoke(); Done = $false }
    }
    @{ Pool = $pool; Jobs = $jobs }
}

# Finished assessments since the last call: @{ Key; Result }. $Task.AllDone is set when every one has finished (the pool is then released).
function Receive-CleanupAnalysis($Task) {
    $out = @()
    foreach ($j in @($Task.Jobs)) {
        if ($j.Done -or -not $j.Handle.IsCompleted) { continue }
        $j.Done = $true; $r = $null
        try { $r = @($j.PS.EndInvoke($j.Handle) | Where-Object { $_ -and $_.PSObject.Properties['Verdict'] } | Select-Object -Last 1)[0] } catch { $r = $null; $msg = $_.Exception.Message }
        if (-not $r) { $r = [pscustomobject]@{ Path = $j.Key; Name = (Split-Path -Leaf $j.Key); Verdict = 'Blocked'; Summary = 'The check did not finish.'; Blockers = @('The check did not finish.'); Warnings = @(); Checks = @(); Evidence = [string]$msg; SizeBytes = $null; FileCount = $null; Top = @(); LastUsed = $null; Remote = ''; RemoteName = ''; DeleteCommand = ''; CloneCommand = ''; Links = 0; Allowed = $false } }
        try { $j.PS.Dispose() } catch { }
        $out += [pscustomobject]@{ Key = $j.Key; Result = $r }
    }
    $Task.AllDone = -not @($Task.Jobs | Where-Object { -not $_.Done }).Count
    if ($Task.AllDone -and $Task.Pool) { try { $Task.Pool.Close(); $Task.Pool.Dispose() } catch { }; $Task.Pool = $null }
    $out
}

function Stop-CleanupAnalysis($Task) {
    if (-not $Task) { return }
    # Asynchronous, so closing the window never waits for a git call that is still running (they stop on their own within their timeout).
    foreach ($j in @($Task.Jobs)) { if (-not $j.Done) { try { [void]$j.PS.BeginStop($null, $null) } catch { } } }
    if ($Task.Pool) { try { [void]$Task.Pool.BeginClose($null, $null) } catch { }; $Task.Pool = $null }
}

# ---------------------------------------------------------------- remote audit (Settings > Remote audit...)
# What is waiting on each project's GitHub remote: open pull requests and issues, and which of them need YOU (a review was requested of you,
# your own pull request has changes requested, conflicts or failing checks, an issue is assigned to you). Read-only: it only runs `gh ... list`.
# Runs on demand (the window, -RemoteScan), never at startup. Runs on a runspace pool, so every function it calls must be in $fns of Start-RemoteAudit.
function Get-RemoteAuditInfo([string]$RemoteUrl, [string]$Me) {
    $o = [pscustomobject]@{ Status = 'ok'; Error = ''; Repo = ''; Host = ''; OpenPRs = 0; OpenIssues = 0; Capped = $false; ReviewRequested = 0; MyPRsToFix = 0; AssignedIssues = 0; OldestDays = $null; Items = @() }
    $web = ConvertTo-RemoteWebUrl $RemoteUrl
    $m = $null; if ($web) { $m = [regex]::Match($web, '^https://([^/]+)/([^/]+)/([^/]+)$') }
    if (-not $m -or -not $m.Success -or $m.Groups[1].Value -match 'gitlab|azure|visualstudio|bitbucket') {
        $o.Status = 'other'; $o.Error = 'Not a GitHub remote (only GitHub is checked).'; return $o
    }
    $h = $m.Groups[1].Value; $repo = $m.Groups[2].Value + '/' + $m.Groups[3].Value; $o.Repo = $repo; $o.Host = $h
    $target = $(if ($h -ieq 'github.com') { $repo } else { "$h/$repo" })
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { $o.Status = 'error'; $o.Error = 'The GitHub CLI (gh) is not installed.'; return $o }
    $env:GH_PROMPT_DISABLED = '1'; $env:NO_COLOR = '1'
    $age = { param($v) $d = $null; if ($v -is [datetime]) { $d = $v.ToUniversalTime() } elseif ($v) { try { $d = [datetime]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) } catch { } }; if ($d) { [int][Math]::Max(0, [Math]::Floor(([datetime]::UtcNow - $d).TotalDays)) } else { $null } }
    $run = {
        param($kind, $fields)
        $out = @(& gh $kind list -R $target --state open --limit 100 --json $fields 2>&1)
        if ($LASTEXITCODE -ne 0) { return @{ Error = ((@($out | ForEach-Object { [string]$_ }) -join ' ').Trim()) } }
        $txt = (@($out | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ }) -join "`n").Trim()
        $j = $null; if ($txt) { $j = ConvertFrom-Json $txt }
        @{ Data = @($j) }
    }
    $items = @(); $days = @()
    $r = & $run 'pr' 'number,title,author,reviewRequests,isDraft,mergeable,reviewDecision,statusCheckRollup,updatedAt,url'
    if ($r.Error) { $o.Status = 'error'; $o.Error = $r.Error; return $o }
    $prs = @($r.Data | Where-Object { $_ })
    $o.OpenPRs = $prs.Count; if ($prs.Count -ge 100) { $o.Capped = $true }
    foreach ($p in $prs) {
        $mine = [bool]($Me -and $p.author -and ([string]$p.author.login -ieq $Me))
        $asked = [bool]($Me -and @($p.reviewRequests | Where-Object { $_ -and ([string]$_.login -ieq $Me) }).Count)
        $why = @(); $attn = $false
        if ($asked) { $why += 'review requested of you'; $attn = $true; $o.ReviewRequested++ }
        if ($mine) {
            $fix = @()
            if ([string]$p.reviewDecision -eq 'CHANGES_REQUESTED') { $fix += 'changes requested' }
            if ([string]$p.mergeable -eq 'CONFLICTING') { $fix += 'merge conflicts' }
            if (@($p.statusCheckRollup | Where-Object { $_ -and (([string]$_.conclusion -in 'FAILURE', 'TIMED_OUT', 'STARTUP_FAILURE') -or ([string]$_.state -in 'FAILURE', 'ERROR')) }).Count) { $fix += 'checks failing' }
            if ($fix.Count) { $why += ('yours: ' + ($fix -join ', ')); $attn = $true; $o.MyPRsToFix++ }
            elseif ([string]$p.reviewDecision -eq 'APPROVED') { $why += 'yours: approved' }
            else { $why += 'yours' }
        }
        if ($p.isDraft) { $why += 'draft' }
        $d = & $age $p.updatedAt; if ($null -ne $d) { $days += $d }
        $items += [pscustomobject]@{ Kind = 'PR'; Number = [int]$p.number; Title = [string]$p.title; Why = ($why -join '; '); Attention = $attn; Days = $d; Url = [string]$p.url }
    }
    $r = & $run 'issue' 'number,title,author,assignees,updatedAt,url'
    if ($r.Error) { if ($r.Error -notmatch 'disabled issues') { $o.Error = 'Issues: ' + $r.Error } }
    else {
        $iss = @($r.Data | Where-Object { $_ })
        $o.OpenIssues = $iss.Count; if ($iss.Count -ge 100) { $o.Capped = $true }
        foreach ($i in $iss) {
            $asg = [bool]($Me -and @($i.assignees | Where-Object { $_ -and ([string]$_.login -ieq $Me) }).Count)
            if ($asg) { $o.AssignedIssues++ }
            $d = & $age $i.updatedAt; if ($null -ne $d) { $days += $d }
            $items += [pscustomobject]@{ Kind = 'Issue'; Number = [int]$i.number; Title = [string]$i.title; Why = $(if ($asg) { 'assigned to you' } else { '' }); Attention = $asg; Days = $d; Url = [string]$i.url }
        }
    }
    if ($days.Count) { $o.OldestDays = [int](($days | Measure-Object -Maximum).Maximum) }
    $o.Items = @($items | Sort-Object @{ Expression = { -not $_.Attention } }, Kind, @{ Expression = { -[int]$_.Number } })
    $o
}

function Get-GitHubMe { $env:GH_PROMPT_DISABLED = '1'; try { $m = [string](& gh api user --jq .login 2>$null); if ($LASTEXITCODE -eq 0) { return $m.Trim() } } catch { }; '' }

# Items are @{ Key; RemoteUrl }. Asks gh who you are once, then checks every remote on a small pool; poll Receive-RemoteAudit from a timer.
function Start-RemoteAudit($Items, [int]$PoolSize = 4) {
    $fns = 'ConvertTo-RemoteWebUrl', 'Get-RemoteAuditInfo', 'Get-GitHubMe'
    $defs = ($fns | ForEach-Object { "function $_ {`n" + (Get-Item "function:$_").ScriptBlock.ToString() + "`n}" }) -join "`n"
    $pool = [runspacefactory]::CreateRunspacePool(1, [Math]::Max(1, $PoolSize)); $pool.Open()
    $meCode = [scriptblock]::Create($defs + "`n" + 'Get-GitHubMe')
    $mePs = [powershell]::Create(); $mePs.RunspacePool = $pool; [void]$mePs.AddScript($meCode.ToString())
    @{ Pool = $pool; Defs = $defs; Queue = @($Items); Jobs = @(); MePS = $mePs; MeHandle = $mePs.BeginInvoke(); Me = ''; Clock = [System.Diagnostics.Stopwatch]::StartNew(); AllDone = $false }
}

# Finished checks since the last call: @{ Key; Result }. $Task.AllDone is set when every one has finished (the pool is then released).
function Receive-RemoteAudit($Task) {
    if ($Task.MePS -and ($Task.MeHandle.IsCompleted -or $Task.Clock.Elapsed.TotalSeconds -gt 25)) {
        if ($Task.MeHandle.IsCompleted) { try { $Task.Me = [string](@($Task.MePS.EndInvoke($Task.MeHandle))[0]) } catch { $Task.Me = '' } }
        try { $Task.MePS.Dispose() } catch { }; $Task.MePS = $null
        $body = [scriptblock]::Create('param($u, $me)' + "`n" + $Task.Defs + "`n" + 'Get-RemoteAuditInfo $u $me')
        foreach ($it in @($Task.Queue)) {
            $ps = [powershell]::Create(); $ps.RunspacePool = $Task.Pool
            [void]$ps.AddScript($body.ToString()).AddArgument([string]$it.RemoteUrl).AddArgument([string]$Task.Me)
            $Task.Jobs += [pscustomobject]@{ Key = [string]$it.Key; PS = $ps; Handle = $ps.BeginInvoke(); Done = $false }
        }
        $Task.Queue = @()
    }
    $out = @()
    foreach ($j in @($Task.Jobs)) {
        if ($j.Done -or -not $j.Handle.IsCompleted) { continue }
        $j.Done = $true; $r = $null
        try { $r = @($j.PS.EndInvoke($j.Handle) | Where-Object { $_ -and $_.PSObject.Properties['OpenPRs'] } | Select-Object -Last 1)[0] } catch { $r = $null }
        if (-not $r) { $r = [pscustomobject]@{ Status = 'error'; Error = 'The check did not finish.'; Repo = ''; Host = ''; OpenPRs = 0; OpenIssues = 0; Capped = $false; ReviewRequested = 0; MyPRsToFix = 0; AssignedIssues = 0; OldestDays = $null; Items = @() } }
        try { $j.PS.Dispose() } catch { }
        Add-Member -InputObject $r -NotePropertyName Verdict -NotePropertyValue (Get-RemoteAuditVerdict $r) -Force
        $out += [pscustomobject]@{ Key = $j.Key; Result = $r }
    }
    $Task.AllDone = (-not $Task.MePS) -and (-not @($Task.Jobs | Where-Object { -not $_.Done }).Count)
    if ($Task.AllDone -and $Task.Pool) { try { $Task.Pool.Close(); $Task.Pool.Dispose() } catch { }; $Task.Pool = $null }
    $out
}

function Stop-RemoteAudit($Task) {
    if (-not $Task) { return }
    foreach ($j in @($Task.Jobs)) { if (-not $j.Done) { try { [void]$j.PS.BeginStop($null, $null) } catch { } } }
    if ($Task.MePS) { try { [void]$Task.MePS.BeginStop($null, $null) } catch { } }
    if ($Task.Pool) { try { [void]$Task.Pool.BeginClose($null, $null) } catch { }; $Task.Pool = $null }
}

# One word per project for the audit list and -RemoteScan.
function Get-RemoteAuditVerdict($R) {
    if ($R.Status -eq 'other') { return 'Not on GitHub' }
    if ($R.Status -eq 'error') { return 'Cannot read' }
    if ($R.ReviewRequested -gt 0 -or $R.MyPRsToFix -gt 0 -or $R.AssignedIssues -gt 0) { return 'Needs attention' }
    if ($R.OpenPRs -gt 0 -or $R.OpenIssues -gt 0) { return 'Open items' }
    'Quiet'
}

# Starts the deletion in its own process (so nothing in the picker waits for it). Returns @{ Proc; Err }. Only call it for a folder whose
# Get-CleanupAssessment said Safe/Review a moment ago.
function Start-CleanupDelete([string]$Path) {
    # Last line of defence, whatever the caller checked: never a drive root, the profile, a link, a missing folder or a path cmd would expand.
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    if ($full.Length -le 3 -or $full -ieq $env:USERPROFILE.TrimEnd('\') -or $full -match '%' -or -not (Test-Path -LiteralPath $full -PathType Container)) { throw "Refusing to delete '$Path'." }
    if ((Get-Item -LiteralPath $full -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw "Refusing to delete '$Path': it is a link." }
    $c = Get-CleanupDeleteCommand $full
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $c.File; $psi.Arguments = $c.Arguments; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    @{ Proc = $p; Out = $p.StandardOutput.ReadToEndAsync(); Err = $p.StandardError.ReadToEndAsync() }
}

# Cheap first look (no git calls) at which rows are worth assessing: a git repo with a remote, clean, nothing ahead of its upstream, not open, idle for $Days.
function Test-CleanupCandidate($Row, [int]$Days, [string[]]$OpenNames) {
    if (-not $Row.IsGit -or -not $Row.RemoteUrl) { return $false }
    if ($Row.Dirty -eq $true -or ($Row.Ahead -gt 0)) { return $false }
    if (@($OpenNames) -contains $Row.Name) { return $false }
    if (-not $Row.LastActiveDt) { return $false }
    (((Get-Date) - $Row.LastActiveDt).TotalDays -ge $Days)
}

# Parameters shared by every assessment of one scan.
function New-CleanupArgs($Row, [hashtable]$O) {
    @{ Dir = [string]$Row.Path; AllowedParents = @($O.Parents); AllowedFolders = @($O.Folders); AppPaths = @($O.AppPaths); IsOpen = [bool](@($O.Open) -contains $Row.Name)
       RefIndex = $O.RefIndex; LastActive = $Row.LastActiveDt; Online = [bool]$O.Online; Fetch = [bool]$O.Fetch; Measure = [bool]$O.Measure; ProbeLock = [bool]$O.ProbeLock
       ArchivedTo = $(if ($O.Archives -and $O.Archives.ContainsKey([string]$Row.Path)) { [string]$O.Archives[[string]$Row.Path].Zip } else { '' }); ArchiveBytes = $(if ($O.Archives -and $O.Archives.ContainsKey([string]$Row.Path)) { [long]$O.Archives[[string]$Row.Path].Bytes } else { [long]0 }) }
}
