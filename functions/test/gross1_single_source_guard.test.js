'use strict';
/**
 * [GROSS1 · 대표 12-08 "서버함수 또 화면개별적으로 만들지 말고 항상 유지보수 쉽도록"]
 *   저장된 근태의 세전(wageDetail.totalAmount)을 읽는 식은 shared.srvSettledGrossOf 하나다.
 *   payroll_summaries 를 쓰는 두 writer(트리거 wage_confirm · 재계산 payroll_transfer)는 이 함수를 import 한다.
 *   새 writer 가 같은 식을 복사하면 이 시험이 막는다.
 *
 *   허용 1곳(정확 개수): wage_calculate.ts 일용 첫 달 규칙의 직전 세전 누계(prevGrossTotal).
 *     같은 원천이지만 세금 판정 입력이라 반올림·모름 처리를 바꾸면 계산 결과가 달라질 수 있다 → 이번에 합치지 않고 후보로 남긴다.
 */
const {test} = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');

const SRC = path.join(__dirname, '..', 'src');
const OWNER = path.join('wage', 'shared.ts');
// 저장 문서의 wageDetail 에서 totalAmount 를 읽는 꼴(계산 결과 객체 base.totalAmount 등은 제외).
const READ = /(\bwd\b|wageDetail)\s*(?:as [^)]*\))?\)?\s*(?:\.totalAmount|\[\s*["']totalAmount["']\s*\])|\(wd as Record<string, unknown>\)\[\s*["']totalAmount["']\s*\]/;
const ALLOW = {[path.join('wage', 'wage_calculate.ts')]: 1};

function walk(dir, out = []) {
  for (const f of fs.readdirSync(dir)) {
    const p = path.join(dir, f);
    if (fs.statSync(p).isDirectory()) walk(p, out);
    else if (f.endsWith('.ts')) out.push(p);
  }
  return out;
}

function hits(file) {
  return fs.readFileSync(file, 'utf8').split('\n')
    .map((l, i) => ({l, i: i + 1}))
    .filter(({l}) => !/^\s*(\/\/|\/?\*)/.test(l) && READ.test(l));
}

test('G1 세전 읽기 식은 shared.ts 한 곳(+허용 정확 개수)', () => {
  const bad = [];
  for (const f of walk(SRC)) {
    const rel = path.relative(SRC, f);
    if (rel === OWNER) continue;
    const h = hits(f);
    const allow = ALLOW[rel] ?? 0;
    if (h.length !== allow) bad.push(`${rel}: ${h.length}곳(허용 ${allow}) ${h.map((x) => ':' + x.i).join(' ')}`);
  }
  assert.deepStrictEqual(bad, [], '세전 읽기 식이 shared.srvSettledGrossOf 밖에 있다 — import 해서 쓰라');
  assert.strictEqual(hits(path.join(SRC, OWNER)).length, 1, 'shared.ts 의 정의가 하나여야 한다');
});

test('G2 두 writer 는 shared.srvSettledGrossOf 를 import 해 쓴다', () => {
  for (const rel of [path.join('wage', 'wage_confirm.ts'), path.join('wage', 'payroll_transfer.ts')]) {
    const s = fs.readFileSync(path.join(SRC, rel), 'utf8');
    assert.match(s, /srvSettledGrossOf[\s\S]{0,200}from "\.\/shared"|from "\.\/shared"/, rel);
    assert.match(s, /srvSettledGrossOf\(/, `${rel} 가 공용 함수를 호출하지 않는다`);
    assert.doesNotMatch(s, /function srvSettledGrossOf|const grossOf\s*=/, `${rel} 에 사본 정의가 있다`);
  }
});

test('G3 검출기 자체 — 사본 꼴을 잡는다', () => {
  assert.ok(READ.test('  const t = (wd as Record<string, unknown>)["totalAmount"];'));
  assert.ok(READ.test('      const t = (wd as Record<string, unknown>).totalAmount;'));
  assert.ok(READ.test('if (wd && typeof wd.totalAmount === "number") total += wd.totalAmount;'));
  assert.ok(!READ.test('  const g = Math.max(0, base.totalAmount);'));
});
