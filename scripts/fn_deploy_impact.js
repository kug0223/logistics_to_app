#!/usr/bin/env node
/**
 * [A3a 2026-12-03] 바뀐 서버 파일 → 다시 배포할 함수 목록 + 돌릴 서버 시험 목록.
 *
 *   기준: functions/src 의 import 그래프(도메인 파일 분리 구조). 바뀐 파일을 (전이적으로) import 하는 파일의
 *   export 만 영향으로 본다 — 파일 단위라 과대 추정(안전한 쪽)이다. 줄 단위로 좁히지 않는다.
 *   전체로 보는 경우(정직 표기): 빌드·의존성 설정(package*.json · tsconfig*.json · bundle.build.js) 변경,
 *   common/firebase.ts · common/callable.ts 처럼 거의 모든 파일이 닿는 공통 파일 변경은 계산 결과 자체가 전체에 가깝다.
 *
 *   사용:
 *     node scripts/fn_deploy_impact.js --write-manifest <out.json>            현재 상태 기준점 저장(sha256 목록)
 *     node scripts/fn_deploy_impact.js --base <manifest.json> [--json <out>]   기준점 대비 바뀐 파일로 계산
 *     node scripts/fn_deploy_impact.js --base-dir <옛 functions 디렉터리>       옛 사본(src 포함)과 비교
 *     node scripts/fn_deploy_impact.js --changed src/wage/payroll.ts,src/common/time.ts
 *     옵션: --functions-dir <dir>(기본 <repo>/functions) · --quiet
 *   종료코드: 0 = 계산됨(영향 0 포함) · 2 = 입력 오류
 *
 *   시험 선택: functions/test/*.js 를 읽어
 *     WHOLE = 원문 전체를 읽는 시험(test/support/server_source · auth_kakao_index_harness · lib/index.js require ·
 *             src 디렉터리 순회) → src 가 하나라도 바뀌면 항상 포함
 *     FILE  = 특정 루트 모듈(lib/<x>.js · src/<x>.ts)만 읽는 시험 → 그 파일이 영향 범위에 들면 포함
 *     NONE  = 서버 원문을 읽지 않는 시험(rules·firebase.json 등) → 설정 파일이 바뀔 때만 포함
 *     focus = 선택된 시험 중 영향 함수 이름을 직접 언급하는 것(먼저 돌릴 순서 힌트일 뿐 · 축소 근거 아님)
 */
'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const GLOBAL_FILES = ['package.json', 'package-lock.json', 'tsconfig.json', 'tsconfig.dev.json', 'bundle.build.js'];

function parseArgs(argv) {
  const a = {};
  for (let i = 0; i < argv.length; i++) {
    const m = /^--([^=]+)(?:=(.*))?$/.exec(argv[i]);
    if (!m) continue;
    if (m[2] !== undefined) a[m[1]] = m[2];
    else if (argv[i + 1] && !argv[i + 1].startsWith('--')) a[m[1]] = argv[++i];
    else a[m[1]] = true;
  }
  return a;
}

const sha = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const posix = (p) => p.split(path.sep).join('/');

/** functions 디렉터리의 추적 대상 파일(src/**.ts + 전체 영향 설정) → {rel: sha256} */
function snapshot(fnDir) {
  const out = {};
  const walk = (d) => {
    for (const e of fs.readdirSync(d, {withFileTypes: true})) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name.endsWith('.ts')) out[posix(path.relative(fnDir, p))] = sha(fs.readFileSync(p));
    }
  };
  walk(path.join(fnDir, 'src'));
  for (const g of GLOBAL_FILES) {
    const p = path.join(fnDir, g);
    if (fs.existsSync(p)) out[g] = sha(fs.readFileSync(p));
  }
  return out;
}

function diffSnap(base, cur) {
  const changed = [];
  for (const k of new Set([...Object.keys(base), ...Object.keys(cur)])) if (base[k] !== cur[k]) changed.push(k);
  return changed.sort();
}

const IMPORT_RE = /(?:\bfrom\s*|\bimport\s*\(\s*|\brequire\s*\(\s*|^\s*import\s+)["'](\.{1,2}\/[^"']+)["']/gm;

/** src import 그래프: file(rel 'src/..ts') → Set(import 한 rel) · 역방향 · index.ts export 표 */
function buildGraph(fnDir) {
  const srcDir = path.join(fnDir, 'src');
  const files = Object.keys(snapshot(fnDir)).filter((f) => f.startsWith('src/'));
  const imports = new Map(); const importers = new Map();
  for (const f of files) { imports.set(f, new Set()); importers.set(f, new Set()); }
  const resolve = (from, spec) => {
    const base = posix(path.normalize(path.join(path.dirname(from), spec))).replace(/\.js$/, '');
    for (const c of [base + '.ts', base + '/index.ts']) if (imports.has(c)) return c;
    return null;
  };
  for (const f of files) {
    const s = fs.readFileSync(path.join(fnDir, f), 'utf8');
    IMPORT_RE.lastIndex = 0; let m;
    while ((m = IMPORT_RE.exec(s))) {
      const r = resolve(f, m[1]);
      if (!r) throw new Error(`${f}: import ${m[1]} 를 src 안에서 찾지 못함`);
      imports.get(f).add(r); importers.get(r).add(f);
    }
  }
  // index.ts 재수출: export { a, b } from "./dom/file";
  const exportsOf = new Map(); // name → file
  const idx = fs.readFileSync(path.join(srcDir, 'index.ts'), 'utf8');
  const EX = /export\s*\{([^}]*)\}\s*from\s*["'](\.[^"']+)["']/g; let m;
  while ((m = EX.exec(idx))) {
    const file = resolve('src/index.ts', m[2]);
    for (const raw of m[1].split(',')) {
      const nm = raw.trim().replace(/^type\s+/, '');
      if (!nm) continue;
      const alias = nm.split(/\s+as\s+/).pop().trim();
      exportsOf.set(alias, file);
    }
  }
  if (/export\s+(const|function|async|class|let)\b/.test(idx)) throw new Error('index.ts 에 재수출 아닌 export 가 있다 — 이 도구 전제(A3-SRV-01) 위반');
  return {files, imports, importers, exportsOf};
}

/** 바뀐 rel 목록 → 영향 파일 집합(역방향 전이 폐포) */
function closure(graph, changedSrc) {
  const seen = new Set(); const st = [...changedSrc.filter((f) => graph.importers.has(f))];
  while (st.length) {
    const f = st.pop();
    if (seen.has(f)) continue;
    seen.add(f);
    for (const g of graph.importers.get(f) || []) st.push(g);
  }
  return seen;
}

/** functions/test 시험 분류 */
function classifyTests(fnDir) {
  const tdir = path.join(fnDir, 'test');
  const out = [];
  for (const e of fs.readdirSync(tdir)) {
    if (!e.endsWith('.test.js')) continue;
    const s = fs.readFileSync(path.join(tdir, e), 'utf8');
    const whole = /support\/server_source|auth_kakao_index_harness|['"]lib['"]\s*,\s*['"]index\.js['"]|lib\/index(\.js)?['"]|['"]src['"]\s*\)|src\/index\.ts|readdirSync\([^)]*src/.test(s);
    const files = new Set();
    let m; const R1 = /['"]lib['"]\s*,\s*['"]([a-z0-9_]+)\.js['"]|lib\/([a-z0-9_]+)(?:\.js)?['"]/g;
    while ((m = R1.exec(s))) files.add(`src/${m[1] || m[2]}.ts`);
    const R2 = /['"]src['"]\s*,\s*['"]([a-z0-9_/]+)\.ts['"]|src\/([a-z0-9_/]+)\.ts/g;
    while ((m = R2.exec(s))) files.add(`src/${m[1] || m[2]}.ts`);
    files.delete('src/index.ts');
    out.push({test: 'test/' + e, kind: whole ? 'WHOLE' : files.size ? 'FILE' : 'NONE', files: [...files].sort(), text: s});
  }
  return out.sort((a, b) => a.test.localeCompare(b.test));
}

function compute(fnDir, changed, baseExportNames) {
  const graph = buildGraph(fnDir);
  const allNames = [...graph.exportsOf.keys()].sort();
  const indexChanged = changed.includes('src/index.ts');
  let added = []; let removed = [];
  if (indexChanged && baseExportNames) {
    const b = new Set(baseExportNames);
    added = allNames.filter((n) => !b.has(n));
    removed = baseExportNames.filter((n) => !graph.exportsOf.has(n)).sort();
  }
  const globalChanged = changed.filter((f) => GLOBAL_FILES.includes(f));
  const srcChanged = changed.filter((f) => f.startsWith('src/'));
  const removedSrc = srcChanged.filter((f) => !graph.imports.has(f));
  const aff = closure(graph, srcChanged);
  let names;
  let reason;
  if (globalChanged.length) { names = allNames; reason = '빌드·의존성 설정 변경 → 전체: ' + globalChanged.join(', '); } else if (indexChanged && !baseExportNames) {
    names = allNames; reason = 'src/index.ts 변경 · 옛 export 목록 없음(--base-dir 아님) → 추가/삭제를 알 수 없어 전체';
  } else {
    names = allNames.filter((n) => aff.has(graph.exportsOf.get(n)) || added.includes(n));
    reason = `src 변경 ${srcChanged.length} 파일 → import 폐포 ${aff.size} 파일`;
  }
  const isAll = names.length === allNames.length && allNames.length > 0;
  const tests = classifyTests(fnDir);
  const anyChange = changed.length > 0;
  const selected = tests.filter((t) => (globalChanged.length && anyChange) ||
    (t.kind === 'WHOLE' && srcChanged.length) || (t.kind === 'FILE' && t.files.some((f) => aff.has(f) || srcChanged.includes(f))));
  const nameRes = names.length && !isAll ? names.map((n) => new RegExp('\\b' + n + '\\b')) : [];
  const focus = selected.filter((t) => nameRes.some((r) => r.test(t.text))).map((t) => t.test);
  const commonTouched = srcChanged.filter((f) => f.startsWith('src/common/'));
  return {
    changed, globalChanged, srcChanged, removedSrc, reason, addedExports: added, removedExports: removed,
    affectedFiles: [...aff].sort(),
    functions: names, totalFunctions: allNames.length, isAll,
    commonTouched,
    tests: {selected: selected.map((t) => t.test), focus,
      counts: {all: tests.length, WHOLE: tests.filter((t) => t.kind === 'WHOLE').length,
        FILE: tests.filter((t) => t.kind === 'FILE').length, NONE: tests.filter((t) => t.kind === 'NONE').length}},
    deployCmd: !names.length ? null : isAll ? 'firebase deploy --only functions' :
      'firebase deploy --only ' + names.map((n) => 'functions:' + n).join(','),
  };
}

module.exports = {snapshot, diffSnap, buildGraph, closure, classifyTests, compute, GLOBAL_FILES};

if (require.main === module) {
  const a = parseArgs(process.argv.slice(2));
  const fnDir = path.resolve(a['functions-dir'] || path.join(__dirname, '..', 'functions'));
  if (a['write-manifest']) {
    const snap = snapshot(fnDir);
    const exportsList = [...buildGraph(fnDir).exportsOf.keys()].sort();
    fs.writeFileSync(a['write-manifest'], JSON.stringify({createdAt: new Date().toISOString(), files: snap, exports: exportsList}, null, 1));
    console.log(`기준점 저장: ${Object.keys(snap).length} 파일 → ${a['write-manifest']}`);
    process.exit(0);
  }
  let changed;
  const cur = snapshot(fnDir);
  if (a.changed) changed = String(a.changed).split(',').map((s) => s.trim()).filter(Boolean);
  else if (a.base) changed = diffSnap(JSON.parse(fs.readFileSync(a.base, 'utf8')).files, cur);
  else if (a['base-dir']) changed = diffSnap(snapshot(path.resolve(a['base-dir'])), cur);
  else { console.error('--base <manifest> | --base-dir <dir> | --changed <list> 중 하나가 필요하다'); process.exit(2); }
  let baseNames;
  if (a['base-dir']) baseNames = [...buildGraph(path.resolve(a['base-dir'])).exportsOf.keys()];
  else if (a.base) baseNames = JSON.parse(fs.readFileSync(a.base, 'utf8')).exports;
  const r = compute(fnDir, changed, baseNames);
  if (a.json) fs.writeFileSync(a.json, JSON.stringify(r, null, 1));
  if (!a.quiet) {
    console.log(`바뀐 파일 ${r.changed.length}: ${r.changed.join(' ') || '(없음)'}`);
    if (r.removedSrc.length) console.log(`  ! 지워진 src: ${r.removedSrc.join(' ')} (그 파일을 import 하던 파일은 함께 바뀌었어야 한다)`);
    console.log(`근거: ${r.reason}`);
    if (r.addedExports.length) console.log('  새 함수: ' + r.addedExports.join(' '));
    if (r.removedExports.length) console.log('  ! 사라진 함수(배포 때 CLI 가 삭제 여부를 묻는다): ' + r.removedExports.join(' '));
    if (r.commonTouched.length) console.log(`  ! common 변경 ${r.commonTouched.join(' ')} — 영향이 넓다(아래 수 그대로).`);
    console.log(`다시 배포할 함수: ${r.isAll ? '전체 ' : ''}${r.functions.length} / ${r.totalFunctions}`);
    if (!r.isAll) for (const n of r.functions) console.log('  ' + n);
    console.log(`돌릴 서버 시험: ${r.tests.selected.length} / ${r.tests.counts.all} (원문 전체를 읽는 시험 ${r.tests.counts.WHOLE} 은 src 변경 시 항상 포함)`);
    if (r.tests.focus.length) console.log(`  먼저 돌릴 것(이름 언급): ${r.tests.focus.join(' ')}`);
    console.log(r.deployCmd ? `배포 명령: ${r.deployCmd}` : '배포할 함수 없음');
  }
}
