# SIGNAL - send the conversation record of a window that stays open, every 30 minutes (CEO 12-13 01:04 via Randoring).
# 0.1.10 collect-pathfix copy of transcript-periodic.ps1 (12-16 - path check: <CLAUDE_CONFIG_DIR>\projects root + short 8.3 names + reason word). The original file stays unchanged so the 0.1.4-0.1.9 bundles keep their hashes; the v2 scripts call each other (catchup / periodic start transcript-send-v2.ps1).
# A gap fix of the approved transcript collection (transcript-send.ps1, CEO 12-01): until now a record went only at the session end
# (SessionEnd) or at the next window start (transcript-catchup.ps1: closed with X / quiet 15 minutes).
# This script NEVER sends anything itself and never reads a transcript. Hook line: Stop (runs after every answer of Claude - Windows only).
#   - Fast path (almost every answer): reads the hook JSON, the stop day of transcript-send and one small mark file, then exits 0.
#   - A session's clock starts at its first answer (mark written, nothing queued). When 30 minutes or more have passed since the
#     mark, the same small pointer file transcript-send.ps1 writes in hook mode is queued
#     (~/.signal/transcript-queue/claude-<session>.json, reason "periodic"), the mark is set to now, and transcript-send.ps1 -Run is
#     started detached - it does everything else exactly as at a session end (probe, switch / acceptance check, masking, parts,
#     statuses, path checks, 7-day drop, one run at a time by its lock).
#   - Nothing is queued: on a day transcript-send stopped (switch off 404 / 401 / 403), without a key file (~/.claude/cios-pcc.json),
#     for a transcript path that is not a .jsonl under ~/.claude/projects (the sender checks it again, links included).
#   - A pointer already queued for the session is never overwritten (its saved progress is kept; the sender reads the file as it is then).
#   - When a new pointer is published, a seen mark (~/.signal/transcript-seen/<session>.json, by "periodic", length at this moment)
#     is written for transcript-catchup.ps1: an open window quiet for 15 minutes is then not queued again unless it grew, and the
#     session-end mark keeps a shorter periodic mark (same rule as a catch-up mark - Fable 12-07), so lines after it go once more.
# Mark: ~/.signal/transcript-periodic/<session>.json { at } - marks older than 3 days are removed when a pointer is queued.
# Server side (POST /api/personal-cc/transcripts): the same part with the same text -> 200 same (no new row), a grown part -> replaced,
#   a shrunk session -> 409 (nothing deleted). So sending the same session again is never stored twice.
# Prints nothing and always exits 0 (a Stop hook exit 2 would keep Claude going - never used here).
# Tests: -DryRun -TestHome <folder> uses <folder> as the home folder (never the real one) and writes would-run into <folder>\.signal\run.log
#   instead of starting transcript-send.ps1. -TestNow <ISO time> replaces now.
# Keep this file ASCII only (Windows PowerShell 5.1).
# 12-16 (0.1.10 collect-pathfix): the path may also be under <CLAUDE_CONFIG_DIR>\projects (the Claude desktop app); short 8.3 names are
#   made long first. Tests: -TestConfigDir <folder> stands for CLAUDE_CONFIG_DIR (the real variable is not read in a test).
param([switch]$DryRun, [string]$TestHome, [string]$TestNow, [string]$TestConfigDir)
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
$everyMin = 30
$markKeepDays = 3
$sidOk = '^[A-Za-z0-9._:-]{1,100}\z'
try {
  # ---------------- fast path ----------------
  $h = $null
  try {
    $in = [Console]::OpenStandardInput()
    $ms = New-Object IO.MemoryStream
    $in.CopyTo($ms)
    $h = (New-Object Text.UTF8Encoding($false, $false)).GetString($ms.ToArray()) | ConvertFrom-Json
  } catch { exit 0 }
  if (-not $h) { exit 0 }
  $sid = [string]$h.session_id
  $tp = [string]$h.transcript_path
  if (-not ($sid -match $sidOk) -or -not $tp) { exit 0 }
  $now = if ($test -and $TestNow) { [DateTime]::Parse($TestNow, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) } else { [DateTime]::UtcNow }
  $stateDir = Join-Path $homeDir '.signal'
  $markDir = Join-Path $stateDir 'transcript-periodic'
  $name = ($sid -replace ':', '_') + '.json'
  $markFile = Join-Path $markDir $name
  $utf8 = New-Object Text.UTF8Encoding($false)
  $stamp = $now.ToString('yyyy-MM-ddTHH:mm:ssZ')
  # transcript-send stopped for today (switch off / this account not taken / 401 / 403) -> nothing
  $sendState = Join-Path $stateDir 'transcript-send.json'
  if ([IO.File]::Exists($sendState)) {
    try { if ([string](([IO.File]::ReadAllText($sendState, [Text.Encoding]::UTF8) | ConvertFrom-Json).stop_day) -eq $now.AddHours(9).ToString('yyyy-MM-dd')) { exit 0 } } catch {}
  }
  $markAt = $null
  if ([IO.File]::Exists($markFile)) {
    try { $markAt = [DateTime]::Parse([string](([IO.File]::ReadAllText($markFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).at), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) } catch { $markAt = $null }
  }
  if (-not [IO.Directory]::Exists($markDir)) { [void][IO.Directory]::CreateDirectory($markDir) }
  $markJson = '{"version":1,"at":"' + $stamp + '"}'
  # first answer of this session (or an unreadable / future mark): start the clock, queue nothing
  if (-not $markAt -or $markAt -gt $now.AddMinutes(5)) { [IO.File]::WriteAllText($markFile, $markJson, $utf8); exit 0 }
  if (($now - $markAt).TotalMinutes -lt $everyMin) { exit 0 }

  # ---------------- 30 minutes passed: queue a pointer, start the sender ----------------
  [IO.File]::WriteAllText($markFile, $markJson, $utf8)
  if (-not [IO.File]::Exists((Join-Path (Join-Path $homeDir '.claude') 'cios-pcc.json'))) { exit 0 }   # not connected: nothing to send
  # the path: a .jsonl under <home>\.claude\projects (plain string check - the sender checks it fully, links included)
  if ($tp.StartsWith('\\') -or $tp.StartsWith('//')) { exit 0 }
  $lp = $tp
  if ($lp.Contains('~')) { try { if (Test-Path -LiteralPath $lp) { $lp = [string](Get-Item -LiteralPath $lp -Force).FullName } } catch {} }   # 12-16 short 8.3 name -> long
  $full = [IO.Path]::GetFullPath($lp)
  $roots = @([IO.Path]::GetFullPath((Join-Path (Join-Path $homeDir '.claude') 'projects')).TrimEnd('\'))
  $cfg = if ($DryRun) { $TestConfigDir } else { [string]$env:CLAUDE_CONFIG_DIR }
  $cfgRoot = (CfgProjects $cfg $homeDir).root
  $under = $full.StartsWith($roots[0] + '\', [StringComparison]::OrdinalIgnoreCase)
  # Fable M2 - under the CLAUDE_CONFIG_DIR root only a <uuid>.jsonl name
  if (-not $under -and $cfgRoot -and $full.StartsWith($cfgRoot + '\', [StringComparison]::OrdinalIgnoreCase) -and ([IO.Path]::GetFileName($full) -match $uuidName)) { $under = $true }
  if ($full.StartsWith('\\') -or $full.IndexOf(':', 2) -ge 0 -or -not $full.EndsWith('.jsonl', [StringComparison]::OrdinalIgnoreCase) -or
      -not $under -or -not [IO.File]::Exists($full)) { exit 0 }
  $len = [int64](New-Object IO.FileInfo($full)).Length
  $queueDir = Join-Path $stateDir 'transcript-queue'
  $seenDir = Join-Path $stateDir 'transcript-seen'
  if (-not [IO.Directory]::Exists($queueDir)) { [void][IO.Directory]::CreateDirectory($queueDir) }
  $dest = Join-Path $queueDir ('claude-' + $name)
  if (-not [IO.File]::Exists($dest)) {
    # publish atomically and never over an existing pointer (same as transcript-catchup.ps1): a whole temp file the sender does not
    # list (*.tmp), then moved to the .json name - File.Move fails when the target exists (a pointer made meanwhile wins, ours is dropped)
    $cwd = [string]$h.cwd
    if ($cwd.Length -gt 1000) { $cwd = $cwd.Substring(0, 1000) }
    $p = [ordered]@{ version = 1; source = 'claude'; session_id = $sid; transcript_path = $tp; cwd = $cwd; reason = 'periodic'; at = $stamp }
    $tmp = Join-Path $queueDir ('.periodic-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $published = $false
    try {
      [IO.File]::WriteAllText($tmp, ($p | ConvertTo-Json -Compress), $utf8)
      [IO.File]::Move($tmp, $dest)
      $published = $true
    } catch { try { [IO.File]::Delete($tmp) } catch {} }
    if ($published) {
      try {
        if (-not [IO.Directory]::Exists($seenDir)) { [void][IO.Directory]::CreateDirectory($seenDir) }
        [IO.File]::WriteAllText((Join-Path $seenDir $name), ('{"version":1,"len":' + $len + ',"known":true,"at":"' + $stamp + '","by":"periodic"}'), $utf8)
      } catch {}
    }
  }
  # old marks (bounded)
  $n = 0
  try { foreach ($x in ([IO.DirectoryInfo]$markDir).EnumerateFiles('*.json')) { if (++$n -gt 500) { break }; if (($now - $x.LastWriteTimeUtc).TotalDays -gt $markKeepDays) { $x.Delete() } } } catch {}
  $send = Join-Path $PSScriptRoot 'transcript-send-v2.ps1'
  if ($test) { Add-Content -LiteralPath (Join-Path $stateDir 'run.log') -Value ('run ' + $sid); exit 0 }
  $q = [string][char]34
  Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File ' + $q + $send + $q + ' -Run') -WindowStyle Hidden | Out-Null
} catch {
  if ($DryRun) { [Console]::Error.WriteLine('fail ' + $_.Exception.GetType().Name + ': ' + $_.Exception.Message); exit 3 }
}
exit 0
