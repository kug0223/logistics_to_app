'use strict';
/**
 * [A3-분리 · 2026-12-03] 서버 구조 시험 — index.ts 도메인 분리 뒤 옛 꼴 재발 방지.
 *
 *   A3-SRV-01 src/index.ts 는 재수출(export {…} from "./도메인/파일")만 둔다 — 로직·선언·import 0.
 *   A3-SRV-02 src 파일 사이 import 순환 0 (파일 단위).
 *   A3-SRV-03 도메인(폴더) 사이 import 순환 0 · common 은 도메인 폴더를 import 하지 않는다.
 *   A3-SRV-04 src 파일 하나가 3,000줄을 넘지 않는다(넘으면 역할별로 나눈다).
 *   A3-SRV-05 검사기 자체 음성 시험 — 위 판정이 일부러 만든 위반을 실제로 잡는다.
 */
const test = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const ts = require('typescript');

const SRC = path.join(__dirname, '..', 'src');
const MAX_LINES = 3000;

/** @return {Map<string,string>} src 기준 상대 경로('/') → 원문 */
function readSrcFiles() {
  const out = new Map();
  const walk = (d, rel) => {
    for (const e of fs.readdirSync(d, {withFileTypes: true})) {
      const r = rel ? rel + '/' + e.name : e.name;
      if (e.isDirectory()) walk(path.join(d, e.name), r);
      else if (e.name.endsWith('.ts')) out.set(r, fs.readFileSync(path.join(d, e.name), 'utf8'));
    }
  };
  walk(SRC, '');
  return out;
}

/**
 * index.ts 위반 목록.
 * @param {string} text index.ts 원문
 * @return {string[]} 위반
 */
function indexViolations(text) {
  const sf = ts.createSourceFile('index.ts', text, ts.ScriptTarget.ES2022, true, ts.ScriptKind.TS);
  const bad = [];
  for (const st of sf.statements) {
    const line = sf.getLineAndCharacterOfPosition(st.getStart(sf)).line + 1;
    const ok = ts.isExportDeclaration(st) && st.moduleSpecifier && ts.isStringLiteral(st.moduleSpecifier) &&
      /^\.\/[a-z_]+\/[a-z_]+$/.test(st.moduleSpecifier.text) && !st.isTypeOnly &&
      st.exportClause && ts.isNamedExports(st.exportClause);
    if (!ok) bad.push(`index.ts:${line} ${ts.SyntaxKind[st.kind]} ${st.getText(sf).slice(0, 60)}`);
  }
  return bad;
}

/**
 * 파일 간 import 간선(값·타입 import, export … from 모두).
 * @param {Map<string,string>} files 상대 경로 → 원문
 * @return {Map<string,Set<string>>} 간선
 */
function importEdges(files) {
  const edges = new Map();
  for (const [rel, text] of files) {
    const sf = ts.createSourceFile(rel, text, ts.ScriptTarget.ES2022, true, ts.ScriptKind.TS);
    const set = new Set();
    for (const st of sf.statements) {
      const spec = (ts.isImportDeclaration(st) || ts.isExportDeclaration(st)) && st.moduleSpecifier &&
        ts.isStringLiteral(st.moduleSpecifier) ? st.moduleSpecifier.text : null;
      if (!spec || !spec.startsWith('.')) continue;
      const target = path.posix.normalize(path.posix.join(path.posix.dirname(rel), spec)) + '.ts';
      set.add(target);
    }
    edges.set(rel, set);
  }
  return edges;
}

/**
 * 강연결요소 중 순환(크기 2 이상 또는 자기 간선).
 * @param {string[]} nodes 노드
 * @param {Map<string,Set<string>>} edges 간선
 * @return {string[][]} 순환 묶음
 */
function cycles(nodes, edges) {
  let idx = 0;
  const st = []; const on = new Set(); const I = new Map(); const L = new Map(); const out = [];
  const strong = (v) => {
    I.set(v, idx); L.set(v, idx); idx++; st.push(v); on.add(v);
    for (const w of edges.get(v) || []) {
      if (!I.has(w)) { strong(w); L.set(v, Math.min(L.get(v), L.get(w))); } else if (on.has(w)) L.set(v, Math.min(L.get(v), I.get(w)));
    }
    if (L.get(v) === I.get(v)) {
      const c = []; let w;
      do { w = st.pop(); on.delete(w); c.push(w); } while (w !== v);
      if (c.length > 1 || (edges.get(v) || new Set()).has(v)) out.push(c.sort());
    }
  };
  for (const v of nodes) if (!I.has(v)) strong(v);
  return out;
}

/** @param {string} rel 상대 경로 @return {string} 도메인(폴더) 이름 · 루트 순수 모듈은 '(root)' */
const domainOf = (rel) => (rel.includes('/') ? rel.split('/')[0] : '(root)');

/**
 * 도메인 단위 간선과 common 규칙 위반.
 * @param {Map<string,Set<string>>} edges 파일 간선
 * @return {{dedges: Map<string,Set<string>>, commonBad: string[]}} 결과
 */
function domainEdges(edges) {
  const dedges = new Map(); const commonBad = [];
  for (const [f, tos] of edges) {
    if (f === 'index.ts') continue;
    const d = domainOf(f);
    if (!dedges.has(d)) dedges.set(d, new Set());
    for (const t of tos) {
      const d2 = domainOf(t);
      if (d2 !== d) dedges.get(d).add(d2);
      if (d === 'common' && d2 !== 'common' && d2 !== '(root)') commonBad.push(`${f} → ${t}`);
    }
  }
  return {dedges, commonBad};
}

const FILES = readSrcFiles();

test('A3-SRV-01 src/index.ts 는 도메인 파일 재수출만 둔다', () => {
  assert.ok(FILES.has('index.ts'), 'src/index.ts 가 없다');
  const bad = indexViolations(FILES.get('index.ts'));
  assert.deepStrictEqual(bad, [], 'index.ts 에 재수출 밖의 문장이 있다 — 도메인 파일로 옮긴다:\n' + bad.join('\n'));
});

test('A3-SRV-02 src 파일 사이 import 순환이 없다', () => {
  const edges = importEdges(FILES);
  for (const [f, tos] of edges) for (const t of tos) assert.ok(FILES.has(t), `${f} 가 없는 파일을 import 한다: ${t}`);
  const c = cycles([...FILES.keys()], edges);
  assert.deepStrictEqual(c, [], '파일 import 순환:\n' + c.map((x) => x.join(' ↔ ')).join('\n'));
});

test('A3-SRV-03 도메인 사이 import 순환이 없고 common 은 도메인을 import 하지 않는다', () => {
  const {dedges, commonBad} = domainEdges(importEdges(FILES));
  assert.deepStrictEqual(commonBad, [], 'common 이 도메인 폴더를 import 한다:\n' + commonBad.join('\n'));
  const c = cycles([...dedges.keys()], dedges);
  assert.deepStrictEqual(c, [], '도메인 import 순환:\n' + c.map((x) => x.join(' ↔ ')).join('\n'));
});

test('A3-SRV-04 src 파일 하나가 3,000줄을 넘지 않는다', () => {
  const big = [...FILES].map(([f, t]) => [f, t.split('\n').length]).filter(([, n]) => n > MAX_LINES);
  assert.deepStrictEqual(big, [], '3,000줄 초과 — 역할별 하위 파일로 나눈다:\n' + big.map((x) => x.join(' ')).join('\n'));
});

test('A3-SRV-05 검사기 음성 시험 — 일부러 만든 위반을 잡는다', () => {
  // index.ts 에 로직·선언·import 가 들어오면 잡는다
  assert.strictEqual(indexViolations('export {a} from "./posting/x";\n').length, 0);
  assert.ok(indexViolations('export {a} from "./posting/x";\nconst x = 1;\n').length === 1);
  assert.ok(indexViolations('import {db} from "./common/firebase";\n').length === 1);
  assert.ok(indexViolations('export const f = onCall({}, () => 1);\n').length === 1);
  assert.ok(indexViolations('initializeApp();\n').length === 1);
  // 파일 순환 · 도메인 순환 · common → 도메인
  const fake = new Map([
    ['a/x.ts', 'import {y} from "../b/y";\n'],
    ['b/y.ts', 'import {x} from "../a/x";\n'],
    ['common/z.ts', 'import {w} from "../a/w";\n'],
    ['a/w.ts', 'export const w = 1;\n'],
  ]);
  const e = importEdges(fake);
  assert.strictEqual(cycles([...fake.keys()], e).length, 1);
  const {dedges, commonBad} = domainEdges(e);
  assert.strictEqual(commonBad.length, 1);
  assert.strictEqual(cycles([...dedges.keys()], dedges).length, 1);
  // 도메인 순환만 있고 파일 순환은 없는 경우도 잡는다
  const fake2 = new Map([
    ['a/x.ts', 'import {y} from "../b/y";\n'],
    ['b/y.ts', 'export const y = 1;\n'],
    ['b/q.ts', 'import {w} from "../a/w";\n'],
    ['a/w.ts', 'export const w = 1;\n'],
  ]);
  const e2 = importEdges(fake2);
  assert.strictEqual(cycles([...fake2.keys()], e2).length, 0);
  const d2 = domainEdges(e2).dedges;
  assert.strictEqual(cycles([...d2.keys()], d2).length, 1);
});
