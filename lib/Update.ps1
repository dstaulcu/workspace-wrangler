# Update check and in-place update (hash check, backup, rollback).
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

# ---------------------------------------------------------------- updates (GitHub releases)
# Network use is limited to this check: one GET of the public releases list, sent with a generic User-Agent.
function ConvertTo-ReleaseVersion([string]$Tag) {
    if ($Tag -match '^v?(\d+)\.(\d+)\.(\d+)') { return [version]"$($Matches[1]).$($Matches[2]).$($Matches[3])" }
    return $null
}

# Starts the check without blocking (returns a Task), or $null when disabled or checked recently (unless $Force).
function Start-UpdateCheck([bool]$Force) {
    if (-not $Force) {
        if (-not [bool]$cfg.checkForUpdates) { return $null }
        if ($state.lastUpdateCheck) {
            try { if (((Get-Date) - [datetime]$state.lastUpdateCheck).TotalHours -lt [double]$cfg.updateCheckHours) { return $null } } catch { }
        }
    }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Add-Type -AssemblyName System.Net.Http
        $http = New-Object System.Net.Http.HttpClient
        $http.Timeout = [TimeSpan]::FromSeconds(10)
        $http.DefaultRequestHeaders.UserAgent.ParseAdd('workspace-app-update-check')
        $http.DefaultRequestHeaders.Accept.ParseAdd('application/vnd.github+json')
        return $http.GetStringAsync("https://api.github.com/repos/$($cfg.updateRepo)/releases?per_page=10")
    } catch { return $null }
}

# Turns a finished check into an info object (or $null: up to date / version skipped; or @{Failed=$true}), and remembers the result.
function Complete-UpdateCheck($Task, [bool]$Force) {
    try {
        $best = $null
        $releases = $Task.Result | ConvertFrom-Json   # PS 5.1 emits a JSON array as ONE object; foreach below enumerates it
        foreach ($r in $releases) {
            if ($r.draft) { continue }
            $v = ConvertTo-ReleaseVersion ([string]$r.tag_name)
            if ($v -and (-not $best -or $v -gt $best.v)) { $best = @{ v = $v; r = $r } }
        }
        $state.lastUpdateCheck = (Get-Date).ToString('o')
        if ($best) { $asset = @($best.r.assets | Where-Object { $_.name -like '*.zip' } | Select-Object -First 1)[0]
            $shaAsset = $(if ($asset) { @($best.r.assets | Where-Object { $_.name -eq ($asset.name + '.sha256') } | Select-Object -First 1)[0] })
            $state.update = [pscustomobject]@{ tag = [string]$best.r.tag_name; url = [string]$best.r.html_url; zip = [string]$best.r.zipball_url; asset = $(if ($asset -and $shaAsset) { [string]$asset.browser_download_url } else { '' }); sha = $(if ($asset -and $shaAsset) { [string]$shaAsset.browser_download_url } else { '' }) } }
        else { $state.update = $null }
        if (-not $DryRun) { Save-State }
    } catch {
        try { $state.lastUpdateCheck = (Get-Date).ToString('o'); if (-not $DryRun) { Save-State } } catch { Write-AppLog "could not save the update-check time: $_" }   # back off until the next interval
        return [pscustomobject]@{ Failed = $true }
    }
    return (Get-UpdateInfo $Force)
}

# The remembered latest release, if newer than this one (and not skipped unless $IgnoreSkip).
function Get-UpdateInfo([bool]$IgnoreSkip = $false) {
    $u = $state.update
    if (-not $u) { return $null }
    $v = ConvertTo-ReleaseVersion ([string]$u.tag)
    if (-not $v -or $v -le [version]$AppVersion) { return $null }
    if (-not $IgnoreSkip -and $state.skipVersion -eq [string]$u.tag) { return $null }
    [pscustomobject]@{ Tag = [string]$u.tag; Version = $v.ToString(); Url = [string]$u.url; Zip = [string]$u.zip; Asset = [string]$u.asset; Sha = [string]$u.sha }
}

# Checks a downloaded release zip (SHA-256 when one was published, no unsafe paths, looks like this app) and copies it over the install folder
# after backing up what it replaces. Files the previous update installed that this release no longer has are removed (backed up first); the list
# of installed files is kept in .installed-files.txt, so the first update after installing from a zip removes nothing.
function Install-UpdateFromZip([string]$Zip, [string]$Dir, [string]$Cfg, [string]$Ver, [string]$Tag, [string]$ExpectedSha) {
    $tmp = Join-Path $env:TEMP ("wrangler-apply-" + [guid]::NewGuid().ToString('N'))
    try {
        if ($ExpectedSha) {
            $sha = [System.Security.Cryptography.SHA256]::Create(); $fs = [IO.File]::OpenRead($Zip)
            try { $got = ([BitConverter]::ToString($sha.ComputeHash($fs)) -replace '-', '').ToLowerInvariant() } finally { $fs.Dispose(); $sha.Dispose() }
            if ($got -ne $ExpectedSha.ToLowerInvariant()) { return [pscustomobject]@{ Ok = $false; Message = "The downloaded release does not match its published SHA-256 (got $got); nothing was changed." } }
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $za = [System.IO.Compression.ZipFile]::OpenRead($Zip)
        try { $bad = @($za.Entries | Where-Object { $n = $_.FullName.Replace('\', '/'); $n -match '(^|/)\.\.(/|$)' -or $n.StartsWith('/') -or $n -match '^[A-Za-z]:' }) } finally { $za.Dispose() }
        if ($bad.Count) { return [pscustomobject]@{ Ok = $false; Message = "The downloaded release holds an unsafe path ($($bad[0].FullName)); nothing was changed." } }
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        Expand-Archive -LiteralPath $Zip -DestinationPath (Join-Path $tmp 'x') -Force
        $root = Get-ChildItem -LiteralPath (Join-Path $tmp 'x') -Directory | Select-Object -First 1
        if (-not $root -or -not (Test-Path -LiteralPath (Join-Path $root.FullName 'Start-App.ps1'))) {
            return [pscustomobject]@{ Ok = $false; Message = 'The downloaded release does not look like this app; nothing was changed.' }
        }
        $bk = Join-Path $Cfg "backup\v$Ver"
        $rels = @()
        foreach ($f in Get-ChildItem -LiteralPath $root.FullName -Recurse -File) {
            $rel = $f.FullName.Substring($root.FullName.Length).TrimStart('\'); $rels += $rel
            $cur = Join-Path $Dir $rel
            if (Test-Path -LiteralPath $cur) {
                $dst = Join-Path $bk $rel; New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
                Copy-Item -LiteralPath $cur -Destination $dst -Force
            }
        }
        try {
            Copy-Item -Path (Join-Path $root.FullName '*') -Destination $Dir -Recurse -Force -ErrorAction Stop
        } catch {
            $err = $_
            foreach ($rel in $rels) {   # roll back what we backed up
                $b = Join-Path $bk $rel
                if (Test-Path -LiteralPath $b) { try { Copy-Item -LiteralPath $b -Destination (Join-Path $Dir $rel) -Force } catch { } }
            }
            return [pscustomobject]@{ Ok = $false; Message = "Update failed while copying files ($err). The previous files were restored." }
        }
        # Drop files the previous update installed and this one no longer ships (only paths from our own list, only inside the install folder).
        $listFile = Join-Path $Dir '.installed-files.txt'; $dropped = 0
        if (Test-Path -LiteralPath $listFile) {
            $dirFull = [IO.Path]::GetFullPath($Dir).TrimEnd('\') + '\'
            foreach ($old in @(Get-Content -LiteralPath $listFile)) {
                if (-not $old -or $rels -contains $old -or $old -match '(^|[\\/])\.\.([\\/]|$)' -or $old -match '^[A-Za-z]:' -or $old.StartsWith('\') -or $old.StartsWith('.git\')) { continue }
                $p = [IO.Path]::GetFullPath((Join-Path $Dir $old))
                if (-not $p.StartsWith($dirFull, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
                try { $dst = Join-Path $bk $old; New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null; Copy-Item -LiteralPath $p -Destination $dst -Force; Remove-Item -LiteralPath $p -Force; $dropped++ } catch { }
            }
        }
        try { [IO.File]::WriteAllLines($listFile, [string[]]$rels) } catch { }
        $extra = $(if ($dropped) { " $dropped file(s) the new version no longer uses were removed." } else { '' })
        return [pscustomobject]@{ Ok = $true; Message = "Updated to $Tag. The previous files are backed up in $bk.$extra" }
    } catch { return [pscustomobject]@{ Ok = $false; Message = "Update failed: $_" } }
    finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } }
}

# Applies the update in place: git fast-forward for a clone, otherwise download + copy over the install folder.
# Settings live in the brand-named folder under ~\.config, so they are untouched. Returns @{ Ok; Message }.
function Install-Update($Info, [string]$Dir = $script:AppRoot, [string]$Cfg = $ConfigDir, [string]$Ver = $AppVersion) {
    try {
        if (Test-Path -LiteralPath (Join-Path $Dir '.git')) {
            # Never prompt: this runs without a visible console, so a credential prompt would hang forever.
            $env:GIT_TERMINAL_PROMPT = '0'; $env:GCM_INTERACTIVE = 'never'
            if (@(& git -c core.fsmonitor=false -C $Dir status --porcelain 2>$null).Count) { return [pscustomobject]@{ Ok = $false; Message = 'This folder is a git clone with uncommitted changes. Commit or stash them, then update again (or run: git fetch --tags; git merge --ff-only ' + $Info.Tag + ').' } }
            $out = (& git -c core.fsmonitor=false -C $Dir -c credential.interactive=never fetch --tags origin 2>&1 | Out-String)
            if ($LASTEXITCODE -ne 0) { return [pscustomobject]@{ Ok = $false; Message = "git fetch failed: $out" } }
            $out = (& git -c core.fsmonitor=false -C $Dir merge --ff-only $Info.Tag 2>&1 | Out-String)
            if ($LASTEXITCODE -ne 0) { return [pscustomobject]@{ Ok = $false; Message = "Could not fast-forward to $($Info.Tag): $out" } }
            return [pscustomobject]@{ Ok = $true; Message = "Updated to $($Info.Tag) with git." }
        }
        $ghUrl = '^https://(api\.github\.com|codeload\.github\.com|github\.com|objects\.githubusercontent\.com)/'
        # A release published by tools\New-Release.ps1 carries a zip plus its SHA-256; use those and verify. Older releases only have GitHub's
        # generated zipball, which has no published hash (the unsafe-path check below still applies).
        $url = [string]$Info.Zip; $hashUrl = ''
        if ([string]$Info.Asset -and [string]$Info.Sha) { $url = [string]$Info.Asset; $hashUrl = [string]$Info.Sha }
        if ($url -notmatch $ghUrl -or ($hashUrl -and $hashUrl -notmatch $ghUrl)) {
            return [pscustomobject]@{ Ok = $false; Message = 'The release download address is not a GitHub https URL; nothing was changed.' }
        }
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $tmp = Join-Path $env:TEMP ("wrangler-update-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        try {
            $zip = Join-Path $tmp 'release.zip'
            Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing -TimeoutSec 120 -Headers @{ 'User-Agent' = 'workspace-app-update' }
            $expected = ''
            if ($hashUrl) {
                $hf = Join-Path $tmp 'release.sha256'
                Invoke-WebRequest -Uri $hashUrl -OutFile $hf -UseBasicParsing -TimeoutSec 60 -Headers @{ 'User-Agent' = 'workspace-app-update' }
                $expected = ([IO.File]::ReadAllText($hf).Trim() -split '\s+')[0]
            }
            return (Install-UpdateFromZip $zip $Dir $Cfg $Ver ([string]$Info.Tag) $expected)
        } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    } catch { return [pscustomobject]@{ Ok = $false; Message = "Update failed: $_" } }
}

# Runs Install-Update on a background runspace so the picker stays responsive; poll .Handle.IsCompleted, then EndInvoke.
function Start-InstallUpdate($Info) {
    $ps = [powershell]::Create()
    [void]$ps.AddScript("function Install-UpdateFromZip {`n" + ${function:Install-UpdateFromZip}.ToString() + "`n}`nfunction Install-Update {`n" + ${function:Install-Update}.ToString() + "`n}`nInstall-Update `$args[0] `$args[1] `$args[2] `$args[3]")
    [void]$ps.AddArgument($Info).AddArgument($script:AppRoot).AddArgument($ConfigDir).AddArgument($AppVersion)
    @{ PS = $ps; Handle = $ps.BeginInvoke() }
}
