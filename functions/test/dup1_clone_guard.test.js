'use strict';
/**
 * [DUP1 · 대표 12-08 "공용함수화시켰는데 왜 자꾸 또 생기고 또 생기고"]
 *   앱(lib) + 서버(functions/src) 전체 복사 탐지 — 개념별 가드 밖의 새 사본도 막는다.
 *   기존 사본은 scripts/dup_guard/baseline.json 에 정확한 창 수로 묶여 있다(정리 대상 목록).
 *   새 사본이 생기면 공용 함수/위젯으로 빼서 쓴다. 정리해서 줄었으면 `node scripts/dup_guard/dup_guard.js --update`.
 */
const {test} = require('node:test');
const assert = require('assert');
const path = require('path');
const dup = require(path.join(__dirname, '..', '..', 'scripts', 'dup_guard', 'dup_guard.js'));

test('D1 앱+서버 사본 = 기준선과 정확히 같다(새 사본 0 · 정리분은 기준선 갱신)', () => {
  const {added, grown, shrunk} = dup.compare(dup.scanRepo(), dup.loadBaseline());
  assert.deepStrictEqual([...added, ...grown], [],
    '새로 복사된 코드가 있다 — 공용 함수/위젯으로 빼서 import 해 쓴다(scripts/dup_guard/dup_guard.js 주석)');
  assert.deepStrictEqual(shrunk, [], '사본이 줄었다 — node scripts/dup_guard/dup_guard.js --update 로 기준선을 낮춘다');
});

const BODY = [
  'final gross = attendances',
  '    .where((a) => a.wageStatus == AttendanceModel.wageConfirmed)',
  '    .map((a) => a.wageDetail?.totalAmount ?? 0)',
  '    .fold<int>(0, (sum, v) => sum + v);',
  'final net = attendances.map((a) => a.wageDetail?.effectiveNetWage ?? 0).fold<int>(0, (s, v) => s + v);',
  'final missing = attendances.where((a) => a.wageDetail?.totalAmount == null).length;',
  'setState(() { _gross = gross; _net = net; _missing = missing; });',
].join('\n');

test('D2 검출기 자체 — 다른 화면에 복사한 계산 묶음을 잡는다(이름·숫자·문자열 바꿔도)', () => {
  const copy = BODY.replace(/gross/g, 'gross').replace("'", "'").replace(/0/g, '1');
  const sets = dup.scanSources([
    {rel: 'lib/screens/a.dart', text: BODY},
    {rel: 'lib/screens/b.dart', text: copy},
    {rel: 'lib/screens/c.dart', text: 'final x = 1;\n'},
  ]);
  assert.ok((sets.get('lib/screens/a.dart | lib/screens/b.dart') || 0) >= 1, '사본 창을 못 찾았다');
  assert.ok(![...sets.keys()].some((k) => k.includes('c.dart')));
});

test('D3 비교 — 새 묶음·증가는 added/grown, 정리는 shrunk', () => {
  const base = {sets: {'x.dart | y.dart': 3, 'p.dart | q.dart': 2}};
  const cur = new Map([['x.dart | y.dart', 4], ['m.dart | n.dart', 1]]);
  const r = dup.compare(cur, base);
  assert.strictEqual(r.added.length, 1);
  assert.strictEqual(r.grown.length, 1);
  assert.strictEqual(r.shrunk.length, 1);
});
