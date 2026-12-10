# Compiled C# helpers: compile once, keep the DLL, load it on later starts.
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

# Drop-in for `Add-Type -TypeDefinition`. The first start compiles the code to <settings>\cache\types-<hash>.dll (the hash covers the source,
# the references and the runtime, so a changed class gets a new file) and loads it; later starts only load that file, which is much faster than
# compiling. Anything that goes wrong (a locked-down machine that blocks loading DLLs from a user folder, a read-only profile, constrained
# language mode, a damaged file) falls back to the plain in-memory Add-Type, and a marker file (cache\unusable.txt, valid for this app version)
# stops later starts from paying for a failed attempt again. config.json "compileCache": false turns it off; deleting the cache folder resets it.
function Add-CachedType {
    param([Parameter(Position = 0, Mandatory)][string]$TypeDefinition, [string[]]$ReferencedAssemblies = @())
    $plain = @{ TypeDefinition = $TypeDefinition }
    if ($ReferencedAssemblies.Count) { $plain.ReferencedAssemblies = $ReferencedAssemblies }
    $dir = $null; $marker = $null
    try {
        if ($cfg.compileCache -eq $false -or $script:CompileCacheOff -or -not $ConfigDir) { Add-Type @plain; return }
        $dir = Join-Path $ConfigDir 'cache'; $marker = Join-Path $dir 'unusable.txt'
        if ((Test-Path -LiteralPath $marker) -and ((Get-Content -LiteralPath $marker -TotalCount 1 -ErrorAction SilentlyContinue) -eq $AppVersion)) { $script:CompileCacheOff = $true; Add-Type @plain; return }
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { $key = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($TypeDefinition + '|' + ($ReferencedAssemblies -join ',') + '|' + $PSVersionTable.CLRVersion + '|' + [Environment]::Is64BitProcess))) -replace '-', '').Substring(0, 16).ToLowerInvariant() } finally { $sha.Dispose() }
        $dll = Join-Path $dir "types-$key.dll"
        if (-not (Test-Path -LiteralPath $dll)) {
            New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop | Out-Null
            $tmp = Join-Path $dir ('build-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.dll')
            try { Add-Type @plain -OutputAssembly $tmp -ErrorAction Stop; Move-Item -LiteralPath $tmp -Destination $dll -ErrorAction Stop }
            catch { if (-not (Test-Path -LiteralPath $dll)) { throw }   # a second picker may have written the same file first: then use theirs
            } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }
        Add-Type -Path $dll -ErrorAction Stop
    } catch {
        $why = "$($_.Exception.Message)" -replace "\r?\n", ' '
        Write-AppLog "Compile cache not usable here, compiling in memory instead: $why"
        $script:CompileCacheOff = $true
        try { if ($marker) { if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop | Out-Null }; Set-Content -LiteralPath $marker -Value @($AppVersion, $why) -ErrorAction Stop } } catch { }
        Add-Type @plain
    }
}
