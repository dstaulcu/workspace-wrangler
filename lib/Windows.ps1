# Windows Terminal: finding open tabs, saved window layouts, arranging windows, the global hotkey, switching to a project.
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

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
    Add-CachedType @'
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
    Add-CachedType -ReferencedAssemblies System.Windows.Forms -TypeDefinition @"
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
