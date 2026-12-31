# SIGNAL - share this PC's own Claude Code skills (SKILL.md text) with CIOS, once a day, at session end.
# Contract: CIOS docs/integration/01_PERSONAL_CLAUDE_CODE_CONTRACT.md section 8 (POST /api/personal-cc/skills).
# What is read: %USERPROFILE%\.claude\skills\<name>\SKILL.md (PC-wide skills) and, from 12-07, the same shape in the project
#   folders this PC's Claude Code sessions ran in: <project>\.claude\skills\<name>\SKILL.md.
#   - Project folders: hook mode reads cwd from the hook JSON (stdin, UTF-8) and remembers the last 20 folders in
#     ~/.signal/skill-sync-projects.json (the paths stay on this PC - never sent). The home folder itself is not a project.
#     A project folder / its .claude / its skills folder that is a link / junction is skipped.
#   - A project skill is sent as "p-<first 8 hex of sha256(lower-case full folder path)>-<folder name>" (folder name up to
#     49 characters, so 60 in all): two projects never clash with each other or with a PC-wide skill (the server refuses
#     the whole list on a duplicate name). PC-wide skills come first; at most 100 skills in all.
#   - Not read: plugin skills (~/.claude/plugins), CLAUDE.md, memory, transcripts.
#   - Symbolic links / junctions (skill folder or SKILL.md) are skipped (they usually point at plugin or repo copies).
#   - Other files in the same folder: relative name and size only (never their content). The walk never enters a
#     junction / symbolic link / any reparse point (hand-made walk - Get-ChildItem -Recurse enters junctions even when
#     its -Attributes filter hides them). The .git folder is not listed; its presence is sent as "git": true.
#   - A SKILL.md that looks like it holds a secret (key / token / password shapes, same list as the server) is not
#     sent at all - not even its name; only a line in the local log.
#   - Anything the server would refuse is left out here (one bad item makes the server refuse the whole request, every day):
#     a SKILL.md over 20 KB (UTF-8 bytes of the text, also for a UTF-16 file) or with a NUL is not listed at all (log only);
#     an other-file path over 200 characters / with control or : * ? " < > | characters, or a file over 1 GB, is left out of files.
# Flow: (1) list = name + sha256 + size  ->  server answers which names it wants (new or changed only)
#       (2) upload = only those SKILL.md texts. Server 404 (switch off) / 401 / 403 / other 4xx -> stop for today.
#       5xx / network error -> try again at the next session end.
# Once a day (KST). State: ~/.signal/skill-sync.json (last day, last result, hash per skill). Log: ~/.signal/skill-sync.log
# Key: ~/.claude/cios-pcc.json written by the CIOS [connect my PC] command (only its token is read). No key -> do nothing.
# Address: fixed https://os.signalkorea.com/api/personal-cc/skills (contract section 8 - one path, nothing taken from files).
# Hook mode (no -Run): read the hook JSON on stdin only for cwd (remember that project folder), start a detached copy
#   (not when today's run is done), return at once.
# One script per OS: this file works only on Windows; on macOS skill-sync.sh does the work (it does nothing on Windows).
# -DryRun prints two JSON lines instead of sending: the list, then the upload as if the server wanted every skill.
#   A SKILL.md that is not valid UTF-8 is not sent either.
#   -TestHome (only with -DryRun) reads <TestHome>\.claude\skills instead of the real home (tests).
#   -TestProject (only with -DryRun) reads <TestProject>\.claude\skills as the one project folder (tests); with -TestHome
#   and no -TestProject no project folder is read (the remembered list is not used).
# Keep this file ASCII only (Windows PowerShell 5.1).
param([switch]$DryRun, [switch]$Run, [string]$TestHome, [string]$TestProject)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
# PowerShell 7 on macOS / Linux: not ours (skill-sync.sh runs there).
if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows -and -not $DryRun) { exit 0 }
$homeDir = $HOME
if ($DryRun -and $TestHome) { $homeDir = $TestHome }
$stateDir = Join-Path $HOME '.signal'
$stateFile = Join-Path $stateDir 'skill-sync.json'
$logFile = Join-Path $stateDir 'skill-sync.log'
$projFile = Join-Path $stateDir 'skill-sync-projects.json'
$maxProjects = 20
$maxProjName = 49            # "p-" + 8 + "-" + 49 = 60 = the server's name limit
$maxBytes = 20480
$maxFiles = 50
$maxPathChars = 200          # server: files.path 1-200 chars
$maxFileSize = 1073741824    # server: files.size up to 1 GB
$maxWalk = 2000
$strictUtf8 = New-Object Text.UTF8Encoding($false, $true)
function Log($m) {
  if ($DryRun) { return }
  try {
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    if ((Test-Path $logFile) -and ((Get-Item $logFile).Length -gt 1MB)) { Clear-Content -Path $logFile }
    Add-Content -Path $logFile -Value ("{0} {1}" -f (Get-Date -Format s), $m) -Encoding UTF8
  } catch {}
}
function KstToday { return [DateTime]::UtcNow.AddHours(9).ToString('yyyy-MM-dd') }
function ReadState {
  try { if (Test-Path -LiteralPath $stateFile) { return ([IO.File]::ReadAllText($stateFile, [Text.Encoding]::UTF8) | ConvertFrom-Json) } } catch {}
  return $null
}
function WriteState($day, $result, $hashes) {
  try {
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    $o = [ordered]@{ version = 1; last_day = $day; last_at = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); last_result = $result; files = $hashes }
    [IO.File]::WriteAllText($stateFile, ($o | ConvertTo-Json -Depth 4 -Compress), (New-Object Text.UTF8Encoding($false)))
  } catch { Log 'state write failed' }
}
function IsLink($item) { return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint) }
# Project folders (12-07): one entry per folder, most recent first, at most $maxProjects; rooted paths up to 400 characters.
function ProjKey([string]$p) { try { $p = [IO.Path]::GetFullPath($p) } catch {}; return $p.TrimEnd([char[]]@([char]92, [char]47)).ToLowerInvariant() }   # GetFullPath also expands 8.3 short names
function ReadProjects {
  $out = New-Object System.Collections.ArrayList
  try {
    if (Test-Path -LiteralPath $projFile) {
      $j = [IO.File]::ReadAllText($projFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($x in @($j.projects)) {
        $s = [string]$x
        if ($s -and $s.Length -le 400 -and -not ($s -match '[\x00-\x1f]') -and [IO.Path]::IsPathRooted($s)) { [void]$out.Add($s) }
        if ($out.Count -ge $maxProjects) { break }
      }
    }
  } catch {}
  return ,$out.ToArray()
}
function RememberProject([string]$cwd) {
  try {
    if (-not $cwd -or $cwd.Length -gt 400 -or ($cwd -match '[\x00-\x1f]') -or -not [IO.Path]::IsPathRooted($cwd)) { return }
    $full = [IO.Path]::GetFullPath($cwd).TrimEnd([char[]]@([char]92, [char]47))
    if ((ProjKey $full) -eq (ProjKey $HOME)) { return }   # the home folder: its skills are the PC-wide ones
    $list = New-Object System.Collections.ArrayList
    [void]$list.Add($full)
    foreach ($x in (ReadProjects)) { if ($list.Count -lt $maxProjects -and (ProjKey $x) -ne (ProjKey $full)) { [void]$list.Add($x) } }
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    $o = [ordered]@{ version = 1; projects = @($list.ToArray()) }
    [IO.File]::WriteAllText($projFile, ($o | ConvertTo-Json -Depth 3 -Compress), (New-Object Text.UTF8Encoding($false)))
  } catch { Log 'project remember failed' }
}
function Sha256Hex([byte[]]$bytes) {
  $h = [Security.Cryptography.SHA256]::Create()
  try { return (($h.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $h.Dispose() }
}
# Secret shapes - the same list as the server (skill-sync-core.ts secret shapes; Hangul written as \uXXXX so this file stays ASCII).
# The server still checks every text; this only keeps such a text on the PC.
# Word edges are ASCII-only like the server's JS regexes: .NET \b treats Hangul as a word character, so a key glued to a
# Korean word would slip past - (?<![A-Za-z0-9_]) / (?![A-Za-z0-9_]) instead. Digits are [0-9] (.NET \d is any Unicode digit).
$secretRules = @(
  @('cios-key', 'pcc_[A-Za-z0-9_-]{16,}'),
  @('api-key', '(?<![A-Za-z0-9_])sk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}'),
  @('github-token', '(?<![A-Za-z0-9_])(?:ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{16,}'),
  @('aws-key', '(?<![A-Za-z0-9_])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_])'),
  @('slack-token', '(?<![A-Za-z0-9_])xox[abposr]-[A-Za-z0-9-]{10,}'),
  @('google-key', '(?<![A-Za-z0-9_])AIza[0-9A-Za-z_-]{30,}'),
  @('private-key', '-----BEGIN [A-Z ]*PRIVATE KEY-----'),
  @('bearer', '(?<![A-Za-z0-9_])Bearer\s+[A-Za-z0-9._~+/=-]{16,}'),
  @('password', '(?:password|passwd|passcode|pwd|(?<![A-Za-z0-9_])pw|p/w|\uBE44\uBC00\s*\uBC88\uD638|\uD328\uC2A4\uC6CC\uB4DC|\uD328\uC2A4|\uBE44\uBC88|\uC554\uD638|\uB85C\uADF8\uC778\s*\uC815\uBCF4|\uC811\uC18D\s*\uC815\uBCF4|\uC778\uC99D\s*\uD0A4)["'']?\s*[:=]\s*["'']?[^\s"''<>{}$*%]'),
  @('token', '(?:token|\uD1A0\uD070|api[_-]?key|secret|client[_-]?secret|access[_-]?key)["'']?\s*[:=]\s*["'']?[^\s"''<>{}$*%][^\s"'']{5,}'),
  @('id-password', '(?:(?<![A-Za-z0-9_])ID|\uC544\uC774\uB514)\s*[:/]?\s*[^\s/,\u00B7]+\s*[/,\u00B7]\s*(?:(?<![A-Za-z0-9_])PW|\uBE44\uBC88|\uC554\uD638|\uBE44\uBC00\s*\uBC88\uD638|password)\s*[:/]?\s*[^\s"''<>{}$*%]\S*'),
  @('id-password', '(?:(?<![A-Za-z0-9_])ID|\uC544\uC774\uB514)\s*/\s*(?:(?<![A-Za-z0-9_])PW|\uBE44\uBC88|\uC554\uD638|\uBE44\uBC00\s*\uBC88\uD638|password)\s*:?\s*[^\s/<>{}$*%]+\s*/\s*[^\s<>{}$*%]+'),
  @('account', '(?:\uACC4\uC88C|\uC785\uAE08|\uC1A1\uAE08|\uC740\uD589|\uC774\uCCB4)[^0-9\n]{0,12}[0-9]{10,16}(?![0-9])')
)
# Hyphen account shape - same as the server: 2-6 / 2-6 / 2-8 (/ 1-6) digit groups, 10+ digits, not a date (19xx/20xx-m-d...), not a phone (0x(x)-xxx(x)-xxxx).
function AccountLike([string]$n) {
  foreach ($m in [regex]::Matches($n, '(?<![0-9])[0-9]{2,6}-[0-9]{2,6}-[0-9]{2,8}(?:-[0-9]{1,6})?(?![0-9])')) {
    $s = $m.Value
    if (($s -replace '[^0-9]', '').Length -lt 10) { continue }
    if ($s -match '^(?:19|20)[0-9]{2}-[0-9]{1,2}-[0-9]{1,2}') { continue }
    if ($s -match '^0[0-9]{1,2}-[0-9]{3,4}-[0-9]{4}\z') { continue }
    return $true
  }
  return $false
}
function SecretReason([string]$t) {
  $n = $t.Normalize([Text.NormalizationForm]::FormKC) -replace '[\p{Cf}\u034F\u115F\u1160\u3164\uFFA0\uFE00-\uFE0F]', ''
  foreach ($r in $secretRules) { if ([regex]::IsMatch($n, $r[1], [Text.RegularExpressions.RegexOptions]::IgnoreCase)) { return $r[0] } }
  if (AccountLike $n) { return 'account' }
  return $null
}
# One project skill folder -> @{ dir; text; hash; size; git } or $null - the same checks as the PC-wide loop below
#   (link / junction, 20 KB, strict UTF-8, NUL, secret shapes). $label is only for the local log.
function ProjectSkill($d, [string]$label) {
  if (IsLink $d) { return $null }
  $f = Join-Path $d.FullName 'SKILL.md'
  if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { return $null }
  $fi = Get-Item -LiteralPath $f -Force
  if (IsLink $fi) { return $null }
  if ($fi.Length -gt $maxBytes) { Log ('skip too-large ' + $label); return $null }
  try { $text = [IO.File]::ReadAllText($fi.FullName, $strictUtf8) } catch { Log ('skip bad-utf8 ' + $label); return $null }
  $bytes = [Text.Encoding]::UTF8.GetBytes($text)
  if ($bytes.Length -gt $maxBytes) { Log ('skip too-large ' + $label); return $null }
  if ($text.IndexOf([char]0) -ge 0) { Log ('skip nul ' + $label); return $null }
  $why = SecretReason $text
  if ($why) { Log ("skip secret-like {0} ({1})" -f $label, $why); return $null }
  return @{ dir = $d.FullName; text = $text; hash = (Sha256Hex $bytes); size = [int64]$fi.Length; git = (Test-Path -LiteralPath (Join-Path $d.FullName '.git')) }
}
# One other-file entry the server accepts (upload check: path 1-200 chars, no control / \ : * ? " < > |, size 0..1 GB).
function FileOk([string]$rel, [int64]$size) {
  if ($rel.Length -lt 1 -or $rel.Length -gt $maxPathChars) { return $false }
  if ($rel -match '[\x00-\x1f\x7f-\x9f\\:*?"<>|]') { return $false }
  if ($size -lt 0 -or $size -gt $maxFileSize) { return $false }
  return $true
}
# Other files of one skill: relative path + size. Hand-made walk: a junction / symbolic link / reparse point (file or
# folder) is never entered and never listed; .git folders are not entered. At most $maxFiles files, $maxWalk entries.
function ListFiles([string]$dir) {
  $out = New-Object System.Collections.ArrayList
  $base = $dir.TrimEnd('\') + '\'
  $stack = New-Object System.Collections.Stack
  $stack.Push((New-Object IO.DirectoryInfo($dir)))
  $walked = 0
  while ($stack.Count -gt 0 -and $out.Count -lt $maxFiles -and $walked -lt $maxWalk) {
    $cur = $stack.Pop()
    $items = @()
    try { $items = @($cur.GetFileSystemInfos() | Sort-Object Name) } catch { continue }
    foreach ($x in $items) {
      $walked++
      if ($walked -gt $maxWalk) { break }
      if (IsLink $x) { continue }
      if ($x -is [IO.DirectoryInfo]) { if ($x.Name -ne '.git') { $stack.Push($x) }; continue }
      $rel = $x.FullName.Substring($base.Length).Replace('\', '/')
      if ($rel -eq 'SKILL.md') { continue }
      if (-not (FileOk $rel ([int64]$x.Length))) { continue }   # the server would refuse the whole upload
      [void]$out.Add([ordered]@{ path = $rel; size = [int64]$x.Length })
      if ($out.Count -ge $maxFiles) { break }
    }
  }
  return $out.ToArray()
}
function Post($url, $key, $obj) {
  $json = $obj | ConvertTo-Json -Depth 6 -Compress
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -Headers @{ Authorization = "Bearer $key" } `
      -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 30 -MaximumRedirection 0
    return @{ status = [int]$resp.StatusCode; body = ($resp.Content | ConvertFrom-Json) }
  } catch {
    $code = 0
    try { $code = [int]$_.Exception.Response.StatusCode } catch {}
    return @{ status = $code; body = $null }
  }
}
# 4xx = the server refused this request -> sending it again today will not help (stop for today). 5xx / 0 -> next session.
function IsClientError($s) { return ($s -ge 400 -and $s -le 499) }

try {
  $today = KstToday
  $state = ReadState
  $doneToday = [bool]($state -and [string]$state.last_day -eq $today)
  if ($doneToday -and $Run) { exit 0 }   # once a day

  if (-not $Run -and -not $DryRun) {
    # Hook mode: read the hook JSON (UTF-8 bytes - the console code page would break a Hangul path) only for cwd,
    # remember that project folder (12-07), then detach (not when today's run is done) and return.
    $inText = ''
    try {
      if ([Console]::IsInputRedirected) {
        $in = [Console]::OpenStandardInput(); $ms = New-Object IO.MemoryStream; $in.CopyTo($ms)
        if ($ms.Length -le 1048576) { $inText = $strictUtf8.GetString($ms.ToArray()) }
      }
    } catch { $inText = '' }
    if ($inText) { try { RememberProject ([string](($inText | ConvertFrom-Json).cwd)) } catch { Log 'skip bad-hook-input' } }
    if ($doneToday) { exit 0 }   # once a day
    $q = [string][char]34
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File ' + $q + $PSCommandPath + $q + ' -Run'
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    exit 0
  }

  # Key file from the CIOS connect command: only its token is read. The address is fixed (see the top).
  $key = $null; $url = 'https://os.signalkorea.com/api/personal-cc/skills'
  $credFile = Join-Path (Join-Path $HOME '.claude') 'cios-pcc.json'
  if (-not $DryRun -and (Test-Path -LiteralPath $credFile)) {
    try {
      $cred = [IO.File]::ReadAllText($credFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
      $key = [string]$cred.token
    } catch { Log 'skip bad-cred-file'; exit 0 }
  }
  if (-not $DryRun -and -not ($key -cmatch '^pcc_[A-Za-z0-9_-]{43}\z')) { Log 'skip no-key'; exit 0 }

  # Project folders to read (12-07): the remembered list; in a dry run only -TestProject (or the list when no -TestHome).
  $projects = @()
  if ($DryRun -and $TestProject) { $projects = @($TestProject) } elseif (-not ($DryRun -and $TestHome)) { $projects = @(ReadProjects) }
  $root = Join-Path (Join-Path $homeDir '.claude') 'skills'
  if (-not (Test-Path -LiteralPath $root)) { Log 'skip no-skills-folder'; if (-not $projects.Count) { if (-not $DryRun) { WriteState $today 'no-skills' @{} }; exit 0 }; $root = $null }
  # The skills root itself must be a real folder (a link/junction usually points at a plugin or repo copy) -> stop (project folders still read).
  if ($root) { if (IsLink (Get-Item -LiteralPath $root -Force)) { Log 'stop skills-root-is-link'; if (-not $projects.Count) { if (-not $DryRun) { WriteState $today 'root-is-link' @{} }; exit 0 }; $root = $null } }
  $okName = [regex]('^[A-Za-z0-9' + [char]0xAC00 + '-' + [char]0xD7A3 + '._-]{1,60}$')
  $skills = @{}   # name -> @{ dir; text; hash; size; git }
  $homeDirs = @(); if ($root) { $homeDirs = @(Get-ChildItem -LiteralPath $root -Directory -Force) }
  foreach ($d in $homeDirs) {
    # one skill at a time: an error in one skill (odd name, unreadable file ...) skips only that skill
    try {
    if (IsLink $d) { continue }
    if (-not $okName.IsMatch($d.Name)) { continue }
    $f = Join-Path $d.FullName 'SKILL.md'
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
    $fi = Get-Item -LiteralPath $f -Force
    if (IsLink $fi) { continue }
    # Over 20 KB -> not listed at all (the server takes 20 KB at most; log only).
    if ($fi.Length -gt $maxBytes) { Log ('skip too-large ' + $d.Name); continue }
    # BOM is dropped; the hash is over the UTF-8 text sent. Not valid UTF-8 -> not sent (same as skill-sync.sh).
    try { $text = [IO.File]::ReadAllText($fi.FullName, $strictUtf8) } catch { Log ('skip bad-utf8 ' + $d.Name); continue }
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    # A UTF-16 file (BOM) can grow past 20 KB as UTF-8; a NUL is refused by the server -> not listed.
    if ($bytes.Length -gt $maxBytes) { Log ('skip too-large ' + $d.Name); continue }
    if ($text.IndexOf([char]0) -ge 0) { Log ('skip nul ' + $d.Name); continue }
    $why = SecretReason $text
    if ($why) { Log ("skip secret-like {0} ({1})" -f $d.Name, $why); continue }   # not listed, not sent
    $hash = Sha256Hex $bytes
    # names differing only in case: the server refuses the whole list (DUP_NAME) -> keep the first only ($skills ignores case)
    if ($skills.ContainsKey($d.Name)) { Log ('skip duplicate-name ' + $d.Name); continue }
    $skills[$d.Name] = @{ dir = $d.FullName; text = $text; hash = $hash; size = [int64]$fi.Length; git = (Test-Path -LiteralPath (Join-Path $d.FullName '.git')) }
    if ($skills.Count -ge 100) { break }
    } catch { Log ('skip error ' + $_.Exception.GetType().Name); continue }
  }
  # Project folder skills (12-07) - name "p-<8 hex>-<folder>", same checks (ProjectSkill), after the PC-wide ones, 100 in all.
  foreach ($pr in $projects) {
    if ($skills.Count -ge 100) { break }
    $pdirs = @()
    try {
      $pd = Get-Item -LiteralPath ([string]$pr) -Force -ErrorAction Stop
      if (-not ($pd -is [IO.DirectoryInfo]) -or (IsLink $pd)) { Log 'skip project-not-folder-or-link'; continue }
      if ((ProjKey $pd.FullName) -eq (ProjKey $homeDir)) { continue }
      $pc = Join-Path $pd.FullName '.claude'
      if (-not (Test-Path -LiteralPath $pc -PathType Container)) { continue }
      if (IsLink (Get-Item -LiteralPath $pc -Force)) { Log 'skip project-claude-is-link'; continue }
      $proot = Join-Path $pc 'skills'
      if (-not (Test-Path -LiteralPath $proot -PathType Container)) { continue }
      if (IsLink (Get-Item -LiteralPath $proot -Force)) { Log 'skip project-skills-root-is-link'; continue }
      $tag = 'p-' + (Sha256Hex ([Text.Encoding]::UTF8.GetBytes((ProjKey $pd.FullName)))).Substring(0, 8) + '-'
      $pdirs = @(Get-ChildItem -LiteralPath $proot -Directory -Force)
    } catch { Log ('skip project-error ' + $_.Exception.GetType().Name); continue }
    foreach ($d in $pdirs) {
      try {
      if ($d.Name.Length -gt $maxProjName -or -not $okName.IsMatch($d.Name)) { continue }
      $nm = $tag + $d.Name
      $s = ProjectSkill $d $nm
      if (-not $s) { continue }
      if ($skills.ContainsKey($nm)) { Log ('skip duplicate-name ' + $nm); continue }
      $skills[$nm] = $s
      if ($skills.Count -ge 100) { break }
      } catch { Log ('skip error ' + $_.Exception.GetType().Name); continue }
    }
  }
  $hashes = @{}; foreach ($n in $skills.Keys) { $hashes[$n] = $skills[$n].hash }
  $list = @($skills.Keys | Sort-Object | ForEach-Object { [ordered]@{ name = $_; hash = $skills[$_].hash; size = $skills[$_].size } })
  $listBody = [ordered]@{ version = 1; step = 'list'; client = 'claude-code-skill-sync'; skills = $list }

  $want = @()
  if ($DryRun) {
    Write-Output ($listBody | ConvertTo-Json -Depth 6 -Compress)
    $want = @($skills.Keys | Sort-Object)
  } else {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $r = Post $url $key $listBody
    if (IsClientError $r.status) { Log ("stop list status={0}" -f $r.status); WriteState $today ("stopped-" + $r.status) $hashes; exit 0 }
    if ($r.status -ne 200 -or -not $r.body) { Log ("list fail status={0}" -f $r.status); exit 0 }   # 5xx / network: try again next session
    $want = @($r.body.want)
    if ($want.Count -eq 0) { Log 'nothing wanted'; WriteState $today 'nothing-wanted' $hashes; exit 0 }
  }

  $up = @()
  foreach ($n in $want) {
    $s = $skills[[string]$n]
    if (-not $s) { continue }
    $files = @()
    try { $files = @(ListFiles $s.dir) } catch { Log ('skip files-error ' + $_.Exception.GetType().Name); continue }
    $up += [ordered]@{ name = [string]$n; hash = $s.hash; text = $s.text; files = $files; git = [bool]$s.git }
  }
  $upBody = [ordered]@{ version = 1; step = 'upload'; client = 'claude-code-skill-sync'; skills = @($up) }
  if ($DryRun) { Write-Output ($upBody | ConvertTo-Json -Depth 6 -Compress); exit 0 }
  if ($up.Count -eq 0) { WriteState $today 'nothing-to-send' $hashes; exit 0 }
  $r2 = Post $url $key $upBody
  Log ("upload {0} status={1}" -f $up.Count, $r2.status)
  if ($r2.status -eq 200 -or (IsClientError $r2.status)) { WriteState $today ("upload-" + $r2.status) $hashes }
} catch {
  Log ("fail " + $_.Exception.GetType().Name)
}
exit 0
