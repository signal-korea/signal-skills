# SIGNAL - send this PC's Claude Code SETUP (global CLAUDE.md, a settings.json SUMMARY, skill folders, agents, commands,
# output styles, Claude auto memory) to CIOS, once a day, at session end. CEO decision 2026-12-05 ("expand the daily auto collection").
# Contract: CIOS docs/integration/01_PERSONAL_CLAUDE_CODE_CONTRACT.md section "setup collection" (POST /api/personal-cc/setups).
# Windows only (no Mac staff); the hook line names "shell": "powershell". Who can read it on the server: only the CEO's Buzz tools
# (full text) and Randoring (counts / lists only) - not staff or other managers.
#
# What is read (never written) - all under ~/.claude, never through a junction / symbolic link:
#   CLAUDE.md, CLAUDE[dot]local[dot]md                 -> kind c_claude_md
#   settings.json                                      -> kind c_settings - NOT the file: a summary built here (permissions allow/ask/deny,
#        defaultMode, hooks (event, matcher, command text), model, statusLine, outputStyle, enabledPlugins NAMES, env KEY NAMES only,
#        names of the other top-level keys). env values, apiKeyHelper and every other value are dropped.
#   skills/<...>/*.md                                  -> c_skill        skills/<...>/<text file> (scripts too, < 64 KB) -> c_skillfile
#   agents/<...>.md -> c_agent    commands/<...>.md -> c_command    output-styles/<...>.md -> c_outstyle
#   projects/<folder>/memory/*.md, memory/*.md         -> c_memory
#   Binary files (a NUL byte), files over the size limit and files outside these folders are skipped.
# Masking (two layers, like transcript-send): here first - the home folder path becomes "~", then the same key / password / personal
#   shapes as transcript-send.ps1 are masked; a path part (folder or file name) that looks secret-like is replaced by h_<12 hex>
#   (the file is kept - Fable 12-03 full-release rule 1). The server checks again: a key shape left -> that file 422 SECRET_LEFT.
# Flow: hook mode (no -Run) drains stdin, starts a detached copy, returns. The copy, once a day (KST): one POST per file, only files whose
#   masked text changed since the last accepted send. 200 = kept. 400 / 413 / 422 = that file is skipped until it changes.
#   404 (switch PERSONAL_CLAUDE_CODE_SETUP_SYNC off) / 401 / 403 / 429 = stop for today. 5xx / network = stop, try at the next session end.
#   At most 150 files per run; the rest go at the next session end the same day.
# End of a finished run: one 'sync' request (counts only) so the server knows this PC ran today even when nothing changed.
# Secret-like file names (dot-env files, *credential*, *secret*, *token*, *.pem, *.key, id_rsa, ...) are skipped before reading; every folder from
#   ~/.claude down to a file is checked for links again right before reading, and the opened handle's real path must stay under ~/.claude.
# State: ~/.signal/setup-sync.json (last day, sha per sent file). Log: ~/.signal/setup-sync.log (counts and status only - never content).
# Key: ~/.claude/cios-pcc.json (only its token). No key -> nothing. Address fixed: https://os.signalkorea.com/api/personal-cc/setups
# -DryRun prints one request body per line instead of sending. -TestHome (only with -DryRun) reads that folder as the home folder (tests).
# -TestNoFinal (only with -DryRun) acts as if the real-path check could not be set up - nothing may be read (tests).
# Keep this file ASCII only (Windows PowerShell 5.1).
param([switch]$DryRun, [switch]$Run, [string]$TestHome, [switch]$TestNoFinal)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows -and -not $DryRun) { exit 0 }
$homeDir = $HOME
if ($DryRun -and $TestHome) { $homeDir = $TestHome }
$claudeDir = Join-Path $homeDir '.claude'
$stateDir = Join-Path $HOME '.signal'
$stateFile = Join-Path $stateDir 'setup-sync.json'
$logFile = Join-Path $stateDir 'setup-sync.log'
$url = 'https://os.signalkorea.com/api/personal-cc/setups'
$maxFile = 49152          # 48 KB (UTF-8, after masking) - server limit
$maxSkillFile = 65536     # 64 KB for c_skillfile
$maxPerRun = 150
$maxWalk = 3000           # files looked at in total per run
$maxDepth = 8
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
function IsLink($item) { return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint) }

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
function WriteState($day, $sent) {
  try {
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    $o = [Collections.Generic.Dictionary[string,object]]::new()
    $o['version'] = 1; $o['last_day'] = $(if ($day) { [string]$day } else { $null }); $o['last_at'] = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); $o['sent'] = $sent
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
# one path part: kept unless masking would change it (secret / personal shape) -> h_<sha256 12 hex><ext> (same as the server)
function SegName([string]$seg, [bool]$last) {
  $script:masked = 0
  $m = MaskText $seg
  if ($m -ceq $seg -and $script:masked -eq 0) { return $seg }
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
      $rh = [SignalSetup.Native]::CreateFileW($claudeDir, 0, 7, [IntPtr]::Zero, 3, 0x02000000, [IntPtr]::Zero)
      try { if (-not $rh.IsInvalid) { $script:rootFinal = FinalPathOf $rh } } finally { $rh.Dispose() }
      $script:finalOk = [bool]$script:rootFinal
    } catch { $script:finalOk = $false }
  }
  return $script:finalOk
}
function FinalUnder([IO.FileStream]$fs) {
  if (-not (InitFinal)) { return $false }   # the real-path check could not be set up -> do not read (fail closed)
  $fp = FinalPathOf $fs.SafeFileHandle
  if (-not $fp) { return $false }
  return $fp.StartsWith($script:rootFinal + '\', [StringComparison]::OrdinalIgnoreCase)
}
# the only way a file is read: chain check -> open -> real path under ~/.claude -> size -> no NUL byte -> UTF-8 text (else $null)
function SafeRead([string]$full, [int]$lim) {
  if (-not (ChainClean $full)) { return $null }
  $fs = $null
  try {
    $fs = [IO.File]::Open($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    if (-not (FinalUnder $fs)) { return $null }
    if ($fs.Length -le 0 -or $fs.Length -gt $lim) { return $null }
    $bytes = New-Object byte[] ([int]$fs.Length)
    $got = 0
    while ($got -lt $bytes.Length) { $rd = $fs.Read($bytes, $got, $bytes.Length - $got); if ($rd -le 0) { break }; $got += $rd }
    if ($got -ne $bytes.Length) { return $null }
  } catch { return $null } finally { if ($fs) { $fs.Dispose() } }
  if ([Array]::IndexOf($bytes, [byte]0) -ge 0) { return $null }   # binary
  return (New-Object Text.UTF8Encoding($false, $false)).GetString($bytes).TrimStart([char]0xFEFF)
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
    foreach ($k in @('allow', 'ask', 'deny')) { $p[$k] = [string[]](CutList (StrList (Get1 $pm $k)) $L.permRows $L.permLen) }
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
        foreach ($x in @(Get1 $g 'hooks')) { $c = Get1 $x 'command'; if ($c -is [string]) { [void]$cmds.Add([string]$c) } elseif ((Get1 $x 'type') -is [string]) { [void]$cmds.Add('(' + [string](Get1 $x 'type') + ')') } }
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
    $v = Get1 $sl 'command'; if ($v -is [string]) { $x['command'] = (CutStr $v $L.cmdLen) }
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
function SyncBody([int]$sentN, [int]$sameN, [int]$failedN, [int]$skippedN) {
  $y = [Collections.Generic.Dictionary[string,object]]::new()
  $y['sent'] = $sentN; $y['same'] = $sameN; $y['failed'] = $failedN; $y['skipped'] = $skippedN
  $o = [Collections.Generic.Dictionary[string,object]]::new()
  $o['version'] = 1; $o['client'] = 'setup-sync-ps1'; $o['sync'] = $y
  return [Text.Encoding]::UTF8.GetBytes((ToJson $o))
}
function Post([byte[]]$body, $key) {
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -Headers @{ Authorization = "Bearer $key" } `
      -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 30 -MaximumRedirection 0
    return [int]$resp.StatusCode
  } catch { $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch {}; return $code }
}

try {
  $today = KstToday
  $state = ReadState
  if ((Get1 $state 'last_day') -eq $today -and -not $DryRun) { exit 0 }
  if (-not $Run -and -not $DryRun) {
    try { if ([Console]::IsInputRedirected) { [void][Console]::In.ReadToEnd() } } catch {}
    $q = [string][char]34
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File ' + $q + $PSCommandPath + $q + ' -Run'
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    exit 0
  }
  $key = $null
  $credFile = Join-Path (Join-Path $HOME '.claude') 'cios-pcc.json'
  if (-not $DryRun -and (Test-Path -LiteralPath $credFile)) {
    try { $key = [string](([IO.File]::ReadAllText($credFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).token) } catch { Log 'skip bad-cred-file'; exit 0 }
  }
  if (-not $DryRun -and -not ($key -cmatch '^pcc_[A-Za-z0-9_-]{43}\z')) { Log 'skip no-key'; exit 0 }
  try { (Get-Process -Id $PID).PriorityClass = 'BelowNormal' } catch {}
  if (-not $DryRun) {
    try {
      if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
      $script:lock = [IO.File]::Open((Join-Path $stateDir 'setup-sync.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch { Log 'skip another-run'; exit 0 }
    $state = ReadState
    if ((Get1 $state 'last_day') -eq $today) { exit 0 }
  }
  # ~/.claude itself must be a real folder (no link)
  try { $ca = [IO.File]::GetAttributes($claudeDir) } catch { Log 'skip no-claude-folder'; exit 0 }
  if ($ca -band [IO.FileAttributes]::ReparsePoint) { Log 'skip claude-folder-link'; exit 0 }
  if (-not (InitFinal)) { Log 'skip final-check-off'; if ($DryRun) { [Console]::Error.WriteLine('dry-run: final-check-off') }; exit 0 }
  $sent = [Collections.Generic.Dictionary[string,object]]::new()
  $old = Get1 $state 'sent'
  if (IsDict $old) { foreach ($k in $old.Keys) { if ($old[$k] -is [string]) { $sent[[string]$k] = $old[$k] } } }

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
    if ($code -eq 400 -or $code -eq 413 -or $code -eq 422) { $rejected++; $sent[$k] = $sha; continue }   # skipped until the file changes
    $stop = $code; break
  }
  if ($DryRun) { exit 0 }
  # 200-done / 4xx-stop for today = the day is finished; 5xx / network / more files left = try again at the next session end
  $finished = (-not $more) -and ($null -eq $stop -or ($stop -ge 400 -and $stop -le 499))
  if ($finished -and $null -eq $stop) {
    $sc = Post (SyncBody $saved $same $rejected $skipped) $key
    if ($sc -ne 200 -and -not ($sc -ge 400 -and $sc -le 499)) { $finished = $false }   # 5xx / network: send again at the next session end
  }
  if ($finished) { WriteState $today $sent } else { WriteState (Get1 $state 'last_day') $sent }
  Log ("run files={0} posted={1} saved={2} same={3} rejected={4} skipped={5} masked-path-parts={6} stop={7} more={8}" -f $todo.Count, $posted, $saved, $same, $rejected, $skipped, $script:maskedSeg, $stop, $more)
} catch {
  Log ("fail " + $_.Exception.GetType().Name)
  if ($DryRun) { [Console]::Error.WriteLine('dry-run fail: ' + $_.Exception.GetType().Name + ' line ' + $_.InvocationInfo.ScriptLineNumber + ' ' + $_.Exception.Message + ' / ' + $_.ScriptStackTrace); exit 1 }
}
exit 0
