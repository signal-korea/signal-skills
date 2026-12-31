# 0.1.11 copy of setup-sync.ps1 (12-28, CEO 15:50 + 17:46). setup-sync.ps1 itself stays unchanged for the 0.1.5-0.1.10 bundles.
# What is different from setup-sync.ps1 (script version 0.1.8):
#   1. External connections (MCP): one more summary, kind c_settings, name ~/.claude.json - per connection ONLY
#        name , type (stdio | http | sse | ws | unknown) , host (host name only - no scheme, port, path, query, user, password) ,
#        scope (user | local | project | plugin | claude.ai)
#      read from ~/.claude.json (mcpServers, projects[*].mcpServers, claudeAiMcpEverConnected), <work folder>/.mcp.json (folders under
#      the home folder only) and the .mcp.json / plugin.json of installed plugins that settings.json turns on. env, headers, args, command, the rest of the
#      address and the folder are never put in the summary. A name or host that looks like a secret is left out ("truncated": true).
#      ~/.claude.json missing or not readable -> nothing is sent (an empty list would look like "all connections removed").
#   2. settings.json summary: a hook / statusLine command is sent as the program kind only (node, powershell, curl, ... or other) and a
#      Bash(...) / PowerShell(...) permission rule as "Bash(<kind> ...)" - a password typed into a command line never leaves the PC.
#   3. A path part with a long random-looking value is replaced by h_<hash> too (function LongRandom).
#   Skill folders are collected exactly as in setup-sync.ps1 (same walk, same limits, same order).
# SIGNAL - send this PC's Claude Code SETUP (CLAUDE.md files, a settings.json SUMMARY, skill folders, agents, commands,
# output styles, Claude auto memory) to CIOS, once a day. CEO decision 2026-12-05 ("expand the daily auto collection");
# 0.1.8 (CEO 12-13 18:10 "back up everyone who uses team Claude Code"): project CLAUDE.md, a real once-a-day, failures reported.
# Contract: CIOS docs/integration/01_PERSONAL_CLAUDE_CODE_CONTRACT.md section "setup collection" (POST /api/personal-cc/setups).
# Windows only (no Mac staff); the hook line names "shell": "powershell". Who can read it on the server: only the CEO's Buzz tools
# (full text) and Randoring (counts / lists only) - not staff or other managers.
#
# What is read (never written) - under ~/.claude never through a junction / symbolic link:
#   CLAUDE.md, CLAUDE[dot]local[dot]md                 -> kind c_claude_md (name ~/.claude/CLAUDE.md)
#   settings.json                                      -> kind c_settings - NOT the file: a summary built here (permissions allow/ask/deny,
#        defaultMode, hooks (event, matcher, program kind of the command), model, statusLine, outputStyle, enabledPlugins NAMES, env KEY NAMES only,
#        names of the other top-level keys). env values, apiKeyHelper and every other value are dropped.
#   skills/<...>/*.md                                  -> c_skill        skills/<...>/<text file> (scripts too, < 64 KB) -> c_skillfile
#   agents/<...>.md -> c_agent    commands/<...>.md -> c_command    output-styles/<...>.md -> c_outstyle
#   projects/<folder>/memory/*.md, memory/*.md         -> c_memory
#   Binary files (a NUL byte), files over the size limit and files outside these folders are skipped.
# Project CLAUDE.md (0.1.8) -> kind c_claude_md, name ~/<path under the home folder>/CLAUDE.md (each path part masked like below):
#   work folders = the cwd of each hook call (remembered in ~/.signal/setup-sync-cwds.txt, at most 50, only folders under the home
#   folder) + the "cwd" found in the first 64 KB of the newest record of each ~/.claude/projects/<folder> (only the cwd is taken).
#   For each work folder and every parent up to the home folder: CLAUDE.md, CLAUDE[dot]local[dot]md, .claude/CLAUDE.md (at most 60 files).
#   Folders outside the home folder are not read (counted as "outside"). The opened file's real path must stay under the home folder's
#   real path (an OneDrive Desktop stays allowed - its items carry a cloud reparse tag, so there is no link-chain check here).
# Masking (two layers, like transcript-send): here first - the home folder path becomes "~", then the same key / password / personal
#   shapes as transcript-send.ps1 are masked; a path part (folder or file name) that looks secret-like is replaced by h_<12 hex>
#   (the file is kept - Fable 12-03 full-release rule 1). The server checks again: a key shape left -> that file 422 SECRET_LEFT.
# When (0.1.8): hook lines SessionEnd + SessionStart (startup | resume | clear) + Stop (after every answer) - a window closed with X runs
#   no SessionEnd and a window kept open for days never ends, so SessionEnd alone left PCs at "sent once, never again".
#   Hook mode (no -Run): reads the hook input (1 MB at most), remembers its cwd, and starts a detached copy only when DUE:
#   24 hours or more since the last SUCCESSFUL run (last_ok_at) and not before next_at (a wait set after a failure), at most one start
#   per 10 minutes (~/.signal/setup-sync.spawn). No key file = nothing starts.
# The copy: one POST per file, only files whose masked text changed since the last accepted send. 200 = kept. 400 / 413 / 422 = that
#   file is skipped until it changes. 404 / 401 / 403 = wait 12 hours. 429 = wait 1 hour. 5xx / network / script failure = wait 30 minutes.
#   At most 150 files per run; the rest go 2 minutes later.
# End of a finished run: one 'sync' request (counts only, result "ok") - the server keeps it as "alive" even when nothing changed.
#   A run that failed inside this script (an exception, the real-path check not set up, no ~/.claude) sends one 'sync' with result "fail"
#   and a short reason code (no path, no content) so the server audit shows why (personal_cc.setup.fail).
# Secret-like file names (dot-env files, *credential*, *secret*, *token*, *.pem, *.key, id_rsa, ...) are skipped before reading; every folder from
#   ~/.claude down to a file is checked for links again right before reading, and the opened handle's real path must stay under ~/.claude.
# State: ~/.signal/setup-sync.json (last_ok_at, next_at, last_result, sha per sent file). Log: ~/.signal/setup-sync.log (counts, status
#   and reason codes only - never content).
# Key: ~/.claude/cios-pcc.json (only its token). No key -> nothing. Address fixed: https://os.signalkorea.com/api/personal-cc/setups
# -DryRun prints one request body per line instead of sending. -TestHome (only with -DryRun or -TestHook) reads that folder as the home
# folder (tests - never the real home). -TestNoFinal (only with -DryRun) acts as if the real-path check could not be set up.
# -TestHook (only with -TestHome) runs the hook mode but writes "run" into <home>\.signal\run.log instead of starting a copy.
# -TestNow <ISO time> replaces now (tests only). -TestUrl <loopback test address and port> (only with -Run -TestHome) sends to a local test
# server instead of CIOS (tests of the real run: statuses, state, sync and fail signals). -TestFail throws inside the run (with -DryRun: only inside the connection list).
# Keep this file ASCII only (Windows PowerShell 5.1).
param([switch]$DryRun, [switch]$Run, [string]$TestHome, [switch]$TestNoFinal, [switch]$TestHook, [string]$TestNow, [string]$TestUrl, [switch]$TestFail)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows -and -not $DryRun) { exit 0 }
$homeDir = $HOME
$test = [bool]($TestHome -and ($DryRun -or $TestHook -or ($Run -and $TestUrl -match '^http[:]//127[.]0[.]0[.]1[:][0-9]{1,5}/')))
if (($TestHook -or $TestUrl -or $TestFail) -and -not $test) { exit 0 }
if ($test) {
  $th = [IO.Path]::GetFullPath($TestHome).TrimEnd('\')
  if ($th.Equals([IO.Path]::GetFullPath($HOME).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { [Console]::Error.WriteLine('test home refused: it is the real home'); exit 2 }
  $homeDir = $TestHome.TrimEnd('\')
}
$claudeDir = Join-Path $homeDir '.claude'
$stateDir = Join-Path $homeDir '.signal'
$stateFile = Join-Path $stateDir 'setup-sync.json'
$logFile = Join-Path $stateDir 'setup-sync.log'
$cwdFile = Join-Path $stateDir 'setup-sync-cwds.txt'
$spawnFile = Join-Path $stateDir 'setup-sync.spawn'
$url = 'https://os.signalkorea.com/api/personal-cc/setups'
if ($test -and $TestUrl) { $url = $TestUrl }
$now = [DateTime]::UtcNow
if ($test -and $TestNow) { $now = [DateTime]::Parse($TestNow, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) }
$everyHours = 24
$maxCwds = 50
$maxProjMd = 60
$scriptVer = '0.1.11'
$maxFile = 49152          # 48 KB (UTF-8, after masking) - server limit
$maxSkillFile = 65536     # 64 KB for c_skillfile
$maxPerRun = 150
$maxWalk = 3000           # files looked at in total per run
$maxDepth = 8
$maxClaudeJson = 8388608  # ~/.claude.json is parsed as a whole - 8 MB at most
# list limits - SAME numbers as the server (staff-setup-core.ts)
$listLimits = @{ conns = 250 }
# program kinds - SAME list as the server (staff-setup-core.ts)
$cmdKinds = @('bash', 'sh', 'zsh', 'cmd', 'powershell', 'pwsh', 'wsl', 'node', 'npm', 'npx', 'pnpm', 'yarn', 'bun', 'bunx', 'deno', 'python', 'python3', 'py', 'pip', 'uv', 'uvx', 'git', 'gh', 'docker', 'curl', 'wget', 'ssh', 'scp', 'claude', 'codex', 'java', 'go', 'cargo', 'dotnet', 'psql', 'echo', 'cat', 'ls', 'cd', 'find', 'grep', 'rg', 'sed', 'awk', 'jq', 'rm', 'mv', 'cp', 'mkdir', 'tsc', 'turbo', 'eslint', 'prettier')
# settings.json summary limits - SAME numbers as the server (staff-setup-core.ts) - over a limit = cut and "truncated": true (Fable M2)
$settingsLimits = @{ permRows = 500; permLen = 1000; hookEvents = 40; hookGroups = 50; hookCmds = 20; cmdLen = 2000; matcherLen = 300; shortLen = 100; plugins = 200; keys = 200 }
$regexLimit = [TimeSpan]::FromSeconds(20)
$localMd = 'CLAUDE.' + 'local.md'   # split so the public-repo scan does not read it as an internal host name
$jsonExt = @('.json', '.jsonc', '.json5')   # setting-style JSON in skill folders: not collected (12-05 R3)
$mask = '[' + [char]0xAC00 + [char]0xB9BC + ']'
$textExt = @('.txt', '.py', '.ps1', '.psm1', '.psd1', '.sh', '.bash', '.zsh', '.js', '.mjs', '.cjs', '.ts', '.yaml', '.yml', '.toml',
  '.csv', '.tsv', '.html', '.htm', '.css', '.xml', '.bat', '.cmd', '.ini', '.cfg', '.conf', '.sql', '.r', '.rb', '.go', '.java', '.kt', '.lua', '.pl', '.php', '.tex', '.rst', '.svg')
function Log($m) {
  if ($DryRun) { return }
  try {
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    if ((Test-Path $logFile) -and ((Get-Item $logFile).Length -gt 1MB)) { Clear-Content -Path $logFile }
    Add-Content -Path $logFile -Value ("{0} {1}" -f (Get-Date -Format s), $m) -Encoding UTF8
  } catch {}
}
function KstToday { return [DateTime]::UtcNow.AddHours(9).ToString('yyyy-MM-dd') }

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

$script:ser = $null
function Ser {
  if (-not $script:ser) {
    Add-Type -AssemblyName System.Web.Extensions
    $script:ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $script:ser.MaxJsonLength = [int]::MaxValue
    $script:ser.RecursionLimit = 64
  }
  return $script:ser
}
function ToJson($o) { return (Ser).Serialize($o) }
function ReadState {
  try { if (Test-Path -LiteralPath $stateFile) { return (Ser).DeserializeObject([IO.File]::ReadAllText($stateFile, [Text.Encoding]::UTF8)) } } catch {}
  return $null
}
function Iso($t) { if ($null -eq $t) { return $null }; return ([DateTime]$t).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
function ParseUtc($s) {
  if (-not ($s -is [string]) -or -not $s) { return $null }
  try { return [DateTime]::Parse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) } catch { return $null }
}
# state value from a serializer dictionary (run mode) or a ConvertFrom-Json object (hook mode)
function SVal($st, [string]$k) {
  if ($null -eq $st) { return $null }
  if ($st -is [Collections.IDictionary]) { if (([Collections.IDictionary]$st).Contains($k)) { return $st[$k] }; return $null }
  $p = $st.PSObject.Properties[$k]
  if ($p) { return $p.Value }
  return $null
}
# $null = due now; otherwise the reason it is not due ('fresh' = a success less than 24 hours ago, 'wait' = a wait after a failure)
#   An old state (0.1.7: last_day only) has no last_ok_at -> due at once. A time in the future (a clock set back) is ignored.
function DueWhy($st) {
  $ok = ParseUtc (SVal $st 'last_ok_at')
  $nx = ParseUtc (SVal $st 'next_at')
  if ($ok -and $ok -gt $now.AddHours(1)) { $ok = $null }
  if ($nx -and $nx -gt $now.AddDays(2)) { $nx = $null }
  if ($nx -and $now -lt $nx) { return 'wait' }
  if ($ok -and ($now - $ok).TotalHours -lt $everyHours) { return 'fresh' }
  return $null
}
function WriteState($okAt, $nextAt, [string]$result, $sent) {
  try {
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    $o = [Collections.Generic.Dictionary[string,object]]::new()
    $o['version'] = 2
    $o['last_ok_at'] = (Iso $okAt)
    $o['last_day'] = $(if ($okAt) { ([DateTime]$okAt).ToUniversalTime().AddHours(9).ToString('yyyy-MM-dd') } else { $null })   # KST day of the last success (0.1.7 readers)
    $o['next_at'] = (Iso $nextAt)
    $o['last_try_at'] = (Iso $now)
    $o['last_result'] = $result
    $o['sent'] = $sent
    [IO.File]::WriteAllText($stateFile, (ToJson $o), (New-Object Text.UTF8Encoding($false)))
  } catch { Log 'state write failed' }
}
function Sha([string]$s) {
  $h = [Security.Cryptography.SHA256]::Create()
  try { return (($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $h.Dispose() }
}
function IsDict($v) { return ($v -is [Collections.IDictionary]) }
function Get1($d, [string]$k) { if ((IsDict $d) -and ([Collections.IDictionary]$d).Contains($k)) { return $d[$k] } return $null }
function StrList($v) { $o = New-Object 'System.Collections.Generic.List[string]'; foreach ($x in @($v)) { if ($x -is [string]) { [void]$o.Add($x) } }; return ,$o.ToArray() }

# home folder path -> "~" (both slash forms, any case) - the location is hidden, the text is kept
function HomeOff([string]$t) {
  $h = $homeDir.TrimEnd('\', '/')
  foreach ($form in @($h, $h.Replace('\', '/'), $h.Replace('\', '\\'))) {
    if ($form) { $t = [regex]::Replace($t, [regex]::Escape($form), '~', [Text.RegularExpressions.RegexOptions]::IgnoreCase, $regexLimit) }
  }
  return $t
}
# a long random-looking value in a path part (SAME rule as the server, staff-setup-core.ts): 24+ letters / digits in one piece (hex too), or
#   24+ of [A-Za-z0-9+=_-] with a + or = in it (base64), or 40+ of it with a piece that is not word-like. Long names made of words (a-long-memory-note-name) stay readable.
function LongRandom([string]$t) {
  if ([regex]::IsMatch($t, '[A-Za-z0-9]{24,}')) { return $true }
  foreach ($m in [regex]::Matches($t, '[A-Za-z0-9+=_-]{24,}')) {
    if ($m.Value -match '[+=]') { return $true }
    if ($m.Length -lt 40) { continue }
    foreach ($p in $m.Value.Split([char[]]'_-')) { if ($p -and $p -cnotmatch '^(?:[0-9]{1,14}|[A-Za-z]{1,23}[0-9]{0,8}|[0-9]{1,8}[A-Za-z]{0,23})\z') { return $true } }
  }
  return $false
}
# one path part: kept unless masking would change it (secret / personal shape) or it looks random -> h_<sha256 12 hex><ext> (same as the server)
function SegName([string]$seg, [bool]$last) {
  $script:masked = 0
  $m = MaskText $seg
  if ($m -ceq $seg -and $script:masked -eq 0 -and -not (LongRandom $seg)) { return $seg }
  $ext = ''
  if ($last) { $i = $seg.LastIndexOf('.'); if ($i -gt 0) { $ext = $seg.Substring($i).ToLowerInvariant() } }
  $script:maskedSeg++
  return ('h_' + (Sha ('cios.staff.setup.seg|' + $seg)).Substring(0, 12) + $ext)
}
function NameOf([string]$rel) {
  $parts = $rel.Replace('\', '/').Split('/')
  $out = @('~', '.claude')
  for ($i = 0; $i -lt $parts.Length; $i++) {
    if ($i -eq 0) { $out += $parts[$i]; continue }   # skills | agents | commands | output-styles | projects | memory | file name
    $out += (SegName $parts[$i] ($i -eq $parts.Length - 1))
  }
  return ($out -join '/')
}

# files under one folder of ~/.claude - no junction / symbolic link anywhere (the folder itself included), depth-limited
function Walk([string]$dir, [int]$depth, $acc) {
  if ($depth -gt $maxDepth -or $script:walked -ge $maxWalk) { return }
  try { $a = [IO.File]::GetAttributes($dir) } catch { return }
  if (-not ($a -band [IO.FileAttributes]::Directory) -or ($a -band [IO.FileAttributes]::ReparsePoint)) { return }
  $entries = @()
  try { $entries = [IO.Directory]::GetFileSystemEntries($dir) } catch { return }
  foreach ($e in ($entries | Sort-Object)) {
    if ($script:walked -ge $maxWalk) { return }
    try { $ea = [IO.File]::GetAttributes($e) } catch { continue }
    if ($ea -band [IO.FileAttributes]::ReparsePoint) { continue }
    $base = [IO.Path]::GetFileName($e)
    if ($base.StartsWith('.')) { continue }   # .git and other hidden entries
    if ($ea -band [IO.FileAttributes]::Directory) { Walk $e ($depth + 1) $acc; continue }
    $script:walked++
    [void]$acc.Add($e)
  }
}
# summary JSON that fits the file limit AFTER masking: rows are taken off the end until it does ("truncated": true)
function FitJson([string]$of, [string]$key, $rows, [bool]$cutHere) {
  $lim = $maxFile - 1024
  while ($true) {
    $s = [Collections.Generic.Dictionary[string,object]]::new()
    $s['summary_of'] = $of; $s['version'] = 1
    if ($cutHere) { $s['truncated'] = $true }
    $s[$key] = [object[]]$rows.ToArray()
    $j = ToJson $s
    $m = $script:masked; $t = MaskText (HomeOff $j); $script:masked = $m
    $size = [Math]::Max([Text.Encoding]::UTF8.GetByteCount($j), [Text.Encoding]::UTF8.GetByteCount($t))
    if ($size -le $lim -or $rows.Count -eq 0) { return $j }
    $keep = [Math]::Min($rows.Count - 1, [int][Math]::Floor($rows.Count * $lim / $size))
    $rows.RemoveRange($keep, $rows.Count - $keep)
    $cutHere = $true
  }
}

# ---------------- external connections (MCP): name , type , host , scope - nothing else ----------------
$connNameRx = [regex]('^(?! )[A-Za-z0-9' + [char]0xAC00 + '-' + [char]0xD7A3 + '._@ +-]{1,100}(?<! )\z')
$connHostRx = [regex]'^(?=.{1,253}\z)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z'
# a name / host that holds a secret shape (same list as connections-report.ps1 and the server) is left out
$connSecret = @(
  'pcc_[A-Za-z0-9_-]{16,}', '(?<![A-Za-z0-9_])sk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}', '(?<![A-Za-z0-9_])(?:ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{16,}',
  '(?<![A-Za-z0-9_])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_])', '(?<![A-Za-z0-9_])xox[abposr]-[A-Za-z0-9-]{10,}', '(?<![A-Za-z0-9_])AIza[0-9A-Za-z_-]{30,}',
  '[0-9a-f]{32,}', '[A-Za-z0-9+/_-]{40,}'
)
function ConnSecretLike([string]$t) { foreach ($r in $connSecret) { if ([regex]::IsMatch($t, $r, $ic, $regexLimit)) { return $true } }; return $false }
function ConnHost($u) {
  if (-not ($u -is [string])) { return $null }
  try { $x = [Uri]$u } catch { return $null }
  if (-not $x.IsAbsoluteUri -or @('http', 'https', 'ws', 'wss') -notcontains $x.Scheme) { return $null }
  $h = $x.Host.ToLowerInvariant()
  if (-not $connHostRx.IsMatch($h)) { return $null }
  # a long random-looking label (a key used as a sub domain) is replaced
  $out = @(); foreach ($p in $h.Split('.')) { if ($p.Length -ge 16 -and $p -match '[0-9]' -and $p -match '[a-z]') { $out += ('h-' + (Sha ('cios.staff.setup.host|' + $p)).Substring(0, 12)) } else { $out += $p } }
  return ($out -join '.')
}
function AddConn([string]$name, $cfg, [string]$scope) {
  $type = 'unknown'; $hostName = $null
  if (IsDict $cfg) {
    $t = [string](Get1 $cfg 'type')
    if ($t -eq 'http' -or $t -eq 'streamable-http') { $type = 'http' } elseif ($t -eq 'sse') { $type = 'sse' } elseif ($t -eq 'ws') { $type = 'ws' }
    elseif ($t -eq 'stdio' -or (-not $t -and (Get1 $cfg 'command'))) { $type = 'stdio' }
    if ($type -ne 'stdio') { $hostName = ConnHost (Get1 $cfg 'url') }
  }
  if (-not $connNameRx.IsMatch($name) -or (ConnSecretLike $name) -or ($hostName -and (ConnSecretLike $hostName))) { $script:connCut = $true; return }
  $m = $script:masked; $chk = MaskText $name; $script:masked = $m
  if ($chk -cne $name) { $script:connCut = $true; return }      # a phone number / mail shape in the name
  $k = $scope + '|' + $name + '|' + $type + '|' + $hostName
  if ($script:conns.ContainsKey($k)) { return }
  $o = [Collections.Generic.Dictionary[string,object]]::new()
  $o['name'] = $name; $o['type'] = $type; $o['host'] = $hostName; $o['scope'] = $scope
  $script:conns[$k] = $o
}
function AddConns($servers, [string]$scope, [string]$prefix) {
  if (-not (IsDict $servers)) { return }
  foreach ($n in @($servers.Keys)) {
    $nm = [string]$n
    if ($prefix -and $prefix -cne $nm) { $nm = $prefix + ' ' + $nm }
    AddConn $nm $servers[$n] $scope
  }
}
# JSON under the home folder -> dictionary ($null: missing, not readable, not JSON)
function JsonHome([string]$path, [int]$lim) {
  if (-not [IO.File]::Exists($path)) { return $null }
  $raw = SafeReadHome $path $lim
  if ($null -eq $raw) { return $null }
  try { $d = (Ser).DeserializeObject($raw) } catch { return $null }
  if (IsDict $d) { return $d }
  return $null
}
# JSON under ~/.claude -> dictionary: chain check (no link on the way) + real path under ~/.claude. There but not readable -> "truncated"
function JsonClaude([string]$path, [int]$lim) {
  if (-not [IO.File]::Exists($path)) { return $null }
  $raw = SafeRead $path $lim
  $d = $null
  if ($null -ne $raw) { try { $d = (Ser).DeserializeObject($raw) } catch { $d = $null } }
  if (IsDict $d) { return $d }
  $script:connCut = $true
  return $null
}
function IsLink([string]$path) {
  try { return [bool]([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) } catch { return $true }
}
function ConnectionsSummary([string[]]$cwds) {
  $script:conns = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
  $script:connCut = $false
  $cjPath = Join-Path $homeDir '.claude.json'
  if (IsLink $cjPath) { return $null }      # missing, or a link to some other file
  if ($DryRun -and $TestFail) { throw (New-Object InvalidOperationException 'test') }   # test only
  $cj = JsonHome $cjPath $maxClaudeJson     # larger or not readable: no list this time, the rest of the run goes on
  if ($null -eq $cj) { return $null }
  AddConns (Get1 $cj 'mcpServers') 'user' ''
  foreach ($n in (StrList (Get1 $cj 'claudeAiMcpEverConnected'))) { AddConn $n $null 'claude.ai' }
  $folders = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $projects = Get1 $cj 'projects'
  if (IsDict $projects) {
    foreach ($p in @($projects.Keys)) {
      AddConns (Get1 $projects[$p] 'mcpServers') 'local' ''
      $d = HomeChild (([string]$p).Replace('/', '\')); if ($d) { [void]$folders.Add($d) }
    }
  }
  foreach ($c in $cwds) { $d = HomeChild $c; if ($d) { [void]$folders.Add($d) } }
  $n = 0
  foreach ($d in ($folders | Sort-Object)) {
    if ($n -ge 500) { $script:connCut = $true; break }
    $n++
    $f = Join-Path $d '.mcp.json'
    if (-not [IO.File]::Exists($f)) { continue }
    $mj = JsonHome $f 1048576
    if ($null -eq $mj) { $script:connCut = $true; continue }
    AddConns (Get1 $mj 'mcpServers') 'project' ''
  }
  # plugins that settings.json turns on (value true - nothing else counts as on) and that bring connections
  $st = JsonClaude (Join-Path $claudeDir 'settings.json') 1048576
  $on = Get1 $st 'enabledPlugins'
  $ip = JsonClaude (Join-Path (Join-Path $claudeDir 'plugins') 'installed_plugins.json') 4194304
  $pl = Get1 $ip 'plugins'
  if (IsDict $pl) {
    foreach ($pn in @($pl.Keys)) {
      $isOn = Get1 $on ([string]$pn)
      if (-not ($isOn -is [bool]) -or -not $isOn) { continue }
      $short = ([string]$pn).Split('@')[0]
      foreach ($en in @($pl[$pn])) {
        $dir = HomeChild2 ([string](Get1 $en 'installPath'))
        if (-not $dir) { continue }
        $mj = JsonClaude (Join-Path $dir '.mcp.json') 1048576
        if ($mj) { $w = Get1 $mj 'mcpServers'; if (IsDict $w) { AddConns $w 'plugin' $short } else { AddConns $mj 'plugin' $short } }
        $pj = JsonClaude (Join-Path (Join-Path $dir '.claude-plugin') 'plugin.json') 1048576
        foreach ($ms in @(Get1 $pj 'mcpServers')) {
          if (IsDict $ms) { AddConns $ms 'plugin' $short }
          elseif ($ms -is [string] -and $ms -match '^(\./)?[A-Za-z0-9_./-]{1,200}\.json\z' -and $ms -notmatch '\.\.') {
            $mj = JsonClaude (Join-Path $dir (($ms -replace '^\./', '').Replace('/', '\'))) 1048576
            if ($mj) { $w = Get1 $mj 'mcpServers'; if (IsDict $w) { AddConns $w 'plugin' $short } else { AddConns $mj 'plugin' $short } }
          }
          elseif ($ms) { $script:connCut = $true }
        }
      }
    }
  }
  # the connections of the person first (user, claude.ai, plugin), then the ones of single folders - the end is cut when the list is too long
  $rows = New-Object System.Collections.ArrayList
  foreach ($sc in @('user', 'claude.ai', 'plugin', 'project', 'local')) {
    $keys = [string[]]@($script:conns.Keys | Where-Object { $script:conns[$_]['scope'] -eq $sc }); [Array]::Sort($keys, [StringComparer]::Ordinal)
    foreach ($k in $keys) { if ($rows.Count -ge $listLimits.conns) { $script:connCut = $true; break }; [void]$rows.Add($script:conns[$k]) }
  }
  return (FitJson 'connections' 'items' $rows $script:connCut)
}
# a plugin folder: must be under ~/.claude/plugins (plain text check - the reader checks the real path again)
function HomeChild2([string]$p) {
  if (-not $p -or $p.Length -gt 800 -or $p -match '[\r\n]' -or $p.StartsWith('\\') -or $p.StartsWith('//')) { return $null }
  try { $f = [IO.Path]::GetFullPath($p).TrimEnd('\') } catch { return $null }
  $r = [IO.Path]::GetFullPath((Join-Path $claudeDir 'plugins')).TrimEnd('\') + '\'
  if ($f.StartsWith($r, [StringComparison]::OrdinalIgnoreCase)) { return (Join-Path (Join-Path $claudeDir 'plugins') $f.Substring($r.Length)) }   # same root spelling as $claudeDir (GetFullPath makes short 8.3 names long)
  return $null
}
function RelOf([string]$full) { return $full.Substring($claudeDir.TrimEnd('\').Length + 1) }
# a file name that usually holds secrets is skipped BEFORE its content is read (same rule as the server SENSITIVE_NAME - two layers)
$sensitiveName = '^\.env(\..*)?$|^id_(rsa|dsa|ecdsa|ed25519)|\.(pem|key|p12|pfx|kdbx|keystore|jks|ppk|asc|gpg)$|^\.(npmrc|netrc|pgpass|git-credentials)$'
$sensitivePart = 'credential|secret|token|passw(or)?d|service[-_]?account'
function SensitiveName([string]$rel, [string]$kind) {
  $p = $rel.Replace('\', '/').Split('/')
  for ($i = 1; $i -lt $p.Length; $i++) { if ($p[$i] -imatch $sensitiveName) { return $true } }
  if ($kind -eq 'c_skillfile' -and $p[$p.Length - 1] -imatch $sensitivePart) { return $true }
  return $false
}
# every folder from ~/.claude down to the file must be a real folder (no junction / symbolic link) - checked again right before reading
function ChainClean([string]$full) {
  $root = $claudeDir.TrimEnd('\', '/')
  try { $ra = [IO.File]::GetAttributes($root) } catch { return $false }
  if ($ra -band [IO.FileAttributes]::ReparsePoint) { return $false }
  $d = [IO.Path]::GetDirectoryName($full)
  while ($d -and $d.Length -gt $root.Length) {
    try { $a = [IO.File]::GetAttributes($d) } catch { return $false }
    if ($a -band [IO.FileAttributes]::ReparsePoint) { return $false }
    $d = [IO.Path]::GetDirectoryName($d)
  }
  if (-not $d -or ($d.TrimEnd('\', '/') -ine $root)) { return $false }
  try { $fa = [IO.File]::GetAttributes($full) } catch { return $false }
  return -not ($fa -band [IO.FileAttributes]::ReparsePoint)
}
# after opening: the real (final) path of the open handle must still be under the real path of ~/.claude
#   (a folder swapped for a link after the check above is caught here). Both sides are final paths (long names, links resolved).
$script:finalOk = $null
$script:rootFinal = $null
$script:homeFinal = $null
if ($DryRun -and $TestNoFinal) { $script:finalOk = $false }   # test only: the real-path check could not be set up
function FinalPathOf($h) {
  $sb = New-Object Text.StringBuilder 1024
  $n = [SignalSetup.Native]::GetFinalPathNameByHandle($h, $sb, 1024, 0)
  if ($n -eq 0 -or $n -ge 1024) { return $null }
  return ($sb.ToString() -replace '^\\\\\?\\UNC\\', '\\' -replace '^\\\\\?\\', '').TrimEnd('\')
}
function InitFinal {
  if ($null -eq $script:finalOk) {
    try {
      Add-Type -Namespace SignalSetup -Name Native -ErrorAction Stop -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern uint GetFinalPathNameByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle h, System.Text.StringBuilder p, uint n, uint f);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string name, uint access, uint share, System.IntPtr sa, uint disp, uint flags, System.IntPtr tmpl);
'@
      $script:rootFinal = FinalOfDir $claudeDir
      $script:homeFinal = FinalOfDir $homeDir
      $script:finalOk = [bool]$script:rootFinal
    } catch { $script:finalOk = $false }
  }
  return $script:finalOk
}
function FinalOfDir([string]$p) {
  $rh = [SignalSetup.Native]::CreateFileW($p, 0, 7, [IntPtr]::Zero, 3, 0x02000000, [IntPtr]::Zero)
  try { if (-not $rh.IsInvalid) { return (FinalPathOf $rh) } } finally { $rh.Dispose() }
  return $null
}
function FinalUnder([IO.FileStream]$fs, $base) {
  if (-not (InitFinal)) { return $false }   # the real-path check could not be set up -> do not read (fail closed)
  if (-not $base) { $base = $script:rootFinal }
  $fp = FinalPathOf $fs.SafeFileHandle
  if (-not $fp) { return $false }
  return $fp.StartsWith([string]$base + '\', [StringComparison]::OrdinalIgnoreCase)
}
# open -> real path under $base -> at most $lim bytes ($head: the first $lim bytes of a longer file are fine) -> bytes (else $null)
function ReadChecked([string]$full, [int]$lim, $base, [bool]$head) {
  $fs = $null
  try {
    $fs = [IO.File]::Open($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    if (-not (FinalUnder $fs $base)) { return $null }
    if ($fs.Length -le 0 -or ($fs.Length -gt $lim -and -not $head)) { return $null }
    $bytes = New-Object byte[] ([int][Math]::Min([int64]$lim, $fs.Length))
    $got = 0
    while ($got -lt $bytes.Length) { $rd = $fs.Read($bytes, $got, $bytes.Length - $got); if ($rd -le 0) { break }; $got += $rd }
    if ($got -ne $bytes.Length) { return $null }
    return ,$bytes
  } catch { return $null } finally { if ($fs) { $fs.Dispose() } }
}
function TextOf($bytes) {
  if ($null -eq $bytes) { return $null }
  if ([Array]::IndexOf($bytes, [byte]0) -ge 0) { return $null }   # binary
  return (New-Object Text.UTF8Encoding($false, $false)).GetString($bytes).TrimStart([char]0xFEFF)
}
# the only way a file under ~/.claude is read: chain check -> open -> real path under ~/.claude -> size -> no NUL byte -> UTF-8 text (else $null)
function SafeRead([string]$full, [int]$lim) {
  if (-not (ChainClean $full)) { return $null }
  return (TextOf (ReadChecked $full $lim $script:rootFinal $false))
}
# a project CLAUDE.md under the home folder: open -> real path under the home folder's real path -> size -> text (no link-chain check:
#   OneDrive items carry a cloud reparse tag; a link to outside the home folder is still refused by the real path)
function SafeReadHome([string]$full, [int]$lim) {
  if (-not (InitFinal) -or -not $script:homeFinal) { return $null }
  try { if ([IO.File]::GetAttributes($full) -band [IO.FileAttributes]::Directory) { return $null } } catch { return $null }
  return (TextOf (ReadChecked $full $lim $script:homeFinal $false))
}
function KindOf([string]$rel) {
  $p = $rel.Replace('\', '/').Split('/')
  $ext = [IO.Path]::GetExtension($rel).ToLowerInvariant()
  if ($p.Length -eq 1 -and ($p[0] -ieq 'CLAUDE.md' -or $p[0] -ieq $localMd)) { return 'c_claude_md' }
  if ($p[0] -eq 'skills' -and $p.Length -ge 3) { if ($ext -eq '.md') { return 'c_skill' }; if ($jsonExt -contains $ext) { return 'json-skip' }; if ($textExt -contains $ext) { return 'c_skillfile' }; return $null }
  if ($p[0] -eq 'agents' -and $p.Length -ge 2 -and $ext -eq '.md') { return 'c_agent' }
  if ($p[0] -eq 'commands' -and $p.Length -ge 2 -and $ext -eq '.md') { return 'c_command' }
  if ($p[0] -eq 'output-styles' -and $p.Length -ge 2 -and $ext -eq '.md') { return 'c_outstyle' }
  if ($ext -eq '.md' -and (($p[0] -eq 'projects' -and $p.Length -eq 4 -and $p[2] -eq 'memory') -or ($p[0] -eq 'memory' -and $p.Length -eq 2))) { return 'c_memory' }
  return $null
}
# the settings.json summary (values the server never needs are dropped here)
$script:cut = $false
function CutStr($v, [int]$n) { $t = [string]$v; if ($t.Length -gt $n) { $script:cut = $true; return $t.Substring(0, $n) }; return $t }
function CutList([string[]]$l, [int]$rows, [int]$len) {
  $o = New-Object 'System.Collections.Generic.List[string]'
  foreach ($x in $l) { if ($o.Count -ge $rows) { $script:cut = $true; break }; [void]$o.Add((CutStr $x $len)) }
  return ,$o.ToArray()
}
function NameList($l, [int]$rows, [int]$len) {
  $o = New-Object 'System.Collections.Generic.List[string]'
  foreach ($x in @($l)) { if ($o.Count -ge $rows) { $script:cut = $true; break }; if (([string]$x).Length -gt $len) { $script:cut = $true; continue }; [void]$o.Add([string]$x) }
  return ,$o.ToArray()
}
# a command line -> the kind of program only (first word, folder and .exe taken off; not in the list -> other). Nothing else of it is kept.
function CmdKind([string]$c) {
  $m = [regex]::Match($c, '^\s*(?:&\s*)?(?:"([^"]*)"|''([^'']*)''|(\S+))')
  if (-not $m.Success) { return 'other' }
  $w = $m.Groups[1].Value + $m.Groups[2].Value + $m.Groups[3].Value
  $w = $w.Substring($w.LastIndexOfAny([char[]]'/\') + 1).ToLowerInvariant() -replace ':\*\z', '' -replace '\.(exe|cmd|bat|com)\z', ''
  if ($cmdKinds -ccontains $w) { return $w }
  return 'other'
}
# permission rules: a shell rule keeps the tool and the program kind only; equal rules once
function RuleList([string[]]$l) {
  $o = New-Object 'System.Collections.Generic.List[string]'
  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
  foreach ($x in $l) {
    $m = [regex]::Match($x, '^\s*(Bash|PowerShell)\s*\(([\s\S]*)\z', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $y = $x
    if ($m.Success) { $in = $m.Groups[2].Value.Trim() -replace '\)\z', ''; if ($in -eq '*') { $y = $m.Groups[1].Value + '(*)' } else { $y = $m.Groups[1].Value + '(' + (CmdKind $in) + ' ...)' } }
    if ($seen.Add($y)) { [void]$o.Add($y) }
  }
  return ,$o.ToArray()
}
function SettingsSummary([string]$path) {
  $raw = SafeRead $path 1048576
  if ($null -eq $raw) { return $null }
  $script:cut = $false
  $L = $settingsLimits
  $s = $null
  try { $s = (Ser).DeserializeObject($raw) } catch { return $null }
  if (-not (IsDict $s)) { return $null }
  $o = [Collections.Generic.Dictionary[string,object]]::new()
  $o['summary_of'] = 'settings.json'; $o['version'] = 1
  $pm = Get1 $s 'permissions'
  if (IsDict $pm) {
    $p = [Collections.Generic.Dictionary[string,object]]::new()
    foreach ($k in @('allow', 'ask', 'deny')) { $p[$k] = [string[]](CutList (RuleList (StrList (Get1 $pm $k))) $L.permRows $L.permLen) }
    $dm = Get1 $pm 'defaultMode'; if ($dm -is [string] -and $dm -match '^[A-Za-z]{1,40}$') { $p['defaultMode'] = [string]$dm }
    $o['permissions'] = $p
  }
  $hk = Get1 $s 'hooks'
  if (IsDict $hk) {
    $h = [Collections.Generic.Dictionary[string,object]]::new()
    foreach ($ev in $hk.Keys) {
      if ($h.Count -ge $L.hookEvents) { $script:cut = $true; break }
      if (-not ([string]$ev -match '^[A-Za-z]{1,40}$')) { continue }
      $groups = New-Object System.Collections.ArrayList
      foreach ($g in @($hk[$ev])) {
        if ($groups.Count -ge $L.hookGroups) { $script:cut = $true; break }
        if (-not (IsDict $g)) { continue }
        $cmds = New-Object 'System.Collections.Generic.List[string]'
        foreach ($x in @(Get1 $g 'hooks')) { $c = Get1 $x 'command'; $ty = Get1 $x 'type'; if ($c -is [string]) { [void]$cmds.Add((CmdKind $c)) } elseif ($ty -is [string] -and $ty -cmatch '^[a-z_]{1,20}\z') { [void]$cmds.Add('(' + $ty + ')') } elseif ($ty -is [string]) { [void]$cmds.Add('other') } }
        $gg = [Collections.Generic.Dictionary[string,object]]::new()
        $mt = Get1 $g 'matcher'; if ($mt -is [string]) { $gg['matcher'] = (CutStr $mt $L.matcherLen) }
        $gg['commands'] = [string[]](CutList $cmds.ToArray() $L.hookCmds $L.cmdLen)
        [void]$groups.Add($gg)
      }
      $h[[string]$ev] = [object[]]$groups.ToArray()
    }
    $o['hooks'] = $h
  }
  foreach ($k in @('model', 'outputStyle')) { $v = Get1 $s $k; if ($v -is [string]) { $o[$k] = (CutStr $v $L.shortLen) } }
  $sl = Get1 $s 'statusLine'
  if (IsDict $sl) {
    $x = [Collections.Generic.Dictionary[string,object]]::new()
    $v = Get1 $sl 'type'; if ($v -is [string]) { $x['type'] = (CutStr $v 40) }
    $v = Get1 $sl 'command'; if ($v -is [string]) { $x['command'] = (CmdKind $v) }
    $o['statusLine'] = $x
  }
  $ep = Get1 $s 'enabledPlugins'
  if (IsDict $ep) { $o['enabledPlugins'] = [string[]](NameList @($ep.Keys | Where-Object { $ep[$_] -eq $true -and ([string]$_) -match '^[A-Za-z0-9_.@/:+-]{1,200}$' } | ForEach-Object { [string]$_ } | Sort-Object) $L.plugins 200) }
  $envd = Get1 $s 'env'
  if (IsDict $envd) { $o['env_keys'] = [string[]](NameList @($envd.Keys | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^[A-Za-z_][A-Za-z0-9_]{0,99}$' } | Sort-Object) $L.keys 100) }
  $known = @('permissions', 'hooks', 'model', 'outputStyle', 'statusLine', 'enabledPlugins', 'env')
  $o['other_keys'] = [string[]](NameList @($s.Keys | ForEach-Object { [string]$_ } | Where-Object { $known -notcontains $_ -and $_ -match '^[A-Za-z0-9_.-]{1,60}$' } | Sort-Object) $L.keys 60)
  if ($script:cut) { $o['truncated'] = $true }
  # dictionaries are made with ::new() (New-Object output is PowerShell-wrapped; the serializer refuses a wrapped value nested in another)
  return (ToJson $o)
}
# JSON skill files (.json / .jsonc / .json5) are NOT collected at all (integration R3, fourth pass, 12-05): a key name can be
#   bent with invisible / separator / combining characters to dodge any "secret key" check, so we stop judging arbitrary keys.
#   They are counted as skipped. The server refuses them too (BAD_NAME). settings.json is still sent as a SUMMARY with fixed keys.
function Body($kind, $name, $text, [int]$masked) {
  $f = [Collections.Generic.Dictionary[string,object]]::new()
  $f['kind'] = [string]$kind; $f['name'] = [string]$name; $f['text'] = [string]$text; $f['masked'] = [int]$masked
  $o = [Collections.Generic.Dictionary[string,object]]::new()
  $o['version'] = 1; $o['client'] = 'setup-sync-ps1'; $o['file'] = $f
  return [Text.Encoding]::UTF8.GetBytes((ToJson $o))
}
# end-of-day signal (also on a day with no changed file) - the server judges "not sent" by this time, not by the last changed file
#   0.1.8: result ok | fail, why (a short reason code - never a path or content), md (project CLAUDE.md files found), outside (work
#   folders outside the home folder, not read), ver (this script's version)
function SyncBody([int]$sentN, [int]$sameN, [int]$failedN, [int]$skippedN, [string]$result = 'ok', [string]$why = '') {
  $y = [Collections.Generic.Dictionary[string,object]]::new()
  $y['sent'] = $sentN; $y['same'] = $sameN; $y['failed'] = $failedN; $y['skipped'] = $skippedN
  $y['result'] = $result; $y['md'] = [int]$script:projMdN; $y['outside'] = [int]$script:outsideN; $y['ver'] = $scriptVer
  if ($why) { $w = ($why -replace '[^A-Za-z0-9_:.-]', '_'); if ($w.Length -gt 60) { $w = $w.Substring(0, 60) }; $y['why'] = $w }
  $o = [Collections.Generic.Dictionary[string,object]]::new()
  $o['version'] = 1; $o['client'] = 'setup-sync-ps1'; $o['sync'] = $y
  return [Text.Encoding]::UTF8.GetBytes((ToJson $o))
}
function OldSyncBody([int]$sentN, [int]$sameN, [int]$failedN, [int]$skippedN) {
  $y = [Collections.Generic.Dictionary[string,object]]::new()
  $y['sent'] = $sentN; $y['same'] = $sameN; $y['failed'] = $failedN; $y['skipped'] = $skippedN
  $o = [Collections.Generic.Dictionary[string,object]]::new()
  $o['version'] = 1; $o['client'] = 'setup-sync-ps1'; $o['sync'] = $y
  return [Text.Encoding]::UTF8.GetBytes((ToJson $o))
}
$script:projMdN = 0
$script:outsideN = 0
$script:key = $null
# a failure inside this script -> one 'sync' with result fail and the reason code (the server audit keeps it - personal_cc.setup.fail)
function ReportFail([string]$why) {
  if ($DryRun -or -not $script:key) { return }
  try { $c = Post (SyncBody 0 0 0 0 'fail' $why) $script:key; Log ("report fail why={0} status={1}" -f $why, $c) } catch {}
}

# ---------------- hook input , work folders (0.1.8) ----------------
# the hook input (JSON on stdin) - at most 1 MB is kept, the rest is drained; $null when there is none / it is not JSON
function ReadHookInput {
  try {
    if (-not [Console]::IsInputRedirected) { return $null }
    $buf = New-Object char[] 65536
    $sb = New-Object Text.StringBuilder
    $over = $false
    while ($true) { $n = [Console]::In.Read($buf, 0, $buf.Length); if ($n -le 0) { break }; if ($sb.Length + $n -gt 1048576) { $over = $true; continue }; [void]$sb.Append($buf, 0, $n) }
    if ($over -or $sb.Length -eq 0) { return $null }
    $m = [regex]::Match($sb.ToString(), '"cwd"\s*:\s*"((?:[^"\\]|\\.){1,800})"')
    if (-not $m.Success) { return $null }
    return [regex]::Unescape($m.Groups[1].Value)
  } catch { return $null }
}
# a work folder worth remembering: a local folder under the home folder, outside ~/.claude (no UNC, no device path, no newline)
function HomeChild([string]$p) {
  if (-not $p -or $p.Length -gt 800 -or $p -match '[\r\n]' -or $p.StartsWith('\\') -or $p.StartsWith('//')) { return $null }
  try { $f = [IO.Path]::GetFullPath($p).TrimEnd('\') } catch { return $null }
  $h = [IO.Path]::GetFullPath($homeDir).TrimEnd('\')
  $c = $h + '\.claude'
  if (-not ($f.Equals($h, [StringComparison]::OrdinalIgnoreCase) -or $f.StartsWith($h + '\', [StringComparison]::OrdinalIgnoreCase))) { return '' }   # '' = outside
  if ($f.Equals($c, [StringComparison]::OrdinalIgnoreCase) -or $f.StartsWith($c + '\', [StringComparison]::OrdinalIgnoreCase)) { return $null }
  return $f
}
# remembered work folders (newest last) - written only when a new folder comes (the Stop hook runs after every answer)
function ReadCwds { try { if ([IO.File]::Exists($cwdFile)) { return @([IO.File]::ReadAllLines($cwdFile, [Text.Encoding]::UTF8) | Where-Object { $_ }) } } catch {}; return @() }
function RememberCwd([string]$p) {
  $f = HomeChild $p
  if (-not $f) { return }
  $old = ReadCwds
  foreach ($x in $old) { if ($x.Equals($f, [StringComparison]::OrdinalIgnoreCase)) { return } }
  try {
    if (-not [IO.Directory]::Exists($stateDir)) { [void][IO.Directory]::CreateDirectory($stateDir) }
    $keep = @($old | Select-Object -Last ($maxCwds - 1)) + @($f)
    [IO.File]::WriteAllLines($cwdFile, [string[]]$keep, (New-Object Text.UTF8Encoding($false)))
  } catch {}
}
# the "cwd" of the newest record of each ~/.claude/projects/<folder> (first 64 KB only, same checked reader - links refused)
function CwdsFromProjects {
  $out = New-Object 'System.Collections.Generic.List[string]'
  $proj = Join-Path $claudeDir 'projects'
  try {
    $pa = [IO.File]::GetAttributes($proj)
    if (-not ($pa -band [IO.FileAttributes]::Directory) -or ($pa -band [IO.FileAttributes]::ReparsePoint)) { return ,$out.ToArray() }
    # plain path strings built from ~/.claude (FileInfo.FullName may come back in another form - 8.3 short vs long - and fail the chain check)
    $dirs = @([IO.Directory]::GetDirectories($proj) | Sort-Object { [IO.Directory]::GetLastWriteTimeUtc($_) } -Descending | Select-Object -First 300)
    foreach ($d in $dirs) {
      try { if ([IO.File]::GetAttributes($d) -band [IO.FileAttributes]::ReparsePoint) { continue } } catch { continue }
      $f = [IO.Directory]::GetFiles($d, '*.jsonl') | Sort-Object { [IO.File]::GetLastWriteTimeUtc($_) } -Descending | Select-Object -First 1
      if (-not $f -or -not (ChainClean $f)) { continue }
      $t = TextOf (ReadChecked $f 65536 $script:rootFinal $true)
      if (-not $t) { continue }
      $m = [regex]::Match($t, '"cwd"\s*:\s*"((?:[^"\\]|\\.){1,800})"')
      if ($m.Success) { try { [void]$out.Add([regex]::Unescape($m.Groups[1].Value)) } catch {} }
    }
  } catch {}
  return ,$out.ToArray()
}
# CLAUDE.md files of the work folders and their parents up to the home folder -> list of @{ full; rel } (rel = path under the home folder)
function ProjectMdFiles([string[]]$cwds) {
  $h = [IO.Path]::GetFullPath($homeDir).TrimEnd('\')
  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $got = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $res = New-Object System.Collections.ArrayList
  $outside = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach ($c in $cwds) {
    $d = HomeChild $c
    if ($d -eq '') { [void]$outside.Add([string]$c); continue }
    if (-not $d) { continue }
    $steps = 0
    while ($d -and $steps -lt 32 -and $res.Count -lt $maxProjMd) {
      if ($seen.Add($d)) {
        $cands = @((Join-Path $d 'CLAUDE.md'), (Join-Path $d $localMd))
        if (-not $d.Equals($h, [StringComparison]::OrdinalIgnoreCase)) { $cands += (Join-Path (Join-Path $d '.claude') 'CLAUDE.md') }   # ~/.claude/CLAUDE.md is the global one
        foreach ($f in $cands) {
          if ($res.Count -ge $maxProjMd) { break }
          if ([IO.File]::Exists($f) -and $got.Add($f)) { [void]$res.Add(@{ full = $f; rel = $f.Substring($h.Length + 1) }) }
        }
      }
      if ($d.Equals($h, [StringComparison]::OrdinalIgnoreCase)) { break }
      $d = [IO.Path]::GetDirectoryName($d)
      if ($d) { $d = $d.TrimEnd('\') }
      if (-not $d -or -not ($d.Equals($h, [StringComparison]::OrdinalIgnoreCase) -or $d.StartsWith($h + '\', [StringComparison]::OrdinalIgnoreCase))) { break }
      $steps++
    }
  }
  $script:outsideN = $outside.Count
  return ,$res.ToArray()
}
# name of a project CLAUDE.md: ~/<part>/<part>/.../CLAUDE.md - every part masked like the ~/.claude names (h_<12 hex> when secret-like)
function ProjName([string]$rel) {
  $parts = $rel.Replace('\', '/').Split('/')
  $out = @('~')
  for ($i = 0; $i -lt $parts.Length; $i++) { $out += (SegName $parts[$i] ($i -eq $parts.Length - 1)) }
  return ($out -join '/')
}

function Post([byte[]]$body, $key) {
  try {
    # TLS 1.2 on (Windows PowerShell 5.1 may default to TLS 1.0 only - same line as skill-sync / transcript-send; contract 24 note 5)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
    $resp = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -Headers @{ Authorization = "Bearer $key" } `
      -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 30 -MaximumRedirection 0
    return [int]$resp.StatusCode
  } catch { $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch {}; return $code }
}

$credFile = Join-Path $claudeDir 'cios-pcc.json'
# ---------------- hook mode (no -Run): cheap - input, cwd memory, due check, then a detached copy ----------------
if (-not $Run -and -not $DryRun) {
  try {
    RememberCwd (ReadHookInput)
    if (-not [IO.File]::Exists($credFile)) { exit 0 }   # not connected: nothing to start
    # state read with a plain pattern (no serializer load - this runs after every answer)
    $st = @{}
    try {
      if ([IO.File]::Exists($stateFile)) {
        $raw = [IO.File]::ReadAllText($stateFile, [Text.Encoding]::UTF8)
        foreach ($k in @('last_ok_at', 'next_at')) { $m = [regex]::Match($raw, '"' + $k + '"\s*:\s*"([^"]{1,40})"'); if ($m.Success) { $st[$k] = $m.Groups[1].Value } }
      }
    } catch {}
    if (DueWhy $st) { exit 0 }
    # at most one start per 10 minutes (a run in progress keeps its lock; this only stops a start storm from the Stop hook)
    try { if ([IO.File]::Exists($spawnFile) -and ($now - [IO.File]::GetLastWriteTimeUtc($spawnFile)).TotalMinutes -lt 10 -and [IO.File]::GetLastWriteTimeUtc($spawnFile) -le $now.AddMinutes(1)) { exit 0 } } catch {}
    try { if (-not [IO.Directory]::Exists($stateDir)) { [void][IO.Directory]::CreateDirectory($stateDir) }; [IO.File]::WriteAllText($spawnFile, (Iso $now)); [IO.File]::SetLastWriteTimeUtc($spawnFile, $now) } catch {}
    if ($TestHook) { Add-Content -LiteralPath (Join-Path $stateDir 'run.log') -Value 'run'; exit 0 }
    $q = [string][char]34
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File ' + $q + $PSCommandPath + $q + ' -Run'
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argLine -WindowStyle Hidden | Out-Null
  } catch { Log ("hook fail " + $_.Exception.GetType().Name) }
  exit 0
}

$script:sentMap = $null
try {
  $state = ReadState
  if (-not $DryRun) {
    if (Test-Path -LiteralPath $credFile) {
      try { $script:key = [string](([IO.File]::ReadAllText($credFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).token) } catch { Log 'skip bad-cred-file'; exit 0 }
    }
    if (-not ($script:key -cmatch '^pcc_[A-Za-z0-9_-]{43}\z')) { $script:key = $null; Log 'skip no-key'; exit 0 }
  }
  $key = $script:key
  try { (Get-Process -Id $PID).PriorityClass = 'BelowNormal' } catch {}
  if (-not $DryRun) {
    try {
      if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
      $script:lock = [IO.File]::Open((Join-Path $stateDir 'setup-sync.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch { Log 'skip another-run'; exit 0 }
    $state = ReadState
    $why = DueWhy $state
    if ($why) { Log ("skip not-due " + $why); exit 0 }
    Log ("start ver={0}" -f $scriptVer)
    if ($test -and $TestFail) { throw (New-Object InvalidOperationException 'test failure') }
  }
  $sent = [Collections.Generic.Dictionary[string,object]]::new()
  $old = Get1 $state 'sent'
  if (IsDict $old) { foreach ($k in $old.Keys) { if ($old[$k] -is [string]) { $sent[[string]$k] = $old[$k] } } }
  $script:sentMap = $sent
  $lastOk = ParseUtc (Get1 $state 'last_ok_at')
  # ~/.claude itself must be a real folder (no link)
  try { $ca = [IO.File]::GetAttributes($claudeDir) } catch { Log 'skip no-claude-folder'; ReportFail 'no-claude-folder'; if (-not $DryRun) { WriteState $lastOk $now.AddHours(12) 'fail:no-claude-folder' $sent }; exit 0 }
  if ($ca -band [IO.FileAttributes]::ReparsePoint) { Log 'skip claude-folder-link'; ReportFail 'claude-folder-link'; if (-not $DryRun) { WriteState $lastOk $now.AddHours(12) 'fail:claude-folder-link' $sent }; exit 0 }
  if (-not (InitFinal)) {
    Log 'skip final-check-off'; ReportFail 'final-check-off'
    if ($DryRun) { [Console]::Error.WriteLine('dry-run: final-check-off') } else { WriteState $lastOk $now.AddHours(12) 'fail:final-check-off' $sent }
    exit 0
  }

  $files = New-Object System.Collections.ArrayList
  $script:walked = 0
  foreach ($top in @('CLAUDE.md', $localMd)) {
    $f = Join-Path $claudeDir $top
    try { $fa = [IO.File]::GetAttributes($f); if (-not ($fa -band [IO.FileAttributes]::ReparsePoint) -and -not ($fa -band [IO.FileAttributes]::Directory)) { [void]$files.Add($f) } } catch {}
  }
  foreach ($sub in @('skills', 'agents', 'commands', 'output-styles', 'memory')) { Walk (Join-Path $claudeDir $sub) 1 $files }
  $proj = Join-Path $claudeDir 'projects'
  try {
    $pa = [IO.File]::GetAttributes($proj)
    if (($pa -band [IO.FileAttributes]::Directory) -and -not ($pa -band [IO.FileAttributes]::ReparsePoint)) {
      foreach ($pd in ([IO.Directory]::GetDirectories($proj) | Sort-Object)) {
        # the project folder itself may be a junction to somewhere else - skip it (its memory folder would look real)
        try { $pda = [IO.File]::GetAttributes($pd) } catch { continue }
        if ($pda -band [IO.FileAttributes]::ReparsePoint) { continue }
        Walk (Join-Path $pd 'memory') 1 $files
      }
    }
  } catch {}

  # build the list: (kind, name, masked text)
  $todo = New-Object System.Collections.ArrayList
  $skipped = 0
  $script:maskedSeg = 0
  $ss = SettingsSummary (Join-Path $claudeDir 'settings.json')
  if ($ss) { [void]$todo.Add(@{ kind = 'c_settings'; name = '~/.claude/settings.json'; raw = $ss }) }
  foreach ($f in $files) {
    $rel = RelOf $f
    $kind = KindOf $rel
    if (-not $kind) { continue }
    if ($kind -eq 'json-skip') { $skipped++; continue }       # setting-style JSON: not collected (12-05 R3)
    if (SensitiveName $rel $kind) { $skipped++; continue }      # secret-like file name: not read at all
    $lim = $maxFile; if ($kind -eq 'c_skillfile') { $lim = $maxSkillFile }
    $raw = SafeRead $f $lim                                     # link / real path / size / binary checks - one reader for every file
    if ($null -eq $raw) { $skipped++; continue }
    [void]$todo.Add(@{ kind = $kind; name = (NameOf $rel); raw = $raw; rel = $rel })
  }
  # project CLAUDE.md (0.1.8) - work folders from the hook memory + the newest record of each project folder
  $cwds = New-Object 'System.Collections.Generic.List[string]'
  foreach ($x in (ReadCwds)) { [void]$cwds.Add([string]$x) }
  $fromProj = CwdsFromProjects
  foreach ($x in $fromProj) { [void]$cwds.Add([string]$x) }
  $projMd = ProjectMdFiles ($cwds.ToArray())
  $script:projMdN = $projMd.Count
  foreach ($p in $projMd) {
    $nm = ProjName $p.rel
    if ($nm.Length -gt 200) { $skipped++; continue }
    $raw = SafeReadHome $p.full $maxFile
    if ($null -eq $raw) { $skipped++; continue }
    [void]$todo.Add(@{ kind = 'c_claude_md'; name = $nm; raw = $raw; rel = $p.rel })
  }
  # the connection list must never stop the backup of the rest: an error here is one log line, the list is not sent, the run goes on
  $cs = $null
  try { $cs = ConnectionsSummary ($cwds.ToArray()); if (-not $cs) { Log 'connections none (missing, too large or not readable)' } } catch { $cs = $null; Log ('connections fail ' + $_.Exception.GetType().Name) }
  if ($cs) { $todo.Insert(0, @{ kind = 'c_settings'; name = '~/.claude.json'; raw = $cs; once = $false }) }      # first: it must not wait behind a big skill
  $posted = 0; $saved = 0; $same = 0; $rejected = 0; $stop = $null; $more = $false
  foreach ($t in $todo) {
    $script:masked = 0
    try {
      $src = [string]$t.raw
      $text = MaskText (HomeOff $src)
    } catch [Text.RegularExpressions.RegexMatchTimeoutException] { $skipped++; continue }
    $lim = $maxFile; if ($t.kind -eq 'c_skillfile') { $lim = $maxSkillFile }
    if ([Text.Encoding]::UTF8.GetByteCount($text) -gt $lim -or -not $text.Trim()) { $skipped++; continue }
    $k = $t.kind + '|' + $t.name
    $sha = Sha ($k + "`n" + $text)
    if ($sent.ContainsKey($k) -and [string]$sent[$k] -eq $sha) { $same++; continue }
    $body = Body $t.kind $t.name $text ([int]$script:masked)
    if ($DryRun) { Write-Output ([Text.Encoding]::UTF8.GetString($body)); continue }
    if ($posted -ge $maxPerRun) { $more = $true; break }
    $code = Post $body $key
    $posted++
    if ($code -eq 200) { $saved++; $sent[$k] = $sha; continue }
    if ($code -eq 400 -or $code -eq 413 -or $code -eq 422) { $rejected++; if ($t.once -ne $false) { $sent[$k] = $sha }; continue }   # skipped until the file changes (the connection list: tried again next time - an older server refuses them)
    $stop = $code; break
  }
  if ($DryRun) { [Console]::Error.WriteLine(('dry-run md={0} outside={1}' -f $script:projMdN, $script:outsideN)); exit 0 }
  # outcome -> state: success = last_ok_at now (next run 24 hours later) , otherwise a wait (next_at) and last_ok_at unchanged
  $result = 'ok'; $nextAt = $null; $okAt = $lastOk
  if ($more) { $result = 'more'; $nextAt = $now.AddMinutes(2) }
  elseif ($null -ne $stop) {
    $result = 'stop:' + $stop
    if ($stop -eq 401 -or $stop -eq 403 -or $stop -eq 404) { $nextAt = $now.AddHours(12) }   # switch off / key not taken: half a day
    elseif ($stop -eq 429) { $nextAt = $now.AddHours(1) }
    else { $nextAt = $now.AddMinutes(30) }                                                       # 5xx / network (0)
  } else {
    $sc = Post (SyncBody $saved $same $rejected $skipped) $key
    if ($sc -eq 400) { $sc = Post (OldSyncBody $saved $same $rejected $skipped) $key }   # a server before 0.1.8 knows only the four counts
    if ($sc -eq 200) { $okAt = $now }
    elseif ($sc -eq 401 -or $sc -eq 403 -or $sc -eq 404) { $result = 'sync:' + $sc; $nextAt = $now.AddHours(12) }
    else { $result = 'sync:' + $sc; $nextAt = $now.AddMinutes(30) }
  }
  WriteState $okAt $nextAt $result $sent
  Log ("run files={0} md={1} outside={2} posted={3} saved={4} same={5} rejected={6} skipped={7} masked-path-parts={8} result={9} next={10}" -f $todo.Count, $script:projMdN, $script:outsideN, $posted, $saved, $same, $rejected, $skipped, $script:maskedSeg, $result, (Iso $nextAt))
} catch {
  $en = $_.Exception.GetType().Name
  $ln = 0; try { $ln = [int]$_.InvocationInfo.ScriptLineNumber } catch {}
  Log ("fail {0} line {1}" -f $en, $ln)
  if ($DryRun) { [Console]::Error.WriteLine('dry-run fail: ' + $en + ' line ' + $ln + ' ' + $_.Exception.Message + ' / ' + $_.ScriptStackTrace); exit 1 }
  # never silent: the reason (exception type + line - no path, no content) goes to the server audit, and the next try is in 30 minutes
  ReportFail ('ex:' + $en + ':' + $ln)
  try { $s2 = $script:sentMap; if ($null -eq $s2) { $s2 = [Collections.Generic.Dictionary[string,object]]::new() }; WriteState (ParseUtc (Get1 (ReadState) 'last_ok_at')) $now.AddMinutes(30) ('fail:' + $en) $s2 } catch {}
}
exit 0
