# SIGNAL - catch up conversation records that were never sent (window closed with X: no SessionEnd hook ran).
# 0.1.10 collect-pathfix copy of transcript-catchup.ps1 (12-16 - path check: <CLAUDE_CONFIG_DIR>\projects root + short 8.3 names + reason word). The original file stays unchanged so the 0.1.4-0.1.9 bundles keep their hashes; the v2 scripts call each other (catchup / periodic start transcript-send-v2.ps1).
# Proposal Buzz 12-07 0951 (Randoring) - a gap fix of the approved transcript collection (transcript-send.ps1, CEO 12-01).
# This script NEVER sends anything itself and never reads a transcript's content beyond its first 64 KB (only to find the "cwd" field).
# It only writes the same small pointer files that transcript-send.ps1 writes in hook mode, into the same queue
# (~/.signal/transcript-queue/claude-<session>.json, reason "catchup"), and then starts transcript-send.ps1 -Run (detached), which does
# everything else exactly as at a session end (probe, switch / acceptance check, masking, parts, statuses, path checks, 7-day drop).
#
# Two hook lines (Windows only - no sh pair):
#   -Event end   (SessionEnd)   : writes a "seen" mark ~/.signal/transcript-seen/<session>.json { len, known, at } for the session that just ended
#                                 (that session is sent by transcript-send.ps1 at the same moment). Returns at once. A
#                                 catch-up mark (or a periodic mark of transcript-periodic.ps1 - 12-13) shorter than the file is kept,
#                                 so the next scan sends the session once more (Fable 12-07).
#   -Event start (SessionStart, matcher startup|resume|clear): drains stdin, starts a detached copy with -Scan, returns at once.
#                                 Prints nothing (SessionStart stdout would be added to the conversation).
# Scan (detached, below-normal priority, at most 20 s, one at a time, at most once per 10 minutes):
#   - only when transcript-send has an acceptance time (~/.signal/transcript-send.json accept_since: the server took records before) and
#     is not stopped for today; a key file (~/.claude/cios-pcc.json) must exist. No acceptance time = nothing (no back-filling - review 12-01 N2).
#   - looks only at <home>\.claude\projects\<folder>\<session>.jsonl (one level, no junction / symbolic link / reparse point,
#     names agent-* skipped), changed within the last 3 days AND after the acceptance time AND at least 15 minutes ago
#     (NOTE: a window that is still open but has been quiet for 15 minutes IS sent up to that point, and so are records of
#     non-interactive runs - claude -p / scheduled or headless runs - that never had a session end; the rest of an open window
#     goes later, at its session end or at a later scan), 1 byte .. 100 MiB, not the session that is starting now.
#   - skipped when: a pointer for that session is already queued (its saved progress is never overwritten), or a seen mark covers it
#     (a known mark length >= file length; with an unknown length: the file was last written no later than 2 minutes after the mark).
#     Covered sessions are dropped while listing, before the 200-candidate cap.
#   - newest first, at most 5 sessions per scan; each queued one gets a seen mark { len, at } (so it is not queued again unless it grows).
#   - then, when the queue holds any pointer, starts transcript-send.ps1 -Run (detached). Seen marks older than 10 days are removed.
# Server side (POST /api/personal-cc/transcripts): the same part with the same text -> 200 same (no new row), a grown part -> replaced,
#   a shrunk session -> 409 (nothing deleted). So a session sent twice is never stored twice.
# Log: ~/.signal/transcript-catchup.log (counts only - never names or content).
# Tests: -DryRun -TestHome <folder> uses <folder> as the home folder (never the real one) and writes would-run into <folder>\.signal\run.log
#   instead of starting transcript-send.ps1. -TestNow <ISO time> replaces now.
# 12-16 (0.1.10 collect-pathfix): the records may also live in <CLAUDE_CONFIG_DIR>\projects (the Claude desktop app) - both roots are
#   looked at (same one-level, no-link rules); short 8.3 names are made long before comparing. Tests: -TestConfigDir <folder> stands for
#   CLAUDE_CONFIG_DIR (the real variable is not read in a test).
# Keep this file ASCII only (Windows PowerShell 5.1).
param([string]$Event = '', [switch]$Scan, [string]$Current = '', [switch]$DryRun, [string]$TestHome, [string]$TestNow, [string]$TestConfigDir)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows -and -not $DryRun) { exit 0 }
$homeDir = $HOME
$test = [bool]($DryRun -and $TestHome)
if ($test) {
  $realHome = [IO.Path]::GetFullPath($HOME).TrimEnd('\')
  $th = [IO.Path]::GetFullPath($TestHome).TrimEnd('\')
  if ($th.Equals($realHome, [StringComparison]::OrdinalIgnoreCase)) { [Console]::Error.WriteLine('test home refused: it is the real home'); exit 2 }
  $homeDir = $th
}
elseif ($DryRun) { exit 0 }
$stateDir = Join-Path $homeDir '.signal'
$queueDir = Join-Path $stateDir 'transcript-queue'
$seenDir = Join-Path $stateDir 'transcript-seen'
$sendState = Join-Path $stateDir 'transcript-send.json'
$logFile = Join-Path $stateDir 'transcript-catchup.log'
$lockFile = Join-Path $stateDir 'transcript-catchup.lock'
$stampFile = Join-Path $stateDir 'transcript-catchup.stamp'
$root = Join-Path (Join-Path $homeDir '.claude') 'projects'
# 12-16 - all roots: <home>\.claude\projects + <CLAUDE_CONFIG_DIR>\projects (plain local absolute folder only; tests: -TestConfigDir)
$roots = New-Object System.Collections.Generic.List[string]
$roots.Add($root)
# 12-16 Fable M2 / L1 / L2 - <CLAUDE_CONFIG_DIR>\projects is taken only when CLAUDE_CONFIG_DIR is a plain local folder on a drive letter that is
#   not a drive root, not the home folder itself, and not <home>\.claude (same root twice). state: unset / refused / same / set.
function CfgProjects([string]$cfg, [string]$homeDir) {
  $o = @{ state = 'unset'; root = $null; under = $false }
  if (-not $cfg) { return $o }
  $o.state = 'refused'
  if (-not ($cfg -match '^[A-Za-z]:\\') -or $cfg.IndexOf(':', 2) -ge 0) { return $o }
  try { $c = [IO.Path]::GetFullPath($cfg).TrimEnd('\'); $h = [IO.Path]::GetFullPath($homeDir).TrimEnd('\') } catch { return $o }
  if ($c.Length -le 2) { return $o }
  if ($c.Equals($h, [StringComparison]::OrdinalIgnoreCase)) { return $o }
  $o.under = $c.StartsWith($h + '\', [StringComparison]::OrdinalIgnoreCase)
  $cr = Join-Path $c 'projects'
  if ($cr.Equals((Join-Path (Join-Path $h '.claude') 'projects'), [StringComparison]::OrdinalIgnoreCase)) { $o.state = 'same'; return $o }
  $o.state = 'set'; $o.root = $cr
  return $o
}
# a record under the CLAUDE_CONFIG_DIR root must be named <uuid>.jsonl (Fable M2)
$uuidName = '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jsonl$'
$cfg = if ($test) { $TestConfigDir } elseif (-not $DryRun) { [string]$env:CLAUDE_CONFIG_DIR } else { '' }
$cfgRoot = (CfgProjects $cfg $homeDir).root
if ($cfgRoot) { $roots.Add($cfgRoot) }
function IsCfgPath([string]$x) { return [bool]($cfgRoot -and $x -and $x.StartsWith($cfgRoot + '\', [StringComparison]::OrdinalIgnoreCase)) }
$sidOk = '^[A-Za-z0-9._:-]{1,100}\z'   # \z: no trailing newline accepted (Fable 12-07 OPTIONAL)
$lookDays = 3
$quietMin = 15
$markGraceSec = 120
$maxQueue = 5
$maxBytes = 104857600
$everyMin = 10
$deadlineSec = 20
$scanSec = 12           # listing stops here; publishing has the rest of the 20 s
$maxLook = 20000        # .jsonl files looked at per scan
$maxCands = 200         # newest candidates kept in memory
$maxTidy = 2000         # seen marks looked at for clean-up per scan
$seenKeepDays = 10

function Log($m) {
  try {
    if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    if ((Test-Path -LiteralPath $logFile) -and ((Get-Item -LiteralPath $logFile).Length -gt 256KB)) { Clear-Content -LiteralPath $logFile }
    Add-Content -LiteralPath $logFile -Value ("{0} {1}" -f (Get-Date -Format s), $m) -Encoding UTF8
  } catch {}
}
function NowUtc {
  if ($test -and $TestNow) { return [DateTime]::Parse($TestNow, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) }
  return [DateTime]::UtcNow
}
function IsLink($item) { return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint) }
function WriteJson($file, $o) { [IO.File]::WriteAllText($file, ($o | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false))) }
function ReadJson($file) {
  try { if (Test-Path -LiteralPath $file) { return ([IO.File]::ReadAllText($file, [Text.Encoding]::UTF8) | ConvertFrom-Json) } } catch {}
  return $null
}
function ParseUtc([string]$s) {
  try { return [DateTime]::Parse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) } catch { return $null }
}
function ReadHookInput {
  try {
    $in = [Console]::OpenStandardInput()
    $ms = New-Object IO.MemoryStream
    $in.CopyTo($ms)
    return ((New-Object Text.UTF8Encoding($false, $false)).GetString($ms.ToArray()) | ConvertFrom-Json)
  } catch { return $null }
}
# Full path when $p is a .jsonl file under <home>\.claude\projects with no junction / symbolic link / reparse point from the root
# down to it (the root included), no UNC, no alternate data stream; otherwise $null. Same rule as transcript-send.ps1 AllowedPath.
# 12-16 - a short 8.3 name made long when the path exists (same as transcript-send.ps1 LongName)
function LongName([string]$x) {
  if ($x -and $x.Contains('~')) { try { if (Test-Path -LiteralPath $x) { return [string](Get-Item -LiteralPath $x -Force).FullName } } catch {} }
  return $x
}
function SafeUnderRoot([string]$p) {
  foreach ($r in $roots) {
    $f = SafeUnderOne $p $r
    if ($f -and (IsCfgPath $f) -and -not ([IO.Path]::GetFileName($f) -match $uuidName)) { $f = $null }   # Fable M2
    if ($f) { return $f }
  }
  return $null
}
function SafeUnderOne([string]$p, [string]$root) {
  if (-not $p -or $p.StartsWith('\\') -or $p.StartsWith('//')) { return $null }
  try { $full = [IO.Path]::GetFullPath((LongName $p)); $rf = [IO.Path]::GetFullPath((LongName $root)).TrimEnd('\') } catch { return $null }
  if ($full.StartsWith('\\') -or $rf.StartsWith('\\') -or $full.IndexOf(':', 2) -ge 0) { return $null }
  if (-not $full.EndsWith('.jsonl', [StringComparison]::OrdinalIgnoreCase)) { return $null }
  if (-not $full.StartsWith($rf + '\', [StringComparison]::OrdinalIgnoreCase)) { return $null }
  # walk from the root down (a link is refused before anything below it is touched)
  $cur = $rf
  if (-not (Test-Path -LiteralPath $cur -PathType Container) -or (IsLink (Get-Item -LiteralPath $cur -Force))) { return $null }
  foreach ($part in $full.Substring($rf.Length + 1).Split('\')) {
    if (-not $part) { return $null }
    $cur = Join-Path $cur $part
    if (-not (Test-Path -LiteralPath $cur)) { return $null }
    if (IsLink (Get-Item -LiteralPath $cur -Force)) { return $null }
  }
  if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $null }
  return $full
}
# true when the session needs no catch-up now: a pointer is queued (its progress is kept), or a seen mark covers the file -
#   a known length covers it while the file is not longer (grown = goes again, however soon - Codex R1 #2 / R2);
#   an unknown length (known false: the end mark could not read the path) covers it when not written more than 2 minutes after the mark.
function Covered([string]$sid, $f) {
  if (Test-Path -LiteralPath (PointerFile $sid)) { return $true }
  $seen = ReadJson (SeenFile $sid)
  if (-not $seen) { return $false }
  $slen = [int64]-1; try { $slen = [int64]$seen.len } catch {}
  # a mark without the known field (older draft) with a length > 0 counts as a known length (Codex R3)
  if ($seen.known -eq $true -or ($null -eq $seen.known -and $slen -gt 0)) { return ($slen -ge $f.Length) }
  $sat = ParseUtc ([string]$seen.at)
  return [bool]($sat -and $f.LastWriteTimeUtc -le $sat.AddSeconds($markGraceSec))
}
function SeenFile([string]$sid) { return (Join-Path $seenDir (($sid -replace ':', '_') + '.json')) }
function PointerFile([string]$sid) { return (Join-Path $queueDir ('claude-' + ($sid -replace ':', '_') + '.json')) }
function StartDetached([string]$argLine, [string]$what) {
  if ($test) { Add-Content -LiteralPath (Join-Path $stateDir 'run.log') -Value $what; return }
  Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argLine -WindowStyle Hidden | Out-Null
}
# first "cwd" value in the first 64 KB of the transcript (folder name for the record list) - '' when not found
function FirstCwd([string]$full) {
  try {
    $fs = [IO.File]::Open($full, 'Open', 'Read', 'ReadWrite')
    try { $n = [int][Math]::Min($fs.Length, 65536); $b = New-Object byte[] $n; $got = 0; while ($got -lt $n) { $k = $fs.Read($b, $got, $n - $got); if ($k -le 0) { break }; $got += $k } } finally { $fs.Dispose() }
    $t = (New-Object Text.UTF8Encoding($false, $false)).GetString($b, 0, $got)
    $m = [regex]::Match($t, '"cwd"\s*:\s*("(?:[^"\r\n\\]|\\.){0,1000}")', 'None', [TimeSpan]::FromSeconds(2))
    if ($m.Success) { $v = [string]($m.Groups[1].Value | ConvertFrom-Json); if ($v.Length -le 1000) { return $v } }
  } catch {}
  return ''
}

try {
  $q = [string][char]34
  # ---------------- SessionEnd: seen mark for the session that just ended ----------------
  # Measured right at the hook (conservative - Codex R2: a later measure could cover lines written after transcript-send planned its parts).
  # Lines still written after this moment make the file "grown" -> one more catch-up send later; the server keeps it as the same / a grown part.
  # known = the length was read (a .jsonl under <home>\.claude\projects, no link from there down); otherwise known false -> 2-minute rule.
  if ($Event -eq 'end') {
    $h = ReadHookInput
    if (-not $h) { exit 0 }
    $sid = [string]$h.session_id
    $tp = [string]$h.transcript_path
    if (-not ($sid -match $sidOk) -or -not $tp) { exit 0 }
    $len = [int64]0; $known = $false
    try { $tf = SafeUnderRoot $tp; if ($tf) { $len = [int64](Get-Item -LiteralPath $tf -Force).Length; $known = $true } } catch {}
    if (-not (Test-Path -LiteralPath $seenDir)) { New-Item -ItemType Directory -Path $seenDir -Force | Out-Null }
    # Keep a catch-up mark that is shorter than the file now (Fable 12-07 IMPORTANT): a catch-up send of this session may still be
    # waiting or running with the old pointer in memory - it can overwrite this session-end pointer and then delete it, so the lines after
    # the catch-up length would never go. Keeping the shorter mark makes the next scan see the file as grown and send it once more
    # (if the session-end send did go through, the server keeps that as the same part - no second row). No time limit: the catch-up
    # send may start long after it was queued (network / 429 / a busy run - Codex 12-07 HIGH). The re-queue writes a new catch-up mark at
    # the then length, so a file that does not grow is not queued again (no endless re-send); marks go after 10 days.
    # A periodic mark (transcript-periodic.ps1, open window every 30 minutes - 12-13) is kept the same way: its send may be in flight too.
    $old = ReadJson (SeenFile $sid)
    if ($old -and ([string]$old.by -eq 'catchup' -or [string]$old.by -eq 'periodic')) {
      $olen = [int64]-1; try { $olen = [int64]$old.len } catch {}
      if (-not $known -or $olen -lt $len) { exit 0 }
    }
    WriteJson (SeenFile $sid) ([ordered]@{ version = 1; len = $len; known = $known; at = (NowUtc).ToString('yyyy-MM-ddTHH:mm:ssZ'); by = 'end' })
    exit 0
  }
  # ---------------- SessionStart: detach the scan, return at once (prints nothing) ----------------
  if ($Event -eq 'start') {
    $h = ReadHookInput
    $sid = if ($h) { [string]$h.session_id } else { '' }
    if (-not ($sid -match $sidOk)) { $sid = '' }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File ' + $q + $PSCommandPath + $q + ' -Scan'
    if ($sid) { $argLine += ' -Current ' + $sid }
    StartDetached $argLine ('scan ' + $sid)
    if (-not $test) { exit 0 }
    $Scan = [switch]$true; $Current = $sid
  }
  if (-not $Scan) { exit 0 }

  # ---------------- scan (detached) ----------------
  try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = [Diagnostics.ProcessPriorityClass]::BelowNormal } catch {}
  $started = [Diagnostics.Stopwatch]::StartNew()
  $now = NowUtc
  if (-not ($Current -match $sidOk)) { $Current = '' }
  $st = ReadJson $sendState
  if (-not $st -or -not [string]$st.accept_since) { exit 0 }                       # never accepted (or switched off): no back-filling
  $kstToday = $now.AddHours(9).ToString('yyyy-MM-dd')
  if ([string]$st.stop_day -eq $kstToday) { exit 0 }                               # transcript-send stopped for today
  $since = ParseUtc ([string]$st.accept_since)
  if (-not $since) { exit 0 }
  if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $homeDir '.claude') 'cios-pcc.json'))) { exit 0 }
  if (-not (Test-Path -LiteralPath $stateDir)) { exit 0 }
  $lock = $null
  try { $lock = [IO.File]::Open($lockFile, 'OpenOrCreate', 'ReadWrite', 'None') } catch { exit 0 }   # another scan is busy
  try {
    $stamp = ParseUtc ([string](ReadJson $stampFile).at)
    if ($stamp -and $stamp -le $now -and ($now - $stamp).TotalMinutes -lt $everyMin) { exit 0 }
    WriteJson $stampFile ([ordered]@{ at = $now.ToString('yyyy-MM-ddTHH:mm:ssZ') })
    # 12-16 - every root that exists and is not a link (a link root is skipped and logged, the other root is still looked at)
    $scanRoots = New-Object System.Collections.Generic.List[string]
    foreach ($r in $roots) {
      if (-not (Test-Path -LiteralPath $r -PathType Container)) { continue }
      if (IsLink (Get-Item -LiteralPath $r -Force)) { Log 'skip root-is-link'; continue }
      $scanRoots.Add($r)
    }
    if ($scanRoots.Count -eq 0) { exit 0 }
    $from = $now.AddDays(-$lookDays); if ($since -gt $from) { $from = $since }
    $to = $now.AddMinutes(-$quietMin)
    # streamed listing (one entry at a time) with a time and count limit; the listing stops at $scanSec so publishing keeps its time.
    # Already queued / covered sessions are dropped HERE, before the candidate cap (Codex R2 - a cap on unfiltered files could starve older unsent ones).
    $cands = New-Object System.Collections.Generic.List[object]
    $looked = 0; $cut = $false; $skipped = 0; $dirErr = 0
    foreach ($scanRoot in $scanRoots) {
    if ($cut) { break }
    $dirs = $null
    try { $dirs = ([IO.DirectoryInfo]$scanRoot).EnumerateDirectories().GetEnumerator() } catch { $dirs = $null }
    while ($dirs) {
      $d = $null
      try { if (-not $dirs.MoveNext()) { break }; $d = $dirs.Current } catch { $dirErr++; break }
      if ($started.Elapsed.TotalSeconds -gt $scanSec -or $looked -ge $maxLook) { $cut = $true; break }
      if (IsLink $d) { continue }
      # one folder's error (access denied, removed meanwhile) does not stop the others
      try {
        foreach ($f in $d.EnumerateFiles('*.jsonl')) {
          $looked++
          if ($started.Elapsed.TotalSeconds -gt $scanSec -or $looked -ge $maxLook) { $cut = $true; break }
          if (IsLink $f) { continue }
          if (-not $f.Name.EndsWith('.jsonl', [StringComparison]::OrdinalIgnoreCase)) { continue }
          $sid = $f.Name.Substring(0, $f.Name.Length - 6)
          if (-not ($sid -match $sidOk) -or $sid.StartsWith('agent-') -or $sid -eq $Current) { continue }
          if ((IsCfgPath $f.FullName) -and -not ($f.Name -match $uuidName)) { continue }   # Fable M2 - CLAUDE_CONFIG_DIR root: <uuid>.jsonl only
          $w = $f.LastWriteTimeUtc
          if ($w -lt $from -or $w -gt $to -or $f.Length -le 0 -or $f.Length -gt $maxBytes) { continue }
          if (Covered $sid $f) { $skipped++; continue }
          if ($cands.Count -lt $maxCands) { $cands.Add($f) }
          else {   # keep the newest $maxCands unsent ones only (bounded memory); the rest come at the next scans
            $old = 0; for ($i = 1; $i -lt $cands.Count; $i++) { if ($cands[$i].LastWriteTimeUtc -lt $cands[$old].LastWriteTimeUtc) { $old = $i } }
            if ($w -gt $cands[$old].LastWriteTimeUtc) { $cands[$old] = $f }
          }
        }
      } catch { $dirErr++ }
      if ($cut) { break }
    }
    }
    $queued = 0; $raced = 0
    foreach ($f in @($cands | Sort-Object LastWriteTimeUtc -Descending)) {
      if ($queued -ge $maxQueue -or $started.Elapsed.TotalSeconds -gt $deadlineSec) { break }
      $sid = $f.Name.Substring(0, $f.Name.Length - 6)
      $dest = PointerFile $sid
      if (Covered $sid $f) { $skipped++; continue }   # checked again right before publishing
      if (-not (Test-Path -LiteralPath $queueDir)) { New-Item -ItemType Directory -Path $queueDir -Force | Out-Null }
      if (-not (Test-Path -LiteralPath $seenDir)) { New-Item -ItemType Directory -Path $seenDir -Force | Out-Null }
      $at = $now.ToString('yyyy-MM-ddTHH:mm:ssZ')
      # publish atomically and never over an existing pointer (Codex R1 #1): write a whole temp file the sender does not list (*.tmp),
      # then move it to the .json name - File.Move fails when the target exists (a SessionEnd pointer made meanwhile wins, ours is dropped)
      $fc = FirstCwd $f.FullName
      if ((IsCfgPath $f.FullName) -and -not $fc) { $skipped++; continue }   # Fable M2 - a CLAUDE_CONFIG_DIR record without a cwd is not sent
      $tmp = Join-Path $queueDir ('.catchup-' + [Guid]::NewGuid().ToString('N') + '.tmp')
      try {
        WriteJson $tmp ([ordered]@{ version = 1; source = 'claude'; session_id = $sid; transcript_path = $f.FullName; cwd = $fc; reason = 'catchup'; at = $at })
        [IO.File]::Move($tmp, $dest)
      } catch {
        try { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } catch {}
        $raced++; continue
      }
      WriteJson (SeenFile $sid) ([ordered]@{ version = 1; len = [int64]$f.Length; known = $true; at = $at; by = 'catchup' })
      $queued++
    }
    # old seen marks and stale temp files - bounded by count AND by the same 20 s deadline (Codex R2)
    $n = 0
    try { foreach ($x in ([IO.DirectoryInfo]$seenDir).EnumerateFiles('*.json')) { if (++$n -gt $maxTidy -or $started.Elapsed.TotalSeconds -gt $deadlineSec) { break }; if (($now - $x.LastWriteTimeUtc).TotalDays -gt $seenKeepDays) { $x.Delete() } } } catch {}
    $n = 0
    try { foreach ($x in ([IO.DirectoryInfo]$queueDir).EnumerateFiles('.catchup-*.tmp')) { if (++$n -gt 100 -or $started.Elapsed.TotalSeconds -gt $deadlineSec) { break }; if (($now - $x.LastWriteTimeUtc).TotalHours -gt 1) { $x.Delete() } } } catch {}
    $pending = 0
    try { foreach ($x in ([IO.DirectoryInfo]$queueDir).EnumerateFiles('*.json')) { if (++$pending -ge 1000 -or $started.Elapsed.TotalSeconds -gt $deadlineSec) { break } } } catch {}
    Log ("scan looked={0} cut={1} candidates={2} queued={3} skipped={4} raced={5} pending={6} ms={7}" -f $looked, $cut, $cands.Count, $queued, $skipped, $raced, $pending, [int]$started.Elapsed.TotalMilliseconds)
    if ($pending -gt 0) {
      $send = Join-Path $PSScriptRoot 'transcript-send-v2.ps1'
      StartDetached ('-NoProfile -ExecutionPolicy Bypass -File ' + $q + $send + $q + ' -Run') ('run pending=' + $pending)
    }
  } finally { if ($lock) { $lock.Dispose() } }
} catch {
  if ($DryRun) { [Console]::Error.WriteLine('fail ' + $_.Exception.GetType().Name + ': ' + $_.Exception.Message); exit 3 }
  Log ("fail " + $_.Exception.GetType().Name)
}
exit 0
