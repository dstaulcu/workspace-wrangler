<#
.SYNOPSIS
    Scans a code root for projects (newest activity first), lets you pick some, and opens
    a Windows Terminal window per project, each with a Claude Code tab and a PowerShell tab.
    Projects that are already open are brought to the front instead of being opened twice.

.DESCRIPTION
    Interactive (default): WinForms picker with filter, branch/dirty columns
    and a Reopen last session action. Use -Picker Grid for plain Out-GridView.

    Command-line use (no UI):
      -List                      print all projects as JSON and exit (launches nothing)
      -Project a,b               launch exactly those projects (by folder name or full path)
      -All [-Top N]              launch the N most recent (default 15)
      add -DryRun to print the wt command line instead of launching

    Settings live in ~\.config\workspace-wrangler\ (named after the brand): config.json (defaults; switches/parameters override it),
    presets.json (per-project overrides) and state.json (last launched projects).

.PARAMETER Root       Folder whose immediate subfolders are projects.
.PARAMETER Top        Limit list/picker to the N most recent (0 = all). With -All: how many to launch (default 15).
.PARAMETER Filter     Pre-fill the picker filter / filter -List output (substring of name or path).
.PARAMETER Project    One or more project names (comma-separated) or paths to launch without a picker.
.PARAMETER All        Launch the top N without a picker.
.PARAMETER List       Emit project metadata as JSON and exit.
.PARAMETER Picker     Forms (default) or Grid.
.PARAMETER Ignore     Folder names to skip.
.PARAMETER Fresh      Use plain `claude` even when session history exists.
.PARAMETER NoShell    Skip the PowerShell tab.
.PARAMETER NoDiff     Don't run `git status -sb; git diff --stat` in the shell tab.
.PARAMETER NoColor    Don't set tab colors.
.PARAMETER Focus      Bring an already-open project's tab (and its window) to the foreground; exit 1 if none is open.
.PARAMETER Window     Value for wt's -w (e.g. 0 = most recent existing window): put all tabs in that window. Default: a new window per project.
.PARAMETER Cascade    Find every open workspace window, restore it if minimized, cascade them on the primary screen and bring them to the front; no UI. The picker's global hotkey (config `hotkey`) does the same.
.PARAMETER CleanupScan Print the projects the Free up space window would offer for deleting their local copy (idle, clean, on a remote), each checked against its remote, as JSON and exit. Read-only: it deletes nothing. -Filter or -Project assess those projects whatever their age.
.PARAMETER RemoteScan Print, per project with a GitHub remote, the open pull requests and issues and which need you (review requested, your PR with problems, issue assigned to you), as JSON and exit. Needs the GitHub CLI (gh); read-only.
.PARAMETER CheckUpdate Check GitHub for a newer release, print the result as JSON and exit (no UI).
.PARAMETER Restarted  Internal: set when the picker restarts itself (after an update or a settings change), so the new one waits for the old one to exit instead of raising it.
.PARAMETER DryRun     Print the wt arguments instead of launching.
#>
[CmdletBinding()]
param(
    [string[]]$Root,
    [int]$Top,
    [string]$Filter,
    [string[]]$Project,
    [switch]$All,
    [switch]$List,
    [ValidateSet('Forms','Grid')][string]$Picker,
    [string[]]$Ignore,
    [switch]$Fresh,
    [switch]$NoShell,
    [switch]$NoDiff,
    [switch]$NoColor,
    [string]$Window,
    [string]$Focus,
    [switch]$Cascade,
    [switch]$CheckUpdate,
    [switch]$CleanupScan,
    [switch]$RemoteScan,
    [switch]$Restarted,
    [switch]$DryRun
)

# ---------------------------------------------------------------- config / state
$AppVersion = '2.0.0'   # bump on every release; the update check compares it with the latest GitHub release tag
$script:StartClock = [System.Diagnostics.Stopwatch]::StartNew(); $script:StartMarks = New-Object System.Collections.ArrayList   # startup timing: Add-StartupMark / Write-StartupLog
# Branding: every name, tagline and repository link the app shows comes from assets\brand.json, so a fork rebrands by editing that one file.
$AppBrand = @{ name = 'Workspace Wrangler'; shortName = 'Wrangler'; tagline = 'Tame your sea of projects and terminals, and restart your whole workday in one click.'; repo = 'dstaulcu/workspace-wrangler' }
try {
    $b = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'assets\brand.json') -Raw -ErrorAction Stop | ConvertFrom-Json
    foreach ($k in @('name', 'shortName', 'tagline', 'repo', 'configFolder')) { if ($b.$k) { $AppBrand[$k] = [string]$b.$k } }
} catch { }
$AppName = $AppBrand.name; $AppShortName = $AppBrand.shortName; $AppTagline = $AppBrand.tagline; $AppRepo = $AppBrand.repo
$cfg = @{
    root = 'C:\code'; roots = @(); projects = @(); top = 0; ignore = @()
    noiseDirs = @('.git','node_modules','.venv','venv','__pycache__','dist','build','.next','bin','obj','.idea','.vscode')
    maxScanFiles = 5000; maxScanDepth = 6; picker = 'Forms'
    shell = $true; diff = $true; tabColors = $true; gitInfo = $true; claudeArgs = ''; refreshSeconds = 60; arrangeOnLaunch = $true; arrangeStyle = 'cascade'; keepDesktopIconsClear = $true; windowWidth = 1100; windowHeight = 750; restoreLayouts = $true
    checkForUpdates = $true; updateCheckHours = 24; updateRepo = $AppRepo
    gitOpsOrg = ''; gitOpsTargets = @(); gitOpsVisibility = 'private'; defaultBranch = 'main'
    ide = 'code'; ideArgs = '-n'; git = 'git'; hotkey = 'Ctrl+Alt+W'; claudeVariants = @(); theme = 'system'; zoom = 100
    showStatus = $true; statusNotify = $true
    cleanupDays = 90; archiveIdleDays = 7; cleanupParallel = 3; quotaGB = 0; quotaFiles = 0; archiveFolder = ''   # Free up space: idle days before a project is offered for local deletion; folders deleted at once
}
# Settings live outside the repo so they survive updates; files from older versions are moved over once.
# The folder is named after the brand ("Workspace Wrangler" -> ~\.config\workspace-wrangler) so a user can tell whose it is; brand.json "configFolder" overrides it.
$ConfigFolderName = $(if ($AppBrand.configFolder) { [string]$AppBrand.configFolder } else { ([string]$AppBrand.name).ToLowerInvariant() -replace '[^a-z0-9]+', '-' }).Trim('-')
if (-not $ConfigFolderName) { $ConfigFolderName = 'workspace-wrangler' }
$ConfigDir = Join-Path $env:USERPROFILE (Join-Path '.config' $ConfigFolderName)
# WORKSPACE_APP_CONFIG points the app at a different settings folder (used by tools/New-DemoWorkspace.ps1; handy for a portable or throwaway setup).
$ConfigOverride = [bool]$env:WORKSPACE_APP_CONFIG
if ($ConfigOverride) { $ConfigDir = $env:WORKSPACE_APP_CONFIG }
# Earlier versions kept settings in ~\.config\workspace_app (1.2x), workspace_wrangler and workspace_picker: carry the newest one over once (read it in place during -DryRun).
# Only the interactive picker copies them (the folder is left in place as a backup, so an older picker still running is not
# broken); -DryRun and the command-line switches just read the old folder in place. Runs when the new folder has none of our files yet.
$hasOwn = @('config.json', 'state.json', 'presets.json', 'layouts.json' | Where-Object { Test-Path -LiteralPath (Join-Path $ConfigDir $_) }).Count -gt 0
if (-not $hasOwn -and -not $ConfigOverride) {
    $readOnlyRun = $DryRun -or $List -or $CleanupScan -or $RemoteScan -or $All -or $CheckUpdate -or $Cascade -or [bool]$Focus -or ($Project.Count -gt 0)
    foreach ($legacyName in 'workspace_app', 'workspace_wrangler', 'workspace_picker') {
        $legacyDir = Join-Path $env:USERPROFILE (Join-Path '.config' $legacyName)
        if ($legacyName -eq $ConfigFolderName -or -not (Test-Path -LiteralPath $legacyDir)) { continue }
        if ($readOnlyRun) { $ConfigDir = $legacyDir }
        else {
            try { New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null; Copy-Item -Path (Join-Path $legacyDir '*') -Destination $ConfigDir -Recurse -ErrorAction Stop }
            catch { Write-Warning "Could not copy settings from $legacyDir : $_"; $ConfigDir = $legacyDir }
        }
        break
    }
}
foreach ($f in 'presets.json','state.json') {
    $old = Join-Path $PSScriptRoot $f; $new = Join-Path $ConfigDir $f
    if ((Test-Path -LiteralPath $old) -and -not (Test-Path -LiteralPath $new) -and -not $DryRun) {
        try { New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null; Move-Item -LiteralPath $old -Destination $new } catch { Write-Warning "Could not migrate ${f}: $_" }
    }
}
$cfgFile = Join-Path $ConfigDir 'config.json'
# First run = no config.json and no state.json yet (fresh install, or settings were removed). The picker then asks where the projects are,
# even if the default folder happens to exist. Cancelling the dialog writes nothing, so it asks again next time.
$firstRun = -not (Test-Path -LiteralPath $cfgFile) -and -not (Test-Path -LiteralPath (Join-Path $ConfigDir 'state.json'))
if (Test-Path -LiteralPath $cfgFile) {
    try { (Get-Content -LiteralPath $cfgFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cfg[$_.Name] = $_.Value } }
    catch { Write-Warning "Could not parse config.json: $_" }
}
# A custom git (portable install, not on PATH): put its folder first on PATH for this process, so every `git` call and child process uses it.
if ([string]$cfg.git -and [string]$cfg.git -ne 'git') {
    $gitExe = [string]$cfg.git
    if (Test-Path -LiteralPath $gitExe -PathType Leaf) { $env:PATH = (Split-Path -Parent $gitExe) + ';' + $env:PATH }
    elseif (Test-Path -LiteralPath $gitExe -PathType Container) { $env:PATH = $gitExe + ';' + $env:PATH }
    else { Write-Warning "config.json: git path not found: $gitExe (using git from PATH)" }
}
# Project folders: -Root a,b wins; else config "roots" (a list); else the single legacy "root". "projects" lists individual folders that are
# projects themselves (not parents of projects).
if ($PSBoundParameters.ContainsKey('Root')) { $Roots = @($Root | Where-Object { $_ }) }
else {
    $Roots = @($cfg.roots | Where-Object { $_ } | ForEach-Object { [string]$_ })
    if (-not $Roots.Count -and $cfg.root) { $Roots = @([string]$cfg.root) }
}
$ExtraProjects = @($cfg.projects | Where-Object { $_ } | ForEach-Object { [string]$_ })
if ($PSBoundParameters.ContainsKey('Root')) { $ExtraProjects = @() }   # -Root means exactly these folders
if (-not $PSBoundParameters.ContainsKey('Top'))    { $Top = [int]$cfg.top }
if (-not $PSBoundParameters.ContainsKey('Ignore')) { $Ignore = @($cfg.ignore) }
if (-not $PSBoundParameters.ContainsKey('Picker')) { $Picker = $cfg.picker }
$NoiseDirs = @($cfg.noiseDirs); $MaxScanFiles = [int]$cfg.maxScanFiles; $MaxScanDepth = [int]$cfg.maxScanDepth
$wantShell = (-not $NoShell) -and [bool]$cfg.shell
$wantDiff  = (-not $NoDiff)  -and [bool]$cfg.diff
$wantColor = (-not $NoColor) -and [bool]$cfg.tabColors
$Project = @($Project | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

$stateFile = Join-Path $ConfigDir 'state.json'
$script:LaCachePath = Join-Path $ConfigDir 'facts-cache.json'
$state = @{ last = @(); select = @(); pending = @{} }   # last: projects launched last time; select: rows to select once on the next start (New project); pending: project path -> message for Claude on its next launch
if (Test-Path -LiteralPath $stateFile) {
    try {
        $s = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
        $state.last = @($s.last | Where-Object { $_ })
        $state.select = @($s.select | Where-Object { $_ })
        if ($s.lastUpdateCheck) { $state.lastUpdateCheck = [string]$s.lastUpdateCheck }
        if ($s.skipVersion) { $state.skipVersion = [string]$s.skipVersion }
        if ($s.historyAsked) { $state.historyAsked = [string]$s.historyAsked }
        if ($s.update) { $state.update = $s.update }
        if ($s.pending) { foreach ($pp in $s.pending.PSObject.Properties) { $state.pending[$pp.Name] = [string]$pp.Value } }
    } catch { Write-Warning "Could not parse state.json: $_" }
}
function Save-State {
    try { New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null; ([pscustomobject]@{ last = @($state.last); select = @($state.select); lastUpdateCheck = $state.lastUpdateCheck; skipVersion = $state.skipVersion; historyAsked = $state.historyAsked; update = $state.update; pending = $state.pending } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $stateFile -Encoding UTF8 }
    catch { Write-Warning "Could not save state.json: $_" }
}

$presets = @()
$presetFile = Join-Path $ConfigDir 'presets.json'
if (Test-Path -LiteralPath $presetFile) {
    # PS 5.1 emits a JSON array as ONE object, so enumerate it explicitly (otherwise every lookup returns the whole list).
    try { foreach ($x in (Get-Content -LiteralPath $presetFile -Raw | ConvertFrom-Json)) { if ($x) { $presets += $x } } }
    catch { Write-Warning "Could not parse presets.json: $_" }
}
function Get-Preset([string]$Name) { $presets | Where-Object { $_.name -ieq $Name } | Select-Object -First 1 }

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

function Format-Relative([DateTime]$When) {
    $s = (Get-Date) - $When
    if ($s.TotalMinutes -lt 60) { return '{0} min ago' -f [int][Math]::Max(1, $s.TotalMinutes) }
    if ($s.TotalHours   -lt 24) { return '{0} h ago'   -f [int]$s.TotalHours }
    if ($s.TotalDays    -lt 60) { return '{0} d ago'   -f [int]$s.TotalDays }
    return '{0} mo ago' -f [int]($s.TotalDays / 30)
}

function Test-ClaudeHistory([string]$Dir) {
    # Claude Code stores sessions under ~\.claude\projects\<path with every non-alphanumeric -> '-'>
    $enc = $Dir -replace '[^A-Za-z0-9]', '-'
    return (Test-Path -LiteralPath (Join-Path $env:USERPROFILE ".claude\projects\$enc"))
}

# ---------------------------------------------------------------- Claude status (on by default; config showStatus)
# Sessions the app launches get Claude Code hooks from its own settings file (claude --settings <file>), so ~\.claude\settings.json
# is never changed. Each hook runs Write-ClaudeStatus.ps1, which writes <settings folder>\status\<encoded project path>.json:
# started, working (prompt sent), waiting (permission, question or plan approval), done (turn finished), ended (with clean = whether a
# turn was cut short). The file is kept after the session, so the picker can say how a closed project's last session ended.
$StatusDir = Join-Path $ConfigDir 'status'
$StatusHooksFile = Join-Path $ConfigDir 'status-hooks.json'
$script:StatusOn = ($cfg.showStatus -eq $true)   # set here, before the -Project fast path launches anything

# Writes (or refreshes) the hooks file the Claude tab loads with --settings. Rewritten on every launch so it always points at
# this install's hook script. Forward slashes keep the command the same whether Claude Code runs hooks through cmd or Git Bash.
function Initialize-StatusHooks {
    $script = (Join-Path $PSScriptRoot 'Write-ClaudeStatus.ps1') -replace '\\', '/'
    $dir = $StatusDir -replace '\\', '/'
    $base = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`" -Dir `"$dir`" -State "
    # Each event takes a list of hook groups; @(...) at each use keeps a one-item list a list (a returned array would be unrolled).
    $h = { param($st) @{ hooks = @(@{ type = 'command'; command = $base + $st; timeout = 15 }) } }
    $ask = 'AskUserQuestion|ExitPlanMode'
    $o = @{ hooks = [ordered]@{
        SessionStart     = @(& $h 'started')
        UserPromptSubmit = @(& $h 'working')
        Notification     = @(& $h 'waiting')
        PreToolUse       = @(@{ matcher = $ask; hooks = @(@{ type = 'command'; command = $base + 'waiting'; timeout = 15 }) })
        PostToolUse      = @(@{ matcher = $ask; hooks = @(@{ type = 'command'; command = $base + 'working'; timeout = 15 }) })
        Stop             = @(& $h 'done')
        SessionEnd       = @(& $h 'ended')
    } }
    try {
        New-Item -ItemType Directory -Force -Path $StatusDir | Out-Null
        $json = ConvertTo-Json -InputObject $o -Depth 8
        $old = ''; if (Test-Path -LiteralPath $StatusHooksFile) { $old = [IO.File]::ReadAllText($StatusHooksFile) }
        if ($old -ne $json) { [IO.File]::WriteAllText($StatusHooksFile, $json, (New-Object System.Text.UTF8Encoding($false))) }
        return $true
    } catch { Write-AppLog "Could not write $StatusHooksFile : $_"; return $false }
}

# Reads every status file: a hashtable of lower-cased project path -> @{ State; Time (local); Detail; Path; Clean; Reason }.
# A "waiting" whose transcript was written after it means Claude carried on (you approved or answered), so it reads as working.
function Get-ClaudeStatusMap {
    $map = @{}
    if (-not (Test-Path -LiteralPath $StatusDir)) { return $map }
    foreach ($f in Get-ChildItem -LiteralPath $StatusDir -Filter *.json -File -ErrorAction SilentlyContinue) {
        try {
            $j = [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json
            if (-not $j.project -or -not $j.state) { continue }
            if ($j.time -is [DateTime]) { $t = $j.time.ToLocalTime() }
            else { $t = [DateTime]::Parse([string]$j.time, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime() }
            $st = [string]$j.state
            if ($st -eq 'waiting' -and $j.transcript) {
                $tp = [string]$j.transcript -replace '/', '\'
                if (Test-Path -LiteralPath $tp) { if ((Get-Item -LiteralPath $tp).LastWriteTime -gt $t.AddSeconds(3)) { $st = 'working' } }
            }
            $map[([string]$j.project).TrimEnd('\', '/').ToLowerInvariant()] = @{ State = $st; Time = $t; Detail = [string]$j.detail; Path = [string]$j.project; Clean = ($j.clean -ne $false); Reason = [string]$j.reason }
        } catch { }
    }
    $map
}

# ---------------------------------------------------------------- project cost (opt-in; reads Claude Code's local session files)
# Claude Code logs every API reply (model + token usage) in ~\.claude\projects\<folder>\<session>.jsonl, subagents in <session>\subagents\.
# We turn that into an estimated API-equivalent cost per project. Token counts are kept in our own ledger (costs.json) so totals survive
# Claude Code's cleanup of old transcripts; dollars are computed when shown, so the price table can be updated.
function ConvertTo-PriceModelId([string]$m) { (($m -replace '\[[^\]]*\]$', '') -replace '-\d{8}$', '').ToLowerInvariant() }

function Get-ModelPrices {
    $p = @{ Models = @{}; WebPer1000 = 10.0; FastMult = 2.0 }
    foreach ($f in @((Join-Path $PSScriptRoot 'assets\model-prices.json'), (Join-Path $ConfigDir 'model-prices.json'))) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try {
            $j = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
            if ($j.webSearchPer1000) { $p.WebPer1000 = [double]$j.webSearchPer1000 }
            if ($j.speedMultiplier -and $j.speedMultiplier.fast) { $p.FastMult = [double]$j.speedMultiplier.fast }
            foreach ($m in $j.models.PSObject.Properties) { $p.Models[$m.Name.ToLowerInvariant()] = $m.Value }
        } catch { Write-Warning "Could not read $f : $_" }
    }
    $p
}

function Get-ModelRates($Prices, [string]$Model) {
    $m = $Prices.Models[(ConvertTo-PriceModelId $Model)]
    if (-not $m) { return $null }
    $in = [double]$m.input
    [pscustomobject]@{
        In = $in; Out = [double]$m.output
        Cr  = $(if ($null -ne $m.cacheRead)    { [double]$m.cacheRead }    else { $in * 0.1 })
        Cw5 = $(if ($null -ne $m.cacheWrite5m) { [double]$m.cacheWrite5m } else { $in * 1.25 })
        Cw1 = $(if ($null -ne $m.cacheWrite1h) { [double]$m.cacheWrite1h } else { $in * 2 })
    }
}

# $c = [in, out, cacheRead, cacheWrite5m, cacheWrite1h, webSearches]
function Get-UsageCost($Rates, $Prices, $c, [bool]$Fast) {
    $tok = ([double]$c[0] * $Rates.In + [double]$c[1] * $Rates.Out + [double]$c[2] * $Rates.Cr + [double]$c[3] * $Rates.Cw5 + [double]$c[4] * $Rates.Cw1) / 1e6
    if ($Fast) { $tok = $tok * $Prices.FastMult }
    $tok + [double]$c[5] * $Prices.WebPer1000 / 1000
}

# One transcript -> token counts per day per model. Replies repeat once per content block, so de-duplicate by message id.
function Read-TranscriptUsage([string]$File) {
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $days = @{}; $first = ''; $last = ''
    foreach ($ln in [IO.File]::ReadLines($File)) {
        if (-not $ln.Contains('"type":"assistant"')) { continue }
        $m = [regex]::Match($ln, '"id":"(msg_[^"]+)"')
        if ($m.Success -and -not $seen.Add($m.Groups[1].Value)) { continue }
        try { $o = $ln | ConvertFrom-Json } catch { continue }
        $msg = $o.message; if (-not $msg -or -not $msg.usage) { continue }
        $model = [string]$msg.model; if (-not $model -or $model.StartsWith('<')) { continue }   # <synthetic> = error placeholder, no usage
        $u = $msg.usage
        $ts = [string]$o.timestamp; $day = 'unknown'; if ($ts.Length -ge 10) { $day = $ts.Substring(0, 10); if (-not $first -or $ts -lt $first) { $first = $ts }; if ($ts -gt $last) { $last = $ts } }
        $cw5 = 0.0; $cw1 = 0.0
        if ($u.cache_creation) { $cw5 = [double]$u.cache_creation.ephemeral_5m_input_tokens; $cw1 = [double]$u.cache_creation.ephemeral_1h_input_tokens } else { $cw5 = [double]$u.cache_creation_input_tokens }
        $web = 0.0; if ($u.server_tool_use) { $web = [double]$u.server_tool_use.web_search_requests }
        $key = $model; if ([string]$u.speed -eq 'fast') { $key = $model + '#fast' }
        if (-not $days.ContainsKey($day)) { $days[$day] = @{} }
        if (-not $days[$day].ContainsKey($key)) { $days[$day][$key] = @(0.0, 0.0, 0.0, 0.0, 0.0, 0.0) }
        $a = $days[$day][$key]
        $a[0] += [double]$u.input_tokens; $a[1] += [double]$u.output_tokens; $a[2] += [double]$u.cache_read_input_tokens; $a[3] += $cw5; $a[4] += $cw1; $a[5] += $web
    }
    @{ Days = $days; First = $first; Last = $last }
}

# Scan one Claude project folder (runs in a background runspace). $Known maps ledger key -> "length|mtime" so unchanged files are skipped.
function Get-ProjectCostScan([string]$Dir, [hashtable]$Known) {
    $enc = Split-Path -Leaf $Dir
    $files = @(Get-ChildItem -LiteralPath $Dir -Filter *.jsonl -File -ErrorAction SilentlyContinue)
    foreach ($sd in @(Get-ChildItem -LiteralPath $Dir -Directory -ErrorAction SilentlyContinue)) {
        $files += @(Get-ChildItem -LiteralPath (Join-Path $sd.FullName 'subagents') -Filter *.jsonl -File -ErrorAction SilentlyContinue)
    }
    $present = @(); $recs = @{}
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($Dir.Length).TrimStart('\')
        $key = "$enc\$rel"
        $sig = '{0}|{1}' -f $f.Length, $f.LastWriteTimeUtc.Ticks
        $present += $key
        if ($Known.ContainsKey($key) -and $Known[$key] -eq $sig) { continue }
        $sid = if ($rel.Contains('\')) { $rel.Split('\')[0] } else { [IO.Path]::GetFileNameWithoutExtension($rel) }
        try { $u = Read-TranscriptUsage $f.FullName } catch { continue }
        $recs[$key] = @{ dir = $enc; session = $sid; sig = $sig; first = $u.First; last = $u.Last; days = $u.Days }
    }
    @{ Enc = $enc; Present = $present; Records = $recs }
}

function Read-CostLedger {
    $l = @{ files = @{} }
    $f = Join-Path $ConfigDir 'costs.json'
    if (Test-Path -LiteralPath $f) {
        try { foreach ($p in (Get-Content -LiteralPath $f -Raw | ConvertFrom-Json).files.PSObject.Properties) { $l.files[$p.Name] = $p.Value } } catch { Write-Warning "Could not read costs.json: $_" }
    }
    $l
}
function Save-CostLedger($Ledger) {
    if ($DryRun) { return }
    try {
        New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
        $f = Join-Path $ConfigDir 'costs.json'
        ([pscustomobject]@{ version = 1; files = $Ledger.files } | ConvertTo-Json -Depth 8 -Compress) | Set-Content -LiteralPath "$f.tmp" -Encoding UTF8
        Move-Item -LiteralPath "$f.tmp" -Destination $f -Force
    } catch { Write-Warning "Could not save costs.json: $_" }
}
# Fold one project's scan into the ledger; files Claude has since deleted are kept (marked gone) so history survives its cleanup.
function Merge-CostScan($Ledger, $Scan) {
    foreach ($k in $Scan.Records.Keys) { $Ledger.files[$k] = (ConvertTo-Json -InputObject $Scan.Records[$k] -Depth 8 -Compress) | ConvertFrom-Json }
    $prefix = $Scan.Enc + '\'
    foreach ($k in @($Ledger.files.Keys)) { if ($k.StartsWith($prefix) -and $Scan.Present -notcontains $k) { $Ledger.files[$k] | Add-Member -NotePropertyName gone -NotePropertyValue $true -Force } }
}
# Re-key a project's ledger entries after a rename (its Claude history folder is renamed too).
function Move-CostLedgerDir([string]$OldEnc, [string]$NewEnc) {
    $l = Read-CostLedger; $n = 0
    foreach ($k in @($l.files.Keys)) {
        if ($k.StartsWith($OldEnc + '\')) { $r = $l.files[$k]; $l.files.Remove($k); $r.dir = $NewEnc; $l.files[$NewEnc + '\' + $k.Substring($OldEnc.Length + 1)] = $r; $n++ }
    }
    if ($n) { Save-CostLedger $l; if ($script:CostLedger) { $script:CostLedger = $l } }
}

function Get-ProjectCostSummary($Ledger, [string]$Enc, $Prices) {
    $tot = 0.0; $c7 = 0.0; $c30 = 0.0; $by = @{}; $unk = @{}; $sess = @{}; $first = ''; $last = ''
    $today = (Get-Date).Date
    foreach ($e in $Ledger.files.GetEnumerator()) {
        $r = $e.Value; if ($r.dir -ne $Enc) { continue }
        $sess[[string]$r.session] = $true
        if ($r.first -and (-not $first -or [string]$r.first -lt $first)) { $first = [string]$r.first }
        if ($r.last -and [string]$r.last -gt $last) { $last = [string]$r.last }
        foreach ($d in $r.days.PSObject.Properties) {
            $age = 99999; try { $age = ($today - [datetime]::ParseExact($d.Name, 'yyyy-MM-dd', $null)).TotalDays } catch { }
            foreach ($m in $d.Value.PSObject.Properties) {
                $fast = $m.Name.EndsWith('#fast'); $model = $m.Name -replace '#fast$', ''
                $rates = Get-ModelRates $Prices $model
                if (-not $rates) { $unk[$model] = $true; continue }
                $usd = Get-UsageCost $rates $Prices @($m.Value) $fast
                $tot += $usd; if ($age -lt 7) { $c7 += $usd }; if ($age -lt 30) { $c30 += $usd }
                $by[$model] = [double]$by[$model] + $usd
            }
        }
    }
    $tip = ''
    if ($sess.Count) {
        $fmt = { param($x) '$' + ([double]$x).ToString('N2') }
        $lines = @("Estimated API-equivalent cost: $(& $fmt $tot) (all time)")
        $fd = ''; $ld = ''; if ($first.Length -ge 10) { $fd = $first.Substring(0, 10) }; if ($last.Length -ge 10) { $ld = $last.Substring(0, 10) }
        $lines += "Sessions: $($sess.Count) (subagents included)   First: $fd   Last: $ld"
        $lines += "Last 7 days: $(& $fmt $c7)    Last 30 days: $(& $fmt $c30)"
        $top = @($by.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "$($_.Key) $(& $fmt $_.Value)" })
        if ($top.Count) { $lines += 'By model: ' + ($top -join '; ') }
        if ($unk.Count) { $lines += "Not priced (add them to model-prices.json): $(@($unk.Keys) -join ', ')" }
        $lines += "From Claude Code's local session files, kept in the $AppShortName's own ledger so it survives Claude's cleanup of old sessions. List prices; a subscription plan is not billed per token."
        $tip = $lines -join "`n"
    }
    [pscustomobject]@{ Sessions = $sess.Count; Total = $tot; Incomplete = ($unk.Count -gt 0); Tip = $tip }
}

# Hint when this clone's branch and origin's default branch are the main/master pair but differ (typical after a rename on one side only).
function Get-BranchNameHint([string]$Branch, [string]$OriginHead) {
    if ($Branch -eq 'main' -and $OriginHead -eq 'master') {
        return "This clone is on 'main', but it last learned that origin's default branch is 'master'.`nIf you already renamed it to 'main' on the host: git remote set-head origin -a`nIf the host still uses 'master', your local 'main' is a separate branch until you push it (git push -u origin main) and change the host's default branch there."
    }
    if ($Branch -eq 'master' -and $OriginHead -eq 'main') {
        return "Origin's default branch is 'main', but this clone is still on 'master'.`nTo follow it:`n  git fetch origin --prune`n  git branch -m master main`n  git branch -u origin/main main`n(The Git > Rename branch to main... item will not do this for you, because origin has branches: the host owns that.)"
    }
    ''
}

function Set-RowCost($Row) {
    $Row.CostUsd = $null; $Row.CostText = ''; $Row.CostTip = ''
    if (-not $script:CostOn) { return }
    $enc = ([string]$Row.Path) -replace '[^A-Za-z0-9]', '-'
    $s = Get-ProjectCostSummary $script:CostLedger $enc $script:Prices
    if (-not $s.Sessions) { return }
    $Row.CostUsd = $s.Total; $Row.CostTip = $s.Tip
    $Row.CostText = $(if ($s.Incomplete) { '~' } else { '' }) + '$' + $s.Total.ToString('N2')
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

# Stable per-project tab color: hash of the name -> hue.
function Get-TabColor([string]$Name) {
    $h = 0
    foreach ($c in $Name.ToCharArray()) { $h = ($h * 31 + [int]$c) % 360 }
    $s = 0.55; $l = 0.42
    $c = (1 - [Math]::Abs(2 * $l - 1)) * $s
    $x = $c * (1 - [Math]::Abs((($h / 60) % 2) - 1))
    $m = $l - $c / 2
    switch ([int][Math]::Floor($h / 60)) {
        0 { $r = $c; $g = $x; $b = 0 } 1 { $r = $x; $g = $c; $b = 0 } 2 { $r = 0; $g = $c; $b = $x }
        3 { $r = 0; $g = $x; $b = $c } 4 { $r = $x; $g = 0; $b = $c } default { $r = $c; $g = 0; $b = $x }
    }
    '#{0:X2}{1:X2}{2:X2}' -f [int](($r + $m) * 255), [int](($g + $m) * 255), [int](($b + $m) * 255)
}

# ---------------------------------------------------------------- find / focus open tabs (UI Automation)
# Tab titles are short, unique and predictable (cc:<project>, sh:<scope>; the older claude-code-/shell- prefixes still match), so we can find
# them in ANY Windows Terminal window, select the tab, and raise its window. No tab indexes.
function Get-TerminalTabs {
    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes -ErrorAction Stop
        $AE = [System.Windows.Automation.AutomationElement]
        $winCond = New-Object System.Windows.Automation.PropertyCondition($AE::ClassNameProperty, 'CASCADIA_HOSTING_WINDOW_CLASS')
        $tabCond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
        foreach ($w in $AE::RootElement.FindAll('Children', $winCond)) {
            foreach ($t in $w.FindAll('Descendants', $tabCond)) {
                [pscustomobject]@{ Title = $t.Current.Name; Window = $w; Tab = $t }
            }
        }
    } catch { Write-Verbose "UI Automation unavailable: $_" }
}

# Project names that currently have a cc:<name> or sh:<name> tab open (legacy claude-code-/shell- prefixes too).
function Get-RunningNames {
    @(Get-TerminalTabs | ForEach-Object { if ($_.Title -match '^(?:cc:|sh:|claude-code-|shell-)(.+)$') { $Matches[1] } } | Select-Object -Unique)
}

# Select the project's harness tab (else its shell tab) and raise the window. Returns $true if found.
function Initialize-WinApi {
    if ('WoWin' -as [type]) { return }
    Add-Type @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text;
public static class WoWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int ht, uint flags);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  // Title bar text of a window ("" if none); the status notification skips a project whose terminal tab is in front.
  public static string Title(IntPtr h) { StringBuilder t = new StringBuilder(512); GetWindowText(h, t, 512); return t.ToString(); }
  // Visible top-level WinForms windows (any process but exceptPid) whose title starts with the prefix: "title" strings, handles in the same order.
  public static string[] FindForms(string prefix, int exceptPid) {
    List<string> found = new List<string>();
    EnumWindows(delegate (IntPtr h, IntPtr l) {
      if (!IsWindowVisible(h)) return true;
      uint pid; GetWindowThreadProcessId(h, out pid); if ((int)pid == exceptPid) return true;
      StringBuilder cls = new StringBuilder(256); GetClassName(h, cls, 256);
      if (!cls.ToString().StartsWith("WindowsForms10.Window")) return true;
      StringBuilder t = new StringBuilder(512); GetWindowText(h, t, 512);
      if (t.ToString().StartsWith(prefix, StringComparison.Ordinal)) found.Add(((long)h).ToString() + "|" + t.ToString());
      return true;
    }, IntPtr.Zero);
    return found.ToArray();
  }
}
'@
}

# ---------------------------------------------------------------- window arrangement (tile on launch, saved layouts)
# One entry per Windows Terminal window: its handle and the project its cc:/sh: tabs name.
function Get-TerminalWindows {
    $byHandle = [ordered]@{}
    foreach ($t in @(Get-TerminalTabs)) {
        $h = [int64]$t.Window.Current.NativeWindowHandle
        if (-not $byHandle.Contains($h)) { $byHandle[$h] = [pscustomobject]@{ Handle = $h; Name = $null; Sh = $null } }
        if ($t.Title -match '^(?:cc:|claude-code-)(.+)$' -and -not $byHandle[$h].Name) { $byHandle[$h].Name = $Matches[1] }
        elseif ($t.Title -match '^(?:sh:|shell-)(.+)$' -and -not $byHandle[$h].Sh) { $byHandle[$h].Sh = $Matches[1] }
    }
    foreach ($w in $byHandle.Values) { if (-not $w.Name) { $w.Name = $w.Sh } }
    @($byHandle.Values)
}

# Identifies the monitor setup so a saved layout is only reused when the screens are the same.
function Get-ScreenSignature {
    Add-Type -AssemblyName System.Windows.Forms
    (@([System.Windows.Forms.Screen]::AllScreens | Sort-Object DeviceName | ForEach-Object { "$($_.Bounds.X),$($_.Bounds.Y),$($_.Bounds.Width)x$($_.Bounds.Height)" }) -join '|')
}

function Get-SavedLayout {
    $f = Join-Path $ConfigDir 'layouts.json'
    if (-not (Test-Path -LiteralPath $f)) { return @{} }
    try {
        $all = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        $set = $all.PSObject.Properties[(Get-ScreenSignature)]
        $out = @{}
        if ($set) { foreach ($p in $set.Value.PSObject.Properties) { $out[$p.Name] = $p.Value } }
        return $out
    } catch { Write-Warning "Could not read layouts.json: $_"; return @{} }
}

# Record where each open project's window is (for the current monitor setup). Returns how many were saved.
function Save-WindowLayout {
    Initialize-WinApi
    $f = Join-Path $ConfigDir 'layouts.json'
    $all = [ordered]@{}
    if (Test-Path -LiteralPath $f) {
        try { foreach ($p in (Get-Content -LiteralPath $f -Raw | ConvertFrom-Json).PSObject.Properties) { $all[$p.Name] = $p.Value } } catch { Write-AppLog "could not read layouts.json: $_" }
    }
    $sig = Get-ScreenSignature
    $cur = [ordered]@{}
    if ($all.Contains($sig)) { foreach ($p in $all[$sig].PSObject.Properties) { $cur[$p.Name] = $p.Value } }
    $n = 0
    foreach ($w in @(Get-TerminalWindows)) {
        if (-not $w.Name) { continue }
        $h = [IntPtr]$w.Handle
        if ([WoWin]::IsIconic($h)) { continue }
        $r = New-Object WoWin+RECT
        if (-not [WoWin]::GetWindowRect($h, [ref]$r)) { continue }
        $cur[$w.Name] = [pscustomobject]@{ x = $r.Left; y = $r.Top; w = $r.Right - $r.Left; h = $r.Bottom - $r.Top; max = [bool][WoWin]::IsZoomed($h) }
        $n++
    }
    $all[$sig] = [pscustomobject]$cur
    New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
    ([pscustomobject]$all | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $f -Encoding UTF8
    return $n
}

function Set-WindowRect([int64]$Handle, [int]$X, [int]$Y, [int]$W, [int]$H, [bool]$Maximize = $false, [bool]$Raise = $false) {
    Initialize-WinApi
    $p = [IntPtr]$Handle
    [void][WoWin]::ShowWindow($p, 9)                                   # restore if minimized / maximized
    $flags = 0x0014   # SWP_NOZORDER | SWP_NOACTIVATE
    if ($Raise) { $flags = 0x0010 }   # keep z-order logic: place on top (used by cascade so later windows sit above earlier ones)
    [void][WoWin]::SetWindowPos($p, [IntPtr]::Zero, $X, $Y, $W, $H, $flags)
    if ($Maximize) { [void][WoWin]::ShowWindow($p, 3) }
}

# After launching, wait for the new windows (those not in $Before) to show up, then give each its saved spot,
# and tile the rest in a grid on the primary screen's work area.
function Invoke-WindowArrangement([int64[]]$Before, [string[]]$Names) {
    $useSaved = [bool]$cfg.restoreLayouts; $useTile = [bool]$cfg.arrangeOnLaunch; $style = [string]$cfg.arrangeStyle; if (-not $style) { $style = 'cascade' }
    if (-not $useSaved -and -not $useTile) { return }
    $saved = @{}; if ($useSaved) { $saved = Get-SavedLayout }
    if (-not $useTile -and -not ($Names | Where-Object { $saved.ContainsKey($_) })) { return }
    if ($useTile -and $Names.Count -lt 2 -and -not ($Names | Where-Object { $saved.ContainsKey($_) })) { return }
    $deadline = (Get-Date).AddSeconds(15); $found = @()
    do {
        Start-Sleep -Milliseconds 400
        $found = @(Get-TerminalWindows | Where-Object { $Before -notcontains $_.Handle -and $Names -contains $_.Name })
    } while ($found.Count -lt $Names.Count -and (Get-Date) -lt $deadline)
    if (-not $found.Count) { return }
    $st = 'none'; if ($useTile) { $st = $style }
    [void](Set-WindowArrangement $found $Names $saved $st)
}

# Place windows at their saved spot where one exists; arrange the others (2 or more) on the primary screen.
# $Style: cascade | grid | columns | rows | resize (default size, same position) | none (only restore saved spots).
# Cascade and resize use the default window size (windowWidth x windowHeight), clamped to the work area.
# Returns the number of windows moved.
function Set-WindowArrangement($Windows, [string[]]$Names, $Saved, [string]$Style) {
    Add-Type -AssemblyName System.Windows.Forms
    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    if ($cfg.keepDesktopIconsClear) {
        # Start at desktop-icon row 2, column 2 so the first column and row of desktop shortcuts stay visible.
        Initialize-WinApi
        $ix = [WoWin]::GetSystemMetrics(38); $iy = [WoWin]::GetSystemMetrics(39)   # SM_CXICONSPACING / SM_CYICONSPACING
        if ($ix -gt 0 -and $iy -gt 0 -and $ix -lt $wa.Width / 3 -and $iy -lt $wa.Height / 3) {
            $wa = New-Object System.Drawing.Rectangle(($wa.X + $ix), ($wa.Y + $iy), ($wa.Width - $ix), ($wa.Height - $iy))
        }
    }
    $dw = [Math]::Min([int]$cfg.windowWidth, $wa.Width); $dh = [Math]::Min([int]$cfg.windowHeight, $wa.Height)
    if ($dw -lt 300) { $dw = [Math]::Min(1100, $wa.Width) }; if ($dh -lt 200) { $dh = [Math]::Min(750, $wa.Height) }
    if ($Style -eq 'resize') {
        # Back to the default size; keep each window's top-left (nudged so it stays on its screen).
        Initialize-WinApi
        $moved = 0
        foreach ($w in $Windows) {
            $r = New-Object WoWin+RECT
            if (-not [WoWin]::GetWindowRect([IntPtr]$w.Handle, [ref]$r)) { continue }
            $scr = [System.Windows.Forms.Screen]::FromPoint((New-Object System.Drawing.Point(($r.Left + 40), ($r.Top + 40)))).WorkingArea
            $ww = [Math]::Min($dw, $scr.Width); $hh = [Math]::Min($dh, $scr.Height)
            $x = [Math]::Max($scr.X, [Math]::Min($r.Left, $scr.Right - $ww)); $y = [Math]::Max($scr.Y, [Math]::Min($r.Top, $scr.Bottom - $hh))
            Set-WindowRect $w.Handle $x $y $ww $hh
            $moved++
        }
        return $moved
    }
    $byName = @{}; foreach ($w in $Windows) { $byName[$w.Name] = $w }
    $rest = @(); $moved = 0
    foreach ($n in $Names) {
        if (-not $byName.ContainsKey($n)) { continue }
        if ($Saved.ContainsKey($n)) { $s = $Saved[$n]; Set-WindowRect $byName[$n].Handle $s.x $s.y $s.w $s.h ([bool]$s.max); $moved++ }
        else { $rest += $byName[$n] }
    }
    # The Wrangler's own window (KeepSize) is not part of the overlap; it is parked beside the cascade below.
    $self = @($rest | Where-Object { $_.KeepSize }); $rest = @($rest | Where-Object { -not $_.KeepSize })
    if ($Style -eq 'none' -or ($rest.Count + $self.Count) -lt 2) { return $moved }
    if ($Style -eq 'cascade') {
        # Overlapping windows, each offset down-right so every title bar stays visible; later windows sit on top.
        $step = 48
        $w = $dw; $h = $dh
        $slots = [Math]::Max(1, [Math]::Min([int][Math]::Floor(($wa.Width - $w) / $step), [int][Math]::Floor(($wa.Height - $h) / $step)) + 1)
        $maxRight = $wa.X
        for ($i = 0; $i -lt $rest.Count; $i++) {
            $k = $i % $slots
            Set-WindowRect $rest[$i].Handle ($wa.X + $k * $step) ($wa.Y + $k * $step) $w $h $false $true
            $maxRight = [Math]::Max($maxRight, $wa.X + $k * $step + $w)
            $moved++
        }
        # Wrangler: top aligned with the first window, just right of the last one so it never hides behind them.
        # If the screen has no room for that, it sits against the right edge of the work area instead.
        foreach ($sw in $self) {
            $rr = New-Object WoWin+RECT
            if (-not [WoWin]::GetWindowRect([IntPtr][int64]$sw.Handle, [ref]$rr)) { continue }
            $pw = $rr.Right - $rr.Left; $ph = $rr.Bottom - $rr.Top
            $x = $maxRight + 8
            if ($x + $pw -gt $wa.Right) { $x = [Math]::Max($wa.X, $wa.Right - $pw) }
            $y = $wa.Y; if ($y + $ph -gt $wa.Bottom) { $y = [Math]::Max($wa.Y, $wa.Bottom - $ph) }
            Set-WindowRect $sw.Handle $x $y $pw $ph $false $true
            $moved++
        }
        return $moved
    }
    switch ($Style) {
        'columns' { $cols = $rest.Count; $rows = 1 }
        'rows'    { $cols = 1; $rows = $rest.Count }
        default   { $cols = [int][Math]::Ceiling([Math]::Sqrt($rest.Count)); $rows = [int][Math]::Ceiling($rest.Count / $cols) }
    }
    $cw = [int][Math]::Floor($wa.Width / $cols); $ch = [int][Math]::Floor($wa.Height / $rows)
    for ($i = 0; $i -lt $rest.Count; $i++) {
        Set-WindowRect $rest[$i].Handle ($wa.X + ($i % $cols) * $cw) ($wa.Y + [Math]::Floor($i / $cols) * $ch) $cw $ch
        $moved++
    }
    return $moved
}

# On demand: arrange every open project window (saved spots first, unless -IgnoreSaved; the rest per $Style).
function Invoke-ArrangeOpen([string]$Style = 'cascade', [bool]$IgnoreSaved = $false) {
    $wins = @(Get-TerminalWindows | Where-Object { $_.Name } | Sort-Object Name)
    if (-not $wins.Count) { return 0 }
    $saved = @{}; if ($cfg.restoreLayouts -and -not $IgnoreSaved) { $saved = Get-SavedLayout }
    return (Set-WindowArrangement $wins @($wins | ForEach-Object { $_.Name }) $saved $Style)
}

# Hotkey action: discover the open workspace windows, restore minimized ones, cascade them (ignoring saved
# positions, like Arrange > Cascade), and bring them to the front with the last one active. Returns the window count.
function Invoke-CascadeFront([int64]$SelfHandle = 0) {
    $wins = @(Get-TerminalWindows | Where-Object { $_.Name } | Sort-Object Name)
    Initialize-WinApi
    if ($SelfHandle) {   # the Wrangler joins the cascade as the last (topmost) window, keeping its own size
        $wins += [pscustomobject]@{ Handle = $SelfHandle; Name = "~$AppName"; Sh = $null; KeepSize = $true }
    }
    if (-not $wins.Count) { return 0 }
    foreach ($w in $wins) { if ([WoWin]::IsIconic([IntPtr][int64]$w.Handle)) { [void][WoWin]::ShowWindow([IntPtr][int64]$w.Handle, 9) } }
    [void](Set-WindowArrangement $wins @($wins | ForEach-Object { $_.Name }) @{} 'cascade')
    # A tap of Alt lets SetForegroundWindow succeed when launched from a shortcut hotkey rather than from a focused window.
    [WoWin]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero); [WoWin]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    [void][WoWin]::SetForegroundWindow([IntPtr][int64]$wins[-1].Handle)
    return @($wins | Where-Object { -not $_.KeepSize }).Count
}

# Global hotkey (only while the picker is open): "Ctrl+Alt+W" -> modifiers + virtual-key, or $null if it can't be parsed.
function ConvertTo-HotkeySpec([string]$Text) {
    if (-not $Text -or -not $Text.Trim()) { return $null }
    Add-Type -AssemblyName System.Windows.Forms
    $mods = 0; $vk = 0
    foreach ($t in ($Text -split '\+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
        switch -Regex ($t) {
            '^(ctrl|control)$' { $mods = $mods -bor 2; continue }
            '^alt$'            { $mods = $mods -bor 1; continue }
            '^shift$'          { $mods = $mods -bor 4; continue }
            '^(win|windows)$'  { $mods = $mods -bor 8; continue }
            default {
                $name = $t; if ($name -match '^\d$') { $name = "D$name" }
                try { $vk = [int][System.Enum]::Parse([System.Windows.Forms.Keys], $name, $true) } catch { return $null }
            }
        }
    }
    if (-not $vk -or -not $mods) { return $null }   # a bare key would steal normal typing system-wide
    @{ Mods = [uint32]$mods; Vk = [uint32]$vk }
}

function Initialize-HotkeyType {
    if ('WoHotkey' -as [type]) { return }
    Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class WoHotkey : IMessageFilter {
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    public event EventHandler Pressed;
    const int Id = 0x5743;
    public bool Register(uint mods, uint vk) { Application.AddMessageFilter(this); return RegisterHotKey(IntPtr.Zero, Id, mods | 0x4000, vk); }
    public void Unregister() { UnregisterHotKey(IntPtr.Zero, Id); Application.RemoveMessageFilter(this); }
    public bool PreFilterMessage(ref Message m) {
        if (m.Msg == 0x0312 && m.WParam.ToInt32() == Id) { EventHandler h = Pressed; if (h != null) h(this, EventArgs.Empty); return true; }
        return false;
    }
}
"@
}

function Switch-ToProject([string]$Name, [string]$Tab = 'any') {
    Initialize-WinApi
    $tabs = @(Get-TerminalTabs)
    $hit = $null
    if ($Tab -ne 'shell') { $hit = $tabs | Where-Object { $_.Title -ieq "cc:$Name" -or $_.Title -ieq "claude-code-$Name" } | Select-Object -First 1 }
    if (-not $hit -and $Tab -ne 'claude') { $hit = $tabs | Where-Object { $_.Title -ieq "sh:$Name" -or $_.Title -ieq "shell-$Name" } | Select-Object -First 1 }
    if (-not $hit) { return $false }
    try { $hit.Tab.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select() } catch { }
    $h = [IntPtr]$hit.Window.Current.NativeWindowHandle
    if ([WoWin]::IsIconic($h)) { [void][WoWin]::ShowWindow($h, 9) }
    # A tap of Alt lets SetForegroundWindow succeed when we aren't the foreground process (e.g. -Focus from a script).
    [WoWin]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero); [WoWin]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    [void][WoWin]::SetForegroundWindow($h)
    return $true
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

# Hosting providers for "create remote repository". github -> gh, gitlab -> glab, azure -> az repos;
# 'url' just attaches an existing remote URL (works with any host, e.g. Bitbucket).
$GitProviders = @{
    github = @{ Label = 'GitHub';       Cli = 'gh';   Install = "Install the GitHub CLI from https://cli.github.com, then run 'gh auth login'."; OwnerLabel = 'Owner (organization):';        OwnerHint = 'blank = your own account' }
    gitlab = @{ Label = 'GitLab';       Cli = 'glab'; Install = "Install the GitLab CLI from https://gitlab.com/gitlab-org/cli, then run 'glab auth login'.";   OwnerLabel = 'Group / namespace:';           OwnerHint = 'e.g. my-group/sub-group; blank = your own namespace' }
    azure  = @{ Label = 'Azure DevOps'; Cli = 'az';   Install = "Install the Azure CLI (https://aka.ms/installazurecli), then run 'az extension add --name azure-devops' and 'az login'."; OwnerLabel = 'Organization/Project:'; OwnerHint = 'e.g. my-org/my-project' }
}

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

# Non-UI core. $Op: 'init' | 'remote'. $Opts (remote): Provider (github|gitlab|azure|url), Owner ('' = your own account),
# Name, Visibility, Push, Host (gitlab), Url (url). Returns { Ok, Message }.
# ---------------------------------------------------------------- app log and diagnostics (text for issue reports)
# Startup timing: a mark per stage, written to app.log as one line when the window first shows (so slow starts can be diagnosed from real numbers).
function Add-StartupMark([string]$Name) { try { [void]$script:StartMarks.Add(@{ N = $Name; T = [int]$script:StartClock.ElapsedMilliseconds }) } catch { } }
function Write-StartupLog {
    try {
        $prev = 0; $parts = @()
        foreach ($m in @($script:StartMarks)) { $parts += ('{0} {1} ms' -f $m.N, ($m.T - $prev)); $prev = $m.T }
        Write-AppLog ('Startup: {0} ms to window{1}: {2}' -f $prev, $(if ($Restarted) { ' (restart)' } else { '' }), ($parts -join ', '))
    } catch { }
}
function Write-AppLog([string]$Message) {
    try {
        New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
        $f = Join-Path $ConfigDir 'app.log'
        if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt 512KB) { $keep = @(Get-Content -LiteralPath $f -Tail 300); Set-Content -LiteralPath $f -Value $keep -Encoding UTF8 }
        Add-Content -LiteralPath $f -Value ("{0}  v{1}  {2}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $AppVersion, (($Message -replace "\r?\n", ' | ').Trim())) -Encoding UTF8
    } catch { }
}
# Plain text to paste into an issue: versions plus the recent log, with the user name and home folder masked. No settings values, no secrets.
function Get-DiagnosticsText {
    $mask = { param($t) $t = [string]$t; $t = $t.Replace([string]$env:USERPROFILE, '%USERPROFILE%'); if ($env:USERNAME) { $t = $t.Replace([string]$env:USERNAME, '<user>') }; $t }
    $tool = { param($c, $a) try { [string](& $c @a 2>&1 | Select-Object -First 1) } catch { 'not found' } }
    $lines = @(
        "$AppName v$AppVersion",
        "OS: $([Environment]::OSVersion.VersionString)   PowerShell: $($PSVersionTable.PSVersion)",
        "git: $(& $tool 'git' @('--version'))   gh: $(& $tool 'gh' @('--version'))   wt: $(if (Get-Command wt.exe -ErrorAction SilentlyContinue) { 'found' } else { 'not found' })",
        "Project folders configured: $(@($Roots).Count)   showCost: $($cfg.showCost)   showStatus: $($cfg.showStatus)",
        '',
        'Recent log:'
    )
    $f = Join-Path $ConfigDir 'app.log'
    if (Test-Path -LiteralPath $f) { $lines += @(Get-Content -LiteralPath $f -Tail 60) } else { $lines += '(log is empty)' }
    & $mask ($lines -join "`r`n")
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

# Dialog for New remote on GitHub. Returns $null (cancelled) or { Owner, Name, Visibility, Push }.
function Show-NewRemoteDialog($OwnerForm, [string]$ProjectName, [bool]$IsGit, [bool]$HasCommits, [string[]]$Owners, [string]$DefaultOwner, [string]$DefaultVisibility, [string]$Provider = 'github', [string]$PersonalLogin = '', [string]$CurrentBranch = '') {
    $PL = $GitProviders[$Provider].Label; $OwnerLabel = $GitProviders[$Provider].OwnerLabel; $OwnerHint = $GitProviders[$Provider].OwnerHint
    $dlg = New-ThemedForm
    $dlg.Text = "New $PL repository for $ProjectName"; $dlg.ClientSize = New-Object System.Drawing.Size(480, 250)
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'
    $mk = {
        param($text, $y)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $text; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point(12, ($y + 4)); $l
    }
    $cboOwner = New-Object System.Windows.Forms.ComboBox
    $cboOwner.Location = New-Object System.Drawing.Point(140, 12); $cboOwner.Width = 320; $cboOwner.DropDownStyle = 'DropDown'
    foreach ($o in $Owners) { [void]$cboOwner.Items.Add($o) }
    $cboOwner.Text = $DefaultOwner
    $txtName = New-Object System.Windows.Forms.TextBox
    $txtName.Location = New-Object System.Drawing.Point(140, 44); $txtName.Width = 320; $txtName.Text = (ConvertTo-RepoName $ProjectName)
    $cboVis = New-Object System.Windows.Forms.ComboBox
    $cboVis.Location = New-Object System.Drawing.Point(140, 76); $cboVis.Width = 120; $cboVis.DropDownStyle = 'DropDownList'
    foreach ($v in 'private','internal','public') { [void]$cboVis.Items.Add($v) }
    $cboVis.SelectedItem = $DefaultVisibility; if ($cboVis.SelectedIndex -lt 0) { $cboVis.SelectedIndex = 0 }
    $chkPush = New-Object System.Windows.Forms.CheckBox
    $chkPush.Location = New-Object System.Drawing.Point(140, 106); $chkPush.AutoSize = $true
    if ($HasCommits) { $chkPush.Text = 'Push the current branch'; $chkPush.Checked = $true }
    else { $chkPush.Text = 'Push the current branch (no commits yet)'; $chkPush.Enabled = $false }
    $summary = New-Object System.Windows.Forms.Label
    $summary.Location = New-Object System.Drawing.Point(12, 140); $summary.Size = New-Object System.Drawing.Size(456, 60)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'Create'; $ok.Location = New-Object System.Drawing.Point(274, 210); $ok.Size = New-Object System.Drawing.Size(90, 28)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(374, 210); $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
    $dlg.Controls.AddRange(@((& $mk $OwnerLabel 12), $cboOwner, (& $mk 'Repository name:' 44), $txtName, (& $mk 'Visibility:' 76), $cboVis, $chkPush, $summary, $ok, $cancel))
    $tip = New-ThemedToolTip
    $tip.SetToolTip($cboOwner, "Where to create the repository (pick one or type it); $OwnerHint. Organizations you list under gitOpsTargets in config.json appear here.")
    $tip.SetToolTip($txtName, 'Name of the new repository (letters, digits, ".", "-" and "_"). Defaults to the folder name.')
    $tip.SetToolTip($cboVis, 'Who can see the repository: private (only you / your org), internal (your enterprise) or public.')
    $tip.SetToolTip($chkPush, 'Also push the current branch to the new repository right after creating it. Needs at least one commit.')
    $tip.SetToolTip($ok, "Create the repository on $PL and add it to this project as 'origin'. Runs git init first if the folder is not a repository yet.")
    $tip.SetToolTip($cancel, 'Close this dialog without creating anything.')
    if ($Provider -eq 'azure') { $cboVis.Enabled = $false; $tip.SetToolTip($cboVis, 'Azure DevOps repositories take their visibility from the project.') }

    $update = {
        $owner = $cboOwner.Text.Trim(); $full = $txtName.Text.Trim()
        if ($owner) { $full = "$owner/$full" } else { $full = "$full (your account)" }
        $visTxt = " as $($cboVis.SelectedItem)"; if ($Provider -eq 'azure') { $visTxt = '' }
        $s = "This will create $full on $PL$visTxt and add it to this project as 'origin'."
        if (-not $IsGit) { $s = "This will run 'git init' in the project, then create $full on $PL$visTxt and add it as 'origin'." }
        if ($chkPush.Checked) { $s += ' The current branch is pushed.' }
        if ($CurrentBranch -eq 'master') { $s += " Note: the local branch is 'master', which becomes the default branch on the host (use Git > Rename branch to main... first if you prefer main)." }
        $summary.Text = $s
    }.GetNewClosure()
    $cboOwner.Add_TextChanged($update); $txtName.Add_TextChanged($update); $cboVis.Add_SelectedIndexChanged($update); $chkPush.Add_CheckedChanged($update)
    & $update
    $ok.Add_Click({
        if ($txtName.Text.Trim() -notmatch '^[A-Za-z0-9._-]+$') {
            [void][System.Windows.Forms.MessageBox]::Show($dlg, 'Repository names can use only letters, digits, ".", "-" and "_".', "New $PL repository", 'OK', 'Warning')
            return
        }
        $ow = $cboOwner.Text.Trim()
        $okOwner = switch ($Provider) { 'github' { (-not $ow) -or ($ow -match '^[A-Za-z0-9-]+$') } 'gitlab' { (-not $ow) -or ($ow -match '^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$') } default { $ow -match '^[^/\s]+/[^/\s]+$' } }
        if (-not $okOwner) {
            [void][System.Windows.Forms.MessageBox]::Show($dlg, "That is not a valid $($OwnerLabel.TrimEnd(':')) ($OwnerHint).", "New $PL repository", 'OK', 'Warning')
            return
        }
        if ($Provider -eq 'github' -and [string]$cboVis.SelectedItem -eq 'internal' -and (-not $ow -or ($PersonalLogin -and $ow -ieq $PersonalLogin))) {
            [void][System.Windows.Forms.MessageBox]::Show($dlg, "GitHub 'internal' repositories exist only inside an organization. For your personal account choose 'private' or 'public'.", "New $PL repository", 'OK', 'Warning')
            return
        }
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK; $dlg.Close()
    }.GetNewClosure())

    $res = $dlg.ShowDialog($OwnerForm)
    $out = $null
    if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
        $out = [pscustomobject]@{ Provider = $Provider; Owner = $cboOwner.Text.Trim(); Name = $txtName.Text.Trim(); Visibility = [string]$cboVis.SelectedItem; Push = ($chkPush.Enabled -and $chkPush.Checked) }
    }
    $dlg.Dispose()
    $out
}

# Small dialog: attach an existing remote by URL. Returns $null or { Provider='url'; Url; Push }.
function Show-AddRemoteDialog($OwnerForm, [string]$ProjectName, [bool]$HasCommits) {
    $dlg = New-ThemedForm
    $dlg.Text = "Add existing remote for $ProjectName"; $dlg.ClientSize = New-Object System.Drawing.Size(480, 150)
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'
    $l = New-Object System.Windows.Forms.Label; $l.Text = 'Remote URL:'; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point(12, 16)
    $txt = New-Object System.Windows.Forms.TextBox; $txt.Location = New-Object System.Drawing.Point(100, 12); $txt.Width = 360
    $chk = New-Object System.Windows.Forms.CheckBox; $chk.Location = New-Object System.Drawing.Point(100, 44); $chk.AutoSize = $true
    if ($HasCommits) { $chk.Text = 'Push the current branch'; $chk.Checked = $true } else { $chk.Text = 'Push the current branch (no commits yet)'; $chk.Enabled = $false }
    $note = New-Object System.Windows.Forms.Label; $note.Location = New-Object System.Drawing.Point(12, 74); $note.Size = New-Object System.Drawing.Size(456, 32)
    $note.Text = "Create the empty repository on your host first (GitHub, GitLab, Bitbucket, Azure DevOps, ...), then paste its URL. It is added as 'origin'."
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Add'; $ok.Location = New-Object System.Drawing.Point(274, 112); $ok.Size = New-Object System.Drawing.Size(90, 28)
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(374, 112); $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
    $dlg.Controls.AddRange(@($l, $txt, $chk, $note, $ok, $cancel))
    $tip = New-ThemedToolTip
    $tip.SetToolTip($txt, 'The URL of a repository you already created, e.g. https://host/owner/repo.git or git@host:owner/repo.git.')
    $tip.SetToolTip($chk, 'Also push the current branch to that remote right after adding it. Needs at least one commit.')
    $tip.SetToolTip($ok, "Add this URL to the project as 'origin'. Nothing is created on the host.")
    $tip.SetToolTip($cancel, 'Close this dialog without changing anything.')
    $ok.Add_Click({
        if ($txt.Text.Trim() -notmatch '^(https?://|ssh://|git://|[^@\s]+@[^:\s]+:)\S+$') {
            [void][System.Windows.Forms.MessageBox]::Show($dlg, 'Enter a git remote URL such as https://host/owner/repo.git or git@host:owner/repo.git.', 'Add existing remote', 'OK', 'Warning'); return
        }
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK; $dlg.Close()
    }.GetNewClosure())
    $res = $dlg.ShowDialog($OwnerForm); $out = $null
    if ($res -eq [System.Windows.Forms.DialogResult]::OK) { $out = [pscustomobject]@{ Provider = 'url'; Url = $txt.Text.Trim(); Push = ($chk.Enabled -and $chk.Checked) } }
    $dlg.Dispose(); $out
}

# Settings > Hidden folders...: the folder names hidden from the list (config `ignore`). Returns the names to keep hidden, or $null if cancelled.
function Show-HiddenFoldersDialog($OwnerForm, [string[]]$Names) {
    $dlg = New-ThemedForm
    $dlg.Text = 'Hidden folders'; $dlg.ClientSize = New-Object System.Drawing.Size(420, 300)
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'
    $l = New-Object System.Windows.Forms.Label; $l.AutoSize = $false; $l.Location = New-Object System.Drawing.Point(12, 10); $l.Size = New-Object System.Drawing.Size(396, 34)
    $l.Text = 'These folder names are left out of the project list. Select the ones to show again.'
    $lb = New-Object System.Windows.Forms.ListBox; $lb.SelectionMode = 'MultiExtended'; $lb.Location = New-Object System.Drawing.Point(12, 48); $lb.Size = New-Object System.Drawing.Size(396, 200)
    [void]$lb.Items.AddRange([object[]]@($Names))
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Show again'; $ok.Location = New-Object System.Drawing.Point(208, 258); $ok.Size = New-Object System.Drawing.Size(100, 28)
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(318, 258); $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
    $dlg.Controls.AddRange(@($l, $lb, $ok, $cancel))
    $tip = New-ThemedToolTip
    $tip.SetToolTip($ok, 'Remove the selected names from the hidden list. They are listed again right away.')
    $tip.SetToolTip($lb, 'Folder names saved as "ignore" in config.json. Hold Ctrl or Shift to select several.')
    $ok.Add_Click({
        if ($lb.SelectedItems.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show($dlg, 'Select the folders to show again first.', 'Hidden folders', 'OK', 'Information'); return }
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK; $dlg.Close()
    }.GetNewClosure())
    $res = $dlg.ShowDialog($OwnerForm); $out = $null
    if ($res -eq [System.Windows.Forms.DialogResult]::OK) { $gone = @($lb.SelectedItems | ForEach-Object { [string]$_ }); $out = @($Names | Where-Object { $gone -notcontains $_ }) }
    $dlg.Dispose()
    if ($null -eq $out) { return $null }
    , $out
}

# Read-only text in a themed window with a Copy button: for long messages, commands and listings that do not fit the picker's one-line status.
function Show-TextDialog($OwnerForm, [string]$Title, [string]$Text, [string]$Intro = '') {
    $dlg = New-ThemedForm
    $dlg.Text = $Title; $dlg.ClientSize = New-Object System.Drawing.Size(780, 460); $dlg.StartPosition = 'CenterParent'; $dlg.MinimizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.MinimumSize = New-Object System.Drawing.Size(420, 260)
    $y = 10
    if ($Intro) {
        $l = New-Object System.Windows.Forms.Label; $l.AutoSize = $false; $l.UseMnemonic = $false; $l.Text = $Intro
        $l.Location = New-Object System.Drawing.Point(12, 10); $l.Size = New-Object System.Drawing.Size(756, 40); $l.Anchor = 'Top,Left,Right'; $dlg.Controls.Add($l); $y = 54
    }
    $tb = New-Object System.Windows.Forms.TextBox; $tb.Multiline = $true; $tb.ReadOnly = $true; $tb.ScrollBars = 'Both'; $tb.WordWrap = $false
    $tb.Location = New-Object System.Drawing.Point(12, $y); $tb.Size = New-Object System.Drawing.Size(756, (410 - $y)); $tb.Anchor = 'Top,Bottom,Left,Right'
    $tb.Text = ($Text -replace "(?<!\r)\n", "`r`n"); $tb.SelectionStart = 0; $tb.SelectionLength = 0
    $copy = New-Object System.Windows.Forms.Button; $copy.Text = 'Copy'; $copy.Size = New-Object System.Drawing.Size(90, 28); $copy.Location = New-Object System.Drawing.Point(578, 422); $copy.Anchor = 'Bottom,Right'
    $close = New-Object System.Windows.Forms.Button; $close.Text = 'Close'; $close.Size = New-Object System.Drawing.Size(90, 28); $close.Location = New-Object System.Drawing.Point(678, 422); $close.Anchor = 'Bottom,Right'
    $close.DialogResult = [System.Windows.Forms.DialogResult]::Cancel; $dlg.CancelButton = $close; $dlg.AcceptButton = $close
    $dlg.Controls.AddRange(@($tb, $copy, $close))
    $copy.Add_Click({ try { [System.Windows.Forms.Clipboard]::SetText($tb.Text); $copy.Text = 'Copied' } catch { $copy.Text = 'Not copied' } }.GetNewClosure())
    [void]$dlg.ShowDialog($OwnerForm); $dlg.Dispose()
}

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

# The window every deletion has to pass through: shows exactly what will run, the checks behind it, how to get the folders back, and asks you to tick the
# acknowledgement when there are warnings. $Targets are Safe/Review assessments. Returns $true to go ahead. $Fn.Preview builds the "What gets deleted" text, $Fn.ShowText shows it.
function Show-CleanupConfirmDialog($OwnerForm, $Targets, [hashtable]$Fn, [int]$Parallel = 3, [bool]$DryRun = $false) {
    $Targets = @($Targets)
    $n = $Targets.Count
    $total = [long]0; foreach ($t in $Targets) { if ($null -ne $t.SizeBytes) { $total += [long]$t.SizeBytes } }
    $warns = @(); foreach ($t in $Targets) { foreach ($w in @($t.Warnings)) { $warns += ($t.Name + ' - ' + $w) } }
    $dlg = New-ThemedForm
    $dlg.Text = $(if ($DryRun) { 'Delete local copies (dry run: nothing will be deleted)' } else { 'Delete local copies' })
    $dlg.ClientSize = New-Object System.Drawing.Size(900, 700); $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'; $dlg.ShowInTaskbar = $false
    $mk = {
        param($text, $x, $y, $w, $h)
        $l = New-Object System.Windows.Forms.Label; $l.AutoSize = $false; $l.UseMnemonic = $false; $l.Text = $text
        $l.Location = New-Object System.Drawing.Point($x, $y); $l.Size = New-Object System.Drawing.Size($w, $h); $l
    }
    $mt = {
        param($text, $x, $y, $w, $h)
        $t = New-Object System.Windows.Forms.TextBox; $t.Multiline = $true; $t.ReadOnly = $true; $t.ScrollBars = 'Both'; $t.WordWrap = $false
        $t.Location = New-Object System.Drawing.Point($x, $y); $t.Size = New-Object System.Drawing.Size($w, $h); $t.Text = ($text -replace "(?<!\r)\n", "`r`n"); $t
    }
    $what = $(if ($n -eq 1) { "this folder" } else { "these $n folders" })
    $onlyCopies = @($Targets | Where-Object { $_.OnlyCopy })
    $headText = "Permanently delete $what from this computer ($(Format-Bytes $total) in total)?  The commits are on the remote (checked just now), so a clone gets them back. Anything git does not track (see Warnings) is gone for good. Nothing is sent to the Recycle Bin."
    $archivedAll = (@($Targets | Where-Object { $_.Archive }).Count -eq $n)
    if ($archivedAll) { $headText = "Permanently delete $what from this computer ($(Format-Bytes $total) in total)?  " + $(if ($n -eq 1) { "It has been zipped and the zip was read back and verified (path and restore command below)." } else { "Each has been zipped and the zip was read back and verified (paths and restore commands below)." }) + " Links (junctions, symlinks) inside are not in the zip. Nothing is sent to the Recycle Bin." }
    elseif ($onlyCopies.Count) { $headText = "Permanently delete $what from this computer ($(Format-Bytes $total) in total)?  " + $(if ($onlyCopies.Count -eq $n) { "There is NO remote copy: this is the only copy there is and it cannot be brought back." } else { "$($onlyCopies.Count) of them have NO remote copy (" + (($onlyCopies | ForEach-Object { $_.Name }) -join ', ') + "): those cannot be brought back." }) + " Nothing is sent to the Recycle Bin." }
    $head = & $mk $headText 12 10 876 52
    $lv = New-Object System.Windows.Forms.ListView; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.HideSelection = $false; $lv.MultiSelect = $false; $lv.GridLines = $true
    $lv.Location = New-Object System.Drawing.Point(12, 68); $lv.Size = New-Object System.Drawing.Size(876, 110)
    foreach ($c in @(@('Folder (full path)', 380), @('Size', 70), @('Last used', 100), @('Remote', 300))) { [void]$lv.Columns.Add($c[0], $c[1]) }
    foreach ($t in $Targets) {
        $it = New-Object System.Windows.Forms.ListViewItem([string]$t.Path)
        [void]$it.SubItems.Add($(if ($null -ne $t.SizeBytes) { Format-Bytes $t.SizeBytes } else { '?' })); [void]$it.SubItems.Add($(if ($t.LastUsed) { ([datetime]$t.LastUsed).ToString('yyyy-MM-dd') } else { '' })); [void]$it.SubItems.Add($(if ($t.Archive) { 'zip: ' + [string]$t.Archive } elseif ($t.OnlyCopy) { '(none: only copy)' } else { [string]$t.Remote }))
        $it.Tag = $t; [void]$lv.Items.Add($it)
    }
    if ($lv.Items.Count) { $lv.Items[0].Selected = $true }
    $lCmd = & $mk "Exactly what will run (the same text is executed, once per folder; copy it to run it yourself instead):" 12 186 876 20
    $tCmd = & $mt (($Targets | ForEach-Object { $_.DeleteCommand }) -join "`n") 12 208 876 (22 + 17 * [Math]::Min(5, $n))
    $y2 = 208 + 22 + 17 * [Math]::Min(5, $n) + 8
    $lWarn = & $mk "Warnings (files that are not in any commit and would be lost):" 12 $y2 876 20
    $warnText = $(if ($warns.Count) { $warns -join "`n" } else { '(none)' })
    $tWarn = & $mt $warnText 12 ($y2 + 22) 876 56
    $chkAck = New-Object System.Windows.Forms.CheckBox; $chkAck.AutoSize = $false; $chkAck.Text = $(if ($archivedAll) { 'I have read the warnings. The zip is my copy of what git does not track.' } elseif ($onlyCopies.Count) { 'I have read the warnings. I understand deleting is permanent and a folder with no remote cannot be restored.' } else { 'I have read the warnings and accept losing those files.' }); $chkAck.Location = New-Object System.Drawing.Point(12, ($y2 + 82)); $chkAck.Size = New-Object System.Drawing.Size(876, 22)
    $chkAck.Visible = ($warns.Count -gt 0)
    $y3 = $y2 + 110
    $lBack = & $mk "To get a folder back later (these are not run):" 12 $y3 876 20
    $tBack = & $mt (($Targets | ForEach-Object { if ($_.CloneCommand) { $_.CloneCommand } else { "(none: $($_.Name) has no remote, so it cannot be restored)" } }) -join "`n") 12 ($y3 + 22) 876 (22 + 17 * [Math]::Min(3, $n))
    $y4 = $y3 + 22 + 22 + 17 * [Math]::Min(3, $n) + 8
    $lInfo = & $mk ("Just before each folder is deleted its checks run again against the remote; a folder that changed in the meantime is skipped. Up to $Parallel folders are deleted at once in the background, so the picker stays usable. Claude Code's saved conversations for these folders are not deleted.") 12 $y4 876 52
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Size = New-Object System.Drawing.Size(100, 30); $cancel.Location = New-Object System.Drawing.Point(560, ($y4 + 60)); $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $go = New-Object System.Windows.Forms.Button; $go.Text = $(if ($DryRun) { 'Dry run' } elseif ($n -eq 1) { 'Delete folder' } else { "Delete $n folders" }); $go.Size = New-Object System.Drawing.Size(210, 30); $go.Location = New-Object System.Drawing.Point(678, ($y4 + 60)); $go.Enabled = ($warns.Count -eq 0)
    $zf = 1.0; if ('WoTheme' -as [type]) { $zf = [Math]::Max(0.7, [WoTheme]::Zoom / 100.0) }
    $maxH = [int]([System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea.Height * 0.9 / $zf)
    $dlg.AutoScroll = $true
    $dlg.ClientSize = New-Object System.Drawing.Size(900, [Math]::Min(($y4 + 104), $maxH))
    $dlg.CancelButton = $cancel; $dlg.AcceptButton = $cancel   # Enter and Esc both cancel; deleting needs a deliberate click
    $dlg.Controls.AddRange(@($head, $lv, $lCmd, $tCmd, $lWarn, $tWarn, $chkAck, $lBack, $tBack, $lInfo, $cancel, $go))
    $refresh = { $go.Enabled = ($warns.Count -eq 0 -or $chkAck.Checked) }.GetNewClosure()
    $chkAck.Add_CheckedChanged($refresh)
    $go.Add_Click({ $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK; $dlg.Close() }.GetNewClosure())
    $dlg.Add_Shown({ $cancel.Focus() }.GetNewClosure())
    $res = $dlg.ShowDialog($OwnerForm); $dlg.Dispose()
    ($res -eq [System.Windows.Forms.DialogResult]::OK)
}

# The "Free up space" window: lists the projects that look removable (old, clean, on a remote), checks each one in the background against its remote,
# and deletes the ones you confirm, in parallel and in the background. $Opts: Mode (discover | selected), Days, Parallel, Open, Parents, Folders, AppPaths,
# RefIndex, DryRun. $Fn: scriptblocks into the script (Candidate, Args, StartAnalysis, Receive, Stop, Delete, Log, Preview, Confirm, ShowText).
# Returns @{ Deleted = paths; Freed = bytes }.
# Settings > Remote audit...: one row per project with a GitHub remote, what is open there and what needs you. $Fn: Start / Receive / Stop
# (Start-RemoteAudit and friends), WebUrl (ConvertTo-RemoteWebUrl), Open (open a URL), Available (is gh installed). Read-only; nothing runs until it opens.
function Show-RemoteAuditDialog($OwnerForm, $Rows, [hashtable]$Fn) {
    $themed = [bool]('WoTheme' -as [type])
    $st = @{ Task = $null; Total = 0; Got = 0; Items = @{}; NoRemote = 0 }
    $dlg = New-ThemedForm
    $dlg.Text = 'Remote audit: pull requests and issues waiting on your remotes'
    $dlg.ClientSize = New-Object System.Drawing.Size(1000, 620); $dlg.MinimumSize = New-Object System.Drawing.Size(760, 480); $dlg.StartPosition = 'CenterParent'; $dlg.ShowInTaskbar = $false; $dlg.MinimizeBox = $false

    $intro = New-Object System.Windows.Forms.Label; $intro.AutoSize = $false; $intro.UseMnemonic = $false; $intro.Location = New-Object System.Drawing.Point(12, 10); $intro.Size = New-Object System.Drawing.Size(976, 38); $intro.Anchor = 'Top,Left,Right'
    $intro.Text = 'Asks GitHub (through the gh command, read-only) what is open on each project''s remote. Needs attention = a review is requested of you, one of your pull requests has changes requested, conflicts or failing checks, or an issue is assigned to you. Select a project to see its items; double-click an item to open it.'
    $lv = New-Object System.Windows.Forms.ListView; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.GridLines = $true; $lv.HideSelection = $false; $lv.MultiSelect = $false
    $lv.Location = New-Object System.Drawing.Point(12, 52); $lv.Size = New-Object System.Drawing.Size(976, 270); $lv.Anchor = 'Top,Left,Right'
    foreach ($c in @(@('Project', 160), @('Repository', 190), @('Verdict', 105), @('Review asked', 85), @('My PRs to fix', 90), @('Issues for me', 85), @('Open PRs', 65), @('Open issues', 75), @('Oldest (days)', 80), @('Local', 130))) { [void]$lv.Columns.Add($c[0], $c[1]) }
    foreach ($i in 3..8) { $lv.Columns[$i].TextAlign = 'Right' }
    $sum = New-Object System.Windows.Forms.Label; $sum.AutoSize = $false; $sum.AutoEllipsis = $true; $sum.UseMnemonic = $false; $sum.Location = New-Object System.Drawing.Point(12, 328); $sum.Size = New-Object System.Drawing.Size(976, 20); $sum.Anchor = 'Top,Left,Right'
    $sum.ForeColor = [System.Drawing.SystemColors]::GrayText
    $det = New-Object System.Windows.Forms.ListView; $det.View = 'Details'; $det.FullRowSelect = $true; $det.GridLines = $true; $det.HideSelection = $false; $det.MultiSelect = $false
    $det.Location = New-Object System.Drawing.Point(12, 352); $det.Size = New-Object System.Drawing.Size(976, 218); $det.Anchor = 'Top,Bottom,Left,Right'
    foreach ($c in @(@('Kind', 55), @('#', 55), @('Title', 560), @('Why it needs you', 230), @('Idle (days)', 70))) { [void]$det.Columns.Add($c[0], $c[1]) }
    $det.Columns[1].TextAlign = 'Right'; $det.Columns[4].TextAlign = 'Right'
    $mk = { param($t, $x, $w, $anchor) $b = New-Object System.Windows.Forms.Button; $b.Text = $t; $b.Size = New-Object System.Drawing.Size($w, 28); $b.Location = New-Object System.Drawing.Point($x, 580); $b.Anchor = $anchor; $b }
    $bAgain = & $mk 'Check again' 12 110 'Bottom,Left'
    $bRepo = & $mk 'Open repository' 128 130 'Bottom,Left'
    $bItem = & $mk 'Open item' 264 100 'Bottom,Left'
    $bClose = & $mk 'Close' 906 82 'Bottom,Right'
    $bClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel; $dlg.CancelButton = $bClose
    $dlg.Controls.AddRange(@($intro, $lv, $sum, $det, $bAgain, $bRepo, $bItem, $bClose))
    Set-AccessibleNames $dlg 'Remote audit results'

    $localText = { param($r) $p = @(); if ($r.Dirty -eq $true) { $p += 'uncommitted' }; if ($r.Ahead -gt 0) { $p += "$($r.Ahead) unpushed" }; $p -join ', ' }

    $setRow = {
        param($item, $res)
        $cap = $(if ($res.Capped) { '+' } else { '' })
        $v = [string]$res.Verdict
        $item.SubItems[1].Text = [string]$res.Repo; $item.SubItems[2].Text = $v
        if ($res.Status -eq 'ok') {
            $item.SubItems[3].Text = [string]$res.ReviewRequested; $item.SubItems[4].Text = [string]$res.MyPRsToFix; $item.SubItems[5].Text = [string]$res.AssignedIssues
            $item.SubItems[6].Text = [string]$res.OpenPRs + $cap; $item.SubItems[7].Text = [string]$res.OpenIssues + $cap
            $item.SubItems[8].Text = $(if ($null -ne $res.OldestDays) { [string]$res.OldestDays } else { '' })
        } else { foreach ($k in 3..8) { $item.SubItems[$k].Text = '' }; $item.SubItems[1].Text = $(if ($res.Repo) { [string]$res.Repo } else { '' }) }
        $item.ToolTipText = $(if ($res.Error) { [string]$res.Error } else { '' })
        $item.Tag = @{ Res = $res; Verdict = $v; Path = [string]$item.Name }
        $col = $null
        if ($themed) { if ($v -eq 'Needs attention') { $col = [WoTheme]::Warn } elseif ($v -eq 'Cannot read') { $col = [WoTheme]::Error } elseif ($v -in 'Quiet', 'Not on GitHub') { $col = [WoTheme]::Hint } }
        elseif ($v -eq 'Needs attention') { $col = [System.Drawing.Color]::DarkOrange } elseif ($v -eq 'Cannot read') { $col = [System.Drawing.Color]::Firebrick } elseif ($v -in 'Quiet', 'Not on GitHub') { $col = [System.Drawing.SystemColors]::GrayText }
        $item.ForeColor = $(if ($col) { $col } else { $lv.ForeColor })
    }.GetNewClosure()
    $showItems = {
        $det.Items.Clear()
        if ($lv.SelectedItems.Count -eq 0) { return }
        $tg = $lv.SelectedItems[0].Tag; if (-not $tg) { return }
        if ($tg.Res.Error -and $tg.Res.Status -ne 'ok') { $x = New-Object System.Windows.Forms.ListViewItem(''); [void]$x.SubItems.Add(''); [void]$x.SubItems.Add([string]$tg.Res.Error); [void]$x.SubItems.Add(''); [void]$x.SubItems.Add(''); [void]$det.Items.Add($x); return }
        foreach ($it in @($tg.Res.Items)) {
            $x = New-Object System.Windows.Forms.ListViewItem([string]$it.Kind); [void]$x.SubItems.Add([string]$it.Number); [void]$x.SubItems.Add([string]$it.Title); [void]$x.SubItems.Add([string]$it.Why)
            [void]$x.SubItems.Add($(if ($null -ne $it.Days) { [string]$it.Days } else { '' })); $x.Tag = [string]$it.Url
            if ($it.Attention -and $themed) { $x.ForeColor = [WoTheme]::Warn }
            [void]$det.Items.Add($x)
        }
    }.GetNewClosure()
    $summarize = {
        $n = 0; $r = 0; $f = 0; $a = 0; $bad = 0
        foreach ($it in $lv.Items) { $tg = $it.Tag; if (-not $tg) { continue }; if ($tg.Verdict -eq 'Needs attention') { $n++ }; if ($tg.Verdict -eq 'Cannot read') { $bad++ }; if ($tg.Res.Status -eq 'ok') { $r += $tg.Res.ReviewRequested; $f += $tg.Res.MyPRsToFix; $a += $tg.Res.AssignedIssues } }
        $s = "$n of $($st.Total) project(s) need attention: $r review(s) requested of you, $f of your pull request(s) to fix, $a issue(s) assigned to you."
        if ($bad) { $s += " $bad could not be read (hover the row)." }
        if ($st.NoRemote) { $s += " $($st.NoRemote) project(s) without a remote are not listed." }
        $s
    }.GetNewClosure()
    $timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 300
    $begin = {
        $timer.Stop(); if ($st.Task) { & $Fn.Stop $st.Task; $st.Task = $null }
        $lv.Items.Clear(); $det.Items.Clear(); $st.Got = 0
        $rem = @($Rows | Where-Object { $_.RemoteUrl }); $st.Total = $rem.Count; $st.NoRemote = @($Rows).Count - $rem.Count
        if (-not $Fn.Available) { $sum.Text = 'The GitHub CLI (gh) was not found. Install it from https://cli.github.com and run ''gh auth login'', then Check again.'; return }
        if (-not $rem.Count) { $sum.Text = 'None of the projects has a remote.'; return }
        foreach ($r in $rem) {
            $it = New-Object System.Windows.Forms.ListViewItem([string]$r.Name); $it.Name = [string]$r.Path
            foreach ($k in 1..9) { [void]$it.SubItems.Add('') }
            $it.SubItems[2].Text = 'Checking...'; $it.SubItems[9].Text = (& $localText $r); $it.ForeColor = [System.Drawing.SystemColors]::GrayText
            [void]$lv.Items.Add($it)
        }
        $st.Task = & $Fn.Start @($rem | ForEach-Object { @{ Key = [string]$_.Path; RemoteUrl = [string]$_.RemoteUrl } })
        $sum.Text = "Checking $($st.Total) remote(s)..."; $bAgain.Enabled = $false; $timer.Start()
    }.GetNewClosure()
    $timer.Add_Tick({
        if (-not $st.Task) { $timer.Stop(); return }
        foreach ($g in @(& $Fn.Receive $st.Task)) {
            $st.Got++; $it = $lv.Items[[string]$g.Key]
            if ($it) { & $setRow $it $g.Result }
        }
        if ($st.Task.AllDone) {
            $timer.Stop(); $st.Task = $null; $bAgain.Enabled = $true
            $lv.BeginUpdate()
            $order = @($lv.Items | ForEach-Object { $_ } | Sort-Object @{ Expression = { switch ($_.Tag.Verdict) { 'Needs attention' { 0 } 'Open items' { 1 } 'Quiet' { 2 } 'Not on GitHub' { 3 } default { 4 } } } }, @{ Expression = { $_.Text } })
            $lv.Items.Clear(); foreach ($x in $order) { [void]$lv.Items.Add($x) }
            $lv.EndUpdate()
            if ($lv.Items.Count) { $lv.Items[0].Selected = $true }
            $sum.Text = & $summarize
        } else { $sum.Text = "Checked $($st.Got) of $($st.Total)..." }
    }.GetNewClosure())
    $lv.Add_SelectedIndexChanged($showItems)
    $openUrl = { param($u) if ($u) { & $Fn.Open ([string]$u) } }.GetNewClosure()
    $det.Add_DoubleClick({ if ($det.SelectedItems.Count) { & $openUrl $det.SelectedItems[0].Tag } }.GetNewClosure())
    $bItem.Add_Click({ if ($det.SelectedItems.Count) { & $openUrl $det.SelectedItems[0].Tag } }.GetNewClosure())
    $repoPage = { if ($lv.SelectedItems.Count) { $r = @($Rows | Where-Object { [string]$_.Path -eq [string]$lv.SelectedItems[0].Name })[0]; if ($r) { & $openUrl (& $Fn.WebUrl ([string]$r.RemoteUrl)) } } }.GetNewClosure()
    $lv.Add_DoubleClick($repoPage); $bRepo.Add_Click($repoPage)
    $bAgain.Add_Click({ & $begin }.GetNewClosure())
    $dlg.Add_FormClosing({ $timer.Stop(); if ($st.Task) { & $Fn.Stop $st.Task; $st.Task = $null } }.GetNewClosure())
    $dlg.Add_Shown({ & $begin }.GetNewClosure())
    [void]$dlg.ShowDialog($OwnerForm); $timer.Dispose(); $dlg.Dispose()
}

function Show-CleanupDialog($OwnerForm, $Rows, [hashtable]$Opts, [hashtable]$Fn) {
    $ctx = @{
        Results = @{}; Rows = @(); Task = $null; Deleted = New-Object System.Collections.ArrayList; Freed = [long]0
        Del = @{}; Queue = New-Object System.Collections.ArrayList; Active = 0; Hidden = 0; Fixing = $false; StatusFull = ''
        Archives = @{}; Arc = @{}; ArcQueue = New-Object System.Collections.ArrayList; Recheck = New-Object System.Collections.ArrayList; ThenDelete = @(); ArcActive = 0; ArcDir = ''
        Themed = [bool]('WoTheme' -as [type]); Mode = [string]$Opts.Mode; Parallel = [Math]::Max(1, [int]$Opts.Parallel); DryRun = [bool]$Opts.DryRun
    }
    $ctx.AllRows = @($Rows | Sort-Object @{ Expression = { if ($_.LastActiveDt) { $_.LastActiveDt } else { [datetime]::MaxValue } } })
    $dlg = New-ThemedForm
    $dlg.Text = $(if ($ctx.Mode -eq 'discover') { 'Free up space: projects you can delete locally' } elseif ($ctx.Mode -eq 'audit') { 'Disk usage audit: project size, file count and what to do about it' } else { 'Delete local copies' })
    $dlg.ClientSize = New-Object System.Drawing.Size(1000, 640); $dlg.MinimumSize = New-Object System.Drawing.Size(760, 520); $dlg.StartPosition = 'CenterParent'; $dlg.ShowInTaskbar = $false; $dlg.MinimizeBox = $false

    $lDays = New-Object System.Windows.Forms.Label; $lDays.Text = 'Not used for at least'; $lDays.AutoSize = $true; $lDays.Location = New-Object System.Drawing.Point(12, 16)
    $num = New-Object System.Windows.Forms.NumericUpDown; $num.Minimum = 0; $num.Maximum = 3650; $num.Value = [Math]::Max(0, [Math]::Min(3650, [int]$Opts.Days)); $num.Location = New-Object System.Drawing.Point(150, 12); $num.Width = 64
    $lDays2 = New-Object System.Windows.Forms.Label; $lDays2.Text = 'days'; $lDays2.AutoSize = $true; $lDays2.Location = New-Object System.Drawing.Point(220, 16)
    $chkAny = New-Object System.Windows.Forms.CheckBox; $chkAny.Text = 'Any age'; $chkAny.AutoSize = $true; $chkAny.Location = New-Object System.Drawing.Point(280, 14); $chkAny.Checked = ([int]$Opts.Days -le 0); $num.Enabled = -not $chkAny.Checked
    $ctx.LastDays = $(if ([int]$Opts.Days -gt 0) { [int]$Opts.Days } else { 90 })
    $chkSafe = New-Object System.Windows.Forms.CheckBox; $chkSafe.Text = 'Hide blocked'; $chkSafe.AutoSize = $true; $chkSafe.Location = New-Object System.Drawing.Point(380, 14)
    $btnAgain = New-Object System.Windows.Forms.Button; $btnAgain.Text = 'Check again'; $btnAgain.Size = New-Object System.Drawing.Size(110, 28); $btnAgain.Location = New-Object System.Drawing.Point(878, 10); $btnAgain.Anchor = 'Top,Right'
    $bIdle = New-Object System.Windows.Forms.Button; $bIdle.Text = 'Select idle projects'; $bIdle.Size = New-Object System.Drawing.Size(150, 28); $bIdle.Location = New-Object System.Drawing.Point(240, 10); $bIdle.Visible = $false
    if ($ctx.Mode -eq 'audit') {
        # Batch archive: pick every project not used for N days that can be archived or deleted, then Archive selected... / Archive, then delete...
        $chkAny.Visible = $false; $bIdle.Visible = $true; $num.Enabled = $true; $num.Value = [Math]::Max(1, [Math]::Min(3650, [int]$Opts.IdleDays))   # audit mode: this box means "select idle projects", default archiveIdleDays (7)
        $chkSafe.Location = New-Object System.Drawing.Point(400, 14)
    }
    elseif ($ctx.Mode -ne 'discover') { $lDays.Visible = $false; $num.Visible = $false; $lDays2.Visible = $false; $chkAny.Visible = $false; $chkSafe.Location = New-Object System.Drawing.Point(12, 14) }
    $intro = New-Object System.Windows.Forms.Label; $intro.AutoSize = $false; $intro.UseMnemonic = $false; $intro.Location = New-Object System.Drawing.Point(12, 44); $intro.Size = New-Object System.Drawing.Size(976, 36); $intro.Anchor = 'Top,Left,Right'
    $introBase = $(if ($ctx.Mode -eq 'audit') { 'Every project, biggest first. Verdict: Safe/Review = delete the local copy (it is on its remote); Archive first = zip it, then delete the original (a zip is one file, which is what a file-count quota needs); Blocked = something prevents removal.' } elseif ($ctx.Mode -eq 'discover') { 'Projects that are clean, on a remote and idle for a while, oldest first. Each one is checked against its remote in the background; only rows marked Safe or Review can be deleted. Select rows, then use Delete selected.' } else { 'Each selected project is checked against its remote. Rows marked Safe or Review can be deleted; Blocked rows say why they cannot.' })
    $intro.Text = $introBase

    $lv = New-Object System.Windows.Forms.ListView; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.GridLines = $true; $lv.HideSelection = $false; $lv.MultiSelect = $true
    $lv.Location = New-Object System.Drawing.Point(12, 84); $lv.Size = New-Object System.Drawing.Size(976, 270); $lv.Anchor = 'Top,Bottom,Left,Right'
    foreach ($c in @(@('Project', 190), @('Last used', 90), @('Size', 80), @('Verdict', 95), @('Why', 410), @('Files', 80))) { [void]$lv.Columns.Add($c[0], $c[1]) }
    $lv.Columns[2].TextAlign = 'Right'; $lv.Columns[5].TextAlign = 'Right'
    $detail = New-Object System.Windows.Forms.TextBox; $detail.Multiline = $true; $detail.ReadOnly = $true; $detail.ScrollBars = 'Both'; $detail.WordWrap = $false
    $detail.Location = New-Object System.Drawing.Point(12, 362); $detail.Size = New-Object System.Drawing.Size(976, 160); $detail.Anchor = 'Bottom,Left,Right'
    $sum = New-Object System.Windows.Forms.Label; $sum.AutoSize = $false; $sum.AutoEllipsis = $true; $sum.UseMnemonic = $false; $sum.Location = New-Object System.Drawing.Point(12, 528); $sum.Size = New-Object System.Drawing.Size(976, 20); $sum.Anchor = 'Bottom,Left,Right'
    $mkBtn = { param($t, $x, $w, $anchor) $b = New-Object System.Windows.Forms.Button; $b.Text = $t; $b.Size = New-Object System.Drawing.Size($w, 28); $b.Location = New-Object System.Drawing.Point($x, 554); $b.Anchor = $anchor; $b }
    $bFolder = & $mkBtn 'Open folder' 12 90 'Bottom,Left'
    $bCmd = & $mkBtn 'Command + evidence...' 106 150 'Bottom,Left'
    $bIn = & $mkBtn "What's inside..." 260 110 'Bottom,Left'
    $bFetch = & $mkBtn 'Fetch + check again' 374 140 'Bottom,Left'
    $bArc = & $mkBtn 'Archive selected...' 518 126 'Bottom,Left'
    $bArcDel = & $mkBtn 'Archive, then delete...' 648 148 'Bottom,Right'
    $bDel = & $mkBtn 'Delete selected...' 800 104 'Bottom,Right'
    $bClose = & $mkBtn 'Close' 906 82 'Bottom,Right'
    $bClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel; $dlg.CancelButton = $bClose
    $st = New-Object System.Windows.Forms.Label; $st.AutoSize = $false; $st.AutoEllipsis = $true; $st.UseMnemonic = $false; $st.Location = New-Object System.Drawing.Point(12, 590); $st.Size = New-Object System.Drawing.Size(976, 22); $st.Anchor = 'Bottom,Left,Right'
    $dlg.Controls.AddRange(@($lDays, $num, $lDays2, $chkAny, $bIdle, $chkSafe, $btnAgain, $intro, $lv, $detail, $sum, $bFolder, $bCmd, $bIn, $bFetch, $bArc, $bArcDel, $bDel, $bClose, $st))
    Set-AccessibleNames $dlg 'Project list'
    $tip = New-ThemedToolTip
    $tip.SetToolTip($num, 'Only projects whose last commit, file change or Claude Code session is at least this many days old are listed (config: cleanupDays).')
    $tip.SetToolTip($chkAny, 'List every project whatever its age (saved as cleanupDays 0 in config.json). Handy for archiving: a zip keeps everything, so age does not matter. Projects that are open, dirty, ahead of their remote or without one are still not offered here; the Disk usage audit lists them all.')
    $tip.SetToolTip($chkSafe, 'Hide the rows that cannot be deleted (Blocked), leaving Safe and Review rows.')
    $tip.SetToolTip($btnAgain, 'Check every listed project again (read-only; asks each remote what it has).')
    $tip.SetToolTip($bFolder, 'Open the first selected folder in File Explorer.')
    $tip.SetToolTip($bCmd, 'The exact command that would delete each selected folder, how to restore it, every check, and the git commands run with what they printed. Deletes nothing.')
    $tip.SetToolTip($bIn, 'How big each selected folder is and what is directly inside it. Deletes nothing.')
    $tip.SetToolTip($bFetch, 'Run git fetch --prune in each selected folder (updates only its remote-tracking branches, no working files), then check again. Use it when a folder is blocked because the remote has newer commits.')
    $tip.SetToolTip($bIdle, 'Select every listed project that has not been used for the number of days at left and can be archived or deleted (blocked ones are left out). Then use Archive selected... or Archive, then delete...')
    $tip.SetToolTip($bArcDel, 'Zip each selected folder, verify the zip, then go straight to the usual delete confirmation for the ones that became safe. The delete still asks you first and re-checks everything.')
    $tip.SetToolTip($bArc, 'Zip each selected folder (one file instead of thousands) next to it (or into your archiveFolder) and check the zip by reading every file back. Nothing is deleted: the row then becomes Safe, and Delete selected removes the original after its own confirmation. Works for folders git cannot restore (no remote, uncommitted work).')
    $tip.SetToolTip($bDel, 'Review and confirm deleting the selected Safe and Review folders. Nothing is deleted before that window.')

    # One short status line (long text is cut; click for all of it), like the picker's.
    $setStatus = {
        param([string]$t)
        $ctx.StatusFull = $t
        $flat = ($t -replace '\s*[\r\n]+\s*', '  ').Trim(); if ($flat.Length -gt 400) { $flat = $flat.Substring(0, 400) + [string][char]0x2026 }
        $st.Text = $flat
    }.GetNewClosure()
    $st.Add_Click({ if ($ctx.StatusFull.Length -gt 90) { & $Fn.ShowText $dlg 'Message' $ctx.StatusFull } }.GetNewClosure())

    $verdictOf = {
        param($path)
        if ($ctx.Del.ContainsKey($path)) { return [string]$ctx.Del[$path].Label }
        if ($ctx.Arc.ContainsKey($path)) { return [string]$ctx.Arc[$path].Label }
        if ($ctx.Results.ContainsKey($path)) { $rv = $ctx.Results[$path]; if ($rv.Verdict -eq 'Blocked' -and $rv.Archivable) { return 'Archive first' }; return [string]$rv.Verdict }
        'Checking...'
    }.GetNewClosure()
    $whyOf = {
        param($path)
        if ($ctx.Del.ContainsKey($path) -and $ctx.Del[$path].Why) { return [string]$ctx.Del[$path].Why }
        if ($ctx.Arc.ContainsKey($path) -and $ctx.Arc[$path].Why) { return [string]$ctx.Arc[$path].Why }
        if ($ctx.Results.ContainsKey($path)) { return [string]$ctx.Results[$path].Summary }
        'Asking git and the remote...'
    }.GetNewClosure()

    $showDetail = {
        if ($lv.SelectedItems.Count -eq 0) { $detail.Text = ''; return }
        $path = [string]$lv.SelectedItems[0].Tag
        if (-not $ctx.Results.ContainsKey($path)) { $detail.Text = "$path`r`nStill checking..."; return }
        $a = $ctx.Results[$path]
        $t = "$($a.Path)`r`nVerdict: $($a.Verdict)`r`n`r`n"
        foreach ($c in @($a.Checks)) {
            $tag = switch ($c.State) { 'ok' { '[ ok  ]' } 'block' { '[BLOCK]' } 'warn' { '[warn ]' } default { '[info ]' } }
            $t += "$tag $($c.Title): $($c.Detail)`r`n"
        }
        if ($a.DeleteCommand) { $t += "`r`nDelete command:  $($a.DeleteCommand)`r`n" }
        if ($a.CloneCommand) { $t += "Restore with:    $($a.CloneCommand)`r`n" }
        $remedy = $(if ($a.Verdict -ne 'Blocked') { 'Delete local copy (Delete selected...): ' + $(if ($a.Archive) { 'the verified zip is the way back.' } elseif ($a.OnlyCopy) { 'there is no remote, so it cannot be restored.' } else { 'it can be cloned back from its remote.' }) } elseif ($a.Archivable) { 'Archive selected..., then Delete selected...: the zip keeps what git cannot restore.' } else { 'Cannot be removed from here (see the [BLOCK] lines).' })
        $t += "`r`nRemedy: $remedy`r`n"
        if (@($a.Regen).Count) {
            $t += "`r`nFolders a build can recreate (removing just these frees $(Format-Bytes $a.RegenBytes) and $('{0:N0}' -f $a.RegenFiles) files without deleting the project):`r`n"
            foreach ($rg in $a.Regen) { $t += "  $($rg.Name)  $(Format-Bytes $rg.Bytes)  $('{0:N0}' -f $rg.Files) files`r`n" }
        }
        $detail.Text = $t; $detail.SelectionStart = 0; $detail.SelectionLength = 0
    }.GetNewClosure()

    $updateSummary = {
        $ok = 0; $okBytes = [long]0; $blocked = 0; $checking = 0
        foreach ($i in $lv.Items) {
            $p = [string]$i.Tag
            if ($ctx.Del.ContainsKey($p)) { continue }
            if (-not $ctx.Results.ContainsKey($p)) { $checking++; continue }
            $a = $ctx.Results[$p]
            if ($a.Verdict -eq 'Blocked') { $blocked++ } else { $ok++; if ($null -ne $a.SizeBytes) { $okBytes += [long]$a.SizeBytes } }
        }
        $line = "Deletable: $ok folder(s), $(Format-Bytes $okBytes).   Blocked: $blocked.   Still checking: $checking."
        if ($ctx.Mode -eq 'audit') {
            $tb = [long]0; $tf = [long]0; $ab = [long]0; $af = [long]0; $an = 0; $db = [long]0; $df = [long]0; $rb = [long]0; $rf = [long]0
            foreach ($r in $ctx.AllRows) {
                $p = [string]$r.Path; if ($ctx.Del.ContainsKey($p) -and $ctx.Del[$p].Stage -eq 'done') { continue }
                if (-not $ctx.Results.ContainsKey($p)) { continue }
                $a = $ctx.Results[$p]; if ($null -eq $a.SizeBytes) { continue }
                $tb += [long]$a.SizeBytes; $tf += [long]$a.FileCount; $rb += [long]$a.RegenBytes; $rf += [long]$a.RegenFiles
                if ($a.Verdict -ne 'Blocked') { $db += [long]$a.SizeBytes; $df += [long]$a.FileCount } elseif ($a.Archivable) { $an++; $ab += [long]$a.SizeBytes; $af += [long]$a.FileCount }
            }
            $line = "Projects: $(Format-Bytes $tb), $('{0:N0}' -f $tf) files.   Delete: $ok ($(Format-Bytes $db), $('{0:N0}' -f $df) files).   Archive first: $an ($(Format-Bytes $ab), $('{0:N0}' -f $af) files).   Rebuildable inside: $(Format-Bytes $rb), $('{0:N0}' -f $rf) files.   Checking: $checking."
            $qg = [double]$Opts.QuotaGB; $qf = [double]$Opts.QuotaFiles; $ql = @()
            if ($qg -gt 0) { $ql += ('{0:N0}% of the {1:N0} GB quota' -f (100.0 * $tb / ($qg * 1GB)), $qg) }
            if ($qf -gt 0) { $ql += ('{0:N0}% of the {1:N0}-file quota' -f (100.0 * $tf / $qf), $qf) }
            $intro.Text = $introBase + $(if ($ql.Count) { "`r`nProjects alone use " + ($ql -join ' and ') + " (your whole home folder counts, not just projects; set quotaGB / quotaFiles in config.json). Zipping or deleting frees bytes and files together." } else { "`r`nSet quotaGB and quotaFiles in config.json (Settings > Edit config.json) to see how much of your quota the projects use." })
        }
        if ($ctx.Hidden) { $line += "   Hidden because Claude Code used them recently: $($ctx.Hidden)." }
        if ($ctx.Freed -gt 0) { $line += "   Freed so far: $(Format-Bytes $ctx.Freed)." }
        $sum.Text = $line
    }.GetNewClosure()

    # Rebuild the list from the rows, the filters and the results so far. Keeps the selection.
    $redraw = {
        $keep = @(); foreach ($i in $lv.SelectedItems) { $keep += [string]$i.Tag }
        if ($ctx.Themed) { $cField = [WoTheme]::Field; $cText = [WoTheme]::FieldFore; $cGood = [WoTheme]::OpenRow; $cWarn = [WoTheme]::Warn; $cErr = [WoTheme]::Error; $cHint = [WoTheme]::Hint }
        else { $cField = [System.Drawing.SystemColors]::Window; $cText = [System.Drawing.SystemColors]::WindowText; $cGood = [System.Drawing.Color]::FromArgb(222, 245, 226); $cWarn = [System.Drawing.Color]::FromArgb(196, 98, 0); $cErr = [System.Drawing.Color]::Firebrick; $cHint = [System.Drawing.SystemColors]::GrayText }
        $days = [int]$num.Value; $ctx.Hidden = 0
        $lv.BeginUpdate(); $lv.Items.Clear()
        $orderedRows = $ctx.AllRows
        if ($ctx.Mode -eq 'audit') { $orderedRows = @($ctx.AllRows | Sort-Object @{ Expression = { $q = $_.Path; if ($ctx.Results.ContainsKey([string]$q) -and $null -ne $ctx.Results[[string]$q].SizeBytes) { [long]$ctx.Results[[string]$q].SizeBytes } else { [long]-1 } }; Descending = $true }) }
        foreach ($r in $orderedRows) {
            $p = [string]$r.Path
            $done = $ctx.Del.ContainsKey($p)
            if ($ctx.Mode -eq 'discover' -and -not $done -and -not (& $Fn.Candidate $r $days $Opts.Open)) { continue }
            $a = $null; if ($ctx.Results.ContainsKey($p)) { $a = $ctx.Results[$p] }
            if ($ctx.Mode -eq 'discover' -and $a -and -not $done -and $a.LastUsed -and (((Get-Date) - [datetime]$a.LastUsed).TotalDays -lt $days)) { $ctx.Hidden++; continue }
            $v = & $verdictOf $p
            if ($chkSafe.Checked -and -not $done -and $v -eq 'Blocked') { continue }
            $used = ''; if ($a -and $a.LastUsed) { $used = ([datetime]$a.LastUsed).ToString('yyyy-MM-dd') } elseif ($r.LastActiveDt) { $used = $r.LastActiveDt.ToString('yyyy-MM-dd') }
            $size = ''; if ($a -and $null -ne $a.SizeBytes) { $size = Format-Bytes $a.SizeBytes }
            $it = New-Object System.Windows.Forms.ListViewItem([string]$r.Name)
            $fc = ''; if ($a -and $null -ne $a.FileCount) { $fc = '{0:N0}' -f [long]$a.FileCount }
            [void]$it.SubItems.Add($used); [void]$it.SubItems.Add($size); [void]$it.SubItems.Add($v); [void]$it.SubItems.Add((& $whyOf $p)); [void]$it.SubItems.Add($fc)
            $it.Tag = $p; $it.UseItemStyleForSubItems = $false
            foreach ($s in $it.SubItems) { $s.BackColor = $cField; $s.ForeColor = $cText }
            switch -Regex ($v) {
                '^(Safe|Deleted|Dry run)$' { $it.SubItems[3].BackColor = $cGood }
                '^(Review|Deleting|Waiting|Verifying|Archive first|Archiving|Zipping)' { $it.SubItems[3].ForeColor = $cWarn }
                '^(Blocked|Failed|Skipped|Archive failed)$' { $it.SubItems[3].ForeColor = $cErr }
                default { $it.SubItems[3].ForeColor = $cHint }
            }
            [void]$lv.Items.Add($it)
            if ($keep -contains $p) { $it.Selected = $true }
        }
        $lv.EndUpdate()
        & $updateSummary
    }.GetNewClosure()
    $ctx.Redraw = $redraw

    # Start the read-only checks for these rows (all of them, or the selected ones with a fetch first).
    $analysisOpts = @{ Parents = @($Opts.Parents); Folders = @($Opts.Folders); AppPaths = @($Opts.AppPaths); Open = @($Opts.Open); RefIndex = $Opts.RefIndex; Online = $true; Measure = $true; Fetch = $false; Archives = $ctx.Archives }
    # "Archive, then delete...": once every archive has finished and the re-check is done, select the folders that became deletable and open the
    # normal Delete selected... flow (its own checks and confirmation window; nothing is deleted without them).
    $tryThenDelete = {
        if (-not $ctx.ThenDelete.Count -or $ctx.ArcActive -gt 0 -or $ctx.Recheck.Count -gt 0 -or $ctx.Task) { return }
        $want = @($ctx.ThenDelete | ForEach-Object { [string]$_ }); $ctx.ThenDelete = @()
        $n = 0; foreach ($i in $lv.Items) { $on = ($want -contains [string]$i.Tag); $i.Selected = $on; if ($on) { $n++ } }
        if ($n -and $bDel.Enabled) { $bDel.PerformClick() } else { & $setStatus 'Archiving finished. Select the folders and use Delete selected... to remove them.' }
    }.GetNewClosure()
    $checkTimer = New-Object System.Windows.Forms.Timer; $checkTimer.Interval = 300
    $startChecks = {
        param($rowsToCheck, [bool]$fetch)
        if ($ctx.Task) { & $Fn.Stop $ctx.Task; $ctx.Task = $null }
        $o = @{}; foreach ($k in $analysisOpts.Keys) { $o[$k] = $analysisOpts[$k] }; $o.Fetch = $fetch; if ($Fn.Running) { try { $o.Open = @(& $Fn.Running) } catch { } }   # tabs closed since the window opened must not keep a folder blocked
        $items = @(); foreach ($r in @($rowsToCheck)) { $ctx.Results.Remove([string]$r.Path); $items += @{ Key = [string]$r.Path; Args = (& $Fn.Args $r $o) } }
        if (-not $items.Count) { & $redraw; return }
        $ctx.Task = & $Fn.StartAnalysis $items 4
        $checkTimer.Start(); & $setStatus "Checking $($items.Count) project(s) against their remotes..."
        & $redraw
    }.GetNewClosure()
    $checkTimer.Add_Tick({
        if (-not $ctx.Task) { $checkTimer.Stop(); return }
        $got = @(& $Fn.Receive $ctx.Task)
        if ($got.Count) {
            foreach ($g in $got) { $ctx.Results[[string]$g.Key] = $g.Result }
            & $redraw; & $showDetail
        }
        if ($ctx.Task.AllDone) { $ctx.Task = $null; $checkTimer.Stop(); $left = $lv.Items.Count; & $setStatus "Checked. $left project(s) listed."; & $tryThenDelete }
    }.GetNewClosure())

    # Deleting: each confirmed folder is checked once more right now, then removed by its own cmd.exe process, a few at a time.
    $delTimer = New-Object System.Windows.Forms.Timer; $delTimer.Interval = 400
    $finishDelete = {
        $busy = 0; foreach ($d in $ctx.Del.Values) { if ($d.Stage -in 'queued', 'verifying', 'deleting') { $busy++ } }
        $ctx.Active = $busy
        if ($busy -eq 0) {
            $delTimer.Stop(); $bDel.Enabled = $true; $btnAgain.Enabled = $true; $bFetch.Enabled = $true
            $nd = $ctx.Deleted.Count; $nf = 0; $ns = 0; foreach ($d in $ctx.Del.Values) { if ($d.Stage -eq 'failed') { $nf++ } elseif ($d.Stage -eq 'skipped') { $ns++ } }
            & $setStatus "Finished. Deleted $nd folder(s), freed $(Format-Bytes $ctx.Freed). Skipped: $ns. Failed: $nf. Each deletion and its restore command is in the log (Settings > Open the log)."
        }
    }.GetNewClosure()
    $delTimer.Add_Tick({
        $sig0 = (@($ctx.Del.Keys | Sort-Object | ForEach-Object { $ctx.Del[$_].Stage + $ctx.Del[$_].Label }) -join '|')
        $running = 0; foreach ($d in $ctx.Del.Values) { if ($d.Stage -in 'verifying', 'deleting') { $running++ } }
        # start more while there is room
        while ($running -lt $ctx.Parallel -and $ctx.Queue.Count -gt 0) {
            $p = [string]$ctx.Queue[0]; $ctx.Queue.RemoveAt(0); $d = $ctx.Del[$p]
            $row = $ctx.AllRows | Where-Object { [string]$_.Path -eq $p } | Select-Object -First 1
            $o = @{}; foreach ($k in $analysisOpts.Keys) { $o[$k] = $analysisOpts[$k] }; $o.Measure = $false; $o.Fetch = $false; $o.ProbeLock = $true; if ($Fn.Running) { try { $o.Open = @(& $Fn.Running) } catch { } }
            $d.Task = & $Fn.StartAnalysis @(@{ Key = $p; Args = (& $Fn.Args $row $o) }) 1
            $d.Stage = 'verifying'; $d.Label = 'Verifying...'; $d.Why = 'Checking against the remote once more before deleting...'; $running++
        }
        foreach ($p in @($ctx.Del.Keys)) {
            $d = $ctx.Del[$p]
            if ($d.Stage -eq 'verifying') {
                $got = @(& $Fn.Receive $d.Task)
                if (-not $got.Count) { continue }
                $a = $got[0].Result; $d.Task = $null
                $new = @($a.Warnings | Where-Object { $d.Accepted -notcontains $_ })
                if ($a.Verdict -eq 'Blocked') { $d.Stage = 'skipped'; $d.Label = 'Skipped'; $d.Why = 'It changed since you confirmed: ' + $a.Summary; & $Fn.Log "Skipped deleting ${p}: $($a.Summary)" }
                elseif ($new.Count) { $d.Stage = 'skipped'; $d.Label = 'Skipped'; $d.Why = 'New warning since you confirmed: ' + $new[0]; & $Fn.Log "Skipped deleting ${p}: $($new[0])" }
                elseif ($ctx.DryRun) { $d.Stage = 'done'; $d.Label = 'Dry run'; $d.Why = 'Would run: ' + $a.DeleteCommand; & $Fn.Log "Dry run, would delete ${p}: $($a.DeleteCommand)" }
                else {
                    try {
                        $d.Proc = & $Fn.Delete $p; $d.Stage = 'deleting'; $d.Label = 'Deleting...'; $d.Why = $a.DeleteCommand; $d.Cmd = $a.DeleteCommand
                        & $Fn.Log "Deleting ${p}: $($a.DeleteCommand)   ($(if ($a.CloneCommand) { "remote $($a.Remote); restore with: $($a.CloneCommand)" } else { "NO REMOTE: only copy, cannot be restored" }))"
                    } catch { $d.Stage = 'failed'; $d.Label = 'Failed'; $d.Why = "Could not start: $($_.Exception.Message)"; & $Fn.Log "Could not start deleting ${p}: $_" }
                }
            }
            elseif ($d.Stage -eq 'deleting' -and $d.Proc.Proc.HasExited) {
                if (-not (Test-Path -LiteralPath $p)) {
                    $d.Stage = 'done'; $d.Label = 'Deleted'; $d.Why = "Freed $(Format-Bytes $d.Size)."; [void]$ctx.Deleted.Add($p); $ctx.Freed += [long]$d.Size
                    & $Fn.Log "Deleted $p ($(Format-Bytes $d.Size))."
                } else {
                    $left = 0; try { $left = @(Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue).Count } catch { }
                    $msg = ''; try { $msg = ([string]$d.Proc.Err.Result).Trim() } catch { }
                    $d.Stage = 'failed'; $d.Label = 'Failed'; $d.Why = "Some of it is still there ($left item(s) at the top; something may be using it). $msg"
                    & $Fn.Log "Deleting $p did not finish: $($d.Why)"
                }
            }
        }
        & $finishDelete
        $sig1 = (@($ctx.Del.Keys | Sort-Object | ForEach-Object { $ctx.Del[$_].Stage + $ctx.Del[$_].Label }) -join '|')
        if ($sig1 -ne $sig0) { & $redraw }
    }.GetNewClosure())

    $selectedResults = { @($lv.SelectedItems | ForEach-Object { $p = [string]$_.Tag; if ($ctx.Results.ContainsKey($p)) { $ctx.Results[$p] } }) }.GetNewClosure()
    $lv.Add_SelectedIndexChanged({ & $showDetail }.GetNewClosure())
    $num.Add_ValueChanged({ if ($ctx.Mode -ne 'discover') { return }; if ([int]$num.Value -le 0 -and -not $chkAny.Checked) { $chkAny.Checked = $true }; & $redraw; & $setStatus $(if ([int]$num.Value -le 0) { 'Showing projects of any age.' } else { 'Showing projects idle for at least that many days.' }) }.GetNewClosure())
    $chkAny.Add_CheckedChanged({
        if ($chkAny.Checked) { if ([int]$num.Value -gt 0) { $ctx.LastDays = [int]$num.Value }; $num.Value = 0; $num.Enabled = $false }
        else { $num.Enabled = $true; $num.Value = [Math]::Max(1, [Math]::Min(3650, [int]$ctx.LastDays)) }
        if ($btnAgain.Enabled) { $btnAgain.PerformClick() } else { & $setStatus 'Press Check again when the delete has finished.' }   # more (or fewer) projects qualify now: check them
    }.GetNewClosure())
    $chkSafe.Add_CheckedChanged({ & $redraw }.GetNewClosure())
    $bIdle.Add_Click({
        $d = [int]$num.Value; $cut = (Get-Date).AddDays(-$d)
        $last = @{}; foreach ($r in $ctx.AllRows) { $last[[string]$r.Path] = $r.LastActiveDt }
        $n = 0; $skipped = 0; $first = $null
        foreach ($i in $lv.Items) {
            $p = [string]$i.Tag; $res = $(if ($ctx.Results.ContainsKey($p)) { $ctx.Results[$p] } else { $null })
            $when = $last[$p]; if ($res -and $res.LastUsed -and (-not $when -or [datetime]$res.LastUsed -gt $when)) { $when = [datetime]$res.LastUsed }
            $idle = ($when -and $when -le $cut)
            $can = ($res -and ($res.Archivable -or $res.Verdict -eq 'Safe' -or $res.Verdict -eq 'Review') -and -not $ctx.Archives.ContainsKey($p) -and -not $ctx.Arc.ContainsKey($p) -and -not $ctx.Del.ContainsKey($p))
            $on = [bool]($idle -and $can); $i.Selected = $on
            if ($on) { $n++; if (-not $first) { $first = $i } } elseif ($idle) { $skipped++ }
        }
        if ($first) { $first.EnsureVisible() }
        & $setStatus $(if ($n) { "Selected $n project(s) not used for $d+ days$(if ($skipped) { " ($skipped idle one(s) left out: blocked, already archived, or still being checked)" }). Now use Archive selected... or Archive, then delete..." } else { "No project not used for $d+ days can be archived or deleted right now$(if ($skipped) { " ($skipped idle one(s) are blocked or still being checked)" })." })
    }.GetNewClosure())
    $btnAgain.Add_Click({
        $rowsNow = @($ctx.AllRows | Where-Object { $ctx.Mode -ne 'discover' -or (& $Fn.Candidate $_ ([int]$num.Value) $Opts.Open) })
        & $startChecks $rowsNow $false
    }.GetNewClosure())
    $bFolder.Add_Click({ $r = @(& $selectedResults)[0]; if ($r) { try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $r.Path + '"') } catch { } } else { & $setStatus 'Select a project first.' } }.GetNewClosure())
    $bIn.Add_Click({
        $rs = @(& $selectedResults); if (-not $rs.Count) { & $setStatus 'Select a project first.'; return }
        & $Fn.ShowText $dlg "What's inside" ((@($rs | ForEach-Object { & $Fn.Preview $_ })) -join "`r`n------------------------------------------------------------`r`n")
    }.GetNewClosure())
    $bCmd.Add_Click({
        $rs = @(& $selectedResults); if (-not $rs.Count) { & $setStatus 'Select a project first.'; return }
        $t = "Nothing here has been run. Copy any command into a terminal to run it yourself.`r`n"
        foreach ($a in $rs) {
            $t += "`r`n==== $($a.Path)  ($($a.Verdict)) ====`r`n"
            if ($a.DeleteCommand) { $t += "Delete command (this exact text is what runs):`r`n  $($a.DeleteCommand)`r`n" } else { $t += "No delete command: this folder cannot be deleted from here.`r`n" }
            if ($a.CloneCommand) { $t += "To get it back afterwards:`r`n  $($a.CloneCommand)`r`n" }
            $t += "`r`nChecks:`r`n"
            foreach ($c in @($a.Checks)) { $t += "  [$($c.State)] $($c.Title): $($c.Detail)`r`n" }
            $t += "`r`nGit commands that were run to check it, and their output:`r`n$($a.Evidence)`r`n"
        }
        & $Fn.ShowText $dlg 'Command and evidence' $t
    }.GetNewClosure())
    $bFetch.Add_Click({
        $rs = @(& $selectedResults); if (-not $rs.Count) { & $setStatus 'Select a project first.'; return }
        $q = "Run 'git fetch --prune' in $($rs.Count) selected folder(s)?`n`nIt only updates each repository's remote-tracking branches from its remote (no files in the working folder change), then the checks run again. Use it when a folder is blocked because the remote has newer commits than this clone."
        if (-not (& $Fn.Ask $dlg 'Fetch from remote' $q)) { return }
        $paths = @($rs | ForEach-Object { [string]$_.Path })
        & $startChecks @($ctx.AllRows | Where-Object { $paths -contains [string]$_.Path }) $true
    }.GetNewClosure())
    $bDel.Add_Click({
        $rs = @(& $selectedResults)
        if (-not $rs.Count) { & $setStatus 'Select the projects to delete first.'; return }
        $ok = @($rs | Where-Object { ($_.Verdict -eq 'Safe' -or $_.Verdict -eq 'Review') -and -not $ctx.Arc.ContainsKey([string]$_.Path) })
        $bad = @($rs | Where-Object { $ok -notcontains $_ })
        if (-not $ok.Count) { & $Fn.Say $dlg 'Delete local copies' ("None of the selected projects can be deleted:`n`n" + (($bad | Select-Object -First 6 | ForEach-Object { $_.Name + ': ' + $_.Summary + $(if ($_.Archivable) { '  (can be archived first: Archive selected...)' } else { '' }) }) -join "`n")); return }
        if ($bad.Count) {
            $q = "$($bad.Count) of the selected project(s) cannot be deleted and are left out:`n`n" + (($bad | Select-Object -First 6 | ForEach-Object { $_.Name + ': ' + $_.Summary }) -join "`n") + "`n`nContinue with the other $($ok.Count)?"
            if (-not (& $Fn.Ask $dlg 'Delete local copies' $q)) { return }
        }
        $answer = @(& $Fn.Confirm $dlg $ok $Fn $ctx.Parallel $ctx.DryRun)   # only an explicit $true as the last output goes ahead; anything else is Cancel
        if (-not $answer.Count -or $answer[-1] -isnot [bool] -or $answer[-1] -ne $true) { & $setStatus 'Cancelled. Nothing was deleted.'; return }
        foreach ($a in $ok) {
            $p = [string]$a.Path
            $ctx.Del[$p] = @{ Stage = 'queued'; Label = 'Waiting...'; Why = 'Waiting for a free slot.'; Task = $null; Proc = $null; Size = $(if ($null -ne $a.SizeBytes) { [long]$a.SizeBytes } else { [long]0 }); Accepted = @($a.Warnings) }
            [void]$ctx.Queue.Add($p)
        }
        $bDel.Enabled = $false; $btnAgain.Enabled = $false; $bFetch.Enabled = $false
        & $setStatus "Deleting $($ok.Count) folder(s) in the background, up to $($ctx.Parallel) at a time. You can keep using this window."
        $delTimer.Start(); & $redraw
    }.GetNewClosure())
    # Archiving: each selected folder is zipped by a WoZip thread (a couple at a time); the zip is only accepted once it has been read back and the source re-counted.
    $arcTimer = New-Object System.Windows.Forms.Timer; $arcTimer.Interval = 400
    $arcTimer.Add_Tick({
        $running = 0; foreach ($d in $ctx.Arc.Values) { if ($d.Stage -eq 'running') { $running++ } }
        while ($running -lt 2 -and $ctx.ArcQueue.Count -gt 0) {
            $p = [string]$ctx.ArcQueue[0]; $ctx.ArcQueue.RemoveAt(0); $d = $ctx.Arc[$p]
            try {
                $d.Job = & $Fn.ArchiveStart $p $d.Zip ([long]$d.Size) $d.Note
                $d.Stage = 'running'; $d.Label = 'Archiving...'; $d.Why = "Zipping into $($d.Zip)"; $running++
                & $Fn.Log "Archiving ${p} to $($d.Zip)"
            } catch { $d.Stage = 'failed'; $d.Label = 'Archive failed'; $d.Why = "Could not start: $($_.Exception.Message)"; & $Fn.Log "Could not start archiving ${p}: $_" }
        }
        $changed = $false
        foreach ($p in @($ctx.Arc.Keys)) {
            $d = $ctx.Arc[$p]; if ($d.Stage -ne 'running') { continue }
            $j = $d.Job
            if (-not $j.Done) {
                $lab = $(if ($j.Phase -ge 1) { 'Verifying zip...' } else { $pc = 0; if ($d.Size -gt 0) { $pc = [Math]::Min(99, [int](100.0 * $j.Bytes / $d.Size)) }; "Archiving $pc%" })
                if ($lab -ne $d.Label) { $d.Label = $lab; $changed = $true }
                continue
            }
            $changed = $true
            if ($j.Error) { $d.Stage = 'failed'; $d.Label = 'Archive failed'; $d.Why = [string]$j.Error; & $Fn.Log "Archive of ${p} failed: $($j.Error)" }
            else {
                $zb = (Get-Item -LiteralPath $d.Zip).Length
                $ctx.Archives[$p] = @{ Zip = $d.Zip; Bytes = [long]$zb }; $ctx.Arc.Remove($p); [void]$ctx.Recheck.Add($p)
                & $Fn.Log "Archived ${p}: $($j.Files) file(s), $(Format-Bytes $j.Bytes) -> $($d.Zip) ($(Format-Bytes $zb)), read back and verified. Nothing was deleted."
            }
        }
        $act = 0; foreach ($d in $ctx.Arc.Values) { if ($d.Stage -in 'queued', 'running') { $act++ } }; $ctx.ArcActive = $act
        if ($ctx.Recheck.Count -gt 0 -and -not $ctx.Task) {
            $paths = @($ctx.Recheck | ForEach-Object { [string]$_ }); $ctx.Recheck.Clear()
            & $startChecks @($ctx.AllRows | Where-Object { $paths -contains [string]$_.Path }) $false
            & $setStatus "Archived $($paths.Count) folder(s) and verified the zip(s). Checking them again: they can now be deleted with Delete selected..."
        }
        if ($changed) { & $redraw; & $showDetail }
        if ($act -eq 0 -and $ctx.Recheck.Count -eq 0) { $arcTimer.Stop(); $bArc.Enabled = $true; $bArcDel.Enabled = $true; if (-not $ctx.Task) { & $updateSummary; & $tryThenDelete } }
    }.GetNewClosure())
    $doArchive = {
        param([bool]$ThenDelete)
        $rs = @(& $selectedResults)
        if (-not $rs.Count) { & $setStatus 'Select the projects to archive first.'; return }
        $can = @($rs | Where-Object { $_.Archivable -and -not $ctx.Archives.ContainsKey([string]$_.Path) -and -not $ctx.Arc.ContainsKey([string]$_.Path) -and -not $ctx.Del.ContainsKey([string]$_.Path) })
        if (-not $can.Count) {
            & $Fn.Say $dlg 'Archive' ('Nothing selected can be archived:' + [Environment]::NewLine + [Environment]::NewLine + ((@($rs | Select-Object -First 6 | ForEach-Object { $_.Name + ': ' + $(if ($ctx.Archives.ContainsKey([string]$_.Path)) { 'already archived (use Delete selected...).' } else { $_.Summary }) })) -join [Environment]::NewLine))
            return
        }
        $dest = & $Fn.ArchiveFolder $dlg $false   # $null = cancelled, empty = the default: next to each project
        if ($null -eq $dest) { & $setStatus 'Cancelled. No archive was made.'; return }
        $nl = [Environment]::NewLine
        $tot = [long]0; foreach ($a in $can) { if ($null -ne $a.SizeBytes) { $tot += [long]$a.SizeBytes } }
        $home = $env:USERPROFILE.TrimEnd('\')
        $dest = [string]$dest
        $dirs = $(if ($dest) { @($dest) } else { @($can | ForEach-Object { Split-Path -Parent ([string]$_.Path) } | Select-Object -Unique) })
        $inHome = [bool](@($dirs | Where-Object { $_.TrimEnd('\') -ieq $home -or $_.StartsWith($home + '\', [StringComparison]::OrdinalIgnoreCase) }).Count)
        $where = $(if ($dest) { "into:${nl}${nl}  $dest" } else { "next to each project, in the folder that holds it:${nl}${nl}  " + ($dirs -join "${nl}  ") })
        $q = "Zip $($can.Count) folder(s) ($(Format-Bytes $tot) now, usually much less zipped) $where$nl$nl" + (@($can | Select-Object -First 8 | ForEach-Object { '  ' + $_.Name }) -join $nl) + $(if ($can.Count -gt 8) { "$nl  ... and $($can.Count - 8) more" } else { '' })
        if ($ThenDelete) { $q += "${nl}${nl}Each zip is read back and the folder re-counted before it is accepted. When the zips are done, the usual Delete selected... confirmation opens for the folders that became safe; nothing is deleted before you confirm it there." }
        else { $q += "${nl}${nl}Each zip is read back and the folder re-counted before it is accepted. Nothing is deleted by this step; afterwards the folders become Safe and Delete selected... asks again." }
        if ($inHome) { $q += "${nl}${nl}Note: that location is inside your home folder, so the zips still count against a home quota (as one file each). Choose a folder on another drive or share to free the space." }
        $q += "${nl}${nl}Yes = create the zip files.  No = choose a different folder."
        $go = & $Fn.Ask $dlg 'Archive' $q
        if (-not $go) {
            $dest = & $Fn.ArchiveFolder $dlg $true
            if ($null -eq $dest -or -not [string]$dest) { & $setStatus 'Cancelled. No archive was made.'; return }
            $dest = [string]$dest
        }
        $stamp = (Get-Date).ToString('yyyyMMdd-HHmm')
        foreach ($a in $can) {
            $p = [string]$a.Path; $zd = $(if ($dest) { $dest } else { Split-Path -Parent $p }); $zip = Join-Path $zd ((Split-Path -Leaf $p) + '-' + $stamp + '.zip'); $k = 1
            while (Test-Path -LiteralPath $zip) { $k++; $zip = Join-Path $zd ((Split-Path -Leaf $p) + '-' + $stamp + '-' + $k + '.zip') }
            $ctx.Arc[$p] = @{ Stage = 'queued'; Label = 'Waiting...'; Why = 'Waiting to be zipped.'; Job = $null; Zip = $zip; Size = $(if ($null -ne $a.SizeBytes) { [long]$a.SizeBytes } else { [long]0 }); Note = (& $Fn.ArchiveNote $a $zip) }
            [void]$ctx.ArcQueue.Add($p)
        }
        $bArc.Enabled = $false; $bArcDel.Enabled = $false
        if ($ThenDelete) { $ctx.ThenDelete = @($can | ForEach-Object { [string]$_.Path }) }
        & $setStatus "Archiving $($can.Count) folder(s) $(if ($dest) { "to $dest" } else { 'next to each project' }) in the background. You can keep using this window."
        $arcTimer.Start(); & $redraw
    }.GetNewClosure()
    $bArc.Add_Click({ & $doArchive $false }.GetNewClosure())
    $bArcDel.Add_Click({ & $doArchive $true }.GetNewClosure())
    $dlg.Add_FormClosing({
        param($s, $e)
        if ($ctx.ArcActive -gt 0) {
            if (-not (& $Fn.Ask $dlg 'Archive' "$($ctx.ArcActive) archive(s) are still being made. Closing cancels them and removes the unfinished zip files (the folders are untouched).`n`nClose anyway?")) { $e.Cancel = $true; return }
            $ctx.ArcQueue.Clear(); foreach ($d in $ctx.Arc.Values) { if ($d.Job) { $d.Job.Cancel = $true } }
        }
        if ($ctx.Active -gt 0) {
            $q = "$($ctx.Active) folder(s) are still being deleted. Closing this window does not stop a deletion that already started; folders still waiting will not be deleted.`n`nClose anyway?"
            if (-not (& $Fn.Ask $dlg 'Delete local copies' $q)) { $e.Cancel = $true; return }
            $ctx.Queue.Clear()
        }
        $checkTimer.Stop(); if ($ctx.Task) { & $Fn.Stop $ctx.Task; $ctx.Task = $null }
        foreach ($d in $ctx.Del.Values) { if ($d.Task) { & $Fn.Stop $d.Task } }
    }.GetNewClosure())

    $dlg.Add_Shown({
        $rowsNow = @($ctx.AllRows | Where-Object { $ctx.Mode -ne 'discover' -or (& $Fn.Candidate $_ ([int]$num.Value) $Opts.Open) })
        if (-not $rowsNow.Count) { & $redraw; & $setStatus $(if ($ctx.Mode -eq 'discover') { "No project qualifies yet: none is a clean, pushed git repository idle for $([int]$num.Value) day(s) or more. Lower the number of days to look further." } else { 'Nothing to check.' }); return }
        & $startChecks $rowsNow $false
        if ($lv.Items.Count -and $ctx.Mode -ne 'discover') { $lv.Items[0].Selected = $true }
    }.GetNewClosure())
    [void]$dlg.ShowDialog($OwnerForm)
    $daysNow = [int]$num.Value
    $checkTimer.Dispose(); $delTimer.Dispose(); $arcTimer.Dispose(); $dlg.Dispose()
    if ($ctx.Mode -eq 'audit' -and $Fn.SaveIdleDays -and $daysNow -ge 1 -and $daysNow -ne [int]$Opts.IdleDays) { & $Fn.SaveIdleDays $daysNow }   # the Select idle projects box remembers its value
    if ($ctx.Mode -eq 'discover' -and $Fn.SaveDays -and $daysNow -ne [int]$Opts.Days) { & $Fn.SaveDays $daysNow }   # remembered: also what Cleanup candidates and -CleanupScan use
    @{ Deleted = @($ctx.Deleted); Freed = [long]$ctx.Freed; Archived = @($ctx.Archives.Keys); Days = $(if ($ctx.Mode -eq 'discover') { $daysNow } else { $null }) }
}

# Opens the cleanup window for the picker (Mode 'selected': the rows you right-clicked; 'discover': candidates among every row). $CleanupFn is built in the main flow.
function Invoke-PickerCleanup($OwnerForm, $PickRows, [string]$Mode, [string[]]$OpenNames) {
    $all = @($script:rows | ForEach-Object { [string]$_.Path })
    $opts = @{
        Mode = $Mode; Days = $(if ($Mode -eq 'discover') { [int]$cfg.cleanupDays } else { 0 }); IdleDays = [int]$cfg.archiveIdleDays; Parallel = [Math]::Max(1, [Math]::Min(8, [int]$cfg.cleanupParallel))
        Open = @($OpenNames); Parents = @($Roots); Folders = @($ExtraProjects); AppPaths = @($PSScriptRoot, $ConfigDir); QuotaGB = [double]$cfg.quotaGB; QuotaFiles = [double]$cfg.quotaFiles
        RefIndex = (Get-ClaudeRefIndex $all); DryRun = [bool]$DryRun
    }
    Initialize-DiskType
    Show-CleanupDialog $OwnerForm $PickRows $opts $script:CleanupFn
}

# Picker side of a Git menu action: confirm, run, then refresh the row's git info in place.
# $Row is the picker's row object (shared with the list), so updating it updates the picker.
function Invoke-PickerGitOp([string]$Op, $Row, $OwnerForm, [string]$PresetOwner = '') {
    $isGit = Test-Path -LiteralPath (Join-Path $Row.Path '.git')
    switch ($Op) {
        'init' {
            $ans = [System.Windows.Forms.MessageBox]::Show($OwnerForm, "Run 'git init' in this folder?`n`n$($Row.Path)", 'Initialize local repository', 'YesNo', 'Question')
            if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return 'Cancelled.' }
            $res = Invoke-GitOp 'init' $Row.Path $null
        }
        'remote' {
            # $PresetOwner is "provider|owner" from the submenu ('@me' = your own account; empty owner = ask in the dialog).
            $prov, $pre = ([string]$PresetOwner + '|') -split '\|', 2; $pre = $pre.TrimEnd('|')
            if (-not $prov) { $prov = 'github' }
            $P = $GitProviders[$prov]
            if (-not (Get-Command $P.Cli -ErrorAction SilentlyContinue)) { return "$($P.Label) CLI ($($P.Cli)) was not found. $($P.Install)" }
            $targets = @(Get-GitTargets | Where-Object { $_.Provider -eq $prov })
            $owners = @($targets | ForEach-Object { $_.Owner } | Where-Object { $_ })
            if ($prov -eq 'github') {
                $OwnerForm.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
                try { $owners = @($owners + @(Get-GitHubOwners) | Select-Object -Unique) } finally { $OwnerForm.Cursor = [System.Windows.Forms.Cursors]::Default }
            }
            $default = ''
            if ($pre -eq '@me') { $default = '' }
            elseif ($pre) { $default = $pre }
            elseif ($prov -eq 'github') { $default = [string]$cfg.gitOpsOrg; if (-not $default -and $owners.Count) { $default = $owners[0] } }
            elseif ($owners.Count) { $default = $owners[0] }
            $login = ''; if ($prov -eq 'github') { $login = Get-GitHubLogin }
            $opts = Show-NewRemoteDialog $OwnerForm $Row.Name $isGit ($isGit -and (Test-GitHasCommits $Row.Path)) $owners $default ([string]$cfg.gitOpsVisibility) $prov $login ($(if ($isGit) { "$(& git -c core.fsmonitor=false -C $Row.Path symbolic-ref --short HEAD 2>$null)".Trim() } else { '' }))
            if (-not $opts) { return 'Cancelled.' }
            $hostName = ($targets | Where-Object { $_.Owner -eq $opts.Owner } | Select-Object -First 1).Host
            $opts | Add-Member -NotePropertyName Host -NotePropertyValue ([string]$hostName)
            $opts | Add-Member -NotePropertyName PersonalLogin -NotePropertyValue ([string]$login)
            $res = Invoke-GitOp 'remote' $Row.Path $opts
        }
        'push' {
            $plan = Get-PushPlan $Row.Path
            if (-not $plan.Ok) { return $plan.Message }
            $q = "Push the current branch to origin?`n`nProject: $($Row.Path)`nRemote:  $($plan.Origin)`nBranch:  $($plan.Branch)`nCommits: $($plan.Count)`n`nThis will run:`n  $($plan.Command)`n`nIt is a plain push: nothing is forced, and tags and other branches are not pushed."
            if ([System.Windows.Forms.MessageBox]::Show($OwnerForm, $q, 'Push to origin', 'YesNo', 'Question') -ne [System.Windows.Forms.DialogResult]::Yes) { return 'Cancelled.' }
            $res = Invoke-GitOp 'push' $Row.Path $null
        }
        'rename-main' {
            $plan = Get-RenameMainPlan $Row.Path
            if (-not $plan.Ok) { return $plan.Message }
            $q = "Rename the branch '$($plan.Cur)' to 'main' in this project?`n`n$($Row.Path)`n`nThis will run:`n  " + ($plan.Commands -join "`n  ") + "`n`nNothing is deleted. Your files and history are untouched."
            if ([System.Windows.Forms.MessageBox]::Show($OwnerForm, $q, 'Rename branch to main', 'YesNo', 'Question') -ne [System.Windows.Forms.DialogResult]::Yes) { return 'Cancelled.' }
            $res = Invoke-GitOp 'rename-main' $Row.Path $null
        }
        'addurl' {
            $opts = Show-AddRemoteDialog $OwnerForm $Row.Name ($isGit -and (Test-GitHasCommits $Row.Path))
            if (-not $opts) { return 'Cancelled.' }
            $res = Invoke-GitOp 'remote' $Row.Path $opts
        }
        default { return "Unknown git action: $Op" }
    }
    if ($res.Ok) {
        $gi = Get-GitInfo $Row.Path
        $Row.IsGit = Test-Path -LiteralPath (Join-Path $Row.Path '.git')
        if ($gi) { $Row.Branch = $gi.Branch; $Row.Dirty = $gi.Dirty; $Row.RemoteUrl = $gi.RemoteUrl }
    }
    if (-not $res.Ok) { Write-AppLog "git $Op failed in $($Row.Path): $($res.Message)" }
    $res.Message
}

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
function Install-Update($Info, [string]$Dir = $PSScriptRoot, [string]$Cfg = $ConfigDir, [string]$Ver = $AppVersion) {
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
    [void]$ps.AddArgument($Info).AddArgument($PSScriptRoot).AddArgument($ConfigDir).AddArgument($AppVersion)
    @{ PS = $ps; Handle = $ps.BeginInvoke() }
}

# ---------------------------------------------------------------- free up space: delete the local copy of a project that is safe on its remote
# Behind right-click > Delete local copy..., Settings > Free up space... and -CleanupScan. Get-CleanupAssessment decides what is safe; the dialogs only
# show its answer. Hard blockers have no override. The only deletion is the one command Get-CleanupDeleteCommand builds (the string the confirm dialog
# shows is the string that runs), started by Start-CleanupDelete for a folder that was re-assessed moments before. The assessment functions run in
# background runspaces (Start-CleanupAnalysis), so each one used there has to be in that function's $fns list.

# Counts what is in a folder without following links (junctions and symlinks are counted, never entered): bytes, files, links, nested git repositories
# (a ".git" below the top folder outside node_modules, whose own commits would not be checked) and a size per top-level entry.
function Initialize-DiskType {
    if ('WoDisk' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System; using System.Collections.Generic; using System.IO;
public static class WoDisk {
  public class Info {
    public long Bytes; public long Files; public long Dirs; public int Links; public int Errors;
    public List<string> NestedGit = new List<string>();
    public Dictionary<string, long[]> Top = new Dictionary<string, long[]>(StringComparer.OrdinalIgnoreCase);
  }
  static void AddTop(Info r, string top, long bytes, long files) {
    long[] t; if (!r.Top.TryGetValue(top, out t)) { t = new long[2]; r.Top[top] = t; }
    t[0] += bytes; t[1] += files;
  }
  public static Info Measure(string root) {
    Info r = new Info();
    string rootNorm = root.TrimEnd('\\');
    Stack<KeyValuePair<string, string>> todo = new Stack<KeyValuePair<string, string>>();
    todo.Push(new KeyValuePair<string, string>(rootNorm, ""));
    while (todo.Count > 0) {
      KeyValuePair<string, string> cur = todo.Pop();
      bool isRoot = string.Equals(cur.Key, rootNorm, StringComparison.OrdinalIgnoreCase);
      try {
        DirectoryInfo di = new DirectoryInfo(cur.Key);
        foreach (FileSystemInfo fi in di.EnumerateFileSystemInfos()) {
          string tn = isRoot ? fi.Name : cur.Value;
          FileAttributes a = fi.Attributes;
          if ((a & FileAttributes.ReparsePoint) != 0) { r.Links++; if (isRoot) AddTop(r, tn, 0, 0); continue; }
          if (!isRoot && fi.Name == ".git" && r.NestedGit.Count < 20 && cur.Key.IndexOf("\\node_modules\\", StringComparison.OrdinalIgnoreCase) < 0) r.NestedGit.Add(cur.Key);
          if ((a & FileAttributes.Directory) != 0) { r.Dirs++; AddTop(r, tn, 0, 0); todo.Push(new KeyValuePair<string, string>(fi.FullName, tn)); }
          else {
            long len = 0; try { len = ((FileInfo)fi).Length; } catch (Exception) { r.Errors++; }
            r.Files++; r.Bytes += len; AddTop(r, tn, len, 1);
          }
        }
      } catch (Exception) { r.Errors++; }
    }
    return r;
  }
}
'@
}

# \\?\ form of a path: lifts the 260-character limit (deep node_modules trees), which cmd's rmdir otherwise reports as success while leaving files behind.
function ConvertTo-LongPath([string]$p) {
    if ($p.StartsWith('\\?\')) { return $p }
    if ($p.StartsWith('\\')) { return '\\?\UNC\' + $p.Substring(2) }
    '\\?\' + $p
}

function Format-Bytes([double]$b) {
    if ($b -ge 1GB) { return ('{0:N1} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N0} MB' -f ($b / 1MB)) }
    if ($b -ge 1KB) { return ('{0:N0} KB' -f ($b / 1KB)) }
    '{0:N0} B' -f $b
}

# ---- archive: zip a project folder (one file instead of thousands, which is what a file-count quota needs) and prove the zip is complete.
# WoZip runs on its own thread (the UI polls its fields). It never follows or stores links, writes to "<zip>.partial" and only renames it to the
# final name after reading every entry back and re-counting the source (files, bytes, newest file time): a zip that fails any step is deleted.
# It only READS the project folder; the original is removed later, by the same confirmed delete as everywhere else.
function Initialize-ZipType {
    if ('WoZip' -as [type]) { return }
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -ReferencedAssemblies 'System.IO.Compression' -TypeDefinition @'
using System; using System.Collections.Generic; using System.IO; using System.IO.Compression; using System.Text; using System.Threading;
public class WoZip {
  public string Src, Dst, Note, Error;
  public volatile bool Done, Cancel; public volatile int Phase;
  public long Files, Bytes, Dirs, Links, ExpectBytes, ZipBytes;
  public List<string> LinkNames = new List<string>();
  Thread th;
  public WoZip(string src, string dst, string note, long expectBytes) { Src = src.TrimEnd('\\'); Dst = dst; Note = note; ExpectBytes = expectBytes; }
  public void Start() { th = new Thread(Run); th.IsBackground = true; th.Start(); }
  static string LP(string p) { if (p.StartsWith("\\\\?\\")) return p; if (p.StartsWith("\\\\")) return "\\\\?\\UNC\\" + p.Substring(2); return "\\\\?\\" + p; }
  static void Tally(string root, out long files, out long bytes, out long newest) {
    files = 0; bytes = 0; newest = 0;
    Stack<string> todo = new Stack<string>(); todo.Push(root);
    while (todo.Count > 0) {
      DirectoryInfo di = new DirectoryInfo(LP(todo.Pop()));
      foreach (FileSystemInfo fi in di.EnumerateFileSystemInfos()) {
        if ((fi.Attributes & FileAttributes.ReparsePoint) != 0) continue;
        if ((fi.Attributes & FileAttributes.Directory) != 0) { todo.Push(fi.FullName); continue; }
        FileInfo f = (FileInfo)fi; files++; bytes += f.Length; long t = f.LastWriteTimeUtc.Ticks; if (t > newest) newest = t;
      }
    }
  }
  void Run() {
    string part = Dst + ".partial";
    try {
      if (File.Exists(Dst)) throw new IOException("The archive file already exists: " + Dst);
      string top = Path.GetFileName(Src); long newest = 0;
      byte[] buf = new byte[81920];
      using (FileStream fs = new FileStream(part, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
      using (ZipArchive za = new ZipArchive(fs, ZipArchiveMode.Create, false)) {
        ZipArchiveEntry me = za.CreateEntry(top + "/WRANGLER-ARCHIVE.txt", CompressionLevel.Optimal);
        using (StreamWriter w = new StreamWriter(me.Open(), new UTF8Encoding(false))) { w.Write(Note); }
        Stack<string[]> todo = new Stack<string[]>(); todo.Push(new string[] { Src, top });
        while (todo.Count > 0) {
          string[] cur = todo.Pop(); bool any = false;
          DirectoryInfo di = new DirectoryInfo(LP(cur[0]));
          foreach (FileSystemInfo fi in di.EnumerateFileSystemInfos()) {
            if (Cancel) throw new OperationCanceledException("Cancelled.");
            any = true; string rel = cur[1] + "/" + fi.Name;
            if ((fi.Attributes & FileAttributes.ReparsePoint) != 0) { Links++; if (LinkNames.Count < 50) LinkNames.Add(rel); continue; }
            if ((fi.Attributes & FileAttributes.Directory) != 0) { Dirs++; todo.Push(new string[] { fi.FullName, rel }); continue; }
            FileInfo f = (FileInfo)fi; long t = f.LastWriteTimeUtc.Ticks; if (t > newest) newest = t;
            ZipArchiveEntry en = za.CreateEntry(rel, CompressionLevel.Optimal);
            DateTime lw = f.LastWriteTime; if (lw.Year < 1980 || lw.Year > 2107) lw = new DateTime(1980, 1, 1);
            en.LastWriteTime = lw; long copied = 0;
            using (Stream o = en.Open())
            using (FileStream i = new FileStream(LP(f.FullName), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 81920)) {
              int n; while ((n = i.Read(buf, 0, buf.Length)) > 0) { if (Cancel) throw new OperationCanceledException("Cancelled."); o.Write(buf, 0, n); copied += n; Bytes += n; }
            }
            Files++;
          }
          if (!any && cur[1] != top) za.CreateEntry(cur[1] + "/");
        }
      }
      ZipBytes = new FileInfo(part).Length; Phase = 1;
      long vf = 0, vb = 0;
      using (FileStream fs = new FileStream(part, FileMode.Open, FileAccess.Read, FileShare.Read))
      using (ZipArchive za = new ZipArchive(fs, ZipArchiveMode.Read)) {
        foreach (ZipArchiveEntry e in za.Entries) {
          if (Cancel) throw new OperationCanceledException("Cancelled.");
          if (e.FullName.EndsWith("/") || e.FullName == top + "/WRANGLER-ARCHIVE.txt") continue;
          long got = 0; using (Stream s = e.Open()) { int n; while ((n = s.Read(buf, 0, buf.Length)) > 0) got += n; }
          if (got != e.Length) throw new IOException("Reading " + e.FullName + " back from the zip gave a different size.");
          vf++; vb += got;
        }
      }
      if (vf != Files || vb != Bytes) throw new IOException("The zip holds " + vf + " file(s) / " + vb + " bytes but " + Files + " file(s) / " + Bytes + " bytes were written.");
      long f2, b2, n2; Tally(Src, out f2, out b2, out n2);
      if (f2 != Files || b2 != Bytes || n2 != newest) throw new IOException("The folder changed while it was being archived (a file was added, removed or edited). Archive it again.");
      File.Move(part, Dst); Phase = 2;
    } catch (Exception ex) { Error = ex.Message; try { File.Delete(part); } catch (Exception) { } }
    Done = true;
  }
}
// Puts an archive back: extracts "<top>/..." from the zip into "<Dest>.restoring", checks the file count against the note, then renames it to Dest.
// Never overwrites (Dest must not exist), never deletes anything (a failed attempt leaves ".restoring" for the user to look at), never touches the zip.
public class WoUnzip {
  public string Zip, Dest, Top, Error;
  public long ExpectFiles, Files, Bytes, TotalFiles;
  public volatile bool Done, Cancel;
  Thread th;
  public WoUnzip(string zip, string dest, string top, long expectFiles) { Zip = zip; Dest = dest.TrimEnd('\\'); Top = top; ExpectFiles = expectFiles; }
  public void Start() { th = new Thread(Run); th.IsBackground = true; th.Start(); }
  static string LP(string p) { if (p.StartsWith("\\\\?\\")) return p; if (p.StartsWith("\\\\")) return "\\\\?\\UNC\\" + p.Substring(2); return "\\\\?\\" + p; }
  void Run() {
    string tmp = Dest + ".restoring";
    try {
      if (Directory.Exists(LP(Dest)) || File.Exists(LP(Dest))) throw new IOException("Something already exists at " + Dest + ". Nothing was restored.");
      if (Directory.Exists(LP(tmp))) throw new IOException("A leftover " + tmp + " exists from an earlier attempt. Look at it, remove it yourself, then restore again.");
      string prefix = Top + "/", note = prefix + "WRANGLER-ARCHIVE.txt"; byte[] buf = new byte[81920];
      Directory.CreateDirectory(LP(tmp));
      string tmpFull = tmp.TrimEnd('\\') + "\\";
      using (FileStream fs = new FileStream(LP(Zip), FileMode.Open, FileAccess.Read, FileShare.Read))
      using (ZipArchive za = new ZipArchive(fs, ZipArchiveMode.Read)) {
        foreach (ZipArchiveEntry e in za.Entries) { string n0 = e.FullName.Replace('\\', '/'); if (!n0.EndsWith("/") && n0 != note) TotalFiles++; }
        foreach (ZipArchiveEntry e in za.Entries) {
          if (Cancel) throw new OperationCanceledException("Cancelled.");
          string name = e.FullName.Replace('\\', '/');
          if (name == note) continue;
          if (!name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) throw new IOException("The zip holds an entry outside its project folder (" + e.FullName + "). Nothing was trusted; see " + tmp);
          string rel = name.Substring(prefix.Length);
          if (rel.Length == 0) continue;
          foreach (string seg in rel.Split('/')) { if (seg == ".." || seg.IndexOf(':') >= 0) throw new IOException("The zip holds an unsafe path (" + e.FullName + "). See " + tmp); }
          string target = tmpFull + rel.Replace('/', '\\').TrimEnd('\\');
          if (name.EndsWith("/")) { Directory.CreateDirectory(LP(target)); continue; }
          Directory.CreateDirectory(LP(Path.GetDirectoryName(target)));
          using (Stream s = e.Open())
          using (FileStream o = new FileStream(LP(target), FileMode.CreateNew, FileAccess.Write, FileShare.None, 81920)) {
            int n; while ((n = s.Read(buf, 0, buf.Length)) > 0) { if (Cancel) throw new OperationCanceledException("Cancelled."); o.Write(buf, 0, n); Bytes += n; }
          }
          try { File.SetLastWriteTime(LP(target), e.LastWriteTime.LocalDateTime); } catch (Exception) { }
          Files++;
        }
      }
      if (ExpectFiles >= 0 && Files != ExpectFiles) throw new IOException("The zip gave " + Files + " file(s) but its note says " + ExpectFiles + ". The files are in " + tmp + " for you to check; nothing was moved into place.");
      Directory.Move(LP(tmp), LP(Dest));
    } catch (Exception ex) { Error = ex.Message; }
    Done = true;
  }
}
'@
}

# PowerShell command that puts an archived folder back (shown in the confirm window, the log and the note inside the zip; never run by the app).
function Get-ArchiveRestoreCommand([string]$Zip, [string]$Dir) {
    $parent = Split-Path -Parent $Dir
    'powershell.exe -NoProfile -Command "Expand-Archive -LiteralPath ''' + ($Zip -replace "'", "''") + ''' -DestinationPath ''' + ($parent -replace "'", "''") + '''"'
}

# Starts restoring an archive on a background thread (poll .Done / .Error / .Files / .TotalFiles). Refuses an existing destination.
function Start-RestoreJob([string]$Zip, [string]$Dest, [string]$Top, [long]$ExpectFiles) {
    Initialize-ZipType
    $j = New-Object WoUnzip $Zip, $Dest, $Top, $ExpectFiles
    $j.Start(); $j
}

# Archives this app made: "<folder>-yyyyMMdd-HHmm[-n].zip" in each of $Folders (not recursive) that holds "<folder>/WRANGLER-ARCHIVE.txt".
# Cheap name test first, then only that one entry is read. Runs on the refresh runspace (listed in its $fns), so it uses nothing else from the script.
function Get-ArchiveZips([string[]]$Folders) {
    $out = @()
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { return $out }
    $seen = @{}
    foreach ($d in @($Folders)) {
        if (-not $d -or -not (Test-Path -LiteralPath $d -PathType Container)) { continue }
        foreach ($z in @(Get-ChildItem -LiteralPath $d -File -Filter '*.zip' -ErrorAction SilentlyContinue)) {
            $key = $z.FullName.ToLowerInvariant(); if ($seen.ContainsKey($key)) { continue }; $seen[$key] = $true
            if ($z.Name -notmatch '^(?<n>.+)-\d{8}-\d{4}(-\d+)?\.zip$') { continue }
            $top = $Matches['n']; $za = $null
            try {
                $za = [System.IO.Compression.ZipFile]::OpenRead($z.FullName)
                $e = $za.GetEntry($top + '/WRANGLER-ARCHIVE.txt')
                if (-not $e) { continue }
                $sr = New-Object System.IO.StreamReader($e.Open()); try { $note = $sr.ReadToEnd() } finally { $sr.Dispose() }
                $orig = ''; if ($note -match '(?m)^Original folder:\s*(.+?)\s*$') { $orig = $Matches[1] }
                $files = -1L; if ($note -match '(?m)^Files:\s*(\d+)') { $files = [long]$Matches[1] }
                $remote = ''; if ($note -match '(?m)^Remote:\s*(.+?)\s*$' -and $Matches[1] -ne '(none)') { $remote = $Matches[1] }
                $out += [pscustomobject]@{ Zip = $z.FullName; Top = $top; Original = $orig; Files = $files; Remote = $remote; ZipBytes = [long]$z.Length; Date = $z.LastWriteTime }
            } catch { } finally { if ($za) { $za.Dispose() } }
        }
    }
    $out
}

# Removes one archive zip (the picker's right-click > Remove archive). Only a file that is still an archive this app made, and only into the
# Recycle Bin (the shell asks if a file is too big for it), so it can be put back. Returns { Ok; Message }.
function Remove-ArchiveZip([string]$Zip) {
    $r = [pscustomobject]@{ Ok = $false; Message = '' }
    if (-not (Test-Path -LiteralPath $Zip -PathType Leaf)) { $r.Ok = $true; $r.Message = 'It was already gone.'; return $r }
    if ($DryRun) { $r.Message = "Dry run: would move $Zip to the Recycle Bin."; return $r }
    $still = @(Get-ArchiveZips @((Split-Path -Parent $Zip)) | Where-Object { [string]$_.Zip -ieq $Zip })
    if (-not $still.Count) { $r.Message = 'It is not (any longer) a zip this app made, so it was left alone.'; return $r }
    try {
        Add-Type -AssemblyName Microsoft.VisualBasic
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($Zip, [Microsoft.VisualBasic.FileIO.UIOption]::AllDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
    } catch { $r.Message = "Could not remove it: $($_.Exception.Message)"; return $r }
    if (Test-Path -LiteralPath $Zip) { $r.Message = 'It is still there (cancelled or refused).'; Write-AppLog "Remove archive: $Zip was not removed ($($r.Message))"; return $r }
    Write-AppLog "Remove archive: moved $Zip to the Recycle Bin."
    $r.Ok = $true; $r.Message = 'Moved to the Recycle Bin.'; $r
}

# Folders that can hold archives: the project roots, the parents of single project folders, and archiveFolder.
function Get-ArchiveSearchFolders {
    @(@($Roots) + @($ExtraProjects | ForEach-Object { Split-Path -Parent ([string]$_) }) + @([string]$cfg.archiveFolder) | Where-Object { $_ } | Select-Object -Unique)
}

# Turns Get-ArchiveZips results into the display-only list rows. Archives whose folder exists again are left out.
function ConvertTo-ArchivedRows($Archives) {
    $live = @()
    foreach ($a in @($Archives)) {
        if (-not $a -or -not $a.Zip) { continue }
        if ($a.Original -and (Test-Path -LiteralPath ([string]$a.Original))) { continue }
        if (Test-Path -LiteralPath (Join-Path (Split-Path -Parent ([string]$a.Zip)) ([string]$a.Top))) { continue }
        $live += $a
    }
    # One row per archived project: several zips of the same project (archived on different days) collapse into the newest, with the count shown.
    $arch = @()
    foreach ($g in @($live | Group-Object { ([string]$_.Top).ToLowerInvariant() })) {
        $zips = @($g.Group | Sort-Object { [datetime]$_.Date } -Descending); $a = $zips[0]; $dt = [datetime]$a.Date
        $label = $(if ($zips.Count -gt 1) { "$($a.Top) (archived, $($zips.Count) zips)" } else { "$($a.Top) (archived)" })
        $arch += [pscustomobject]@{ Name = $label; Path = [string]$a.Zip; LastActiveDt = $dt; Relative = (Format-Relative $dt); LastActive = $dt.ToString('yyyy-MM-dd HH:mm'); IsGit = $false; RemoteUrl = $null; Branch = ''; Dirty = $null; OriginHead = ''; HasUpstream = $false; Ahead = $null; BranchHint = ''; HasHistory = $false; HasPreset = $false; CostUsd = $null; CostText = ''; CostTip = ''; Archived = $true; Archive = $a; Zips = $zips }
    }
    @($arch | Sort-Object LastActiveDt -Descending)
}

# Starts zipping $Dir into $Zip on a background thread and returns the WoZip job (poll .Done / .Error / .Bytes / .Phase). Refuses a zip inside the folder itself.
function Start-ArchiveJob([string]$Dir, [string]$Zip, [long]$ExpectBytes, [string]$Note) {
    Initialize-ZipType
    $full = [System.IO.Path]::GetFullPath($Dir).TrimEnd('\'); $z = [System.IO.Path]::GetFullPath($Zip)
    if ($z.StartsWith($full + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "The archive would be inside the folder it archives ($z)." }
    $zd = Split-Path -Parent $z; if (-not (Test-Path -LiteralPath $zd)) { New-Item -ItemType Directory -Force -Path $zd | Out-Null }
    $j = New-Object WoZip $full, $z, $Note, $ExpectBytes
    $j.Start(); $j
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

# Opens each project folder in the user's IDE (config `ide`, default VS Code's `code`), one new window per project
# (`ideArgs`, default -n). Returns a status line. Launching an IDE never modifies the project.
# Friendly product name for the configured IDE command (config "ide"), so menus say "Visual Studio Code" rather than "code".
function Get-IdeDisplayName([string]$Command) {
    $c = ([string]$Command).Trim(); if (-not $c) { $c = 'code' }
    $leaf = [IO.Path]::GetFileNameWithoutExtension($c).ToLowerInvariant()
    $map = @{ 'code' = 'Visual Studio Code'; 'code-insiders' = 'Visual Studio Code Insiders'; 'codium' = 'VSCodium'; 'vscodium' = 'VSCodium'; 'cursor' = 'Cursor'; 'windsurf' = 'Windsurf'; 'zed' = 'Zed'
        'subl' = 'Sublime Text'; 'sublime_text' = 'Sublime Text'; 'notepad++' = 'Notepad++'; 'idea' = 'IntelliJ IDEA'; 'idea64' = 'IntelliJ IDEA'; 'pycharm' = 'PyCharm'; 'pycharm64' = 'PyCharm'
        'webstorm' = 'WebStorm'; 'webstorm64' = 'WebStorm'; 'rider' = 'Rider'; 'rider64' = 'Rider'; 'clion' = 'CLion'; 'goland' = 'GoLand'; 'phpstorm' = 'PhpStorm'; 'rubymine' = 'RubyMine'
        'devenv' = 'Visual Studio'; 'fleet' = 'Fleet'; 'atom' = 'Atom'; 'emacs' = 'Emacs'; 'gvim' = 'Vim'; 'nvim-qt' = 'Neovim' }
    if ($map.ContainsKey($leaf)) { return $map[$leaf] }
    [IO.Path]::GetFileNameWithoutExtension($c)
}

function Invoke-OpenIde([string[]]$Paths) {
    $ide = [string]$cfg.ide; if (-not $ide) { $ide = 'code' }
    $exe = $null
    $c = Get-Command $ide -ErrorAction SilentlyContinue | Where-Object { $_.CommandType -eq 'Application' } | Select-Object -First 1
    if ($c) { $exe = $c.Source }
    elseif ($ide -eq 'code') {
        $exe = @("$env:LOCALAPPDATA\Programs\Microsoft VS Code\bin\code.cmd", "$env:ProgramFiles\Microsoft VS Code\bin\code.cmd") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    }
    if (-not $exe) { return "Could not find '$ide' on PATH. Set `"ide`" in config.json (Settings > Edit config.json)." }
    $n = 0; $dry = @()
    foreach ($p in $Paths) {
        $a = ("$([string]$cfg.ideArgs) `"$p`"").Trim()
        if ($DryRun) { $dry += "ide: $exe $a"; $n++; continue }
        try {
            if ($exe -match '\.(cmd|bat)$') { Start-Process -FilePath 'cmd.exe' -ArgumentList "/c `"`"$exe`" $a`"" -WindowStyle Hidden }
            else { Start-Process -FilePath $exe -ArgumentList $a }
            $n++
        } catch { return "Could not start $ide : $_" }
    }
    if ($DryRun) { return ($dry -join "`n") }
    "Opened $n project(s) in $(Get-IdeDisplayName $ide)."
}

# ---------------------------------------------------------------- theme (light / dark, follows the Windows app mode)
# Config `theme`: "system" (default) follows Settings > Personalization > Colors > app mode and switches open windows live when it
# changes; "light" or "dark" fixes it. Settings > Theme in the picker changes it too. All of it lives in the WoTheme type so WinForms
# closures can reach it ([WoTheme]::...) without script functions. Every window goes through New-ThemedForm and every ToolTip through
# New-ThemedToolTip. Message boxes and the folder/color pickers are drawn by Windows itself and are not themed here.
function Initialize-Theme([string]$Mode, [int]$Zoom = 100) {
    if ('WoTheme' -as [type]) { return }
    try {
        Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing
        Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Windows.Forms.VisualStyles;
using Microsoft.Win32;

// Light/dark theme for the WinForms UI (C# 5: Windows PowerShell 5.1 compiles Add-Type code with the .NET Framework compiler).
// Light mode leaves every control exactly as WinForms draws it; dark mode recolors controls and remembers what it changed so a
// switch back to light restores the original values. Mode "system" follows Settings > Personalization > Colors > app mode
// (AppsUseLightTheme) and updates open windows when it changes. High contrast always wins: no dark palette is applied then.
public static class WoTheme {
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr hwnd, string subAppName, string subIdList);
    [DllImport("uxtheme.dll", EntryPoint = "#133")] static extern bool AllowDarkModeForWindow(IntPtr hwnd, bool allow);
    [DllImport("uxtheme.dll", EntryPoint = "#135")] static extern int SetPreferredAppMode(int mode);
    [DllImport("uxtheme.dll", EntryPoint = "#136")] static extern void FlushMenuThemes();
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    class Orig {
        public Color Back, Fore, Border, Over, Down, Link, ActiveLink, Visited, DisabledLink;
        public FlatStyle Flat;
        public BorderStyle Box;
        public bool VisualBack, HeaderHooked, NativeHooked, Grid, PaintHooked, BackSet, ForeSet, ComboHooked;
        public DrawMode Draw;
        public WoGridLines GridPainter;
        public WoCombo ComboPainter;
        public string Role = "";
    }

    static readonly ConditionalWeakTable<Control, Orig> seen = new ConditionalWeakTable<Control, Orig>();
    static readonly List<Form> forms = new List<Form>();
    static readonly List<WeakReference> tips = new List<WeakReference>();
    static string mode = "system";
    static bool dark, hooked, rendererSet, appModeSet;
    static int build = -1;

    public static event EventHandler Changed;
    public static string Mode { get { return mode; } }
    public static bool Dark { get { return dark; } }

    // Palette. Light values are exactly what the app drew before theming existed.
    public static Color Back { get { return dark ? Color.FromArgb(32, 32, 32) : SystemColors.Control; } }
    public static Color Fore { get { return dark ? Color.FromArgb(240, 240, 240) : SystemColors.ControlText; } }
    public static Color Field { get { return dark ? Color.FromArgb(43, 43, 43) : SystemColors.Window; } }
    public static Color FieldFore { get { return dark ? Color.FromArgb(240, 240, 240) : SystemColors.WindowText; } }
    public static Color Hint { get { return dark ? Color.FromArgb(160, 160, 160) : SystemColors.GrayText; } }
    public static Color Error { get { return dark ? Color.FromArgb(255, 128, 128) : Color.Firebrick; } }
    public static Color Link { get { return dark ? Color.FromArgb(102, 178, 255) : Color.FromArgb(0, 102, 204); } }
    public static Color Warn { get { return dark ? Color.FromArgb(255, 170, 80) : Color.FromArgb(196, 98, 0); } }
    public static Color OpenRow { get { return dark ? Color.FromArgb(28, 66, 40) : Color.FromArgb(222, 245, 226); } }
    public static Color Border { get { return dark ? Color.FromArgb(85, 85, 85) : SystemColors.ControlDark; } }
    public static Color Disabled { get { return dark ? Color.FromArgb(128, 128, 128) : SystemColors.GrayText; } }
    internal static Color ButtonBack { get { return Color.FromArgb(55, 55, 55); } }
    internal static Color ButtonHover { get { return Color.FromArgb(70, 70, 70); } }
    internal static Color ButtonDown { get { return Color.FromArgb(85, 85, 85); } }
    internal static Color HeaderBack { get { return Color.FromArgb(45, 45, 45); } }
    internal static Color HeaderLine { get { return Color.FromArgb(70, 70, 70); } }
    internal static Color GridLine { get { return Color.FromArgb(58, 58, 58); } }
    internal static Color SelectBack { get { return Color.FromArgb(38, 79, 120); } }
    internal static Color MenuBack { get { return Color.FromArgb(43, 43, 43); } }
    internal static Color MenuHover { get { return Color.FromArgb(65, 65, 65); } }
    internal static Color CheckBack { get { return Color.FromArgb(60, 90, 130); } }

    static int Build {
        get {
            if (build < 0) {
                build = 0;
                try {
                    object v = Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentBuildNumber", "0");
                    int b; if (v != null && int.TryParse(v.ToString(), out b)) build = b;
                } catch { }
            }
            return build;
        }
    }

    // True when Windows apps are set to dark (Settings > Personalization > Colors > Choose your default app mode).
    public static bool SystemIsDark() {
        try {
            object v = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1);
            return v is int && (int)v == 0;
        } catch { return false; }
    }

    static string Normalize(string m) {
        m = (m ?? "").Trim().ToLowerInvariant();
        return (m == "light" || m == "dark") ? m : "system";
    }

    static bool Resolve() {
        if (SystemInformation.HighContrast) return false;
        if (mode == "dark") return true;
        if (mode == "light") return false;
        return SystemIsDark();
    }

    // Call once, before the first window is created.
    public static void Init(string m) {
        mode = Normalize(m);
        dark = Resolve();
        ApplyGlobal();
        if (!hooked) { SystemEvents.UserPreferenceChanged += OnPreferenceChanged; hooked = true; }
        if (!zoomFilterSet) { Application.AddMessageFilter(new ZoomFilter()); zoomFilterSet = true; }
    }

    // ---- Zoom (percent, 70-250): scales the text and layout of every window, including ones opened later.
    // Each window remembers the zoom it currently shows (and its original font size) so changes are always relative to 100%.
    class ZoomState { public int Pct = 100; public float BaseSize; }
    static int zoom = 100;
    static readonly ConditionalWeakTable<Form, ZoomState> zoomStates = new ConditionalWeakTable<Form, ZoomState>();
    public static int Zoom { get { return zoom; } }
    public static int ClampZoom(int pct) { return Math.Max(70, Math.Min(250, pct)); }

    // Settings > Zoom, Ctrl+plus/minus/0, Ctrl+wheel, config `zoom`. Open windows change at once; Changed is raised so the list redraws.
    public static void SetZoom(int pct) {
        zoom = ClampZoom(pct);
        Form[] open; lock (forms) { open = forms.ToArray(); }
        // Freeze painting while the font, layout and list change, then repaint each window once (WM_SETREDRAW), so a zoom step is not drawn in pieces.
        List<Form> frozen = new List<Form>();
        foreach (Form f in open) { if (!f.IsDisposed && f.IsHandleCreated) { SendMessage(f.Handle, 0x000B, IntPtr.Zero, IntPtr.Zero); frozen.Add(f); } }
        try {
            foreach (Form f in frozen) ApplyZoom(f);
            EventHandler h = Changed;
            if (h != null) h(null, EventArgs.Empty);
        } finally {
            foreach (Form f in frozen) { if (!f.IsDisposed) { SendMessage(f.Handle, 0x000B, (IntPtr)1, IntPtr.Zero); f.Invalidate(true); } }
        }
    }

    // Raised after the user zoomed with Ctrl+wheel or Ctrl+plus/minus/0 (not for SetZoom calls from code): the picker saves `zoom`.
    public static event EventHandler ZoomStepped;
    static readonly int[] zoomSteps = { 70, 80, 90, 100, 110, 125, 150, 175, 200, 225, 250 };

    static void StepZoom(int dir) {   // dir: +1 larger, -1 smaller, 0 back to 100%
        int target = 100;
        if (dir > 0) { target = zoomSteps[zoomSteps.Length - 1]; foreach (int s in zoomSteps) { if (s > zoom) { target = s; break; } } }
        else if (dir < 0) { target = zoomSteps[0]; for (int i = zoomSteps.Length - 1; i >= 0; i--) { if (zoomSteps[i] < zoom) { target = zoomSteps[i]; break; } } }
        if (target == zoom) return;
        SetZoom(target);
        EventHandler h = ZoomStepped;
        if (h != null) h(null, EventArgs.Empty);
    }

    // Ctrl+wheel and Ctrl+plus/minus/0 anywhere in a Wrangler window (list, text boxes, dialogs). Installed once by Init.
    class ZoomFilter : IMessageFilter {
        int wheel;
        public bool PreFilterMessage(ref Message m) {
            bool isWheel = m.Msg == 0x020A, isKey = m.Msg == 0x0100;   // WM_MOUSEWHEEL, WM_KEYDOWN
            if (!isWheel && !isKey) return false;
            // The wheel message carries the key state itself (MK_CONTROL = 0x0008 in the low word of wParam); keys need the live state.
            bool ctrl = isWheel ? (((long)m.WParam & 0x0008) != 0 || (Control.ModifierKeys & Keys.Control) == Keys.Control) : (Control.ModifierKeys & Keys.Control) == Keys.Control;
            if (!ctrl) return false;
            Control c = Control.FromHandle(m.HWnd);
            Form f = c != null ? c.FindForm() : Form.ActiveForm;
            if (f == null) return false;
            lock (forms) { if (!forms.Contains(f)) return false; }
            try {
                if (isWheel) {
                    wheel += (short)(((long)m.WParam >> 16) & 0xFFFF);   // high word = wheel delta; a notch is 120, touchpads send less
                    int steps = wheel / 120; wheel -= steps * 120;
                    for (int i = 0; i < Math.Abs(steps); i++) StepZoom(steps > 0 ? 1 : -1);
                    return true;
                }
                int vk = (int)m.WParam;
                if (vk == 0xBB || vk == 0x6B) { StepZoom(1); return true; }          // = / + and numpad +
                if (vk == 0xBD || vk == 0x6D) { StepZoom(-1); return true; }         // - and numpad -
                if (vk == 0x30 || vk == 0x60) { StepZoom(0); return true; }          // 0 and numpad 0
            } catch { }
            return false;
        }
    }
    static bool zoomFilterSet;

    static void ApplyZoom(Form f) {
        ZoomState st;
        if (!zoomStates.TryGetValue(f, out st)) { st = new ZoomState(); st.BaseSize = f.Font.SizeInPoints; zoomStates.Add(f, st); }
        if (st.Pct == zoom) return;
        float r = zoom / (float)st.Pct;
        Rectangle wa = Screen.FromControl(f).WorkingArea;
        Point mid = new Point(f.Left + f.Width / 2, f.Top + f.Height / 2);
        f.SuspendLayout();
        try {
            // Font first (children without their own font inherit it), then the layout; both by the same factor so text still fits.
            Font old = f.Font;
            f.Font = new Font(old.FontFamily, st.BaseSize * zoom / 100f, old.Style, GraphicsUnit.Point);
            f.Scale(new SizeF(r, r));
            ScaleColumns(f, r);
        } finally { f.ResumeLayout(true); }
        st.Pct = zoom;
        // Keep the window centered where it was and on screen; if it is larger than the screen, it fills the screen instead.
        int w = Math.Min(f.Width, wa.Width), h = Math.Min(f.Height, wa.Height);
        int x = Math.Max(wa.Left, Math.Min(mid.X - w / 2, wa.Right - w)), y = Math.Max(wa.Top, Math.Min(mid.Y - h / 2, wa.Bottom - h));
        f.SetBounds(x, y, w, h);
    }

    static void ScaleColumns(Control c, float r) {
        ListView lv = c as ListView;
        if (lv != null) foreach (ColumnHeader col in lv.Columns) col.Width = (int)Math.Round(col.Width * r);
        foreach (Control k in c.Controls) ScaleColumns(k, r);
    }

    // Settings > Theme: switch now (UI thread). Raises Changed even when the colors stay the same.
    public static void SetMode(string m) {
        mode = Normalize(m);
        Refresh(true);
    }

    static void OnPreferenceChanged(object sender, UserPreferenceChangedEventArgs e) {
        if (mode != "system" && e.Category != UserPreferenceCategory.Accessibility) return;
        Form f = null;
        lock (forms) { foreach (Form x in forms) { if (x.IsHandleCreated && !x.IsDisposed) { f = x; break; } } }
        if (f == null) return;   // no window open: the next one picks up the current setting when it is created
        try {
            if (f.InvokeRequired) f.BeginInvoke(new MethodInvoker(delegate { Refresh(false); }));
            else Refresh(false);
        } catch { }
    }

    static void Refresh(bool force) {
        bool d = Resolve();
        if (d == dark && !force) return;
        bool flipped = d != dark;
        dark = d;
        if (flipped) {
            ApplyGlobal();
            Form[] open; lock (forms) { open = forms.ToArray(); }
            foreach (Form f in open) {
                if (f.IsDisposed) continue;
                TitleBar(f, true);
                ApplyTree(f);
                f.Invalidate(true);
            }
        }
        EventHandler h = Changed;
        if (h != null) h(null, EventArgs.Empty);
    }

    static void ApplyGlobal() {
        if (Build >= 17763 && (dark || appModeSet)) {
            // Native parts (text box right-click menus, scroll bars) follow the app mode. Undocumented uxtheme exports, so best effort.
            try { SetPreferredAppMode(dark ? (Build >= 18362 ? 2 : 1) : 0); FlushMenuThemes(); appModeSet = dark; } catch { }
        }
        if (dark) { ToolStripManager.Renderer = new WoDarkRenderer(); rendererSet = true; }
        else if (rendererSet) { ToolStripManager.RenderMode = ToolStripManagerRenderMode.Professional; rendererSet = false; }
        lock (tips) {
            for (int i = tips.Count - 1; i >= 0; i--) {
                ToolTip t = tips[i].Target as ToolTip;
                if (t == null) { tips.RemoveAt(i); continue; }
                try { t.OwnerDraw = dark; } catch { }
            }
        }
    }

    // Register a window: its title bar and controls follow the theme from now on. Call right after creating it.
    public static Form Track(Form f) {
        if (f == null) return f;
        f.HandleCreated += OnFormHandleCreated;
        f.Load += OnFormLoad;
        f.FormClosed += OnFormClosed;
        lock (forms) { forms.Add(f); }
        return f;
    }

    // Register a ToolTip: drawn dark in dark mode, native otherwise.
    public static ToolTip Tip(ToolTip t) {
        if (t == null) return t;
        t.Draw += OnTipDraw;
        t.OwnerDraw = dark;
        lock (tips) { tips.Add(new WeakReference(t)); }
        return t;
    }

    static void OnFormHandleCreated(object sender, EventArgs e) { TitleBar(sender as Form, false); }
    static void OnFormLoad(object sender, EventArgs e) {
        Control c = sender as Control;
        if (c == null) return;
        Form f = c as Form;
        if (f != null) { try { ApplyZoom(f); } catch { } }
        ApplyTree(c);
    }
    static void OnFormClosed(object sender, FormClosedEventArgs e) { lock (forms) { forms.Remove(sender as Form); } }

    static void TitleBar(Form f, bool redraw) {
        if (f == null || !f.IsHandleCreated || Build < 17763) return;
        try {
            int v = dark ? 1 : 0;
            // 20 = DWMWA_USE_IMMERSIVE_DARK_MODE (Windows 10 20H1 and later); 19 on 1809-1909.
            if (DwmSetWindowAttribute(f.Handle, 20, ref v, 4) != 0) DwmSetWindowAttribute(f.Handle, 19, ref v, 4);
            // 36 = DWMWA_TEXT_COLOR (Windows 11): bright caption text in dark mode, the system default otherwise. Ignored on Windows 10.
            int text = dark ? (Fore.B << 16) | (Fore.G << 8) | Fore.R : unchecked((int)0xFFFFFFFF);
            DwmSetWindowAttribute(f.Handle, 36, ref text, 4);
            if (redraw) SetWindowPos(f.Handle, IntPtr.Zero, 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0004 | 0x0010 | 0x0020);   // NOSIZE|NOMOVE|NOZORDER|NOACTIVATE|FRAMECHANGED
        } catch { }
    }

    // Recolor a control and everything inside it. In light mode only controls that were dark before are touched (restored).
    public static void ApplyTree(Control c) {
        if (c == null || c.IsDisposed) return;
        Orig o;
        if (!seen.TryGetValue(c, out o)) {
            if (dark) { o = Record(c); seen.Add(c, o); }
        }
        if (o != null && o.Role != "keep") { try { Style(c, o); } catch { } }
        foreach (Control k in c.Controls) ApplyTree(k);
    }

    // Leave a control's colors alone (for example a color swatch).
    public static void Keep(Control c) {
        if (c == null) return;
        Orig o;
        if (seen.TryGetValue(c, out o)) o.Role = "keep";
        else { o = new Orig(); o.Role = "keep"; seen.Add(c, o); }
    }

    static Orig Record(Control c) {
        Orig o = new Orig();
        o.Back = c.BackColor; o.Fore = c.ForeColor;
        // A color the control only inherits from its parent (ambient) is reset, not copied, when light mode restores it:
        // copying it would pin the parent's dark color on the control.
        o.BackSet = IsSet(c, "BackColor"); o.ForeSet = IsSet(c, "ForeColor");
        ButtonBase bb = c as ButtonBase;
        if (bb != null) {
            o.Flat = bb.FlatStyle; o.VisualBack = bb.UseVisualStyleBackColor;
            o.Border = bb.FlatAppearance.BorderColor; o.Over = bb.FlatAppearance.MouseOverBackColor; o.Down = bb.FlatAppearance.MouseDownBackColor;
        }
        ComboBox cb = c as ComboBox;
        if (cb != null) { o.Flat = cb.FlatStyle; o.Draw = cb.DrawMode; }
        ListView lv = c as ListView;
        if (lv != null) o.Grid = lv.GridLines;
        TextBox tb = c as TextBox;
        if (tb != null) o.Box = tb.BorderStyle;
        LinkLabel ll = c as LinkLabel;
        if (ll != null) { o.Link = ll.LinkColor; o.ActiveLink = ll.ActiveLinkColor; o.Visited = ll.VisitedLinkColor; o.DisabledLink = ll.DisabledLinkColor; }
        else if (c is Label) {
            int fc = c.ForeColor.ToArgb();
            if (fc == SystemColors.GrayText.ToArgb()) o.Role = "hint";
            else if (fc == Color.Firebrick.ToArgb() || fc == Color.Red.ToArgb()) o.Role = "error";
        }
        return o;
    }

    static void Style(Control c, Orig o) {
        if (c is Form) {
            if (dark) { c.BackColor = Back; c.ForeColor = Fore; } else Restore(c, o);
            return;
        }
        Button b = c as Button;
        if (b != null) {
            if (dark) {
                b.FlatStyle = FlatStyle.Flat; b.UseVisualStyleBackColor = false;
                b.BackColor = ButtonBack; b.ForeColor = Fore;
                b.FlatAppearance.BorderColor = Border; b.FlatAppearance.MouseOverBackColor = ButtonHover; b.FlatAppearance.MouseDownBackColor = ButtonDown;
                if (!o.PaintHooked) { b.Paint += OnButtonPaint; o.PaintHooked = true; }
            } else {
                b.FlatStyle = o.Flat; Restore(c, o);
                b.FlatAppearance.BorderColor = o.Border; b.FlatAppearance.MouseOverBackColor = o.Over; b.FlatAppearance.MouseDownBackColor = o.Down;
                b.UseVisualStyleBackColor = o.VisualBack;   // after BackColor, which clears it
            }
            return;
        }
        LinkLabel ll = c as LinkLabel;
        if (ll != null) {
            ll.LinkColor = dark ? Link : o.Link; ll.ActiveLinkColor = dark ? Link : o.ActiveLink;
            ll.VisitedLinkColor = dark ? Link : o.Visited; ll.DisabledLinkColor = dark ? Disabled : o.DisabledLink;
            return;
        }
        if (c is Label) {
            if (o.Role == "hint") c.ForeColor = dark ? Hint : o.Fore;
            else if (o.Role == "error") c.ForeColor = dark ? Error : o.Fore;
            return;   // other labels, check boxes, panels and group boxes inherit the form's colors
        }
        ComboBox cb = c as ComboBox;
        if (cb != null) {
            cb.FlatStyle = dark ? FlatStyle.Flat : o.Flat;
            if (dark) { cb.BackColor = Field; cb.ForeColor = FieldFore; } else Restore(c, o);
            // The flat style still draws the arrow button and the open list in light colors; WoCombo repaints the arrow and
            // the list items are drawn here.
            if (!o.ComboHooked) { cb.DrawItem += OnComboDrawItem; cb.DropDown += OnComboDropDown; o.ComboHooked = true; }
            if (dark && o.ComboPainter == null) o.ComboPainter = new WoCombo(cb);
            DrawMode want = dark ? DrawMode.OwnerDrawFixed : o.Draw;
            if (cb.DrawMode != want) cb.DrawMode = want;
            cb.Invalidate();
            return;
        }
        if (c is TextBoxBase || c is ListBox || c is ListView || c is TreeView || c is UpDownBase) {
            if (dark) { c.BackColor = Field; c.ForeColor = FieldFore; } else Restore(c, o);
            TextBox tb = c as TextBox;
            // The themed 3D border lights up in the Windows accent color on focus; a plain single border stays quiet in dark mode.
            if (tb != null && o.Box == BorderStyle.Fixed3D) tb.BorderStyle = dark ? BorderStyle.FixedSingle : o.Box;
            ListView lv = c as ListView;
            if (lv != null) {
                if (!o.HeaderHooked) {
                    lv.DrawColumnHeader += OnDrawHeader; lv.DrawItem += OnDrawItem; lv.DrawSubItem += OnDrawSubItem;
                    o.HeaderHooked = true;
                }
                lv.OwnerDraw = dark;   // only the column headers are drawn by us; rows stay native
                if (o.Grid) {
                    // Windows draws list grid lines in a fixed light color, so in dark mode they are turned off and drawn dim by WoGridLines.
                    if (dark && o.GridPainter == null) o.GridPainter = new WoGridLines(lv);
                    lv.GridLines = !dark;
                    lv.Invalidate();
                }
            }
            if (!(c is TextBox) || ((TextBox)c).Multiline) Native(c, o);
        }
    }

    // Dark scroll bars (and the list view's header strip) through the native "DarkMode_Explorer" theme, where Windows offers it.
    static void Native(Control c, Orig o) {
        if (Build < 17763) return;
        if (!o.NativeHooked) { c.HandleCreated += OnNativeHandleCreated; o.NativeHooked = true; }
        if (c.IsHandleCreated) NativeTheme(c);
    }
    static void OnNativeHandleCreated(object sender, EventArgs e) { Control c = sender as Control; if (c != null) NativeTheme(c); }
    static void NativeTheme(Control c) {
        try {
            IntPtr h = c.Handle;
            try { AllowDarkModeForWindow(h, dark); } catch { }
            SetWindowTheme(h, dark ? "DarkMode_Explorer" : null, null);
            if (c is ListView) {
                IntPtr hdr = SendMessage(h, 0x101F, IntPtr.Zero, IntPtr.Zero);   // LVM_GETHEADER
                if (hdr != IntPtr.Zero) {
                    try { AllowDarkModeForWindow(hdr, dark); } catch { }
                    SetWindowTheme(hdr, dark ? "DarkMode_ItemsView" : null, null);
                }
            }
        } catch { }
    }

    static void OnDrawHeader(object sender, DrawListViewColumnHeaderEventArgs e) {
        if (!dark) { e.DrawDefault = true; return; }
        Rectangle r = e.Bounds;
        using (SolidBrush bg = new SolidBrush(HeaderBack)) e.Graphics.FillRectangle(bg, r);
        using (Pen p = new Pen(HeaderLine)) {
            e.Graphics.DrawLine(p, r.Right - 1, r.Top + 3, r.Right - 1, r.Bottom - 4);
            e.Graphics.DrawLine(p, r.Left, r.Bottom - 1, r.Right, r.Bottom - 1);
        }
        TextFormatFlags f = TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix;
        HorizontalAlignment a = e.Header == null ? HorizontalAlignment.Left : e.Header.TextAlign;
        if (a == HorizontalAlignment.Right) f |= TextFormatFlags.Right; else if (a == HorizontalAlignment.Center) f |= TextFormatFlags.HorizontalCenter; else f |= TextFormatFlags.Left;
        string text = e.Header == null ? "" : e.Header.Text;
        TextRenderer.DrawText(e.Graphics, text, e.Font, Rectangle.Inflate(r, -6, 0), Fore, f);
    }
    static bool IsSet(Control c, string name) {
        try { PropertyDescriptor p = TypeDescriptor.GetProperties(c)[name]; return p == null || p.ShouldSerializeValue(c); } catch { return true; }
    }
    static void Restore(Control c, Orig o) {
        if (o.BackSet) c.BackColor = o.Back; else c.ResetBackColor();
        if (o.ForeSet) c.ForeColor = o.Fore; else c.ResetForeColor();
    }

    // Dark combo box items: the open list and, for a drop-down list, the closed box's text.
    static void OnComboDrawItem(object sender, DrawItemEventArgs e) {
        ComboBox cb = sender as ComboBox;
        if (cb == null) return;
        bool sel = (e.State & DrawItemState.Selected) != 0;
        Color back = dark ? (sel ? SelectBack : Field) : (sel ? SystemColors.Highlight : cb.BackColor);
        Color fore = dark ? FieldFore : (sel ? SystemColors.HighlightText : cb.ForeColor);
        using (SolidBrush bg = new SolidBrush(back)) e.Graphics.FillRectangle(bg, e.Bounds);
        if (e.Index >= 0 && e.Index < cb.Items.Count) {
            Rectangle tr = new Rectangle(e.Bounds.X + 2, e.Bounds.Y, Math.Max(0, e.Bounds.Width - 2), e.Bounds.Height);
            TextRenderer.DrawText(e.Graphics, cb.GetItemText(cb.Items[e.Index]), e.Font ?? cb.Font, tr, fore,
                TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }
    // Dark scroll bar on the open list, where Windows offers one.
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct COMBOBOXINFO { public int cbSize; public RECT rcItem, rcButton; public int stateButton; public IntPtr hwndCombo, hwndItem, hwndList; }
    [DllImport("user32.dll")] static extern bool GetComboBoxInfo(IntPtr hwnd, ref COMBOBOXINFO info);
    static void OnComboDropDown(object sender, EventArgs e) {
        ComboBox cb = sender as ComboBox;
        if (cb == null || Build < 17763) return;
        try {
            COMBOBOXINFO ci = new COMBOBOXINFO(); ci.cbSize = Marshal.SizeOf(typeof(COMBOBOXINFO));
            if (GetComboBoxInfo(cb.Handle, ref ci) && ci.hwndList != IntPtr.Zero) {
                try { AllowDarkModeForWindow(ci.hwndList, dark); } catch { }
                SetWindowTheme(ci.hwndList, dark ? "DarkMode_Explorer" : null, null);
            }
        } catch { }
    }

    // Whether the list had grid lines before dark mode turned the native ones off.
    static bool seenGrid(ListView lv) { Orig o; return seen.TryGetValue(lv, out o) && o.Grid; }

    // A disabled flat button draws its text in a gray that vanishes on a dark background; draw it lighter.
    static void OnButtonPaint(object sender, PaintEventArgs e) {
        Button b = sender as Button;
        if (!dark || b == null || b.Enabled || b.Image != null) return;
        Rectangle r = b.ClientRectangle;
        using (SolidBrush bg = new SolidBrush(ButtonBack)) e.Graphics.FillRectangle(bg, r);
        using (Pen p = new Pen(Border)) e.Graphics.DrawRectangle(p, r.X, r.Y, r.Width - 1, r.Height - 1);
        TextRenderer.DrawText(e.Graphics, b.Text, b.Font, r, Disabled, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis);
    }

    // Light mode: rows stay native. Dark mode: every row of a details list is drawn here, because the native dark theme draws
    // selected rows unevenly and the first column's text black on them. Cells keep their own colors; selected rows get one flat blue.
    static bool DrawRows(ListViewItem it) { return dark && it != null && it.ListView != null && it.ListView.View == View.Details; }
    static void OnDrawItem(object sender, DrawListViewItemEventArgs e) { e.DrawDefault = !DrawRows(e.Item); }
    static void OnDrawSubItem(object sender, DrawListViewSubItemEventArgs e) {
        if (!DrawRows(e.Item) || e.SubItem == null) { e.DrawDefault = true; return; }
        Rectangle b = e.Bounds;
        if (e.ColumnIndex == 0 && e.Header != null) b = new Rectangle(b.X, b.Y, e.Header.Width, b.Height);   // column 0 reports the whole row
        bool own = !e.Item.UseItemStyleForSubItems;
        bool sel = e.Item.Selected;
        Color back = sel ? SelectBack : (own ? e.SubItem.BackColor : e.Item.BackColor);
        if (back.IsEmpty) back = e.Item.ListView.BackColor;
        using (SolidBrush bg = new SolidBrush(back)) e.Graphics.FillRectangle(bg, b);
        using (Pen gp = new Pen(GridLine)) {
            if (e.Item.ListView.GridLines || seenGrid(e.Item.ListView)) {
                e.Graphics.DrawLine(gp, b.Left, b.Bottom - 1, b.Right - 1, b.Bottom - 1);
                e.Graphics.DrawLine(gp, b.Right - 1, b.Top, b.Right - 1, b.Bottom - 1);
            }
        }
        Rectangle tr = new Rectangle(b.X + 3, b.Y, Math.Max(0, b.Width - 4), b.Height);
        if (e.ColumnIndex == 0 && e.Item.ListView.CheckBoxes) {
            CheckBoxState cs = e.Item.Checked ? CheckBoxState.CheckedNormal : CheckBoxState.UncheckedNormal;
            Size gs = CheckBoxRenderer.GetGlyphSize(e.Graphics, cs);
            // Draw the box where Windows hit-tests it (the state-image slot, left of the icon/label), so a click on the box
            // ticks it instead of landing on the row and replacing the selection. The slot grows with display scaling.
            int slotRight = b.X + 20, textLeft = b.X + 20;
            try {
                Rectangle ic = e.Item.GetBounds(ItemBoundsPortion.Icon), lb = e.Item.GetBounds(ItemBoundsPortion.Label);
                if (ic.Left > b.X + gs.Width / 2 && ic.Left < b.X + 80) slotRight = ic.Left;
                if (lb.Left >= slotRight && lb.Left < b.X + 100) textLeft = lb.Left + 2;
            } catch { }
            int cx = b.X + Math.Max(0, (slotRight - b.X - gs.Width) / 2);
            CheckBoxRenderer.DrawCheckBox(e.Graphics, new Point(cx, b.Y + Math.Max(0, (b.Height - gs.Height) / 2)), cs);
            tr = new Rectangle(textLeft, b.Y, Math.Max(0, b.Right - textLeft - 1), b.Height);
        }
        Color fc = own ? e.SubItem.ForeColor : e.Item.ForeColor;
        Font font = (own ? e.SubItem.Font : e.Item.Font) ?? e.Item.ListView.Font;
        if (fc.IsEmpty || (sel && e.ColumnIndex == 0)) fc = FieldFore;
        TextFormatFlags f = TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix;
        HorizontalAlignment a = e.Header == null ? HorizontalAlignment.Left : e.Header.TextAlign;
        if (a == HorizontalAlignment.Right) f |= TextFormatFlags.Right; else if (a == HorizontalAlignment.Center) f |= TextFormatFlags.HorizontalCenter; else f |= TextFormatFlags.Left;
        TextRenderer.DrawText(e.Graphics, e.SubItem.Text, font, tr, fc, f);
    }

    static void OnTipDraw(object sender, DrawToolTipEventArgs e) {
        if (!dark) { e.DrawBackground(); e.DrawBorder(); e.DrawText(); return; }
        Rectangle r = e.Bounds;
        using (SolidBrush bg = new SolidBrush(MenuBack)) e.Graphics.FillRectangle(bg, r);
        using (Pen p = new Pen(Border)) e.Graphics.DrawRectangle(p, r.X, r.Y, r.Width - 1, r.Height - 1);
        Rectangle tr = new Rectangle(r.X + 3, r.Y, Math.Max(0, r.Width - 4), r.Height);
        TextRenderer.DrawText(e.Graphics, e.ToolTipText, e.Font, tr, Fore, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }
}

// Draws dim grid lines over a details-view ListView after Windows paints it (dark mode only, native grid lines off).
public class WoGridLines : NativeWindow {
    readonly ListView lv;
    public WoGridLines(ListView l) {
        lv = l;
        l.HandleCreated += OnHandleCreated;
        l.HandleDestroyed += OnHandleDestroyed;
        if (l.IsHandleCreated) AssignHandle(l.Handle);
    }
    void OnHandleCreated(object sender, EventArgs e) { if (Handle == IntPtr.Zero) AssignHandle(lv.Handle); }
    void OnHandleDestroyed(object sender, EventArgs e) { ReleaseHandle(); }
    protected override void WndProc(ref Message m) {
        base.WndProc(ref m);
        if (m.Msg == 0x000F && WoTheme.Dark && !lv.GridLines) { try { Draw(); } catch { } }   // WM_PAINT
    }
    void Draw() {
        if (lv.IsDisposed || lv.View != View.Details || lv.Items.Count == 0) return;
        ListViewItem first = lv.TopItem;
        if (first == null) return;
        Rectangle fb = first.Bounds;
        int h = fb.Height;
        if (h <= 0) return;
        Rectangle cr = lv.ClientRectangle;
        int yEnd = Math.Min(cr.Bottom, fb.Top + (lv.Items.Count - first.Index) * h);
        ColumnHeader[] cols = new ColumnHeader[lv.Columns.Count];
        foreach (ColumnHeader c in lv.Columns) { if (c.DisplayIndex >= 0 && c.DisplayIndex < cols.Length) cols[c.DisplayIndex] = c; }
        using (Graphics g = lv.CreateGraphics())
        using (Pen p = new Pen(WoTheme.GridLine)) {
            for (int y = fb.Top + h - 1; y < yEnd; y += h) g.DrawLine(p, cr.Left, y, cr.Right, y);
            int x = fb.Left;   // includes the horizontal scroll offset
            foreach (ColumnHeader c in cols) {
                if (c == null) continue;
                x += c.Width;
                if (x - 1 >= cr.Left && x - 1 < cr.Right) g.DrawLine(p, x - 1, fb.Top, x - 1, yEnd - 1);
            }
        }
    }
}

// Repaints a flat combo box's arrow button and border in dark mode (WinForms draws them in light system colors).
public class WoCombo : NativeWindow {
    readonly ComboBox cb;
    public WoCombo(ComboBox c) {
        cb = c;
        c.HandleCreated += OnHandleCreated;
        c.HandleDestroyed += OnHandleDestroyed;
        if (c.IsHandleCreated) AssignHandle(c.Handle);
    }
    void OnHandleCreated(object sender, EventArgs e) { if (Handle == IntPtr.Zero) AssignHandle(cb.Handle); }
    void OnHandleDestroyed(object sender, EventArgs e) { ReleaseHandle(); }
    protected override void WndProc(ref Message m) {
        base.WndProc(ref m);
        if (m.Msg == 0x000F && WoTheme.Dark && cb.FlatStyle == FlatStyle.Flat) { try { Draw(); } catch { } }   // WM_PAINT
    }
    void Draw() {
        if (cb.IsDisposed) return;
        Rectangle r = cb.ClientRectangle;
        if (r.Width < 20 || r.Height < 8) return;
        int w = SystemInformation.VerticalScrollBarWidth;
        Rectangle arrow = new Rectangle(r.Right - w - 1, r.Top + 1, w, r.Height - 2);
        using (Graphics g = cb.CreateGraphics()) {
            using (SolidBrush bg = new SolidBrush(cb.Enabled ? WoTheme.ButtonBack : WoTheme.Field)) g.FillRectangle(bg, arrow);
            using (Pen p = new Pen(WoTheme.Border)) {
                g.DrawRectangle(p, r.X, r.Y, r.Width - 1, r.Height - 1);
                g.DrawLine(p, arrow.Left - 1, arrow.Top, arrow.Left - 1, arrow.Bottom - 1);
            }
            int cx = arrow.Left + arrow.Width / 2, cy = arrow.Top + arrow.Height / 2;
            Point[] tri = { new Point(cx - 4, cy - 2), new Point(cx + 4, cy - 2), new Point(cx, cy + 2) };
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (SolidBrush fb = new SolidBrush(cb.Enabled ? WoTheme.Fore : WoTheme.Disabled)) g.FillPolygon(fb, tri);
        }
    }
}

public class WoDarkColors : ProfessionalColorTable {
    public WoDarkColors() { UseSystemColors = false; }
    public override Color ToolStripDropDownBackground { get { return WoTheme.MenuBack; } }
    public override Color ImageMarginGradientBegin { get { return WoTheme.MenuBack; } }
    public override Color ImageMarginGradientMiddle { get { return WoTheme.MenuBack; } }
    public override Color ImageMarginGradientEnd { get { return WoTheme.MenuBack; } }
    public override Color MenuBorder { get { return WoTheme.Border; } }
    public override Color MenuItemBorder { get { return WoTheme.MenuHover; } }
    public override Color MenuItemSelected { get { return WoTheme.MenuHover; } }
    public override Color MenuItemSelectedGradientBegin { get { return WoTheme.MenuHover; } }
    public override Color MenuItemSelectedGradientEnd { get { return WoTheme.MenuHover; } }
    public override Color MenuItemPressedGradientBegin { get { return WoTheme.MenuHover; } }
    public override Color MenuItemPressedGradientMiddle { get { return WoTheme.MenuHover; } }
    public override Color MenuItemPressedGradientEnd { get { return WoTheme.MenuHover; } }
    public override Color SeparatorDark { get { return WoTheme.Border; } }
    public override Color SeparatorLight { get { return WoTheme.MenuBack; } }
    public override Color CheckBackground { get { return WoTheme.CheckBack; } }
    public override Color CheckSelectedBackground { get { return WoTheme.CheckBack; } }
    public override Color CheckPressedBackground { get { return WoTheme.CheckBack; } }
    public override Color ToolStripBorder { get { return WoTheme.Border; } }
    public override Color ToolStripGradientBegin { get { return WoTheme.Back; } }
    public override Color ToolStripGradientMiddle { get { return WoTheme.Back; } }
    public override Color ToolStripGradientEnd { get { return WoTheme.Back; } }
}

public class WoDarkRenderer : ToolStripProfessionalRenderer {
    public WoDarkRenderer() : base(new WoDarkColors()) { RoundedEdges = false; }
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e) {
        e.TextColor = (e.Item != null && !e.Item.Enabled) ? WoTheme.Disabled : WoTheme.Fore;
        base.OnRenderItemText(e);
    }
    protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e) {
        e.ArrowColor = (e.Item != null && !e.Item.Enabled) ? WoTheme.Disabled : WoTheme.Fore;
        base.OnRenderArrow(e);
    }
    // The stock check mark is a black bitmap; draw a light one instead.
    protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e) {
        Rectangle r = e.ImageRectangle;
        if (r.Width <= 0 || r.Height <= 0) { base.OnRenderItemCheck(e); return; }
        r = Rectangle.Inflate(r, 1, 1);
        using (SolidBrush b = new SolidBrush(WoTheme.CheckBack)) e.Graphics.FillRectangle(b, r);
        SmoothingMode old = e.Graphics.SmoothingMode;
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using (Pen p = new Pen(WoTheme.Fore, 2f)) {
            e.Graphics.DrawLines(p, new PointF[] {
                new PointF(r.Left + r.Width * 0.25f, r.Top + r.Height * 0.52f),
                new PointF(r.Left + r.Width * 0.43f, r.Top + r.Height * 0.70f),
                new PointF(r.Left + r.Width * 0.76f, r.Top + r.Height * 0.32f) });
        }
        e.Graphics.SmoothingMode = old;
    }
}
'@
        [WoTheme]::Init($Mode); [WoTheme]::SetZoom($Zoom)
    } catch { Write-AppLog "Theme support unavailable, the windows stay light: $_" }
}

# A new Form registered with the theme (title bar and controls follow light/dark). Use instead of New-Object ...Form.
# Gives the controls of a window names a screen reader can announce (buttons and check boxes by their text; lists, boxes and edit fields by the
# label next to them or by the window title). Call it once after the controls are added. Never changes how anything looks or behaves.
function Set-AccessibleNames($Container, [string]$Fallback = '') {
    try {
        $lastLabel = ''
        foreach ($c in @($Container.Controls)) {
            if ($c -is [System.Windows.Forms.Label]) { if ($c.Text -and $c.Text.Length -lt 60) { $lastLabel = ([string]$c.Text).Trim().TrimEnd(':') }; continue }
            if ($c.AccessibleName) { continue }
            if ($c -is [System.Windows.Forms.Button] -or $c -is [System.Windows.Forms.CheckBox]) { $c.AccessibleName = ([string]$c.Text) -replace '\.\.\.$', '' -replace '&', '' }
            elseif ($c -is [System.Windows.Forms.ListView] -or $c -is [System.Windows.Forms.TextBox] -or $c -is [System.Windows.Forms.ComboBox] -or $c -is [System.Windows.Forms.NumericUpDown]) {
                $n = $(if ($lastLabel) { $lastLabel } else { $Fallback }); if ($n) { $c.AccessibleName = $n }
            }
        }
    } catch { }
}

function New-ThemedForm {
    $f = New-Object System.Windows.Forms.Form
    if ('WoTheme' -as [type]) { [void][WoTheme]::Track($f) }
    $f
}

# A new ToolTip drawn in the theme's colors. Use instead of New-Object ...ToolTip.
function New-ThemedToolTip {
    $t = New-Object System.Windows.Forms.ToolTip
    if ('WoTheme' -as [type]) { [void][WoTheme]::Tip($t) }
    $t
}

# ---------------------------------------------------------------- branding images, splash, About
# Reads an image from assets\ into memory (so the file is never locked). Returns $null if it is missing or unreadable.
function Get-ArtImage([string]$Name) {
    try {
        Add-Type -AssemblyName System.Drawing
        $f = Join-Path $PSScriptRoot "assets\$Name"
        if (-not (Test-Path -LiteralPath $f)) { return $null }
        $ms = New-Object IO.MemoryStream(, [IO.File]::ReadAllBytes($f))
        $img = [System.Drawing.Image]::FromStream($ms)
        $bmp = New-Object System.Drawing.Bitmap($img); $img.Dispose(); $ms.Dispose()
        return $bmp
    } catch { return $null }
}

# Startup splash: shown while the projects are scanned, closed just before the picker appears.
function Show-Splash {
    try {
        $art = Get-ArtImage 'splash.jpg'
        if (-not $art) { return }
        Add-Type -AssemblyName System.Windows.Forms
        $f = New-Object System.Windows.Forms.Form
        $f.FormBorderStyle = 'None'; $f.StartPosition = 'CenterScreen'; $f.TopMost = $true; $f.ShowInTaskbar = $false
        $f.BackColor = [System.Drawing.Color]::FromArgb(14, 22, 40)
        $f.ClientSize = New-Object System.Drawing.Size(($art.Width), ($art.Height + 28))
        $pic = New-Object System.Windows.Forms.PictureBox
        $pic.Image = $art; $pic.SizeMode = 'Zoom'; $pic.Location = New-Object System.Drawing.Point(0, 0); $pic.Size = New-Object System.Drawing.Size($art.Width, $art.Height)
        $lbl = New-Object System.Windows.Forms.Label
        $lbl.Text = "Rounding up your projects..."; $lbl.ForeColor = [System.Drawing.Color]::FromArgb(240, 200, 90); $lbl.TextAlign = 'MiddleCenter'
        $lbl.Location = New-Object System.Drawing.Point(0, $art.Height); $lbl.Size = New-Object System.Drawing.Size($art.Width, 28)
        $f.Controls.AddRange(@($pic, $lbl))
        $f.Show(); $f.Refresh(); [System.Windows.Forms.Application]::DoEvents()
        $script:Splash = $f
    } catch { }
}
function Close-Splash {
    if ($script:Splash) {
        try { $img = $script:Splash.Controls[0].Image; $script:Splash.Close(); $script:Splash.Dispose(); if ($img) { $img.Dispose() } } catch { }
        $script:Splash = $null
    }
}

# About box: the full-width art (click it for the full-size image), version and links.
function Show-AboutDialog($OwnerForm) {
    Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing
    $art = Get-ArtImage 'splash.jpg'
    $w = 640; $h = 0; if ($art) { $h = $art.Height }
    $dlg = New-ThemedForm
    $dlg.Text = "About $AppName"; $dlg.ClientSize = New-Object System.Drawing.Size(($w + 24), ($h + 130))
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'
    $tip = New-ThemedToolTip
    $y = 12
    if ($art) {
        $pic = New-Object System.Windows.Forms.PictureBox
        $pic.Image = $art; $pic.SizeMode = 'Zoom'; $pic.Cursor = [System.Windows.Forms.Cursors]::Hand
        $pic.Location = New-Object System.Drawing.Point(12, $y); $pic.Size = New-Object System.Drawing.Size($w, $h)
        $full = Join-Path $PSScriptRoot 'assets\concept.jpg'
        $pic.Add_Click({ try { Start-Process -FilePath $full } catch { } }.GetNewClosure())
        $tip.SetToolTip($pic, 'Click to open the full-size image in your default viewer.')
        $dlg.Controls.Add($pic); $y += $h + 8
    }
    $ver = New-Object System.Windows.Forms.Label
    $ver.Text = "$AppName v$AppVersion`n$AppTagline"
    $ver.Location = New-Object System.Drawing.Point(12, $y); $ver.Size = New-Object System.Drawing.Size($w, 36)
    $links = New-Object System.Windows.Forms.LinkLabel
    $repo = "https://github.com/$($cfg.updateRepo)"
    $links.Text = 'Repository  |  Open issues  |  Changelog'
    $links.Location = New-Object System.Drawing.Point(12, ($y + 40)); $links.AutoSize = $true
    [void]$links.Links.Add(0, 10, $repo); [void]$links.Links.Add(15, 11, "$repo/issues"); [void]$links.Links.Add(31, 9, 'changelog')
    $links.Add_LinkClicked({
        param($s, $e)
        try { if ([string]$e.Link.LinkData -eq 'changelog') { [void](Open-Changelog) } else { Start-Process ([string]$e.Link.LinkData) } } catch { }
    })
    $close = New-Object System.Windows.Forms.Button
    $close.Text = 'Close'; $close.Location = New-Object System.Drawing.Point(($w - 78), ($y + 40)); $close.Size = New-Object System.Drawing.Size(90, 28)
    $close.DialogResult = [System.Windows.Forms.DialogResult]::Cancel; $dlg.CancelButton = $close; $dlg.AcceptButton = $close
    $dlg.Controls.AddRange(@($ver, $links, $close))
    [void]$dlg.ShowDialog($OwnerForm)
    $dlg.Dispose(); if ($art) { $art.Dispose() }
}

# ---------------------------------------------------------------- Claude Code data health (retention + telemetry)
# Cost totals and any later usage review depend on Claude Code keeping its session files. It deletes transcripts older than
# `cleanupPeriodDays` (default 30) at startup. This reads the settings (names and on/off only, never endpoint values) and can, after a
# confirmation, set that one key.
function Get-ClaudeDataHealth {
    $h = @{ File = (Join-Path $env:USERPROFILE '.claude\settings.json'); Retention = $null; Telemetry = $false; Exporters = @(); PromptLogging = $false; Files = 0; Bytes = 0L; Oldest = $null }
    $envNames = @{}
    if (Test-Path -LiteralPath $h.File) {
        try {
            $j = Get-Content -LiteralPath $h.File -Raw | ConvertFrom-Json
            if ($j.PSObject.Properties['cleanupPeriodDays']) { $h.Retention = [int]$j.cleanupPeriodDays }
            if ($j.env) { foreach ($p in $j.env.PSObject.Properties) { $envNames[$p.Name] = [string]$p.Value } }
        } catch { Write-AppLog "could not read Claude settings for the data health check: $_" }
    }
    foreach ($n in 'CLAUDE_CODE_ENABLE_TELEMETRY', 'OTEL_METRICS_EXPORTER', 'OTEL_LOGS_EXPORTER', 'OTEL_TRACES_EXPORTER', 'OTEL_EXPORTER_OTLP_ENDPOINT', 'OTEL_LOG_USER_PROMPTS') {
        if (-not $envNames.ContainsKey($n)) { $v = [Environment]::GetEnvironmentVariable($n); if ($v) { $envNames[$n] = $v } }
    }
    $h.Telemetry = ($envNames['CLAUDE_CODE_ENABLE_TELEMETRY'] -eq '1')
    $h.PromptLogging = ($envNames['OTEL_LOG_USER_PROMPTS'] -eq '1')
    $h.Exporters = @($envNames.Keys | Where-Object { $_ -like 'OTEL_*' -and $_ -ne 'OTEL_LOG_USER_PROMPTS' } | Sort-Object)
    $proj = Join-Path $env:USERPROFILE '.claude\projects'
    if (Test-Path -LiteralPath $proj) {
        foreach ($f in Get-ChildItem -LiteralPath $proj -Recurse -Filter *.jsonl -File -ErrorAction SilentlyContinue) {
            $h.Files++; $h.Bytes += $f.Length
            if (-not $h.Oldest -or $f.LastWriteTime -lt $h.Oldest) { $h.Oldest = $f.LastWriteTime }
        }
    }
    $h
}

function Get-ClaudeDataHealthText($h) {
    $ret = $(if ($null -eq $h.Retention) { '30 days (Claude Code default; not set in settings.json)' } else { "$($h.Retention) days (set in settings.json)" })
    $old = $(if ($h.Oldest) { "oldest from $($h.Oldest.ToString('yyyy-MM-dd')) ($([int]((Get-Date) - $h.Oldest).TotalDays) days ago)" } else { 'none found' })
    $tele = $(if ($h.Telemetry) { 'on' } else { 'off' })
    $ex = $(if ($h.Exporters.Count) { $h.Exporters -join ', ' } else { '(none)' })
    $pl = $(if ($h.PromptLogging) { 'ON: prompt text is sent to the telemetry endpoint' } else { 'off' })
    $rec = $(if ($null -eq $h.Retention -or $h.Retention -lt 90) { "Recommendation: raise it, e.g. to 90 days, so cost history and any later review of how you use Claude Code keep their data (the button below makes that one change after asking)." } else { 'Retention is long enough for cost history and later review.' })
    @(
        'CLAUDE CODE SESSION HISTORY',
        "  Kept for: $ret",
        "  On disk now: $($h.Files) transcript files, $([math]::Round($h.Bytes / 1MB, 1)) MB; $old",
        '',
        "Claude Code deletes transcripts older than this each time it starts. The $AppShortName keeps its own cost totals, so those survive, but anything that reviews what you actually did (prompts, tools, subagents) needs the files themselves.",
        $rec,
        '',
        'TELEMETRY (OpenTelemetry)',
        "  Enabled: $tele     Exporter settings present: $ex",
        "  Prompt text logging: $pl",
        '  This app never changes telemetry. See https://code.claude.com/docs/en/monitoring-usage',
        '',
        'Note: transcripts are plain text and can contain secrets that tools printed (for example from .env files).'
    ) -join "`r`n"
}

# Sets cleanupPeriodDays in ~\.claude\settings.json: backup first, edit only that key as text (everything else stays byte for byte), verify, else restore.
function Set-ClaudeRetention([int]$Days) {
    $f = Join-Path $env:USERPROFILE '.claude\settings.json'
    try {
        $dir = Split-Path -Parent $f; if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        if (-not (Test-Path -LiteralPath $f)) { Set-Content -LiteralPath $f -Value "{`r`n  `"cleanupPeriodDays`": $Days`r`n}" -Encoding UTF8; return [pscustomobject]@{ Ok = $true; Message = "Created $f with cleanupPeriodDays = $Days." } }
        $txt = [IO.File]::ReadAllText($f); $bak = "$f.bak"; Copy-Item -LiteralPath $f -Destination $bak -Force
        if ($txt -match '"cleanupPeriodDays"\s*:\s*\d+') { $new = [regex]::Replace($txt, '("cleanupPeriodDays"\s*:\s*)\d+', ('${1}' + $Days), 1) }
        else {
            $m = [regex]::Match($txt, '\{'); if (-not $m.Success) { return [pscustomobject]@{ Ok = $false; Message = 'settings.json does not look like a JSON object; nothing changed.' } }
            $rest = $txt.Substring($m.Index + 1); $comma = $(if ($rest -match '^\s*"') { ',' } else { '' })
            $new = $txt.Substring(0, $m.Index + 1) + "`r`n  `"cleanupPeriodDays`": $Days$comma" + $rest
        }
        [IO.File]::WriteAllText($f, $new, (New-Object System.Text.UTF8Encoding($false)))
        $ok = $false; try { $ok = ([int]((Get-Content -LiteralPath $f -Raw | ConvertFrom-Json).cleanupPeriodDays) -eq $Days) } catch { Write-AppLog "could not read Claude settings: $_" }
        if (-not $ok) { Copy-Item -LiteralPath $bak -Destination $f -Force; return [pscustomobject]@{ Ok = $false; Message = 'The edited file did not validate; the original was restored.' } }
        [pscustomobject]@{ Ok = $true; Message = "Set cleanupPeriodDays = $Days (backup: $bak)." }
    } catch { [pscustomobject]@{ Ok = $false; Message = "Could not change settings.json: $_" } }
}

function Show-DataHealthDialog($OwnerForm) {
    Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing
    $dlg = New-ThemedForm
    $dlg.Text = 'Claude Code data health'; $dlg.ClientSize = New-Object System.Drawing.Size(640, 430)
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'
    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true; $box.ReadOnly = $true; $box.ScrollBars = 'Vertical'; $box.Location = New-Object System.Drawing.Point(12, 12); $box.Size = New-Object System.Drawing.Size(616, 360); $box.BackColor = [System.Drawing.SystemColors]::Window
    $bSet = New-Object System.Windows.Forms.Button; $bSet.Text = 'Set retention to 90 days...'; $bSet.Location = New-Object System.Drawing.Point(12, 384); $bSet.Size = New-Object System.Drawing.Size(190, 28)
    $bCopy = New-Object System.Windows.Forms.Button; $bCopy.Text = 'Copy snippet'; $bCopy.Location = New-Object System.Drawing.Point(210, 384); $bCopy.Size = New-Object System.Drawing.Size(100, 28)
    $bOpen = New-Object System.Windows.Forms.Button; $bOpen.Text = 'Open settings.json'; $bOpen.Location = New-Object System.Drawing.Point(318, 384); $bOpen.Size = New-Object System.Drawing.Size(130, 28)
    $bClose = New-Object System.Windows.Forms.Button; $bClose.Text = 'Close'; $bClose.Location = New-Object System.Drawing.Point(538, 384); $bClose.Size = New-Object System.Drawing.Size(90, 28)
    $bClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel; $dlg.CancelButton = $bClose
    $dlg.Controls.AddRange(@($box, $bSet, $bCopy, $bOpen, $bClose))
    $tip = New-ThemedToolTip
    $tip.SetToolTip($bSet, 'Adds "cleanupPeriodDays": 90 to ~\.claude\settings.json after asking, keeping a settings.json.bak backup. Nothing else is changed.')
    $tip.SetToolTip($bCopy, 'Copy the one-line setting to paste into settings.json yourself.')
    $refresh = {
        $h = Get-ClaudeDataHealth; $box.Text = Get-ClaudeDataHealthText $h
        $bSet.Enabled = ($null -eq $h.Retention -or $h.Retention -lt 90)
    }.GetNewClosure()
    & $refresh
    $bCopy.Add_Click({ try { [System.Windows.Forms.Clipboard]::SetText('"cleanupPeriodDays": 90') } catch { } }.GetNewClosure())
    $bOpen.Add_Click({ $f = Join-Path $env:USERPROFILE '.claude\settings.json'; try { if (Test-Path -LiteralPath $f) { Start-Process -FilePath $f } else { Start-Process explorer.exe -ArgumentList (Split-Path -Parent $f) } } catch { } }.GetNewClosure())
    $bSet.Add_Click({
        $f = Join-Path $env:USERPROFILE '.claude\settings.json'
        $q = "Change one setting in Claude Code's settings?`n`nFile: $f`nChange: set cleanupPeriodDays to 90 (keep session history for about 3 months instead of deleting it after the current period).`n`nA backup is saved as settings.json.bak first and nothing else in the file is touched."
        if ([System.Windows.Forms.MessageBox]::Show($dlg, $q, 'Set Claude Code retention', 'YesNo', 'Question') -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        $r = Set-ClaudeRetention 90
        [void][System.Windows.Forms.MessageBox]::Show($dlg, $r.Message, 'Claude Code data health')
        & $refresh
    }.GetNewClosure())
    [void]$dlg.ShowDialog($OwnerForm)
    $dlg.Dispose()
}

# Opens CHANGELOG.md from the install folder (always matches the installed version, works offline); falls back to GitHub.
function Open-Changelog {
    $f = Join-Path $PSScriptRoot 'CHANGELOG.md'
    try {
        if (Test-Path -LiteralPath $f) {
            try { Start-Process -FilePath $f -ErrorAction Stop } catch { Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$f`"" }   # no .md association
        } else { Start-Process "https://github.com/$($cfg.updateRepo)/blob/main/CHANGELOG.md" }
    } catch { return $false }
    return $true
}

# Start a fresh picker (same way the desktop shortcut does) so the new code takes over.
function Restart-App {
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\conhost.exe') -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Restarted"
}

# ---------------------------------------------------------------- wt command building
# --- wt quoting rules (fragile!) ---
# * The whole wt command line is ONE string, passed verbatim by Start-Process;
#   wt does its own parsing. Never pass an array of args.
# * ';' is a wt command separator even inside quotes. Real separators between
#   new-tab clauses are ' ; '. A ';' INSIDE a tab's command must be '\;'.
# * Paths: escaped double quotes for wt/-d, single quotes inside -Command.
function ConvertTo-PsLiteral([string]$s) { "'" + ($s -replace "'", "''") + "'" }

function New-TabClause([string]$Title, [string]$Dir, [string]$Command, [string]$Color) {
    $inner = "Set-Location -LiteralPath $(ConvertTo-PsLiteral $Dir)"
    if ($Command) { $inner += "\; $Command" }
    $col = ''
    if ($Color) { $col = " --tabColor `"$Color`"" }
    "new-tab --title `"$Title`"$col --suppressApplicationTitle -d `"$Dir`" powershell.exe -NoExit -Command `"$inner`""
}

# ---------------------------------------------------------------- picker
# Persistent picker: launches go through $OnLaunch, tab switching through $OnSwitch, and the
# list of open projects comes from $GetRunning (all scriptblocks defined in the main script,
# because WinForms handlers are closures that can't see script-scope state or functions).
function Show-FormsPicker($Rows, [string]$InitialFilter, [string[]]$Preselect,
                          [scriptblock]$OnLaunch, [scriptblock]$OnSwitch, [scriptblock]$GetRunning, [int]$RefreshSeconds = 0, [scriptblock]$OnSaveLayout, [scriptblock]$OnArrange, [scriptblock]$OnGitOp, [hashtable]$Update, [scriptblock]$OnIde, [scriptblock]$OnCascade, [hashtable]$Actions, [scriptblock]$OnFactsStart, [scriptblock]$OnFactsDone, [string[]]$LastSession) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    # Local copies of the brand names: the handlers below are closures and can't see script variables.
    $AppName = $AppName; $AppShortName = $AppShortName
    $ctx = @{
        Rebuilding = $false
        Sel     = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)   # paths of the selected rows (always rows that are shown)
        Running = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        Clock   = [System.Diagnostics.Stopwatch]::StartNew()
        Remote  = @{}
        Busy    = $false
        ConfigDir = $ConfigDir
        ConfigFile = Join-Path $ConfigDir 'config.json'
        ConfigExample = Join-Path $PSScriptRoot 'config.example.json'
        PresetFile = Join-Path $ConfigDir 'presets.json'
        PresetExample = Join-Path $PSScriptRoot 'presets.example.json'
        Themed  = [bool]('WoTheme' -as [type])   # light/dark support loaded (Initialize-Theme); colors then come from [WoTheme]
    }
    foreach ($r in $Rows) { if ($r.RemoteUrl) { $ctx.Remote[$r.Path] = $r.RemoteUrl } }
    foreach ($p in $Preselect)    { [void]$ctx.Sel.Add($p) }   # e.g. a project just made with New project; nothing else starts selected
    $ctx.LastSession = @($LastSession | Where-Object { $_ })
    $ctx.Archived = @(); $ctx.ArchivedMap = @{}   # zips this app made whose folder is gone: shown beside the projects, never part of $Rows
    $ctx.SelectAfter = @(); $ctx.AfterNote = ''; $ctx.RefreshAgain = $false   # an in-place reload (New/Rename project, Projects folders, Hidden folders) asks for these when its refresh finishes
    $ctx.CleanupDays = $(if ($Actions -and $null -ne $Actions.CleanupDays) { [int]$Actions.CleanupDays } else { 90 })   # idle days after which a project shows under 'Cleanup candidates'

    $form = New-ThemedForm
    $iconFile = Join-Path $PSScriptRoot 'assets\app.ico'
    $form.Text = "$AppName v$($Update.Current)"; if (Test-Path -LiteralPath $iconFile) { try { $form.Icon = New-Object System.Drawing.Icon($iconFile) } catch { } }; $form.ClientSize = New-Object System.Drawing.Size(1150, 628)
    $form.StartPosition = 'CenterScreen'; $form.KeyPreview = $true

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = 'Filter:'; $lbl.Location = New-Object System.Drawing.Point(12, 16); $lbl.AutoSize = $true
    $btnNew = New-Object System.Windows.Forms.Button
    $btnNew.Text = '+ New project'; $btnNew.Location = New-Object System.Drawing.Point(440, 10); $btnNew.Size = New-Object System.Drawing.Size(90, 26)
    $filterBox = New-Object System.Windows.Forms.TextBox
    $filterBox.Location = New-Object System.Drawing.Point(60, 12); $filterBox.Width = 212; $filterBox.Text = $InitialFilter
    $btnClearFilter = New-Object System.Windows.Forms.Button
    $btnClearFilter.Text = [string][char]0x00D7; $btnClearFilter.Location = New-Object System.Drawing.Point(275, 11); $btnClearFilter.Size = New-Object System.Drawing.Size(26, 25)
    $btnClearFilter.TabStop = $false   # always enabled so the x stays readable; with an empty filter it does nothing
    $stateBox = New-Object System.Windows.Forms.ComboBox
    $stateBox.DropDownStyle = 'DropDownList'; $stateBox.Location = New-Object System.Drawing.Point(308, 12); $stateBox.Width = 124
    # The state dropdown: each entry has a key, and the list logic switches on the key (never on a position), so entries can be added or moved freely.
    $ctx.FilterKeys = New-Object System.Collections.ArrayList
    foreach ($fe in @(@('all', 'All projects'), @('dirty', 'Dirty (uncommitted)'), @('clean', 'Clean'), @('open', 'Open in terminal'), @('notopen', 'Not open'), @('notgit', 'Not a git repo'), @('cleanup', 'Cleanup candidates'), @('archived', 'Archived (zip)'), @('notarchived', 'Not archived'))) { [void]$stateBox.Items.Add($fe[1]); [void]$ctx.FilterKeys.Add($fe[0]) }
    $stateBox.SelectedIndex = [Math]::Max(0, $ctx.FilterKeys.IndexOf('notarchived'))   # archived zips are listed on request (Archived or All), so the first view is your real projects
    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = 'Click or Ctrl/Shift-click projects, then Launch or right-click.'
    $hint.Location = New-Object System.Drawing.Point(546, 16); $hint.AutoSize = $true

    $lv = New-Object System.Windows.Forms.ListView
    $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.GridLines = $true; $lv.HideSelection = $false
    $lv.Location = New-Object System.Drawing.Point(12, 44); $lv.Size = New-Object System.Drawing.Size(1126, 500)
    $lv.Anchor = 'Top,Bottom,Left,Right'
    # Path comes before the git-only columns (Branch, State, Remote) because not every project is a repo.
    # The Remote link column index is stored in $ctx.RemoteCol (set with $colHelp below); keep it, $colHelp and the
    # SubItems.Add order in the list fill in sync if you reorder.
    foreach ($col in @(@('Project', 200), @('Open', 45), @('Last active', 85), @('When', 115), @('Path', 230), @('Branch', 110), @('State', 55), @('Remote', 160))) {
        [void]$lv.Columns.Add($col[0], $col[1])
    }
    # Optional Cost column (index 8, after Remote so every other column index is unchanged).
    $ctx.CostOn = [bool]($Actions -and $Actions.CostOn)
    if ($ctx.CostOn) { [void]$lv.Columns.Add('Cost', 80); $lv.Columns[8].TextAlign = 'Right' }
    # Optional Status column (last, after Cost if that is on): what Claude in an open project is doing. StatusCol is -1 when off.
    $ctx.StatusOn = [bool]($Actions -and $Actions.StatusOn); $ctx.StatusNotify = [bool]($Actions -and $Actions.StatusNotify)
    $ctx.Status = @{}; $ctx.StatusCol = -1; $ctx.StatusSig = $null; $ctx.RunningAt = Get-Date
    # Shown values: the live states, plus how the last session of a project that is no longer open ended (see $stOf in $fill):
    # exited (Claude was exited normally), closed (window closed between turns), cutoff (a turn was cut short).
    $ctx.StatusText = { param($st) switch ($st) { 'waiting' { 'needs you' } 'working' { 'working' } 'done' { 'done' } 'exited' { 'exited' } 'closed' { 'closed' } 'cutoff' { 'ended mid-turn' } default { '' } } }
    # A project's status as shown. While it is open (or just launched: it reported since the last open-tab check), its live state.
    # Once it is no longer open, how its last session ended: SessionEnd ran ('ended') -> exited, or cutoff if a turn was cut short;
    # no SessionEnd (window closed, process killed) -> cutoff if Claude was working or waiting, closed if it was between turns.
    $ctx.StOf = {
        param([string]$path, [string]$name)
        $v = $ctx.Status[$path.TrimEnd('\').ToLowerInvariant()]; if (-not $v) { return '' }
        $st = [string]$v.State
        if ($st -eq 'ended') { if ($v.Clean) { return 'exited' } else { return 'cutoff' } }
        if ($ctx.Running.Contains($name) -or $v.Time -gt $ctx.RunningAt) { if ($st -eq 'started') { return '' } else { return $st } }
        switch ($st) { 'working' { 'cutoff' } 'waiting' { 'cutoff' } 'done' { 'closed' } 'started' { 'closed' } default { '' } }
    }.GetNewClosure()
    if ($ctx.StatusOn) { $ctx.StatusCol = $lv.Columns.Count; [void]$lv.Columns.Add('Status', 100); foreach ($fe in @(@('waiting', 'Needs you (Claude)'), @('cutoff', 'Ended mid-turn (Claude)'))) { [void]$stateBox.Items.Add($fe[1]); [void]$ctx.FilterKeys.Add($fe[0]) } }

    # ListView column headers have no built-in tooltips, so hit-test the mouse against the header strip.
    $colHelp = @(
        "Project: folder name under the root.`nGreen row = already open in a terminal.",
        "Open: $([char]0x25CF) means a cc:<project> or sh:<project> tab is open in some Windows Terminal window.`nSelect the row and click Switch to bring it forward.",
        "Last active: how long ago the project's latest git commit was`n(or its newest file change if it isn't a git repo).",
        "When: exact date and time of that last activity.",
        "Path: full folder path of the project.",
        "Branch: the current git branch (blank if not a git repo).",
        "State: 'dirty' = uncommitted changes (modified, staged or untracked files); 'clean' = nothing to commit;`nblank = not a git repo. Does not show unpushed commits.",
        "Remote: the project's git remote (origin preferred) on any host - owner/repo for GitHub, host/path otherwise. Click it to open the repository in your browser.`nBlank if the project has no remote."
    )
    $ctx.RemoteCol = 7
    if ($ctx.CostOn) { $colHelp += "Cost: estimated API-equivalent cost of this project's Claude Code sessions so far (from Claude Code's local session files).`nHover a value for the breakdown. '~' = some models are not in the price table yet." }
    if ($ctx.StatusOn) { $colHelp += "Status: what Claude is doing in an open project: 'working', 'needs you' (waiting for a permission, an answer or a plan approval) or 'done' (finished its turn).`nFor a project that is no longer open, how its last session ended: 'exited' (Claude was exited normally), 'closed' (its window was closed between turns) or 'ended mid-turn' (Claude was still working or waiting, so check its last turn).`nReported by Claude Code hooks in sessions launched from here since Status was turned on. Hover a value for details." }
    $tip = New-ThemedToolTip
    $ctx.TipCol = -1
    $lv.Add_MouseMove({
        param($s, $e)
        $headerH = 24
        if ($lv.TopItem) { $headerH = $lv.TopItem.Bounds.Top }
        $col = -1
        if ($e.Y -lt $headerH) {
            $x = 0
            for ($i = 0; $i -lt $lv.Columns.Count; $i++) {
                $x += $lv.Columns[$i].Width
                if ($e.X -lt $x) { $col = $i; break }
            }
        }
        if ($col -ne $ctx.TipCol) {
            $ctx.TipCol = $col
            if ($col -ge 0) { $tip.Show($colHelp[$col], $lv, $e.X + 12, $headerH + 6, 12000) } else { $tip.Hide($lv) }
        }
        # Hand cursor over a clickable Remote link cell.
        $hit = $lv.HitTest($e.X, $e.Y)
        $overLink = $false
        if ($hit.Item -and $hit.SubItem -and $hit.Item.SubItems.IndexOf($hit.SubItem) -eq $ctx.RemoteCol -and $ctx.Remote.ContainsKey([string]$hit.Item.Tag)) { $overLink = $true }
        if ($overLink) { $lv.Cursor = [System.Windows.Forms.Cursors]::Hand } else { $lv.Cursor = [System.Windows.Forms.Cursors]::Default }
        # Cell tooltips: Cost breakdown (column 8) and the main/master branch hint (column 5).
        $col = -1; if ($hit.Item -and $hit.SubItem) { $col = $hit.Item.SubItems.IndexOf($hit.SubItem) }
        $tipText = ''; $cp = ''
        if ($hit.Item -and $ctx.StatusOn -and $col -eq $ctx.StatusCol) {
            $cp = [string]$hit.Item.Tag + '|' + $col
            $s0 = $ctx.Status[([string]$hit.Item.Tag).TrimEnd('\').ToLowerInvariant()]
            if ($s0 -and $hit.SubItem.Text) {
                $shownSt = & $ctx.StOf ([string]$hit.Item.Tag) ([string]$hit.Item.Text)
                if ($shownSt -in 'exited', 'closed', 'cutoff') {
                    $tipText = 'Last session: ' + $hit.SubItem.Text + ', ' + $s0.Time.ToString('ddd MMM d HH:mm')
                    if ($shownSt -eq 'cutoff' -and $s0.State -eq 'ended') { $tipText += "`n" + $s0.Detail }
                    elseif ($shownSt -eq 'cutoff') { $tipText += "`nClaude was $(if ($s0.State -eq 'waiting') { 'waiting for you' } else { 'working' }) when its window closed, so the session never exited." }
                    elseif ($shownSt -eq 'closed') { $tipText += "`nThe window was closed after Claude finished its turn; nothing was in progress." }
                    if ($s0.Reason) { $tipText += "`nClaude Code's reason: " + $s0.Reason }
                    if ($shownSt -eq 'cutoff') { $tipText += "`nCheck its last turn (edits may be half done) before you continue it." }
                } else { $tipText = $hit.SubItem.Text + ' since ' + $s0.Time.ToString('HH:mm'); if ($s0.Detail) { $tipText += "`n" + $s0.Detail } }
            }
        }
        elseif ($hit.Item -and (($ctx.CostOn -and $col -eq 8) -or $col -eq 5)) {
            $cp = [string]$hit.Item.Tag + '|' + $col
            $r0 = $Rows | Where-Object { $_.Path -eq [string]$hit.Item.Tag } | Select-Object -First 1
            if ($r0) { if ($col -eq 8) { $tipText = [string]$r0.CostTip } else { $tipText = [string]$r0.BranchHint } }
        }
        if ($tipText) {
            if ($ctx.TipCell -ne $cp) { $ctx.TipCell = $cp; $tip.Show($tipText, $lv, ($e.X + 14), ($e.Y + 22), 20000) }
        } elseif ($ctx.TipCell) { $ctx.TipCell = $null; $tip.Hide($lv) }
    }.GetNewClosure())
    # Clicking a Remote cell opens that repository.
    $lv.Add_MouseClick({
        param($s, $e)
        $hit = $lv.HitTest($e.X, $e.Y)
        if ($hit.Item -and $hit.SubItem -and $hit.Item.SubItems.IndexOf($hit.SubItem) -eq $ctx.RemoteCol) {
            $url = $ctx.Remote[[string]$hit.Item.Tag]
            if ($url) { try { Start-Process $url } catch { $status.Text = "Could not open $url" } }
        }
    }.GetNewClosure())
    $lv.Add_MouseLeave({ $ctx.TipCol = -1; $tip.Hide($lv) }.GetNewClosure())

    $status = New-Object System.Windows.Forms.Label
    # One fixed line, cut with "..." when the text is longer (the width is set below, once the help links beside it exist). It used to grow with the text:
    # a long or multi-line message (a git error, "Launch failed: ...") ran down over the buttons and swallowed their clicks. The full text is the
    # tooltip and what a click on the line shows (see the TextChanged handler further down).
    $status.Text = ''; $status.AutoSize = $false; $status.AutoEllipsis = $true; $status.UseMnemonic = $false
    $status.Location = New-Object System.Drawing.Point(12, 552); $status.Height = 22; $status.Anchor = 'Bottom,Left,Right'

    # Help area: links back to the GitHub repo and its issue pages.
    $repoUrl = "https://github.com/$AppRepo"
    $help = New-Object System.Windows.Forms.LinkLabel
    # Named for the app so it doesn't read as help for the selected project.
    $helpPrefix = "$AppName help:  "
    $help.Text = $helpPrefix + 'Repository  |  Open issues  |  Report a bug or request a feature  |  About'
    $help.AutoSize = $true; $help.Anchor = 'Bottom,Right'
    $help.Location = New-Object System.Drawing.Point([Math]::Max(300, $form.ClientSize.Width - 12 - $help.PreferredWidth), 552)
    $status.Width = [Math]::Max(120, $help.Left - 12 - 12)   # ends before the help links, which share the row
    foreach ($l in @(@('Repository', $repoUrl), @('Open issues', "$repoUrl/issues"), @('Report a bug or request a feature', "$repoUrl/issues/new/choose"), @('About', 'about'))) {
        [void]$help.Links.Add($help.Text.IndexOf($l[0], $helpPrefix.Length), $l[0].Length, $l[1])
    }
    $help.Add_LinkClicked({
        param($s, $e)
        if ([string]$e.Link.LinkData -eq 'about') { if ($Actions -and $Actions.About) { & $Actions.About $form }; return }
        try { Start-Process ([string]$e.Link.LinkData) } catch { $status.Text = "Could not open $($e.Link.LinkData)" }
    }.GetNewClosure())

    # Update notice: replaces the hint line when a newer release exists. Hooks are scriptblocks from the main script.
    $updLink = New-Object System.Windows.Forms.LinkLabel
    $updLink.AutoSize = $true; $updLink.Location = New-Object System.Drawing.Point(414, 16); $updLink.Visible = $false
    $ctx.UpdInfo = $null; $ctx.UpdTask = $null; $ctx.UpdForced = $false
    $showUpdate = {
        param($info)
        $ctx.UpdInfo = $info
        if ($info) {
            $updLink.Links.Clear()
            $updLink.Text = "Update available: v$($info.Version)  |  What's new  |  Update now  |  Skip this version"
            foreach ($l in @(@("What's new", 'notes'), @('Update now', 'update'), @('Skip this version', 'skip'))) { [void]$updLink.Links.Add($updLink.Text.IndexOf($l[0]), $l[0].Length, $l[1]) }
            $updLink.Visible = $true; $hint.Visible = $false
        } else { $updLink.Visible = $false; $hint.Visible = $true }
    }.GetNewClosure()
    $updTimer = New-Object System.Windows.Forms.Timer
    $updTimer.Interval = 700
    $updTimer.Add_Tick({
        if ($ctx.UpdTask -and $ctx.UpdTask.IsCompleted) {
            $updTimer.Stop()
            $info = & $Update.Done $ctx.UpdTask $ctx.UpdForced
            $ctx.UpdTask = $null
            $failed = [bool]($info -and $info.PSObject.Properties['Failed'])
            if ($failed) { $info = & $Update.Cached }
            & $showUpdate $info
            if ($ctx.UpdForced) {
                if ($failed) { $status.Text = 'Could not check for updates (offline or rate-limited). Try again later.' }
                elseif ($info) { $status.Text = "Update available: v$($info.Version)." } else { $status.Text = "You're up to date (v$($Update.Current))." }
            }
            $ctx.UpdForced = $false
        }
    }.GetNewClosure())
    $ctx.InstTask = $null
    $instTimer = New-Object System.Windows.Forms.Timer
    $instTimer.Interval = 500
    $instTimer.Add_Tick({
        if ($ctx.InstTask -and $ctx.InstTask.Handle.IsCompleted) {
            $instTimer.Stop()
            $t = $ctx.InstTask; $ctx.InstTask = $null
            try { $res = @($t.PS.EndInvoke($t.Handle) | Where-Object { $_ -and $_.PSObject.Properties['Ok'] } | Select-Object -Last 1)[0] } catch { $res = $null }
            try { $t.PS.Dispose() } catch { }
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
            if ($res -and $res.Ok) {
                $ans = [System.Windows.Forms.MessageBox]::Show($form, "$($res.Message)`n`nOpen the changelog to see what's new? The picker will restart either way.", 'Update', 'YesNo', 'Information')
                if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) { [void](& $Update.Changelog) }
                & $Update.Restart; $form.Close()
            } else {
                $status.Text = 'Update failed.'
                $m = if ($res) { [string]$res.Message } else { 'The update did not finish.' }
                [void][System.Windows.Forms.MessageBox]::Show($form, $m, 'Update failed', 'OK', 'Warning')
            }
        }
    }.GetNewClosure())
    $updLink.Add_LinkClicked({
        param($s, $e)
        $info = $ctx.UpdInfo; if (-not $info) { return }
        switch ([string]$e.Link.LinkData) {
            'notes'  { try { Start-Process $info.Url } catch { $status.Text = "Could not open $($info.Url)" } }
            'skip'   { & $Update.Skip $info.Tag; & $showUpdate $null; $status.Text = "Skipping v$($info.Version). 'Check for updates now' in Settings brings it back." }
            'update' {
                $q = "Update $AppName to v$($info.Version)?`n`nYour settings are kept. The picker will restart. Open terminal windows are not affected."
                if ([System.Windows.Forms.MessageBox]::Show($form, $q, 'Update', 'YesNo', 'Question') -ne 'Yes') { return }
                if ($ctx.InstTask) { return }
                $form.Cursor = [System.Windows.Forms.Cursors]::AppStarting; $status.Text = 'Updating...'
                $ctx.InstTask = & $Update.Install $info
                $instTimer.Start()
            }
        }
    }.GetNewClosure())

    function New-Btn($text, $x, $isDefault) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $text; $b.Size = New-Object System.Drawing.Size(90, 28)
        $b.Location = New-Object System.Drawing.Point($x, 580); $b.Anchor = 'Bottom,Right'
        $b
    }
    $btnSettings = New-Btn 'Settings' 368
    $btnIde     = New-Btn 'IDE' 464
    $btnGit     = New-Btn 'Git' 560
    $btnArrange = New-Btn 'Arrange' 656
    $btnRefresh = New-Btn 'Refresh' 752
    $btnSwitch  = New-Btn 'Switch' 848
    $btnGo      = New-Btn 'Launch' 944
    $btnClose   = New-Btn 'Close' 1040
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $form.AcceptButton = $btnGo; $form.CancelButton = $btnClose
    $form.Controls.AddRange(@($lbl, $filterBox, $btnClearFilter, $stateBox, $btnNew, $hint, $updLink, $lv, $status, $help, $btnSettings, $btnIde, $btnGit, $btnArrange, $btnRefresh, $btnSwitch, $btnGo, $btnClose))
    $filterBox.AccessibleName = 'Filter projects'; $stateBox.AccessibleName = 'Show projects'; $lv.AccessibleName = 'Project list'; Set-AccessibleNames $form

    $ctrlTip = New-ThemedToolTip
    $ctrlTip.InitialDelay = 400; $ctrlTip.AutoPopDelay = 12000
    $ctrlTip.SetToolTip($btnNew, 'Create a new project folder in your projects folder: optionally run git init, add a README and open it in your IDE. The list reloads with it selected.')
    $ctrlTip.SetToolTip($filterBox, 'Type to narrow the list by project name, path or branch. Selected projects the filter hides are unselected, so nothing hidden is ever launched. Esc clears it.')
    $ctrlTip.SetToolTip($btnClearFilter, 'Clear the filter (Esc in the filter box).')
    $ctrlTip.SetToolTip($stateBox, 'Show only projects in a given state: dirty (uncommitted changes), clean, open in a terminal, not open, or not a git repo. Combines with the text filter. Click a column header to sort.')
    $ctrlTip.SetToolTip($btnSettings, 'Edit config.json (global defaults) or presets.json (per-project overrides) in your default editor (changes apply the next time the picker starts), or save the positions of your open project windows so Launch restores them. Theme switches between light and dark.')
    $ctrlTip.SetToolTip($btnIde, 'Open the selected projects in your IDE, one new window per project. Visual Studio Code by default; set "ide" (and "ideArgs") in config.json to use another.')
    $ctrlTip.SetToolTip($btnGit, 'Git actions for the selected project: open its repository in your browser, initialize a local git repository, or create a new GitHub repository (in an organization you pick) and add it as origin. Also on the right-click menu of a row.')
    $ctrlTip.SetToolTip($btnArrange, 'Arrange the windows of all open projects now. Choose cascade, grid, side by side or stacked, or reset windows to the default size. Windows with a saved spot (Settings > Save window layout) go there; hold Shift while choosing to ignore saved spots.')
    $ctrlTip.SetToolTip($btnRefresh, 'Re-check which projects have tabs open in Windows Terminal and re-read each project''s git branch, clean/dirty state, remote and last-activity time.')
    $ctrlTip.SetToolTip($btnSwitch, 'Bring the selected project''s open tab and its terminal window to the foreground (the first one if several are selected). Works for projects marked open.')
    $ctrlTip.SetToolTip($btnGo, 'Open the selected projects, each in its own new Windows Terminal window with a Claude Code tab and a shell tab. Projects already open are brought to the front instead; hold Shift while clicking to open a new copy anyway.')
    $ctrlTip.SetToolTip($btnClose, 'Close the picker without launching anything.')
    $ctrlTip.SetToolTip($help, 'Open this project on GitHub, its open issues, or the new-issue page.')
    $ctrlTip.SetToolTip($updLink, "What's new: read the release notes.  Update now: install the new version in place (settings are kept) and restart the picker.  Skip this version: hide this notice until a newer release appears.")

    # The status line stays one short line whatever is assigned to it: line breaks become spaces and very long text is cut. The text as
    # assigned is kept in $ctx.StatusFull for the tooltip and for a click on the line (a window with the whole message and a Copy button).
    $ctx.StatusFull = ''; $ctx.StatusFixing = $false
    $status.Add_TextChanged({
        if ($ctx.StatusFixing) { return }
        $full = [string]$status.Text
        $ctx.StatusFull = $full
        $flat = ($full -replace '\s*[\r\n]+\s*', '  ').Trim()
        if ($flat.Length -gt 400) { $flat = $flat.Substring(0, 400) + [string][char]0x2026 }
        if ($flat -ne $full) { $ctx.StatusFixing = $true; try { $status.Text = $flat } finally { $ctx.StatusFixing = $false } }
        $long = ($full.Length -gt 90 -or $full -match '[\r\n]')
        $tt = $full; if ($tt.Length -gt 1200) { $tt = $tt.Substring(0, 1200) + [string][char]0x2026 }
        $ctrlTip.SetToolTip($status, $(if ($long) { $tt + "`n(Click to see all of it.)" } else { '' }))
        $status.Cursor = $(if ($long) { [System.Windows.Forms.Cursors]::Hand } else { [System.Windows.Forms.Cursors]::Default })
    }.GetNewClosure())
    $status.Add_Click({
        $full = [string]$ctx.StatusFull
        if ($full.Length -gt 90 -or $full -match '[\r\n]') { if ($Actions -and $Actions.ShowText) { & $Actions.ShowText $form 'Last message' $full } }
    }.GetNewClosure())

    $green = [System.Drawing.Color]::FromArgb(222, 245, 226)   # light-only fallback when theme support did not load

    # The selection is the highlighted rows ($ctx.Sel, kept in step with the list). It only ever holds rows that are shown: when the
    # filter or the state dropdown hides a selected row, the row is unselected, so no action can reach a project you can't see.
    # It survives sorting and background refreshes. Every button and the right-click menu act on this set.
    $setSelection = {
        param($paths)
        $want = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($p in @($paths)) { if ($p) { [void]$want.Add([string]$p) } }
        $ctx.Sel.Clear()
        $ctx.Syncing = $true
        try { foreach ($i in $lv.Items) { $on = $want.Contains([string]$i.Tag); $i.Selected = $on; if ($on) { [void]$ctx.Sel.Add([string]$i.Tag) } } } finally { $ctx.Syncing = $false }
    }.GetNewClosure()
    $showSel = {
        $status.Text = '{0} selected.' -f $ctx.Sel.Count
    }.GetNewClosure()

    # Rebuild the list (newest activity first); keeps the selection.
    $fill = {
        $ctx.Rebuilding = $true
        # Cell colors for the current theme (the light values are the original ones).
        if ($ctx.Themed) { $cField = [WoTheme]::Field; $cText = [WoTheme]::FieldFore; $cOpen = [WoTheme]::OpenRow; $cWarn = [WoTheme]::Warn; $cLink = [WoTheme]::Link }
        else { $cField = [System.Drawing.SystemColors]::Window; $cText = [System.Drawing.SystemColors]::WindowText; $cOpen = $green; $cWarn = [System.Drawing.Color]::FromArgb(196, 98, 0); $cLink = [System.Drawing.Color]::FromArgb(0, 102, 204) }
        $shown = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $lv.BeginUpdate(); $lv.Items.Clear()
        $f = $filterBox.Text.Trim()
        $sf = $(if ($stateBox.SelectedIndex -ge 0) { [string]$ctx.FilterKeys[$stateBox.SelectedIndex] } else { 'all' })
        $list = @($Rows)
        if ($sf -eq 'archived') { $list = @($ctx.Archived) } elseif ($sf -eq 'all' -and $ctx.Archived.Count) { $list = @($list) + @($ctx.Archived) }
        $stOf = { param($r) & $ctx.StOf ([string]$r.Path) ([string]$r.Name) }
        if ($ctx.StatusOn -and $ctx.SortCol -eq $ctx.StatusCol) {
            $list = @($list | Sort-Object -Property { switch (& $stOf $_) { 'waiting' { 6 } 'cutoff' { 5 } 'done' { 4 } 'working' { 3 } 'closed' { 2 } 'exited' { 1 } default { 0 } } } -Descending:([bool]$ctx.SortDesc))
        }
        elseif ($ctx.SortCol -ge 0) {
            $key = switch ($ctx.SortCol) {
                0 { { $_.Name } }
                1 { { [bool]$ctx.Running.Contains($_.Name) } }
                2 { { $_.LastActiveDt } }
                3 { { $_.LastActiveDt } }
                4 { { $_.Path } }
                5 { { [string]$_.Branch } }
                6 { { if ($_.Dirty -eq $true) { 0 } elseif ($_.Dirty -eq $false) { 1 } else { 2 } } }
                7 { { [string]$_.RemoteUrl } }
                default { { if ($null -eq $_.CostUsd) { -1 } else { [double]$_.CostUsd } } }
            }
            $list = @($list | Sort-Object -Property $key -Descending:([bool]$ctx.SortDesc))
        }
        foreach ($r in $list) {
            if ($f -and $r.Name.IndexOf($f, [StringComparison]::OrdinalIgnoreCase) -lt 0 -and $r.Path.IndexOf($f, [StringComparison]::OrdinalIgnoreCase) -lt 0 -and ([string]$r.Branch).IndexOf($f, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $isOpen = $ctx.Running.Contains($r.Name)
            $stNow = ''; if ($ctx.StatusOn) { $stNow = & $stOf $r }
            $keep = switch ($sf) { 'dirty' { $r.Dirty -eq $true } 'clean' { $r.Dirty -eq $false } 'open' { $isOpen } 'notopen' { -not $isOpen } 'notgit' { -not $r.IsGit } 'cleanup' { & $Actions.IsCandidate $r $ctx.CleanupDays @($ctx.Running) } 'waiting' { $stNow -eq 'waiting' } 'cutoff' { $stNow -eq 'cutoff' } default { $true } }
            if (-not $keep) { continue }
            $it = New-Object System.Windows.Forms.ListViewItem($r.Name)
            $open = ''
            if ($isOpen) { $open = [string][char]0x25CF }
            $st = ''
            if ($r.Dirty -eq $true) { $st = 'dirty' } elseif ($r.Dirty -eq $false) { $st = 'clean' }
            if ($r.Archived) { $st = 'archived' }
            [void]$it.SubItems.Add($open); [void]$it.SubItems.Add($r.Relative); [void]$it.SubItems.Add($r.LastActive)
            $gh = ''
            if ($r.RemoteUrl) { $gh = ($r.RemoteUrl -replace '^https://', '') -replace '^github\.com/', '' }
            [void]$it.SubItems.Add($r.Path); [void]$it.SubItems.Add([string]$r.Branch); [void]$it.SubItems.Add($st); [void]$it.SubItems.Add($gh)
            if ($ctx.CostOn) { [void]$it.SubItems.Add([string]$r.CostText) }
            if ($ctx.StatusOn) { [void]$it.SubItems.Add((& $ctx.StatusText $stNow)) }
            $it.Tag = $r.Path
            # Per-cell styling so the Remote cell can look like a link; the green "open" tint is applied to every cell.
            $it.UseItemStyleForSubItems = $false
            $bg = $cField
            if ($isOpen) { $bg = $cOpen }
            foreach ($sub in $it.SubItems) { $sub.BackColor = $bg; $sub.ForeColor = $cText }
            if ($r.BranchHint) { $it.SubItems[5].ForeColor = $cWarn }
            if ($stNow -eq 'waiting') { $it.SubItems[$ctx.StatusCol].ForeColor = $cWarn; $it.SubItems[$ctx.StatusCol].Font = New-Object System.Drawing.Font($lv.Font, [System.Drawing.FontStyle]::Bold) }
            elseif ($stNow -eq 'cutoff') { $it.SubItems[$ctx.StatusCol].ForeColor = $cWarn }
            if ($gh) {
                $it.SubItems[$ctx.RemoteCol].ForeColor = $cLink
                $it.SubItems[$ctx.RemoteCol].Font =New-Object System.Drawing.Font($lv.Font, [System.Drawing.FontStyle]::Underline)
            }
            [void]$lv.Items.Add($it); [void]$shown.Add([string]$r.Path)
            if ($ctx.Sel.Contains([string]$r.Path)) { $it.Selected = $true }
        }
        $lv.EndUpdate()
        # Rows the filter now hides leave the selection.
        foreach ($p in @($ctx.Sel)) { if (-not $shown.Contains([string]$p)) { [void]$ctx.Sel.Remove($p) } }
        $ctx.Rebuilding = $false
    }.GetNewClosure()

    # Ask Windows Terminal (via UI Automation) which projects have tabs open.
    $refresh = {
        $status.Text = 'Looking for open terminal tabs...'; $form.Update()
        $ctx.Running.Clear()
        foreach ($n in @(& $GetRunning)) { if ($n) { [void]$ctx.Running.Add([string]$n) } }
        $ctx.Clock.Restart(); $ctx.RunningAt = Get-Date
        & $fill
        $status.Text = '{0} open project(s) found.' -f $ctx.Running.Count
    }.GetNewClosure()

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 4000
    $timer.Add_Tick({ $timer.Stop(); & $refresh }.GetNewClosure())

    # Background refresh: re-check open tabs every $RefreshSeconds seconds (0 = off). The list is only rebuilt
    # when the set of open projects actually changed, so the selection and scroll position aren't disturbed.
    $bgTimer = New-Object System.Windows.Forms.Timer
    if ($RefreshSeconds -gt 0) {
        $bgTimer.Interval = [Math]::Max(5, $RefreshSeconds) * 1000
        $bgTimer.Add_Tick({
            if ($ctx.Busy -or -not $form.Visible) { return }
            $ctx.Busy = $true
            try {
                $now = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
                foreach ($n in @(& $GetRunning)) { if ($n) { [void]$now.Add([string]$n) } }
                if (-not $now.SetEquals($ctx.Running)) {
                    $top = $null; if ($lv.TopItem) { $top = [string]$lv.TopItem.Tag }
                    $ctx.Running.Clear(); foreach ($n in $now) { [void]$ctx.Running.Add($n) }
                    & $fill
                    if ($top) { foreach ($i in $lv.Items) { if ([string]$i.Tag -eq $top) { $lv.TopItem = $i; break } } }
                    $status.Text = 'Open projects updated: {0} open.' -f $ctx.Running.Count
                }
                $ctx.Clock.Restart(); $ctx.RunningAt = Get-Date
            } catch { Write-AppLog "background tab refresh failed: $_" } finally { $ctx.Busy = $false }
        }.GetNewClosure())
        $bgTimer.Start()
    }

    # Claude status (opt-in): read the hooks' small status files every 2 seconds and redraw only when something changed.
    # A change to "needs you" or "done" in an open project raises a Windows notification (unless that project's terminal is in front);
    # clicking it switches to the project's Claude tab.
    $stTimer = New-Object System.Windows.Forms.Timer; $stTimer.Interval = 2000
    $notify = $null
    if ($ctx.StatusOn) {
        $notify = New-Object System.Windows.Forms.NotifyIcon
        if ($form.Icon) { $notify.Icon = $form.Icon } else { $notify.Icon = [System.Drawing.SystemIcons]::Application }
        $notify.Text = $AppShortName; $notify.Visible = $true
        $notify.Add_BalloonTipClicked({ if ($ctx.NotifyName) { [void](& $OnSwitch $ctx.NotifyName 'claude') } }.GetNewClosure())
        $notify.Add_MouseClick({ if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }; $form.Activate() }.GetNewClosure())
        $ctx.NotifyIcon = $notify
        $stTimer.Add_Tick({
            if ($ctx.StatusBusy -or $ctx.Rebuilding) { return }
            $ctx.StatusBusy = $true
            try {
                $now = & $Actions.GetStatus
                if (-not $now) { $now = @{} }
                $sig = (@($now.Keys | Sort-Object | ForEach-Object { $_ + '=' + $now[$_].State + '@' + $now[$_].Time.Ticks }) -join '|')
                if ($sig -ne $ctx.StatusSig) {
                    $old = $ctx.Status; $first = ($null -eq $ctx.StatusSig)
                    $ctx.Status = $now; $ctx.StatusSig = $sig
                    $top = $null; if ($lv.TopItem) { $top = [string]$lv.TopItem.Tag }
                    & $fill
                    if ($top) { foreach ($i in $lv.Items) { if ([string]$i.Tag -eq $top) { $lv.TopItem = $i; break } } }
                    if (-not $first -and $ctx.StatusNotify) {
                        foreach ($k in $now.Keys) {
                            $n1 = $now[$k]; $o1 = $old[$k]
                            if ($n1.State -ne 'waiting' -and $n1.State -ne 'done') { continue }
                            if ($o1 -and $o1.State -eq $n1.State) { continue }
                            $row = $Rows | Where-Object { ([string]$_.Path).TrimEnd('\').ToLowerInvariant() -eq $k } | Select-Object -First 1
                            if (-not $row) { continue }
                            if (-not ($ctx.Running.Contains($row.Name) -or $n1.Time -gt $ctx.RunningAt)) { continue }
                            $fg = ''; try { $fg = [string](& $Actions.ForegroundTitle) } catch { }
                            if ($fg -ieq "cc:$($row.Name)" -or $fg -ieq "sh:$($row.Name)") { continue }   # you are already looking at it
                            $ctx.NotifyName = $row.Name
                            if ($n1.State -eq 'waiting') { $title = "$($row.Name) needs you"; $body = $n1.Detail; if (-not $body) { $body = 'Claude is waiting for you.' } }
                            else { $title = "$($row.Name) is done"; $body = 'Claude finished its turn.' }
                            $notify.ShowBalloonTip(8000, $title, ($body + ' Click to switch to it.'), [System.Windows.Forms.ToolTipIcon]::Info)
                        }
                    }
                }
            } catch { Write-AppLog "status poll failed: $_" } finally { $ctx.StatusBusy = $false }
        }.GetNewClosure())
        $stTimer.Start()
    }

    $lv.Add_ItemSelectionChanged({
        param($s, $e)
        if ($ctx.Rebuilding -or $ctx.Syncing) { return }
        if ($e.IsSelected) { [void]$ctx.Sel.Add([string]$e.Item.Tag) } else { [void]$ctx.Sel.Remove([string]$e.Item.Tag) }
        & $showSel
    }.GetNewClosure())
    # Right-click acts on the selection: on an unselected row it first selects just that row; on empty space it clears the selection.
    $lv.Add_MouseDown({
        param($s, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Right) { return }
        $hit = $lv.HitTest($e.X, $e.Y)
        if ($hit.Item) { if (-not $ctx.Sel.Contains([string]$hit.Item.Tag)) { & $setSelection @([string]$hit.Item.Tag); & $showSel } }
        else { & $setSelection @(); & $showSel }
    }.GetNewClosure())
    # Ctrl+A selects every project shown (and only those).
    $lv.Add_KeyDown({
        param($s, $e)
        if ($e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::A) {
            & $setSelection @($lv.Items | ForEach-Object { [string]$_.Tag }); & $showSel; $e.SuppressKeyPress = $true
        }
    }.GetNewClosure())
    $filterBox.Add_TextChanged({ & $fill }.GetNewClosure())
    $btnClearFilter.Add_Click({ $filterBox.Clear(); [void]$filterBox.Focus() }.GetNewClosure())
    # Esc in a non-empty filter box clears it; in an empty one it still closes the picker (the form's Cancel button).
    $filterBox.Add_PreviewKeyDown({ param($s, $e) if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape -and $filterBox.TextLength -gt 0) { $e.IsInputKey = $true } }.GetNewClosure())
    $filterBox.Add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape -and $filterBox.TextLength -gt 0) { $filterBox.Clear(); $e.Handled = $true; $e.SuppressKeyPress = $true }
    }.GetNewClosure())
    # "N of M project(s) shown", counting real projects and archived zips separately (archived rows are not projects).
    $ctx.ShownText = {
        $sa = 0; foreach ($i in $lv.Items) { if ($ctx.ArchivedMap.ContainsKey([string]$i.Tag)) { $sa++ } }
        $s = '{0} of {1} project(s) shown' -f ($lv.Items.Count - $sa), @($Rows).Count
        if ($ctx.Archived.Count) { $s += ', {0} of {1} archived project(s)' -f $sa, $ctx.Archived.Count }
        $s + '.'
    }.GetNewClosure()
    $stateBox.Add_SelectedIndexChanged({ & $fill; $status.Text = & $ctx.ShownText }.GetNewClosure())
    # Click a column header to sort by it; click again to reverse. Dates, Open and State start with the most useful end first.
    $ctx.SortCol = -1; $ctx.SortDesc = $false
    $colNames = @($lv.Columns | ForEach-Object { $_.Text })
    $lv.Add_ColumnClick({
        param($s, $e)
        $c = [int]$e.Column
        if ($ctx.SortCol -eq $c) { $ctx.SortDesc = -not $ctx.SortDesc } else { $ctx.SortCol = $c; $ctx.SortDesc = ($c -in 1, 2, 3) -or ($ctx.CostOn -and $c -eq 8) -or ($ctx.StatusOn -and $c -eq $ctx.StatusCol) }
        for ($i = 0; $i -lt $lv.Columns.Count; $i++) {
            $mark = ''; if ($i -eq $c) { $mark = $(if ($ctx.SortDesc) { ' ' + [char]0x25BC } else { ' ' + [char]0x25B2 }) }
            $lv.Columns[$i].Text = $colNames[$i] + $mark
        }
        & $fill
    }.GetNewClosure())
    # Refresh: re-check open tabs right away, then re-read git state (branch, dirty, remote) and last-active time in the
    # background so the window stays responsive. A timer polls the background job and applies the result.
    $arcTimer = New-Object System.Windows.Forms.Timer; $arcTimer.Interval = 300
    $arcTimer.Add_Tick({
        $t = $ctx.ArcTask
        if (-not $t) { $arcTimer.Stop(); return }
        if (-not $t.Handle.IsCompleted) { return }
        $arcTimer.Stop(); $ctx.ArcTask = $null
        try { $ctx.Archived = @(& $Actions.ArchivesDone $t) } catch { $ctx.Archived = @() }
        $ctx.ArchivedMap = @{}; foreach ($a in $ctx.Archived) { $ctx.ArchivedMap[[string]$a.Path] = $a }
        if ($ctx.Archived.Count) { & $fill; $status.Text = "$($status.Text) $($ctx.Archived.Count) archived project(s) " + $(if ([string]$ctx.FilterKeys[$stateBox.SelectedIndex] -eq 'notarchived') { 'are hidden: pick All or Archived (zip) in the list above to see, restore or remove them.' } else { 'listed (right-click one to Restore or Remove).' }) }
    }.GetNewClosure())
    $factsTimer = New-Object System.Windows.Forms.Timer
    $factsTimer.Interval = 300
    $factsTimer.Add_Tick({
        $t = $ctx.FactsTask
        if (-not $t) { $factsTimer.Stop(); return }
        if (-not $t.Handle.IsCompleted) { return }
        $factsTimer.Stop(); $ctx.FactsTask = $null; $btnRefresh.Enabled = $true
        $err = ''
        $res = $null
        try { $res = & $OnFactsDone $t } catch { $err = $_.Exception.Message }
        if ($err) { $ctx.RefreshAgain = $false; $ctx.SelectAfter = @(); $status.Text = "Could not refresh: $err"; & $fill; return }   # rows may already have changed: redraw
        if ($res -and $null -ne $res.Archived) { $ctx.Archived = @($res.Archived); $ctx.ArchivedMap = @{}; foreach ($a in $ctx.Archived) { $ctx.ArchivedMap[[string]$a.Path] = $a } }
        # Keep newest-activity-first order (sorted in place so every closure still sees the same list).
        $sorted = @($Rows | Sort-Object LastActiveDt -Descending)
        if ($Rows -is [System.Collections.IList] -and -not $Rows.IsFixedSize) { $Rows.Clear(); $Rows.AddRange($sorted) } else { for ($i = 0; $i -lt $sorted.Count; $i++) { $Rows[$i] = $sorted[$i] } }
        foreach ($r in $Rows) { if ($r.RemoteUrl) { $ctx.Remote[$r.Path] = $r.RemoteUrl } else { [void]$ctx.Remote.Remove($r.Path) } }
        # Forget selected paths and remote links of projects that no longer exist (deleted while the picker was open).
        $live = @{}; foreach ($r in $Rows) { $live[[string]$r.Path] = $true }; foreach ($a in $ctx.Archived) { $live[[string]$a.Path] = $true }
        foreach ($p in @($ctx.Sel)) { if (-not $live.ContainsKey([string]$p)) { [void]$ctx.Sel.Remove($p) } }
        foreach ($k in @($ctx.Remote.Keys)) { if (-not $live.ContainsKey([string]$k)) { [void]$ctx.Remote.Remove($k) } }
        & $fill
        $extra = ''; if ($res -and ($res.Added -or $res.Removed)) { $extra = " ($($res.Added) new, $($res.Removed) gone)" } elseif ($res -and $res.Skipped) { $extra = ' (folders not rescanned: the list was narrowed by a command-line switch)' }
        $costNote = ''; if ($ctx.CostOn) { $sum = 0.0; $n = 0; foreach ($r in $Rows) { if ($null -ne $r.CostUsd) { $sum += [double]$r.CostUsd; $n++ } }; $costNote = ' Cost so far: $' + $sum.ToString('N2') + " across $n project(s)." }
        $status.Text = ('{0} open project(s); {1} project(s) refreshed{2}.' -f $ctx.Running.Count, @($Rows).Count, $extra) + $costNote
        if ($ctx.SelectAfter.Count) { & $setSelection @($ctx.SelectAfter | Where-Object { $live.ContainsKey([string]$_) }); if (-not $ctx.RefreshAgain) { $ctx.SelectAfter = @() } }   # a queued refresh will see folders this one missed   # e.g. the project New project just made
        if ($ctx.AfterNote -and -not $ctx.RefreshAgain) { $status.Text = $ctx.AfterNote + ' ' + $status.Text; $ctx.AfterNote = '' }
        if ($ctx.RefreshAgain) { $ctx.RefreshAgain = $false; & $ctx.DoRefresh }
    }.GetNewClosure())
    $doRefresh = {
        & $refresh
        if ($ctx.FactsTask) { $ctx.RefreshAgain = $true; return }   # one is running: run another as soon as it ends (the list may have changed since it looked)
        $task = $null
        $skipFacts = [bool]$ctx.SkipFacts; $ctx.SkipFacts = $false
        try { if ($OnFactsStart) { $task = & $OnFactsStart $skipFacts } } catch { $status.Text = "Could not refresh: $($_.Exception.Message)"; return }
        if ($task) {
            $ctx.FactsTask = $task; $btnRefresh.Enabled = $false
            $status.Text = 'Refreshing projects...'; $factsTimer.Start()
        } else {
            $status.Text = '{0} open project(s) found. Git info is off (gitInfo in config.json), so only open tabs were refreshed.' -f $ctx.Running.Count
        }
    }.GetNewClosure()
    $ctx.DoRefresh = $doRefresh
    $btnRefresh.Add_Click({ & $doRefresh }.GetNewClosure())
    # Arrange: pick a style from a menu. Shift while choosing = ignore saved spots.
    $arrMenu = New-Object System.Windows.Forms.ContextMenuStrip
    foreach ($opt in @(@('Cascade (overlapping, title bars visible)', 'cascade'), @('Tile in a grid', 'grid'), @('Side by side (columns)', 'columns'), @('Stacked (rows)', 'rows'), @('-', ''), @('Reset window size (keep positions)', 'resize'), @('Restore saved layout only', 'none'))) {
        if ($opt[0] -eq '-') { [void]$arrMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)); continue }
        $mi = $arrMenu.Items.Add($opt[0]); $style = $opt[1]
        if ($style -eq 'cascade') { $ctx.CascadeItem = $mi }
        $mi.ToolTipText = @{
            cascade = 'Overlap the open project windows, each offset so every title bar stays visible.'
            grid    = 'Tile the open project windows in a grid that fills the screen.'
            columns = 'Put the open project windows side by side.'
            rows    = 'Stack the open project windows top to bottom.'
            resize  = 'Give every open project window the default size (windowWidth x windowHeight); positions stay.'
            none    = 'Only move windows that have a saved spot (Settings > Save window layout).'
        }[$style]
        $mi.Add_Click({
            try {
                $shift = [bool]([System.Windows.Forms.Control]::ModifierKeys -band [System.Windows.Forms.Keys]::Shift)
                $n = & $OnArrange $style $shift
                if ($n -gt 0) { $status.Text = "Arranged $n window(s)." } else { $status.Text = 'Nothing to arrange (no open project windows, or only one and no saved spot).' }
            } catch { $status.Text = "Could not arrange windows: $_" }
        }.GetNewClosure())
    }
    $btnArrange.Add_Click({ $arrMenu.Show($btnArrange, (New-Object System.Drawing.Point(0, $btnArrange.Height))) }.GetNewClosure())
    # Git: GitOps actions for the highlighted project (the Git button, and the Git submenu of the right-click menu). Items are enabled
    # only where they apply; anything that changes the project asks first (see Invoke-PickerGitOp).
    $gitMenu = New-Object System.Windows.Forms.ContextMenuStrip
    $ctx.GitTargets = @(Get-GitTargets)
    $ctx.GitRow = {
        $path = ''
        if ($lv.SelectedItems.Count -gt 0) { $path = [string]$lv.SelectedItems[0].Tag } elseif ($ctx.Sel.Count -gt 0) { $path = [string]@($ctx.Sel)[0] }
        if (-not $path) { return $null }
        $Rows | Where-Object { $_.Path -eq $path } | Select-Object -First 1
    }.GetNewClosure()
    $runGit = {
        param($op, $owner)
        $row = & $ctx.GitRow
        if (-not $row) { $status.Text = 'Select a project first.'; return }
        $msg = ''
        try { $msg = [string](& $OnGitOp $op $row $form $owner) } catch { $msg = "Git action failed: $_" }
        $status.Text = $msg
        # The status line alone is easy to miss (and the window refreshes it when it is re-activated after a dialog), so show the outcome.
        if ($msg -and $msg -ne 'Cancelled.') {
            $good = ($msg -match '^(Created|Initialized|Added|Renamed|Pushed|Dry run)')
            $ic = $(if ($good) { 'Information' } else { 'Warning' })
            $tail = ''; if (-not $good) { $tail = "`n`nThis is in the log; Settings > Copy diagnostics puts it on the clipboard for an issue report." }
            [void][System.Windows.Forms.MessageBox]::Show($form, ($msg + $tail), 'Git', 'OK', $ic)
        }
        $ctx.Clock.Restart()
        if ($row.RemoteUrl) { $ctx.Remote[$row.Path] = $row.RemoteUrl }
        & $fill
    }.GetNewClosure()
    $ctx.RunGit = $runGit
    # Menu items created while a menu opens cannot rely on closure capture (nested closures see none of this function's
    # variables), so each item carries { Fn = scriptblock; A = args } in its Tag and shares this one handler.
    $menuClick = { param($sender, $e) $tg = $sender.Tag; if ($tg -and $tg.Fn) { $a = @($tg.A); & $tg.Fn @a } }   # @a splats; @($tg.A) would pass ONE array argument
    $actGitOpen = {
        $r = & $ctx.GitRow
        if ($r -and $r.RemoteUrl) { try { Start-Process ([string]$r.RemoteUrl) } catch { $status.Text = "Could not open $($r.RemoteUrl)" } }
    }.GetNewClosure()
    # Builds the Git items into any menu (the Git button's menu and the right-click Git submenu) each time it opens,
    # so enabled states always match the highlighted project.
    $fillGit = {
        param($items)
        $items.Clear()
        $row = & $ctx.GitRow
        $isGit = $row -and (Test-Path -LiteralPath (Join-Path $row.Path '.git'))
        $mOpen = $items.Add('Open repository in browser')
        $mInit = $items.Add('Initialize local repository (git init)...')
        $mRemote = New-Object System.Windows.Forms.ToolStripMenuItem 'Create remote repository'
        [void]$items.Add($mRemote)
        $mUrl = $items.Add('Add existing remote URL...')
        $mPush = $items.Add('Push current branch to origin...')
        $mRen = $items.Add('Rename branch to main...')
        if (-not $row) {
            foreach ($mi in @($mOpen, $mInit, $mRemote, $mUrl, $mPush, $mRen)) { $mi.Enabled = $false; $mi.ToolTipText = 'Select a project first.' }
            return
        }
        $mOpen.Enabled = [bool]$row.RemoteUrl
        $mOpen.ToolTipText = $(if ($row.RemoteUrl) { [string]$row.RemoteUrl } else { 'This project has no remote yet.' })
        $mOpen.Tag = @{ Fn = $actGitOpen; A = @() }; $mOpen.Add_Click($menuClick)
        $mInit.Enabled = -not $isGit
        $mInit.ToolTipText = $(if ($isGit) { 'Already a git repository.' } else { "Run git init in $($row.Path)." })
        $mInit.Tag = @{ Fn = $runGit; A = @('init', '') }; $mInit.Add_Click($menuClick)
        $mRemote.Enabled = -not $row.RemoteUrl
        $mRemote.ToolTipText = $(if ($row.RemoteUrl) { 'This project already has a remote.' } else { 'Create a repository on GitHub (gh), GitLab (glab) or Azure DevOps (az) and add it as origin. Runs git init first if needed.' })
        $mUrl.Enabled = -not $row.RemoteUrl
        $mUrl.ToolTipText = $(if ($row.RemoteUrl) { 'This project already has a remote.' } else { 'Attach a repository you already created on any host, by URL.' })
        $mUrl.Tag = @{ Fn = $runGit; A = @('addurl', '') }; $mUrl.Add_Click($menuClick)
        $mPush.Enabled = ($isGit -and [bool]$row.RemoteUrl)
        $mPush.ToolTipText = $(if (-not $isGit) { 'Not a git repository.' } elseif (-not $row.RemoteUrl) { 'This project has no remote yet.' } else { 'Push the current branch to origin (asks first and shows the command; a plain push: never forced, no tags, no other branches).' })
        $mPush.Tag = @{ Fn = $runGit; A = @('push', '') }; $mPush.Add_Click($menuClick)
        $mRen.Enabled = ($isGit -and [string]$row.Branch -ne 'main' -and [string]$row.Branch -ne '')
        $mRen.ToolTipText = $(if (-not $isGit) { 'Not a git repository.' } elseif ([string]$row.Branch -eq 'main') { "Already on 'main'." } else { "Rename '$($row.Branch)' to 'main' (asks first and shows the commands; local only, and it refuses if origin already has branches: rename those on the host instead)." })
        $mRen.Tag = @{ Fn = $runGit; A = @('rename-main', '') }; $mRen.Add_Click($menuClick)
        # Submenu per provider; configured targets (gitOpsTargets) are listed first, then "Other...".
        foreach ($pv in 'github','gitlab','azure') {
            $label = @{ github = 'GitHub'; gitlab = 'GitLab'; azure = 'Azure DevOps' }[$pv]
            $sub = New-Object System.Windows.Forms.ToolStripMenuItem $label
            $sub.ToolTipText = "Create a new repository on $label and add it as origin."
            foreach ($t in @($ctx.GitTargets | Where-Object { $_.Provider -eq $pv })) {
                $it = $sub.DropDownItems.Add([string]$t.Owner)
                $it.ToolTipText = "Create the repository under $($t.Owner) on $label (you confirm the name and visibility next)."
                $it.Tag = @{ Fn = $runGit; A = @('remote', "$pv|$($t.Owner)") }; $it.Add_Click($menuClick)
            }
            if ($pv -eq 'github') {
                $me = $sub.DropDownItems.Add('My own account'); $me.ToolTipText = 'Create the repository under your own GitHub account.'; $me.Tag = @{ Fn = $runGit; A = @('remote', 'github|@me') }; $me.Add_Click($menuClick)
            }
            if ($sub.DropDownItems.Count) { [void]$sub.DropDownItems.Add('-') }
            $other = $sub.DropDownItems.Add('Other...'); $other.ToolTipText = "Type the owner yourself in the create dialog ($label)."; $other.Tag = @{ Fn = $runGit; A = @('remote', "$pv|") }; $other.Add_Click($menuClick)
            [void]$mRemote.DropDownItems.Add($sub)
        }
    }.GetNewClosure()
    $gitMenu.Add_Opening({ & $fillGit $gitMenu.Items }.GetNewClosure())
    $btnGit.Add_Click({ $gitMenu.Show($btnGit, (New-Object System.Drawing.Point(0, $btnGit.Height))) }.GetNewClosure())

    # Right-click menu on a project row: Launch / Switch / IDE / Git submenus. Launch, Switch and IDE act on the
    # highlighted project(s); Git acts on the first highlighted one.
    $rowMenu = New-Object System.Windows.Forms.ContextMenuStrip
    $ctx.ClaudeVariants = @($cfg.claudeVariants | Where-Object { $_ -and $_.name -and $_.args })
    $ctx.IdeCmd = [string]$cfg.ide; if (-not $ctx.IdeCmd) { $ctx.IdeCmd = 'code' }
    $ctx.IdeName = Get-IdeDisplayName $ctx.IdeCmd
    $selRows = {
        @($Rows | Where-Object { $ctx.Sel.Contains([string]$_.Path) })
    }.GetNewClosure()
    $doLaunch = {
        param($mode, $fresh, $force, $session, $extra)
        $paths = @(& $selRows | ForEach-Object { $_.Path })
        if (-not $paths.Count) { return }
        try { & $OnLaunch $paths ([bool]$fresh) ([bool]$force) ([string]$mode) ([string]$session) ([string]$extra) } catch { $status.Text = "Launch failed: $_"; return }
        $status.Text = 'Launched {0} project(s). Rechecking open tabs shortly...' -f $paths.Count
        $timer.Stop(); $timer.Start()
    }.GetNewClosure()
    $doSwitch = {
        param($tab)
        $r = @(& $selRows)[0]; if (-not $r) { return }
        if (& $OnSwitch $r.Name ([string]$tab)) {
            $status.Text = "Switched to $($r.Name)."
        } else { $status.Text = "No open $tab tab found for $($r.Name)." }
    }.GetNewClosure()
    $reloadAfter = {
        param($res)
        if ($res.Ok) {
            if ($Actions.CanRescan) {
                # In place: the same refresh as the Refresh button (it adds new folders and drops gone ones), then select the new/renamed project.
                & $Actions.Reloaded
                if ($res.Path) { $ctx.SelectAfter = @([string]$res.Path) }
                $ctx.LastSession = @(& $Actions.GetLast | Where-Object { $_ })
                $ctx.AfterNote = [string]$res.Message; $status.Text = [string]$res.Message
                & $ctx.DoRefresh
            } else {
                # The list was narrowed by a command-line switch, so Refresh does not rescan folders: start a normal picker instead.
                [void][System.Windows.Forms.MessageBox]::Show($form, "$($res.Message)`n`nThe picker will restart to reload the list.", 'Done', 'OK', 'Information')
                & $Update.Restart; $form.Close()
            }
        } elseif ($res.Message -and $res.Message -ne 'Cancelled.') {
            $status.Text = [string]$res.Message
            [void][System.Windows.Forms.MessageBox]::Show($form, [string]$res.Message, 'Could not complete that', 'OK', 'Warning')
        } else { $status.Text = 'Cancelled.' }
    }.GetNewClosure()
    $reloadInPlace = {
        param([string]$Msg)
        if ($Actions -and $Actions.CanRescan) { & $Actions.Reloaded; $ctx.LastSession = @(& $Actions.GetLast | Where-Object { $_ }); $ctx.AfterNote = $Msg; $status.Text = $Msg; & $ctx.DoRefresh }
        else { & $Update.Restart; $form.Close() }   # the list was narrowed by a command-line switch, which a rescan would widen
    }.GetNewClosure()
    $actNewProject = { & $reloadAfter (& $Actions.NewProject $form) }.GetNewClosure()
    $form.Add_FormClosing({ param($s, $e) if ($ctx.Restoring) { $e.Cancel = $true; $status.Text = 'Still restoring an archive; it can be closed when it finishes.' } }.GetNewClosure())
    # Remove archive(s): the selected archived zips go to the Recycle Bin, after a confirmation that says when a zip is the only copy.
    $actRemoveArchives = {
        param([string[]]$Zips)
        $items = @($Zips | ForEach-Object { $ctx.ArchivedMap[[string]$_] } | Where-Object { $_ })
        if (-not $items.Count) { return }
        $nl = [Environment]::NewLine
        $zipsAll = @($items | ForEach-Object { @($_.Zips) } | Where-Object { $_ })
        $lines = @($zipsAll | Select-Object -First 10 | ForEach-Object { '  ' + [IO.Path]::GetFileName([string]$_.Zip) + $(if (-not $_.Remote) { '   (no remote: the only copy)' }) })
        $more = $(if ($zipsAll.Count -gt 10) { "$nl  ... and $($zipsAll.Count - 10) more" } else { '' })
        $only = @($items | Where-Object { -not $_.Archive.Remote }).Count
        $q = "Remove $($zipsAll.Count) zip file(s) of $($items.Count) archived project(s)?$nl$nl" + ($lines -join $nl) + $more + "$nl${nl}The zip file(s) are moved to the Recycle Bin, so they can be put back from there. The project folders are already gone from disk, so a zip is the way back to that project" + $(if ($only) { "; $only of these have no remote, so the zip is the ONLY copy" } else { '' }) + '.'
        if ([System.Windows.Forms.MessageBox]::Show($form, $q, 'Remove archive', 'YesNo', 'Warning', 'Button2') -ne [System.Windows.Forms.DialogResult]::Yes) { $status.Text = 'Cancelled. Nothing was removed.'; return }
        $gone = @(); $failed = @()
        foreach ($e in $items) {
            $ok = $true
            foreach ($z in @($e.Zips)) { $r = & $Actions.RemoveArchive ([string]$z.Zip); if (-not $r.Ok) { $ok = $false; $failed += ([IO.Path]::GetFileName([string]$z.Zip) + ': ' + $r.Message) } }
            if ($ok) { $gone += [string]$e.Path }
        }
        $ctx.Archived = @($ctx.Archived | Where-Object { $gone -notcontains [string]$_.Path })
        foreach ($p in $gone) { [void]$ctx.ArchivedMap.Remove($p); [void]$ctx.Sel.Remove($p) }
        & $fill
        $status.Text = "Removed $($gone.Count) archived project(s) (zips moved to the Recycle Bin)." + $(if ($failed.Count) { " $($failed.Count) could not be removed: " + ($failed -join '; ') } else { '' })
    }.GetNewClosure()
    # Restore an archived project from its zip (listed under "Archived (zip)"): extract next to where it was, check the file count, never delete the zip.
    $restoreTimer = New-Object System.Windows.Forms.Timer; $restoreTimer.Interval = 250
    $restoreTimer.Add_Tick({
        $job = $ctx.RestoreJob; if (-not $job) { $restoreTimer.Stop(); return }
        $a = $ctx.RestoreInfo.A; $dest = $ctx.RestoreInfo.Dest
        if (-not $job.Done) { $status.Text = "Restoring $($a.Top): $($job.Files) of $($job.TotalFiles) file(s)..."; return }
        $restoreTimer.Stop(); $ctx.RestoreJob = $null; $ctx.Restoring = $false; $ctx.Busy = $false
        & $Actions.Log $(if ($job.Error) { "Restore of $($a.Zip) failed: $($job.Error)" } else { "Restore: $($job.Files) file(s) restored to $dest; the zip was kept." })
        if ($job.Error) { $status.Text = "Could not restore: $($job.Error)"; [void][System.Windows.Forms.MessageBox]::Show($form, [string]$job.Error, 'Could not restore', 'OK', 'Warning'); return }
        $ctx.SelectAfter = @($dest); $ctx.AfterNote = "Restored $($a.Top) ($($job.Files) files) to $dest; the zip was kept."; $status.Text = $ctx.AfterNote
        & $ctx.DoRefresh
    }.GetNewClosure())
    $actRestore = {
        param([string]$ZipPath)
        if ($ctx.Restoring) { $status.Text = 'A restore is already running; wait for it to finish.'; return }
        $e = $ctx.ArchivedMap[$ZipPath]; if (-not $e) { $status.Text = 'That archive is no longer listed.'; return }
        $a = $e.Archive
        $dest = Join-Path (Split-Path -Parent ([string]$a.Zip)) ([string]$a.Top)   # next to the zip, which is where Archive puts it by default
        if ($a.Original -and (Test-Path -LiteralPath (Split-Path -Parent ([string]$a.Original)) -PathType Container)) { $dest = [string]$a.Original }
        if (Test-Path -LiteralPath $dest) { [void][System.Windows.Forms.MessageBox]::Show($form, "Something already exists at:`n$dest`n`nNothing was restored. Move or rename it first.", 'Restore archive', 'OK', 'Warning'); return }
        $q = "Restore $($a.Top) from its zip?`n`n$(if (@($e.Zips).Count -gt 1) { "The newest of $(@($e.Zips).Count) zips is used.`n`n" })Zip:  $($a.Zip)`nInto: $dest`n" + $(if ($a.Files -ge 0) { "Files: $($a.Files)`n" } else { '' }) + "`nThe zip is kept. When it finishes, the number of files restored is compared with the count in the archive's note."
        if ([System.Windows.Forms.MessageBox]::Show($form, $q, 'Restore archive', 'YesNo', 'Question') -ne [System.Windows.Forms.DialogResult]::Yes) { $status.Text = 'Cancelled.'; return }
        & $Actions.Log "Restore: unzipping $($a.Zip) into $dest ($($a.Files) file(s) expected)."
        $job = & $Actions.RestoreStart $a.Zip $dest $a.Top $a.Files
        $ctx.Restoring = $true; $ctx.Busy = $true; $ctx.RestoreJob = $job; $ctx.RestoreInfo = @{ A = $a; Dest = $dest }
        $status.Text = "Restoring $($a.Top)..."; $restoreTimer.Start()
    }.GetNewClosure()
    # Reopen last session: the projects you launched last time (state.json "last"), launched only when you ask for it.
    $ctx.LastRows = {
        $want = @($ctx.LastSession)
        @($Rows | Where-Object { $want -contains [string]$_.Path })
    }.GetNewClosure()
    $actReopen = {
        $paths = @(& $ctx.LastRows | ForEach-Object { $_.Path })
        if (-not $paths.Count) { $status.Text = 'No last session to reopen.'; return }
        try { & $OnLaunch $paths $false $false } catch { $status.Text = "Launch failed: $_"; return }
        $status.Text = 'Reopened {0} project(s) from your last session. Rechecking open tabs shortly...' -f $paths.Count
        $timer.Stop(); $timer.Start()
    }.GetNewClosure()
    $addReopen = {
        param($items)
        $last = @(& $ctx.LastRows); if (-not $last.Count) { return }
        if ($items.Count) { [void]$items.Add('-') }
        $mi = $items.Add("Reopen last session ($($last.Count))")
        $names = @($last | ForEach-Object { $_.Name }); $more = ''
        if ($names.Count -gt 12) { $more = " and $($names.Count - 12) more"; $names = $names[0..11] }
        $mi.ToolTipText = "Launch the projects you launched last time: $($names -join ', ')$more. Projects already open are brought to the front."
        $mi.Tag = @{ Fn = $actReopen; A = @() }; $mi.Add_Click($menuClick)
    }.GetNewClosure()
    $actRename = {
        $r = @(& $selRows)[0]; if (-not $r) { return }
        & $reloadAfter (& $Actions.RenameProject $r $form)
    }.GetNewClosure()
    $actLaunchOpts = {
        $r = @(& $selRows)[0]; if (-not $r) { return }
        $res = & $Actions.LaunchOptions $r $form
        $status.Text = [string]$res.Message
    }.GetNewClosure()
    $actIde = {
        $paths = @(& $selRows | ForEach-Object { $_.Path })
        try { $status.Text = [string](& $OnIde $paths) } catch { $status.Text = "Could not open the IDE: $_" }
    }.GetNewClosure()
    # Delete local copy / Free up space: the dialogs and every safety check live in Show-CleanupDialog and Get-CleanupAssessment. Rows it deleted leave the list.
    $afterCleanup = {
        param($res)
        if (-not $res) { return }
        if ($null -ne $res.Days) { $ctx.CleanupDays = [int]$res.Days }   # the Free up space window remembers its days (0 = any age); so does the Cleanup candidates filter
        $gone = @($Rows | Where-Object { @($res.Deleted) -contains [string]$_.Path })
        foreach ($r in $gone) { [void]$ctx.Sel.Remove([string]$r.Path); [void]$ctx.Remote.Remove([string]$r.Path); $Rows.Remove($r) }
        if ($gone.Count) { & $fill; $status.Text = "Deleted $($gone.Count) local folder(s) and freed $(& $Actions.Bytes $res.Freed). Each one is on its remote; the log has the command and how to restore it." }
    }.GetNewClosure()
    $actDelete = {
        $sel = @(& $selRows); if (-not $sel.Count) { return }
        & $afterCleanup (& $Actions.Cleanup $form $sel 'selected' @($ctx.Running))
    }.GetNewClosure()
    $actFree = { & $afterCleanup (& $Actions.Cleanup $form @($Rows) 'discover' @($ctx.Running)) }.GetNewClosure()
    $actAudit = { & $afterCleanup (& $Actions.Cleanup $form @($Rows) 'audit' @($ctx.Running)) }.GetNewClosure()
    $actRemote = { [void](& $Actions.RemoteAudit $form @($Rows)) }.GetNewClosure()
    $actHide = {
        $sel = @(& $selRows); if (-not $sel.Count) { return }
        $names = @($sel | ForEach-Object { Split-Path -Leaf ([string]$_.Path) } | Select-Object -Unique)
        [void](& $Actions.HideFolders $names)
        # The setting is by folder name, so same-named folders in other project folders go too.
        $gone = @($Rows | Where-Object { $names -contains (Split-Path -Leaf ([string]$_.Path)) })
        foreach ($r in $gone) { [void]$ctx.Sel.Remove([string]$r.Path); $Rows.Remove($r) }
        & $fill
        $status.Text = "Hid $($names -join ', ') from the list. Settings > Hidden folders... shows them again."
    }.GetNewClosure()
    $actExplorer = {
        foreach ($r in @(& $selRows)) { try { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$($r.Path)`"" } catch { $status.Text = "Could not open Explorer: $_" } }
    }.GetNewClosure()
    $actCopy = {
        try { [System.Windows.Forms.Clipboard]::SetText((@(& $selRows | ForEach-Object { $_.Path }) -join "`r`n")); $status.Text = 'Copied the path.' } catch { $status.Text = "Could not copy: $_" }
    }.GetNewClosure()
    $gitDropOpen = { param($sender, $e) & $fillGit $sender.DropDownItems }.GetNewClosure()
    $rowMenu.Add_Opening({
        param($s, $e)
        $s.Items.Clear()
        $sel = @(& $selRows)
        $arSel = @($ctx.Sel | Where-Object { $ctx.ArchivedMap.ContainsKey([string]$_) })
        if ($arSel.Count -ge 1) {   # archived projects (zips this app made): restore one, or remove the selected zips
            if ($arSel.Count -eq 1) {
                $ae = $ctx.ArchivedMap[[string]$arSel[0]]
                $rm = $s.Items.Add("Restore $($ae.Archive.Top) from its zip..."); $rm.ToolTipText = 'Unzip it back where it was (or next to the zip), check the file count against the archive note, and keep the zip.'
                $rm.Tag = @{ Fn = $actRestore; A = @([string]$arSel[0]) }; $rm.Add_Click($menuClick)
            } else { $hi = $s.Items.Add('Restore works on one archived project at a time'); $hi.Enabled = $false }
            $rx = $s.Items.Add($(if ($arSel.Count -eq 1) { 'Remove this archive...' } else { "Remove $($arSel.Count) archives..." }))
            $rx.ToolTipText = 'Move the selected archive zip file(s) to the Recycle Bin. Asks first, and says when a zip is the only copy of a project.'
            $rx.Tag = @{ Fn = $actRemoveArchives; A = @(, [string[]]@($arSel)) }; $rx.Add_Click($menuClick)
            if (-not $sel.Count) { return }
            [void]$s.Items.Add('-')
        }
        if (-not $sel.Count) {   # right-click on empty space: New project, and Reopen last session when there is one
            $np = $s.Items.Add('New project...'); $np.ToolTipText = 'Create a new project folder in your projects folder (optionally git init, README, open in IDE).'
            $np.Tag = @{ Fn = $actNewProject; A = @() }; $np.Add_Click($menuClick)
            & $addReopen $s.Items
            return
        }
        $title = $(if ($sel.Count -eq 1) { $sel[0].Name } else { "$($sel.Count) selected projects" })
        $hdr = $s.Items.Add($title); $hdr.Enabled = $false
        [void]$s.Items.Add('-')
        # Launch >
        $mL = New-Object System.Windows.Forms.ToolStripMenuItem 'Launch'; [void]$s.Items.Add($mL)
        $launchOpts = @(
            @('Claude + shell (default)', 'both', $false, $false, 'Open the project the usual way: a Claude tab and a shell tab in a new window. An already-open project is brought to the front instead.'),
            @('Claude only', 'claude', $false, $true, 'Open just a Claude Code tab in a new window (no shell tab, no extra tabs).'),
            @('Shell only', 'shell', $false, $true, 'Open just a shell tab in a new window (with the git status summary in a git repository).'),
            @('-'),
            @('New window even if already open', 'both', $false, $true, 'Open another copy of the project even if it already has tabs open.')
        )
        foreach ($o in $launchOpts) {
            if ($o[0] -eq '-') { [void]$mL.DropDownItems.Add('-'); continue }
            $it = $mL.DropDownItems.Add($o[0]); $it.ToolTipText = $o[4]
            $it.Tag = @{ Fn = $doLaunch; A = @($o[1], $o[2], $o[3], 'auto', '') }; $it.Add_Click($menuClick)
        }
        # Launch > Claude session >  (how the Claude tab starts); your own variants come from config.json "claudeVariants".
        $mC = New-Object System.Windows.Forms.ToolStripMenuItem 'Claude session'
        $mC.ToolTipText = 'Choose how Claude starts in a new Claude + shell window.'
        [void]$mL.DropDownItems.Insert(3, $mC)
        $sessOpts = @(
            @('Continue the last conversation  (--continue)', 'continue', '', 'Reopen the most recent conversation for this folder.'),
            @('Pick a conversation to resume  (--resume)', 'resume', '', 'Start Claude with its conversation picker so you can choose which earlier session to resume.'),
            @('Start a fresh conversation', 'fresh', '', 'Start plain "claude" with no earlier conversation.')
        )
        foreach ($v in $ctx.ClaudeVariants) { $sessOpts += ,@([string]$v.name, 'auto', [string]$v.args, "Claude + shell with extra arguments: claude $($v.args)  (from claudeVariants in config.json)") }
        $i = 0
        foreach ($o in $sessOpts) {
            if ($i -eq 3) { [void]$mC.DropDownItems.Add('-') }
            $i++
            $it = $mC.DropDownItems.Add($o[0]); $it.ToolTipText = $o[3]
            $it.Tag = @{ Fn = $doLaunch; A = @('both', $false, $true, $o[1], $o[2]) }; $it.Add_Click($menuClick)
        }
        # Switch >
        $mS = New-Object System.Windows.Forms.ToolStripMenuItem 'Switch'; [void]$s.Items.Add($mS)
        $isOpen = $ctx.Running.Contains($sel[0].Name)
        foreach ($o in @(@('Claude tab', 'claude', 'Select the project''s Claude tab (cc:) and bring its window to the front.'), @('Shell tab', 'shell', 'Select the project''s shell tab (sh:) and bring its window to the front.'), @('Whichever is open', 'any', 'Bring the project''s window to the front (Claude tab first).'))) {
            $it = $mS.DropDownItems.Add($o[0]); $it.ToolTipText = $o[2]
            $it.Enabled = $isOpen
            if (-not $isOpen) { $it.ToolTipText = 'This project has no open tab. Use Launch.' }
            $it.Tag = @{ Fn = $doSwitch; A = @($o[1]) }; $it.Add_Click($menuClick)
        }
        # IDE >
        $mI = New-Object System.Windows.Forms.ToolStripMenuItem 'IDE'; [void]$s.Items.Add($mI)
        $it = $mI.DropDownItems.Add("Open in $($ctx.IdeName)"); $it.ToolTipText = "Open the selected project(s) in $($ctx.IdeName), one new window each (config ide: $($ctx.IdeCmd))."
        $it.Tag = @{ Fn = $actIde; A = @() }; $it.Add_Click($menuClick)
        $it = $mI.DropDownItems.Add('Open folder in File Explorer'); $it.ToolTipText = 'Show the project folder in Windows File Explorer.'
        $it.Tag = @{ Fn = $actExplorer; A = @() }; $it.Add_Click($menuClick)
        $it = $mI.DropDownItems.Add('Copy path'); $it.ToolTipText = 'Copy the project folder path to the clipboard.'
        $it.Tag = @{ Fn = $actCopy; A = @() }; $it.Add_Click($menuClick)
        # Git >
        $mG = New-Object System.Windows.Forms.ToolStripMenuItem 'Git'; [void]$s.Items.Add($mG)
        [void]$mG.DropDownItems.Add('...')   # placeholder so the arrow shows; filled when the submenu opens
        $mG.Add_DropDownOpening($gitDropOpen)
        [void]$s.Items.Add('-')
        $lo = $s.Items.Add('Launch options...'); $lo.ToolTipText = 'Customize how this project launches: Claude arguments, shell tab and startup command, URLs to open, tab color. Saved to presets.json.'
        $lo.Enabled = ($sel.Count -eq 1); if ($sel.Count -ne 1) { $lo.ToolTipText = 'Select a single project to edit its launch options.' }
        $lo.Tag = @{ Fn = $actLaunchOpts; A = @() }; $lo.Add_Click($menuClick)
        $rn = $s.Items.Add('Rename project...'); $rn.ToolTipText = 'Rename the project folder and carry its Claude history, preset and window position along. Close its terminal tabs first.'
        $rn.Enabled = ($sel.Count -eq 1); if ($sel.Count -ne 1) { $rn.ToolTipText = 'Select a single project to rename it.' }
        $rn.Tag = @{ Fn = $actRename; A = @() }; $rn.Add_Click($menuClick)
        $dl = $s.Items.Add('Delete local copy...'); $dl.ToolTipText = 'Free disk space: checks that everything in this folder is on its remote, shows the exact delete command and the checks behind it, and deletes the folder from this computer only after you type a confirmation. The repository stays on its remote.'
        $dl.Tag = @{ Fn = $actDelete; A = @() }; $dl.Add_Click($menuClick)
        $hd = $s.Items.Add('Hide from list'); $hd.ToolTipText = 'Leave this folder out of the list (saved as "ignore" in config.json; nothing is deleted or changed in the folder). Settings > Hidden folders... brings it back.'
        $hd.Tag = @{ Fn = $actHide; A = @() }; $hd.Add_Click($menuClick)
        & $addReopen $s.Items   # also here, so it's reachable when the list has no empty space to right-click
    }.GetNewClosure())
    $lv.ContextMenuStrip = $rowMenu
    # Settings: open the JSON files in the default editor (created from the example files if missing).
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $miCfg = $menu.Items.Add('Edit config.json (global defaults)')
    $miPre = $menu.Items.Add('Edit presets.json (per-project overrides)')
    $miLay = $menu.Items.Add('Save window layout (remember where open projects are)')
    $miUpd = $menu.Items.Add('Check for updates now')
    $miRoot = $menu.Items.Add('Projects folders...')
    $miHidden = $menu.Items.Add('Hidden folders...')
    $miFree = $menu.Items.Add('Free up space...')
    $miAudit = $menu.Items.Add('Disk usage audit (size, file count, archive)...')
    $miRemote = $menu.Items.Add('Remote audit (open pull requests and issues)...')
    $miLog = $menu.Items.Add('Changelog (what changed in each version)')
    $miCost = $menu.Items.Add('Show project cost'); $miCost.CheckOnClick = $false
    $miStatus = $menu.Items.Add('Show Claude status (working / needs you / done)'); $miStatus.CheckOnClick = $false
    $miNotify = $menu.Items.Add('Notify when a project needs you'); $miNotify.CheckOnClick = $false
    $miTheme = New-Object System.Windows.Forms.ToolStripMenuItem 'Theme'; [void]$menu.Items.Add($miTheme)
    $miHealth = $menu.Items.Add('Claude Code data health...')
    $miDiag = $menu.Items.Add('Copy diagnostics (for an issue report)')
    $miLogOpen = $menu.Items.Add('Open the log')
    $miAbout = $menu.Items.Add("About $AppName...")
    $miAbout.ToolTipText = 'Version, links and the full concept art.'
    $miCfg.ToolTipText = 'Open config.json (global defaults) in your editor. Changes apply the next time the picker starts.'
    $miPre.ToolTipText = 'Open presets.json (per-project extra tabs, apps, Claude arguments, tab color) in your editor.'
    $miLay.ToolTipText = 'Remember where each open project window is; later launches put them back (per monitor setup).'
    $miUpd.ToolTipText = 'Look for a newer GitHub release now, even if you skipped it.'
    $miLog.ToolTipText = 'Open CHANGELOG.md: what changed in each version.'
    $miFree.ToolTipText = 'Find projects that are clean, on a remote and have not been used for a while, check each against its remote, and delete the local copies you choose (you can always clone them again).'
    $miFree.Add_Click({ & $actFree }.GetNewClosure())
    $miAudit.ToolTipText = 'List every project with its size and file count, say what could be done about each (delete the local copy, or zip it first), and archive the ones you choose. For a home folder with a size or file-count quota; set quotaGB / quotaFiles in config.json to see how much of it the projects use.'
    $miAudit.Add_Click({ & $actAudit }.GetNewClosure())
    $miRemote.ToolTipText = 'Ask GitHub (through the gh command, read-only) what is open on each project''s remote and which pull requests and issues need you: reviews requested of you, your own pull requests with problems, issues assigned to you. Runs only when you open it.'
    $miRemote.Add_Click({ & $actRemote }.GetNewClosure())
    $miHidden.ToolTipText = 'Folders you hid from the list (right-click > Hide from list). Choose which to show again.'
    $miHidden.Add_Click({
        $hidden = @(& $Actions.GetHidden)
        if (-not $hidden.Count) { $status.Text = 'No folders are hidden. Right-click a project > Hide from list to hide one.'; return }
        $keep = Show-HiddenFoldersDialog $form $hidden
        if ($null -eq $keep) { return }
        [void](& $Actions.SetHidden @($keep))
        & $reloadInPlace 'Those folders are listed again.'
    }.GetNewClosure())
    $miCfg.Add_Click({
        try {
            New-Item -ItemType Directory -Force -Path $ctx.ConfigDir | Out-Null
            if (-not (Test-Path -LiteralPath $ctx.ConfigFile) -and (Test-Path -LiteralPath $ctx.ConfigExample)) { Copy-Item -LiteralPath $ctx.ConfigExample -Destination $ctx.ConfigFile }
            Start-Process -FilePath $ctx.ConfigFile; $status.Text = 'Opened config.json. Restart the picker to apply changes.' } catch { $status.Text = "Could not open config.json: $_" }
    }.GetNewClosure())
    $miPre.Add_Click({
        try {
            New-Item -ItemType Directory -Force -Path $ctx.ConfigDir | Out-Null
            if (-not (Test-Path -LiteralPath $ctx.PresetFile) -and (Test-Path -LiteralPath $ctx.PresetExample)) { Copy-Item -LiteralPath $ctx.PresetExample -Destination $ctx.PresetFile }
            Start-Process -FilePath $ctx.PresetFile; $status.Text = 'Opened presets.json. Restart the picker to apply changes.'
        } catch { $status.Text = "Could not open presets.json: $_" }
    }.GetNewClosure())
    $btnNew.Add_Click({ & $actNewProject }.GetNewClosure())
    $miRoot.ToolTipText = 'Choose which folders hold your projects (each subfolder is a project; you can use several). Saved as "roots" in config.json.'
    $miRoot.Add_Click({
        $p = & $Actions.ChooseRoot
        if ($p) { & $reloadInPlace 'Project folders changed.' }
    }.GetNewClosure())
    $miCost.Checked = $ctx.CostOn
    $miCost.ToolTipText = "Add a Cost column: each project's estimated Claude Code cost, from Claude Code's local session files (read-only; the picker restarts)."
    $miCost.Add_Click({ if ($Actions -and $Actions.SetCost) { & $Actions.SetCost (-not $ctx.CostOn); & $Update.Restart; $form.Close() } }.GetNewClosure())
    # Settings > Show Claude status: on by default; turning it on asks first. It only affects Claude sessions launched from here from now on.
    $miStatus.Checked = $ctx.StatusOn
    $miStatus.ToolTipText = "Add a Status column: whether Claude in each open project is working, needs you (a permission, question or plan to approve) or is done. Sessions launched from here load Claude Code hooks from a file in this app's settings folder; your Claude Code settings are not changed (the picker restarts)."
    $miStatus.Add_Click({
        if (-not $Actions -or -not $Actions.SetStatus) { return }
        if (-not $ctx.StatusOn) {
            $q = "Show what Claude is doing in each open project?`n`nA Status column shows 'working', 'needs you' (Claude is waiting for a permission, an answer or a plan approval) or 'done', and a Windows notification tells you when a project needs you or is done. For a project you have closed, it shows how its last session ended: 'exited', 'closed' or 'ended mid-turn'.`n`nHow: Claude sessions launched from $AppName from now on load a few Claude Code hooks from a file in $AppName's own settings folder (claude --settings). The hooks write a tiny status file per project there. Your own Claude Code settings are not changed and nothing is sent anywhere.`n`nProjects that are already open start reporting the next time you launch them.`n`nTurn it off any time under Settings."
            if ([System.Windows.Forms.MessageBox]::Show($form, $q, 'Show Claude status?', 'YesNo', 'Question') -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        }
        & $Actions.SetStatus (-not $ctx.StatusOn); & $Update.Restart; $form.Close()
    }.GetNewClosure())
    $miNotify.Checked = ($ctx.StatusOn -and $ctx.StatusNotify); $miNotify.Enabled = $ctx.StatusOn
    $miNotify.ToolTipText = 'With Show Claude status on: a Windows notification when an open project changes to needs you or done (not for the one whose terminal is in front). Click it to switch to that project.'
    $miNotify.Add_Click({
        $ctx.StatusNotify = -not $ctx.StatusNotify; $miNotify.Checked = $ctx.StatusNotify
        if ($Actions -and $Actions.SetStatusNotify) { & $Actions.SetStatusNotify $ctx.StatusNotify }
        $status.Text = $(if ($ctx.StatusNotify) { 'Notifications on: you will hear when a project needs you or is done.' } else { 'Notifications off. The Status column still updates.' })
    }.GetNewClosure())
    # Settings > Theme: Match Windows / Light / Dark. Applies at once (no restart) and is saved as "theme" in config.json.
    $miTheme.ToolTipText = 'Light or dark windows. Match Windows follows Settings > Personalization > Colors > app mode and switches when you change it there.'
    $ctx.ThemeItems = @{}
    $curTheme = 'system'; if ($ctx.Themed) { $curTheme = [WoTheme]::Mode }
    $setTheme = {
        param($v)
        if ($ctx.Themed) { [WoTheme]::SetMode([string]$v) }
        if ($Actions -and $Actions.SetTheme) { & $Actions.SetTheme ([string]$v) }
        foreach ($k in @($ctx.ThemeItems.Keys)) { $ctx.ThemeItems[$k].Checked = ($k -eq $v) }
        $now = 'light'; if ($ctx.Themed -and [WoTheme]::Dark) { $now = 'dark' }
        if ($v -eq 'system') { $status.Text = "Theme: matches Windows (now $now)." } else { $status.Text = "Theme: $v." }
    }.GetNewClosure()
    foreach ($t in @(@('system', 'Match Windows'), @('light', 'Light'), @('dark', 'Dark'))) {
        $it = New-Object System.Windows.Forms.ToolStripMenuItem $t[1]
        $it.Tag = @{ Fn = $setTheme; A = @($t[0]) }; $it.Add_Click($menuClick)
        $it.Checked = ($t[0] -eq $curTheme)
        [void]$miTheme.DropDownItems.Add($it); $ctx.ThemeItems[$t[0]] = $it
    }
    if (-not $ctx.Themed) { $miTheme.Enabled = $false; $miTheme.ToolTipText = 'Theme support could not load on this computer (see the log); the windows stay light.' }
    # When the theme flips (Settings > Theme, or Windows' app mode while on Match Windows), redraw the list's cell colors.
    $onThemeChanged = [System.EventHandler]({
        param($s, $e)
        $top = $null; if ($lv.TopItem) { $top = [string]$lv.TopItem.Tag }
        & $fill
        if ($top) { foreach ($i in $lv.Items) { if ([string]$i.Tag -eq $top) { $lv.TopItem = $i; break } } }
    }.GetNewClosure())
    if ($ctx.Themed) { [WoTheme]::add_Changed($onThemeChanged) }
    # Zoom (Ctrl+wheel, Ctrl+plus/minus/0): the menus are not part of the form, so they take its font here; the choice is saved as "zoom" in config.json.
    $onZoomChanged = [System.EventHandler]({
        param($s, $e)
        foreach ($m in @($menu, $rowMenu, $arrMenu, $gitMenu)) { $m.Font = $form.Font }
    }.GetNewClosure())
    $onZoomStepped = [System.EventHandler]({
        param($s, $e)
        $z = [WoTheme]::Zoom
        if ($Actions -and $Actions.SetZoom) { & $Actions.SetZoom $z }
        $status.Text = "Zoom: $z% (Ctrl+scroll to change, Ctrl+0 to reset)."
    }.GetNewClosure())
    if ($ctx.Themed) {
        [WoTheme]::add_Changed($onZoomChanged); [WoTheme]::add_ZoomStepped($onZoomStepped)
        $form.Add_FormClosed({ [WoTheme]::remove_Changed($onZoomChanged); [WoTheme]::remove_ZoomStepped($onZoomStepped); [WoTheme]::remove_Changed($onThemeChanged) }.GetNewClosure())
        $form.Add_Shown({ $onZoomChanged.Invoke($null, $null) }.GetNewClosure())   # menus follow the starting zoom too (the form is scaled on Load)
    }
    $miHealth.ToolTipText = 'Check whether Claude Code keeps its session history long enough for cost and usage review, and what telemetry is on.'
    $miHealth.Add_Click({ if ($Actions -and $Actions.Health) { & $Actions.Health $form } }.GetNewClosure())
    $miDiag.ToolTipText = 'Copy versions and the recent log (user name and home folder masked) to the clipboard, ready to paste into a GitHub issue.'
    $miDiag.Add_Click({ try { & $Actions.Diagnostics; $status.Text = 'Diagnostics copied to the clipboard.' } catch { $status.Text = "Could not copy diagnostics: $_" } }.GetNewClosure())
    $miLogOpen.Add_Click({ try { & $Actions.OpenLog } catch { $status.Text = "Could not open the log: $_" } }.GetNewClosure())
    $miAbout.Add_Click({ if ($Actions -and $Actions.About) { & $Actions.About $form } }.GetNewClosure())
    $miLog.Add_Click({ if (-not (& $Update.Changelog)) { $status.Text = 'Could not open the changelog.' } }.GetNewClosure())
    $miUpd.Add_Click({
        $t = & $Update.Start $true
        if ($t) { $ctx.UpdTask = $t; $ctx.UpdForced = $true; $status.Text = 'Checking for updates...'; $updTimer.Start() } else { $status.Text = 'Could not start the update check.' }
    }.GetNewClosure())
    $miLay.Add_Click({
        try {
            $n = & $OnSaveLayout
            $status.Text = "Saved window positions for $n open project(s). They are restored the next time you launch them."
        } catch { $status.Text = "Could not save layout: $_" }
    }.GetNewClosure())
    $btnSettings.Add_Click({ $menu.Show($btnSettings, (New-Object System.Drawing.Point(0, $btnSettings.Height))) }.GetNewClosure())
    $btnSwitch.Add_Click({
        $path = ''
        $real = @($ctx.Sel | Where-Object { -not $ctx.ArchivedMap.ContainsKey([string]$_) })
        if ($lv.SelectedItems.Count -gt 0 -and -not $ctx.ArchivedMap.ContainsKey([string]$lv.SelectedItems[0].Tag)) { $path = [string]$lv.SelectedItems[0].Tag } elseif ($real.Count -gt 0) { $path = [string]$real[0] }
        $name = ($Rows | Where-Object { $_.Path -eq $path } | Select-Object -First 1).Name
        if (-not $path -or -not $name) { $status.Text = 'Select a project first, then Switch.'; return }
        if (& $OnSwitch $name) {
            $status.Text = "Switched to $name."
        } else {
            $status.Text = "No open tab found for $name (use Launch to open it)."
        }
    }.GetNewClosure())
    $btnIde.Add_Click({
        $paths = @($ctx.Sel | Where-Object { -not $ctx.ArchivedMap.ContainsKey([string]$_) })   # archived zips are not projects
        if ($paths.Count -eq 0) { $status.Text = 'Select a project first, then IDE.'; return }
        try { $status.Text = [string](& $OnIde $paths) } catch { $status.Text = "Could not open the IDE: $_" }
    }.GetNewClosure())
    $btnGo.Add_Click({
        $paths = @($ctx.Sel | Where-Object { -not $ctx.ArchivedMap.ContainsKey([string]$_) })   # archived zips are not projects
        if ($paths.Count -eq 0) {
            $m = 'Select at least one project to launch.'
            if (@(& $ctx.LastRows).Count) { $m += ' Right-click an empty part of the list (or any row) for Reopen last session.' }
            $status.Text = $m; return
        }
        $force = [bool]([System.Windows.Forms.Control]::ModifierKeys -band [System.Windows.Forms.Keys]::Shift)   # Shift+Launch = open a new copy even if already open
        & $OnLaunch $paths $false $force
        $ctx.Sel.Clear()
        & $fill
        $status.Text = 'Launched {0} project(s). Rechecking open tabs shortly...' -f $paths.Count
        $timer.Stop(); $timer.Start()
    }.GetNewClosure())
    # Coming back to the picker (e.g. after switching away) re-checks which tabs are open.
    $form.Add_Activated({ if ($ctx.Clock.ElapsedMilliseconds -gt 3000) { & $refresh } }.GetNewClosure())

    & $fill
    $form.Add_Shown({
        if ($Actions -and $Actions.StartupShown) { & $Actions.StartupShown }
        $form.TopMost = $true; $form.Activate(); $form.TopMost = $false
        $filterBox.Focus(); & $refresh
        $nLast = @(& $ctx.LastRows).Count
        if ($nLast -and $ctx.Sel.Count -eq 0) { $status.Text += " Right-click the list for Reopen last session ($nLast project(s))." }
        # Session history: ask once whether Claude Code should keep its session files (cost totals and later reviews read them).
        # Cost itself stays off until switched on under Settings > Show project cost.
        if ($Actions -and $Actions.HistoryAsk) {
            if (& $Actions.HistoryNeeded) {
                $q = "Keep Claude Code's session history?`n`nClaude Code deletes its session files (the record of each conversation, its token use and tool calls) after 30 days unless told otherwise. Features like cost totals and later reviews of how you work read those files.`n`nSet it to keep them for 90 days? This changes one line, cleanupPeriodDays, in ~\.claude\settings.json, saves a backup copy first and touches nothing else. Nothing is sent anywhere.`n`nYou can change this later under Settings > Claude Code data health."
                $ans = [System.Windows.Forms.MessageBox]::Show($form, $q, 'Keep Claude Code session history?', 'YesNo', 'Question')
                if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) {
                    $r = & $Actions.SetRetention
                    $status.Text = [string]$r.Message
                    & $Actions.HistoryDone 'yes'
                } else { & $Actions.HistoryDone 'no' }
            } else { & $Actions.HistoryDone 'already-long' }
        }
        if ($ctx.CostOn) { $ctx.SkipFacts = $true; $btnRefresh.PerformClick() }   # cost and archives only: the git facts were read moments ago
        elseif ($Actions -and $Actions.ArchivesStart) {
            # Find archived zips in the background (cheap: names first, then one entry per candidate zip) without redoing the git scan.
            try { $ctx.ArcTask = & $Actions.ArchivesStart; $arcTimer.Start() } catch { Write-AppLog "archive scan did not start: $_" }
        }
        # Update check on startup (non-blocking; throttled by updateCheckHours, cached result shown meanwhile).
        $t = & $Update.Start $false
        if ($t) { $ctx.UpdTask = $t; $updTimer.Start() } else { & $showUpdate (& $Update.Cached) }
    }.GetNewClosure())
    # Global hotkey (config `hotkey`, default Ctrl+Alt+W): cascade every open workspace to the front. Works while this picker is open.
    $hk = $null
    $spec = ConvertTo-HotkeySpec ([string]$cfg.hotkey)
    if ($spec) {
        try {
            Initialize-HotkeyType; Add-StartupMark 'hotkey compile'
            $hk = New-Object WoHotkey
            if ($hk.Register($spec.Mods, $spec.Vk)) {
                # Pressing it cascades every open workspace, then brings the Wrangler itself up on top of them.
                $hk.add_Pressed({
                    # Restore the Wrangler if minimized, then cascade it together with the workspace windows (it ends up on top).
                    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) { $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal }
                    try { $n = & $OnCascade $form.Handle.ToInt64(); $status.Text = "Cascaded $n workspace window(s) and the $AppShortName." } catch { $status.Text = "Cascade failed: $_" }
                }.GetNewClosure())
                # Make the hotkey discoverable in the app itself.
                $hotText = [string]$cfg.hotkey
                $hint.Text = "Click or Ctrl/Shift-click projects, then Launch or right-click.  Hotkey: $hotText cascades all workspaces."
                if ($ctx.CascadeItem) { $ctx.CascadeItem.ShortcutKeyDisplayString = $hotText }
                $ctrlTip.SetToolTip($btnArrange, ($ctrlTip.GetToolTip($btnArrange) + " Hotkey $hotText cascades all open workspaces from anywhere and brings this window up on top (works while the picker is open)."))
            } else { $hk = $null; $ctx.HotkeyNote = "Hotkey $($cfg.hotkey) is already used by another program." }
        } catch { $hk = $null; $ctx.HotkeyNote = "Could not register hotkey $($cfg.hotkey): $_" }
    } elseif ([string]$cfg.hotkey) { $ctx.HotkeyNote = "Hotkey '$($cfg.hotkey)' is not valid (use e.g. Ctrl+Alt+W)." }
    if ($ctx.HotkeyNote) { $status.Text = $ctx.HotkeyNote }
    Close-Splash
    [void]$form.ShowDialog()
    if ($ctx.Themed) { [WoTheme]::remove_Changed($onThemeChanged) }
    if ($hk) { try { $hk.Unregister() } catch { } }
    $timer.Dispose(); $bgTimer.Dispose(); $updTimer.Dispose(); $stTimer.Dispose()
    if ($notify) { $notify.Visible = $false; $notify.Dispose() }   # else its tray icon lingers until the mouse passes over it
    $null
}

# ---------------------------------------------------------------- launch (build + start wt)
function Invoke-Launch($Selected, [bool]$FreshRun, [bool]$Remember, [bool]$ForceNew = $false, [string]$Mode = 'both', [string]$Session = 'auto', [string]$ExtraArgs = '') {
    $groups = @(); $groupNames = @()
    $extraApps = @(); $consumed = @(); $urls = @()
    # Projects that already have a tab open are brought to the foreground instead of being launched a second time.
    $open = @(); if (-not $ForceNew) { $open = @(Get-RunningNames) }
    $toFocus = @()
    foreach ($p in $Selected) {
        if (-not (Test-Path -LiteralPath $p.Path)) { Write-Warning "Directory not found: $($p.Path)"; continue }
        if ($open -contains $p.Name) { $toFocus += $p.Name; continue }
        $preset = Get-Preset $p.Name

        # Per-project overrides from presets.json fall back to the global settings.
        $pShell = $wantShell; if ($preset -and $null -ne $preset.shell) { $pShell = [bool]$preset.shell -and (-not $NoShell) }
        $pDiff  = $wantDiff;  if ($preset -and $null -ne $preset.diff)  { $pDiff  = [bool]$preset.diff  -and (-not $NoDiff) }
        $cArgs  = [string]$cfg.claudeArgs; if ($preset -and $null -ne $preset.claudeArgs) { $cArgs = [string]$preset.claudeArgs }
        $color  = $null
        if ($wantColor) { $color = Get-TabColor $p.Name; if ($preset -and $preset.tabColor) { $color = [string]$preset.tabColor } }

        # claude --continue only when prior session history exists (and not fresh).
        # $Session: auto (continue if there is history, unless -Fresh) | continue | resume (claude's session picker) | fresh.
        $parts = @('claude')
        switch ($Session) {
            'continue' { $parts += '--continue' }
            'resume'   { $parts += '--resume' }
            'fresh'    { }
            default    { if ((Test-ClaudeHistory $p.Path) -and -not $FreshRun) { $parts += '--continue' } }
        }
        # Status column (opt-in): the session loads the app's hooks file, and the hook learns which project it reports for from
        # WORKSPACE_APP_PROJECT. Single quotes only: the whole command already sits inside the wt command line's double quotes.
        if ($script:StatusOn -and $Mode -ne 'shell') {
            if (-not $DryRun) { [void](Initialize-StatusHooks) }
            $parts[0] = "`$env:WORKSPACE_APP_PROJECT = $(ConvertTo-PsLiteral $p.Path)\; claude"
            $parts += "--settings $(ConvertTo-PsLiteral $StatusHooksFile)"
        }
        if ($cArgs.Trim()) { $parts += ($cArgs.Trim() -replace ';', '\;') }   # args must not contain double quotes
        $xa = ($ExtraArgs -replace '"', '').Trim()                              # variant args from config.json (claudeVariants)
        if ($xa) { $parts += ($xa -replace ';', '\;') }
        # A message left for Claude (e.g. after Rename project) is sent once as the session's first message. It goes through a
        # file so quotes and spaces cannot upset the wt command line.
        if ($Mode -ne 'shell' -and $Session -ne 'resume' -and $state.pending.ContainsKey($p.Path) -and ([string]$state.pending[$p.Path]).Trim()) {
            $pf = Join-Path $ConfigDir "pending\$($p.Name).txt"
            if (-not $DryRun) { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $pf) | Out-Null; Set-Content -LiteralPath $pf -Value ([string]$state.pending[$p.Path]) -NoNewline -Encoding UTF8 }
            $parts += "(Get-Content -Raw -LiteralPath $(ConvertTo-PsLiteral $pf))"
            $consumed += $p.Path
        }
        # Tab titles: Claude tab = "cc:<project>", every other tab = "sh:<scope>" (kept short; detection depends on them).
        $pc = @()
        # $Mode: both (default) | claude (only the Claude tab) | shell (only a shell tab).
        if ($Mode -ne 'shell') { $pc += New-TabClause "cc:$($p.Name)" $p.Path ($parts -join ' ') $color }

        if (($pShell -and $Mode -eq 'both') -or $Mode -eq 'shell') {
            $shellCmd = $null
            $startup = ''; if ($preset -and $preset.startupCommand) { $startup = ([string]$preset.startupCommand -replace '"', '').Trim() }   # preset "startupCommand": runs in the shell tab instead of the git summary
            if ($startup) { $shellCmd = ($startup -replace ';', '\;') }
            elseif ($pDiff -and (Test-Path -LiteralPath (Join-Path $p.Path '.git'))) { $shellCmd = 'git status -sb\; git diff --stat' }
            $pc += New-TabClause "sh:$($p.Name)" $p.Path $shellCmd $color
        }
        if ($preset -and $Mode -eq 'both') {
            foreach ($t in @($preset.extraTabs)) {
                if (-not $t) { continue }
                if (-not (Test-Path -LiteralPath $t.path)) { Write-Warning "Directory not found: $($t.path)"; continue }
                $pc += New-TabClause "sh:$($t.title)" $t.path $null $color
            }
            foreach ($l in @($preset.launch)) { if ($l) { $extraApps += $l } }
            foreach ($u in @($preset.urls)) { if ($u) { $urls += [string]$u } }   # preset "urls": opened in the default browser, once per launch
        }
        $groups += ,$pc; $groupNames += $p.Name
    }
    if ($groups.Count -eq 0 -and -not $toFocus.Count) { return }

    # Default: every project gets its OWN new terminal window (one wt call each). With -Window <id>, all tabs go to that window.
    $newWindow = (-not $Window) -or ($Window -eq 'new')
    $calls = @()
    if (-not $groups.Count) { }
    elseif ($newWindow) {
        foreach ($g in $groups) { $calls += "-w new " + (($g + 'focus-tab -t 0') -join ' ; ') }
    } else {
        $calls += "-w $Window " + ((@($groups | ForEach-Object { $_ })) -join ' ; ')
    }

    if ($Remember -and -not $DryRun) { $state.last = @($Selected | ForEach-Object { $_.Path }); Save-State }
    if ($consumed.Count -and -not $DryRun) { foreach ($c in $consumed) { $state.pending.Remove($c) }; Save-State }   # sent once
    if ($DryRun) {
        foreach ($n in $toFocus) { Write-Output "FOCUS (already open): $n" }
        foreach ($c in $calls) { Write-Output $c }
        foreach ($a in $extraApps) { Write-Output "LAUNCH: $($a.exe) $(@($a.args) -join ' ')" }
        foreach ($u in @($urls | Select-Object -Unique)) { Write-Output "URL: $u" }
        return
    }
    $before = @(); if ($newWindow -and $calls.Count) { $before = @(Get-TerminalWindows | ForEach-Object { $_.Handle }) }
    foreach ($c in $calls) { Start-Process -FilePath 'wt.exe' -ArgumentList $c; if ($calls.Count -gt 1) { Start-Sleep -Milliseconds 400 } }
    if ($newWindow -and $calls.Count) { try { Invoke-WindowArrangement $before $groupNames } catch { Write-Warning "Window arrangement failed: $_" } }
    # Raise already-open projects last (after any new windows have appeared) so they end up in front.
    if ($toFocus.Count -and $calls.Count) { Start-Sleep -Milliseconds 1200 }
    foreach ($n in $toFocus) { [void](Switch-ToProject $n) }
    foreach ($a in $extraApps) {
        if (-not (Test-Path -LiteralPath $a.exe)) { Write-Warning "Executable not found: $($a.exe)"; continue }
        if ($a.args) { Start-Process -FilePath $a.exe -ArgumentList @($a.args) } else { Start-Process -FilePath $a.exe }
    }
    # Only http(s) addresses are opened (never other protocol handlers or local files).
    foreach ($u in @($urls | Select-Object -Unique)) {
        if ($u -match '^https?://\S+$') { try { Start-Process $u } catch { Write-Warning "Could not open $u : $_" } }
        else { Write-Warning "Ignoring URL (only http/https addresses are opened): $u" }
    }
}

# ---------------------------------------------------------------- -CheckUpdate (no UI)
if ($CheckUpdate) {
    $t = Start-UpdateCheck $true
    $info = $null; $ok = $false
    if ($t -and $t.Wait(12000)) { $ok = -not $t.IsFaulted; if ($ok) { $info = Complete-UpdateCheck $t $true; if ($info -and $info.PSObject.Properties['Failed']) { $ok = $false; $info = $null } } }
    [pscustomobject]@{
        current = $AppVersion; checked = $ok
        latest = $(if ($ok -and $state.update) { [string]$state.update.tag } else { $null })
        updateAvailable = [bool]$info; url = $(if ($info) { $info.Url } else { $null })
    } | ConvertTo-Json
    return
}

# ---------------------------------------------------------------- -Cascade (no UI)
if ($Cascade) {
    $n = Invoke-CascadeFront
    if (-not $n) { Write-Warning 'No open workspace windows found.'; exit 1 }
    Write-Output "Cascaded $n workspace window(s)."
    return
}

# ---------------------------------------------------------------- -Focus (no UI)
if ($Focus) {
    if (Switch-ToProject $Focus) { return }
    Write-Warning "No open tab found for: $Focus"; exit 1
}

# ---------------------------------------------------------------- project management: new / rename
# With the Git menu, these are the only places the Wrangler changes your files, and only after you confirm.
function Test-ProjectName([string]$Name, [string]$ParentDir, [string]$Current = '') {
    $n = $Name.Trim()
    if (-not $n) { return 'Enter a name.' }
    if ($n -match '[\/:*?"<>|]') { return 'A folder name cannot contain  \ / : * ? " < > |' }
    if ($n -match '[. ]$') { return 'A folder name cannot end with a dot or a space.' }
    if ($n.StartsWith('.')) { return 'Names starting with a dot are hidden from the project list.' }
    if ($n -match '^(CON|PRN|AUX|NUL|COM\d|LPT\d)(\..*)?$') { return "'$n' is a reserved Windows name." }
    if ($n -ine $Current -and (Test-Path -LiteralPath (Join-Path $ParentDir $n))) { return 'A folder with that name already exists here.' }
    $null
}

# Dialog: name for a new project (+ git init / README / open in IDE). Returns $null or { Name, GitInit, Readme, OpenIde }.
function Show-NewProjectDialog($OwnerForm, [string[]]$Parents) {
    $ParentDir = [string]@($Parents)[0]
    $dlg = New-ThemedForm
    $dlg.Text = 'New project'; $dlg.ClientSize = New-Object System.Drawing.Size(470, 262)
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'
    $l1 = New-Object System.Windows.Forms.Label; $l1.Text = 'Project name:'; $l1.AutoSize = $true; $l1.Location = New-Object System.Drawing.Point(12, 16)
    $txt = New-Object System.Windows.Forms.TextBox; $txt.Location = New-Object System.Drawing.Point(110, 12); $txt.Width = 350
    # Gray placeholder text inside the box (Windows cue banner); harmless if the type can't be loaded.
    try {
        if (-not ('WoCue' -as [type])) { Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class WoCue { [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, string l); }' }
        $txt.Add_HandleCreated({ param($s, $e) [void][WoCue]::SendMessage($s.Handle, 0x1501, [IntPtr]1, 'noun-verb, e.g. page-distill') }.GetNewClosure())
    } catch { }
    $naming = New-Object System.Windows.Forms.Label; $naming.Location = New-Object System.Drawing.Point(110, 38); $naming.Size = New-Object System.Drawing.Size(350, 32)
    $naming.ForeColor = [System.Drawing.SystemColors]::GrayText
    $naming.Text = "Tip: a noun-verb name reads well, e.g. page-distill or log-triage."
    $where = New-Object System.Windows.Forms.Label; $where.Location = New-Object System.Drawing.Point(12, 76); $where.Size = New-Object System.Drawing.Size(448, 32)
    $chkGit = New-Object System.Windows.Forms.CheckBox; $chkGit.Text = 'Initialize a git repository (git init)'; $chkGit.Checked = $true; $chkGit.AutoSize = $true; $chkGit.Location = New-Object System.Drawing.Point(110, 114)
    $chkRead = New-Object System.Windows.Forms.CheckBox; $chkRead.Text = 'Create a README.md'; $chkRead.Checked = $true; $chkRead.AutoSize = $true; $chkRead.Location = New-Object System.Drawing.Point(110, 140)
    $chkIde = New-Object System.Windows.Forms.CheckBox; $chkIde.Text = 'Open it in my IDE afterwards'; $chkIde.Checked = $false; $chkIde.AutoSize = $true; $chkIde.Location = New-Object System.Drawing.Point(110, 166)
    $err = New-Object System.Windows.Forms.Label; $err.ForeColor = [System.Drawing.Color]::Firebrick; $err.Location = New-Object System.Drawing.Point(12, 192); $err.Size = New-Object System.Drawing.Size(448, 20)
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Create'; $ok.Location = New-Object System.Drawing.Point(274, 222); $ok.Size = New-Object System.Drawing.Size(90, 28)
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(374, 222); $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
    $dlg.Controls.AddRange(@($l1, $txt, $naming, $where, $chkGit, $chkRead, $chkIde, $err, $ok, $cancel))
    $tip = New-ThemedToolTip
    $tip.SetToolTip($txt, 'The new folder name (letters, digits, "-" and "_" are safest). A noun-verb name such as page-distill is suggested, not required.')
    $tip.SetToolTip($chkGit, 'Run git init in the new folder so it is a repository from the start.')
    $tip.SetToolTip($chkRead, 'Create a README.md containing the project name as a heading.')
    $tip.SetToolTip($chkIde, 'Open the new folder in your IDE (config "ide") right after creating it.')
    $tip.SetToolTip($ok, 'Create the folder in your projects folder and add it to the list.')
    $tip.SetToolTip($cancel, 'Close without creating anything.')
    # With several project folders, let the user pick which one the new project goes in (the dialog grows to make room).
    $cur = @{ Parent = $ParentDir }
    if (@($Parents).Count -gt 1) {
        $dlg.ClientSize = New-Object System.Drawing.Size(470, 292)
        foreach ($c in @($where, $chkGit, $chkRead, $chkIde, $err, $ok, $cancel)) { $c.Top += 30 }
        $inLbl = New-Object System.Windows.Forms.Label; $inLbl.Text = 'Create in:'; $inLbl.AutoSize = $true; $inLbl.Location = New-Object System.Drawing.Point(12, 80)
        $parentBox = New-Object System.Windows.Forms.ComboBox; $parentBox.DropDownStyle = 'DropDownList'; $parentBox.Location = New-Object System.Drawing.Point(110, 76); $parentBox.Width = 350
        foreach ($pp in @($Parents)) { [void]$parentBox.Items.Add([string]$pp) }
        $parentBox.SelectedIndex = 0
        $dlg.Controls.AddRange(@($inLbl, $parentBox))
        $tip.SetToolTip($parentBox, 'Which of your project folders the new project is created in.')
    }
    $upd = { $e = Test-ProjectName $txt.Text $cur.Parent; $err.Text = $(if ($txt.Text.Trim()) { [string]$e } else { '' }); $where.Text = "Will be created at: $(Join-Path $cur.Parent $txt.Text.Trim())"; $ok.Enabled = ($txt.Text.Trim() -and -not $e) }.GetNewClosure()
    $txt.Add_TextChanged($upd)
    if ($parentBox) { $parentBox.Add_SelectedIndexChanged({ $cur.Parent = [string]$parentBox.SelectedItem; & $upd }.GetNewClosure()) }
    & $upd
    $res = $dlg.ShowDialog($OwnerForm); $out = $null
    if ($res -eq [System.Windows.Forms.DialogResult]::OK) { $out = [pscustomobject]@{ Name = $txt.Text.Trim(); Parent = $cur.Parent; GitInit = $chkGit.Checked; Readme = $chkRead.Checked; OpenIde = $chkIde.Checked } }
    $dlg.Dispose(); $out
}

# Dialog: new name for an existing project, plus an optional message for Claude's next session in it.
# Returns $null or { Name, Note } (Note is empty when unticked).
function Show-RenameDialog($OwnerForm, $Row) {
    $parent = Split-Path -Parent $Row.Path
    $old = $Row.Name
    $dlg = New-ThemedForm
    $dlg.Text = "Rename $old"; $dlg.ClientSize = New-Object System.Drawing.Size(470, 366)
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'
    $l1 = New-Object System.Windows.Forms.Label; $l1.Text = 'New name:'; $l1.AutoSize = $true; $l1.Location = New-Object System.Drawing.Point(12, 16)
    $txt = New-Object System.Windows.Forms.TextBox; $txt.Location = New-Object System.Drawing.Point(90, 12); $txt.Width = 370; $txt.Text = $old
    $naming = New-Object System.Windows.Forms.Label; $naming.Location = New-Object System.Drawing.Point(90, 38); $naming.Size = New-Object System.Drawing.Size(370, 18)
    $naming.ForeColor = [System.Drawing.SystemColors]::GrayText
    $naming.Text = "Tip: a noun-verb name reads well, e.g. page-distill or log-triage."
    $err = New-Object System.Windows.Forms.Label; $err.ForeColor = [System.Drawing.Color]::Firebrick; $err.Location = New-Object System.Drawing.Point(12, 58); $err.Size = New-Object System.Drawing.Size(448, 20)
    $info = New-Object System.Windows.Forms.Label; $info.Location = New-Object System.Drawing.Point(12, 84); $info.Size = New-Object System.Drawing.Size(448, 112)
    $info.Text = "The folder is renamed in place ($parent).`n`nAlso updated so nothing is lost: its Claude conversation history (so --continue keeps working), its entry in presets.json, its saved window position and its place in your last session.`n`nClose its terminal tabs and IDE window first."
    $chk = New-Object System.Windows.Forms.CheckBox; $chk.Text = 'Tell Claude about the rename the next time I launch this project'; $chk.Checked = $true; $chk.AutoSize = $true; $chk.Location = New-Object System.Drawing.Point(12, 202)
    $note = New-Object System.Windows.Forms.TextBox; $note.Multiline = $true; $note.ScrollBars = 'Vertical'; $note.Location = New-Object System.Drawing.Point(12, 228); $note.Size = New-Object System.Drawing.Size(448, 82)
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Rename'; $ok.Location = New-Object System.Drawing.Point(274, 326); $ok.Size = New-Object System.Drawing.Size(90, 28)
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(374, 326); $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
    $dlg.Controls.AddRange(@($l1, $txt, $naming, $err, $info, $chk, $note, $ok, $cancel))
    $tip = New-ThemedToolTip
    $tip.SetToolTip($txt, 'The new folder name. A noun-verb name such as page-distill is suggested, not required.')
    $tip.SetToolTip($chk, 'Claude cannot know the folder was renamed. When ticked, this message is sent as the first message of the next Claude session you launch for the project (once), so it can fix references to the old name or path.')
    $tip.SetToolTip($note, 'Edit the message if you like. It is sent to Claude as your first message on the next launch of this project.')
    $tip.SetToolTip($ok, 'Rename the folder and carry its Claude history, preset and window position along.')
    $tip.SetToolTip($cancel, 'Close without changing anything.')
    $st = @{ Edited = $false; Setting = $false }
    $mk = { param($n) "I just renamed this project's folder from '$old' to '$n'. Please update any artifacts that refer to the old name or path (docs, configs, scripts, memory) as appropriate." }.GetNewClosure()
    $upd = {
        $changed = ($txt.Text.Trim() -cne $old); $e = $null
        if ($changed) { $e = Test-ProjectName $txt.Text $parent $old }
        $err.Text = [string]$e; $ok.Enabled = ($changed -and -not $e)
        if (-not $st.Edited) { $st.Setting = $true; $note.Text = & $mk $txt.Text.Trim(); $st.Setting = $false }   # follows the name until you edit it yourself
    }.GetNewClosure()
    $txt.Add_TextChanged($upd)
    $note.Add_TextChanged({ if (-not $st.Setting) { $st.Edited = $true } }.GetNewClosure())
    $chk.Add_CheckedChanged({ $note.Enabled = $chk.Checked }.GetNewClosure())
    & $upd
    $dlg.Add_Shown({ $txt.Focus(); $txt.SelectAll() }.GetNewClosure())
    $res = $dlg.ShowDialog($OwnerForm); $out = $null
    if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
        $n = ''; if ($chk.Checked) { $n = (($note.Text -replace '[\r\n]+', ' ') -replace '"', "'").Trim() }
        $out = [pscustomobject]@{ Name = $txt.Text.Trim(); Note = $n }
    }
    $dlg.Dispose(); $out
}

# Creates the folder (+ optional git init / README) under the projects root and selects it when the picker restarts. { Ok, Message, Path }.
function Invoke-NewProject($Opts) {
    $r = [pscustomobject]@{ Ok = $false; Message = ''; Path = '' }
    $parent = [string]$Opts.Parent; if (-not $parent) { $parent = [string]@($Roots)[0] }
    $err = Test-ProjectName $Opts.Name $parent
    if ($err) { $r.Message = $err; return $r }
    $path = Join-Path $parent $Opts.Name; $r.Path = $path
    if ($DryRun) { $r.Message = "Dry run: would create $path" + $(if ($Opts.GitInit) { ', run git init' } else { '' }) + $(if ($Opts.Readme) { ' and add README.md' } else { '' }) + '.'; return $r }
    try { New-Item -ItemType Directory -Path $path -ErrorAction Stop | Out-Null } catch { $r.Message = "Could not create the folder: $_"; return $r }
    $notes = @("Created $path")
    if ($Opts.GitInit) { $g = Invoke-GitOp 'init' $path $null; if ($g.Ok) { $notes += 'initialized git' } else { $notes += "git init failed ($($g.Message))" } }
    if ($Opts.Readme) { try { Set-Content -LiteralPath (Join-Path $path 'README.md') -Value "# $($Opts.Name)`r`n" -Encoding UTF8; $notes += 'added README.md' } catch { $notes += "README failed: $_" } }
    $state.select = @($path); Save-State         # selected in the list (the in-place reload does this once its refresh finishes; this is the fallback for a restart) (last session is left alone)
    if ($Opts.OpenIde) { $notes += (Invoke-OpenIde @($path)) }
    $r.Ok = $true; $r.Message = ($notes -join '; ') + '.'
    $r
}

# Renames a project folder and moves what refers to it by name or path. { Ok, Message }.
function Invoke-RenameProject($Row, [string]$NewName, [string]$Note = '') {
    $r = [pscustomobject]@{ Ok = $false; Message = ''; Path = '' }
    $old = [string]$Row.Path; $parent = Split-Path -Parent $old; $new = Join-Path $parent $NewName
    $err = Test-ProjectName $NewName $parent $Row.Name
    if ($err) { $r.Message = $err; return $r }
    if (@(Get-RunningNames) -contains $Row.Name) { $r.Message = "$($Row.Name) has terminal tabs open. Close them first (Windows cannot rename a folder that is in use), then rename."; return $r }
    if ($DryRun) { $r.Message = "Dry run: would rename $old to $new and move its Claude history, preset, saved window position and selection."; return $r }
    try { Rename-Item -LiteralPath $old -NewName $NewName -ErrorAction Stop }
    catch { $r.Message = "Could not rename the folder. Is a terminal, IDE or other program using it? $_"; return $r }
    $notes = @("Renamed $($Row.Name) to $NewName")
    $enc = { param($p) $p -replace '[^A-Za-z0-9]', '-' }
    $oldH = Join-Path $env:USERPROFILE ".claude\projects\$(& $enc $old)"; $newH = Join-Path $env:USERPROFILE ".claude\projects\$(& $enc $new)"
    if ((Test-Path -LiteralPath $oldH) -and -not (Test-Path -LiteralPath $newH)) {
        try { Move-Item -LiteralPath $oldH -Destination $newH -ErrorAction Stop; $notes += 'moved its Claude history'; try { Move-CostLedgerDir (& $enc $old) (& $enc $new) } catch { } } catch { $notes += "could not move its Claude history ($_)" }
    }
    $pf = Join-Path $ConfigDir 'presets.json'
    if (Test-Path -LiteralPath $pf) {
        try {
            $arr = @(); foreach ($x in (Get-Content -LiteralPath $pf -Raw | ConvertFrom-Json)) { $arr += $x }; $hit = $false
            foreach ($e in $arr) { if ([string]$e.name -ieq $Row.Name) { $e.name = $NewName; $hit = $true } }
            if ($hit) { ConvertTo-Json -InputObject $arr -Depth 8 | Set-Content -LiteralPath $pf -Encoding UTF8; $notes += 'updated presets.json' }
        } catch { $notes += "could not update presets.json ($_)" }
    }
    $lf = Join-Path $ConfigDir 'layouts.json'
    if (Test-Path -LiteralPath $lf) {
        try {
            $all = Get-Content -LiteralPath $lf -Raw | ConvertFrom-Json; $hit = $false
            foreach ($sig in $all.PSObject.Properties) {
                $pp = $sig.Value.PSObject.Properties[$Row.Name]
                if ($pp) { $val = $pp.Value; $sig.Value.PSObject.Properties.Remove($Row.Name); $sig.Value | Add-Member -NotePropertyName $NewName -NotePropertyValue $val; $hit = $true }
            }
            if ($hit) { $all | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $lf -Encoding UTF8; $notes += 'moved its saved window position' }
        } catch { $notes += "could not update layouts.json ($_)" }
    }
    $state.last = @($state.last | ForEach-Object { if ($_ -ieq $old) { $new } else { $_ } })
    $state.select = @($state.select | ForEach-Object { if ($_ -ieq $old) { $new } else { $_ } })
    if ($state.pending.ContainsKey($old)) { $state.pending.Remove($old) }
    if ($Note.Trim()) { $state.pending[$new] = $Note.Trim(); $notes += 'Claude will be told about the rename on its next launch' }
    Save-State
    $r.Ok = $true; $r.Path = $new; $r.Message = ($notes -join '; ') + '.'
    $r
}

# Picker side: dialog, confirmation, action. Returns { Ok; Message } (Ok = the list needs a reload).
function Invoke-PickerNewProject($OwnerForm) {
    $opts = Show-NewProjectDialog $OwnerForm @($Roots | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
    if (-not $opts) { return [pscustomobject]@{ Ok = $false; Message = 'Cancelled.' } }
    Invoke-NewProject $opts
}
function Invoke-PickerRenameProject($Row, $OwnerForm) {
    $dlgRes = Show-RenameDialog $OwnerForm $Row
    if (-not $dlgRes) { return [pscustomobject]@{ Ok = $false; Message = 'Cancelled.' } }
    $new = $dlgRes.Name
    $q = "Rename this project?`n`n$($Row.Path)`n  to`n$(Join-Path (Split-Path -Parent $Row.Path) $new)`n`nIts Claude history, preset, saved window position and selection move with it."
    if ([System.Windows.Forms.MessageBox]::Show($OwnerForm, $q, 'Rename project', 'YesNo', 'Question') -ne [System.Windows.Forms.DialogResult]::Yes) { return [pscustomobject]@{ Ok = $false; Message = 'Cancelled.' } }
    Invoke-RenameProject $Row $new $dlgRes.Note
}

# ---------------------------------------------------------------- per-project launch options (presets.json)
# Writes one project's entry in presets.json (creating it if needed), keeping keys it does not manage (extraTabs, launch, ...).
# $Set maps key -> value; $null, an empty string or an empty array removes the key. An entry left with only its name is dropped.
function Save-ProjectPreset([string]$Name, [hashtable]$Set) {
    $arr = @()
    if (Test-Path -LiteralPath $presetFile) { foreach ($x in (Get-Content -LiteralPath $presetFile -Raw | ConvertFrom-Json)) { if ($x) { $arr += $x } } }
    $entry = $arr | Where-Object { [string]$_.name -ieq $Name } | Select-Object -First 1
    if (-not $entry) { $entry = [pscustomobject]@{ name = $Name }; $arr += $entry }
    foreach ($k in $Set.Keys) {
        $v = $Set[$k]
        $empty = ($null -eq $v) -or (($v -is [string]) -and -not $v.Trim()) -or (($v -is [array]) -and $v.Count -eq 0)
        if ($empty) { if ($entry.PSObject.Properties[$k]) { $entry.PSObject.Properties.Remove($k) } }
        elseif ($entry.PSObject.Properties[$k]) { $entry.$k = $v }
        else { $entry | Add-Member -NotePropertyName $k -NotePropertyValue $v }
    }
    $arr = @($arr | Where-Object { @($_.PSObject.Properties).Count -gt 1 -or [string]$_.name -ine $Name })
    if (-not $DryRun) {
        New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
        ConvertTo-Json -InputObject @($arr) -Depth 8 | Set-Content -LiteralPath $presetFile -Encoding UTF8
    }
    $script:presets = @($arr)    # the next launch in this session sees it too
}

# Dialog: the per-project launch options. Returns $null or { ClaudeArgs, Shell, Diff, Startup, Urls, Color } (Shell/Diff: $null = default).
function Show-LaunchOptionsDialog($OwnerForm, $Row) {
    $cur = Get-Preset $Row.Name
    $dlg = New-ThemedForm
    $dlg.Text = "Launch options for $($Row.Name)"; $dlg.ClientSize = New-Object System.Drawing.Size(540, 420)
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterParent'
    $mkLabel = { param($t, $y) $l = New-Object System.Windows.Forms.Label; $l.Text = $t; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point(12, ($y + 4)); $l }
    $txtArgs = New-Object System.Windows.Forms.TextBox; $txtArgs.Location = New-Object System.Drawing.Point(160, 12); $txtArgs.Width = 370; $txtArgs.Text = [string]$cur.claudeArgs
    $cboShell = New-Object System.Windows.Forms.ComboBox; $cboShell.DropDownStyle = 'DropDownList'; $cboShell.Location = New-Object System.Drawing.Point(160, 44); $cboShell.Width = 210
    $cboDiff = New-Object System.Windows.Forms.ComboBox; $cboDiff.DropDownStyle = 'DropDownList'; $cboDiff.Location = New-Object System.Drawing.Point(160, 76); $cboDiff.Width = 210
    foreach ($c in @($cboShell, $cboDiff)) { foreach ($i in 'Default (from config.json)', 'On', 'Off') { [void]$c.Items.Add($i) } }
    $cboShell.SelectedIndex = $(if ($null -eq $cur.shell) { 0 } elseif ([bool]$cur.shell) { 1 } else { 2 })
    $cboDiff.SelectedIndex = $(if ($null -eq $cur.diff) { 0 } elseif ([bool]$cur.diff) { 1 } else { 2 })
    $txtStart = New-Object System.Windows.Forms.TextBox; $txtStart.Location = New-Object System.Drawing.Point(160, 108); $txtStart.Width = 370; $txtStart.Text = [string]$cur.startupCommand
    $txtUrls = New-Object System.Windows.Forms.TextBox; $txtUrls.Multiline = $true; $txtUrls.ScrollBars = 'Vertical'; $txtUrls.WordWrap = $false
    $txtUrls.Location = New-Object System.Drawing.Point(160, 140); $txtUrls.Size = New-Object System.Drawing.Size(370, 96); $txtUrls.Text = (@($cur.urls | Where-Object { $_ }) -join "`r`n")
    $swatch = New-Object System.Windows.Forms.Panel; $swatch.Location = New-Object System.Drawing.Point(160, 248); $swatch.Size = New-Object System.Drawing.Size(40, 24); $swatch.BorderStyle = 'FixedSingle'
    $st = @{ Color = [string]$cur.tabColor }
    if ('WoTheme' -as [type]) { [WoTheme]::Keep($swatch) }   # the swatch shows the tab color in both themes
    # No color = the dialog's own background (ResetBackColor follows light/dark).
    $paint = { try { if ($st.Color) { $swatch.BackColor = [System.Drawing.ColorTranslator]::FromHtml($st.Color) } else { $swatch.ResetBackColor() } } catch { $swatch.ResetBackColor() } }.GetNewClosure()
    $btnColor = New-Object System.Windows.Forms.Button; $btnColor.Text = 'Choose...'; $btnColor.Location = New-Object System.Drawing.Point(208, 246); $btnColor.Size = New-Object System.Drawing.Size(90, 28)
    $btnClear = New-Object System.Windows.Forms.Button; $btnClear.Text = 'Automatic'; $btnClear.Location = New-Object System.Drawing.Point(304, 246); $btnClear.Size = New-Object System.Drawing.Size(90, 28)
    $adv = New-Object System.Windows.Forms.Label; $adv.Location = New-Object System.Drawing.Point(12, 292); $adv.Size = New-Object System.Drawing.Size(516, 52)
    $adv.Text = "Extra tabs in other folders and extra applications for this project are edited in presets.json (other settings in this project's entry are kept as they are)."
    $btnFile = New-Object System.Windows.Forms.Button; $btnFile.Text = 'Open presets.json'; $btnFile.Location = New-Object System.Drawing.Point(12, 346); $btnFile.Size = New-Object System.Drawing.Size(130, 28)
    $err = New-Object System.Windows.Forms.Label; $err.ForeColor = [System.Drawing.Color]::Firebrick; $err.Location = New-Object System.Drawing.Point(12, 350); $err.Size = New-Object System.Drawing.Size(516, 20); $err.Visible = $false
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Save'; $ok.Location = New-Object System.Drawing.Point(344, 382); $ok.Size = New-Object System.Drawing.Size(90, 28)
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(440, 382); $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.AcceptButton = $null; $dlg.CancelButton = $cancel
    $dlg.Controls.AddRange(@((& $mkLabel 'Claude arguments:' 12), $txtArgs, (& $mkLabel 'Shell tab:' 44), $cboShell, (& $mkLabel 'Git status summary:' 76), $cboDiff, (& $mkLabel 'Shell startup command:' 108), $txtStart,
        (& $mkLabel 'Open these URLs:' 140), $txtUrls, (& $mkLabel 'Tab color:' 248), $swatch, $btnColor, $btnClear, $adv, $btnFile, $err, $ok, $cancel))
    $tip = New-ThemedToolTip
    $tip.SetToolTip($txtArgs, 'Extra arguments for claude in this project only, e.g. --model opus or --permission-mode plan (no double quotes). Replaces claudeArgs from config.json.')
    $tip.SetToolTip($cboShell, 'Whether this project gets a shell tab next to its Claude tab.')
    $tip.SetToolTip($cboDiff, 'Whether the shell tab starts by showing git status and a diff summary (ignored when a startup command is set).')
    $tip.SetToolTip($txtStart, 'Runs in the shell tab when the project launches, e.g. npm run dev or docker compose up (no double quotes). Replaces the git summary.')
    $tip.SetToolTip($txtUrls, 'One address per line (http or https). Opened in your default browser each time the project is launched, for example a dev server, tracker or dashboard.')
    $tip.SetToolTip($btnColor, 'Pick a fixed tab color for this project.')
    $tip.SetToolTip($btnClear, 'Go back to the automatic color (derived from the project name).')
    $tip.SetToolTip($btnFile, 'Open presets.json in your editor for extra tabs and extra applications.')
    $tip.SetToolTip($ok, 'Save these options to presets.json. They apply the next time the project is launched.')
    $tip.SetToolTip($cancel, 'Close without changing anything.')
    & $paint
    $btnColor.Add_Click({
        $cd = New-Object System.Windows.Forms.ColorDialog; $cd.FullOpen = $true
        try { if ($st.Color) { $cd.Color = [System.Drawing.ColorTranslator]::FromHtml($st.Color) } } catch { }
        if ($cd.ShowDialog($dlg) -eq [System.Windows.Forms.DialogResult]::OK) { $st.Color = ('#{0:X2}{1:X2}{2:X2}' -f $cd.Color.R, $cd.Color.G, $cd.Color.B); & $paint }
    }.GetNewClosure())
    $btnClear.Add_Click({ $st.Color = ''; & $paint }.GetNewClosure())
    $btnFile.Add_Click({
        try {
            New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
            if (-not (Test-Path -LiteralPath $presetFile)) { Set-Content -LiteralPath $presetFile -Value '[]' -Encoding UTF8 }
            Start-Process -FilePath $presetFile
        } catch { [void][System.Windows.Forms.MessageBox]::Show($dlg, "Could not open presets.json: $_", 'Launch options', 'OK', 'Warning') }
    }.GetNewClosure())
    $ok.Add_Click({
        $problem = $null
        if ($txtArgs.Text.Contains('"')) { $problem = 'Claude arguments cannot contain double quotes.' }
        elseif ($txtStart.Text.Contains('"')) { $problem = 'The startup command cannot contain double quotes (use single quotes).' }
        else { foreach ($u in @($txtUrls.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ })) { if ($u -notmatch '^https?://\S+$') { $problem = "Not an http(s) address: $u"; break } } }
        if ($problem) { [void][System.Windows.Forms.MessageBox]::Show($dlg, $problem, 'Launch options', 'OK', 'Warning'); return }
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK; $dlg.Close()
    }.GetNewClosure())
    $res = $dlg.ShowDialog($OwnerForm); $out = $null
    if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
        $tri = { param($c) switch ($c.SelectedIndex) { 1 { $true } 2 { $false } default { $null } } }
        $out = [pscustomobject]@{
            ClaudeArgs = $txtArgs.Text.Trim(); Shell = (& $tri $cboShell); Diff = (& $tri $cboDiff); Startup = $txtStart.Text.Trim()
            Urls = @($txtUrls.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ }); Color = $st.Color
        }
    }
    $dlg.Dispose(); $out
}

function Invoke-PickerLaunchOptions($Row, $OwnerForm) {
    $o = Show-LaunchOptionsDialog $OwnerForm $Row
    if (-not $o) { return [pscustomobject]@{ Ok = $false; Message = 'Cancelled.' } }
    try {
        Save-ProjectPreset $Row.Name @{ claudeArgs = $o.ClaudeArgs; shell = $o.Shell; diff = $o.Diff; startupCommand = $o.Startup; urls = @($o.Urls); tabColor = $o.Color }
        $Row.HasPreset = [bool](Get-Preset $Row.Name)
        [pscustomobject]@{ Ok = $true; Message = "Saved launch options for $($Row.Name). They apply the next time it is launched." }
    } catch { [pscustomobject]@{ Ok = $false; Message = "Could not save launch options: $_" } }
}

# ---------------------------------------------------------------- first run: where are the projects?
# Project folders your tools already know about: Claude Code's list (~\.claude.json "projects", real paths) and the folders
# VS Code (and its forks) have opened. Read-only, local files only; nothing is sent anywhere.
function Get-ToolProjectPaths {
    $found = @()
    try {
        Add-Type -AssemblyName System.Web.Extensions
        $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $js.MaxJsonLength = [int]::MaxValue
    } catch { return @() }
    $cj = Join-Path $env:USERPROFILE '.claude.json'
    if (Test-Path -LiteralPath $cj) {
        try {
            $d = $js.DeserializeObject((Get-Content -LiteralPath $cj -Raw))
            if ($d.ContainsKey('projects')) { foreach ($k in $d['projects'].Keys) { $found += [pscustomobject]@{ Path = ([string]$k -replace '/', '\'); Source = 'Claude Code' } } }
        } catch { Write-AppLog "could not read .claude.json (project list): $_" }
    }
    foreach ($app in 'Code', 'Code - Insiders', 'VSCodium', 'Cursor', 'Windsurf') {
        $f = Join-Path $env:APPDATA "$app\User\globalStorage\storage.json"
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try {
            $d = $js.DeserializeObject((Get-Content -LiteralPath $f -Raw))
            $uris = @()
            if ($d.ContainsKey('profileAssociations') -and $d['profileAssociations'].ContainsKey('workspaces')) { $uris += @($d['profileAssociations']['workspaces'].Keys) }
            if ($d.ContainsKey('backupWorkspaces') -and $d['backupWorkspaces'].ContainsKey('folders')) { foreach ($e in $d['backupWorkspaces']['folders']) { if ($e.ContainsKey('folderUri')) { $uris += [string]$e['folderUri'] } } }
            if ($d.ContainsKey('windowsState')) {
                $ws = $d['windowsState']
                if ($ws.ContainsKey('lastActiveWindow') -and $ws['lastActiveWindow'].ContainsKey('folder')) { $uris += [string]$ws['lastActiveWindow']['folder'] }
                if ($ws.ContainsKey('openedWindows')) { foreach ($w in $ws['openedWindows']) { if ($w.ContainsKey('folder')) { $uris += [string]$w['folder'] } } }
            }
            foreach ($u in $uris) {
                if ([string]$u -match '^file:///(.+)$') { $found += [pscustomobject]@{ Path = ([uri]::UnescapeDataString($Matches[1]) -replace '/', '\'); Source = $(if ($app -eq 'Code') { 'VS Code' } else { $app }) } }
            }
        } catch { Write-AppLog "could not read Claude Code workspace storage: $_" }
    }
    $found
}

# Folders that look like a place people keep projects: parents of projects your tools opened, plus common names,
# ranked by how many projects/repositories they hold.
function Find-ProjectRootCandidates {
    $h = $env:USERPROFILE
    $byPath = @{}
    function Add-Cand($path) { if (-not $byPath.ContainsKey($path)) { $byPath[$path] = [pscustomobject]@{ Path = $path; Folders = 0; Repos = 0; Opened = 0; Sources = @() } }; $byPath[$path] }
    # 1. Parents of the projects Claude Code / VS Code know about.
    $seen = @{}
    foreach ($t in @(Get-ToolProjectPaths)) {
        $p = ([string]$t.Path).TrimEnd('\')
        if ($p.Length -le 3 -or $p -ieq $h -or $h -like "$p\*") { continue }                 # drive root, home folder, or a parent of home
        if (-not (Test-Path -LiteralPath $p -PathType Container)) { continue }
        $parent = Split-Path -Parent $p
        if (-not $parent -or $parent.Length -le 3 -or $parent -ieq $h -or $h -like "$parent\*") { continue }
        if ($parent -like "$h\AppData*" -or $parent -like "$h\.*") { continue }                             # tool internals, not projects
        $c = Add-Cand $parent
        if (-not $seen.ContainsKey($p.ToLowerInvariant())) { $seen[$p.ToLowerInvariant()] = $true; $c.Opened++ }
        if ($c.Sources -notcontains $t.Source) { $c.Sources += $t.Source }
    }
    # 2. Folders with common names.
    $names = 'code', 'repos', 'source\repos', 'src', 'dev', 'projects', 'git', 'workspace', 'Documents\GitHub', 'Documents\Projects', 'Documents\Code', 'GitHub'
    $paths = @(); foreach ($n in $names) { $paths += (Join-Path $h $n) }
    foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
        if ($d.DriveType -eq 'Fixed' -and $d.IsReady) { foreach ($n in 'code', 'repos', 'src', 'dev', 'projects', 'git') { $paths += (Join-Path $d.Name $n) } }
    }
    foreach ($p in ($paths | Select-Object -Unique)) { if (Test-Path -LiteralPath $p -PathType Container) { [void](Add-Cand $p) } }
    # 3. Count what is inside each candidate; drop the empty ones.
    $out = @()
    foreach ($c in $byPath.Values) {
        $subs = @(Get-ChildItem -LiteralPath $c.Path -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '.*' })
        if (-not $subs.Count) { continue }
        if ($c.Opened -eq 1 -and $subs.Count -lt 3) { continue }                                          # a lone one-off, not a projects folder
        $c.Folders = $subs.Count
        $c.Repos = @($subs | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') }).Count
        $out += $c
    }
    @($out | Sort-Object @{ Expression = 'Opened'; Descending = $true }, @{ Expression = 'Repos'; Descending = $true }, @{ Expression = 'Folders'; Descending = $true } | Select-Object -First 8)
}

# Writes one key into the user's config.json (creating it from the example file if needed). No-op under -DryRun.
function Set-ConfigValue([string]$Key, $Value) {
    if ($DryRun) { return }
    try {
        New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
        $f = Join-Path $ConfigDir 'config.json'
        $ex = Join-Path $PSScriptRoot 'config.example.json'
        if (-not (Test-Path -LiteralPath $f) -and (Test-Path -LiteralPath $ex)) { Copy-Item -LiteralPath $ex -Destination $f }
        $o = $null
        if (Test-Path -LiteralPath $f) { $o = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json }
        if (-not $o) { $o = [pscustomobject]@{} }
        if ($o.PSObject.Properties[$Key]) { $o.$Key = $Value } else { $o | Add-Member -NotePropertyName $Key -NotePropertyValue $Value }
        ($o | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $f -Encoding UTF8
    } catch { Write-Warning "Could not save $Key to config.json: $_" }
}

# Writes the chosen project folders to config.json: "roots" (the list) and "root" (the first, so older versions still work).
function Set-ProjectRoots([string[]]$Paths) {
    $Paths = @($Paths | Where-Object { $_ })
    if (-not $Paths.Count) { return }
    Set-ConfigValue 'root' $Paths[0]
    Set-ConfigValue 'roots' $Paths
}

# "Where are your projects?" dialog. Returns the checked folders (an array; empty on Cancel). Several folders can be used at once.
# Nothing is scanned unless the user asks: $Scan is a scriptblock returning candidate folders, run only when "Look for likely folders"
# is clicked. $Current are the folders already in use (listed and checked first).
function Show-RootDialog([scriptblock]$Scan, [string]$Message, [string[]]$Current = @()) {
    Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing
    $dlg = New-ThemedForm
    $dlg.Text = "${AppName}: where are your projects?"; $dlg.ClientSize = New-Object System.Drawing.Size(560, 392)
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.StartPosition = 'CenterScreen'
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Location = New-Object System.Drawing.Point(12, 10); $lbl.Size = New-Object System.Drawing.Size(470, 64)
    $logo = Get-ArtImage 'app.png'
    if ($logo) { $pm = New-Object System.Windows.Forms.PictureBox; $pm.Image = $logo; $pm.SizeMode = 'Zoom'; $pm.Location = New-Object System.Drawing.Point(490, 8); $pm.Size = New-Object System.Drawing.Size(58, 58); $dlg.Controls.Add($pm) }
    $lbl.Text = "$Message`n`n$AppName lists the subfolders of each folder you check as your projects. Check one or more folders."
    $how = New-Object System.Windows.Forms.Label
    $how.Location = New-Object System.Drawing.Point(12, 80); $how.Size = New-Object System.Drawing.Size(536, 112)
    $how.ForeColor = [System.Drawing.SystemColors]::GrayText
    $how.Text = "Browse to folders yourself, or let $AppName suggest some. Suggesting is optional and only happens if you click the button. It reads, on this computer only:`n  - the project list in Claude Code's settings file (~\.claude.json)`n  - the recent-folders list kept by VS Code (also Insiders, VSCodium, Cursor, Windsurf)`n  - whether folders named code, repos, src, dev, projects or git exist`nIt only looks at folder names; nothing is changed, saved or sent anywhere."
    $lst = New-Object System.Windows.Forms.CheckedListBox
    $lst.CheckOnClick = $true; $lst.HorizontalScrollbar = $true
    $lst.Location = New-Object System.Drawing.Point(12, 200); $lst.Size = New-Object System.Drawing.Size(536, 110)
    $status = New-Object System.Windows.Forms.Label
    $status.Location = New-Object System.Drawing.Point(12, 316); $status.Size = New-Object System.Drawing.Size(536, 18)
    $paths = New-Object System.Collections.ArrayList
    $look = New-Object System.Windows.Forms.Button; $look.Text = 'Look for likely folders'; $look.Location = New-Object System.Drawing.Point(12, 350); $look.Size = New-Object System.Drawing.Size(150, 28)
    $browse = New-Object System.Windows.Forms.Button; $browse.Text = 'Browse...'; $browse.Location = New-Object System.Drawing.Point(172, 350); $browse.Size = New-Object System.Drawing.Size(100, 28)
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Use checked folders'; $ok.Location = New-Object System.Drawing.Point(298, 350); $ok.Size = New-Object System.Drawing.Size(150, 28)
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(458, 350); $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $ok.Enabled = $false
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
    $dlg.Controls.AddRange(@($lbl, $how, $lst, $status, $look, $browse, $ok, $cancel))
    $tip = New-ThemedToolTip
    $tip.SetToolTip($look, 'Optional. Suggest folders based on the project lists of Claude Code and VS Code and on common folder names. Reads folder names only, on this computer.')
    $tip.SetToolTip($lst, 'Check every folder whose subfolders are your projects. Folders already in use are listed first; uncheck one to stop using it.')
    $tip.SetToolTip($browse, 'Add any folder. Each of its subfolders becomes a project in the list.')
    $tip.SetToolTip($ok, 'Remember the checked folders (saved as "roots" in config.json) and open the picker.')
    $tip.SetToolTip($cancel, 'Close without choosing. You will be asked again next time.')
    # Add an entry (skipping duplicates); returns its index.
    $addItem = {
        param($path, $text, $checked)
        $idx = -1
        for ($k = 0; $k -lt $paths.Count; $k++) { if ([string]$paths[$k] -ieq $path) { $idx = $k; break } }
        if ($idx -lt 0) { [void]$paths.Add($path); $idx = $lst.Items.Add($text) }
        if ($checked) { $lst.SetItemChecked($idx, $true) }
        $idx
    }.GetNewClosure()
    foreach ($c in @($Current)) { if ($c) { [void](& $addItem $c $c $true) } }
    $refreshOk = { $ok.Enabled = ($lst.CheckedItems.Count -gt 0) }.GetNewClosure()
    $lst.Add_ItemCheck({ param($s, $e) $n = $lst.CheckedItems.Count; if ($e.NewValue -eq 'Checked') { $n++ } else { $n-- }; $ok.Enabled = ($n -gt 0) }.GetNewClosure())
    & $refreshOk
    $look.Add_Click({
        $look.Enabled = $false; $status.Text = 'Looking...'; $dlg.Update()
        $cands = @(); try { $cands = @(& $Scan) } catch { }
        $first = $true
        foreach ($c in $cands) {
            $desc = "$($c.Folders) folders"; if ($c.Repos) { $desc = "$($c.Repos) git repositories, $($c.Folders) folders" }
            if ($c.Opened) { $desc = "$($c.Opened) opened in $(@($c.Sources) -join ' / '); $desc" }
            [void](& $addItem $c.Path "$($c.Path)   ($desc)" ($first -and -not @($Current).Count)); $first = $false
        }
        if ($cands.Count) { $status.Text = 'Check the folders to use, or use Browse. (Each suggestion says where it came from.)' }
        else { $status.Text = 'No likely folders found. Use Browse to pick yours.' }
    }.GetNewClosure())
    $browse.Add_Click({
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Choose a folder that contains your project folders'
        if ($fb.ShowDialog($dlg) -eq [System.Windows.Forms.DialogResult]::OK) { [void](& $addItem $fb.SelectedPath $fb.SelectedPath $true) }
    }.GetNewClosure())
    $res = $dlg.ShowDialog()
    $out = @()
    if ($res -eq [System.Windows.Forms.DialogResult]::OK) { foreach ($idx in $lst.CheckedIndices) { $out += [string]$paths[$idx] } }
    $dlg.Dispose()
    if ($logo) { $logo.Dispose() }
    $out
}

# ---------------------------------------------------------------- taskbar identity
# Give the picker its own taskbar identity (AppUserModelID) so its taskbar button shows the app icon instead of the PowerShell one, and a shortcut
# pinned to the taskbar (Install-Shortcut.ps1 -StartMenu, then right-click > Pin to taskbar) owns the running window. Install-Shortcut.ps1 stamps the
# same id on its shortcuts: keep the formula in both files in step.
if ($Picker -eq 'Forms' -and -not ($List -or $CleanupScan -or $RemoteScan -or $All -or $Cascade -or $Focus -or $CheckUpdate -or $DryRun -or $Project.Count)) {
    try { Initialize-WinApi; [void][WoWin]::SetCurrentProcessExplicitAppUserModelID(($AppName -replace '[^A-Za-z0-9]', '') + '.Picker') } catch { Write-AppLog "Could not set the taskbar identity: $_" }
}

# ---------------------------------------------------------------- one picker at a time
# Starting the picker (desktop or taskbar shortcut) while one is already open raises that one instead of opening a second, so a picker lost behind other
# windows is found again. Only a plain launch counts: command-line switches (-Project, -Filter, -Root ...) and other settings folders (WORKSPACE_APP_CONFIG) are separate.
if ($Picker -eq 'Forms' -and -not ($List -or $CleanupScan -or $RemoteScan -or $All -or $Cascade -or $Focus -or $CheckUpdate -or $DryRun -or $Project.Count) -and
    -not ($PSBoundParameters.ContainsKey('Root') -or $PSBoundParameters.ContainsKey('Top') -or $PSBoundParameters.ContainsKey('Filter') -or $PSBoundParameters.ContainsKey('Ignore') -or $PSBoundParameters.ContainsKey('Window'))) {
    try {
        $sha = [System.Security.Cryptography.SHA1]::Create()
        $hash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($ConfigDir.TrimEnd('\').ToLowerInvariant())) | Select-Object -First 6 | ForEach-Object { $_.ToString('x2') })
        $script:InstanceMutex = New-Object System.Threading.Mutex($false, "Local\WorkspaceWranglerPicker-$hash")
        $got = $false
        # After a restart (update, Projects folders...) the old picker is still closing: wait for it rather than raise it.
        $waitMs = 0; if ($Restarted) { $waitMs = 20000 }
        try { $got = $script:InstanceMutex.WaitOne($waitMs) } catch [System.Threading.AbandonedMutexException] { $got = $true }   # the previous one crashed: we own it now
        if (-not $got) {
            Initialize-WinApi
            $hit = $null
            for ($i = 0; $i -lt 12 -and -not $hit; $i++) {   # a picker that is still starting has no window yet: give it a few seconds
                $wins = @([WoWin]::FindForms($AppName, $PID) | ForEach-Object { $p = $_ -split '\|', 2; [pscustomobject]@{ Handle = [int64]$p[0]; Title = $p[1] } })
                $hit = @($wins | Where-Object { $_.Title -match ' v\d' }) + @($wins) | Select-Object -First 1   # the picker itself before any dialog of it
                if (-not $hit) { Start-Sleep -Milliseconds 400 }
            }
            if ($hit) {
                $h = [IntPtr]$hit.Handle
                if ([WoWin]::IsIconic($h)) { [void][WoWin]::ShowWindow($h, 9) }
                [WoWin]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero); [WoWin]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)   # a tap of Alt lets SetForegroundWindow succeed
                [void][WoWin]::SetForegroundWindow($h)
                exit 0
            }
            Write-AppLog "Another picker holds the lock but shows no window; starting anyway."
        }
    } catch { Write-AppLog "Single-instance check failed, starting anyway: $_" }
}

# ---------------------------------------------------------------- discover
# First run (or moved/empty project folders): ask where the projects are instead of failing silently. Picker only; the command-line switches never prompt.
if (-not $PSBoundParameters.ContainsKey('Root') -and $Picker -eq 'Forms' -and -not ($List -or $CleanupScan -or $RemoteScan -or $All -or $Cascade -or $Focus -or $CheckUpdate -or $Project.Count)) {
    $why = ''
    if ($firstRun) { $why = "Welcome! Before the first launch, tell $AppName where your projects live." }
    $okRoots = @($Roots | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
    $hasFolders = ($ExtraProjects | Where-Object { Test-Path -LiteralPath $_ -PathType Container }).Count -gt 0
    foreach ($r in $okRoots) { if (@(Get-ChildItem -LiteralPath $r -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '.*' }).Count) { $hasFolders = $true; break } }
    if (-not $Roots.Count) { $why = 'No projects folder is set yet.' }
    elseif (-not $okRoots.Count) { $why = "The projects folder$(if ($Roots.Count -gt 1) { 's' }) $(($Roots | ForEach-Object { '"' + $_ + '"' }) -join ', ') do$(if ($Roots.Count -eq 1) { 'es' }) not exist on this computer." }
    elseif (-not $hasFolders) { $why = 'The projects folders have no folders in them.' }
    if ($why) {
        Initialize-Theme ([string]$cfg.theme) ([int]$cfg.zoom)
        $picks = @(Show-RootDialog { @(Find-ProjectRootCandidates) } $why $okRoots)
        if (-not $picks.Count) { exit 0 }
        $Roots = $picks; Set-ProjectRoots $picks
    }
}
$Roots = @($Roots | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
if (-not $Roots.Count -and -not @($ExtraProjects | Where-Object { Test-Path -LiteralPath $_ -PathType Container }).Count) { Write-Warning "No projects folder found. Set `"root`" or `"roots`" in config.json (or pass -Root <folder>)."; exit 1 }

if ($Picker -eq 'Forms' -and -not $List -and -not $All -and $Project.Count -eq 0 -and -not $DryRun) { Show-Splash }
# Every subfolder of every project folder, plus the individual "projects" folders, de-duplicated by path. When two projects share a
# folder name, later ones are labelled "name (parentfolder)" so tab titles, presets and saved layouts (all keyed by name) stay unique.
function Get-ProjectDirs {
    $found = @()
    $seenPaths = @{}; $seenNames = @{}
    $candidates = @()
    foreach ($r in $Roots) { foreach ($d in @(Get-ChildItem -LiteralPath $r -Directory -Force -ErrorAction SilentlyContinue)) { $candidates += $d.FullName } }
    foreach ($p in $ExtraProjects) { if (Test-Path -LiteralPath $p -PathType Container) { $candidates += (Resolve-Path -LiteralPath $p).ProviderPath } }
    foreach ($c in $candidates) {
        $full = $c.TrimEnd('\')
        $leaf = Split-Path -Leaf $full
        if (-not $leaf -or $leaf -like '.*' -or $leaf -like '*.restoring' -or $Ignore -contains $leaf) { continue }   # *.restoring = an unfinished archive restore
        $key = $full.ToLowerInvariant()
        if ($seenPaths.ContainsKey($key)) { continue }
        $seenPaths[$key] = $true
        $name = $leaf
        if ($seenNames.ContainsKey($name.ToLowerInvariant())) {
            $name = "$leaf ($(Split-Path -Leaf (Split-Path -Parent $full)))"
            $n = 2; while ($seenNames.ContainsKey($name.ToLowerInvariant())) { $name = "$leaf ($(Split-Path -Leaf (Split-Path -Parent $full)) $n)"; $n++ }
        }
        $seenNames[$name.ToLowerInvariant()] = $true
        $found += [pscustomobject]@{ Name = $name; FullName = $full }
    }
    $found
}
Add-StartupMark 'setup and single-instance check'
Initialize-LaCache $script:LaCachePath
$dirs = @(Get-ProjectDirs)
Add-StartupMark ('find project folders (' + $dirs.Count + ')')

function New-Row($d, [bool]$Scan, [bool]$Git, $Facts) {
    $la = $null; $gi = $null
    if ($Facts -and $Facts.ContainsKey($d.FullName)) { $la = $Facts[$d.FullName].La; $gi = $Facts[$d.FullName].Gi }   # computed in parallel
    else {
        if ($Scan) { $la = Get-LastActive $d.FullName }
        if ($Git) { $gi = Get-GitInfo $d.FullName }
    }
    $hasGit = Test-Path -LiteralPath (Join-Path $d.FullName '.git')
    $row = [pscustomobject]@{
        Name = $d.Name; Path = $d.FullName
        LastActiveDt = $la
        Relative   = $(if ($la) { Format-Relative $la } else { '' })
        LastActive = $(if ($la) { $la.ToString('yyyy-MM-dd HH:mm') } else { '' })
        IsGit = $hasGit
        RemoteUrl = $(if ($gi) { $gi.RemoteUrl } else { $null })
        Branch = $(if ($gi) { $gi.Branch } else { $null })
        Dirty  = $(if ($gi) { $gi.Dirty } else { $null })
        OriginHead = $(if ($gi) { $gi.OriginHead } else { '' })
        HasUpstream = $(if ($gi) { [bool]$gi.HasUpstream } else { $false }); Ahead = $(if ($gi) { $gi.Ahead } else { $null })   # vs the upstream as last fetched
        BranchHint = ''
        HasHistory = (Test-ClaudeHistory $d.FullName)
        HasPreset = [bool](Get-Preset $d.Name)
        CostUsd = $null; CostText = ''; CostTip = ''
    }
    $row.BranchHint = Get-BranchNameHint ([string]$row.Branch) ([string]$row.OriginHead)
    Set-RowCost $row
    $row
}

# Fast path: -Project names given -> no scan, no git info needed.
if ($Project.Count -gt 0 -and -not $List -and -not $CleanupScan) {
    $selected = @()
    foreach ($want in $Project) {
        $m = $dirs | Where-Object { $_.Name -ieq $want -or $_.FullName -ieq $want } | Select-Object -First 1
        if (-not $m -and (Test-Path -LiteralPath $want -PathType Container)) { $m = Get-Item -LiteralPath $want }
        if ($m) { $selected += (New-Row $m $false $false) } else { Write-Warning "Project not found: $want" }
    }
    if ($selected.Count -eq 0) { exit 1 }
    Invoke-Launch $selected ([bool]$Fresh) $false
    return
}

# Project cost is opt-in (config showCost). The ledger and prices are loaded once here; rows read from them.
$script:CostOn = ($cfg.showCost -eq $true)
$script:CostLedger = $null; $script:Prices = $null
if ($script:CostOn) { $script:CostLedger = Read-CostLedger; $script:Prices = Get-ModelPrices }
$needGit = [bool]$cfg.gitInfo -and ($List -or $CleanupScan -or $RemoteScan -or ($Picker -eq 'Forms' -and -not $All))
# -List has no window to refresh in the background, so scan session files for cost right here (picker starts use the ledger, then refresh in the background).
if ($script:CostOn -and $List) {
    $known = @{}; foreach ($e in $script:CostLedger.files.GetEnumerator()) { $known[$e.Key] = [string]$e.Value.sig }
    foreach ($d in $dirs) {
        $cd = Join-Path (Join-Path $env:USERPROFILE '.claude\projects') ($d.FullName -replace '[^A-Za-z0-9]', '-')
        if (Test-Path -LiteralPath $cd) { try { Merge-CostScan $script:CostLedger (Get-ProjectCostScan $cd $known) } catch { Write-AppLog "cost scan of a project failed: $_" } }
    }
    Save-CostLedger $script:CostLedger
}
$facts = Get-ProjectFacts $dirs $true $needGit
Add-StartupMark ('git state and last activity (' + $dirs.Count + ' projects)')
$rows = @($dirs | ForEach-Object { New-Row $_ $true $needGit $facts } | Sort-Object LastActiveDt -Descending)
if ($Filter) { $rows = @($rows | Where-Object { $_.Name -like "*$Filter*" -or $_.Path -like "*$Filter*" }) }
if ($Project.Count -gt 0) { $rows = @($rows | Where-Object { $Project -contains $_.Name -or $Project -contains $_.Path }) }
if ($Top -gt 0 -and -not $All) { $rows = @($rows | Select-Object -First $Top) }
$rootGiven = $PSBoundParameters.ContainsKey('Root')
$rescanAllowed = -not $Filter -and $Top -le 0 -and $Project.Count -eq 0   # Refresh may add/remove folders only when the list was not narrowed by switches
$rows = [System.Collections.ArrayList]@($rows)   # a growing list: Refresh adds new project folders and drops vanished ones

if ($List) {
    $running = @(Get-RunningNames)
    $stMap = @{}; if ($script:StatusOn) { $stMap = Get-ClaudeStatusMap }
    $out = @($rows | ForEach-Object {
        $n = $_.Name
        $stk = ([string]$_.Path).TrimEnd('\').ToLowerInvariant()
        [pscustomobject]@{
            name = $_.Name; path = $_.Path
            lastActive = $(if ($_.LastActiveDt) { $_.LastActiveDt.ToString('o') } else { $null })
            isGit = $_.IsGit; branch = $_.Branch; dirty = $_.Dirty; remoteUrl = $_.RemoteUrl
            running = [bool]($running | Where-Object { $_ -ieq $n })
            hasClaudeHistory = $_.HasHistory; hasPreset = $_.HasPreset; costUsd = $_.CostUsd   # costUsd is null unless showCost is on
            claudeStatus = $(if ($stMap.ContainsKey($stk)) { $stMap[$stk].State } else { $null })   # started | working | waiting | done | ended (raw hook state); null unless showStatus is on
        } })
    ConvertTo-Json -InputObject $out -Depth 3
    return
}

# Scriptblocks the cleanup window calls (it runs in closures, which cannot see the script's functions).
$script:RemoteFn = @{
    Available = [bool](Get-Command gh -ErrorAction SilentlyContinue)
    Start = { param($items) Start-RemoteAudit @($items) }
    Receive = { param($t) Receive-RemoteAudit $t }
    Stop = { param($t) Stop-RemoteAudit $t }
    WebUrl = { param($u) ConvertTo-RemoteWebUrl ([string]$u) }
    Open = { param($u) if ([string]$u -match '^https://') { Start-Process ([string]$u) } }
}
$script:CleanupFn = @{
    SaveIdleDays = { param($d) $cfg.archiveIdleDays = [int]$d; Set-ConfigValue 'archiveIdleDays' ([int]$d) }
    SaveDays = { param($d) $cfg.cleanupDays = [int]$d; Set-ConfigValue 'cleanupDays' ([int]$d) }
    Candidate = { param($r, $d, $o) Test-CleanupCandidate $r ([int]$d) @($o) }
    Args = { param($r, $o) New-CleanupArgs $r $o }
    StartAnalysis = { param($items, $n) Start-CleanupAnalysis $items ([int]$n) }
    Receive = { param($t) Receive-CleanupAnalysis $t }
    Stop = { param($t) Stop-CleanupAnalysis $t }
    Delete = { param($p) Start-CleanupDelete ([string]$p) }
    Log = { param($m) Write-AppLog ([string]$m) }
    Preview = { param($a) Get-CleanupPreviewText $a }
    Confirm = { param($o, $t, $f, $par, $dry) Show-CleanupConfirmDialog $o $t $f ([int]$par) ([bool]$dry) }
    ShowText = { param($o, $title, $text) Show-TextDialog $o ([string]$title) ([string]$text) }
    Running = { @(Get-RunningNames) }
    Ask = { param($o, $title, $text) [System.Windows.Forms.MessageBox]::Show($o, [string]$text, [string]$title, 'YesNo', 'Question') -eq [System.Windows.Forms.DialogResult]::Yes }
    Say = { param($o, $title, $text) [void][System.Windows.Forms.MessageBox]::Show($o, [string]$text, [string]$title, 'OK', 'Information') }
    ArchiveStart = { param($p, $zip, $size, $note) Start-ArchiveJob ([string]$p) ([string]$zip) ([long]$size) ([string]$note) }
    ArchiveNote = { param($a, $zip)
        "Archive made by $AppName on $((Get-Date).ToString('yyyy-MM-dd HH:mm')).`r`nOriginal folder: $($a.Path)`r`nRemote: $(if ($a.Remote) { $a.Remote } else { '(none)' })`r`nFiles: $($a.FileCount), size before zipping: $(Format-Bytes $a.SizeBytes)`r`nLinks (junctions/symlinks) inside were not stored.`r`n`r`nTo put it back:`r`n  $(Get-ArchiveRestoreCommand $zip $a.Path)`r`n" }
    ArchiveFolder = { param($owner, $change)
        $d = [string]$cfg.archiveFolder   # empty = the default: a zip next to its project (in the folder that holds it)
        if ($d -and -not (Test-Path -LiteralPath $d)) { $d = '' }
        if ($change) {
            $fb = New-Object System.Windows.Forms.FolderBrowserDialog; $fb.Description = 'Choose where all zip files go from now on (remembered as archiveFolder in config.json; clear it to go back to a zip next to each project). Pick a folder outside your home folder (another drive or a share) if the point is to free quota.'; $fb.ShowNewFolderButton = $true
            if ($d -and (Test-Path -LiteralPath $d)) { $fb.SelectedPath = $d }
            if ($fb.ShowDialog($owner) -ne [System.Windows.Forms.DialogResult]::OK) { return $null }
            $d = $fb.SelectedPath; $cfg.archiveFolder = $d; Set-ConfigValue 'archiveFolder' $d
        }
        $d
    }
    WebUrl = { param($u) ConvertTo-RemoteWebUrl ([string]$u) }
}

# -CleanupScan: what the Free up space window would show, as JSON, without a window. Read-only: it asks each remote (git ls-remote) and measures, deletes nothing.
if ($CleanupScan) {
    $open = @(Get-RunningNames)
    $days = [int]$cfg.cleanupDays
    $pick = @($rows | Where-Object { Test-CleanupCandidate $_ $days $open })
    if ($Filter -or $Project.Count) { $pick = @($rows) }   # asked for specific projects: assess them whatever their age or state
    $idx = Get-ClaudeRefIndex @($rows | ForEach-Object { [string]$_.Path })
    $o = @{ Parents = @($Roots); Folders = @($ExtraProjects); AppPaths = @($PSScriptRoot, $ConfigDir); Open = $open; RefIndex = $idx; Online = $true; Measure = $true; Fetch = $false }
    $task = Start-CleanupAnalysis @($pick | ForEach-Object { @{ Key = [string]$_.Path; Args = (New-CleanupArgs $_ $o) } }) 4
    $done = @{}
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $task.AllDone -and $clock.Elapsed.TotalMinutes -lt 20) { foreach ($g in @(Receive-CleanupAnalysis $task)) { $done[$g.Key] = $g.Result }; Start-Sleep -Milliseconds 150 }
    foreach ($g in @(Receive-CleanupAnalysis $task)) { $done[$g.Key] = $g.Result }
    $out = @($pick | ForEach-Object {
        $a = $done[[string]$_.Path]; if (-not $a) { return }
        [pscustomobject]@{
            name = $_.Name; path = $_.Path; verdict = $a.Verdict; summary = $a.Summary
            lastUsed = $(if ($a.LastUsed) { ([datetime]$a.LastUsed).ToString('o') } else { $null }); sizeBytes = $a.SizeBytes; files = $a.FileCount
            remote = $a.Remote; archivable = [bool]$a.Archivable; rebuildableBytes = $a.RegenBytes; rebuildableFiles = $a.RegenFiles; blockers = @($a.Blockers); warnings = @($a.Warnings); deleteCommand = $a.DeleteCommand; restoreCommand = $a.CloneCommand
        } })
    ConvertTo-Json -InputObject @($out | Sort-Object lastUsed) -Depth 4
    return
}

# -RemoteScan: what the Remote audit window would show, as JSON, without a window. Read-only: it runs `gh pr list` / `gh issue list` for each GitHub remote.
if ($RemoteScan) {
    $pick = @($rows | Where-Object { $_.RemoteUrl })
    $task = Start-RemoteAudit @($pick | ForEach-Object { @{ Key = [string]$_.Path; RemoteUrl = [string]$_.RemoteUrl } }) 4
    $done = @{}
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $task.AllDone -and $clock.Elapsed.TotalMinutes -lt 10) { foreach ($g in @(Receive-RemoteAudit $task)) { $done[$g.Key] = $g.Result }; Start-Sleep -Milliseconds 150 }
    foreach ($g in @(Receive-RemoteAudit $task)) { $done[$g.Key] = $g.Result }
    Stop-RemoteAudit $task
    $out = @($pick | ForEach-Object {
        $a = $done[[string]$_.Path]; if (-not $a) { return }
        [pscustomobject]@{
            name = $_.Name; path = $_.Path; repo = $a.Repo; verdict = (Get-RemoteAuditVerdict $a); error = $a.Error
            openPRs = $a.OpenPRs; openIssues = $a.OpenIssues; reviewRequested = $a.ReviewRequested; myPRsToFix = $a.MyPRsToFix; assignedIssues = $a.AssignedIssues
            oldestDays = $a.OldestDays; unpushed = $_.Ahead; dirty = $_.Dirty
            items = @($a.Items | Where-Object { $_.Attention } | ForEach-Object { [pscustomobject]@{ kind = $_.Kind; number = $_.Number; title = $_.Title; why = $_.Why; url = $_.Url } })
        } })
    ConvertTo-Json -InputObject @($out | Sort-Object @{ Expression = { switch ($_.verdict) { 'Needs attention' { 0 } 'Open items' { 1 } 'Quiet' { 2 } default { 3 } } } }, name) -Depth 5
    return
}

if ($All) {
    $n = 15; if ($Top -gt 0) { $n = $Top }
    Invoke-Launch @($rows | Select-Object -First $n) ([bool]$Fresh) $false
} elseif ($Picker -eq 'Grid') {
    $picked = @($rows | Select-Object Name, Relative, LastActive, Branch, Path |
        Out-GridView -Title "${AppName}: select projects (Ctrl/Shift for multiple)" -PassThru)
    $sel = @($rows | Where-Object { $picked.Path -contains $_.Path })
    if ($sel.Count -gt 0) { Invoke-Launch $sel ([bool]$Fresh) $true }
} else {
    # Callbacks stay as scriptblocks defined HERE so they keep script scope when invoked from WinForms closures.
    $onLaunch = {
        param($paths, $fresh, $force, $mode, $session, $extra)
        $sel = @($rows | Where-Object { $paths -contains $_.Path })
        if (-not $mode) { $mode = 'both' }
        if (-not $session) { $session = 'auto' }
        Invoke-Launch $sel ([bool]$fresh -or [bool]$Fresh) $true ([bool]$force) ([string]$mode) ([string]$session) ([string]$extra)
        if (-not $DryRun) { Save-State }
    }
    $onSwitch  = { param($name, $tab) if (-not $tab) { $tab = 'any' }; Switch-ToProject $name ([string]$tab) }
    $getRunning = { Get-RunningNames }
    $onSaveLayout = { Save-WindowLayout }
    $onArrange = { param($style, $ignoreSaved) Invoke-ArrangeOpen ([string]$style) ([bool]$ignoreSaved) }
    $onGitOp = { param($op, $row, $form, $preset) try { Invoke-PickerGitOp ([string]$op) $row $form ([string]$preset) } catch { Write-AppLog "git $op crashed: $_ $($_.ScriptStackTrace)"; throw } }
    $onCascade = { param($self) Invoke-CascadeFront ([int64]$self) }
    $actions = @{ CanRescan = ($rescanAllowed -and -not $rootGiven); ArchivesStart = {
        $body = 'param($folders)' + "`n" + "function Get-ArchiveZips {`n" + (Get-Item 'function:Get-ArchiveZips').ScriptBlock.ToString() + "`n}`n" + '@{ Archives = @(Get-ArchiveZips $folders) }'
        $ps = [powershell]::Create(); [void]$ps.AddScript($body).AddArgument([string[]]@(Get-ArchiveSearchFolders))
        @{ PS = $ps; Handle = $ps.BeginInvoke() }
    }; ArchivesDone = { param($task) try { $out = @($task.PS.EndInvoke($task.Handle)) } finally { $task.PS.Dispose() }; if ($out.Count -and $out[-1] -is [hashtable]) { @(ConvertTo-ArchivedRows $out[-1].Archives) } else { @() } }; RemoveArchive = { param($z) Remove-ArchiveZip ([string]$z) }; Log = { param($m) Write-AppLog ([string]$m) }; RestoreStart = { param($z, $d, $t, $n) Start-RestoreJob ([string]$z) ([string]$d) ([string]$t) ([long]$n) }; Reloaded = { $state.select = @(); if (-not $DryRun) { Save-State }; $script:presets = @(); if (Test-Path -LiteralPath $presetFile) { try { foreach ($x in (Get-Content -LiteralPath $presetFile -Raw | ConvertFrom-Json)) { if ($x) { $script:presets += $x } } } catch { } } }; GetLast = { @($state.last) }; StartupShown = { Add-StartupMark 'build window'; Write-StartupLog }; RemoteAudit = { param($owner, $pick) Show-RemoteAuditDialog $owner $pick $script:RemoteFn }; Diagnostics = { [System.Windows.Forms.Clipboard]::SetText((Get-DiagnosticsText)) }; OpenLog = { $lf = Join-Path $ConfigDir 'app.log'; if (-not (Test-Path -LiteralPath $lf)) { Set-Content -LiteralPath $lf -Value '' }; Start-Process -FilePath $lf }; StatusOn = $script:StatusOn; StatusNotify = ($cfg.statusNotify -ne $false); GetStatus = { Get-ClaudeStatusMap }; SetStatus = { param($v) Set-ConfigValue 'showStatus' ([bool]$v) }; SetStatusNotify = { param($v) Set-ConfigValue 'statusNotify' ([bool]$v) }; ForegroundTitle = { Initialize-WinApi; [WoWin]::Title([WoWin]::GetForegroundWindow()) }; CostOn = $script:CostOn; HistoryAsk = (-not $state.historyAsked -and -not $DryRun); HistoryNeeded = { $h = Get-ClaudeDataHealth; ($null -eq $h.Retention -or $h.Retention -lt 90) }; HistoryDone = { param($answer) $state.historyAsked = ((Get-Date).ToString('o') + ' ' + [string]$answer); Save-State }; SetRetention = { Set-ClaudeRetention 90 }; SetCost = { param($v) Set-ConfigValue 'showCost' ([bool]$v) }; SetTheme = { param($v) Set-ConfigValue 'theme' ([string]$v) }; SetZoom = { param($v) Set-ConfigValue 'zoom' ([int]$v) }; GetHidden = { @($script:Ignore | Where-Object { $_ }) }; SetHidden = { param($names) $script:Ignore = @($names | Where-Object { $_ }); Set-ConfigValue 'ignore' @($script:Ignore); $script:Ignore }; HideFolders = { param($names) $cur = @($script:Ignore | Where-Object { $_ }); foreach ($n in $names) { if ($cur -notcontains [string]$n) { $cur += [string]$n } }; $script:Ignore = $cur; Set-ConfigValue 'ignore' @($cur); $cur }; Health = { param($owner) Show-DataHealthDialog $owner }; ShowText = { param($owner, $title, $text) Show-TextDialog $owner ([string]$title) ([string]$text) }; Bytes = { param($b) Format-Bytes ([double]$b) }; CleanupDays = [int]$cfg.cleanupDays; IsCandidate = { param($r, $d, $o) Test-CleanupCandidate $r ([int]$d) @($o) }; Cleanup = { param($owner, $pick, $mode, $open) Invoke-PickerCleanup $owner $pick ([string]$mode) @($open) }; About = { param($owner) Show-AboutDialog $owner }; LaunchOptions = { param($row, $owner) Invoke-PickerLaunchOptions $row $owner }; NewProject = { param($owner) Invoke-PickerNewProject $owner }; RenameProject = { param($row, $owner) Invoke-PickerRenameProject $row $owner }; ChooseRoot = { $p = @(Show-RootDialog { @(Find-ProjectRootCandidates) } 'Choose the folders that hold your projects.' @($Roots)); if ($p.Count) { Set-ProjectRoots $p; if (-not $rootGiven) { $script:Roots = @($p) } }; [bool]$p.Count } }
    $onIde = { param($paths) Invoke-OpenIde ([string[]]$paths) }
    # Refresh support: rescan the project folders (new/removed projects), then start Get-ProjectFacts for every project in a background
    # runspace and apply the finished result to the rows in place.
    $onFactsStart = {
        param([bool]$SkipFacts = $false)   # true on the refresh right after start: git state and last activity were just read, only cost and archives are new
        $script:RefreshDirs = @(Get-ProjectDirs)
        $fns = 'ConvertTo-RemoteWebUrl', 'Get-GitInfo', 'Get-GitFastInfo', 'Get-GitHeadSha', 'Get-LaCache', 'Initialize-LaCache', 'Save-LaCache', 'Get-LastActive', 'Get-ProjectFacts', 'Read-TranscriptUsage', 'Get-ProjectCostScan', 'Get-ArchiveZips'
        $defs = ($fns | ForEach-Object { "function $_ {`n" + (Get-Item "function:$_").ScriptBlock.ToString() + "`n}" }) -join "`n"
        $known = @{}; if ($script:CostOn) { foreach ($e in $script:CostLedger.files.GetEnumerator()) { $known[$e.Key] = [string]$e.Value.sig } }
        $body = 'param($paths, $noise, $maxFiles, $maxDepth, $git, $costOn, $known, $home2, $arcFolders, $skip)' + "`n" + '$NoiseDirs = $noise; $MaxScanFiles = $maxFiles; $MaxScanDepth = $maxDepth' + "`n" + $defs + "`n" +
            '$d = @($paths | ForEach-Object { [pscustomobject]@{ FullName = $_ } }); $facts = @{}; if (-not $skip) { $facts = Get-ProjectFacts $d $true $git }' + "`n" +
            '$cost = @{}; if ($costOn) { foreach ($p in $paths) { $enc = $p -replace ''[^A-Za-z0-9]'', ''-''; $dir = Join-Path $home2 (''.claude\projects\'' + $enc); if (Test-Path -LiteralPath $dir) { try { $cost[$enc] = Get-ProjectCostScan $dir $known } catch { } } } }' + "`n" +
            '$arch = @(); try { $arch = @(Get-ArchiveZips $arcFolders) } catch { }' + "`n" + '@{ Facts = $facts; Cost = $cost; Archives = $arch }'
        $ps = [powershell]::Create()
        [void]$ps.AddScript($body).AddArgument([string[]]@($script:RefreshDirs | ForEach-Object { $_.FullName })).AddArgument($NoiseDirs).AddArgument($MaxScanFiles).AddArgument($MaxScanDepth).AddArgument([bool]$needGit).AddArgument([bool]$script:CostOn).AddArgument($known).AddArgument([string]$env:USERPROFILE).AddArgument([string[]]@(Get-ArchiveSearchFolders)).AddArgument($SkipFacts)
        @{ PS = $ps; Handle = $ps.BeginInvoke() }
    }
    $onFactsDone = {
        param($task)
        try { $out = @($task.PS.EndInvoke($task.Handle)) } finally { $task.PS.Dispose() }
        if (-not $out.Count -or $out[-1] -isnot [hashtable]) { throw 'the background check returned nothing' }
        $res0 = $out[-1]; $f = $res0.Facts
        if ($script:CostOn -and $res0.Cost.Count) {
            foreach ($scan in $res0.Cost.Values) { Merge-CostScan $script:CostLedger $scan }
            Save-CostLedger $script:CostLedger
        }
        $added = 0; $removed = 0
        if ($rescanAllowed) {
            $cur = @($script:RefreshDirs)
            $curKeys = @{}; foreach ($d in $cur) { $curKeys[$d.FullName.ToLowerInvariant()] = $true }
            for ($i = $rows.Count - 1; $i -ge 0; $i--) { if (-not $curKeys.ContainsKey(([string]$rows[$i].Path).TrimEnd('\').ToLowerInvariant())) { $rows.RemoveAt($i); $removed++ } }
            $have = @{}; foreach ($r in $rows) { $have[([string]$r.Path).TrimEnd('\').ToLowerInvariant()] = $true }
            $names = @{}; foreach ($r in $rows) { $names[([string]$r.Name).ToLowerInvariant()] = $true }
            foreach ($d in $cur) {
                if ($have.ContainsKey($d.FullName.ToLowerInvariant())) { continue }
                # Keep names unique against the rows already listed (their names were fixed when the picker started).
                $leaf = Split-Path -Leaf $d.FullName; $nm = $leaf
                if ($names.ContainsKey($nm.ToLowerInvariant())) {
                    $par = Split-Path -Leaf (Split-Path -Parent $d.FullName); $nm = "$leaf ($par)"
                    $k = 2; while ($names.ContainsKey($nm.ToLowerInvariant())) { $nm = "$leaf ($par $k)"; $k++ }
                }
                $names[$nm.ToLowerInvariant()] = $true
                [void]$rows.Add((New-Row ([pscustomobject]@{ Name = $nm; FullName = $d.FullName }) $true $needGit $f)); $added++
            }
        }
        foreach ($r in $rows) {
            if (-not $f.ContainsKey($r.Path)) { continue }
            $la = $f[$r.Path].La; $gi = $f[$r.Path].Gi
            if ($la) { $r.LastActiveDt = $la; $r.Relative = Format-Relative $la; $r.LastActive = $la.ToString('yyyy-MM-dd HH:mm') }
            if ($gi) { $r.RemoteUrl = $gi.RemoteUrl; $r.Branch = $gi.Branch; $r.Dirty = $gi.Dirty; $r.OriginHead = $gi.OriginHead; $r.HasUpstream = [bool]$gi.HasUpstream; $r.Ahead = $gi.Ahead }
            $r.BranchHint = Get-BranchNameHint ([string]$r.Branch) ([string]$r.OriginHead)   # keep old values if a check failed
            $r.IsGit = Test-Path -LiteralPath (Join-Path $r.Path '.git')
            if (-not $r.IsGit) { $r.Branch = $null; $r.Dirty = $null; $r.RemoteUrl = $null }
            $r.HasHistory = Test-ClaudeHistory $r.Path
            $r.HasPreset = [bool](Get-Preset $r.Name)
        }
        foreach ($r in $rows) { Set-RowCost $r }
        # Zips this app made whose folder is gone (archives of folders that exist again are left out). They are display-only rows kept apart from $rows.
        $arch = @(ConvertTo-ArchivedRows $res0.Archives)
        @{ Added = $added; Removed = $removed; Skipped = (-not $rescanAllowed); Archived = $arch }
    }
    $update = @{
        Current = $AppVersion
        Start   = { param($force) Start-UpdateCheck ([bool]$force) }
        Done    = { param($task, $force) Complete-UpdateCheck $task ([bool]$force) }
        Cached  = { Get-UpdateInfo }
        Install = { param($info) Start-InstallUpdate $info }
        Skip    = { param($tag) $state.skipVersion = [string]$tag; if (-not $DryRun) { Save-State } }
        Restart = { Restart-App }
        Changelog = { Open-Changelog }
    }
    Initialize-Theme ([string]$cfg.theme) ([int]$cfg.zoom)
    Add-StartupMark 'theme compile'
    # Select once whatever New project asked for, then forget it (so a later restart doesn't select it again).
    $preselect = @($state.select)
    if ($preselect.Count) { $state.select = @(); if (-not $DryRun) { Save-State } }
    [void](Show-FormsPicker $rows $Filter $preselect $onLaunch $onSwitch $getRunning ([int]$cfg.refreshSeconds) $onSaveLayout $onArrange $onGitOp $update $onIde $onCascade $actions $onFactsStart $onFactsDone @($state.last))
    if (-not $DryRun) { Save-State }
}
