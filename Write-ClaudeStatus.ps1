<#
.SYNOPSIS
    Claude Code hook for the picker's opt-in Status column (config showStatus). Not meant to be run by hand.

.DESCRIPTION
    When showStatus is on, the picker starts each Claude session with `--settings <settings folder>\status-hooks.json`.
    Those hooks call this script with the state that event means:
      UserPromptSubmit -> working, Notification / AskUserQuestion / ExitPlanMode -> waiting (needs you),
      Stop -> done, SessionEnd -> ended (removes the file).
    It writes one small JSON file per project to -Dir: { project, state, time, session, transcript, detail }.
    The project is $env:WORKSPACE_APP_PROJECT (set by the picker in the Claude tab), else the hook's cwd.
    Nothing is sent anywhere. It prints nothing (a UserPromptSubmit hook's output would reach Claude) and always exits 0,
    so a problem here can never block Claude.
#>
param([string]$Dir, [string]$State)
try {
    $raw = ''; try { $raw = [Console]::In.ReadToEnd() } catch { }
    $j = $null; if ($raw) { try { $j = $raw | ConvertFrom-Json } catch { } }
    $proj = [string]$env:WORKSPACE_APP_PROJECT
    if (-not $proj -and $j -and $j.cwd) { $proj = [string]$j.cwd }
    if (-not $Dir -or -not $proj -or -not $State) { exit 0 }
    $proj = $proj.TrimEnd('\', '/')
    $file = Join-Path $Dir ((($proj -replace '[^A-Za-z0-9]', '-')) + '.json')
    if ($State -eq 'ended') { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue; exit 0 }
    $detail = ''
    if ($State -eq 'waiting' -and $j) {
        $type = [string]$j.notification_type; $msg = [string]$j.message
        # The "idle for a while" reminder comes after Stop: Claude is done and simply waiting for the next prompt, so keep "done".
        if ($type -eq 'idle_prompt' -or $type -eq 'auth_success' -or (-not $type -and $msg -match 'waiting for your input')) { exit 0 }
        if ($msg) { $detail = $msg }
        elseif ($j.tool_name -eq 'AskUserQuestion') { $detail = 'Claude asked you a question.' }
        elseif ($j.tool_name -eq 'ExitPlanMode') { $detail = 'Claude has a plan for you to approve.' }
    }
    $o = [ordered]@{
        project    = $proj
        state      = $State
        time       = (Get-Date).ToUniversalTime().ToString('o')
        session    = $(if ($j) { [string]$j.session_id } else { '' })
        transcript = $(if ($j) { [string]$j.transcript_path } else { '' })
        detail     = $detail
    }
    if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Force -Path $Dir | Out-Null }
    # Write a temp file and move it over, so the picker never reads half a file.
    $tmp = "$file.$PID.tmp"
    [IO.File]::WriteAllText($tmp, (New-Object psobject -Property $o | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $file -Force
} catch { }
exit 0
