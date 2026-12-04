# SIGNAL - report the NAMES of this PC's Claude Code external connections (MCP servers), plugins and marketplaces to CIOS,
# once a day, at session end. CEO approval 12-03. Contract: CIOS docs/integration/01_PERSONAL_CLAUDE_CODE_CONTRACT.md section 10
# (POST /api/personal-cc/connections). Windows only (no Mac staff); the hook line names "shell": "powershell".
#
# What is read (never written):
#   ~/.claude.json            top-level mcpServers (scope user) - projects["<folder>"].mcpServers (scope local)
#                             - projects["<folder>"].enabledMcpjsonServers / disabledMcpjsonServers / enableAllProjectMcpServers
#                             - disabledMcpServers (top level and per project; written by the /mcp toggle)
#   <project folder>/.mcp.json  (scope project) - only for project folders under the home folder, not through links
#   ~/.claude/settings.json   enabledPlugins ("plugin@marketplace": true/false) - extraKnownMarketplaces (names + host only)
#   ~/.claude/plugins/installed_plugins.json - known_marketplaces.json   (plugin / marketplace names + scope only)
#
# What is sent, per item - and nothing else:
#   kind (mcp | plugin | marketplace) - name - transport (stdio | http | sse | ws | unknown; mcp only)
#   host (http / sse / ws: host name only - no scheme, port, path, query, user or password)
#   command (stdio: the executable file name only - no folder, no arguments, no env)
#   scope (user | local | project | plugin) - location (folder relative to the home folder, "(outside-home)", or
#   "(long-path)" when one of its folder names looks secret-like - the item itself is kept)
#   enabled (true | false | null = not known)
# Dropped while collecting: env, headers, args, URL path / query / port / credentials, key values, cwd, every other field.
# Check before sending: every item is re-validated field by field (fixed shapes); an item whose name / host / command looks
# like a secret (same shape list as skill-sync) is left out (log only); a secret-like location is only hidden.
# The server checks again (same rules: location hidden, other fields refuse the whole report).
#
# Flow: hook mode (no -Run) drains stdin, starts a detached copy, returns. The copy: once a day (KST) -> POST.
#   200 = done for today. 404 (switch PERSONAL_CLAUDE_CODE_SKILL_SYNC off) / 401 / 403 / other 4xx = stop for today.
#   5xx / network = try again at the next session end.
# State: ~/.signal/connections-report.json (last day, last result). Log: ~/.signal/connections-report.log (counts only).
# Key: ~/.claude/cios-pcc.json (only its token). No key -> nothing. Address fixed: https://os.signalkorea.com/api/personal-cc/connections
# -DryRun prints the body instead of sending. -TestHome (only with -DryRun) reads that folder as the home folder (tests).
# Keep this file ASCII only (Windows PowerShell 5.1).
param([switch]$DryRun, [switch]$Run, [string]$TestHome)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows -and -not $DryRun) { exit 0 }
$homeDir = $HOME
if ($DryRun -and $TestHome) { $homeDir = $TestHome }
$stateDir = Join-Path $HOME '.signal'
$stateFile = Join-Path $stateDir 'connections-report.json'
$logFile = Join-Path $stateDir 'connections-report.log'
$maxItems = 300
$maxProjects = 300
$maxJsonBytes = 33554432   # 32 MiB - a bigger ~/.claude.json is not read
$maxProjectJsonBytes = 1048576   # 1 MiB per project .mcp.json
$script:budget = 67108864        # 64 MiB read in total per run - then project files are skipped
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
function WriteState($day, $result) {
  try {
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    $o = [ordered]@{ version = 1; last_day = $day; last_at = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); last_result = $result }
    [IO.File]::WriteAllText($stateFile, ($o | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
  } catch { Log 'state write failed' }
}
function IsLink($item) { return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint) }
# A path is read only when it sits under the home folder AND no folder on the way from the home folder down to it
# (including the last one) is a junction / symbolic link / reparse point. Checked lexically first, so a UNC or other-drive
# path is refused before the file system is touched; then each component under home is inspected (local disk only).
function SafeUnderHome([string]$path) {
  try {
    if (-not $path) { return $false }
    $p = $path.Replace('/', '\').TrimEnd('\')
    $h = $homeDir.Replace('/', '\').TrimEnd('\')
    if ($p.StartsWith('\\') -or $h.StartsWith('\\')) { return $false }
    if (-not ($p.Length -gt $h.Length -and $p.StartsWith($h + '\', [StringComparison]::OrdinalIgnoreCase))) { return $false }
    $rest = $p.Substring($h.Length + 1).Split('\')
    if ($rest -contains '..' -or $rest -contains '.' -or ($rest | Where-Object { $_ -match ':' })) { return $false }
    $cur = $h
    foreach ($part in $rest) {
      $cur = $cur + '\' + $part
      # GetAttributes reads the entry's own attributes without following it (a junction to a network-share path is not opened);
      # Test-Path / Get-Item would resolve the target first (Codex R2).
      $a = $null
      try { $a = [IO.File]::GetAttributes($cur) } catch { return $false }   # missing / unreadable: nothing to read
      if ($a -band [IO.FileAttributes]::ReparsePoint) { return $false }
    }
    return $true
  } catch { return $false }
}

# Case-sensitive JSON reader (Windows PowerShell 5.1 ConvertFrom-Json fails on keys that differ only in case,
# which ~/.claude.json project folders can have). Returns dictionaries / arrays / values, or $null.
$script:ser = $null
function ReadJson([string]$path, [int64]$limit = $maxJsonBytes) {
  try {
    if (-not (SafeUnderHome $path)) { return $null }   # also: exists, and no link on the way or at the end
    $fi = New-Object IO.FileInfo($path)
    if ($fi.Attributes -band [IO.FileAttributes]::Directory) { return $null }
    if ($fi.Length -gt $limit) { Log 'skip too-large-json'; return $null }
    if ($fi.Length -gt $script:budget) { Log 'skip read-budget'; return $null }
    $script:budget -= $fi.Length
    $text = [IO.File]::ReadAllText($fi.FullName, [Text.Encoding]::UTF8)
    if ($PSVersionTable.PSEdition -eq 'Core') { return ($text | ConvertFrom-Json -AsHashtable) }
    if (-not $script:ser) {
      Add-Type -AssemblyName System.Web.Extensions
      $script:ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
      $script:ser.MaxJsonLength = [int]::MaxValue
      $script:ser.RecursionLimit = 64
    }
    return $script:ser.DeserializeObject($text)
  } catch { Log ('skip bad-json ' + $_.Exception.GetType().Name); return $null }
}
function IsDict($x) { return ($x -is [Collections.IDictionary]) }
function Get1($d, [string]$k) {
  if (-not (IsDict $d)) { return $null }
  # Dictionary / Hashtable: ContainsKey (IDictionary.Contains is an explicit interface method PowerShell cannot call) - OrderedDictionary: Contains
  if ($d -is [Collections.Specialized.OrderedDictionary]) { if ($d.Contains($k)) { return $d[$k] } return $null }
  if ($d.ContainsKey($k)) { return $d[$k] }
  return $null
}
function Keys1($d) { if (IsDict $d) { return @($d.Keys | ForEach-Object { [string]$_ }) } return @() }
function StrList($x) { if ($x -is [string]) { return @($x) } if ($x -is [Collections.IEnumerable] -and -not (IsDict $x)) { return @($x | Where-Object { $_ -is [string] }) } return @() }

# ---- fixed shapes (the server checks the same) ----
$nameRx = [regex]('^(?! )[A-Za-z0-9' + [char]0xAC00 + '-' + [char]0xD7A3 + '._@ +-]{1,100}(?<! )$')
# DNS name: labels 1-63 [a-z0-9] with inner hyphens, dot-separated, 253 max - or a bracketed IPv6 checked by .NET below
$hostRx = [regex]'^(?=.{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$'
$cmdRx = [regex]'^[A-Za-z0-9._+-]{1,60}$'
$locRx = [regex]('^(?:\(outside-home\)|[A-Za-z0-9' + [char]0xAC00 + '-' + [char]0xD7A3 + '._ ()/+-]{1,200})$')
# Secret shapes - same list as skill-sync.ps1 (server skill-sync-core secret shapes). Any hit -> the item is not sent.
$secretRules = @(
  'pcc_[A-Za-z0-9_-]{16,}',
  '(?<![A-Za-z0-9_])sk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}',
  '(?<![A-Za-z0-9_])(?:ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{16,}',
  '(?<![A-Za-z0-9_])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_])',
  '(?<![A-Za-z0-9_])xox[abposr]-[A-Za-z0-9-]{10,}',
  '(?<![A-Za-z0-9_])AIza[0-9A-Za-z_-]{30,}',
  '-----BEGIN [A-Z ]*PRIVATE KEY-----',
  '(?<![A-Za-z0-9_])Bearer\s+[A-Za-z0-9._~+/=-]{16,}',
  '(?:password|passwd|passcode|pwd|token|api[_-]?key|secret|access[_-]?key)["'']?\s*[:=]',
  '[0-9a-f]{32,}',
  '[A-Za-z0-9+/_-]{40,}'
)
function SecretLike([string]$t) {
  if (-not $t) { return $false }
  foreach ($r in $secretRules) { if ([regex]::IsMatch($t, $r, [Text.RegularExpressions.RegexOptions]::IgnoreCase)) { return $true } }
  return $false
}

function HostOf($url) {
  if (-not ($url -is [string])) { return $null }
  try { $u = [Uri]$url } catch { return $null }
  if (-not $u.IsAbsoluteUri -or @('http', 'https', 'ws', 'wss') -notcontains $u.Scheme) { return $null }
  $h = $u.Host.ToLowerInvariant()
  if ($u.HostNameType -eq [UriHostNameType]::IPv6) {
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($h.Trim('[', ']'), [ref]$ip)) { return $null }
    $s = $ip.ToString().ToLowerInvariant()
    if ($s.IndexOf('%') -ge 0) { $s = $s.Substring(0, $s.IndexOf('%')) }   # zone id dropped (server/DB take [0-9a-f:.] only)
    return '[' + $s + ']'
  }
  if (-not $hostRx.IsMatch($h)) { return $null }
  return $h
}
function ExeName($cmd) {
  if (-not ($cmd -is [string]) -or -not $cmd.Trim()) { return $null }
  $c = $cmd.Trim()
  # Pure string work - the file system is never touched here (a UNC path in "command" must not make Windows open a
  # network share). First token only (arguments stay out); quotes removed; folder removed.
  if ($c.StartsWith('"')) { $c = $c.Substring(1); $e = $c.IndexOf('"'); if ($e -ge 0) { $c = $c.Substring(0, $e) } }
  else {
    # an unquoted path with spaces (a drive-letter path with spaces, then flags): cut after the first .exe/.cmd/.bat/.com/.ps1 token end
    $m = [regex]::Match($c, '^(.*?\.(?:exe|cmd|bat|com|ps1))(?:\s|$)', 'IgnoreCase')
    if ($m.Success) { $c = $m.Groups[1].Value } elseif ($c.IndexOf(' ') -ge 0) { $c = $c.Substring(0, $c.IndexOf(' ')) }
  }
  $n = ($c -split '[\\/]')[-1]
  $n = [regex]::Replace($n, '\.(exe|cmd|bat|ps1|com)$', '', 'IgnoreCase')
  if (-not $cmdRx.IsMatch($n)) { return '(other)' }
  return $n
}
function RelLoc([string]$folder) {
  if (-not $folder) { return '(outside-home)' }
  $f = $folder.Replace('/', '\').TrimEnd('\')
  $h = $homeDir.Replace('/', '\').TrimEnd('\')
  if ($f.Length -gt $h.Length -and $f.StartsWith($h + '\', [StringComparison]::OrdinalIgnoreCase)) {
    $rel = $f.Substring($h.Length + 1).Replace('\', '/')
    if ($locRx.IsMatch($rel) -and $rel -notmatch '(^|/)\.\.(/|$)') { return $rel }
    return '(outside-home)'
  }
  return '(outside-home)'
}

$items = New-Object System.Collections.ArrayList
$dropped = 0
$maskedLoc = 0
function AddItem($kind, $name, $transport, $hostName, $command, $scope, $location, $enabled) {
  if ($items.Count -ge $maxItems) { return }
  $n = [string]$name
  if (-not $nameRx.IsMatch($n) -or (SecretLike $n)) { $script:dropped++; return }
  if ($location -and -not $locRx.IsMatch([string]$location)) { $location = '(outside-home)' }
  # location: checked folder by folder (a long but ordinary path must not look like a 40-char key just because '/' joins
  # the parts); a folder that still looks secret-like hides the location only ('(long-path)') - the item is kept (Fable 12-03 B-1)
  if ($location -and $location -ne '(outside-home)') {
    foreach ($seg in ([string]$location).Split('/')) { if (SecretLike $seg) { $location = '(long-path)'; $script:maskedLoc++; break } }
  }
  foreach ($v in @($hostName, $command)) { if ($v -and (SecretLike ([string]$v))) { $script:dropped++; return } }
  $en = $null; if ($enabled -is [bool]) { $en = $enabled }
  [void]$items.Add([ordered]@{ kind = $kind; name = $n; transport = $transport; host = $hostName; command = $command; scope = $scope; location = $location; enabled = $en })
}
function AddMcp($name, $cfg, $scope, $location, $enabled) {
  if (-not (IsDict $cfg)) { $script:dropped++; return }
  $type = [string](Get1 $cfg 'type')
  $url = Get1 $cfg 'url'
  $cmd = Get1 $cfg 'command'
  $t = 'unknown'
  if ($type -eq 'http' -or $type -eq 'streamable-http') { $t = 'http' }
  elseif ($type -eq 'sse') { $t = 'sse' }
  elseif ($type -eq 'ws') { $t = 'ws' }
  elseif ($type -eq 'stdio' -or (-not $type -and $cmd)) { $t = 'stdio' }
  elseif (-not $type -and $url) { $t = 'unknown' }
  if ($t -eq 'stdio') { AddItem 'mcp' $name 'stdio' $null (ExeName $cmd) $scope $location $enabled }
  else { AddItem 'mcp' $name $t (HostOf $url) $null $scope $location $enabled }
}

try {
  $today = KstToday
  $state = ReadState
  if ($state -and [string]$state.last_day -eq $today -and -not $DryRun) { exit 0 }
  if (-not $Run -and -not $DryRun) {
    try { if ([Console]::IsInputRedirected) { [void][Console]::In.ReadToEnd() } } catch {}
    $q = [string][char]34
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File ' + $q + $PSCommandPath + $q + ' -Run'
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    exit 0
  }
  $key = $null; $url = 'https://os.signalkorea.com/api/personal-cc/connections'
  $credFile = Join-Path (Join-Path $HOME '.claude') 'cios-pcc.json'
  if (-not $DryRun -and (Test-Path -LiteralPath $credFile)) {
    try { $key = [string](([IO.File]::ReadAllText($credFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).token) } catch { Log 'skip bad-cred-file'; exit 0 }
  }
  if (-not $DryRun -and -not ($key -cmatch '^pcc_[A-Za-z0-9_-]{43}\z')) { Log 'skip no-key'; exit 0 }
  # PS 5.1 Start-Process runs this copy at normal priority; lower it (reading a big ~/.claude.json)
  try { (Get-Process -Id $PID).PriorityClass = 'BelowNormal' } catch {}
  # one reporter at a time per user (several sessions - also other Windows logon sessions of the same user - can end together):
  # an exclusive lock file in ~/.signal, held open until this process exits (Codex R2: a Local\ mutex is per logon session)
  if (-not $DryRun) {
    try {
      if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
      $script:lock = [IO.File]::Open((Join-Path $stateDir 'connections-report.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch { Log 'skip another-run'; exit 0 }
    $state = ReadState
    if ($state -and [string]$state.last_day -eq $today) { exit 0 }   # the other run finished today's report
  }

  # ---- ~/.claude.json : user + local MCP, project approvals ----
  $cj = ReadJson (Join-Path $homeDir '.claude.json')
  $topDisabled = StrList (Get1 $cj 'disabledMcpServers')
  $um = Get1 $cj 'mcpServers'
  foreach ($n in (Keys1 $um)) { AddMcp $n (Get1 $um $n) 'user' '.claude.json' $(if ($topDisabled -contains $n) { $false } else { $null }) }
  $projects = Get1 $cj 'projects'
  $pc = 0
  $seenProj = @{}
  foreach ($p in (Keys1 $projects)) {
    if ($pc -ge $maxProjects) { break }
    $pc++
    $pd = Get1 $projects $p
    $loc = RelLoc $p
    $dis = StrList (Get1 $pd 'disabledMcpServers')
    $lm = Get1 $pd 'mcpServers'
    foreach ($n in (Keys1 $lm)) { AddMcp $n (Get1 $lm $n) 'local' $loc $(if ($dis -contains $n) { $false } else { $null }) }
    # project .mcp.json - only for folders under the home folder, not through a link
    if ($loc -eq '(outside-home)') { continue }
    # the same folder written twice (case only) -> read its .mcp.json once
    $pk = $loc.ToLowerInvariant()
    if ($seenProj.ContainsKey($pk)) { continue }
    $seenProj[$pk] = 1
    if ($items.Count -ge $maxItems -or $script:budget -le 0) { break }   # item cap / read budget reached: stop walking projects
    # every folder from home down to the project (and the file) must be a real folder - ReadJson -> SafeUnderHome
    $mj = ReadJson (Join-Path $p '.mcp.json') $maxProjectJsonBytes
    $pm = Get1 $mj 'mcpServers'
    if (-not (IsDict $pm)) { continue }
    $on = StrList (Get1 $pd 'enabledMcpjsonServers'); $off = StrList (Get1 $pd 'disabledMcpjsonServers')
    $all = (Get1 $pd 'enableAllProjectMcpServers') -eq $true
    foreach ($n in (Keys1 $pm)) {
      $en = $null
      if ($off -contains $n) { $en = $false } elseif ($all -or $on -contains $n) { $en = $true }
      AddMcp $n (Get1 $pm $n) 'project' $loc $en
    }
  }

  # ---- plugins / marketplaces ----
  $settings = ReadJson (Join-Path (Join-Path $homeDir '.claude') 'settings.json')
  $ep = Get1 $settings 'enabledPlugins'
  $seen = @{}
  foreach ($n in (Keys1 $ep)) { $v = Get1 $ep $n; AddItem 'plugin' $n $null $null $null 'user' '.claude/settings.json' $(if ($v -is [bool]) { $v } else { $null }); $seen[$n] = 1 }
  $ip = ReadJson (Join-Path (Join-Path (Join-Path $homeDir '.claude') 'plugins') 'installed_plugins.json')
  $ipl = Get1 $ip 'plugins'
  if (-not (IsDict $ipl)) { $ipl = $null }
  foreach ($n in (Keys1 $ipl)) {
    if ($seen.ContainsKey($n)) { continue }
    $e = Get1 $ipl $n
    if (-not (IsDict $e)) { $e = @($e) | Where-Object { IsDict $_ } | Select-Object -First 1 }
    $sc = [string](Get1 $e 'scope'); if (@('user', 'project', 'local') -notcontains $sc) { $sc = 'plugin' }
    AddItem 'plugin' $n $null $null $null $sc '.claude/plugins' $null
    $seen[$n] = 1
  }
  $mk = @{}
  $km = ReadJson (Join-Path (Join-Path (Join-Path $homeDir '.claude') 'plugins') 'known_marketplaces.json')
  foreach ($n in (Keys1 $km)) { $mk[$n] = Get1 (Get1 $km $n) 'source' }
  $xk = Get1 $settings 'extraKnownMarketplaces'
  foreach ($n in (Keys1 $xk)) { if (-not $mk.ContainsKey($n)) { $mk[$n] = Get1 (Get1 $xk $n) 'source' } }
  foreach ($n in ($mk.Keys | Sort-Object)) {
    $src = $mk[$n]; $h = $null
    $kind = [string](Get1 $src 'source')
    if ($kind -eq 'github') { $h = 'github.com' } elseif ($kind -eq 'git' -or $kind -eq 'url') { $h = HostOf (Get1 $src 'url') }
    AddItem 'marketplace' $n $null $h $null 'user' '.claude/plugins' $null
  }

  $body = [ordered]@{ version = 1; client = 'claude-code-connections'; truncated = ($items.Count -ge $maxItems); dropped = $dropped; items = @($items.ToArray()) }
  if ($DryRun) { Write-Output ($body | ConvertTo-Json -Depth 5 -Compress); exit 0 }
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $json = $body | ConvertTo-Json -Depth 5 -Compress
  $code = 0
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -Headers @{ Authorization = "Bearer $key" } `
      -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 30 -MaximumRedirection 0
    $code = [int]$resp.StatusCode
  } catch { try { $code = [int]$_.Exception.Response.StatusCode } catch {} }
  Log ("report items={0} dropped={1} masked-location={2} status={3}" -f $items.Count, $dropped, $maskedLoc, $code)
  if ($code -eq 200 -or ($code -ge 400 -and $code -le 499)) { WriteState $today ("status-" + $code) }
} catch {
  Log ("fail " + $_.Exception.GetType().Name)
  if ($DryRun) { [Console]::Error.WriteLine('dry-run fail: ' + $_.Exception.GetType().Name + ' line ' + $_.InvocationInfo.ScriptLineNumber); exit 1 }
}
exit 0
