'use strict';
/**
 * [12-07 U3 · 장부 C3] 확정 취소 뒤 연관 문서 정리를 서버 확정 취소 본체가 한다.
 *   U3-1 srvCancelConfirmedApplicationCore 가 거래 뒤 · return 전에 srvCleanupInactiveApplicationData 를 부른다.
 *   U3-2 transitioned 조건 없이 부른다(커밋 뒤 끊긴 호출의 재시도에서도 마저 정리).
 *   U3-3 정리 실패는 삼키고 취소를 되돌리지 않는다(try/catch).
 *   정리 함수 자체의 동작(fence · 멱등)은 l55_followups L1 이 실제 실행으로 본다.
 */
const {test} = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');

const SRC = fs.readFileSync(path.join(__dirname, '..', 'src', 'application', 'cancel.ts'), 'utf8').replace(/\r\n/g, '\n');
const coreStart = SRC.indexOf('async function srvCancelConfirmedApplicationCore(');
const coreEnd = SRC.indexOf('return {transitioned, noShowEquivalent, cancelReasonCode};', coreStart);
const core = SRC.slice(coreStart, coreEnd);

test('U3-1 확정 취소 본체가 거래 뒤 정리를 부른다', () => {
  assert.ok(coreStart > -1 && coreEnd > coreStart);
  assert.ok(SRC.includes('import {srvCleanupInactiveApplicationData} from "../profile/account_cleanup";'));
  const tx = core.lastIndexOf('});\n  // [FIX-5]');
  const call = core.indexOf('await srvCleanupInactiveApplicationData(fresh)');
  assert.ok(call > -1, '정리 호출 없음');
  assert.ok(tx > -1 && call > tx, '정리는 거래 커밋 뒤');
});

test('U3-2 transitioned 와 무관하게 부른다', () => {
  const blk = core.slice(core.indexOf('// 6-C.'));
  assert.ok(!/if\s*\(\s*transitioned\s*\)/.test(blk), 'transitioned 조건으로 감싸면 재시도 정리가 빠진다');
});

test('U3-3 정리 실패는 취소를 되돌리지 않는다', () => {
  const blk = core.slice(core.indexOf('// 6-C.'));
  assert.ok(/try \{[\s\S]*srvCleanupInactiveApplicationData[\s\S]*\} catch \(e\) \{/.test(blk));
});
