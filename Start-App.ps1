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
$script:AppRoot = $PSScriptRoot   # the install folder; the functions in lib\ use it (their own $PSScriptRoot would be lib\)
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
    showStatus = $true; statusNotify = $true; compileCache = $true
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

# ---------------------------------------------------------------- functions (lib\)
# The code lives in lib\*.ps1, dot-sourced here so every function is defined in this script's scope (closures and runspace setup depend on that).
. (Join-Path $PSScriptRoot 'lib\Compile.ps1')
. (Join-Path $PSScriptRoot 'lib\Git.ps1')
. (Join-Path $PSScriptRoot 'lib\Cost.ps1')
. (Join-Path $PSScriptRoot 'lib\Windows.ps1')
. (Join-Path $PSScriptRoot 'lib\Update.ps1')
. (Join-Path $PSScriptRoot 'lib\Archive.ps1')
. (Join-Path $PSScriptRoot 'lib\Cleanup.ps1')
. (Join-Path $PSScriptRoot 'lib\Theme.ps1')
. (Join-Path $PSScriptRoot 'lib\Dialogs.ps1')
. (Join-Path $PSScriptRoot 'lib\Picker.ps1')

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

# Hosting providers for "create remote repository". github -> gh, gitlab -> glab, azure -> az repos;
# 'url' just attaches an existing remote URL (works with any host, e.g. Bitbucket).
$GitProviders = @{
    github = @{ Label = 'GitHub';       Cli = 'gh';   Install = "Install the GitHub CLI from https://cli.github.com, then run 'gh auth login'."; OwnerLabel = 'Owner (organization):';        OwnerHint = 'blank = your own account' }
    gitlab = @{ Label = 'GitLab';       Cli = 'glab'; Install = "Install the GitLab CLI from https://gitlab.com/gitlab-org/cli, then run 'glab auth login'.";   OwnerLabel = 'Group / namespace:';           OwnerHint = 'e.g. my-group/sub-group; blank = your own namespace' }
    azure  = @{ Label = 'Azure DevOps'; Cli = 'az';   Install = "Install the Azure CLI (https://aka.ms/installazurecli), then run 'az extension add --name azure-devops' and 'az login'."; OwnerLabel = 'Organization/Project:'; OwnerHint = 'e.g. my-org/my-project' }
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

# ---------------------------------------------------------------- free up space: delete the local copy of a project that is safe on its remote
# Behind right-click > Delete local copy..., Settings > Free up space... and -CleanupScan. Get-CleanupAssessment decides what is safe; the dialogs only
# show its answer. Hard blockers have no override. The only deletion is the one command Get-CleanupDeleteCommand builds (the string the confirm dialog
# shows is the string that runs), started by Start-CleanupDelete for a folder that was re-assessed moments before. The assessment functions run in
# background runspaces (Start-CleanupAnalysis), so each one used there has to be in that function's $fns list.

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
