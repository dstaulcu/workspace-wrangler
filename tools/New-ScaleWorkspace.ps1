<#
.SYNOPSIS
    Builds a throwaway workspace with many teams and many projects, to see how the picker behaves at scale.

.DESCRIPTION
    Each "team" is a project folder (a root in config.json) holding -ProjectsPerTeam fake projects, so the defaults
    (40 teams x 25 projects) give 1000 projects. A mix of: clean and dirty git repos with fake remotes (GitHub, GitLab,
    Azure DevOps), no-remote repos, plain folders, and repos idle for months.
    Settings go in <Path>\settings (use them with WORKSPACE_APP_CONFIG); your real settings are never touched.
    Everything is fake; nothing leaves this computer. Random but repeatable (-Seed).

.PARAMETER Path
    Where to build it (default: a "workspace-app-scale" folder under the temp folder). Rebuilt each time; only a folder
    this script made (it carries a .workspace-app-scale marker) is ever replaced.
.PARAMETER Teams
    Number of team folders (roots).
.PARAMETER ProjectsPerTeam
    Projects in each team folder.
.PARAMETER NoGit
    Plain folders only (much faster to build; the picker then has no git work to do).
.PARAMETER Launch
    Start the picker on it afterwards.
.PARAMETER Remove
    Delete the workspace and exit.

.EXAMPLE
    .\tools\New-ScaleWorkspace.ps1 -Teams 40 -ProjectsPerTeam 25
    $env:WORKSPACE_APP_CONFIG = "$env:TEMP\workspace-app-scale\settings"; .\Start-App.ps1 -List
#>
[CmdletBinding()]
param(
    [string]$Path = (Join-Path ([IO.Path]::GetTempPath()) 'workspace-app-scale'),
    [int]$Teams = 40,
    [int]$ProjectsPerTeam = 25,
    [int]$Seed = 42,
    [switch]$NoGit,
    [switch]$Launch,
    [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$marker = Join-Path $Path '.workspace-app-scale'
function Remove-Scale {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    if (-not (Test-Path -LiteralPath $marker)) { throw "$Path exists but was not made by this script (no .workspace-app-scale marker); not touching it." }
    & cmd.exe /d /c rmdir /s /q ('"' + $Path + '"')   # not Remove-Item -Recurse: it can follow junctions in Windows PowerShell 5.1
}
if ($Remove) { Remove-Scale; "Removed $Path"; return }
$git = $null; if (-not $NoGit) { $git = (Get-Command git -ErrorAction SilentlyContinue).Source; if (-not $git) { Write-Warning 'git not found: building plain folders.' } }

Remove-Scale
$setDir = Join-Path $Path 'settings'; $teamsDir = Join-Path $Path 'teams'
New-Item -ItemType Directory -Force -Path $setDir, $teamsDir | Out-Null
Set-Content -LiteralPath $marker -Value 'Made by tools/New-ScaleWorkspace.ps1. Safe to delete.'

$rng = New-Object System.Random $Seed
$words = 'alpha','bravo','cedar','delta','ember','falcon','gamma','harbor','iris','juno','kilo','lumen','maple','nova','onyx','pixel','quartz','raven','sierra','tango','umber','vector','willow','xenon','yarrow','zephyr'
$kinds = 'api','web','worker','cli','docs','infra','etl','mobile','lib','bot'
$hosts = @('https://github.com/{0}/{1}.git', 'https://gitlab.com/{0}/{1}.git', 'https://dev.azure.com/{0}/demo/_git/{1}')
$env:GIT_AUTHOR_NAME = 'Scale Dev'; $env:GIT_AUTHOR_EMAIL = 'scale@example.invalid'; $env:GIT_COMMITTER_NAME = 'Scale Dev'; $env:GIT_COMMITTER_EMAIL = 'scale@example.invalid'
$roots = @(); $total = 0; $sw = [Diagnostics.Stopwatch]::StartNew()
for ($t = 1; $t -le $Teams; $t++) {
    $team = ('team-{0:D2}-{1}' -f $t, $words[$rng.Next($words.Count)])
    $tdir = Join-Path $teamsDir $team; New-Item -ItemType Directory -Force -Path $tdir | Out-Null; $roots += $tdir
    for ($p = 1; $p -le $ProjectsPerTeam; $p++) {
        $name = '{0}-{1}-{2:D2}' -f $words[$rng.Next($words.Count)], $kinds[$rng.Next($kinds.Count)], $p
        $dir = Join-Path $tdir $name; New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $ageMin = [int]([Math]::Pow($rng.NextDouble(), 3) * 200000)   # mostly recent, a long tail of months
        $when = (Get-Date).AddMinutes(-$ageMin)
        Set-Content -LiteralPath (Join-Path $dir 'README.md') -Value "# $name`r`nScale-test project.`r`n"
        $roll = $rng.NextDouble()
        if ($git -and $roll -gt 0.12) {
            $iso = $when.ToString('yyyy-MM-ddTHH:mm:ss'); $env:GIT_AUTHOR_DATE = $iso; $env:GIT_COMMITTER_DATE = $iso
            & $git -C $dir init -q; & $git -C $dir symbolic-ref HEAD refs/heads/main
            & $git -C $dir add -A; & $git -C $dir -c commit.gpgsign=false commit -q -m 'Initial commit'
            if ($roll -gt 0.30) { & $git -C $dir remote add origin ($hosts[$rng.Next($hosts.Count)] -f $team, $name) }
            if ($rng.NextDouble() -lt 0.15) { Set-Content -LiteralPath (Join-Path $dir 'notes.txt') -Value 'work in progress' }
        }
        $total++
    }
}
Remove-Item Env:GIT_AUTHOR_DATE, Env:GIT_COMMITTER_DATE -ErrorAction SilentlyContinue

([ordered]@{ roots = $roots; root = $roots[0]; checkForUpdates = $false; shell = $true; diff = $true } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $setDir 'config.json') -Encoding UTF8
"Scale workspace ready: $total projects in $Teams team folders, built in {0:N0} s" -f $sw.Elapsed.TotalSeconds
"  settings : $setDir"
"  use it   : `$env:WORKSPACE_APP_CONFIG = '$setDir'; .\Start-App.ps1 -List     (remove: tools\New-ScaleWorkspace.ps1 -Remove)"
if ($Launch) {
    $old = $env:WORKSPACE_APP_CONFIG
    try { $env:WORKSPACE_APP_CONFIG = $setDir; Start-Process -FilePath 'powershell.exe' -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Resolve-Path (Join-Path $PSScriptRoot '..\Start-App.ps1')).ProviderPath + '"') }
    finally { $env:WORKSPACE_APP_CONFIG = $old }
}
