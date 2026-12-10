# Disk measuring, archive (zip, verify), restore and removing archives.
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

# Counts what is in a folder without following links (junctions and symlinks are counted, never entered): bytes, files, links, nested git repositories
# (a ".git" below the top folder outside node_modules, whose own commits would not be checked) and a size per top-level entry.
function Initialize-DiskType {
    if ('WoDisk' -as [type]) { return }
    Add-CachedType -TypeDefinition @'
using System; using System.Collections.Generic; using System.IO;
public static class WoDisk {
  public class Info {
    public long Bytes; public long Files; public long Dirs; public int Links; public int Errors;
    public List<string> NestedGit = new List<string>();
    public Dictionary<string, long[]> Top = new Dictionary<string, long[]>(StringComparer.OrdinalIgnoreCase);
  }
  static void AddTop(Info r, string top, long bytes, long files) {
    long[] t; if (!r.Top.TryGetValue(top, out t)) { t = new long[2]; r.Top[top] = t; }
    t[0] += bytes; t[1] += files;
  }
  public static Info Measure(string root) {
    Info r = new Info();
    string rootNorm = root.TrimEnd('\\');
    Stack<KeyValuePair<string, string>> todo = new Stack<KeyValuePair<string, string>>();
    todo.Push(new KeyValuePair<string, string>(rootNorm, ""));
    while (todo.Count > 0) {
      KeyValuePair<string, string> cur = todo.Pop();
      bool isRoot = string.Equals(cur.Key, rootNorm, StringComparison.OrdinalIgnoreCase);
      try {
        DirectoryInfo di = new DirectoryInfo(cur.Key);
        foreach (FileSystemInfo fi in di.EnumerateFileSystemInfos()) {
          string tn = isRoot ? fi.Name : cur.Value;
          FileAttributes a = fi.Attributes;
          if ((a & FileAttributes.ReparsePoint) != 0) { r.Links++; if (isRoot) AddTop(r, tn, 0, 0); continue; }
          if (!isRoot && fi.Name == ".git" && r.NestedGit.Count < 20 && cur.Key.IndexOf("\\node_modules\\", StringComparison.OrdinalIgnoreCase) < 0) r.NestedGit.Add(cur.Key);
          if ((a & FileAttributes.Directory) != 0) { r.Dirs++; AddTop(r, tn, 0, 0); todo.Push(new KeyValuePair<string, string>(fi.FullName, tn)); }
          else {
            long len = 0; try { len = ((FileInfo)fi).Length; } catch (Exception) { r.Errors++; }
            r.Files++; r.Bytes += len; AddTop(r, tn, len, 1);
          }
        }
      } catch (Exception) { r.Errors++; }
    }
    return r;
  }
}
'@
}

# \\?\ form of a path: lifts the 260-character limit (deep node_modules trees), which cmd's rmdir otherwise reports as success while leaving files behind.
function ConvertTo-LongPath([string]$p) {
    if ($p.StartsWith('\\?\')) { return $p }
    if ($p.StartsWith('\\')) { return '\\?\UNC\' + $p.Substring(2) }
    '\\?\' + $p
}

function Format-Bytes([double]$b) {
    if ($b -ge 1GB) { return ('{0:N1} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N0} MB' -f ($b / 1MB)) }
    if ($b -ge 1KB) { return ('{0:N0} KB' -f ($b / 1KB)) }
    '{0:N0} B' -f $b
}

# ---- archive: zip a project folder (one file instead of thousands, which is what a file-count quota needs) and prove the zip is complete.
# WoZip runs on its own thread (the UI polls its fields). It never follows or stores links, writes to "<zip>.partial" and only renames it to the
# final name after reading every entry back and re-counting the source (files, bytes, newest file time): a zip that fails any step is deleted.
# It only READS the project folder; the original is removed later, by the same confirmed delete as everywhere else.
function Initialize-ZipType {
    if ('WoZip' -as [type]) { return }
    Add-Type -AssemblyName System.IO.Compression
    Add-CachedType -ReferencedAssemblies 'System.IO.Compression' -TypeDefinition @'
using System; using System.Collections.Generic; using System.IO; using System.IO.Compression; using System.Text; using System.Threading;
public class WoZip {
  public string Src, Dst, Note, Error;
  public volatile bool Done, Cancel; public volatile int Phase;
  public long Files, Bytes, Dirs, Links, ExpectBytes, ZipBytes;
  public List<string> LinkNames = new List<string>();
  Thread th;
  public WoZip(string src, string dst, string note, long expectBytes) { Src = src.TrimEnd('\\'); Dst = dst; Note = note; ExpectBytes = expectBytes; }
  public void Start() { th = new Thread(Run); th.IsBackground = true; th.Start(); }
  static string LP(string p) { if (p.StartsWith("\\\\?\\")) return p; if (p.StartsWith("\\\\")) return "\\\\?\\UNC\\" + p.Substring(2); return "\\\\?\\" + p; }
  static void Tally(string root, out long files, out long bytes, out long newest) {
    files = 0; bytes = 0; newest = 0;
    Stack<string> todo = new Stack<string>(); todo.Push(root);
    while (todo.Count > 0) {
      DirectoryInfo di = new DirectoryInfo(LP(todo.Pop()));
      foreach (FileSystemInfo fi in di.EnumerateFileSystemInfos()) {
        if ((fi.Attributes & FileAttributes.ReparsePoint) != 0) continue;
        if ((fi.Attributes & FileAttributes.Directory) != 0) { todo.Push(fi.FullName); continue; }
        FileInfo f = (FileInfo)fi; files++; bytes += f.Length; long t = f.LastWriteTimeUtc.Ticks; if (t > newest) newest = t;
      }
    }
  }
  void Run() {
    string part = Dst + ".partial";
    try {
      if (File.Exists(Dst)) throw new IOException("The archive file already exists: " + Dst);
      string top = Path.GetFileName(Src); long newest = 0;
      byte[] buf = new byte[81920];
      using (FileStream fs = new FileStream(part, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
      using (ZipArchive za = new ZipArchive(fs, ZipArchiveMode.Create, false)) {
        ZipArchiveEntry me = za.CreateEntry(top + "/WRANGLER-ARCHIVE.txt", CompressionLevel.Optimal);
        using (StreamWriter w = new StreamWriter(me.Open(), new UTF8Encoding(false))) { w.Write(Note); }
        Stack<string[]> todo = new Stack<string[]>(); todo.Push(new string[] { Src, top });
        while (todo.Count > 0) {
          string[] cur = todo.Pop(); bool any = false;
          DirectoryInfo di = new DirectoryInfo(LP(cur[0]));
          foreach (FileSystemInfo fi in di.EnumerateFileSystemInfos()) {
            if (Cancel) throw new OperationCanceledException("Cancelled.");
            any = true; string rel = cur[1] + "/" + fi.Name;
            if ((fi.Attributes & FileAttributes.ReparsePoint) != 0) { Links++; if (LinkNames.Count < 50) LinkNames.Add(rel); continue; }
            if ((fi.Attributes & FileAttributes.Directory) != 0) { Dirs++; todo.Push(new string[] { fi.FullName, rel }); continue; }
            FileInfo f = (FileInfo)fi; long t = f.LastWriteTimeUtc.Ticks; if (t > newest) newest = t;
            ZipArchiveEntry en = za.CreateEntry(rel, CompressionLevel.Optimal);
            DateTime lw = f.LastWriteTime; if (lw.Year < 1980 || lw.Year > 2107) lw = new DateTime(1980, 1, 1);
            en.LastWriteTime = lw; long copied = 0;
            using (Stream o = en.Open())
            using (FileStream i = new FileStream(LP(f.FullName), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 81920)) {
              int n; while ((n = i.Read(buf, 0, buf.Length)) > 0) { if (Cancel) throw new OperationCanceledException("Cancelled."); o.Write(buf, 0, n); copied += n; Bytes += n; }
            }
            Files++;
          }
          if (!any && cur[1] != top) za.CreateEntry(cur[1] + "/");
        }
      }
      ZipBytes = new FileInfo(part).Length; Phase = 1;
      long vf = 0, vb = 0;
      using (FileStream fs = new FileStream(part, FileMode.Open, FileAccess.Read, FileShare.Read))
      using (ZipArchive za = new ZipArchive(fs, ZipArchiveMode.Read)) {
        foreach (ZipArchiveEntry e in za.Entries) {
          if (Cancel) throw new OperationCanceledException("Cancelled.");
          if (e.FullName.EndsWith("/") || e.FullName == top + "/WRANGLER-ARCHIVE.txt") continue;
          long got = 0; using (Stream s = e.Open()) { int n; while ((n = s.Read(buf, 0, buf.Length)) > 0) got += n; }
          if (got != e.Length) throw new IOException("Reading " + e.FullName + " back from the zip gave a different size.");
          vf++; vb += got;
        }
      }
      if (vf != Files || vb != Bytes) throw new IOException("The zip holds " + vf + " file(s) / " + vb + " bytes but " + Files + " file(s) / " + Bytes + " bytes were written.");
      long f2, b2, n2; Tally(Src, out f2, out b2, out n2);
      if (f2 != Files || b2 != Bytes || n2 != newest) throw new IOException("The folder changed while it was being archived (a file was added, removed or edited). Archive it again.");
      File.Move(part, Dst); Phase = 2;
    } catch (Exception ex) { Error = ex.Message; try { File.Delete(part); } catch (Exception) { } }
    Done = true;
  }
}
// Puts an archive back: extracts "<top>/..." from the zip into "<Dest>.restoring", checks the file count against the note, then renames it to Dest.
// Never overwrites (Dest must not exist), never deletes anything (a failed attempt leaves ".restoring" for the user to look at), never touches the zip.
public class WoUnzip {
  public string Zip, Dest, Top, Error;
  public long ExpectFiles, Files, Bytes, TotalFiles;
  public volatile bool Done, Cancel;
  Thread th;
  public WoUnzip(string zip, string dest, string top, long expectFiles) { Zip = zip; Dest = dest.TrimEnd('\\'); Top = top; ExpectFiles = expectFiles; }
  public void Start() { th = new Thread(Run); th.IsBackground = true; th.Start(); }
  static string LP(string p) { if (p.StartsWith("\\\\?\\")) return p; if (p.StartsWith("\\\\")) return "\\\\?\\UNC\\" + p.Substring(2); return "\\\\?\\" + p; }
  void Run() {
    string tmp = Dest + ".restoring";
    try {
      if (Directory.Exists(LP(Dest)) || File.Exists(LP(Dest))) throw new IOException("Something already exists at " + Dest + ". Nothing was restored.");
      if (Directory.Exists(LP(tmp))) throw new IOException("A leftover " + tmp + " exists from an earlier attempt. Look at it, remove it yourself, then restore again.");
      string prefix = Top + "/", note = prefix + "WRANGLER-ARCHIVE.txt"; byte[] buf = new byte[81920];
      Directory.CreateDirectory(LP(tmp));
      string tmpFull = tmp.TrimEnd('\\') + "\\";
      using (FileStream fs = new FileStream(LP(Zip), FileMode.Open, FileAccess.Read, FileShare.Read))
      using (ZipArchive za = new ZipArchive(fs, ZipArchiveMode.Read)) {
        foreach (ZipArchiveEntry e in za.Entries) { string n0 = e.FullName.Replace('\\', '/'); if (!n0.EndsWith("/") && n0 != note) TotalFiles++; }
        foreach (ZipArchiveEntry e in za.Entries) {
          if (Cancel) throw new OperationCanceledException("Cancelled.");
          string name = e.FullName.Replace('\\', '/');
          if (name == note) continue;
          if (!name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) throw new IOException("The zip holds an entry outside its project folder (" + e.FullName + "). Nothing was trusted; see " + tmp);
          string rel = name.Substring(prefix.Length);
          if (rel.Length == 0) continue;
          foreach (string seg in rel.Split('/')) { if (seg == ".." || seg.IndexOf(':') >= 0) throw new IOException("The zip holds an unsafe path (" + e.FullName + "). See " + tmp); }
          string target = tmpFull + rel.Replace('/', '\\').TrimEnd('\\');
          if (name.EndsWith("/")) { Directory.CreateDirectory(LP(target)); continue; }
          Directory.CreateDirectory(LP(Path.GetDirectoryName(target)));
          using (Stream s = e.Open())
          using (FileStream o = new FileStream(LP(target), FileMode.CreateNew, FileAccess.Write, FileShare.None, 81920)) {
            int n; while ((n = s.Read(buf, 0, buf.Length)) > 0) { if (Cancel) throw new OperationCanceledException("Cancelled."); o.Write(buf, 0, n); Bytes += n; }
          }
          try { File.SetLastWriteTime(LP(target), e.LastWriteTime.LocalDateTime); } catch (Exception) { }
          Files++;
        }
      }
      if (ExpectFiles >= 0 && Files != ExpectFiles) throw new IOException("The zip gave " + Files + " file(s) but its note says " + ExpectFiles + ". The files are in " + tmp + " for you to check; nothing was moved into place.");
      Directory.Move(LP(tmp), LP(Dest));
    } catch (Exception ex) { Error = ex.Message; }
    Done = true;
  }
}
'@
}

# PowerShell command that puts an archived folder back (shown in the confirm window, the log and the note inside the zip; never run by the app).
function Get-ArchiveRestoreCommand([string]$Zip, [string]$Dir) {
    $parent = Split-Path -Parent $Dir
    'powershell.exe -NoProfile -Command "Expand-Archive -LiteralPath ''' + ($Zip -replace "'", "''") + ''' -DestinationPath ''' + ($parent -replace "'", "''") + '''"'
}

# Starts restoring an archive on a background thread (poll .Done / .Error / .Files / .TotalFiles). Refuses an existing destination.
function Start-RestoreJob([string]$Zip, [string]$Dest, [string]$Top, [long]$ExpectFiles) {
    Initialize-ZipType
    $j = New-Object WoUnzip $Zip, $Dest, $Top, $ExpectFiles
    $j.Start(); $j
}

# Archives this app made: "<folder>-yyyyMMdd-HHmm[-n].zip" in each of $Folders (not recursive) that holds "<folder>/WRANGLER-ARCHIVE.txt".
# Cheap name test first, then only that one entry is read. Runs on the refresh runspace (listed in its $fns), so it uses nothing else from the script.
function Get-ArchiveZips([string[]]$Folders) {
    $out = @()
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { return $out }
    $seen = @{}
    foreach ($d in @($Folders)) {
        if (-not $d -or -not (Test-Path -LiteralPath $d -PathType Container)) { continue }
        foreach ($z in @(Get-ChildItem -LiteralPath $d -File -Filter '*.zip' -ErrorAction SilentlyContinue)) {
            $key = $z.FullName.ToLowerInvariant(); if ($seen.ContainsKey($key)) { continue }; $seen[$key] = $true
            if ($z.Name -notmatch '^(?<n>.+)-\d{8}-\d{4}(-\d+)?\.zip$') { continue }
            $top = $Matches['n']; $za = $null
            try {
                $za = [System.IO.Compression.ZipFile]::OpenRead($z.FullName)
                $e = $za.GetEntry($top + '/WRANGLER-ARCHIVE.txt')
                if (-not $e) { continue }
                $sr = New-Object System.IO.StreamReader($e.Open()); try { $note = $sr.ReadToEnd() } finally { $sr.Dispose() }
                $orig = ''; if ($note -match '(?m)^Original folder:\s*(.+?)\s*$') { $orig = $Matches[1] }
                $files = -1L; if ($note -match '(?m)^Files:\s*(\d+)') { $files = [long]$Matches[1] }
                $remote = ''; if ($note -match '(?m)^Remote:\s*(.+?)\s*$' -and $Matches[1] -ne '(none)') { $remote = $Matches[1] }
                $out += [pscustomobject]@{ Zip = $z.FullName; Top = $top; Original = $orig; Files = $files; Remote = $remote; ZipBytes = [long]$z.Length; Date = $z.LastWriteTime }
            } catch { } finally { if ($za) { $za.Dispose() } }
        }
    }
    $out
}

# Removes one archive zip (the picker's right-click > Remove archive). Only a file that is still an archive this app made, and only into the
# Recycle Bin (the shell asks if a file is too big for it), so it can be put back. Returns { Ok; Message }.
function Remove-ArchiveZip([string]$Zip) {
    $r = [pscustomobject]@{ Ok = $false; Message = '' }
    if (-not (Test-Path -LiteralPath $Zip -PathType Leaf)) { $r.Ok = $true; $r.Message = 'It was already gone.'; return $r }
    if ($DryRun) { $r.Message = "Dry run: would move $Zip to the Recycle Bin."; return $r }
    $still = @(Get-ArchiveZips @((Split-Path -Parent $Zip)) | Where-Object { [string]$_.Zip -ieq $Zip })
    if (-not $still.Count) { $r.Message = 'It is not (any longer) a zip this app made, so it was left alone.'; return $r }
    try {
        Add-Type -AssemblyName Microsoft.VisualBasic
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($Zip, [Microsoft.VisualBasic.FileIO.UIOption]::AllDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
    } catch { $r.Message = "Could not remove it: $($_.Exception.Message)"; return $r }
    if (Test-Path -LiteralPath $Zip) { $r.Message = 'It is still there (cancelled or refused).'; Write-AppLog "Remove archive: $Zip was not removed ($($r.Message))"; return $r }
    Write-AppLog "Remove archive: moved $Zip to the Recycle Bin."
    $r.Ok = $true; $r.Message = 'Moved to the Recycle Bin.'; $r
}

# Folders that can hold archives: the project roots, the parents of single project folders, and archiveFolder.
function Get-ArchiveSearchFolders {
    @(@($Roots) + @($ExtraProjects | ForEach-Object { Split-Path -Parent ([string]$_) }) + @([string]$cfg.archiveFolder) | Where-Object { $_ } | Select-Object -Unique)
}

# Turns Get-ArchiveZips results into the display-only list rows. Archives whose folder exists again are left out.
function ConvertTo-ArchivedRows($Archives) {
    $live = @()
    foreach ($a in @($Archives)) {
        if (-not $a -or -not $a.Zip) { continue }
        if ($a.Original -and (Test-Path -LiteralPath ([string]$a.Original))) { continue }
        if (Test-Path -LiteralPath (Join-Path (Split-Path -Parent ([string]$a.Zip)) ([string]$a.Top))) { continue }
        $live += $a
    }
    # One row per archived project: several zips of the same project (archived on different days) collapse into the newest, with the count shown.
    $arch = @()
    foreach ($g in @($live | Group-Object { ([string]$_.Top).ToLowerInvariant() })) {
        $zips = @($g.Group | Sort-Object { [datetime]$_.Date } -Descending); $a = $zips[0]; $dt = [datetime]$a.Date
        $label = $(if ($zips.Count -gt 1) { "$($a.Top) (archived, $($zips.Count) zips)" } else { "$($a.Top) (archived)" })
        $arch += [pscustomobject]@{ Name = $label; Path = [string]$a.Zip; LastActiveDt = $dt; Relative = (Format-Relative $dt); LastActive = $dt.ToString('yyyy-MM-dd HH:mm'); IsGit = $false; RemoteUrl = $null; Branch = ''; Dirty = $null; OriginHead = ''; HasUpstream = $false; Ahead = $null; BranchHint = ''; HasHistory = $false; HasPreset = $false; CostUsd = $null; CostText = ''; CostTip = ''; Archived = $true; Archive = $a; Zips = $zips }
    }
    @($arch | Sort-Object LastActiveDt -Descending)
}

# Starts zipping $Dir into $Zip on a background thread and returns the WoZip job (poll .Done / .Error / .Bytes / .Phase). Refuses a zip inside the folder itself.
function Start-ArchiveJob([string]$Dir, [string]$Zip, [long]$ExpectBytes, [string]$Note) {
    Initialize-ZipType
    $full = [System.IO.Path]::GetFullPath($Dir).TrimEnd('\'); $z = [System.IO.Path]::GetFullPath($Zip)
    if ($z.StartsWith($full + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "The archive would be inside the folder it archives ($z)." }
    $zd = Split-Path -Parent $z; if (-not (Test-Path -LiteralPath $zd)) { New-Item -ItemType Directory -Force -Path $zd | Out-Null }
    $j = New-Object WoZip $full, $z, $Note, $ExpectBytes
    $j.Start(); $j
}
