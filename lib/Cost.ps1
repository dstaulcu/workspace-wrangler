# Claude Code cost: prices, transcript usage, the cost ledger.
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

# ---------------------------------------------------------------- project cost (opt-in; reads Claude Code's local session files)
# Claude Code logs every API reply (model + token usage) in ~\.claude\projects\<folder>\<session>.jsonl, subagents in <session>\subagents\.
# We turn that into an estimated API-equivalent cost per project. Token counts are kept in our own ledger (costs.json) so totals survive
# Claude Code's cleanup of old transcripts; dollars are computed when shown, so the price table can be updated.
function ConvertTo-PriceModelId([string]$m) { (($m -replace '\[[^\]]*\]$', '') -replace '-\d{8}$', '').ToLowerInvariant() }

function Get-ModelPrices {
    $p = @{ Models = @{}; WebPer1000 = 10.0; FastMult = 2.0 }
    foreach ($f in @((Join-Path $script:AppRoot 'assets\model-prices.json'), (Join-Path $ConfigDir 'model-prices.json'))) {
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

function Set-RowCost($Row) {
    $Row.CostUsd = $null; $Row.CostText = ''; $Row.CostTip = ''
    if (-not $script:CostOn) { return }
    $enc = ([string]$Row.Path) -replace '[^A-Za-z0-9]', '-'
    $s = Get-ProjectCostSummary $script:CostLedger $enc $script:Prices
    if (-not $s.Sessions) { return }
    $Row.CostUsd = $s.Total; $Row.CostTip = $s.Tip
    $Row.CostText = $(if ($s.Incomplete) { '~' } else { '' }) + '$' + $s.Total.ToString('N2')
}
