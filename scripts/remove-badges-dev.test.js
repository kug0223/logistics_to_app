/**
 * [BADGE2 · 2026-12-08] scripts/remove-badges-dev.js 의 가드 · 순수 함수 시험.
 *
 *   DB 에 닿지 않는다. 자격 증명을 읽지 않는다 — DEV 가 아닌 프로젝트는 Admin SDK 를 열기 전에 종료 2 로 끝나야 한다.
 *
 *   실행: node scripts/remove-badges-dev.test.js
 */
'use strict';

const assert = require('node:assert');
const path = require('node:path');
const {spawnSync} = require('node:child_process');

const SCRIPT = path.join(__dirname, 'remove-badges-dev.js');
const m = require('./remove-badges-dev');

let failed = 0;
function t(name, fn) {
  try {
    fn();
    console.log(`ok   ${name}`);
  } catch (e) {
    failed++;
    console.log(`FAIL ${name}\n     ${e && e.message ? e.message : e}`);
  }
}

t('RB-01 모듈을 불러도 Admin SDK(r7-fixture-lib)를 열지 않는다', () => {
  const key = require.resolve('./r7-fixture-lib');
  assert.strictEqual(require.cache[key], undefined);
});

t('RB-02 DEV 가 아닌 프로젝트 · 프로젝트 없음 → 종료 2 · DB 접근 전', () => {
  for (const args of [[], ['--project'], ['--project', 'alfit-prod'], ['--project', 'alfit-89567x', '--execute'],
    ['--execute']]) {
    const r = spawnSync(process.execPath, [SCRIPT, ...args], {encoding: 'utf8', timeout: 20000});
    assert.strictEqual(r.status, 2, `args=${JSON.stringify(args)} status=${r.status}`);
    assert.match(r.stderr, /DEV 전용/);
    assert.doesNotMatch(r.stdout, /badges 컬렉션|users\]/);
  }
});

t('RB-03 parseArgs · isAllowedProject', () => {
  assert.deepStrictEqual(m.parseArgs(['--project', 'alfit-89567']), {projectId: 'alfit-89567', execute: false});
  assert.deepStrictEqual(m.parseArgs(['--execute', '--project', 'alfit-89567']), {projectId: 'alfit-89567', execute: true});
  assert.deepStrictEqual(m.parseArgs(['--project']), {projectId: null, execute: false});
  assert.strictEqual(m.isAllowedProject('alfit-89567'), true);
  assert.strictEqual(m.isAllowedProject('alfit-89567 '), false);
  assert.strictEqual(m.isAllowedProject(null), false);
});

t('RB-04 chunk — 묶음 크기 ≤ 400 · 순서 · 개수 보존', () => {
  const arr = Array.from({length: 1001}, (_, i) => i);
  const parts = m.chunk(arr);
  assert.deepStrictEqual(parts.map((p) => p.length), [400, 400, 201]);
  assert.deepStrictEqual(parts.flat(), arr);
  assert.deepStrictEqual(m.chunk([]), []);
  assert.throws(() => m.chunk(arr, 401));
  assert.throws(() => m.chunk(arr, 0));
});

t('RB-05 hasBadgesField — 빈 배열 · null 도 지울 대상', () => {
  assert.strictEqual(m.hasBadgesField({badges: []}), true);
  assert.strictEqual(m.hasBadgesField({badges: null}), true);
  assert.strictEqual(m.hasBadgesField({badges: ['a']}), true);
  assert.strictEqual(m.hasBadgesField({}), false);
  assert.strictEqual(m.hasBadgesField(undefined), false);
});

if (failed > 0) {
  console.log(`\n${failed} 실패`);
  process.exit(1);
}
console.log('\n모두 통과');
