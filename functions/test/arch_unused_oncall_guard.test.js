/**
 * [A0 재발 방지 · 2026-12-03] 앱(lib)·운영 스크립트(scripts)에서 이름이 나오지 않는 onCall 이 생기면 실패한다.
 *
 *   앱 사용 = lib/**.dart 안에 'name' 또는 "name" 따옴표 문자열.
 *   스크립트 사용 = scripts/** 안에 이름이 단어로 나옴(운영·이주·런타임 점검 도구).
 *   예외 = test/arch_oncall_allowlist.json — 분류(category)와 이유(reason)를 반드시 적는다.
 *   허용 목록이 낡으면(이미 쓰이거나 없어진 이름) 그것도 실패 — 목록을 정확히 유지한다.
 */
const test = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');

const FN = path.join(__dirname, '..');
const ROOT = path.join(FN, '..');
const SRC = path.join(FN, 'src');
const ALLOW = path.join(__dirname, 'arch_oncall_allowlist.json');

function walk(d, exts, out = []) {
  if (!fs.existsSync(d)) return out;
  for (const e of fs.readdirSync(d, {withFileTypes: true})) {
    const p = path.join(d, e.name);
    if (e.isDirectory()) {
      if (e.name === 'node_modules' || e.name.startsWith('.')) continue;
      walk(p, exts, out);
    } else if (exts.some((x) => p.endsWith(x))) out.push(p);
  }
  return out;
}

function onCallExports() {
  const names = [];
  // [A3-분리] index.ts 가 도메인 폴더로 나뉘었다 — src 아래 전부(하위 폴더 포함)를 본다.
  for (const f of walk(SRC, ['.ts'])) {
    const s = fs.readFileSync(f, 'utf8');
    for (const m of s.matchAll(/^export const (\w+)\s*=\s*onCall\b/gm)) names.push(m[1]);
  }
  return names;
}

test('A0-SRV-01 모든 onCall 이 앱 또는 운영 스크립트에서 쓰인다(허용 목록 제외)', () => {
  const libDir = path.join(ROOT, 'lib');
  assert.ok(fs.existsSync(libDir), 'lib/ 가 없으면 앱 사용을 판정할 수 없다');
  const lib = walk(libDir, ['.dart']).map((f) => fs.readFileSync(f, 'utf8')).join('\n');
  const scripts = walk(path.join(ROOT, 'scripts'), ['.js', '.ts', '.mjs', '.cjs', '.sh', '.ps1', '.py'])
    .map((f) => fs.readFileSync(f, 'utf8')).join('\n');
  const allow = JSON.parse(fs.readFileSync(ALLOW, 'utf8'));
  for (const [n, v] of Object.entries(allow)) {
    assert.ok(v && v.category && v.reason, `허용 목록 ${n}: category·reason 필수`);
  }

  const exported = onCallExports();
  assert.ok(exported.length > 100, `onCall 추출 수가 비정상(${exported.length})`);
  const used = (n) => lib.includes(`'${n}'`) || lib.includes(`"${n}"`) ||
    new RegExp(`\\b${n}\\b`).test(scripts);

  const unused = exported.filter((n) => !used(n) && !(n in allow)).sort();
  assert.deepStrictEqual(unused, [],
    '앱·스크립트 어디서도 부르지 않는 onCall — 삭제하거나, 정말 남겨야 하면 허용 목록에 분류·이유를 적는다');

  const stale = Object.keys(allow).filter((n) => !exported.includes(n) || used(n)).sort();
  assert.deepStrictEqual(stale, [], '허용 목록이 낡았다(이미 쓰이거나 없어진 이름) — 목록에서 뺀다');
});
