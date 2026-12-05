'use strict';
/**
 * [A3b · 2026-12-03] 서버 공통 검사 꼴 스캐너 — 전수 목록(A3b_inventory)과 구조 시험(arch_server_common_guard)이
 * 같은 판정을 쓴다.
 *
 *   대상: functions/src 아래 *.ts 전부(루트 순수 모듈 포함). 제외: 장치 파일(common/guard.ts · common/kst.ts · kst_core.ts) · index.ts(재수출만).
 *   [R5-T2] kst_core.ts = 루트 순수 모듈용 KST 원시 계산(common 을 가져오면 도메인 순환) — common/kst.ts 와 같은 값(r5t2_guard_equivalence).
 *   줄 단위 · 주석은 지우고(문자열은 남김) 판다. 같은 줄 또는 바로 윗줄에 `// srv-common-ok: <사유>` 가 있으면 그 줄은 세지 않는다.
 *
 *   규칙(한 줄이 여러 규칙에 걸리면 규칙마다 1):
 *     auth_check     손으로 쓴 인증 확인(`if (!request.auth)` · `if (!request.auth?.uid)` · `x = req.auth?.uid;` 다음 줄 검사)
 *                    → requireAuth(request)
 *     biz_owner      ownerId 직접 비교            ┐
 *     biz_admin_ids  adminIds.includes(…)         │
 *     biz_subadmin   배정 필드(subAdminBusinessIds·subAdminOf) 직접 includes/비교 │ → authorizeBusiness(uid, bid, {perm})
 *     biz_perm_flag  members 권한 플래그 직접 읽기 비교 │
 *     biz_role       역할 문자열 직접 비교(SUPER_ADMIN·BUSINESS_ADMIN·USER) ┘
 *     kst_offset     KST 오프셋 숫자 식(9*60*60*1000 · 9*3600*1000 · (h+9)%24)
 *     kst_shift      KST 상수로 시각 이동(+/− KST_OFFSET_MS 등)
 *     kst_locale     toLocale…String(…Asia/Seoul…)
 *     ymd_build      날짜 키 손 조립(getUTCMonth()+1 · toISOString().slice(0,10|7))
 *     day_floor      손 자정(setUTCHours(0,0,0,0))
 *     ymd_regex      YYYY-MM(-DD) 손 정규식
 *                    → common/kst.ts (kstDayKey · kstMidnightMs · parseKstDayKey · kstMonthRange …)
 */
const fs = require('fs');
const path = require('path');

const SRC_DIR = path.join(__dirname, '..', '..', 'src');
const EXEMPT_FILES = new Set(['index.ts', 'common/guard.ts', 'common/kst.ts', 'kst_core.ts']);
const OK_MARK = /\/\/\s*srv-common-ok:\s*\S/;

const RULES = [
  ['auth_check', /if\s*\(\s*!\s*(?:request|req)\.auth(?:\?\.uid)?\s*\)|=\s*(?:request|req)\.auth\?\.uid\s*;/],
  ['biz_owner', /\bownerId\b["'\]]*\s*[!=]==?(?!>)|[!=]==?\s*[\w?.!\[\]"']*\bownerId\b/],
  ['biz_admin_ids', /\badminIds\b[^;]*?\.includes\(/],
  ['biz_subadmin', /\b(?:subAdminBusinessIds|subAdminOf)\b[^;]*?(?:\.includes\(|[!=]==)|[!=]==\s*[\w?.!\[\]"']*\bsubAdminOf\b/,
    /arrayUnion|arrayRemove|\.where\(/],
  ['biz_perm_flag', /(?:\.|\[["'])(?:canManage(?:To|Wage|Workers|Contract)|canCancelTransfer)\b(?:["']\])?\s*(?:[!=]==?|\)|&&|\|\||\?(?!\.))|!\s*[\w?.]*\.(?:canManage(?:To|Wage|Workers|Contract)|canCancelTransfer)\b/],
  ['biz_role', /["'](?:SUPER_ADMIN|BUSINESS_ADMIN|USER)["']\s*[!=]==|[!=]==\s*["'](?:SUPER_ADMIN|BUSINESS_ADMIN|USER)["']/],
  ['kst_offset', /\b9\s*\*\s*60\s*\*\s*60\s*\*\s*1000\b|\b9\s*\*\s*3600\s*\*\s*1000\b|\b9\s*\*\s*3600\b|\b32_?400_?000\b|\+\s*9\s*\)\s*%\s*24/],
  ['kst_shift', /[+\-]\s*(?:SRV_|APPROVE_|_)?KST(?:_OFFSET)?(?:_MS|_S|_OFF)?(?:_[A-Z]{1,4})?\b(?![_\w])|[+\-]\s*kstOffsetMs\b/],
  ['kst_locale', /toLocale(?:Date|Time)?String\([^)]*Asia\/Seoul/],
  ['ymd_build', /getUTCMonth\(\)\s*\+\s*1|toISOString\(\)\.(?:slice|substring|substr)\(\s*0\s*,\s*(?:10|7)\s*\)/],
  ['day_floor', /setUTCHours\(\s*0\s*,\s*0\s*,\s*0\s*,\s*0\s*\)/],
  ['ymd_regex', /\\d\{4\}-/],
];
const RULE_IDS = RULES.map((r) => r[0]);
const RULE_GROUP = {
  auth_check: 'auth',
  biz_owner: 'biz', biz_admin_ids: 'biz', biz_subadmin: 'biz', biz_perm_flag: 'biz', biz_role: 'biz',
  kst_offset: 'kst', kst_shift: 'kst', kst_locale: 'kst', ymd_build: 'kst', day_floor: 'kst', ymd_regex: 'kst',
};

/**
 * 주석을 공백으로 지운다(줄 수·열 위치 유지). 문자열·템플릿은 남긴다.
 * @param {string} text 원문
 * @return {string} 주석을 지운 원문
 */
function maskComments(text) {
  let out = '';
  let i = 0;
  const n = text.length;
  let mode = 'code'; // code | line | block | sq | dq | tpl
  while (i < n) {
    const c = text[i];
    const d = text[i + 1];
    if (mode === 'code') {
      if (c === '/' && d === '/') { mode = 'line'; out += '  '; i += 2; continue; }
      if (c === '/' && d === '*') { mode = 'block'; out += '  '; i += 2; continue; }
      if (c === '"') mode = 'dq'; else if (c === '\'') mode = 'sq'; else if (c === '`') mode = 'tpl';
      out += c; i++; continue;
    }
    if (mode === 'line') {
      if (c === '\n') { mode = 'code'; out += c; } else out += ' ';
      i++; continue;
    }
    if (mode === 'block') {
      if (c === '*' && d === '/') { mode = 'code'; out += '  '; i += 2; continue; }
      out += c === '\n' ? '\n' : ' '; i++; continue;
    }
    // 문자열
    if (c === '\\') { out += c + (d === undefined ? '' : d); i += 2; continue; }
    if ((mode === 'dq' && c === '"') || (mode === 'sq' && c === '\'') || (mode === 'tpl' && c === '`')) mode = 'code';
    else if ((mode === 'dq' || mode === 'sq') && c === '\n') mode = 'code';
    out += c; i++;
  }
  return out;
}

/** @return {string[]} src 기준 상대 경로('/') — 대상 .ts 전부(사전순) */
function scanFiles(root = SRC_DIR) {
  const out = [];
  const walk = (d, rel) => {
    for (const e of fs.readdirSync(d, {withFileTypes: true})) {
      const r = rel ? rel + '/' + e.name : e.name;
      if (e.isDirectory()) walk(path.join(d, e.name), r);
      else if (e.name.endsWith('.ts') && !e.name.endsWith('.d.ts')) out.push(r);
    }
  };
  walk(root, '');
  return out.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0)).filter((r) => !EXEMPT_FILES.has(r));
}

/**
 * 한 파일 원문의 위반 줄.
 * @param {string} rel 상대 경로
 * @param {string} text 원문
 * @return {{rule: string, file: string, line: number, text: string}[]} 위반
 */
function scanText(rel, text) {
  const raw = text.split('\n');
  const masked = maskComments(text).split('\n');
  const hits = [];
  for (let i = 0; i < masked.length; i++) {
    const l = masked[i];
    if (!l.trim()) continue;
    if (OK_MARK.test(raw[i]) || (i > 0 && OK_MARK.test(raw[i - 1]))) continue;
    for (const [rule, re, notRe] of RULES) {
      if (re.test(l) && !(notRe && notRe.test(l))) hits.push({rule, file: rel, line: i + 1, text: raw[i].trim()});
    }
  }
  return hits;
}

/**
 * src 전체 스캔.
 * @param {string} [root] src 폴더
 * @return {{rule: string, file: string, line: number, text: string}[]} 위반
 */
function scanAll(root = SRC_DIR) {
  const all = [];
  for (const rel of scanFiles(root)) all.push(...scanText(rel, fs.readFileSync(path.join(root, rel), 'utf8')));
  return all;
}

/**
 * 규칙|파일|개수 (사전순) — 기준선 형식.
 * @param {{rule: string, file: string}[]} hits 위반
 * @return {string[]} 줄
 */
function toBaselineLines(hits) {
  const m = new Map();
  for (const h of hits) {
    const k = `${h.rule}|${h.file}`;
    m.set(k, (m.get(k) || 0) + 1);
  }
  return [...m.entries()].map(([k, v]) => `${k}|${v}`).sort((a, b) => {
    const [ra, fa] = a.split('|'); const [rb, fb] = b.split('|');
    const ia = RULE_IDS.indexOf(ra); const ib = RULE_IDS.indexOf(rb);
    return ia - ib || (fa < fb ? -1 : fa > fb ? 1 : 0);
  });
}

module.exports = {RULES, RULE_IDS, RULE_GROUP, EXEMPT_FILES, SRC_DIR, maskComments, scanFiles, scanText, scanAll,
  toBaselineLines};
