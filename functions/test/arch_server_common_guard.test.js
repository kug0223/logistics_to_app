'use strict';
/**
 * [A3b · 2026-12-03] 서버 공통 검사 구조 시험 — 기준선 모드.
 *
 *   판정은 전수 목록과 같은 스캐너(test/support/server_common_scan.js)를 쓴다. 기준선 = test/baselines/server_common.txt
 *   (`규칙|파일|개수`). 장치: common/guard.ts(requireAuth · authorizeBusiness · authorizeBusinessInTx) · common/kst.ts.
 *
 *   SRV-COMMON-01 새 위반 0 — 기준선에 없는 (규칙, 파일) 이 생기거나 개수가 늘면 실패.
 *   SRV-COMMON-02 낡은 기준선 0 — 개수가 줄었는데 기준선이 그대로면 실패(줄인 만큼 기준선도 줄인다 · 0 이면 행 삭제).
 *                 ③ 도메인 정리로 그 도메인 행이 모두 사라지면 그 도메인은 엄격 모드와 같다. 빈 기준선 = 전체 엄격.
 *   SRV-COMMON-03 장치가 있다 — requireAuth · authorizeBusiness · authorizeBusinessInTx · kstDayKey 등 export.
 *   SRV-COMMON-04 검사기 음성 시험 — 규칙마다 일부러 만든 위반을 잡고, 주석·srv-common-ok 표식·장치 파일은 세지 않는다.
 *
 *   SRV-COMMON-05 judgment-pending 표식(R0-T2) — 위반 줄에 `// judgment-pending: Jxx <사유>`(같은 줄 또는 바로 윗줄이
 *                 표식만 있는 주석 줄)를 달면 기준선에서 빠지고 test/baselines/judgment_pending.T2.txt(`J|규칙|파일|개수`)와
 *                 **정확히** 대조(늘어남·낡음 실패). 판정(R6) 뒤 표식·행을 지운다.
 *   SRV-COMMON-06 엄격 범위(R0-T2) — test/baselines/strict_scope.T2.txt(src 기준 경로 접두)에 든 범위에 기준선 행이 있으면 실패.
 *
 *   기준선 다시 쓰기(줄인 뒤): `A3B_WRITE_BASELINE=1 node --test test/arch_server_common_guard.test.js`
 *   — 늘어난 위반이 있으면 쓰지 않는다(늘어남은 고쳐야 할 일이지 기준선에 올릴 일이 아니다). 파일이 없을 때만 처음 생성.
 */
const test = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const scan = require('./support/server_common_scan');

const BASELINE = path.join(__dirname, 'baselines', 'server_common.txt');
const PENDING = path.join(__dirname, 'baselines', 'judgment_pending.T2.txt');
const STRICT = path.join(__dirname, 'baselines', 'strict_scope.T2.txt');
const JUDGMENT_MARK = /\/\/.*\bjudgment-pending:\s*(J\d{2})\b/;
const COMMENT_ONLY = /^\s*\/\//;

/**
 * 위반 줄에 걸린 J — 같은 줄 표식 우선 · 없으면 바로 윗줄이 주석만 있는 줄일 때 그 표식.
 * @param {string[]} raw 원문 줄
 * @param {number} line1 1부터 세는 줄
 * @return {string|null} J 번호
 */
function pendingJudgmentAt(raw, line1) {
  const i = line1 - 1;
  const same = JUDGMENT_MARK.exec(raw[i] || '');
  if (same) return same[1];
  if (i > 0 && COMMENT_ONLY.test(raw[i - 1])) {
    const up = JUDGMENT_MARK.exec(raw[i - 1]);
    if (up) return up[1];
  }
  return null;
}

/**
 * 위반을 표식 몫과 나머지로 가른다.
 * @param {{rule: string, file: string, line: number}[]} hits 위반
 * @param {function(string): string[]} rawOf 파일 → 원문 줄
 * @return {{rest: object[], pending: Map<string, number>}} 나머지 · J|규칙|파일 → 개수
 */
function splitPending(hits, rawOf) {
  const rest = [];
  const pending = new Map();
  for (const h of hits) {
    const j = pendingJudgmentAt(rawOf(h.file), h.line);
    if (!j) { rest.push(h); continue; }
    const k = `${j}|${h.rule}|${h.file}`;
    pending.set(k, (pending.get(k) || 0) + 1);
  }
  return {rest, pending};
}

/**
 * `키|개수` 줄 파일(# 주석) → 키 → 개수. 같은 키 두 번은 dups 에 모은다.
 * @param {string} file 경로
 * @param {string[]} dups 중복 모음
 * @return {Map<string, number>} 키 → 개수
 */
function readCountFile(file, dups) {
  const m = new Map();
  if (!fs.existsSync(file)) return m;
  for (const raw of fs.readFileSync(file, 'utf8').split('\n')) {
    const l = raw.trim();
    if (!l || l.startsWith('#')) continue;
    const i = l.lastIndexOf('|');
    const k = l.slice(0, i);
    if (m.has(k)) dups.push(k);
    m.set(k, Number(l.slice(i + 1)));
  }
  return m;
}

/** @return {string[]} 엄격 범위 접두 */
function readStrict() {
  if (!fs.existsSync(STRICT)) return [];
  return fs.readFileSync(STRICT, 'utf8').split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
}

const RAW_CACHE = new Map();
const rawOf = (rel) => {
  if (!RAW_CACHE.has(rel)) RAW_CACHE.set(rel, fs.readFileSync(path.join(scan.SRC_DIR, rel), 'utf8').split('\n'));
  return RAW_CACHE.get(rel);
};
const SPLIT = splitPending(scan.scanAll(), rawOf);

/** @return {Map<string, number>} 규칙|파일 → 개수 */
function readBaseline() {
  const m = new Map();
  if (!fs.existsSync(BASELINE)) return m;
  for (const raw of fs.readFileSync(BASELINE, 'utf8').split('\n')) {
    const l = raw.trim();
    if (!l || l.startsWith('#')) continue;
    const [rule, file, n] = l.split('|');
    m.set(`${rule}|${file}`, Number(n));
  }
  return m;
}

/** @return {Map<string, number>} 지금 규칙|파일 → 개수 */
function current() {
  const m = new Map();
  for (const l of scan.toBaselineLines(SPLIT.rest)) {
    const [rule, file, n] = l.split('|');
    m.set(`${rule}|${file}`, Number(n));
  }
  return m;
}

/**
 * @param {Map<string, number>} base 기준선
 * @param {Map<string, number>} now 지금
 * @return {{grown: string[], stale: string[]}} 늘어남 · 낡음
 */
function compare(base, now) {
  const grown = [];
  const stale = [];
  for (const [k, n] of now) {
    const b = base.get(k) || 0;
    if (n > b) grown.push(`${k} 기준선 ${b} → 지금 ${n}`);
  }
  for (const [k, b] of base) {
    const n = now.get(k) || 0;
    if (n < b) stale.push(`${k} 기준선 ${b} → 지금 ${n}`);
  }
  return {grown, stale};
}

const BASE = readBaseline();
const NOW = current();
const {grown, stale} = compare(BASE, NOW);

// 처음 만들 때(파일 없음)만 늘어남과 무관하게 쓴다.
if (process.env.A3B_WRITE_BASELINE === '1' && (grown.length === 0 || !fs.existsSync(BASELINE))) {
  const lines = scan.toBaselineLines(SPLIT.rest);
  const head = [
    '# A3b 서버 공통 검사 기준선 — 규칙|파일|개수 (test/arch_server_common_guard.test.js)',
    '# 줄이면 같이 줄인다 · 0 이면 행 삭제 · 늘리지 않는다. 규칙 뜻은 test/support/server_common_scan.js 머리말.',
  ];
  fs.mkdirSync(path.dirname(BASELINE), {recursive: true});
  fs.writeFileSync(BASELINE, head.concat(lines).join('\n') + '\n');
}

test('SRV-COMMON-01 새 위반 0 (기준선보다 늘지 않는다)', () => {
  assert.ok(fs.existsSync(BASELINE), '기준선 파일이 없다');
  assert.deepStrictEqual(grown, [], '새 위반 — 공통 장치(common/guard.ts · common/kst.ts)를 쓴다:\n' + grown.join('\n'));
});

test('SRV-COMMON-02 낡은 기준선 0 (줄었으면 기준선도 줄인다)', () => {
  if (process.env.A3B_WRITE_BASELINE === '1') return;
  assert.deepStrictEqual(stale, [], '위반이 줄었다 — 기준선을 줄인다(A3B_WRITE_BASELINE=1):\n' + stale.join('\n'));
});

test('SRV-COMMON-03 장치가 있다', () => {
  const g = fs.readFileSync(path.join(scan.SRC_DIR, 'common', 'guard.ts'), 'utf8');
  const k = fs.readFileSync(path.join(scan.SRC_DIR, 'common', 'kst.ts'), 'utf8');
  for (const n of ['requireAuth', 'authorizeBusiness', 'authorizeBusinessInTx', 'SrvBizPerm']) {
    assert.match(g, new RegExp(`^export \\{[\\s\\S]*\\n  ${n},`, 'm'), `guard.ts 가 ${n} 를 내보내지 않는다`);
  }
  for (const n of ['kstDayKey', 'kstDayNum', 'kstMonthKey', 'kstDayStartMs', 'kstDayRangeMs', 'parseKstDayKey',
    'kstMonthRangeMs', 'parseKstMinutes', 'kstAtMs', 'kstShiftSpanMs']) {
    assert.match(k, new RegExp(`^export \\{[\\s\\S]*\\n  ${n},`, 'm'), `kst.ts 가 ${n} 를 내보내지 않는다`);
  }
  // 기준선 행은 모두 실제 규칙·실제 파일이다(오타·지워진 파일 행 0)
  const files = new Set(scan.scanFiles());
  for (const k2 of BASE.keys()) {
    const [rule, file] = k2.split('|');
    assert.ok(scan.RULE_IDS.includes(rule), `모르는 규칙: ${k2}`);
    assert.ok(files.has(file), `없는 파일: ${k2}`);
  }
});

test('SRV-COMMON-04 검사기 음성 시험', () => {
  const bad = {
    auth_check: 'if (!request.auth) throw new HttpsError("unauthenticated", "x");',
    biz_owner: 'if (biz.ownerId === callerUid) return;',
    biz_admin_ids: 'const ok = (biz.adminIds as string[]).includes(uid);',
    biz_subadmin: 'const a = (c.subAdminBusinessIds ?? []).includes(bid);',
    biz_perm_flag: 'if (perms.canManageWage !== true) throw e;',
    biz_role: 'if (role === "SUPER_ADMIN") return;',
    kst_offset: 'const K = 9 * 60 * 60 * 1000;',
    kst_shift: 'const d = new Date(ms + KST_OFFSET_MS);',
    kst_locale: 'd.toLocaleDateString("ko-KR", {timeZone: "Asia/Seoul"});',
    ymd_build: 'const m = k.getUTCMonth() + 1;',
    day_floor: 'd.setUTCHours(0, 0, 0, 0);',
    ymd_regex: 'if (!/^\\d{4}-\\d{2}$/.test(ym)) return;',
  };
  assert.deepStrictEqual(Object.keys(bad).sort(), [...scan.RULE_IDS].sort(), '규칙마다 음성 시험 한 줄');
  for (const [rule, line] of Object.entries(bad)) {
    const hits = scan.scanText('x/y.ts', `function f() {\n  ${line}\n}\n`).map((h) => h.rule);
    assert.ok(hits.includes(rule), `${rule} 를 못 잡았다: ${line}`);
    // 주석 안 · 표식이 있으면 세지 않는다
    assert.ok(!scan.scanText('x/y.ts', `// ${line}\n/* ${line} */\n`).some((h) => h.rule === rule), `${rule} 주석을 셌다`);
    assert.ok(!scan.scanText('x/y.ts', `// srv-common-ok: 시험\n${line}\n`).some((h) => h.rule === rule), `${rule} 표식을 무시했다`);
  }
  // 쓰기(배정 필드 arrayUnion)·속성 이름(권한 플래그 쓰기)은 위반이 아니다
  assert.deepStrictEqual(scan.scanText('x/y.ts', 'tx.update(ref, {subAdminBusinessIds: FieldValue.arrayUnion(bid)});\n' +
    'const p = {canManageTo: true, canManageWage: false};\n'), []);
  // 장치 파일은 세지 않는다
  assert.ok(!scan.scanFiles().includes('common/guard.ts') && !scan.scanFiles().includes('common/kst.ts') &&
    !scan.scanFiles().includes('kst_core.ts'));
  // 비교기: 늘어남·낡음을 실제로 가른다
  const b = new Map([['auth_check|a.ts', 2], ['kst_shift|b.ts', 1]]);
  const r = compare(b, new Map([['auth_check|a.ts', 3], ['biz_role|c.ts', 1]]));
  assert.deepStrictEqual(r.grown, ['auth_check|a.ts 기준선 2 → 지금 3', 'biz_role|c.ts 기준선 0 → 지금 1']);
  assert.deepStrictEqual(r.stale, ['kst_shift|b.ts 기준선 1 → 지금 0']);
});

test('SRV-COMMON-05 judgment-pending 표식 == judgment_pending.T2.txt (늘어남·낡음 0)', () => {
  assert.ok(fs.existsSync(PENDING), '표식 목록 파일이 없다');
  const dups = [];
  const listed = readCountFile(PENDING, dups);
  assert.deepStrictEqual(dups, [], '표식 목록 중복 행');
  for (const k of listed.keys()) {
    const [j, rule, file] = k.split('|');
    assert.match(j, /^J\d{2}$/, `J 번호 꼴: ${k}`);
    assert.ok(scan.RULE_IDS.includes(rule), `모르는 규칙: ${k}`);
    assert.ok(scan.scanFiles().includes(file), `없는 파일: ${k}`);
  }
  const r = compare(listed, SPLIT.pending);
  assert.deepStrictEqual(r.grown, [], '목록에 없는 judgment-pending 표식(또는 개수 늘어남) — 목록에 J|규칙|파일|개수 로 올린다:\n' +
    r.grown.join('\n'));
  assert.deepStrictEqual(r.stale, [], '목록에 남았지만 표식이 줄거나 사라졌다 — 목록을 줄인다:\n' + r.stale.join('\n'));
});

test('SRV-COMMON-06 엄격 범위에 기준선 행 0', () => {
  assert.ok(fs.existsSync(STRICT), '엄격 범위 파일이 없다');
  const scopes = readStrict();
  for (const s of scopes) assert.ok(fs.existsSync(path.join(scan.SRC_DIR, s)), `엄격 범위 ${s} 가 없다`);
  const hits = [];
  for (const k of BASE.keys()) {
    const file = k.split('|')[1];
    for (const s of scopes) if (file.startsWith(s)) hits.push(`${k} (엄격 범위 ${s})`);
  }
  assert.deepStrictEqual(hits, [], '엄격 범위에 기준선 행이 생겼다 — 고치거나 판정 대기면 judgment-pending 표식');
});

test('SRV-COMMON-07 표식 장치 자체 시험', () => {
  const raw = [
    'a(); // judgment-pending: J01 사유',
    '// judgment-pending: J03',
    'b();',
    'c(); // judgment-pending: J04',
    'd();',
    "const s = 'judgment-pending: J05';",
  ];
  assert.strictEqual(pendingJudgmentAt(raw, 1), 'J01');
  assert.strictEqual(pendingJudgmentAt(raw, 3), 'J03');
  assert.strictEqual(pendingJudgmentAt(raw, 5), null, '윗줄 끝 표식은 다음 줄로 번지지 않는다');
  assert.strictEqual(pendingJudgmentAt(raw, 6), null, '문자열 안은 표식 아님');
  const hits = [{rule: 'biz_role', file: 'f.ts', line: 1}, {rule: 'biz_role', file: 'f.ts', line: 3},
    {rule: 'auth_check', file: 'f.ts', line: 5}];
  const r = splitPending(hits, () => raw);
  assert.deepStrictEqual([...r.pending.entries()].sort(), [['J01|biz_role|f.ts', 1], ['J03|biz_role|f.ts', 1]]);
  assert.deepStrictEqual(r.rest.map((h) => h.line), [5]);
});
