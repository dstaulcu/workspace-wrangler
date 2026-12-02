<#
.SYNOPSIS
    Creates the Desktop shortcut named for the app (assets\brand.json; idempotent: overwrites).
    Checks that Git and VS Code are installed first (stops with instructions if not).
    Optional -Project makes a per-project shortcut that skips the picker.
    Optional -StartMenu also puts the shortcut in the Start Menu, where right-click > Pin to taskbar gives a taskbar button with the app icon
    (Windows has no supported way for a script to pin to the taskbar itself).
#>
param(
    [string]$Name = $(try { [string](Get-Content -LiteralPath (Join-Path $PSScriptRoot 'assets\brand.json') -Raw -ErrorAction Stop | ConvertFrom-Json).name } catch { 'Workspace Wrangler' }),
    [string]$Project,
    [string]$Folder = [Environment]::GetFolderPath('Desktop'),
    [switch]$StartMenu,
    [switch]$SkipPrereqCheck
)

# Prerequisites: Git and Visual Studio Code are expected to be installed already. Stop and say so if not.
if (-not $SkipPrereqCheck) {
    $missing = @()
    if (-not (Get-Command git.exe -ErrorAction SilentlyContinue) -and
        -not (@("$env:ProgramFiles\Git\cmd\git.exe", "${env:ProgramFiles(x86)}\Git\cmd\git.exe", "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe") | Where-Object { Test-Path -LiteralPath $_ })) {
        $missing += 'Git for Windows (git.exe)  https://git-scm.com/download/win'
    }
    $vscode = @("$env:LOCALAPPDATA\Programs\Microsoft VS Code\Code.exe", "$env:ProgramFiles\Microsoft VS Code\Code.exe", "${env:ProgramFiles(x86)}\Microsoft VS Code\Code.exe")
    if (-not (Get-Command code.cmd -ErrorAction SilentlyContinue) -and -not (Get-Command code.exe -ErrorAction SilentlyContinue) -and
        -not ($vscode | Where-Object { Test-Path -LiteralPath $_ })) {
        $missing += 'Visual Studio Code  https://code.visualstudio.com/'
    }
    if ($missing) {
        Write-Warning "$Name expects these to be installed first:"
        $missing | ForEach-Object { Write-Warning "  - $_" }
        Write-Warning 'Install them, then run Install-Shortcut.ps1 again to continue (-SkipPrereqCheck overrides this check).'
        exit 1
    }
}

$script = Join-Path $PSScriptRoot 'Start-App.ps1'
# conhost --headless: with Windows Terminal as the default terminal, a plain hidden powershell.exe still leaves an empty terminal window behind.
$psArgs = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
if ($Project) { $psArgs += " -Project `"$Project`"" }

$wt = (Get-Command wt.exe -ErrorAction SilentlyContinue).Source
$sh = New-Object -ComObject WScript.Shell
$ico = Join-Path $PSScriptRoot 'assets\app.ico'

# The picker gives its window a taskbar identity (AppUserModelID, formula in Start-App.ps1: the app name without spaces + ".Picker"). Stamping the same
# id on the shortcut makes a taskbar pin of it own the running window, so the button shows the shortcut's icon instead of PowerShell's.
$appId = $null
if (-not $Project) {   # from the brand name (not -Name), exactly as Start-App.ps1 does, so a renamed shortcut still matches
    $brand = 'Workspace Wrangler'; try { $brand = [string](Get-Content -LiteralPath (Join-Path $PSScriptRoot 'assets\brand.json') -Raw -ErrorAction Stop | ConvertFrom-Json).name } catch { }
    $appId = ($brand -replace '[^A-Za-z0-9]', '') + '.Picker'
}
if ($appId -and -not ('WoLink' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class WoLink {
  [StructLayout(LayoutKind.Sequential, Pack = 4)] struct PROPERTYKEY { public Guid fmtid; public uint pid; }
  [StructLayout(LayoutKind.Sequential)] struct PROPVARIANT { public ushort vt, w1, w2, w3; public IntPtr p1, p2; }
  [ComImport, Guid("0000010b-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPersistFile {
    void GetClassID(out Guid g); [PreserveSig] int IsDirty();
    void Load([MarshalAs(UnmanagedType.LPWStr)] string f, uint mode); void Save([MarshalAs(UnmanagedType.LPWStr)] string f, [MarshalAs(UnmanagedType.Bool)] bool remember);
    void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string f); void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string f);
  }
  [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPropertyStore {
    [PreserveSig] int GetCount(out uint c); [PreserveSig] int GetAt(uint i, out PROPERTYKEY k);
    [PreserveSig] int GetValue(ref PROPERTYKEY k, out PROPVARIANT v); [PreserveSig] int SetValue(ref PROPERTYKEY k, ref PROPVARIANT v); [PreserveSig] int Commit();
  }
  // (InitPropVariantFromString is an inline helper, not a DLL export: fill the VT_LPWSTR variant by hand; PropVariantClear frees the string.)
  [DllImport("propsys.dll")] static extern int PropVariantToStringAlloc(ref PROPVARIANT v, out IntPtr s);
  [DllImport("ole32.dll")] static extern int PropVariantClear(ref PROPVARIANT v);
  static PROPERTYKEY Key() { PROPERTYKEY k; k.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"); k.pid = 5; return k; }   // PKEY_AppUserModel_ID
  static object Open(string lnk) {
    object o = Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("00021401-0000-0000-C000-000000000046")));   // CLSID_ShellLink
    ((IPersistFile)o).Load(lnk, 2);   // STGM_READWRITE
    return o;
  }
  public static void SetAppId(string lnk, string id) {
    object o = Open(lnk); IPropertyStore ps = (IPropertyStore)o; PROPERTYKEY k = Key(); PROPVARIANT v;
    v = new PROPVARIANT(); v.vt = 31; v.p1 = Marshal.StringToCoTaskMemUni(id);
    try { Marshal.ThrowExceptionForHR(ps.SetValue(ref k, ref v)); Marshal.ThrowExceptionForHR(ps.Commit()); } finally { PropVariantClear(ref v); }
    ((IPersistFile)o).Save(lnk, true);
    Marshal.ReleaseComObject(o);
  }
  public static string GetAppId(string lnk) {
    object o = Open(lnk); IPropertyStore ps = (IPropertyStore)o; PROPERTYKEY k = Key(); PROPVARIANT v;
    try { if (ps.GetValue(ref k, out v) != 0 || v.vt != 31) return ""; IntPtr s; PropVariantToStringAlloc(ref v, out s); string r = Marshal.PtrToStringUni(s); Marshal.FreeCoTaskMem(s); PropVariantClear(ref v); return r; }
    finally { Marshal.ReleaseComObject(o); }
  }
}
'@
}

function New-AppShortcut([string]$Dir) {
    $l = $sh.CreateShortcut((Join-Path $Dir "$Name.lnk"))
    $l.TargetPath = Join-Path $env:SystemRoot 'System32\conhost.exe'
    $l.Arguments = $psArgs
    $l.WorkingDirectory = $PSScriptRoot
    if (Test-Path -LiteralPath $ico) { $l.IconLocation = "$ico,0" } elseif ($wt) { $l.IconLocation = "$wt,0" }
    $l.Save()
    if ($appId) { try { [WoLink]::SetAppId($l.FullName, $appId) } catch { Write-Warning "Could not set the taskbar identity on $($l.FullName): $_" } }
    $l
}
$lnk = New-AppShortcut $Folder

# Retarget shortcuts left over from earlier script names (Start-WorkspaceOrchestrator.ps1, Start-WorkspaceWrangler.ps1), so they keep working.
# Also drop the old "Workspace Picker.lnk" (only if it is ours, and never the one just saved).
foreach ($f in @(Get-ChildItem -LiteralPath $Folder -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
    if ($f.FullName -ieq $lnk.FullName) { continue }
    try { $old = $sh.CreateShortcut($f.FullName) } catch { continue }
    if ($old.Arguments -notmatch 'Start-Workspace(Orchestrator|Wrangler)\.ps1') { continue }
    if ($f.Name -eq 'Workspace Picker.lnk' -and -not $Project -and $old.Arguments -match 'Start-WorkspaceOrchestrator\.ps1') { Remove-Item -LiteralPath $f.FullName; Write-Output "Removed old shortcut $($f.FullName)"; continue }
    $old.Arguments = $old.Arguments -replace 'Start-Workspace(Orchestrator|Wrangler)\.ps1', 'Start-App.ps1'
    if (Test-Path -LiteralPath $ico) { $old.IconLocation = "$ico,0" }   # the old wrangler.ico no longer exists
    $old.Save(); Write-Output "Updated old shortcut $($f.FullName)"
}
Write-Output "Created $($lnk.FullName)"
if ($StartMenu) {
    $sm = New-AppShortcut ([Environment]::GetFolderPath('Programs'))
    Write-Output "Created $($sm.FullName)  (open the Start Menu, find $Name, right-click > Pin to taskbar)"
}

# v0.6.0 created a separate "Wrangler - Cascade windows" shortcut for the hotkey. The hotkey is now built into the
# picker (config.json "hotkey"), so remove that shortcut from the Desktop / Start Menu if it is there.
foreach ($dir in @($Folder, [Environment]::GetFolderPath('Programs'))) {
    $legacyHk = Join-Path $dir 'Wrangler - Cascade windows.lnk'
    if (Test-Path -LiteralPath $legacyHk) { Remove-Item -LiteralPath $legacyHk -Force; Write-Output "Removed old hotkey shortcut $legacyHk (the hotkey is now built into the picker)" }
}
