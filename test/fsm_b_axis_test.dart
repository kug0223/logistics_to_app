// [12-06 FSM 판정 FSM_policy_bundle_decision_1 B3·B4·P11] 결과 모름 = 다시 읽기 · 건너뜀 이유 = 서버 값.
//   FB-1 빈자리 재모집 — 결과 모름(null)을 false 로 접지 않는다 · 두 화면이 다시 읽는다
//   FB-2 관리자 재배치 철회 — 결과 모름(null) → 제안 목록 다시 읽기 · 성공 안내 0
//   FB-3 일괄 노쇼 건너뜀 이유 문구 — 서버 skippedReasons 그대로 · 멱등은 안내 · 옛 응답은 null
//   FB-4 일괄 노쇼 확정·취소 배선 — 이유 우선 · 취소의 '이체 완료 건' 단정 0 · 실패 = 결과 모름 구별 + 다시 읽기
//   FB-5 지원자 서류 확인 실패 문구 = 결과 모름 구별(화면은 늘 다시 읽는다)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/utils/batch_skip_reasons.dart';

String _read(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');
String _body(String s, String head) {
  final i = s.indexOf(head);
  expect(i, greaterThanOrEqualTo(0), reason: head);
  return s.substring(i, s.indexOf('\n  }\n', i));
}

void main() {
  test('FB-1 빈자리 재모집 결과 모름', () {
    final svc = _body(_read('lib/services/firestore/application_status_firestore.dart'), 'Future<bool?> releaseNoshowSeat(');
    expect(RegExp(r'return actionOutcomeUnknown\(e\) \? null : false;').allMatches(svc).length, 2);
    final rows = _body(_read('lib/screens/business_admin/dialogs/attendance_status_dialog_rows.dart'), 'Future<void> _releaseNoshowSeatLocked(');
    final unk = rows.indexOf('if (success == null) {');
    expect(unk, greaterThan(0));
    expect(rows.substring(unk, rows.indexOf('if (!success) return;')), contains('unawaited(_loadData());'));
    final day = _read('lib/screens/business_admin/dialogs/day_applicants_dialog_actions.dart');
    final d = day.substring(day.indexOf('} else if (success == null) {'));
    expect(d.substring(0, 300), contains('await _load();'));
    expect(d.substring(0, 300), isNot(contains('showSuccess')));
  });

  test('FB-2 재배치 철회 결과 모름', () {
    final svc = _body(_read('lib/services/confirmed_reassignment_service.dart'), 'Future<bool?> cancel(String proposalId)');
    expect(svc, contains('return null;'));
    expect(_read('lib/widgets/dialogs/confirmed_reassignment_sheet.dart'), contains('static Future<bool?> confirmCancel('));
    final a = _read('lib/screens/business_admin/dialogs/work_applicants_dialog_actions.dart');
    final b = a.substring(a.indexOf('final done = await ConfirmedReassignmentSheet.confirmCancel('));
    final unk = b.substring(b.indexOf('if (done == null) {'), b.indexOf('if (!done) return;'));
    expect(unk, contains('await _loadReassignProposals();'));
    expect(unk, isNot(contains('showSuccess')));
  });

  test('FB-3 건너뜀 이유 문구', () {
    expect(noShowSkipSummary({'skipped': ['a']}), isNull, reason: '옛 응답 = 호출부 옛 문구');
    final s = noShowSkipSummary({
      'skippedReasons': {'a': 'already_no_show', 'b': 'wage_locked', 'c': 'wage_locked', 'd': 'weird'},
    })!;
    expect(s.info, '이미 노쇼로 처리된 1명은 그대로 두었어요');
    expect(s.warning, '제외 — 급여가 확정·이체된 2명 · 처리하지 못한 1명 (다시 시도해 주세요)');
    final only = noShowSkipSummary({'skippedReasons': {'x': 'not_no_show'}})!;
    expect(only.warning, isNull, reason: '이미 목표 상태 = 경고 아님');
    // 서버 이유 코드 전부에 문구가 있다.
    final srv = _read('functions/src/attendance/noshow_scan.ts');
    final codes = RegExp(r'''(?:txSkip = |skip\(resolvedId, |cnSkip\(snap\.id, )(?:gateFrom == null \? )?"(\w+)"(?: : "(\w+)")?''')
        .allMatches(srv)
        .expand((m) => [m[1], m[2]])
        .whereType<String>()
        .toSet();
    expect(codes.length, greaterThanOrEqualTo(9), reason: codes.toString());
    expect(codes.difference(noShowSkipReasonLabels.keys.toSet()), isEmpty);
  });

  test('FB-4 일괄 노쇼 배선', () {
    final a = _read('lib/screens/business_admin/dialogs/attendance_status_dialog_actions.dart');
    expect(RegExp(r'final why = noShowSkipSummary\(result\);').allMatches(a).length, 2);
    expect(a, isNot(contains("'이체 완료 건 \$skippedCount명 제외")));
    expect(a, contains("adminActionFailureMessage(e, fallback: '노쇼 처리 실패')"));
    expect(a, contains("adminActionFailureMessage(e, fallback: '노쇼 취소 실패')"));
    // [소급 C3] 결과 모름 = 부모에도 변경 가능 신호 · 다시 읽기 실패에 '처리 완료' 단정 0.
    expect(a, isNot(contains('if (actionOutcomeUnknown(e)) unawaited(_refreshAttendanceOnly());')));
    expect(a, contains('if (actionOutcomeUnknown(e)) {\n        _hasChanges = true;\n        unawaited(_reloadAttendanceAfterReject());'));
    expect(a, contains('if (actionOutcomeUnknown(e)) {\n        _hasChanges = true;\n        unawaited(_loadData());'));
    final dlg = _read('lib/screens/business_admin/dialogs/attendance_status_dialog.dart');
    final r = dlg.substring(dlg.indexOf('Future<void> _reloadAttendanceAfterReject()'));
    expect(r.substring(0, r.indexOf('Future<void> _refreshAttendanceOnly()')), isNot(contains('처리는 완료됐어요')));
    final srv = _read('functions/src/attendance/noshow_scan.ts');
    expect(srv, contains('return {success: true, processed: processedSet.size, skipped, skippedReasons: reasons};'));
    expect(srv, contains('return {success: true, processed: cnProcessed.length, skipped: cnSkipped, skippedReasons: cnReasons};'));
  });

  test('FB-5 지원자 서류 확인 실패 문구', () {
    final s = _read('lib/services/applicant_document_review_service.dart');
    expect(RegExp(r'adminActionFailureMessage\(e, fallback:').allMatches(s).length, 2);
  });
}
