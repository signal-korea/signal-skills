#!/usr/bin/env node
// signal-skills 공개 저장소 — 올리기 전 자동 검사(로컬 pre-push · GitHub Actions 공용).
// 커밋 하나의 파일(git 개체에서 직접 읽음 — 작업 폴더 줄바꿈과 무관)과 범위 안 커밋의 작성자 · 메시지를 본다.
//
//   node prepublish-scan.mjs --repo <dir> --commit <sha> [--range <base>..<head> | --range <head>]
//
// 환경 변수
//   SCAN_NAMES            직원 이름 목록(줄마다 하나 · 로컬 전용 — 운영 DB 에서 실행 때만 읽어 넘김 · 저장 금지)
//   SCAN_NAME_HASHES      이름 HMAC 목록(줄마다 64자 16진수 · CI 비밀값) + SCAN_NAME_HMAC_KEY(CI 비밀값)
//   SCAN_EXTRA_TERMS      회사 내부 고유 낱말(폴더 · 서버 별칭 · 포트 등 · 줄마다 하나 · CI 비밀값 — 공개 파일에 적지 않으려고)
//   SCAN_REQUIRE_NAMES=1  이름 목록 · 내부 낱말 목록이 없으면 실패(fail closed — 포크 PR 처럼 비밀값이 안 오는 경우)
//   APPROVED_TREE_SHA256  승인된 플러그인 묶음 해시(treeSha256) 목록(쉼표 · 공백 구분 · 저장소 변수)
//   SCAN_REQUIRE_TREE=1   승인 목록이 없거나 지금 묶음 해시가 목록에 없으면 실패
//
// 출력은 분류 · 경로:줄 · 종류만 — 찾은 값(비밀값 · 이름)은 찍지 않는다. 종료 0 = 통과 · 1 = 걸림 · 2 = 사용 오류.
import { spawnSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';

export const PLUGIN_DIR = 'plugins/signal-company';
const ALLOWED_EXACT = new Set([
  '.claude-plugin/marketplace.json',
  '.gitattributes',
  // CI 파일 — 직원 PC 가 읽지 않는 자리. ★ release.cjs verify 는 지금 이 셋도 '검사 범위 밖'으로 멈춘다(도구 허용 목록 고침 필요 · 보고됨)
  '.github/workflows/prepublish-scan.yml',
  '.github/scripts/prepublish-scan.mjs',
  '.github/CODEOWNERS',
]);
const ALLOWED_EMAILS = new Set(['noreply@signalkorea.com', 'noreply@github.com']);
// 공개해도 되는 주소(문서 §7: CIOS 주소 · API 경로만 드러남)
const ALLOWED_URL = [/^https:\/\/os\.signalkorea\.com\/api\/(personal-cc\/[A-Za-z0-9/_-]*|mcp\/personal)$/u];

// 비밀값 꼴 — 실제 값처럼 생긴 것만(정규식 원문 · 자리표시는 안 걸리게 문자 수를 요구)
const SECRET_RULES = [
  ['개인 키 블록', /-----BEGIN [A-Z ]*PRIVATE KEY-----/u],
  ['AWS 접근 키', /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/u],
  ['GitHub 토큰', /\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,})\b/u],
  ['Anthropic 키', /\bsk-ant-[A-Za-z0-9_-]{20,}/u],
  ['OpenAI 꼴 키', /\bsk-(?:proj-)?[A-Za-z0-9_-]{32,}/u],
  ['Slack 토큰', /\bxox[abposr]-[A-Za-z0-9-]{10,}/u],
  ['Google API 키', /\bAIza[0-9A-Za-z_-]{35}\b/u],
  ['CIOS 개인 열쇠', /\bpcc_[A-Za-z0-9_-]{16,}/u],
  ['OTel 열쇠', /\botel_[A-Za-z0-9_-]{16,}/u],
  ['JWT', /\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\./u],
  ['Bearer 값', /\bBearer\s+[A-Za-z0-9._~+/-]{20,}/u],
  ['DB 접속 문자열', /\b(?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis):\/\/[^\s:/@]+:[^\s@]+@/iu],
  ['비밀값 대입', /\b(?:password|passwd|pwd|secret|client_secret|api[_-]?key|access[_-]?token|auth[_-]?token)\b\s*[:=]\s*["']?(?![$<{(])[^\s"'`,;]{8,}/iu],
];
// 내부 주소 · 경로 · 식별자
const INTERNAL_RULES = [
  ['사설 IP', /\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|127\.\d{1,3}|169\.254|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}(?:\.\d{1,3})?\b/u],
  ['내부 호스트', /\b[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.(?:local|lan|internal|intranet|corp|home\.arpa)\b/iu],
  ['로컬 호스트', /\blocal[h]ost(?::\d+)?\b/iu],   // [h] · [_] · [3] = 이 파일 자기 자신이 걸리지 않게
  ['회사 내부 도메인', /\b(?!os\.)[A-Za-z0-9-]+\.signalkorea\.com\b/iu],
  ['Windows 드라이브 경로', /(?<![A-Za-z0-9])[A-Za-z]:[\\/][A-Za-z0-9 _.~-]/u],
  ['UNC 경로', /\\\\[A-Za-z0-9._-]+\\[A-Za-z0-9.$_-]+/u],
  ['사용자 폴더 절대 경로', /(?:^|[\s"'`(])\/(?:Users|home)\/[A-Za-z0-9._-]+/u],
  ['설정 파일 · 접속 변수', /(?<![A-Za-z0-9_$\\])\.env(?:\.[a-z]+)?\b|DATABASE[_]URL/iu],
  // 회사 내부 폴더 · 서버 별칭 · 포트 같은 고유 낱말은 이 공개 파일에 적지 않는다 → SCAN_EXTRA_TERMS(비밀값 · 줄마다 하나)로 받는다
  ['UUID(조직 · 계정 식별자)', /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/iu],
];
const URL_RULE = /\bhttps?:\/\/[^\s"'`<>)\]]+/gu;
const EMAIL_RULE = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/gu;

// ── 이름 ─────────────────────────────────────────────
export const normName = (s) => String(s).normalize('NFC').trim().replace(/\s+/gu, ' ').toLowerCase();
export const hmacName = (key, s) => crypto.createHmac('sha256', key).update(normName(s), 'utf8').digest('hex');
/** 글 한 줄에서 이름 후보(한글 2~5자 연속 조각 · 영문 단어 1~3개 묶음) — HMAC 대조용 */
function nameCandidates(line) {
  const out = new Set();
  for (const m of line.normalize('NFC').matchAll(/[가-힣]+/gu)) {
    const r = m[0];
    for (let n = 2; n <= 5; n += 1) for (let i = 0; i + n <= r.length; i += 1) out.add(r.slice(i, i + n));
  }
  const words = line.normalize('NFC').match(/[A-Za-z]+/gu) ?? [];
  for (let n = 1; n <= 3; n += 1) for (let i = 0; i + n <= words.length; i += 1) out.add(words.slice(i, i + n).join(' '));
  return out;
}
export function makeNameMatcher(env = process.env) {
  const raw = (env.SCAN_NAMES ?? '').split(/\r?\n/u).map(normName).filter((x) => x.length >= 2);
  if (raw.length) return { count: raw.length, mode: 'raw', find: (line) => { const l = normName(line); return raw.findIndex((n) => l.includes(n)); } };
  const hashes = (env.SCAN_NAME_HASHES ?? '').split(/[\s,]+/u).map((x) => x.trim().toLowerCase()).filter((x) => /^[0-9a-f]{64}$/u.test(x));
  const key = env.SCAN_NAME_HMAC_KEY ?? '';
  if (hashes.length && key) {
    const idx = new Map(hashes.map((h, i) => [h, i]));
    return { count: hashes.length, mode: 'hmac', find: (line) => { for (const c of nameCandidates(line)) { const i = idx.get(hmacName(key, c)); if (i !== undefined) return i; } return -1; } };
  }
  return { count: 0, mode: 'none', find: () => -1 };
}

// ── 플러그인 묶음 해시(release-core 묶음해시와 같은 계산 — 줄바꿈 LF · 경로 순 'sha256  경로\n' 의 sha256) ──
const sha256 = (b) => crypto.createHash('sha256').update(b).digest('hex');
const toLF = (b) => Buffer.from(Buffer.from(b).toString('latin1').replace(/\r\n/gu, '\n'), 'latin1');
export function treeSha256(files) {
  const list = files.map((f) => ({ path: f.path, sha256: sha256(toLF(f.bytes)) })).sort((a, b) => (a.path < b.path ? -1 : 1));
  return sha256(Buffer.from(list.map((f) => `${f.sha256}  ${f.path}\n`).join(''), 'utf8'));
}

// ── git 읽기(읽기 전용) ───────────────────────────────
function git(repo, args, enc = 'utf8') {
  const r = spawnSync('git', ['-C', repo, ...args], { encoding: enc === 'buffer' ? undefined : enc, maxBuffer: 64 * 1024 * 1024, windowsHide: true });
  if (r.status !== 0) throw new Error(`git ${args[0]} 실패: ${String(r.stderr ?? '').trim().slice(0, 200)}`);
  return r.stdout;
}
function listTree(repo, commit) {
  const out = git(repo, ['ls-tree', '-r', '-z', '--full-tree', commit]);
  return out.split('\0').filter(Boolean).map((e) => { const [meta, p] = e.split('\t'); const [mode, type, oid] = meta.split(' '); return { mode, type, oid, path: p }; });
}

// ── 검사 ─────────────────────────────────────────────
const extraTerms = (env = process.env) => (env.SCAN_EXTRA_TERMS ?? '').split(/\r?\n/u).map((x) => x.trim().toLowerCase()).filter((x) => x.length >= 3);
let EXTRA = extraTerms();
export function scanText(where, text, names, findings) {
  const lines = text.split(/\r?\n/u);
  lines.forEach((line, i) => {
    const at = `${where}:${i + 1}`;
    const low = line.toLowerCase();
    const t = EXTRA.findIndex((x) => low.includes(x));
    if (t >= 0) findings.push(['내부 주소/경로', at, `내부 낱말 목록 #${t + 1}`]);
    for (const [kind, re] of SECRET_RULES) if (re.test(line)) findings.push(['비밀값', at, kind]);
    for (const [kind, re] of INTERNAL_RULES) if (re.test(line)) findings.push(['내부 주소/경로', at, kind]);
    for (const m of line.matchAll(URL_RULE)) {
      const u = m[0].replace(/[.,;:]+$/u, '');
      if (!ALLOWED_URL.some((re) => re.test(u))) findings.push(['내부 주소/경로', at, `허용 목록 밖 주소(${(() => { try { return new URL(u).host; } catch { return '?'; } })()})`]);
    }
    for (const m of line.matchAll(EMAIL_RULE)) if (!ALLOWED_EMAILS.has(m[0].toLowerCase())) findings.push(['메일 주소', at, '허용 목록 밖 메일']);
    const n = names.find(line);
    if (n >= 0) findings.push(['직원 이름', at, `이름 목록 #${n + 1}`]);
  });
}

export function scan({ repo, commit, range, env = process.env }) {
  const findings = [];
  const names = makeNameMatcher(env);
  EXTRA = extraTerms(env);
  if (env.SCAN_REQUIRE_NAMES === '1' && !EXTRA.length) findings.push(['설정', '-', '내부 낱말 목록(SCAN_EXTRA_TERMS)이 없습니다 — fail closed']);
  if (env.SCAN_REQUIRE_NAMES === '1' && names.count === 0) findings.push(['설정', '-', '직원 이름 목록이 없습니다(SCAN_NAMES 또는 SCAN_NAME_HASHES+KEY) — fail closed']);
  const head = git(repo, ['rev-parse', '--verify', `${commit}^{commit}`]).trim();
  const entries = listTree(repo, head);
  const pluginFiles = [];
  for (const e of entries) {
    if (!ALLOWED_EXACT.has(e.path) && !e.path.startsWith(`${PLUGIN_DIR}/`)) findings.push(['범위 밖 파일', e.path, '공개 저장소에 둘 수 없는 자리']);
    if (e.mode === '120000') { findings.push(['링크', e.path, '심볼릭 링크 금지']); continue; }
    if (e.type !== 'blob') { findings.push(['범위 밖 파일', e.path, `${e.type} 금지(서브모듈 등)`]); continue; }
    names.find(e.path) >= 0 && findings.push(['직원 이름', e.path, '파일 경로에 이름']);
    const bytes = git(repo, ['cat-file', 'blob', e.oid], 'buffer');
    if (bytes.includes(0)) { findings.push(['바이너리', e.path, 'NUL 바이트 — 글 파일만']); continue; }
    if (e.path.startsWith(`${PLUGIN_DIR}/`)) pluginFiles.push({ path: e.path.slice(PLUGIN_DIR.length + 1), bytes });
    scanText(e.path, bytes.toString('utf8'), names, findings);
  }
  // 범위 안 커밋의 작성자 · 커미터 · 메시지
  const rangeArg = range ?? head;
  const log = git(repo, ['log', '--format=%H%x00%an%x00%ae%x00%cn%x00%ce%x00%B%x1e', rangeArg]);
  let commits = 0;
  for (const rec of log.split('\x1e').map((x) => x.replace(/^\n/u, '')).filter(Boolean)) {
    const [h, an, ae, cn, ce, body] = rec.split('\0');
    commits += 1;
    const at = `커밋 ${h.slice(0, 12)}`;
    for (const e of [ae, ce]) if (!ALLOWED_EMAILS.has(String(e).toLowerCase())) findings.push(['메일 주소', at, '작성자/커미터 메일이 허용 목록 밖']);
    for (const n of [an, cn]) if (names.find(n) >= 0) findings.push(['직원 이름', at, '작성자/커미터 이름']);
    scanText(`${at} 메시지`, String(body ?? ''), names, findings);
  }
  const tree = pluginFiles.length ? treeSha256(pluginFiles) : null;
  const approved = (env.APPROVED_TREE_SHA256 ?? '').split(/[\s,]+/u).map((x) => x.trim().toLowerCase()).filter((x) => /^[0-9a-f]{64}$/u.test(x));
  if (env.SCAN_REQUIRE_TREE === '1') {
    if (!approved.length) findings.push(['묶음 해시', '-', '승인 목록(APPROVED_TREE_SHA256)이 비어 있습니다 — fail closed']);
    else if (!tree || !approved.includes(tree)) findings.push(['묶음 해시', PLUGIN_DIR, '플러그인 묶음 해시가 승인 목록에 없습니다(27절 · Fable 통과 판만)']);
  }
  return { ok: findings.length === 0, findings, head, files: entries.length, commits, tree, names: { count: names.count, mode: names.mode } };
}

function parseArgs(argv) {
  const o = {};
  for (let i = 0; i < argv.length; i += 2) {
    const k = argv[i]; const v = argv[i + 1];
    if (!['--repo', '--commit', '--range'].includes(k) || v === undefined) throw new Error(`인자 오류: ${k ?? ''}`);
    o[k.slice(2)] = v;
  }
  if (!o.repo || !o.commit) throw new Error('--repo · --commit 필요');
  return o;
}

export function main(argv = process.argv.slice(2)) {
  let o;
  try { o = parseArgs(argv); } catch (e) { console.error(`사용 오류: ${e.message}`); return 2; }
  let r;
  try { r = scan(o); } catch (e) { console.error(`검사 실패(멈춤): ${e.message}`); return 1; }
  console.log(`대상 ${r.head.slice(0, 12)} · 파일 ${r.files} · 커밋 ${r.commits} · 이름 목록 ${r.names.count}건(${r.names.mode}) · 내부 낱말 ${EXTRA.length}건 · treeSha256 ${r.tree ?? '(플러그인 없음)'}`);
  for (const [cat, at, kind] of r.findings) console.error(`걸림 [${cat}] ${at} — ${kind}`);
  console.log(r.ok ? 'OK prepublish-scan 통과' : `멈춤: ${r.findings.length}건`);
  return r.ok ? 0 : 1;
}

const isMain = (() => { try { return fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } })();
if (isMain) process.exitCode = main();
