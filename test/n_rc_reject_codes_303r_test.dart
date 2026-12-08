// [판정303r F2 · 서버 3차 인계] 남는 거절 코드 · 부분 실패/skip 문구 매핑.
//   · attendanceDayMismatch — 일괄 출근·퇴근 failures[].reason 에서 설명(퇴근에서도 나온다)
//   · afterShiftEnd · checkOutOutsideShift — 분리된 시간 정책 코드: 앱이 승인 정책처럼 미리 노출하지 않는다(매핑 0)
//   · POSTING_PERIOD_ENDED — 재공개 거절 문구 · 예약 공개 막힘 사유
//   · 일괄 시간 조정 skipped — 서버가 건너뛴 이유를 '급여 확정' 하나로 단정하지 않는다
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/screens/business_admin/dialogs/attendance_status_dialog.dart';
import 'package:ALfit/screens/business_admin/to_management/edit_to_screen.dart';
import 'package:ALfit/utils/server_reject_codes.dart';
import 'support/server_source.dart';

String _flat(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

void main() {
  group('RC-1 근무일 불일치', () {
    test('퇴근 결과 문구 — 출근 기록 없음과 근무일 불일치를 각각 센다', () {
      final note = AttendanceStatusDialog.checkoutFailureNote({
        'failures': [
          {'attendanceId': 'a', 'reason': 'notCheckedIn'},
          {'attendanceId': 'b', 'reason': 'attendanceDayMismatch'},
          {'attendanceId': 'c', 'reason': 'attendanceDayMismatch'},
          {'attendanceId': 'd', 'reason': 'wageAlreadySettled'},
        ],
      });
      expect(note, contains('출근 기록이 없어 건너뛴 근무 1건'));
      expect(note, contains('근무일이 맞지 않는 근태라 처리하지 않은 근무 2건'));
    });

    test('출근 결과 문구(failures[{applicationId, reason}]) · 모양이 다르면 지어내지 않는다', () {
      expect(attendanceDayMismatchNote({
        'failures': [
          {'applicationId': 'x', 'reason': 'attendanceDayMismatch'}
        ]
      }), contains('근무일이 맞지 않는 근태라 처리하지 않은 근무 1건'));
      expect(attendanceDayMismatchNote({'failures': 'x'}), '');
      expect(attendanceDayMismatchNote(null), '');
      expect(attendanceDayMismatchNote({'failures': [{'reason': 'futureDate'}]}), '');
    });

    test('일괄 출근 두 경로가 결과 문구에 붙인다 · 시간 조정 skipped 는 사유를 하나로 단정하지 않는다', () {
      final s = _flat(readRepoSource('lib/screens/business_admin/dialogs/attendance_status_dialog.dart'));
      // 기존 부분 실패 문구(원문 핀 error_partial_semantics 19d · attendance_scoped_refresh AS-60)는 그대로 두고 따로 한 줄.
      // [R3-T2] 창구(AlfitApi) 응답은 Map 그 자체 — `_warnDayMismatch(result)` 도 같은 값을 넘긴다.
      expect("처리하지 못했습니다'); _warnDayMismatch(result.data);".allMatches(s).length +
          "처리하지 못했습니다'); _warnDayMismatch(result);".allMatches(s).length, 2);
      expect(s, contains('final note = attendanceDayMismatchNote(data).trim(); if (note.isNotEmpty) ToastHelper.showWarning(note);'));
      expect(s.contains("ToastHelper.showWarning('\$totalSkip명 처리 불가 (급여 확정/이체 완료)')"), isFalse);
      // [JUDG1 J4] 종결 단계 이름 '마감'(사유를 하나로 단정하지 않는 계약은 그대로).
      expect(s, contains('명 제외(급여 마감 · 근무일과 맞지 않는 시각 등)'));
    });
  });

  test('RC-2 분리된 시간 정책 코드는 앱 어디에도 매핑하지 않는다(판정 F2)', () {
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      // 주석(설명)은 매핑이 아니다 — 코드 줄만 본다.
      final src = f
          .readAsLinesSync()
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      if (src.contains('afterShiftEnd') || src.contains('checkOutOutsideShift')) hits.add(f.path);
    }
    expect(hits, isEmpty);
  });

  group('RC-3 POSTING_PERIOD_ENDED', () {
    test('재공개 거절 문구 · 다른 코드는 null', () {
      expect(postingPeriodEndedMessageOf(FirebaseFunctionsException(
              code: 'failed-precondition', message: 'x', details: {'code': 'POSTING_PERIOD_ENDED'})),
          postingPeriodEndedMessage);
      expect(postingPeriodEndedMessageOf(FirebaseFunctionsException(
              code: 'failed-precondition', message: 'x', details: {'code': 'TO_FIELD_NOT_ALLOWED'})),
          isNull);
      expect(postingPeriodEndedMessageOf(StateError('x')), isNull);
    });

    test('예약 공개 막힘 사유 표에 있다', () {
      expect(publishSlotBlockNotice('POSTING_PERIOD_ENDED'), contains('게시 기간이 끝나 예약 공개되지 않았어요'));
      expect(publishSlotBlockNotice('SLOTS_INCOMPLETE'), isNotNull, reason: '기존 사유 유지');
    });

    test('수정 화면 공개 두 경로가 코드로 고른다', () {
      final s = readRepoSource('lib/screens/business_admin/to_management/edit_to_screen.dart');
      expect(s, contains('} else if (postingPeriodEndedMessageOf(e) case final ended?) {'));
      expect(s, contains('ToastHelper.showError(postingPeriodEndedMessageOf(fe) ??'));
    });
  });

  test('RC-4 서버 후보 index 와 짝(코드 이름 · 분리된 코드 0)', () {
    final idx = readRepoSource('functions/src/index.ts');
    expect(idx, contains('{code: "POSTING_PERIOD_ENDED"}'));
    expect(idx, contains('return "attendanceDayMismatch"'));
    expect(idx.contains('"afterShiftEnd"'), isFalse);
    expect(idx.contains('"checkOutOutsideShift"'), isFalse);
  });
}
