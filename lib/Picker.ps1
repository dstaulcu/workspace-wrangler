# The main picker window and the actions behind it (launching, new/rename project, launch options).
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

# Opens the cleanup window for the picker (Mode 'selected': the rows you right-clicked; 'discover': candidates among every row). $CleanupFn is built in the main flow.
function Invoke-PickerCleanup($OwnerForm, $PickRows, [string]$Mode, [string[]]$OpenNames) {
    $all = @($script:rows | ForEach-Object { [string]$_.Path })
    $opts = @{
        Mode = $Mode; Days = $(if ($Mode -eq 'discover') { [int]$cfg.cleanupDays } else { 0 }); IdleDays = [int]$cfg.archiveIdleDays; Parallel = [Math]::Max(1, [Math]::Min(8, [int]$cfg.cleanupParallel))
        Open = @($OpenNames); Parents = @($Roots); Folders = @($ExtraProjects); AppPaths = @($script:AppRoot, $ConfigDir); QuotaGB = [double]$cfg.quotaGB; QuotaFiles = [double]$cfg.quotaFiles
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
        'gui' {
            if (-not $isGit) { return 'Not a git repository.' }
            $exe = Get-GitGuiExe ([string]$cfg.gitBashPath)
            if (-not $exe) { return 'Git GUI (git-gui.exe) was not found. It ships with Git for Windows; set gitBashPath in config.json if Git is installed somewhere unusual.' }
            if ($DryRun) { return "Dry run: would start $exe in $($Row.Path)" }
            try { [void](Start-Process -FilePath $exe -WorkingDirectory $Row.Path -PassThru) } catch { return "Could not start Git GUI: $($_.Exception.Message)" }
            return "Opened Git GUI for $($Row.Name)."
        }
        'init' {
            $ans =[System.Windows.Forms.MessageBox]::Show($OwnerForm, "Run 'git init' in this folder?`n`n$($Row.Path)", 'Initialize local repository', 'YesNo', 'Question')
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
        ConfigExample = Join-Path $script:AppRoot 'config.example.json'
        PresetFile = Join-Path $ConfigDir 'presets.json'
        PresetExample = Join-Path $script:AppRoot 'presets.example.json'
        Themed  = [bool]('WoTheme' -as [type])   # light/dark support loaded (Initialize-Theme); colors then come from [WoTheme]
    }
    foreach ($r in $Rows) { if ($r.RemoteUrl) { $ctx.Remote[$r.Path] = $r.RemoteUrl } }
    foreach ($p in $Preselect)    { [void]$ctx.Sel.Add($p) }   # e.g. a project just made with New project; nothing else starts selected
    $ctx.LastSession = @($LastSession | Where-Object { $_ })
    $ctx.Archived = @(); $ctx.ArchivedMap = @{}   # zips this app made whose folder is gone: shown beside the projects, never part of $Rows
    $ctx.SelectAfter = @(); $ctx.AfterNote = ''; $ctx.RefreshAgain = $false   # an in-place reload (New/Rename project, Projects folders, Hidden folders) asks for these when its refresh finishes
    $ctx.CleanupDays = $(if ($Actions -and $null -ne $Actions.CleanupDays) { [int]$Actions.CleanupDays } else { 90 })   # idle days after which a project shows under 'Cleanup candidates'

    $form = New-ThemedForm
    $iconFile = Join-Path $script:AppRoot 'assets\app.ico'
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
    # Optional Status column (last, after Remote): what Claude in an open project is doing. StatusCol is -1 when off.
    $ctx.StatusOn = [bool]($Actions -and $Actions.StatusOn); $ctx.StatusNotify = [bool]($Actions -and $Actions.StatusNotify)
    $ctx.SkipForeground = [bool]($Actions -and $Actions.SkipForeground)
    $ctx.SpeakOn = [bool]($Actions -and $Actions.SpeakOn); $ctx.SpeakVoice = $(if ($Actions) { [string]$Actions.SpeakVoice } else { '' })   # speakStatus / speakVoice: read the same events aloud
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
        # Cell tooltips: the main/master branch hint (column 5).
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
        elseif ($hit.Item -and $col -eq 5) {
            $cp = [string]$hit.Item.Tag + '|' + $col
            $r0 = $Rows | Where-Object { $_.Path -eq [string]$hit.Item.Tag } | Select-Object -First 1
            if ($r0) { $tipText = [string]$r0.BranchHint }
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
                default { { $_.Name } }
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
                    if (-not $first -and ($ctx.StatusNotify -or $ctx.SpeakOn)) {
                        foreach ($k in $now.Keys) {
                            $n1 = $now[$k]; $o1 = $old[$k]
                            if ($n1.State -ne 'waiting' -and $n1.State -ne 'done') { continue }
                            if ($o1 -and $o1.State -eq $n1.State) { continue }
                            $row = $Rows | Where-Object { ([string]$_.Path).TrimEnd('\').ToLowerInvariant() -eq $k } | Select-Object -First 1
                            if (-not $row) { continue }
                            if (-not ($ctx.Running.Contains($row.Name) -or $n1.Time -gt $ctx.RunningAt)) { continue }
                            if ($ctx.SkipForeground) {   # optional (skipForeground): stay quiet for the project whose terminal is in front
                                $fg = ''; try { $fg = [string](& $Actions.ForegroundTitle) } catch { }
                                if ($fg -ieq "cc:$($row.Name)" -or $fg -ieq "sh:$($row.Name)") { continue }
                            }
                            $ctx.NotifyName = $row.Name
                            if ($n1.State -eq 'waiting') { $title = "$($row.Name) needs you"; $body = $n1.Detail; if (-not $body) { $body = 'Claude is waiting for you.' } }
                            else { $title = "$($row.Name) is done"; $body = 'Claude finished its turn.' }
                            if ($ctx.StatusNotify) { $notify.ShowBalloonTip(8000, $title, ($body + ' Click to switch to it.'), [System.Windows.Forms.ToolTipIcon]::Info) }
                            if ($ctx.SpeakOn -and $Actions.Speak) { try { & $Actions.Speak $row.Name ([string]$n1.State) $ctx.SpeakVoice } catch { Write-AppLog "speech failed: $_" } }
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
        if ($ctx.SortCol -eq $c) { $ctx.SortDesc = -not $ctx.SortDesc } else { $ctx.SortCol = $c; $ctx.SortDesc = ($c -in 1, 2, 3) -or ($ctx.StatusOn -and $c -eq $ctx.StatusCol) }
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
        $status.Text = ('{0} open project(s); {1} project(s) refreshed{2}.' -f $ctx.Running.Count, @($Rows).Count, $extra)
        if ($ctx.SelectAfter.Count) { & $setSelection @($ctx.SelectAfter | Where-Object { $live.ContainsKey([string]$_) }); if (-not $ctx.RefreshAgain) { $ctx.SelectAfter = @() } }   # a queued refresh will see folders this one missed   # e.g. the project New project just made
        if ($ctx.AfterNote -and -not $ctx.RefreshAgain) { $status.Text = $ctx.AfterNote + ' ' + $status.Text; $ctx.AfterNote = '' }
        if ($ctx.RefreshAgain) { $ctx.RefreshAgain = $false; & $ctx.DoRefresh }
    }.GetNewClosure())
    $doRefresh = {
        & $refresh
        if ($ctx.FactsTask) { $ctx.RefreshAgain = $true; return }   # one is running: run another as soon as it ends (the list may have changed since it looked)
        $task = $null
        try { if ($OnFactsStart) { $task = & $OnFactsStart } } catch { $status.Text = "Could not refresh: $($_.Exception.Message)"; return }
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
        if ($msg -and $msg -ne 'Cancelled.' -and $msg -notmatch '^Opened') {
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
        $mGui = $items.Add('Open Git GUI')
        if (-not $row) {
            foreach ($mi in @($mOpen, $mInit, $mRemote, $mUrl, $mPush, $mRen, $mGui)) { $mi.Enabled = $false; $mi.ToolTipText = 'Select a project first.' }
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
        $mGui.Enabled = [bool]$isGit
        $mGui.ToolTipText = $(if ($isGit) { 'Open Git GUI (git gui) on this project for staging hunks, amending, history and other advanced work. Nothing changes until you do it there.' } else { 'Not a git repository.' })
        $mGui.Tag = @{ Fn = $runGit; A = @('gui', '') }; $mGui.Add_Click($menuClick)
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
        # The dialog made zips: look for them now (an archived project whose folder was then deleted becomes an archived row), without a full Refresh.
        if (@($res.Archived).Count -and -not $ctx.ArcTask -and $Actions -and $Actions.ArchivesStart) {
            try { $ctx.ArcTask = & $Actions.ArchivesStart; $arcTimer.Start() } catch { Write-AppLog "archive scan did not start: $_" }
        }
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
    $miStatus = $menu.Items.Add('Show Claude status (working / needs you / done)'); $miStatus.CheckOnClick = $false
    $miNotify = $menu.Items.Add('Notify when a project needs you'); $miNotify.CheckOnClick = $false
    $miSpeak = $menu.Items.Add('Speak status changes'); $miSpeak.CheckOnClick = $false
    $miVoice = $menu.Items.Add('Voice...')
    $miSkipFg = $menu.Items.Add('Skip the project in front'); $miSkipFg.CheckOnClick = $false
    $miTheme = New-Object System.Windows.Forms.ToolStripMenuItem 'Theme'; [void]$menu.Items.Add($miTheme)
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
    # Settings > Speak status changes / Voice...: the same needs-you and done events, read aloud with the Windows speech engine (off by default).
    $miSpeak.Checked = ($ctx.StatusOn -and $ctx.SpeakOn); $miSpeak.Enabled = $ctx.StatusOn
    $miSpeak.ToolTipText = 'With Show Claude status on: say aloud when an open project needs you or is done (not for the one whose terminal is in front). Works with or without the notification.'
    $miSpeak.Add_Click({
        $ctx.SpeakOn = -not $ctx.SpeakOn; $miSpeak.Checked = $ctx.SpeakOn
        if ($Actions -and $Actions.SetSpeak) { & $Actions.SetSpeak $ctx.SpeakOn }
        $status.Text = $(if ($ctx.SpeakOn) { 'Speaking on: you will hear when a project needs you or is done.' } else { 'Speaking off.' })
    }.GetNewClosure())
    $miSkipFg.Checked = $ctx.SkipForeground; $miSkipFg.Enabled = $ctx.StatusOn
    $miSkipFg.ToolTipText = 'Stay quiet (no notification, no speech) for a project whose terminal is the window in front. Off by default: you hear about every change.'
    $miSkipFg.Add_Click({
        $ctx.SkipForeground = -not $ctx.SkipForeground; $miSkipFg.Checked = $ctx.SkipForeground
        if ($Actions -and $Actions.SetSkipForeground) { & $Actions.SetSkipForeground $ctx.SkipForeground }
        $status.Text = $(if ($ctx.SkipForeground) { 'Announcements skip the project whose terminal is in front.' } else { 'Announcements include the project whose terminal is in front.' })
    }.GetNewClosure())
    $miVoice.ToolTipText = 'Choose which installed voice reads the announcements, and try it out.'
    $miVoice.Add_Click({
        if (-not $Actions -or -not $Actions.PickVoice) { return }
        $voices = @(& $Actions.Voices)
        $pick = & $Actions.PickVoice $form $voices $ctx.SpeakVoice $Actions.Say
        if ($null -ne $pick) {
            $ctx.SpeakVoice = [string]$pick
            if ($Actions.SetVoice) { & $Actions.SetVoice $ctx.SpeakVoice }
            $status.Text = $(if ($ctx.SpeakVoice) { 'Voice: ' + $ctx.SpeakVoice + '.' } else { 'Voice: the Windows default.' })
        }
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
        if ($ctx.SpeakOn -and $Actions -and $Actions.Greet) { try { & $Actions.Greet $ctx.SpeakVoice } catch { Write-AppLog "speech failed: $_" } }   # a tip of the hat on startup
        $form.TopMost = $true; $form.Activate(); $form.TopMost = $false
        $filterBox.Focus(); & $refresh
        $nLast = @(& $ctx.LastRows).Count
        if ($nLast -and $ctx.Sel.Count -eq 0) { $status.Text += " Right-click the list for Reopen last session ($nLast project(s))." }
        if ($Actions -and $Actions.ArchivesStart) {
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
            Add-StartupMark 'picker setup'; Initialize-HotkeyType; Add-StartupMark 'hotkey compile'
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
        $pBash  = [bool]$cfg.gitBash; if ($preset -and $null -ne $preset.gitBash) { $pBash = [bool]$preset.gitBash }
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
            # Git's Unix tools (ssh, less, grep...) go on the END of PATH so Windows' own find/sort still win.
            if ($cfg.gitToolsOnPath -ne $false) {
                $tools = Get-GitToolsDir ([string]$cfg.gitBashPath)
                if ($tools) { $addPath = "`$env:PATH += ('\;' + $(ConvertTo-PsLiteral $tools))"; if ($shellCmd) { $shellCmd = "$addPath\; $shellCmd" } else { $shellCmd = $addPath } }
            }
            $pc += New-TabClause "sh:$($p.Name)" $p.Path $shellCmd $color
        }
        if ($pBash -and $Mode -eq 'both') {
            # Git Bash tab: bash.exe from the Git install, started in the project folder (CHERE_INVOKING keeps the login shell there). Title bash:<project> so tab detection ignores it.
            $bashExe = Get-GitBashExe ([string]$cfg.gitBashPath)
            if ($bashExe) { $pc += New-TabClause "bash:$($p.Name)" $p.Path ('$env:CHERE_INVOKING = ''1''\; & ' + (ConvertTo-PsLiteral $bashExe) + ' --login -i\; exit') $color }
            else { Write-Warning 'Git Bash tab skipped: Git for Windows (bin\bash.exe) was not found. Set gitBashPath in config.json.' }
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
    $readmeOk = $false
    if ($Opts.Readme) { try { Set-Content -LiteralPath (Join-Path $path 'README.md') -Value "# $($Opts.Name)`r`n" -Encoding UTF8; $notes += 'added README.md'; $readmeOk = $true } catch { $notes += "README failed: $_" } }
    # Initial commit (git init + README): the project then has a commit, so Create remote can push it, and a README that arrives from the remote later
    # builds on this history instead of colliding with an untracked file. If the commit fails (e.g. no user.name / user.email), the README stays untracked.
    if ($Opts.InitialCommit -and $Opts.GitInit -and $readmeOk -and (Test-Path -LiteralPath (Join-Path $path '.git'))) {
        & git -c core.fsmonitor=false -C $path add -- README.md 2>&1 | Out-Null
        $co = (& git -c core.fsmonitor=false -C $path commit -m 'Initial commit' 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
        if ($LASTEXITCODE -eq 0) { $notes += 'made the initial commit' }
        else { $notes += "the initial commit failed, so README.md is left uncommitted ($((($co -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1))))" }
    }    $state.select = @($path); Save-State         # selected in the list (the in-place reload does this once its refresh finishes; this is the fallback for a restart) (last session is left alone)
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
        try { Move-Item -LiteralPath $oldH -Destination $newH -ErrorAction Stop; $notes += 'moved its Claude history' } catch { $notes += "could not move its Claude history ($_)" }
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

function Invoke-PickerLaunchOptions($Row, $OwnerForm) {
    $o = Show-LaunchOptionsDialog $OwnerForm $Row
    if (-not $o) { return [pscustomobject]@{ Ok = $false; Message = 'Cancelled.' } }
    try {
        Save-ProjectPreset $Row.Name @{ claudeArgs = $o.ClaudeArgs; shell = $o.Shell; gitBash = $o.GitBash; diff = $o.Diff; startupCommand = $o.Startup; urls = @($o.Urls); tabColor = $o.Color }
        $Row.HasPreset = [bool](Get-Preset $Row.Name)
        [pscustomobject]@{ Ok = $true; Message = "Saved launch options for $($Row.Name). They apply the next time it is launched." }
    } catch { [pscustomobject]@{ Ok = $false; Message = "Could not save launch options: $_" } }
}
