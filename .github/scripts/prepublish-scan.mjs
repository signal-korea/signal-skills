#!/usr/bin/env node
// signal-skills — pre-publish scan (local pre-push and GitHub Actions share this file).
// Reads one commit straight from git objects (never checks out or runs PR code) plus the authors / messages of the commits in range.
//
//   node prepublish-scan.mjs --repo <dir> --commit <sha> [--range <base>..<head> | --range <head>]
//                            [--approved-ref <ref>]   read .github/approved-trees.txt from this ref (the protected main), not from the PR
//                            [--pr-base <sha>]        PR mode: a PR that touches .github/ must touch nothing else
//
// Environment
//   SCAN_NAMES / SCAN_NAME_HASHES + SCAN_NAME_HMAC_KEY   staff-name list (local pre-push only — CI does not hold names)
//   SCAN_REQUIRE_NAMES=1      fail when no name list is given
//   SCAN_EXTRA_TERMS          private term list (one per line — kept out of this public file)
//   SCAN_REQUIRE_TERMS=1      fail when the private term list is empty (fail closed — e.g. a missing secret)
//   SCAN_REQUIRE_TREE=1       the plugin tree hash + catalog hash pair must be listed in the approved file
//   APPROVED_TREE_SHA256 + SCAN_ALLOW_ENV_APPROVED=1     bootstrap only: tree hash list from an env value when the approved file is not on the ref yet
//
// Output = category · path:line · kind only — matched values are never printed. Exit 0 = pass · 1 = blocked · 2 = usage error.
import { spawnSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';

export const PLUGIN_DIR = 'plugins/signal-company';
export const CATALOG = '.claude-plugin/marketplace.json';
export const APPROVED_FILE = '.github/approved-trees.txt';
const ALLOWED_EXACT = new Set([
  CATALOG,
  '.gitattributes',
  // CI files — not read by staff PCs
  '.github/workflows/prepublish-scan.yml',
  '.github/scripts/prepublish-scan.mjs',
  '.github/CODEOWNERS',
  APPROVED_FILE,
]);
const ALLOWED_EMAILS = new Set(['noreply@signalkorea.com', 'noreply@github.com',
  // GitHub private no-reply addresses of the two org accounts (web squash merges use the account email)
  // built from parts so this file itself carries no address text (the scan reads its own source)
  ...['336337297+signalbjy-afk', '320864660+signalyb'].map((u) => u + '@' + 'users.noreply.github.com')]);
const ALLOWED_URL = [
  /^https:\/\/os\.signalkorea\.com\/api\/(personal-cc\/[A-Za-z0-9/_-]*|mcp\/personal)$/u,
  // gpt-room-handoff (0.1.3 · Fable 12-03 ①): the ChatGPT room address check written in the skill — the room path itself,
  // and the exact PowerShell regex text the skill writes for that check. Nothing else on that domain.
  /^https:\/\/chatgpt\.com\/[A-Za-z0-9/_.%-]*$/u,
  /^https:\/\/chatgpt\\\.com\/\[A-Za-z0-9\/_\.%-$/u,   // the scanner's address rule stops at ']' — this is that cut piece of the regex text
];
// catalog fixed values — the plugin must come from this same commit (relative path), never from another repository
const CATALOG_NAME = 'signal-skills';
const PLUGIN_NAME = 'signal-company';
const PLUGIN_SOURCE = `./${PLUGIN_DIR}`;

const SECRET_RULES = [
  ['private key block', /-----BEGIN [A-Z ]*PRIVATE KEY-----/u],
  ['AWS access key', /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/u],
  ['GitHub token', /\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,})\b/u],
  ['Anthropic key', /\bsk-ant-[A-Za-z0-9_-]{20,}/u],
  ['OpenAI-like key', /\bsk-(?:proj-)?[A-Za-z0-9_-]{32,}/u],
  ['Slack token', /\bxox[abposr]-[A-Za-z0-9-]{10,}/u],
  ['Google API key', /\bAIza[0-9A-Za-z_-]{35}\b/u],
  ['personal key', /\bpcc_[A-Za-z0-9_-]{16,}/u],
  ['OTel key', /\botel_[A-Za-z0-9_-]{16,}/u],
  ['JWT', /\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\./u],
  ['Bearer value', /\bBearer\s+[A-Za-z0-9._~+/-]{20,}/u],
  ['DB connection string', /\b(?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis):\/\/[^\s:/@]+:[^\s@]+@/iu],
  ['secret assignment', /\b(?:password|passwd|pwd|secret|client_secret|api[_-]?key|access[_-]?token|auth[_-]?token)\b\s*[:=]\s*["']?(?![$<{(])[^\s"'`,;]{8,}/iu],
];
const INTERNAL_RULES = [
  ['private IP', /\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|127\.\d{1,3}|169\.254|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}(?:\.\d{1,3})?\b/u],
  ['internal host', /\b[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.(?:local|lan|internal|intranet|corp|home\.arpa)\b/iu],
  ['loopback host', /\blocal[h]ost(?::\d+)?\b/iu],   // [h] keeps this file from matching itself
  ['company sub-domain', /\b(?!os\.)[A-Za-z0-9-]+\.signalkorea\.com\b/iu],
  ['Windows drive path', /(?<![A-Za-z0-9])[A-Za-z]:[\\/][A-Za-z0-9 _.~-]/u],
  ['UNC path', /\\\\[A-Za-z0-9._-]+\\[A-Za-z0-9.$_-]+/u],
  ['user folder path', /(?:^|[\s"'`(])\/(?:Users|home)\/[A-Za-z0-9._-]+/u],
  ['env file / connection variable', /(?<![A-Za-z0-9_$\\])\.env(?:\.[a-z]+)?\b|DATABASE[_]URL/iu],
  ['UUID', /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/iu],
];
// invisible / direction-changing characters: every Unicode format control (category Cf \u2014 zero-width, bidi controls incl. U+061C and
// U+206A-206F, soft hyphen, word joiner, BOM inside text, tag characters). Only a BOM at the very start of a file is tolerated.
const INVISIBLE = /\p{Cf}/u;
const URL_RULE = /\bhttps?:\/\/[^\s"'`<>)\]]+/gu;
const EMAIL_RULE = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/gu;

// ── names ─────────────────────────────────────────────
export const normName = (s) => String(s).normalize('NFC').trim().replace(/\s+/gu, ' ').toLowerCase();
export const hmacName = (key, s) => crypto.createHmac('sha256', key).update(normName(s), 'utf8').digest('hex');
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

// ── hashes (same as the release tool: LF line ends · 'sha256  path\n' lines sorted by path) ──
const sha256 = (b) => crypto.createHash('sha256').update(b).digest('hex');
const toLF = (b) => Buffer.from(Buffer.from(b).toString('latin1').replace(/\r\n/gu, '\n'), 'latin1');
export const fileSha256 = (b) => sha256(toLF(b));
export function treeSha256(files) {
  const list = files.map((f) => ({ path: f.path, sha256: sha256(toLF(f.bytes)) })).sort((a, b) => (a.path < b.path ? -1 : 1));
  return sha256(Buffer.from(list.map((f) => `${f.sha256}  ${f.path}\n`).join(''), 'utf8'));
}

/** Approved file: lines '<treeSha256> <catalogSha256>' (hex · optional '# note' after) · '#' comment lines · blank lines. Anything else = error. */
export function parseApproved(text) {
  const pairs = []; const errors = [];
  String(text).split(/\r?\n/u).forEach((line, i) => {
    const t = line.replace(/\s+#.*$/u, '').trim();
    if (!t || t.startsWith('#')) return;
    const m = /^([0-9a-f]{64})\s+([0-9a-f]{64})$/u.exec(t);
    if (!m) { errors.push(i + 1); return; }
    pairs.push({ tree: m[1], catalog: m[2] });
  });
  return { pairs, errors };
}

/** Catalog fixed values (pure) — returns problem list. */
export function catalogProblems(text) {
  let j;
  try { j = JSON.parse(String(text).replace(/^\uFEFF/u, '')); } catch { return ['catalog is not JSON']; }
  const out = [];
  if (!j || typeof j !== 'object' || Array.isArray(j)) return ['catalog is not an object'];
  for (const k of Object.keys(j)) if (!['name', 'owner', 'description', 'plugins'].includes(k)) out.push(`catalog key not allowed: ${k}`);
  if (j.name !== CATALOG_NAME) out.push('catalog name changed');
  if (!Array.isArray(j.plugins) || j.plugins.length !== 1) { out.push('catalog must list exactly one plugin'); return out; }
  const p = j.plugins[0] ?? {};
  for (const k of Object.keys(p)) if (!['name', 'description', 'source'].includes(k)) out.push(`plugin entry key not allowed: ${k}`);
  if (p.name !== PLUGIN_NAME) out.push('plugin name changed');
  if (p.source !== PLUGIN_SOURCE) out.push('plugin source must be the relative path in this same commit (another repository / URL / object source is not allowed)');
  return out;
}

// ── git (read only) ───────────────────────────────────
function git(repo, args, enc = 'utf8', allowFail = false) {
  const r = spawnSync('git', ['-C', repo, ...args], { encoding: enc === 'buffer' ? undefined : enc, maxBuffer: 64 * 1024 * 1024, windowsHide: true });
  if (r.status !== 0) { if (allowFail) return null; throw new Error(`git ${args[0]} failed: ${String(r.stderr ?? '').trim().slice(0, 200)}`); }
  return r.stdout;
}
function listTree(repo, commit) {
  const out = git(repo, ['ls-tree', '-r', '-z', '--full-tree', commit]);
  return out.split('\0').filter(Boolean).map((e) => { const [meta, p] = e.split('\t'); const [mode, type, oid] = meta.split(' '); return { mode, type, oid, path: p }; });
}
const changedPaths = (repo, a, b) => String(git(repo, ['diff', '--name-only', '-z', '--no-renames', a, b]) ?? '').split('\0').filter(Boolean);
const isCi = (p) => p.startsWith('.github/');
/** .github changes must stand alone (pure) */
export const mixesCi = (paths) => paths.some(isCi) && paths.some((p) => !isCi(p));

// ── scan ──────────────────────────────────────────────
const extraTerms = (env = process.env) => (env.SCAN_EXTRA_TERMS ?? '').split(/\r?\n/u).map((x) => x.trim().toLowerCase()).filter((x) => x.length >= 3);
let EXTRA = extraTerms();
export function scanText(where, text, names, findings) {
  const lines = text.split(/\r?\n/u);
  lines.forEach((line, i) => {
    const at = `${where}:${i + 1}`;
    const low = line.toLowerCase();
    const t = EXTRA.findIndex((x) => low.includes(x));
    if (t >= 0) findings.push(['internal', at, `private term #${t + 1}`]);
    if (INVISIBLE.test(i === 0 && !where.includes(' message') ? line.replace(/^\uFEFF/u, '') : line)) findings.push(['invisible character', at, 'zero-width / bidi / soft hyphen']);
    for (const [kind, re] of SECRET_RULES) if (re.test(line)) findings.push(['secret', at, kind]);
    for (const [kind, re] of INTERNAL_RULES) if (re.test(line)) findings.push(['internal', at, kind]);
    for (const m of line.matchAll(URL_RULE)) {
      const u = m[0].replace(/[.,;:]+$/u, '');
      if (!ALLOWED_URL.some((re) => re.test(u))) findings.push(['internal', at, `address not on allow list (${(() => { try { return new URL(u).host; } catch { return '?'; } })()})`]);
    }
    for (const m of line.matchAll(EMAIL_RULE)) if (!ALLOWED_EMAILS.has(m[0].toLowerCase())) findings.push(['email', at, 'email not on allow list']);
    const n = names.find(line);
    if (n >= 0) findings.push(['staff name', at, `name list #${n + 1}`]);
  });
}

function approvedList({ repo, approvedRef, head, env }) {
  const ref = approvedRef ?? head;
  const text = git(repo, ['show', `${ref}:${APPROVED_FILE}`], 'utf8', true);
  if (text !== null) return { from: 'file', ...parseApproved(text) };
  if (env.SCAN_ALLOW_ENV_APPROVED === '1') {
    const trees = (env.APPROVED_TREE_SHA256 ?? '').split(/[\s,]+/u).map((x) => x.trim().toLowerCase()).filter((x) => /^[0-9a-f]{64}$/u.test(x));
    return { from: 'env(bootstrap)', pairs: trees.map((tree) => ({ tree, catalog: null })), errors: [] };
  }
  return { from: 'none', pairs: [], errors: [] };
}

export function scan({ repo, commit, range, approvedRef, prBase, env = process.env }) {
  const findings = [];
  const names = makeNameMatcher(env);
  EXTRA = extraTerms(env);
  if (env.SCAN_REQUIRE_TERMS === '1' && !EXTRA.length) findings.push(['config', '-', 'private term list (SCAN_EXTRA_TERMS) is empty — fail closed']);
  if (env.SCAN_REQUIRE_NAMES === '1' && names.count === 0) findings.push(['config', '-', 'staff name list is empty — fail closed']);
  const head = git(repo, ['rev-parse', '--verify', `${commit}^{commit}`]).trim();
  const entries = listTree(repo, head);
  const pluginFiles = [];
  let catalogBytes = null;
  for (const e of entries) {
    if (!ALLOWED_EXACT.has(e.path) && !e.path.startsWith(`${PLUGIN_DIR}/`)) findings.push(['out of scope', e.path, 'path not allowed in this repository']);
    if (e.mode === '120000') { findings.push(['link', e.path, 'symbolic link not allowed']); continue; }
    if (e.type !== 'blob') { findings.push(['out of scope', e.path, `${e.type} not allowed`]); continue; }
    if (names.find(e.path) >= 0) findings.push(['staff name', e.path, 'name in path']);
    const bytes = git(repo, ['cat-file', 'blob', e.oid], 'buffer');
    if (bytes.includes(0)) { findings.push(['binary', e.path, 'NUL byte — text files only']); continue; }
    if (e.path.startsWith(`${PLUGIN_DIR}/`)) pluginFiles.push({ path: e.path.slice(PLUGIN_DIR.length + 1), bytes });
    if (e.path === CATALOG) catalogBytes = bytes;
    scanText(e.path, bytes.toString('utf8'), names, findings);
  }
  // catalog fixed values (A1)
  if (!catalogBytes) findings.push(['catalog', CATALOG, 'catalog missing']);
  else for (const p of catalogProblems(catalogBytes.toString('utf8'))) findings.push(['catalog', CATALOG, p]);
  const catalog = catalogBytes ? fileSha256(catalogBytes) : null;
  // commits in range: author / committer / message · per-commit .github isolation (vs first parent)
  const rangeArg = range ?? head;
  const log = git(repo, ['log', '--format=%H%x00%P%x00%an%x00%ae%x00%cn%x00%ce%x00%B%x1e', rangeArg]);
  let commits = 0;
  for (const rec of log.split('\x1e').map((x) => x.replace(/^\n/u, '')).filter(Boolean)) {
    const [h, parents, an, ae, cn, ce, body] = rec.split('\0');
    commits += 1;
    const at = `commit ${h.slice(0, 12)}`;
    for (const e of [ae, ce]) if (!ALLOWED_EMAILS.has(String(e).toLowerCase())) findings.push(['email', at, 'author/committer email not on allow list']);
    for (const n of [an, cn]) if (names.find(n) >= 0) findings.push(['staff name', at, 'author/committer name']);
    scanText(`${at} message`, String(body ?? ''), names, findings);
    const first = String(parents ?? '').split(' ').filter(Boolean)[0];
    const paths = first ? changedPaths(repo, first, h) : String(git(repo, ['ls-tree', '-r', '-z', '--name-only', h]) ?? '').split('\0').filter(Boolean);
    if (mixesCi(paths)) findings.push(['ci isolation', at, '.github/ changes must be in a commit (and PR) of their own']);
  }
  // PR-level .github isolation (A4)
  if (prBase) {
    const mb = git(repo, ['merge-base', prBase, head]).trim();
    if (mixesCi(changedPaths(repo, mb, head))) findings.push(['ci isolation', 'PR', 'a PR that changes .github/ must change nothing else']);
  }
  const tree = pluginFiles.length ? treeSha256(pluginFiles) : null;
  const approved = approvedList({ repo, approvedRef, head, env });
  for (const ln of approved.errors) findings.push(['approved list', `${APPROVED_FILE}:${ln}`, 'line is not "<treeSha256> <catalogSha256>"']);
  if (env.SCAN_REQUIRE_TREE === '1') {
    if (!approved.pairs.length) findings.push(['approved list', '-', 'approved list is empty or missing — fail closed']);
    else if (!tree || !approved.pairs.some((p) => p.tree === tree && (p.catalog === null || p.catalog === catalog))) findings.push(['approved list', PLUGIN_DIR, 'plugin tree hash + catalog hash pair is not approved']);
  }
  return { ok: findings.length === 0, findings, head, files: entries.length, commits, tree, catalog, approvedFrom: approved.from, names: { count: names.count, mode: names.mode } };
}

function parseArgs(argv) {
  const o = {};
  const keys = { '--repo': 'repo', '--commit': 'commit', '--range': 'range', '--approved-ref': 'approvedRef', '--pr-base': 'prBase' };
  for (let i = 0; i < argv.length; i += 2) {
    const k = argv[i]; const v = argv[i + 1];
    if (!keys[k] || v === undefined || v === '') throw new Error(`bad argument: ${k ?? ''}`);
    o[keys[k]] = v;
  }
  if (!o.repo || !o.commit) throw new Error('--repo and --commit are required');
  return o;
}

export function main(argv = process.argv.slice(2), env = process.env) {
  let o;
  try { o = parseArgs(argv); } catch (e) { console.error(`usage error: ${e.message}`); return 2; }
  let r;
  try { r = scan({ ...o, env }); } catch (e) { console.error(`scan failed (blocked): ${e.message}`); return 1; }
  console.log(`target ${r.head.slice(0, 12)} · files ${r.files} · commits ${r.commits} · names ${r.names.count}(${r.names.mode}) · private terms ${EXTRA.length} · approved list ${r.approvedFrom} · tree ${r.tree ?? '(no plugin)'} · catalog ${r.catalog ?? '-'}`);
  for (const [cat, at, kind] of r.findings) console.error(`blocked [${cat}] ${at} — ${kind}`);
  console.log(r.ok ? 'OK prepublish-scan passed' : `blocked: ${r.findings.length}`);
  return r.ok ? 0 : 1;
}

const isMain = (() => { try { return fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } })();
if (isMain) process.exitCode = main();
