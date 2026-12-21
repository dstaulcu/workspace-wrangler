# Git: reading repository state without spawning git where possible, the hardened git runner, the picker Git menu (init, remotes, push, rename master).
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

# ---------------------------------------------------------------- discovery helpers
# The commit hash HEAD points at, read straight from the .git folder (no process). $null when it cannot be told (worktree/submodule .git file,
# unborn branch, newer ref storage): callers then ask git.
function Get-GitHeadSha([string]$Dir) {
    try {
        $g = Join-Path $Dir '.git'
        if (-not (Test-Path -LiteralPath $g -PathType Container)) { return $null }
        $h = [IO.File]::ReadAllText((Join-Path $g 'HEAD')).Trim()
        if ($h -match '^[0-9a-f]{40,64}$') { return $h }
        if ($h -notmatch '^ref:\s*(\S+)$') { return $null }
        $ref = $Matches[1]
        $rf = Join-Path $g ($ref -replace '/', '\')
        if (Test-Path -LiteralPath $rf -PathType Leaf) { $s = [IO.File]::ReadAllText($rf).Trim(); if ($s -match '^[0-9a-f]{40,64}$') { return $s } }
        $pr = Join-Path $g 'packed-refs'
        if (Test-Path -LiteralPath $pr -PathType Leaf) { foreach ($l in [IO.File]::ReadAllLines($pr)) { if ($l -match '^([0-9a-f]{40,64}) (\S+)$' -and $Matches[2] -eq $ref) { return $Matches[1] } } }
    } catch { }
    $null
}

# Commit time by commit hash never changes, so it is remembered (facts-cache.json in the settings folder, loaded once at startup into a
# process-wide dictionary every runspace can see). The picker then needs no `git log` for a repo whose HEAD has not moved.
function Get-LaCache { [AppDomain]::CurrentDomain.GetData('wo.lacache') }

function Initialize-LaCache([string]$Path) {
    $d = New-Object 'System.Collections.Concurrent.ConcurrentDictionary[string,long]'
    try { if (Test-Path -LiteralPath $Path) { foreach ($p in (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).PSObject.Properties) { $d[$p.Name] = [long]$p.Value } } } catch { }
    [AppDomain]::CurrentDomain.SetData('wo.lacache', $d); [AppDomain]::CurrentDomain.SetData('wo.lacache.path', $Path); [AppDomain]::CurrentDomain.SetData('wo.lacache.saved', $d.Count)
}

function Save-LaCache {
    try {
        $d = Get-LaCache; $path = [string][AppDomain]::CurrentDomain.GetData('wo.lacache.path')
        if (-not $d -or -not $path -or $d.Count -eq [int][AppDomain]::CurrentDomain.GetData('wo.lacache.saved')) { return }
        if ($d.Count -gt 20000) { $d.Clear() }
        $o = [ordered]@{}; foreach ($k in $d.Keys) { $o[$k] = $d[$k] }
        $tmp = $path + '.tmp'; [IO.File]::WriteAllText($tmp, ($o | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $path -Force
        [AppDomain]::CurrentDomain.SetData('wo.lacache.saved', $d.Count)
    } catch { }
}

function Get-LastActive([string]$Dir) {
    # Git repos: latest commit time; falls through to file times if git is missing or no commits.
    if (Test-Path -LiteralPath (Join-Path $Dir '.git')) {
        try {
            $cache = Get-LaCache; $sha = Get-GitHeadSha $Dir
            $hit = [long]0
            if ($cache -and $sha -and $cache.TryGetValue($sha, [ref]$hit)) { return [DateTimeOffset]::FromUnixTimeSeconds($hit).LocalDateTime }
            $ts = & git -c core.fsmonitor=false -C $Dir log -1 --format=%ct 2>$null
            if ($LASTEXITCODE -eq 0 -and $ts -match '^\d+$') {
                if ($cache -and $sha) { $cache[$sha] = [long]$ts }
                return [DateTimeOffset]::FromUnixTimeSeconds([long]$ts).LocalDateTime
            }
        } catch { }
    }
    # Otherwise newest file LastWriteTime, skipping noise dirs; depth and file count capped.
    $newest = (Get-Item -LiteralPath $Dir).LastWriteTime
    $count = 0
    $stack = New-Object System.Collections.Stack
    $stack.Push(@{ P = $Dir; D = 0 })
    while ($stack.Count -gt 0 -and $count -lt $MaxScanFiles) {
        $e = $stack.Pop(); $d = $e.P; $depth = [int]$e.D
        try { $items = Get-ChildItem -LiteralPath $d -Force -ErrorAction Stop } catch { continue }
        foreach ($i in $items) {
            if ($i.PSIsContainer) {
                if ($NoiseDirs -notcontains $i.Name -and $depth -lt $MaxScanDepth) { $stack.Push(@{ P = $i.FullName; D = $depth + 1 }) }
            } else {
                $count++
                if ($i.LastWriteTime -gt $newest) { $newest = $i.LastWriteTime }
            }
        }
    }
    return $newest
}

# Normalize a git remote (https, ssh://, git://, scp-style) to a browsable https://<host>/<path> URL
# (GitHub, GitLab, Bitbucket, Azure DevOps, self-hosted...). $null for local-path / unparseable remotes.
function ConvertTo-RemoteWebUrl([string]$Remote) {
    $r = $Remote.Trim()
    # Azure DevOps ssh (git@ssh.dev.azure.com:v3/org/project/repo) maps to dev.azure.com/org/project/_git/repo.
    if ($r -match '^(?:ssh://)?(?:[^@/\s]+@)?ssh\.dev\.azure\.com[:/]v3/([^/]+)/([^/]+)/([^/\s]+?)(?:\.git)?/?$') { return "https://dev.azure.com/$($Matches[1])/$($Matches[2])/_git/$($Matches[3])" }
    if ($r -match '^https?://(?:[^@/]+@)?([^/\s]+)/(.+?)(?:\.git)?/?$') { $h = $Matches[1]; $p = $Matches[2] }
    elseif ($r -match '^(?:ssh|git)://(?:[^@/]+@)?([^/:\s]+)(?::\d+)?/(.+?)(?:\.git)?/?$') { $h = $Matches[1]; $p = $Matches[2] }
    elseif ($r -match '^(?:[^@/\s]+@)?([^/:\s]+):(?!//)(.+?)(?:\.git)?/?$' -and $r -notmatch '^[A-Za-z]:[\\/]') { $h = $Matches[1]; $p = $Matches[2] }
    else { return $null }
    return "https://$h/$($p.TrimStart('/'))"
}

# Remote URLs and origin's default branch read from the .git folder (no process). $null when that is not safe (the .git is a file, the config
# uses includes or quoted values): the caller then asks git, which gives the same answer.
function Get-GitFastInfo([string]$Dir) {
    try {
        $g = Join-Path $Dir '.git'
        if (-not (Test-Path -LiteralPath $g -PathType Container)) { return $null }
        $cfg = Join-Path $g 'config'
        $text = [IO.File]::ReadAllText($cfg)
        if ($text -match '(?im)^\s*\[(include|includeIf)\b') { return $null }
        $remotes = @(); $cur = $null
        foreach ($l in ($text -split "`n")) {
            if ($l -match '^\s*\[') { $cur = $(if ($l -match '^\s*\[remote\s+"([^"]+)"\]\s*(?:[#;].*)?$') { $Matches[1] } else { $null }); continue }
            if ($cur -and $l -match '^\s*url\s*=\s*(.+?)\s*$') { if ($Matches[1].StartsWith('"')) { return $null }; $remotes += [pscustomobject]@{ Name = $cur; Url = $Matches[1] } }
        }
        $oh = ''
        $hf = Join-Path $g 'refs\remotes\origin\HEAD'
        if (Test-Path -LiteralPath $hf -PathType Leaf) { if (([IO.File]::ReadAllText($hf).Trim()) -match '^ref:\s*refs/remotes/origin/(\S+)$') { $oh = $Matches[1] } }
        [pscustomobject]@{ OriginHead = $oh; Remotes = $remotes }
    } catch { $null }
}

function Get-GitInfo([string]$Dir, [switch]$NoFast) {
    if (-not (Test-Path -LiteralPath (Join-Path $Dir '.git'))) { return $null }
    $branch = ''; $dirty = $null; $url = $null; $originHead = ''; $ahead = $null; $behind = $null; $hasUp = $false
    try {
        # One call for branch + dirty state (porcelain v2: "# branch.head <name>" header, then one line per change).
        $st = @(& git -c core.fsmonitor=false -C $Dir status --porcelain=v2 --branch 2>$null)
        if ($LASTEXITCODE -eq 0) {
            $bl = $st | Where-Object { $_ -like '# branch.head *' } | Select-Object -First 1
            if ($bl) { $b = ([string]$bl).Substring(14).Trim(); if ($b -ne '(detached)') { $branch = $b } }
            # "# branch.ab +<ahead> -<behind>" is only printed when the branch tracks an upstream (as last fetched; no network).
            $ab = $st | Where-Object { $_ -like '# branch.ab *' } | Select-Object -First 1
            if ($ab -and ([string]$ab) -match '^# branch\.ab \+(\d+) -(\d+)') { $hasUp = $true; $ahead = [int]$Matches[1]; $behind = [int]$Matches[2] }
            $dirty = [bool]($st | Where-Object { $_ -and -not ([string]$_).StartsWith('#') } | Select-Object -First 1)
        }
        $fast = $(if ($NoFast) { $null } else { Get-GitFastInfo $Dir })
        $remotes = @()
        if ($fast) { $originHead = $fast.OriginHead; $remotes = @($fast.Remotes) }
        else {
            $oh = "$(& git -c core.fsmonitor=false -C $Dir symbolic-ref --short refs/remotes/origin/HEAD 2>$null)".Trim()   # what this clone last learned origin's default branch is (a local ref, no network)
            if ($oh -like 'origin/*') { $originHead = $oh.Substring(7) }
            # One call for every remote URL. Prefer "origin"; otherwise the first remote with a browsable URL.
            foreach ($l in @(& git -c core.fsmonitor=false -C $Dir config --get-regexp '^remote\..+\.url$' 2>$null)) {
                if ("$l" -match '^remote\.(.+)\.url\s+(.+)$') { $remotes += [pscustomobject]@{ Name = $Matches[1]; Url = $Matches[2].Trim() } }
            }
        }
        $ordered = @($remotes | Where-Object { $_.Name -eq 'origin' }) + @($remotes | Where-Object { $_.Name -ne 'origin' })
        foreach ($r in $ordered) {
            $u = ConvertTo-RemoteWebUrl ([string]$r.Url)
            if ($u) { $url = $u; break }
        }
    } catch { }
    [pscustomobject]@{ Branch = $branch; Dirty = $dirty; RemoteUrl = $url; OriginHead = $originHead; HasUpstream = $hasUp; Ahead = $ahead; Behind = $behind }
}

# Last-active time and git info for many projects at once. Each project costs one or two git processes (or a
# file walk), so they run on a small runspace pool instead of one after another. Returns @{ <path> = @{ La; Gi } }.
function Get-ProjectFacts($Dirs, [bool]$Scan, [bool]$Git) {
    $facts = @{}
    if (-not $Scan -and -not $Git) { return $facts }
    $fns = 'ConvertTo-RemoteWebUrl', 'Get-GitInfo', 'Get-GitFastInfo', 'Get-GitHeadSha', 'Get-LaCache', 'Get-LastActive'
    $defs = ($fns | ForEach-Object { "function $_ {`n" + (Get-Item "function:$_").ScriptBlock.ToString() + "`n}" }) -join "`n"
    $job = [scriptblock]::Create('param($dir, $scan, $git, $noise, $maxFiles, $maxDepth)' + "`n" + '$NoiseDirs = $noise; $MaxScanFiles = $maxFiles; $MaxScanDepth = $maxDepth' + "`n" + $defs + "`n" + @'
$r = @{ La = $null; Gi = $null }
if ($scan) { try { $r.La = Get-LastActive $dir } catch { } }
if ($git)  { try { $r.Gi = Get-GitInfo $dir } catch { } }
$r
'@)
    $size = [Math]::Max(2, [Math]::Min(8, [Environment]::ProcessorCount))
    $pool = [runspacefactory]::CreateRunspacePool(1, $size)
    $pool.Open()
    $jobs = @()
    try {
        foreach ($d in $Dirs) {
            $ps = [powershell]::Create(); $ps.RunspacePool = $pool
            [void]$ps.AddScript($job.ToString()).AddArgument($d.FullName).AddArgument($Scan).AddArgument($Git).AddArgument($NoiseDirs).AddArgument($MaxScanFiles).AddArgument($MaxScanDepth)
            $jobs += [pscustomobject]@{ Path = $d.FullName; PS = $ps; Handle = $ps.BeginInvoke() }
        }
        foreach ($j in $jobs) {
            # Keep the startup splash responsive while the scan runs (no-op without a splash).
            while ($script:Splash -and -not $j.Handle.IsCompleted) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 30 }
            try { $out = @($j.PS.EndInvoke($j.Handle)); if ($out.Count) { $facts[$j.Path] = $out[-1] } } catch { Write-AppLog "refresh: a project check failed: $_" }
            $j.PS.Dispose()
        }
    } finally { $pool.Close(); $pool.Dispose() }
    Save-LaCache
    $facts
}

# ---------------------------------------------------------------- GitOps actions (picker Git menu)
# These are the only things that change a project, and only when the picker user explicitly asks
# (a confirmation for Initialize, the create dialog for New remote). -DryRun reports instead of running.
function Test-GitHasCommits([string]$Dir) {
    try { & git -c core.fsmonitor=false -C $Dir rev-parse --verify --quiet HEAD 2>$null | Out-Null; return ($LASTEXITCODE -eq 0) } catch { return $false }
}

# GitHub accounts the gh user can create repositories under: their own login, then their organizations.
function Get-GitHubLogin {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { return '' }
    try { $me = [string](& gh api user --jq .login 2>$null); if ($LASTEXITCODE -eq 0) { return $me.Trim() } } catch { }
    ''
}

function Get-GitHubOwners {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { return @() }
    $owners = @()
    try {
        $me = [string](& gh api user --jq .login 2>$null)
        if ($LASTEXITCODE -eq 0 -and $me.Trim()) { $owners += $me.Trim() }
        $orgs = @(& gh api user/orgs --paginate --jq '.[].login' 2>$null)
        if ($LASTEXITCODE -eq 0) { $owners += @($orgs | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ }) }
    } catch { Write-AppLog "could not list GitHub owners: $_" }
    @($owners | Select-Object -Unique)
}

# GitHub repository names allow letters, digits, '.', '-' and '_'; anything else in a folder name becomes '-'.
function ConvertTo-RepoName([string]$Name) { (($Name -replace '[^A-Za-z0-9._-]', '-') -replace '-{2,}', '-').Trim('-') }

# Configured targets (config `gitOpsTargets`): a string is a GitHub organization; an object is { provider, owner, host }.
function Get-GitTargets {
    $out = @()
    foreach ($t in @($cfg.gitOpsTargets)) {
        if ($null -eq $t -or "$t" -eq '') { continue }
        if ($t -is [string]) { $out += [pscustomobject]@{ Provider = 'github'; Owner = $t; Host = '' }; continue }
        $pv = ([string]$t.provider).ToLowerInvariant(); if (-not $pv) { $pv = 'github' }
        if (-not $GitProviders.ContainsKey($pv)) { continue }
        $out += [pscustomobject]@{ Provider = $pv; Owner = [string]$t.owner; Host = [string]$t.host }
    }
    $out
}

# After a CLI created the repository: make sure 'origin' points at it, and optionally push. Returns $null or an error line.
function Set-OriginAndPush([string]$Dir, [string]$Url, [bool]$Push) {
    if (-not [string](& git -c core.fsmonitor=false -C $Dir remote get-url origin 2>$null)) {
        $o = (& git -c core.fsmonitor=false -C $Dir remote add origin $Url 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { return "The repository was created, but adding it as origin failed: $o" }
    }
    if ($Push) {
        $o = (& git -c core.fsmonitor=false -C $Dir push -u origin HEAD 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { return "The repository was created and added as origin, but the push failed: $(($o -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1))" }
    }
    $null
}

# After origin is added: if the current branch has no upstream, point it at origin/<branch> in the config. Works before the first commit (nothing is
# fetched or pushed), so a later plain `git pull` / `git push` just works. Returns the branch name when it set one, else ''.
function Set-UpstreamIfMissing([string]$Dir) {
    $b = "$(& git -c core.fsmonitor=false -C $Dir symbolic-ref --short HEAD 2>$null)".Trim()
    if (-not $b) { return '' }
    if ("$(& git -c core.fsmonitor=false -C $Dir config --get "branch.$b.remote" 2>$null)".Trim()) { return '' }
    & git -c core.fsmonitor=false -C $Dir config "branch.$b.remote" origin 2>$null
    if ($LASTEXITCODE -ne 0) { return '' }
    & git -c core.fsmonitor=false -C $Dir config "branch.$b.merge" "refs/heads/$b" 2>$null
    if ($LASTEXITCODE -ne 0) { return '' }
    $b
}

# What "Rename branch to main" would do in $Dir (used for the confirmation text and the action itself).
function Get-RenameMainPlan([string]$Dir) {
    $p = [pscustomobject]@{ Ok = $false; Message = ''; Cur = ''; HasCommits = $false; Origin = ''; Commands = @() }
    if (-not (Test-Path -LiteralPath (Join-Path $Dir '.git'))) { $p.Message = 'This folder is not a git repository.'; return $p }
    $p.Cur = "$(& git -c core.fsmonitor=false -C $Dir symbolic-ref --short HEAD 2>$null)".Trim()
    if (-not $p.Cur) { $p.Message = 'HEAD is detached; check out a branch first.'; return $p }
    if ($p.Cur -eq 'main') { $p.Message = "The current branch is already 'main'."; return $p }
    & git -c core.fsmonitor=false -C $Dir show-ref --verify --quiet refs/heads/main 2>$null
    if ($LASTEXITCODE -eq 0) { $p.Message = "A branch named 'main' already exists in this repository; nothing was changed."; return $p }
    & git -c core.fsmonitor=false -C $Dir rev-parse --verify --quiet HEAD 2>$null | Out-Null
    $p.HasCommits = ($LASTEXITCODE -eq 0)
    $p.Origin = "$(& git -c core.fsmonitor=false -C $Dir remote get-url origin 2>$null)".Trim()
    if ($p.Origin) {
        # The host owns its default branch, so a local-only rename is safe only while origin has no branches yet.
        $heads = @(& git -c core.fsmonitor=false -C $Dir ls-remote --heads origin 2>&1 | ForEach-Object { "$_" })
        if ($LASTEXITCODE -ne 0) { $p.Message = "origin could not be reached, so I cannot tell whether it already has branches; nothing was changed. If it does, rename the branch on the host first (see below)."; $p.Message += "`n`nOn the host (GitHub: Settings > Branches > rename), then here:`n  git fetch origin --prune`n  git branch -m $($p.Cur) main`n  git branch -u origin/main main`n  git remote set-head origin -a"; return $p }
        $names = @($heads | Where-Object { $_ -match 'refs/heads/(.+)$' } | ForEach-Object { ($_ -replace '^.*refs/heads/', '').Trim() })
        if ($names.Count) {
            $p.Message = "origin already has branch(es): $($names -join ', '). Renaming only your local branch would split the history, so nothing was changed.`n`nRename it on the host instead (GitHub: Settings > Branches > rename; this also retargets open pull requests), then here:`n  git fetch origin --prune`n  git branch -m $($p.Cur) main`n  git branch -u origin/main main`n  git remote set-head origin -a"
            return $p
        }
    }
    if ($p.HasCommits) { $p.Commands += "git branch -m $($p.Cur) main" } else { $p.Commands += 'git symbolic-ref HEAD refs/heads/main   (no commits yet, so only the branch name is changed)' }
    $p.Ok = $true; $p
}

# What "Push current branch to origin" would do in $Dir (confirmation text and the action itself). Reads local state only.
function Get-PushPlan([string]$Dir) {
    $p = [pscustomobject]@{ Ok = $false; Message = ''; Branch = ''; Origin = ''; Count = 0; HasUpstream = $false; Command = '' }
    if (-not (Test-Path -LiteralPath (Join-Path $Dir '.git'))) { $p.Message = 'This folder is not a git repository.'; return $p }
    $p.Origin = "$(& git -c core.fsmonitor=false -C $Dir remote get-url origin 2>$null)".Trim()
    if (-not $p.Origin) { $p.Message = "This project has no remote named 'origin'. Use Git > Create remote repository or Add existing remote URL first."; return $p }
    $p.Branch = "$(& git -c core.fsmonitor=false -C $Dir symbolic-ref --short HEAD 2>$null)".Trim()
    if (-not $p.Branch) { $p.Message = 'HEAD is detached; check out a branch first.'; return $p }
    & git -c core.fsmonitor=false -C $Dir rev-parse --verify --quiet HEAD 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { $p.Message = 'There is nothing to push yet: this repository has no commits.'; return $p }
    $up = "$(& git -c core.fsmonitor=false -C $Dir rev-parse --abbrev-ref '@{u}' 2>$null)".Trim()
    if ($LASTEXITCODE -eq 0 -and $up) {
        $p.HasUpstream = $true
        $p.Count = [int]("$(& git -c core.fsmonitor=false -C $Dir rev-list --count '@{u}..HEAD' 2>$null)".Trim())
        if ($p.Count -eq 0) { $p.Message = "Nothing to push: '$($p.Branch)' has no commits that $up does not already have (as far as this clone knows; it does not fetch)."; return $p }
        $p.Command = 'git push'
    } else {
        $p.Count = [int]("$(& git -c core.fsmonitor=false -C $Dir rev-list --count HEAD 2>$null)".Trim())
        $p.Command = "git push -u origin $($p.Branch)"
    }
    $p.Ok = $true; $p
}

function Invoke-GitOp([string]$Op, [string]$Dir, $Opts) {
    $r = [pscustomobject]@{ Ok = $false; Message = '' }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { $r.Message = 'git was not found on PATH.'; return $r }
    $isGit = Test-Path -LiteralPath (Join-Path $Dir '.git')
    switch ($Op) {
        'init' {
            if ($isGit) { $r.Message = "$Dir is already a git repository."; return $r }
            # New repositories start on "main" (config defaultBranch). Git's own init.defaultBranch is deliberately ignored: a machine-wide
            # git config (e.g. Git for Windows' system gitconfig) often still says "master", which is what this setting exists to override.
            $userBranch = ''
            $branch = ([string]$cfg.defaultBranch).Trim(); if (-not $branch) { $branch = 'main' }
            & git check-ref-format --branch $branch 2>$null | Out-Null; if ($LASTEXITCODE -ne 0) { $branch = 'main' }
            if ($DryRun) { $r.Message = $(if ($userBranch) { "Dry run: would run 'git init' in $Dir (branch $userBranch, from your git config)." } else { "Dry run: would run 'git init -b $branch' in $Dir." }); return $r }
            if ($userBranch) { $out = (& git -c core.fsmonitor=false -C $Dir init 2>&1 | ForEach-Object { "$_" } | Out-String).Trim(); $used = $userBranch }
            else {
                $out = (& git -c core.fsmonitor=false -C $Dir init -b $branch 2>&1 | ForEach-Object { "$_" } | Out-String).Trim(); $used = $branch
                if ($LASTEXITCODE -ne 0) {   # git older than 2.28 has no -b: plain init, then point the empty repository's HEAD at the branch
                    $out = (& git -c core.fsmonitor=false -C $Dir init 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
                    if ($LASTEXITCODE -eq 0) { & git -c core.fsmonitor=false -C $Dir symbolic-ref HEAD "refs/heads/$branch" 2>$null }
                }
            }
            if ($LASTEXITCODE -ne 0) { $r.Message = "git init failed: $out"; return $r }
            $r.Ok = $true; $r.Message = "Initialized a local git repository in $Dir (branch $used)."
        }
        'remote' {
            $prov = ([string]$Opts.Provider).ToLowerInvariant(); if (-not $prov) { $prov = 'github' }
            if ($prov -ne 'url') {
                if (-not $GitProviders.ContainsKey($prov)) { $r.Message = "Unknown provider: $prov"; return $r }
                $P = $GitProviders[$prov]
                if (-not (Get-Command $P.Cli -ErrorAction SilentlyContinue)) { $r.Message = "$($P.Label) CLI ($($P.Cli)) was not found. $($P.Install)"; return $r }
            }
            if ($isGit -and [string](& git -c core.fsmonitor=false -C $Dir remote get-url origin 2>$null)) { $r.Message = "This project already has a remote named 'origin'."; return $r }
            $vis = ([string]$Opts.Visibility).ToLowerInvariant()
            if (@('private','internal','public') -notcontains $vis) { $vis = 'private' }
            $name = [string]$Opts.Name; $owner = [string]$Opts.Owner
            $full = $name; if ($owner) { $full = "$owner/$name" }
            if ($prov -eq 'github' -and $vis -eq 'internal' -and (-not $owner -or ($Opts.PersonalLogin -and $owner -ieq [string]$Opts.PersonalLogin))) {
                $r.Message = "GitHub 'internal' repositories exist only inside an organization, not on a personal account. Choose 'private' or 'public'."; return $r
            }
            $push = [bool]$Opts.Push
            # What would run, per provider (also the dry-run text).
            $cmdText = ''
            switch ($prov) {
                'github' { $ghArgs = @('repo', 'create', $full, "--$vis", '--source', $Dir, '--remote', 'origin'); if ($push) { $ghArgs += '--push' }; $cmdText = "gh $($ghArgs -join ' ')" }
                'gitlab' { $cmdText = "glab repo create $full --$vis" + $(if ($push) { ", git push -u origin HEAD" } else { '' }) }
                'azure'  {
                    if ($owner -notmatch '^[^/\s]+/[^/\s]+$') { $r.Message = 'Azure DevOps needs Organization/Project as the owner (for example my-org/my-project).'; return $r }
                    $org, $proj = $owner -split '/', 2
                    $cmdText = "az repos create --name $name --organization https://dev.azure.com/$org --project $proj" + $(if ($push) { ", git push -u origin HEAD" } else { '' })
                }
                'url'    { $cmdText = "git remote add origin $($Opts.Url)" + $(if ($push) { ", git push -u origin HEAD" } else { '' }) }
            }
            if ($DryRun) {
                $pre = ''; if (-not $isGit) { $pre = "'git init' in $Dir, then " }
                $r.Message = "Dry run: would run ${pre}$cmdText"; return $r
            }
            if (-not $isGit) {
                $init = Invoke-GitOp 'init' $Dir $null
                if (-not $init.Ok) { return $init }
            }
            switch ($prov) {
                'github' {
                    $out = (& gh @ghArgs 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
                    if ($LASTEXITCODE -ne 0) {
                        $first = (($out -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 4) -join ' ')
                        $r.Message = "Could not create $full on GitHub: $first`n`nCommand: $cmdText"; return $r
                    }
                    $r.Ok = $true; $r.Message = "Created $full on GitHub ($vis) and added it as origin."
                    if ($push) { $r.Message += ' Pushed the current branch.' }
                }
                'gitlab' {
                    $hostName = [string]$Opts.Host; if (-not $hostName) { $hostName = 'gitlab.com' }
                    $old = $env:GITLAB_HOST; if ($hostName -ne 'gitlab.com') { $env:GITLAB_HOST = $hostName }
                    Push-Location -LiteralPath $Dir
                    try { $out = (& glab repo create $full "--$vis" 2>&1 | ForEach-Object { "$_" } | Out-String).Trim(); $code = $LASTEXITCODE }
                    finally { Pop-Location; $env:GITLAB_HOST = $old }
                    if ($code -ne 0) {
                        $first = (($out -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 4) -join ' ')
                        $r.Message = "Could not create $full on GitLab: $first`n`nCommand: $cmdText"; return $r
                    }
                    $err = Set-OriginAndPush $Dir "https://$hostName/$full.git" $push
                    if ($err) { $r.Message = $err; return $r }
                    $r.Ok = $true; $r.Message = "Created $full on GitLab ($vis) and added it as origin."
                    if ($push) { $r.Message += ' Pushed the current branch.' }
                }
                'azure' {
                    $res = & az repos create --name $name --organization "https://dev.azure.com/$org" --project $proj --output json 2>&1
                    $code = $LASTEXITCODE
                    $txt = (@($res | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) | Out-String).Trim()
                    $url = $null; try { $url = [string]($txt | ConvertFrom-Json).remoteUrl } catch { }
                    if ($code -ne 0 -or -not $url) {
                        $first = (@($res | ForEach-Object { "$_" }) -join "`n" -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
                        $r.Message = "Could not create $name in Azure DevOps ($owner): $first"; return $r
                    }
                    $err = Set-OriginAndPush $Dir $url $push
                    if ($err) { $r.Message = $err; return $r }
                    $r.Ok = $true; $r.Message = "Created $name in Azure DevOps ($owner) and added it as origin."
                    if ($push) { $r.Message += ' Pushed the current branch.' }
                }
                'url' {
                    $u = [string]$Opts.Url
                    if (-not $u.Trim()) { $r.Message = 'No remote URL given.'; return $r }
                    $err = Set-OriginAndPush $Dir $u.Trim() $push
                    if ($err) { $r.Message = $err; return $r }
                    $r.Ok = $true; $r.Message = "Added $($u.Trim()) as origin."
                    if ($push) { $r.Message += ' Pushed the current branch.' }
                }
            }
            if ($r.Ok) {   # every provider: a branch with no upstream (nothing was pushed) still gets one, so the first pull works
                $up = Set-UpstreamIfMissing $Dir
                if ($up) { $r.Message += " '$up' now tracks origin/$up, so a plain git pull works once the remote has commits." }
            }
        }
        'push' {
            $plan = Get-PushPlan $Dir
            if (-not $plan.Ok) { $r.Message = $plan.Message; return $r }
            if ($DryRun) { $r.Message = "Dry run: would run: $($plan.Command) ($($plan.Count) commit(s) to $($plan.Origin))"; return $r }
            $args2 = @('push'); if (-not $plan.HasUpstream) { $args2 = @('push', '-u', 'origin', $plan.Branch) }   # never --force, never tags
            $out = (& git -c core.fsmonitor=false -C $Dir @args2 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
            if ($LASTEXITCODE -ne 0) {
                $keep = @($out -split "`r?`n" | Where-Object { $_ -match '^\s*(!|error:|fatal:|remote:)' } | Select-Object -First 3)
                if (-not $keep.Count) { $keep = @($out -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) }
                $why = ''; if ($out -match 'rejected|fetch first|non-fast-forward') { $why = "`n`nThe remote has commits this clone does not have. Bring them in first (git pull, or fetch and merge), then push again; this app does not pull." }
                $r.Message = "The push was not accepted: $(($keep | ForEach-Object { $_.Trim() }) -join ' ')$why`n`nNothing was forced. Command: $($plan.Command)"; return $r
            }
            $r.Ok = $true; $r.Message = "Pushed $($plan.Count) commit(s) on '$($plan.Branch)' to origin."
            if (-not $plan.HasUpstream) { $r.Message += " '$($plan.Branch)' now tracks origin/$($plan.Branch)." }
        }
        'rename-main' {
            $plan = Get-RenameMainPlan $Dir
            if (-not $plan.Ok) { $r.Message = $plan.Message; return $r }
            if ($DryRun) { $r.Message = "Dry run: would run: $($plan.Commands -join '; ')"; return $r }
            if ($plan.HasCommits) {
                $out = (& git -c core.fsmonitor=false -C $Dir branch -m $plan.Cur main 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
                if ($LASTEXITCODE -ne 0) { $r.Message = "Could not rename the branch: $out"; return $r }
            } else { & git -c core.fsmonitor=false -C $Dir symbolic-ref HEAD refs/heads/main 2>$null }
            $r.Ok = $true; $r.Message = "Renamed branch '$($plan.Cur)' to 'main'."
            if ($plan.Origin) { $r.Message += " origin has no branches yet, so nothing needs to change there; your first push ('git push -u origin main') creates main." }
        }
        default { $r.Message = "Unknown git action: $Op" }
    }
    $r
}

# Runs git in $Dir without a window, never prompts for credentials, never waits longer than $TimeoutSec. Returns { Code; Out; Err; TimedOut }.
function Invoke-GitCapture([string]$Dir, [string[]]$GitArgs, [int]$TimeoutSec = 30, [string]$InputText = $null) {
    $q = { param([string]$s) $t = ($s -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1'; '"' + $t + '"' }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    $psi.Arguments = ((@('--no-optional-locks', '-C', $Dir, '-c', 'core.quotepath=off', '-c', 'core.fsmonitor=false') + @($GitArgs) | ForEach-Object { & $q ([string]$_) }) -join ' ')
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = ($null -ne $InputText)
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8; $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'; $psi.EnvironmentVariables['GCM_INTERACTIVE'] = 'never'
    try { $p = [System.Diagnostics.Process]::Start($psi) } catch { return [pscustomobject]@{ Code = -1; Out = ''; Err = "could not start git: $($_.Exception.Message)"; TimedOut = $false } }
    if ($null -ne $InputText) { try { $p.StandardInput.Write($InputText); $p.StandardInput.Close() } catch { } }
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch { }
        return [pscustomobject]@{ Code = -1; Out = ''; Err = "timed out after $TimeoutSec seconds"; TimedOut = $true }
    }
    $p.WaitForExit()
    [pscustomobject]@{ Code = $p.ExitCode; Out = [string]$o.Result; Err = [string]$e.Result; TimedOut = $false }
}

# Candidate Git for Windows folders, most specific first: a configured path (git-bash.exe, bash.exe or the folder), the install that
# holds the git.exe on PATH, then the standard folders. git-bash.exe is usually NOT on PATH, so nothing here depends on it.
function Get-GitRoots([string]$Configured = '') {
    $roots = @()
    $c = $Configured.Trim().Trim('"')
    if ($c) {
        if (Test-Path -LiteralPath $c -PathType Leaf) {
            $d = Split-Path -Parent $c
            if ((Split-Path -Leaf $d) -ieq 'bin') { $d = Split-Path -Parent $d }
            $roots += $d
        } elseif (Test-Path -LiteralPath $c -PathType Container) { $roots += $c }
    }
    $g = Get-Command git.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($g -and $g.Source) {
        $d = Split-Path -Parent $g.Source
        while ($d -and (Split-Path -Leaf $d) -imatch '^(cmd|bin|mingw64|mingw32|usr)$') { $d = Split-Path -Parent $d }
        if ($d) { $roots += $d }
    }
    foreach ($e in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Programs' }))) { if ($e) { $roots += (Join-Path $e 'Git') } }
    @($roots)
}

# Git for Windows' bash.exe (<Git>\bin\bash.exe) for the optional Git Bash tab; '' when not found (the tab is then skipped).
function Get-GitBashExe([string]$Configured = '') {
    foreach ($r in @(Get-GitRoots $Configured)) { $b = Join-Path $r 'bin\bash.exe'; if (Test-Path -LiteralPath $b -PathType Leaf) { return $b } }
    ''
}

# Git for Windows' git-gui.exe (<Git>\cmd\git-gui.exe) for the Git menu's Git GUI item; '' when not found.
function Get-GitGuiExe([string]$Configured = '') {
    foreach ($r in @(Get-GitRoots $Configured)) { $b = Join-Path $r 'cmd\git-gui.exe'; if (Test-Path -LiteralPath $b -PathType Leaf) { return $b } }
    ''
}
# Git for Windows' Unix tools folder (<Git>\usr\bin: ssh, less, grep, ...) for the shell tab's PATH; '' when not found or already on PATH.
function Get-GitToolsDir([string]$Configured = '') {
    foreach ($r in @(Get-GitRoots $Configured)) {
        $d = Join-Path $r 'usr\bin'
        if (Test-Path -LiteralPath (Join-Path $d 'ssh.exe') -PathType Leaf) {
            $onPath = @(($env:PATH -split ';') | Where-Object { $_ -and ($_.TrimEnd('\') -ieq $d) }).Count -gt 0
            if ($onPath) { return '' }
            return $d
        }
    }
    ''
}