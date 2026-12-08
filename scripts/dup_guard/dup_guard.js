'use strict';
/**
 * [DUP1 · 대표 12-08 "공용함수화시켰는데 왜 자꾸 또 생기고 또 생기고"]
 * 앱(lib) + 서버(functions/src) 전체 복사 탐지기 — 개념별 가드가 모르는 '새 개념'의 사본도 잡는다.
 *
 * 방식: 줄을 정규화(주석·공백 제거, 문자열→S, 숫자→N)한 뒤 연속 W줄 창을 비교한다.
 *       두 파일 이상에 같은 창이 있으면 그 파일 묶음(file-set)의 사본 창 수를 센다.
 * 기준선: baseline.json = 지금 있는 사본(정리 대상 목록) — file-set 별 정확한 창 수.
 *   - 새 file-set 이 생기거나 수가 늘면 FAIL → 공용 함수/위젯으로 빼서 쓴다.
 *   - 수가 줄면(정리됨) FAIL → `node scripts/dup_guard/dup_guard.js --update` 로 기준선을 낮춘다.
 *   - --update 는 줄이기만 한다. 늘리기는 baseline.json 을 손으로 고치고 reasons 에 이유를 적어야 한다.
 */
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..', '..');
const BASELINE = path.join(__dirname, 'baseline.json');
const W = 6; // 정규화 뒤 연속 줄 수
const MIN_CHARS = 20 * W; // 너무 짧은 창(닫는 괄호·짧은 대입 묶음)은 제외
const SCOPES = [
  {dir: 'lib', ext: '.dart'},
  {dir: path.join('functions', 'src'), ext: '.ts'},
];
const SKIP = /\.(g|freezed)\.dart$/;

function walk(dir, ext, out = []) {
  for (const f of fs.readdirSync(dir)) {
    const p = path.join(dir, f);
    if (fs.statSync(p).isDirectory()) walk(p, ext, out);
    else if (f.endsWith(ext) && !SKIP.test(f)) out.push(p);
  }
  return out;
}

function norm(line) {
  const l = line.replace(/\/\/.*$/, '').trim();
  if (!l || /^[{}()[\];,]*$/.test(l) || /^(import |export \{|part |\*|\/\*)/.test(l)) return null;
  return l.replace(/'[^']*'|"[^"]*"|`[^`]*`/g, 'S').replace(/\b\d+\b/g, 'N').replace(/\s+/g, ' ');
}

/** sources: [{rel, text}] → Map(file-set key → 사본 창 수) */
function scanSources(sources) {
  const windows = new Map();
  for (const {rel, text} of sources) {
    const ls = text.split('\n').map(norm).filter(Boolean);
    for (let i = 0; i + W <= ls.length; i++) {
      const k = ls.slice(i, i + W).join('\n');
      if (k.length < MIN_CHARS) continue;
      let s = windows.get(k);
      if (!s) windows.set(k, (s = new Set()));
      s.add(rel);
    }
  }
  const sets = new Map();
  for (const s of windows.values()) {
    if (s.size < 2) continue;
    const key = [...s].sort().join(' | ');
    sets.set(key, (sets.get(key) || 0) + 1);
  }
  return sets;
}

function scanRepo(root = ROOT) {
  const sources = [];
  for (const {dir, ext} of SCOPES) {
    for (const f of walk(path.join(root, dir), ext)) {
      sources.push({rel: path.relative(root, f).split(path.sep).join('/'), text: fs.readFileSync(f, 'utf8').replace(/\r\n/g, '\n')});
    }
  }
  return scanSources(sources);
}

function loadBaseline() {
  return JSON.parse(fs.readFileSync(BASELINE, 'utf8'));
}

/** 현재 ↔ 기준선 비교 → {added, grown, shrunk} */
function compare(current, baseline) {
  const base = baseline.sets;
  const added = [];
  const grown = [];
  const shrunk = [];
  for (const [k, c] of current) {
    if (!(k in base)) added.push(`${c}창 ${k}`);
    else if (c > base[k]) grown.push(`${base[k]}→${c}창 ${k}`);
    else if (c < base[k]) shrunk.push(`${base[k]}→${c}창 ${k}`);
  }
  for (const k of Object.keys(base)) if (!current.has(k)) shrunk.push(`${base[k]}→0창 ${k}`);
  return {added, grown, shrunk};
}

function writeBaseline(current, prev) {
  const sets = {};
  for (const [k, c] of [...current.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))) sets[k] = c;
  const out = {
    note: 'DUP1 기존 사본 = 정리 대상 목록. 새 사본 추가 금지(공용 함수/위젯으로). 줄이기는 --update.',
    window: W,
    minChars: MIN_CHARS,
    reasons: (prev && prev.reasons) || {},
    sets,
  };
  fs.writeFileSync(BASELINE, JSON.stringify(out, null, 1) + '\n');
}

module.exports = {scanSources, scanRepo, loadBaseline, compare, W, MIN_CHARS};

if (require.main === module) {
  const current = scanRepo();
  const arg = process.argv[2];
  if (arg === '--init') {
    if (fs.existsSync(BASELINE)) throw new Error('baseline.json 이 이미 있다 — --update 를 쓴다');
    writeBaseline(current, null);
    console.log(`init: ${current.size} file-sets`);
  } else if (arg === '--update') {
    const b = loadBaseline();
    const {added, grown} = compare(current, b);
    if (added.length || grown.length) {
      console.error('늘어난 사본이 있어 --update 를 거부한다(줄이기만 허용):\n' + [...added, ...grown].join('\n'));
      process.exit(1);
    }
    writeBaseline(current, b);
    console.log(`updated: ${current.size} file-sets`);
  } else {
    const {added, grown, shrunk} = compare(current, loadBaseline());
    console.log(`file-sets ${current.size} · 새 ${added.length} · 증가 ${grown.length} · 감소 ${shrunk.length}`);
    for (const x of [...added, ...grown]) console.log('  + ' + x);
    for (const x of shrunk) console.log('  - ' + x);
    process.exit(added.length || grown.length || shrunk.length ? 1 : 0);
  }
}
