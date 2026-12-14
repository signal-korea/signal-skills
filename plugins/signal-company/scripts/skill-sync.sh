#!/bin/sh
# SIGNAL - share this Mac's own Claude Code skills (SKILL.md text) with CIOS, once a day, at session end.
# Same rules as skill-sync.ps1 (Windows). Contract: CIOS docs/integration/01_PERSONAL_CLAUDE_CODE_CONTRACT.md section 8.
# Reads only ~/.claude/skills/<name>/SKILL.md (PC-wide skills). Not read: project skills, plugin skills, CLAUDE.md, memory, transcripts.
# Symbolic links (skill folder or SKILL.md) are skipped. Other files in the folder: relative name + size only. .git -> "git": true.
# A SKILL.md that looks like it holds a secret (key / token / password shapes, same list as the server) or is not valid
# UTF-8 is not sent at all - not even its name; only a line in the local log. File names with a line break or bad UTF-8 are left out.
# Anything the server would refuse is left out here (one bad item makes the server refuse the whole request, every day):
# a SKILL.md over 20 KB is not listed at all (log only); an other-file path over 200 characters / with control or : * ? " < > | \
# characters, or a file over 1 GB, is left out of files. Before the secret check, zero-width characters (U+200B-U+200D, U+FEFF)
# are dropped and full-width colon / equals count as separators (the server normalizes the text the same way).
# Flow: list (name + sha256 + size) -> server says which it wants -> upload only those texts.
# 404/401/403/other 4xx -> stop for today. 5xx / network error -> try again at the next session end.
# Once a day (KST). State ~/.signal/skill-sync.json - log ~/.signal/skill-sync.log - key ~/.claude/cios-pcc.json (only its token; no key -> nothing).
# Address: fixed https://os.signalkorea.com/api/personal-cc/skills (contract section 8 - one path, nothing taken from files).
# Hook mode (no --run): drain stdin, start a detached copy, return at once.
# One script per OS: on Windows (Git Bash / MSYS / Cygwin) this file does nothing - skill-sync.ps1 does the work there.
# --dry-run prints two JSON lines instead of sending: the list, then the upload as if the server wanted every skill.
# Needs only POSIX sh, awk, grep, shasum (or sha256sum), curl. No jq / python / node.
umask 077
MODE="$1"
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*|Windows_NT) [ "$MODE" = "--dry-run" ] || { cat > /dev/null 2>&1; exit 0; } ;;
esac
STATE_DIR="$HOME/.signal"; STATE="$STATE_DIR/skill-sync.json"; LOG="$STATE_DIR/skill-sync.log"
ROOT="$HOME/.claude/skills"; CRED="$HOME/.claude/cios-pcc.json"
MAX_BYTES=20480; MAX_FILES=50; MAX_PATH_CHARS=200; MAX_FILE_SIZE=1073741824   # same limits as the server
log() { [ "$MODE" = "--dry-run" ] && return 0; if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 1048576 ]; then : > "$LOG"; fi; printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$LOG" 2>/dev/null; }
today=$(TZ=Asia/Seoul date +%Y-%m-%d)
if [ "$MODE" != "--dry-run" ] && [ -f "$STATE" ] && grep -q "\"last_day\":\"$today\"" "$STATE" 2>/dev/null; then exit 0; fi
if [ "$MODE" != "--run" ] && [ "$MODE" != "--dry-run" ]; then
  cat > /dev/null 2>&1
  nohup sh "$0" --run > /dev/null 2>&1 &
  exit 0
fi
[ "$MODE" = "--dry-run" ] || mkdir -p "$STATE_DIR" 2>/dev/null

sha() { if command -v shasum > /dev/null 2>&1; then shasum -a 256 | awk '{print $1}'; else sha256sum | awk '{print $1}'; fi; }
# JSON string body of a file (no surrounding quotes) - byte exact: \ " control chars escaped, UTF-8 kept as is,
# final newline kept only if the file has one.
json_file() {
  nl=0; if [ -s "$1" ] && [ "$(tail -c 1 "$1" | od -An -tx1 | tr -d ' \n')" = "0a" ]; then nl=1; fi
  LC_ALL=C awk -v nl="$nl" '
    BEGIN { for (i = 1; i < 32; i++) c[sprintf("%c", i)] = sprintf("\\u%04x", i); c["\t"] = "\\t"; c["\r"] = "\\r"; c["\""] = "\\\""; c["\\"] = "\\\\" }
    { if (NR > 1) printf "\\n"; s = $0; o = ""; n = length(s); for (i = 1; i <= n; i++) { ch = substr(s, i, 1); o = o ((ch in c) ? c[ch] : ch) } printf "%s", o }
    END { if (nl == 1) printf "\\n" }' "$1"
}
json_str() { printf '%s' "$1" > "$TMP/s"; json_file "$TMP/s"; }
# valid UTF-8 (no overlongs, no surrogates, max U+10FFFF) - one bad byte would make the whole JSON body invalid
utf8_ok() {
  LC_ALL=C awk 'BEGIN { ok = 1 }
    $0 !~ /^([\001-\177]|[\302-\337][\200-\277]|\340[\240-\277][\200-\277]|[\341-\354][\200-\277][\200-\277]|\355[\200-\237][\200-\277]|[\356\357][\200-\277][\200-\277]|\360[\220-\277][\200-\277][\200-\277]|[\361-\363][\200-\277][\200-\277][\200-\277]|\364[\200-\217][\200-\277][\200-\277])*$/ { ok = 0; exit }
    END { exit !ok }' "$1"
}
write_state() {
  { printf '{"version":1,"last_day":"%s","last_at":"%s","last_result":"%s","files":{' "$today" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1"
    first=1
    for f in "$TMP"/h.*; do
      case "$f" in *.name) continue ;; esac   # h.N.name holds the name of h.N - not a hash
      [ -f "$f" ] || continue; n=$(cat "$f.name"); [ $first -eq 1 ] || printf ','; first=0; printf '"%s":"%s"' "$(json_str "$n")" "$(cat "$f")"
    done
    printf '}}\n'; } > "$STATE.tmp" 2>/dev/null && mv "$STATE.tmp" "$STATE"
}
TMP=$(mktemp -d 2>/dev/null || mktemp -d -t skillsync) || exit 0
trap 'rm -rf "$TMP"' EXIT

# Secret shapes - the same list as the server (skill-sync-core.ts). Hangul words are kept as bytes so this file stays ASCII.
# The server still checks every text; this only keeps such a text on the PC. grep -E -i (ASCII letters any case).
# Word edges are byte classes (LC_ALL=C): a Hangul byte is not [A-Za-z0-9_], so a key glued to a Korean word is still caught.
K_BIMIL=$(printf '\353\271\204\353\260\200'); K_BEONHO=$(printf '\353\262\210\355\230\270'); K_PASSWORD=$(printf '\355\214\250\354\212\244\354\233\214\353\223\234'); K_PASS=$(printf '\355\214\250\354\212\244')
K_BIBUN=$(printf '\353\271\204\353\262\210'); K_AMHO=$(printf '\354\225\224\355\230\270'); K_LOGIN=$(printf '\353\241\234\352\267\270\354\235\270'); K_JEOPSOK=$(printf '\354\240\221\354\206\215')
K_JEONGBO=$(printf '\354\240\225\353\263\264'); K_INJEUNG=$(printf '\354\235\270\354\246\235'); K_KI=$(printf '\355\202\244'); K_TOKEN=$(printf '\355\206\240\355\201\260')
K_AIDI=$(printf '\354\225\204\354\235\264\353\224\224'); K_GYEJWA=$(printf '\352\263\204\354\242\214'); K_IPGEUM=$(printf '\354\236\205\352\270\210'); K_SONGGEUM=$(printf '\354\206\241\352\270\210')
K_EUNHAENG=$(printf '\354\235\200\355\226\211'); K_ICHE=$(printf '\354\235\264\354\262\264'); K_MID=$(printf '\302\267')
W='(^|[^A-Za-z0-9_])'; S='[[:space:]]*'
K_FCOLON=$(printf '\357\274\232'); K_FEQ=$(printf '\357\274\235')   # full-width : and = (the server folds them by NFKC)
EQ="([:=]|${K_FCOLON}|${K_FEQ})"; CS="([:/]|${K_FCOLON})"; CO="(:|${K_FCOLON})"
C1=$(printf '\302[\200-\237]')   # C1 control characters as UTF-8 bytes
OQ=$(printf '[\042\047]?')                      # optional quote
NV=$(printf '[^[:space:]\042\047<>{}$*%%]')     # first value char that is not a placeholder (<..> ${..} *** %..%)
NQ=$(printf '[^[:space:]\042\047]')
NS1=$(printf '[^[:space:]/<>{}$*%%]'); NS2=$(printf '[^[:space:]<>{}$*%%]')
PW_WORDS="password|passwd|passcode|pwd|${W}pw|p/w|${K_BIMIL}${S}${K_BEONHO}|${K_PASSWORD}|${K_PASS}|${K_BIBUN}|${K_AMHO}|${K_LOGIN}${S}${K_JEONGBO}|${K_JEOPSOK}${S}${K_JEONGBO}|${K_INJEUNG}${S}${K_KI}"
PW2="${W}pw|${K_BIBUN}|${K_AMHO}|${K_BIMIL}${S}${K_BEONHO}|password"
{
  printf '%s\n' 'pcc_[A-Za-z0-9_-]{16,}'
  printf '%s\n' "${W}sk-(ant-|proj-)?[A-Za-z0-9_-]{16,}"
  printf '%s\n' "${W}(ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{16,}"
  printf '%s\n' "${W}(AKIA|ASIA)[0-9A-Z]{16}"'([^A-Za-z0-9_]|$)'
  printf '%s\n' "${W}xox[abposr]-[A-Za-z0-9-]{10,}"
  printf '%s\n' "${W}AIza[0-9A-Za-z_-]{30,}"
  printf '%s\n' '-----BEGIN [A-Z ]*PRIVATE KEY-----'
  printf '%s\n' "${W}bearer[[:space:]]+[A-Za-z0-9._~+/=-]{16,}"
  printf '%s\n' "(${PW_WORDS})${OQ}${S}${EQ}${S}${OQ}${NV}"
  printf '%s\n' "(token|${K_TOKEN}|api[_-]?key|secret|client[_-]?secret|access[_-]?key)${OQ}${S}${EQ}${S}${OQ}${NV}${NQ}{5,}"
  printf '%s\n' "(${W}id|${K_AIDI})${S}${CS}?${S}[^[:space:]/,]+${S}([/,]|${K_MID})${S}(${PW2})${S}${CS}?${S}${NV}"
  printf '%s\n' "(${W}id|${K_AIDI})${S}/${S}(${PW2})${S}${CO}?${S}${NS1}+${S}/${S}${NS2}+"
  printf '%s\n' "(${K_GYEJWA}|${K_IPGEUM}|${K_SONGGEUM}|${K_EUNHAENG}|${K_ICHE})[^0-9]{0,36}[0-9]{10,16}"'([^0-9]|$)'
} > "$TMP/secret.pat"
# hyphen account shape - same as the server: (?<!digit) 2-6 - 2-6 - 2-8 (- 1-6) (?!digit), scanned left to right like the server's
# regex (greedy 4th group, next match after the end), then 10+ digits, not a date (19xx/20xx-mm-...), not a phone (0x(x)-xxx(x)-xxxx).
acct_like() {
  LC_ALL=C grep -Eo '[0-9][0-9-]*[0-9]' "$1" 2>/dev/null | LC_ALL=C awk '
    function in_(s, lo, hi) { return length(s) >= lo && length(s) <= hi }
    { n = split($0, g, "-"); i = 1
      while (i <= n) {
        k = 0
        if (i + 2 <= n && in_(g[i], 2, 6) && in_(g[i + 1], 2, 6) && in_(g[i + 2], 2, 8)) k = (i + 3 <= n && in_(g[i + 3], 1, 6)) ? 4 : 3
        if (k == 0) { i++; continue }
        dg = 0; for (j = i; j < i + k; j++) dg += length(g[j])
        date = length(g[i]) == 4 && (substr(g[i], 1, 2) == "19" || substr(g[i], 1, 2) == "20") && length(g[i + 1]) <= 2
        phone = k == 3 && substr(g[i], 1, 1) == "0" && length(g[i]) <= 3 && in_(g[i + 1], 3, 4) && length(g[i + 2]) == 4
        if (dg >= 10 && !date && !phone) { found = 1; exit }
        i += k
      } }
    END { exit !found }'
}
secret_like() {
  LC_ALL=C awk '{ gsub(/\342\200[\213\214\215]|\357\273\277/, ""); print }' "$1" > "$TMP/sc"   # zero-width U+200B-200D, U+FEFF
  LC_ALL=C grep -Eiq -f "$TMP/secret.pat" "$TMP/sc" || acct_like "$TMP/sc"
}
# one other-file entry the server accepts: path 1-200 characters, no control (C0 / DEL / C1) or \ : * ? " < > |, valid UTF-8, size 0..1 GB
file_ok() { # $1 = relative path, $2 = size in bytes
  [ -n "$1" ] || return 1
  [ "$2" -le "$MAX_FILE_SIZE" ] 2>/dev/null || return 1
  printf '%s' "$1" | LC_ALL=C grep -q '[[:cntrl:]:*?"<>|\\]' && return 1
  printf '%s' "$1" | LC_ALL=C grep -q "$C1" && return 1
  printf '%s\n' "$1" > "$TMP/rel"; utf8_ok "$TMP/rel" || return 1
  printf '%s\n' "$1" | LC_ALL=C awk -v max="$MAX_PATH_CHARS" '{ n = length($0); c = gsub(/[\200-\277]/, ""); exit !((n - c) <= max) }'
}

key=""; url="https://os.signalkorea.com/api/personal-cc/skills"
if [ "$MODE" != "--dry-run" ] && [ -f "$CRED" ]; then
  key=$(sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$CRED" | head -n 1)
fi
if [ "$MODE" != "--dry-run" ]; then
  printf '%s' "$key" | grep -Eq '^pcc_[A-Za-z0-9_-]{43}$' || { log 'skip no-key'; exit 0; }
fi
[ -d "$ROOT" ] || { log 'skip no-skills-folder'; [ "$MODE" = "--dry-run" ] || write_state 'no-skills'; exit 0; }
# the skills root itself must be a real folder (a link usually points at a plugin or repo copy) -> stop
[ -L "$ROOT" ] && { log 'stop skills-root-is-link'; [ "$MODE" = "--dry-run" ] || write_state 'root-is-link'; exit 0; }

# collect: per skill i -> $TMP/h.i (hash), h.i.name, t.i (text, <= 20KB), g.i (git flag), d.i (dir)
i=0; list=""
for d in "$ROOT"/*/; do
  d=${d%/}; [ -d "$d" ] || continue
  [ -L "$d" ] && continue
  name=${d##*/}
  # same name rule as the server: [A-Za-z0-9._-] and Hangul syllables (U+AC00-U+D7A3, UTF-8 bytes) - 1-60 chars
  printf '%s\n' "$name" | LC_ALL=C awk '{ ok = ($0 ~ /^([A-Za-z0-9._-]|\352[\260-\277][\200-\277]|[\353\354][\200-\277][\200-\277]|\355[\200-\235][\200-\277]|\355\236[\200-\243])+$/); s = $0; cont = gsub(/[\200-\277]/, "", s); ok = ok && (length($0) - cont) <= 60; exit !ok }' || continue
  # names differing only in case: the server refuses the whole list (DUP_NAME) -> keep the first only
  lname=$(printf '%s' "$name" | LC_ALL=C tr 'A-Z' 'a-z')
  if [ -f "$TMP/seen" ] && grep -Fxq "$lname" "$TMP/seen"; then log "skip duplicate-name $name"; continue; fi
  f="$d/SKILL.md"; [ -f "$f" ] || continue; [ -L "$f" ] && continue
  size=$(wc -c < "$f" | tr -d ' ')
  if [ "$size" -gt "$MAX_BYTES" ]; then log "skip too-large $name"; continue; fi   # the server takes 20 KB at most - not listed
  i=$((i + 1))
  {
    # drop a UTF-8 BOM (the hash is over the text that is sent)
    if [ "$(head -c 3 "$f" | od -An -tx1 | tr -d ' \n')" = "efbbbf" ]; then tail -c +4 "$f" > "$TMP/t.$i"; else cat "$f" > "$TMP/t.$i"; fi
    why=""
    if LC_ALL=C tr -d '\000' < "$TMP/t.$i" | cmp -s - "$TMP/t.$i"; then :; else why="nul"; fi
    [ -n "$why" ] || utf8_ok "$TMP/t.$i" || why="bad-utf8"
    [ -n "$why" ] || ! secret_like "$TMP/t.$i" || why="secret-like"
    if [ -n "$why" ]; then log "skip $why $name"; rm -f "$TMP/t.$i"; i=$((i - 1)); continue; fi   # not listed, not sent
    sha < "$TMP/t.$i" > "$TMP/h.$i"
  }
  printf '%s' "$name" > "$TMP/h.$i.name"; printf '%s' "$d" > "$TMP/d.$i"
  printf '%s\n' "$lname" >> "$TMP/seen"
  if [ -d "$d/.git" ] || [ -f "$d/.git" ]; then echo true > "$TMP/g.$i"; else echo false > "$TMP/g.$i"; fi
  [ -n "$list" ] && list="$list,"
  list="$list{\"name\":\"$(json_str "$name")\",\"hash\":\"$(cat "$TMP/h.$i")\",\"size\":$size}"
  [ $i -ge 100 ] && break
done
body="{\"version\":1,\"step\":\"list\",\"client\":\"claude-code-skill-sync\",\"skills\":[$list]}"

printf 'Authorization: Bearer %s\n' "$key" > "$TMP/hdr"
post() { # $1 = body file -> prints status, response in $TMP/resp. -q first: ignore ~/.curlrc
  curl -q -sS --globoff -o "$TMP/resp" -w '%{http_code}' --max-time 30 --proto '=https' -H @"$TMP/hdr" -H 'Content-Type: application/json; charset=utf-8' --data-binary @"$1" "$url" 2>/dev/null || echo 000
}
if [ "$MODE" = "--dry-run" ]; then
  printf '%s\n' "$body"
else
  printf '%s' "$body" > "$TMP/list.json"
  st=$(post "$TMP/list.json")
  case "$st" in 4[0-9][0-9]) log "stop list status=$st"; write_state "stopped-$st"; exit 0 ;; 200) ;; *) log "list fail status=$st"; exit 0 ;; esac
  want=$(tr -d '\n' < "$TMP/resp" | sed -n 's/.*"want":\[\([^]]*\)\].*/\1/p')
  [ -n "$want" ] || { log 'nothing wanted'; write_state 'nothing-wanted'; exit 0; }
fi

NL='
'
up=""; j=0
while [ $j -lt $i ]; do
  j=$((j + 1)); [ -f "$TMP/t.$j" ] || continue
  n=$(cat "$TMP/h.$j.name")
  if [ "$MODE" != "--dry-run" ]; then case ",$want," in *",\"$n\","*) ;; *) continue ;; esac; fi
  d=$(cat "$TMP/d.$j"); files=""; k=0
  # other files: relative name + size only (.git, SKILL.md, links and names with a line break left out)
  find "$d" -mindepth 1 \( -name .git -o -path "*$NL*" \) -prune -o -type f -print 2>/dev/null > "$TMP/files"
  while IFS= read -r p; do
    [ -f "$p" ] || continue; [ -L "$p" ] && continue
    rel=${p#"$d"/}; [ "$rel" = "SKILL.md" ] && continue
    sz=$(wc -c < "$p" | tr -d ' ')
    file_ok "$rel" "$sz" || continue   # the server would refuse the whole upload
    [ -n "$files" ] && files="$files,"
    files="$files{\"path\":\"$(json_str "$rel")\",\"size\":$sz}"
    k=$((k + 1)); [ $k -ge $MAX_FILES ] && break
  done < "$TMP/files"
  { [ -n "$up" ] && printf ','; printf '{"name":"%s","hash":"%s","text":"' "$(json_str "$n")" "$(cat "$TMP/h.$j")"; json_file "$TMP/t.$j"; printf '","files":[%s],"git":%s}' "$files" "$(cat "$TMP/g.$j")"; } >> "$TMP/up.parts"
  up=1
done
if [ "$MODE" = "--dry-run" ]; then
  { printf '{"version":1,"step":"upload","client":"claude-code-skill-sync","skills":['; [ -f "$TMP/up.parts" ] && cat "$TMP/up.parts"; printf ']}\n'; }
  exit 0
fi
[ -n "$up" ] || { write_state 'nothing-to-send'; exit 0; }
{ printf '{"version":1,"step":"upload","client":"claude-code-skill-sync","skills":['; cat "$TMP/up.parts"; printf ']}'; } > "$TMP/up.json"
st=$(post "$TMP/up.json")
log "upload status=$st"
case "$st" in 200|4[0-9][0-9]) write_state "upload-$st" ;; esac
exit 0
