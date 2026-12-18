#!/bin/sh
# SIGNAL - one line for a Claude Code cloud session (claude.ai/code, phone app) that has no CIOS connection (0.1.9 collect-remote - CEO 12-16 13:54 'road C':
# cloud sessions run without CIOS; CIOS work stays in the PC Claude Code window, which phone / web can drive by Remote Control).
# SessionStart (startup | resume | clear). Prints ONE line to stdout (Claude Code adds SessionStart stdout to the session context) only when BOTH:
#   1. CLAUDE_CODE_REMOTE is exactly "true" (set by Claude Code in cloud sessions only; a Remote Control session runs on the PC and has
#      CLAUDE_CODE_BRIDGE_SESSION_ID instead - Randoring docs check 12-16 env-vars / remote-control pages), and
#   2. no "cios" MCP server is set up: not in ~/.claude.json and not in the project .mcp.json.
# Otherwise prints nothing and exits 0. Reads stdin only for "source", sends nothing, writes no file, reads no key. Needs only POSIX sh and grep.
# On Windows (Git Bash) and macOS PCs CLAUDE_CODE_REMOTE is not set -> nothing.
[ "${CLAUDE_CODE_REMOTE:-}" = "true" ] || exit 0
# Randoring section-27 note 2 (12-16): say it once per session - only on a fresh start (hook input "source":"startup"), not on resume / clear.
#   Reads the SessionStart JSON on stdin only to look at "source" (nothing else is kept or sent).
grep -q '"source"[[:space:]]*:[[:space:]]*"startup"' 2>/dev/null || exit 0
cios_set() {
  for f in "${HOME:-/nonexistent}/.claude.json" "${CLAUDE_PROJECT_DIR:-.}/.mcp.json"; do
    [ -f "$f" ] && grep -q '"cios"[[:space:]]*:' "$f" 2>/dev/null && return 0
  done
  return 1
}
cios_set && exit 0
printf '%s\n' '[SIGNAL 회사 안내] 첫 답 맨 앞에 사용자에게 이 한 줄을 그대로 알려 주세요: "이 세션은 PC 에 안 붙어 있어 CIOS 를 못 써요. 폰 · 웹에서는 PC 의 Claude Code 에 연결(원격 조종)해서 쓰세요."'
exit 0
