// [R6 J19 · 2026-12-04] 급여 정정 거절 — 서버(functions/src/wage/wage_finalize.ts callableUpdateWageDetail)가 실제로 보내는
//   세 error shape 를 앱 처리까지 통과시킨다. 저장본 바뀜(WAGE_CHANGED)과 산식 불일치(WAGE_TOTAL/NET_MISMATCH)는 다른 안내 ·
//   어느 쪽도 자동 재확정 0 · 로컬 성공 반영 0. 서버가 보내지 않던 사유 5개(AMOUNT_CHANGED 등)의 분기는 지웠다.
import 'dart:io';

import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/screens/business_admin/dialogs/wage_confirm_dialog.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_source.dart';

FirebaseFunctionsException _fx(String code, Object? details) =>
    FirebaseFunctionsException(code: code, message: '서버 문장', details: details);

void main() {
  group('[R6 J19] 실제 서버 error shape → 앱 갈래', () {
    test('WAGE_CHANGED + current → 저장본 바뀜', () {
      final e = _fx('failed-precondition', {
        'code': 'WAGE_CHANGED',
        'current': {'netWage': 100, 'totalAmount': 120},
      });
      expect(wageUpdateConflictOf(e), WageUpdateConflict.storedChanged);
    });

    test('WAGE_TOTAL_MISMATCH + expected/received → 산식 불일치', () {
      final e = _fx('invalid-argument', {'code': 'WAGE_TOTAL_MISMATCH', 'expected': 1000, 'received': 900});
      expect(wageUpdateConflictOf(e), WageUpdateConflict.formulaMismatch);
    });

    test('WAGE_NET_MISMATCH + expected/received → 산식 불일치', () {
      final e = _fx('invalid-argument', {'code': 'WAGE_NET_MISMATCH', 'expected': 800, 'received': 790});
      expect(wageUpdateConflictOf(e), WageUpdateConflict.formulaMismatch);
    });

    test('다른 사유·details 없음·다른 예외 → null(기존 처리로)', () {
      expect(wageUpdateConflictOf(_fx('failed-precondition', {'code': 'D8_AMOUNT_LOCKED'})), isNull);
      expect(wageUpdateConflictOf(_fx('failed-precondition', null)), isNull);
      expect(wageUpdateConflictOf(_fx('failed-precondition', {'code': 'AMOUNT_CHANGED'})), isNull);
      expect(wageUpdateConflictOf(Exception('x')), isNull);
    });

    test('산식 불일치 안내는 경쟁(그 사이 바뀜)이라 말하지 않고 다시 계산·입력 확인을 말한다', () {
      expect(wageFormulaMismatchText, isNot(contains('그 사이')));
      expect(wageFormulaMismatchText, contains('다시 계산'));
      expect(wageStoredChangedText, contains('그 사이'));
    });

    test('서버가 이 세 사유를 실제로 보낸다(읽기 전용 대조)', () {
      final f = File('functions/src/wage/wage_finalize.ts');
      if (!f.existsSync()) return;
      final s = f.readAsStringSync();
      expect(s, contains('code: "WAGE_CHANGED", current: cur'));
      expect(s, contains('code: "WAGE_TOTAL_MISMATCH", expected:'));
      expect(s, contains('code: "WAGE_NET_MISMATCH", expected:'));
    });
  });

  group('[R6 J19] 처리 구조 — 자동 재확정 0 · 로컬 성공 반영 0 · 성공 breakdown 보존', () {
    final src = readAppSource('lib/screens/business_admin/dialogs/wage_confirm_dialog.dart');

    test('두 갈래 모두 return(저장·성공 토스트 앞에서 끝남)', () {
      final i = src.indexOf('final conflict = wageUpdateConflictOf(e);');
      expect(i, greaterThan(0));
      final tail = src.substring(i, src.indexOf('wageUpdateRejectMessageOf(e)', i));
      expect('return;'.allMatches(tail).length, 2);
      expect(tail, isNot(contains('_calculatedWages[')));
      expect(tail, isNot(contains('showSuccess')));
      expect(tail, isNot(contains('_processWageUpdate(')));
    });

    test('죽은 AMOUNT_CHANGED 도우미·전용 안내 삭제 · _withBreakdown 은 성공 응답 맞춤에 남음', () {
      expect(src, isNot(contains('_amountChangedCurrent')));
      expect(src, isNot(contains('_showAmountChanged')));
      expect(src, isNot(contains('changedRows')));
      expect(src, contains('static WageDetailModel _withBreakdown('));
      expect('_withBreakdown('.allMatches(src).length, greaterThanOrEqualTo(3));
    });

    test('사유 표 — 서버 이름 상수 · 서버가 안 보내는 사유 0', () {
      expect(ApiReason.wageTotalMismatch, 'WAGE_TOTAL_MISMATCH');
      expect(ApiReason.wageNetMismatch, 'WAGE_NET_MISMATCH');
      expect(ApiReason.notEmittedByServer, isEmpty);
    });
  });
}
