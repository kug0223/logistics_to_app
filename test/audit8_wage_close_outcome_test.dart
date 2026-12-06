// [12-06 감사8 F2·F3] 급여 마감·마감 취소 일괄 결과를 화면이 같은 방식으로 읽는다.
//   WCO-1 공용 해석: 건너뛰지 않은 건(처리 + 멱등 성공) = done · 건너뛴 건 = 서버 사유(없으면 error)
//   WCO-2 사유 안내: 서버가 내는 사유 코드마다 전용 문장 · 다시 시도해도 같은 사유는 '다시 시도'를 말하지 않는다
//   WCO-3 호출 3곳이 공용 해석을 쓰고 예외는 급여 공용 문구 · 결과 모름이면 다시 읽기
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/utils/server_reject_codes.dart';
import 'package:ALfit/utils/transfer_export_plan.dart';

void main() {
  test('WCO-1 공용 해석', () {
    final o = WageBatchOutcome.fromResult({
      'processed': 1,
      'skipped': ['b', 'c'],
      'alreadyClosed': ['d'],
      'skippedReasons': {'b': 'otherBusiness'},
    }, ['a', 'b', 'c', 'd']);
    expect(o.doneIds, {'a', 'd'});
    expect(o.skippedReasons, {'b': 'otherBusiness', 'c': 'error'});
    // 예전 서버(사유 없음)도 읽는다.
    final old = WageBatchOutcome.fromResult({'processed': 1, 'skipped': ['b']}, ['a', 'b']);
    expect(old.skippedReasons, {'b': 'error'});
  });

  test('WCO-2 서버 사유 코드 전부 전용 안내', () {
    final src = File('functions/src/wage/wage_finalize.ts').readAsStringSync();
    final codes = RegExp(r'return "([a-zA-Z_]+)"').allMatches(src).map((m) => m[1]!).toSet()
      ..removeAll({'ok', 'already_closed', 'already_reopened'});
    expect(codes, containsAll(['notFound', 'otherBusiness', 'notCalculated', 'settlementLocked', 'transferred', 'notConfirmed']));
    final generic = wageBatchSkipReasonLabel('error');
    for (final c in codes) {
      expect(wageBatchSkipReasonLabel(c), isNot(generic), reason: c);
      expect(wageBatchSkipReasonLabel(c), isNot(contains('다시 시도')), reason: c);
    }
  });

  test('WCO-3 호출 3곳', () {
    final w = File('lib/screens/business_admin/dialogs/wage_confirm_dialog_actions.dart').readAsStringSync();
    final a = File('lib/screens/business_admin/dialogs/attendance_status_dialog_batch_process.dart').readAsStringSync();
    expect('WageBatchOutcome.fromResult('.allMatches(w).length, 2);
    expect(a, contains('WageBatchOutcome.fromResult('));
    for (final s in [w, a]) {
      expect(s, isNot(contains("as List?) ?? [])\n          .map((e) => e as String)")));
      expect(s, contains('wageActionMayHaveApplied('));
    }
    expect(w, contains("wageActionErrorMessage(callError, action: '급여 마감')"));
    expect(w, contains("wageActionErrorMessage(callError, action: '마감 취소')"));
    expect(a, contains("wageActionErrorMessage(e, action: '마감 취소')"));
    expect(a, isNot(contains("'마감취소에 실패했습니다'")));
    // 예외 뒤 '전원 실패' 단정 0
    expect(w, isNot(contains('failCount = targetPairs.length - successCount')));
    expect(w, isNot(contains('failCount = targetIds.length - successCount')));
  });

  test('WCO-4 지급정보 갱신 건너뜀 사유 — 서버 원문의 상태·소속 사유가 계좌 확인으로 접히지 않는다', () {
    final src = File('functions/src/wage/payroll_transfer.ts').readAsStringSync();
    final i = src.indexOf('export const callableRefreshWagePaymentSnapshot');
    final body = src.substring(i, src.indexOf('export const', i + 10));
    final codes = <String>{
      ...RegExp(r'skipped\[id\] = "([a-zA-Z]+)"').allMatches(body).map((m) => m[1]!),
      ...RegExp(r'return "([a-zA-Z]+)"').allMatches(body).map((m) => m[1]!),
      'notFound', 'otherBusiness', 'notConfirmed', 'settlementLocked', // XFER_* 상수(payroll.ts)
    }..remove('permissionRevoked'); // 따로 한 줄(refreshSkippedLines)
    final fallback = PayrollReadinessReason.labelOf(null);
    for (final c in codes) {
      expect(PayrollReadinessReason.refreshSkipLabelOf(c), isNot(fallback), reason: c);
    }
    // 지급 준비 사유는 그대로 labelOf.
    expect(PayrollReadinessReason.refreshSkipLabelOf('MISSING_BANKBOOK'), PayrollReadinessReason.labelOf('MISSING_BANKBOOK'));
  });
}
