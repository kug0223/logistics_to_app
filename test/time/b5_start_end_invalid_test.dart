// [B5 invalid · 12-07] 예정 회차 시작 == 종료 = 유효하지 않은 회차 — 앱 사례표(판정 B3B5_time_boundary_audit_1 §2·§5).
//
//   I-1 입력: 업무 추가·편집 두 분기가 같은 공용 판정·같은 안내로 거절(편집 분기 누락이 이번 결함).
//   I-2 저장 invalid 표시: 처리할 일(출근 뒤 퇴근 없음 = 근무시간 확인)·관리자 홈 회차(시각 확인 필요 묶음)·예상 일급(확인 필요)·
//       순근무 표기('' · 24h 아님) — 시간만으로 근무 중·종료·퇴근 미확인·급여 0 을 만들지 않는다.
//   I-3 보존: 정상 야간 · 00:00~24:00 · 일반 차이 0분(실제 출퇴근 차이·근태 반올림 계약 종료) · 일급 소정 0 거절 · 실제 펀치 다음 날 ·
//       충돌은 invalid 약속을 0길이로 보지 않음(하루 점유 — 추가 약속 허용 0).
//   음성 대조: 정상 회차·한 분 차이·못 읽는 시각은 invalid 가 아니다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/ui/admin_home_board.dart';
import 'package:ALfit/time/time.dart';
import 'package:ALfit/utils/attendance_review_helper.dart';
import 'package:ALfit/utils/attendance_rounding_helper.dart';
import 'package:ALfit/utils/attendance_status_helper.dart';
import 'package:ALfit/utils/expected_daily_wage.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/wage_calculator.dart';

DateTime _kst(int y, int m, int d, int h, [int mi = 0]) =>
    DateTime.utc(y, m, d, h, mi).subtract(const Duration(hours: 9));

AttendanceModel _att({DateTime? checkInAt, DateTime? checkOutAt}) => AttendanceModel(
      id: 'att',
      applicationId: 'a',
      userId: 'u',
      businessId: 'b',
      businessName: 'B',
      workDate: DateTime.utc(2026, 12, 7),
      workType: 'W',
      checkInAt: checkInAt,
      checkOutAt: checkOutAt,
      status: 'present',
      createdAt: DateTime.utc(2026, 12, 7),
    );

void main() {
  final day = DateTime.utc(2026, 12, 7);

  group('I-1 입력 — 추가·편집 같은 검사', () {
    test('업무 편집기: 편집 분기와 추가 분기가 모두 공용 판정 + 같은 안내', () {
      final src = File('lib/widgets/pickers/create_edit_work_detail_editor.dart').readAsStringSync();
      const call = 'Kst.isScheduledShiftInvalid(_startTime, _endTime)';
      expect(call.allMatches(src).length, 2, reason: '추가·편집 두 분기');
      final editStart = src.indexOf('if (widget.isEdit) {', src.indexOf('Future<void> _save()'));
      final editCountWarn = src.indexOf('widget.currentCount > 0 && count < widget.currentCount', editStart);
      final first = src.indexOf(call, editStart);
      expect(first > editStart && first < editCountWarn, isTrue, reason: '편집 분기 안(저장·확인창 전)');
      expect(src.contains("_startTime == _endTime"), isFalse, reason: '문자열 비교 사본 제거(공용 판정 한 곳)');
      expect('_kShiftTimeEqualMessage'.allMatches(src).length, 3, reason: '정의 1 + 두 분기');
    });

    test('공용 판정 사례 — 같은 분만 invalid(음성 대조 포함)', () {
      expect(Kst.isScheduledShiftInvalid('09:00', '09:00'), isTrue);
      expect(Kst.isScheduledShiftInvalid('9:00', '09:00'), isTrue, reason: '표기만 다른 같은 분');
      expect(Kst.isScheduledShiftInvalid('09:00', '09:01'), isFalse, reason: '음성 — 한 분 차이');
      expect(Kst.isScheduledShiftInvalid('22:00', '06:00'), isFalse, reason: '음성 — 정상 야간');
      expect(Kst.isScheduledShiftInvalid('00:00', '24:00'), isFalse, reason: '0 ≠ 1440 — 24:00 계약 보존');
      expect(Kst.isScheduledShiftInvalid('', ''), isFalse, reason: '못 읽음은 형식 문제(별도)');
    });
  });

  group('I-2 저장 invalid 표시 — 시간만으로 상태를 만들지 않는다', () {
    test('처리할 일: 출근 뒤 퇴근 없음 + invalid = 확인 대상(퇴근 미확인 시각 계산 없음) · 정상은 종료 전 대상 아님', () {
      final att = _att(checkInAt: _kst(2026, 12, 7, 10, 5));
      bool review(String s, String e, DateTime now) => AttendanceReviewHelper.requiresReviewNow(
          now: now, workDate: day, scheduledStart: s, scheduledEnd: e, attendance: att);
      expect(review('10:00', '10:00', _kst(2026, 12, 7, 10, 10)), isTrue, reason: '근무시간 확인 필요');
      expect(review('10:00', '18:00', _kst(2026, 12, 7, 10, 10)), isFalse, reason: '음성 — 정상 근무 중');
      expect(review('10:00', '18:00', _kst(2026, 12, 7, 18, 0)), isTrue, reason: '정상 — 종료 뒤 확인');
      expect(review('22:00', '06:00', _kst(2026, 12, 8, 5, 59)), isFalse, reason: '정상 야간 — 종료 전');
    });

    test('관리자 홈 회차: invalid = 시각 확인 필요 묶음(unknown) · 시간 경계 후보 아님', () {
      expect(homeSpanFromMinutes(day, 600, 600), isNull);
      expect(homeSpanFromMinutes(day, 1320, 360), isNotNull, reason: '정상 야간');
      expect(Kst.shiftSpan(day, '10:00', '10:00'), isNull);
    });

    test('예상 일급·순근무 표기: invalid = 확인 필요(24시간·0원 아님)', () {
      final w = ExpectedDailyWage.compute(
          wageType: 'hourly', rate: 10030, startTime: '10:00', endTime: '10:00', breakMinutes: 0);
      expect(w.kind, ExpectedWageKind.needsCheck);
      expect(w.amount, isNull);
      expect(ExpectedDailyWage.stayMinutesOf('22:00', '06:00'), 480, reason: '정상 야간');
      expect(FormatHelper.calcNetWorkTime('10:00', '10:00'), '', reason: "옛 '24h' 표기 0");
      expect(FormatHelper.calcNetWorkTime('22:00', '06:00', breakMinutes: 60), '7h');
    });

    test('ApplicationModel: invalid 약속은 span·종료 없음 · hasInvalidSchedule', () {
      ApplicationModel app(String s, String e) => ApplicationModel(
            id: 'a', uid: 'u', businessId: 'b', businessName: 'B', toId: 't', toTitle: 'T',
            selectedWorkType: 'W', startTime: s, endTime: e, workDate: day,
            status: AppStatus.confirmed, appliedAt: day, wage: 10030, wageType: 'hourly');
      final bad = app('10:00', '10:00');
      expect(bad.hasInvalidSchedule, isTrue);
      expect(bad.shiftSpanOn(day), isNull);
      expect(bad.hasShiftEndedAt(_kst(2026, 12, 9, 0)), isFalse, reason: '종료 완료를 시간으로 만들지 않음');
      final ok = app('22:00', '06:00');
      expect(ok.hasInvalidSchedule, isFalse);
      expect(ok.shiftSpanOn(day)!.end, _kst(2026, 12, 8, 6));
    });
  });

  group('I-3 보존 — 일반 차이·실제 펀치·반올림·일급·충돌', () {
    test('일반 차이 0분: 실제 출퇴근 HH:mm 같으면 0(24시간 아님)', () {
      expect(AttendanceStatusHelper.minutesBetween('18:00', '18:00'), 0);
      expect(AttendanceStatusHelper.minutesBetween('22:00', '06:00'), 480);
    });

    test('근태 반올림 계약 종료: 같은 시각 = 같은 날(false 보존)', () {
      final a = contractEndAt(day, '10:00', '10:00');
      final b = contractStartAt(day, '10:00');
      expect(a.isAtSameMomentAs(b), isTrue);
    });

    test('일급 최저임금: 소정 0 = 판정 불가 거절 그대로', () {
      final v = WageCalculator.minimumWageViolation(
          wageType: 'daily', wage: 100000, minimumWage: 10030,
          startTime: '10:00', endTime: '10:00', breakMinutes: 0);
      expect(v, contains('판정할 수 없습니다'));
    });

    test('실제 펀치: 출근 이후가 아닌 퇴근 벽시계 = 다음 날', () {
      final ci = _kst(2026, 12, 7, 9);
      expect(Kst.punchEndAfter(ci, _kst(2026, 12, 7, 9)), _kst(2026, 12, 8, 9));
    });

    test('충돌: invalid 기존 약속은 0길이가 아니라 하루 점유 — 같은 날 새 약속 막힘(추가 약속 허용 0)', () {
      expect(ApplicationModel.hasTimeOverlap('10:00', '10:00', '13:00', '14:00'), isTrue);
      expect(ApplicationModel.hasTimeOverlap('10:00', '11:00', '13:00', '14:00'), isFalse, reason: '음성 — 정상 회차');
    });
  });
}
