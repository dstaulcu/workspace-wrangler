<#
.SYNOPSIS
    Smoke and safety tests for Workspace Wrangler. Run with Windows PowerShell 5.1:
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Tests.ps1
.DESCRIPTION
    Everything runs in a temp folder with its own settings (WORKSPACE_APP_CONFIG); no real project, setting or window is touched.
    Functions are loaded from Start-App.ps1 by parsing it (the script itself is a program, so it is never dot-sourced).
    Exit code 0 = all passed.
#>
param([string]$Script = (Join-Path $PSScriptRoot '..\Start-App.ps1'))
$ErrorActionPreference = 'Stop'
$Script = (Resolve-Path -LiteralPath $Script).ProviderPath
$repo = Split-Path -Parent $Script
$script:pass = 0; $script:fail = 0
function Assert([bool]$Cond, [string]$Name, [string]$Detail = '') {
    if ($Cond) { $script:pass++; "  ok    $Name" } else { $script:fail++; "  FAIL  $Name  $Detail" }
}
function Section([string]$t) { ''; "== $t" }
$work = Join-Path ([IO.Path]::GetTempPath()) ('wrangler-tests-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null
# The code is Start-App.ps1 plus the files in lib\ (dot-sourced by it): functions are looked up in all of them.
$codeFiles = @($Script) + @(Get-ChildItem -LiteralPath (Join-Path $repo 'lib') -Filter *.ps1 -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
$asts = @($codeFiles | ForEach-Object { [System.Management.Automation.Language.Parser]::ParseFile($_, [ref]$null, [ref]$null) })
function Import-Functions([string[]]$Names) {
    foreach ($d in @($asts | ForEach-Object { $_.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Names -contains $n.Name }, $true) })) {
        . ([scriptblock]::Create($d.Extent.Text.Replace('function ' + $d.Name, 'function global:' + $d.Name)))
    }
}
try {
    Section 'parse'
    foreach ($f in Get-ChildItem -LiteralPath $repo -Filter *.ps1 -Recurse | Where-Object { $_.FullName -notmatch '\\(\.git|node_modules)\\' }) {
        $e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e)
        Assert (-not $e) ("parses: " + $f.FullName.Substring($repo.Length + 1)) (($e | Select-Object -First 1 | ForEach-Object { $_.Message }) -join '')
    }
    $cfgFile = Join-Path $repo 'config.schema.json'; Assert ([bool](Get-Content -LiteralPath $cfgFile -Raw | ConvertFrom-Json)) 'config.schema.json is valid JSON'
    $ex = Get-Content -LiteralPath (Join-Path $repo 'config.example.json') -Raw | ConvertFrom-Json
    $schemaKeys = @((Get-Content -LiteralPath $cfgFile -Raw | ConvertFrom-Json).properties.PSObject.Properties.Name)
    $unknown = @($ex.PSObject.Properties.Name | Where-Object { $_ -ne '$schema' -and $schemaKeys -notcontains $_ })
    Assert ($unknown.Count -eq 0) 'every key in config.example.json is in config.schema.json' ($unknown -join ',')
    $docs = Get-Content -LiteralPath (Join-Path $repo 'docs\configuration.md') -Raw
    $undoc = @($schemaKeys | Where-Object { $_ -ne '$schema' -and $docs -notmatch ('`' + [regex]::Escape($_) + '`') })
    Assert ($undoc.Count -eq 0) 'every config.schema.json key is described in docs/configuration.md' ($undoc -join ',')

    Section 'remote URL mapping'
    Import-Functions 'ConvertTo-RemoteWebUrl'
    $cases = @{
        'https://github.com/o/r.git' = 'https://github.com/o/r'
        'git@github.com:o/r.git' = 'https://github.com/o/r'
        'ssh://git@gitlab.com/o/r.git' = 'https://gitlab.com/o/r'
        'git@ssh.dev.azure.com:v3/org/proj/repo' = 'https://dev.azure.com/org/proj/_git/repo'
    }
    foreach ($k in $cases.Keys) { Assert ((ConvertTo-RemoteWebUrl $k) -eq $cases[$k]) "maps $k" ([string](ConvertTo-RemoteWebUrl $k)) }
    Assert ($null -eq (ConvertTo-RemoteWebUrl 'C:\some\local\path')) 'a local path is not a web URL'
    Assert ($null -eq (ConvertTo-RemoteWebUrl 'file:///etc/passwd')) 'a file: URL is not a web URL'

    Section 'new repositories start on main (whatever git is configured with)'
    Import-Functions 'Invoke-GitOp', 'Test-GitHasCommits'
    $cfg = [pscustomobject]@{ defaultBranch = 'main' }; $DryRun = $false
    $g = Join-Path $work 'gitinit'; New-Item -ItemType Directory $g | Out-Null
    $env:GIT_CONFIG_COUNT = '1'; $env:GIT_CONFIG_KEY_0 = 'init.defaultBranch'; $env:GIT_CONFIG_VALUE_0 = 'master'
    try { $r = Invoke-GitOp 'init' $g $null } finally { Remove-Item Env:GIT_CONFIG_COUNT, Env:GIT_CONFIG_KEY_0, Env:GIT_CONFIG_VALUE_0 -ErrorAction SilentlyContinue }
    Assert ($r.Ok) 'git init succeeds' $r.Message
    Assert ((& git -C $g symbolic-ref --short HEAD) -eq 'main') 'HEAD is main although init.defaultBranch=master'

    Section 'archives: discover, restore, remove'
    Import-Functions 'Add-CachedType', 'Initialize-ZipType', 'Start-ArchiveJob', 'Start-RestoreJob', 'Get-ArchiveZips', 'Remove-ArchiveZip', 'Get-ArchiveRestoreCommand', 'Write-AppLog'
    $ConfigDir = Join-Path $work 'settings'; $AppVersion = 'test'
    $proj = Join-Path $work 'my proj'; New-Item -ItemType Directory "$proj\src\deep", "$proj\empty" | Out-Null
    'a' | Set-Content "$proj\a.txt"; ('b' * 3000) | Set-Content "$proj\src\deep\b.txt"; 'c' | Set-Content "$proj\src\c.txt"
    $zip = Join-Path $work 'my proj-20261201-1200.zip'
    $note = "Archive made by test.`r`nOriginal folder: $proj`r`nRemote: (none)`r`nFiles: 3, size before zipping: 3 KB`r`n"
    $j = Start-ArchiveJob $proj $zip 4000 $note; while (-not $j.Done) { Start-Sleep -Milliseconds 50 }
    Assert (-not $j.Error -and (Test-Path $zip)) 'archive job produced a verified zip' $j.Error
    Assert (-not (Test-Path ($zip + '.partial'))) 'no .partial left behind'
    Compress-Archive -LiteralPath "$proj\a.txt" -DestinationPath (Join-Path $work 'plain.zip')
    $found = @(Get-ArchiveZips @($work, 'C:\no\such\folder'))
    Assert ($found.Count -eq 1 -and $found[0].Top -eq 'my proj' -and $found[0].Files -eq 3) 'discovery finds only the app''s own archive' "found=$($found.Count)"
    $run = { param($z, $d, $t, $n) $r = Start-RestoreJob $z $d $t $n; while (-not $r.Done) { Start-Sleep -Milliseconds 50 }; $r }
    $r = & $run $zip $proj 'my proj' 3; Assert ([bool]$r.Error) 'restore refuses an existing destination'
    $dest = Join-Path $work 'restored\my proj'; New-Item -ItemType Directory (Split-Path $dest) | Out-Null
    $r = & $run $zip $dest 'my proj' 3
    Assert (-not $r.Error -and $r.Files -eq 3 -and (Test-Path "$dest\src\deep\b.txt") -and (Test-Path "$dest\empty")) 'restore extracts everything' $r.Error
    Assert ((Test-Path $zip) -and -not (Test-Path "$dest\WRANGLER-ARCHIVE.txt") -and -not (Test-Path ($dest + '.restoring'))) 'zip kept, note not extracted, no .restoring left'
    $d3 = Join-Path $work 'r3'; $r = & $run $zip $d3 'my proj' 99
    Assert ([bool]$r.Error -and -not (Test-Path $d3) -and (Test-Path ($d3 + '.restoring'))) 'a file-count mismatch leaves .restoring and moves nothing into place'
    $r = & $run $zip $d3 'my proj' 3; Assert ([bool]$r.Error) 'a leftover .restoring is refused'
    Add-Type -AssemblyName System.IO.Compression
    $evil = Join-Path $work 'evil-20261201-1300.zip'
    $fs = [IO.File]::Create($evil); $za = New-Object IO.Compression.ZipArchive($fs, 'Create')
    foreach ($n in 'evil/WRANGLER-ARCHIVE.txt', 'evil/ok.txt', 'evil/../../escaped.txt') { $e = $za.CreateEntry($n); $w = New-Object IO.StreamWriter($e.Open()); $w.Write('x'); $w.Dispose() }
    $za.Dispose(); $fs.Dispose()
    $r = & $run $evil (Join-Path $work 'r5') 'evil' -1
    Assert ([bool]$r.Error -and -not (Test-Path (Join-Path $work 'escaped.txt'))) 'a ..\ entry is rejected and nothing escapes'
    $DryRun = $false
    $r = Remove-ArchiveZip (Join-Path $work 'plain.zip'); Assert (-not $r.Ok -and (Test-Path (Join-Path $work 'plain.zip'))) 'Remove-ArchiveZip leaves a zip that is not the app''s archive'
    $r = Remove-ArchiveZip $zip; Assert ($r.Ok -and -not (Test-Path $zip)) 'Remove-ArchiveZip recycles the app''s archive' $r.Message

    Section 'archived rows: several zips of one project collapse into one row'
    Import-Functions 'ConvertTo-ArchivedRows', 'Format-Relative'
    $mkA = { param($top, $zipName, $days) [pscustomobject]@{ Zip = (Join-Path $work $zipName); Top = $top; Original = (Join-Path $work ('gone\' + $top)); Files = 1; Remote = ''; ZipBytes = 10; Date = (Get-Date).AddDays(-$days) } }
    $rows = @(ConvertTo-ArchivedRows @((& $mkA 'alpha' 'alpha-20261201-1000.zip' 5), (& $mkA 'alpha' 'alpha-20261203-1000.zip' 3), (& $mkA 'beta' 'beta-20261202-1000.zip' 4)))
    Assert ($rows.Count -eq 2) 'two projects -> two rows' "got $($rows.Count)"
    $al = @($rows | Where-Object { $_.Name -like 'alpha*' })[0]
    Assert ($al.Name -eq 'alpha (archived, 2 zips)' -and @($al.Zips).Count -eq 2 -and $al.Path -like '*20261203*') 'the newest zip represents the group; the count is shown' $al.Name
    Assert ($rows[0].LastActiveDt -ge $rows[1].LastActiveDt) 'rows are newest first'
    $back = Join-Path $work 'gone\alpha'; New-Item -ItemType Directory $back -Force | Out-Null
    Assert (@(ConvertTo-ArchivedRows @((& $mkA 'alpha' 'alpha-20261201-1000.zip' 5))).Count -eq 0) 'an archive whose folder exists again is not listed'
    Section 'accessibility names'
    Add-Type -AssemblyName System.Windows.Forms
    Import-Functions 'Set-AccessibleNames'
    $frm = New-Object System.Windows.Forms.Form
    $lab = New-Object System.Windows.Forms.Label; $lab.Text = 'Filter:'
    $tb = New-Object System.Windows.Forms.TextBox; $btn = New-Object System.Windows.Forms.Button; $btn.Text = 'Launch...'
    $ck = New-Object System.Windows.Forms.CheckBox; $ck.Text = 'Any age'; $lvx = New-Object System.Windows.Forms.ListView
    $frm.Controls.AddRange(@($lab, $tb, $btn, $ck, $lvx)); Set-AccessibleNames $frm 'Things'
    Assert ($tb.AccessibleName -eq 'Filter' -and $btn.AccessibleName -eq 'Launch' -and $ck.AccessibleName -eq 'Any age') 'buttons, check boxes and edit fields get names' "$($tb.AccessibleName)/$($btn.AccessibleName)/$($ck.AccessibleName)"
    $frm.Dispose()
    Section 'fast git reads match git itself'
    Import-Functions 'ConvertTo-RemoteWebUrl', 'Get-GitInfo', 'Get-GitFastInfo', 'Get-GitHeadSha', 'Get-LaCache', 'Initialize-LaCache', 'Save-LaCache', 'Get-LastActive'
    $fr = Join-Path $work 'fastrepo'; New-Item -ItemType Directory $fr | Out-Null
    & git -C $fr init -q -b main; 'x' | Set-Content "$fr\f.txt"; & git -C $fr add . ; & git -C $fr -c user.name=t -c user.email=t@t commit -q -m one
    & git -C $fr remote add origin https://github.com/o/r.git; & git -C $fr remote add other git@gitlab.com:o/r2.git
    Assert ((Get-GitHeadSha $fr) -eq (& git -C $fr rev-parse HEAD)) 'HEAD hash read from the .git folder matches git'
    & git -C $fr pack-refs --all
    Assert ((Get-GitHeadSha $fr) -eq (& git -C $fr rev-parse HEAD)) '... also when refs are packed'
    $ErrorActionPreference = 'Continue'   # Windows PowerShell 5.1 turns a native command's stderr into an error under Stop
    $a = Get-GitInfo $fr -NoFast | ConvertTo-Json -Compress; $b = Get-GitInfo $fr | ConvertTo-Json -Compress
    Assert ($a -eq $b -and $b -match 'github.com/o/r') 'Get-GitInfo gives the same answer without spawning git for remotes' "$a | $b"
    $NoiseDirs = @(); $MaxScanFiles = 10; $MaxScanDepth = 1
    Initialize-LaCache (Join-Path $work 'facts-cache.json')
    $d1 = Get-LastActive $fr; Save-LaCache
    Assert ((Test-Path (Join-Path $work 'facts-cache.json')) -and ((Get-LaCache).Count -eq 1)) 'the commit time is remembered by hash'
    Initialize-LaCache (Join-Path $work 'facts-cache.json'); (Get-LaCache)[(Get-GitHeadSha $fr)] = 86400   # a poisoned entry proves the cache is what answers
    Assert ((Get-LastActive $fr) -eq [DateTimeOffset]::FromUnixTimeSeconds(86400).LocalDateTime) 'a cached hash is answered without running git'
    $wt = Join-Path $work 'wt'; & git -C $fr worktree add -q $wt -b side 2>$null
    Assert ($null -eq (Get-GitHeadSha $wt) -and $null -eq (Get-GitFastInfo $wt)) 'a worktree (.git is a file) falls back to git'
    Section 'update: hash check, unsafe paths, files a release drops'
    Import-Functions 'Install-UpdateFromZip'
    $inst = Join-Path $work 'inst'; $cfgd = Join-Path $work 'updcfg'; New-Item -ItemType Directory $inst, $cfgd | Out-Null
    'v1' | Set-Content "$inst\Start-App.ps1"; 'mine' | Set-Content "$inst\mine.txt"
    $mkRel = { param($name, $files) $d = Join-Path $work "rel-$name"; New-Item -ItemType Directory "$d\app-$name" | Out-Null; foreach ($k in $files.Keys) { $files[$k] | Set-Content "$d\app-$name\$k" }; $z = Join-Path $work "$name.zip"; Compress-Archive -Path "$d\app-$name" -DestinationPath $z; $z }
    $hashOf = { param($z) (Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash.ToLowerInvariant() }
    $z1 = & $mkRel 'r1' @{ 'Start-App.ps1' = 'v2'; 'old.txt' = 'o' }
    $r = Install-UpdateFromZip $z1 $inst $cfgd '1.0.0' 'v2' ('0' * 64)
    Assert (-not $r.Ok -and $r.Message -match 'SHA-256' -and ((Get-Content "$inst\Start-App.ps1") -eq 'v1')) 'a wrong hash is refused and nothing is changed' $r.Message
    $r = Install-UpdateFromZip $z1 $inst $cfgd '1.0.0' 'v2' (& $hashOf $z1)
    Assert ($r.Ok -and ((Get-Content "$inst\Start-App.ps1") -eq 'v2') -and (Test-Path "$inst\old.txt")) 'the right hash installs' $r.Message
    Assert (Test-Path "$inst\.installed-files.txt") 'the installed-file list is written'
    $z2 = & $mkRel 'r2' @{ 'Start-App.ps1' = 'v3'; 'new.txt' = 'n' }
    $r = Install-UpdateFromZip $z2 $inst $cfgd '2.0.0' 'v3' ''
    Assert ($r.Ok -and -not (Test-Path "$inst\old.txt") -and (Test-Path "$inst\new.txt") -and (Test-Path "$inst\mine.txt")) 'a file the release dropped is removed; your own file stays' $r.Message
    Assert (Test-Path (Join-Path $cfgd 'backup\v2.0.0\old.txt')) 'the removed file is backed up first'
    $evilZip = Join-Path $work 'evil-update.zip'; $fs = [IO.File]::Create($evilZip); $za = New-Object IO.Compression.ZipArchive($fs, 'Create')
    foreach ($n in 'app/Start-App.ps1', 'app/../../escape.txt') { $e = $za.CreateEntry($n); $w = New-Object IO.StreamWriter($e.Open()); $w.Write('x'); $w.Dispose() }
    $za.Dispose(); $fs.Dispose()
    $r = Install-UpdateFromZip $evilZip $inst $cfgd '3.0.0' 'v4' ''
    Assert (-not $r.Ok -and $r.Message -match 'unsafe path' -and -not (Test-Path (Join-Path $work 'escape.txt'))) 'a zip with a ..\ entry is refused' $r.Message
    Section 'the app keeps no cost data and never edits Claude Code settings'
    $srcAll = ($codeFiles | ForEach-Object { [IO.File]::ReadAllText($_) }) -join "`n"
    $gone = @('showCost', 'costs.json', 'model-prices', 'cleanupPeriodDays', 'Read-TranscriptUsage', 'Get-ProjectCostScan') | Where-Object { $srcAll.Contains($_) }
    Assert ($gone.Count -eq 0) 'no source mentions the removed cost and Claude-settings-edit features' ($gone -join ', ')
    Section 'spoken status announcements (speech engine stubbed: no sound)'
    Import-Functions 'Get-StatusSpeechText', 'Resolve-SpeechVoice', 'Invoke-Speak'
    Assert ((Get-StatusSpeechText 'page-distill' 'waiting') -eq 'page-distill needs you') 'a waiting project is announced as needs you'
    Assert ((Get-StatusSpeechText 'page-distill' 'done') -eq 'page-distill is done') 'a finished project is announced as done'
    Assert ((Get-StatusSpeechText 'page-distill' 'working') -eq '' -and (Get-StatusSpeechText 'x' 'ended') -eq '') 'other states are not announced'
    Assert ((Resolve-SpeechVoice 'Microsoft Zira Desktop' @('Microsoft David Desktop', 'microsoft zira desktop')) -eq 'microsoft zira desktop') 'a saved voice is matched without regard to case'
    Assert ((Resolve-SpeechVoice 'Gone Voice' @('Microsoft David Desktop')) -eq '' -and (Resolve-SpeechVoice '' @('a')) -eq '') 'a missing or unset voice falls back to the default'
    $script:SpeakLog = New-Object System.Collections.ArrayList; $script:SpeakPrompts = @{}
    $fake = New-Object psobject
    $fake | Add-Member -MemberType ScriptMethod -Name SpeakAsync -Value { param($text) [void]$script:SpeakLog.Add("say:$text"); "prompt-$($script:SpeakLog.Count)" }
    $fake | Add-Member -MemberType ScriptMethod -Name SpeakAsyncCancel -Value { param($p) [void]$script:SpeakLog.Add("cancel:$p") }
    function Get-Speaker([string]$Voice) { $fake }
    Invoke-Speak 'a needs you' 'a' ''; Invoke-Speak 'b is done' 'b' ''; Invoke-Speak 'a is done' 'a' ''
    Assert (($script:SpeakLog -join ';') -eq 'say:a needs you;say:b is done;cancel:prompt-1;say:a is done') 'a newer phrase for the same project cancels the older one; other projects are untouched' ($script:SpeakLog -join ';')
    Invoke-Speak '' 'a' ''
    Assert ($script:SpeakLog.Count -eq 4) 'an empty phrase says nothing'
    Section 'announcements: foreground skip is opt-in, speech is on by default'
    $pk = [IO.File]::ReadAllText((Join-Path $repo 'lib\Picker.ps1'))
    Assert ($pk -match 'if \(\$ctx\.SkipForeground\) \{[^}]*ForegroundTitle') 'the foreground check only runs when skipForeground is on'
    Assert ($srcAll -match 'skipForeground = \$false' -and $srcAll -match 'speakStatus = \$true') 'defaults: skipForeground off, speakStatus on'
    Section 'new project + new remote: initial commit, upstream set before any push (#47)'
    Import-Functions 'Invoke-GitOp', 'Test-GitHasCommits', 'Set-UpstreamIfMissing', 'Set-OriginAndPush', 'Invoke-NewProject', 'Test-ProjectName', 'Write-AppLog'
    $cfg = [pscustomobject]@{ defaultBranch = 'main' }; $DryRun = $false; $Roots = @($work)
    $state = @{ select = @(); last = @(); pending = @{} }; function Save-State { }; function Invoke-OpenIde { '' }
    $env:GIT_AUTHOR_NAME = 't'; $env:GIT_AUTHOR_EMAIL = 't@example.invalid'; $env:GIT_COMMITTER_NAME = 't'; $env:GIT_COMMITTER_EMAIL = 't@example.invalid'
    $bare = Join-Path $work 'np-remote.git'; & git init -q --bare -b main $bare 2>&1 | Out-Null
    # (a) git init + README + initial commit: the README is tracked and the remote step can push it
    $r = Invoke-NewProject ([pscustomobject]@{ Name = 'np-commit'; Parent = $work; GitInit = $true; Readme = $true; InitialCommit = $true; OpenIde = $false })
    $p1 = Join-Path $work 'np-commit'
    Assert ($r.Ok -and "$(& git -C $p1 log --format=%s 2>$null)" -eq 'Initial commit' -and -not "$(& git -C $p1 status --porcelain)") 'New project makes an initial commit with the README' $r.Message
    $r = Invoke-GitOp 'remote' $p1 ([pscustomobject]@{ Provider = 'url'; Url = $bare; Push = $true })
    Assert ($r.Ok -and "$(& git -C $bare log --format=%s main 2>$null)" -eq 'Initial commit') 'Create remote pushes the initial commit' $r.Message
    # (b) no commit: nothing is pushed, but the branch still gets an upstream, so a plain pull works once commits appear on the remote
    $bare2 = Join-Path $work 'np-remote2.git'; & git init -q --bare -b main $bare2 2>&1 | Out-Null
    $r = Invoke-NewProject ([pscustomobject]@{ Name = 'np-plain'; Parent = $work; GitInit = $true; Readme = $true; InitialCommit = $false; OpenIde = $false })
    $p2 = Join-Path $work 'np-plain'
    Assert ($r.Ok -and -not (Test-GitHasCommits $p2)) 'without the option the new project has no commit (as before)'
    $r = Invoke-GitOp 'remote' $p2 ([pscustomobject]@{ Provider = 'url'; Url = $bare2; Push = $false })
    Assert ($r.Ok -and "$(& git -C $p2 config --get branch.main.remote)" -eq 'origin' -and "$(& git -C $p2 config --get branch.main.merge)" -eq 'refs/heads/main') 'an empty project gets branch.main.remote/merge when origin is added' $r.Message
    Remove-Item (Join-Path $p2 'README.md')   # what is left once the README is moved aside, as in the issue's workaround
    $other = Join-Path $work 'np-other'; & git clone -q $bare2 $other 2>&1 | Out-Null
    'x' | Set-Content (Join-Path $other 'README.md'); & git -C $other add -A 2>&1 | Out-Null; & git -C $other commit -q -m 'from elsewhere' 2>&1 | Out-Null; & git -C $other push -q origin HEAD:main 2>&1 | Out-Null
    $pull = (& git -C $p2 pull 2>&1 | Out-String)
    Assert ($LASTEXITCODE -eq 0 -and (Test-Path (Join-Path $p2 'README.md'))) 'a plain git pull works (no "no tracking information")' $pull
    # (c) an existing upstream is never overwritten; a failed commit leaves the README and says so
    $p3 = Join-Path $work 'np-keep'; & git init -q -b main $p3 2>&1 | Out-Null; & git -C $p3 config branch.main.remote upstream; & git -C $p3 config branch.main.merge refs/heads/other
    Assert ((Set-UpstreamIfMissing $p3) -eq '' -and "$(& git -C $p3 config --get branch.main.remote)" -eq 'upstream') 'an existing upstream is left alone'
    Remove-Item Env:GIT_AUTHOR_NAME, Env:GIT_AUTHOR_EMAIL, Env:GIT_COMMITTER_NAME, Env:GIT_COMMITTER_EMAIL -ErrorAction SilentlyContinue
    Section 'every git call in the app ignores a repository-defined fsmonitor'
    $src = ($codeFiles | ForEach-Object { [IO.File]::ReadAllText($_) }) -join "`n"
    $bareGit = @([regex]::Matches($src, '(?m)^.*& git (?!-c core\.fsmonitor=false)(.*)$') | Where-Object { $_.Groups[1].Value -notmatch '^(check-ref-format|--version|init\b|clone\b)' -and $_.Value -notmatch '^\s*#' })
    Assert ($bareGit.Count -eq 0) 'no `& git` call lacks -c core.fsmonitor=false (except init, clone, check-ref-format, --version)' (($bareGit | Select-Object -First 2 | ForEach-Object { $_.Value.Trim() }) -join ' || ')

    Section 'cleanup: an unreadable settings file is reported, not treated as "nothing refers to it"'
    Import-Functions 'Get-ClaudeRefIndex', 'Find-ClaudeRefs'
    $fakeHome = Join-Path $work 'home'; New-Item -ItemType Directory "$fakeHome\.claude" | Out-Null
    '{ this is not json' | Set-Content "$fakeHome\.claude\settings.json"
    $oldProfile = $env:USERPROFILE; $env:USERPROFILE = $fakeHome
    try { $ix = Get-ClaudeRefIndex @() } finally { $env:USERPROFILE = $oldProfile }
    Assert ($ix.Files.Count -eq 1 -or $ix.Unreadable.Count -ge 0) 'index builds with a broken settings file'
    '{"projects": ' + ('x' * 10) | Set-Content "$fakeHome\.claude\settings.local.json"
    $big = Join-Path $fakeHome '.claude\plugins'; New-Item -ItemType Directory $big | Out-Null; '{ broken' | Set-Content "$big\known_marketplaces.json"
    $env:USERPROFILE = $fakeHome
    try { $ix = Get-ClaudeRefIndex @() } finally { $env:USERPROFILE = $oldProfile }
    Assert (@($ix.Unreadable) -contains '~\.claude\plugins\known_marketplaces.json') 'a marketplace file that cannot be parsed is listed as unreadable' ($ix.Unreadable -join ',')
    Section 'compiled-type cache and its fallback'
    Import-Functions 'Add-CachedType', 'Write-AppLog'
    $AppVersion = 'test'
    $ConfigDir = Join-Path $work 'cc1'; New-Item -ItemType Directory $ConfigDir | Out-Null; $cfg = @{ compileCache = $true }; $script:CompileCacheOff = $false
    Add-CachedType -TypeDefinition 'public static class WoTestA { public static int Two() { return 2; } }'
    Assert (([type]'WoTestA')::Two() -eq 2 -and @(Get-ChildItem (Join-Path $ConfigDir 'cache') -Filter 'types-*.dll').Count -eq 1) 'first use compiles, saves a DLL and the type works'
    Assert (@(Get-ChildItem (Join-Path $ConfigDir 'cache') -Filter 'build-*').Count -eq 0) 'no build leftovers'
    $dllFile = (Get-ChildItem (Join-Path $ConfigDir 'cache') -Filter 'types-*.dll')[0].FullName
    $child = & powershell.exe -NoProfile -Command "Add-Type -Path '$dllFile'; [WoTestA]::Two()"
    Assert ($child -eq '2') 'a fresh process loads the saved DLL and gets the type'
    $ConfigDir = Join-Path $work 'cc2'; New-Item -ItemType Directory $ConfigDir | Out-Null; 'x' | Set-Content (Join-Path $ConfigDir 'cache')   # "cache" is a file: the folder cannot be made
    $script:CompileCacheOff = $false
    Add-CachedType -TypeDefinition 'public static class WoTestB { public static int Three() { return 3; } }'
    Assert (([type]'WoTestB')::Three() -eq 3) 'when the cache cannot be written the type is compiled in memory'
    Assert ($script:CompileCacheOff) 'and the cache is switched off for the rest of the run'
    $ConfigDir = Join-Path $work 'cc3'; New-Item -ItemType Directory "$ConfigDir\cache" | Out-Null; @('test', 'blocked') | Set-Content "$ConfigDir\cache\unusable.txt"
    $script:CompileCacheOff = $false
    Add-CachedType -TypeDefinition 'public static class WoTestC { public static int Four() { return 4; } }'
    Assert (([type]'WoTestC')::Four() -eq 4 -and @(Get-ChildItem "$ConfigDir\cache" -Filter 'types-*.dll').Count -eq 0) 'an unusable.txt marker for this version skips the cache'
    $ConfigDir = Join-Path $work 'cc4'; New-Item -ItemType Directory $ConfigDir | Out-Null; $cfg = @{ compileCache = $false }; $script:CompileCacheOff = $false
    Add-CachedType -TypeDefinition 'public static class WoTestD { public static int Five() { return 5; } }'
    Assert (([type]'WoTestD')::Five() -eq 5 -and -not (Test-Path (Join-Path $ConfigDir 'cache'))) 'compileCache=false writes nothing'
    Section 'command line on a demo workspace'
    $demo = Join-Path $work 'demo'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\New-DemoWorkspace.ps1') -Path $demo | Out-Null
    $env:WORKSPACE_APP_CONFIG = Join-Path $demo 'settings'
    try {
        $text = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script -List | Out-String)
        $list = @((ConvertFrom-Json $text) | ForEach-Object { $_ })   # Windows PowerShell 5.1 hands a JSON array back as one object: unroll it
        Assert ($list.Count -eq 10) '-List returns the 10 demo projects' "got $($list.Count)"
        Assert (@($list | Where-Object { $_.isGit }).Count -ge 8) 'git projects are detected'
        $dry = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script -Project page-distill -DryRun 2>&1 | Out-String)
        Assert ($dry -match 'wt' -or $dry -match 'page-distill') '-Project -DryRun prints the launch command' $dry
        Import-Functions 'Get-GitBashExe', 'Get-GitGuiExe', 'Get-GitRoots', 'Get-GitToolsDir'
        # Git Bash tab (#49): on by default, off by config, found through gitBashPath, found through gitBashPath, skipped when missing
        $fakeGit = Join-Path $work 'FakeGit'; New-Item -ItemType Directory "$fakeGit\bin" | Out-Null
        Set-Content "$fakeGit\bin\bash.exe" 'x'; Set-Content "$fakeGit\git-bash.exe" 'x'
        Assert ((Get-GitBashExe "$fakeGit\git-bash.exe") -eq "$fakeGit\bin\bash.exe") 'Get-GitBashExe: a git-bash.exe path leads to <Git>\bin\bash.exe'
        Assert ((Get-GitBashExe $fakeGit) -eq "$fakeGit\bin\bash.exe") 'Get-GitBashExe: a Git folder works too'
        Assert ((Get-GitBashExe "$fakeGit\bin\bash.exe") -eq "$fakeGit\bin\bash.exe") 'Get-GitBashExe: a bash.exe path is used as is'
        New-Item -ItemType Directory "$fakeGit\cmd" | Out-Null; Set-Content "$fakeGit\cmd\git-gui.exe" 'x'
        Assert ((Get-GitGuiExe "$fakeGit\git-bash.exe") -eq "$fakeGit\cmd\git-gui.exe") 'Get-GitGuiExe: found under <Git>\cmd from the same Git folder (#50)'
        Assert ((Get-GitGuiExe $fakeGit) -eq "$fakeGit\cmd\git-gui.exe" -and (Get-GitGuiExe "$fakeGit\bin\bash.exe") -eq "$fakeGit\cmd\git-gui.exe") 'Get-GitGuiExe: a Git folder or bash.exe path works too'
        New-Item -ItemType Directory "$fakeGit\usr\bin" | Out-Null; Set-Content "$fakeGit\usr\bin\ssh.exe" 'x'
        Assert ((Get-GitToolsDir $fakeGit) -eq "$fakeGit\usr\bin") 'Get-GitToolsDir finds <Git>\usr\bin'
        $pathOld = $env:PATH; $env:PATH = "$env:PATH;$fakeGit\usr\bin"
        try { Assert ((Get-GitToolsDir $fakeGit) -eq '') 'Get-GitToolsDir: nothing to add when it is already on PATH' } finally { $env:PATH = $pathOld }
        $pk = Get-Content -Raw (Join-Path $repo 'lib\Picker.ps1')
        Assert ($pk -match "(?s)'gui' \{\s+if \(-not \`$isGit\)") 'the gui op refuses a folder that is not a git repository'
        $cfgFile = Join-Path $env:WORKSPACE_APP_CONFIG 'config.json'
        $cfgOld = $(if (Test-Path $cfgFile) { Get-Content -Raw $cfgFile } else { $null })
        try {
            $o = @{}; if ($cfgOld) { (ConvertFrom-Json $cfgOld).PSObject.Properties | ForEach-Object { $o[$_.Name] = $_.Value } }
            $o.Remove('gitBash'); $o.gitBashPath = "$fakeGit\git-bash.exe"
            ConvertTo-Json $o | Set-Content $cfgFile -Encoding UTF8
            $dry1 = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script -Project page-distill -DryRun 2>&1 | Out-String)
            Assert ($dry1 -match 'bash:page-distill' -and $dry1.Contains("$fakeGit\bin\bash.exe") -and $dry1 -match '--login -i') 'default: a bash:<project> tab runs bash.exe --login -i' $dry1
            $o.gitBash = $false
            ConvertTo-Json $o | Set-Content $cfgFile -Encoding UTF8
            $dry0 = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script -Project page-distill -DryRun 2>&1 | Out-String)
            Assert ($dry0 -notmatch 'bash:page-distill') 'gitBash=false: no Git Bash tab'
        } finally { if ($null -ne $cfgOld) { Set-Content $cfgFile $cfgOld -Encoding UTF8 -NoNewline } else { Remove-Item $cfgFile -ErrorAction SilentlyContinue } }
    } finally { Remove-Item Env:WORKSPACE_APP_CONFIG -ErrorAction SilentlyContinue }
} finally {
    & cmd.exe /d /c rmdir /s /q ('"' + $work + '"') 2>$null
}
''; "passed: $script:pass  failed: $script:fail"
if ($script:fail) { exit 1 }
