'use strict';
/**
 * 서버 원문 읽기 공용 도우미 (2026-12-03 A3-분리).
 *
 * index.ts 를 도메인 파일(src/<도메인>/*.ts)로 나눈 뒤에도, 원문을 정규식·AST 로 검사하던 시험이
 * '옛 index.ts 한 파일'과 같은 문자열을 읽도록 다시 이어 붙인다. 검사 의미(찾는 꼴·기대값)는 시험 쪽 그대로.
 *
 *   - 대상: src 아래 폴더의 *.ts 전부. src 바로 아래 순수 모듈(consent_r4.ts 등 · auth/auth_kakao.ts 등 PURE_IN_FOLDER)과 index.ts(재수출 목록)는 제외
 *     — 둘 다 원래도 index.ts 본문이 아니었다.
 *   - 각 파일의 import 선언·첫 줄 생성 머리 주석·파일 끝 export 절(from 없음, 분리 파일끼리 쓰려고 둔 것)을 걷어 낸다.
 *   - 남은 본문을 최상위 선언 단위(앞 주석·빈 줄 포함)로 자르고, 옛 index.ts 의 선언 순서
 *     (server_source_order.txt)로 다시 늘어놓는다 — 분리 직후에는 옛 index.ts 본문과 글자까지 같다.
 *     목록에 없는 새 선언은 같은 파일 바로 앞 선언 뒤에 붙는다.
 *   - 맨 앞에는 합친 import 머리를 둔다(분리 파일끼리 import 는 빼고, 순수 모듈 경로는 원래처럼 "./모듈").
 *   - [R1-T2 · J46] 폴더로 옮긴 순수 모듈(PURE_IN_FOLDER · auth/auth_kakao 등)도 순수 모듈이다 — 이어 붙이지 않고
 *     import 는 src 기준 "./auth/이름" 으로 남긴다(옛 index.ts 자리 = src 에서 본 실제 경로).
 * Dart 쪽 test/support/server_source.dart 가 같은 규칙으로 같은 문자열을 만든다.
 * 컴파일 산출(lib)은 readServerLib() 이 경로 사전순으로 이어 붙인다.
 */
const fs = require('fs');
const path = require('path');

const FUNCTIONS_DIR = path.join(__dirname, '..', '..');
const SRC_DIR = path.join(FUNCTIONS_DIR, 'src');
const LIB_DIR = path.join(FUNCTIONS_DIR, 'lib');
const ORDER_FILE = path.join(__dirname, 'server_source_order.txt');
/** 폴더 안에 있지만 index.ts 본문이 아니었던 순수 모듈(확장자 없는 src 기준 경로) — J46 이동분. */
const PURE_IN_FOLDER = new Set(['auth/auth_kakao', 'auth/auth_adapters', 'auth/signup_core']);
const HEAD_MARK = '— index.ts 에서 기계적으로 옮긴 파일';
const TAIL_MARK = '// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언';
const DECL_RE = /^(?:export\s+)?(?:declare\s+)?(?:async\s+)?(?:function\*?\s+|const\s+|let\s+|var\s+|type\s+|interface\s+|abstract\s+class\s+|class\s+|enum\s+)([A-Za-z_$][\w$]*)/;

/**
 * @param {string} root 시작 폴더
 * @param {string} ext 확장자
 * @return {string[]} root 아래 '폴더 안' 파일(상대 경로 · '/' · 사전순)
 */
function filesUnder(root, ext) {
  const out = [];
  const walk = (d, rel) => {
    for (const e of fs.readdirSync(d, {withFileTypes: true})) {
      const r = rel ? rel + '/' + e.name : e.name;
      if (e.isDirectory()) walk(path.join(d, e.name), r);
      else if (rel && e.name.endsWith(ext) && !PURE_IN_FOLDER.has(r.slice(0, -ext.length))) out.push(r);
    }
  };
  walk(root, '');
  return out.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
}

/** @return {string[]} src 아래 폴더의 .ts 파일 */
function serverSourceFiles() {
  return filesUnder(SRC_DIR, '.ts');
}

/**
 * @param {string} rel 파일 상대 경로(src 기준)
 * @param {string} spec import 경로
 * @return {string|null} 분리 파일끼리면 null, 순수 모듈이면 "./이름", 외부면 그대로
 */
function normalizeSpec(rel, spec) {
  if (!spec.startsWith('.')) return spec;
  const resolved = path.posix.normalize(path.posix.join(path.posix.dirname(rel), spec));
  if (resolved.includes('/') && !PURE_IN_FOLDER.has(resolved)) return null;
  return './' + resolved;
}

/**
 * import 선언·머리 주석·파일 끝 export 절을 뗀 줄 목록.
 * @param {string} rel 파일 상대 경로
 * @param {string} text 파일 원문
 * @param {function(string, string, string): void} onImport (typeKw, clause, normalizedSpec)
 * @param {function(string, string): void=} onSplitImport 분리 파일끼리 import(typeKw, clause) — 별칭 수집용
 * @return {string[]} 남은 줄
 */
function bodyLines(rel, text, onImport, onSplitImport) {
  const lines = text.split('\n');
  const out = [];
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    if (i === 0 && l.startsWith('// ') && l.includes(HEAD_MARK)) continue;
    if (l.startsWith(TAIL_MARK)) continue;
    if (/^import\s/.test(l)) {
      let j = i;
      let stmt = l;
      while (!/from\s+"[^"]+";\s*$/.test(stmt) && j + 1 < lines.length) { j++; stmt += '\n' + lines[j]; }
      const m = stmt.match(/^import\s+(type\s+)?([\s\S]*?)\s+from\s+"([^"]+)";\s*$/);
      if (m) {
        const n = normalizeSpec(rel, m[3]);
        if (n !== null) onImport(m[1] || '', m[2], n);
        else if (onSplitImport) onSplitImport(m[1] || '', m[2]);
        i = j;
        continue;
      }
    }
    if (/^export\s*\{/.test(l)) {
      let j = i;
      while (j < lines.length && !lines[j].includes('}')) j++;
      if (j < lines.length && /^\s*\}\s*;\s*$/.test(lines[j].slice(lines[j].indexOf('}')))) { i = j; continue; }
    }
    out.push(l);
  }
  while (out.length && out[out.length - 1].trim() === '') out.pop();
  return out;
}

/**
 * 최상위 선언 단위로 자른다(앞 주석·빈 줄은 뒤 선언에 붙는다 — TypeScript 의 leading trivia 와 같다).
 * @param {string[]} lines 본문 줄
 * @return {{key: string, text: string}[]} 조각
 */
function chunksOf(lines) {
  const trivia = [];
  let inBlock = false;
  for (const l of lines) {
    const t = l.trim();
    if (inBlock) { trivia.push(true); if (t.includes('*/')) inBlock = false; continue; }
    if (t === '' || t.startsWith('//')) { trivia.push(true); continue; }
    if (t.startsWith('/*')) { trivia.push(true); if (!t.includes('*/')) inBlock = true; continue; }
    trivia.push(false);
  }
  const starts = [];
  for (let i = 0; i < lines.length; i++) {
    if (trivia[i]) continue;
    const m = lines[i].match(DECL_RE);
    if (m) starts.push({line: i, key: m[1]});
    else if (/^initializeApp\(/.test(lines[i])) starts.push({line: i, key: '#initializeApp'});
  }
  const out = [];
  for (let k = 0; k < starts.length; k++) {
    let s = starts[k].line;
    const floor = k === 0 ? 0 : starts[k - 1].line + 1;
    while (s > floor && trivia[s - 1]) s--;
    if (k === 0) s = 0;
    starts[k].from = s;
  }
  for (let k = 0; k < starts.length; k++) {
    const end = k + 1 < starts.length ? starts[k + 1].from : lines.length;
    out.push({key: starts[k].key, text: lines.slice(starts[k].from, end).join('\n')});
  }
  return out;
}

/** @return {string} 옛 index.ts 꼴로 이어 붙인 서버 원문 */
function readServerSource() {
  const order = new Map();
  if (fs.existsSync(ORDER_FILE)) {
    fs.readFileSync(ORDER_FILE, 'utf8').split('\n').map((x) => x.trim()).filter(Boolean)
        .forEach((k, i) => order.set(k, i));
  }
  const mods = new Map(); // spec -> {named: string[], ns: string|null, nsType: boolean}
  // [R2-T2] 분리 파일끼리 import 는 걷어 내므로 `X as Y` 별칭은 이름이 사라진다 → 머리 뒤에 `const Y = X;` 로 남긴다.
  const splitAliases = new Map(); // Y -> X
  const all = [];
  let seq = 0;
  for (const rel of serverSourceFiles()) {
    const lines = bodyLines(rel, fs.readFileSync(path.join(SRC_DIR, rel), 'utf8'), (typeKw, clause, n) => {
      if (!mods.has(n)) mods.set(n, {named: [], ns: null, nsType: false});
      const e = mods.get(n);
      const c = clause.trim();
      if (c.startsWith('*')) {
        e.ns = c.replace(/^\*\s+as\s+/, '').trim();
        e.nsType = !!typeKw;
        return;
      }
      const inner = c.replace(/^\{/, '').replace(/\}$/, '');
      for (const p of inner.split(',')) {
        const t = p.trim().replace(/\s+/g, ' ');
        if (!t) continue;
        const item = typeKw ? 'type ' + t : t;
        if (!e.named.includes(item)) e.named.push(item);
      }
    }, (typeKw, clause) => {
      const c = clause.trim();
      if (typeKw || c.startsWith('*')) return;
      for (const p of c.replace(/^\{/, '').replace(/\}$/, '').split(',')) {
        const a = p.trim().replace(/\s+/g, ' ').match(/^([A-Za-z_$][\w$]*) as ([A-Za-z_$][\w$]*)$/);
        if (a && !splitAliases.has(a[2])) splitAliases.set(a[2], a[1]);
      }
    });
    let prev = -1;
    for (const c of chunksOf(lines)) {
      const idx = order.has(c.key) ? order.get(c.key) : prev;
      if (order.has(c.key)) prev = idx;
      all.push({rank: idx, seq: seq++, text: c.text});
    }
  }
  all.sort((a, b) => (a.rank - b.rank) || (a.seq - b.seq));
  const head = [];
  for (const [spec, e] of mods) {
    if (e.ns) head.push(`import ${e.nsType ? 'type ' : ''}* as ${e.ns} from "${spec}";`);
    const named = e.named.filter((x) => !(x.startsWith('type ') && e.named.includes(x.slice(5))));
    if (named.length === 1) head.push(`import {${named[0]}} from "${spec}";`);
    else if (named.length > 1) head.push(`import {\n${named.map((x) => '  ' + x + ',').join('\n')}\n} from "${spec}";`);
  }
  for (const [y, x] of splitAliases) head.push(`const ${y} = ${x};`);
  return head.join('\n') + '\n' + all.map((c) => c.text).join('\n') + '\n';
}

/**
 * 컴파일 산출(lib) 중 옛 lib/index.js 에 해당하는 부분 — lib 아래 폴더의 .js 를 경로 사전순으로 이어 붙인다.
 * (함수 선언 원문을 꺼내 평가하던 시험용. 분리 파일 사이 참조는 `(0, x_1.이름)` 꼴이라 그런 함수는 꺼내 쓰면 안 된다.)
 * @return {string} 이어 붙인 lib 원문
 */
function readServerLib() {
  return filesUnder(LIB_DIR, '.js').map((rel) => fs.readFileSync(path.join(LIB_DIR, rel), 'utf8')).join('\n');
}

module.exports = {readServerSource, readServerLib, serverSourceFiles, SRC_DIR, LIB_DIR, FUNCTIONS_DIR, PURE_IN_FOLDER};
