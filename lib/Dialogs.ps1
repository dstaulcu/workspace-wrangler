# The dialog windows.
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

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
        $ok = @($rs | Where-Object { ($_.Verdict -eq 'Safe' -or $_.Verdict -eq 'Review') -and -not $ctx.Arc.ContainsKey([string]$_.Path) -and -not ($ctx.Del.ContainsKey([string]$_.Path) -and $ctx.Del[[string]$_.Path].Stage -eq 'done') })   # a folder this window already deleted stays listed; it is not offered again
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

# ---------------------------------------------------------------- branding images, splash, About
# Reads an image from assets\ into memory (so the file is never locked). Returns $null if it is missing or unreadable.
function Get-ArtImage([string]$Name) {
    try {
        Add-Type -AssemblyName System.Drawing
        $f = Join-Path $script:AppRoot "assets\$Name"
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
        $full = Join-Path $script:AppRoot 'assets\concept.jpg'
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
        if (-not ('WoCue' -as [type])) { Add-CachedType -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class WoCue { [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, string l); }' }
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
