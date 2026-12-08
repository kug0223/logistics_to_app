// [12-07 B4 · 개념 지도 C4] 일괄 처리 건별 결과 수집기 — 실패는 '이름 · 사유', 결과 모름·이미 처리됨은 다시 읽기 신호.
import 'dart:io';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/services/contract_batch_dispatch.dart';
import 'package:ALfit/utils/batch_outcome.dart';
import 'package:ALfit/utils/server_reject_codes.dart';

void main() {
  test('BO-1 서버 거절 사유(한국어 문장)가 이름 옆에 그대로 남는다 · 다시 읽기 신호 없음', () {
    final o = BatchOutcome();
    o.failWith('a1',
        name: '홍길동',
        error: FirebaseFunctionsException(code: 'failed-precondition', message: '계약서 서명이 끝난 뒤 제안할 수 있어요.'),
        fallback: '연장 제안을 보내지 못했어요');
    expect(o.failedLines, ['홍길동 · 계약서 서명이 끝난 뒤 제안할 수 있어요.']);
    expect(o.mayHaveApplied, isFalse);
  });

  test('BO-2 결과 모름(시간 초과)은 "못 했다"고 단정하지 않는다 + 다시 읽기 신호', () {
    final o = BatchOutcome();
    o.failWith('a1',
        name: '김',
        error: FirebaseFunctionsException(code: 'deadline-exceeded', message: 'x'),
        fallback: contractSendFailedMessage);
    expect(o.failedLines.single, '김 · $actionOutcomeUnknownReloadedMessage');
    expect(o.mayHaveApplied, isTrue);
  });

  test('BO-2b 서버 문장이 아닌 내부 오류·앱 예외는 fallback(한국어 Exception 문장은 그대로)', () {
    final o = BatchOutcome()
      ..failWith('a', name: '가', error: StateError('x'), fallback: 'F')
      ..failWith('b', name: '나', error: Exception('이미 완료된 계약서입니다'), fallback: 'F');
    expect(o.failedLines, ['가 · F', '나 · 이미 완료된 계약서입니다']);
  });

  test('BO-3 급여 경로는 공용 급여 문구 · 이미 처리됨도 다시 읽기', () {
    final o = BatchOutcome();
    o.failWith('a1',
        name: '이',
        error: FirebaseFunctionsException(code: 'deadline-exceeded', message: 'x'),
        message: (e) => wageActionErrorMessage(e, action: '급여 취소'),
        mayHaveAppliedOf: wageActionMayHaveApplied);
    expect(o.failedLines.single, startsWith('이 · 급여 취소 결과를 확인하지 못했어요'));
    expect(o.mayHaveApplied, isTrue);
  });

  test('BO-4 이미 처리됨은 실패가 아니고 다시 읽기 신호 · 성공/실패 수 분리', () {
    final o = BatchOutcome()
      ..done('a')
      ..already('b')
      ..fail('c', name: '박', reason: '근무 정보를 찾지 못해 보내지 않았어요');
    expect([o.doneCount, o.alreadyCount, o.failCount], [1, 1, 1]);
    expect(o.mayHaveApplied, isTrue);
    expect(o.failedLines, ['박 · 근무 정보를 찾지 못해 보내지 않았어요']);
  });

  group('CD 계약서 일괄 발송 요약(단위 건)', () {
    test('CD-1 실패가 있으면 경고 · 분자/분모 · 실패 수', () {
      final o = BatchOutcome()
        ..done('a')
        ..fail('b', name: 'x', reason: 'y');
      final r = ContractDispatch.summary(o, 2);
      expect(r.warn, isTrue);
      expect(r.text, startsWith('1/2건 계약서 발송 완료. 실패한 1건은'));
    });

    test('CD-2 이미 발송됨만 있으면 실패라 말하지 않는다', () {
      final r = ContractDispatch.summary(BatchOutcome()..already('a'), 1);
      expect(r.warn, isFalse);
      expect(r.text, '1건은 이미 계약서가 발송된 근무예요');
    });

    test('CD-3 전부 성공', () {
      final r = ContractDispatch.summary(BatchOutcome()..done('a')..done('b'), 2);
      expect(r, (warn: false, text: '2건 계약서를 발송했습니다'));
    });

    test('CD-4 한 벌 — 두 창 모두 공용 루프를 부르고 명/건이 섞이지 않는다', () {
      // 소스 구조는 bulk_dispatch_integrity_contract_test(BDI-14·15·21·43·50·51)가 고정한다.
      final r = ContractDispatch.summary(BatchOutcome()..done('a')..already('b'), 2);
      expect(r.text.contains('명'), isFalse);
    });
  });

  // [B4 판정 (b) · 12-07] 지각 횟수는 서버(근태 쓰기 트리거 onAttendanceLateSync)가 저장된 근태로 맞춘다.
  //   앱은 callableReportLate 를 부르지 않고, 반영을 단정하는 문구도 누락 경고도 내지 않는다(비동기 접수 ≠ 반영 완료).
  //   서버 의미 시험: functions/test/b4_late_sync_server.test.js(L1–L14).
  test('LR-1 앱의 지각 후속 호출 0 — lib 어디서도 callableReportLate 를 부르지 않는다', () {
    final direct = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final path = f.path.replaceAll(r'\', '/');
      if (path.contains('/api/generated/')) continue;
      final src = f.readAsStringSync();
      if (src.contains('callableReportLate') || src.contains('LateReportSync') || src.contains('reportLate(')) direct.add(path);
    }
    expect(direct, isEmpty);
    expect(File('lib/services/late_report_sync.dart').existsSync(), isFalse);
  });

  test('LR-2 일괄 출근·시간 정정 화면은 지각을 따로 판정해 보내지 않는다(서버 판정 한 벌)', () {
    for (final p in [
      'lib/screens/business_admin/dialogs/attendance_status_dialog_batch_process.dart',
      'lib/screens/business_admin/dialogs/attendance_status_dialog_batch_time.dart',
    ]) {
      final src = File(p).readAsStringSync();
      for (final banned in ['lateApps', 'lateChanges', 'late_canceled', '지각 횟수에 반영되지']) {
        expect(src.contains(banned), isFalse, reason: '$p — $banned');
      }
    }
  });

  test('BO-S 일괄 급여 취소 · 거절 · 연장은 건별 실패를 목록 창으로 보인다', () {
    final cancel = File('lib/screens/business_admin/dialogs/wage_confirm_dialog_actions.dart').readAsStringSync();
    final reject = File('lib/screens/business_admin/dialogs/work_applicants_dialog_batch.dart').readAsStringSync();
    final extend = File('lib/screens/business_admin/dialogs/fixed_worker_management_dialog.dart').readAsStringSync();
    // [JUDG1 J4] 작업 이름 '계산 취소'(WageStageText) — 건별 실패 목록 창 계약은 그대로.
    expect(cancel.contains("_showBatchFailureDialog('\${WageStageText.cancelCalculate} 실패', outcome)"), isTrue);
    expect(cancel.contains("_showBatchFailureDialog('일부 취소 실패', outcome)"), isTrue);
    expect(cancel.contains("ToastHelper.showError('급여 확정 취소에 실패했습니다')"), isFalse);
    expect(reject.contains('DialogHelper.showBatchFailures('), isTrue);
    expect(extend.contains('DialogHelper.showBatchFailures('), isTrue);
    expect(extend.contains('Future<bool> _executeExtend'), isFalse, reason: 'bool 로 되돌아가면 사유가 다시 사라진다');
  });
}
