# SIGNAL - send this PC's Claude Code conversation record (transcript) to CIOS when a session ends.
# 0.1.10 collect-pathfix copy of transcript-send.ps1 (12-16 - path check: <CLAUDE_CONFIG_DIR>\projects root + short 8.3 names + reason word). The original file stays unchanged so the 0.1.4-0.1.9 bundles keep their hashes; the v2 scripts call each other (catchup / periodic start transcript-send-v2.ps1).
# Contract: CIOS docs/integration/01_PERSONAL_CLAUDE_CODE_CONTRACT.md section 9 (POST /api/personal-cc/transcripts).
# Decisions (CEO 12-01): whole transcript (tool results included), every folder, masked here first and checked again by the server,
# kept 180 days from the first receipt, readable only by the ops members in CIOS (no viewing by the staff member - CEO 12-01 dawn).
# Codex: NOT sent yet (-Source codex exits at once) - its record folder is not measured on a staff PC (review 12-01 B1).
# What is read: only the file named by the hook input (transcript_path), and only when it is
#   a .jsonl file under %USERPROFILE%\.claude\projects\ (full path normalized; \\?\ / UNC / alternate data streams refused;
#   no junction / symbolic link / reparse point on the file or any folder from that root down to it). Nothing else on the PC.
# Masking here (same shapes as the server list, written so a JSONL line stays valid JSON):
#   keys (pcc_ / sk- / GitHub / AKIA / Slack / Google / Bearer / private key blocks) -> whole value masked,
#   password= / token= / *_KEY= / *_PASS= / *_PWD= / *_CREDENTIAL(S)= / ID+PW / account shapes -> the value after the first : or = is masked,
#   the password in scheme://user:password@host, JWT (eyJ...eyJ...), resident numbers, phone numbers (with separators), mail addresses -> masked.
#   Full-width quote / backslash (U+FF02 U+FF3C U+FE68) are swapped for look-alikes first (NFKC would turn them into " and \ and break JSON),
#   then the text is folded with NFKC and zero-width / format characters are dropped (the server does the same).
#   Each pattern has a time limit; if masking runs out of time that part is NOT sent.
#   The server refuses a record that still holds a key shape (422) and masks password / personal shapes once more.
# Size: a long session is sent whole in parts (part 1/n .. n/n, cut on line ends - CEO 12-01). Plan first: the file is cut into ranges of
#   about 4 MiB (on line ends; one line longer than that is cut where a UTF-8 character starts) and each range must fit 7 MiB of text and an
#   8 MiB JSON body before masking (1 MiB room under the server's 8 MiB text / 9 MiB body - the CIOS web cuts bodies at 10 MB); a range that
#   does not fit is split again. Only one range is in memory at a time (the plan keeps offsets only - review I-2).
#   At most 50 parts and 100 MiB of the file; a longer file keeps its first whole lines and is marked truncated.
#   The plan (offsets) is kept in the pointer file with the file length + time; the next run resumes at the next part without re-planning.
# Flow:
#   Hook mode (no -Run / -DryRun): read the hook JSON from stdin (UTF-8 bytes), write one small pointer file
#     ~/.signal/transcript-queue/claude-<session>.json (source, session_id, transcript_path, cwd, reason, at), start a detached copy
#     with -Run (below-normal priority), return at once.
#   Run mode: one run at a time (lock file). First an empty request {} is sent:
#     404 with the header X-Transcript-Off: 1 (switch off / this account not taken) -> every pointer removed, acceptance mark cleared, stop for today;
#     any other 404 (older CIOS build, other gate) / 429 / 5xx / network -> stop this run only, pointers kept;
#     401 / 403 -> stop for today; 400 -> the server takes records -> go on.
#     The first time the server takes records, the acceptance time (now - 5 minutes) is kept; pointers made before it are dropped
#     (no back-filling of sessions that ended while the switch was off). Waits 3 s (the transcript is written asynchronously),
#     then sends queued records, oldest first, at most 60 parts per run. Pointers older than 7 days are dropped.
#     Per part: 200 -> next part. 400 / 409 / 413 / 422 -> that part only is skipped (logged), the next part goes.
#     404 + X-Transcript-Off -> as above. 401 / 403 -> stop for today. 404 (other) / 429 / 5xx / network -> stop this run.
#     One pointer that fails with an error does not block the queue: it is counted in the pointer (tries) and dropped after 3 tries.
# Key: ~/.claude/cios-pcc.json written by the CIOS [connect my PC] command (only its token is read). No key -> nothing is sent.
# Address: fixed https://os.signalkorea.com/api/personal-cc/transcripts (nothing taken from files).
# State: ~/.signal/transcript-send.json (stop day, acceptance time). Log: ~/.signal/transcript-send.log (sizes and status only - never content).
# One script per OS: this file works only on Windows; transcript-send.sh is the macOS copy (macOS is not supported yet - not tested on a Mac).
# -DryRun -TranscriptPath <file> [-SessionId x] [-Cwd x] [-TestRoot <folder>] prints the requests (one JSON per line) instead of sending (tests);
#   -TestRoot (only with -DryRun) replaces the allowed root %USERPROFILE%\.claude\projects.
# -DryRun -TestQueue <folder> -TestPost <file> [-TestRoot <folder>] runs the RUN MODE against a test queue (<folder>\queue, state and log in
#   <folder>) with a fake POST: each line of <file> is the next answer ('400', '200', '404 off', '404', '409', '429', 'throw'); every POST is
#   written to <folder>\posted.log (probe / part k/n + answer). The address stays fixed - nothing is sent anywhere (Fable 12-01 #1).
#   -TestRoot2 <folder> (only with -DryRun) is a second allowed root (stands for <CLAUDE_CONFIG_DIR>\projects in tests).
# 12-16 (0.1.10 collect-pathfix): allowed roots = <home>\.claude\projects AND, when CLAUDE_CONFIG_DIR is a plain local absolute folder,
#   <CLAUDE_CONFIG_DIR>\projects (the Claude desktop app may keep its records there); short 8.3 names are made long before comparing;
#   a refused path logs one reason word only (root / link / missing / not-jsonl / unc / ads / bad) - never the path itself.
# Keep this file ASCII only (Windows PowerShell 5.1).
param([switch]$DryRun, [switch]$Run, [string]$Source = 'claude', [string]$TranscriptPath, [string]$SessionId = 'dry-run', [string]$Cwd = '', [string]$Reason = '', [string]$TestRoot, [string]$TestRoot2, [string]$TestQueue, [string]$TestPost)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows -and -not $DryRun) { exit 0 }
$stateDir = Join-Path $HOME '.signal'
$queueDir = Join-Path $stateDir 'transcript-queue'
$stateFile = Join-Path $stateDir 'transcript-send.json'
$logFile = Join-Path $stateDir 'transcript-send.log'
$lockFile = Join-Path $stateDir 'transcript-send.lock'
# test run (only with -DryRun): run mode on a test folder with a fake POST
$script:testRun = [bool]($DryRun -and $TestQueue -and $TestPost)
if ($script:testRun) {
  # the test queue must not be the real ~/.signal (or under it) - a test must never touch the real queue / state (Fable 12-01 #4)
  $realDir = [IO.Path]::GetFullPath($stateDir).TrimEnd('\')
  $tq = [IO.Path]::GetFullPath($TestQueue).TrimEnd('\')
  if ($tq.Equals($realDir, [StringComparison]::OrdinalIgnoreCase) -or $tq.StartsWith($realDir + '\', [StringComparison]::OrdinalIgnoreCase)) { [Console]::Error.WriteLine('test queue refused: it is the real ~/.signal'); exit 2 }
  $stateDir = $TestQueue; $queueDir = Join-Path $TestQueue 'queue'; $stateFile = Join-Path $TestQueue 'transcript-send.json'
  $logFile = Join-Path $TestQueue 'transcript-send.log'; $lockFile = Join-Path $TestQueue 'transcript-send.lock'; $Run = [switch]$true
}
$url = 'https://os.signalkorea.com/api/personal-cc/transcripts'
$maxText = 8388608            # server: text up to 8 MiB (UTF-8)
$maxBody = 9437184            # 9 MiB - the CIOS web cuts request bodies at 10 MB (server limit is the same 9 MiB)
$planText = 7340032           # plan: a range fits 7 MiB of text before masking (1 MiB room for mask marks)
$planBody = 8388608           # plan: and an 8 MiB JSON body before masking
$maxFile = 104857600          # read at most 100 MiB of the file (review I-2)
$chunkRaw = 4194304           # first cut of a range: about 4 MiB of the file, on a line end
$maxParts = 50                # server: parts 1..50
$maxPartsPerRun = 60          # parts sent in one run (the rest goes at the next session end)
$maxTries = 3                 # a pointer that fails with an error this many times is dropped
$regexLimit = [TimeSpan]::FromSeconds(20)
$sidOk = '^[A-Za-z0-9._:-]{1,100}$'
$mask = '[' + [char]0xAC00 + [char]0xB9BC + ']'

function Log($m) {
  if ($DryRun -and -not $script:testRun) { return }
  try {
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    if ((Test-Path $logFile) -and ((Get-Item $logFile).Length -gt 1MB)) { Clear-Content -Path $logFile }
    Add-Content -Path $logFile -Value ("{0} {1}" -f (Get-Date -Format s), $m) -Encoding UTF8
  } catch {}
}
if ($Source -ne 'claude') { Log ('skip source-not-enabled ' + ($Source -replace '[^a-z]', '')); exit 0 }   # Codex: after its folder is measured
function KstToday { return [DateTime]::UtcNow.AddHours(9).ToString('yyyy-MM-dd') }
function ReadState {
  try { if (Test-Path -LiteralPath $stateFile) { return ([IO.File]::ReadAllText($stateFile, [Text.Encoding]::UTF8) | ConvertFrom-Json) } } catch {}
  return $null
}
function WriteState($stopDay, $result, $since) {
  try {
    $o = [ordered]@{ version = 1; stop_day = $stopDay; accept_since = $since; last_at = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); last_result = $result }
    [IO.File]::WriteAllText($stateFile, ($o | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
  } catch { Log 'state write failed' }
}

# ---------------- which file may be read (review 12-01 B1) ----------------
function IsLink($item) { return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint) }
# Returns the normalized full path when $path is a .jsonl file under $root with no reparse point from $root down; otherwise $null.
# 12-16 - a short 8.3 name (a folder name like ABCD~1) made long when the path exists (GetFullPath does this on .NET Framework; this also covers
#   PowerShell 7). A path that does not exist stays as it is (the checks below refuse it anyway).
function LongName([string]$p) {
  if ($p -and $p.Contains('~')) { try { if (Test-Path -LiteralPath $p) { return [string](Get-Item -LiteralPath $p -Force).FullName } } catch {} }
  return $p
}
# 12-16 - the allowed roots: <home>\.claude\projects and <CLAUDE_CONFIG_DIR>\projects when that variable is a plain local absolute folder
#   (no UNC, no stream). Tests (-DryRun): -TestRoot and -TestRoot2 only when given (the real folders are never used then).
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
$script:cfgInfo = @{ state = 'unset'; root = $null; under = $false }
function ProjectRoots {
  $rs = New-Object System.Collections.Generic.List[string]
  if ($DryRun) { foreach ($t in @($TestRoot, $TestRoot2)) { if ($t) { $rs.Add($t) } }; if ($rs.Count -gt 0) { $script:cfgInfo = @{ state = 'test'; root = $null; under = $false }; return ,$rs.ToArray() } }
  $rs.Add((Join-Path (Join-Path $HOME '.claude') 'projects'))
  $script:cfgInfo = if ($DryRun) { @{ state = 'unset'; root = $null; under = $false } } else { CfgProjects ([string]$env:CLAUDE_CONFIG_DIR) $HOME }
  if ($script:cfgInfo.root) { $rs.Add($script:cfgInfo.root) }
  return ,$rs.ToArray()
}
# Returns the normalized full path when $path is a .jsonl file under one of $roots with no reparse point from that root down; otherwise
#   $null and $script:pathWhy = one reason word (never the path).
function AllowedPath([string]$path, $roots) {
  $first = $null
  $i = 0
  foreach ($r in @($roots)) {
    $f = AllowedPathOne $path ([string]$r)
    # the second root (CLAUDE_CONFIG_DIR\projects) takes <uuid>.jsonl names only (Fable M2)
    if ($f -and $i -gt 0 -and -not ([IO.Path]::GetFileName($f) -match $uuidName)) { $f = $null; $script:pathWhyOne = 'name' }
    $i++
    if ($f) { $script:pathWhy = ''; return $f }
    if (-not $first -and $script:pathWhyOne -ne 'root') { $first = $script:pathWhyOne }
  }
  $script:pathWhy = if ($first) { $first } else { 'root' }
  return $null
}
function AllowedPathOne([string]$path, [string]$root) {
  $script:pathWhyOne = 'bad'
  if (-not $path -or -not $root) { return $null }
  if ($path.StartsWith('\\') -or $path.StartsWith('//')) { $script:pathWhyOne = 'unc'; return $null }   # UNC, \\?\, \\.\
  try { $full = [IO.Path]::GetFullPath((LongName $path)) } catch { return $null }
  if ($full.StartsWith('\\')) { $script:pathWhyOne = 'unc'; return $null }
  if ($full.IndexOf(':', 2) -ge 0) { $script:pathWhyOne = 'ads'; return $null }                      # alternate data stream (file:stream)
  if (-not $full.EndsWith('.jsonl', [StringComparison]::OrdinalIgnoreCase)) { $script:pathWhyOne = 'not-jsonl'; return $null }
  try { $rootFull = [IO.Path]::GetFullPath((LongName $root)).TrimEnd('\') } catch { return $null }
  if ($rootFull.StartsWith('\\')) { $script:pathWhyOne = 'unc'; return $null }
  if (-not $full.StartsWith($rootFull + '\', [StringComparison]::OrdinalIgnoreCase)) { $script:pathWhyOne = 'root'; return $null }
  if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { $script:pathWhyOne = 'missing'; return $null }
  # the root itself and every folder below it down to the file, and the file: no junction / symbolic link / reparse point
  $cur = $full
  while ($true) {
    $it = Get-Item -LiteralPath $cur -Force
    if (IsLink $it) { $script:pathWhyOne = 'link'; return $null }
    if ($cur.Length -le $rootFull.Length) { break }
    $cur = [IO.Path]::GetDirectoryName($cur)
    if (-not $cur) { return $null }
  }
  $script:pathWhyOne = ''
  return $full
}

# ---------------- masking (JSON-safe: never removes a quote or a backslash) ----------------
$E = '(?:(?<![A-Za-z0-9_])|(?<=\\[nrt]))'          # word edge; a \n \r \t escape also counts as an edge
$Q = '(?:\\?["''])?'                                 # optional quote, escaped or not
$V1 = '[^\s"''\\<>{}$*%\[]'                           # first value char that is not a placeholder (<..> ${..} *** %..%) nor an earlier [mask]
$VT = '[^\s"''\\,;}\]<>)]*'                           # rest of the value
$KPW = '(?:password|passwd|passcode|pwd|' + $E + 'pw|p/w|\uBE44\uBC00\s*\uBC88\uD638|\uD328\uC2A4\uC6CC\uB4DC|\uD328\uC2A4|\uBE44\uBC88|\uC554\uD638|\uB85C\uADF8\uC778\s*\uC815\uBCF4|\uC811\uC18D\s*\uC815\uBCF4|\uC778\uC99D\s*\uD0A4)'
$KTK = '(?:token|\uD1A0\uD070|api[_-]?key|secret|client[_-]?secret|access[_-]?key)'
$KID = '(?:' + $E + 'ID|\uC544\uC774\uB514)'
$KP2 = '(?:' + $E + 'PW|\uBE44\uBC88|\uC554\uD638|\uBE44\uBC00\s*\uBC88\uD638|password)'
$hardRules = @(
  '-----BEGIN [A-Z ]*PRIVATE KEY-----(?:(?!-----END)[^"])*(?:-----END [A-Z ]*PRIVATE KEY-----)?',
  'pcc_[A-Za-z0-9_-]{16,}',
  ($E + 'sk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}'),
  ($E + '(?:ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{16,}'),
  ($E + '(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_])'),
  ($E + 'xox[abposr]-[A-Za-z0-9-]{10,}'),
  ($E + 'AIza[0-9A-Za-z_-]{30,}'),
  ($E + 'Bearer\s+[A-Za-z0-9._~+/=-]{16,}'),
  ($E + 'eyJ[A-Za-z0-9_-]{5,}\.eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]*')       # JWT
)
$valueRules = @(
  ($KPW + $Q + '\s*[:=]\s*' + $Q + $V1 + $VT),
  ($KTK + $Q + '\s*[:=]\s*' + $Q + $V1 + '[^\s"''\\]{5,}' + $VT),
  ('(?<![A-Za-z0-9_])[A-Za-z0-9_]*(?:_KEY|_PASS|_PWD|_CREDENTIALS?)' + $Q + '\s*[:=]\s*' + $Q + $V1 + $VT)
)
$wholeRules = @(
  ($KID + '\s*[:/]?\s*[^\s/,\u00B7"''\\]+\s*[/,\u00B7]\s*' + $KP2 + '\s*[:/]?\s*' + $V1 + '[^\s"''\\]*'),
  ($KID + '\s*/\s*' + $KP2 + '\s*:?\s*[^\s/<>{}$*%"''\\]+\s*/\s*[^\s<>{}$*%"''\\]+')
)
$script:masked = 0
$ic = [Text.RegularExpressions.RegexOptions]::IgnoreCase
$none = [Text.RegularExpressions.RegexOptions]::None
$evWhole = [Text.RegularExpressions.MatchEvaluator]{ param($m) $script:masked++; return $mask }
$evValue = [Text.RegularExpressions.MatchEvaluator]{
  param($m)
  $s = $m.Value
  $p = [regex]::Match($s, '^[\s\S]*?[:=]\s*(?:\\?["''])?')
  $script:masked++
  if ($p.Success -and $p.Length -lt $s.Length) { return $s.Substring(0, $p.Length) + $mask }
  return $mask
}
$evUrlPass = [Text.RegularExpressions.MatchEvaluator]{ param($m) $script:masked++; return $m.Groups[1].Value + $mask + '@' }
$evAccount = [Text.RegularExpressions.MatchEvaluator]{
  param($m)
  $s = $m.Value
  if (($s -replace '[^0-9]', '').Length -lt 10) { return $s }
  if ($s -match '^(?:19|20)[0-9]{2}-[0-9]{1,2}-[0-9]{1,2}') { return $s }
  if ($s -match '^0[0-9]{1,2}-[0-9]{3,4}-[0-9]{4}\z') { return $s }
  $script:masked++
  return $mask
}
$evKeepWord = [Text.RegularExpressions.MatchEvaluator]{
  param($m)
  $script:masked++
  return ($m.Value -replace '[0-9]{10,16}$', '') + $mask
}
function ReplaceTimed([string]$t, [string]$pattern, $ev, $opt) { return [regex]::Replace($t, $pattern, $ev, $opt, $regexLimit) }
function MaskText([string]$t) {
  # full-width quote / backslash would become " and \ under NFKC and break the JSON line -> look-alikes first
  $t = $t.Replace([string][char]0xFF02, [string][char]0x2033).Replace([string][char]0xFF3C, [string][char]0x29F5).Replace([string][char]0xFE68, [string][char]0x29F5)
  $t = $t.Normalize([Text.NormalizationForm]::FormKC) -replace '[\p{Cf}\u034F\u115F\u1160\u3164\uFFA0\uFE00-\uFE0F]', ''
  foreach ($r in $hardRules) { $t = ReplaceTimed $t $r $evWhole $none }
  $t = ReplaceTimed $t '(://[^:/\s"''\\@]+:)[^@\s"''\\/\[][^@\s"''\\/]*@' $evUrlPass $none
  foreach ($r in $wholeRules) { $t = ReplaceTimed $t $r $evWhole $ic }   # ID + PW lines first (same order as the server)
  foreach ($r in $valueRules) { $t = ReplaceTimed $t $r $evValue $ic }
  $t = ReplaceTimed $t '(?<![0-9])[0-9]{2,6}-[0-9]{2,6}-[0-9]{2,8}(?:-[0-9]{1,6})?(?![0-9])' $evAccount $none
  $t = ReplaceTimed $t '(?:\uACC4\uC88C|\uC785\uAE08|\uC1A1\uAE08|\uC740\uD589|\uC774\uCCB4)[^0-9\n"\\]{0,12}[0-9]{10,16}(?![0-9])' $evKeepWord $none
  $t = ReplaceTimed $t '(?<![0-9])[0-9]{4}[- ][0-9]{4}[- ][0-9]{4}[- ][0-9]{4}(?![0-9])' $evWhole $none   # card in 4 groups
  $t = ReplaceTimed $t '(?<![0-9])[0-9]{6}-[1-8][0-9]{6}(?![0-9])' $evWhole $none
  $t = ReplaceTimed $t '(?<![0-9])0[0-9]{1,2}[-. ][0-9]{3,4}[-. ][0-9]{4}(?![0-9])' $evWhole $none
  # mail: start only at the start of a run (or right after a \n escape) - a plain [..]+@ tries every position of a long run (n squared)
  $t = ReplaceTimed $t '(?:(?<![A-Za-z0-9._%+\\-])|(?<=\\[nrt]))[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(?![A-Za-z0-9-])' $evWhole $none
  return $t
}

# Whole lines only, at most $max UTF-8 bytes.
function CutLines([byte[]]$b, [int]$max) {
  if ($b.Length -le $max) { return $b }
  if ($max -le 0) { return (New-Object byte[] 0) }
  $i = [Array]::LastIndexOf($b, [byte]10, $max - 1)
  if ($i -lt 0) { return (New-Object byte[] 0) }
  $o = New-Object byte[] ($i + 1)
  [Array]::Copy($b, $o, $i + 1)
  return $o
}

$script:serializer = $null
function ToJson($o) {
  if (-not $script:serializer) {
    Add-Type -AssemblyName System.Web.Extensions   # only when a body is built (not in hook mode)
    $script:serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $script:serializer.MaxJsonLength = [int]::MaxValue
  }
  return $script:serializer.Serialize($o)
}
function BodyBytes($text, [int]$masked, [int]$part, [int]$parts, $sid, $cwd, $why, [bool]$truncated) {
  $o = New-Object 'System.Collections.Generic.Dictionary[string,object]'
  $o['version'] = 1; $o['source'] = 'claude'; $o['session_id'] = $sid; $o['cwd'] = $cwd; $o['end_reason'] = $why
  $o['truncated'] = $truncated; $o['masked'] = $masked; $o['client'] = 'transcript-send-ps1'; $o['part'] = $part; $o['parts'] = $parts; $o['text'] = $text
  return [Text.Encoding]::UTF8.GetBytes((ToJson $o))
}
function ReadRange($fs, [int64]$s, [int64]$e) {
  $n = [int]($e - $s)
  $b = New-Object byte[] $n
  [void]$fs.Seek($s, 'Begin')
  $got = 0
  while ($got -lt $n) { $k = $fs.Read($b, $got, $n - $got); if ($k -le 0) { break }; $got += $k }
  if ($got -lt $n) { $t = New-Object byte[] $got; [Array]::Copy($b, $t, $got); $b = $t }
  return ,$b
}
function DecodePart([byte[]]$b, [bool]$first) {
  $text = (New-Object Text.UTF8Encoding($false, $false)).GetString($b)
  if ($first -and $text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
  return $text.Replace([string][char]0, '')
}
# Middle split point of a range (absolute offset): a line end near the middle, else a UTF-8 character start.
function SplitPoint([byte[]]$b, [int64]$s) {
  $len = $b.Length; $mid = [int]($len / 2)
  if ($mid -gt 0) { $nl = [Array]::LastIndexOf($b, [byte]10, $mid - 1, $mid); if ($nl -ge 0 -and ($nl + 1) -lt $len) { return $s + $nl + 1 } }
  $nl2 = [Array]::IndexOf($b, [byte]10, $mid, $len - $mid); if ($nl2 -ge 0 -and ($nl2 + 1) -lt $len) { return $s + $nl2 + 1 }
  $m = $mid; while ($m -gt 1 -and (($b[$m] -band 0xC0) -eq 0x80)) { $m-- }
  return $s + $m
}

# Plan: offsets only (one range in memory at a time - review I-2). Returns @{ ok; ranges = list of @(s, e); truncated; len; mtime; why }.
function PlanParts([string]$path, $root, $sid, $cwd, $why) {
  $full = AllowedPath $path $root
  if (-not $full) { return @{ ok = $false; why = ('path-not-allowed ' + $script:pathWhy) } }
  $fi = Get-Item -LiteralPath $full -Force
  $fs = [IO.File]::Open($full, 'Open', 'Read', 'ReadWrite')
  try {
    $size = $fs.Length
    $limit = [Math]::Min($size, $maxFile)
    $truncated = $size -gt $maxFile
    $ranges = New-Object System.Collections.Generic.List[object]
    $s = [int64]0
    while ($s -lt $limit) {
      $e = [Math]::Min($s + $chunkRaw, $limit)
      $b = ReadRange $fs $s $e
      if ($b.Length -eq 0) { break }
      $e = $s + $b.Length
      if ($e -lt $size) {
        $nl = [Array]::LastIndexOf($b, [byte]10)
        if ($nl -ge 0) { $e = $s + $nl + 1 }
        elseif ($e -ge $limit) { break }   # the cut at 100 MiB falls inside one line: stop before it (truncated)
        else { $m = $b.Length - 1; while ($m -gt 0 -and (($b[$m] -band 0xC0) -eq 0x80)) { $m-- }; if ($m -le 0) { $m = $b.Length }; $e = $s + $m }   # one long line: cut before the last character start
      }
      $ranges.Add(@($s, $e)); $s = $e
    }
    # fit check before masking (1 MiB room) - split what does not fit
    $i = 0
    while ($i -lt $ranges.Count) {
      $r0 = [int64]$ranges[$i][0]; $r1 = [int64]$ranges[$i][1]
      $b = ReadRange $fs $r0 $r1
      $text = DecodePart $b ($r0 -eq 0)
      if (-not $text.Trim()) { $ranges.RemoveAt($i); continue }
      $fits = $b.Length -le $planText
      if ($fits) { $fits = (BodyBytes $text 0 $maxParts $maxParts $sid $cwd $why $true).Length -le $planBody }
      if (-not $fits) {
        if ($b.Length -lt 4096) { return @{ ok = $false; why = 'part-too-large' } }
        $sp = SplitPoint $b $r0
        $ranges[$i] = @($r0, $sp); $ranges.Insert($i + 1, @($sp, $r1))
        continue
      }
      $i++
    }
    if ($ranges.Count -gt $maxParts) { $truncated = $true; $ranges.RemoveRange($maxParts, $ranges.Count - $maxParts) }
    if ($ranges.Count -eq 0) { return @{ ok = $false; why = 'empty' } }
    return @{ ok = $true; ranges = $ranges; truncated = [bool]$truncated; len = [int64]$fi.Length; mtime = $fi.LastWriteTimeUtc.ToString('o'); full = $full }
  } finally { $fs.Dispose() }
}
# One part: read its range, mask, build the body. Returns @{ ok; body; size; masked; why }.
function MakePart($plan, [int]$k, $sid, $cwd, $why) {
  $r = $plan.ranges[$k - 1]
  $fs = [IO.File]::Open($plan.full, 'Open', 'Read', 'ReadWrite')
  try { $b = ReadRange $fs ([int64]$r[0]) ([int64]$r[1]) } finally { $fs.Dispose() }
  $text = DecodePart $b ([int64]$r[0] -eq 0)
  $script:masked = 0
  try { $text = MaskText $text } catch [Text.RegularExpressions.RegexMatchTimeoutException] { return @{ ok = $false; why = 'mask-timeout' } }
  $tb = [Text.Encoding]::UTF8.GetByteCount($text)
  $body = BodyBytes $text ([int]$script:masked) $k $plan.ranges.Count $sid $cwd $why $plan.truncated
  if ($tb -gt $maxText -or $body.Length -gt $maxBody) { return @{ ok = $false; why = 'part-too-large-after-mask' } }
  return @{ ok = $true; body = $body; size = $tb; masked = [int]$script:masked }
}

# POST. Returns @{ status; off } - off = 404 with X-Transcript-Off: 1 (switch off / this account not taken).
function Post([byte[]]$body, $key) {
  if ($script:testRun) { return (FakePost $body) }
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -Headers @{ Authorization = "Bearer $key" } `
      -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 120 -MaximumRedirection 0
    return @{ status = [int]$resp.StatusCode; off = $false }
  } catch {
    $code = 0; $off = $false
    try { $code = [int]$_.Exception.Response.StatusCode } catch {}
    try { $off = ([string]$_.Exception.Response.Headers['X-Transcript-Off']) -eq '1' } catch {}
    return @{ status = $code; off = ($code -eq 404 -and $off) }
  }
}
# test run only: the next answer from the -TestPost file; every call written to posted.log
function FakePost([byte[]]$body) {
  $idxFile = Join-Path $TestQueue 'post-index'
  $i = 0; if (Test-Path -LiteralPath $idxFile) { $i = [int]([IO.File]::ReadAllText($idxFile)) }
  $lines = @([IO.File]::ReadAllLines($TestPost) | Where-Object { $_.Trim() })
  $ans = if ($i -lt $lines.Count) { $lines[$i].Trim() } else { '500' }
  [IO.File]::WriteAllText($idxFile, [string]($i + 1))
  $txt = [Text.Encoding]::UTF8.GetString($body)
  $what = if ($txt -eq '{}') { 'probe' } else { $m = [regex]::Match($txt, '"part":([0-9]+),"parts":([0-9]+)'); 'part ' + $m.Groups[1].Value + '/' + $m.Groups[2].Value }
  Add-Content -LiteralPath (Join-Path $TestQueue 'posted.log') -Value ($what + ' -> ' + $ans)
  if ($ans -eq 'throw') { throw (New-Object InvalidOperationException 'fake post error') }
  $parts = $ans -split '\s+'
  return @{ status = [int]$parts[0]; off = ($parts[0] -eq '404' -and $parts.Count -gt 1 -and $parts[1] -eq 'off') }
}
# A saved plan is used only when it is sane: 1..50 ranges, 0 <= s < e <= file length, in order, not overlapping (Fable 12-01 #4)
function PlanValid($ranges, [int64]$len) {
  if (-not $ranges -or $ranges.Count -lt 1 -or $ranges.Count -gt $maxParts) { return $false }
  $prev = [int64]0
  foreach ($r in $ranges) { if ([int64]$r[0] -lt $prev -or [int64]$r[0] -ge [int64]$r[1] -or [int64]$r[1] -gt $len) { return $false }; $prev = [int64]$r[1] }
  return $true
}
function ClearQueue { try { Get-ChildItem -LiteralPath $queueDir -Filter '*.json' -File -Force | Remove-Item -Force } catch {} }
function SavePointer($file, $p, $extra) {
  $q = [ordered]@{ version = 1; source = 'claude'; session_id = [string]$p.session_id; transcript_path = [string]$p.transcript_path; cwd = [string]$p.cwd; reason = [string]$p.reason; at = [string]$p.at }
  foreach ($k in $extra.Keys) { $q[$k] = $extra[$k] }
  try { [IO.File]::WriteAllText($file, ($q | ConvertTo-Json -Compress -Depth 5), (New-Object Text.UTF8Encoding($false))) } catch {}
}

try {
  # ---------------- test: build the requests and print them (one JSON per line) ----------------
  if ($DryRun -and -not $script:testRun) {
    $root = ProjectRoots
    $plan = PlanParts $TranscriptPath $root $SessionId $Cwd $Reason
    if (-not $plan.ok) { [Console]::Error.WriteLine('not built: ' + $plan.why); exit 2 }
    $out = [Console]::OpenStandardOutput()
    for ($k = 1; $k -le $plan.ranges.Count; $k++) {
      $pt = MakePart $plan $k $SessionId $Cwd $Reason
      if (-not $pt.ok) { [Console]::Error.WriteLine("part $k skipped: " + $pt.why); continue }
      $out.Write($pt.body, 0, $pt.body.Length); $out.WriteByte(10)
    }
    $out.Flush()
    exit 0
  }

  # ---------------- hook mode: queue a pointer, detach, return ----------------
  if (-not $Run) {
    $inText = ''
    try {
      $in = [Console]::OpenStandardInput()
      $ms = New-Object IO.MemoryStream
      $in.CopyTo($ms)
      $inText = (New-Object Text.UTF8Encoding($false, $false)).GetString($ms.ToArray())
    } catch {}
    $h = $null
    try { $h = $inText | ConvertFrom-Json } catch { Log 'skip bad-hook-input'; exit 0 }
    $sid = [string]$h.session_id
    $tp = [string]$h.transcript_path
    if (-not ($sid -match $sidOk) -or -not $tp) { Log 'skip no-session-or-path'; exit 0 }
    if (-not (Test-Path $queueDir)) { New-Item -ItemType Directory -Path $queueDir -Force | Out-Null }
    $p = [ordered]@{ version = 1; source = 'claude'; session_id = $sid; transcript_path = $tp; cwd = [string]$h.cwd; reason = ([string]$h.reason); at = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $name = ('claude-' + ($sid -replace ':', '_') + '.json')
    [IO.File]::WriteAllText((Join-Path $queueDir $name), ($p | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
    $q = [string][char]34
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File ' + $q + $PSCommandPath + $q + ' -Run'
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    exit 0
  }

  # ---------------- run mode ----------------
  try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = [Diagnostics.ProcessPriorityClass]::BelowNormal } catch {}
  $today = KstToday
  $state = ReadState
  if ($state -and [string]$state.stop_day -eq $today) { exit 0 }
  if (-not (Test-Path $queueDir)) { exit 0 }
  if (@(Get-ChildItem -LiteralPath $queueDir -Filter '*.json' -File -Force).Count -eq 0) { exit 0 }
  $lock = $null
  try { $lock = [IO.File]::Open($lockFile, 'OpenOrCreate', 'ReadWrite', 'None') } catch { exit 0 }   # another run is busy
  try {
    $key = $null
    $credFile = Join-Path (Join-Path $HOME '.claude') 'cios-pcc.json'
    if (Test-Path -LiteralPath $credFile) {
      try { $key = [string](([IO.File]::ReadAllText($credFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).token) } catch { Log 'skip bad-cred-file'; exit 0 }
    }
    if ($script:testRun) { $key = 'pcc_' + ('T' * 43) }
    if (-not ($key -cmatch '^pcc_[A-Za-z0-9_-]{43}\z')) { Log 'skip no-key'; exit 0 }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    # 1) empty probe first - nothing from the PC leaves unless the server takes records now (review 12-01 N1)
    $since = if ($state) { [string]$state.accept_since } else { '' }
    $probe = Post ([Text.Encoding]::UTF8.GetBytes('{}')) $key
    Log ("probe status={0} off={1}" -f $probe.status, $probe.off)
    if ($probe.off) { ClearQueue; WriteState $today 'stopped-off' ''; exit 0 }
    if ($probe.status -eq 401 -or $probe.status -eq 403) { WriteState $today ('stopped-' + $probe.status) $since; exit 0 }
    if ($probe.status -ne 400) { exit 0 }   # other 404 / 429 / 5xx / network: this run only, the queue is kept
    # 2) first acceptance: remember it; pointers made before it are dropped (no back-filling - review 12-01 N2)
    if (-not $since) { $since = [DateTime]::UtcNow.AddMinutes(-5).ToString('yyyy-MM-ddTHH:mm:ssZ'); WriteState '' 'accepting' $since }
    $sinceAt = [DateTime]::Parse($since, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal)
    if (-not $script:testRun) { Start-Sleep -Seconds 3 }
    $root = ProjectRoots   # 12-16 - <home>\.claude\projects (+ <CLAUDE_CONFIG_DIR>\projects); tests: -TestRoot (+ -TestRoot2)
    # Fable M3 - one line, no path: how many roots, the CLAUDE_CONFIG_DIR state, and whether <home>\.claude\projects exists
    $hasDot = Test-Path -LiteralPath (Join-Path (Join-Path $HOME '.claude') 'projects') -PathType Container
    Log ("roots={0} cfg={1} under-home={2} has-dot-claude-projects={3}" -f @($root).Count, $script:cfgInfo.state, $(if ($script:cfgInfo.under) { 'yes' } else { 'no' }), $(if ($hasDot) { 'yes' } else { 'no' }))
    $items = @(Get-ChildItem -LiteralPath $queueDir -Filter '*.json' -File -Force | Sort-Object LastWriteTimeUtc)
    $sent = 0; $stop = $false
    foreach ($it in $items) {
      if ($sent -ge $maxPartsPerRun -or $stop) { break }
      $p = $null; $lastSave = $null
      # one pointer's error must not block the queue (review I-1): count it, drop after $maxTries
      try {
        try { $p = [IO.File]::ReadAllText($it.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { Remove-Item -LiteralPath $it.FullName -Force; continue }
        if (([DateTime]::UtcNow - $it.LastWriteTimeUtc).TotalDays -gt 7) { Remove-Item -LiteralPath $it.FullName -Force; Log 'drop old-pointer'; continue }
        $at = [DateTime]::MinValue
        try { $at = [DateTime]::Parse([string]$p.at, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) } catch {}
        if ($at -lt $sinceAt) { Remove-Item -LiteralPath $it.FullName -Force; Log 'drop before-accept'; continue }
        $sid = [string]$p.session_id
        if ([string]$p.source -ne 'claude' -or -not ($sid -match $sidOk)) { Remove-Item -LiteralPath $it.FullName -Force; continue }
        $why = ([string]$p.reason) -replace '[^A-Za-z0-9_ -]', ''
        if ($why.Length -gt 40) { $why = $why.Substring(0, 40) }
        $cwd = [string]$p.cwd
        if ($cwd.Length -gt 1000) { $cwd = $cwd.Substring(0, 1000) }
        # resume without re-planning: same file (length + time) and a saved plan -> use it (review I-2)
        $full = AllowedPath ([string]$p.transcript_path) $root
        # Fable M1: 'root' (not under any root now - e.g. CLAUDE_CONFIG_DIR not seen by this run) keeps the pointer; the 7-day drop clears it
        if (-not $full) { if ($script:pathWhy -ne 'root') { Remove-Item -LiteralPath $it.FullName -Force }; Log ('skip path-not-allowed ' + $script:pathWhy); continue }
        $fi = Get-Item -LiteralPath $full -Force
        $plan = $null
        if ($p.plan -and [string]$p.file_len -eq [string]$fi.Length -and [string]$p.file_mtime -eq $fi.LastWriteTimeUtc.ToString('o')) {
          $rs = New-Object System.Collections.Generic.List[object]
          # the saved plan is a list of [s, e] pairs; a pair must stay a pair after ConvertTo-Json / ConvertFrom-Json (PS 5.1 - one range too)
          foreach ($x in @($p.plan)) { $pair = @($x); if ($pair.Count -eq 2) { $rs.Add(@([int64]$pair[0], [int64]$pair[1])) } else { $rs.Clear(); break } }
          if (PlanValid $rs ([int64]$fi.Length)) { $plan = @{ ok = $true; ranges = $rs; truncated = [bool]$p.truncated; len = [int64]$fi.Length; mtime = $fi.LastWriteTimeUtc.ToString('o'); full = $full }; Log ("plan reused n={0}" -f $rs.Count) }
          else { Log 'plan invalid - planned again' }
        }
        if (-not $plan) {
          $plan = PlanParts ([string]$p.transcript_path) $root $sid $cwd $why
          if (-not $plan.ok) { if ([string]$plan.why -ne 'path-not-allowed root') { Remove-Item -LiteralPath $it.FullName -Force }; Log ("skip {0}" -f $plan.why); continue }   # Fable M1
          Log ("plan made n={0}" -f $plan.ranges.Count)
        }
        $n = $plan.ranges.Count
        $planSave = @(foreach ($x in $plan.ranges) { ,@([int64]$x[0], [int64]$x[1]) })
        # resume point: parts already taken whose range is unchanged in this plan are not sent again (a grown file keeps its earlier ranges)
        $from = 1
        if ($p.plan -and $p.next_part) {
          $old = @($p.plan); $lim = [Math]::Min([int]$p.next_part - 1, [Math]::Min($old.Count, $n))
          for ($j = 0; $j -lt $lim; $j++) { $o = @($old[$j]); if ($o.Count -eq 2 -and [int64]$o[0] -eq [int64]$plan.ranges[$j][0] -and [int64]$o[1] -eq [int64]$plan.ranges[$j][1]) { $from = $j + 2 } else { break } }
        }
        $finished = $true
        for ($k = $from; $k -le $n; $k++) {
          if ($sent -ge $maxPartsPerRun) { $finished = $false; break }
          $pt = MakePart $plan $k $sid $cwd $why
          $st = @{ status = 0; off = $false }
          if ($pt.ok) { $st = Post $pt.body $key; $sent++ }
          Log ("send part={0}/{1} size={2} masked={3} status={4} {5}" -f $k, $n, $pt.size, $pt.masked, $st.status, $(if ($pt.ok) { '' } else { $pt.why }))
          if (-not $pt.ok -or $st.status -eq 200 -or $st.status -eq 400 -or $st.status -eq 409 -or $st.status -eq 413 -or $st.status -eq 422) {
            # taken, or refused for good (that part only - the next parts still go)
            $lastSave = @{ next_part = $k + 1; file_len = [string]$plan.len; file_mtime = [string]$plan.mtime; truncated = [bool]$plan.truncated; plan = $planSave }
            SavePointer $it.FullName $p $lastSave
            continue
          }
          $finished = $false; $stop = $true
          if ($st.off) { ClearQueue; WriteState $today 'stopped-off' '' }
          elseif ($st.status -eq 401 -or $st.status -eq 403) { WriteState $today ('stopped-' + $st.status) $since }
          break   # other 404 / 429 / 5xx / network: this run only
        }
        if ($finished) { Remove-Item -LiteralPath $it.FullName -Force -ErrorAction SilentlyContinue }
      } catch {
        $tries = 1
        try { $tries = [int]$p.tries + 1 } catch {}
        Log ("pointer error {0} tries={1}" -f $_.Exception.GetType().Name, $tries)
        if ($tries -ge $maxTries -or -not $p) { Remove-Item -LiteralPath $it.FullName -Force -ErrorAction SilentlyContinue }
        else {
          # keep the newest progress (a part taken earlier in this run must not be sent again - Fable 12-01 #4)
          $keep = if ($lastSave) { $lastSave } else { @{ next_part = [int]$p.next_part; file_len = [string]$p.file_len; file_mtime = [string]$p.file_mtime; truncated = [bool]$p.truncated; plan = $p.plan } }
          $keep['tries'] = $tries
          SavePointer $it.FullName $p $keep
        }
      }
    }
  } finally { if ($lock) { $lock.Dispose() } }
} catch {
  if ($DryRun) { [Console]::Error.WriteLine('fail ' + $_.Exception.GetType().Name + ': ' + $_.Exception.Message); exit 3 }
  Log ("fail " + $_.Exception.GetType().Name)
}
exit 0
