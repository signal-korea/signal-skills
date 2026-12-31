#!/bin/sh
# SIGNAL - send this Mac's Claude Code conversation record (transcript) to CIOS when a session ends.
# ** TEST ONLY for now (Fable 12-01 #4): every mode except --dry-run exits at once and sends nothing - on macOS, Linux, WSL and
#    Git Bash alike. Mac / Linux are opened only after a real measurement on that system (then this guard is lifted for it only).
# Same rules as transcript-send.ps1 (Windows). Contract: CIOS docs/integration/01_PERSONAL_CLAUDE_CODE_CONTRACT.md section 9.
# macOS is NOT supported yet: this copy was only run in Git Bash on Windows (--dry-run tests), never on a Mac. Do not deploy it to Macs.
# Codex: NOT sent yet (--source codex exits at once) - its record folder is not measured on a staff PC (review 12-01 B1).
# Reads only the file named by the hook input (transcript_path), and only when its real path (symbolic links resolved) is a .jsonl
#   file under the real path of ~/.claude/projects/. Masks key / password / personal shapes here (JSON-safe, with a time limit -
#   out of time -> that part is not sent); the server checks again (a key shape left -> 422 refused).
# Size: a long session is sent whole in parts (1/n .. n/n, cut on line ends - CEO 12-01). Plan first (offsets only, one range in memory
#   at a time): ranges of about 4 MiB that fit 7 MiB of text and an 8 MiB body before masking (server: 8 MiB text / 9 MiB body - the
#   CIOS web cuts at 10 MB). At most 50 parts and 100 MiB of the file (longer -> first whole lines, truncated). The plan is kept in the
#   pointer with the file length + time; the next run resumes without re-planning. A run sends at most 60 parts.
# Hook mode (no --run / --dry-run): read the hook JSON from stdin, queue a pointer in ~/.signal/transcript-queue/, start a detached
#   copy with --run (nice 10), return at once. Run mode: one run at a time (mkdir lock). An empty request {} goes first:
#   404 with X-Transcript-Off: 1 -> all pointers removed, acceptance mark cleared, stop for today; 401/403 -> stop for today;
#   other 404 / 429 / 5xx / network -> stop this run only (queue kept); 400 -> go on. The first acceptance time (now - 5 min) is kept;
#   pointers made before it are dropped (no back-filling). Per part: 200 -> next part; 400/409/413/422 -> that part skipped;
#   404 + X-Transcript-Off -> as above; 401/403 -> stop for today; other -> stop this run. Pointers older than 7 days are dropped.
#   One pointer that fails with an error does not block the queue: counted in the pointer (tries) and dropped after 3 tries.
# Key: ~/.claude/cios-pcc.json (only its token). Address fixed: https://os.signalkorea.com/api/personal-cc/transcripts
# State ~/.signal/transcript-send.json - log ~/.signal/transcript-send.log (sizes and status only).
# Needs POSIX sh, perl (core modules JSON::PP, Encode, Unicode::Normalize, Cwd - shipped with macOS [assumption: still shipped]) and curl.
#   No perl -> nothing is sent (log only): masking cannot be done without it.
# One script per OS: on Windows (Git Bash / MSYS / Cygwin) this file does nothing - transcript-send.ps1 does the work there.
# Usage: transcript-send.sh [--source claude] [--run] [--dry-run --transcript FILE --session ID --cwd DIR --test-root DIR]
#   --test-root (only with --dry-run) replaces the allowed root ~/.claude/projects.
# --dry-run --test-queue DIR --test-post FILE [--test-root DIR] runs the RUN MODE on a test queue (DIR/queue, state + log in DIR) with a fake
#   POST: each line of FILE is the next answer ('400', '200', '404 off', '404', '409', '429', 'throw'); every POST goes to DIR/posted.log.
#   The address stays fixed - nothing is sent (Fable 12-01 #1). On macOS (uname Darwin) this script exits at once - not supported yet.
# Keep this file ASCII only.
umask 077
MODE=hook; SOURCE=claude; TPATH=''; SID='dry-run'; CWD=''; TROOT=''; TQUEUE=''; TPOST=''
while [ $# -gt 0 ]; do
  case "$1" in
    --run) MODE=run ;;
    --dry-run) MODE=dry ;;
    --source) shift; SOURCE="$1" ;;
    --transcript) shift; TPATH="$1" ;;
    --session) shift; SID="$1" ;;
    --cwd) shift; CWD="$1" ;;
    --test-root) shift; TROOT="$1" ;;
    --test-queue) shift; TQUEUE="$1" ;;
    --test-post) shift; TPOST="$1" ;;
  esac
  shift
done
# test only: anything but --dry-run ends here (hook / --run send nothing on any system - Fable 12-01 #4)
[ "$MODE" = "dry" ] || { cat > /dev/null 2>&1; exit 0; }
STATE_DIR="$HOME/.signal"; LOG="$STATE_DIR/transcript-send.log"
log() { [ "$MODE" = "dry" ] && return 0; mkdir -p "$STATE_DIR" 2>/dev/null; if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 1048576 ]; then : > "$LOG"; fi; printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$LOG" 2>/dev/null; }
case "$SOURCE" in claude) ;; *) [ "$MODE" = "hook" ] && cat > /dev/null 2>&1; log 'skip source-not-enabled'; exit 0 ;; esac
case "$(uname -s 2>/dev/null)" in
  Darwin) [ "$MODE" = "hook" ] && cat > /dev/null 2>&1; exit 0 ;;   # macOS: not supported yet (never tested on a Mac - Fable 12-01 #2)
  MINGW*|MSYS*|CYGWIN*|Windows_NT) [ "$MODE" = "dry" ] || { cat > /dev/null 2>&1; exit 0; } ;;
esac
if ! command -v perl > /dev/null 2>&1; then [ "$MODE" = "hook" ] && cat > /dev/null 2>&1; log 'skip no-perl'; exit 0; fi

if [ "$MODE" = "hook" ]; then
  TS_HOOK_INPUT=$(cat 2>/dev/null)
  export TS_HOOK_INPUT
  TS_MODE=queue perl -e "$(sed -n '/^#PERL-BEGIN$/,/^#PERL-END$/p' "$0")" || { log 'skip queue-failed'; exit 0; }
  nohup nice -n 10 sh "$0" --run > /dev/null 2>&1 &
  exit 0
fi
if [ "$MODE" = "dry" ] && [ -n "$TQUEUE" ] && [ -n "$TPOST" ]; then
  mkdir -p "$TQUEUE/queue"
  TS_MODE=run TS_TEST_QUEUE="$TQUEUE" TS_TEST_POST="$TPOST" TS_ROOT="$TROOT" perl -e "$(sed -n '/^#PERL-BEGIN$/,/^#PERL-END$/p' "$0")"
  exit $?
fi
if [ "$MODE" = "dry" ]; then
  TS_MODE=dry TS_PATH="$TPATH" TS_SID="$SID" TS_CWD="$CWD" TS_ROOT="$TROOT" perl -e "$(sed -n '/^#PERL-BEGIN$/,/^#PERL-END$/p' "$0")"
  exit $?
fi

# run mode
[ -d "$STATE_DIR/transcript-queue" ] || exit 0
LOCK="$STATE_DIR/transcript-send.lockdir"
mkdir "$LOCK" 2>/dev/null || {
  # a lock older than 30 minutes is stale (killed run)
  if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +30 2>/dev/null)" ]; then rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 0; else exit 0; fi
}
trap 'rmdir "$LOCK" 2>/dev/null' EXIT
TS_MODE=run perl -e "$(sed -n '/^#PERL-BEGIN$/,/^#PERL-END$/p' "$0")"
exit 0

# The perl program below is never run by sh (quoted here-document); it is passed to perl -e (lines between the markers).
: <<'PERL_SOURCE'
#PERL-BEGIN
use strict; use warnings;
use Encode qw(decode encode);
use Unicode::Normalize qw(NFKC);
use JSON::PP;
use Cwd qw(realpath);
my $mode = $ENV{TS_MODE} || '';
my $home = $ENV{HOME} || '';
my $state_dir = "$home/.signal"; my $queue = "$state_dir/transcript-queue"; my $state = "$state_dir/transcript-send.json"; my $logf = "$state_dir/transcript-send.log";
# test run (only from --dry-run --test-queue --test-post): run mode on a test folder with a fake POST
my $test_run = ($mode eq 'run' && length($ENV{TS_TEST_QUEUE} // '') && length($ENV{TS_TEST_POST} // '')) ? 1 : 0;
if ($test_run) { $state_dir = $ENV{TS_TEST_QUEUE}; $queue = "$state_dir/queue"; $state = "$state_dir/transcript-send.json"; $logf = "$state_dir/transcript-send.log"; }
my $url = 'https://os.signalkorea.com/api/personal-cc/transcripts';
my ($max_text, $max_body, $plan_text, $plan_body, $max_file, $chunk_raw, $max_parts, $per_run, $mask_secs, $max_tries) = (8388608, 9437184, 7340032, 8388608, 104857600, 4194304, 50, 60, 20, 3);
my $sid_ok = qr/^[A-Za-z0-9._:-]{1,100}$/;
my $mask = "[\x{AC00}\x{B9BC}]";
my @tmpfiles;
END { unlink @tmpfiles if @tmpfiles; }
sub logm { return if $mode eq 'dry' && !$test_run; if (open(my $f, '>>', $logf)) { my @t = gmtime(); printf $f "%04d-%02d-%02dT%02d:%02d:%02dZ %s\n", $t[5]+1900, $t[4]+1, $t[3], $t[2], $t[1], $t[0], $_[0]; close $f; } }
sub kst_today { my @t = gmtime(time + 9 * 3600); return sprintf('%04d-%02d-%02d', $t[5]+1900, $t[4]+1, $t[3]); }
sub iso { my @t = gmtime($_[0]); return sprintf('%04d-%02d-%02dT%02d:%02d:%02dZ', $t[5]+1900, $t[4]+1, $t[3], $t[2], $t[1], $t[0]); }
sub from_iso { my $s = shift // ''; return 0 unless $s =~ /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})Z$/; require Time::Local; return Time::Local::timegm($6, $5, $4, $3, $2 - 1, $1); }
my $json = JSON::PP->new->utf8(1)->canonical(1);

# ---------------- which file may be read (review 12-01 B1) ----------------
sub allowed_path {
  my ($path, $root) = @_;
  return undef unless defined $path && length $path && defined $root && length $root;
  return undef if $path =~ m{^(?:\\\\|//)};
  my $rr = realpath($root); return undef unless defined $rr && -d $rr;
  my $rp = realpath($path); return undef unless defined $rp && -f $rp;
  return undef unless $rp =~ /\.jsonl\z/i;
  return undef unless index(lc($rp), lc($rr) . '/') == 0;
  return $rp;
}

# ---------------- masking (JSON-safe: never removes a quote or a backslash) ----------------
my $E = qr/(?:(?<![A-Za-z0-9_])|(?<=\\[nrt]))/;
my $Q = qr/(?:\\?["'])?/;
my $V1 = qr/[^\s"'\\<>{}\$*%\[]/;
my $VT = qr/[^\s"'\\,;}\]<>)]*/;
my $KPW = qr/(?:password|passwd|passcode|pwd|${E}pw|p\/w|\x{BE44}\x{BC00}\s*\x{BC88}\x{D638}|\x{D328}\x{C2A4}\x{C6CC}\x{B4DC}|\x{D328}\x{C2A4}|\x{BE44}\x{BC88}|\x{C554}\x{D638}|\x{B85C}\x{ADF8}\x{C778}\s*\x{C815}\x{BCF4}|\x{C811}\x{C18D}\s*\x{C815}\x{BCF4}|\x{C778}\x{C99D}\s*\x{D0A4})/i;
my $KTK = qr/(?:token|\x{D1A0}\x{D070}|api[_-]?key|secret|client[_-]?secret|access[_-]?key)/i;
my $KID = qr/(?:${E}ID|\x{C544}\x{C774}\x{B514})/i;
my $KP2 = qr/(?:${E}PW|\x{BE44}\x{BC88}|\x{C554}\x{D638}|\x{BE44}\x{BC00}\s*\x{BC88}\x{D638}|password)/i;
my $n = 0;
sub value_mask { my $s = shift; $n++; if ($s =~ /^([\s\S]*?[:=]\s*(?:\\?["'])?)/ && length($1) < length($s)) { return $1 . $mask; } return $mask; }
sub account_mask { my $s = shift; (my $d = $s) =~ s/[^0-9]//g; return $s if length($d) < 10; return $s if $s =~ /^(?:19|20)[0-9]{2}-[0-9]{1,2}-[0-9]{1,2}/; return $s if $s =~ /^0[0-9]{1,2}-[0-9]{3,4}-[0-9]{4}\z/; $n++; return $mask; }
sub mask_text {
  my $t = shift;
  # full-width quote / backslash would become " and \ under NFKC and break the JSON line -> look-alikes first
  $t =~ tr/\x{FF02}\x{FF3C}\x{FE68}/\x{2033}\x{29F5}\x{29F5}/;
  $t = NFKC($t);
  $t =~ s/[\p{Cf}\x{034F}\x{115F}\x{1160}\x{3164}\x{FFA0}\x{FE00}-\x{FE0F}]//g;
  $t =~ s/-----BEGIN [A-Z ]*PRIVATE KEY-----(?:(?!-----END)[^"])*(?:-----END [A-Z ]*PRIVATE KEY-----)?/$n++; $mask/ge;
  $t =~ s/pcc_[A-Za-z0-9_-]{16,}/$n++; $mask/ge;
  $t =~ s/${E}sk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}/$n++; $mask/ge;
  $t =~ s/${E}(?:ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{16,}/$n++; $mask/ge;
  $t =~ s/${E}(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_])/$n++; $mask/ge;
  $t =~ s/${E}xox[abposr]-[A-Za-z0-9-]{10,}/$n++; $mask/ge;
  $t =~ s/${E}AIza[0-9A-Za-z_-]{30,}/$n++; $mask/ge;
  $t =~ s/${E}Bearer\s+[A-Za-z0-9._~+\/=-]{16,}/$n++; $mask/ge;
  $t =~ s/${E}eyJ[A-Za-z0-9_-]{5,}\.eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]*/$n++; $mask/ge;
  $t =~ s/(:\/\/[^:\/\s"'\\\@]+:)[^\@\s"'\\\/\[][^\@\s"'\\\/]*\@/$n++; $1 . $mask . '@'/ge;
  $t =~ s/${KID}\s*[:\/]?\s*[^\s\/,\x{00B7}"'\\]+\s*[\/,\x{00B7}]\s*${KP2}\s*[:\/]?\s*${V1}[^\s"'\\]*/$n++; $mask/gie;   # ID + PW lines first (same order as the server)
  $t =~ s/${KID}\s*\/\s*${KP2}\s*:?\s*[^\s\/<>{}\$*%"'\\]+\s*\/\s*[^\s<>{}\$*%"'\\]+/$n++; $mask/gie;
  $t =~ s/(${KPW}${Q}\s*[:=]\s*${Q}${V1}${VT})/value_mask($1)/gie;
  $t =~ s/(${KTK}${Q}\s*[:=]\s*${Q}${V1}[^\s"'\\]{5,}${VT})/value_mask($1)/gie;
  $t =~ s/((?<![A-Za-z0-9_])[A-Za-z0-9_]*(?:_KEY|_PASS|_PWD|_CREDENTIALS?)${Q}\s*[:=]\s*${Q}${V1}${VT})/value_mask($1)/gie;
  $t =~ s/((?<![0-9])[0-9]{2,6}-[0-9]{2,6}-[0-9]{2,8}(?:-[0-9]{1,6})?(?![0-9]))/account_mask($1)/ge;
  $t =~ s/((?:\x{ACC4}\x{C88C}|\x{C785}\x{AE08}|\x{C1A1}\x{AE08}|\x{C740}\x{D589}|\x{C774}\x{CCB4})[^0-9\n"\\]{0,12})[0-9]{10,16}(?![0-9])/$n++; $1 . $mask/ge;
  $t =~ s/(?<![0-9])[0-9]{4}[- ][0-9]{4}[- ][0-9]{4}[- ][0-9]{4}(?![0-9])/$n++; $mask/ge;   # card in 4 groups
  $t =~ s/(?<![0-9])[0-9]{6}-[1-8][0-9]{6}(?![0-9])/$n++; $mask/ge;
  $t =~ s/(?<![0-9])0[0-9]{1,2}[-. ][0-9]{3,4}[-. ][0-9]{4}(?![0-9])/$n++; $mask/ge;
  $t =~ s/(?:(?<![A-Za-z0-9._%+\\-])|(?<=\\[nrt]))[A-Za-z0-9._%+-]+\@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(?![A-Za-z0-9-])/$n++; $mask/ge;
  return $t;
}
# whole lines only, at most $max bytes (works on bytes)
sub cut_lines { my ($b, $max) = @_; return $b if length($b) <= $max; return '' if $max <= 0; my $i = rindex($b, "\n", $max - 1); return $i < 0 ? '' : substr($b, 0, $i + 1); }

# Plan (offsets only - one range in memory at a time): ranges of about 4 MiB on line ends (one longer line: cut before a UTF-8
# character start); each must fit 7 MiB of text and an 8 MiB body before masking, otherwise split again. Whitespace-only ranges skipped.
sub read_range { my ($fh, $s, $e) = @_; seek($fh, $s, 0) or die "seek\n"; my $b = ''; my $n = $e - $s; my $got = read($fh, $b, $n); return defined $got ? $b : ''; }
sub decode_part { my ($b, $first) = @_; my $t = decode('UTF-8', $b); $t =~ s/^\x{FEFF}// if $first; $t =~ s/\x00//g; return $t; }
sub split_point {
  my ($b, $s) = @_;
  my $len = length $b; my $mid = int($len / 2);
  if ($mid > 0) { my $nl = rindex($b, "\n", $mid - 1); return $s + $nl + 1 if $nl >= 0 && $nl + 1 < $len; }
  my $nl2 = index($b, "\n", $mid); return $s + $nl2 + 1 if $nl2 >= 0 && $nl2 + 1 < $len;
  my $m = $mid; $m-- while $m > 1 && (ord(substr($b, $m, 1)) & 0xC0) == 0x80;
  return $s + $m;
}
sub body_json {
  my ($text, $masked, $part, $parts, $sid, $cwd, $why, $trunc) = @_;
  return $json->encode({ version => 1, source => 'claude', session_id => $sid, cwd => $cwd, end_reason => $why, truncated => ($trunc ? JSON::PP::true : JSON::PP::false), masked => $masked + 0, client => 'transcript-send-sh', part => $part + 0, parts => $parts + 0, text => $text });
}
sub plan_parts {
  my ($path, $root, $sid, $cwd, $why) = @_;
  my $rp = allowed_path($path, $root);
  return (undef, 'path-not-allowed') unless defined $rp;
  my @st = stat $rp;
  open(my $fh, '<:raw', $rp) or return (undef, 'unreadable');
  my $size = $st[7]; my $limit = $size < $max_file ? $size : $max_file; my $trunc = $size > $max_file ? 1 : 0;
  my @ranges; my $s = 0;
  while ($s < $limit) {
    my $e = $s + $chunk_raw; $e = $limit if $e > $limit;
    my $b = read_range($fh, $s, $e); last if length($b) == 0;
    $e = $s + length $b;
    if ($e < $size) {
      my $nl = rindex($b, "\n");
      if ($nl >= 0) { $e = $s + $nl + 1 }
      elsif ($e >= $limit) { last }   # the cut at 100 MiB falls inside one line: stop before it (truncated)
      else { my $m = length($b) - 1; $m-- while $m > 0 && (ord(substr($b, $m, 1)) & 0xC0) == 0x80; $m = length($b) if $m <= 0; $e = $s + $m; }
    }
    push @ranges, [$s, $e]; $s = $e;
  }
  my $i = 0;
  while ($i < @ranges) {
    my ($r0, $r1) = @{ $ranges[$i] };
    my $b = read_range($fh, $r0, $r1);
    my $text = decode_part($b, $r0 == 0);
    if ($text !~ /\S/) { splice(@ranges, $i, 1); next; }
    my $fits = length($b) <= $plan_text && length(body_json($text, 0, $max_parts, $max_parts, $sid, $cwd, $why, 1)) <= $plan_body;
    if (!$fits) {
      if (length($b) < 4096) { close $fh; return (undef, 'part-too-large'); }
      my $sp = split_point($b, $r0);
      splice(@ranges, $i, 1, [$r0, $sp], [$sp, $r1]);
      next;
    }
    $i++;
  }
  close $fh;
  if (@ranges > $max_parts) { $trunc = 1; splice(@ranges, $max_parts); }
  return (undef, 'empty') unless @ranges;
  return ({ ranges => \@ranges, trunc => $trunc, len => $st[7], mtime => $st[9], full => $rp }, undef);
}
# One part: read its range, mask, build the body. Returns ($body, $err, $size, $masked).
sub make_part {
  my ($plan, $k, $sid, $cwd, $why) = @_;
  my ($r0, $r1) = @{ $plan->{ranges}[$k - 1] };
  open(my $fh, '<:raw', $plan->{full}) or return (undef, 'unreadable');
  my $b = read_range($fh, $r0, $r1); close $fh;
  my $text = decode_part($b, $r0 == 0);
  $n = 0;
  my $ok = eval { local $SIG{ALRM} = sub { die "mask-timeout\n" }; alarm $mask_secs; $text = mask_text($text); alarm 0; 1 };
  alarm 0;
  return (undef, 'mask-timeout') unless $ok;
  my $tb = length(encode('UTF-8', $text));
  my $body = body_json($text, $n, $k, scalar @{ $plan->{ranges} }, $sid, $cwd, $why, $plan->{trunc});
  return (undef, 'part-too-large-after-mask') if $tb > $max_text || length($body) > $max_body;
  return ($body, undef, $tb, $n);
}

if ($mode eq 'dry') {
  my $root = length($ENV{TS_ROOT} // '') ? $ENV{TS_ROOT} : "$home/.claude/projects";
  my ($plan, $why) = plan_parts($ENV{TS_PATH}, $root, $ENV{TS_SID}, $ENV{TS_CWD}, '');
  if (!defined $plan) { print STDERR "not built: $why\n"; exit 2; }
  binmode STDOUT;
  for my $k (1 .. scalar @{ $plan->{ranges} }) {
    my ($body, $err) = make_part($plan, $k, $ENV{TS_SID}, $ENV{TS_CWD}, '');
    if (!defined $body) { print STDERR "part $k skipped: $err\n"; next; }
    print $body, "\n";
  }
  exit 0;
}
if ($mode eq 'queue') {
  my $h = eval { $json->decode($ENV{TS_HOOK_INPUT} // '') };
  exit 0 unless ref $h eq 'HASH';
  my $sid = defined $h->{session_id} ? "$h->{session_id}" : ''; my $tp = defined $h->{transcript_path} ? "$h->{transcript_path}" : '';
  exit 0 unless $sid =~ $sid_ok && length $tp;
  mkdir $state_dir; mkdir $queue;
  (my $name = "claude-$sid.json") =~ s/:/_/g;
  open(my $f, '>:raw', "$queue/$name") or exit 1;
  print $f $json->encode({ version => 1, source => 'claude', session_id => $sid, transcript_path => $tp, cwd => (defined $h->{cwd} ? "$h->{cwd}" : ''), reason => (defined $h->{reason} ? "$h->{reason}" : ''), at => iso(time) });
  close $f; exit 0;
}
if ($mode eq 'run') {
  my $today = kst_today();
  my $st0 = {};
  if (open(my $s, '<:raw', $state)) { local $/; my $x = eval { $json->decode(<$s>) }; close $s; $st0 = $x if ref $x eq 'HASH'; }
  exit 0 if ($st0->{stop_day} // '') eq $today;
  opendir(my $d, $queue) or exit 0;
  my @items = sort { (stat $a)[9] <=> (stat $b)[9] } map { "$queue/$_" } grep { /\.json\z/ } readdir $d; closedir $d;
  exit 0 unless @items;
  my $key = '';
  if (open(my $c, '<:raw', "$home/.claude/cios-pcc.json")) { local $/; my $cr = eval { $json->decode(<$c>) }; close $c; $key = $cr->{token} // '' if ref $cr eq 'HASH'; }
  $key = 'pcc_' . ('T' x 43) if $test_run;
  if ($key !~ /^pcc_[A-Za-z0-9_-]{43}\z/) { logm('skip no-key'); exit 0; }
  my $since = $st0->{accept_since} // '';
  my $write_state = sub { if (open(my $s, '>:raw', $state)) { print $s $json->encode({ version => 1, stop_day => $_[0], last_result => $_[1], accept_since => $_[2] }); close $s; } };
  my $clear = sub { if (opendir(my $q, $queue)) { unlink map { "$queue/$_" } grep { /\.json\z/ } readdir $q; closedir $q; } };
  my $save = sub { my ($it, $q) = @_; if (open(my $f, '>:raw', $it)) { print $f $json->encode($q); close $f; } };
  my $tmp = "$state_dir/transcript-send.$$";
  my $hdr = "$tmp.hdr"; my $bodyf = "$tmp.body"; my $resph = "$tmp.resp";
  push @tmpfiles, $hdr, $bodyf, $resph;
  open(my $hf, '>:raw', $hdr) or exit 0; print $hf "Authorization: Bearer $key\n"; close $hf;
  # POST -> (status, off). off = 404 with X-Transcript-Off: 1 (switch off / this account not taken)
  my $post = sub {
    if ($test_run) {   # fake POST: next answer from the test file, every call written to posted.log
      my $idxf = "$state_dir/post-index"; my $i = 0;
      if (open(my $x, '<', $idxf)) { $i = <$x> + 0; close $x; }
      open(my $af, '<', $ENV{TS_TEST_POST}) or die "no test post file\n"; my @l = grep { /\S/ } <$af>; close $af;
      my $ans = $i < @l ? $l[$i] : '500'; $ans =~ s/^\s+|\s+$//g;
      if (open(my $x, '>', $idxf)) { print $x $i + 1; close $x; }
      my $what = $_[0] eq '{}' ? 'probe' : ($_[0] =~ /"part":(\d+),"parts":(\d+)/ ? "part $1/$2" : 'part ?');
      if (open(my $pl, '>>', "$state_dir/posted.log")) { print $pl "$what -> $ans\n"; close $pl; }
      die "fake post error\n" if $ans eq 'throw';
      my ($c, $o) = split /\s+/, $ans;
      return ($c + 0, ($c eq '404' && ($o // '') eq 'off') ? 1 : 0);
    }
    open(my $bf, '>:raw', $bodyf) or return (0, 0); print $bf $_[0]; close $bf;
    # list form (no shell) - -q first: ignore ~/.curlrc - the key travels in a header file, not on the command line
    my $st = '';
    if (open(my $cp, '-|', 'curl', '-q', '-sS', '--globoff', '-o', '/dev/null', '-D', $resph, '-w', '%{http_code}', '--max-time', '120', '--proto', '=https',
        '-H', "\@$hdr", '-H', 'Content-Type: application/json; charset=utf-8', '--data-binary', "\@$bodyf", $url)) { local $/; $st = <$cp> // ''; close $cp; }
    unlink $bodyf;
    my $code = $st =~ /^([0-9]{3})$/ ? $1 + 0 : 0;
    my $off = 0;
    if ($code == 404 && open(my $rh, '<:raw', $resph)) { local $/; my $h = <$rh> // ''; close $rh; $off = $h =~ /^x-transcript-off:\s*1\s*$/im ? 1 : 0; }
    unlink $resph;
    return ($code, $off);
  };
  # 1) empty probe first - nothing from the PC leaves unless the server takes records now (review 12-01 N1)
  my ($probe, $poff) = $post->('{}');
  logm("probe status=$probe off=$poff");
  if ($poff) { $clear->(); $write_state->($today, 'stopped-off', ''); exit 0; }
  if ($probe == 401 || $probe == 403) { $write_state->($today, "stopped-$probe", $since); exit 0; }
  exit 0 unless $probe == 400;   # other 404 / 429 / 5xx / network: this run only, the queue is kept
  # 2) first acceptance: remember it; pointers made before it are dropped (review 12-01 N2)
  if (!length $since) { $since = iso(time - 300); $write_state->('', 'accepting', $since); }
  my $since_t = from_iso($since);
  sleep 3 unless $test_run;
  my $root = ($test_run && length($ENV{TS_ROOT} // '')) ? $ENV{TS_ROOT} : "$home/.claude/projects";
  my ($sent, $stop) = (0, 0);
  for my $it (@items) {
    last if $sent >= $per_run || $stop;
    next unless -f $it;
    my $p; my $last;
    # one pointer's error must not block the queue (review I-1): count it, drop after $max_tries
    my $ok = eval {
      if (time - (stat $it)[9] > 7 * 86400) { unlink $it; logm('drop old-pointer'); return 1; }
      $p = eval { open(my $f, '<:raw', $it) or die; local $/; my $x = $json->decode(<$f>); close $f; $x };
      if (ref $p ne 'HASH' || ($p->{source} // '') ne 'claude' || ($p->{session_id} // '') !~ $sid_ok) { unlink $it; return 1; }
      if (from_iso($p->{at}) < $since_t) { unlink $it; logm('drop before-accept'); return 1; }
      (my $why = $p->{reason} // '') =~ s/[^A-Za-z0-9_ -]//g; $why = substr($why, 0, 40);
      my $cwd = substr($p->{cwd} // '', 0, 1000);
      my $rp = allowed_path($p->{transcript_path}, $root);
      if (!defined $rp) { unlink $it; logm('skip path-not-allowed'); return 1; }
      my @fs = stat $rp;
      my $plan;
      # resume without re-planning: same file (length + time) and a saved plan (review I-2)
      if (ref $p->{plan} eq 'ARRAY' && ($p->{file_len} // '') eq "$fs[7]" && ($p->{file_mtime} // '') eq "$fs[9]") {
        # a saved plan is used only when it is sane: 1..50 [s, e] pairs, 0 <= s < e <= length, in order (Fable 12-01 #4)
        my ($okp, $prev) = (@{ $p->{plan} } >= 1 && @{ $p->{plan} } <= $max_parts ? 1 : 0, 0);
        for my $r (@{ $p->{plan} }) { if (ref $r ne 'ARRAY' || @$r != 2 || $r->[0] < $prev || $r->[0] >= $r->[1] || $r->[1] > $fs[7]) { $okp = 0; last; } $prev = $r->[1]; }
        if ($okp) { $plan = { ranges => $p->{plan}, trunc => ($p->{truncated} ? 1 : 0), len => $fs[7], mtime => $fs[9], full => $rp }; logm('plan reused n=' . scalar @{ $p->{plan} }); }
        else { logm('plan invalid - planned again'); }
      }
      if (!$plan) {
        my $err; ($plan, $err) = plan_parts($p->{transcript_path}, $root, $p->{session_id}, $cwd, $why);
        if (!defined $plan) { unlink $it; logm("skip $err"); return 1; }
        logm('plan made n=' . scalar @{ $plan->{ranges} });
      }
      my $cnt = scalar @{ $plan->{ranges} };
      # parts already taken whose range is unchanged in this plan are not sent again (a grown file keeps its earlier ranges)
      my $from = 1;
      if (ref $p->{plan} eq 'ARRAY' && ($p->{next_part} // 0) > 1) {
        my $lim = $p->{next_part} - 1; $lim = @{ $p->{plan} } if @{ $p->{plan} } < $lim; $lim = $cnt if $cnt < $lim;
        for my $j (0 .. $lim - 1) { last unless $p->{plan}[$j][0] == $plan->{ranges}[$j][0] && $p->{plan}[$j][1] == $plan->{ranges}[$j][1]; $from = $j + 2; }
      }
      my $finished = 1;
      for my $k ($from .. $cnt) {
        if ($sent >= $per_run) { $finished = 0; last; }
        my ($body, $err, $size, $masked) = make_part($plan, $k, $p->{session_id}, $cwd, $why);
        my ($st, $off) = (0, 0);
        if (defined $body) { ($st, $off) = $post->($body); $sent++; }
        logm("send part=$k/$cnt size=" . ($size // 0) . " masked=" . ($masked // 0) . " status=$st" . (defined $body ? '' : " $err"));
        if (!defined $body || $st == 200 || $st == 400 || $st == 409 || $st == 413 || $st == 422) {
          # taken, or refused for good (that part only - the next parts still go)
          $last = { %$p, next_part => $k + 1, file_len => "$plan->{len}", file_mtime => "$plan->{mtime}", truncated => ($plan->{trunc} ? JSON::PP::true : JSON::PP::false), plan => $plan->{ranges}, tries => 0 };
          $save->($it, $last);
          next;
        }
        ($finished, $stop) = (0, 1);
        if ($off) { $clear->(); $write_state->($today, 'stopped-off', ''); }
        elsif ($st == 401 || $st == 403) { $write_state->($today, "stopped-$st", $since); }
        last;   # other 404 / 429 / 5xx / network: this run only
      }
      unlink $it if $finished;
      1;
    };
    if (!$ok) {
      my $tries = (ref $p eq 'HASH' ? ($p->{tries} // 0) : 0) + 1;
      logm("pointer error tries=$tries");
      # keep the newest progress (a part taken earlier in this run must not be sent again - Fable 12-01 #4)
      if ($tries >= $max_tries || ref $p ne 'HASH') { unlink $it; } else { $save->($it, { %{ $last // $p }, tries => $tries }); }
    }
  }
  exit 0;
}
exit 0;
#PERL-END
PERL_SOURCE
