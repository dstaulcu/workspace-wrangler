<#
.SYNOPSIS
    Cuts a release the way CLAUDE.md describes it, with the checks that were done by hand before.

.DESCRIPTION
    From a clean feature branch that is ready to ship:
      1. refuses to run on main, with uncommitted changes, or without an "## Unreleased" section in CHANGELOG.md
      2. runs tests\Invoke-Tests.ps1
      3. bumps $AppVersion (matched by pattern, not line number) and renames "## Unreleased" to "## <version> - <date>"
      4. commits, pushes, opens a pull request, waits until GitHub says it is MERGEABLE, merges it
      5. checks the merged main carries the new version, then tags v<version> and publishes a normal GitHub release
         (notes = the changelog section + tools\release-install.md; the release also carries <repo>-<version>.zip and its .sha256, which the in-app update verifies)
    -DryRun does steps 1-3 on the files and then restores them, and prints what steps 4-5 would do.

.PARAMETER Version
    The new version, X.Y.Z (no suffix).
.EXAMPLE
    .\tools\New-Release.ps1 -Version 1.21.1 -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [switch]$DryRun,
    [switch]$SkipTests
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath
Set-Location $repo
function Step([string]$m) { Write-Host "-> $m" -ForegroundColor Cyan }
function Invoke-Git { & git @args; if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed" } }

$branch = (& git branch --show-current).Trim()
if (-not $branch -or $branch -eq 'main') { throw 'Run this from a feature branch, not main.' }
if (& git status --porcelain --untracked-files=no) { throw 'The working tree has uncommitted changes. Commit or stash them first.' }
$script = Join-Path $repo 'Start-App.ps1'; $cl = Join-Path $repo 'CHANGELOG.md'
$s = [IO.File]::ReadAllText($script); $c = [IO.File]::ReadAllText($cl)
$m = [regex]::Match($s, "(?m)^\`$AppVersion = '(\d+\.\d+\.\d+)'")
if (-not $m.Success) { throw 'Could not find $AppVersion in Start-App.ps1.' }
if ([version]$Version -le [version]$m.Groups[1].Value) { throw "Version $Version is not newer than the current $($m.Groups[1].Value)." }
if ($c -notmatch '(?m)^## Unreleased\s*$') { throw 'CHANGELOG.md has no "## Unreleased" section to release.' }
if (& git tag --list "v$Version") { throw "Tag v$Version already exists." }

if (-not $SkipTests) { Step 'Running tests'; & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tests\Invoke-Tests.ps1'); if ($LASTEXITCODE -ne 0) { throw 'Tests failed.' } }

$date = (Get-Date).ToString('yyyy-MM-dd')
$utf8 = New-Object System.Text.UTF8Encoding($false)
Step "Bumping version $($m.Groups[1].Value) -> $Version and dating the changelog $date"
[IO.File]::WriteAllText($script, [regex]::Replace($s, "(?m)^\`$AppVersion = '\d+\.\d+\.\d+'", "`$AppVersion = '$Version'", 1), $utf8)
[IO.File]::WriteAllText($cl, [regex]::Replace($c, '(?m)^## Unreleased\s*$', "## $Version - $date", 1), $utf8)
$section = [regex]::Match([IO.File]::ReadAllText($cl), "(?ms)^## $([regex]::Escape($Version)) - .*?(?=^## |\z)").Value.Trim()
$notes = Join-Path ([IO.Path]::GetTempPath()) "release-notes-$Version.md"
[IO.File]::WriteAllText($notes, ($section -replace '^## [^\r\n]*\r?\n', '') + "`n`n" + [IO.File]::ReadAllText((Join-Path $repo 'tools\release-install.md')), $utf8)

if ($DryRun) {
    Step 'Dry run: the release notes would be'; Get-Content -LiteralPath $notes | Select-Object -First 12
    Step 'Dry run: restoring the two files'; Invoke-Git checkout -- Start-App.ps1 CHANGELOG.md
    Write-Host "Would: commit, push $branch, open a PR, wait for MERGEABLE, merge, tag v$Version, publish the release." -ForegroundColor Yellow
    return
}

Invoke-Git add Start-App.ps1 CHANGELOG.md
Invoke-Git commit -q -m "v${Version}: release"
Step "Pushing $branch and opening the pull request"
Invoke-Git push -q -u origin $branch
$pr = (& gh pr create --base main --title "v$Version" --body "Release v$Version. See CHANGELOG.md.").Trim()
$num = ($pr -split '/')[-1]
Step "Waiting for GitHub to compute mergeability of #$num"
$state = ''
for ($i = 0; $i -lt 24 -and $state -ne 'MERGEABLE'; $i++) { Start-Sleep -Seconds 5; $state = (& gh pr view $num --json mergeable -q .mergeable).Trim() }
if ($state -ne 'MERGEABLE') { throw "PR #$num is $state, not MERGEABLE: nothing was merged, tagged or published." }
& gh pr merge $num --merge --delete-branch
if ($LASTEXITCODE -ne 0) { throw "Merging #$num failed: nothing was tagged or published." }
Invoke-Git checkout -q main; Invoke-Git pull -q origin main
$now = [regex]::Match([IO.File]::ReadAllText($script), "(?m)^\`$AppVersion = '(\d+\.\d+\.\d+)'").Groups[1].Value
if ($now -ne $Version) { throw "main reports version $now, not ${Version}: nothing was tagged or published." }
Step "Tagging v$Version and publishing the release"
Invoke-Git tag "v$Version"; Invoke-Git push -q origin "v$Version"
# Attach the release as a zip with its SHA-256: the in-app update downloads these and refuses a zip that does not match the hash.
$leaf = Split-Path -Leaf $repo; $assetZip = Join-Path ([IO.Path]::GetTempPath()) "$leaf-$Version.zip"
if (Test-Path -LiteralPath $assetZip) { Remove-Item -LiteralPath $assetZip -Force }
Invoke-Git archive --format=zip --prefix="$leaf-$Version/" -o $assetZip "v$Version"
$hash = (Get-FileHash -LiteralPath $assetZip -Algorithm SHA256).Hash.ToLowerInvariant()
$shaFile = $assetZip + '.sha256'; [IO.File]::WriteAllText($shaFile, "$hash  $(Split-Path -Leaf $assetZip)`n", $utf8)
& gh release create "v$Version" --title "v$Version" --notes-file $notes $assetZip $shaFile
if ($LASTEXITCODE -ne 0) { throw "Publishing the release failed (the tag v$Version exists; fix and run: gh release create v$Version ...)." }
Write-Host "Released v$Version." -ForegroundColor Green
